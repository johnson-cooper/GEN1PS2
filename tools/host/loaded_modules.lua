-- Host: which engine modules are loaded after Game:load + a few frames, grouped by directory, with source size. (run from upstream/)
package.path = "./?.lua;./?/init.lua;" .. package.path
dofile("../runtime/compat51.lua").install()
love = require("tests.love_stub"); _G.POKEPORT_TEST_CHILD = true
if os.getenv("BC") then dofile("../runtime/bytecode_loader.lua").install("../build/bytecode", function(p) local f = io.open(p, "rb"); if not f then return nil end local s = f:read("a"); f:close(); return s end) end
local base = {} for k in pairs(package.loaded) do base[k] = true end
local Data = require("src.core.Data"); Data:load()
local Game = require("src.core.Game"); Game:load({})
for i = 1, 120 do Game:update(1/60) end Game:draw()
local groups, total, n = {}, 0, 0
local function size(mod)
  local p = mod:gsub("%.", "/") .. ".lua"
  local f = io.open(p, "rb") or io.open(mod:gsub("%.", "/") .. "/init.lua", "rb")
  if not f then return 0 end
  local s = f:read("a"); f:close(); return #s
end
local list = {}
for k in pairs(package.loaded) do
  if not base[k] and (k:sub(1,4) == "src." or k:sub(1,5) == "data.") then
    local g = k:match("^(src%.[^.]+%.?[^.]*)") or k
    local sz = size(k)
    groups[g] = groups[g] or { n = 0, b = 0 }
    groups[g].n = groups[g].n + 1; groups[g].b = groups[g].b + sz
    total = total + sz; n = n + 1
    list[#list + 1] = { k, sz }
  end
end
local rows = {}
for g, v in pairs(groups) do rows[#rows + 1] = { g, v.n, v.b } end
table.sort(rows, function(a, b) return a[3] > b[3] end)
for i = 1, math.min(#rows, 28) do print(("%-34s %3d modules %8.0f KB"):format(rows[i][1], rows[i][2], rows[i][3] / 1024)) end
print(("TOTAL %d modules, %.0f KB source; Lua heap %.0f KB"):format(n, total / 1024, (function() collectgarbage(); collectgarbage(); return collectgarbage("count") end)()))
table.sort(list, function(a, b) return a[2] > b[2] end)
for i = 1, math.min(#list, 70) do print(("  big: %-40s %6.0f KB"):format(list[i][1], list[i][2] / 1024)) end
