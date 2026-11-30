-- Run from upstream with ../build/host/lua54f.exe ../tools/pv/check_scenery.lua
dofile("tests/love_stub.lua")
local Data = require("src.core.Data")
local Map = require("src.world.Map")
local analyze = require("src.render.PS2Scenery").analyze
assert(analyze({bodyTilesW=256, bodyTilesH=256}, {}, 0, {}) == nil)
local Tilt = require("src.render.Tilt")
Tilt.applyOptions({tilt=3})
Tilt.setBudgetLevel(1)
Tilt.update(1)
assert(Tilt.level==3 and Tilt.angle==math.rad(15))
Tilt.setBudgetLevel(nil)
Tilt.update(1)
assert(Tilt.angle==math.rad(50) and Tilt.level==3)
Tilt.setBudgetLevel(1)
assert(Tilt.cycle()==0)
Tilt.update(1)
assert(Tilt.angle==0 and not Tilt.budgetLevel)
Tilt.reset()
do
  local block = {17,20,50,20,17,20,50,20,17,20,50,20,17,20,50,20}
  local map = {
    def={}, tileset={blocks={block}}, blockAt=function() return 0 end,
    isWalkableCell=function() return false end, cellTile=function() return 20 end,
  }
  local _,_,grid = analyze({map=map,bodyTilesW=4,bodyTilesH=4,claimedBy={[20]=true}},
    {},0,{}, {[50]=true})
  assert(grid==("\1\0\0\0"):rep(4), "mixed animated water/rock cell")
end
Data:load()
dofile("../mods/ps2-3d-world/main.lua")({
  options = { define = function() end, get = function() return nil end },
  hooks = { wrap = function() end },
})
local box = "<I2I2BB" .. ("I2"):rep(10)
local nmap, largest, maxGrid, totalBuildings = 0, 0, 0, 0
for id, def in pairs(Data.maps) do
  local map = Map.new(def, Data.tilesets[def.tileset])
  local r = { map = map, bodyTilesW = def.width * 4, bodyTilesH = def.height * 4 }
  local profiles = def.tileset == "OVERWORLD" and Tilt.ps2_world.buildings or {}
  local border = map.tileset.blocks[(def.borderBlock or 0) + 1]
  local ring = def.tileset == "OVERWORLD" and border and 2 or 0
  local ts = def.tileset
  local room = ts ~= "OVERWORLD" and ts ~= "FOREST" and ts ~= "PLATEAU"
  local w, h, grid, boxes, params = analyze(r, profiles, ring, border, ts == "OVERWORLD" and Tilt.ps2_world.groundTiles,
    room and (Tilt.ps2_world.tile_classes[ts] or {}))
  assert(#grid == w * h and #boxes % 26 == 0 and #params == 7 * #profiles)
  local covered, counts, starts = {}, {}, {}
  local lastBottom, lastX = -1, -1
  for pos = 1, #boxes, 26 do
    local x, y, rows, flags = string.unpack(box, boxes, pos)
    local bottom = y + rows
    assert(rows > 0 and rows <= 64 and x < w and bottom <= h)
    assert(bottom > lastBottom or (bottom == lastBottom and x > lastX))
    lastBottom, lastX = bottom, x
    local profile = flags >> 2 & 7
    if room then
      local kind=flags>>5
      assert(kind>=1 and kind<=6,id)
      assert((rows<=2 and y//2==(bottom-1)//2) or (rows==4 and y%4==0 and (kind==4 or kind==6)),id)
    end
    if profile > 0 then
      assert(profiles[profile].rows == rows or profiles[profile].depth == rows or (profiles[profile].tower and rows > 10))
      for j=profiles[profile].roof+1,math.min(rows,10) do
        local tile=string.unpack("<I2",boxes,pos+6+(j-1)*2)
        assert(tile~=37 and tile~=38 and tile~=40 and tile~=41 and tile~=92 and tile~=93,
          "painted roof corner on facade at "..id)
      end
      if flags >> 5 == 1 then
        counts[profile] = (counts[profile] or 0) + 1
        starts[(y-ring)*w+x-ring] = rows
      end
    end
    for j = y, bottom - 1 do
      local k = j * w + x + 1
      assert(grid:byte(k) == 1 and not covered[k], id)
      covered[k] = true
    end
  end
  for k = 1, #grid do assert((grid:byte(k) == 1) == (covered[k] == true), id) end
  if def.tileset == "OVERWORLD" then
    for y=0,r.bodyTilesH-1 do for x=0,r.bodyTilesW-1 do
      local block = map.tileset.blocks[map:blockAt(x//4,y//4)+1]
      local tile = block[(y%4)*4+x%4+1]
      if tile==5 or tile==76 then assert(starts[y*w+x], "unmatched roof at "..id.." "..x..","..y) end
      if tile==20 or tile==50 or tile==51 or tile==84 then
        assert(grid:byte((y+ring)*w+x+ring+1)==0, "raised water edge at "..id)
      end
    end end
  end
  for _, n in pairs(counts) do totalBuildings = totalBuildings + n end
  if id == "SAFFRON_CITY" then assert(counts[5] and starts[20*w+32]==24, "Silph Co. tower profile") end
  if id == "PALLET_TOWN" then
    assert(counts[2] == 2 and counts[3] == 1, "Pallet house/lab profiles")
    -- Replace one roof block on the runtime map and rebuild from it. Only
    -- the intact house and lab keep their profiles. Restore and compare bytes.
    local old = map:blockAt(2, 1)
    map:setBlock(2, 1, def.borderBlock)
    local _, _, _, changed = analyze(r, profiles, ring, border, def.tileset == "OVERWORLD" and Tilt.ps2_world.groundTiles)
    assert(changed ~= boxes)
    local houses = 0
    for pos = 1, #changed, 26 do
      if changed:byte(pos + 5) == 2 * 4 + 32 then houses = houses + 1 end
    end
    assert(houses == 1)
    map:setBlock(2, 1, old)
    local _, _, restoredGrid, restored = analyze(r, profiles, ring, border, def.tileset == "OVERWORLD" and Tilt.ps2_world.groundTiles)
    assert(restoredGrid == grid and restored == boxes)
  end
  nmap, largest, maxGrid = nmap + 1, math.max(largest, #boxes + #grid), math.max(maxGrid, #grid)
end
print(("Validated %d maps, %d building footprints, largest grid %d bytes, largest packed map %d bytes")
  :format(nmap, totalBuildings, maxGrid, largest))

