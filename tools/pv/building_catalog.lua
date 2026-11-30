-- Host tool: catalogue the distinct building tile-grids of the overworld tileset (connected solid regions >= 3 cols x 4 rows,
-- cut at repeated tree rows), grouped by identical tile-id grids. Run from upstream/:
--   ../build/host/lua54f.exe ../tools/pv/building_catalog.lua [TILESET]
package.path = "./?.lua;./?/init.lua;" .. package.path
dofile("tests/love_stub.lua")
local Data = require("src.core.Data"); Data:load()
local Map = require("src.world.Map")
local want = arg[1] or "OVERWORLD"
local groups, order = {}, {}
for id, def in pairs(Data.maps) do
  if def.tileset == want then
    local map = Map.new(def, Data.tilesets[def.tileset])
    local W, H = def.width * 4, def.height * 4
    local blocks = Data.tilesets[def.tileset].blocks
    local function tid(tx, ty)
      local b = def.blocks[(ty // 4) * def.width + (tx // 4) + 1]; local blk = blocks[(b or 0) + 1]
      return blk and blk[(ty % 4) * 4 + (tx % 4) + 1] or 0
    end
    local solid = {}
    for ty = 0, H - 1 do for tx = 0, W - 1 do
      solid[ty * W + tx] = not map:isWalkableCell(tx // 2, ty // 2)
    end end
    local seen = {}
    for ty = 0, H - 1 do for tx = 0, W - 1 do
      local k = ty * W + tx
      if solid[k] and not seen[k] then
        local stack, cells, x0, y0, x1, y1 = { k }, {}, tx, ty, tx, ty
        seen[k] = true
        while #stack > 0 do
          local c = table.remove(stack); cells[#cells + 1] = c
          local cx, cy = c % W, c // W
          if cx < x0 then x0 = cx end; if cx > x1 then x1 = cx end; if cy < y0 then y0 = cy end; if cy > y1 then y1 = cy end
          for _, d in ipairs({ { 1, 0 }, { -1, 0 }, { 0, 1 }, { 0, -1 } }) do
            local nx, ny = cx + d[1], cy + d[2]
            if nx >= 0 and ny >= 0 and nx < W and ny < H and solid[ny * W + nx] and not seen[ny * W + nx] then seen[ny * W + nx] = true; stack[#stack + 1] = ny * W + nx end
          end
        end
        local w, h = x1 - x0 + 1, y1 - y0 + 1
        if w >= 3 and h >= 4 and w <= 14 and h <= 12 and #cells >= w * h * 0.8 then
          local rows = {}
          for yy = y0, y1 do local r = {} for xx = x0, x1 do r[#r + 1] = tid(xx, yy) end rows[#rows + 1] = table.concat(r, ",") end
          local sig = table.concat(rows, "/")
          local g = groups[sig]
          if not g then g = { n = 0, w = w, h = h, rows = rows, where = {} }; groups[sig] = g; order[#order + 1] = sig end
          g.n = g.n + 1
          if #g.where < 3 then g.where[#g.where + 1] = id .. "@" .. x0 .. "," .. y0 end
        end
      end
    end end
  end
end
table.sort(order, function(a, b) return groups[a].n > groups[b].n end)
print(#order .. " distinct grids in " .. want)
for i, sig in ipairs(order) do
  local g = groups[sig]
  print(string.format("#%d  %dx%d  x%d  %s", i, g.w, g.h, g.n, table.concat(g.where, " ")))
  for _, r in ipairs(g.rows) do print("   " .. r) end
end
