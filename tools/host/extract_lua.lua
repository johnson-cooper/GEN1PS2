-- Host-side run of upstream's authoritative Lua ROM extractor (src/import/RomExtractor.lua) for Red.
-- Writes data tables to <out>/data/generated/*.lua (image writes are skipped; images come from the Python step).
-- Usage (from upstream/): ../build/host/lua54f.exe ../tools/host/extract_lua.lua <rom.gb> <out_dir>
local romPath, outDir = arg[1], arg[2]
assert(romPath and outDir, "usage: extract_lua.lua <rom> <outdir>")
package.path = "./?.lua;./?/init.lua;" .. package.path
dofile("../runtime/compat51.lua").install()
love = require("tests.love_stub")

local IS_WIN = package.config:sub(1, 1) == "\\"   -- Windows or POSIX shell
local function mkdir(p)
  if host_mkdir then host_mkdir(p); return end   -- WebAssembly build: native helper, no shell
  if IS_WIN then os.execute('mkdir "' .. p:gsub("/", "\\") .. '" 2>nul')
  else os.execute('mkdir -p "' .. p .. '"') end
end
local function mkdirs(path)
  local dir = path:match("^(.*)/[^/]*$")
  if dir then mkdir(dir) end
end
local written = 0
package.loaded["src.import.CacheFs"] = {
  prefix = "",
  write = function(path, data)
    local full = outDir .. "/" .. path
    mkdirs(full)
    local f, err = io.open(full, "wb")
    if not f then return false, err end
    f:write(data); f:close(); written = written + 1
    return true
  end,
  read = function() return nil end,
}
local ImageWriter = require("src.import.ImageWriter")
ImageWriter.save = function() return true end

local f = assert(io.open(romPath, "rb")); local rom = f:read("a"); f:close()
local mf = assert(io.open("tools/rom_manifest.json", "rb")); local manifest = assert(require("src.link.Json").decode(mf:read("a"))); mf:close()
local Extractor = require("src.import.RomExtractor")
local ex = Extractor.new(rom, manifest, nil)
local t0 = os.clock()
local results = ex:run()
print(("lua extractor done: %d files written, %.1fs"):format(written, os.clock() - t0))
