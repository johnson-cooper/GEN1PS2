-- Host: do the lazy proxies break boot/update/draw, and which get materialized? (run from upstream/)
package.path = "./?.lua;./?/init.lua;" .. package.path
dofile("../runtime/compat51.lua").install()
love = require("tests.love_stub"); _G.POKEPORT_TEST_CHILD = true
ps2 = { log = print }
local lazy = dofile("../runtime/lazy_modules.lua"); lazy.install(function(m) print("USED", m) end)
local Data = require("src.core.Data"); Data:load()
local Game = require("src.core.Game"); Game:load({})
for i = 1, 300 do Game:update(1/60) end Game:draw()
collectgarbage(); collectgarbage()
local n = 0 for _ in pairs(lazy.used) do n = n + 1 end print(("null-module host check ok; Lua heap %.0f KB; distinct fields used: %d"):format(collectgarbage("count"), n))
