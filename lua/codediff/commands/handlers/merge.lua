-- :CodeDiff merge <file> -- the three-way merge view for a conflicted file.
local M = {}

local git = require("codediff.core.git")
local config = require("codediff.config")
local view = require("codediff.ui.view")
local path = require("codediff.core.path")

function M.run(opts, global_opts)
  global_opts = global_opts or {}
  local args = opts.fargs
  if #args == 0 then
    vim.notify("Usage: :CodeDiff merge <filename>", vim.log.levels.ERROR)
    return
  end

  local filename = args[1]
  -- Strip surrounding quotes if present (from shell escaping in git mergetool)
  filename = filename:gsub('^"(.*)"$', "%1"):gsub("^'(.*)'$", "%1")

  -- Resolve to absolute path
  local full_path = vim.fn.fnamemodify(filename, ":p")

  if vim.fn.filereadable(full_path) == 0 then
    vim.notify("File not found: " .. filename, vim.log.levels.ERROR)
    return
  end

  -- jj materializes conflicts as markers in the working copy; read them there
  -- rather than from Git's index, which a non-colocated workspace lacks.
  local jj_root = require("codediff.core.jj.workspace").find_root(full_path)
  if jj_root and M.run_working_copy(full_path, jj_root, global_opts) then
    return
  end

  -- Ensure all required modules are loaded before we start vim.wait
  -- This prevents issues with lazy-loading during the wait loop

  -- For synchronous execution (required by git mergetool), we need to block
  -- until the view is ready. Use vim.wait which processes the event loop.
  local view_ready = false
  local error_msg = nil

  git.get_git_root(full_path, function(err_root, git_root)
    if err_root then
      error_msg = "Not a git repository: " .. err_root
      view_ready = true
      return
    end

    local relative_path = git.get_relative_path(full_path, git_root)

    -- Schedule everything that needs main thread (vim.filetype.match, view.create)
    vim.schedule(function()
      local filetype = vim.filetype.match({ filename = full_path }) or ""

      -- Determine conflict buffer positions based on config
      -- conflict_ours_position controls where :2 (OURS) appears on screen
      local ours_position = config.options.diff.conflict_ours_position or "right"

      -- After the conflict view's win_splitmove(rightbelow=false):
      -- - original_win is on LEFT
      -- - modified_win is on RIGHT
      local original_rev, modified_rev
      if ours_position == "right" then
        original_rev = ":3" -- THEIRS in original_win (LEFT)
        modified_rev = ":2" -- OURS in modified_win (RIGHT)
      else
        original_rev = ":2" -- OURS in original_win (LEFT)
        modified_rev = ":3" -- THEIRS in modified_win (RIGHT)
      end

      ---@type SessionConfig
      local session_config = {
        panel = nil,
        git_root = git_root,
        original = path.make_ref(relative_path, git_root),
        modified = path.make_ref(relative_path, git_root),
        original_revision = original_rev,
        modified_revision = modified_rev,
        conflict = true,
        exit_on_close = global_opts.exit_on_close,
      }

      view.create(session_config, filetype, function()
        view_ready = true
      end)
    end)
  end)

  -- Block until view is ready - this allows event loop to process callbacks
  vim.wait(10000, function()
    return view_ready
  end, 10)

  -- Force screen redraw after vim.wait to ensure all windows are visible
  vim.cmd("redraw!")

  if error_msg then
    vim.notify(error_msg, vim.log.levels.ERROR)
  end
end

--- Paths from Neovim's argument list, for `nvim -c "CodeDiff merge --argv" --
--- $base $left $right $output [$path]`. Taking them as file arguments rather
--- than inside the -c command keeps paths with spaces intact.
---@return string[]
function M.argv_paths()
  local paths = {}
  for i = 0, vim.fn.argc() - 1 do
    paths[#paths + 1] = vim.fn.argv(i)
  end
  return paths
end

--- Drop what Neovim opened from the argument list: the start-up tab showing
--- the base file and the argument buffers the view does not use.
---@param prev_tab number Tab that was current before the view opened
---@param paths string[]
local function clean_up_argv(prev_tab, paths)
  vim.schedule(function()
    if vim.api.nvim_tabpage_is_valid(prev_tab) and prev_tab ~= vim.api.nvim_get_current_tabpage() and #vim.api.nvim_tabpage_list_wins(prev_tab) == 1 then
      vim.cmd(vim.api.nvim_tabpage_get_number(prev_tab) .. "tabclose")
    end
    pcall(vim.cmd, "%argdelete")
    -- The panes show staged copies of the inputs; only the output is edited.
    for _, name in ipairs({ paths[1], paths[2], paths[3], paths[5] }) do
      local buf = name and vim.fn.bufnr(vim.fn.fnamemodify(name, ":p"))
      if buf and buf > 0 and not vim.bo[buf].modified and #vim.fn.win_findbuf(buf) == 0 then
        pcall(vim.api.nvim_buf_delete, buf, { force = true })
      end
    end
  end)
end

--- Lock an input pane's buffer: a file merge must not change its inputs.
---@param buf number
---@param filetype string?
local function lock_input(buf, filetype)
  if not buf or not vim.api.nvim_buf_is_valid(buf) then
    return
  end
  if filetype and filetype ~= "" and vim.bo[buf].filetype ~= filetype then
    vim.bo[buf].filetype = filetype
  end
  vim.bo[buf].modifiable = false
  -- Not 'readonly' when `:w` here saves the Result (ui/conflict/view/result.lua).
  vim.bo[buf].readonly = not vim.b[buf].codediff_writes_result
end

--- Copy the three inputs into `<tmp>/{base,left,right}/<name>`. Named after
--- the conflicted file rather than the caller's temporary file (jj's
--- `left_f.txt`), the panes read as that file in tab labels, statuslines and
--- filetype detection.
---@param name string File name the inputs take
---@param inputs table<string, { path: string?, lines: string[]? }> Keyed base, left, right
---@return table<string, string> staged Paths keyed base, left, right
local function stage_inputs(name, inputs)
  local dir = vim.fn.tempname()
  local staged = {}
  for _, role in ipairs({ "base", "left", "right" }) do
    vim.fn.mkdir(dir .. "/" .. role, "p")
    local file = dir .. "/" .. role .. "/" .. name
    local input = inputs[role]
    if input.lines then
      vim.fn.writefile(input.lines, file)
    else
      -- Binary mode copies the bytes exactly, line endings and final newline included.
      vim.fn.writefile(vim.fn.readfile(input.path, "b"), file, "b")
    end
    staged[role] = file
  end
  return staged
end

--- Open the merge view for plain files and block until it is ready.
---@param inputs table<string, { path: string?, lines: string[]? }> Keyed base, left, right
---@param merge_files MergeFiles Everything but `base`, which is filled in here
---@param global_opts table
local function open_file_merge(inputs, merge_files, global_opts)
  local name = vim.fn.fnamemodify(merge_files.path or merge_files.result.absolute, ":t")
  local staged = stage_inputs(name, inputs)
  merge_files.base = path.make_ref(staged.base, nil)
  local filetype = vim.filetype.match({ filename = merge_files.path or merge_files.result.absolute }) or ""

  -- jj's first side is git's ours: the first parent of a merge, the
  -- destination of a rebase. The second is theirs. Place them as the Git flow
  -- does, by conflict_ours_position.
  local ours_left = config.options.diff.conflict_ours_position == "left"
  merge_files.ours = ours_left and "original" or "modified"

  ---@type SessionConfig
  local session_config = {
    panel = nil,
    git_root = nil,
    original = path.make_ref(ours_left and staged.left or staged.right, nil),
    modified = path.make_ref(ours_left and staged.right or staged.left, nil),
    original_revision = nil,
    modified_revision = nil,
    conflict = true,
    exit_on_close = global_opts.exit_on_close,
    merge_files = merge_files,
  }

  local view_ready = false
  local created
  created = view.create(session_config, filetype, function()
    local win = created and created.modified_win
    local tabpage = win and vim.api.nvim_win_is_valid(win) and vim.api.nvim_win_get_tabpage(win) or vim.api.nvim_get_current_tabpage()
    local session = require("codediff.ui.lifecycle").get_session(tabpage)
    if session then
      lock_input(session.original_bufnr, filetype)
      lock_input(session.modified_bufnr, filetype)
      if filetype ~= "" and session.result_bufnr and vim.bo[session.result_bufnr].filetype ~= filetype then
        vim.bo[session.result_bufnr].filetype = filetype
      end
      if session.exit_on_close then
        require("codediff.ui.conflict.finish").guard_exit(session)
      end
    end
    view_ready = true
  end)

  -- Block like the Git form: callers wait for the tool to be ready.
  vim.wait(10000, function()
    return view_ready
  end, 10)
  vim.cmd("redraw!")
end

--- :CodeDiff merge <base> <left> <right> <output> -- a three-way merge of plain
--- files, as external merge tool callers (`jj resolve`) provide them. The
--- Result pane edits <output>; with --exit-on-close, the exit status reports
--- the outcome (see ui/conflict/finish.lua).
---@param paths string[] { base, left, right, output, [repo path] }
---@param opts { path: string?, marker_length: integer?, argv: boolean? }
---@param global_opts table
function M.run_files(paths, opts, global_opts)
  global_opts = global_opts or {}
  if #paths < 4 or #paths > 5 then
    vim.notify("Usage: :CodeDiff merge <base> <left> <right> <output>", vim.log.levels.ERROR)
    return
  end
  local abs = {}
  for i = 1, 4 do
    abs[i] = vim.fn.fnamemodify(vim.fn.expand(paths[i]), ":p")
  end
  for i, role in ipairs({ "base", "left", "right" }) do
    if vim.fn.filereadable(abs[i]) == 0 then
      vim.notify(string.format("Merge %s not found: %s", role, paths[i]), vim.log.levels.ERROR)
      return
    end
  end
  if vim.fn.filewritable(abs[4]) ~= 1 and vim.fn.filewritable(vim.fn.fnamemodify(abs[4], ":h")) ~= 2 then
    vim.notify("Merge output is not writable: " .. paths[4], vim.log.levels.ERROR)
    return
  end
  if opts.marker_length and opts.marker_length < 1 then
    vim.notify("--marker-length must be a positive integer", vim.log.levels.ERROR)
    return
  end

  local prev_tab = vim.api.nvim_get_current_tabpage()
  open_file_merge({ base = { path = abs[1] }, left = { path = abs[2] }, right = { path = abs[3] } }, {
    result = path.make_ref(abs[4], nil),
    path = opts.path or paths[5],
    marker_length = opts.marker_length,
  }, global_opts)

  if opts.argv then
    clean_up_argv(prev_tab, paths)
  end
end

--- :CodeDiff merge <file> in a jj workspace: rebuild the conflict's base and
--- sides from the markers jj materialized in the working copy, and resolve
--- into the file itself. Works whether or not the repository is colocated
--- with Git. Saving keeps unresolved blocks as markers (ui/conflict/jj_save).
---@param full_path string Absolute path of the conflicted file
---@param root string jj workspace root
---@param global_opts table
---@return boolean handled False when the file has no jj conflict markers
function M.run_working_copy(full_path, root, global_opts)
  local markers = require("codediff.core.jj.markers")
  -- An open buffer may hold edits not yet on disk; it is what the view shows.
  local lines
  for _, buf in ipairs(vim.api.nvim_list_bufs()) do
    if vim.api.nvim_buf_is_loaded(buf) and vim.api.nvim_buf_get_name(buf) == full_path then
      lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
    end
  end
  lines = lines or require("codediff.ui.refresh.inputs").read_file(full_path)
  local marker_length = markers.detect_marker_length(lines)
  local regions = marker_length and markers.parse(lines, marker_length)
  if not regions or #regions == 0 then
    -- Not jj's markers (e.g. a `git merge` in a colocated repository): leave
    -- the file to the Git flow, which reads the index stages.
    return false
  end
  local versions, err = markers.split(lines, marker_length)
  if not versions then
    vim.notify("Cannot merge " .. vim.fn.fnamemodify(full_path, ":~:.") .. ": " .. err, vim.log.levels.ERROR)
    return true
  end

  open_file_merge({ base = { lines = versions.base }, left = { lines = versions.left }, right = { lines = versions.right } }, {
    result = path.make_ref(full_path, nil),
    path = require("codediff.core.jj.workspace").relative(full_path, root),
    marker_length = marker_length,
    working_copy = true,
  }, global_opts)
  return true
end

return M
