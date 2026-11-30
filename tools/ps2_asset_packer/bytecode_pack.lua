-- Precompile the engine (src/**) and generated data tables (data/generated/*, data/*.lua) to Lua 5.4 bytecode
-- for the PS2 runtime. MUST be run with the PS2-configured host Lua (build/host/lua54f.exe: 64-bit int, 32-bit
-- float) so the bytecode header matches the console interpreter.
--
-- Output: <out>/<module path with dots>.luac . A debug-less ("stripped") dump drops line info and local names:
-- less memory per function, but runtime errors lose line numbers. Use --keep-debug for a debuggable pack.
--
-- Usage (from upstream/): ../build/host/lua54f.exe ../tools/ps2_asset_packer/bytecode_pack.lua <out_dir> [--keep-debug]
local outDir = arg[1]
assert(outDir, "usage: bytecode_pack.lua <out_dir> [--keep-debug]")
local strip = true
for i = 2, #arg do if arg[i] == "--keep-debug" then strip = false end end

-- engine areas the Red build never needs (same exclusions used for the closure estimate)
local EXCLUDE = { "game3", "game2", "gen2", "gen3", "Game3", "Game2", "/carts/", "/online/", "/link/", "save_convert",
  "/update/", "/net/", "Discord", "Launcher", "RomImporter", "Cart", "Trade", "Gba", "gba", "/rse/", "/recommend/",
  "/import/", "/sync/", "TouchSkin" }
local function excluded(path)
  for _, e in ipairs(EXCLUDE) do if path:find(e, 1, true) then return true end end
  return false
end

local IS_WIN = package.config:sub(1, 1) == "\\"   -- Windows or POSIX shell
local function mkdir(p)
  if host_mkdir then host_mkdir(p); return end   -- WebAssembly build: native helper, no shell
  if IS_WIN then os.execute('mkdir "' .. p:gsub("/", "\\") .. '" 2>nul')
  else os.execute('mkdir -p "' .. p .. '"') end
end
local function listFiles(dir)
  if host_listlua then return host_listlua(dir) end
  local out = {}
  local p = io.popen(IS_WIN and ('dir /s /b "' .. dir:gsub("/", "\\") .. '\\*.lua"')
    or ('find "' .. dir .. '" -name "*.lua"'))
  for line in p:lines() do out[#out + 1] = line:gsub("\\", "/") end
  p:close()
  return out
end

local cwd = (host_cwd and host_cwd() or io.popen(IS_WIN and "cd" or "pwd"):read("l") or ""):gsub("\\", "/")
local count, bytesIn, bytesOut, skipped, failed = 0, 0, 0, 0, 0
local function pack(abs, modName)
  local f = io.open(abs, "rb"); if not f then return end
  local src = f:read("a"); f:close()
  local fn, err = load(src, "@" .. modName:gsub("%.", "/") .. ".lua", "t")
  if not fn then failed = failed + 1; print("COMPILE FAIL", modName, err); return end
  local bc = string.dump(fn, strip)
  local rel = modName:gsub("%.", "/") .. ".luac"
  local dst = outDir .. "/" .. rel
  mkdir(dst:match("^(.*)/[^/]*$"))
  local o = assert(io.open(dst, "wb")); o:write(bc); o:close()
  count = count + 1; bytesIn = bytesIn + #src; bytesOut = bytesOut + #bc
end

mkdir(outDir)
for _, root in ipairs({ "src", "data" }) do
  for _, abs in ipairs(listFiles(root)) do
    local rel = abs:sub(#cwd + 2)
    if excluded("/" .. rel) then skipped = skipped + 1
    else
      local mod = rel:gsub("%.lua$", ""):gsub("/init$", ""):gsub("/", ".")
      pack(abs, mod)
    end
  end
end
print(("packed %d modules (%s): %.1f MB source -> %.1f MB bytecode; skipped %d; failed %d"):format(
  count, strip and "stripped" or "with debug info", bytesIn / 1048576, bytesOut / 1048576, skipped, failed))
