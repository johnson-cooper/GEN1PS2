/* The PS2 build's Lua (64-bit integers, 32-bit floats) for WebAssembly, used by the website to run the extractors and packers in the browser.
 * It is the stock lua.c plus three helpers the scripts use instead of shell commands (a browser has no shell):
 *   host_mkdir(path)      mkdir -p
 *   host_listlua(dir)     absolute paths of every *.lua below dir (relative to the current directory)
 *   host_cwd()            current directory
 * Build: web/build_lua.sh (Emscripten). Repeated callMain() runs are independent Lua states over the same in-memory file system. */
#include <dirent.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>
#include "lua.h"
#include "lauxlib.h"
#include "lualib.h"

static void web_openlibs(lua_State *L);
#define luaL_openlibs web_openlibs
#include "../tools/host/lua.c"
#undef luaL_openlibs

static int h_mkdir(lua_State *L) {
  char buf[1024];
  const char *p = luaL_checkstring(L, 1);
  size_t n = strlen(p);
  if (n >= sizeof buf) return luaL_error(L, "path too long");
  memcpy(buf, p, n + 1);
  for (size_t i = 1; i < n; i++)
    if (buf[i] == '/') { buf[i] = 0; mkdir(buf, 0777); buf[i] = '/'; }
  mkdir(buf, 0777);
  return 0;
}

static void walk(lua_State *L, const char *dir, int *idx) {
  DIR *d = opendir(dir);
  if (!d) return;
  struct dirent *e;
  while ((e = readdir(d))) {
    if (!strcmp(e->d_name, ".") || !strcmp(e->d_name, "..")) continue;
    char path[1024];
    snprintf(path, sizeof path, "%s/%s", dir, e->d_name);
    struct stat st;
    if (stat(path, &st) != 0) continue;
    if (S_ISDIR(st.st_mode)) walk(L, path, idx);
    else {
      size_t n = strlen(path);
      if (n > 4 && !strcmp(path + n - 4, ".lua")) { lua_pushstring(L, path); lua_rawseti(L, -2, (*idx)++); }
    }
  }
  closedir(d);
}

static int h_listlua(lua_State *L) {
  char cwd[512], top[1024];
  const char *dir = luaL_checkstring(L, 1);
  if (!getcwd(cwd, sizeof cwd)) cwd[0] = 0;
  snprintf(top, sizeof top, "%s/%s", cwd, dir);
  lua_newtable(L);
  int idx = 1;
  walk(L, top, &idx);
  return 1;
}

static int h_cwd(lua_State *L) {
  char cwd[512];
  if (!getcwd(cwd, sizeof cwd)) return 0;
  lua_pushstring(L, cwd);
  return 1;
}

static void web_openlibs(lua_State *L) {
  luaL_openlibs(L);
  lua_register(L, "host_mkdir", h_mkdir);
  lua_register(L, "host_listlua", h_listlua);
  lua_register(L, "host_cwd", h_cwd);
}
