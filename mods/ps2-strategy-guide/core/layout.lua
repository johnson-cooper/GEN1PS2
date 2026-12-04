-- Turns article markup (and the generated tab content) into a flat list of line-aligned items, wrapped once on open.
-- Item: { k = kind, y = first line (0 based), h = height in lines, ... }
local mod, use = ...
local R = use("render")

local L = {}

local Builder = {}
Builder.__index = Builder

-- cols = characters per line for the active text size; adv, lh = pixel width of a character and height of a line
function L.new(cols, adv, lh)
  return setmetatable({ items = {}, lines = 0, cols = cols, adv = adv, lh = lh, anchors = {}, links = {} }, Builder)
end

function Builder:add(item, h)
  item.y, item.h = self.lines, h or 1
  self.lines = self.lines + item.h
  self.items[#self.items + 1] = item
  return item
end

-- greedy word wrap by glyph count; over-long words are split
local function wrap(s, width)
  local out, line, n = {}, nil, 0
  for word in s:gmatch("%S+") do
    local w = R.length(word)
    while w > width do
      if line then out[#out + 1], line, n = line, nil, 0 end
      local cut = width
      while cut > 1 and (word:byte(cut + 1) or 0) >= 128 and (word:byte(cut + 1) or 0) < 192 do cut = cut - 1 end
      out[#out + 1] = word:sub(1, cut)
      word = word:sub(cut + 1)
      w = R.length(word)
    end
    if not line then
      line, n = word, w
    elseif n + 1 + w <= width then
      line, n = line .. " " .. word, n + 1 + w
    else
      out[#out + 1] = line
      line, n = word, w
    end
  end
  if line then out[#out + 1] = line end
  return out
end
L.wrap = wrap

function Builder:gap()
  local last = self.items[#self.items]
  if last and last.k ~= "gap" then self:add({ k = "gap" }) end
end

function Builder:heading(s)
  self:gap()
  self.anchors[#self.anchors + 1] = { line = self.lines, title = s }
  for _, part in ipairs(wrap(s, self.cols - 2)) do self:add({ k = "head", s = part }) end
end

function Builder:sub(s)
  self:gap()
  for _, part in ipairs(wrap(s, self.cols)) do self:add({ k = "sub", s = part }) end
end

function Builder:text(s, color, indent, first)
  indent = indent or 0
  local parts = wrap(s, self.cols - indent)
  for i, part in ipairs(parts) do
    self:add({ k = "t", s = part, c = color or "ink", x = indent, mark = i == 1 and first or nil })
  end
end

function Builder:para(s)
  self:gap()
  self:text(s)
end

function Builder:bullet(s)
  self:text(s, "ink", 2, "\226\128\162")
end

-- boxed note: kind = "tip" | "warn"
function Builder:note(kind, s, label)
  self:gap()
  label = label or (kind == "tip" and "TRAINER TIP" or "WATCH OUT")
  self:add({ k = "t", s = label, c = kind == "tip" and "blue" or "red", x = 1, box = kind })
  for _, part in ipairs(wrap(s, self.cols - 2)) do self:add({ k = "t", s = part, c = "ink", x = 1, box = kind }) end
end

-- objective line; check = progression expression (may be nil)
function Builder:objective(required, s, check)
  local color = required and "red" or "blue"
  local parts = wrap((required and "" or "Optional: ") .. s, self.cols - 2)
  for i, part in ipairs(parts) do
    self:add({ k = "t", s = part, c = color, x = 2, mark = i == 1 and (required and "\226\150\182" or "\226\128\162") or nil,
      check = i == 1 and check or nil })
  end
end

-- rows: list of cell string lists; the first row is the header unless noheader
function Builder:table(rows, noheader)
  if #rows == 0 then return end
  self:gap()
  local widths = {}
  for _, row in ipairs(rows) do
    for c, cell in ipairs(row) do widths[c] = math.max(widths[c] or 0, R.length(cell)) end
  end
  local function total()
    local t = 0
    for _, w in ipairs(widths) do t = t + w + 2 end
    return t
  end
  while total() > self.cols do
    local big = 1
    for c = 2, #widths do if widths[c] > widths[big] then big = c end end
    if widths[big] <= 3 then break end
    widths[big] = widths[big] - 1
  end
  local xs, x = {}, 0
  for c, w in ipairs(widths) do
    xs[c] = x
    x = x + w + 2
  end
  for r, row in ipairs(rows) do
    local wrapped, h = {}, 1
    for c, cell in ipairs(row) do
      wrapped[c] = wrap(cell, widths[c])
      h = math.max(h, #wrapped[c])
    end
    for i = 1, h do
      local cells = {}
      for c = 1, #row do
        if wrapped[c][i] then cells[#cells + 1] = { x = xs[c], s = wrapped[c][i] } end
      end
      self:add({ k = "row", cells = cells, header = r == 1 and not noheader, shade = r % 2 == 0 })
    end
  end
end

-- pictures side by side: list of { path = , caption = }
function Builder:art(list)
  if #list == 0 then return end
  self:gap()
  self:add({ k = "art", list = list }, math.ceil(116 / self.lh) + 1)
end

function Builder:map(id, caption)
  self:gap()
  self:add({ k = "map", id = id, caption = caption }, math.ceil(144 / self.lh) + 1)
end

-- text beside a party icon (at least two lines)
function Builder:mon(species, title, detail, mark)
  local width = self.cols - math.ceil(38 / self.adv) - 2
  local lines = wrap(title, width)
  local titles = #lines
  for _, part in ipairs(wrap(detail or "", width)) do lines[#lines + 1] = part end
  self:add({ k = "mon", species = species, lines = lines, titles = titles, mark = mark }, math.max(2, #lines))
end

function Builder:link(id, title)
  self.links[#self.links + 1] = { line = self.lines, id = id, title = title }
  self:text("See: " .. title, "blue", 2, "\226\150\182")
end

-- parse article markup. h = handlers for the directives that need game data
function Builder:markup(source, h)
  local para, rows = {}, {}
  local function flush()
    if #para > 0 then
      self:para(table.concat(para, " "))
      para = {}
    end
    if #rows > 0 then
      self:table(rows)
      rows = {}
    end
  end
  local bulleted, skip = false, false
  for raw in (source .. "\n"):gmatch("([^\n]*)\n") do
    local line = raw:gsub("[\r%s]+$", "")
    local tag, rest = line:sub(1, 2), line:sub(3)
    local first = line:sub(1, 1)
    local isBullet = tag == "- "
    if skip and line ~= "" then -- the line under a condition that does not hold
      skip, isBullet = false, bulleted
    elseif line == "" then
      flush()
    elseif first == "|" then
      if #para > 0 then flush() end
      local cells = {}
      for cell in line:sub(2):gmatch("([^|]*)|?") do cells[#cells + 1] = cell end
      if cells[#cells] == "" then cells[#cells] = nil end
      rows[#rows + 1] = cells
    elseif tag == "## " or line:sub(1, 3) == "## " then
      flush()
      self:sub(line:sub(4))
    elseif tag == "# " then
      flush()
      self:heading(rest)
    elseif first == "=" then
      flush() -- title: shown in the article bar, not in the body
    elseif isBullet then
      flush()
      if not bulleted then self:gap() end
      self:bullet(rest)
    elseif tag == "! " then
      flush()
      self:note("tip", rest)
    elseif tag == "? " then
      flush()
      self:note("warn", rest)
    elseif tag == "+ " or tag == "* " then
      flush()
      self:gap()
      self:objective(tag == "+ ", rest)
    elseif first == "@" then
      flush()
      local name, arg = line:match("^@(%a+)%s*(.*)$")
      -- a handler returning false hides the next line
      if name and h and h[name] then skip = h[name](self, arg) == false end
    else
      if #rows > 0 then flush() end
      para[#para + 1] = line
    end
    bulleted = isBullet
  end
  flush()
end

return L
