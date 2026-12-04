-- Drawing primitives. The PS2 renderer maps a 160x144 logical screen to the GS at 3x; drawing under scale(1/3) therefore gives
-- a 480x432 surface with one unit per physical pixel. Text goes through native sprite batches (one per colour) built from one
-- 128x64 font atlas, so a page of text costs a handful of draw calls and nothing is rebuilt unless the page changes.
local mod = ...

local R = {}
R.W, R.H = 480, 432

-- colours avoid r == g == b, which the engine's palette pass treats as a Game Boy shade
local C = {
  navy = { 28, 42, 88 }, navy2 = { 52, 74, 132 }, cream = { 240, 234, 214 }, paper = { 250, 247, 235 },
  ink = { 34, 32, 44 }, red = { 156, 36, 40 }, blue = { 30, 74, 164 }, green = { 24, 108, 52 }, grey = { 118, 112, 98 },
  white = { 252, 251, 245 }, gold = { 244, 202, 76 }, line = { 150, 140, 110 }, tip = { 252, 240, 178 },
  warn = { 248, 214, 198 }, sel = { 206, 218, 244 }, head = { 218, 222, 232 }, black = { 8, 8, 16 },
}
for _, c in pairs(C) do c[1], c[2], c[3] = c[1] / 255, c[2] / 255, c[3] / 255 end
R.C = C

local atlas, quads = nil, {}

local function ensure_atlas()
  if atlas then return atlas end
  atlas = mod.assets:image("assets/fonts/font.png")
  for i = 0, 111 do
    quads[i] = love.graphics.newQuad((i % 16) * 8, math.floor(i / 16) * 8, 8, 8, 128, 64)
  end
  return atlas
end

-- glyph codes for a UTF-8 string; atlas cells: 0..95 ASCII 32..127, then specials
-- 96 e-acute, 97 female, 98 male, 99 times, 100 check, 101 up, 102 down, 103 right, 104 left, 105 bullet, 106 solid, 107 star
local SPECIAL = {
  ["\195\169"] = 96, ["\195\137"] = 96, ["\226\153\128"] = 97, ["\226\153\130"] = 98, ["\195\151"] = 99,
  ["\226\156\147"] = 100, ["\226\150\178"] = 101, ["\226\150\188"] = 102, ["\226\150\182"] = 103, ["\226\151\128"] = 104,
  ["\226\128\162"] = 105, ["\226\150\136"] = 106, ["\226\152\133"] = 107, ["\226\128\153"] = 7,
}

local function glyphs(s, fn)
  local i, n, col = 1, #s, 0
  while i <= n do
    local b = s:byte(i)
    local code, len = nil, 1
    if b < 128 then
      code = b - 32
    else
      len = b >= 240 and 4 or b >= 224 and 3 or 2
      code = SPECIAL[s:sub(i, i + len - 1)] or 31 -- '?'
    end
    if fn and code > 0 then fn(code, col) end
    col = col + 1
    i = i + len
  end
  return col
end

function R.length(s) return glyphs(s) end

-- text metrics for a size: horizontal glyph scale, vertical glyph scale, advance, line height
R.SIZES = { normal = { sx = 1, sy = 2, adv = 7, lh = 16 }, large = { sx = 2, sy = 2, adv = 14, lh = 18 } }

-- a Pen collects text for one layer; flush() draws it
local Pen = {}
Pen.__index = Pen

function R.newPen()
  ensure_atlas()
  return setmetatable({ batches = {}, order = {}, used = {} }, Pen)
end

function Pen:clear()
  for _, name in ipairs(self.order) do
    self.batches[name]:clear()
    self.used[name] = false
  end
end

function Pen:text(s, x, y, color, size)
  size = size or R.SIZES.normal
  local batch = self.batches[color]
  if not batch then
    batch = love.graphics.newSpriteBatch(atlas, 1024)
    self.batches[color] = batch
    self.order[#self.order + 1] = color
  end
  self.used[color] = true
  local adv, sx, sy = size.adv, size.sx, size.sy
  glyphs(s, function(code, col)
    batch:add(quads[code], x + col * adv, y, 0, sx, sy)
  end)
end

function Pen:flush()
  for _, name in ipairs(self.order) do
    if self.used[name] then
      local c = C[name]
      love.graphics.setColor(c[1], c[2], c[3], 1)
      love.graphics.draw(self.batches[name])
    end
  end
end

-- Many rectangles (a map) as sprite batches of the atlas' solid cell: one draw call per colour instead of one slow call per
-- rectangle. Layers draw in order 1, 2, 3.
local Shapes = {}
Shapes.__index = Shapes
local solid

function R.newShapes()
  ensure_atlas()
  solid = solid or love.graphics.newQuad((108 % 16) * 8 + 1, math.floor(108 / 16) * 8 + 1, 6, 6, 128, 64)
  return setmetatable({ { by = {}, order = {} }, { by = {}, order = {} }, { by = {}, order = {} } }, Shapes)
end

function Shapes:add(layer, color, x, y, w, h)
  local l = self[layer]
  local batch = l.by[color]
  if not batch then
    batch = love.graphics.newSpriteBatch(atlas, 1024)
    l.by[color] = batch
    l.order[#l.order + 1] = color
  end
  batch:add(solid, x, y, 0, w / 6, h / 6)
end

function Shapes:each(fn)
  for i = 1, 3 do
    local l = self[i]
    for _, color in ipairs(l.order) do fn(l.by[color], color) end
  end
end

function Shapes:clear() self:each(function(batch) batch:clear() end) end
function Shapes:release()
  self:each(function(batch) batch:release() end)
  for i = 1, 3 do self[i].by, self[i].order = {}, {} end
end

function Shapes:draw(x, y)
  for i = 1, 3 do
    local l = self[i]
    for j = 1, #l.order do
      local color = l.order[j]
      local c = C[color]
      love.graphics.setColor(c[1], c[2], c[3], 1)
      love.graphics.draw(l.by[color], x, y)
    end
  end
end

function R.rect(color, x, y, w, h)
  local c = C[color]
  love.graphics.setColor(c[1], c[2], c[3], 1)
  love.graphics.rectangle("fill", x, y, w, h)
end

function R.frame(color, x, y, w, h, t)
  t = t or 1
  R.rect(color, x, y, w, t)
  R.rect(color, x, y + h - t, w, t)
  R.rect(color, x, y, t, h)
  R.rect(color, x + w - t, y, t, h)
end

-- a small pixel Poke Ball drawn with rectangles (header ornament)
function R.ball(x, y)
  R.rect("black", x + 4, y, 10, 2)
  R.rect("black", x + 2, y + 2, 14, 2)
  R.rect("red", x + 4, y + 2, 10, 2)
  R.rect("black", x, y + 4, 18, 10)
  R.rect("red", x + 2, y + 4, 14, 4)
  R.rect("black", x + 2, y + 14, 14, 2)
  R.rect("white", x + 2, y + 10, 14, 4)
  R.rect("white", x + 4, y + 14, 10, 2)
  R.rect("black", x + 4, y + 16, 10, 2)
  R.rect("black", x + 6, y + 6, 6, 6)
  R.rect("white", x + 8, y + 8, 2, 2)
end

return R
