-- Host (desktop) smoke test: boot the Gen1 Red engine headless under the PS2-config Lua.
-- Run from upstream/:  ../build/host/lua54f.exe ../tools/host/boot_red.lua
package.path = "./?.lua;./?/init.lua;" .. package.path
dofile("../runtime/compat51.lua").install()
love = require("tests.love_stub")
_G.POKEPORT_TEST_CHILD = true
local function step(name, f)
  local ok, err = xpcall(f, debug.traceback)
  print((ok and "OK   " or "FAIL ") .. name .. (ok and "" or ("\n" .. tostring(err))))
  return ok
end
local Data
step("Data:load", function() Data = require("src.core.Data"); Data:load() end)
step("maps present", function() assert(Data.maps.PALLET_TOWN) end)
local Game
step("require Game", function() Game = require("src.core.Game") end)
step("Game:load", function() Game:load({}) end)
step("update x120", function() for i = 1, 120 do Game:update(1/60) end end)
step("draw", function() Game:draw() end)
print(("lua heap KB: %.0f"):format(collectgarbage("count")))
