package.path = "./?.lua;./?/init.lua;" .. package.path
dofile("../runtime/compat51.lua").install()
love = require("tests.love_stub"); _G.POKEPORT_TEST_CHILD = true
local function kb() collectgarbage(); collectgarbage(); return collectgarbage("count") end
local function mods() local n=0 for _ in pairs(package.loaded) do n=n+1 end return n end
local b = kb(); print(("baseline %.0f KB, %d modules"):format(b, mods()))
local Data = require("src.core.Data"); local a = kb(); print(("after require Data  %.0f KB"):format(a))
Data:load(); local c = kb(); print(("after Data:load      %.0f KB (+%.0f)"):format(c, c-a))
local per = {}
for k, v in pairs(Data) do
  if type(v) == "table" then
    -- rough: count via serialization-free table walk
    local seen, n = {}, 0
    local function walk(t) if seen[t] then return end seen[t]=true n=n+1 for _,x in pairs(t) do if type(x)=="table" then walk(x) end end end
    walk(v); per[#per+1] = {k, n}
  end
end
table.sort(per, function(x,y) return x[2]>y[2] end)
for i=1,8 do if per[i] then print("  table-nodes", per[i][1], per[i][2]) end end
local Game = require("src.core.Game"); local d = kb(); print(("after require Game  %.0f KB (+%.0f) modules=%d"):format(d, d-c, mods()))
Game:load({}); local e = kb(); print(("after Game:load      %.0f KB (+%.0f) modules=%d"):format(e, e-d, mods()))
for i=1,600 do Game:update(1/60) end Game:draw(); print(("after 600 updates   %.0f KB"):format(kb()))
