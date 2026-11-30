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

