-- Resolve a Jujutsu revset to the Git commit it names. In a colocated
-- repository jj's commit IDs are Git commit hashes, so the result can be used
-- anywhere a Git revision can.
local M = {}

-- jj's root commit is all zeros, which Git does not have. The empty tree is
-- the same diff base: every file appears as added.
local JJ_ROOT_COMMIT = string.rep("0", 40)
local GIT_EMPTY_TREE_SHA = "4b825dc642cb6eb9a060e54bf8d69288fbee4904"

--- Resolve `revset` with jj in the workspace at `root`.
---
--- The callback gets one of:
---   nil, hash          the revset names exactly one commit
---   err, nil, true     the revset names several commits: a real answer, so
---                      the caller should report it, not try Git
---   err, nil           jj could not resolve it (unknown symbol, syntax error,
---                      no commits, jj missing); the caller may try Git
---
--- Runs with --ignore-working-copy so a read never snapshots the working copy
--- and adds an operation; `@` is the working-copy commit as of jj's last
--- snapshot.
---@param revset string
---@param root string jj workspace root
---@param callback fun(err: string|nil, hash: string|nil, definitive: boolean|nil)
function M.resolve(revset, root, callback)
  if not vim.system or vim.fn.executable("jj") ~= 1 then
    callback("jj is not available", nil)
    return
  end
  if vim.fn.isdirectory(root) == 0 then
    callback("Directory does not exist: " .. root, nil)
    return
  end
  local argv = {
    "jj",
    "--ignore-working-copy",
    "--no-pager",
    "--color=never",
    "log",
    "--no-graph",
    "--limit",
    "2",
    "-r",
    revset,
    "-T",
    'commit_id ++ "\\n"',
  }
  vim.system(argv, { cwd = root, text = true }, function(result)
    if result.code ~= 0 then
      callback(vim.trim(result.stderr or "jj log failed"), nil)
      return
    end
    local hashes = vim.split(vim.trim(result.stdout or ""), "\n", { trimempty = true })
    if #hashes == 0 then
      callback(string.format("Revset '%s' resolved to no commits", revset), nil)
    elseif #hashes > 1 then
      callback(string.format("Revset '%s' resolves to more than one commit; expected exactly one (-r takes a range)", revset), nil, true)
    elseif hashes[1] == JJ_ROOT_COMMIT then
      callback(nil, GIT_EMPTY_TREE_SHA)
    else
      callback(nil, hashes[1])
    end
  end)
end

--- The commit IDs of `revset`, at most `limit` of them; jj's root commit is
--- left out, since Git does not have it.
---@param revset string
---@param root string
---@param limit integer|nil
---@param callback fun(err: string|nil, hashes: string[]|nil)
local function commit_ids(revset, root, limit, callback)
  local argv = { "jj", "--ignore-working-copy", "--no-pager", "--color=never", "log", "--no-graph" }
  if limit then
    vim.list_extend(argv, { "--limit", tostring(limit) })
  end
  vim.list_extend(argv, { "-r", revset, "-T", 'commit_id ++ "\\n"' })
  vim.system(argv, { cwd = root, text = true }, function(result)
    if result.code ~= 0 then
      callback(vim.trim(result.stderr or "jj log failed"), nil)
      return
    end
    local hashes = vim.tbl_filter(function(hash)
      return hash ~= JJ_ROOT_COMMIT
    end, vim.split(vim.trim(result.stdout or ""), "\n", { trimempty = true }))
    callback(nil, hashes)
  end)
end

--- Resolve a revset of several commits, such as `main..@`, to the two ends of
--- its combined diff, as `jj diff -r` computes it: from the parents of its
--- roots (those outside the set) to its heads. Like jj, a set with gaps is
--- refused: its diff would include the changes of the commits in the gaps.
---
--- `parents` and `heads` are Git commit hashes; jj's root commit is left out
--- of `parents`, so an empty list means the empty tree.
---@param revset string
---@param root string jj workspace root
---@param callback fun(err: string|nil, range: { parents: string[], heads: string[] }|nil)
function M.resolve_range(revset, root, callback)
  local set = "(" .. revset .. ")"
  commit_ids("connected(" .. set .. ") ~ " .. set, root, 1, function(gap_err, gaps)
    if gap_err then
      callback(gap_err, nil)
      return
    end
    if #gaps > 0 then
      callback(string.format("Revset '%s' has gaps; its commits must be connected, as jj diff -r requires", revset), nil)
      return
    end
    commit_ids("heads(" .. set .. ")", root, nil, function(heads_err, heads)
      if heads_err then
        callback(heads_err, nil)
        return
      end
      if #heads == 0 then
        callback(string.format("Revset '%s' has no changes", revset), nil)
        return
      end
      commit_ids("parents(roots(" .. set .. ")) ~ " .. set, root, nil, function(parents_err, parents)
        if parents_err then
          callback(parents_err, nil)
        else
          callback(nil, { parents = parents, heads = heads })
        end
      end)
    end)
  end)
end

return M
