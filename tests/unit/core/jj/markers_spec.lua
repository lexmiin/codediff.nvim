-- Jujutsu conflict marker parsing and rendering. The fixtures are jj 0.46
-- output for one repository in each ui.conflict-marker-style, plus the labels
-- older jj versions wrote.
local markers = require("codediff.core.jj.markers")

local DIFF_STYLE = {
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

local SNAPSHOT_STYLE = {
  "one",
  "<<<<<<< conflict 1 of 2",
  '+++++++ ryxnrzpp 76e56ae4 "left"',
  "TWO-left",
  '------- mnzwqmqy 34a9bf77 "base"',
  "two",
  '+++++++ yokozsrp e8ff5885 "right"',
  "TWO-right",
  ">>>>>>> conflict 1 of 2 ends",
  "three",
  "four",
  "<<<<<<< conflict 2 of 2",
  '+++++++ ryxnrzpp 76e56ae4 "left"',
  "FIVE-left",
  '------- mnzwqmqy 34a9bf77 "base"',
  "five",
  '+++++++ yokozsrp e8ff5885 "right"',
  "five",
  "six",
  ">>>>>>> conflict 2 of 2 ends",
}

local GIT_STYLE = {
  "one",
  '<<<<<<< ryxnrzpp 76e56ae4 "left"',
  "TWO-left",
  '||||||| mnzwqmqy 34a9bf77 "base"',
  "two",
  "=======",
  "TWO-right",
  '>>>>>>> yokozsrp e8ff5885 "right"',
  "three",
  "four",
  '<<<<<<< ryxnrzpp 76e56ae4 "left"',
  "FIVE-left",
  '||||||| mnzwqmqy 34a9bf77 "base"',
  "five",
  "=======",
  "five",
  "six",
  '>>>>>>> yokozsrp e8ff5885 "right"',
}

local EXPECTED = {
  base = { "one", "two", "three", "four", "five" },
  left = { "one", "TWO-left", "three", "four", "FIVE-left" },
  right = { "one", "TWO-right", "three", "four", "five", "six" },
}

describe("jj conflict markers", function()
  for name, lines in pairs({ diff = DIFF_STYLE, snapshot = SNAPSHOT_STYLE, git = GIT_STYLE }) do
    it("splits the " .. name .. " style into base, left and right", function()
      local versions, err = markers.split(lines)
      assert.is_nil(err)
      assert.are.same(EXPECTED, versions)
    end)
  end

  it("keeps jj's side order whichever section comes first", function()
    local regions = assert(markers.parse(DIFF_STYLE))
    assert.equals(2, #regions)
    -- Diff section first: it is side 1.
    assert.are.same({ { "TWO-left" }, { "TWO-right" } }, regions[1].sides)
    -- Snapshot first: it is side 1, and the diff is side 2.
    assert.are.same({ { "FIVE-left" }, { "five", "six" } }, regions[2].sides)
    assert.are.same({ { "five" } }, regions[2].bases)
    assert.equals(2, regions[1].start_line)
    assert.equals(9, regions[1].end_line)
  end)

  it("reads the section labels of older jj versions", function()
    local regions = assert(markers.parse({
      "<<<<<<< Conflict 1 of 1",
      "%%%%%%% Changes from base to side #1",
      " apple",
      "-grape",
      "+grapefruit",
      "+++++++ Contents of side #2",
      "APPLE",
      ">>>>>>> Conflict 1 of 1 ends",
    }))
    assert.are.same({ { "apple", "grapefruit" }, { "APPLE" } }, regions[1].sides)
    assert.are.same({ { "apple", "grape" } }, regions[1].bases)
  end)

  it("accepts a blank context line stripped of its leading space", function()
    local regions = assert(markers.parse({
      "<<<<<<<",
      "%%%%%%%",
      "",
      "-a",
      "+b",
      "+++++++",
      "c",
      ">>>>>>>",
    }))
    assert.are.same({ { "", "b" }, { "c" } }, regions[1].sides)
    assert.are.same({ { "", "a" } }, regions[1].bases)
  end)

  it("parses more than two sides but refuses to split them", function()
    local lines = {
      "<<<<<<< conflict 1 of 1",
      "%%%%%%% diff from base to left",
      "-two",
      "+TWO-left",
      "%%%%%%% diff from base to right",
      "-two",
      "+TWO-right",
      "+++++++ third",
      "TWO-third",
      ">>>>>>> conflict 1 of 1 ends",
    }
    local regions = assert(markers.parse(lines))
    assert.are.same({ { "TWO-left" }, { "TWO-right" }, { "TWO-third" } }, regions[1].sides)
    assert.equals(2, #regions[1].bases)
    local versions, err = markers.split(lines)
    assert.is_nil(versions)
    assert.is_truthy(err:find("3 sides", 1, true))
  end)

  it("honours the marker length", function()
    local lines = {
      "<<<<<<<<<< conflict 1 of 1",
      "%%%%%%%%%% diff",
      "-<<<<<<< not a marker",
      "+left",
      "++++++++++ right",
      "=======",
      ">>>>>>>>>> conflict 1 of 1 ends",
    }
    local versions = assert(markers.split(lines, 10))
    assert.are.same({ "<<<<<<< not a marker" }, versions.base)
    assert.are.same({ "left" }, versions.left)
    assert.are.same({ "=======" }, versions.right)
    -- At the default length the content lines read as markers.
    assert.is_nil(markers.parse({ "<<<<<<<" }))
  end)

  it("reports malformed conflicts", function()
    local cases = {
      { { "<<<<<<<", "%%%%%%%", "+a" }, "no end marker" },
      { { "<<<<<<<", "a", ">>>>>>>" }, "diff3 style" },
      { { "<<<<<<<", "a", "=======", "b", ">>>>>>>" }, "diff3 style" },
      { { "<<<<<<<", "%%%%%%%", "?x", "+++++++", "y", ">>>>>>>" }, "unexpected line" },
      { { "<<<<<<<", "+++++++", "a", ">>>>>>>" }, "expected n sides" },
    }
    for _, case in ipairs(cases) do
      local regions, err = markers.parse(case[1])
      assert.is_nil(regions)
      assert.is_truthy(err:find(case[2], 1, true), err)
    end
  end)

  it("leaves a file without conflicts untouched", function()
    assert.are.same({}, markers.parse({ "a", "<<<<<< six is too short", "b" }))
    assert.are.same({ base = { "a" }, left = { "a" }, right = { "a" } }, markers.split({ "a" }))
  end)

  it("renders git-style markers that parse back to the same block", function()
    local rendered = markers.render({ "L" }, { "B1", "B2" }, {}, { marker_length = 9 })
    assert.are.same({ "<<<<<<<<< left", "L", "||||||||| base", "B1", "B2", "=========", ">>>>>>>>> right" }, rendered)
    local regions = assert(markers.parse(rendered, 9))
    assert.are.same({ { "L" }, {} }, regions[1].sides)
    assert.are.same({ { "B1", "B2" } }, regions[1].bases)
  end)

  it("detects the marker length a file was materialized with", function()
    assert.equals(7, markers.detect_marker_length(DIFF_STYLE))
    assert.equals(11, markers.detect_marker_length({ "x", "<<<<<<<<<<< conflict 1 of 1", "%%%%%%%%%%%" }))
    assert.is_nil(markers.detect_marker_length({ "<<<<<< six", "<<<<<<<not a marker", "plain" }))
  end)
end)
