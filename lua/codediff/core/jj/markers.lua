-- Jujutsu conflict markers: parse the regions jj materializes into a file, and
-- render unresolved blocks in a form jj parses back.
--
-- jj writes one of three styles (ui.conflict-marker-style), all bracketed by
-- `<<<<<<<` and `>>>>>>>` lines:
--
--   diff (default)        snapshot              git
--   <<<<<<< conflict 1    <<<<<<< conflict 1    <<<<<<< side 1
--   %%%%%%% diff from: …  +++++++ side 1        side 1 lines
--   \\\\\\\        to: …  side 1 lines          ||||||| base
--   -base line            ------- base          base lines
--   +side 1 line          base lines            =======
--   +++++++ side 2        +++++++ side 2        side 2 lines
--   side 2 lines          side 2 lines          >>>>>>> side 2
--   >>>>>>> … ends        >>>>>>> … ends
--
-- In the jj styles every section names one side, in side order: a `%` diff
-- section carries a base and a side, a `+` snapshot a side, a `-` snapshot a
-- base. Older jj versions label sections "Changes from base to side #1" and
-- have no `\` continuation line; the labels are not needed to parse.
--
-- Adapted from jj-diffconflicts (https://github.com/rafikdraoui/jj-diffconflicts,
-- MIT), extended to keep the base, read the snapshot and git styles, keep
-- sides in jj's order, and render markers.
local M = {}

M.DEFAULT_MARKER_LENGTH = 7

---@class CodeDiffConflictRegion
---@field start_line integer 1-based line of the `<<<<<<<` marker
---@field end_line integer 1-based line of the `>>>>>>>` marker
---@field sides string[][] Each side's lines, in jj's side order
---@field bases string[][] The bases between sides; one fewer than sides

--- The marker character a line opens with, when it is a conflict marker: at
--- least `len` copies of one marker character, then nothing or a space.
---@param line string
---@param len integer
---@return string|nil
local function marker_of(line, len)
  local ch = line:sub(1, 1)
  if not ch:match("[<>|=%%\\+%-]") then
    return nil
  end
  local run = #(line:match("^" .. vim.pesc(ch) .. "+"))
  if run < len then
    return nil
  end
  local rest = line:sub(run + 1)
  if rest ~= "" and rest:sub(1, 1) ~= " " then
    return nil
  end
  return ch
end

--- Split a `%` diff section body into its base (old) and side (new) lines.
---@param body string[]
---@return string[]|nil old, string[]|string new_or_err
local function split_diff(body)
  local old, new = {}, {}
  for _, line in ipairs(body) do
    local symbol, rest = line:sub(1, 1), line:sub(2)
    if symbol == " " or line == "" then
      -- An editor that strips trailing whitespace turns a blank context line
      -- (" ") into "", so accept both.
      old[#old + 1] = rest
      new[#new + 1] = rest
    elseif symbol == "-" then
      old[#old + 1] = rest
    elseif symbol == "+" then
      new[#new + 1] = rest
    else
      return nil, string.format("unexpected line in diff section: %q", line)
    end
  end
  return old, new
end

--- Parse the body of a region written in one of jj's own styles.
---@param body string[] Lines between the `<` and `>` markers
---@param len integer
---@return table|nil region, string? err
local function parse_jj_body(body, len)
  local sections = {}
  local current
  for _, line in ipairs(body) do
    local ch = marker_of(line, len)
    if ch == "%" or ch == "+" or ch == "-" then
      current = { kind = ch, lines = {} }
      sections[#sections + 1] = current
    elseif ch == "\\" and current and current.kind == "%" and #current.lines == 0 then
      -- jj 0.37+ continues a diff header ("to: …") on a second line.
    elseif not current then
      return nil, "conflict content before its first section header"
    else
      current.lines[#current.lines + 1] = line
    end
  end

  local sides, bases = {}, {}
  for _, section in ipairs(sections) do
    if section.kind == "%" then
      local old, new = split_diff(section.lines)
      if not old then
        return nil, new
      end
      bases[#bases + 1] = old
      sides[#sides + 1] = new
    elseif section.kind == "+" then
      sides[#sides + 1] = section.lines
    else
      bases[#bases + 1] = section.lines
    end
  end
  return { sides = sides, bases = bases }
end

--- Parse the body of a git-style (diff3) region.
---@param body string[]
---@param len integer
---@return table|nil region, string? err
local function parse_git_body(body, len)
  local parts, current = { {} }, 1
  local seen = {}
  for _, line in ipairs(body) do
    local ch = marker_of(line, len)
    if ch == "|" or ch == "=" then
      if seen[ch] then
        return nil, "repeated " .. string.rep(ch, len) .. " marker"
      end
      seen[ch] = true
      current = current + 1
      parts[current] = {}
    else
      table.insert(parts[current], line)
    end
  end
  if not seen["|"] or not seen["="] or #parts ~= 3 then
    return nil, "git-style conflict needs a ||||||| base section (diff3 style)"
  end
  return { sides = { parts[1], parts[3] }, bases = { parts[2] } }
end

--- Find and parse every conflict region in `lines`.
---@param lines string[]
---@param marker_length? integer Defaults to 7, jj's usual length
---@return CodeDiffConflictRegion[]|nil regions, string? err
function M.parse(lines, marker_length)
  local len = marker_length or M.DEFAULT_MARKER_LENGTH
  local regions = {}
  local i = 1
  while i <= #lines do
    if marker_of(lines[i], len) == "<" then
      local start_line = i
      local j = i + 1
      while j <= #lines and marker_of(lines[j], len) ~= ">" do
        if marker_of(lines[j], len) == "<" then
          return nil, string.format("conflict at line %d has no end marker", start_line)
        end
        j = j + 1
      end
      if j > #lines then
        return nil, string.format("conflict at line %d has no end marker", start_line)
      end

      local body = vim.list_slice(lines, start_line + 1, j - 1)
      local first = body[1] and marker_of(body[1], len)
      local region, err
      if first == "%" or first == "+" or first == "-" then
        region, err = parse_jj_body(body, len)
      else
        region, err = parse_git_body(body, len)
      end
      if not region then
        return nil, string.format("conflict at line %d: %s", start_line, err)
      end
      if #region.sides < 2 or #region.bases ~= #region.sides - 1 then
        return nil, string.format("conflict at line %d: expected n sides and n-1 bases, found %d and %d", start_line, #region.sides, #region.bases)
      end
      region.start_line, region.end_line = start_line, j
      regions[#regions + 1] = region
      i = j + 1
    else
      i = i + 1
    end
  end
  return regions
end

--- The marker length a file uses: the length of its first `<<<<<<<` marker.
--- jj materializes at least 7, longer when the content needs it.
---@param lines string[]
---@return integer|nil
function M.detect_marker_length(lines)
  for _, line in ipairs(lines) do
    local run = line:match("^(<+)")
    if run and #run >= M.DEFAULT_MARKER_LENGTH and marker_of(line, #run) == "<" then
      return #run
    end
  end
  return nil
end

--- Rebuild the whole-file base, left and right versions of a file holding
--- two-sided conflicts.
---@param lines string[]
---@param marker_length? integer
---@return { base: string[], left: string[], right: string[] }|nil versions, string? err
function M.split(lines, marker_length)
  local regions, err = M.parse(lines, marker_length)
  if not regions then
    return nil, err
  end
  local out = { base = {}, left = {}, right = {} }
  local function shared(from, to)
    for n = from, to do
      for _, version in pairs(out) do
        version[#version + 1] = lines[n]
      end
    end
  end
  local cursor = 1
  for _, region in ipairs(regions) do
    if #region.sides ~= 2 then
      return nil, string.format("conflict at line %d has %d sides; only 2-sided conflicts can be split", region.start_line, #region.sides)
    end
    shared(cursor, region.start_line - 1)
    vim.list_extend(out.left, region.sides[1])
    vim.list_extend(out.base, region.bases[1])
    vim.list_extend(out.right, region.sides[2])
    cursor = region.end_line + 1
  end
  shared(cursor, #lines)
  return out
end

--- Render one unresolved two-sided block as git-style (diff3) markers, which
--- jj parses back into a conflict.
---@param left string[]
---@param base string[]
---@param right string[]
---@param opts? { marker_length: integer?, labels: { left: string?, base: string?, right: string? }? }
---@return string[]
function M.render(left, base, right, opts)
  opts = opts or {}
  local len = opts.marker_length or M.DEFAULT_MARKER_LENGTH
  local labels = opts.labels or {}
  local function marker(ch, label)
    local line = string.rep(ch, len)
    return label and label ~= "" and (line .. " " .. label) or line
  end
  local out = { marker("<", labels.left or "left") }
  vim.list_extend(out, left)
  out[#out + 1] = marker("|", labels.base or "base")
  vim.list_extend(out, base)
  out[#out + 1] = marker("=")
  vim.list_extend(out, right)
  out[#out + 1] = marker(">", labels.right or "right")
  return out
end

return M
