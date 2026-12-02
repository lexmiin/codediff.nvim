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

  it("offers @ and @- as completion candidates", function()
    if skip_without_jj() then
      return
    end
    local candidates = git.get_rev_candidates(repo.dir)
    assert.is_true(vim.tbl_contains(candidates, "@"))
    assert.is_true(vim.tbl_contains(candidates, "@-"))
  end)
end)
