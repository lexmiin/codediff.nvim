-- Ends a file merge (`:CodeDiff merge <base> <left> <right> <output>`) with the
-- exit status the calling tool reads. jj's contract, which this follows:
--   0  the output file is the resolved content
--   1  the output file holds conflict markers for what is still unresolved
--      (honoured only with `merge-conflict-exit-codes = [1]`; otherwise jj
--      treats it as a failure and keeps the conflict as it was)
--   2  the merge was cancelled; jj keeps the conflict as it was
local M = {}

local tracking = require("codediff.ui.conflict.tracking")
local markers = require("codediff.core.jj.markers")

M.EXIT = { resolved = 0, conflicts = 1, cancelled = 2 }

--- Conflict blocks the Result buffer still holds unresolved.
---@param session table
---@return table[]
function M.unresolved_blocks(session)
  local blocks = {}
  if not session.result_bufnr or not vim.api.nvim_buf_is_valid(session.result_bufnr) then
    return blocks
  end
  for _, block in ipairs(session.conflict_blocks or {}) do
    if tracking.is_block_active(session, block) then
      blocks[#blocks + 1] = block
    end
  end
  return blocks
end

--- Whether the original (left) pane shows ours, the conflict's first side.
---@param session table
---@return boolean
local function ours_is_original(session)
  if session.merge_files then
    return session.merge_files.ours ~= "modified"
  end
  -- Git stage :2 is ours; jj fills it with the conflict's first side.
  return session.original_revision ~= ":3"
end

--- The Result buffer's lines with every unresolved block replaced by markers.
--- Sides are written in jj's order: ours, the first side, before theirs.
---@param session table
---@param marker_length? integer Defaults to the file merge's, else 7
---@return string[]
function M.result_with_markers(session, marker_length)
  local lines = vim.api.nvim_buf_get_lines(session.result_bufnr, 0, -1, false)
  local base_lines = session.merge_base_lines or {}
  marker_length = marker_length or (session.merge_files and session.merge_files.marker_length)
  local sides = {
    { buf = session.original_bufnr, range = "output1_range" },
    { buf = session.modified_bufnr, range = "output2_range" },
  }
  if not ours_is_original(session) then
    sides[1], sides[2] = sides[2], sides[1]
  end
  local edits = {}
  for _, block in ipairs(M.unresolved_blocks(session)) do
    local mark = vim.api.nvim_buf_get_extmark_by_id(session.result_bufnr, tracking.tracking_ns, block.extmark_id, { details = true })
    if mark and mark[1] and mark[3] and mark[3].end_row then
      local left = tracking.get_lines_for_range(sides[1].buf, block[sides[1].range].start_line, block[sides[1].range].end_line)
      local right = tracking.get_lines_for_range(sides[2].buf, block[sides[2].range].start_line, block[sides[2].range].end_line)
      local base = vim.list_slice(base_lines, block.base_range.start_line, block.base_range.end_line - 1)
      edits[#edits + 1] = {
        first = mark[1] + 1,
        last = mark[3].end_row,
        lines = markers.render(left, base, right, { marker_length = marker_length, labels = { left = "ours", right = "theirs" } }),
      }
    end
  end
  table.sort(edits, function(a, b)
    return a.first > b.first
  end)
  for _, edit in ipairs(edits) do
    local out = vim.list_slice(lines, 1, edit.first - 1)
    vim.list_extend(out, edit.lines)
    vim.list_extend(out, lines, edit.last + 1)
    lines = out
  end
  return lines
end

--- Write the Result buffer to the output file, optionally replacing its text.
---@param session table
---@param lines? string[]
---@return boolean
local function write_result(session, lines)
  local buf = session.result_bufnr
  if lines then
    vim.bo[buf].modifiable = true
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  end
  local ok, err = pcall(vim.api.nvim_buf_call, buf, function()
    -- Lines given already carry their markers: write them exactly, bypassing
    -- the jj save handler, which would look for unresolved blocks again.
    vim.cmd(lines and "silent noautocmd write!" or "silent write!")
  end)
  if not ok then
    vim.notify("[codediff] Failed to write merge result: " .. tostring(err), vim.log.levels.ERROR)
  end
  return ok
end

--- Ask how to finish, write the output accordingly, and return the exit code.
--- Returns nil when the user chose to keep the merge open.
---@param session table
---@return integer|nil
function M.decide(session)
  local buf = session.result_bufnr
  if not buf or not vim.api.nvim_buf_is_valid(buf) then
    return M.EXIT.cancelled
  end

  local unresolved = #M.unresolved_blocks(session)
  if unresolved > 0 then
    local msg = string.format("%d conflict%s still unresolved.", unresolved, unresolved == 1 and " is" or "s are")
    local choice = vim.fn.confirm(msg, "&Keep as conflicts\n&Cancel merge\n&Back", 3, "Question")
    if choice == 1 then
      return write_result(session, M.result_with_markers(session)) and M.EXIT.conflicts or nil
    elseif choice == 2 then
      return M.EXIT.cancelled
    end
    return nil
  end

  if vim.bo[buf].modified then
    local choice = vim.fn.confirm("Save the merge result?", "&Save\n&Discard\n&Back", 3, "Question")
    if choice == 1 then
      return write_result(session) and M.EXIT.resolved or nil
    elseif choice == 2 then
      return M.EXIT.cancelled
    end
    return nil
  end

  -- Saved and fully resolved. An empty output is never a resolution: jj
  -- rejects it, and so do we.
  local output = session.merge_files and session.merge_files.result.absolute
  if output and vim.fn.getfsize(output) <= 0 then
    return M.EXIT.cancelled
  end
  return M.EXIT.resolved
end

--- Exit code for leaving Neovim some other way than closing the view (`:qa`,
--- `:wqa`): resolved only when the output is saved and nothing is unresolved.
---@param session table
---@return integer
function M.leave_code(session)
  local buf = session.result_bufnr
  if not buf or not vim.api.nvim_buf_is_valid(buf) or vim.bo[buf].modified then
    return M.EXIT.cancelled
  end
  if #M.unresolved_blocks(session) > 0 then
    return M.EXIT.cancelled
  end
  local output = session.merge_files and session.merge_files.result.absolute
  if output and vim.fn.getfsize(output) <= 0 then
    return M.EXIT.cancelled
  end
  return M.EXIT.resolved
end

--- Exit Neovim with `code`. Neovim's own exit status is used for 0.
---@param code integer
function M.exit(code)
  if code == M.EXIT.resolved then
    vim.cmd("qall")
  else
    vim.cmd("cquit " .. code)
  end
end

--- Guard Neovim's exit while this merge is open: leaving without closing the
--- view must never report an unresolved or unsaved result as resolved.
---@param session table
function M.guard_exit(session)
  local group = vim.api.nvim_create_augroup("CodeDiffMergeExit", { clear = true })
  vim.api.nvim_create_autocmd("VimLeavePre", {
    group = group,
    callback = function()
      -- The view decided already, or Neovim is exiting with an error anyway.
      if session.merge_files.exit_code ~= nil or (vim.v.exiting ~= vim.NIL and vim.v.exiting ~= 0) then
        return
      end
      local code = M.leave_code(session)
      if code ~= M.EXIT.resolved then
        vim.cmd("cquit " .. code)
      end
    end,
  })
end

return M
