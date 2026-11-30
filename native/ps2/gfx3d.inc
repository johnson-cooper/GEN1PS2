/* gfx3d.inc -- lean 3D for characters (included by main.c).
 *
 * No Z-buffer: VRAM is spent (640 KB texture pool left after two 32-bit 640x448 frame buffers). Instead:
 *   - meshes live in native memory (Lua holds an integer handle), flat-coloured triangles with per-triangle RGB,
 *   - each draw transforms the mesh, back-face culls, depth-sorts the surviving triangles far-to-near (painter's
 *     algorithm) and submits gouraud triangles with flat shading from one fixed light,
 *   - callers draw whole characters far-to-near themselves.
 * World axes: X right, Y up, Z toward the viewer (south). Units are Game Boy pixels. Screen output is in the
 * 160x144 logical space used by the rest of ps2.gfx, so it composes with the 2D layer.
 */
#include <math.h>

#define G3_MAX_MESHES 192
#define G3_MAX_TRIS_DRAW 6144

typedef struct { int n; float *pos; /* 9 per tri */ unsigned char *col; /* 3 per tri */ unsigned char *cls; /* 1 per tri: 0 front(+z) 1 top(+y) 2 right(+x) 3 left(-x), 255 general */ } G3Mesh;
static G3Mesh g3_meshes[G3_MAX_MESHES];
static size_t g3_bytes;
static void g3_cache_drop(int h);

typedef struct { float key; int tri; float sx[3], sy[3]; unsigned char r, g, b; } G3Draw;
static G3Draw g3_buf[G3_MAX_TRIS_DRAW];
static struct { float cp, sp, dist, focal, cx, cy, tx, ty, tz; } g3_cam = { 0.82f, 0.57f, 220.0f, 260.0f, 80.0f, 72.0f, 0, 0, 0 };
static unsigned g3_stat_tris, g3_stat_culled, g3_stat_draws;
static float g3_lean; /* default lean (radians about X through the feet) applied by draw(); set by camera_tilt */

/* store n triangles (9 floats + 3 colour bytes each, copied) as a new mesh; returns the slot or -1 */
static int g3_register(const float *pos, const unsigned char *col, const unsigned char *cls, int n)
{
    int h;
    for (h = 0; h < G3_MAX_MESHES; h++) if (!g3_meshes[h].n) break;
    if (h == G3_MAX_MESHES) return -1;
    float *p = (float *)malloc((size_t)n * 9 * sizeof(float));
    unsigned char *c = (unsigned char *)malloc((size_t)n * 4);
    if (!p || !c) { free(p); free(c); return -1; }
    memcpy(p, pos, (size_t)n * 9 * sizeof(float)); memcpy(c, col, (size_t)n * 3);
    if (cls) memcpy(c + (size_t)n * 3, cls, (size_t)n); else memset(c + (size_t)n * 3, 255, (size_t)n);
    g3_meshes[h].n = n; g3_meshes[h].pos = p; g3_meshes[h].col = c; g3_meshes[h].cls = c + (size_t)n * 3;
    g3_bytes += (size_t)n * (9 * sizeof(float) + 4);
    return h;
}
/* mesh_new(flat table of 12 numbers per triangle: x1,y1,z1,x2,y2,z2,x3,y3,z3,r,g,b) -> handle */
static int g3_mesh_new(lua_State *L)
{
    luaL_checktype(L, 1, LUA_TTABLE);
    int len = (int)lua_rawlen(L, 1), n = len / 12;
    if (n <= 0) return luaL_error(L, "mesh_new: empty");
    float *pos = (float *)malloc((size_t)n * 9 * sizeof(float));
    unsigned char *col = (unsigned char *)malloc((size_t)n * 3);
    if (!pos || !col) { free(pos); free(col); return luaL_error(L, "mesh_new: out of memory"); }
    for (int i = 0; i < n; i++) {
        for (int k = 0; k < 9; k++) { lua_rawgeti(L, 1, i * 12 + k + 1); pos[i * 9 + k] = (float)lua_tonumber(L, -1); lua_pop(L, 1); }
        for (int k = 0; k < 3; k++) { lua_rawgeti(L, 1, i * 12 + 10 + k); int v = (int)lua_tointeger(L, -1); lua_pop(L, 1); col[i * 3 + k] = (unsigned char)(v < 0 ? 0 : v > 255 ? 255 : v); }
    }
    int h = g3_register(pos, col, NULL, n);
    free(pos); free(col);
    if (h < 0) return luaL_error(L, "mesh_new: out of mesh slots or memory");
    lua_pushinteger(L, h + 1);
    return 1;
}
static int g3_mesh_free(lua_State *L)
{
    int h = (int)luaL_checkinteger(L, 1) - 1;
    if (h < 0 || h >= G3_MAX_MESHES || !g3_meshes[h].n) return 0;
    g3_bytes -= (size_t)g3_meshes[h].n * (9 * sizeof(float) + 4);
    g3_cache_drop(h);
    free(g3_meshes[h].pos); free(g3_meshes[h].col); memset(&g3_meshes[h], 0, sizeof g3_meshes[h]);
    return 0;
}
/* camera(pitch_rad, dist, focal, cx, cy, targetX, targetY, targetZ): orbit camera looking at the target, elevated by pitch */
static int g3_camera(lua_State *L)
{
    float a = (float)luaL_checknumber(L, 1);
    g3_cam.cp = cosf(a); g3_cam.sp = sinf(a);
    g3_cam.dist = (float)luaL_checknumber(L, 2); g3_cam.focal = (float)luaL_checknumber(L, 3);
    g3_cam.cx = (float)luaL_checknumber(L, 4); g3_cam.cy = (float)luaL_checknumber(L, 5);
    g3_lean = 0;
    g3_cam.tx = (float)luaL_optnumber(L, 6, 0); g3_cam.ty = (float)luaL_optnumber(L, 7, 0); g3_cam.tz = (float)luaL_optnumber(L, 8, 0);
    return 0;
}
static double g3_ms;
/* Draw cache. A character that has not moved relative to the camera (the player the camera follows, anyone standing still) projects to the
   same triangles every frame, so the sorted, shaded, projected list is kept relative to the foot's screen position and only translated.
   Keyed by mesh, camera, yaw, lean, scale, tint and the foot's camera-space position (within 0.5 units: a few hundredths of a pixel). */
#define G3_CACHE 12
typedef struct { int h; float yaw, sc, lean, ex, ey, ez; unsigned char tr, tg, tb; unsigned stamp; int nd, cap; G3Draw *tri; float cam[9]; } G3Cache;
static G3Cache g3_cache[G3_CACHE];
static unsigned g3_stamp;
static void g3_cache_drop(int h) { for (int i = 0; i < G3_CACHE; i++) if (g3_cache[i].tri && g3_cache[i].h == h) g3_cache[i].h = -1; }
static void g3_submit(const G3Draw *d, float ox, float oy)
{
    float s = (float)vp_scale;
    u64 c = GS_SETREG_RGBAQ(d->r, d->g, d->b, 0x80, 0x00);
    g3_fast_tri(vp_ox + (d->sx[0] + ox) * s, vp_oy + (d->sy[0] + oy) * s, vp_ox + (d->sx[1] + ox) * s, vp_oy + (d->sy[1] + oy) * s,
                vp_ox + (d->sx[2] + ox) * s, vp_oy + (d->sy[2] + oy) * s, c);
}
/* draw(mesh, wx, wy, wz, yaw_rad, scale, tintR, tintG, tintB) -> triangles submitted */
static int g3_draw(lua_State *L)
{
    int h = (int)luaL_checkinteger(L, 1) - 1;
    clock_t g3_t0 = g_prof ? clock() : 0;
    if (h < 0 || h >= G3_MAX_MESHES || !g3_meshes[h].n) return luaL_error(L, "draw: bad mesh");
    const G3Mesh *m = &g3_meshes[h];
    float wx = (float)luaL_checknumber(L, 2), wy = (float)luaL_checknumber(L, 3), wz = (float)luaL_checknumber(L, 4);
    float yaw = (float)luaL_optnumber(L, 5, 0), sc = (float)luaL_optnumber(L, 6, 1);
    int tr = (int)luaL_optinteger(L, 7, 255), tg = (int)luaL_optinteger(L, 8, 255), tb = (int)luaL_optinteger(L, 9, 255);
    float lean = (float)luaL_optnumber(L, 10, g3_lean);
    wy -= gnd.k * (wx * wx + wz * wz);   /* world curvature: the character stands on the curved ground (gnd.k = 0 when off) */
    float cl = cosf(lean), sl = sinf(lean);
    float cy_ = cosf(yaw), sy_ = sinf(yaw);
    /* the foot point in camera space is the cache key */
    const float frx = wx - g3_cam.tx, fry = wy - g3_cam.ty, frz = wz - g3_cam.tz;
    const float fex = frx, fey = fry * g3_cam.cp - frz * g3_cam.sp, fez = fry * g3_cam.sp + frz * g3_cam.cp, fd = g3_cam.dist - fez;
    float fsx = 0.0f, fsy = 0.0f;
    G3Cache *hit = NULL, *slot = NULL;
    if (fd >= 8.0f) {
        const float fi = g3_cam.focal / fd; fsx = g3_cam.cx + fex * fi; fsy = g3_cam.cy - fey * fi;
        unsigned oldest = 0xFFFFFFFFu;
        for (int ci = 0; ci < G3_CACHE; ci++) {
            G3Cache *c = &g3_cache[ci];
            if (!c->tri || c->h < 0) { slot = c; oldest = 0; continue; }
            if (c->h == h && c->yaw == yaw && c->sc == sc && c->lean == lean && c->tr == tr && c->tg == tg && c->tb == tb &&
                fabsf(c->ex - fex) < 0.5f && fabsf(c->ey - fey) < 0.5f && fabsf(c->ez - fez) < 0.5f && memcmp(c->cam, &g3_cam, sizeof c->cam) == 0) { hit = c; break; }
            if (c->stamp < oldest) { oldest = c->stamp; slot = c; }
        }
    }
    if (hit) {
        hit->stamp = ++g3_stamp;
        g3_stat_draws++;
        for (int i = 0; i < hit->nd; i++) g3_submit(&hit->tri[i], fsx, fsy);
        g3_stat_tris += (unsigned)hit->nd;
        if (g_prof) g3_ms += (double)(clock() - g3_t0) * 1000.0 / CLOCKS_PER_SEC;
        lua_pushinteger(L, hit->nd);
        return 1;
    }
    const float lx = 0.42f, ly = 0.78f, lz = 0.46f; /* light from upper-right-front */
    /* per-class shade: unit normals of the four axis faces, rotated like the mesh (lean about X, then yaw about Y) */
    float cshade[4];
    {
        static const float cn[4][3] = { { 0, 0, 1 }, { 0, 1, 0 }, { 1, 0, 0 }, { -1, 0, 0 } };
        for (int q = 0; q < 4; q++) {
            float ny1 = cn[q][1] * cl - cn[q][2] * sl, nz1 = cn[q][1] * sl + cn[q][2] * cl;
            float nx2 = cn[q][0] * cy_ + nz1 * sy_, nz2 = -cn[q][0] * sy_ + nz1 * cy_;
            float k = (nx2 * lx + ny1 * ly + nz2 * lz) / lz; if (k > 1.0f) k = 1.0f;
            cshade[q] = 0.55f + (k > 0.0f ? 0.45f * k : 0.0f);
        }
    }
    int nd = 0;
    g3_stat_draws++;
    for (int i = 0; i < m->n && nd < G3_MAX_TRIS_DRAW; i++) {
        float vx[3], vy[3], vz[3], sx[3], sy[3], dep[3];
        int behind = 0;
        for (int k = 0; k < 3; k++) {
            float px = m->pos[i * 9 + k * 3] * sc, py = m->pos[i * 9 + k * 3 + 1] * sc, pz = m->pos[i * 9 + k * 3 + 2] * sc;
            float lyy = py * cl - pz * sl, lzz = py * sl + pz * cl; /* lean about X (feet pivot) */
            float x = px * cy_ + lzz * sy_ + wx, z = -px * sy_ + lzz * cy_ + wz, y = lyy + wy; /* yaw about Y */
            vx[k] = x; vy[k] = y; vz[k] = z;
            float rx = x - g3_cam.tx, ry = y - g3_cam.ty, rz = z - g3_cam.tz;
            float ex = rx, ey = ry * g3_cam.cp - rz * g3_cam.sp, ez = ry * g3_cam.sp + rz * g3_cam.cp;
            float d = g3_cam.dist - ez;
            if (d < 8.0f) { behind = 1; break; }
            dep[k] = d;
            float fi = g3_cam.focal / d;
            sx[k] = g3_cam.cx + ex * fi;
            sy[k] = g3_cam.cy - ey * fi;
        }
        if (behind) continue;
        float area = (sx[1] - sx[0]) * (sy[2] - sy[0]) - (sx[2] - sx[0]) * (sy[1] - sy[0]);
        if (area >= 0.0f) { g3_stat_culled++; continue; } /* back face (screen Y points down, front faces wind CCW in world) */
        float shade;
        int cls = m->cls[i];
        if (cls < 4) shade = cshade[cls];
        else { /* general triangle: flat shade from the world-space normal */
            float ax = vx[1] - vx[0], ay = vy[1] - vy[0], az = vz[1] - vz[0];
            float bx = vx[2] - vx[0], by = vy[2] - vy[0], bz = vz[2] - vz[0];
            float nx = ay * bz - az * by, ny = az * bx - ax * bz, nz = ax * by - ay * bx;
            float nl = sqrtf(nx * nx + ny * ny + nz * nz);
            shade = 0.55f;
            if (nl > 1e-6f) { float k = (nx * lx + ny * ly + nz * lz) / nl / lz; if (k > 1.0f) k = 1.0f; if (k > 0.0f) shade += 0.45f * k; } /* front face = full brightness */
        }
        G3Draw *d = &g3_buf[nd++];
        d->key = (dep[0] + dep[1] + dep[2]) * (1.0f / 3.0f);
        d->tri = i;
        for (int k = 0; k < 3; k++) { d->sx[k] = sx[k]; d->sy[k] = sy[k]; }
        int r = (int)(m->col[i * 3] * shade) * tr / 255, g = (int)(m->col[i * 3 + 1] * shade) * tg / 255, b = (int)(m->col[i * 3 + 2] * shade) * tb / 255;
        d->r = (unsigned char)(r > 255 ? 255 : r); d->g = (unsigned char)(g > 255 ? 255 : g); d->b = (unsigned char)(b > 255 ? 255 : b);
    }
    /* painter's order far-to-near by counting sort over 96 depth buckets (O(n), no comparator calls; ties within a bucket are
       sub-voxel depth differences) */
    if (nd > 1) {
        static G3Draw tmp[G3_MAX_TRIS_DRAW];
        float kmin = g3_buf[0].key, kmax = kmin;
        for (int i = 1; i < nd; i++) { float k = g3_buf[i].key; if (k < kmin) kmin = k; if (k > kmax) kmax = k; }
        float span = kmax - kmin;
        if (span > 1e-4f) {
            enum { NB = 96 };
            int cnt[NB + 1];
            memset(cnt, 0, sizeof cnt);
            float inv = (float)(NB - 1) / span;
            for (int i = 0; i < nd; i++) { int b = (int)((kmax - g3_buf[i].key) * inv); g3_buf[i].tri = b; cnt[b + 1]++; } /* b = 0 for the farthest */
            for (int b = 0; b < NB; b++) cnt[b + 1] += cnt[b];
            for (int i = 0; i < nd; i++) tmp[cnt[g3_buf[i].tri]++] = g3_buf[i];
            memcpy(g3_buf, tmp, (size_t)nd * sizeof(G3Draw));
        }
    }
    for (int i = 0; i < nd; i++) g3_submit(&g3_buf[i], 0.0f, 0.0f);
    if (slot && nd > 0 && fd >= 8.0f) {   /* keep it relative to the foot for the next frame */
        if (slot->cap < nd) { G3Draw *nt = (G3Draw *)realloc(slot->tri, (size_t)nd * sizeof(G3Draw)); if (nt) { slot->tri = nt; slot->cap = nd; } }
        if (slot->cap >= nd && slot->tri) {
            for (int i = 0; i < nd; i++) { G3Draw t = g3_buf[i]; for (int k = 0; k < 3; k++) { t.sx[k] -= fsx; t.sy[k] -= fsy; } slot->tri[i] = t; }
            slot->h = h; slot->yaw = yaw; slot->sc = sc; slot->lean = lean; slot->ex = fex; slot->ey = fey; slot->ez = fez; slot->tr = (unsigned char)tr; slot->tg = (unsigned char)tg; slot->tb = (unsigned char)tb;
            slot->nd = nd; slot->stamp = ++g3_stamp; memcpy(slot->cam, &g3_cam, sizeof slot->cam);
        }
    }
    g3_stat_tris += (unsigned)nd;
    if (g_prof) g3_ms += (double)(clock() - g3_t0) * 1000.0 / CLOCKS_PER_SEC;
    lua_pushinteger(L, nd);
    return 1;
}
/* stats() -> meshBytes, trisDrawn, trisCulled, draws (counters reset on read) */
static int g3_stats(lua_State *L)
{
    lua_pushinteger(L, (lua_Integer)g3_bytes); lua_pushinteger(L, g3_stat_tris); lua_pushinteger(L, g3_stat_culled); lua_pushinteger(L, g3_stat_draws);
    g3_stat_tris = g3_stat_culled = g3_stat_draws = 0;
    lua_pushnumber(L, g3_ms); g3_ms = 0;
    return 5;
}

/* ---- voxel mesh straight from a sprite-sheet frame already in RAM (Img.px, RGBA8888, alpha 0..128) ----
   Extrudes the frame `depth` voxels (1 voxel = 1 Game Boy pixel). Only faces a camera above and in front can see are made
   (front, top, left, right), and the front/top/side faces are greedy-merged, so a 16x16 character is about 60-150 triangles. */
#define VX_MAX 32
#define VX_TRIS 1024
static float vx_pos[VX_TRIS * 9];
static unsigned char vx_col[VX_TRIS * 3], vx_cls[VX_TRIS];
static int vx_cur_cls;
static int vx_n;
static void vx_tri(float ax, float ay, float az, float bx, float by, float bz, float cx, float cy, float cz, const unsigned char *c)
{
    if (vx_n >= VX_TRIS) return;
    float *p = vx_pos + vx_n * 9;
    p[0] = ax; p[1] = ay; p[2] = az; p[3] = bx; p[4] = by; p[5] = bz; p[6] = cx; p[7] = cy; p[8] = cz;
    vx_col[vx_n * 3] = c[0]; vx_col[vx_n * 3 + 1] = c[1]; vx_col[vx_n * 3 + 2] = c[2]; vx_cls[vx_n] = (unsigned char)vx_cur_cls;
    vx_n++;
}
static void vx_quad(float x0, float y0, float z0, float x1, float y1, float z1, float x2, float y2, float z2, float x3, float y3, float z3, const unsigned char *c)
{
    vx_tri(x0, y0, z0, x1, y1, z1, x2, y2, z2, c);
    vx_tri(x0, y0, z0, x2, y2, z2, x3, y3, z3, c);
}
/* sprite_mesh(imageId, qx, qy, qw, qh, depth, flip) -> handle, triangles (or nil, "reason") */
static int g3_sprite_mesh(lua_State *L)
{
    int id = (int)luaL_checkinteger(L, 1);
    int qx = (int)luaL_checkinteger(L, 2), qy = (int)luaL_checkinteger(L, 3), qw = (int)luaL_checkinteger(L, 4), qh = (int)luaL_checkinteger(L, 5);
    int depth = (int)luaL_optinteger(L, 6, 3), flip = lua_toboolean(L, 7);
    if (id < 1 || id > n_imgs || !imgs[id - 1].px) { lua_pushnil(L); lua_pushstring(L, "bad image"); return 2; }
    if (qw < 1 || qh < 1 || qw > VX_MAX || qh > VX_MAX || depth < 1 || depth > 8) { lua_pushnil(L); lua_pushstring(L, "bad size"); return 2; }
    const Img *im = &imgs[id - 1];
    unsigned char solid[VX_MAX][VX_MAX], col[VX_MAX][VX_MAX][3];
    for (int y = 0; y < qh; y++) for (int x = 0; x < qw; x++) {
        int sx = qx + (flip ? qw - 1 - x : x), sy = qy + y;
        solid[y][x] = 0;
        if (sx < 0 || sy < 0 || sx >= im->pw || sy >= im->ph) continue;
        const unsigned char *p = (const unsigned char *)&im->px[sy * im->pw + sx];
        if (p[3] >= 64) { solid[y][x] = 1; col[y][x][0] = p[0]; col[y][x][1] = p[1]; col[y][x][2] = p[2]; }
    }
    vx_n = 0;
    float zf = depth * 0.5f, zb = -depth * 0.5f, hx = qw * 0.5f;
    unsigned char used[VX_MAX][VX_MAX];
    /* front: greedy rectangles of one colour */
    memset(used, 0, sizeof used);
    for (int y = 0; y < qh; y++) for (int x = 0; x < qw; x++) {
        if (!solid[y][x] || used[y][x]) continue;
        const unsigned char *c = col[y][x];
        int x1 = x;
        while (x1 + 1 < qw && solid[y][x1 + 1] && !used[y][x1 + 1] && !memcmp(col[y][x1 + 1], c, 3)) x1++;
        int y1 = y;
        for (;;) {
            if (y1 + 1 >= qh) break;
            int ok = 1;
            for (int xx = x; xx <= x1; xx++) if (!solid[y1 + 1][xx] || used[y1 + 1][xx] || memcmp(col[y1 + 1][xx], c, 3)) { ok = 0; break; }
            if (!ok) break;
            y1++;
        }
        for (int yy = y; yy <= y1; yy++) for (int xx = x; xx <= x1; xx++) used[yy][xx] = 1;
        float X0 = x - hx, X1 = x1 + 1 - hx, Yt = (float)(qh - y), Yb = (float)(qh - 1 - y1);
        vx_cur_cls = 0; vx_quad(X0, Yb, zf, X1, Yb, zf, X1, Yt, zf, X0, Yt, zf, c);
    }
    /* top: horizontal runs of same colour whose upper neighbour is empty */
    memset(used, 0, sizeof used);
    for (int y = 0; y < qh; y++) for (int x = 0; x < qw; x++) {
        if (!solid[y][x] || used[y][x] || (y > 0 && solid[y - 1][x])) continue;
        const unsigned char *c = col[y][x];
        int x1 = x;
        while (x1 + 1 < qw && solid[y][x1 + 1] && !used[y][x1 + 1] && !(y > 0 && solid[y - 1][x1 + 1]) && !memcmp(col[y][x1 + 1], c, 3)) x1++;
        for (int xx = x; xx <= x1; xx++) used[y][xx] = 1;
        float X0 = x - hx, X1 = x1 + 1 - hx, Yt = (float)(qh - y);
        vx_cur_cls = 1; vx_quad(X0, Yt, zf, X1, Yt, zf, X1, Yt, zb, X0, Yt, zb, c);
    }
    /* right (+x) and left (-x) sides: vertical runs of same colour whose side neighbour is empty */
    for (int side = 0; side < 2; side++) {
        memset(used, 0, sizeof used);
        for (int x = 0; x < qw; x++) for (int y = 0; y < qh; y++) {
            int nx = side ? x - 1 : x + 1;
            if (!solid[y][x] || used[y][x] || (nx >= 0 && nx < qw && solid[y][nx])) continue;
            const unsigned char *c = col[y][x];
            int y1 = y;
            while (y1 + 1 < qh && solid[y1 + 1][x] && !used[y1 + 1][x] && !(nx >= 0 && nx < qw && solid[y1 + 1][nx]) && !memcmp(col[y1 + 1][x], c, 3)) y1++;
            for (int yy = y; yy <= y1; yy++) used[yy][x] = 1;
            float Yt = (float)(qh - y), Yb = (float)(qh - 1 - y1);
            if (!side) { float X = x + 1 - hx; vx_cur_cls = 2; vx_quad(X, Yb, zf, X, Yb, zb, X, Yt, zb, X, Yt, zf, c); }
            else { float X = x - hx; vx_cur_cls = 3; vx_quad(X, Yb, zb, X, Yb, zf, X, Yt, zf, X, Yt, zb, c); }
        }
    }
    if (vx_n == 0) { lua_pushnil(L); lua_pushstring(L, "empty"); return 2; }
    int h = g3_register(vx_pos, vx_col, vx_cls, vx_n);
    if (h < 0) { lua_pushnil(L); lua_pushstring(L, "mesh slots or memory exhausted"); return 2; }
    lua_pushinteger(L, h + 1); lua_pushinteger(L, vx_n);
    return 2;
}
/* camera_tilt(angle_rad, wvw, wvh[, focal]): the engine's TILT ground camera (src/render/Tilt.lua) expressed as an orbit camera:
   elevation = 90deg - tilt angle, distance = focal length = focal*wvh, looking at the canvas centre, which sits at screen (80,72).
   World coords are then canvas-pixel offsets from the canvas centre (x right, z south, y up). */
static int g3_camera_tilt(lua_State *L)
{
    float a = (float)luaL_checknumber(L, 1), wvh = (float)luaL_checknumber(L, 3), f = (float)luaL_optnumber(L, 4, 1.0);
    float e = 1.5707963f - a, d = f * wvh;
    g3_cam.cp = cosf(e); g3_cam.sp = sinf(e); g3_cam.dist = d; g3_cam.focal = d;
    g3_cam.cx = LOGICAL_W * 0.5f; g3_cam.cy = LOGICAL_H * 0.5f; g3_cam.tx = g3_cam.ty = g3_cam.tz = 0;
    g3_lean = -e; /* characters face the camera: sprite normal = camera direction */
    return 0;
}
static const luaL_Reg gfx3d_fns[] = {
    {"sprite_mesh", g3_sprite_mesh}, {"camera_tilt", g3_camera_tilt},
    {"mesh_new", g3_mesh_new}, {"mesh_free", g3_mesh_free}, {"camera", g3_camera}, {"draw", g3_draw}, {"stats", g3_stats}, {NULL, NULL}};
