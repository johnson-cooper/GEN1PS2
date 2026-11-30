/* Decode a PNG file to a malloc'd RGBA8 buffer (w*h*4). Returns NULL and fills err on failure. */
static unsigned char *decode_png_rgba(const char *path, int *w, int *h, char *err, size_t errsz)
{
    FILE *f = fopen(path, "rb");
    if (!f) { snprintf(err, errsz, "cannot open %s", path); return NULL; }
    fseek(f, 0, SEEK_END);
    long n = ftell(f);
    fseek(f, 0, SEEK_SET);
    unsigned char *file = malloc(n > 0 ? n : 1);
    if (!file) { fclose(f); snprintf(err, errsz, "oom"); return NULL; }
    size_t got = fread(file, 1, n, f);
    fclose(f);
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

