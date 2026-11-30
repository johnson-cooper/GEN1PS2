-- One-shot source patch (already applied): extra ps2.fs functions + memory-card IOP modules in native/ps2/main.c.
local p = "native/ps2/main.c"
local f = io.open(p, "rb"); local s = f:read("a"); f:close()
local function rep(old, new) local a, b = s:find(old, 1, true); assert(a, old); s = s:sub(1, a - 1) .. new .. s:sub(b + 1) end
local nf = io.open("tools/host/fs_block.c", "rb"); local blk = nf:read("a"); nf:close()
rep("static const luaL_Reg fs_fns[] = {", blk .. "static const luaL_Reg fs_fns[] = {")
rep('{"read", f_read}, {"write", f_write}, {NULL, NULL}};',
    '{"read", f_read}, {"write", f_write}, {"stat", f_stat}, {"mkdir", f_mkdir}, {"remove", f_remove},\n    {"list", f_list}, {"append", f_append}, {NULL, NULL}};')
-- memory card modules right after pad modules
rep('    int idp = SifLoadModule("rom0:PADMAN", 0, NULL);',
    '    int idp = SifLoadModule("rom0:PADMAN", 0, NULL);\n    int idm = SifLoadModule("rom0:MCMAN", 0, NULL);\n    int ids2 = SifLoadModule("rom0:MCSERV", 0, NULL);\n    printf("[ps2] memory card modules: mcman id=%d mcserv id=%d\\n", idm, ids2);')
f = io.open(p, "wb"); f:write(s); f:close()
print("patched")
