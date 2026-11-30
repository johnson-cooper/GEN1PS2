-- 3D World (PS2). Publishes its settings for the native renderer (native/ps2/main.c draw_box, runtime/bootstrap.lua): solid scenery
-- becomes volumes in TILT view, with the tile art folded up onto the front face, a roof, optional side walls and cast shadows.
-- Nothing is drawn from Lua; with the mod disabled or absent the engine's tilted ground is drawn exactly as before.
return function(mod)
  mod.options:define({
    { key = "enabled", label = "3D WORLD", type = "choice", default = "on", choices = { { "ON", "on" }, { "OFF", "off" } } },
    { key = "height", label = "HEIGHT", type = "choice", default = "6", choices = { { "LOW", "4" }, { "NORMAL", "6" }, { "TALL", "8" } } },
    { key = "shadows", label = "SHADOWS", type = "choice", default = "off", choices = { { "OFF", "off" }, { "ON", "on" } } },
    { key = "sides", label = "SIDE WALLS", type = "choice", default = "on", choices = { { "ON", "on" }, { "OFF", "off" } } },
    -- World curvature: the ground rolls away from the player like a small planet (Animal Crossing style). Costs about nothing: it is one extra multiply per projected row.
    { key = "curve", label = "CURVE", type = "choice", default = "off", choices = { { "OFF", "off" }, { "LOW", "low" }, { "MEDIUM", "medium" }, { "HIGH", "high" } } },
  })
  local Tilt = require("src.render.Tilt")
  -- Tile classes per tileset id (tile id -> what the art depicts), the data-driven replacement for guessing from colours. The class names and the tile
  -- ids follow the shape profile of the PotatoVoxel reference mod (data/voxel_heights.lua, hand-authored there); the native renderer (draw_box) builds the shape
  -- for each class: ledge = a low lip with its art on top, cliff = a low wall, tree = stacked dome, bollard = stone drum, post = narrow drum, sign = flat top.
  local TILE_CLASSES = {
    OVERWORLD = {
      ledge = { 13, 29, 55 }, cliff = { 2, 17, 19, 30, 36, 39, 52, 53, 54 }, tree = { 64, 65, 80, 81 },
      bollard = { 42, 43, 58, 59 },
      post = { 14, 85 }, sign = { 70, 71, 86, 87 },
    },
    FOREST = { ledge = { 46 }, sign = { 33, 34, 49, 50 } },
    INTERIOR = { table = { 17,18,33,34,63,64,72,73,74,75,76,77,78,79,81,82,91,92 } },
    -- interiors (PotatoVoxel profile): furniture whose art is drawn from above lies on a low top face; potted plants are thin standees
    HOUSE = {
      table = { 38, 39, 41, 47, 54, 57, 58, 59, 60, 80, 81, 82, 83 }, stool = { 2, 3, 18, 19 }, prop = { 8, 9, 10, 11, 24, 25, 26, 27 },
    },
    REDS_HOUSE_1 = { table = { 38, 39, 40, 41, 42, 43, 44, 54, 55, 56, 57, 58, 59, 60 }, stool = { 2, 3, 18, 19, 12, 13, 28, 29 } },
    REDS_HOUSE_2 = {
      table = { 38, 39, 41, 42, 43, 44, 50, 51, 58, 59, 60, 66, 67 }, bed = { 45, 46, 47, 61, 62, 63 }, stool = { 2, 3, 18, 19, 10, 11, 26, 27, 14, 15, 30, 31 },
      prop = { 8, 9, 24, 25, 68, 69, 70, 71 },
    },
    POKECENTER = { cliff = { 4, 5, 16, 20, 21, 41 }, counter = { 8, 10, 24, 25, 56, 90, 91, 37, 39, 43, 53, 58, 59, 74, 75, 76, 77, 6, 22 }, table = { 9, 88 }, prop = { 7, 13, 72, 73, 32, 33, 34, 35, 48, 49, 50, 51 } },
    MART = { counter = { 8, 14, 15, 16, 24, 25, 30, 31, 41, 56, 89 }, prop = { 32, 33, 34, 35, 48, 49, 50, 51 } },
    LAB = { table = { 2, 3, 4, 5, 18, 19, 20, 21, 58, 72, 73, 80, 81, 82, 83, 84 }, stool = { 6, 7, 14, 15, 22, 23, 30, 31 } },
    FACILITY = { prop = { 5, 6, 7, 15, 21, 22, 23, 31 } },   -- Silph Co. lobby plants (4-row pot + leaves): keyed standees, not boxes of leaf noise
    GYM = { prop = { 7, 8, 23, 24 }, stool = { 11, 12, 27, 28 } },   -- Vermilion trash cans: low, art on top   -- gym boulders: upright keyed standees, not stacked boxes
    CAVERN = { cliff = { 2, 3, 18, 19, 12, 13, 28, 29, 14, 15, 30, 31, 6, 39, 36, 1 }, cave = { 4, 5, 16, 17, 23, 40, 41, 49 } },   -- 4/5/16/17/23/40/41/49: Mt Moon's rock wall pieces (box dump)
  }
  -- Match a complete roof course and both bottom corners before assigning a profile.
  -- Heights are eighths of the selected lift. Facade rows retain their original art order.
  local BUILDINGS = {
    { left=5, insetLeft=6, inner=7, insetRight=8, right=9, rows=4, roof=2, eave=0, wall=13, ridge=7, side=58, steps=3 },
    { left=5, insetLeft=6, inner=7, insetRight=8, right=9, rows=6, roof=2, eave=0, wall=18, ridge=8, side=58, steps=3 },
    { left=5, insetLeft=6, inner=83, insetRight=8, right=9, rows=8, roof=3, eave=1, wall=22, ridge=5, side=48, steps=3 },
    { left=76, inner=83, right=77, rows=8, roof=3, eave=1, wall=22, ridge=2, side=48, steps=2 },
    -- Additional four-row storeys reuse the middle facade band.
    { left=76, inner=83, right=77, rows=10, tower=true, roof=3, eave=1, wall=34, ridge=0, side=48, steps=0 },
    { left=5, insetLeft=6, inner=83, insetRight=8, right=9, rows=8, depth=12, roof=3, eave=1, wall=24, ridge=5, side=48, steps=3 },
  }
  local function publish()
    Tilt.ps2_world = {
      enabled = mod.options:get("enabled") ~= "off",
      height = tonumber(mod.options:get("height")) or 6,
      shadows = mod.options:get("shadows") == "on",
      sides = mod.options:get("sides") ~= "off",
      curve = ({ low = 0.05, medium = 0.10, high = 0.18 })[mod.options:get("curve")] or 0,
      tile_classes = TILE_CLASSES,
      buildings = BUILDINGS,
      groundTiles = { [1]=true, [20]=true, [35]=true, [44]=true, [50]=true, [51]=true, [57]=true, [84]=true, [91]=true },
    }
  end
  publish()
  mod.hooks:wrap("input.step", function(next, ...) publish() return next(...) end)
end
