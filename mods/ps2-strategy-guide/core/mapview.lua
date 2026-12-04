-- Top-down schematic maps built from the engine's block data: terrain as runs of coloured rectangles plus markers.
-- No images, so a map costs only a few hundred numbers while it is shown.
local mod, use = ...
local R = use("render")
local D = use("gamedata")

local M = {}

-- kind: 1 wall/scenery, 2 floor/path, 3 tall grass, 4 water
local TERRAIN = { "cream", "paper", "green", "navy2" }
local TERRAIN_RGB = { { 150, 130, 96 }, { 236, 226, 196 }, { 104, 166, 82 }, { 88, 138, 214 } }
for i, c in ipairs(TERRAIN_RGB) do
  R.C["terrain" .. i] = { c[1] / 255, c[2] / 255, c[3] / 255 }
  TERRAIN[i] = "terrain" .. i
end

local MARK = {
  warp = { "red", "Door/stairs" }, item = { "gold", "Item" }, hidden = { "white", "Hidden item" },
  trainer = { "black", "Trainer" }, beaten = { "grey", "Beaten" }, mon = { "warn", "Pok\195\169mon" },
}
R.C.player = { 1, 0.12, 0.62 }
M.MARK = MARK

-- decode one map into { w, h (cells), runs = {x,y,len,kind,...}, marks = { {x,y,kind,label} }, exits = { "A Pewter Gym", ... } }
function M.build(game, id)
  local def = game.data.maps and game.data.maps[id]
  local ts = def and game.data.tilesets and game.data.tilesets[def.tileset]
  if not (def and ts) then return nil end
  local walk, water = {}, {}
  for _, t in ipairs(ts.walkable or {}) do walk[t] = true end
  local waterSets = game.data.field and game.data.field.waterTilesets
  local hasWater = true
  if type(waterSets) == "table" and next(waterSets) then
    hasWater = waterSets[def.tileset] and true or false
    for _, v in ipairs(waterSets) do if v == def.tileset then hasWater = true end end
  end
  if hasWater then
    for _, t in ipairs(ts.waterTiles or { 0x14 }) do water[t] = true end
    for _, t in ipairs(ts.shoreTiles or (def.tileset ~= "SHIP_PORT" and { 0x32, 0x48 }) or {}) do water[t] = true end
  end
  local grass = ts.grassTile
  local w, h = def.width * 2, def.height * 2
  local blocks, tiles, bw = def.blocks, ts.blocks, def.width
  local runs, n = {}, 0
  for cy = 0, h - 1 do
    local ty = cy * 2 + 1
    local start, kind = 0, nil
    for cx = 0, w do
      local k
      if cx < w then
        local block = tiles[(blocks[math.floor(ty / 4) * bw + math.floor(cx / 2) + 1] or def.borderBlock or 0) + 1]
        local t = block and block[(ty % 4) * 4 + ((cx * 2) % 4) + 1]
        k = water[t] and 4 or (t == grass and grass) and 3 or walk[t] and 2 or 1
      end
      if k ~= kind then
        if kind then
          runs[n + 1], runs[n + 2], runs[n + 3], runs[n + 4] = start, cy, cx - start, kind
          n = n + 4
        end
        start, kind = cx, k
      end
    end
  end

  local marks, exits, letters = {}, {}, {}
  local used = 0
  for _, wp in ipairs(def.warps or {}) do
    local dest = wp.destMap
    if dest == "LAST_MAP" then dest = nil end
    local name = dest and D.mapName(dest) or "Back outside"
    local letter = letters[name]
    if not letter and used < 26 then
      used = used + 1
      letter = string.char(64 + used)
      letters[name] = letter
      exits[#exits + 1] = letter .. " " .. name
    end
    marks[#marks + 1] = { x = wp.x, y = wp.y, kind = "warp", label = letter }
  end
  local save = game.save or {}
  for _, o in ipairs(def.objects or {}) do
    local key = id .. "_obj_" .. o.index
    if o.pokemon then
      marks[#marks + 1] = { x = o.x, y = o.y, kind = "mon" }
    elseif o.item and o.item ~= "0" and o.item ~= 0 then
      if not (save.itemsTaken and save.itemsTaken[key]) then marks[#marks + 1] = { x = o.x, y = o.y, kind = "item" } end
    elseif o.trainerClass then
      marks[#marks + 1] = { x = o.x, y = o.y, kind = save.defeatedTrainers and save.defeatedTrainers[key] and "beaten" or "trainer" }
    end
  end
  local hidden = game.data.field and game.data.field.hiddenItems and game.data.field.hiddenItems[id]
  for _, hi in ipairs(hidden or {}) do
    if not (save.hiddenTaken and save.hiddenTaken[id .. "_" .. hi.x .. "_" .. hi.y]) then
      marks[#marks + 1] = { x = hi.x, y = hi.y, kind = "hidden" }
    end
  end
  local edges = {}
  for _, dir in ipairs({ "north", "south", "west", "east" }) do
    local c = def.connections and def.connections[dir]
    if c then edges[dir] = D.mapName(c.map) end
  end
  local player
  local ow = game.overworld
  if ow and ow.map and ow.map.id == id and ow.player then player = { x = ow.player.cellX, y = ow.player.cellY } end
  return { id = id, w = w, h = h, runs = runs, marks = marks, exits = exits, edges = edges, player = player }
end

-- pixels per cell that makes the whole map fit the box; least = smallest cell worth reading (the map then scrolls)
function M.fit(map, boxW, boxH, least)
  return math.max(least or 1, math.min(16, math.floor(math.min(boxW / map.w, boxH / map.h))))
end

local function clipped(shapes, layer, color, x, y, w, h, bw, bh)
  local a, b = math.max(x, 0), math.max(y, 0)
  local c, d = math.min(x + w, bw), math.min(y + h, bh)
  if c > a and d > b then shapes:add(layer, color, a, b, c - a, d - b) end
end

-- the map's origin inside a bw x bh box whose top-left cell is (panX, panY)
local function origin(map, bw, bh, cell, panX, panY)
  local ox, oy = -panX * cell, -panY * cell
  if map.w * cell < bw then ox = math.floor((bw - map.w * cell) / 2) end
  if map.h * cell < bh then oy = math.floor((bh - map.h * cell) / 2) end
  return ox, oy
end

local function fill(map, shapes, bw, bh, cell, ox, oy)
  local runs = map.runs
  for i = 1, #runs, 4 do
    local y = oy + runs[i + 1] * cell
    if y + cell > 0 and y < bh then
      clipped(shapes, 1, TERRAIN[runs[i + 3]], ox + runs[i] * cell, y, runs[i + 2] * cell, cell, bw, bh)
    end
  end
  local size = math.max(3, math.min(cell, 10))
  for _, m in ipairs(map.marks) do
    local x = ox + m.x * cell + math.floor((cell - size) / 2)
    local y = oy + m.y * cell + math.floor((cell - size) / 2)
    if x >= 0 and y >= 0 and x + size <= bw and y + size <= bh then
      shapes:add(2, "black", x - 1, y - 1, size + 2, size + 2)
      shapes:add(3, MARK[m.kind][1], x, y, size, size)
    end
  end
end

-- draws the window of the map into the box; the geometry is rebuilt only when the view changes.
-- Returns the screen position of the map's origin (used for the exit letters).
function M.draw(map, bx, by, bw, bh, cell, panX, panY, blink)
  local ox, oy = origin(map, bw, bh, cell, panX, panY)
  local key = cell .. ":" .. ox .. ":" .. oy .. ":" .. bw .. ":" .. bh
  if map.key ~= key then
    if map.shapes then map.shapes:clear() else map.shapes = R.newShapes() end
    fill(map, map.shapes, bw, bh, cell, ox, oy)
    map.key = key
  end
  map.shapes:draw(bx, by)
  if map.player and blink then
    local s = math.max(3, math.min(cell, 10)) + 2
    local x = ox + map.player.x * cell + math.floor((cell - s) / 2)
    local y = oy + map.player.y * cell + math.floor((cell - s) / 2)
    if x >= 0 and y >= 0 and x + s <= bw and y + s <= bh then
      R.rect("white", bx + x - 2, by + y - 2, s + 4, s + 4)
      R.rect("player", bx + x, by + y, s, s)
    end
  end
  return bx + ox, by + oy
end

function M.release(map)
  if map and map.shapes then
    map.shapes:release()
    map.shapes, map.key = nil, nil
  end
end

-- exit letters as text, into a pen
function M.letters(map, pen, ox, oy, cell, bx, by, bw, bh)
  if cell < 6 then return end
  for _, m in ipairs(map.marks) do
    if m.kind == "warp" and m.label then
      local x, y = ox + m.x * cell + math.floor(cell / 2) + 4, oy + m.y * cell - 6
      if x >= bx and y >= by and x + 8 <= bx + bw and y + 14 <= by + bh then pen:text(m.label, x, y, "red") end
    end
  end
end

return M
