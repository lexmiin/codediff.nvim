-- Revision arguments in a colocated jj workspace resolve as jj revsets first,
-- then as Git revisions.
local git = require("codediff.core.git")
local repositories = require("tests.support.repository")

local GIT_EMPTY_TREE_SHA = "4b825dc642cb6eb9a060e54bf8d69288fbee4904"

local function await(start)
  local result
  start(function(...)
    result = { n = select("#", ...), ... }
  end)
  assert.is_true(
    vim.wait(10000, function()
      return result ~= nil
    end, 20),
    "callback did not complete"
  )
  return unpack(result, 1, result.n)
end

local function resolve(revision, dir)
  return await(function(done)
    git.resolve_revision(revision, dir, done)
  end)
end

describe("jj revset resolution", function()
  local repo, config_dir, saved_config

  local function jj(args)
    local argv = { "jj", "--no-pager", "--color=never" }
    vim.list_extend(argv, args)
    local result = vim.system(argv, { cwd = repo.dir, text = true }):wait()
    assert.equals(0, result.code, table.concat(argv, " ") .. "\n" .. (result.stderr or ""))
    return vim.trim(result.stdout or "")
  end

  before_each(function()
    if vim.fn.executable("jj") ~= 1 then
      return
    end
    -- Keep the user's jj config (revset aliases, signing) out of the fixture.
    config_dir = vim.fn.tempname()
    vim.fn.mkdir(config_dir, "p")
    vim.fn.writefile({ "[user]", 'name = "Test"', 'email = "test@test.com"' }, config_dir .. "/config.toml")
    saved_config = vim.env.JJ_CONFIG
    vim.env.JJ_CONFIG = config_dir .. "/config.toml"

    repo = repositories.new({ worktree = false })
    jj({ "git", "init", "--colocate" })
    repo.write_file("a.txt", { "one" })
    jj({ "commit", "-m", "second" })
    jj({ "bookmark", "set", "main", "-r", "@-" })
  end)

  after_each(function()
    if repo then
      repo.cleanup()
      repo = nil
    end
    if config_dir then
      vim.fn.delete(config_dir, "rf")
      config_dir = nil
    end
    vim.env.JJ_CONFIG = saved_config
  end)

  local function skip_without_jj()
    if vim.fn.executable("jj") ~= 1 then
      pending("jj is not installed")
      return true
    end
    return false
  end

  it("resolves @- to the commit Git calls HEAD", function()
    if skip_without_jj() then
      return
    end
    local head = vim.trim(repo.command({ "rev-parse", "HEAD" }))
    local err, hash = resolve("@-", repo.dir)
    assert.is_nil(err)
    assert.equals(head, hash)
  end)

  it("resolves @ to jj's working-copy commit, not Git's HEAD", function()
    if skip_without_jj() then
      return
    end
    local err, hash = resolve("@", repo.dir)
    assert.is_nil(err)
    assert.equals(jj({ "log", "--no-graph", "-r", "@", "-T", "commit_id" }), hash)
    assert.are_not.equal(vim.trim(repo.command({ "rev-parse", "HEAD" })), hash)
  end)

  it("resolves a change ID", function()
    if skip_without_jj() then
      return
    end
    local change = jj({ "log", "--no-graph", "-r", "@-", "-T", "change_id.short()" })
    local err, hash = resolve(change, repo.dir)
    assert.is_nil(err)
    assert.equals(vim.trim(repo.command({ "rev-parse", "HEAD" })), hash)
  end)

  it("resolves root() to the empty tree", function()
    if skip_without_jj() then
      return
    end
    local err, hash = resolve("root()", repo.dir)
    assert.is_nil(err)
    assert.equals(GIT_EMPTY_TREE_SHA, hash)
  end)

  it("rejects a revset naming several commits", function()
    if skip_without_jj() then
      return
    end
    local err, hash = resolve("::@", repo.dir)
    assert.is_nil(hash)
    assert.is_truthy(err:find("more than one commit", 1, true))
  end)

  it("falls back to Git for Git-only syntax", function()
    if skip_without_jj() then
      return
    end
    local parent = vim.trim(repo.command({ "rev-parse", "HEAD~1" }))
    local err, hash = resolve("main~1", repo.dir)
    assert.is_nil(err)
    assert.equals(parent, hash)
    err, hash = resolve("HEAD", repo.dir)
    assert.is_nil(err)
    assert.equals(vim.trim(repo.command({ "rev-parse", "HEAD" })), hash)
  end)

  it("reports both tools' errors for an unknown revision", function()
    if skip_without_jj() then
      return
    end
    local err, hash = resolve("no-such-rev", repo.dir)
    assert.is_nil(hash)
    assert.is_truthy(err:find("Invalid revision 'no-such-rev'", 1, true))
    assert.is_truthy(err:find("\njj: ", 1, true))
  end)

  it("computes a merge base from jj revsets", function()
    if skip_without_jj() then
      return
    end
    local err, hash = await(function(done)
      git.get_merge_base("@-", "@", repo.dir, done)
    end)
    assert.is_nil(err)
    assert.equals(vim.trim(repo.command({ "rev-parse", "HEAD" })), hash)
  end)

  local function change(revision)
    return await(function(done)
      git.resolve_change(revision, repo.dir, done)
    end)
  end

  local function changed_files(base, target)
    return vim.split(vim.trim(repo.command({ "diff", "--name-only", base, target })), "\n", { trimempty = true })
  end

  it("resolves a change to its parent and itself, like jj diff -r", function()
    if skip_without_jj() then
      return
    end
    local err, result = change("@-")
    assert.is_nil(err)
    assert.equals(vim.trim(repo.command({ "rev-parse", "HEAD" })), result.target)
    assert.equals(vim.trim(repo.command({ "rev-parse", "HEAD~1" })), result.base)
    assert.is_false(result.working_copy)
    assert.same({ "a.txt" }, changed_files(result.base, result.target))
  end)

  it("marks the working-copy commit so the diff can end at the files on disk", function()
    if skip_without_jj() then
      return
    end
    local err, result = change("@")
    assert.is_nil(err)
    assert.is_true(result.working_copy)
    assert.equals(vim.trim(repo.command({ "rev-parse", "HEAD" })), result.base)
  end)

  it("compares a commit without parents with the empty tree", function()
    if skip_without_jj() then
      return
    end
    local err, result = change("main-")
    assert.is_nil(err)
    assert.equals(GIT_EMPTY_TREE_SHA, result.base)
  end)

  it("rejects the root commit, which has no changes", function()
    if skip_without_jj() then
      return
    end
    local err, result = change("root()")
    assert.is_nil(result)
    assert.is_truthy(err:find("root commit", 1, true))
  end)

  it("compares a merge with its parents merged, as jj does", function()
    if skip_without_jj() then
      return
    end
    -- Two siblings on main, each adding a file, merged with a third file.
    jj({ "new", "main", "-m", "left" })
    repo.write_file("left.txt", { "left" })
    jj({ "new", "main", "-m", "right" })
    repo.write_file("right.txt", { "right" })
    jj({ "new", 'description(exact:"left\n")', 'description(exact:"right\n")', "-m", "merge" })
    repo.write_file("merged.txt", { "merged" })
    jj({ "new" })

    local err, result = change("@-")
    assert.is_nil(err)
    assert.same({ "merged.txt" }, changed_files(result.base, result.target))
  end)

  it("resolves a range to its combined diff, like jj diff -r main..@", function()
    if skip_without_jj() then
      return
    end
    jj({ "new", "-m", "b" })
    repo.write_file("b.txt", { "b" })
    jj({ "new", "-m", "c" })
    repo.write_file("c.txt", { "c" })
    jj({ "new" })

    local err, result = change("main..@-")
    assert.is_nil(err)
    assert.equals(jj({ "log", "--no-graph", "-r", "main", "-T", "commit_id" }), result.base)
    assert.equals(jj({ "log", "--no-graph", "-r", "@-", "-T", "commit_id" }), result.target)
    assert.is_false(result.working_copy)
    assert.same({ "b.txt", "c.txt" }, changed_files(result.base, result.target))
  end)

  it("ends a range at the files on disk when it ends at @", function()
    if skip_without_jj() then
      return
    end
    jj({ "new", "-m", "b" })
    repo.write_file("b.txt", { "b" })
    jj({ "new" })

    local err, result = change("main..@")
    assert.is_nil(err)
    assert.is_true(result.working_copy)
    assert.equals(jj({ "log", "--no-graph", "-r", "main", "-T", "commit_id" }), result.base)
  end)

  it("compares a range from the root with the empty tree", function()
    if skip_without_jj() then
      return
    end
    local err, result = change("::main")
    assert.is_nil(err)
    assert.equals(GIT_EMPTY_TREE_SHA, result.base)
    assert.same({ "a.txt" }, changed_files(result.base, result.target))
  end)

  it("rejects a range with gaps, as jj does", function()
    if skip_without_jj() then
      return
    end
    jj({ "new", "-m", "b" })
    repo.write_file("b.txt", { "b" })
    jj({ "new", "-m", "c" })
    repo.write_file("c.txt", { "c" })

    local err, result = change("main | @")
    assert.is_nil(result)
    assert.is_truthy(err:find("gaps", 1, true))
  end)

  it("offers @ and @- as completion candidates", function()
    if skip_without_jj() then
      return
    end
    local candidates = git.get_rev_candidates(repo.dir)
    assert.is_true(vim.tbl_contains(candidates, "@"))
    assert.is_true(vim.tbl_contains(candidates, "@-"))
  end)
end)
