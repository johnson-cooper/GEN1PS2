-- Report peak level per rendered PCM file (finds silent/garbage renders). Usage: lua pcm_stats.lua <audio_pcm dir> <subdir>
local dir, sub = arg[1], arg[2]
local p = io.popen('dir /b "' .. (dir .. "/" .. sub):gsub("/", "\\") .. '"')
local rows = {}
for name in p:lines() do
  local f = io.open(dir .. "/" .. sub .. "/" .. name, "rb")
  local data = f:read("a"); f:close()
  local n = #data // 2
  local peak, nz = 0, 0
  for i = 1, n, 7 do
    local v = string.unpack("<i2", data, (i - 1) * 2 + 1)
    if v < 0 then v = -v end
    if v > peak then peak = v end
    if v > 64 then nz = nz + 1 end
  end
  rows[#rows + 1] = { name, n, peak, nz }
end
p:close()
table.sort(rows, function(a, b) return a[3] < b[3] end)
for i = 1, math.min(#rows, 25) do print(("%-28s samples=%6d peak=%5d loudish=%d"):format(rows[i][1], rows[i][2], rows[i][3], rows[i][4])) end
print("files:", #rows)
