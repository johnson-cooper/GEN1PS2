-- One-shot source patch (already applied): route mc0: paths in ps2.fs through native/ps2/mcio.c; link libmc.
local p = "native/ps2/main.c"
local f = io.open(p, "rb"); local s = f:read("a"); f:close()
local decl = [[
/* memory card backend (native/ps2/mcio.c): paths are passed without the "mc0:" prefix */
int mcf_read(lua_State *L, const char *path);
int mcf_write(lua_State *L, const char *path);
int mcf_append(lua_State *L, const char *path);
int mcf_stat(lua_State *L, const char *path);
int mcf_mkdir(lua_State *L, const char *path);
int mcf_remove(lua_State *L, const char *path);
int mcf_list(lua_State *L, const char *path);
#define MC_PREFIX "mc0:"
#define IS_MC(path) (strncmp((path), MC_PREFIX, 4) == 0)

]]
local function patchFn(sig, call)
  local a, b = s:find(sig .. "\n{\n    const char *path = luaL_checkstring(L, 1);", 1, true)
  assert(a, sig)
  s = s:sub(1, b) .. "\n    if (IS_MC(path)) return " .. call .. "(L, path + 4);" .. s:sub(b + 1)
end
-- declarations before the first fs function (f_read)
local fa = s:find("static int f_read(lua_State *L)", 1, true); assert(fa)
s = s:sub(1, fa - 1) .. decl .. s:sub(fa)
patchFn("static int f_read(lua_State *L)", "mcf_read")
patchFn("static int f_write(lua_State *L)", "mcf_write")
patchFn("static int f_stat(lua_State *L)", "mcf_stat")
patchFn("static int f_mkdir(lua_State *L)", "mcf_mkdir")
patchFn("static int f_remove(lua_State *L)", "mcf_remove")
patchFn("static int f_list(lua_State *L)", "mcf_list")
patchFn("static int f_append(lua_State *L)", "mcf_append")
f = io.open(p, "wb"); f:write(s); f:close()

p = "ps2.yaml"
f = io.open(p, "rb"); s = f:read("a"); f:close()
local a, b = s:find("      - native/ps2/audio.c\n", 1, true); assert(a)
s = s:sub(1, b) .. "      - native/ps2/mcio.c\n" .. s:sub(b + 1)
a, b = s:find("libs: [lua54, audio, patches,", 1, true); assert(a)
s = s:sub(1, b) .. " mc," .. s:sub(b + 1)
f = io.open(p, "wb"); f:write(s); f:close()
print("patched")
