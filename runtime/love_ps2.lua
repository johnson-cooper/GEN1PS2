-- PS2 love.graphics layer (stage 1), layered on upstream's headless love stub.
-- Draws to the GS through the native `ps2.gfx` table. Supported: images, quads, sprite batches,
-- translate/scale transforms (no rotation), filled rectangles, scissor. Canvases are NOT
-- implemented: setCanvas is ignored and canvas draws are skipped, so layered compositing is wrong.
-- Shaders are ignored. Based on the Pokemon Gen 1 Recompilation Project by BOIS CLUB GAMES, LLC.
local M = { windowSkip = true } -- skip window-space (no canvas bound) draws: presentation fills/blits of canvases

function M.install(love, imageRoot)
  local function physpath(p)
    local fp = love.filesystem and love.filesystem.__physical
    return fp and fp(p) or (imageRoot .. p)
  end
  local G = love.graphics
  local gfx = ps2.gfx
  -- love.timer: the headless stub returns 0 forever, so anything timed with love.timer.getTime() never advanced (the Wild QOL area
  -- banner never expired and was drawn off-screen every frame: 3 ms). Real wall time, small numbers (Lua floats are 32-bit here).
  do
    local clock, t0 = os.clock, os.clock()
    local last = t0
    love.timer = love.timer or {}
    love.timer.getTime = function() return clock() - t0 end
    love.timer.getDelta = function() local n = clock(); local d = n - last; last = n; return d end -- time since the previous call (nothing calls step() on this port)
    love.timer.step = function() local n = clock(); local d = n - last; last = n; return d end
    love.timer.getFPS = function() return 60 end
    love.timer.sleep = function() end
  end
  local floor = math.floor
  local warned = {}
  local function warn(key, msg)
    if not warned[key] then warned[key] = true; ps2.log("love_ps2: " .. msg) end
  end

  -- ---- transform state (translate + scale only) ----
  local tx, ty, sx, sy = 0, 0, 1, 1
  local tstack = {}
  local stub_push, stub_pop = G.push, G.pop
  G.push = function(...) tstack[#tstack + 1] = { tx, ty, sx, sy }; return stub_push(...) end
  G.pop = function(...)
    local t = tstack[#tstack]
    if t then tstack[#tstack] = nil; tx, ty, sx, sy = t[1], t[2], t[3], t[4] end
    return stub_pop(...)
  end
  G.origin = function() tx, ty, sx, sy = 0, 0, 1, 1 end
  G.translate = function(x, y) tx = tx + x * sx; ty = ty + y * sy end
  G.scale = function(x, y) sx = sx * x; sy = sy * (y or x) end
  G.rotate = function(a) if a ~= 0 then warn("rotate", "rotate() ignored") end end

  -- ---- quads ----
  local Quad = {}
  Quad.__index = Quad
  function Quad:setViewport(x, y, w, h, sw, sh)
    self.x, self.y, self.w, self.h = x, y, w, h
    if sw then self.sw, self.sh = sw, sh end
  end
  function Quad:getViewport() return self.x, self.y, self.w, self.h end
  function Quad:getTextureDimensions() return self.sw, self.sh end
  function Quad:type() return "Quad" end
  function Quad:typeOf(t) return t == "Quad" or t == "Object" end
  G.newQuad = function(x, y, w, h, sw, sh)
    if type(sw) == "table" and sw.getDimensions then sw, sh = sw:getDimensions() end
    return setmetatable({ x = x, y = y, w = w, h = h, sw = sw, sh = sh }, Quad)
  end

  -- ---- images ----
  local cache = {}
  local Image = {}
  Image.__index = Image
  function Image:getDimensions() return self.w, self.h end
  function Image:getWidth() return self.w end
  function Image:getHeight() return self.h end
  function Image:getPixelWidth() return self.w end
  function Image:getPixelHeight() return self.h end
  function Image:setFilter(a, b) self.minFilter, self.magFilter = a, b end
  function Image:getFilter() return self.minFilter or "nearest", self.magFilter or "nearest" end
  function Image:release() end
  function Image:type() return "Image" end
  function Image:typeOf(t) return t == "Image" or t == "Texture" or t == "Drawable" end
  function Image:setWrap() end

  -- ---- ImageData (native RGBA8 buffers; pixel values exposed as 0..1 floats like LOVE 11) ----
  local img = ps2.img
  local ImageData = {}
  ImageData.__index = ImageData
  ImageData.__gc = function(self) if self._h then img.free(self._h); self._h = nil end end
  local function wrap(h, w, hh) return setmetatable({ _h = h, w = w, ht = hh }, ImageData) end
  function ImageData:getWidth() return self.w end
  function ImageData:getHeight() return self.ht end
  function ImageData:getDimensions() return self.w, self.ht end
  function ImageData:getPixel(x, y)
    local r, g, b, a = img.get(self._h, x, y)
    return r / 255, g / 255, b / 255, a / 255
  end
  local function to255(v) v = floor((v or 0) * 255 + 0.5); return v < 0 and 0 or v > 255 and 255 or v end
  function ImageData:setPixel(x, y, r, g, b, a)
    if type(r) == "table" then r, g, b, a = r[1], r[2], r[3], r[4] end
    img.set(self._h, x, y, to255(r), to255(g), to255(b), to255(a == nil and 1 or a))
  end
  function ImageData:mapPixel(fn, x, y, w, h)
    img.map(self._h, fn, x or 0, y or 0, w or self.w, h or self.ht)
  end
  function ImageData:paste(src, dx, dy, sx, sy, sw, sh)
    img.paste(self._h, src._h, dx, dy, sx or 0, sy or 0, sw or src.w, sh or src.ht)
  end
  function ImageData:clone() return wrap(img.clone(self._h), self.w, self.ht) end
  function ImageData:release() ImageData.__gc(self) end
  function ImageData:type() return "ImageData" end
  function ImageData:typeOf(t) return t == "ImageData" or t == "Data" or t == "Object" end
  function ImageData:getString() return "" end
  function ImageData:encode() return { getString = function() return "" end } end

  love.image = love.image or {}
  love.image.newImageData = function(a, b)
    if type(a) == "number" then
      local h = img.new(a, b)
      return wrap(h, a, b)
    end
    local path = a
    if type(a) == "table" then path = a.path or a.name end
    if type(path) == "string" then
      local h, w, hh = img.load(physpath(path))
      if h then return wrap(h, w, hh) end
      warn("idata:" .. path, "ImageData load failed: " .. path .. " (" .. tostring(w) .. ")")
      -- LÖVE throws for a missing file; mods probe candidate files with pcall and rely on it (a blank image
      -- here would count as a hit and end their fallback chain, e.g. Gen1Arena's wild_/static_ -> plain backdrop)
      if path:sub(1, 5) == "mods/" then error("Could not open file " .. path .. ". Does not exist.", 2) end
    else
      warn("idata:src", "newImageData(unsupported source) -> blank 8x8")
    end
    return wrap(img.new(8, 8), 8, 8)
  end

  love.__ps2_wrap_image = function(id, w, h) return setmetatable({ id = id, w = w, h = h }, Image) end -- an Image around a native image id (border fill)
  local stub_newImage = G.newImage
  G.newImage = function(src, ...)
    if type(src) == "table" and src._h then
      local id, w, h = img.toimage(src._h)
      if not id then warn("img:data", "ImageData -> image failed: " .. tostring(w)) end
      return setmetatable({ id = id, w = src.w, h = src.ht }, Image)
    end
    if type(src) == "string" then
      local c = cache[src]
      if not c then
        local id, w, h = gfx.loadimage(physpath(src))
        if not id then
          warn("img:" .. src, "image load failed: " .. src .. " (" .. tostring(w) .. ")")
          -- LÖVE throws on a missing file; mods probe optional art (CustomArt overrides) with pcall and rely on it
          if src:sub(1, 5) == "mods/" then error("Could not open file " .. src .. ". Does not exist.", 2) end
          c = { id = nil, w = 8, h = 8 }
        else
          c = { id = id, w = w, h = h }
        end
        cache[src] = c
      end
      return setmetatable({ id = c.id, w = c.w, h = c.h, path = src }, Image)
    end
    -- ImageData / FileData sources: no native pixel path yet
    local o = stub_newImage(src, ...)
    warn("img:data", "newImage(non-path source) has no pixels")
    return setmetatable({ w = o.w or 8, h = o.h or 8 }, Image)
  end

  local function resolve(x, y, w, h)
    return tx + x * sx, ty + y * sy, w * sx, h * sy
  end

  local counts = { img = 0, noid = 0, rect = 0, canvas = 0, batch = 0 }
  M.counts = counts
  local function draw_image(img, qx, qy, qw, qh, x, y, r, isx, isy, ox, oy, cr, cg, cb, ca)
    if not img.id then counts.noid = counts.noid + 1; return end
    if M.windowSkip and G.getCanvas() == nil then counts.win = (counts.win or 0) + 1; return end
    counts.img = counts.img + 1
    if M.trace and M.trace > 0 then
      M.trace = M.trace - 1
      ps2.log(string.format('draw %s q=%d,%d,%d,%d at %.1f,%.1f s=%.2f,%.2f col=%d,%d,%d,%d tx=%.1f,%.1f', tostring(img.path), qx, qy, qw, qh, x, y, isx, isy, cr, cg, cb, ca, tx, ty))
    end
    ox, oy = ox or 0, oy or 0
    local dx, dy, dw, dh = resolve(x - ox * isx, y - oy * isy, qw * isx, qh * isy)
    gfx.image(img.id, qx, qy, qw, qh, dx, dy, dw, dh, cr, cg, cb, ca)
  end

  local function color255()
    local r, g, b, a = G.getColor()
    local function c(v) v = v or 1; if v > 1 then v = 1 elseif v < 0 then v = 0 end; return floor(v * 255 + 0.5) end
    return c(r), c(g), c(b), c(a)
  end

  -- ---- sprite batches ----
  G.newSpriteBatch = function(image, size)
    local batch = { image = image, sprites = {} }
    function batch:add(quad, x, y, r, bsx, bsy, ox, oy)
      -- add(x, y, ...) without a quad is also valid in LOVE
      if type(quad) == "number" then
        quad, x, y, r, bsx, bsy, ox, oy = nil, quad, x, y, r, bsx, bsy
      end
      local n = #self.sprites + 1
      self.sprites[n] = { quad, x, y, r or 0, bsx or 1, bsy or bsx or 1, ox or 0, oy or 0 }
      return n
    end
    function batch:set(id, quad, x, y, r, bsx, bsy, ox, oy)
      self.sprites[id] = { quad, x, y, r or 0, bsx or 1, bsy or bsx or 1, ox or 0, oy or 0 }
    end
    function batch:clear() self.sprites = {} end
    function batch:setTexture(tex) self.image = tex end
    function batch:getTexture() return self.image end
    function batch:getCount() return #self.sprites end
    function batch:setColor() end
    function batch:flush() end
    function batch:type() return "SpriteBatch" end
    function batch:typeOf(t) return t == "SpriteBatch" or t == "Drawable" end
    return batch
  end

  -- ---- draw ----
  local stub_draw = G.draw
  G.draw = function(d, a, b, c, d2, e, f, g, h, i)
    if type(d) ~= "table" then return end
    local cr, cg, cb, ca = color255()
    if d.sprites then
      local img = d.image
      if not (img and img.id) then return end
      -- draw(batch, x, y, r, sx, sy): only translation + uniform scale are honoured
      local bx, by, bsx, bsy = a or 0, b or 0, d2 or 1, e or d2 or 1
      for k = 1, #d.sprites do
        local s = d.sprites[k]
        local q = s[1]
        local qx, qy, qw, qh
        if q then qx, qy, qw, qh = q.x, q.y, q.w, q.h else qx, qy, qw, qh = 0, 0, img.w, img.h end
        draw_image(img, qx, qy, qw, qh, bx + s[2] * bsx, by + s[3] * bsy, s[4],
                   s[5] * bsx, s[6] * bsy, s[7], s[8], cr, cg, cb, ca)
      end
      return
    end
    if not d.id then
      if d.w and not d.path then counts.canvas = counts.canvas + 1 end
      return
    end
    local x, y, r, isx, isy, ox, oy
    if type(a) == "table" then
      -- draw(img, quad, x, y, r, sx, sy, ox, oy)
      x, y, r, isx, isy, ox, oy = b, c, d2, e, f, g, h
      draw_image(d, a.x, a.y, a.w, a.h, x or 0, y or 0, r, isx or 1, isy or isx or 1, ox, oy, cr, cg, cb, ca)
    else
      x, y, r, isx, isy, ox, oy = a, b, c, d2, e, f, g
      draw_image(d, 0, 0, d.w, d.h, x or 0, y or 0, r, isx or 1, isy or isx or 1, ox, oy, cr, cg, cb, ca)
    end
  end

  G.rectangle = function(mode, x, y, w, h)
    if mode ~= "fill" then return end
    local cr, cg, cb, ca = color255()
    if M.windowSkip and G.getCanvas() == nil then counts.win = (counts.win or 0) + 1; return end
    counts.rect = counts.rect + 1
    if M.trace and M.trace > 0 then ps2.log(string.format('rect %s %.1f,%.1f,%.1f,%.1f col=%d,%d,%d,%d', mode, x, y, w, h, cr, cg, cb, ca)) end
    local dx, dy, dw, dh = resolve(x, y, w, h)
    gfx.rect(dx, dy, dw, dh, cr, cg, cb, ca)
  end

  local base_blend, base_shader = G.setBlendMode, G.setShader
  G.setBlendMode = function(m, a) if M.trace and M.trace > 0 then ps2.log("blend " .. tostring(m) .. " " .. tostring(a)) end return base_blend(m, a) end
  G.setShader = function(sh) if M.trace and M.trace > 0 then ps2.log("shader " .. tostring(sh)) end return base_shader(sh) end
  M.scissorLog = 20
  G.setScissor = function(x, y, w, h)
    if M.scissorLog > 0 and x ~= nil then M.scissorLog = M.scissorLog - 1; ps2.log(string.format('scissor %s,%s,%s,%s', tostring(x), tostring(y), tostring(w), tostring(h))) end
    -- window-space scissors from the desktop renderer are not meaningful in the 160x144 logical space yet
    gfx.scissor()
  end
  G.intersectScissor = G.setScissor

  -- Real clears only happen with no canvas bound; frame start is cleared by the bootstrap.
  local stub_clear = G.clear
  G.clear = function(...)
    if M.trace and M.trace > 0 then ps2.log('clear ' .. table.concat({ tostring((...)), tostring(select(2, ...)), tostring(select(3, ...)), tostring(select(4, ...)) }, ',')) end
    return stub_clear(...)
  end

  -- ---- optimized hot path (overrides the generic versions above) ----
  -- Colour is cached as 0..255 ints on setColor, canvas state is tracked locally, and draw()
  -- computes final coordinates inline: this path runs ~260 times per overworld frame.
  local cr, cg, cb, ca = 255, 255, 255, 255
  local function c255(v)
    if v == nil then return 255 end
    v = floor(v * 255 + 0.5)
    if v < 0 then return 0 elseif v > 255 then return 255 end
    return v
  end
  G.setColor = function(r, g, b, a)
    if type(r) == "table" then r, g, b, a = r[1], r[2], r[3], r[4] end
    cr, cg, cb, ca = c255(r), c255(g), c255(b), c255(a)
  end
  G.getColor = function() return cr / 255, cg / 255, cb / 255, ca / 255 end

  local curCanvas = nil
  local base_setCanvas = G.setCanvas
  G.setCanvas = function(c, ...)
    curCanvas = c
    if love.__ps2_canvas_hook then love.__ps2_canvas_hook(c) end -- bootstrap: engine TILT ground projection on/off
    return base_setCanvas(c, ...)
  end

  local colstack = {}
  local base_push, base_pop = G.push, G.pop
  G.push = function(what)
    base_push(what)
    colstack[#tstack] = (what == "all") and { cr, cg, cb, ca } or false
  end
  G.pop = function(...)
    local depth = #tstack
    local saved = colstack[depth]
    colstack[depth] = nil
    base_pop(...)
    if saved then cr, cg, cb, ca = saved[1], saved[2], saved[3], saved[4] end
    curCanvas = G.getCanvas()
  end

  local image = gfx.image
  local drawbatch = gfx.drawbatch

  -- ---- SGB/GBC zone colourization (draw-time substitute for the engine's shade-remap shader pass) ----
  -- The engine draws grey art into a canvas and then re-draws the canvas once per palette zone through a
  -- shade-remap shader. Canvases and shaders do not exist here, so the zone list the engine hands to
  -- Renderer:endFrame is remembered (applies from the next frame) and each grey image/rectangle drawn
  -- afterwards is recoloured with the palette of the zone containing its centre. Art that already holds
  -- real colours is left alone.
  local zones = nil
  local variants = {}
  local function zkey(pal) local t = {} for i = 1, 4 do t[i] = pal[i][1] .. "," .. pal[i][2] .. "," .. pal[i][3] end return table.concat(t, ";") end
  function M.setZones(list)
    if type(list) ~= "table" or not list[1] then zones = nil; return end
    local prev = zones
    local out = {}
    for i, z in ipairs(list) do
      local x1, y1, x2, y2 = z.x, z.y, z.x + z.w, z.y + z.h
      local c = z.colors
      local pe = prev and prev[i]
      local same = false
      if pe and pe.x1 == x1 and pe.y1 == y1 and pe.x2 == x2 and pe.y2 == y2 then
        if not c then same = (pe.flat == nil)
        elseif pe.flat then
          same = true
          local f = pe.flat
          for ci = 1, 4 do
            local col = c[ci] or c[1]
            for k = 1, 3 do if f[(ci - 1) * 3 + k] ~= floor((col[k] or 0) + 0.5) then same = false; break end end
            if not same then break end
          end
        end
      end
      if same then out[i] = pe -- unchanged zone: keep the entry (and its variant key), no per-frame allocation
      else
        local e = { x1 = x1, y1 = y1, x2 = x2, y2 = y2, pal = false }
        if c then
          local flat = {}
          for ci = 1, 4 do
            local col = c[ci] or c[1]
            for k = 1, 3 do flat[#flat + 1] = floor((col[k] or 0) + 0.5) end
          end
          e.flat = flat
          e.pal = { { flat[1], flat[2], flat[3] }, { flat[4], flat[5], flat[6] }, { flat[7], flat[8], flat[9] }, { flat[10], flat[11], flat[12] } }
          e.key = zkey(e.pal)
        end
        out[i] = e
      end
    end
    zones = out
  end
  local function zone_at(cx, cy)
    local zs = zones
    for i = #zs, 1, -1 do
      local z = zs[i]
      if cx >= z.x1 and cx < z.x2 and cy >= z.y1 and cy < z.y2 then return z end
    end
  end
  local unpack = table.unpack
  local function zone_variant(id, z)
    if not z.pal then return id end
    local v = variants[id]
    if not v then v = {}; variants[id] = v end
    local r = v[z.key]
    if r == nil then local tr0 = os.clock(); r = img.remap(id, unpack(z.flat)) or false; v[z.key] = r; if PS2_SPIKES and (PS2_FRAME or 0) > 600 then ps2.log(string.format("REMAP img=%s key=%s %.1f ms", tostring(id), tostring(z.key), (os.clock() - tr0) * 1000)) end end
    return r or id
  end
  local SHADE = { [255] = 1, [170] = 2, [85] = 3, [0] = 4 }
  local n_img, n_batch, n_batchspr, n_rect, n_skip, n_canvasdraw = 0, 0, 0, 0, 0, 0
  love.__ps2_counts = function() local r = { n_img, n_batch, n_batchspr, n_rect, n_skip, n_canvasdraw }; n_img, n_batch, n_batchspr, n_rect, n_skip, n_canvasdraw = 0, 0, 0, 0, 0, 0; return r end
  -- ---- 3D characters (tilt mode): a 16x16 character frame drawn inside the engine's billboard pass becomes an extruded voxel mesh ----
  local g3 = ps2.gfx3d
  local vmeshes, vcount = {}, 0
  M.voxel_depth = 3
  function M.voxel_draw(id, qx, qy, flip, bb)
    local key = (((id * 1024 + qx) * 4096 + qy) * 2 + (flip and 1 or 0)) * 8 + M.voxel_depth
    local h = vmeshes[key]
    if h == nil then
      if vcount >= 150 then -- bounded cache: drop everything and rebuild on demand
        for _, m in pairs(vmeshes) do if m then g3.mesh_free(m) end end
        vmeshes, vcount = {}, 0
      end
      local why, ntri
      h, ntri = g3.sprite_mesh(id, qx, qy, 16, 16, M.voxel_depth, flip)
      if not h then why = ntri end
      M.vdbg = (M.vdbg or 0) + 1; if M.vdbg <= 8 or (PS2_SPIKES and (PS2_FRAME or 0) > 600) then ps2.log(string.format("voxel mesh id=%s q=%d,%d flip=%s -> %s (%s)", tostring(id), qx, qy, tostring(flip), tostring(h), tostring(why or ntri))) end
      h = h or false
      vmeshes[key] = h; vcount = vcount + 1
    end
    if not h then return false end
    g3.draw(h, bb.fx - bb.vw * 0.5, 0, bb.fy - bb.vh * 0.5, 0, 1)
    return true
  end
  function M.voxel_stats() return vcount end

  local draw_impl
  draw_impl = function(d, a, b, c, d2, e, f, g, h)
    local id = d.id
    if id then
      n_img = n_img + 1
      local qx, qy, qw, qh, x, y, isx, isy, ox, oy
      if type(a) == "table" then
        qx, qy, qw, qh = a.x, a.y, a.w, a.h
        x, y, isx, isy, ox, oy = b, c, e, f, g, h
      else
        qx, qy, qw, qh = 0, 0, d.w, d.h
        x, y, isx, isy, ox, oy = a, b, d2, e, f, g
      end
      x = x or 0; y = y or 0; isx = isx or 1; isy = isy or isx; ox = ox or 0; oy = oy or 0
      local dx, dy, dw, dh = tx + (x - ox * isx) * sx, ty + (y - oy * isy) * sy, qw * isx * sx, qh * isy * sy
      if zones then
        local z = zone_at(dx + dw * 0.5, dy + dh * 0.5)
        if z then id = zone_variant(id, z) end
      end
      local bb = M.billboard
      if bb and qw == 16 and qh == 16 and d.w == 16 and M.voxel_draw(id, qx, qy, dw < 0, bb) then return end
      image(id, qx, qy, qw, qh, dx, dy, dw, dh, cr, cg, cb, ca)
      return
    end
    local hb = d._b
    if hb then
      local bimg = d.image
      local iid = bimg and bimg.id
      if not iid then return end
      n_batch = n_batch + 1
      local bx, by, bsx = a or 0, b or 0, d2 or 1
      local bsy = e or bsx
      if stg then local tdb = os.clock(); drawbatch(iid, hb, tx + bx * sx, ty + by * sy, bsx * sx, bsy * sy, cr, cg, cb, ca, d.elev or 0); local k = "db:" .. tostring(iid) .. (d.elev and d.elev ~= 0 and "e" or ""); stg[k] = (stg[k] or 0) + (os.clock() - tdb) * 1000
      else drawbatch(iid, hb, tx + bx * sx, ty + by * sy, bsx * sx, bsy * sy, cr, cg, cb, ca, d.elev or 0) end
    end
  end
  -- Window-space draws (no canvas bound). Before the frame's first canvas blit they are the desktop
  -- presentation's black letterbox fill and are skipped; after it they are overlays (screen fades,
  -- battle/door transitions) and are drawn, rescaled from window units (640x576) to the 160x144 view.
  local blitted = false
  local n_overlay = 0
  love.__ps2_beginframe = function() blitted = false end
  love.__ps2_overlays = function() local n = n_overlay; n_overlay = 0; return n end
  local function window_call(fn, ...)
    local ww, wh = G.getDimensions()
    local kx, ky = 160 / ww, 144 / wh
    local osx, osy, otx, oty = sx, sy, tx, ty
    sx, sy, tx, ty = sx * kx, sy * ky, tx * kx, ty * ky
    n_overlay = n_overlay + 1
    local ok, err = pcall(fn, ...)
    sx, sy, tx, ty = osx, osy, otx, oty
    if not ok then error(err, 0) end
  end
  G.draw = function(d, a, b, c, d2, e, f, g, h)
    if curCanvas == nil and M.windowSkip then
      if d.id == nil and d._b == nil then blitted = true; n_skip = n_skip + 1; return end -- canvas blit
      if not blitted then n_skip = n_skip + 1; return end
      return window_call(draw_impl, d, a, b, c, d2, e, f, g, h)
    end
    return draw_impl(d, a, b, c, d2, e, f, g, h)
  end

  -- sprite batch: stored natively (8 floats per sprite: qx,qy,qw,qh, x,y, scaleX,scaleY with the origin
  -- folded into x,y); the native drawbatch culls off-screen sprites and emits the rest.
  local bnew, bset, bclear, bfree, bcount = gfx.bnew, gfx.bset, gfx.bclear, gfx.bfree, gfx.bcount
  local Batch = {}
  Batch.__index = Batch
  Batch.__gc = function(self)
    -- An invalidated map can outlive its cache entry. Its window batch
    -- owns the elevation until rebuild/release clears this field.
    if self.elev then gfx.elev_free(self.elev); self.elev = nil end
    if self._b then bfree(self._b); self._b = nil end
  end
  local function put(self, idx, quad, x, y, r, bsx, bsy, ox, oy)
    bsx = bsx or 1; bsy = bsy or bsx; ox = ox or 0; oy = oy or 0
    local qx, qy, qw, qh
    if quad then qx, qy, qw, qh = quad.x, quad.y, quad.w, quad.h
    else local im = self.image; qx, qy, qw, qh = 0, 0, im and im.w or 0, im and im.h or 0 end
    return bset(self._b, idx, qx, qy, qw, qh, x - ox * bsx, y - oy * bsy, bsx, bsy)
  end
  function Batch:add(quad, x, y, r, bsx, bsy, ox, oy)
    if type(quad) == "number" then quad, x, y, r, bsx, bsy, ox, oy = nil, quad, x, y, r, bsx, bsy end
    return put(self, 0, quad, x, y, r, bsx, bsy, ox, oy)
  end
  function Batch:set(id, quad, x, y, r, bsx, bsy, ox, oy)
    if type(quad) == "number" then quad, x, y, r, bsx, bsy, ox, oy = nil, quad, x, y, r, bsx, bsy end
    put(self, id, quad, x, y, r, bsx, bsy, ox, oy)
  end
  function Batch:clear() bclear(self._b) end
  function Batch:setTexture(tex) self.image = tex end
  function Batch:getTexture() return self.image end
  function Batch:getCount() return bcount(self._b) end
  function Batch:setColor() end
  function Batch:flush() end
  function Batch:release() Batch.__gc(self) end
  function Batch:type() return "SpriteBatch" end
  function Batch:typeOf(t) return t == "SpriteBatch" or t == "Drawable" end
  G.newSpriteBatch = function(image, size)
    return setmetatable({ image = image, _b = bnew() }, Batch)
  end

  local rect = gfx.rect
  local rect_impl
  rect_impl = function(mode, x, y, w, h)
    if mode ~= "fill" then return end
    n_rect = n_rect + 1
    local dx, dy, dw, dh = tx + x * sx, ty + y * sy, w * sx, h * sy
    if zones and cr == cg and cg == cb then
      local sh = SHADE[cr]
      if sh then
        local z = zone_at(dx + dw * 0.5, dy + dh * 0.5)
        if z and z.pal then local c = z.pal[sh]; rect(dx, dy, dw, dh, c[1], c[2], c[3], ca); return end
      end
    end
    rect(dx, dy, dw, dh, cr, cg, cb, ca)
  end
  -- blend mode: the GS path only does straight alpha. A "replace" rect with alpha 0 is a transparency punch
  -- (Gen1Arena clears the engine's paper so its backdrop shows through); with no canvas to punch it must not paint.
  local blendMode = "alpha"
  local setBlend = G.setBlendMode
  G.setBlendMode = function(m, a) blendMode = m or "alpha"; return setBlend(m, a) end
  G.getBlendMode = function() return blendMode, "alphamultiply" end
  local rect_plain = rect_impl
  rect_impl = function(mode, x, y, w, h)
    if blendMode == "replace" and ca == 0 then M.punches = (M.punches or 0) + 1; return end
    return rect_plain(mode, x, y, w, h)
  end
  G.rectangle = function(mode, x, y, w, h)
    if curCanvas == nil and M.windowSkip then
      if not blitted then return end
      return window_call(rect_impl, mode, x, y, w, h)
    end
    return rect_impl(mode, x, y, w, h)
  end
  local scissor = gfx.scissor
  G.setScissor = function() scissor() end
  G.intersectScissor = G.setScissor

  -- love.event: only quit/push/pump are referenced on the Red path; quit is logged, not acted on
  love.event = love.event or {}
  love.event.quit = function(code)
    ps2.log("love.event.quit(" .. tostring(code) .. ") requested")
    if code == "restart" then ps2.restart() end -- relaunch the ELF; plain quit is ignored on console
  end
  love.event.push = love.event.push or function() end
  love.event.pump = love.event.pump or function() end
  love.event.poll = love.event.poll or function() return function() end end

  love.__ps2_stats = function() return gfx.stats() end
  return love
end

return M
