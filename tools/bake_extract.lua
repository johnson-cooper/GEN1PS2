-- Rebuild the per-map baked files from an emulator log: the bake run (runtime/bake.flag) prints every map's data as hex lines
--   [lua] BAKEDATA <MAP_ID> <chunk> <chunks> <hex>
-- Usage: lua54f.exe tools/bake_extract.lua <emulog.txt> <out_dir>      (writes <out_dir>/elev/<MAP_ID>.bin)
-- The files are derived from the player's own game data and are not meant to be distributed.
local logPath, outDir = arg[1], arg[2]
assert(logPath and outDir, "usage: bake_extract.lua <emulog.txt> <out_dir>")
local parts, order = {}, {}
for line in io.lines(logPath) do
  local id, ci, n, hex = line:match("BAKEDATA (%S+) (%d+) (%d+) (%x+)")
  if id then
    local e = parts[id]
    if not e then e = { n = tonumber(n), chunks = {} }; parts[id] = e; order[#order + 1] = id end
    e.chunks[tonumber(ci)] = hex   -- a map visited twice just overwrites with identical data
  end
end
local okc, bad = 0, 0
os.execute('mkdir "' .. outDir .. '\\elev" 2>nul')
for _, id in ipairs(order) do
  local e = parts[id]
  local complete = true
  for i = 1, e.n do if not e.chunks[i] then complete = false end end
  if complete then
    local hex = table.concat(e.chunks, "", 1, e.n)
    local bytes = hex:gsub("%x%x", function(h) return string.char(tonumber(h, 16)) end)
    local fh = assert(io.open(outDir .. "/elev/" .. id .. ".bin", "wb")); fh:write(bytes); fh:close()
    okc = okc + 1
  else
    bad = bad + 1
    print("incomplete: " .. id)
  end
end
print(string.format("wrote %d map files, %d incomplete", okc, bad))
