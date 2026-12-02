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
      callback(string.format("Revset '%s' resolves to more than one commit; expected exactly one", revset), nil, true)
    elseif hashes[1] == JJ_ROOT_COMMIT then
      callback(nil, GIT_EMPTY_TREE_SHA)
    else
      callback(nil, hashes[1])
    end
  end)
end

return M
