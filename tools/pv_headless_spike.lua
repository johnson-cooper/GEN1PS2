-- Spike: run PotatoVoxel's GeometryBuilder headless under the host Lua and count the quads it emits for a map.
-- Needs: tileset images dumped to .rgba next to the PNGs (see docs/POTATOVOXEL_STUDY.md), run from upstream/:
--   ../build/host/lua54f.exe ../tools/pv_headless_spike.lua VIRIDIAN_CITY [bb]      (bb = the handheld billboard-tree profile)
package.path = "./?.lua;./?/init.lua;" .. package.path
dofile("tests/love_stub.lua")
local Data = require("src.core.Data"); Data:load()
local Map = require("src.world.Map")
local Assets = require("src.render.Assets")
-- ImageData shim over the dumped raw RGBA files
local function newImageData(path)
  local rp = path:gsub("%.png$", ".rgba")
  local fh = io.open(rp, "rb") or io.open("assets/generated/" .. rp:gsub("^.*/tilesets/", "tilesets/"), "rb")
  if not fh then return nil end
  local s = fh:read("a"); fh:close()
  local w, h = string.unpack("<II", s)
  local obj = { w = w, h = h }
  function obj:getPixel(x, y)
    if x < 0 or y < 0 or x >= w or y >= h then return 0, 0, 0, 0 end
    local o = 9 + (y * w + x) * 4
    local r, g, b, a = s:byte(o, o + 3)
    return r / 255, g / 255, b / 255, a / 255
  end
  function obj:getWidth() return w end
  function obj:getHeight() return h end
  function obj:getDimensions() return w, h end
  return obj
end
Assets.imageData = function(path) return newImageData(path) end
local PV = "../refs/potato_voxel"
local V = { path = PV }
local function chunkFor(rel)
  local fh = assert(io.open(PV .. "/" .. rel, "rb")); local src = fh:read("a"); fh:close()
  return assert(load(src, "@" .. PV .. "/" .. rel))
end
local mods, dfs = {}, {}
function V.require(name) local h = mods[name]; if h ~= nil then return h end; local v = chunkFor("lib/" .. name .. ".lua")(V); mods[name] = v; return v end
function V.data(name) local h = dfs[name]; if h ~= nil then return h end; local v = chunkFor("data/" .. name .. ".lua")(V); dfs[name] = v; return v end
function V.read(rel) local fh = io.open(PV .. "/" .. rel, "rb"); if not fh then return nil end; local s = fh:read("a"); fh:close(); return s end
V.mod = { read = function(_, rel) return V.read(rel) end, path = PV }
local GB = V.require("GeometryBuilder")
local St = V.require("Structures"); if arg[2] == "bb" then St.HULL_BILLBOARDS = true; St.BILLBOARD_CROSS = true end
local id = arg[1] or "VIRIDIAN_CITY"
local def = Data.maps[id]
local map = Map.new(def, Data.tilesets[def.tileset])
local quads = {}
local sink = { push = function(c, uv, shade) quads[#quads + 1] = { c = c, uv = uv, shade = shade } end }
local oke, err = pcall(GB.emit, map, "full", nil, sink, nil)
print(id, "emit", oke, oke and (#quads .. " quads") or err)
local raised, ex = 0, {}
for _, q in ipairs(quads) do
  local c = q.c
  local h = math.max(c[1][2], c[2][2], c[3][2], c[4][2])
  if h > 0 then raised = raised + 1 end
end
print("raised quads", raised)

-- visible window counts (208 x 192 world px) at a few map positions + size stats
local minx, maxx, minz, maxz = 1e9, -1e9, 1e9, -1e9
local areaSum, big = 0, 0
for _, q in ipairs(quads) do
  local c = q.c
  for i = 1, 4 do minx = math.min(minx, c[i][1]); maxx = math.max(maxx, c[i][1]); minz = math.min(minz, c[i][3]); maxz = math.max(maxz, c[i][3]) end
  local x0, x1, y0, y1, z0, z1 = 1e9, -1e9, 1e9, -1e9, 1e9, -1e9
  for i = 1, 4 do x0 = math.min(x0, c[i][1]); x1 = math.max(x1, c[i][1]); y0 = math.min(y0, c[i][2]); y1 = math.max(y1, c[i][2]); z0 = math.min(z0, c[i][3]); z1 = math.max(z1, c[i][3]) end
  local a = math.max((x1 - x0) * (z1 - z0), (x1 - x0) * (y1 - y0), (y1 - y0) * (z1 - z0))
  areaSum = areaSum + a
  if a > 16 then big = big + 1 end
end
print(string.format("extent x %.0f..%.0f z %.0f..%.0f; mean quad area %.1f px^2; quads bigger than 4x4 px: %d", minx, maxx, minz, maxz, areaSum / #quads, big))
local function win(cx, cz, w, h)
  local n = 0
  for _, q in ipairs(quads) do
    local c = q.c
    local x0, x1, z0, z1 = 1e9, -1e9, 1e9, -1e9
    for i = 1, 4 do x0 = math.min(x0, c[i][1]); x1 = math.max(x1, c[i][1]); z0 = math.min(z0, c[i][3]); z1 = math.max(z1, c[i][3]) end
    if x1 >= cx - w / 2 and x0 <= cx + w / 2 and z1 >= cz - h / 2 and z0 <= cz + h / 2 then n = n + 1 end
  end
  return n
end
for _, f in ipairs({ { 0.3, 0.3 }, { 0.5, 0.5 }, { 0.7, 0.4 }, { 0.5, 0.8 } }) do
  local cx, cz = minx + (maxx - minx) * f[1], minz + (maxz - minz) * f[2]
  print(string.format("window 208x192 at (%.0f,%.0f): %d quads", cx, cz, win(cx, cz, 208, 192)))
end
