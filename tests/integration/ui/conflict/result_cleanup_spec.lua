-- Regression: the Result pane holds the user's real file, which stays loaded
-- after the conflict view moves to another file or closes. Its diff
-- highlights and conflict tracking used to stay behind on that buffer.

local h = require("tests.support")
local path = require("codediff.core.path")

describe("conflict Result buffer cleanup", function()
  local repo
  local tabpage

  local function conflict_config(name)
    return {
      git_root = repo.dir,
      original = path.make_ref(name, repo.dir),
      modified = path.make_ref(name, repo.dir),
      original_revision = ":3",
      modified_revision = ":2",
      conflict = true,
    }
  end

  local function session()
    return require("codediff.ui.lifecycle").get_session(tabpage)
  end

  local function result_is(name)
    return vim.wait(15000, function()
      local s = session()
      return s and s.result_bufnr and s.conflict_blocks and vim.api.nvim_buf_get_name(s.result_bufnr):sub(-#name) == name or false
    end, 50)
  end

  -- Extmarks left on `bufnr` by codediff's namespaces.
  local function codediff_marks(bufnr)
    local names = {}
    for name, id in pairs(vim.api.nvim_get_namespaces()) do
      names[id] = name
    end
    local left = {}
    for _, mark in ipairs(vim.api.nvim_buf_get_extmarks(bufnr, -1, 0, -1, { details = true })) do
      local ns = names[mark[4].ns_id] or ""
      if ns:find("^codediff") then
        left[ns] = (left[ns] or 0) + 1
      end
    end
    return left
  end

  -- Open a.txt's conflict, take one side throughout, and save it.
  local function open_and_resolve_a()
    vim.cmd("edit " .. repo.dir .. "/a.txt")
    local ready = false
    require("codediff.ui.view").create(conflict_config("a.txt"), "", function()
      ready = true
    end)
    assert.is_true(vim.wait(15000, function()
      return ready
    end, 50))
    tabpage = vim.api.nvim_get_current_tabpage()
    assert.is_true(result_is("a.txt"), "a.txt should be the Result")
    require("codediff.ui.conflict").accept_all_current(tabpage)
    local buf = session().result_bufnr
    vim.api.nvim_buf_call(buf, function()
      vim.cmd("silent write")
    end)
    assert.is_true(
      vim.wait(5000, function()
        return codediff_marks(buf)["codediff-highlight"] ~= nil
      end, 50),
      "the resolved Result should be highlighted"
    )
    return buf
  end

  before_each(function()
    h.ensure_plugin_loaded()
    tabpage = nil
    repo = h.create_temp_git_repo()
    repo.write_file("a.txt", { "a1", "a2", "a3" })
    repo.write_file("b.txt", { "b1", "b2", "b3" })
    repo.git("add -A")
    repo.git("commit -m base")
    repo.git("checkout -b feature")
    repo.write_file("a.txt", { "A-FEATURE", "a2", "a3" })
    repo.write_file("b.txt", { "B-FEATURE", "b2", "b3" })
    repo.git("commit -am feature")
    repo.git("checkout main")
    repo.write_file("a.txt", { "A-MAIN", "a2", "a3" })
    repo.write_file("b.txt", { "B-MAIN", "b2", "b3" })
    repo.git("commit -am main")
    assert.is_truthy(repo.git("merge feature --no-edit"):find("CONFLICT", 1, true))
  end)

  after_each(function()
    while vim.fn.tabpagenr("$") > 1 do
      vim.cmd("tabclose!")
    end
    if repo then
      repo.cleanup()
      repo = nil
    end
  end)

  it("clears the previous Result when the view moves to another conflict", function()
    local a = open_and_resolve_a()
    require("codediff.ui.view").update(tabpage, conflict_config("b.txt"), false)
    assert.is_true(result_is("b.txt"), "b.txt should become the Result")
    assert.are.same({}, codediff_marks(a))
  end)

  it("clears the Result when the view closes", function()
    local a = open_and_resolve_a()
    assert.is_true(require("codediff.ui.lifecycle").close(tabpage))
    assert.is_true(vim.api.nvim_buf_is_valid(a))
    assert.are.same({}, codediff_marks(a))
  end)
end)
