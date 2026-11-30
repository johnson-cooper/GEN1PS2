-- One-shot source patch (already applied): per-call timing/emit counters for drawbatch, exposed via ps2.gfx.stats().
local p = "native/ps2/main.c"
local f = io.open(p, "rb"); local s = f:read("a"); f:close()
local function rep(old, new)
  local a, b = s:find(old, 1, true); assert(a, old)
  s = s:sub(1, a - 1) .. new .. s:sub(b + 1)
end
rep("static int g_drawbatch(lua_State *L)\n{", "static double db_time; static unsigned db_emit, db_cull, db_calls;\n#include <time.h>\nstatic int g_drawbatch(lua_State *L)\n{\n    clock_t db_t0 = clock();")
rep("        if (x2 <= 0.0f || y2 <= 0.0f || x1 >= LOGICAL_W || y1 >= LOGICAL_H) continue; /* cull */",
    "        if (x2 <= 0.0f || y2 <= 0.0f || x1 >= LOGICAL_W || y1 >= LOGICAL_H) { db_cull++; continue; } /* cull */\n        db_emit++;")
rep("    gs->PrimAlphaEnable = GS_SETTING_OFF;\n    return 0;\n}\n\n/* scissor(x,y,w,h)", "    gs->PrimAlphaEnable = GS_SETTING_OFF;\n    db_calls++;\n    db_time += (double)(clock() - db_t0) / CLOCKS_PER_SEC;\n    return 0;\n}\n\n/* scissor(x,y,w,h)")
rep("    lua_pushinteger(L, tex_uploads);\n    return 4;", "    lua_pushinteger(L, tex_uploads);\n    lua_pushnumber(L, db_time * 1000.0); lua_pushinteger(L, db_emit); lua_pushinteger(L, db_cull); lua_pushinteger(L, db_calls);\n    db_time = 0; db_emit = db_cull = db_calls = 0;\n    return 8;")
f = io.open(p, "wb"); f:write(s); f:close()
print("patched")
