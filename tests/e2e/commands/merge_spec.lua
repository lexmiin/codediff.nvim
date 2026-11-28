-- Public merge-base and three-way merge commands against real Git fixtures.
local h = require("tests.support")
h.ensure_plugin_loaded()

describe("CodeDiff file A...B", function()
  local repo, saved_cwd

  before_each(function()
    saved_cwd = vim.fn.getcwd()
    repo = h.create_temp_git_repo()
    -- main and feature share a base commit, then each moves on. A...B compares
    -- against that shared base rather than against B's tip.
    repo.write_file("f.txt", { "base", "shared" })
    repo.git("add -A")
    repo.git("commit -qm base")
    repo.git("checkout -qb feature")
    repo.write_file("f.txt", { "FEATURE", "shared" })
    repo.git("commit -qam feature")
    repo.git("checkout -q main")
    repo.write_file("f.txt", { "MAIN", "shared" })
    repo.git("commit -qam main")
  end)

  after_each(function()
    if saved_cwd and vim.fn.isdirectory(saved_cwd) == 1 then
      pcall(vim.cmd, "cd " .. vim.fn.fnameescape(saved_cwd))
    end
    require("codediff.ui.lifecycle").cleanup_all()
    if repo then
      repo.cleanup()
    end
    while vim.fn.tabpagenr("$") > 1 do
      vim.cmd("tabclose!")
    end
  end)

  it("compares against the merge base, not the branch tip", function()
    vim.cmd("cd " .. vim.fn.fnameescape(repo.dir))
    vim.cmd("edit " .. repo.path("f.txt"))
    vim.cmd("CodeDiff file feature...main")

    local lifecycle = require("codediff.ui.lifecycle")
    local tabpage
    assert.is_true(
      vim.wait(15000, function()
        for _, tp in ipairs(vim.api.nvim_list_tabpages()) do
          local s = lifecycle.get_session(tp)
          if s and s.original_bufnr and vim.api.nvim_buf_is_valid(s.original_bufnr) then
            local left = table.concat(vim.api.nvim_buf_get_lines(s.original_bufnr, 0, -1, false), "\n")
            if #vim.trim(left) > 0 then
              tabpage = tp
              return true
            end
          end
        end
        return false
      end, 50),
      "A...B should open a diff"
    )

    local session = lifecycle.get_session(tabpage)
    local left = table.concat(vim.api.nvim_buf_get_lines(session.original_bufnr, 0, -1, false), "\n")

    -- The merge base is the commit both branches came from.
    h.assert_contains(left, "base", "left side should be the merge base")
    assert.is_nil(left:find("FEATURE", 1, true), "left side must not be feature's tip")
  end)
end)

describe("CodeDiff merge", function()
  local repo, saved_cwd

  before_each(function()
    saved_cwd = vim.fn.getcwd()
    repo = h.create_temp_git_repo()
    repo.write_file("conf.txt", { "base1", "base2", "base3" })
    repo.git("add -A")
    repo.git("commit -qm base")
    repo.git("checkout -qb feature")
    repo.write_file("conf.txt", { "FEATURE1", "base2", "base3" })
    repo.git("commit -qam feature")
    repo.git("checkout -q main")
    repo.write_file("conf.txt", { "MAIN1", "base2", "base3" })
    repo.git("commit -qam main")
    local out = repo.git("merge feature --no-edit")
    assert.is_true(out:find("CONFLICT", 1, true) ~= nil, "merge must conflict")
  end)

  after_each(function()
    if saved_cwd and vim.fn.isdirectory(saved_cwd) == 1 then
      pcall(vim.cmd, "cd " .. vim.fn.fnameescape(saved_cwd))
    end
    require("codediff.ui.lifecycle").cleanup_all()
    if repo then
      repo.cleanup()
    end
    while vim.fn.tabpagenr("$") > 1 do
      vim.cmd("tabclose!")
    end
  end)

  it("opens the three-way merge view with a result pane", function()
    vim.cmd("cd " .. vim.fn.fnameescape(repo.dir))
    vim.cmd("CodeDiff merge conf.txt")

    local lifecycle = require("codediff.ui.lifecycle")
    local tabpage
    assert.is_true(
      vim.wait(15000, function()
        for _, tp in ipairs(vim.api.nvim_list_tabpages()) do
          local s = lifecycle.get_session(tp)
          if s and s.result_win and vim.api.nvim_win_is_valid(s.result_win) then
            tabpage = tp
            return true
          end
        end
        return false
      end, 50),
      ":CodeDiff merge should open a result pane"
    )

    local session = lifecycle.get_session(tabpage)
    assert.is_true(session.merge == true, "session should be a merge view")
    assert.not_equal(session.original_win, session.modified_win, "OURS and THEIRS need their own windows")

    local ours = table.concat(vim.api.nvim_buf_get_lines(vim.api.nvim_win_get_buf(session.original_win), 0, -1, false), "\n")
    local theirs = table.concat(vim.api.nvim_buf_get_lines(vim.api.nvim_win_get_buf(session.modified_win), 0, -1, false), "\n")
    assert.is_true(
      (ours:find("MAIN1", 1, true) ~= nil and theirs:find("FEATURE1", 1, true) ~= nil) or (ours:find("FEATURE1", 1, true) ~= nil and theirs:find("MAIN1", 1, true) ~= nil),
      "the two panes should hold the two sides of the conflict"
    )
  end)

  it("saves the Result with :w from either input pane", function()
    vim.cmd("cd " .. vim.fn.fnameescape(repo.dir))
    vim.cmd("CodeDiff merge conf.txt")
    local lifecycle = require("codediff.ui.lifecycle")
    local session
    assert.is_true(vim.wait(15000, function()
      for _, tp in ipairs(vim.api.nvim_list_tabpages()) do
        local s = lifecycle.get_session(tp)
        if s and s.result_win and vim.api.nvim_win_is_valid(s.result_win) then
          session = s
          return true
        end
      end
      return false
    end, 50))

    for _, win in ipairs({ session.original_win, session.modified_win }) do
      vim.api.nvim_buf_set_lines(session.result_bufnr, 0, 1, false, { "SAVED from " .. win })
      vim.api.nvim_set_current_win(win)
      local ok, err = pcall(vim.cmd, "write")
      assert.is_true(ok, tostring(err))
      assert.equals("SAVED from " .. win, vim.fn.readfile(repo.path("conf.txt"))[1])
      assert.is_false(vim.bo[session.result_bufnr].modified)
      -- The input itself stays uneditable.
      assert.is_false(vim.bo[vim.api.nvim_win_get_buf(win)].modifiable)
    end
  end)
end)

describe("CodeDiff merge <base> <left> <right> <output>", function()
  local lifecycle = require("codediff.ui.lifecycle")
  local conflict = require("codediff.ui.conflict")
  local markers = require("codediff.core.jj.markers")
  local dir, files

  -- Line 2 conflicts; line 5 changed on the right only and merges cleanly.
  local BASE = { "a", "b", "c", "d", "e" }
  local LEFT = { "a", "B-left", "c", "d", "e" }
  local RIGHT = { "a", "B-right", "c", "d", "E-right" }

  local function open(command)
    vim.cmd(command)
    local tabpage
    assert.is_true(
      vim.wait(15000, function()
        for _, tp in ipairs(vim.api.nvim_list_tabpages()) do
          local s = lifecycle.get_session(tp)
          if s and s.merge_files and s.result_win and vim.api.nvim_win_is_valid(s.result_win) then
            tabpage = tp
            return true
          end
        end
        return false
      end, 20),
      command .. " should open a result pane"
    )
    return tabpage, lifecycle.get_session(tabpage)
  end

  --- Close the view with the given confirm() answer; return the exit command.
  local function close_with(tabpage, answer)
    local original_cmd, original_confirm = vim.cmd, vim.fn.confirm
    local exited
    vim.fn.confirm = function()
      return answer
    end
    vim.cmd = function(command)
      if command == "qall" or (type(command) == "string" and command:match("^cquit")) then
        exited = command
        return
      end
      return original_cmd(command)
    end
    local ok, err = pcall(lifecycle.close, tabpage)
    vim.cmd, vim.fn.confirm = original_cmd, original_confirm
    assert.is_true(ok, tostring(err))
    return exited
  end

  before_each(function()
    dir = h.create_temp_dir()
    files = {
      base = dir .. "/base_conf.lua",
      left = dir .. "/left_conf.lua",
      right = dir .. "/right_conf.lua",
      output = dir .. "/output_conf.lua",
    }
    vim.fn.writefile(BASE, files.base)
    vim.fn.writefile(LEFT, files.left)
    vim.fn.writefile(RIGHT, files.right)
    vim.fn.writefile({}, files.output)
  end)

  after_each(function()
    lifecycle.cleanup_all()
    pcall(vim.api.nvim_del_augroup_by_name, "CodeDiffMergeExit")
    while vim.fn.tabpagenr("$") > 1 do
      vim.cmd("tabclose!")
    end
    for _, name in pairs(files) do
      local buf = vim.fn.bufnr(name)
      if buf > 0 then
        pcall(vim.api.nvim_buf_delete, buf, { force = true })
      end
    end
    vim.fn.delete(dir, "rf")
  end)

  local function command(extra)
    return string.format("CodeDiff %smerge %s %s %s %s", extra or "", files.base, files.left, files.right, files.output)
  end

  it("merges the files into the output, leaving the inputs alone", function()
    local _, session = open(command("") .. " --path src/conf.txt")

    -- jj's $left is ours, shown on the right like Git's ours by default.
    assert.are.same(RIGHT, vim.api.nvim_buf_get_lines(session.original_bufnr, 0, -1, false))
    assert.are.same(LEFT, vim.api.nvim_buf_get_lines(session.modified_bufnr, 0, -1, false))
    assert.equals(vim.fn.resolve(files.output), vim.fn.resolve(vim.api.nvim_buf_get_name(session.result_bufnr)))
    -- The clean change is merged; the conflict keeps the base for now.
    assert.are.same({ "a", "b", "c", "d", "E-right" }, vim.api.nvim_buf_get_lines(session.result_bufnr, 0, -1, false))
    assert.equals(1, #require("codediff.ui.conflict.finish").unresolved_blocks(session))

    assert.is_false(vim.bo[session.original_bufnr].modifiable)
    assert.is_false(vim.bo[session.modified_bufnr].modifiable)
    assert.equals(" Theirs (Incoming)", vim.wo[session.original_win].winbar)
    assert.equals(" Ours (Current)", vim.wo[session.modified_win].winbar)
    assert.equals(" Result: src/conf.txt", vim.wo[session.result_win].winbar)
    -- --path decides the filetype, not the temporary file's name.
    assert.equals("text", vim.bo[session.result_bufnr].filetype)
    -- The panes are named after the file, so tab labels read conf.txt.
    assert.is_truthy(vim.api.nvim_buf_get_name(session.original_bufnr):match("/right/conf%.txt$"))
    assert.is_truthy(vim.api.nvim_buf_get_name(session.modified_bufnr):match("/left/conf%.txt$"))
    assert.equals("conf.txt", vim.fn.fnamemodify(vim.fn.bufname(vim.fn.tabpagebuflist()[vim.fn.tabpagewinnr(vim.fn.tabpagenr())]), ":t"))
    -- No Git index, so no hunk staging.
    assert.equals("", vim.fn.maparg("<leader>hs", "n"))
  end)

  it("follows conflict_ours_position like the Git flow", function()
    local config = require("codediff.config")
    local saved = config.options.diff.conflict_ours_position
    config.options.diff.conflict_ours_position = "left"
    local ok, err = pcall(function()
      local _, session = open(command(""))
      assert.are.same(LEFT, vim.api.nvim_buf_get_lines(session.original_bufnr, 0, -1, false))
      assert.equals(" Ours (Current)", vim.wo[session.original_win].winbar)
      assert.equals(" Theirs (Incoming)", vim.wo[session.modified_win].winbar)
      -- Markers still list ours first, wherever it is shown.
      local lines = require("codediff.ui.conflict.finish").result_with_markers(session)
      assert.are.same({ "a", "B-left", "c", "d", "E-right" }, assert(markers.split(lines)).left)
    end)
    config.options.diff.conflict_ours_position = saved
    assert.is_true(ok, tostring(err))
  end)

  it("exits 0 once every conflict is resolved and saved", function()
    local tabpage, session = open(command("--exit-on-close "))
    conflict.accept_all_incoming(tabpage)
    -- :w in an input pane saves the Result.
    vim.api.nvim_set_current_win(session.original_win)
    vim.cmd("silent write")
    assert.is_false(vim.bo[session.result_bufnr].modified)

    assert.equals("qall", close_with(tabpage, 3))
    -- Incoming is theirs: jj's $right.
    assert.are.same({ "a", "B-right", "c", "d", "E-right" }, vim.fn.readfile(files.output))
    assert.are.same(LEFT, vim.fn.readfile(files.left))
    assert.are.same(RIGHT, vim.fn.readfile(files.right))
  end)

  it("saves on close when the resolved result is unsaved", function()
    local tabpage = open(command("--exit-on-close "))
    conflict.accept_all_current(tabpage)

    assert.equals("qall", close_with(tabpage, 1))
    -- Current is ours: jj's $left.
    assert.are.same({ "a", "B-left", "c", "d", "E-right" }, vim.fn.readfile(files.output))
  end)

  it("writes jj-parseable markers and exits 1 for unresolved conflicts", function()
    local tabpage = open(command("--exit-on-close ") .. " --marker-length 9")

    assert.equals("cquit 1", close_with(tabpage, 1))
    local output = vim.fn.readfile(files.output)
    local versions = assert(markers.split(output, 9))
    assert.are.same(BASE[2], versions.base[2])
    assert.are.same({ "a", "B-left", "c", "d", "E-right" }, versions.left)
    assert.are.same({ "a", "B-right", "c", "d", "E-right" }, versions.right)
  end)

  it("exits 2 without writing when the merge is cancelled", function()
    local tabpage = open(command("--exit-on-close "))

    assert.equals("cquit 2", close_with(tabpage, 2))
    assert.are.same({}, vim.fn.readfile(files.output))
  end)

  it("stays open when closing is backed out of", function()
    local tabpage = open(command("--exit-on-close "))

    assert.is_nil(close_with(tabpage, 3))
    assert.is_not_nil(lifecycle.get_session(tabpage))
  end)

  it("never reports success when Neovim is left another way", function()
    local finish = require("codediff.ui.conflict.finish")
    local tabpage, session = open(command("--exit-on-close "))
    -- Unresolved.
    assert.equals(2, finish.leave_code(session))
    conflict.accept_all_incoming(tabpage)
    -- Resolved but unsaved.
    assert.equals(2, finish.leave_code(session))
    vim.api.nvim_buf_call(session.result_bufnr, function()
      vim.cmd("silent write")
    end)
    assert.equals(0, finish.leave_code(session))
  end)

  it("takes its paths from Neovim's argument list with --argv", function()
    vim.cmd("args " .. table.concat({ files.base, files.left, files.right, files.output, "src/conf.txt" }, " "))
    local _, session = open("CodeDiff merge --argv")

    assert.are.same(LEFT, vim.api.nvim_buf_get_lines(session.modified_bufnr, 0, -1, false))
    assert.equals(" Result: src/conf.txt", vim.wo[session.result_win].winbar)
    assert.is_true(vim.wait(2000, function()
      return vim.fn.argc() == 0
    end, 10), "--argv should clear the argument list")
  end)

  it("rejects a missing input", function()
    vim.fn.delete(files.right)
    local notified
    local original_notify = vim.notify
    vim.notify = function(msg)
      notified = msg
    end
    vim.cmd(command(""))
    vim.notify = original_notify

    assert.is_truthy(notified and notified:find("Merge right not found", 1, true), notified)
    assert.equals(1, vim.fn.tabpagenr("$"))
  end)
end)

describe("CodeDiff merge <file> in a jj workspace", function()
  local lifecycle = require("codediff.ui.lifecycle")
  local conflict = require("codediff.ui.conflict")
  local markers = require("codediff.core.jj.markers")
  local dir, saved_cwd

  -- jj 0.46 output for a two-sided conflict in its default marker style. The
  -- second conflict lists the right side's diff after the left snapshot.
  local MATERIALIZED = {
    "one",
    "<<<<<<< conflict 1 of 2",
    '%%%%%%% diff from: kpzvqswp 2bd57ec4 "base"',
    '\\\\\\\\\\\\\\        to: qwkuoztw 8c39d724 "left"',
    "-two",
    "+TWO-left",
    '+++++++ uxsyvosz 949ee7cb "right"',
    "TWO-right",
    ">>>>>>> conflict 1 of 2 ends",
    "three",
    "four",
    "<<<<<<< conflict 2 of 2",
    '+++++++ qwkuoztw 8c39d724 "left"',
    "FIVE-left",
    '%%%%%%% diff from: kpzvqswp 2bd57ec4 "base"',
    '\\\\\\\\\\\\\\        to: uxsyvosz 949ee7cb "right"',
    " five",
    "+six",
    ">>>>>>> conflict 2 of 2 ends",
  }

  local function open_session()
    local tabpage
    assert.is_true(
      vim.wait(15000, function()
        for _, tp in ipairs(vim.api.nvim_list_tabpages()) do
          local s = lifecycle.get_session(tp)
          if s and s.merge and s.result_win and vim.api.nvim_win_is_valid(s.result_win) then
            tabpage = tp
            return true
          end
        end
        return false
      end, 20),
      ":CodeDiff merge should open a result pane"
    )
    return tabpage, lifecycle.get_session(tabpage)
  end

  local function save(session)
    vim.api.nvim_buf_call(session.result_bufnr, function()
      vim.cmd("silent write")
    end)
  end

  before_each(function()
    saved_cwd = vim.fn.getcwd()
    dir = vim.fn.resolve(h.create_temp_dir())
    vim.fn.mkdir(dir .. "/.jj", "p")
    vim.fn.mkdir(dir .. "/src", "p")
    vim.fn.writefile(MATERIALIZED, dir .. "/src/f.txt")
    vim.cmd("cd " .. vim.fn.fnameescape(dir))
  end)

  after_each(function()
    lifecycle.cleanup_all()
    while vim.fn.tabpagenr("$") > 1 do
      vim.cmd("tabclose!")
    end
    local buf = vim.fn.bufnr(dir .. "/src/f.txt")
    if buf > 0 then
      pcall(vim.api.nvim_buf_delete, buf, { force = true })
    end
    vim.cmd("cd " .. vim.fn.fnameescape(saved_cwd))
    vim.fn.delete(dir, "rf")
  end)

  it("rebuilds the sides from the markers, without Git", function()
    vim.cmd("CodeDiff merge src/f.txt")
    local _, session = open_session()

    assert.is_true(session.merge_files.working_copy)
    -- The first side is ours (right pane by default), the second theirs.
    assert.are.same({ "one", "TWO-left", "three", "four", "FIVE-left" }, vim.api.nvim_buf_get_lines(session.modified_bufnr, 0, -1, false))
    assert.are.same({ "one", "TWO-right", "three", "four", "five", "six" }, vim.api.nvim_buf_get_lines(session.original_bufnr, 0, -1, false))
    assert.equals(dir .. "/src/f.txt", vim.fn.resolve(vim.api.nvim_buf_get_name(session.result_bufnr)))
    assert.equals(" Result: src/f.txt", vim.wo[session.result_win].winbar)
    assert.equals(2, #require("codediff.ui.conflict.finish").unresolved_blocks(session))
  end)

  it("saves unresolved conflicts as markers jj reads back", function()
    vim.cmd("CodeDiff merge src/f.txt")
    local tabpage, session = open_session()

    -- Keep ours for the first conflict, and save from that input pane: the
    -- Result's jj save handler still writes the markers.
    vim.api.nvim_set_current_win(session.modified_win)
    vim.api.nvim_win_set_cursor(session.modified_win, { 2, 0 })
    conflict.accept_current(tabpage)
    vim.cmd("silent write")

    assert.is_false(vim.bo[session.result_bufnr].modified)
    local versions = assert(markers.split(vim.fn.readfile(dir .. "/src/f.txt")))
    assert.are.same({ "one", "TWO-left", "three", "four", "five" }, versions.base)
    assert.are.same({ "one", "TWO-left", "three", "four", "FIVE-left" }, versions.left)
    assert.are.same({ "one", "TWO-left", "three", "four", "five", "six" }, versions.right)
    -- The pane itself still shows the base for the open conflict.
    assert.are.same({ "one", "TWO-left", "three", "four", "five" }, vim.api.nvim_buf_get_lines(session.result_bufnr, 0, -1, false))

    -- Take theirs for the rest.
    conflict.accept_all_incoming(tabpage)
    save(session)
    assert.are.same({ "one", "TWO-left", "three", "four", "five", "six" }, vim.fn.readfile(dir .. "/src/f.txt"))
  end)
end)

describe("CodeDiff merge <file> in a colocated jj workspace", function()
  local lifecycle = require("codediff.ui.lifecycle")
  local markers = require("codediff.core.jj.markers")
  local repo, saved_cwd

  before_each(function()
    saved_cwd = vim.fn.getcwd()
    repo = h.create_temp_git_repo()
    repo.write_file("conf.txt", { "base1", "base2", "base3" })
    repo.git("add -A")
    repo.git("commit -qm base")
    repo.git("checkout -qb feature")
    repo.write_file("conf.txt", { "FEATURE1", "base2", "base3" })
    repo.git("commit -qam feature")
    repo.git("checkout -q main")
    repo.write_file("conf.txt", { "MAIN1", "base2", "base3" })
    repo.git("commit -qam main")
    repo.git("merge feature --no-edit")
    vim.fn.mkdir(repo.dir .. "/.jj", "p")
  end)

  after_each(function()
    pcall(vim.cmd, "cd " .. vim.fn.fnameescape(saved_cwd))
    lifecycle.cleanup_all()
    local buf = vim.fn.bufnr(repo.path("conf.txt"))
    if buf > 0 then
      pcall(vim.api.nvim_buf_delete, buf, { force = true })
    end
    repo.cleanup()
    while vim.fn.tabpagenr("$") > 1 do
      vim.cmd("tabclose!")
    end
  end)

  it("reads Git's stages for Git's markers, and saves jj markers in jj's side order", function()
    vim.cmd("cd " .. vim.fn.fnameescape(repo.dir))
    vim.cmd("CodeDiff merge conf.txt")
    local session
    assert.is_true(vim.wait(15000, function()
      for _, tp in ipairs(vim.api.nvim_list_tabpages()) do
        local s = lifecycle.get_session(tp)
        if s and s.merge and s.result_win and vim.api.nvim_win_is_valid(s.result_win) then
          session = s
          return true
        end
      end
      return false
    end, 20))
    assert.is_nil(session.merge_files)

    vim.api.nvim_buf_call(session.result_bufnr, function()
      vim.cmd("silent write")
    end)
    local versions = assert(markers.split(vim.fn.readfile(repo.path("conf.txt"))))
    -- jj fills stage :2 with the conflict's first side, so it is written first.
    assert.are.same({ "MAIN1", "base2", "base3" }, versions.left)
    assert.are.same({ "base1", "base2", "base3" }, versions.base)
    assert.are.same({ "FEATURE1", "base2", "base3" }, versions.right)
  end)
end)
