-- 3D Characters (PS2)
-- Switch for the native voxel character renderer (ps2.gfx3d). With this mod enabled and TILT on, character sprites
-- are replaced by extruded voxel meshes. All drawing is done natively by the PS2 runtime; this file only publishes
-- the settings. Disable the mod (or set CHARACTERS to OFF) to get the flat billboards back.
return function(mod)
  mod.options:define({
    { key = "enabled", label = "3D CHARACTERS", type = "choice", default = "on",
      choices = { { "ON", "on" }, { "OFF", "off" } } },
    { key = "depth", label = "BODY DEPTH", type = "choice", default = "3",
      choices = { { "THIN", "2" }, { "NORMAL", "3" }, { "THICK", "4" } } },
  })
  local Tilt = require("src.render.Tilt")
  local function publish()
    Tilt.ps2_voxel = {
      enabled = mod.options:get("enabled") ~= "off",
      depth = tonumber(mod.options:get("depth")) or 3,
    }
  end
  publish()
  mod.hooks:wrap("input.step", function(next, ...) publish() return next(...) end)
end
