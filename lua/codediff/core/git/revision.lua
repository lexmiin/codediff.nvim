-- Git revision resolution and ancestry queries.
local M = {}

local runner = require("codediff.core.git.runner")
local run_git_async = runner.run_async
local run_git_sync = runner.run_sync

-- The universal SHA-1 for an empty git tree object. Every git repository
-- recognizes this hash — see `git hash-object -t tree /dev/null`. Diffing
-- against it yields the entire other side as newly added, which is the
-- correct semantic for "no HEAD yet" (a fresh repo before the first commit,
-- see #498).
local GIT_EMPTY_TREE_SHA = "4b825dc642cb6eb9a060e54bf8d69288fbee4904"

--- Only full object IDs and their ancestry expressions are immutable cache keys.
function M.is_fixed(revision)
  if type(revision) ~= "string" then
    return false
  end
  local hash, suffix = revision:match("^(%x+)(.*)$")
  return hash ~= nil and (#hash == 40 or #hash == 64) and (suffix == "" or suffix:match("^[~^%d]+$") ~= nil)
end

local function resolve_git_revision(revision, git_root, callback)
  run_git_async({ "rev-parse", "--verify", revision }, { cwd = git_root }, function(err, output)
    if err then
      -- Special case: on an unborn branch (fresh `git init` with no commits
      -- yet), `rev-parse --verify HEAD` fails with "Needed a single
      -- revision". Callers ask for HEAD to get a diff base; the empty-tree
      -- hash IS a valid diff base and produces the correct visual (every
      -- staged/worktree file appears as newly added), so translate the
      -- failure into a hash the caller can use unchanged (#498).
      if revision == "HEAD" then
        -- Double-check we're actually on an unborn branch (not, say, a
        -- corrupt repo). `symbolic-ref HEAD` succeeds even when the target
        -- branch has no commits yet, so this positively identifies unborn.
        run_git_async({ "symbolic-ref", "--quiet", "HEAD" }, { cwd = git_root }, function(sym_err)
          if sym_err then
            -- HEAD is not a symbolic ref (detached HEAD without any commit,
            -- or a genuinely broken repo). Surface the original failure.
            callback(string.format("Invalid revision '%s': %s", revision, err), nil)
          else
            callback(nil, GIT_EMPTY_TREE_SHA)
          end
        end)
        return
      end
      callback(string.format("Invalid revision '%s': %s", revision, err), nil)
    else
      local commit_hash = vim.trim(output)
      callback(nil, commit_hash)
    end
  end)
end

--- Whether to skip jj for a revision only Git can mean: a full object ID (the
--- common case on refresh, where jj would add nothing), HEAD, or a Git
--- ancestry expression. jj reads `main~2` as a set difference with commit-ID
--- prefix `2`, which in a small repository can name a commit.
local function git_only(revision)
  return M.is_fixed(revision) or revision:match("^HEAD") ~= nil or revision:find("~%d") ~= nil
end

-- Resolve a revision to its commit hash (async, atomic)
-- revision: branch name, tag, or commit reference; in a jj workspace, also a
--   jj revset naming one commit (`@-`, a change ID, `trunk()`)
-- git_root: absolute path to git repository root
-- callback: function(err, commit_hash, multiple), multiple true when jj
--   resolved the revision to several commits
function M.resolve_revision(revision, git_root, callback)
  local jj_root = not git_only(revision) and require("codediff.core.jj.workspace").find_root(git_root)
  if not jj_root then
    resolve_git_revision(revision, git_root, callback)
    return
  end
  -- jj first: `@` means something else to Git, and anything jj does not
  -- resolve (`main~2`, `stash@{0}`) still has Git's meaning.
  require("codediff.core.jj.revision").resolve(revision, jj_root, function(jj_err, hash, definitive)
    if hash or definitive then
      -- definitive without a hash: jj named several commits.
      callback(jj_err, hash, definitive)
      return
    end
    resolve_git_revision(revision, git_root, function(git_err, git_hash)
      if git_err then
        callback(string.format("%s\njj: %s", git_err, vim.split(jj_err, "\n")[1]), nil)
      else
        callback(nil, git_hash)
      end
    end)
  end)
end

--- Read the parent commit hashes of a revision.
--- @param revision string
--- @param git_root string
--- @param callback fun(err: string|nil, parents: string[]|nil)
function M.get_revision_parents(revision, git_root, callback)
  run_git_async({ "rev-list", "--parents", "-n", "1", revision }, { cwd = git_root }, function(err, output)
    if err then
      callback(err, nil)
      return
    end
    local commits = vim.split(vim.trim(output), "%s+", { trimempty = true })
    table.remove(commits, 1)
    callback(nil, commits)
  end)
end

--- The tree of several commits merged, as jj merges them: one commit is its
--- own tree, none the empty tree, two their Git merge (conflicts written as
--- markers). Git cannot merge more than two this way, so for more `fallback`
--- decides: true takes the first commit, false is an error.
---@param commits string[]
---@param git_root string
---@param fallback boolean
---@param callback fun(err: string|nil, tree: string|nil)
local function merged_tree(commits, git_root, fallback, callback)
  if #commits == 0 then
    callback(nil, GIT_EMPTY_TREE_SHA)
  elseif #commits == 1 or (#commits > 2 and fallback) then
    callback(nil, commits[1])
  elseif #commits > 2 then
    callback(string.format("Cannot merge %d commits; at most two are supported", #commits), nil)
  else
    -- Exit status 1 means the merge has conflicts; the tree is still written.
    run_git_async({ "merge-tree", "--write-tree", "--no-messages", commits[1], commits[2] }, { cwd = git_root, ok_codes = { 1 } }, function(err, output)
      if err then
        callback(string.format("Failed to merge %s and %s: %s", commits[1], commits[2], err), nil)
      else
        callback(nil, vim.split(vim.trim(output), "\n")[1])
      end
    end)
  end
end

--- The commits a change was made on and the commits it ends at: for one
--- commit, its parents and itself; for a jj revset of several, such as
--- `main..@`, the parents of its roots and its heads.
---@param revision string
---@param git_root string
---@param callback fun(err: string|nil, parents: string[]|nil, heads: string[]|nil)
local function change_ends(revision, git_root, callback)
  M.resolve_revision(revision, git_root, function(err, target, multiple)
    if multiple then
      local jj_root = require("codediff.core.jj.workspace").find_root(git_root)
      require("codediff.core.jj.revision").resolve_range(revision, jj_root, function(range_err, range)
        callback(range_err, range and range.parents, range and range.heads)
      end)
      return
    end
    if err then
      callback(err, nil)
      return
    end
    if target == GIT_EMPTY_TREE_SHA then
      callback(string.format("'%s' is the root commit, which has no changes", revision), nil)
      return
    end
    M.get_revision_parents(target, git_root, function(parents_err, parents)
      if parents_err then
        callback(string.format("Failed to read the parents of '%s': %s", revision, parents_err), nil)
      else
        callback(nil, parents, { target })
      end
    end)
  end)
end

--- Resolve a change to the two sides of its own diff, as `jj diff -r` shows
--- it: `base` is what the change was made on, its parent; for a merge, its
--- parents merged; for a commit without parents, the empty tree. An octopus
--- merge falls back to its first parent. `target` is the change itself.
---
--- In a jj workspace the revision may name several connected commits, such as
--- `main..@`: the diff then covers all of them, from their roots' parents to
--- their heads (two heads are merged).
---
--- When the change ends at jj's working-copy commit, `working_copy` is true:
--- the diff should end at the files on disk, which may be newer than jj's last
--- snapshot.
---@param revision string
---@param git_root string
---@param callback fun(err: string|nil, change: { base: string, target: string, working_copy: boolean }|nil)
function M.resolve_change(revision, git_root, callback)
  change_ends(revision, git_root, function(err, parents, heads)
    if err then
      callback(err, nil)
      return
    end
    merged_tree(parents, git_root, true, function(base_err, base)
      if base_err then
        callback(string.format("Failed to merge the parents of '%s': %s", revision, base_err), nil)
        return
      end
      merged_tree(heads, git_root, false, function(target_err, target)
        if target_err then
          callback(string.format("Failed to merge the heads of '%s': %s", revision, target_err), nil)
          return
        end
        local jj_root = #heads == 1 and require("codediff.core.jj.workspace").find_root(git_root)
        if not jj_root then
          callback(nil, { base = base, target = target, working_copy = false })
          return
        end
        require("codediff.core.jj.revision").resolve("@", jj_root, function(_, working_copy)
          callback(nil, { base = base, target = target, working_copy = working_copy == target })
        end)
      end)
    end)
  end)
end

-- Get merge-base between two revisions (async)
-- rev1: first revision (e.g., "main", "origin/main")
-- rev2: second revision (e.g., "HEAD", branch name)
-- git_root: absolute path to git repository root
-- callback: function(err, merge_base_hash)
function M.get_merge_base(rev1, rev2, git_root, callback)
  -- Resolve first so jj revsets work on either side of `...`.
  M.resolve_revision(rev1, git_root, function(err1, hash1)
    if err1 then
      callback(err1, nil)
      return
    end
    M.resolve_revision(rev2, git_root, function(err2, hash2)
      if err2 then
        callback(err2, nil)
        return
      end
      run_git_async({ "merge-base", hash1, hash2 }, { cwd = git_root }, function(err, output)
        if err then
          callback(string.format("Failed to find merge-base between '%s' and '%s': %s", rev1, rev2, err), nil)
        else
          local merge_base = vim.trim(output)
          callback(nil, merge_base)
        end
      end)
    end)
  end)
end

-- Resolve a file's path at a given revision, following renames/copies.
-- If the file was renamed or copied between `revision` and HEAD, returns the old path.
-- Otherwise, returns the current path unchanged.
-- revision: the target commit hash
-- git_root: absolute path to git repository root
-- rel_path: current relative path of the file
-- callback: function(err, resolved_path)
function M.resolve_path_at_revision(revision, git_root, rel_path, callback)
  run_git_async({ "log", "--follow", "--diff-filter=RC", "--format=", "--name-status", revision .. "..HEAD", "--", rel_path }, { cwd = git_root }, function(err, output)
    if err or not output or output == "" then
      callback(nil, rel_path)
      return
    end

    -- Parse name-status output (last rename/copy entry gives the original name)
    -- Format: "R100\told_path\tnew_path" or "C096\told_path\tnew_path"
    local lines = vim.split(vim.trim(output), "\n")
    for i = #lines, 1, -1 do
      local old_path = lines[i]:match("^[RC]%d*\t(.-)\t")
      if old_path then
        callback(nil, old_path)
        return
      end
    end

    callback(nil, rel_path)
  end)
end

-- Get revision candidates for command completion (sync)
-- Returns list of branches, tags, remotes, and special refs
function M.get_rev_candidates(git_root)
  if not git_root then
    return {}
  end

  local candidates = {}

  -- jj's working-copy commit and its parents; bookmarks are Git branches in a
  -- colocated repository, so they come with the refs below.
  if require("codediff.core.jj.workspace").find_root(git_root) then
    vim.list_extend(candidates, { "@", "@-", "@--" })
  end

  -- Special HEAD refs
  local head_refs = { "HEAD", "HEAD~1", "HEAD~2", "HEAD~3" }
  vim.list_extend(candidates, head_refs)

  -- Get branches, tags, and remotes
  local refs = run_git_sync({
    "-C",
    git_root,
    "rev-parse",
    "--symbolic",
    "--branches",
    "--tags",
    "--remotes",
  })
  if refs then
    vim.list_extend(candidates, refs)
  end

  -- Get stashes
  local stashes = run_git_sync({
    "-C",
    git_root,
    "stash",
    "list",
    "--pretty=format:%gd",
  })
  if stashes then
    vim.list_extend(candidates, stashes)
  end

  return candidates
end

return M
