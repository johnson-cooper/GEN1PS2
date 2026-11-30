/* ---- native sprite batches: flat float arrays (8 per sprite: qx,qy,qw,qh, x,y, ssx,ssy) ---- */
#define MAX_BATCHES 256
typedef struct { float *d; int n, cap; int used; } Batch;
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
            bat[i].used = 1; bat[i].n = 0; bat[i].cap = 0; bat[i].d = NULL;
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
static int b_clear(lua_State *L) { batch_get(L, 1)->n = 0; return 0; }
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
    if (idx > b->n) b->n = idx;
    lua_pushinteger(L, idx);
    return 1;
}

/* drawbatch(imgid, batch, offX, offY, scaleX, scaleY, r,g,b,a)
 * Destination (logical units): X = offX + x*scaleX, W = qw*ssx*scaleX (same for Y). Off-screen sprites are culled. */
static double db_time; static unsigned db_emit, db_cull, db_calls;
static int g_drawbatch(lua_State *L)
{
    clock_t db_t0 = clock();
    int id = (int)luaL_checkinteger(L, 1);
    if (id < 1 || id > n_imgs) return luaL_error(L, "bad image id %d", id);
    Batch *bt = batch_get(L, 2);
    float offX = (float)luaL_checknumber(L, 3), offY = (float)luaL_checknumber(L, 4);
    float scX = (float)luaL_checknumber(L, 5), scY = (float)luaL_checknumber(L, 6);
    int r = (int)luaL_optinteger(L, 7, 255) * 128 / 255, g = (int)luaL_optinteger(L, 8, 255) * 128 / 255;
    int b = (int)luaL_optinteger(L, 9, 255) * 128 / 255, a = (int)luaL_optinteger(L, 10, 255) * 128 / 255;
    if (bt->n <= 0 || a <= 0) return 0;
    Img *im = &imgs[id - 1];
    GSTEXTURE t;
    if (!ensure_resident(im, &t)) return 0;
    u64 color = GS_SETREG_RGBAQ(r, g, b, a, 0x00);
    float s = (float)vp_scale;
    gs->PrimAlphaEnable = GS_SETTING_ON;
    const float *v = bt->d;
    for (int k = 0; k < bt->n; k++, v += 8) {
        float qx = v[0], qy = v[1], qw = v[2], qh = v[3];
        float dx = offX + v[4] * scX, dy = offY + v[5] * scY;
        float dw = qw * v[6] * scX, dh = qh * v[7] * scY;
        float x1 = dx, x2 = dx + dw, y1 = dy, y2 = dy + dh;
        float u1 = qx, u2 = qx + qw, v1 = qy, v2 = qy + qh;
        if (x2 < x1) { float tmp = x1; x1 = x2; x2 = tmp; tmp = u1; u1 = u2; u2 = tmp; }
        if (y2 < y1) { float tmp = y1; y1 = y2; y2 = tmp; tmp = v1; v1 = v2; v2 = tmp; }
        if (x2 <= 0.0f || y2 <= 0.0f || x1 >= LOGICAL_W || y1 >= LOGICAL_H) { db_cull++; continue; }
        db_emit++;
        gsKit_prim_sprite_texture(gs, &t, vp_ox + x1 * s, vp_oy + y1 * s, u1, v1,
                                  vp_ox + x2 * s, vp_oy + y2 * s, u2, v2, 1, color);
    }
    gs->PrimAlphaEnable = GS_SETTING_OFF;
    db_calls++;
    db_time += (double)(clock() - db_t0) / CLOCKS_PER_SEC;
    return 0;
}

