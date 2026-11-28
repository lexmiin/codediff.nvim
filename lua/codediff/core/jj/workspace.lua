-- Jujutsu workspace detection.
local M = {}

--- Root of the jj workspace containing `path`, or nil outside one. A
--- colocated repository is both a jj workspace and a Git repository.
---@param path string File or directory
---@return string|nil
function M.find_root(path)
  if not path or path == "" then
    return nil
  end
  local dir = vim.fn.isdirectory(path) == 1 and path or vim.fn.fnamemodify(path, ":h")
  local found = vim.fs.find(".jj", { upward = true, path = dir, type = "directory", limit = 1 })[1]
  return found and vim.fs.dirname(found) or nil
end

--- Whether a Git repository is also a jj workspace (colocated). jj keeps the
--- Git index equal to the working-copy commit's parent tree (the parents'
--- merge, for a merge commit), so the index is not a staging area there:
--- Git's unstaged changes are exactly `jj diff`, and what Git reports as
--- staged is only how the parent tree differs from HEAD, the first parent.
---@param git_root string?
---@return boolean
function M.is_colocated(git_root)
  return git_root ~= nil and git_root ~= "" and M.find_root(git_root) ~= nil
end

--- `path` relative to `root`, with forward slashes.
---@param path string Absolute path
---@param root string
---@return string
function M.relative(path, root)
  local p, r = vim.fs.normalize(path), vim.fs.normalize(root)
  if p:sub(1, #r + 1) == r .. "/" then
    return p:sub(#r + 2)
  end
  return p
end

return M
