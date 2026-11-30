-- One-shot source patch (already applied): inserts g_drawbatch into native/ps2/main.c and registers it.
local p = "native/ps2/main.c"
local f = io.open(p, "rb"); local s = f:read("a"); f:close()
local marker = "/* scissor(x,y,w,h) in logical units; no args clears */"
local a = s:find(marker, 1, true); assert(a, "marker")
local nf = io.open("tools/host/drawbatch_block.c", "rb"); local new = nf:read("a"); nf:close()
s = s:sub(1, a - 1) .. new .. s:sub(a)
local ra, rb = s:find('{"image", g_image}', 1, true); assert(ra, "reg")
s = s:sub(1, rb) .. ', {"drawbatch", g_drawbatch}' .. s:sub(rb + 1)
f = io.open(p, "wb"); f:write(s); f:close()
print("patched")
