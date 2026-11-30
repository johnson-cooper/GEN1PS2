/*
 * Pokemon Red PS2 port - native entry point.
 *
 * Based on the Pokemon Gen 1 Recompilation Project by BOIS CLUB GAMES, LLC
 * (https://github.com/bryanthaboi/gen1recomp). Original PS2 bootstrap code.
 *
 * Provides: gsKit 2D rendering with PNG textures, libpad input, stdio file access and an
 * embedded Lua 5.4 interpreter exposing a small `ps2` table to Lua (see runtime/).
 */
#include <stdio.h>
#include "bootdev.h"
#include <stdlib.h>
#include <string.h>
#include <malloc.h>
#include <time.h>
#include <unistd.h>
#include <stdint.h>
#include <math.h>
#include <kernel.h>
#include <sifrpc.h>
#include <loadfile.h>
#include <iopcontrol.h>
#include <iopheap.h>
#include <libpad.h>
#include <gsKit.h>
#include <gsInline.h>
#include <dmaKit.h>
#include <png.h>

#include "lua.h"
#include "lauxlib.h"
#include "lualib.h"

#define LOGICAL_W 160
#define LOGICAL_H 144
#define MAX_IMAGES 1024

static GSGLOBAL *gs;
static char padbuf[256] __attribute__((aligned(64)));
static int pad_ok;
static u32 pad_prev;
static size_t lua_cur, lua_peak, lua_allocs, lua_fails;

/* ---- tracked Lua allocator: size-class pool for small blocks, malloc for big ones ----
   Measured under PCSX2: newlib malloc costs about 7 us per small block and free() about 4 us, so a frame's garbage and every
   GC cycle (which frees it) cost milliseconds to hundreds of ms. Lua hands the allocator the old block size, so small blocks
   need no header: 8-byte size classes up to 512 bytes, carved from 256 KB slabs, freed blocks go on a per-class free list.
   Slabs are never returned (steady-state Lua workloads reuse them), which also saves the 8-16 byte malloc header per block. */
#define POOL_MAX 512
#define POOL_CLASSES (POOL_MAX / 8)
#define SLAB_SIZE (256 * 1024)
typedef struct FreeNode { struct FreeNode *next; } FreeNode;
static FreeNode *pool_free[POOL_CLASSES + 1];
static unsigned char *slab_cur, *slab_end;
static size_t slab_total;

static void *pool_alloc(size_t n)
{
    size_t c = (n + 7) >> 3;
    FreeNode *f = pool_free[c];
    if (f) { pool_free[c] = f->next; return f; }
    size_t sz = c << 3;
    if ((size_t)(slab_end - slab_cur) < sz) {
        /* hand the slab remainder to the free lists so it is not wasted */
        while ((size_t)(slab_end - slab_cur) >= 8) {
            size_t rem = (size_t)(slab_end - slab_cur), rc = rem >> 3;
            if (rc > POOL_CLASSES) rc = POOL_CLASSES;
            FreeNode *r = (FreeNode *)slab_cur; r->next = pool_free[rc]; pool_free[rc] = r; slab_cur += rc << 3;
        }
        unsigned char *slab = (unsigned char *)malloc(SLAB_SIZE);
        if (!slab) return NULL;
        slab_cur = slab; slab_end = slab + SLAB_SIZE; slab_total += SLAB_SIZE;
    }
    void *p = slab_cur; slab_cur += sz;
    return p;
}
static void pool_release(void *p, size_t n)
{
    size_t c = (n + 7) >> 3;
    FreeNode *f = (FreeNode *)p; f->next = pool_free[c]; pool_free[c] = f;
}
static void *l_alloc(void *ud, void *ptr, size_t osize, size_t nsize)
{
    (void)ud;
    if (ptr == NULL) osize = 0; /* with no block, osize is a type tag, not a size */
    if (nsize == 0) {
        if (ptr) { lua_cur -= osize; if (osize <= POOL_MAX) pool_release(ptr, osize); else free(ptr); }
        return NULL;
    }
    void *np;
    if (ptr == NULL) {
        np = nsize <= POOL_MAX ? pool_alloc(nsize) : malloc(nsize);
    } else if (osize <= POOL_MAX && nsize <= POOL_MAX) {
        if (((osize + 7) >> 3) == ((nsize + 7) >> 3)) np = ptr;
        else { np = pool_alloc(nsize); if (np) { memcpy(np, ptr, osize < nsize ? osize : nsize); pool_release(ptr, osize); } }
    } else if (osize > POOL_MAX && nsize > POOL_MAX) {
        np = realloc(ptr, nsize);
    } else {
        np = nsize <= POOL_MAX ? pool_alloc(nsize) : malloc(nsize);
        if (np) { memcpy(np, ptr, osize < nsize ? osize : nsize); if (osize <= POOL_MAX) pool_release(ptr, osize); else free(ptr); }
    }
    if (!np) { lua_fails++; return NULL; }
    lua_cur = lua_cur - osize + nsize;
    if (lua_cur > lua_peak) lua_peak = lua_cur;
    lua_allocs++;
    return np;
}

static int l_panic(lua_State *L)
{
    printf("[ps2] LUA PANIC: %s\n", lua_tostring(L, -1));
    return 0;
}

/* ---- viewport: 160x144 logical, integer-scaled and centred ---- */
static int vp_scale = 3;
static float vp_ox, vp_oy;
static void viewport_update(void)
{
    int sx = gs->Width / LOGICAL_W, sy = gs->Height / LOGICAL_H;
    vp_scale = sx < sy ? sx : sy;
    if (vp_scale < 1) vp_scale = 1;
    vp_ox = (float)((int)(gs->Width - LOGICAL_W * vp_scale) / 2);
    vp_oy = (float)((int)(gs->Height - LOGICAL_H * vp_scale) / 2);
}

/* ---- image store + VRAM texture pool ---- */
typedef struct {
    int w, h;          /* real size */
    int pw, ph;        /* padded power-of-two size */
    u32 *px;           /* RGBA8888, pw*ph, 64-byte aligned */
    u32 vram;          /* byte offset in GS VRAM when resident */
    u32 gen;           /* pool generation in which it is resident (0 = not resident) */
    u32 size;
} Img;
static Img imgs[MAX_IMAGES];
static int n_imgs;
static u32 pool_base, pool_size, pool_off, pool_gen = 1;
static size_t img_bytes;
static unsigned pool_flushes, tex_uploads;

static int pow2_ceil(int v) { int p = 8; while (p < v) p <<= 1; return p; }

static void pool_init(void)
{
    u32 sz = 1536 * 1024;
    for (;;) {
        pool_base = gsKit_vram_alloc(gs, sz, GSKIT_ALLOC_USERBUFFER);
        if (pool_base != GSKIT_ALLOC_ERROR || sz <= 256 * 1024) break;
        sz -= 128 * 1024;
    }
    pool_size = (pool_base == GSKIT_ALLOC_ERROR) ? 0 : sz;
    printf("[ps2] texture pool base=%u size=%u KB\n", (unsigned)pool_base, (unsigned)(pool_size / 1024));
}

static int ensure_resident(Img *im, GSTEXTURE *t)
{
    memset(t, 0, sizeof *t);
    t->Width = im->pw; t->Height = im->ph; t->PSM = GS_PSM_CT32;
    t->TBW = (im->pw + 63) / 64; t->Mem = im->px; t->Filter = GS_FILTER_NEAREST;
    if (im->gen != pool_gen) {
        u32 need = (im->size + 255u) & ~255u;
        if (pool_off + need > pool_size) {
            /* pool full: draw everything queued so far, wait for the GS, then recycle the pool */
            gsKit_queue_exec(gs);
            gsKit_finish();
            pool_gen++;
            pool_off = 0;
            pool_flushes++;
            if (need > pool_size) return 0;
        }
        im->vram = pool_base + pool_off;
        pool_off += need;
        im->gen = pool_gen;
        t->Vram = im->vram;
        gsKit_texture_upload(gs, t);
        tex_uploads++;
    }
    t->Vram = im->vram;
    return 1;
}

/* Decode a PNG file to a malloc'd RGBA8 buffer (w*h*4). Returns NULL and fills err on failure. */
static unsigned char *decode_png_rgba(const char *path, int *w, int *h, char *err, size_t errsz)
{
    /* The emulator's host: file system now and then returns a bogus size or a short read under load; retry a few times before giving up. */
    FILE *f = NULL; long n = 0; unsigned char *file = NULL; size_t got = 0;
    for (int attempt = 0; attempt < 4; attempt++) {
        f = fopen(path, "rb");
        if (!f) continue;
        fseek(f, 0, SEEK_END);
        n = ftell(f);
        fseek(f, 0, SEEK_SET);
        if (n <= 0 || n > 64L * 1024 * 1024) { fclose(f); f = NULL; continue; }
        file = malloc((size_t)n);
        if (!file) { fclose(f); f = NULL; continue; }
        got = fread(file, 1, (size_t)n, f);
        fclose(f);
        if (got == (size_t)n) break;
        free(file); file = NULL; f = NULL;
    }
    if (!file) { snprintf(err, errsz, "cannot read %s", path); return NULL; }
    png_image pi;
    memset(&pi, 0, sizeof pi);
    pi.version = PNG_IMAGE_VERSION;
    if (!png_image_begin_read_from_memory(&pi, file, got)) {
        free(file); snprintf(err, errsz, "png header: %s", pi.message); return NULL;
    }
    pi.format = PNG_FORMAT_RGBA;
    unsigned char *px = malloc((size_t)pi.width * pi.height * 4);
    if (!px || !png_image_finish_read(&pi, NULL, px, 0, NULL)) {
        free(file); free(px); snprintf(err, errsz, "png decode: %s", pi.message); return NULL;
    }
    free(file);
    *w = pi.width; *h = pi.height;
    return px;
}

/* Register an RGBA8 buffer as a GS-drawable image (copied into a padded power-of-two buffer). */
static int register_image(int w, int h, const unsigned char *rgba)
{
    if (n_imgs >= MAX_IMAGES) return -1;
    int pw = pow2_ceil(w), ph = pow2_ceil(h);
    u32 *buf = memalign(64, (size_t)pw * ph * 4);
    if (!buf) return -2;
    memset(buf, 0, (size_t)pw * ph * 4);
    for (int y = 0; y < h; y++) {
        const unsigned char *s = rgba + (size_t)y * w * 4;
        unsigned char *d = (unsigned char *)(buf + (size_t)y * pw);
        for (int x = 0; x < w; x++) {
            /* PNG RGBA -> GS CT32 (R,G,B,A); GS alpha 0x80 == opaque */
            d[x * 4 + 0] = s[x * 4 + 0];
            d[x * 4 + 1] = s[x * 4 + 1];
            d[x * 4 + 2] = s[x * 4 + 2];
            d[x * 4 + 3] = (unsigned char)(((int)s[x * 4 + 3] * 128 + 127) / 255);
        }
    }
    Img *im = &imgs[n_imgs];
    im->w = w; im->h = h; im->pw = pw; im->ph = ph; im->px = buf; im->gen = 0;
    im->size = gsKit_texture_size(pw, ph, GS_PSM_CT32);
    img_bytes += (size_t)pw * ph * 4;
    return ++n_imgs;
}

static int g_loadimage(lua_State *L)
{
    const char *path = luaL_checkstring(L, 1);
    char err[160];
    int w, h;
    unsigned char *px = decode_png_rgba(path, &w, &h, err, sizeof err);
    if (!px) { lua_pushnil(L); lua_pushstring(L, err); return 2; }
    int id = register_image(w, h, px);
    free(px);
    if (id < 0) { lua_pushnil(L); lua_pushstring(L, id == -1 ? "image table full" : "oom"); return 2; }
    lua_pushinteger(L, id);
    lua_pushinteger(L, w);
    lua_pushinteger(L, h);
    return 3;
}

/* ---- ImageData: plain RGBA8 CPU buffers ---- */
#define MAX_IMGDATA 512
typedef struct { int w, h; unsigned char *px; } ImgData;
static ImgData idat[MAX_IMGDATA];

static int idata_alloc(int w, int h)
{
    for (int i = 0; i < MAX_IMGDATA; i++) {
        if (!idat[i].px) {
            idat[i].px = calloc((size_t)w * h, 4);
            if (!idat[i].px) return -2;
            idat[i].w = w; idat[i].h = h;
            return i + 1;
        }
    }
    return -1;
}
static ImgData *idata_get(lua_State *L, int arg)
{
    int id = (int)luaL_checkinteger(L, arg);
    if (id < 1 || id > MAX_IMGDATA || !idat[id - 1].px) luaL_error(L, "bad ImageData handle %d", id);
    return &idat[id - 1];
}
static int d_new(lua_State *L)
{
    int w = (int)luaL_checkinteger(L, 1), h = (int)luaL_checkinteger(L, 2);
    int id = idata_alloc(w, h);
    if (id < 0) { lua_pushnil(L); lua_pushstring(L, id == -1 ? "ImageData table full" : "oom"); return 2; }
    lua_pushinteger(L, id);
    return 1;
}
static int d_load(lua_State *L)
{
    char err[160];
    int w, h;
    unsigned char *px = decode_png_rgba(luaL_checkstring(L, 1), &w, &h, err, sizeof err);
    if (!px) { lua_pushnil(L); lua_pushstring(L, err); return 2; }
    int id = idata_alloc(1, 1);
    if (id < 0) { free(px); lua_pushnil(L); lua_pushstring(L, "ImageData table full"); return 2; }
    free(idat[id - 1].px);
    idat[id - 1].px = px; idat[id - 1].w = w; idat[id - 1].h = h;
    lua_pushinteger(L, id); lua_pushinteger(L, w); lua_pushinteger(L, h);
    return 3;
}
static int d_free(lua_State *L)
{
    int id = (int)luaL_checkinteger(L, 1);
    if (id >= 1 && id <= MAX_IMGDATA) { free(idat[id - 1].px); idat[id - 1].px = NULL; }
    return 0;
}
static int d_clone(lua_State *L)
{
    ImgData *s = idata_get(L, 1);
    int id = idata_alloc(s->w, s->h);
    if (id < 0) { lua_pushnil(L); return 1; }
    memcpy(idat[id - 1].px, s->px, (size_t)s->w * s->h * 4);
    lua_pushinteger(L, id);
    return 1;
}
static int d_get(lua_State *L)
{
    ImgData *d = idata_get(L, 1);
    int x = (int)luaL_checkinteger(L, 2), y = (int)luaL_checkinteger(L, 3);
    if (x < 0 || y < 0 || x >= d->w || y >= d->h) return luaL_error(L, "pixel (%d,%d) out of range", x, y);
    const unsigned char *p = d->px + ((size_t)y * d->w + x) * 4;
    lua_pushinteger(L, p[0]); lua_pushinteger(L, p[1]); lua_pushinteger(L, p[2]); lua_pushinteger(L, p[3]);
    return 4;
}
static unsigned char clamp255(lua_Number v)
{
    int i = (int)(v * 255.0f + 0.5f);
    return (unsigned char)(i < 0 ? 0 : i > 255 ? 255 : i);
}
/* set(h,x,y,r,g,b,a) with r..a as 0..255 integers */
static int d_set(lua_State *L)
{
    ImgData *d = idata_get(L, 1);
    int x = (int)luaL_checkinteger(L, 2), y = (int)luaL_checkinteger(L, 3);
    if (x < 0 || y < 0 || x >= d->w || y >= d->h) return luaL_error(L, "pixel (%d,%d) out of range", x, y);
    unsigned char *p = d->px + ((size_t)y * d->w + x) * 4;
    p[0] = (unsigned char)luaL_checkinteger(L, 4); p[1] = (unsigned char)luaL_checkinteger(L, 5);
    p[2] = (unsigned char)luaL_checkinteger(L, 6); p[3] = (unsigned char)luaL_checkinteger(L, 7);
    return 0;
}
/* map(h, fn[, x,y,w,h]): fn(x,y,r,g,b,a) with 0..1 floats returns r,g,b,a (0..1) */
static int d_map(lua_State *L)
{
    ImgData *d = idata_get(L, 1);
    luaL_checktype(L, 2, LUA_TFUNCTION);
    int x0 = (int)luaL_optinteger(L, 3, 0), y0 = (int)luaL_optinteger(L, 4, 0);
    int w = (int)luaL_optinteger(L, 5, d->w - x0), h = (int)luaL_optinteger(L, 6, d->h - y0);
    for (int y = y0; y < y0 + h; y++) {
        for (int x = x0; x < x0 + w; x++) {
            unsigned char *p = d->px + ((size_t)y * d->w + x) * 4;
            lua_pushvalue(L, 2);
            lua_pushinteger(L, x); lua_pushinteger(L, y);
            lua_pushnumber(L, p[0] / 255.0f); lua_pushnumber(L, p[1] / 255.0f);
            lua_pushnumber(L, p[2] / 255.0f); lua_pushnumber(L, p[3] / 255.0f);
            lua_call(L, 6, 4);
            p[0] = clamp255(luaL_optnumber(L, -4, 0)); p[1] = clamp255(luaL_optnumber(L, -3, 0));
            p[2] = clamp255(luaL_optnumber(L, -2, 0)); p[3] = clamp255(luaL_optnumber(L, -1, 0));
            lua_pop(L, 4);
        }
    }
    return 0;
}
/* paste(dst, src, dx,dy, sx,sy,sw,sh) */
static int d_paste(lua_State *L)
{
    ImgData *dst = idata_get(L, 1), *src = idata_get(L, 2);
    int dx = (int)luaL_checkinteger(L, 3), dy = (int)luaL_checkinteger(L, 4);
    int sx = (int)luaL_optinteger(L, 5, 0), sy = (int)luaL_optinteger(L, 6, 0);
    int sw = (int)luaL_optinteger(L, 7, src->w), sh = (int)luaL_optinteger(L, 8, src->h);
    for (int y = 0; y < sh; y++) {
        int ty = dy + y, ssy = sy + y;
        if (ty < 0 || ty >= dst->h || ssy < 0 || ssy >= src->h) continue;
        for (int x = 0; x < sw; x++) {
            int tx = dx + x, ssx = sx + x;
            if (tx < 0 || tx >= dst->w || ssx < 0 || ssx >= src->w) continue;
            memcpy(dst->px + ((size_t)ty * dst->w + tx) * 4, src->px + ((size_t)ssy * src->w + ssx) * 4, 4);
        }
    }
    return 0;
}
/* Copy/recolour one 8px tile of the live RED++ atlas in CPU memory.
   Thresholds are the byte equivalents of AtlasBake.recolorSample. */
static int d_palette_tile(lua_State *L)
{
    ImgData *src = idata_get(L, 1), *dst = idata_get(L, 2);
    int from = luaL_checkinteger(L, 3), to = luaL_checkinteger(L, 4);
    int cols = src->w / 8, total = cols * (src->h / 8);
    if (src->w != dst->w || src->h != dst->h || from < 0 || from >= total || to < 0 || to >= total)
        return luaL_error(L, "palette tile outside atlas");
    int colored = lua_istable(L, 5);
    unsigned char pal[4][3];
    if (colored) for (int i = 0; i < 4; i++) {
        lua_geti(L,5,i+1);
        for (int c = 0; c < 3; c++) {
            lua_geti(L,-1,c+1);
            lua_Number v = luaL_checknumber(L,-1);
            pal[i][c] = v <= 0 ? 0 : v >= 255 ? 255 : (unsigned char)(v + 0.5f);
            lua_pop(L,1);
        }
        lua_pop(L,1);
    }
    for (int y = 0; y < 8; y++) {
        const unsigned char *s = src->px + 4 * (((from / cols)*8+y)*src->w + (from % cols)*8);
        unsigned char *d = dst->px + 4 * (((to / cols)*8+y)*dst->w + (to % cols)*8);
        memcpy(d,s,32);
        if (colored) for (int x = 0; x < 8; x++, s += 4, d += 4)
            if (s[3]) memcpy(d,pal[s[0] >= 212 ? 0 : s[0] >= 128 ? 1 : s[0] >= 44 ? 2 : 3],3);
    }
    return 0;
}
static int d_toimage(lua_State *L)
{
    ImgData *d = idata_get(L, 1);
    int id = register_image(d->w, d->h, d->px);
    if (id < 0) { lua_pushnil(L); lua_pushstring(L, id == -1 ? "image table full" : "oom"); return 2; }
    lua_pushinteger(L, id); lua_pushinteger(L, d->w); lua_pushinteger(L, d->h);
    return 3;
}
/* Replace the pixels of an existing image with an ImageData (same size) */
static int d_updateimage(lua_State *L)
{
    int id = (int)luaL_checkinteger(L, 1);
    ImgData *d = idata_get(L, 2);
    if (id < 1 || id > n_imgs) return luaL_error(L, "bad image id");
    Img *im = &imgs[id - 1];
    if (im->w != d->w || im->h != d->h) return luaL_error(L, "size mismatch");
    for (int y = 0; y < d->h; y++) {
        const unsigned char *s = d->px + (size_t)y * d->w * 4;
        unsigned char *t = (unsigned char *)(im->px + (size_t)y * im->pw);
        for (int x = 0; x < d->w; x++) {
            t[x * 4 + 0] = s[x * 4 + 0]; t[x * 4 + 1] = s[x * 4 + 1]; t[x * 4 + 2] = s[x * 4 + 2];
            t[x * 4 + 3] = (unsigned char)(((int)s[x * 4 + 3] * 128 + 127) / 255);
        }
    }
    im->gen = 0; /* force re-upload */
    return 0;
}

/* ---- ps2.gfx ---- */
static u64 rgba_flat(lua_State *L, int i)
{
    int r = (int)luaL_optinteger(L, i, 255), g = (int)luaL_optinteger(L, i + 1, 255);
    int b = (int)luaL_optinteger(L, i + 2, 255), a = (int)luaL_optinteger(L, i + 3, 255);
    return GS_SETREG_RGBAQ(r, g, b, a * 128 / 255, 0x00);
}
static int g_clear(lua_State *L)
{
    int r = (int)luaL_checkinteger(L, 1), g = (int)luaL_checkinteger(L, 2), b = (int)luaL_checkinteger(L, 3);
    gsKit_clear(gs, GS_SETREG_RGBAQ(r, g, b, 0x80, 0x00));
    return 0;
}
/* ---- ground projection (engine TILT mode) ----
   While on, tile/image draws made into the world canvas are warped onto the perspective ground plane exactly as the
   engine's own tilt mesh would (src/render/Tilt.lua groundPoint): canvas-space point -> projected canvas-space point,
   then centred on the 160x144 screen. Each quad becomes two affine-textured triangles (8px tiles stay accurate). */
static unsigned gnd_gen; /* bumped whenever the ground projection changes (invalidates proj_xyz's cache) */
static int g_prof; /* native timers (clock() costs ~2 us per call) only run while profiling: ps2.gfx.profile(true) */
static double t_img, t_rect, t_exec, t_sync; static unsigned n_imgcalls, n_rectcalls;
static struct { int on; float wvw, wvh, ca, sa, d, offx, offy, ymin, ymax, k; } gnd; /* k: world curvature (Animal Crossing horizon): a point drops by k*(dx*dx + w*w) at (dx, w) canvas pixels from the view centre (0 = flat) */
/* screen y (relative to the screen centre) of canvas row offset w at column offset dx, on the curved ground (drop k*(dx*dx+w*w)) */
static float gnd_screen_y(float w, float dx)
{
    float c = gnd.k * (dx * dx + w * w);
    float den = gnd.d - w * gnd.sa + c * gnd.ca;
    if (den < 1.0f) den = 1.0f;
    return (w * gnd.ca + c * gnd.sa) * gnd.d / den;
}
/* ground(on[, wvw, wvh, angle_rad, focal, curve]): curve = strength of the world curvature: k = curve / wvh (the drop is curve*wvh at one view height from
   the centre; the reference mod's ladder is 0.05 / 0.10 / 0.18) */
static int g_ground(lua_State *L)
{
    gnd.on = lua_toboolean(L, 1); gnd_gen++;
    if (gnd.on) {
        gnd.wvw = (float)luaL_checknumber(L, 2); gnd.wvh = (float)luaL_checknumber(L, 3);
        float a = (float)luaL_checknumber(L, 4), focal = (float)luaL_optnumber(L, 5, 1.0);
        float curve = (float)luaL_optnumber(L, 6, 0.0);
        gnd.ca = cosf(a); gnd.sa = sinf(a); gnd.d = focal * gnd.wvh;
        gnd.k = curve > 0.0f ? curve / gnd.wvh : 0.0f;
        gnd.offx = (LOGICAL_W - gnd.wvw) * 0.5f; gnd.offy = (LOGICAL_H - gnd.wvh) * 0.5f;
        /* flat canvas rows that can land on screen: invert screen_y = 72 + w*ca*d/(d - w*sa) for the screen top (-72) and bottom (+72) */
        float rt = -LOGICAL_H * 0.5f, rb = LOGICAL_H * 0.5f, wt, wb;
        if (gnd.k == 0.0f) {
            wt = rt * gnd.d / (gnd.ca * gnd.d + rt * gnd.sa); wb = rb * gnd.d / (gnd.ca * gnd.d + rb * gnd.sa);
        } else { /* curved: screen y increases with w. The top of the screen can be reached from farther rows at the canvas sides (they drop more): bound with the widest column */
            float lo = -gnd.wvh, hi = gnd.wvh, dxm = gnd.wvw * 0.5f;
            for (int i = 0; i < 22; i++) { float m = (lo + hi) * 0.5f; if (gnd_screen_y(m, dxm) < rt) lo = m; else hi = m; }
            wt = lo;
            lo = -gnd.wvh; hi = gnd.wvh;
            for (int i = 0; i < 22; i++) { float m = (lo + hi) * 0.5f; if (gnd_screen_y(m, 0.0f) < rb) lo = m; else hi = m; }
            wb = hi;
        }
        gnd.ymin = wt + gnd.wvh * 0.5f - 8.0f; gnd.ymax = wb + gnd.wvh * 0.5f + 8.0f; /* 8 px slack for tile height */
    } /* ground(false) (the engine's upright billboard pass, where characters and volumes are drawn) keeps gnd.k and the other parameters: those draws still project with them */
    return 0;
}
/* canvas point at height z -> screen point on the curved ground (the flat case is proj_xyz's cached path). Returns 0 when behind the camera. */
static inline int curved_xyz(float x, float y, float z, float *px, float *py)
{
    float dx = x - gnd.wvw * 0.5f, w = y - gnd.wvh * 0.5f;
    float ze = z - gnd.k * (dx * dx + w * w);
    float den = gnd.d - w * gnd.sa - ze * gnd.ca;
    if (den < 4.0f) return 0;
    float sc = gnd.d / den;
    *px = gnd.offx + gnd.wvw * 0.5f + dx * sc;
    *py = gnd.offy + gnd.wvh * 0.5f + (w * gnd.ca - ze * gnd.sa) * sc;
    return 1;
}
/* Textured quad (TL, TR, BL, BR strip) written straight into the GIF queue: the same packet gsKit_prim_quad_texture_3d builds (one
   REGLIST tag shared by consecutive quads, 96 bytes each) without its per-call texture-size maths (the TEX0 word is cached per texture),
   its per-coordinate clamps (screen coordinates here are known to be inside the framebuffer region after the callers' culling; they
   are only limited to the GS primitive range) or the generic argument marshalling. About 1.7x faster per quad under PCSX2. */
static inline int q16(float v, int lo, int hi) { int i = (int)(v * 16.0f); return i < lo ? lo : (i > hi ? hi : i); }
static inline void fast_tex_quad(const GSTEXTURE *T, const float *X, const float *Y, const float *U, const float *V, u64 color)
{
    static struct { u32 vram; int tbw, psm, w, h, abe; u64 v; } tc = { 0xFFFFFFFFu };
    if (tc.vram != T->Vram || tc.w != T->Width || tc.h != T->Height || tc.tbw != T->TBW || tc.psm != T->PSM || tc.abe != gs->PrimAlphaEnable) {
        int tw = 31 - (__builtin_clz(T->Width) + 1), th = 31 - (__builtin_clz(T->Height) + 1);
        if (T->Width > (1 << tw)) tw++;
        if (T->Height > (1 << th)) th++;
        tc.vram = T->Vram; tc.w = T->Width; tc.h = T->Height; tc.tbw = T->TBW; tc.psm = T->PSM; tc.abe = gs->PrimAlphaEnable;
        tc.v = GS_SETREG_TEX0(T->Vram / 256, T->TBW, T->PSM, tw, th, gs->PrimAlphaEnable, 0, 0, 0, 0, 0, GS_CLUT_STOREMODE_NOLOAD);
    }
    u64 *p_store, *p_data;
    p_store = p_data = (u64 *)gsKit_heap_alloc(gs, 6, 96, GSKIT_GIF_PRIM_QUAD_TEXTURED);
    if (p_store == (u64 *)gs->CurQueue->last_tag) {
        *p_data++ = GIF_TAG_QUAD_TEXTURED(0);
        *p_data++ = GIF_TAG_QUAD_TEXTURED_REGS(gs->PrimContext);
    }
    *p_data++ = tc.v;
    *p_data++ = GS_SETREG_PRIM(GS_PRIM_PRIM_TRISTRIP, 0, 1, gs->PrimFogEnable, gs->PrimAlphaEnable, gs->PrimAAEnable, 1, gs->PrimContext, 0);
    *p_data++ = color;
    int ox = gs->OffsetX, oy = gs->OffsetY, umax = T->Width * 16, vmax = T->Height * 16;
    for (int k = 0; k < 4; k++) {
        *p_data++ = GS_SETREG_UV(q16(U[k], 0, umax), q16(V[k], 0, vmax));
        *p_data++ = GS_SETREG_XYZ2(q16(X[k], -2047 * 16, 2047 * 16) + ox, q16(Y[k], -2047 * 16, 2047 * 16) + oy, 1);
    }
}

/* The same quad with a CLAMP_1 write in front (12 doublewords, the slot the NOP used to fill): ground tiles use it so a run of identical tiles can be one
   quad. Run quads switch the GS to REGION_REPEAT with a mask of 8 texels and the tile's own origin, so the 8x8 tile repeats along the run; every ground quad
   writes its CLAMP, and drawbatch restores gsKit's own clamp afterwards. */
#define GIF_TAG_QUAD_CLAMPED_REGS(ctx)   \
		((u64)(GS_CLAMP_1 + ctx) << 0)	| \
		((u64)(GS_TEX0_1 + ctx)	<< 4)	| \
		((u64)(GS_PRIM)		<< 8)	| \
		((u64)(GS_RGBAQ)	<< 12)	| \
		((u64)(GS_UV)		<< 16)	| \
		((u64)(GS_XYZ2)		<< 20)	| \
		((u64)(GS_UV)		<< 24)	| \
		((u64)(GS_XYZ2)		<< 28)	| \
		((u64)(GS_UV)		<< 32)	| \
		((u64)(GS_XYZ2)		<< 36)	| \
		((u64)(GS_UV)		<< 40)	| \
		((u64)(GS_XYZ2)		<< 44);
#define GSKIT_GIF_QUAD_CLAMPED 0x71
static u64 g_run_clamp;   /* nonzero while a run quad is being emitted */
static inline u64 normal_clamp(void)
{
    static u64 v; static int init;   /* gsKit's own clamp never changes while the game runs */
    if (!init) { const GSCLAMP *c = gs->Clamp; v = GS_SETREG_CLAMP(c->WMS, c->WMT, c->MINU, c->MAXU, c->MINV, c->MAXV); init = 1; }
    return v;
}
static inline void fast_tex_quad_rc(const GSTEXTURE *T, const float *X, const float *Y, const float *U, const float *V, u64 color)
{
    static struct { u32 vram; int tbw, psm, w, h, abe; u64 v; } tc = { 0xFFFFFFFFu };
    if (tc.vram != T->Vram || tc.w != T->Width || tc.h != T->Height || tc.tbw != T->TBW || tc.psm != T->PSM || tc.abe != gs->PrimAlphaEnable) {
        int tw = 31 - (__builtin_clz(T->Width) + 1), th = 31 - (__builtin_clz(T->Height) + 1);
        if (T->Width > (1 << tw)) tw++;
        if (T->Height > (1 << th)) th++;
        tc.vram = T->Vram; tc.w = T->Width; tc.h = T->Height; tc.tbw = T->TBW; tc.psm = T->PSM; tc.abe = gs->PrimAlphaEnable;
        tc.v = GS_SETREG_TEX0(T->Vram / 256, T->TBW, T->PSM, tw, th, gs->PrimAlphaEnable, 0, 0, 0, 0, 0, GS_CLUT_STOREMODE_NOLOAD);
    }
    u64 *p_store, *p_data;
    p_store = p_data = (u64 *)gsKit_heap_alloc(gs, 6, 96, GSKIT_GIF_QUAD_CLAMPED);
    if (p_store == (u64 *)gs->CurQueue->last_tag) {
        *p_data++ = GIF_TAG(0, 1, 0, 0, GSKIT_GIF_FLG_REGLIST, 12);
        *p_data++ = GIF_TAG_QUAD_CLAMPED_REGS(gs->PrimContext);
    }
    *p_data++ = g_run_clamp ? g_run_clamp : normal_clamp();
    *p_data++ = tc.v;
    *p_data++ = GS_SETREG_PRIM(GS_PRIM_PRIM_TRISTRIP, 0, 1, gs->PrimFogEnable, gs->PrimAlphaEnable, gs->PrimAAEnable, 1, gs->PrimContext, 0);
    *p_data++ = color;
    int ox = gs->OffsetX, oy = gs->OffsetY, umax = g_run_clamp ? 1023 * 16 + 15 : T->Width * 16, vmax = g_run_clamp ? 1023 * 16 + 15 : T->Height * 16;
    for (int k = 0; k < 4; k++) {
        *p_data++ = GS_SETREG_UV(q16(U[k], 0, umax), q16(V[k], 0, vmax));
        *p_data++ = GS_SETREG_XYZ2(q16(X[k], -2047 * 16, 2047 * 16) + ox, q16(Y[k], -2047 * 16, 2047 * 16) + oy, 1);
    }
}

/* project a destination rect (x1,y1)-(x2,y2) with texel rect (u1,v1)-(u2,v2) as two textured triangles */
static int gnd_quad(GSTEXTURE *t, float x1, float y1, float x2, float y2, float u1, float v1, float u2, float v2, u64 color)
{
    if (y2 < gnd.ymin || y1 > gnd.ymax) return 0; /* row never reaches the screen: skip before any projection */
    if (gnd.k != 0.0f) { /* curved ground: every corner has its own height, so wide quads are cut into segments of at most 32 px (the parabola's sag over 32 px is far below a pixel) */
        float wdt = x2 - x1; int nseg = (int)(wdt / 32.0f) + 1; if (nseg > 24) nseg = 24;
        int drawn = 0; float s = (float)vp_scale;
        for (int sg = 0; sg < nseg; sg++) {
            float t0 = (float)sg / (float)nseg, t1 = (float)(sg + 1) / (float)nseg;
            float xa = x1 + wdt * t0, xb = x1 + wdt * t1, ua = u1 + (u2 - u1) * t0, ub = u1 + (u2 - u1) * t1;
            float cx_[4], cy_[4];
            if (!curved_xyz(xa, y1, 0.0f, &cx_[0], &cy_[0]) || !curved_xyz(xb, y1, 0.0f, &cx_[1], &cy_[1]) ||
                !curved_xyz(xa, y2, 0.0f, &cx_[2], &cy_[2]) || !curved_xyz(xb, y2, 0.0f, &cx_[3], &cy_[3])) continue;
            float mnx = cx_[0], mxx = cx_[0], mny = cy_[0], mxy = cy_[0];
            for (int i = 1; i < 4; i++) { if (cx_[i] < mnx) mnx = cx_[i]; if (cx_[i] > mxx) mxx = cx_[i]; if (cy_[i] < mny) mny = cy_[i]; if (cy_[i] > mxy) mxy = cy_[i]; }
            if (mxx <= 0 || mxy <= 0 || mnx >= LOGICAL_W || mny >= LOGICAL_H) continue;
            float X[4], Y[4], Un[4] = { ua, ub, ua, ub }, Vn[4] = { v1, v1, v2, v2 };
            for (int i = 0; i < 4; i++) { X[i] = vp_ox + cx_[i] * s; Y[i] = vp_oy + cy_[i] * s; }
            fast_tex_quad_rc(t, X, Y, Un, Vn, color);
            drawn = 1;
        }
        return drawn;
    }
    /* perspective scale depends only on the row, and a batch walks tile rows: cache the last two (y -> scale, screen y) pairs */
    static float cy_in[2] = { -1e30f, -1e30f }, cy_sc[2], cy_oy[2];
    static unsigned cy_gen; if (cy_gen != gnd_gen) { cy_gen = gnd_gen; cy_in[0] = cy_in[1] = -1e30f; } /* projection changed (tilt tween, curve option): drop the cache */
    float sc[2], oy[2], ys[2] = { y1, y2 };
    for (int k = 0; k < 2; k++) {
        int hit = -1;
        if (ys[k] == cy_in[0]) hit = 0; else if (ys[k] == cy_in[1]) hit = 1;
        if (hit >= 0) { sc[k] = cy_sc[hit]; oy[k] = cy_oy[hit]; }
        else {
            float w = ys[k] - gnd.wvh * 0.5f, cz = -gnd.k * w * w; /* cz: the curved ground's height at this row (0 when flat) */
            sc[k] = gnd.d / (gnd.d - w * gnd.sa - cz * gnd.ca);
            oy[k] = gnd.offy + gnd.wvh * 0.5f + (w * gnd.ca - cz * gnd.sa) * sc[k];
            cy_in[1] = cy_in[0]; cy_sc[1] = cy_sc[0]; cy_oy[1] = cy_oy[0];
            cy_in[0] = ys[k]; cy_sc[0] = sc[k]; cy_oy[0] = oy[k];
        }
    }
    float cx = gnd.offx + gnd.wvw * 0.5f, hx = gnd.wvw * 0.5f;
    float px1a = cx + (x1 - hx) * sc[0], px2a = cx + (x2 - hx) * sc[0]; /* top edge */
    float px1b = cx + (x1 - hx) * sc[1], px2b = cx + (x2 - hx) * sc[1]; /* bottom edge */
    float minx = px1a < px1b ? px1a : px1b, maxx = px2a > px2b ? px2a : px2b;
    float miny = oy[0] < oy[1] ? oy[0] : oy[1], maxy = oy[0] > oy[1] ? oy[0] : oy[1];
    if (maxx <= 0 || maxy <= 0 || minx >= LOGICAL_W || miny >= LOGICAL_H) return 0;
    float s = (float)vp_scale;
    /* TL, TR, BL, BR as one triangle strip */
    {
        float X[4] = { vp_ox + px1a * s, vp_ox + px2a * s, vp_ox + px1b * s, vp_ox + px2b * s };
        float Y[4] = { vp_oy + oy[0] * s, vp_oy + oy[0] * s, vp_oy + oy[1] * s, vp_oy + oy[1] * s };
        float Un[4] = { u1, u2, u1, u2 }, Vn[4] = { v1, v1, v2, v2 };
        fast_tex_quad_rc(t, X, Y, Un, Vn, color);
    }
    return 1;
}

/* rect(x,y,w,h,r,g,b[,a]) in 160x144 logical units */
static int g_rect(lua_State *L)
{
    clock_t t0_ = g_prof ? clock() : 0; n_rectcalls++;
    float s = (float)vp_scale;
    float x = (float)luaL_checknumber(L, 1), y = (float)luaL_checknumber(L, 2);
    float w = (float)luaL_checknumber(L, 3), h = (float)luaL_checknumber(L, 4);
    int alpha = (int)luaL_optinteger(L, 8, 255);
    if (alpha <= 0) return 0;
    if (alpha < 255) gs->PrimAlphaEnable = GS_SETTING_ON;
    gsKit_prim_sprite(gs, vp_ox + x * s, vp_oy + y * s, vp_ox + (x + w) * s, vp_oy + (y + h) * s, 1, rgba_flat(L, 5));
    gs->PrimAlphaEnable = GS_SETTING_OFF;
    if (g_prof) t_rect += (double)(clock() - t0_) / CLOCKS_PER_SEC;
    return 0;
}
/* image(id, qx,qy,qw,qh, dx,dy,dw,dh, r,g,b,a) ; negative dw/dh flip */
static int g_image_impl(lua_State *L)
{
    int id = (int)luaL_checkinteger(L, 1);
    if (id < 1 || id > n_imgs) return luaL_error(L, "bad image id %d", id);
    Img *im = &imgs[id - 1];
    float qx = (float)luaL_checknumber(L, 2), qy = (float)luaL_checknumber(L, 3);
    float qw = (float)luaL_checknumber(L, 4), qh = (float)luaL_checknumber(L, 5);
    float dx = (float)luaL_checknumber(L, 6), dy = (float)luaL_checknumber(L, 7);
    float dw = (float)luaL_checknumber(L, 8), dh = (float)luaL_checknumber(L, 9);
    int r = (int)luaL_optinteger(L, 10, 255) * 128 / 255, g = (int)luaL_optinteger(L, 11, 255) * 128 / 255;
    int b = (int)luaL_optinteger(L, 12, 255) * 128 / 255, a = (int)luaL_optinteger(L, 13, 255) * 128 / 255;
    GSTEXTURE t;
    if (!ensure_resident(im, &t)) return 0;
    float u1 = qx, u2 = qx + qw, v1 = qy, v2 = qy + qh;
    float x1 = dx, x2 = dx + dw, y1 = dy, y2 = dy + dh;
    if (x2 < x1) { float tmp = x1; x1 = x2; x2 = tmp; tmp = u1; u1 = u2; u2 = tmp; }
    if (y2 < y1) { float tmp = y1; y1 = y2; y2 = tmp; tmp = v1; v1 = v2; v2 = tmp; }
    float s = (float)vp_scale;
    gs->PrimAlphaEnable = GS_SETTING_ON; /* blend only textured/alpha draws: ON at init blacks out the display in PCSX2 */
    if (gnd.on && (u2 - u1 > (float)im->pw + 0.5f || v2 - v1 > (float)im->ph + 0.5f) && im->pw == (1 << (31 - __builtin_clz(im->pw))) && im->ph == (1 << (31 - __builtin_clz(im->ph)))) {
        /* A quad that is larger than its texture (the engine's border fill: a small image wrap-repeated over the whole view): a power-of-two texture repeats with
           REGION_REPEAT and a mask of its size. Drawn as one wide quad per 8 px row (a tall quad would warp: the texture is interpolated affinely). */
        float pw_ = (float)im->pw, ph_ = (float)im->ph;
        float uo = fmodf(u1, pw_); if (uo < 0) uo += pw_;
        float vo = fmodf(v1, ph_); if (vo < 0) vo += ph_;
        const float rowh = 8.0f, tot = y2 - y1;
        g_run_clamp = GS_SETREG_CLAMP(GS_CMODE_REGION_REPEAT, GS_CMODE_REGION_REPEAT, im->pw - 1, 0, im->ph - 1, 0);
        for (float yy = 0.0f; yy < tot - 0.01f; yy += rowh) {
            float ye = yy + rowh > tot ? tot : yy + rowh, vv = vo + (yy * (v2 - v1) / tot);
            gnd_quad(&t, x1, y1 + yy, x2, y1 + ye, uo, vv, uo + (u2 - u1), vv + (ye - yy) * (v2 - v1) / tot, GS_SETREG_RGBAQ(r, g, b, a, 0x00));
        }
        g_run_clamp = 0;
        gsKit_set_clamp(gs, GS_CMODE_RESET);
    } else
    if (gnd.on) gnd_quad(&t, x1, y1, x2, y2, u1, v1, u2, v2, GS_SETREG_RGBAQ(r, g, b, a, 0x00)); else
    gsKit_prim_sprite_texture(gs, &t, vp_ox + x1 * s, vp_oy + y1 * s, u1, v1,
                              vp_ox + x2 * s, vp_oy + y2 * s, u2, v2, 1, GS_SETREG_RGBAQ(r, g, b, a, 0x00));
    gs->PrimAlphaEnable = GS_SETTING_OFF;
    return 0;
}
static int g_image(lua_State *L)
{
    n_imgcalls++;
    if (!g_prof) return g_image_impl(L);
    clock_t t0_ = clock();
    int r_ = g_image_impl(L);
    t_img += (double)(clock() - t0_) / CLOCKS_PER_SEC;
    return r_;
}
/* ---- native sprite batches: flat float arrays (8 per sprite: qx,qy,qw,qh, x,y, ssx,ssy) ---- */
#define MAX_BATCHES 256
typedef struct { float *d; int n, cap; int used; int unsorted; float last_y; } Batch; /* unsorted: some entry was set out of ascending-y order (see drawbatch) */
static Batch bat[MAX_BATCHES];

static Batch *batch_get(lua_State *L, int arg)
{
    int id = (int)luaL_checkinteger(L, arg);
    if (id < 1 || id > MAX_BATCHES || !bat[id - 1].used) luaL_error(L, "bad batch handle %d", id);
    return &bat[id - 1];
}
static int b_new(lua_State *L)
{
    for (int i = 0; i < MAX_BATCHES; i++) {
        if (!bat[i].used) {
            bat[i].used = 1; bat[i].n = 0; bat[i].cap = 0; bat[i].d = NULL; bat[i].unsorted = 0; bat[i].last_y = -1e30f;
            lua_pushinteger(L, i + 1);
            return 1;
        }
    }
    lua_pushnil(L);
    return 1;
}
static int b_free(lua_State *L)
{
    int id = (int)luaL_checkinteger(L, 1);
    if (id >= 1 && id <= MAX_BATCHES && bat[id - 1].used) {
        free(bat[id - 1].d);
        memset(&bat[id - 1], 0, sizeof(Batch));
    }
    return 0;
}
static int b_clear(lua_State *L) { Batch *b = batch_get(L, 1); b->n = 0; b->unsorted = 0; b->last_y = -1e30f; return 0; }
static int b_count(lua_State *L) { lua_pushinteger(L, batch_get(L, 1)->n); return 1; }
/* set(h, idx, qx,qy,qw,qh, x,y, ssx,ssy): idx = 0 appends; returns the 1-based index */
static int b_set(lua_State *L)
{
    Batch *b = batch_get(L, 1);
    int idx = (int)luaL_checkinteger(L, 2);
    if (idx == 0) idx = b->n + 1;
    if (idx > b->cap) {
        int ncap = b->cap ? b->cap * 2 : 256;
        while (ncap < idx) ncap *= 2;
        float *nd = realloc(b->d, (size_t)ncap * 8 * sizeof(float));
        if (!nd) return luaL_error(L, "out of memory growing sprite batch");
        b->d = nd; b->cap = ncap;
    }
    float *p = b->d + (size_t)(idx - 1) * 8;
    for (int j = 0; j < 8; j++) p[j] = (float)luaL_checknumber(L, 3 + j);
    if (idx != b->n + 1 || p[5] < b->last_y) b->unsorted = 1; else b->last_y = p[5];
    if (idx > b->n) b->n = idx;
    lua_pushinteger(L, idx);
    return 1;
}

/* ---- 3D world (mod ps2_3d_world): volumes ----
   The idea (the "3dSen" approach the DramaticShapeVoxelMod uses): a solid scenery column rises to the height it is DRAWN, the tile art
   folds up onto its south face (so from the front it still looks like the original picture), and the footprint becomes a box with a roof.
   Lua finds the volumes once per map (TileRenderer.lua): for each 8 px tile column, runs of solid tiles of up to 6 rows become one Box
   {tx, first row, rows, tile ids}. Here a box is drawn as: a cast shadow on the ground (one translucent quad), the side wall facing the
   screen centre (optional), the roof (the top tile's art stretched over the footprint, darkened) and the south face (one quad per art row,
   the real tile art).
   PS2 budget notes: no Z-buffer (the 640 KB texture pool leaves no room for one), so boxes are drawn after the ground in far-to-near order
   (sorted by bottom row); no new textures; nothing per frame from Lua; every projection is a handful of multiplies and one division per
   distinct height; bounded GS packet space; a box whose south neighbour is solid has no exposed front, so only its roof is drawn. */
#define ELEV_MAX 32
static int g_lite;
#define BOX_MAXR 10
#define TILE_MAX 128   /* upper bound of the PS2 terrain atlas tile tables */
typedef struct { unsigned short tx, ty0; unsigned char R, pad; unsigned short tile[BOX_MAXR]; } Box; /* 26 bytes, matches string.pack("<I2I2I1I1" .. ("I2"):rep(10)) */
typedef struct { unsigned char rows, roof, eave, wall, ridge, side, steps; } BuildingProfile;
typedef struct { unsigned char *d; int w, h; Box *bx; unsigned char *shape; int nbx; int perRow; unsigned kep[8]; int ox, oy, interior, max_depth; unsigned char tc[128]; BuildingProfile profiles[7]; } Elev;
static size_t elev_bytes, elev_peak;
#define ELEV_MAP_LIMIT (128u * 1024u)
#define ELEV_TOTAL_LIMIT (1024u * 1024u)
#define TC_LEDGE 1
#define TC_CLIFF 2
#define TC_TREE 3
#define TC_BOLLARD 4
#define TC_POST 5
#define TC_SIGN 6
#define TC_TABLE 7
#define TC_STOOL 8
#define TC_BED 9
#define TC_COUNTER 10
#define TC_PROP 11
#define TC_CAVE 12   /* a cave wall piece: its art lies flat on a low lip (like a ledge) instead of being folded up and stretched */
#define TCL(tile) (((tile) >= 0 && (tile) < 128) ? e->tc[(tile)] : 0)
#define TC_TOPMASK ((1u << TC_LEDGE) | (1u << TC_TABLE) | (1u << TC_STOOL) | (1u << TC_BED) | (1u << TC_COUNTER))   /* classes whose art lies on a low top face */
/* 1 when every tile of the box is in the class mask (bit per class code) */
static int box_allcls(const Elev *e, const Box *b, unsigned mask)
{
    for (int j = 0; j < b->R && j < BOX_MAXR; j++) { const int t = b->tile[j]; const int c = (t >= 0 && t < 128) ? e->tc[t] : 0; if (!c || !((mask >> c) & 1u)) return 0; }
    return b->R > 0;
}
static unsigned char g_tc_next[128];   /* set by ps2.gfx.tile_classes() just before elev_new */ /* ox, oy: tiles of the grid that lie outside the map body (the tree ring) */
static Elev elev[ELEV_MAX];
static unsigned char elev_retired[ELEV_MAX];
static int retirement_pending;
static int elev_queued(const Elev *el);
static float g_lift;           /* height of one tile row of art in canvas pixels (8 * scale); 0 = 3D world off */
static int g_sides = 1;        /* 1 = side wall facing the screen centre */
static int g_shadow;       /* 1 = cast shadows */
static int g_noprops;          /* dev: 1 = do not draw prop volumes (boxes of at most two rows) */
static unsigned db_raised;
static int g_elev_new(lua_State *L)
{
    int w = (int)luaL_checkinteger(L, 1), h = (int)luaL_checkinteger(L, 2);
    size_t n, nb; const char *s = luaL_checklstring(L, 3, &n), *bs = luaL_checklstring(L, 4, &nb);
    int perRow = (int)luaL_checkinteger(L, 5);
    size_t np;
    const char *profiles = luaL_optlstring(L, 8, "", &np);
    if (w <= 0 || h <= 0 || n > ELEV_MAP_LIMIT || n / (size_t)w != (size_t)h || n % (size_t)w ||
        nb > ELEV_MAP_LIMIT - n || nb % sizeof(Box) || perRow <= 0 || perRow > TILE_MAX ||
        np % sizeof(BuildingProfile) || np > sizeof(elev[0].profiles) || n + nb > ELEV_TOTAL_LIMIT - elev_bytes)
        { lua_pushnil(L); return 1; }
    for (size_t off = 0; off < nb; off += sizeof(Box)) {
        Box b;
        memcpy(&b, bs + off, sizeof b);
        unsigned id = (b.pad >> 2) & 7;
        if (!b.R || b.R > (id ? 64 : BOX_MAXR) || b.tx >= w || b.ty0 + b.R > h || id > np / sizeof(BuildingProfile))
            { lua_pushnil(L); return 1; }
        for (int j = 0; j < b.R && j < BOX_MAXR; j++) if (b.tile[j] >= TILE_MAX) { lua_pushnil(L); return 1; }
        if (id) {
            BuildingProfile p;
            memcpy(&p, profiles + (id - 1) * sizeof p, sizeof p);
            if ((p.rows != (b.R > BOX_MAXR ? BOX_MAXR : b.R) && !(b.R==12 && p.rows==8)) ||
                (b.R > BOX_MAXR && p.roof + p.eave != 4) || !p.roof || p.roof + p.eave >= p.rows || p.eave > 1 ||
                p.steps > 4 || !p.wall || p.wall > 64 || p.ridge > 40 || p.side > 100 || (b.pad >> 5) > 4)
                { lua_pushnil(L); return 1; }
        }
    }
    size_t count = nb / sizeof(Box), storage = nb + count;
    if (n + storage > ELEV_MAP_LIMIT || n + storage > ELEV_TOTAL_LIMIT - elev_bytes) { lua_pushnil(L); return 1; }
    for (int i = 0; i < ELEV_MAX; i++) if (!elev[i].d) {
        elev[i].d = malloc((size_t)w * h);
        elev[i].bx = nb ? malloc(storage) : NULL;
        if (!elev[i].d || (nb && !elev[i].bx)) { free(elev[i].d); free(elev[i].bx); memset(&elev[i], 0, sizeof elev[i]); lua_pushnil(L); return 1; }
        elev_bytes += n + storage;
        if (elev_bytes > elev_peak) elev_peak = elev_bytes;
        memcpy(elev[i].profiles, profiles, np);
        elev[i].shape = nb ? (unsigned char *)elev[i].bx + nb : NULL;
        memcpy(elev[i].d, s, (size_t)w * h); if (nb) memcpy(elev[i].bx, bs, nb);
        elev[i].w = w; elev[i].h = h; elev[i].nbx = (int)(nb / sizeof(Box)); elev[i].perRow = perRow;
        elev[i].interior = lua_toboolean(L, 9); elev[i].max_depth = BOX_MAXR;
        memcpy(elev[i].tc, g_tc_next, sizeof elev[i].tc);   /* before the marking loop below, which looks at classes */
        elev[i].ox = (int)luaL_optinteger(L, 6, 0); elev[i].oy = (int)luaL_optinteger(L, 7, 0);
        /* cells of props (boxes of at most two rows) are marked 2 instead of 1: their ground tile is still drawn when the prop's art is not colour-keyed */
        for (int bi = 0; bi < elev[i].nbx; bi++) {
            const Box *pb = &elev[i].bx[bi];
            if (pb->R > elev[i].max_depth) elev[i].max_depth = pb->R;
            if (pb->pad & 28) { elev[i].shape[bi] = 0; continue; }
            if (elev[i].interior && (pb->pad >> 5)) {
                elev[i].shape[bi] = 0;
                const int mark = (pb->pad >> 5)==6 ? 2 : 3;
                for (int j=0;j<pb->R;j++) elev[i].d[(pb->ty0+j)*w+pb->tx]=mark|(pb->pad>>5)<<3;
                continue;
            }
            unsigned mask = 0, firstTop = 0;
            for (int j = 0; j < pb->R; j++) {
                unsigned cls = elev[i].tc[pb->tile[j]];
                unsigned bit = 1u << cls;
                mask |= bit;
                if (!firstTop && (TC_TOPMASK & bit)) firstTop = cls;
            }
            const unsigned furniture = (TC_TOPMASK & ~(1u << TC_LEDGE)) | (1u << TC_CAVE);
            elev[i].shape[bi] = firstTop | ((mask & furniture || !(mask & ~TC_TOPMASK)) ? 16 : 0)
                | ((pb->R <= 2 || mask == (1u << TC_PROP)) ? 32 : 0)
                | ((mask & (1u << TC_CLIFF)) ? 64 : 0) | ((mask & (1u << TC_LEDGE)) ? 128 : 0);
            if (elev[i].interior && !(mask & (1u << TC_PROP))) elev[i].shape[bi] |= 16;
            const unsigned shape = elev[i].shape[bi];
            const int surface = (shape & 64) ? 5 : (shape & 128) ? 4 :
                ((shape & 16) || (elev[i].interior && !(shape & 32))) ? 3 : 0;
            if (surface || pb->R <= 2 || box_allcls(&elev[i], pb, TC_TOPMASK | (1u << TC_PROP))) for (int rr_ = 0; rr_ < pb->R; rr_++) {
                int cx = pb->tx, cy = pb->ty0 + rr_;
                if (cx >= 0 && cy >= 0 && cx < w && cy < h) {
                    unsigned mark = surface ? surface : 2;
                    if (!surface && (pb->pad & 32)) mark = 6; /* offshore stone over a water floor */
                    if (!elev[i].interior && surface == 5 && pb->tile[rr_] == 17) mark |= 128;
                    elev[i].d[cy * w + cx] = mark;
                }
            }
        }
        /* Four corners share the plateau height wherever they meet a summit
           tile. Neighbouring slope tiles therefore agree at every vertex. */
        if (!elev[i].interior) {
            unsigned char *grid = elev[i].d;
            for (int y=0; y<h; y++) for (int x=0; x<w; x++) {
                unsigned char *cell = grid+y*w+x;
                if ((*cell & 7) < 4 || (*cell & 7) > 5) continue;
                unsigned corners=0;
                for (int k=0; k<4; k++) {
                    const int vx=x+(k&1), vy=y+(k>>1);
                    unsigned summit=0;
                    if (vx<w && vy<h) summit |= grid[vy*w+vx];
                    if (vx && vy<h) summit |= grid[vy*w+vx-1];
                    if (vx<w && vy) summit |= grid[(vy-1)*w+vx];
                    if (vx && vy) summit |= grid[(vy-1)*w+vx-1];
                    if (summit & 128) corners |= 8u<<k;
                }
                *cell |= corners;
            }
        }
        memset(elev[i].kep, 0, sizeof elev[i].kep);
        lua_pushinteger(L, i + 1);
        return 1;
    }
    lua_pushnil(L);
    return 1;
}
static int g_tile_classes(lua_State *L)
{
    size_t n; const char *s = luaL_checklstring(L, 1, &n);
    memset(g_tc_next, 0, sizeof g_tc_next); memcpy(g_tc_next, s, n < sizeof g_tc_next ? n : sizeof g_tc_next);
    return 0;
}
static void free_elevation(int i)
{
    elev_bytes -= (size_t)elev[i].w * elev[i].h + (size_t)elev[i].nbx * (sizeof(Box) + 1);
    free(elev[i].d);
    free(elev[i].bx);
    memset(&elev[i], 0, sizeof elev[i]);
}
static int g_elev_free(lua_State *L)
{
    int i = (int)luaL_checkinteger(L, 1) - 1;
    if (i >= 0 && i < ELEV_MAX && elev[i].d) {
        if (elev_queued(&elev[i])) {
            elev_retired[i] = 1;
            retirement_pending = 1;
        } else if (!elev_retired[i]) free_elevation(i);
    }
    return 0;
}
/* lift(scale_px_per_row[, sides[, shadows]]) */
static int g_lift_set(lua_State *L)
{
    g_lift = (float)luaL_optnumber(L, 1, 0.0); if (g_lift < 0) g_lift = 0;
    g_sides = (int)luaL_optinteger(L, 2, 1); g_shadow = (int)luaL_optinteger(L, 3, 0); g_noprops = (int)luaL_optinteger(L, 4, 0);
    return 0;
}
static inline int elev_at(const Elev *e, int tx, int ty)
{
    return (tx >= 0 && ty >= 0 && tx < e->w && ty < e->h) ? e->d[ty * e->w + tx] & 7 : 0;
}
/* canvas point (x, y) at height z above the ground plane -> screen point: nearer the camera by z*cos(a), shifted up by z*sin(a) */
static inline int proj_xyz(float x, float y, float z, float *px, float *py)
{
    if (gnd.k != 0.0f) return curved_xyz(x, y, z, px, py);
    /* the scale and the screen y only depend on (y, z), and the columns of one building share them: remember the last pair */
    static float cy = -1e30f, cz = -1e30f, csc, cpy; static int cok; static unsigned cgen;
    if (y != cy || z != cz || cgen != gnd_gen) {
        cgen = gnd_gen;
        float w = y - gnd.wvh * 0.5f;
        float den = gnd.d - w * gnd.sa - z * gnd.ca;
        cy = y; cz = z; cok = den >= 4.0f;
        if (cok) { csc = gnd.d / den; cpy = gnd.offy + gnd.wvh * 0.5f + (w * gnd.ca - z * gnd.sa) * csc; }
    }
    if (!cok) return 0;
    *px = gnd.offx + gnd.wvw * 0.5f + (x - gnd.wvw * 0.5f) * csc;
    *py = cpy;
    return 1;
}
/* an untextured quad in a flat colour (a side wall whose art is all near black must not come out as a black hole) */
static inline int flat_quad(const float *qx, const float *qy, int r, int g, int b)
{
    const float sc = (float)vp_scale;
    gsKit_prim_quad(gs, vp_ox + qx[0] * sc, vp_oy + qy[0] * sc, vp_ox + qx[1] * sc, vp_oy + qy[1] * sc,
                    vp_ox + qx[2] * sc, vp_oy + qy[2] * sc, vp_ox + qx[3] * sc, vp_oy + qy[3] * sc, 1, GS_SETREG_RGBAQ(r, g, b, 128, 0x00));
    return 1;
}
static inline u64 shade_color(int r, int g, int b, int a, float k)
{
    return GS_SETREG_RGBAQ((int)(r * k), (int)(g * k), (int)(b * k), a, 0x00);
}
static inline void tile_uv(const Elev *e, int tile, float *u1, float *v1, float *u2, float *v2)
{
    *u1 = (float)((tile % e->perRow) * 8); *v1 = (float)((tile / e->perRow) * 8);
    *u2 = *u1 + 8.0f; *v2 = *v1 + 8.0f;
}
/* ---- per-tileset tables for the 3D world ----
   Colour key: the art of props (trees, fences, signs: boxes of at most two rows) has the ground colour painted behind it. A copy of the tileset
   (k_img, a few tens of KB) has those background texels made transparent, found by flood-filling inward from the tile border over the tile's
   lightest border colour, so a prop stands up as its own silhouette (what PotatoVoxel does with alpha discard). The ground under a keyed tile
   is drawn flat in its background colour instead, so nothing is lost on the floor.
   Mid tone: the colour of the median-brightness texel of a tile, used for flat side walls (the tile's own centre texel is often an outline). */
#define TS_MAX 8       /* tileset images in use at once: the engine draws the window once per palette zone, each zone with its own recoloured image */
typedef struct {
    const unsigned *px;                              /* the tileset image these tables belong to */
    unsigned epoch;
    int nslot;
    int drum_lid; /* 1 + packed atlas coordinates; -1 if this atlas has no room */
    unsigned char done[TILE_MAX];                    /* 1 = keyed copy exists, 2 = examined, nothing to key */
    short bx[TILE_MAX], by[TILE_MAX];                /* a background texel of a keyed tile (in the tileset) */
    short sx[TILE_MAX], sy[TILE_MAX];                /* where the keyed copy of the tile sits (padding rows below the tileset) */
    short mx[TILE_MAX], my[TILE_MAX]; unsigned char mok[TILE_MAX];
    unsigned char grs[TILE_MAX];                              /* 0 = unknown, 1 = not grass, 2 = grass (mown-stripe candidates) */
    unsigned char tp[TILE_MAX], tx0[TILE_MAX], tx1[TILE_MAX]; /* top row of the prop's silhouette and its horizontal span there */
    unsigned char tpm[TILE_MAX];                              /* the mean over the 8 pixel columns of the first drawn (non-background) row: how far a roof tile's silhouette tapers in */
    short kf[TILE_MAX];                                       /* 0 = none, else 1 + the ground tile this prop's background was painted from (drawn on the floor under the prop) */
    short dxk[TILE_MAX], dyk[TILE_MAX];                       /* a dark (about the 15th percentile) opaque texel: the shaded sides of round props */
    short hx[TILE_MAX], hy[TILE_MAX];                         /* the brightest texel: the lid's highlight */
    short cx[TILE_MAX], cy[TILE_MAX];                         /* brightest opaque texel (the lid colour), in the keyed copy */
    unsigned char dk[TILE_MAX];                               /* 0 = unknown, 1 = normal, 2 = a dark band (a roof's eave row) */
} TileSet;
static TileSet tsets[TS_MAX];
static TileSet *ts_cur; static int ts_idx, ts_next; static unsigned ts_epoch;
#define k_done (ts_cur->done)
#define k_bx (ts_cur->bx)
#define k_by (ts_cur->by)
#define k_sx (ts_cur->sx)
#define k_sy (ts_cur->sy)
#define k_nslot (ts_cur->nslot)
#define m_x (ts_cur->mx)
#define m_y (ts_cur->my)
#define m_ok (ts_cur->mok)
static void tileset_bind(const Img *im)
{
    for (int i = 0; i < TS_MAX; i++) if (tsets[i].px == im->px) { ts_cur = &tsets[i]; ts_idx = i; return; }
    ts_idx = ts_next; ts_next = (ts_next + 1) % TS_MAX;
    ts_cur = &tsets[ts_idx];
    memset(ts_cur, 0, sizeof *ts_cur);
    ts_cur->px = im->px; ts_cur->epoch = ++ts_epoch;
    printf("[ps2] 3D tileset image %d: %dx%d (padded %dx%d)\n", (int)(im - imgs) + 1, im->w, im->h, im->pw, im->ph);
}
static inline int px_lum(const unsigned char *p) { return p[0] * 3 + p[1] * 6 + p[2]; }
/* A tileset whose padding rows are used up (or that has none) is re-allocated 128 rows tall: 160 slots, enough to key every tile of a 128x48 tileset.
   The texture grows from 32 to 64 KB, so only tilesets that actually need it pay for it. */
static int grow_tileset(Img *im)
{
    if (im->pw > 128 || im->ph >= 128 || !im->px) return 0;
    u32 *np = memalign(64, (size_t)im->pw * 128 * 4);
    if (!np) return 0;
    memset(np, 0, (size_t)im->pw * 128 * 4);
    memcpy(np, im->px, (size_t)im->pw * im->ph * 4);
    const int old_height = im->ph;
    free(im->px);
    im->px = np; im->ph = 128; im->gen = 0;
    im->size = gsKit_texture_size(im->pw, 128, GS_PSM_CT32);
    img_bytes += (size_t)im->pw * (128 - old_height) * 4;
    ts_cur->px = np;
    return 1;
}
static void key_tile(const Img *im, int tile, int perRow, int topOnly)
{   /* topOnly: a roof's top tile -- seeds only along the tile's top row, so the ground-coloured corners outside the roof silhouette are keyed but a shingle highlight enclosed by the roof outline is not */
    if (tile < 0 || tile >= TILE_MAX || k_done[tile]) return;
    k_done[tile] = 2;
    int tx0 = (tile % perRow) * 8, ty0 = (tile / perRow) * 8;
    if (tx0 + 8 > im->w || ty0 + 8 > im->h) return;
#define KPX(img, x, y) ((unsigned char *)((img)->px + (size_t)(ty0 + (y)) * (img)->pw + tx0 + (x)))
    int best = -1; const unsigned char *bp = NULL;
    for (int y = 0; y < 8; y++) for (int x = 0; x < 8; x++) {
        if (x != 0 && x != 7 && y != 0 && y != 7) continue;
        if (topOnly && y != 0) continue;
        const unsigned char *q = KPX(im, x, y);
        if (q[3] < 64) continue;
        int l = px_lum(q); if (l > best) { best = l; bp = q; }
    }
    if (!bp || best < 1500) return;   /* a real background is light (grass, path, floor); a dark or brown border colour is the art itself */
    unsigned char cr = bp[0], cg = bp[1], cb = bp[2], mask[64]; int stack[64], sp = 0, cnt = 0;
    memset(mask, 0, sizeof mask);
    for (int y = 0; y < 8; y++) for (int x = 0; x < 8; x++) {
        if (x != 0 && x != 7 && y != 0 && y != 7) continue;
        if (topOnly && y != 0) continue;
        const unsigned char *q = KPX(im, x, y);
        if (q[3] >= 64 && q[0] == cr && q[1] == cg && q[2] == cb && !mask[y * 8 + x]) { mask[y * 8 + x] = 1; stack[sp++] = y * 8 + x; cnt++; }
    }
    while (sp > 0) {
        int c = stack[--sp], cx = c & 7, cy = c >> 3;
        static const int dx[4] = { 1, -1, 0, 0 }, dy[4] = { 0, 0, 1, -1 };
        for (int k = 0; k < 4; k++) {
            int nx = cx + dx[k], ny = cy + dy[k];
            if (nx < 0 || ny < 0 || nx > 7 || ny > 7 || mask[ny * 8 + nx]) continue;
            const unsigned char *q = KPX(im, nx, ny);
            if (q[3] >= 64 && q[0] == cr && q[1] == cg && q[2] == cb) { mask[ny * 8 + nx] = 1; stack[sp++] = ny * 8 + nx; cnt++; }
        }
    }
    if (cnt == 0 || cnt > 52) return;   /* nothing behind it, or a flat tile that is all background */
    {   /* the keyed copy goes into the unused padding rows below the tileset (the texture is padded to a power of two): no extra texture */
        int pad0 = (im->h + 7) & ~7, cols = im->pw / 8, rows = (im->ph - pad0) / 8;
        if ((rows <= 0 || k_nslot >= rows * cols) && grow_tileset((Img *)im)) rows = (im->ph - pad0) / 8;
        if (rows <= 0 || k_nslot >= rows * cols) return;
        int sx = (k_nslot % cols) * 8, sy = pad0 + (k_nslot / cols) * 8;
        for (int y = 0; y < 8; y++) for (int x = 0; x < 8; x++) {
            unsigned char *d = (unsigned char *)(im->px + (size_t)(sy + y) * im->pw + sx + x);
            memcpy(d, KPX(im, x, y), 4);
            if (mask[y * 8 + x]) { d[3] = 0; k_bx[tile] = (short)(tx0 + x); k_by[tile] = (short)(ty0 + y); }
        }
        k_sx[tile] = (short)sx; k_sy[tile] = (short)sy; k_nslot++;
        {
            int top = -1, x0 = 8, x1 = -1, bl = -1, bxp = 0, byp = 0, nl = 0; int lv[64], lxp[64], lyp[64];
            for (int y = 0; y < 8; y++) for (int x = 0; x < 8; x++) {
                if (mask[y * 8 + x]) continue;
                const unsigned char *q = KPX(im, x, y);
                if (q[3] < 64) continue;
                if (top < 0) top = y;
                if (y <= top + 2) { if (x < x0) x0 = x; if (x > x1) x1 = x; }   /* widest of the top three rows: the lid's width */
                int l = px_lum(q); if (l > bl) { bl = l; bxp = x; byp = y; }
                { int k = nl++; while (k > 0 && lv[k - 1] > l) { lv[k] = lv[k - 1]; lxp[k] = lxp[k - 1]; lyp[k] = lyp[k - 1]; k--; } lv[k] = l; lxp[k] = x; lyp[k] = y; }
            }
            /* the lid / side colour is a mid-light tone of the art (about the 60th percentile), not its brightest texel: a canopy's highlight is the
               same lime as the ground, which made a tree's top vanish into the floor */
            ts_cur->hx[tile] = (short)(sx + bxp); ts_cur->hy[tile] = (short)(sy + byp);
            if (nl >= 4) { int kd = nl * 15 / 100; ts_cur->dxk[tile] = (short)(sx + lxp[kd]); ts_cur->dyk[tile] = (short)(sy + lyp[kd]); } else { ts_cur->dxk[tile] = (short)(sx + bxp); ts_cur->dyk[tile] = (short)(sy + byp); }
            if (nl >= 4) { const unsigned char *bq = KPX(im, bxp, byp); if (bq[1] > bq[0] + 30 && bq[1] > bq[2] + 30) { int k = nl * 60 / 100; bxp = lxp[k]; byp = lyp[k]; } }
            ts_cur->tp[tile] = (unsigned char)(top < 0 ? 0 : top);
            { int sum = 0; for (int x = 0; x < 8; x++) { int yt = 8; for (int y = 0; y < 8; y++) if (!mask[y * 8 + x] && KPX(im, x, y)[3] >= 64) { yt = y; break; } sum += yt; } ts_cur->tpm[tile] = (unsigned char)((sum + 4) / 8); }
            ts_cur->tx0[tile] = (unsigned char)(x1 < 0 ? 0 : x0); ts_cur->tx1[tile] = (unsigned char)(x1 < 0 ? 7 : x1);
            ts_cur->cx[tile] = (short)(sx + bxp); ts_cur->cy[tile] = (short)(sy + byp);
        }
        {   /* the ground tile this art's background came from: the plain tile that agrees with the most background pixels (a perfect match is the ground the prop was drawn on) */
            int bestc = -1, bests = -1, bestd = 1 << 30, ntiles = (im->h / 8) * perRow; if (ntiles > TILE_MAX) ntiles = TILE_MAX;
            for (int c = 0; c < ntiles; c++) {
                if (c == tile) continue;
                const int cx0 = (c % perRow) * 8, cy0 = (c / perRow) * 8; int sc = 0, dark = 0, opaque = 0;
                for (int y = 0; y < 8; y++) for (int x = 0; x < 8; x++) {
                    const unsigned char *q = (const unsigned char *)(im->px + (size_t)(cy0 + y) * im->pw + cx0 + x);
                    if (q[3] < 64) continue;
                    opaque++; if (px_lum(q) < 1500) dark++;
                    if (mask[y * 8 + x]) { const unsigned char *o = KPX(im, x, y); if (q[0] == o[0] && q[1] == o[1] && q[2] == o[2]) sc++; }
                }
                if (opaque < 60) continue;
                if (sc > bests || (sc == bests && dark < bestd)) { bests = sc; bestd = dark; bestc = c; }
            }
            ts_cur->kf[tile] = (bestc >= 0 && bests >= cnt) ? (short)(bestc + 1) : 0;   /* only a perfect match is trusted */
        }
        k_done[tile] = 1; ((Img *)im)->gen = 0;   /* re-upload the tileset once */
    }
}
static void mid_tile(const Img *im, int tile, int perRow)
{
    if (tile < 0 || tile >= TILE_MAX || m_ok[tile]) return;
    int tx0 = (tile % perRow) * 8, ty0 = (tile / perRow) * 8, n = 0, ls[64], ix[64];
    m_ok[tile] = 1; m_x[tile] = (short)tx0; m_y[tile] = (short)ty0;
    if (tx0 + 8 > im->w || ty0 + 8 > im->h) return;
    for (int y = 0; y < 8; y++) for (int x = 0; x < 8; x++) {
        const unsigned char *q = KPX(im, x, y);
        if (q[3] < 64) continue;
        int l = px_lum(q), j = n++;
        while (j > 0 && ls[j - 1] > l) { ls[j] = ls[j - 1]; ix[j] = ix[j - 1]; j--; }
        ls[j] = l; ix[j] = y * 8 + x;
    }
    if (n) { m_x[tile] = (short)(tx0 + (ix[n / 2] & 7)); m_y[tile] = (short)(ty0 + (ix[n / 2] >> 3)); }
}
/* Grass: a tile whose average colour is clearly green (the pale path/floor tiles are not saturated enough). */
static int grass_tile(const Img *im, int tile, int perRow)
{
    if (tile < 0 || tile >= TILE_MAX) return 0;
    if (ts_cur->grs[tile]) return ts_cur->grs[tile] == 2;
    int tx0 = (tile % perRow) * 8, ty0 = (tile / perRow) * 8, sr = 0, sg = 0, sb = 0, n = 0;
    ts_cur->grs[tile] = 1;
    if (tx0 + 8 > im->w || ty0 + 8 > im->h) return 0;
    for (int y = 0; y < 8; y++) for (int x = 0; x < 8; x++) {
        const unsigned char *q = KPX(im, x, y);
        if (q[3] < 64) continue;
        sr += q[0]; sg += q[1]; sb += q[2]; n++;
    }
    if (n > 0 && sg / n > sb / n + 60 && sg / n > sr / n + 20) ts_cur->grs[tile] = 2;
    return ts_cur->grs[tile] == 2;
}
/* once per elevation and tileset: key the art of its props */
static void prepare_drum_lid(Img *im, int tile, int perRow)
{
    if (ts_cur->drum_lid) return;
    const int cols = im->pw / 8, pad = (im->h + 7) & ~7;
    if (!cols || (k_nslot >= (im->ph - pad) / 8 * cols && !grow_tileset(im))) {
        ts_cur->drum_lid = -1;
        return;
    }
    const int tx = tile % perRow * 8, ty = tile / perRow * 8;
    if (tx + 8 > im->w || ty + 8 > im->h) return;
    const int slot = k_nslot++, x0 = (slot % cols) * 8, y0 = pad + (slot / cols) * 8;
    const u32 light = im->px[(ty + 3) * im->pw + tx + 6];
    const u32 dark = im->px[(ty + 1) * im->pw + tx + 4];
    static const unsigned char ring[8] = {0, 0x3c, 0x42, 0x42, 0x42, 0x42, 0x3c, 0};
    for (int y = 0; y < 8; y++) for (int x = 0; x < 8; x++)
        im->px[(y0+y)*im->pw+x0+x] = ring[y] & (1 << x) ? dark : light;
    ts_cur->drum_lid = 1 + y0 * 256 + x0;
    im->gen = 0;
}
static void key_elev(const Img *im, Elev *e)
{
    if (e->kep[ts_idx] == ts_cur->epoch) return;
    e->kep[ts_idx] = ts_cur->epoch;
    for (int i = 0; i < e->nbx; i++) {
        const Box *bx = &e->bx[i];
        if (bx->pad & 28) continue;
        if (!ts_cur->drum_lid && (bx->tx - e->ox) % 2 == 0 && TCL(bx->tile[0]) == TC_BOLLARD)
            prepare_drum_lid((Img *)im, bx->tile[0], e->perRow);
        if (elev_at(e,bx->tx,bx->ty0) >= 3) continue;
        if (bx->R <= 2 || box_allcls(e, bx, 1u << TC_PROP)) for (int j = 0; j < bx->R; j++) key_tile(im, bx->tile[j], e->perRow, 0);   /* props and standee-class boxes */
        else if (!(bx->pad & 1) && !(bx->pad & 28)) key_tile(im, bx->tile[0], e->perRow, 1);
    }
}
/* texture and texel rect for a tile of a prop: the keyed copy when it has one */
static inline GSTEXTURE *prop_uv(GSTEXTURE *t, GSTEXTURE *kt, const Elev *e, int tile, int prop, float *u1, float *v1, float *u2, float *v2)
{
    if (prop && kt && tile >= 0 && tile < TILE_MAX && k_done[tile] == 1) {
        *u1 = (float)k_sx[tile]; *v1 = (float)k_sy[tile]; *u2 = *u1 + 8.0f; *v2 = *v1 + 8.0f;
        return kt;
    }
    tile_uv(e, tile, u1, v1, u2, v2);
    return t;
}
/* one textured quad from four screen points TL, TR, BL, BR (logical units) */
static int g_box_merge = 0;   /* dev: merge identical columns (off: see Milestone 4h) */
static int g_rep_n = 1, g_rep_used;   /* columns merged into the volume being drawn: its tile quads repeat the tile along the run */
static inline int quad4(GSTEXTURE *t, const float *sx, const float *sy, float u1, float v1, float u2, float v2, u64 color)
{
    float minx = sx[0], maxx = sx[0], miny = sy[0], maxy = sy[0];
    for (int k = 1; k < 4; k++) { if (sx[k] < minx) minx = sx[k]; if (sx[k] > maxx) maxx = sx[k]; if (sy[k] < miny) miny = sy[k]; if (sy[k] > maxy) maxy = sy[k]; }
    if (maxx <= 0 || maxy <= 0 || minx >= LOGICAL_W || miny >= LOGICAL_H) return 0;
    float s = (float)vp_scale, X[4], Y[4], Un[4] = { u1, u2, u1, u2 }, Vn[4] = { v1, v1, v2, v2 };
    for (int k = 0; k < 4; k++) { X[k] = vp_ox + sx[k] * s; Y[k] = vp_oy + sy[k] * s; }
    if (g_rep_n > 1 && !g_run_clamp) { g_run_clamp = GS_SETREG_CLAMP(GS_CMODE_REGION_REPEAT, GS_CMODE_REGION_REPEAT, 7, ((int)u1) & ~7, 7, ((int)v1) & ~7); g_rep_used = 1; }
    fast_tex_quad_rc(t, X, Y, Un, Vn, color);
    g_run_clamp = 0;
    return 1;
}
/* quad from two ground-plane edges at heights: far edge (yfar, zfar) on top, near edge (ynear, znear) below, between x1 and x2 */
static int quad_xyz(GSTEXTURE *t, float x1, float x2, float yfar, float zfar, float ynear, float znear, float u1, float v1, float u2, float v2, u64 color)
{
    float sx[4], sy[4];
    if (!proj_xyz(x1, yfar, zfar, &sx[0], &sy[0]) || !proj_xyz(x2, yfar, zfar, &sx[1], &sy[1]) ||
        !proj_xyz(x1, ynear, znear, &sx[2], &sy[2]) || !proj_xyz(x2, ynear, znear, &sx[3], &sy[3])) return 0;
    return quad4(t, sx, sy, u1, v1, u2, v2, color);
}
/* Draws one volume; returns the number of quads emitted. (offX, offY, scX, scY) map world pixels to canvas pixels as in drawbatch.
   Shapes, by the number of art rows R of the column and the repeat flag (modelled on PotatoVoxel):
   - R <= 2 (trees, fences, signs, furniture): a prop. All rows stand up on the south face (colour-keyed art), the top tile lies over the top;
     a one-row prop gets a thin lid in its brightest colour behind the front instead.
   - repeat unit of 3+ rows (cliff and cave faces): a flat-topped block, top tile on the roof.
   - otherwise a building: the lower R-2 art rows stand up as the front wall at true scale up to the eave, and the 2 upper art rows (the
     roof in the 2D picture) become the gable: ridge at the middle of the footprint's depth, 2 rows above the eave, the slope textured with
     those rows (eave row nearest the front), the back slope darker, and the gable end closed by a flat tone on the side wall. */
/* A round tree (PotatoVoxel's kanto_tree_small: a 3 px trunk under a 14 px ball that tapers at the top), built from a trunk and three stacked
   drums. Each drum is a front skirt plus a hexagonal top (two quads), drawn bottom to top, so a camera looking down sees stepped, lit tiers.
   Xc, Yc = the 16x16 cell's centre on the ground; Hz = the tree's height. Colours are the art's own lit texel at (u1..v2), darkened per tier. */
static int g_tree_dome = 1;   /* 1 = stacked dome trees (reference look), 0 = crossed-card trees */
static int draw_tree(GSTEXTURE *kt, float Xc, float Yc, float rx, float ry, float Hz, float u1, float v1, float u2, float v2, float lu1, float lv1, float lu2, float lv2, float du1, float dv1, float du2, float dv2, int r, int g, int b, int a)
{
    static const float zb[3] = { 0.26f, 0.52f, 0.78f }, zt[3] = { 0.52f, 0.78f, 1.0f }, hw[3] = { 1.0f, 0.93f, 0.52f };
    static const float kh[3] = { 0.50f, 0.66f, 0.84f };   /* tier shades: dark skirts, lit tops (mid texel); the top tier uses the lit texel */
    float px[4], py[4]; int n = 0;
    /* trunk: a narrow front-facing post under the first drum */
    {
        float x0 = Xc - 0.22f * rx, x1 = Xc + 0.22f * rx, y = Yc + 0.15f * ry;
        if (proj_xyz(x0, y, zt[0] * Hz * 0.5f, &px[0], &py[0]) && proj_xyz(x1, y, zt[0] * Hz * 0.5f, &px[1], &py[1]) && proj_xyz(x0, y, 0.0f, &px[2], &py[2]) && proj_xyz(x1, y, 0.0f, &px[3], &py[3]))
            n += quad4(kt, px, py, u1, v1, u2, v2, shade_color(r, g, b, a, 0.30f));
    }
    for (int i = 0; i < 3; i++) {
        const float w = hw[i] * rx, d = hw[i] * ry, z0 = zb[i] * Hz, z1 = zt[i] * Hz;
        /* skirt: the front of the drum */
        if (proj_xyz(Xc - 0.80f * w, Yc + 0.55f * d, z1, &px[0], &py[0]) && proj_xyz(Xc + 0.80f * w, Yc + 0.55f * d, z1, &px[1], &py[1]) &&
            proj_xyz(Xc - 0.80f * w, Yc + 0.55f * d, z0, &px[2], &py[2]) && proj_xyz(Xc + 0.80f * w, Yc + 0.55f * d, z0, &px[3], &py[3]))
            n += quad4(kt, px, py, i == 2 ? lu1 : u1, i == 2 ? lv1 : v1, i == 2 ? lu2 : u2, i == 2 ? lv2 : v2, shade_color(r, g, b, a, i == 2 ? 0.52f : (i ? 0.42f : 0.32f)));
        /* top: a hexagon as two trapezoids (far half, near half) */
        if (proj_xyz(Xc - 0.55f * w, Yc - d, z1, &px[0], &py[0]) && proj_xyz(Xc + 0.55f * w, Yc - d, z1, &px[1], &py[1]) &&
            proj_xyz(Xc - w, Yc, z1, &px[2], &py[2]) && proj_xyz(Xc + w, Yc, z1, &px[3], &py[3]))
            n += quad4(kt, px, py, i == 2 ? lu1 : u1, i == 2 ? lv1 : v1, i == 2 ? lu2 : u2, i == 2 ? lv2 : v2, shade_color(r, g, b, a, i == 2 ? 0.92f : kh[i]));
        if (proj_xyz(Xc - w, Yc, z1, &px[0], &py[0]) && proj_xyz(Xc + w, Yc, z1, &px[1], &py[1]) &&
            proj_xyz(Xc - 0.55f * w, Yc + d, z1, &px[2], &py[2]) && proj_xyz(Xc + 0.55f * w, Yc + d, z1, &px[3], &py[3]))
            n += quad4(kt, px, py, i == 2 ? lu1 : u1, i == 2 ? lv1 : v1, i == 2 ? lu2 : u2, i == 2 ? lv2 : v2, shade_color(r, g, b, a, i == 2 ? 0.94f : kh[i] * 0.94f));
    }
    return n;
}
/* A grey bollard / drum (PotatoVoxel's pole_stone: a 16 px round drum as tall as it is wide): a skirt split into a lit and a shaded half, and a top with a
   darker rim and a lit face (hexagons of two quads each). */
static int draw_drum(GSTEXTURE *kt, float Xc, float Yc, float rx, float ry, float Hz, float u1, float v1, float u2, float v2, float lu1, float lv1, float lu2, float lv2, int r, int g, int b, int a, int lid)
{
    float px[4], py[4]; int n = 0;
    const float yf = Yc + 0.55f * ry;
    /* skirt: left half lit, right half in shade */
    for (int h = 0; h < 2; h++) {
        const float xa = h ? Xc : Xc - 0.86f * rx, xb = h ? Xc + 0.86f * rx : Xc;
        if (proj_xyz(xa, yf, Hz, &px[0], &py[0]) && proj_xyz(xb, yf, Hz, &px[1], &py[1]) && proj_xyz(xa, yf, 0.0f, &px[2], &py[2]) && proj_xyz(xb, yf, 0.0f, &px[3], &py[3]))
            n += quad4(kt, px, py, h ? (u1+u2)*0.5f : u1, v1, h ? u2 : (u1+u2)*0.5f, v2, shade_color(r, g, b, a, h ? 0.63f : 0.88f));
    }
    for (int pass = 0; pass < 2; pass++) {   /* 0: the rim, 1: the lit face inset */
        const float w = (pass ? 0.78f : 1.0f) * rx, d = (pass ? 0.78f : 1.0f) * ry;
        const float k = pass ? 1.0f : 0.70f;
        float cu1 = lu1, cv1 = lv1, cu2 = lu2, cv2 = lv2;
        if (pass && lid > 0) {
            
            cu1 = (lid-1) % 256; cv1 = (lid-1) / 256;
            cu2 = cu1 + 8; cv2 = cv1 + 8;
        }
        const float vm = (cv1 + cv2) * 0.5f;
        if (proj_xyz(Xc - 0.55f * w, Yc - d, Hz, &px[0], &py[0]) && proj_xyz(Xc + 0.55f * w, Yc - d, Hz, &px[1], &py[1]) &&
            proj_xyz(Xc - w, Yc, Hz, &px[2], &py[2]) && proj_xyz(Xc + w, Yc, Hz, &px[3], &py[3]))
            n += quad4(kt, px, py, cu1, cv1, cu2, vm, shade_color(r, g, b, a, k));
        if (proj_xyz(Xc - w, Yc, Hz, &px[0], &py[0]) && proj_xyz(Xc + w, Yc, Hz, &px[1], &py[1]) &&
            proj_xyz(Xc - 0.55f * w, Yc + d, Hz, &px[2], &py[2]) && proj_xyz(Xc + 0.55f * w, Yc + d, Hz, &px[3], &py[3]))
            n += quad4(kt, px, py, cu1, vm, cu2, cv2, shade_color(r, g, b, a, k * 0.94f));
    }
    return n;
}
/* The gable end of a roof as three stacked, narrowing steps (the stair-stepped silhouette of a voxel roof) instead of one triangle. flat: a plain colour,
   otherwise the texel (u1..v2) of the texture t shaded by `color`. */
static int gable_steps(GSTEXTURE *t, float wx, float Yn, float Ys, float Ht, float rise, int flat, int fr, int fg, int fb, float u1, float v1, float u2, float v2, u64 color)
{
    const float Ym = (Yn + Ys) * 0.5f;
    int n = 0;
    for (int k = 0; k < 3; k++) {
        const float za = Ht + rise * (float)k / 3.0f, zb = Ht + rise * (float)(k + 1) / 3.0f;
        const float ia = (Ym - Yn) * (float)k / 3.0f * 1.0f, ib = ia + (Ym - Yn) / 3.0f;
        const float ya = Yn + ia, yb = Ys - ia;   /* the step spans the roof's depth at its lower edge */
        (void)ib;
        float sx[4], sy[4];
        if (proj_xyz(wx, ya, zb, &sx[0], &sy[0]) && proj_xyz(wx, yb, zb, &sx[1], &sy[1]) && proj_xyz(wx, ya, za, &sx[2], &sy[2]) && proj_xyz(wx, yb, za, &sx[3], &sy[3]))
            n += flat ? flat_quad(sx, sy, fr, fg, fb) : quad4(t, sx, sy, u1, v1, u2, v2, color);
    }
    return n;
}
/* PotatoVoxel's low-end tree (Structures.lua, "SPRITE CROSSHAIR"): the tree's own sprite as a flat card through the cell's centre, plus the same card at +45 and
   -45 degrees about the vertical axis (a crossed billboard). The arms project at 70.7% width and their far edges rise above the front card's, so the canopy gets
   slanted shoulders, and a lit / shaded pair reads as a rounded dome. Each tile column draws its own half of the cross (u in -8..0 or 0..8 px from the cell
   centre) from its own two tiles (top, bottom), so nothing needs the neighbour column's tiles. Keyed art: the background is transparent.
   pairpos < 0 = left column, > 0 = right column; lite >= 2 draws the front card only. */
static int draw_tree_cards(GSTEXTURE *t, GSTEXTURE *kt, const Elev *e, int pairpos, float Xc, float Yc, float scX, float scY, float H, int tile0, int tile1, int lite, int r, int g, int b, int a)
{
    static const float C = 0.70710678f, S = 0.70710678f;
    const float u0 = pairpos < 0 ? -8.0f : 0.0f, u1 = pairpos < 0 ? 0.0f : 8.0f;
    const int tiles[2] = { tile0, tile1 };
    int n = 0;
    /* card 0: the -45 arm, 1: the +45 arm, 2: the front card (drawn last: it owns the centre) */
    for (int card = (lite >= 2 ? 2 : 0); card < 3; card++) {
        const float cs = card == 2 ? 1.0f : C, ss = card == 0 ? -S : (card == 1 ? S : 0.0f);
        const float shade = card == 2 ? 1.0f : (card == 1 ? 0.92f : 0.74f);
        const float xl = Xc + u0 * cs * scX, xr = Xc + u1 * cs * scX, yl = Yc + u0 * ss * scY, yr = Yc + u1 * ss * scY;
        for (int j = 0; j < 2; j++) {
            const float zt = H * (1.0f - 0.5f * (float)j), zb = H * (1.0f - 0.5f * (float)(j + 1));
            float sx[4], sy[4], ua, va, ub, vb;
            GSTEXTURE *tt = prop_uv(t, kt, e, tiles[j], 1, &ua, &va, &ub, &vb);
            if (proj_xyz(xl, yl, zt, &sx[0], &sy[0]) && proj_xyz(xr, yr, zt, &sx[1], &sy[1]) && proj_xyz(xl, yl, zb, &sx[2], &sy[2]) && proj_xyz(xr, yr, zb, &sx[3], &sy[3]))
                n += quad4(tt, sx, sy, ua, va, ub, vb, shade_color(r, g, b, a, shade));
        }
    }
    return n;
}
/* A roof column spans the entire depth. Its atlas pattern repeats in world
   pixels, keeping the course spacing constant for different footprints. */
static int draw_building(GSTEXTURE *t, const Elev *e, const Box *box, const BuildingProfile *p,
                         float wx1, float wx2, float yn, float ys, int r, int g, int b, int a)
{
    const int edge = box->pad >> 5;
    /* the roof overhangs the gable walls a little at the open ends of a building (wx = the wall's own extent) */
    const float ov = p->ridge ? (wx2 - wx1) / (float)(g_rep_n > 0 ? g_rep_n : 1) * 0.22f : 0.0f;
    const float x1 = wx1 - (edge == 1 ? ov : 0.0f), x2 = wx2 + (edge == 4 ? ov : 0.0f);
    const float lift = g_lift * 0.125f;
    const float height = lift * p->wall;
    const float trim = g_lift * (p->eave ? 0.55f : 0.28f);
    const float top = height + trim;
    const float rise = lift * p->ridge;
    const float leftEnd = edge==1 ? 1.0f : (edge==2 || edge==4) ? 0.5f : 0.0f;
    const float rightEnd = edge==4 ? 1.0f : (edge==3 || edge==1) ? 0.5f : 0.0f;
    const float leftRise = rise*(1-0.70f*leftEnd), rightRise = rise*(1-0.70f*rightEnd);
    const float bevel = p->ridge && p->steps ? (ys-yn)*0.14f : 0;
    const float backLeft=yn+bevel*leftEnd, backRight=yn+bevel*rightEnd;
    const int tower = box->R > BOX_MAXR && p->rows == BOX_MAXR;
    /* Preserve the footprint of repeated storeys. The top four source rows
       form the roof, the facade advances from the eave to the entrance. */
    const float roofEnd = tower ? yn + (ys - yn) * 4 / box->R : ys;
    const float ridgeY = (yn + roofEnd) * 0.5f;
    float sx[4], sy[4], u1, v1, u2, v2;
    const float endLeft = top, endRight = top;   /* eaves sit on the wall top: a clean gable, no floating cap */
    if (!proj_xyz(x1, backLeft, endLeft, &sx[0], &sy[0]) || !proj_xyz(x2, backRight, endRight, &sx[1], &sy[1]) ||
        !proj_xyz(x1, roofEnd, endLeft, &sx[2], &sy[2]) || !proj_xyz(x2, roofEnd, endRight, &sx[3], &sy[3])) return 0;
    float gx, gy;
    if (!proj_xyz(wx1, ys, 0, &gx, &gy) || gy <= 0) return 0;
    int n = 0;
    if ((edge == 1 && wx1 > gnd.wvw * 0.5f) || (edge == 4 && wx2 < gnd.wvw * 0.5f)) {
        const float x = edge == 1 ? wx1 : wx2;
        float xx[4], yy[4];
        if (proj_xyz(x, yn+bevel, top, &xx[0], &yy[0]) && proj_xyz(x, roofEnd, top, &xx[1], &yy[1]) &&
            proj_xyz(x, yn, 0, &xx[2], &yy[2]) && proj_xyz(x, ys, 0, &xx[3], &yy[3])) {
            tile_uv(e, box->tile[0], &u1, &v1, &u2, &v2);
            n += quad4(t, xx, yy, u1+2.2f,v1+1.2f,u1+2.8f,v1+1.8f,shade_color(r,g,b,a,p->side*0.01f));
        }
    }
    if (rise && ((edge==1 && wx1>gnd.wvw*0.5f) || (edge==4 && wx2<gnd.wvw*0.5f))) {
        const float x=edge==1?wx1:wx2;
        float xx[4],yy[4];
        if (proj_xyz(x,yn+bevel,top,&xx[0],&yy[0]) && proj_xyz(x,ridgeY,top+rise*0.30f,&xx[1],&yy[1]) &&
            proj_xyz(x,roofEnd,top,&xx[2],&yy[2])) {
            xx[3]=xx[2]; yy[3]=yy[2];
            tile_uv(e,box->tile[0],&u1,&v1,&u2,&v2);
            n+=quad4(t,xx,yy,u1+2.2f,v1+1.2f,u1+2.8f,v1+1.8f,shade_color(r,g,b,a,p->side*0.01f));
        }
    }
    tile_uv(e, box->tile[p->eave ? p->roof-1 : 0], &u1,&v1,&u2,&v2);   /* a ridged roof uses the shingle tile; the stripe tile stretched into bands */
    const int mask = p->eave ? 7 : 3;
    if (!p->eave) v1 += 4;
    const u64 repeat = GS_SETREG_CLAMP(GS_CMODE_REGION_REPEAT,GS_CMODE_REGION_REPEAT,7,(int)u1,mask,(int)v1);
    const float roofUV = tower ? 32 : box->R * 8;
    g_rep_used = 1;
    if (rise > 0) {
        float rx[2], ry[2];
        if (!proj_xyz(x1,ridgeY,top+leftRise,&rx[0],&ry[0]) ||
            !proj_xyz(x2,ridgeY,top+rightRise,&rx[1],&ry[1])) return n;
        const float backX[] = {sx[0],sx[1],rx[0],rx[1]}, backY[] = {sy[0],sy[1],ry[0],ry[1]};
        g_run_clamp = repeat;
        n += quad4(t,backX,backY,u1,v1,u1+8*g_rep_n,v1+roofUV/2,shade_color(r,g,b,a,0.80f));
        {   /* ridge cap: a thin dark course along the top */
            float cx[4], cy[4];
            const float cz = top + g_lift * 0.10f, cw = (roofEnd - yn) * 0.035f;
            if (proj_xyz(x1, ridgeY - cw, cz+leftRise, &cx[0], &cy[0]) && proj_xyz(x2, ridgeY - cw, cz+rightRise, &cx[1], &cy[1]) &&
                proj_xyz(x1, ridgeY + cw, cz+leftRise, &cx[2], &cy[2]) && proj_xyz(x2, ridgeY + cw, cz+rightRise, &cx[3], &cy[3])) {
                float cu1, cv1, cu2, cv2;
                g_run_clamp = 0;
                tile_uv(e, box->tile[0], &cu1, &cv1, &cu2, &cv2);
                n += quad4(t, cx, cy, cu1+2.2f, cv1+1.2f, cu1+2.8f, cv1+1.8f, shade_color(r,g,b,a,0.70f));
                g_run_clamp = repeat;
            }
        }
        sx[0]=rx[0]; sx[1]=rx[1]; sy[0]=ry[0]; sy[1]=ry[1];
    }
    g_run_clamp = repeat;
    n += quad4(t,sx,sy,u1,v1,u1+8*g_rep_n,v1+(rise ? roofUV/2 : roofUV),shade_color(r,g,b,a,1));
    const int first = p->roof + p->eave;
    const int rows = (tower ? box->R : p->rows) - first;
    /* The eave is a single modelled course across the entire front. */
    tile_uv(e,box->tile[0],&u1,&v1,&u2,&v2);
    n += quad_xyz(t,x1,x2,roofEnd,top,roofEnd,height,u1+2.2f,v1+1.2f,u1+2.8f,v1+1.8f,shade_color(r,g,b,a,0.78f));
    for (int j = 0; j < rows; j++) {
        const float a0 = (float)j/rows, a1 = (float)(j+1)/rows;
        /* Tall facades have a repeating two-tile brick/window course and a
           unique four-row entrance. Keep each source row at its own height. */
        int art = first+j;
        if (tower) art = j < rows-4 ? first+(j%2) : 6+j-(rows-4);
        tile_uv(e,box->tile[art],&u1,&v1,&u2,&v2);

        n += quad_xyz(t,wx1,wx2,roofEnd+(ys-roofEnd)*a0,height*(1-a0),
                      roofEnd+(ys-roofEnd)*a1,height*(1-a1),u1,v1,u1+8*g_rep_n,v2,shade_color(r,g,b,a,1-0.12f*a1));
    }
    return n;
}
/* Rows ja..jb-1 of a box lying flat at height H (identical neighbouring rows are drawn as one repeated run). */
static int flat_rows(GSTEXTURE *t, const Elev *e, const Box *bx, int ja, int jb, float H, int nrun, float X1, float X2, float Yn, float scY, int r, int g, int b, int a)
{
    int nl = 0;
    for (int j = ja; j < jb; j++) {
        float lu1, lv1, lu2, lv2;
        tile_uv(e, bx->tile[j], &lu1, &lv1, &lu2, &lv2);
        int end = j+1;
        while (end < jb && bx->tile[end] == bx->tile[j]) end++;
        if (end > j+1) {
            g_rep_used = 1;
            g_run_clamp = GS_SETREG_CLAMP(GS_CMODE_REGION_REPEAT,GS_CMODE_REGION_REPEAT,7,(int)lu1,7,(int)lv1);
        }
        nl += quad_xyz(t, X1, X2, Yn+8*scY*j, H, Yn+8*scY*end, H, lu1, lv1, lu1+8*nrun, lv1+8*(end-j), shade_color(r,g,b,a,1));
        g_run_clamp = 0;
        j = end-1;
    }
    return nl;
}
/* Keep the whole source image on each fixture. Bend the art at the rear
   edge of the front panel instead of inventing a lid from one bright texel. */
static int draw_room_fixture(GSTEXTURE *t, GSTEXTURE *kt, const Img *im, const Elev *e,
                             const Box *box, float x1,float x2,float yn,float scY,
                             int r,int g,int b,int a)
{
    const int kind=box->pad>>5;
    const float depth=8.0f*box->R, ys=yn+depth*scY;
    const float heights[]={0,1.05f,0.53f,0.76f,0.48f,0.33f,1.25f};
    const float h=g_lift*heights[kind]*(kind==6 ? box->R*0.5f : 1.0f), foot=g_lift*0.13f;
    const int nextRow=box->ty0+box->R;
    const int continuous=kind>=2 && kind<=5 && nextRow<e->h &&
                         (e->d[nextRow*e->w+box->tx]>>3)==kind;
    const float fold=continuous ? depth : kind==1 ? depth*0.30f : depth*0.82f;
    const u64 ink=shade_color(r,g,b,a,1);
    int n=0;
    for(int j=0;j<box->R;j++){
        float u,v,u2,v2;
        const int tile=box->tile[j];
        if(kind==6){
            GSTEXTURE *face=prop_uv(t,kt,e,tile,1,&u,&v,&u2,&v2);
            n+=quad_xyz(face,x1,x2,ys,h*(box->R-j)/box->R,ys,h*(box->R-j-1)/box->R,u,v,u2,v2,ink);
            continue;
        }
        tile_uv(e,tile,&u,&v,&u2,&v2);
        const float start=8*j, end=start+8;
        if(start<fold){
            const float last=end<fold?end:fold;
            n+=quad_xyz(t,x1,x2,yn+start*scY,h,yn+last*scY,h,u,v,u2,v+last-start,ink);
        }
        if(end>fold){
            const float first=start>fold?start:fold;
            const float slope=(h-foot)/(depth-fold);
            n+=quad_xyz(t,x1,x2,yn+first*scY,h-(first-fold)*slope,yn+end*scY,h-(end-fold)*slope,
                        u,v+first-start,u2,v2,shade_color(r,g,b,a,0.94f));
        }
    }
    if(kind==6) return n;
    const int last=box->tile[box->R-1];
    mid_tile(im,last,e->perRow);
    const float u=m_x[last]+0.2f,v=m_y[last]+0.2f;
    if (!continuous)
        n+=quad_xyz(t,x1,x2,ys,foot,ys,0,u,v,u+0.5f,v+0.5f,shade_color(r,g,b,a,0.70f));
    const int dir=x2<gnd.wvw*0.5f?1:x1>gnd.wvw*0.5f?-1:0;
    if(dir && elev_at(e,box->tx+dir,box->ty0)!=3){
        const float x=dir>0?x2:x1;
        const float edgeY[]={yn,yn+fold*scY,ys},edgeZ[]={h,h,foot};
        for(int i=0;i<(continuous?1:2);i++){
            float xx[4],yy[4];
            if(proj_xyz(x,edgeY[i],edgeZ[i],&xx[0],&yy[0]) && proj_xyz(x,edgeY[i+1],edgeZ[i+1],&xx[1],&yy[1]) &&
               proj_xyz(x,edgeY[i],0,&xx[2],&yy[2]) && proj_xyz(x,edgeY[i+1],0,&xx[3],&yy[3]))
                n+=quad4(t,xx,yy,u,v,u+0.5f,v+0.5f,shade_color(r,g,b,a,0.72f));
        }
    }
    return n;
}

static int draw_box(GSTEXTURE *t, GSTEXTURE *kt, const Img *im, const Elev *e, const Box *bx, float offX, float offY, float scX, float scY, int r, int g, int b, int a, int nrun)
{
#define RUNU() do { if (nrun > 1) u2 = u1 + 8.0f * (float)nrun; } while (0)
    static const float hscale[3] = { 0.0f, 0.65f, 1.25f };   /* two-row props (trees) stay low enough not to hide a character standing next to them */
    const int R = bx->R, bottom = bx->ty0 + R - 1;
    const int profile = (bx->pad >> 2) & 7;
    if (profile) {
        float x = offX + ((int)bx->tx - e->ox) * 8 * scX, y = offY + ((int)bx->ty0 - e->oy) * 8 * scY;
        return draw_building(t,e,bx,&e->profiles[profile-1],x,x+8*nrun*scX,y,y+8*R*scY,r,g,b,a);
    }
    if(e->interior && (bx->pad>>5)>0 && (bx->pad>>5)<=6){
        const float x=offX+((int)bx->tx-e->ox)*8*scX, y=offY+((int)bx->ty0-e->oy)*8*scY;
        return draw_room_fixture(t,kt,im,e,bx,x,x+8*scX,y,scY,r,g,b,a);
    }
    const unsigned cls = e->shape[bx - e->bx];
    const int topcls = cls & 15, allTop = cls & 16, prop = cls & 32;
    const int cliff = cls & 64, ledge = cls & 128;
    const int gable = !prop && !(bx->pad & 1) && !cliff;
    /* roof rows: two, three for the tallest buildings (their eave band is a third art row; judging it per tile breaks a roof up column by column) */
    /* facade rows: the art of a 6-row house is 4 roof rows over 2 facade rows, but a 8+ row building (Oak's lab: 4 roof rows, 4 facade rows with its
       window band) has as many facade rows as roof rows; the old "everything but 2 rows is roof" recipe drew the lab as one huge slab */
    const int rr = gable ? (R >= 8 ? R - 4 : (R >= 6 ? R - 2 : (R - 1 < 2 ? R - 1 : 2))) : 0;
    const int Wr = gable ? R - rr : R;                                /* art rows standing on the south face */
    const float H = prop ? g_lift * (R <= 2 ? hscale[R] : 0.55f * (float)R) * (ledge ? 0.45f : 1.0f) : (gable ? g_lift * (float)Wr : (cliff ? g_lift * 1.6f : g_lift * (float)R * 0.8f)); /* wall / eave height */
    /* a 4th roof art row (the awning/eave band of Oak's lab, the Mart...) is not slope: it becomes a short vertical fascia at the top of the wall */
    const int fas = gable && rr >= 4, rs = fas ? 3 : rr;
    const float fh = fas ? g_lift * 0.7f : 0.0f, Ht = H + fh;          /* top of the wall incl. fascia */
    /* ridge above the eave (PotatoVoxel: 2 rows at most). An 8+ row civic block (Mart, Center, gym, lab) is a flat-roofed drawing seen from above: its roof
       is a nearly level slab, so the tall grey gable-end wedges the generic ridge produced beside it are gone */
    const float rise = g_lift * (R >= 8 ? 0.6f : (rs > 2 ? 3.8f : (rs == 2 ? 3.0f : (float)rs)));
    const float X1 = offX + (float)((int)bx->tx - e->ox) * 8 * scX, X2 = X1 + 8 * scX * (float)nrun;
    const float Yn = offY + (float)((int)bx->ty0 - e->oy) * 8 * scY, Ys = offY + (float)((int)bx->ty0 + R - e->oy) * 8 * scY, Ym = (Yn + Ys) * 0.5f;
    const int front = prop ? 1 : !elev_at(e, bx->tx, bottom + 1);
    /* a round prop (tree canopy, bollard) fills a 16x16 cell = two 8 px tile columns: -1 = its left column, +1 = its right column, 0 = single.
       PotatoVoxel's round models are 16 px discs, so the two columns share one outline, one lid and one light-to-dark ramp. */
    const int ppar = ((int)bx->tx - e->ox) & 1;
    const int paired = prop && R==2 ? elev_at(e,bx->tx+(ppar?-1:1),bottom) : 0;
    const int pairpos = paired==2 || paired==6 ? (ppar?1:-1) : 0;
    {   /* cheap reject before any real projection (see the scale range argument in drawbatch's notes) */
        float wN = Yn - gnd.wvh * 0.5f, wS = Ys - gnd.wvh * 0.5f;
        float kx2 = gnd.k * gnd.wvw * gnd.wvw * 0.25f;   /* curved: the largest drop (smallest scale) is at the canvas side, at either end row */
        float dN = gnd.d - wN * gnd.sa + (kx2 + gnd.k * wN * wN) * gnd.ca, dS = gnd.d - wS * gnd.sa - (Ht + rise) * gnd.ca;
        { float dN2 = gnd.d - wS * gnd.sa + (kx2 + gnd.k * wS * wS) * gnd.ca; if (dN2 > dN) dN = dN2; }
        if (dN < 4.0f || dS < 4.0f) return 0;
        float scLo = gnd.d / dN, scHi = gnd.d / dS, hx0 = gnd.wvw * 0.5f, cx0 = gnd.offx + hx0;
        float a0 = X1 - hx0, a1 = X2 - hx0;
        float lo = a0 * (a0 < 0 ? scHi : scLo), hi = a1 * (a1 < 0 ? scLo : scHi);
        if (cx0 + hi <= 0 || cx0 + lo >= LOGICAL_W) return 0;
    }
    if (!e->interior && (cliff || ledge)) {
        int n=0;
        const float low=g_lift*0.35f, high=g_lift*1.65f;
        for (int j=0; j<R;) {
            const int row=bx->ty0+j;
            const unsigned corners=(e->d[row*e->w+bx->tx]>>3)&15;
            int end=j+1;
            if (!corners || corners==15) {
                while (end<R && bx->tile[end]==bx->tile[j] &&
                       ((e->d[(bx->ty0+end)*e->w+bx->tx]>>3)&15)==corners) end++;
            }
            const float far=Yn+8*scY*j, near=Yn+8*scY*end;
            float xx[4],yy[4],u,v,u2,v2;
            int visible=1;
            for (int k=0;k<4;k++) visible &= proj_xyz((k&1)?X2:X1,(k&2)?near:far,
                (corners&(1u<<k))?high:low,&xx[k],&yy[k]);
            if (!visible) { j=end; continue; }
            tile_uv(e,bx->tile[j],&u,&v,&u2,&v2);
            if (end>j+1) {
                g_rep_used=1;
                g_run_clamp=GS_SETREG_CLAMP(GS_CMODE_REGION_REPEAT,GS_CMODE_REGION_REPEAT,7,(int)u,7,(int)v);
            } else {
                g_rep_used=1;
                g_run_clamp=GS_SETREG_CLAMP(GS_CMODE_REGION_CLAMP,GS_CMODE_REGION_CLAMP,(int)u,(int)u+7,(int)v,(int)v+7);
            }
            n+=quad4(t,xx,yy,u,v,u+8,v+8*(end-j),shade_color(r,g,b,a,(corners&3)>(corners>>2)?0.88f:1.0f));
            g_run_clamp=0;
            const int dir=X2<gnd.wvw*0.5f?1:X1>gnd.wvw*0.5f?-1:0;
            int side=0;
            if (dir) for (int k=j;k<end;k++) {
                if (elev_at(e,bx->tx+dir,bx->ty0+k)<4) { side=1; break; }
            }
            const int front=elev_at(e,bx->tx,bx->ty0+end)<4;
            if (side || front) {
                const int tile=bx->tile[j];
                mid_tile(im,tile,e->perRow);
                u=m_x[tile]+0.2f; v=m_y[tile]+0.2f;
                if (side) {
                    int k=dir>0; float x=k?X2:X1;
                    float ax[4]={xx[k],xx[k+2]},ay[4]={yy[k],yy[k+2]};
                    if (proj_xyz(x,far,0,&ax[2],&ay[2]) && proj_xyz(x,near,0,&ax[3],&ay[3]))
                        n+=quad4(t,ax,ay,u,v,u+0.6f,v+0.6f,shade_color(r,g,b,a,0.72f));
                }
                if (front) {
                    xx[0]=xx[2]; xx[1]=xx[3]; yy[0]=yy[2]; yy[1]=yy[3];
                    if (proj_xyz(X1,near,0,&xx[2],&yy[2]) && proj_xyz(X2,near,0,&xx[3],&yy[3]))
                        n+=quad4(t,xx,yy,u,v,u+0.6f,v+0.6f,shade_color(r,g,b,a,0.63f));
                }
            }
            j=end;
        }
        return n;
    }
    if (cliff || ledge || allTop || (e->interior && !prop)) {
        /* PotatoVoxel's "top art": a hop ledge's drawing depicts a surface seen from above, so the art lies on a low top face (the lip) and the front is a plain
           shaded skirt of the art's own tone -- not folded up as a wall */
        /* Interior blocks with no furniture class (back walls, shelves, cabinets) are walls: they stand tall with their art folded up on the south face
           and a darker cap, instead of lying flat. Furniture is taller than before so rooms read as volumes. */
        /* Furniture classes share tile ids (a bookcase's top rim is also a table's), so every art row is judged by its own class: unclassified rows are
           front-view art (back wall, bookcase face, monitor, TV, shelf) and stack up a south face; classed rows lie flat -- on the lid for rims above the face,
           on the floor for things in front of it (a console, a desk). Identical neighbouring rows count once, so nothing repeats. */
        int dist = 0, dtile[BOX_MAXR], firstT = -1, lastT = -1;
        for (int j = 0; j < R; j++) {
            if (TC_TOPMASK & (1u << TCL(bx->tile[j]))) continue;
            if (firstT < 0) firstT = j;
            lastT = j;
            if (j == firstT || bx->tile[j] != bx->tile[j-1]) dtile[dist++] = bx->tile[j];
        }
        const int tall = e->interior && !cliff && !ledge && firstT >= 0;
        const int allTall = tall && firstT == 0 && lastT == R - 1;
        const int deep = tall && lastT - firstT >= 3;   /* a front-view piece four rows tall is one cell deep: only its last two rows are footprint */
        const int fd = deep ? lastT - 1 : firstT;
        float Hl = g_lift * (cliff ? 0.95f : ledge ? 0.36f : topcls == TC_STOOL ? 0.34f : (topcls == TC_BED ? 0.50f : (topcls == TC_COUNTER ? 0.70f : 0.42f)));
        const float Hlow = g_lift * 0.04f;   /* what lies in front of a standing face (a console) is floor, not a raised slab */
        float Ysd = Ys;   /* south edge of the standing part */
        if (tall) {
            const float lo = allTall ? (R >= 4 || dist == 1 ? (R >= 2 ? 1.5f : 1.0f) : 0.85f) : 0.8f;   /* small standing pieces (cans, TVs) stay low enough not to hide the player behind them */
            const float want = 0.45f * (float)dist;
            Hl = g_lift * (want < lo ? lo : (want > (R >= 4 ? 1.8f : 1.0f) ? (R >= 4 ? 1.8f : 1.0f) : want));
            Ysd = Yn + 8*scY*(lastT+1);
        }
        const int surface = elev_at(e,bx->tx,bx->ty0);
        int nl = 0;
        if (tall) {
            if (!deep) nl += flat_rows(t, e, bx, 0, firstT, Hl, nrun, X1, X2, Yn, scY, r, g, b, a);
            for (int j = 0; j < dist; j++) {
                float lu1, lv1, lu2, lv2;
                tile_uv(e, dtile[j], &lu1, &lv1, &lu2, &lv2);
                nl += quad_xyz(t, X1, X2, Ysd, Hl*(dist-j)/dist, Ysd, Hl*(dist-j-1)/dist, lu1, lv1, lu1+8*nrun, lv1+8, shade_color(r,g,b,a,0.95f));
            }
            {   /* lid: one solid tone from the first standing tile (stretched art made grids and smears), slightly darker than the face */
                /* the lid's tone: the lightest texel (below the near-white floor tones) of the piece's bottom art row -- a plain wood or metal highlight that matches
                   from one column of a pair to the next, so rows of shelves get one lid colour instead of stripes */
                int bu = 0, bv = 0, found = 0;
                for (int pass = 0; pass < R + 1 && !found; pass++) {   /* the bottom row first, then the others: skip a saturated poster/glass tone for a plainer one */
                    const int lt = pass == 0 ? bx->tile[lastT] : bx->tile[pass - 1];
                    const int tx0 = (lt % e->perRow) * 8, ty0 = (lt / e->perRow) * 8;
                    int bl = -1, cu = tx0 + 3, cv = ty0 + 3, sat = 0;
                    if (tx0 + 8 > im->w || ty0 + 8 > im->h) continue;
                    for (int yy = 0; yy < 8; yy++) for (int xx = 0; xx < 8; xx++) {
                        const unsigned char *q = (const unsigned char *)(im->px + (size_t)(ty0 + yy) * im->pw + tx0 + xx);
                        if (q[3] < 64) continue;
                        const int l = px_lum(q);
                        if (l <= 2000 && l > bl) {
                            bl = l; cu = tx0 + xx; cv = ty0 + yy;
                            const int mx = q[0] > q[1] ? (q[0] > q[2] ? q[0] : q[2]) : (q[1] > q[2] ? q[1] : q[2]);
                            const int mn = q[0] < q[1] ? (q[0] < q[2] ? q[0] : q[2]) : (q[1] < q[2] ? q[1] : q[2]);
                            sat = mx - mn;
                        }
                    }
                    if (pass == 0 || sat < 70) { if (pass == 0 || !found) { bu = cu; bv = cv; } }
                    if (sat < 70 && bl >= 0) found = 1;
                    if (pass == 0 && sat >= 70) { /* keep looking */ }
                }
                nl += quad_xyz(t, X1, X2, Yn+8*scY*fd, Hl, Ysd, Hl, bu+0.4f, bv+0.4f, bu+0.6f, bv+0.6f, shade_color(r,g,b,a,0.9f));
            }
            nl += flat_rows(t, e, bx, lastT+1, R, Hlow, nrun, X1, X2, Yn, scY, r, g, b, a);
        } else {
            nl += flat_rows(t, e, bx, 0, R, Hl, nrun, X1, X2, Yn, scY, r, g, b, a);
        }
        {
            const int lt = bx->tile[R - 1];
            mid_tile(im, lt, e->perRow);
            const float mu1 = m_x[lt] + 0.1f, mv1 = m_y[lt] + 0.1f, mu2 = m_x[lt] + 0.9f, mv2 = m_y[lt] + 0.9f;
            if (!tall && elev_at(e,bx->tx,bottom+1) != surface)
                nl += quad_xyz(t, X1, X2, Ys, Hl, Ys, 0.0f, mu1, mv1, mu2, mv2, shade_color(r, g, b, a, 0.60f));
            const int dir = X2 < gnd.wvw*0.5f ? 1 : X1 > gnd.wvw*0.5f ? -1 : 0;
            if (dir) {
                const int adj = bx->tx + (dir > 0 ? nrun : -1);
                int j = 0;
                while (j < R && elev_at(e,adj,bx->ty0+j) == surface) j++;
                if (j < R) {
                    float xx[4], yy[4], x = dir > 0 ? X2 : X1;
                    if (proj_xyz(x,Yn+(tall ? 8*scY*fd : 0.0f),Hl,&xx[0],&yy[0]) && proj_xyz(x,Ysd,Hl,&xx[1],&yy[1]) &&
                        proj_xyz(x,Yn+(tall ? 8*scY*fd : 0.0f),0,&xx[2],&yy[2]) && proj_xyz(x,Ysd,0,&xx[3],&yy[3]))
                        nl += quad4(t,xx,yy,mu1,mv1,mu2,mv2,shade_color(r,g,b,a,0.70f));
                }
            }
        }
        return nl;
    }
    /* class-driven models: a tree, a stone bollard and a post are built from what the tile IS (its class in the 3D World mod's per-tileset data), not from its colours */
    if (e->interior && prop && TCL(bx->tile[0]) == TC_PROP) {
        /* Potted plants and narrow appliances stand up along their footprint.
           The keyed silhouette supplies the edge of the leaves/appliance. */
        int n = 0;
        for (int j=0; j<R; j++) {
            float u,v,u2,v2;
            GSTEXTURE *tex=prop_uv(t,kt,e,bx->tile[j],1,&u,&v,&u2,&v2);
            n+=quad_xyz(tex,X1,X2,Ys,H*(R-j)/R,Ys,H*(R-j-1)/R,u,v,u2,v2,shade_color(r,g,b,a,1));
        }
        return n;
    }
    if (prop && !ledge && R == 2) {   /* every detail tier keeps the models (the bare tier uses a single drum for a tree) so props do not flicker between solid and flat */
        const int tl = bx->tile[0], c0 = TCL(tl);
        const int keyed0 = kt && tl >= 0 && tl < TILE_MAX && k_done[tl] == 1;
        if (c0 == TC_BOLLARD && pairpos) {
            if (pairpos > 0) return 0;
            const float u = (tl % e->perRow) * 8, v = (tl / e->perRow) * 8;
            return draw_drum(t, X1 + 8*scX, Ys - 8*scY, 7*scX, 7*scY, g_lift*((bx->pad&32)?0.65f:1.5f),
                             u+3, v+6, u+8, v+8, u+6.1f, v+3.1f, u+6.9f, v+3.9f,
                             r, g, b, a, ts_cur->drum_lid);
        }
        if (c0 == TC_TREE && pairpos && keyed0 && g_tree_dome) {   /* reference look (refs/ref2.jpg): stacked dark-green dome tiers, one model per 16x16 cell drawn by its left column */
            if (pairpos > 0) return 0;
            return draw_tree(kt, X1 + 8.0f * scX, Ys - 8.0f * scY, 7.0f * scX, 7.0f * scY, g_lift * 1.8f,
                             (tl % e->perRow)*8 + 3, (tl / e->perRow)*8 + 4, (tl % e->perRow)*8 + 8, (tl / e->perRow)*8 + 8,
                             (tl % e->perRow)*8 + 4, (tl / e->perRow)*8 + 3, (tl % e->perRow)*8 + 8, (tl / e->perRow)*8 + 7,
                             (tl % e->perRow)*8 + 3, (tl / e->perRow)*8 + 4, (tl % e->perRow)*8 + 8, (tl / e->perRow)*8 + 8, r, g, b, a);
        }
        if (c0 == TC_TREE && pairpos && keyed0)   /* a tree: the sprite as a crossed billboard (PotatoVoxel's low-end tree); each column draws its own half */
            return draw_tree_cards(t, kt, e, pairpos, X1 + (pairpos < 0 ? 8.0f * scX : 0.0f), Ys - 8.0f * scY, scX, scY, g_lift * 1.8f, tl, bx->tile[1], g_lite, r, g, b, a);
        if (c0 == TC_POST && keyed0) {
            const float u = (tl % e->perRow)*8, v = (tl / e->perRow)*8;
            return draw_drum(kt, X1 + 4*scX, Ys - 4*scY, 3.4f*scX, 3.4f*scY, g_lift*1.3f,
                             u+2, v+2, u+6, v+8, ts_cur->dxk[tl]+0.1f, ts_cur->dyk[tl]+0.1f,
                             ts_cur->dxk[tl]+0.9f, ts_cur->dyk[tl]+0.9f, r, g, b, a, 0);
        }
    }
    float fx1[BOX_MAXR + 1], fy[BOX_MAXR + 1], fx2[BOX_MAXR + 1]; /* south face levels j = 0..Wr (z = H - j*H/Wr) */
    float px, py;
    int n = 0;
    for (int j = 0; j <= Wr; j++) {
        float z = H - H * (float)j / (float)Wr;
        if (!proj_xyz(X1, Ys, z, &px, &py)) return 0;
        fx1[j] = px; fy[j] = py;
        if (!proj_xyz(X2, Ys, z, &px, &py)) return 0;
        fx2[j] = px;
    }
    if (bx->pad & 2) {
        /* a tree of the border ring: the border fill draws it flat; stand it up only when its art can be keyed, over a patch of its background colour */
        const int bt = bx->tile[R - 1];
        if (!(kt && bt >= 0 && bt < TILE_MAX && k_done[bt] == 1)) return 0;
        n += quad_xyz(t, X1, X2, Yn, 0.0f, Ys, 0.0f, k_bx[bt] + 0.1f, k_by[bt] + 0.1f, k_bx[bt] + 0.9f, k_by[bt] + 0.9f, shade_color(r, g, b, a, 1.0f));
    }
    {   /* quick reject on the whole silhouette: the far top edge (and the ridge for a gable) bound it from above */
        float nx1, nx2, ny, gx1 = 0, gx2 = 0, gy = 1e9f;
        if (!proj_xyz(X1, Yn, Ht, &nx1, &ny) || !proj_xyz(X2, Yn, Ht, &nx2, &py)) return 0;
        if (gable) { if (!proj_xyz(X1, Ym, Ht + rise, &gx1, &gy) || !proj_xyz(X2, Ym, Ht + rise, &gx2, &py)) return 0; }
        float minx = fx1[0] < fx1[Wr] ? fx1[0] : fx1[Wr], maxx = fx2[0] > fx2[Wr] ? fx2[0] : fx2[Wr], topy = ny < fy[0] ? ny : fy[0];
        if (nx1 < minx) minx = nx1;
        if (nx2 > maxx) maxx = nx2;
        if (gable) { if (gx1 < minx) minx = gx1; if (gx2 > maxx) maxx = gx2; if (gy < topy) topy = gy; }
        if (maxx <= 0 || fy[Wr] <= 0 || minx >= LOGICAL_W || topy >= LOGICAL_H) return 0;
    }
    const float hx = gnd.wvw * 0.5f, cxm = (X1 + X2) * 0.5f;
    int side = 0, sideShed = 0; /* -1 west face, +1 east face; sideShed: the same face when side walls are shed, drawn as one flat quad so no hole shows */
    if (R >= 3 && !prop) {
        /* a side wall is only exposed where the neighbouring column has no solid cell at ANY row of this box: beside a taller neighbour (the uneven top of a cliff
           or a hedge row) the face is hidden, and drawing it made tall thin slivers */
        int openE = cxm < hx - 4.0f, openW = cxm > hx + 4.0f;
        for (int ry = (int)bx->ty0; ry <= bottom && (openE || openW); ry++) {
            if (openE && elev_at(e, bx->tx + nrun, ry) == 1) openE = 0;
            if (openW && elev_at(e, bx->tx - 1, ry) == 1) openW = 0;
        }
        if (cxm < hx - 4.0f && openE) side = 1; else if (cxm > hx + 4.0f && openW) side = -1;
    }
    if (side && !g_sides) { sideShed = side; side = 0; }   /* a prop (sign, fence) next to the wall does not hide its side */
    float u1, v1, u2, v2;
    /* cast shadow: the footprint pushed down-right along the ground (light from the upper left), translucent black */
    if (g_shadow && R >= 2 && front && !elev_at(e, bx->tx + nrun, bottom) && cxm < hx + 40.0f) {
        float hs = Ht + rise * 0.5f, sdx = hs * 0.40f, sdy = hs * 0.16f, qx[4], qy[4];
        const float yb0 = prop ? Ys - 6.0f * scY : Yn;   /* a prop is a thin slab: its shadow starts at its back face, not the whole 2-row footprint */
        if (prop) { sdx = hs * 0.55f; sdy = hs * 0.20f; }
        float gx[4] = { X2, X2 + sdx, X2, X2 + sdx }, gy[4] = { yb0, yb0 + sdy, Ys, Ys + sdy };
        int ok = 1;
        for (int k = 0; k < 4 && ok; k++) ok = proj_xyz(gx[k], gy[k], 0.0f, &qx[k], &qy[k]);
        if (ok) {
            float sc = (float)vp_scale;
            gsKit_prim_quad(gs, vp_ox + qx[0] * sc, vp_oy + qy[0] * sc, vp_ox + qx[1] * sc, vp_oy + qy[1] * sc,
                            vp_ox + qx[2] * sc, vp_oy + qy[2] * sc, vp_ox + qx[3] * sc, vp_oy + qy[3] * sc, 1, GS_SETREG_RGBAQ(0, 0, 0, prop ? 34 : 38, 0x00));
            n++;
        }
    }
    if (sideShed) {
        const float wx = sideShed > 0 ? X2 : X1;
        float sx[4], sy[4];
        if (proj_xyz(wx, Yn, Ht, &sx[0], &sy[0]) && proj_xyz(wx, Ys, Ht, &sx[1], &sy[1]) && proj_xyz(wx, Yn, 0.0f, &sx[2], &sy[2]) && proj_xyz(wx, Ys, 0.0f, &sx[3], &sy[3])) {
            n += flat_quad(sx, sy, sideShed > 0 ? 112 : 136, sideShed > 0 ? 122 : 146, sideShed > 0 ? 112 : 136);
            if (gable) n += gable_steps(t, wx, Yn, Ys, Ht, rise, 1, sideShed > 0 ? 112 : 136, sideShed > 0 ? 122 : 146, sideShed > 0 ? 112 : 136, 0, 0, 0, 0, 0);
        }
    }
    if (side) {   /* the wall on the side facing the screen centre: a flat tone, closed by the gable end */
        float wx = side > 0 ? X2 : X1, sx[4], sy[4];
        int ok = proj_xyz(wx, Yn, Ht, &sx[0], &sy[0]) && proj_xyz(wx, Ys, Ht, &sx[1], &sy[1]) && proj_xyz(wx, Yn, 0.0f, &sx[2], &sy[2]) && proj_xyz(wx, Ys, 0.0f, &sx[3], &sy[3]);
        if (ok) {
            int wt = bx->tile[R - 1], bl = -1;   /* wall tone: the brightest mid tone among the base, first wall and roof tiles (a door tile alone is nearly black) */
            const int cand[3] = { bx->tile[R - 1], bx->tile[R - Wr], bx->tile[0] };
            for (int ci = 0; ci < 3; ci++) {
                int ct = cand[ci];
                if (ct < 0 || ct >= TILE_MAX) continue;
                mid_tile(im, ct, e->perRow);
                int lum = px_lum((const unsigned char *)(im->px + (size_t)m_y[ct] * im->pw + m_x[ct]));
                if (lum > bl) { bl = lum; wt = ct; }
            }
            mid_tile(im, wt, e->perRow);
            const float mu1 = m_x[wt] + 0.1f, mv1 = m_y[wt] + 0.1f, mu2 = m_x[wt] + 0.9f, mv2 = m_y[wt] + 0.9f;
            const u64 tone = shade_color(r, g, b, a, side > 0 ? 0.50f : 0.62f);
            const int flatw = bl < 250, fr = side > 0 ? 112 : 136, fg = side > 0 ? 122 : 146, fb = side > 0 ? 112 : 136;   /* every candidate tile near black: a plain grey wall */
            if (flatw) n += flat_quad(sx, sy, fr, fg, fb);
            else n += quad4(t, sx, sy, mu1, mv1, mu2, mv2, tone);
            if (gable) {
                n += gable_steps(t, wx, Yn, Ys, Ht, rise, flatw, fr, fg, fb, mu1, mv1, mu2, mv2, tone);
            }
        }
    }
    if (gable) {   /* back slope first (further away), then the front slope in bands, the eave row nearest the front */
        {   /* the back slope covers the far half of the footprint (the ground under it is not drawn): always, or a hole shows behind the ridge */
            GSTEXTURE *bst = prop_uv(t, kt, e, bx->tile[0], 1, &u1, &v1, &u2, &v2); RUNU();
            float bf = 0.0f;   /* the roof's silhouette taper (PotatoVoxel: the topmost drawn row of each column is the roof profile): a corner tile starts further in */
            if (bst == kt && kt && ts_cur->tpm[bx->tile[0]] > 0) { const int tm = ts_cur->tpm[bx->tile[0]]; bf = (float)tm / 8.0f; v1 += (float)tm; }
            n += quad_xyz(bst, X1, X2, Yn + (Ym - Yn) * bf, Ht + rise * bf, Ym, Ht + rise, u1, v1, u2, v2, shade_color(r, g, b, a, 0.92f));
        }
        const float dh = Ys - Ym;
        for (int i = 0; i < rs; i++) {
            float ya = Ys - dh * (float)i / (float)rs, za = Ht + rise * (float)i / (float)rs;
            float yb = Ys - dh * (float)(i + 1) / (float)rs, zb = Ht + rise * (float)(i + 1) / (float)rs;
            GSTEXTURE *bnd = prop_uv(t, kt, e, bx->tile[rs - 1 - i], 1, &u1, &v1, &u2, &v2); RUNU();
            {   /* shingle ridges: the band's art in two halves, the upper one a little darker, like the ribbed roofs of the reference */
                const float ym = (ya + yb) * 0.5f, zm = (za + zb) * 0.5f, vm = (v1 + v2) * 0.5f;
                n += quad_xyz(bnd, X1, X2, ym, zm, ya, za, u1, vm, u2, v2, shade_color(r, g, b, a, 1.0f));
                n += quad_xyz(bnd, X1, X2, yb, zb, ym, zm, u1, v1, u2, vm, shade_color(r, g, b, a, 0.88f));
            }
        }
        if (fas && front) {
            tile_uv(e, bx->tile[rr - 1], &u1, &v1, &u2, &v2); RUNU();
            n += quad_xyz(t, X1, X2, Ys, Ht, Ys, H, u1, v1, u2, v2, shade_color(r, g, b, a, 0.92f));
        }
    } else {
        const int tl0 = bx->tile[0];
        const int keyed = prop && kt && tl0 >= 0 && tl0 < TILE_MAX && k_done[tl0] == 1;
        if (keyed) {   /* a prop is a slab 6 px deep: a lid in the brightest colour of its art, and a dark side face at an exposed end */
            const float ztop = H * (1.0f - (float)ts_cur->tp[tl0] / (8.0f * (float)R)), dep = (TCL(tl0) == TC_SIGN ? 1.0f : R == 1 ? 5.0f : 9.0f) * scY;
            const float xa = X1 + (float)ts_cur->tx0[tl0] * scX, xb = X1 + (float)(ts_cur->tx1[tl0] + 1) * scX;
            const int sd = (cxm < hx - 2.0f) ? 1 : ((cxm > hx + 2.0f) ? -1 : 0);   /* the side facing the screen centre */
            if (sd && !g_lite && !elev_at(e, bx->tx + sd, bottom)) {
                /* the side face takes the lid's bright texel, darkened (the median tone of a mostly dark tile is black) */
                const float sxw = sd > 0 ? xb : xa;
                float sx[4], sy[4];
                if (proj_xyz(sxw, Ys - dep, ztop, &sx[0], &sy[0]) && proj_xyz(sxw, Ys, ztop, &sx[1], &sy[1]) &&
                    proj_xyz(sxw, Ys - dep, 0.0f, &sx[2], &sy[2]) && proj_xyz(sxw, Ys, 0.0f, &sx[3], &sy[3]))
                    n += quad4(kt, sx, sy, ts_cur->cx[tl0] + 0.1f, ts_cur->cy[tl0] + 0.1f, ts_cur->cx[tl0] + 0.9f, ts_cur->cy[tl0] + 0.9f, shade_color(r, g, b, a, sd > 0 ? 0.60f : 0.78f));
            }
            if (R == 2 && !ledge && TCL(bx->tile[0]) != 0 && TCL(bx->tile[0]) != TC_SIGN && g_lite < 2 && xb - xa >= 5.0f * scX) {
                /* a round prop (tree, bollard) is round in plan: the lid is an octagon. Only the ends of a run of prop columns are chamfered, so
                   the two columns of a tree make one disc */
                const float w = xb - xa, cp = pairpos ? 0.5f * w : 0.25f * w, cl = pairpos ? (pairpos < 0 ? cp : 0.0f) : (elev_at(e, bx->tx - 1, bottom) == 2 ? 0.0f : cp), cr = pairpos ? (pairpos > 0 ? cp : 0.0f) : (elev_at(e, bx->tx + nrun, bottom) == 2 ? 0.0f : cp);
                const float cd0 = (cl > 0.0f || cr > 0.0f) ? 0.28f * dep : 0.0f;
                const float lu1 = ts_cur->cx[tl0] + 0.1f, lv1 = ts_cur->cy[tl0] + 0.1f, lu2 = ts_cur->cx[tl0] + 0.9f, lv2 = ts_cur->cy[tl0] + 0.9f;
                float px_[4], py_[4]; int ok = 1;
                for (int pass = 0; pass < (g_lite ? 1 : (pairpos ? 3 : 2)); pass++) {   /* pass 0: the lid's darker rim, pass 1: its lit face, inset */
                const float ia = pass == 2 ? 0.30f * w : (pass ? 0.14f * w : 0.0f), iy = pass == 2 ? 0.34f * dep : (pass ? 0.16f * dep : 0.0f), cd = cd0 > 0.0f ? cd0 * (pass ? 0.7f : 1.0f) : 0.0f;
                const float xa2 = xa + (pairpos <= 0 ? ia : 0.0f), xb2 = xb - (pairpos >= 0 ? ia : 0.0f), y0 = Ys - dep + iy, y1 = Ys - iy;
                const u64 lc = shade_color(r, g, b, a, pass ? 1.0f : (g_lite ? 0.9f : 0.62f));
                const float hu1 = pass == 2 ? ts_cur->hx[tl0] + 0.1f : lu1, hv1 = pass == 2 ? ts_cur->hy[tl0] + 0.1f : lv1, hu2 = pass == 2 ? ts_cur->hx[tl0] + 0.9f : lu2, hv2 = pass == 2 ? ts_cur->hy[tl0] + 0.9f : lv2;
                #define LP(i, X, Y) ok = ok && proj_xyz((X), (Y), ztop, &px_[i], &py_[i])
                if (cd > 0.0f) {
                    LP(0, xa2 + cl, y0); LP(1, xb2 - cr, y0); LP(2, xa2, y0 + cd); LP(3, xb2, y0 + cd);
                    if (ok) n += quad4(kt, px_, py_, hu1, hv1, hu2, hv2, lc);
                    ok = 1; LP(0, xa2, y1 - cd); LP(1, xb2, y1 - cd); LP(2, xa2 + cl, y1); LP(3, xb2 - cr, y1);
                    if (ok) n += quad4(kt, px_, py_, hu1, hv1, hu2, hv2, lc);
                }
                ok = 1; LP(0, xa2, y0 + cd); LP(1, xb2, y0 + cd); LP(2, xa2, y1 - cd); LP(3, xb2, y1 - cd);
                if (ok) n += quad4(kt, px_, py_, hu1, hv1, hu2, hv2, lc);
                ok = 1;
                }
                #undef LP
            } else
            /* a sign's top is the dark frame edge of the board (refs/ref2.jpg), not a light slab */
            n += quad_xyz(kt, xa, xb, Ys - dep, ztop, Ys, ztop, ts_cur->cx[tl0] + 0.1f, ts_cur->cy[tl0] + 0.1f, ts_cur->cx[tl0] + 0.9f, ts_cur->cy[tl0] + 0.9f, shade_color(r, g, b, a, TCL(bx->tile[0]) == TC_SIGN ? 0.45f : 1.0f));
        } else {
            GSTEXTURE *tt = prop_uv(t, kt, e, tl0, prop, &u1, &v1, &u2, &v2); RUNU();
            if (prop) {   /* a prop is a thin slab: only a 6 px strip of its top (the whole 2-row footprint would cover a character standing beside it) */
                const float dp = (TCL(tl0) == TC_SIGN ? 1.0f : 6.0f) * scY;
                n += quad_xyz(tt, X1, X2, Ys - dp, H, Ys, H, u1, v1, u2, v1 + 3.0f, shade_color(r, g, b, a, TCL(bx->tile[0]) == TC_SIGN ? 0.45f : 0.92f));
            } else
            n += quad_xyz(tt, X1, X2, Yn, H, Ys, H, u1, v1, u2, v2, shade_color(r, g, b, a, 0.92f));
        }
    }
    if (front) {  /* south face: the real art, one quad per row, a little darker towards the ground */
        for (int j = 0; j < Wr; j++) {
            float sx[4] = { fx1[j], fx2[j], fx1[j + 1], fx2[j + 1] }, sy[4] = { fy[j], fy[j], fy[j + 1], fy[j + 1] };
            const int ftile = bx->tile[R - Wr + j];
            GSTEXTURE *tt = prop_uv(t, kt, e, ftile, prop, &u1, &v1, &u2, &v2); RUNU();
            const float fsh = 1.0f - 0.14f * (float)(j + 1) / (float)Wr;
            if (prop && TCL(bx->tile[0]) != TC_SIGN && g_sides && !g_lite && kt && ftile >= 0 && ftile < TILE_MAX && k_done[ftile] == 1) {
                /* a rounded prop (post, trunk): bright left half, darker right half, like the lit cylinders of the reference */
                /* three bands across the width: lit left, a bright core, a shaded right edge (a cylinder lit from the upper left) */
                const float du = (u2 - u1) * (1.0f / 3.0f), ua = u1 + du, ub = u1 + 2.0f * du;
                const float w0 = fx2[j] - fx1[j], w1 = fx2[j + 1] - fx1[j + 1];
                const float ax0 = fx1[j] + w0 * 0.30f, ax1 = fx1[j + 1] + w1 * 0.30f, bx0 = fx1[j] + w0 * 0.66f, bx1 = fx1[j + 1] + w1 * 0.66f;
                const float lx[4] = { fx1[j], ax0, fx1[j + 1], ax1 }, mx[4] = { ax0, bx0, ax1, bx1 }, rx[4] = { bx0, fx2[j], bx1, fx2[j + 1] };
                n += quad4(tt, lx, sy, u1, v1, ua, v2, shade_color(r, g, b, a, fsh * (pairpos < 0 ? 0.55f : (pairpos > 0 ? 1.0f : 0.88f))));
                n += quad4(tt, mx, sy, ua, v1, ub, v2, shade_color(r, g, b, a, fsh * (pairpos < 0 ? 0.85f : (pairpos > 0 ? 0.74f : 1.0f))));
                n += quad4(tt, rx, sy, ub, v1, u2, v2, shade_color(r, g, b, a, fsh * (pairpos < 0 ? 1.0f : (pairpos > 0 ? 0.48f : 0.66f))));
            } else
            n += quad4(tt, sx, sy, u1, v1, u2, v2, shade_color(r, g, b, a, fsh));
        }
        if (g_shadow && R >= 3 && !elev_at(e, bx->tx - 1, bottom)) { /* contact shadow in front of the base, one strip across the run */
            int run = 1;
            while (run < 16 && elev_at(e, bx->tx + run, bottom)) run++;
            float XE = X1 + 8.0f * scX * (float)run;
            float qx[4], qy[4], gx[4] = { X1, XE, X1, XE }, gy[4] = { Ys, Ys, Ys + 5.0f * scY, Ys + 5.0f * scY };
            int ok = 1;
            for (int k = 0; k < 4 && ok; k++) ok = proj_xyz(gx[k], gy[k], 0.0f, &qx[k], &qy[k]);
            if (ok) {
                float sc = (float)vp_scale;
                gsKit_prim_quad(gs, vp_ox + qx[0] * sc, vp_oy + qy[0] * sc, vp_ox + qx[1] * sc, vp_oy + qy[1] * sc,
                                vp_ox + qx[2] * sc, vp_oy + qy[2] * sc, vp_ox + qx[3] * sc, vp_oy + qy[3] * sc, 1, GS_SETREG_RGBAQ(0, 0, 0, 30, 0x00));
                n++;
            }
        }
    }
    return n;
#undef RUNU
}

/* Volumes are not drawn by drawbatch itself: the world pass only queues them (one entry per call: the engine draws the tile window once per
   palette zone, each with its own tileset image and scissor), and they are drawn far to near AROUND the characters. The engine draws characters
   in a later pass, upright, in order of their feet; boxes_upto(y) is called before each one and draws every queued volume whose bottom edge is
   at or above y, so a building in front of a character covers it and one behind it does not (there is no Z-buffer). endUprightPass (and the end
   of the frame) draw whatever is left. */
static u64 last_sc = GS_SCISSOR_RESET;
static void set_sc(u64 v) { last_sc = v; gsKit_set_scissor(gs, v); }
#define PEND_MAX 24
typedef struct { Elev *el; Img *im; float offX, offY, scX, scY, yhi_row, lift; int r, g, b, a, sides, shadow, cur; u64 sc; } Pend;
static Pend pend[PEND_MAX];
static int npend;
static int elev_queued(const Elev *el)
{
    for (int j = 0; j < npend; j++)
        if (pend[j].cur >= 0 && pend[j].el == el) return 1;
    return 0;
}
static double db_time; static unsigned db_emit, db_cull, db_calls;
static double bx_ms; static unsigned bx_quads, bx_boxes;
static unsigned bx_packet_bytes, bx_queue_flushes;
static void boxes_flush(float upto)
{
    if (!npend) return;
    clock_t bx_t0 = g_prof ? clock() : 0;
    const u64 saved_sc = last_sc; const float sl = g_lift; const int ss = g_sides, sh = g_shadow;
    int alive = 0;
    gs->PrimAlphaEnable = GS_SETTING_ON;
    for (int i = 0; i < npend; i++) {
        Pend *p = &pend[i];
        if (p->cur < 0) continue;
        Elev *el = p->el;
        if (!el->d) { p->cur = -1; continue; }
        GSTEXTURE t;
        tileset_bind(p->im);
        if (!ensure_resident(p->im, &t)) { p->cur = -1; continue; }
        gsKit_set_scissor(gs, p->sc);
        g_lift = p->lift; g_sides = p->sides; g_shadow = p->shadow;
        const int hk = ts_cur->nslot > 0;
        g_lite = p->sides == 2 ? 2 : (p->sides == 3 || !p->sides ? 1 : 0);
        while (p->cur < el->nbx) {
            const Box *m = &el->bx[p->cur];
            if ((float)((int)m->ty0 + m->R - el->max_depth - el->oy) > p->yhi_row) { p->cur = el->nbx; break; }
            if (p->offY + (float)((int)m->ty0 + m->R - el->oy) * 8.0f * p->scY > upto) break;
            p->cur++;
            if ((float)((int)m->ty0 - el->oy) > p->yhi_row) continue;
            if (g_noprops && m->R <= 2) continue;
            int nrun = 1;   /* identical columns side by side (plain wall, window rows) are drawn as one wide volume with repeated tiles */
            if ((g_box_merge || m->R > BOX_MAXR) && m->R >= 3) {
                while (nrun < 12 && p->cur < el->nbx) {
                    const Box *q2 = &el->bx[p->cur];
                    if (q2->ty0 != m->ty0 || q2->R != m->R || q2->pad != m->pad || q2->tx != m->tx + nrun) break;
                    int same = 1;
                    for (int ti = 0; ti < m->R && ti < BOX_MAXR; ti++) if (q2->tile[ti] != m->tile[ti]) { same = 0; break; }
                    if (!same) break;
                    nrun++; p->cur++;
                }
            }
            {   /* columns outside the world canvas can never land on the screen (the canvas is wider than the screen by design) */
                const float bx1 = p->offX + (float)((int)m->tx - el->ox) * 8.0f * p->scX;
                if (bx1 > gnd.wvw + 8.0f || bx1 + 8.0f * p->scX * (float)nrun < -8.0f) continue;
            }
            /* Even a ten-row column with split faces fits in 8 KiB. Submit the
               existing queue in order before it fills, then continue the scene. */
            GSQUEUE *queue = gs->CurQueue;
            if ((u32)queue->pool_max[queue->dbuf] - (u32)queue->pool_cur < 8192u + (m->R > BOX_MAXR ? 256u*m->R : 0)) {
                gsKit_queue_exec(gs);
                gsKit_finish();
                bx_queue_flushes++;
            }
            const u32 before = g_prof ? (u32)queue->pool_cur : 0;
            g_rep_n = nrun;
            int q = draw_box(&t, hk ? &t : NULL, p->im, el, m, p->offX, p->offY, p->scX, p->scY, p->r, p->g, p->b, p->a, nrun);
            if (g_prof) bx_packet_bytes += (u32)queue->pool_cur - before;
            g_rep_n = 1;
            db_emit += (unsigned)q; db_raised++; bx_quads += (unsigned)q; bx_boxes++;
        }
        if (p->cur >= el->nbx) p->cur = -1; else alive++;
    }
    g_lift = sl; g_sides = ss; g_shadow = sh;
    if (g_rep_used) { gsKit_set_clamp(gs, GS_CMODE_RESET); g_rep_used = 0; }   /* a repeat clamp may be the last state written: back to gsKit's own */
    gsKit_set_scissor(gs, saved_sc);
    gs->PrimAlphaEnable = GS_SETTING_OFF;
    if (!alive) npend = 0;
    if (g_prof) bx_ms += (double)(clock() - bx_t0) * 1000.0 / CLOCKS_PER_SEC;
}
/* bake_block(srcImage, tilesPerRow, t1..t16) -> new 32x32 image made of 16 tiles of the source (the border fill: there are no canvases to bake it on) */
static int g_bake_block(lua_State *L)
{
    int sid = (int)luaL_checkinteger(L, 1), perRow = (int)luaL_checkinteger(L, 2);
    if (sid < 1 || sid > n_imgs || perRow <= 0 || n_imgs >= MAX_IMAGES) { lua_pushnil(L); return 1; }
    const Img *src = &imgs[sid - 1];
    u32 *buf = memalign(64, 32 * 32 * 4);
    if (!buf) { lua_pushnil(L); return 1; }
    memset(buf, 0, 32 * 32 * 4);
    for (int k = 0; k < 16; k++) {
        int tile = (int)luaL_checkinteger(L, 3 + k), sx0 = (tile % perRow) * 8, sy0 = (tile / perRow) * 8, dx0 = (k & 3) * 8, dy0 = (k >> 2) * 8;
        if (sx0 + 8 > src->pw || sy0 + 8 > src->ph) continue;
        for (int y = 0; y < 8; y++) memcpy(buf + (size_t)(dy0 + y) * 32 + dx0, src->px + (size_t)(sy0 + y) * src->pw + sx0, 8 * 4);
    }
    Img *im = &imgs[n_imgs];
    im->w = 32; im->h = 32; im->pw = 32; im->ph = 32; im->px = buf; im->gen = 0;
    im->size = gsKit_texture_size(32, 32, GS_PSM_CT32);
    img_bytes += 32 * 32 * 4;
    lua_pushinteger(L, ++n_imgs);
    return 1;
}
static int g_boxes_upto(lua_State *L) { boxes_flush((float)luaL_optnumber(L, 1, 1e30)); return 0; }

/* drawbatch(imgid, batch, offX, offY, scaleX, scaleY, r,g,b,a)
 * Destination (logical units): X = offX + x*scaleX, W = qw*ssx*scaleX (same for Y). Off-screen sprites are culled. */
static int g_drawbatch(lua_State *L)
{
    clock_t db_t0 = g_prof ? clock() : 0;
    int id = (int)luaL_checkinteger(L, 1);
    if (id < 1 || id > n_imgs) return luaL_error(L, "bad image id %d", id);
    Batch *bt = batch_get(L, 2);
    float offX = (float)luaL_checknumber(L, 3), offY = (float)luaL_checknumber(L, 4);
    float scX = (float)luaL_checknumber(L, 5), scY = (float)luaL_checknumber(L, 6);
    int r = (int)luaL_optinteger(L, 7, 255) * 128 / 255, g = (int)luaL_optinteger(L, 8, 255) * 128 / 255;
    int b = (int)luaL_optinteger(L, 9, 255) * 128 / 255, a = (int)luaL_optinteger(L, 10, 255) * 128 / 255;
    if (bt->n <= 0 || a <= 0) return 0;
    int eh = (int)luaL_optinteger(L, 11, 0) - 1; /* optional elevation grid (see draw_raised) */
    Elev *el = (g_lift > 0 && gnd.on && eh >= 0 && eh < ELEV_MAX && elev[eh].d) ? &elev[eh] : NULL;
    Img *im = &imgs[id - 1];
    GSTEXTURE t;
    if (el) { tileset_bind(im); key_elev(im, el); }
    if (!ensure_resident(im, &t)) return 0;
    const int hk = el && k_nslot > 0;
    u64 color = GS_SETREG_RGBAQ(r, g, b, a, 0x00);
    const u64 color_mown = GS_SETREG_RGBAQ(r * 84 / 100, g * 84 / 100, b * 84 / 100, a, 0x00); /* every other row of grass: the mown-lawn stripes */
    const u64 color_grass = GS_SETREG_RGBAQ(r * 88 / 100, g * 88 / 100, b * 88 / 100, a, 0x00);   /* all grass in the 3D world: a little darker, closer to the reference's greens */
    const int stripes = el != NULL;   /* part of the shadows detail level (cheap, but only worth it with the 3D world's lighting) */
    const int prow = im->w / 8;
    float s = (float)vp_scale;
    gs->PrimAlphaEnable = GS_SETTING_ON;
    const float *v = bt->d;
    const float row_hi = gnd.ymax + (el ? 3.0f * g_lift : 0.0f);
    int k0 = 0, kend = bt->n;
    if (gnd.on && !bt->unsorted && scY > 0.0f) {
        /* tilt, batch filled in ascending-y order (tile windows are): the rows the projection can show are one contiguous run, so find
           it by bisection instead of testing every tile (a window holds about 3,000 tiles, most of them hidden) */
        float y_lo = (gnd.ymin - offY) / scY - 16.0f, y_hi = (row_hi - offY) / scY;
        int lo = 0, hi = bt->n;
        while (lo < hi) { int mid = (lo + hi) >> 1; if (bt->d[(size_t)mid * 8 + 5] < y_lo) lo = mid + 1; else hi = mid; }
        k0 = lo;
        lo = k0; hi = bt->n;
        while (lo < hi) { int mid = (lo + hi) >> 1; if (bt->d[(size_t)mid * 8 + 5] <= y_hi) lo = mid + 1; else hi = mid; }
        kend = lo;
        db_cull += (unsigned)(bt->n - (kend - k0));
        v = bt->d + (size_t)k0 * 8;
    }
    float rcy = -1e30f, rx_lo = -1e30f, rx_hi = 1e30f;
    /* ground runs: horizontally adjacent copies of the same plain 8x8 tile (same row, same colour) become one quad that repeats the tile */
    int run_n = 0, used_rep = 0; float run_x1 = 0, run_x2 = 0, run_y1 = 0, run_y2 = 0, run_u = 0, run_v = 0; u64 run_col = 0;
#define FLUSH_RUN() do { \
        if (run_n == 1) { if (gnd_quad(&t, run_x1, run_y1, run_x2, run_y2, run_u, run_v, run_u + 8.0f, run_v + 8.0f, run_col)) db_emit++; else db_cull++; } \
        else if (run_n > 1) { \
            g_run_clamp = GS_SETREG_CLAMP(GS_CMODE_REGION_REPEAT, GS_CMODE_REGION_REPEAT, 7, (int)run_u, 7, (int)run_v); \
            if (gnd_quad(&t, run_x1, run_y1, run_x2, run_y2, run_u, run_v, run_u + 8.0f * (float)run_n, run_v + 8.0f, run_col)) { db_emit++; used_rep = 1; } else db_cull++; \
            g_run_clamp = 0; } \
        run_n = 0; } while (0)
    for (int k = k0; k < kend; k++, v += 8) {
        if (gnd.on) { /* tilt: most of a window's tiles are rows the projection never shows; reject them before any other work */
            float ya = offY + v[5] * scY, yb = ya + v[3] * v[7] * scY;
            if (yb < ya) { float tmp = ya; ya = yb; yb = tmp; }
            if (yb < gnd.ymin || ya > row_hi) { db_cull++; continue; }
            { /* columns beyond the world canvas edges cannot reach the screen: skip before any projection */
                float xa = offX + v[4] * scX;
                if (xa > gnd.wvw + 8.0f || xa + 8.0f * scX < -8.0f) { db_cull++; continue; }
                /* the canvas is wider than the screen by design (view margin): per row, the canvas x range that lands on the screen */
                if (v[5] != rcy) {
                    rcy = v[5];
                    float yy0 = offY + v[5] * scY, yy1 = yy0 + 8.0f * scY, hxw = gnd.wvw * 0.5f, cxs = gnd.offx + hxw;
                    rx_lo = 1e30f; rx_hi = -1e30f;
                    for (int qq = 0; qq < 2; qq++) {
                        float ww = (qq ? yy1 : yy0) - gnd.wvh * 0.5f, den = gnd.d - ww * gnd.sa + gnd.k * (gnd.wvw * gnd.wvw * 0.25f + ww * ww) * gnd.ca;
                        if (den < 4.0f) { rx_lo = -1e30f; rx_hi = 1e30f; break; }
                        float scq = gnd.d / den, l = hxw + (-8.0f - cxs) / scq, h = hxw + ((float)LOGICAL_W + 8.0f - cxs) / scq;
                        if (l < rx_lo) rx_lo = l;
                        if (h > rx_hi) rx_hi = h;
                    }
                }
                if (xa + 8.0f * scX < rx_lo || xa > rx_hi) { db_cull++; continue; }
            }
        }
        float qx = v[0], qy = v[1], qw = v[2], qh = v[3];
        float dx = offX + v[4] * scX, dy = offY + v[5] * scY;
        float dw = qw * v[6] * scX, dh = qh * v[7] * scY;
        float x1 = dx, x2 = dx + dw, y1 = dy, y2 = dy + dh;
        float u1 = qx, u2 = qx + qw, v1 = qy, v2 = qy + qh;
        if (x2 < x1) { float tmp = x1; x1 = x2; x2 = tmp; tmp = u1; u1 = u2; u2 = tmp; }
        if (y2 < y1) { float tmp = y1; y1 = y2; y2 = tmp; tmp = v1; v1 = v2; v2 = tmp; }
        if (gnd.on) {
            const int ev = el ? elev_at(el, (int)(v[4] * 0.125f + 0.01f) + el->ox, (int)(v[5] * 0.125f + 0.01f) + el->oy) : 0;
            if (ev) { /* under a volume: drawn below */
                int tl = (int)(qy * 0.125f + 0.01f) * el->perRow + (int)(qx * 0.125f + 0.01f);
                if (ev == 6) {
                    float wu,wv,wu2,wv2;
                    tile_uv(el,20,&wu,&wv,&wu2,&wv2);
                    if (gnd_quad(&t,x1,y1,x2,y2,wu,wv,wu2,wv2,color)) db_emit++; else db_cull++;
                    continue;
                }
                if (ev >= 3) { db_cull++; continue; }
                if (hk && tl >= 0 && tl < TILE_MAX && k_done[tl] == 1) { /* keyed prop: the floor under it -- the ground tile its background came from (textured), else its background colour */
                    const int fc = el->tc[tl] == TC_POST || el->tc[tl] == TC_SIGN ? -1 : ts_cur->kf[tl] - 1;
                    if (fc >= 0) {
                        const float fu = (float)((fc % el->perRow) * 8), fv = (float)((fc / el->perRow) * 8);
                        if (gnd_quad(&t, x1, y1, x2, y2, fu, fv, fu + 8.0f, fv + 8.0f, grass_tile(im, fc, el->perRow) ? color_grass : color)) db_emit++; else db_cull++;
                    } else if (gnd_quad(&t, x1, y1, x2, y2, k_bx[tl] + 0.1f, k_by[tl] + 0.1f, k_bx[tl] + 0.9f, k_by[tl] + 0.9f, color)) db_emit++; else db_cull++;
                    continue;
                }
                if (ev == 1 && gnd.k == 0.0f) { db_cull++; continue; }   /* building / block: hidden under its own volume (with the world curve on the volume's straight edges leave slivers over the curved ground, so the floor is drawn under it) */
                /* an unkeyed prop (its art has no separable background): its own tile stays on the floor under the thin slab */
            }
            u64 col = color;
            if (el) {   /* the grass flag is read straight from the per-tile cache; only a tile never seen before goes through grass_tile */
                const int gi = (int)(qy * 0.125f + 0.01f) * prow + (int)(qx * 0.125f + 0.01f);
                int gs = (gi >= 0 && gi < TILE_MAX) ? ts_cur->grs[gi] : 1;
                if (!gs) gs = grass_tile(im, gi, prow) ? 2 : 1;
                if (gs == 2) col = (stripes && ((((int)(v[5] * 0.125f + 0.01f)) >> 1) & 1)) ? color_mown : color_grass;
            }
            if (qw == 8.0f && qh == 8.0f && v[6] == 1.0f && v[7] == 1.0f) {
                if (run_n > 0 && run_n < (gnd.k != 0.0f ? 4 : 32) && y1 == run_y1 && fabsf(x1 - run_x2) < 0.02f && qx == run_u && qy == run_v && col == run_col) { run_x2 = x2; run_n++; continue; }
                FLUSH_RUN();
                run_x1 = x1; run_x2 = x2; run_y1 = y1; run_y2 = y2; run_u = qx; run_v = qy; run_col = col; run_n = 1;
                continue;
            }
            FLUSH_RUN();
            if (gnd_quad(&t, x1, y1, x2, y2, u1, v1, u2, v2, col)) db_emit++; else db_cull++;
            continue;
        }
        if (x2 <= 0.0f || y2 <= 0.0f || x1 >= LOGICAL_W || y1 >= LOGICAL_H) { db_cull++; continue; }
        db_emit++;
        gsKit_prim_sprite_texture(gs, &t, vp_ox + x1 * s, vp_oy + y1 * s, u1, v1,
                                  vp_ox + x2 * s, vp_oy + y2 * s, u2, v2, 1, color);
    }
    FLUSH_RUN();
    if (used_rep) gsKit_set_clamp(gs, GS_CMODE_RESET);   /* back to gsKit's own clamp for everything drawn after */
#undef FLUSH_RUN
    if (el && el->nbx > 0) {
        /* volumes, after the ground, far to near (boxes are sorted by their bottom row, then column): bisect to the first one whose
           bottom edge can be on screen, stop once a box's top row is below the last visible row */
        int lo = 0, hi = el->nbx;
        float ylo_row = ((gnd.ymin - offY) / scY) * 0.125f - 1.0f;
        while (lo < hi) { int mid = (lo + hi) >> 1; const Box *m = &el->bx[mid]; if ((float)((int)m->ty0 + m->R - el->oy) < ylo_row) lo = mid + 1; else hi = mid; }
        float yhi_row = ((row_hi - offY) / scY) * 0.125f;
        if (npend >= PEND_MAX) boxes_flush(1e30f);
        Pend *pp = &pend[npend++];
        pp->el = el; pp->im = im; pp->offX = offX; pp->offY = offY; pp->scX = scX; pp->scY = scY; pp->yhi_row = yhi_row; pp->lift = g_lift;
        pp->r = r; pp->g = g; pp->b = b; pp->a = a; pp->sides = g_sides; pp->shadow = g_shadow; pp->cur = lo; pp->sc = last_sc;
    }
    gs->PrimAlphaEnable = GS_SETTING_OFF;
    db_calls++;
    if (g_prof) db_time += (double)(clock() - db_t0) / CLOCKS_PER_SEC;
    return 0;
}

/* scissor(x,y,w,h) in logical units; no args clears */
static int g_scissor(lua_State *L)
{
    if (lua_gettop(L) < 4) {
        /* no args: clip to the 160x144 game viewport */
        set_sc(GS_SETREG_SCISSOR((int)vp_ox, (int)vp_ox + LOGICAL_W * vp_scale - 1,
                                 (int)vp_oy, (int)vp_oy + LOGICAL_H * vp_scale - 1));
        return 0;
    }
    float s = (float)vp_scale;
    int x0 = (int)(vp_ox + (float)luaL_checknumber(L, 1) * s), y0 = (int)(vp_oy + (float)luaL_checknumber(L, 2) * s);
    int x1 = (int)(vp_ox + ((float)luaL_checknumber(L, 1) + (float)luaL_checknumber(L, 3)) * s) - 1;
    int y1 = (int)(vp_oy + ((float)luaL_checknumber(L, 2) + (float)luaL_checknumber(L, 4)) * s) - 1;
    if (x0 < 0) x0 = 0;
    if (y0 < 0) y0 = 0;
    if (x1 >= (int)gs->Width) x1 = gs->Width - 1;
    if (y1 >= (int)gs->Height) y1 = gs->Height - 1;
    set_sc(GS_SETREG_SCISSOR(x0, x1, y0, y1));
    return 0;
}
static int g_flip(lua_State *L)
{
    (void)L;
    boxes_flush(1e30f);
    if (retirement_pending) {
        for (int i = 0; i < ELEV_MAX; i++) if (elev_retired[i]) {
            free_elevation(i);
            elev_retired[i] = 0;
        }
        retirement_pending = 0;
    }
    set_sc(GS_SCISSOR_RESET);
    if (!g_prof) { gsKit_queue_exec(gs); gsKit_sync_flip(gs); return 0; }
    clock_t t0_ = clock();
    gsKit_queue_exec(gs);
    clock_t t1_ = clock();
    gsKit_sync_flip(gs);
    t_exec += (double)(t1_ - t0_) / CLOCKS_PER_SEC; t_sync += (double)(clock() - t1_) / CLOCKS_PER_SEC;
    return 0;
}
static int g_profile(lua_State *L) { g_prof = lua_toboolean(L, 1); return 0; }
/* Flat-colour triangle straight into the GIF packet queue (what gsKit_prim_triangle_3d does, without its per-call conversions and clamps):
   coordinates are screen pixels already inside the framebuffer, so they are only scaled to 12.4 fixed point. */
static inline void g3_fast_tri(float x1, float y1, float x2, float y2, float x3, float y3, u64 color)
{
    u64 *p_store, *p_data;
    p_store = p_data = (u64 *)gsKit_heap_alloc(gs, 3, 48, GSKIT_GIF_PRIM_TRIANGLE);
    if (p_store == (u64 *)gs->CurQueue->last_tag) {
        *p_data++ = GIF_TAG_TRIANGLE(0);
        *p_data++ = GIF_TAG_TRIANGLE_REGS;
    }
    *p_data++ = GS_SETREG_PRIM(GS_PRIM_PRIM_TRIANGLE, 0, 0, gs->PrimFogEnable, gs->PrimAlphaEnable, gs->PrimAAEnable, 0, gs->PrimContext, 0);
    *p_data++ = color;
    int ox = gs->OffsetX, oy = gs->OffsetY;
    *p_data++ = GS_SETREG_XYZ2((int)(x1 * 16.0f) + ox, (int)(y1 * 16.0f) + oy, 1);
    *p_data++ = GS_SETREG_XYZ2((int)(x2 * 16.0f) + ox, (int)(y2 * 16.0f) + oy, 1);
    *p_data++ = GS_SETREG_XYZ2((int)(x3 * 16.0f) + ox, (int)(y3 * 16.0f) + oy, 1);
}
/* TEMP bench(id, n, mode): microseconds per call. mode 1 = gsKit_prim_quad_texture_3d, 2 = gnd_quad (on-screen rect), 3 = gsKit_prim_sprite_texture, 4 = rect */
static int g_bench(lua_State *L)
{
    int id = (int)luaL_checkinteger(L, 1), n = (int)luaL_checkinteger(L, 2), mode = (int)luaL_checkinteger(L, 3);
    GSTEXTURE t; if (!ensure_resident(&imgs[id - 1], &t)) return 0;
    u64 color = GS_SETREG_RGBAQ(128, 128, 128, 128, 0x00);
    gs->PrimAlphaEnable = GS_SETTING_ON;
    clock_t c0 = clock();
    for (int i = 0; i < n; i++) {
        float x = (float)(vp_ox + (i & 15) * 8), y = (float)(vp_oy + ((i >> 4) & 7) * 8);
        if (mode == 1) gsKit_prim_quad_texture_3d(gs, &t, x, y, 1, 0, 0, x + 8, y, 1, 8, 0, x, y + 8, 1, 0, 8, x + 8, y + 8, 1, 8, 8, color);
        else if (mode == 2) { gnd.on = 1; gnd.wvw = 284; gnd.wvh = 255; gnd.ca = 0.8f; gnd.sa = 0.6f; gnd.d = 255; gnd.k = 0.0f; gnd.offx = -62; gnd.offy = -55; gnd.ymin = -1e9f; gnd.ymax = 1e9f; gnd_quad(&t, (float)((i & 15) * 8 + 60), (float)(((i >> 4) & 7) * 8 + 100), (float)((i & 15) * 8 + 68), (float)(((i >> 4) & 7) * 8 + 108), 0, 0, 8, 8, color); gnd.on = 0; }
        else if (mode == 3) { gsKit_prim_sprite_texture(gs, &t, x, y, 0, 0, x + 8, y + 8, 8, 8, 1, color); }
        else if (mode == 4) gsKit_prim_sprite(gs, x, y, x + 8, y + 8, 1, color);
        else if (mode == 8) { float X[4] = { x, x + 8, x, x + 8 }, Y[4] = { y, y, y + 8, y + 8 }, Un[4] = { 0, 8, 0, 8 }, Vn[4] = { 0, 0, 8, 8 }; fast_tex_quad(&t, X, Y, Un, Vn, color); }
        else if (mode == 5) { gsKit_prim_triangle(gs, x, y, x + 8, y, x, y + 8, 1, color); }
        else if (mode == 6) { gsKit_prim_triangle_gouraud(gs, x, y, x + 8, y, x, y + 8, 1, color, color, color); }
        else if (mode == 7) g3_fast_tri(x, y, x + 8, y, x, y + 8, color);
    }
    double us = (double)(clock() - c0) * 1e6 / CLOCKS_PER_SEC / n;
    gs->PrimAlphaEnable = GS_SETTING_OFF;
    lua_pushnumber(L, us);
    return 1;
}
static int g_stats(lua_State *L)
{
    luaL_checkstack(L, 22, "frame statistics");
    lua_pushinteger(L, n_imgs);
    lua_pushinteger(L, (lua_Integer)img_bytes);
    lua_pushinteger(L, pool_flushes);
    lua_pushinteger(L, tex_uploads);
    lua_pushnumber(L, db_time * 1000.0); lua_pushinteger(L, db_emit); lua_pushinteger(L, db_cull); lua_pushinteger(L, db_calls);
    db_time = 0; db_emit = db_cull = db_calls = 0;
    lua_pushnumber(L, t_img * 1000.0); lua_pushinteger(L, n_imgcalls); lua_pushnumber(L, t_rect * 1000.0); lua_pushinteger(L, n_rectcalls);
    lua_pushnumber(L, t_exec * 1000.0); lua_pushnumber(L, t_sync * 1000.0);
    t_img = t_rect = t_exec = t_sync = 0; n_imgcalls = n_rectcalls = 0;
    lua_pushinteger(L, db_raised); db_raised = 0;
    lua_pushnumber(L, bx_ms); lua_pushinteger(L, bx_quads); lua_pushinteger(L, bx_boxes); bx_ms = 0; bx_quads = bx_boxes = 0;
    lua_pushinteger(L, elev_bytes); lua_pushinteger(L, elev_peak);
    lua_pushinteger(L, bx_packet_bytes); lua_pushinteger(L, bx_queue_flushes);
    bx_packet_bytes = bx_queue_flushes = 0;
    return 22;
}

/* ---- ps2.pad: returns held mask, pressed mask, lx, ly ---- */
static int p_read(lua_State *L)
{
    struct padButtonStatus b;
    u32 held = 0;
    int lx = 128, ly = 128;
    if (pad_ok && padGetState(0, 0) == PAD_STATE_STABLE && padRead(0, 0, &b) != 0) {
        held = 0xffff ^ b.btns; /* active low -> active high */
        /* stick bytes are only valid in analog mode (id 7); digital mode reports 0 */
        if (padInfoMode(0, 0, PAD_MODECURID, 0) == 7) { lx = b.ljoy_h; ly = b.ljoy_v; }
    }
    lua_pushinteger(L, held);
    lua_pushinteger(L, held & ~pad_prev);
    lua_pushinteger(L, lx);
    lua_pushinteger(L, ly);
    pad_prev = held;
    return 4;
}

/* ---- ps2.fs ---- */
/* memory card backend (native/ps2/mcio.c): paths are passed without the "mc0:" prefix */
int mcf_read(lua_State *L, const char *path);
int mcf_write(lua_State *L, const char *path);
int mcf_append(lua_State *L, const char *path);
int mcf_stat(lua_State *L, const char *path);
int mcf_mkdir(lua_State *L, const char *path);
int mcf_remove(lua_State *L, const char *path);
int mcf_list(lua_State *L, const char *path);
int mcf_format(lua_State *L);
#define MC_PREFIX "mc0:"
#define IS_MC(path) (strncmp((path), MC_PREFIX, 4) == 0)

static int f_read(lua_State *L)
{
    const char *path = luaL_checkstring(L, 1);
    if (IS_MC(path)) return mcf_read(L, path + 4);
    FILE *f = NULL; long n = -1;
    for (int attempt = 0; attempt < 4; attempt++) {   /* host: file system hiccups: a failed open or a bogus size is retried */
        f = fopen(path, "rb");
        if (!f) continue;
        fseek(f, 0, SEEK_END);
        n = ftell(f);
        fseek(f, 0, SEEK_SET);
        if (n >= 0 && n <= 64L * 1024 * 1024) break;
        fclose(f); f = NULL;
    }
    if (!f) { lua_pushnil(L); lua_pushfstring(L, "cannot open %s", path); return 2; }
    if (n < 0) n = 0;
    /* read straight into a Lua string buffer: no second copy, and a failed allocation first runs Lua's emergency collection
       (a temporary malloc buffer used to fail for good when the heap was briefly full at boot while mods were loading) */
    luaL_Buffer lb;
    char *buf = luaL_buffinitsize(L, &lb, (size_t)n);
    size_t got = n > 0 ? fread(buf, 1, (size_t)n, f) : 0;
    for (int again = 0; again < 3 && got < (size_t)n; again++) { fseek(f, 0, SEEK_SET); got = fread(buf, 1, (size_t)n, f); }   /* a short read on the host: file system is retried */
    fclose(f);
    luaL_pushresultsize(&lb, got);
    return 1;
}
static int f_write(lua_State *L)
{
    const char *path = luaL_checkstring(L, 1);
    if (IS_MC(path)) return mcf_write(L, path + 4);
    size_t n;
    const char *d = luaL_checklstring(L, 2, &n);
    FILE *f = fopen(path, "wb");
    if (!f) { lua_pushboolean(L, 0); lua_pushfstring(L, "cannot open %s", path); return 2; }
    size_t w = fwrite(d, 1, n, f);
    fclose(f);
    lua_pushboolean(L, w == n);
    return 1;
}

/* ---- ps2.mem / ps2.log ---- */
static int m_stats(lua_State *L)
{
    lua_pushinteger(L, (lua_Integer)lua_cur);
    lua_pushinteger(L, (lua_Integer)lua_peak);
    lua_pushinteger(L, (lua_Integer)lua_allocs);
    lua_pushinteger(L, (lua_Integer)lua_fails);
    return 4;
}
/* heap(): arena bytes obtained from the OS, bytes in use, bytes free inside the arena, current break address */
static int m_heap(lua_State *L)
{
    struct mallinfo mi = mallinfo();
    lua_pushinteger(L, (lua_Integer)mi.arena);
    lua_pushinteger(L, (lua_Integer)mi.uordblks);
    lua_pushinteger(L, (lua_Integer)mi.fordblks);
    lua_pushinteger(L, (lua_Integer)(uintptr_t)sbrk(0));
    return 4;
}
static int l_log(lua_State *L)
{
    printf("[lua] %s\n", luaL_checkstring(L, 1));
    return 0;
}

#include "gfx3d.inc"
static const luaL_Reg gfx_fns[] = {
    {"clear", g_clear}, {"rect", g_rect}, {"ground", g_ground}, {"elev_new", g_elev_new}, {"tile_classes", g_tile_classes}, {"elev_free", g_elev_free}, {"lift", g_lift_set}, {"boxes_upto", g_boxes_upto}, {"bake_block", g_bake_block}, {"bench", g_bench}, {"flip", g_flip}, {"loadimage", g_loadimage},
    {"image", g_image}, {"drawbatch", g_drawbatch}, {"bnew", b_new}, {"bfree", b_free}, {"bclear", b_clear}, {"bcount", b_count}, {"bset", b_set}, {"scissor", g_scissor}, {"stats", g_stats}, {"profile", g_profile}, {NULL, NULL}};
static const luaL_Reg pad_fns[] = {{"read", p_read}, {NULL, NULL}};
/* ---- ps2.fs extras: stat / mkdir / remove / list (used by the save-game backend) ---- */
#include <sys/stat.h>
#include <dirent.h>
#include <unistd.h>
#include <errno.h>

/* stat(path) -> "file", size | "dir" | nil */
static int f_stat(lua_State *L)
{
    const char *path = luaL_checkstring(L, 1);
    if (IS_MC(path)) return mcf_stat(L, path + 4);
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
    if (IS_MC(path)) return mcf_mkdir(L, path + 4);
    int rc = mkdir(path, 0777);
    lua_pushboolean(L, rc == 0 || errno == EEXIST);
    lua_pushinteger(L, rc == 0 ? 0 : errno);
    return 2;
}
static int f_remove(lua_State *L)
{
    const char *path = luaL_checkstring(L, 1);
    if (IS_MC(path)) return mcf_remove(L, path + 4);
    int rc = remove(path);
    if (rc != 0) {
        struct stat st;
        if (stat(path, &st) == 0 && S_ISDIR(st.st_mode)) rc = rmdir(path);
    }
    lua_pushboolean(L, rc == 0);
    return 1;
}
/* list(path) -> array of names (no "." / "..") or nil */
static int f_list(lua_State *L)
{
    const char *path = luaL_checkstring(L, 1);
    if (IS_MC(path)) return mcf_list(L, path + 4);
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
    if (IS_MC(path)) return mcf_append(L, path + 4);
    size_t n;
    const char *d = luaL_checklstring(L, 2, &n);
    FILE *f = fopen(path, "ab");
    if (!f) { lua_pushboolean(L, 0); lua_pushfstring(L, "cannot open %s", path); return 2; }
    size_t w = fwrite(d, 1, n, f);
    fclose(f);
    lua_pushboolean(L, w == n);
    return 1;
}

static const luaL_Reg fs_fns[] = {{"read", f_read}, {"write", f_write}, {"stat", f_stat}, {"mkdir", f_mkdir}, {"remove", f_remove},
    {"list", f_list}, {"append", f_append}, {"mc_format", mcf_format}, {NULL, NULL}};
/* remap(id, r0,g0,b0, r1,g1,b1, r2,g2,b2, r3,g3,b3): returns a new image id whose pure-grey pixels
 * (255/170/85/0) are replaced by the four palette colours (shade 0 = lightest), alpha preserved.
 * Returns nil when the image holds any non-grey visible pixel (already coloured art is left alone). */
static int d_remap(lua_State *L)
{
    int id = (int)luaL_checkinteger(L, 1);
    if (id < 1 || id > n_imgs) return luaL_error(L, "bad image id %d", id);
    Img *im = &imgs[id - 1];
    unsigned char pal[4][3];
    for (int i = 0; i < 4; i++)
        for (int c = 0; c < 3; c++) pal[i][c] = (unsigned char)luaL_checkinteger(L, 2 + i * 3 + c);
    const unsigned char *s = (const unsigned char *)im->px;
    size_t n = (size_t)im->pw * im->ph;
    for (size_t i = 0; i < n; i++) {
        if (s[i * 4 + 3] == 0) continue;
        unsigned char r = s[i * 4], g = s[i * 4 + 1], b = s[i * 4 + 2];
        if (r != g || g != b || (r != 255 && r != 170 && r != 85 && r != 0)) { lua_pushnil(L); return 1; }
    }
    if (n_imgs >= MAX_IMAGES) { lua_pushnil(L); return 1; }
    u32 *buf = memalign(64, n * 4);
    if (!buf) { lua_pushnil(L); return 1; }
    unsigned char *d = (unsigned char *)buf;
    for (size_t i = 0; i < n; i++) {
        int shade = (255 - s[i * 4] + 42) / 85;
        if (shade > 3) shade = 3;
        d[i * 4 + 0] = pal[shade][0]; d[i * 4 + 1] = pal[shade][1]; d[i * 4 + 2] = pal[shade][2];
        d[i * 4 + 3] = s[i * 4 + 3];
    }
    Img *nm = &imgs[n_imgs];
    *nm = *im;
    nm->px = buf; nm->gen = 0;
    img_bytes += n * 4;
    lua_pushinteger(L, ++n_imgs);
    return 1;
}

static const luaL_Reg img_fns[] = {
    {"new", d_new}, {"load", d_load}, {"free", d_free}, {"clone", d_clone}, {"get", d_get}, {"set", d_set},
    {"map", d_map}, {"paste", d_paste}, {"palette_tile", d_palette_tile}, {"toimage", d_toimage}, {"updateimage", d_updateimage}, {"remap", d_remap}, {NULL, NULL}};
static char g_argv0[256] = "host:pokered.elf";
/* ps2.restart(): relaunch this ELF (used after mod enable/disable so every registry rebuilds). */
static int m_restart(lua_State *L)
{
    (void)L;
    printf("[ps2] restarting %s\n", g_argv0);
    char *args[1] = { g_argv0 };
    if (pad_ok) { padPortClose(0, 0); padEnd(); }
    /* reset the IOP so the relaunched image starts from a clean module state, then bring the boot device (usb/mmce/...) back
       so LoadExecPS2 can read the ELF from it */
    bootdev_prepare_restart();
    LoadExecPS2(g_argv0, 1, args);
    return 0;
}
static const luaL_Reg mem_fns[] = {{"stats", m_stats}, {"heap", m_heap}, {NULL, NULL}};

void ps2audio_register(lua_State *L);

static void open_ps2(lua_State *L)
{
    lua_newtable(L);
    luaL_newlib(L, gfx_fns); lua_setfield(L, -2, "gfx");
    luaL_newlib(L, gfx3d_fns); lua_setfield(L, -2, "gfx3d");
    luaL_newlib(L, pad_fns); lua_setfield(L, -2, "pad");
    luaL_newlib(L, fs_fns);  lua_setfield(L, -2, "fs");
    luaL_newlib(L, mem_fns); lua_setfield(L, -2, "mem");
    lua_pushcfunction(L, m_restart); lua_setfield(L, -2, "restart");
    luaL_newlib(L, img_fns); lua_setfield(L, -2, "img");
    ps2audio_register(L);
    lua_pushcfunction(L, l_log); lua_setfield(L, -2, "log");
    lua_setglobal(L, "ps2");
}

/* Embedded fallback bootstrap (runtime/bootstrap.lua is the editable source). */
static const char *fallback_boot =
    "ps2.log('fallback bootstrap running')\n"
    "function frame()\n"
    "  ps2.gfx.clear(16,24,48)\n"
    "  ps2.gfx.rect(0,0,160,144,224,248,208)\n"
    "  ps2.gfx.flip()\n"
    "end\n";

int main(int argc, char **argv)
{
    bootdev_detect(argc, argv);
    if (argc > 0 && argv[0] && argv[0][0]) {
        snprintf(g_argv0, sizeof g_argv0, "%s", argv[0]);
        if (!strncmp(g_argv0, "host:", 5)) { /* PCSX2 passes an absolute Windows path; host: is rooted at the ELF dir */
            const char *b = g_argv0 + 5, *p;
            for (p = b; *p; p++) if (*p == '\\' || *p == '/') b = p + 1;
            static char tmp[256];
            snprintf(tmp, sizeof tmp, "host:%s", b);
            snprintf(g_argv0, sizeof g_argv0, "%s", tmp);
        }
    }
    /* Heap growth (sbrk) costs about 260 ms per call under PCSX2, and newlib trims the top of the heap and regrows it again:
       that was a periodic 260 ms hitch every ~7 s. Never trim, and grow in 1 MB steps. */
    mallopt(M_TRIM_THRESHOLD, 0x40000000);
    mallopt(M_TOP_PAD, 1024 * 1024);
    SifInitRpc(0);
    SifLoadFileInit();
    bootdev_prepare();   /* reset the IOP + load usb/mmce/... drivers when not booted from host: */
    printf("[ps2] boot device %s dir '%s'\n", bootdev_name, bootdev_dir);
    int ids = SifLoadModule("rom0:SIO2MAN", 0, NULL);
    int idp = SifLoadModule("rom0:PADMAN", 0, NULL);
    int idm = SifLoadModule("rom0:MCMAN", 0, NULL);
    int ids2 = SifLoadModule("rom0:MCSERV", 0, NULL);
    printf("[ps2] memory card modules: mcman id=%d mcserv id=%d\n", idm, ids2);
    printf("[ps2] IOP modules: sio2man id=%d, padman id=%d\n", ids, idp);

    dmaKit_init(D_CTRL_RELE_OFF, D_CTRL_MFD_OFF, D_CTRL_STS_UNSPEC, D_CTRL_STD_OFF, D_CTRL_RCYC_8, 1 << DMA_CHANNEL_GIF);
    dmaKit_chan_init(DMA_CHANNEL_GIF);
    gs = gsKit_init_global();
    gsKit_init_screen(gs);
    gsKit_set_primalpha(gs, GS_SETREG_ALPHA(0, 1, 0, 1, 0), 0); /* (Cs-Cd)*As+Cd */
    viewport_update();
    pool_init();
    printf("[ps2] GS %dx%d, viewport scale %d\n", gs->Width, gs->Height, vp_scale);

    padInit(0);
    pad_ok = padPortOpen(0, 0, padbuf) != 0;
    printf("[ps2] pad open: %d\n", pad_ok);

    /* Dev layout: PCSX2 roots host: at the ELF directory (build/bin), which holds junctions
       to runtime/ and upstream/. Absolute host: paths do not resolve in PCSX2. */
    static char root[256];
    bootdev_root(root, sizeof root);   /* host: for the emulator, otherwise the directory the ELF was started from */

    lua_State *L = lua_newstate(l_alloc, NULL);
    if (!L) { printf("[ps2] lua_newstate failed\n"); SleepThread(); }
    lua_atpanic(L, l_panic);
    luaL_openlibs(L);
    open_ps2(L);

    lua_getglobal(L, "ps2");
    lua_pushstring(L, root);
    lua_setfield(L, -2, "root");
    lua_pop(L, 1);

    static char bootpath[300];
    snprintf(bootpath, sizeof bootpath, "%s/runtime/bootstrap.lua", root);
    int boot_rc = luaL_loadfile(L, bootpath);
    if (boot_rc != LUA_OK) {
        printf("[ps2] cannot load %s: %s -- using fallback\n", bootpath, lua_tostring(L, -1));
        lua_pop(L, 1);
        boot_rc = luaL_loadstring(L, fallback_boot);
    }
    if (boot_rc != LUA_OK || lua_pcall(L, 0, 0, 0) != LUA_OK) {
        printf("[ps2] bootstrap error: %s\n", lua_tostring(L, -1));
        SleepThread();
    }
    for (;;) {
        lua_getglobal(L, "frame");
        if (lua_pcall(L, 0, 0, 0) != LUA_OK) {
            printf("[ps2] frame error: %s\n", lua_tostring(L, -1));
            lua_pop(L, 1);
            gsKit_clear(gs, GS_SETREG_RGBAQ(0x80, 0, 0, 0x80, 0));
            gsKit_queue_exec(gs);
            gsKit_sync_flip(gs);
        }
    }
    return 0;
}
