-- One-shot source patch (already applied): adds native ImageData support to native/ps2/main.c.
-- Kept for reference only; the change now lives in main.c.
local p = "native/ps2/main.c"
local f = io.open(p, "rb"); local s = f:read("a"); f:close()
local a = s:find("static int g_loadimage(lua_State *L)", 1, true); assert(a)
local b = s:find("/* ---- ps2.gfx ---- */", a, true); assert(b)
local nf = io.open("tools/host/imagedata_block.c", "rb"); local new = nf:read("a"); nf:close()
s = s:sub(1, a - 1) .. new .. s:sub(b)
s = s:gsub("static const luaL_Reg mem_fns", function()
  return [[static const luaL_Reg img_fns[] = {
    {"new", d_new}, {"load", d_load}, {"free", d_free}, {"clone", d_clone}, {"get", d_get}, {"set", d_set},
    {"map", d_map}, {"paste", d_paste}, {"toimage", d_toimage}, {"updateimage", d_updateimage}, {NULL, NULL}};
static const luaL_Reg mem_fns]]
end, 1)
s = s:gsub('    luaL_newlib%(L, mem_fns%); lua_setfield%(L, %-2, "mem"%);',
  function() return '    luaL_newlib(L, mem_fns); lua_setfield(L, -2, "mem");\n    luaL_newlib(L, img_fns); lua_setfield(L, -2, "img");' end, 1)
f = io.open(p, "wb"); f:write(s); f:close()
print("patched")
