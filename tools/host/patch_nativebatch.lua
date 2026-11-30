-- One-shot source patch (already applied): replaces the table-reading g_drawbatch with native batch storage.
local p = "native/ps2/main.c"
local f = io.open(p, "rb"); local s = f:read("a"); f:close()
local a = s:find("/* drawbatch(imgid, arr, n,", 1, true); assert(a, "start")
local b = s:find("/* scissor(x,y,w,h) in logical units; no args clears */", a, true); assert(b, "end")
-- the instrumentation patch put the statics + include above the function header; drop them too
local pre = s:sub(1, a - 1)
local nf = io.open("tools/host/drawbatch_native_block.c", "rb"); local new = nf:read("a"); nf:close()
s = pre .. new .. s:sub(b)
local function rep(old, newtxt)
  local x, y = s:find(old, 1, true); assert(x, old)
  s = s:sub(1, x - 1) .. newtxt .. s:sub(y + 1)
end
rep('{"drawbatch", g_drawbatch}', '{"drawbatch", g_drawbatch}, {"bnew", b_new}, {"bfree", b_free}, {"bclear", b_clear}, {"bcount", b_count}, {"bset", b_set}')
f = io.open(p, "wb"); f:write(s); f:close()
print("patched")
