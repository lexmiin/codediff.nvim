-- Saving a Result pane inside a jj workspace. The pane shows the merge base in
-- place of each unresolved conflict; written as is, jj's next snapshot would
-- record that base as the resolution. Instead, unresolved blocks are written
-- as conflict markers, which jj parses back, so they stay conflicted while the
-- resolved ones are recorded.
local M = {}

local lifecycle = require("codediff.ui.lifecycle")
local finish = require("codediff.ui.conflict.finish")
local markers = require("codediff.core.jj.markers")

--- Write `lines` to `target` the way `:write` would for `buf`.
---@param buf number
---@param lines string[]
---@param target string
---@return boolean
local function write_lines(buf, lines, target)
  local out = lines
  if vim.bo[buf].fileformat == "dos" then
    out = vim.tbl_map(function(line)
      return line .. "\r"
    end, lines)
  end
  if vim.bo[buf].bomb and out[1] then
    out = vim.list_slice(out)
    out[1] = "\239\187\191" .. out[1]
  end
  -- "b" leaves out the newline after the last line, for 'noeol' files.
  local flags = (vim.bo[buf].eol or vim.bo[buf].fixeol) and "" or "b"
  return vim.fn.writefile(out, target, flags) == 0
end

--- The session whose Result pane is `buf`, if it is still open.
---@param buf number
---@return table|nil
local function owner(buf)
  for _, tabpage in ipairs(vim.api.nvim_list_tabpages()) do
    local session = lifecycle.get_session(tabpage)
    if session and session.result_bufnr == buf then
      return session
    end
  end
  return nil
end

--- Protect saves of `session`'s Result pane. Safe to call again for the same
--- buffer; the handler removes itself once the buffer leaves the merge view.
---@param session table
---@param marker_length integer? Length jj materialized the file's markers with
function M.attach(session, marker_length)
  local buf = session.result_bufnr
  if not buf or not vim.api.nvim_buf_is_valid(buf) then
    return
  end
  marker_length = marker_length or markers.DEFAULT_MARKER_LENGTH
  local group = vim.api.nvim_create_augroup("CodeDiffJjSave_" .. buf, { clear = true })
  vim.api.nvim_create_autocmd("BufWriteCmd", {
    group = group,
    buffer = buf,
    callback = function(args)
      local target = vim.fn.fnamemodify(args.match, ":p")
      -- Before reading the lines, so a formatter's changes are saved too.
      vim.api.nvim_exec_autocmds("BufWritePre", { buffer = buf, modeline = false })
      local current = owner(buf)
      local lines, unresolved
      if current then
        unresolved = #finish.unresolved_blocks(current)
        lines = unresolved > 0 and finish.result_with_markers(current, marker_length) or vim.api.nvim_buf_get_lines(buf, 0, -1, false)
      else
        -- The merge view is gone: an ordinary save from now on.
        vim.api.nvim_del_augroup_by_id(group)
        lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
      end

      if not write_lines(buf, lines, target) then
        vim.notify("[codediff] Failed to write " .. target, vim.log.levels.ERROR)
        return
      end
      if target == vim.fn.fnamemodify(vim.api.nvim_buf_get_name(buf), ":p") then
        vim.bo[buf].modified = false
      end
      vim.api.nvim_exec_autocmds("BufWritePost", { buffer = buf, modeline = false })
      if unresolved and unresolved > 0 then
        vim.notify(string.format("[codediff] Saved; %d unresolved conflict%s kept as markers for jj", unresolved, unresolved == 1 and "" or "s"), vim.log.levels.INFO)
      end
    end,
  })
end

return M
