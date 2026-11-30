-- One-shot source patch (already applied): inserts d_remap into native/ps2/main.c and registers ps2.img.remap.
local p = "native/ps2/main.c"
local f = io.open(p, "rb"); local s = f:read("a"); f:close()
local marker = "static const luaL_Reg img_fns[] = {"
local a = s:find(marker, 1, true); assert(a, "marker")
local nf = io.open("tools/host/remap_block.c", "rb"); local new = nf:read("a"); nf:close()
s = s:sub(1, a - 1) .. new .. s:sub(a)
local x, y = s:find('{"updateimage", d_updateimage}', 1, true); assert(x, "reg")
s = s:sub(1, y) .. ', {"remap", d_remap}' .. s:sub(y + 1)
f = io.open(p, "wb"); f:write(s); f:close()
print("patched")
