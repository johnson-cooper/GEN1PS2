/* drawbatch(imgid, arr, n, offX, offY, scaleX, scaleY, r,g,b,a)
 * arr: flat Lua array, 8 numbers per sprite: qx,qy,qw,qh, x,y, ssx,ssy (x,y already include the origin).
 * Destination (logical units): X = offX + x*scaleX, W = qw*ssx*scaleX (same for Y). Off-screen sprites are culled. */
static int g_drawbatch(lua_State *L)
{
    int id = (int)luaL_checkinteger(L, 1);
    if (id < 1 || id > n_imgs) return luaL_error(L, "bad image id %d", id);
    luaL_checktype(L, 2, LUA_TTABLE);
    int n = (int)luaL_checkinteger(L, 3);
    float offX = (float)luaL_checknumber(L, 4), offY = (float)luaL_checknumber(L, 5);
    float scX = (float)luaL_checknumber(L, 6), scY = (float)luaL_checknumber(L, 7);
    int r = (int)luaL_optinteger(L, 8, 255) * 128 / 255, g = (int)luaL_optinteger(L, 9, 255) * 128 / 255;
    int b = (int)luaL_optinteger(L, 10, 255) * 128 / 255, a = (int)luaL_optinteger(L, 11, 255) * 128 / 255;
    if (n <= 0 || a <= 0) return 0;
    Img *im = &imgs[id - 1];
    GSTEXTURE t;
    if (!ensure_resident(im, &t)) return 0;
    u64 color = GS_SETREG_RGBAQ(r, g, b, a, 0x00);
    float s = (float)vp_scale;
    gs->PrimAlphaEnable = GS_SETTING_ON;
    for (int k = 0; k < n; k++) {
        float v[8];
        int base = k * 8;
        for (int j = 0; j < 8; j++) {
            lua_rawgeti(L, 2, base + j + 1);
            v[j] = (float)lua_tonumber(L, -1);
            lua_pop(L, 1);
        }
        float qx = v[0], qy = v[1], qw = v[2], qh = v[3];
        float dx = offX + v[4] * scX, dy = offY + v[5] * scY;
        float dw = qw * v[6] * scX, dh = qh * v[7] * scY;
        float x1 = dx, x2 = dx + dw, y1 = dy, y2 = dy + dh;
        float u1 = qx, u2 = qx + qw, v1 = qy, v2 = qy + qh;
        if (x2 < x1) { float tmp = x1; x1 = x2; x2 = tmp; tmp = u1; u1 = u2; u2 = tmp; }
        if (y2 < y1) { float tmp = y1; y1 = y2; y2 = tmp; tmp = v1; v1 = v2; v2 = tmp; }
        if (x2 <= 0.0f || y2 <= 0.0f || x1 >= LOGICAL_W || y1 >= LOGICAL_H) continue; /* cull */
        gsKit_prim_sprite_texture(gs, &t, vp_ox + x1 * s, vp_oy + y1 * s, u1, v1,
                                  vp_ox + x2 * s, vp_oy + y2 * s, u2, v2, 1, color);
    }
    gs->PrimAlphaEnable = GS_SETTING_OFF;
    return 0;
}

