-- Host: Lua heap cost of each generated data table when loaded alone (from upstream/). 
package.path = "./?.lua;./?/init.lua;" .. package.path
local function kb() collectgarbage(); collectgarbage(); return collectgarbage("count") end
local rows = {}
local p = io.open('../local_game_data/names.txt')
for name in p:lines() do name = name:gsub('%s+', '')
  local base = kb()
  local f = loadfile("data/generated/" .. name)
  local t = f and f()
  local after = kb()
  rows[#rows + 1] = { name, after - base }
  t = nil
end
p:close()
table.sort(rows, function(a, b) return a[2] > b[2] end)
local total = 0
for _, r in ipairs(rows) do total = total + r[2]; print(("%-24s %8.0f KB"):format(r[1], r[2])) end
print(("total %8.0f KB"):format(total))
