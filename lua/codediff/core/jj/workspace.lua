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
