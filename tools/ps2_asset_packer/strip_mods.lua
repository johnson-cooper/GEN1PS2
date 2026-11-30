-- Precompile every .lua under a mods dir to stripped Lua 5.4 bytecode IN PLACE (run on the install copy in mods/, never on
-- mods_src). Requires PS2_ALLOW_BYTECODE_MODS (runtime/bootstrap.lua) and the host Lua with the PS2 number format
-- (build/host/lua54f.exe). Usage: lua54f.exe strip_mods.lua <mods_dir>
local root = assert(arg[1], "usage: strip_mods.lua <mods_dir>")
local n, before, after, failed = 0, 0, 0, 0
for f in io.popen('dir /s /b "' .. root:gsub("/", "\\") .. '\\*.lua"'):lines() do
  local h = io.open(f, "rb"); local src = h:read("a"); h:close()
  if src:sub(1, 1) ~= "\27" then
    local fn, err = load(src, "@" .. f:gsub("\\", "/"):match("mods/(.*)$"), "t")
    if fn then
      local bc = string.dump(fn, true)
      h = io.open(f, "wb"); h:write(bc); h:close()
      n = n + 1; before = before + #src; after = after + #bc
    else failed = failed + 1; print("SKIP (compile failed)", f, err) end
  end
end
print(("stripped %d files: %.2f MB -> %.2f MB, %d skipped"):format(n, before / 1048576, after / 1048576, failed))
