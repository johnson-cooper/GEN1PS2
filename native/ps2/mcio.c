/*
 * Pokemon Red PS2 port - memory card file access (libmc) behind the same Lua `ps2.fs` calls.
 * Paths starting with "mc0:" are routed here from main.c; everything is synchronous (mcSync).
 *
 * Based on the Pokemon Gen 1 Recompilation Project by BOIS CLUB GAMES, LLC.
 * Original PS2 code.
 */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <malloc.h>
#include <kernel.h>
#include <libmc.h>

#include "lua.h"
#include "lauxlib.h"

#define MC_PORT 0
#define MC_SLOT 0
#define MC_FLAG_RDONLY 0x0001
#define MC_FLAG_WRONLY 0x0002
#define MC_FLAG_CREAT  0x0200
#define MC_FLAG_TRUNC  0x0400
#define MC_MAX_ENTRIES 128

static int mc_inited, mc_ready;
static sceMcTblGetDir mc_table[MC_MAX_ENTRIES] __attribute__((aligned(64)));

static int mcwait(void)
{
    int cmd = 0, res = 0;
    mcSync(MC_WAIT, &cmd, &res);
    return res;
}

static int mc_ensure(void)
{
    if (mc_ready) return 1;
    if (!mc_inited) { mcInit(MC_TYPE_MC); mc_inited = 1; }
    for (int attempt = 0; attempt < 3; attempt++) {
        int type = 0, freeb = 0, format = 0;
        mcGetInfo(MC_PORT, MC_SLOT, &type, &freeb, &format);
        int res = mcwait();
        printf("[mc] getinfo attempt %d: res=%d type=%d free=%d format=%d\n", attempt, res, type, freeb, format);
        if (res >= -1 && type == MC_TYPE_PS2 && format == MC_FORMATTED) { mc_ready = 1; return 1; }
    }
    return 0;
}

/* list a directory (pattern path, e.g. "/POKERED/*"); returns entry count or <0 */
static int mc_getdir(const char *pattern)
{
    memset(mc_table, 0, sizeof mc_table);
    mcGetDir(MC_PORT, MC_SLOT, pattern, 0, MC_MAX_ENTRIES, mc_table);
    return mcwait();
}

static void split_parent(const char *path, char *parent, size_t psz, const char **leaf)
{
    const char *slash = strrchr(path, '/');
    if (!slash || slash == path) { snprintf(parent, psz, "/"); *leaf = slash ? slash + 1 : path; return; }
    size_t n = (size_t)(slash - path);
    if (n >= psz) n = psz - 1;
    memcpy(parent, path, n); parent[n] = 0;
    *leaf = slash + 1;
}

/* kind: 0 missing, 1 file, 2 dir; size filled for files */
static int mc_stat(const char *path, long *size)
{
    if (!mc_ensure()) return 0;
    if (!strcmp(path, "/") || path[0] == 0) return 2;
    char parent[128], pattern[160];
    const char *leaf;
    split_parent(path, parent, sizeof parent, &leaf);
    snprintf(pattern, sizeof pattern, "%s%s*", parent, strcmp(parent, "/") ? "/" : "");
    int n = mc_getdir(pattern);
    for (int i = 0; i < n && i < MC_MAX_ENTRIES; i++) {
        if (!strcmp((const char *)mc_table[i].EntryName, leaf)) {
            if (mc_table[i].AttrFile & MC_ATTR_SUBDIR) return 2;
            if (size) *size = (long)mc_table[i].FileSizeByte;
            return 1;
        }
    }
    return 0;
}

int mcf_stat(lua_State *L, const char *path)
{
    long size = 0;
    int k = mc_stat(path, &size);
    if (k == 2) { lua_pushstring(L, "dir"); return 1; }
    if (k == 1) { lua_pushstring(L, "file"); lua_pushinteger(L, size); return 2; }
    lua_pushnil(L);
    return 1;
}

int mcf_mkdir(lua_State *L, const char *path)
{
    if (!mc_ensure()) { lua_pushboolean(L, 0); lua_pushinteger(L, -1); return 2; }
    if (mc_stat(path, NULL) == 2) { lua_pushboolean(L, 1); lua_pushinteger(L, 0); return 2; }
    mcMkDir(MC_PORT, MC_SLOT, path);
    int res = mcwait();
    lua_pushboolean(L, res >= 0 || mc_stat(path, NULL) == 2);
    lua_pushinteger(L, res);
    return 2;
}

int mcf_remove(lua_State *L, const char *path)
{
    if (!mc_ensure()) { lua_pushboolean(L, 0); return 1; }
    mcDelete(MC_PORT, MC_SLOT, path);
    int res = mcwait();
    lua_pushboolean(L, res >= 0);
    return 1;
}

int mcf_list(lua_State *L, const char *path)
{
    if (!mc_ensure()) { lua_pushnil(L); return 1; }
    char pattern[160];
    snprintf(pattern, sizeof pattern, "%s%s*", path, (path[0] && path[strlen(path) - 1] == '/') ? "" : "/");
    int n = mc_getdir(pattern);
    if (n < 0) { lua_pushnil(L); return 1; }
    lua_newtable(L);
    int out = 0;
    for (int i = 0; i < n && i < MC_MAX_ENTRIES; i++) {
        const char *name = (const char *)mc_table[i].EntryName;
        if (!strcmp(name, ".") || !strcmp(name, "..")) continue;
        lua_pushstring(L, name);
        lua_rawseti(L, -2, ++out);
    }
    return 1;
}

int mcf_read(lua_State *L, const char *path)
{
    if (!mc_ensure()) { lua_pushnil(L); lua_pushstring(L, "memory card not ready"); return 2; }
    mcOpen(MC_PORT, MC_SLOT, path, MC_FLAG_RDONLY);
    int fd = mcwait();
    if (fd < 0) { lua_pushnil(L); lua_pushfstring(L, "mcOpen %s failed (%d)", path, fd); return 2; }
    mcSeek(fd, 0, 2); /* to end */
    int size = mcwait();
    mcSeek(fd, 0, 0);
    mcwait();
    if (size < 0) size = 0;
    char *buf = memalign(64, ((size_t)size + 63) & ~63u);
    if (!buf) { mcClose(fd); mcwait(); lua_pushnil(L); lua_pushstring(L, "out of memory"); return 2; }
    int got = 0;
    while (got < size) {
        int chunk = size - got;
        if (chunk > 16384) chunk = 16384;
        mcRead(fd, buf + got, chunk);
        int r = mcwait();
        if (r <= 0) break;
        got += r;
    }
    mcClose(fd);
    mcwait();
    lua_pushlstring(L, buf, (size_t)got);
    free(buf);
    return 1;
}

static int mc_write_mode(lua_State *L, const char *path, int flags)
{
    size_t n;
    const char *d = luaL_checklstring(L, 2, &n);
    if (!mc_ensure()) { lua_pushboolean(L, 0); lua_pushstring(L, "memory card not ready"); return 2; }
    mcOpen(MC_PORT, MC_SLOT, path, flags);
    int fd = mcwait();
    if (fd < 0) { lua_pushboolean(L, 0); lua_pushfstring(L, "mcOpen %s failed (%d)", path, fd); return 2; }
    char *buf = memalign(64, 16384);
    if (!buf) { mcClose(fd); mcwait(); lua_pushboolean(L, 0); lua_pushstring(L, "out of memory"); return 2; }
    size_t done = 0;
    int bad = 0;
    while (done < n) {
        size_t chunk = n - done;
        if (chunk > 16384) chunk = 16384;
        memcpy(buf, d + done, chunk);
        mcWrite(fd, buf, (int)chunk);
        int r = mcwait();
        if (r != (int)chunk) { bad = 1; break; }
        done += chunk;
    }
    free(buf);
    mcClose(fd);
    mcwait();
    if (bad) { lua_pushboolean(L, 0); lua_pushfstring(L, "mcWrite %s failed", path); return 2; }
    lua_pushboolean(L, 1);
    return 1;
}
int mcf_write(lua_State *L, const char *path) { return mc_write_mode(L, path, MC_FLAG_WRONLY | MC_FLAG_CREAT | MC_FLAG_TRUNC); }
int mcf_append(lua_State *L, const char *path)
{
    /* libmc has no O_APPEND here: read existing, write whole */
    lua_pushvalue(L, 2);
    int r = mcf_read(L, path);
    if (r == 2) lua_pop(L, 2); /* nil, err: file did not exist */
    else {
        /* stack: ..., newdata, existing ; concat existing .. newdata into arg 2 */
        lua_insert(L, -2); /* existing, newdata */
        lua_concat(L, 2);
        lua_replace(L, 2);
    }
    return mc_write_mode(L, path, MC_FLAG_WRONLY | MC_FLAG_CREAT | MC_FLAG_TRUNC);
}

/* Explicit, dev-triggered format of the card in slot 0. Never called automatically. */
int mcf_format(lua_State *L)
{
    if (!mc_inited) { mcInit(MC_TYPE_MC); mc_inited = 1; }
    int type = 0, freeb = 0, format = 0;
    mcGetInfo(MC_PORT, MC_SLOT, &type, &freeb, &format);
    int res = mcwait();
    printf("[mc] format: before res=%d type=%d free=%d format=%d\n", res, type, freeb, format);
    if (type != MC_TYPE_PS2) { lua_pushboolean(L, 0); lua_pushstring(L, "no PS2 memory card in slot 1"); return 2; }
    mcFormat(MC_PORT, MC_SLOT);
    int fres = mcwait();
    mc_ready = 0;
    printf("[mc] mcFormat result=%d\n", fres);
    lua_pushboolean(L, fres >= 0);
    lua_pushinteger(L, fres);
    return 2;
}
