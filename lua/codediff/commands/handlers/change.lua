-- :CodeDiff -r <rev> and :CodeDiff file -r <rev> -- a change's own diff, as
-- `jj diff -r <rev>` shows it: from what the change was made on to the change.
-- When the change is jj's working-copy commit, the diff ends at the files on
-- disk, as `jj diff` does, and stays live.
local M = {}

local git = require("codediff.core.git")
local parse = require("codediff.commands.parse")

local function resolve(revision, git_root, on_ok)
  git.resolve_change(revision, git_root, function(err, change)
    if parse.failed(err) then
      return
    end
    -- The handlers read the current buffer, which is only safe on the main loop.
    vim.schedule(function()
      on_ok(change)
    end)
  end)
end

--- Explorer of every file the change touched.
---@param revision string
---@param global_opts table
---@param pathspec string[]?
function M.run_explorer(revision, global_opts, pathspec)
  local explorer = require("codediff.commands.handlers.explorer")
  parse.resolve_working_root(global_opts, function(git_root)
    resolve(revision, git_root, function(change)
      explorer.run(change.base, not change.working_copy and change.target or nil, global_opts, pathspec)
    end)
  end)
end

--- The current file's part of the change.
---@param revision string
---@param global_opts table
function M.run_file(revision, global_opts)
  local git_diff = require("codediff.commands.handlers.git_diff")
  local current_file = vim.api.nvim_buf_get_name(0)
  git.get_git_root(current_file ~= "" and current_file or vim.fn.getcwd(), function(err, git_root)
    if parse.failed(err) then
      return
    end
    resolve(revision, git_root, function(change)
      git_diff.run(change.base, not change.working_copy and change.target or nil, global_opts)
    end)
  end)
end

return M
