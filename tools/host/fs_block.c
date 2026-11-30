/* ---- ps2.fs extras: stat / mkdir / remove / list (used by the save-game backend) ---- */
#include <sys/stat.h>
#include <dirent.h>
#include <unistd.h>
#include <errno.h>

/* stat(path) -> "file", size | "dir" | nil */
static int f_stat(lua_State *L)
{
    const char *path = luaL_checkstring(L, 1);
    struct stat st;
    if (stat(path, &st) == 0) {
        if (S_ISDIR(st.st_mode)) { lua_pushstring(L, "dir"); return 1; }
        lua_pushstring(L, "file");
        lua_pushinteger(L, (lua_Integer)st.st_size);
        return 2;
    }
    /* some devices (mc0:) only answer for files through open(); try it */
    FILE *f = fopen(path, "rb");
    if (f) {
        fseek(f, 0, SEEK_END);
        long n = ftell(f);
        fclose(f);
        lua_pushstring(L, "file");
        lua_pushinteger(L, (lua_Integer)n);
        return 2;
    }
    DIR *d = opendir(path);
    if (d) { closedir(d); lua_pushstring(L, "dir"); return 1; }
    lua_pushnil(L);
    return 1;
}
static int f_mkdir(lua_State *L)
{
    const char *path = luaL_checkstring(L, 1);
    int rc = mkdir(path, 0777);
    lua_pushboolean(L, rc == 0 || errno == EEXIST);
    lua_pushinteger(L, rc == 0 ? 0 : errno);
    return 2;
}
static int f_remove(lua_State *L)
{
    const char *path = luaL_checkstring(L, 1);
    int rc = remove(path);
    if (rc != 0) rc = unlink(path);
    if (rc != 0) rc = rmdir(path);
    lua_pushboolean(L, rc == 0);
    return 1;
}
/* list(path) -> array of names (no "." / "..") or nil */
static int f_list(lua_State *L)
{
    const char *path = luaL_checkstring(L, 1);
    DIR *d = opendir(path);
    if (!d) { lua_pushnil(L); return 1; }
    lua_newtable(L);
    int n = 0;
    struct dirent *e;
    while ((e = readdir(d)) != NULL) {
        if (!strcmp(e->d_name, ".") || !strcmp(e->d_name, "..")) continue;
        lua_pushstring(L, e->d_name);
        lua_rawseti(L, -2, ++n);
    }
    closedir(d);
    return 1;
}
static int f_append(lua_State *L)
{
    const char *path = luaL_checkstring(L, 1);
    size_t n;
    const char *d = luaL_checklstring(L, 2, &n);
    FILE *f = fopen(path, "ab");
    if (!f) { lua_pushboolean(L, 0); lua_pushfstring(L, "cannot open %s", path); return 2; }
    size_t w = fwrite(d, 1, n, f);
    fclose(f);
    lua_pushboolean(L, w == n);
    return 1;
}

