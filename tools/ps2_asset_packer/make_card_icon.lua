-- Generates the PS2 memory-card save icon files (original art, no game content):
--   <out>/icon.sys     964-byte PS2 icon descriptor
--   <out>/pokered.icn  3D icon: one cube, one animation shape, 128x128 16-bit uncompressed texture
-- Formats: iconsys-format and "PS2 Icon format v0.5" (M. Akesson, BSD) documents.
-- Usage: lua make_card_icon.lua <out_dir>
local outDir = arg[1] or "."
local function w(path, data) local f = assert(io.open(path, "wb")); f:write(data); f:close() end

local function u32(v) return string.pack("<I4", v) end
local function u16(v) return string.pack("<I2", v & 0xFFFF) end
local function s16(v) return string.pack("<i2", v) end
local function f32(v) return string.pack("<f", v) end

-- ---------------------------------------------------------------- texture (128x128, ABGR1555)
local SIZE = 128
local function pix(r, g, b)
  return 0x8000 | ((b >> 3) << 10) | ((g >> 3) << 5) | (r >> 3)
end
local rows = {}
for y = 0, SIZE - 1 do
  local row = {}
  for x = 0, SIZE - 1 do
    local dx, dy = x - 63.5, y - 63.5
    local d = math.sqrt(dx * dx + dy * dy)
    local r, g, b
    -- background: red with a darker border
    local edge = math.min(x, y, SIZE - 1 - x, SIZE - 1 - y)
    if edge < 6 then r, g, b = 90, 10, 10
    else r, g, b = 200, 32, 32 end
    -- concentric rings: white disc, dark ring, red core
    if d < 46 then r, g, b = 255, 255, 255 end
    if d >= 34 and d < 40 then r, g, b = 40, 40, 48 end
    if d < 26 then r, g, b = 200, 32, 32 end
    if d < 12 then r, g, b = 255, 255, 255 end
    row[#row + 1] = u16(pix(r, g, b))
  end
  rows[#rows + 1] = table.concat(row)
end
local texture = table.concat(rows)
assert(#texture == SIZE * SIZE * 2)

-- ---------------------------------------------------------------- geometry: cube, 12 triangles
local H = 3277 -- 0.8 in 1/4096 units
local faces = {
  -- normal, four corners (counter-clockwise seen from outside)
  { { 0, 0, 1 },  { -1, -1, 1 }, { 1, -1, 1 }, { 1, 1, 1 }, { -1, 1, 1 } },
  { { 0, 0, -1 }, { 1, -1, -1 }, { -1, -1, -1 }, { -1, 1, -1 }, { 1, 1, -1 } },
  { { 1, 0, 0 },  { 1, -1, 1 }, { 1, -1, -1 }, { 1, 1, -1 }, { 1, 1, 1 } },
  { { -1, 0, 0 }, { -1, -1, -1 }, { -1, -1, 1 }, { -1, 1, 1 }, { -1, 1, -1 } },
  { { 0, 1, 0 },  { -1, 1, 1 }, { 1, 1, 1 }, { 1, 1, -1 }, { -1, 1, -1 } },
  { { 0, -1, 0 }, { -1, -1, -1 }, { 1, -1, -1 }, { 1, -1, 1 }, { -1, -1, 1 } },
}
local UV = { { 0, 4095 }, { 4095, 4095 }, { 4095, 0 }, { 0, 0 } }
local verts = {}
local function vertex(corner, normal, uv)
  -- one animation shape: coordinates (3 x s16 + u16 flag), normal (same layout), UV (2 x s16), RGBA
  verts[#verts + 1] = s16(corner[1] * H) .. s16(-corner[2] * H) .. s16(corner[3] * H) .. u16(0)
    .. s16(normal[1] * 4096) .. s16(-normal[2] * 4096) .. s16(normal[3] * 4096) .. u16(0)
    .. s16(uv[1]) .. s16(uv[2])
    .. string.char(0x80, 0x80, 0x80, 0x80)
end
local nverts = 0
for _, f in ipairs(faces) do
  local n = f[1]
  local c = { f[2], f[3], f[4], f[5] }
  for _, tri in ipairs({ { 1, 2, 3 }, { 1, 3, 4 } }) do
    for _, i in ipairs(tri) do vertex(c[i], n, UV[i]); nverts = nverts + 1 end
  end
end
assert(nverts == 36 and nverts % 3 == 0)

local header = u32(0x00010000) .. u32(1) .. u32(0x07) .. u32(0x3F800000) .. u32(nverts)
-- animation: id=1, frame length, speed, play offset, frame count; one frame -> shape 0 with one key
local anim = u32(1) .. u32(1) .. f32(1.0) .. u32(0) .. u32(1)
  .. u32(0) .. u32(1) .. u32(0) .. u32(0)   -- frame data: shape id, key count, 2 unknown
  .. f32(1.0) .. f32(1.0)                     -- key: time, value
w(outDir .. "/pokered.icn", header .. table.concat(verts) .. anim .. texture)

-- ---------------------------------------------------------------- icon.sys (964 bytes)
local function vec4f(a, b, c, d) return f32(a) .. f32(b) .. f32(c) .. f32(d) end
local function vec4i(a, b, c, d) return u32(a) .. u32(b) .. u32(c) .. u32(d) end
-- title: Shift-JIS full-width "POKEMON RED" / "PS2 PORT"
local function sjis(s)
  local out = {}
  for ch in s:gmatch(".") do
    local b = ch:byte()
    if ch == " " then out[#out + 1] = "\129\64"                       -- 0x8140 ideographic space
    elseif b >= 65 and b <= 90 then out[#out + 1] = string.char(0x82, 0x60 + b - 65)   -- A-Z
    elseif b >= 48 and b <= 57 then out[#out + 1] = string.char(0x82, 0x4F + b - 48)   -- 0-9
    else out[#out + 1] = "\129\64" end
  end
  return table.concat(out)
end
local line1, line2 = sjis("POKEMON RED"), sjis("PS2 PORT")
local title = line1 .. line2
assert(#title < 68)
local sys = "PS2D" .. u16(0) .. u16(#line1) .. u32(0)
  .. u32(0x40)                                              -- background opacity
  .. vec4i(0x38, 0x00, 0x00, 0) .. vec4i(0x38, 0x00, 0x00, 0)  -- upper left / right
  .. vec4i(0x10, 0x00, 0x00, 0) .. vec4i(0x10, 0x00, 0x00, 0)  -- lower left / right
  .. vec4f(-0.5, -0.5, 0.5, 0) .. vec4f(0, 0.4, -0.1, 0) .. vec4f(0.5, -0.5, 0.5, 0)       -- light directions
  .. vec4f(0.5, 0.5, 0.5, 0) .. vec4f(0.7, 0.7, 0.7, 0) .. vec4f(0.5, 0.5, 0.5, 0)         -- light colours
  .. vec4f(0.5, 0.5, 0.5, 0)                                                                -- ambient
  .. title .. string.rep("\0", 68 - #title)
  .. "pokered.icn" .. string.rep("\0", 64 - 11)
  .. "pokered.icn" .. string.rep("\0", 64 - 11)
  .. "pokered.icn" .. string.rep("\0", 64 - 11)
  .. string.rep("\0", 512)
assert(#sys == 964, "icon.sys size " .. #sys)
w(outDir .. "/icon.sys", sys)
print(("wrote icon.sys (%d bytes) and pokered.icn (%d bytes)"):format(#sys, #header + #table.concat(verts) + #anim + #texture))
