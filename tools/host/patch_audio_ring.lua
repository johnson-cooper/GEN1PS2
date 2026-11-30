-- One-shot source patch (already applied): ring-buffered music + locked mixer + low-data callback in native/ps2/audio.c.
local p = "native/ps2/audio.c"
local f = io.open(p, "rb"); local s = f:read("a"); f:close()
local function find(txt, init) local a, b = s:find(txt, init or 1, true); assert(a, txt); return a, b end
local function rep(old, new) local a, b = find(old); s = s:sub(1, a - 1) .. new .. s:sub(b + 1) end

local a1 = find("typedef struct {\n    FILE *f;\n    int active, paused, loop;")
local a2 = find("/* ---- Lua API ---- */")
local nb = io.open("tools/host/audio_ring_block.c", "rb"); local blk = nb:read("a"); nb:close()
s = s:sub(1, a1 - 1) .. blk .. s:sub(a2)

rep("    audio_stream_set_volume(100);\n    audio_ok = 1;",
[[    audio_stream_set_volume(100);
    { ee_sema_t sema; memset(&sema, 0, sizeof sema); sema.init_count = 1; sema.max_count = 1; mix_sema = CreateSema(&sema); }
    audio_ok = 1;
    rc = audio_stream_set_low_data_callback(8192, low_data_cb, NULL);
    printf("[audio] low-data callback registered: rc=%d, sema=%d\n", rc, mix_sema);]])

rep("    double vol = luaL_optnumber(L, 2, 1.0);\n    int slot = -1;", "    double vol = luaL_optnumber(L, 2, 1.0);\n    lock();\n    int slot = -1;")
rep("    lua_pushinteger(L, (lua_Integer)vo->serial * MAX_VOICES + slot + 1);\n    return 1;\n}",
    "    unlock();\n    lua_pushinteger(L, (lua_Integer)vo->serial * MAX_VOICES + slot + 1);\n    return 1;\n}")

rep("    music_close();\n    FILE *f = fopen(path, \"rb\");\n    if (!f) { lua_pushboolean(L, 0); lua_pushfstring(L, \"cannot open %s\", path); return 2; }\n    mus.f = f; mus.active = 1; mus.paused = 0; mus.loop = loop;\n    mus.vol = (int)(vol * 256.0);\n    mus.loopStart = ls < 0 ? 0 : ls;\n    mus.loopEnd = (le > 0 && le <= total) ? le : total;\n    mus.pos = 0; mus.bufPos = mus.bufLen = 0;\n    lua_pushboolean(L, 1);",
[[    FILE *f = fopen(path, "rb");
    lock();
    music_close();
    if (!f) { unlock(); lua_pushboolean(L, 0); lua_pushfstring(L, "cannot open %s", path); return 2; }
    mus.f = f; mus.paused = 0; mus.loop = loop; mus.eof = 0;
    mus.vol = (int)(vol * 256.0);
    mus.loopStart = ls < 0 ? 0 : ls;
    mus.loopEnd = (le > 0 && le <= total) ? le : total;
    mus.pos = 0; mus.rampIn = FADE;
    mus.head = mus.tail = 0;
    mus.active = 1;
    unlock();
    music_pump(); /* prefill the ring */
    lua_pushboolean(L, 1);]])
rep("static int a_music_stop(lua_State *L) { (void)L; music_close(); return 0; }",
    "static int a_music_stop(lua_State *L) { (void)L; lock(); music_close(); unlock(); return 0; }")

local u1 = find("static int a_update(lua_State *L)\n{")
local u2 = find("static int a_stats(lua_State *L)")
s = s:sub(1, u1 - 1) .. [[static int a_update(lua_State *L)
{
    if (!audio_ok) { lua_pushinteger(L, 0); return 1; }
    music_pump();
    lock();
    int queued = audio_stream_get_queued_bytes();
    last_queued = queued; last_avail = audio_stream_get_free_bytes();
    if (queued <= 0) underruns++;
    int wrote = fill_queue(NULL);
    unlock();
    lua_pushinteger(L, wrote);
    return 1;
}

]] .. s:sub(u2)

rep("    lua_pushinteger(L, peak_level); peak_level = 0;\n    return 9;",
    "    lua_pushinteger(L, peak_level); peak_level = 0;\n    lua_pushinteger(L, (lua_Integer)music_starved);\n    lua_pushinteger(L, (lua_Integer)cb_fills);\n    return 11;")
f = io.open(p, "wb"); f:write(s); f:close()
print("patched")
