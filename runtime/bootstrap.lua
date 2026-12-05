-- PS2 bootstrap (dev): boots the Gen1 Red engine from the host filesystem under PCSX2.
-- Stage 1 uses upstream's headless love stub (no rendering yet); progress is drawn as colored bars
-- and logged. Based on the Pokemon Gen 1 Recompilation Project by BOIS CLUB GAMES, LLC.
-- The PS2 clock() is a 32-bit microsecond count, so os.clock drops back to zero every 4294.97 s (about 71.6 minutes). The frame
-- pacing below then saw time run backwards and stopped updating the game. Keep counting upward. This must stay above everything
-- that reads or keeps os.clock (love_ps2.lua captures it for love.timer).
do
  local raw, last, base = os.clock, os.clock(), 0
  os.clock = function()
    local now = raw()
    if now < last then base = base + 4294.967296 end
    last = now
    return base + now
  end
end
local root = ps2.root
if (ps2.fs.read(root .. "/runtime/stats.flag") or ""):find("spikes", 1, true) then PS2_SPIKES = true end
if ps2.fs.read(root .. "/runtime/noring.flag") then PS2_NORING = true end -- dev: no 3D border trees
if ps2.fs.read(root .. "/runtime/noprops.flag") then PS2_NOPROPS = true end -- dev: hide prop volumes (boxes of at most two rows)
PS2_BAKE_DIR = root .. "/bake"   -- baked per-map data (see TileRenderer: elevation files)
if (ps2.fs.read(root .. "/runtime/bake.flag") or "") ~= "" then PS2_BAKE_WRITE = true; pcall(ps2.fs.mkdir, root .. "/bake"); pcall(ps2.fs.mkdir, root .. "/bake/elev") end -- dev: runtime/bake.flag writes the bake files while visiting every map
if (ps2.fs.read(root .. "/runtime/stats.flag") or ""):find("boxdump", 1, true) then PS2_BOXDUMP = true end -- dev: log the 3D world's tall volumes
if (ps2.fs.read(root .. "/runtime/stats.flag") or ""):find("boxall", 1, true) then PS2_BOXDUMP = true; PS2_BOXDUMP_MINR = 1 end -- dev: log every volume
if (ps2.fs.read(root .. "/runtime/stats.flag") or ""):find("hookprof", 1, true) then PS2_HOOKPROF = {}; PS2_REQCOUNT = {} end -- dev: per-mod hook self time (before mods load)
CURVE_NOLIFT = ps2.fs.read(root .. "/runtime/nolift.flag") ~= nil -- dev: ground only
CURVE_DEV = tonumber(ps2.fs.read(root .. "/runtime/curve.flag") or "") -- dev: force the world curvature (0..0.4) for screenshots
local up = root .. "/upstream"
local log = ps2.log

local function mem()
  local c, p = ps2.mem.stats()
  return string.format("lua=%dKB peak=%dKB", c // 1024, p // 1024)
end

local bars = {}      -- {r,g,b} per stage
local failed = false
local function draw_status(extra)
  ps2.gfx.clear(8, 8, 24)
  for i, b in ipairs(bars) do ps2.gfx.rect(4, 4 + (i - 1) * 10, 152, 8, b[1], b[2], b[3]) end
  if extra then ps2.gfx.rect(4, 136, extra, 4, 255, 255, 255) end
  ps2.gfx.flip()
end

local function stage(name, f)
  if failed then return false end
  log("stage " .. name .. " ... " .. mem())
  bars[#bars + 1] = { 200, 200, 40 }
  draw_status()
  local ok, err = xpcall(f, debug.traceback)
  if ok then
    bars[#bars] = { 40, 200, 80 }
    log("stage " .. name .. " OK " .. mem())
  else
    bars[#bars] = { 220, 40, 40 }
    failed = true
    for line in tostring(err):gmatch("[^\n]+") do log("  " .. line) end
    log("stage " .. name .. " FAILED " .. mem())
  end
  draw_status()
  return ok
end

-- Dev experiment: runtime/no_weak.flag makes every weak table strong (to measure the weak-table share of the GC atomic phase)
if ps2.fs.read(root .. "/runtime/no_weak.flag") ~= nil then
  local rawset_mt = setmetatable
  local copies = {}
  setmetatable = function(t, mt)
    if type(mt) == "table" and rawget(mt, "__mode") ~= nil then
      local c = copies[mt]
      if not c then c = {}; for k, v in pairs(mt) do if k ~= "__mode" then c[k] = v end end; copies[mt] = c end
      mt = c
    end
    return rawset_mt(t, mt)
  end
  log("no_weak: weak tables disabled (dev)")
end

-- GC tuning (dev override: runtime/gc.mode = "gen" | "inc:<pause>:<stepmul>"); default Lua 5.4 incremental 200/100
do
  local mode = (ps2.fs.read(root .. "/runtime/gc.mode") or ""):match("%S+")
  if mode == "stop" then
    collectgarbage("stop"); log("GC: STOPPED, explicit step/collect ignored (dev experiment)")
    local cg = collectgarbage
    collectgarbage = function(opt, ...) if opt == "step" or opt == "collect" then return false end return cg(opt, ...) end
  elseif mode and mode:match("^gen:") then
    local mn, mj = mode:match("^gen:(%d+):(%d+)")
    collectgarbage("generational", tonumber(mn), tonumber(mj)); log("GC: generational minor=" .. mn .. " major=" .. mj)
  elseif mode == "gen" then collectgarbage("generational"); log("GC: generational")
  elseif mode and mode:match("^inc:") then
    local pz, sm, sz = mode:match("^inc:(%d+):(%d+):?(%d*)")
    collectgarbage("incremental", tonumber(pz), tonumber(sm), tonumber(sz) or 0); log("GC: incremental pause=" .. pz .. " stepmul=" .. sm .. " stepsize=" .. tostring(sz))
  else
    -- measured (6 mods, PCSX2): default pause 200 -> 27-28 MB arena (1.7 MB headroom); generational -> 30 MB; pause 120 -> 19.5 MB (10.7 MB headroom)
    collectgarbage("incremental", 120, 12); log("GC: incremental pause=120 stepmul=12 (port default)")
  end
end

local Game
stage("compat51", function()
  dofile(root .. "/runtime/compat51.lua").install()
  assert(bit.band(0xF0F0, 0xFF) == 240)
end)
-- precompiled stripped bytecode for engine modules (tools/ps2_asset_packer/bytecode_pack.lua); source stays as fallback
local BYTECODE = ps2.fs.stat(root .. "/bytecode/src") ~= nil and ps2.fs.read(root .. "/runtime/bytecode.off") == nil
stage("bytecode", function()
  if BYTECODE then
    local bl = dofile(root .. "/runtime/bytecode_loader.lua")
    bl.install(root .. "/bytecode", ps2.fs.read, log)
    BYTECODE_STATS = bl.stats
    log("bytecode searcher installed")
  else log("bytecode packs not used (missing or runtime/bytecode.off present)") end
end)
stage("package.path", function()
  package.path = up .. "/?.lua;" .. up .. "/?/init.lua;" .. package.path
end)
stage("love stub", function()
  love = require("tests.love_stub")
  _G.POKEPORT_TEST_CHILD = true
  local lp = dofile(root .. "/runtime/love_ps2.lua")
  lp.install(love, root .. "/upstream/")
  function require_love_counts() return lp.counts end
  function require_love_ps2() return lp end
  function lp_trace(n) lp.trace = n end
  function lp_setZones(z) lp.setZones(z) end
end)
stage("save backend", function()
  -- dev: runtime/format_card.flag formats the memory card in slot 1 ONCE (explicit user permission required) and deletes nothing else
  if ps2.fs.read(root .. "/runtime/format_card.flag") then
    local okF, resF = ps2.fs.mc_format()
    log("memory card format: " .. tostring(okF) .. " (" .. tostring(resF) .. ")")
  end
  local sv = dofile(root .. "/runtime/savefs_ps2.lua")
  assert(sv.install(love, nil, root), "no writable save location")
  -- persistence self-test across restarts: boot counter
  local n = tonumber(love.filesystem.read("ps2_boot_count.txt") or "0") or 0
  n = n + 1
  assert(love.filesystem.write("ps2_boot_count.txt", tostring(n)))
  log("save self-test: this is boot #" .. n .. " (root " .. tostring(sv.root) .. ")")
end)
stage("Data:load", function()
  local Data = require("src.core.Data")
  Data:load()
  assert(Data.maps.PALLET_TOWN, "PALLET_TOWN missing")
end)
stage("require Game", function()
  -- Options rows the PS2 renderer cannot honour (shaders, window/display modes, tilt, zoom, touch, haptics, vsync/fps cap).
  HIDDEN_OPTION_ROWS = { shaderfx = true, shaderfx2 = true, zoom = true, voidFill = true, videoMode = true,
    orientation = true, faithfulRes = true, screenPos = true, fpsCap = true, vsync = true, uiLetterbox = true,
    touchControls = true, haptics = true, hotbar = true, battleLayout = true, battleFit = true, performance = true }
  if ps2.fs.read(root .. "/runtime/lazy.off") == nil then dofile(root .. "/runtime/lazy_modules.lua").install(log) else log("lazy modules disabled") end
  Game = require("src.core.Game")
  -- Colour: the engine's default COLORS mode ("gbc" = SGB zones) is a shader post-pass that the PS2 renderer
  -- does not implement. "redpp" (ADVANCED) and "ogred" (OG RED) bake colour into tilesets/sprites instead,
  -- which only needs ImageData. Force a baked mode whenever the saved option is the shader-based default.
  -- hand the engine's per-frame palette zones to the PS2 renderer (see love_ps2.lua zone colourization)
  local Renderer = require("src.render.Renderer")
  local PaletteFX = require("src.render.PaletteFX")
  local orig_end = Renderer.endFrame
  Renderer.endFrame = function(self, zones, worldZones, frameOpts)
    local ok, z = pcall(PaletteFX.ensureZones, zones)
    if ok and z and z[1] then
      -- apply the active COLORS mode transform to each zone's palette, like PaletteFX.sendColors does
      local list = {}
      for i, zone in ipairs(z) do
        local c = zone.colors
        if c and PaletteFX.effectiveColors then local okc, ec = pcall(PaletteFX.effectiveColors, c); if okc and ec then c = ec end end
        list[i] = { x = zone.x, y = zone.y, w = zone.w, h = zone.h, colors = c }
      end
      lp_setZones(list)
    else
      lp_setZones(nil)
    end
    return orig_end(self, zones, worldZones, frameOpts)
  end
  -- audio: prerendered cache + native mixer replace the Lua chip synth (see audio_ps2.lua)
  local okA, errA = pcall(function()
    if ps2.fs.read(root .. "/runtime/audio.off") ~= nil then log("audio disabled by runtime/audio.off (dev)"); return end
    local ChipAudio = require("src.core.ChipAudio")
    audioM = dofile(root .. "/runtime/audio_ps2.lua")
    audioM.install(love, ChipAudio, root, require("src.core.Data"))
  end)
  if not okA then log("audio install failed: " .. tostring(errA)); audioM = nil end
  local PS2_COLORS = "redpp"
  local orig_apply = Game.applyOptions
  Game.applyOptions = function(self, opts)
    opts = opts or (self.save and self.save.options)
    if opts and (opts.colors == nil or opts.colors == "gbc") then opts.colors = PS2_COLORS end
    return orig_apply(self, opts)
  end
end)
-- Dev: runtime/autopilot.flag present => run upstream's scripted route (tests/autopilot.lua) on the PS2 build.
local autopilot
local AUTOPILOT = ps2.fs.read(root .. "/runtime/autopilot.flag") ~= nil
if AUTOPILOT then
  local real_getenv = os.getenv
  os.getenv = function(k)
    if k == "POKEPORT_AUTOPILOT" then return "1" end
    return real_getenv and real_getenv(k) or nil
  end
  love.graphics.captureScreenshot = function(name) log("autopilot screenshot requested: " .. tostring(name)) end
  log("AUTOPILOT mode enabled")
end
stage("Game:load", function()
  Game:load({})
  do -- report mod loading
    local st = Game.modStatus or {}
    local function names(t) local o = {} for k, v in pairs(t or {}) do o[#o + 1] = type(v) == "table" and (v.id or tostring(k)) or tostring(v) end table.sort(o) return table.concat(o, ",") end
    log("mods loaded: [" .. names(st.loaded) .. "]  errors: " .. tostring(st.errors and #st.errors or "?"))
    for _, e in ipairs(st.errors or {}) do log("  mod error: " .. tostring(type(e) == "table" and (e.message or e.error or e[1]) or e)) end
  end
  if AUTOPILOT then
    autopilot = require("tests.autopilot")
    Game.speedOverride = 1
    -- upstream's route starts in Pallet Town; the ROM-faithful new game starts in the bedroom, so jump
    -- to the post-bedroom spawn (PALLET_TOWN 5,6 facing down)
    local p = Game.save.player
    p.map, p.x, p.y, p.facing = "PALLET_TOWN", 5, 6, "down"
    Game.stack:clear()
    Game.stack:push(require("src.world.OverworldController"), p.map, p.x, p.y, p.facing)
  end
end)

-- ---- DualShock 2 -> engine gamepad events ----
-- libpad masks: LEFT 0x80 DOWN 0x40 RIGHT 0x20 UP 0x10 START 0x08 SELECT 0x01 SQUARE 0x8000 CROSS 0x4000
-- CIRCLE 0x2000 TRIANGLE 0x1000 R1 0x800 L1 0x400 R2 0x200 L2 0x100.  Names follow LOVE/SDL gamepad
-- buttons so the engine's own default bindings apply (Cross = south = GB A, Circle = east = GB B).
local PAD_MAP = {
  { 0x0010, "dpup" }, { 0x0040, "dpdown" }, { 0x0080, "dpleft" }, { 0x0020, "dpright" },
  { 0x4000, "a" }, { 0x2000, "b" }, { 0x8000, "x" }, { 0x1000, "y" },
  { 0x0008, "start" }, { 0x0001, "back" },
  { 0x0400, "leftshoulder" }, { 0x0800, "rightshoulder" },
  { 0x0100, "triggerleft" }, { 0x0200, "triggerright" },
}
local pad_prev = 0
pad_held_now = 0
-- Mods that poll love.keyboard.isDown (e.g. the minimap's "m") get console aliases on free pad buttons.
-- L2 = "m" (minimap). Keys not listed read as up.
local KEY_ALIAS = { m = 0x0100 }
love.keyboard = love.keyboard or {}
love.keyboard.isDown = function(k)
  if type(k) == "table" then for _, kk in ipairs(k) do if love.keyboard.isDown(kk) then return true end end return false end
  local m = KEY_ALIAS[k]; return m ~= nil and (pad_held_now & m) ~= 0
end
local DEAD = 64 -- analog stick dead zone around 128
local function pad_poll(extra)
  local held, _, lx, ly = ps2.pad.read()
  if lx < 128 - DEAD then held = held | 0x0080 elseif lx > 128 + DEAD then held = held | 0x0020 end
  if ly < 128 - DEAD then held = held | 0x0010 elseif ly > 128 + DEAD then held = held | 0x0040 end
  held = held | (extra or 0)
  pad_held_now = held
  local changed = held ~ pad_prev
  if changed ~= 0 and Game then
    for _, m in ipairs(PAD_MAP) do
      if changed & m[1] ~= 0 then
        if held & m[1] ~= 0 then Game:gamepadpressed(nil, m[2]) else Game:gamepadreleased(nil, m[2]) end
      end
    end
  end
  pad_prev = held
end

-- Dev-only scripted input (no human pad): { startFrame, maskOrNames, durationFrames }
local DEV_SCRIPT = {}
do
  local ok, script = pcall(dofile, root .. "/runtime/dev_script.lua")
  if ok and type(script) == "table" then DEV_SCRIPT = script; log("dev script: " .. #script .. " steps") end
end
local function script_mask(frame)
  local m = 0
  for _, st in ipairs(DEV_SCRIPT) do
    if frame >= st[1] and frame < st[1] + st[3] then m = m | st[2] end
  end
  return m
end

local frames = 0
-- dev: runtime/dev_screen.flag = "<ScreenId> <frame>" pushes that engine screen at that frame
do local id, fr = (ps2.fs.read(root .. "/runtime/dev_screen.flag") or ""):match("(%S+)%s+(%d+)"); if id then DEV_SCREEN = { id = id, frame = tonumber(fr) } end end
GC_PROBE = ps2.fs.read(root .. "/runtime/gc_probe.flag") ~= nil
VOXEL_CHARS = ps2.fs.read(root .. "/runtime/voxel_chars.off") == nil -- 3D characters in tilt mode (delete-able switch: create runtime/voxel_chars.off to disable)
STATS = ps2.fs.read(root .. "/runtime/stats.flag") ~= nil
if STATS and (ps2.fs.read(root .. "/runtime/stats.flag") or ""):find("prof", 1, true) and ps2.gfx.profile then ps2.gfx.profile(true) end -- native per-call timers (clock() is ~2 us per call): only when stats.flag contains "prof"
LIVE_REPORT = ps2.fs.read(root .. "/runtime/live_report.flag") ~= nil
local function memory_guard()
  local _, _, _, brk = ps2.mem.heap()
  local headroom = 0x2000000 - brk
  if headroom < 3 * 1048576 then
    collectgarbage("collect")
    log(string.format("memory guard: headroom %.1f MB -> full collect", headroom / 1048576))
  end
end
-- dev: runtime/dev_save.flag (number) = call Game:writeSave() at that frame, to test persistence
DEV_RESTART_AT = tonumber((ps2.fs.read(root .. "/runtime/dev_restart.flag") or ""):match("%d+"))
do local f, sp, lv = (ps2.fs.read(root .. "/runtime/dev_battle.flag") or ""):match("(%d+)%s+(%S+)%s+(%d+)")
  if f then DEV_BATTLE = { frame = tonumber(f), species = sp, level = tonumber(lv) } end end
DEV_TRACE_AT = tonumber((ps2.fs.read(root .. "/runtime/dev_trace.flag") or ""):match("%d+"))
do local f, lv, mg, pf = (ps2.fs.read(root .. "/runtime/dev_tilt.flag") or ""):match("(%d+)%s+(%d+)%s*(%d*)%s*(%d*)"); if f then DEV_TILT = { frame = tonumber(f), level = tonumber(lv), margin = tonumber(mg), prof = (pf == "1") } end end
DEV_SAMPLE = tonumber((ps2.fs.read(root .. "/runtime/dev_sample.flag") or ""):match("%d+"))
DEV_SAVE_AT = tonumber((ps2.fs.read(root .. "/runtime/dev_save.flag") or ""):match("%d+"))
audioM = audioM
local selftest = 0
local testimg, tw, th
DEV_VOXEL = ps2.fs.read(root .. "/runtime/dev_voxel.flag") ~= nil
function frame()
  PS2_FRAME = (PS2_FRAME or 0) + 1
  love.__ps2_frame = PS2_FRAME -- read by the Wild QOL option store to memoise reads per frame
  do local now = os.clock(); if frame_t then local dt = now - frame_t; if skip_period then skip_period = false else if dt > 0.1 and PS2_FRAME > 900 then log(string.format("PSPIKE frame %d period=%.0f ms", PS2_FRAME, dt * 1000)) end; period_sum = (period_sum or 0) + dt; if dt > (period_max or 0) then period_max = dt end end end; frame_t = now end
  if DEV_VOXEL then
    if not voxel_demo then voxel_demo = dofile(root .. "/runtime/voxel_demo.lua") end
    return voxel_demo.frame()
  end
  if selftest > 0 and not failed then
    -- texture pipeline self-test: extracted title logo + font page on a gray background
    if not testimg then
      testimg, tw, th = ps2.gfx.loadimage(root .. "/upstream/assets/generated/title/pokemon_logo.png")
      log("selftest image id=" .. tostring(testimg) .. " " .. tostring(tw) .. "x" .. tostring(th))
      local fid = ps2.gfx.loadimage(root .. "/upstream/assets/generated/fonts/font.png")
      fontimg = fid
    end
    selftest = selftest - 1
    ps2.gfx.clear(90, 90, 90)
    if testimg then ps2.gfx.image(testimg, 0, 0, tw, th, 16, 8, tw, th) end
    if fontimg then ps2.gfx.image(fontimg, 0, 0, 128, 64, 16, 72, 128, 64) end
    ps2.gfx.flip()
    return
  end
  if failed or not Game then
    draw_status()
    return
  end
  pad_poll(script_mask(frames))
  if DEV_SCREEN and frames == DEV_SCREEN.frame and Game then
    local okP, errP = pcall(function() require("src.ui.Screens").push(Game, DEV_SCREEN.id) end)
    log("dev: push screen " .. DEV_SCREEN.id .. " -> " .. tostring(okP) .. " " .. tostring(errP))
  end
  if DEV_SAVE_AT and frames == DEV_SAVE_AT and Game then
    local okS, res = pcall(Game.writeSave, Game)
    log("dev: Game:writeSave() -> " .. tostring(okS) .. ", " .. tostring(res))
  end
  if GC_PROBE and frames == 220 and ps2.gfx.bench then
    local b = ps2.gfx.bench
    log(string.format("GFXBENCH us/call: quad_tex_3d=%.2f gnd_quad=%.2f sprite_tex=%.2f sprite_flat=%.2f tri_flat=%.2f tri_gouraud=%.2f tri_fast=%.2f quad_fast=%.2f", b(1, 600, 1), b(1, 600, 2), b(1, 600, 3), b(1, 600, 4), b(1, 600, 5), b(1, 600, 6), b(1, 600, 7), b(1, 600, 8)))
  end
  if GC_PROBE and frames == 200 then
    local c = os.clock; local t0 = c()
    for i = 1, 2000 do c() end
    local t1 = c()
    local f = ps2.pad.read; for i = 1, 500 do f() end
    local t2 = c()
    log(string.format("CLOCKBENCH os.clock: %.1f us/call; ps2.pad.read: %.1f us/call", (t1 - t0) * 1e6 / 2000, (t2 - t1) * 1e6 / 500))
  end
  if GC_PROBE and frames == 250 then
    -- allocator cost microbenchmark: allocate 40k small tables, drop them, time the full collect that frees them
    local keep = {}
    local t0 = os.clock()
    for i = 1, 40000 do keep[i] = { i, i + 1 } end
    local t1 = os.clock()
    local before = collectgarbage("count")
    keep = nil
    collectgarbage("collect")
    local t2 = os.clock()
    log(string.format("GCBENCH alloc 40k tables %.0f ms; collect (frees %.1f MB of them + live mark) %.0f ms", (t1 - t0) * 1000, (before - collectgarbage("count")) / 1024, (t2 - t1) * 1000))
    collectgarbage("collect")
    local t3 = os.clock(); collectgarbage("collect"); local t4 = os.clock()
    log(string.format("GCBENCH full collect with nothing to free (pure mark+sweep of live heap %.1f MB): %.0f ms", collectgarbage("count") / 1024, (t4 - t3) * 1000))
  end
  if GC_PROBE and frames == 300 then
    -- time every step of one full incremental cycle to see which phase causes the long pause
    local cg = collectgarbage
    local steps, slow, total = 0, 0, 0
    local t_start = os.clock()
    repeat
      local t0 = os.clock(); local done = cg("step", 0); local dt = os.clock() - t0
      steps = steps + 1; total = total + dt
      if dt > 0.01 then slow = slow + 1; log(string.format("GCPROBE step %d took %.0f ms (heap %.1f MB)", steps, dt * 1000, cg("count") / 1024)) end
    until done or steps > 100000
    log(string.format("GCPROBE cycle complete: %d steps, %d slow (>10ms), total %.0f ms, heap %.1f MB", steps, slow, total * 1000, cg("count") / 1024))
    -- find the biggest tables (a table is traversed in ONE gc step, so a huge one is a long pause)
    local seen, big = {}, {}
    local function walk(t, path, depth)
      if seen[t] then return end
      seen[t] = true
      local n = 0
      for k, v in next, t do
        n = n + 1
        if type(v) == "table" and depth < 7 then walk(v, path .. "." .. tostring(k), depth + 1)
        elseif type(v) == "function" and depth < 7 then
          local i = 1
          while true do local nm, uv = debug.getupvalue(v, i); if not nm then break end; if type(uv) == "table" then walk(uv, path .. "^" .. tostring(nm), depth + 1) end; i = i + 1 end
        end
      end
      if n >= 3000 then big[#big + 1] = { n, path } end
    end
    walk(debug.getregistry(), "REG", 0)
    table.sort(big, function(a, b) return a[1] > b[1] end)
    for i = 1, math.min(#big, 25) do log(string.format("BIGTABLE %7d  %s", big[i][1], big[i][2]:sub(1, 150))) end
  end
  if not gc_switched and Game and frames >= 2 then
    gc_switched = true
    local mode = (ps2.fs.read(root .. "/runtime/gc.mode") or ""):match("%S+")
    local flags = (ps2.fs.read(root .. "/runtime/gc.flags") or "")
    if flags:find("nostep") then
      local cg = collectgarbage
      collectgarbage = function(opt, ...) if opt == "step" then return false end return cg(opt, ...) end
      log("GC: engine explicit step calls ignored (dev)")
    end
    if mode and mode:match("^post:") then
      local mn, mj = mode:match("^post:(%d+):(%d+)")
      if mn then collectgarbage("collect"); collectgarbage("generational", tonumber(mn), tonumber(mj)); log("GC: post-load generational " .. mn .. "/" .. mj) end
    end
    -- (Generational GC was tried here to avoid long pauses; the real cause was newlib malloc/free cost, fixed by the pool
    -- allocator in native/ps2/main.c, after which plain incremental GC runs with no stalls.)
  end
  if not tilt_hooked and Game and Game.renderer then
    tilt_hooked = true
    local Tilt = require("src.render.Tilt")
    local shifted = false -- the upright (billboard) pass is in world-canvas coords; centre it on the screen like the ground
    love.__ps2_canvas_hook = function(c)
      local R = Game.renderer
      local ox, oy = 0, 0
      local wc = R.worldCanvas
      if wc then ox, oy = (160 - wc:getWidth()) / 2, (144 - wc:getHeight()) / 2 end
      local M = R.UPRIGHT_MARGIN or 0 -- upright pass draws at +M; the engine undoes it in a canvas blit we do not perform
      local ux, uy = ox - M, oy - M
      local active = Tilt.angle > 0
      if c ~= nil and c == wc and active then
        if (tilt_dims or "") ~= wc:getWidth() .. "x" .. wc:getHeight() then tilt_dims = wc:getWidth() .. "x" .. wc:getHeight(); log("tilt world canvas " .. tilt_dims .. " margin=" .. tostring(Tilt.VIEW_MARGIN) .. " growth=" .. string.format("%.2f", Tilt.viewGrowth())) end
        local pw = Tilt.ps2_world -- published by the ps2_3d_world mod
        local q = WORLD_Q or 3
        ps2.gfx.ground(true, wc:getWidth(), wc:getHeight(), Tilt.angle, Tilt.FOCAL, CURVE_DEV or ((pw and pw.enabled and q >= 1 and pw.curve) or 0))
        ps2.gfx.lift(CURVE_NOLIFT and 0 or (pw and pw.enabled and q >= 1 and pw.height or 0), (pw and pw.sides) and (DQ and DQ <= 2 and 2 or (DQ == 3 and 3 or 1)) or 0, (pw and pw.shadows and q >= 2) and 1 or 0, PS2_NOPROPS and 1 or 0)
      else
        ps2.gfx.ground(false)
        ps2.gfx.lift(0)
      end
      local want = active and c ~= nil and c == R.uprightCanvas
      if want and not shifted then love.graphics.translate(ux, uy); shifted = { ux, uy }
      elseif not want and shifted then love.graphics.translate(-shifted[1], -shifted[2]); shifted = false end
    end
  end
  if not eup_wrapped and Game and Game.renderer then
    -- 3D world: the queued volumes the characters did not already interleave with are drawn when the upright pass ends
    eup_wrapped = true
    local Rn = require("src.render.Renderer")
    local orig = Rn.endUprightPass
    Rn.endUprightPass = function(self, ...)
      ps2.gfx.boxes_upto(1e30)
      return orig(self, ...)
    end
  end
  if not bb_cull_wrapped and Game and Game.renderer then
    -- Tilt mode draws every neighbour-map NPC as a billboard even when it projects far off-screen; each costs about 0.7 ms
    -- of sprite work on the EE. Skip billboards whose projected foot is outside the visible 160x144 (with sprite margin).
    bb_cull_wrapped = true
    local OS = require("src.world.OverworldController")
    local Tilt = require("src.render.Tilt")
    local orig = OS.billboard
    OS.billboard = function(self, fx, fy, vw, vh, ...)
      if Tilt.angle > 0 then
        local sx, sy = Tilt.groundPoint(fx, fy, vw, vh)
        sx, sy = sx + (160 - vw) * 0.5, sy + (144 - vh) * 0.5
        if sx < -32 or sx > 192 or sy < -16 or sy > 176 then return end
        -- 3D world: draw the queued volumes whose bottom edge is at or above this character's feet first, so volumes in front cover it
        if stg then local tb = os.clock(); ps2.gfx.boxes_upto(fy + 2); stg["~boxes_upto"] = (stg["~boxes_upto"] or 0) + (os.clock() - tb) * 1000
        else ps2.gfx.boxes_upto(fy + 2) end
        -- soft contact shadow under the character (the reference has cast shadows for people): two stacked translucent bars, offset to the lower right
        if Tilt.ps2_world and Tilt.ps2_world.enabled and Tilt.ps2_world.shadows and (WORLD_Q or 3) >= 2 then
          ps2.gfx.rect(sx - 5, sy - 2, 12, 3, 0, 0, 0, 52)
          ps2.gfx.rect(sx - 3, sy - 3, 8, 1, 0, 0, 0, 40)
          ps2.gfx.rect(sx - 3, sy + 1, 8, 1, 0, 0, 0, 40)
        end
        local pv = Tilt.ps2_voxel
        if VOXEL_CHARS and VCHAR_OK ~= false and pv and pv.enabled then
          -- 3D characters: the 16x16 character sprite drawn by `orig` is replaced inside love_ps2.lua by a voxel mesh standing at this foot
          ps2.gfx3d.camera_tilt(Tilt.angle, vw, vh, Tilt.FOCAL)
          local lp = require_love_ps2()
          lp.voxel_depth = pv.depth
          lp.billboard = { fx = fx, fy = fy, vw = vw, vh = vh }
          local r1, r2 = orig(self, fx, fy, vw, vh, ...)
          lp.billboard = nil
          return r1, r2
        end
      end
      return orig(self, fx, fy, vw, vh, ...)
    end
  end
  -- Dev sampling profiler (needs a --keep-debug bytecode pack): runtime/dev_sample.flag = "<startFrame>"
  if DEV_SAMPLE then
    if frames == DEV_SAMPLE then
      sample_counts, sample_n, sample_fn, lastfn = {}, 0, {}, "?"
      local last, lastkey = os.clock(), "?"
      local clock = os.clock
      debug.sethook(function()
        local now = clock()
        if now - last > 0.1 then ps2.log(string.format("LONGGAP %.0f ms between %s and: %s", (now - last) * 1000, lastkey, (debug.traceback("", 2):gsub("\n", " | ")):sub(1, 700))) end
        sample_counts[lastkey] = (sample_counts[lastkey] or 0) + (now - last) * 1e6 -- time-weighted: attribute elapsed us to the previous sample's line
        sample_fn[lastfn] = (sample_fn[lastfn] or 0) + (now - last) * 1e6
        sample_n = sample_n + (now - last) * 1e6
        local info = debug.getinfo(2, "Sl")
        lastfn = info and ((info.short_src or "?"):gsub("^.*/src/", "src/") .. ":fn@" .. (info.linedefined or 0)) or "?"
        lastkey = info and ((info.short_src or "?"):gsub("^.*/src/", "src/") .. ":" .. (info.currentline or 0)) or "?"
        last = clock()
      end, "", 300)
        elseif frames == DEV_SAMPLE + 240 then
      debug.sethook()
      local arr = {}
      for k, v in pairs(sample_counts) do arr[#arr + 1] = { k, v } end
      table.sort(arr, function(a, b) return a[2] > b[2] end)
      -- also aggregate by file
      local files = {}
      for _, e in ipairs(arr) do local f = e[1]:match("^(.-):%d+$") or e[1]; files[f] = (files[f] or 0) + e[2] end
      local farr = {}
      for k, v in pairs(files) do farr[#farr + 1] = { k, v } end
      table.sort(farr, function(a, b) return a[2] > b[2] end)
      log("SAMPLE total=" .. sample_n)
      do
        local fa = {}
        for k, v in pairs(sample_fn) do fa[#fa + 1] = { k, v } end
        table.sort(fa, function(a, b) return a[2] > b[2] end)
        for i = 1, math.min(30, #fa) do log(string.format("SAMPLE fn %5.1f%% %s", fa[i][2] * 100 / sample_n, fa[i][1])) end
      end
      for i = 1, math.min(14, #farr) do log(string.format("SAMPLE file %5.1f%% %s", farr[i][2] * 100 / sample_n, farr[i][1])) end
      for i = 1, math.min(70, #arr) do log(string.format("SAMPLE line %5.1f%% %s", arr[i][2] * 100 / sample_n, arr[i][1])) end
    end
  end
  if DEV_TILT and DEV_TILT.prof and not prof_wrapped and Game and Game.renderer then
    prof_wrapped = true
    local acc, cnt = {}, 0
    local function wrap(tbl, name, label)
      local orig = tbl[name]; if type(orig) ~= "function" then return end
      tbl[name] = function(...) local t0 = os.clock(); local m0 = collectgarbage("count"); local a, b, c = orig(...); local dt = os.clock() - t0; acc["mem:" .. label] = (acc["mem:" .. label] or 0) + (collectgarbage("count") - m0); acc[label] = (acc[label] or 0) + dt; if dt > 0.05 then log(string.format("SLOW %s %.0f ms", label, dt * 1000)) end; return a, b, c end
    end
    local R = require("src.render.Renderer")
    for _, n in ipairs({ "beginWorldPass", "endWorldPass", "drawTiltedWorld", "beginUprightPass", "endUprightPass", "endFrame", "beginFrame" }) do wrap(R, n, "R:" .. n) end
    local OS = require("src.world.OverworldController")
    for _, n in ipairs({ "drawWorld", "drawUI", "billboard", "drawWorldFaded", "update" }) do wrap(OS, n, "OS:" .. n) end
    do
      local TR = require("src.render.TileRenderer")
      for _, n in ipairs({ "draw", "drawMapOnly", "drawBorderFill", "drawAnimated", "ensureWindow" }) do wrap(TR, n, "TR:" .. n) end
      for _, n in ipairs({ "sgbWorldZones", "poisonShadeMap", "drawShipAnim", "oamCulled", "bakedWorldColors", "paletteNameFor" }) do wrap(OS, n, "OS:" .. n) end
      local TiltM = require("src.render.Tilt")
      for _, n in ipairs({ "groundPoint", "active", "onGround", "meshCorners" }) do wrap(TiltM, n, "Tilt:" .. n) end
      local SR = require("src.render.SpriteRenderer")
      for k, v in pairs(SR) do if type(v) == "function" then wrap(SR, k, "SR:" .. k) end end
      local PFx = require("src.render.PaletteFX")
      for _, n in ipairs({ "setShadeMap", "pal", "shader", "sendColors", "usesSpriteObp", "usesGbcPack" }) do wrap(PFx, n, "PF:" .. n) end
    end
    wrap(Game, "update", "Game:update"); wrap(Game, "draw", "Game:draw")
    do local PF = require("src.render.PaletteFX"); wrap(PF, "ensureZones", "PF:ensureZones"); wrap(PF, "effectiveColors", "PF:effectiveColors") end
    do local lps = require_love_ps2(); wrap(lps, "setZones", "lp:setZones") end
    do
      local cg = collectgarbage
      collectgarbage = function(opt, ...)
        local t0 = os.clock(); local r = cg(opt, ...); local dt = os.clock() - t0
        if dt > 0.03 then log(string.format("SLOWGC collectgarbage(%s) %.0f ms, heap %.1f MB", tostring(opt), dt * 1000, cg("count") / 1024)) end
        return r
      end
    end
    for name, fn in pairs(love.filesystem) do
      if type(fn) == "function" then
        love.filesystem[name] = function(...)
          local t0 = os.clock(); local a, b, c = fn(...); local dt = os.clock() - t0
          if dt > 0.02 then log(string.format("SLOWFS love.filesystem.%s(%s) %.0f ms", name, tostring((...)), dt * 1000)) end
          return a, b, c
        end
      end
    end
    for name, fn in pairs(ps2.fs) do
      if type(fn) == "function" then
        ps2.fs[name] = function(...)
          local t0 = os.clock(); local a, b, c = fn(...); local dt = os.clock() - t0
          if dt > 0.02 then log(string.format("SLOWFS ps2.fs.%s(%s) %.0f ms", name, tostring((...)), dt * 1000)) end
          return a, b, c
        end
      end
    end
    do
      local H = require("src.mods.Hooks")
      local origHC = H.call
      H.call = function(self, name, vanilla, ...)
        acc["hc:" .. tostring(name)] = (acc["hc:" .. tostring(name)] or 0) + 1
        local ch = self.chains[name]; chainlen = chainlen or {}; chainlen[name] = ch and #ch or 0
        return origHC(self, name, vanilla, ...)
      end
    end
    local RT = require("src.mods.Runtime")
    local origCall, origEmit = RT.call, RT.emit
    RT.call = function(name, vanilla, ...) acc["n:" .. tostring(name)] = (acc["n:" .. tostring(name)] or 0) + 1; local t0 = os.clock(); local m0 = collectgarbage("count"); local a, b, c = origCall(name, vanilla, ...); local dt = os.clock() - t0; acc["mem:hook:" .. tostring(name)] = (acc["mem:hook:" .. tostring(name)] or 0) + (collectgarbage("count") - m0); acc["hook:" .. tostring(name)] = (acc["hook:" .. tostring(name)] or 0) + dt; if dt > 0.05 then log(string.format("SLOW hook %s %.0f ms", tostring(name), dt * 1000)) end; return a, b, c end
    RT.emit = function(name, payload) local t0 = os.clock(); local a = origEmit(name, payload); local dt = os.clock() - t0; acc["emit:" .. tostring(name)] = (acc["emit:" .. tostring(name)] or 0) + dt; if dt > 0.05 then log(string.format("SLOW emit %s %.0f ms", tostring(name), dt * 1000)) end; return a end
    prof_report = function()
      local parts = {}
      for k, v in pairs(acc) do if k:sub(1, 4) == "mem:" then if v / 120 >= 0.3 then parts[#parts + 1] = string.format("%s=%.1fKB/f", k, v / 120) end elseif k:sub(1, 3) == "hc:" then parts[#parts + 1] = string.format("%s=%d/f", k, v // 120) elseif k:sub(1, 2) == "n:" then parts[#parts + 1] = string.format("%s=%d/f", k, v // 120) elseif v / 120 * 1000 >= 0.15 then parts[#parts + 1] = string.format("%s=%.1f", k, v / 120 * 1000) end; acc[k] = 0 end
      table.sort(parts); log("TILTPROF ms/frame: " .. table.concat(parts, " "))
      do local lp = {}; for k, v in pairs(chainlen or {}) do lp[#lp + 1] = k .. "=" .. v end; table.sort(lp); log("HOOKCHAINS " .. table.concat(lp, " ")) end
    end
  end
  if prof_report and frames % 120 == 0 then prof_report() end
  if PS2_SPIKES and not spk_wrapped and Game and Game.renderer then
    -- dev: per-stage time of the current frame, printed with the USPIKE line
    spk_wrapped = true; stg = {}
    local function wr(tbl, name, label)
      local orig = tbl[name]; if type(orig) ~= "function" then return end
      tbl[name] = function(...) local t0 = os.clock(); local a, b, c = orig(...); stg[label] = (stg[label] or 0) + (os.clock() - t0) * 1000; return a, b, c end
    end
    local R = require("src.render.Renderer")
    for _, n in ipairs({ "beginWorldPass", "endWorldPass", "drawTiltedWorld", "beginUprightPass", "endUprightPass", "endFrame", "beginFrame" }) do wr(R, n, "R:" .. n) end
    local OS = require("src.world.OverworldController")
    for _, n in ipairs({ "drawWorld", "drawUI", "billboard", "update", "sgbWorldZones", "drawShipAnim" }) do wr(OS, n, "OS:" .. n) end
    local TR = require("src.render.TileRenderer")
    for _, n in ipairs({ "draw", "drawMapOnly", "drawBorderFill", "drawAnimated", "ensureWindow" }) do wr(TR, n, "TR:" .. n) end
    local PFx = require("src.render.PaletteFX")
    for _, n in ipairs({ "ensureZones", "effectiveColors" }) do wr(PFx, n, "PF:" .. n) end
    wr(Game, "update", "Game:update"); wr(Game, "draw", "Game:draw")
    wr(require_love_ps2(), "setZones", "lp:setZones")
  end
  if DEV_TILT and frames == DEV_TILT.frame and Game then
    local p = Game.save.player
    p.map, p.x, p.y, p.facing = "PALLET_TOWN", 5, 6, "down"
    do local m, mx, my = (ps2.fs.read(root .. "/runtime/dev_map.flag") or ""):match("(%S+)%s+(%d+)%s+(%d+)"); if m then p.map, p.x, p.y = m, tonumber(mx), tonumber(my) end end -- dev: runtime/dev_map.flag = "MAP_ID x y"
    if not (Game.save.party and Game.save.party[1]) then Game.save.party = { require("src.pokemon.Pokemon").new(Game.data, "PIKACHU", 20) } end
    Game.stack:clear()
    Game.stack:push(require("src.world.OverworldController"), p.map, p.x, p.y, p.facing)
    require("src.render.Tilt").setLevel(DEV_TILT.level)
    if DEV_TILT.margin then require("src.render.Tilt").VIEW_MARGIN = DEV_TILT.margin / 100 end
    log("dev: warp to Pallet Town, tilt level " .. DEV_TILT.level)
  end
  if PS2_BAKE_WRITE and Game and frames >= 600 then
    -- bake driver: warp to every map in turn (about 3 s each) so the world renderer builds and writes its per-map data
    if not BAKE_LIST then
      BAKE_LIST = {}
      for id in pairs(Game.data.maps) do BAKE_LIST[#BAKE_LIST + 1] = id end
      table.sort(BAKE_LIST)
      log("bake: " .. #BAKE_LIST .. " maps")
    end
    if not BAKE_FROM then   -- runtime/bake.flag = "<first map index> <count>": a chunk per run (the Lua heap cannot take all 224 maps in one run)
      local a, b = (ps2.fs.read(root .. "/runtime/bake.flag") or ""):match("(%d+)%s+(%d+)")
      BAKE_FROM, BAKE_COUNT = tonumber(a) or 1, tonumber(b) or 9999
    end
    local k = frames - 600
    if k % 180 == 0 then
      local idx = k // 180 + BAKE_FROM
      local id = BAKE_LIST[idx]
      if idx >= BAKE_FROM + BAKE_COUNT then id = nil end
      if id then
        local def = Game.data.maps[id]
        local p = Game.save.player
        p.map, p.x, p.y, p.facing = id, math.max(1, (def.width or 2)), math.max(1, (def.height or 2)), "down"
        if not (Game.save.party and Game.save.party[1]) then Game.save.party = { require("src.pokemon.Pokemon").new(Game.data, "PIKACHU", 20) } end
        Game.stack:clear()
        local okW, errW = pcall(Game.stack.push, Game.stack, require("src.world.OverworldController"), p.map, p.x, p.y, p.facing)
        log("bake: map " .. idx .. "/" .. #BAKE_LIST .. " " .. id .. (okW and "" or (" warp failed: " .. tostring(errW))))
      elseif idx == #BAKE_LIST + 1 or idx == BAKE_FROM + BAKE_COUNT then
        log("bake: done")
      end
    end
  end
  if DEV_BATTLE and frames == DEV_BATTLE.frame - 60 and Game then
    local p = Game.save.player
    p.map, p.x, p.y, p.facing = "PALLET_TOWN", 5, 6, "down"
    if not (Game.save.party and Game.save.party[1]) then
      Game.save.party = { require("src.pokemon.Pokemon").new(Game.data, "PIKACHU", 20) }
    end
    Game.stack:clear()
    Game.stack:push(require("src.world.OverworldController"), p.map, p.x, p.y, p.facing)
  end
  if DEV_BATTLE and frames == DEV_BATTLE.frame and Game then
    local okB, rB, eB = pcall(function()
      -- make the dev battle look like a rolled grass encounter (mods key backdrops off checkpointOrigin)
      local B = require("src.battle.BattleState")
      if not B.__dev_wrapped then
        B.__dev_wrapped = true
        local orig = B.newWild
        B.newWild = function(...) local b = orig(...); b.checkpointOrigin = { kind = "wild_encounter", map = "PALLET_TOWN" }; return b end
      end
      return require("src.world.WorldAPI").new(Game, "dev"):startWildBattle(DEV_BATTLE.species, DEV_BATTLE.level)
    end)
    log("dev: startWildBattle -> " .. tostring(okB) .. " " .. tostring(rB) .. " " .. tostring(eB))
  end
  if DEV_RESTART_AT and frames == DEV_RESTART_AT then
    log("dev: requesting restart via HostShell.restart")
    pcall(require("src.core.HostShell").restart)
  end
  if audioM and audioM.enabled then local ta = os.clock(); audioM.update(); aud_sum = (aud_sum or 0) + (os.clock() - ta) end
  if frames % 120 == 0 then memory_guard() end
  if LIVE_REPORT and (frames == 600 or frames == 1800 or frames == 3600) then
    local before = collectgarbage("count"); collectgarbage("collect"); collectgarbage("collect")
    local after = collectgarbage("count")
    local h, m = 0, 0
    if BYTECODE_STATS then h, m = BYTECODE_STATS() end
    log(string.format("LIVE REPORT frame %d: lua heap %.1f MB before full GC, %.1f MB live after (garbage %.1f MB); bytecode hits=%d misses=%d", frames, before / 1024, after / 1024, (before - after) / 1024, h, m))
  end
  ps2.gfx.clear(0, 0, 0)
  ps2.gfx.scissor()
  if love.__ps2_beginframe then love.__ps2_beginframe() end
  if frames == 600 then lp_trace(0) end
  if DEV_TRACE_AT and frames == DEV_TRACE_AT then lp_trace(120) end
  local ok, err = pcall(function()
    local t0 = os.clock()
    do local ow = Game.overworld; local mp = ow and ow.map; local id = mp and (mp.id or mp.name)
      if id ~= last_map then local pl = ow and ow.player; log(string.format("frame %d map change -> %s cell=%s,%s", frames, tostring(id), tostring(pl and pl.cellX), tostring(pl and pl.cellY))); last_map = id end end
    -- Fixed-timestep logic with catch-up: video frames are locked to vsync (16.7 ms), but a scene that cannot hold 60 fps lands on
    -- every second vsync (33 ms). One update per drawn frame would then play at half speed; instead run as many 1/60 s logic
    -- steps as real time has passed (at most 4, dropping the rest after a long stall such as a map load).
    local STEP = 1 / 60
    local tnow = os.clock()
    if not logic_last then logic_last = tnow - STEP end
    local frame_dt = tnow - logic_last
    logic_acc = math.min((logic_acc or 0) + frame_dt, 5 * STEP)
    logic_last = tnow
    -- A single late frame (map load, brief stall) is a hiccup, not a slow scene: running 2 updates in the next frame would cost 2.3 ms
    -- more, push THAT frame over budget too, and lock the game at 30 fps. So only catch up after 6 consecutive late frames;
    -- before that, run one step and drop the backlog.
    if frame_dt > STEP * 1.5 then late_streak = (late_streak or 0) + 1 else late_streak = 0 end
    local nsteps = 0
    -- Catch-up doubles the update cost of a frame that is already late, so a scene that could hold 60 fps (one update + one draw
    -- fits in 16.7 ms) would stay locked at 30 once it dipped. After 45 consecutive catch-up frames, run ONE step for a frame
    -- (dropping the backlog, about 17 ms of game time) as a probe: if a single step fits, the next frame lands on 16.7 ms again.
    local maxsteps = (late_streak >= 6) and 4 or 1
    if maxsteps == 1 then logic_acc = math.min(logic_acc, STEP) end
    if (slow_streak or 0) >= 45 then maxsteps = 1; slow_streak = 0; logic_acc = math.min(logic_acc, STEP) end
    while logic_acc >= STEP - 0.0015 and nsteps < maxsteps do
      if autopilot then autopilot.update() end
      Game:update(STEP)
      logic_acc = logic_acc - STEP; nsteps = nsteps + 1
    end
    logic_steps = (logic_steps or 0) + nsteps
    if nsteps >= 2 then slow_streak = (slow_streak or 0) + 1 elseif nsteps == 1 then slow_streak = 0 end
    local t1 = os.clock()
    Game:draw()
    local t2 = os.clock()
    prof_u = (prof_u or 0) + (t1 - t0); prof_d = (prof_d or 0) + (t2 - t1)
    local work = (t2 - t0) * 1000 -- Lua-side frame work in ms (update + draw), spike tracking against the 16.7 ms budget
    if work > (prof_max or 0) then prof_max = work end
    if work > 14 then prof_over = (prof_over or 0) + 1 end
    if work > 60 then log(string.format("SPIKE frame %d: update=%.0f ms draw=%.0f ms", frames, (t1 - t0) * 1000, (t2 - t1) * 1000)) end
    if PS2_SPIKES and stg then
      if work > 15.5 and frames > 600 then
        local parts = {}
        for k, v in pairs(stg) do if v > 0.7 then parts[#parts + 1] = string.format("%s=%.1f", k, v) end end
        table.sort(parts)
        log(string.format("USPIKE f=%d update=%.1f draw=%.1f steps=%d | %s", frames, (t1 - t0) * 1000, (t2 - t1) * 1000, nsteps, table.concat(parts, " ")))
      end
      for k in pairs(stg) do stg[k] = nil end
    end
  end)
  if not ok then
    failed = true
    bars[#bars + 1] = { 220, 40, 40 }
    log("frame error: " .. tostring(err))
  end
  frames = frames + 1
  -- Periodic stats are console printf calls; under PCSX2 a burst of about 15 lines costs about 280 ms, a visible hitch every
  -- 2 seconds. Quiet by default: create runtime/stats.flag to turn them on for profiling.
  if STATS and frames % 120 == 0 then log("frames=" .. frames .. " " .. mem()) end
  if STATS and frames % 120 == 0 then
    skip_period = true -- do not count the logging frame itself in the frame-period spike tracking
    local n, bytes, flushes, uploads, dbms, dbemit, dbcull, dbcalls, tImg, nImg, tRect, nRect, tExec, tSync, dbraised, bxms, bxq, bxn, sceneryBytes, sceneryPeak, sceneryPacket, sceneryFlushes = ps2.gfx.stats()
    do local g3 = ps2.gfx3d; if g3 and g3.stats then local _, gt, gc, gd, gms = g3.stats(); if gd and gd > 0 then log(string.format("gfx3d per frame: %.2f ms, %d draws, %d tris drawn, %d culled", (gms or 0) / 120, gd // 120, gt // 120, gc // 120)) end end end
    if sceneryBytes then log(string.format("scenery bytes=%d peak=%d profiled packet bytes/120f=%d queue flushes=%d", sceneryBytes, sceneryPeak, sceneryPacket, sceneryFlushes)) end
    if bxq and bxq > 0 then log(string.format("boxes per frame: %.2f ms, %d quads, %d boxes (%.1f us/quad)", bxms / 120, bxq // 120, bxn // 120, bxms * 1000 / bxq)) end
    if audioM and audioM.enabled then local c, u, nc, cb, sr, okk, av, qd, pk, starved, cbf, pb, pu = ps2.audio.stats(); log(string.format("audio: fills=%d fillUs=%d ", pb or 0, pu or 0) .. string.format("chunks=%d underruns=%d clips=%d clipKB=%d shortReads=%d ok=%s avail=%d queued=%d peak=%d starved=%d cbFills=%d music=%s", c, u, nc, cb // 1024, sr, tostring(okk), av or -1, qd or -1, pk or -1, starved or -1, cbf or -1, tostring(ps2.audio.music_playing()))) end
    log(string.format("native ms/frame: image=%.2f (%d calls/f) rect=%.2f (%d calls/f) batch=%.2f queue_exec=%.2f sync_flip=%.2f  lua gc=%dKB", (tImg or 0) / 120, (nImg or 0) // 120, (tRect or 0) / 120, (nRect or 0) // 120, (dbms or 0) / 120, (tExec or 0) / 120, (tSync or 0) / 120, collectgarbage("count") // 1))
    log(string.format("drawbatch: %.1f ms per 120f, calls=%d emitted=%d culled=%d raisedTiles/frame=%.0f", dbms or 0, dbcalls or 0, dbemit or 0, dbcull or 0, (dbraised or 0) / 120))
    log("window overlays drawn (per 120f): " .. tostring(love.__ps2_overlays and love.__ps2_overlays() or -1))
    do local k = love.__ps2_counts and love.__ps2_counts() or {}; log(string.format("per-120f draws: img=%d batches=%d batchSprites=%d rects=%d skipped=%d", k[1] or 0, k[2] or 0, k[3] or 0, k[4] or 0, k[5] or 0)) end
    local c = require_love_counts and require_love_counts() or {}
    log(string.format("draws img=%s noid=%s rect=%s canvas=%s", tostring(c.img), tostring(c.noid), tostring(c.rect), tostring(c.canvas)))
    for k in pairs(c) do c[k] = 0 end
    do local ow = Game.overworld; local pl = ow and ow.player; local mp = ow and ow.map
      if pl then log(string.format("pos map=%s cell=%s,%s moving=%s", tostring(mp and (mp.id or mp.name)), tostring(pl.cellX), tostring(pl.cellY), tostring(pl.moving))) end end
    local top = Game.stack and Game.stack.top and Game.stack:top()
    log("top state: " .. tostring(top and (top.name or top.id or top.kind)) .. " overworld=" .. tostring(Game.overworld ~= nil))
    do local arena, used, free, brk = ps2.mem.heap(); log(string.format("EE heap: arena=%.1fMB used=%.1fMB freeInArena=%.1fMB break=0x%x (32MB RAM: top=0x2000000, headroom~%.1fMB)", arena/1048576, used/1048576, free/1048576, brk, (0x2000000 - brk)/1048576)) end
    if PS2_HOOKPROF then
      local rows = {}
      for k, v in pairs(PS2_HOOKPROF) do rows[#rows + 1] = { k, v.t * 1000 / 120, v.n / 120 } end
      table.sort(rows, function(a, b) return a[2] > b[2] end)
      local out = {}
      for i = 1, math.min(14, #rows) do out[#out + 1] = string.format("%s=%.2fms(%.1f/f)", rows[i][1], rows[i][2], rows[i][3]) end
      log("HOOKPROF self ms/frame: " .. table.concat(out, " | "))
      do
        local rr = {}
        for k, v in pairs(PS2_REQCOUNT) do rr[#rr + 1] = { k, v / 120 } end
        table.sort(rr, function(a, b) return a[2] > b[2] end)
        local o2 = {}
        for i = 1, math.min(14, #rr) do o2[#o2 + 1] = string.format("%s=%.1f/f", rr[i][1], rr[i][2]) end
        log("REQPROF: " .. table.concat(o2, " | "))
        for k in pairs(PS2_REQCOUNT) do PS2_REQCOUNT[k] = nil end
      end
      for k in pairs(PS2_HOOKPROF) do PS2_HOOKPROF[k] = nil end
    end
    log(string.format("frame period avg=%.1f ms max=%.1f ms (16.7 = 60 fps, 33.3 = 30 fps); logic steps per 120 frames=%d; total EE work per frame (before flip) avg=%.1f max=%.1f ms (audio update %.2f ms)", (period_sum or 0) * 1000 / 120, (period_max or 0) * 1000, logic_steps or 0, (work_sum or 0) / 120, work_max or 0, (aud_sum or 0) * 1000 / 120)); logic_steps, work_sum, work_max, aud_sum = 0, 0, 0, 0; period_sum, period_max = 0, 0
    log(string.format("avg ms/frame update=%.1f draw=%.1f  worst=%.1f frames>14ms=%d/120", (prof_u or 0) * 1000 / 120, (prof_d or 0) * 1000 / 120, prof_max or 0, prof_over or 0)); prof_u, prof_d, prof_max, prof_over = 0, 0, 0, 0
    log(string.format("gfx images=%d ramKB=%d poolFlushes=%d uploads=%d", n, bytes // 1024, flushes, uploads))
  end
  do
    local w = (os.clock() - (frame_t or os.clock())) * 1000; work_sum = (work_sum or 0) + w; if w > (work_max or 0) then work_max = w end
    -- Budget governor for the 3D world (mod ps2_3d_world): EE work per frame must stay under about 15 ms to hold 60 fps with jitter margin.
    -- WORLD_Q is the detail level the native renderer is allowed: 3 = everything, 2 = no side walls, 1 = no shadows, 0 = flat ground.
    -- It steps down quickly when the smoothed work is over budget and back up slowly (with a growing back-off after a failed
    -- recovery), so a heavy map settles on the best level it can afford instead of dropping frames.
    if PS2_SPIKES and w > 16.0 and PS2_FRAME > 600 then log(string.format("WSPIKE f=%d w=%.1f q=%d", PS2_FRAME, w, WORLD_Q or 3)) end -- dev: frames whose EE work passes the 60 fps budget
    local wc = w > 24 and 24 or w -- one hitch (a map load) must not look like sustained load
    WORK_EMA = WORK_EMA and (WORK_EMA * 0.97 + wc * 0.03) or wc
    SPK_EMA = (SPK_EMA or 0) * 0.995 + (w > 15.8 and 0.005 or 0) -- share of frames (over about 200) that went past the 60 fps budget
    DQ, WORLD_COOL, WORLD_BACK, WORLD_STABLE = DQ or 5, (WORLD_COOL or 0) - 1, WORLD_BACK or 1, (WORLD_STABLE or 0) + 1
    local Tl = package.loaded["src.render.Tilt"]
    -- Real hardware (booted from usb/mmce/mc, not the emulator's host:): the EE runs this Lua slower than PCSX2, so the governor
    -- kept shedding the 3D world down to flat ground. Keep the full picture there (frame rate follows) unless runtime/governor.flag
    -- exists. Governor decisions are appended to <root>/governor.txt so a hardware run can be read back from the USB stick.
    if GOVERNOR_ON == nil then GOVERNOR_ON = (root:sub(1, 5) == "host:") or ps2.fs.read(root .. "/runtime/governor.flag") ~= nil end
    if not GOVERNOR_ON then
      DQ = 5
      if Tl and Tl.budgetLevel then Tl.setBudgetLevel(nil) end
      if (PS2_FRAME or 0) % 600 == 0 and (PS2_FRAME or 0) > 0 then
        pcall(ps2.fs.append, root .. "/governor.txt", string.format("f=%d work=%.1fms late=%.1f%% tilt=%s world=%s\n", PS2_FRAME or 0, WORK_EMA or 0, (SPK_EMA or 0) * 100, tostring(Tl and Tl.level), tostring(Tl and Tl.ps2_world and Tl.ps2_world.enabled)))
      end
    end
    if GOVERNOR_ON and Tl and (Tl.angle or 0) > 0 then
      -- Detail states, shed in this order when the smoothed work stays above 13.8 ms (the frame budget is 16.7 ms and late frames start at about 14 ms of average work) (the share of late frames, SPK_EMA, is only logged: shedding detail did
      -- not remove those spikes in measurements, it just cost the picture):
      --   5 everything | 4 no side walls | 3 no shadows either | 2 also no 3D characters (flat sprites) | 1 flat ground (the 3D world off).
      -- State 1 is only for real overload (smoothed work above 17 ms): stepping the volumes in and out as the load wobbles reads as the world
      -- flickering between 2D and 3D. Recovery is slow, with a growing back-off after a failed recovery.
      local floorDQ = WORK_EMA > 20.0 and 1 or 2   -- 5/4 full props, 3 lite props, 2 bare props, 1 flat: flat only for a real overload -- the 3D characters cost about 0.3 ms: shedding them gains little and reads as flicker
      local map = Game and Game.overworld and Game.overworld.map
      local mapId = map and map.id
      if WORLD_TILT_MAP ~= mapId then
        WORLD_TILT_MAP = mapId
        if Tl.budgetLevel then Tl.setBudgetLevel(nil) end
        WORLD_COOL = math.max(WORLD_COOL, 120)
      end
      local level = Tl.budgetLevel or Tl.level
      if (floorDQ == 1 or (DQ <= 2 and WORK_EMA > (level >= 3 and 14.2 or 13.1))) and PS2_FRAME > 900 and level >= 2 and WORLD_COOL <= 0 then
        Tl.setBudgetLevel(level - 1)
        WORLD_COOL = 600
        log(string.format("tilt governor: capped at %d, selected %d", level - 1, Tl.level))
      elseif Tl.budgetLevel and WORK_EMA < 12.4 and WORLD_COOL <= 0 then
        local nextLevel = level + 1
        if nextLevel >= Tl.level then Tl.setBudgetLevel(nil) else Tl.setBudgetLevel(nextLevel) end
        WORLD_COOL = 600
        log(string.format("tilt governor: recovered to %d, selected %d", Tl.budgetLevel or Tl.level, Tl.level))
      elseif WORK_EMA > 13.8 and DQ > floorDQ and WORLD_COOL <= 0 then
        DQ = DQ - 1; WORLD_COOL = 90; WORLD_BACK = math.min(WORLD_BACK * 2, 8); WORLD_STABLE = 0
        log(string.format("detail governor: work %.1f ms, %.1f%% late frames -> state %d (tilt level %s)", WORK_EMA, SPK_EMA * 100, DQ, tostring(Tl.level)))
      elseif WORK_EMA < 12.4 and DQ < 5 and WORLD_COOL <= 0 then
        DQ = DQ + 1; WORLD_COOL = 240 * WORLD_BACK; WORLD_STABLE = 0
        log(string.format("detail governor: work %.1f ms, %.1f%% late frames -> state %d (tilt level %s)", WORK_EMA, SPK_EMA * 100, DQ, tostring(Tl.level)))
      elseif WORLD_STABLE > 1800 and WORLD_BACK > 1 then WORLD_BACK = 1 end
    end
    WORLD_Q = DQ >= 5 and 3 or (DQ == 4 and 2 or (DQ >= 2 and 1 or 0)) -- read by the canvas hook (world detail)
    VCHAR_OK = DQ >= 3                                                   -- read by the billboard wrapper (3D characters)
  end
  if failed then draw_status() else ps2.gfx.flip() end
end
