local files = {}
for l in io.lines("local_game_data/closure_pruned.txt") do files[#files+1]=l end
local bad, n = 0, 0
for _, m in ipairs(files) do
  local p = "upstream/" .. m:gsub("%.", "/") .. ".lua"
  local f = io.open(p, "rb")
  if f then
    local s = f:read("a"); f:close(); n = n + 1
    local ok, err = load(s, "@" .. p, "t")
    if not ok then bad = bad + 1; print(err) end
  end
end
print(("checked=%d syntax_failures=%d"):format(n, bad))
