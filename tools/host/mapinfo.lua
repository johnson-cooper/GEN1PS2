-- Print a map's size, warps and start info from the generated data. Usage (from upstream/): lua54f mapinfo.lua MAP_NAME
package.path = "./?.lua;./?/init.lua;" .. package.path
dofile("../runtime/compat51.lua").install()
love = require("tests.love_stub"); _G.POKEPORT_TEST_CHILD = true
local Data = require("src.core.Data"); Data:load()
local name = arg[1] or "REDS_HOUSE_2F"
local m = Data.maps[name]
for k, v in pairs(m) do if type(v) ~= "table" then print(k, v) end end
print("warps:") for i, w in ipairs(m.warps or {}) do print(i, w.x, w.y, w.destMap, w.destWarp or w.destWarpId) end
print("signs/objects:") for i, o in ipairs(m.objects or m.npcs or {}) do print(i, o.x, o.y, o.sprite or o.kind) end
local g = require("src.core.Game")
