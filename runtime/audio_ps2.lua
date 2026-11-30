-- PS2 audio layer: replaces the engine's chip-synth entry points (src/core/ChipAudio.lua) with playback of a
-- host-prerendered PCM cache (see tools/ps2_asset_packer/render_audio.lua) through the native mixer (ps2.audio).
-- Real-time Lua synthesis does not fit the EE frame budget. Anything not in the cache (pitch/tempo-modified
-- effects, derived cries, the Rival alternate-start variant) is skipped silently with one log line.
-- Based on the Pokemon Gen 1 Recompilation Project by BOIS CLUB GAMES, LLC.
local M = {}

function M.install(love, ChipAudio, root, data)
  local A = ps2.audio
  local log = ps2.log
  local ok, err = A.init()
  if not ok then
    log("audio disabled: " .. tostring(err))
    M.enabled = false
    return false
  end
  local base = root .. "/audio_pcm/"
  local okIndex, index = pcall(dofile, base .. "index.lua")
  if not okIndex then
    log("audio cache missing (" .. tostring(index) .. "): run tools/ps2_asset_packer/render_audio.lua")
    M.enabled = false
    return false
  end
  M.enabled = true
  M.index = index
  log(string.format("audio cache: %d Hz, %d songs, %d sfx, %d cries", index.rate,
    (function() local n = 0 for _ in pairs(index.music) do n = n + 1 end return n end)(),
    (function() local n = 0 for _ in pairs(index.sfx) do n = n + 1 end return n end)(),
    (function() local n = 0 for _ in pairs(index.cry) do n = n + 1 end return n end)()))

  local warned = {}
  local function warnOnce(key, msg)
    if not warned[key] then warned[key] = true; log("audio: " .. msg) end
  end

  -- ---- clip sources (effects, cries, alarm) ----
  local clipCache = {}
  local function loadClip(file)
    local c = clipCache[file]
    if c == nil then
      c = A.load(base .. file) or false
      clipCache[file] = c
    end
    return c
  end

  local loopers = {} -- looping clip sources that must be retriggered when their voice ends
  local ClipSource = {}
  ClipSource.__index = ClipSource
  function ClipSource:play()
    if self.voice and A.playing(self.voice) then return true end
    self.voice = A.play(self.clip, self.vol, self.rate)
    if self.looping then loopers[self] = true end
    return true
  end
  function ClipSource:stop()
    if self.voice then A.stop(self.voice); self.voice = nil end
    loopers[self] = nil
  end
  function ClipSource:pause() self:stop() end
  function ClipSource:resume() self:play() end
  function ClipSource:isPlaying() return self.voice ~= nil and A.playing(self.voice) end
  function ClipSource:setVolume(v) self.vol = v; if self.voice then A.volume(self.voice, v) end end
  function ClipSource:getVolume() return self.vol end
  function ClipSource:setLooping(b) self.looping = b and true or false; if not b then loopers[self] = nil end end
  function ClipSource:isLooping() return self.looping end
  function ClipSource:clone() return setmetatable({ clip = self.clip, vol = self.vol, looping = self.looping, rate = self.rate }, ClipSource) end
  function ClipSource:setPitch(p) if type(p) == "number" and p > 0 then self.rate = p end end
  function ClipSource:getPitch() return self.rate or 1 end
  function ClipSource:seek() end
  function ClipSource:tell() return 0 end
  function ClipSource:release() self:stop() end
  function ClipSource:getDuration() return 0 end
  function ClipSource:type() return "Source" end
  function ClipSource:typeOf(t) return t == "Source" or t == "Object" end
  local function newClipSource(file)
    local c = loadClip(file)
    if not c then return nil end
    return setmetatable({ clip = c, vol = 1, looping = false }, ClipSource)
  end

  -- ---- music source ----
  local MusicSource = {}
  MusicSource.__index = MusicSource
  function MusicSource:play() self.paused = false; A.music_pause(false) return true end
  function MusicSource:stop() if M.current == self then A.music_stop(); M.current = nil end end
  function MusicSource:pause() A.music_pause(true) end
  function MusicSource:resume() A.music_pause(false) end
  function MusicSource:isPlaying() return M.current == self and A.music_playing() end
  function MusicSource:setVolume(v) self.vol = v; if M.current == self then A.music_volume(v) end end
  function MusicSource:getVolume() return self.vol end
  function MusicSource:setLooping() end
  function MusicSource:isLooping() return true end
  function MusicSource:setPitch() end
  function MusicSource:seek() end
  function MusicSource:tell() return 0 end
  function MusicSource:release() self:stop() end
  function MusicSource:clone() return self end
  function MusicSource:type() return "Source" end
  function MusicSource:typeOf(t) return t == "Source" or t == "Object" end
  M.current = nil

  -- reverse lookup: song header -> name
  local songByAddr
  local function songName(header)
    if not songByAddr then
      songByAddr = {}
      for name, def in pairs(data.audio.songs or {}) do
        if def.bank and def.address then songByAddr[def.bank .. ":" .. def.address] = name end
      end
    end
    return header and header.bank and songByAddr[header.bank .. ":" .. header.address]
  end

  -- ---- ChipAudio overrides ----
  local keep = {}
  local function override(name, fn) keep[name] = true; ChipAudio[name] = fn end

  override("playMusic", function(d, header, allowLoops)
    local name = songName(header)
    local entry = name and index.music[name]
    if not entry then
      warnOnce("song:" .. tostring(name or (header and header.address)), "song not in cache: " .. tostring(name or "?"))
      return nil, "not cached"
    end
    local loop = allowLoops ~= false and entry.loopStart ~= nil
    log(string.format("audio: music %s loop=%s", name, tostring(loop)))
    local okm, merr = A.music(base .. entry.file, entry.samples, entry.loopStart or 0, entry.loopEnd or entry.samples, loop, 1.0)
    if not okm then return nil, merr end
    local src = setmetatable({ vol = 1 }, MusicSource)
    M.current = src
    return src
  end)
  override("stopMusic", function() A.music_stop(); M.current = nil end)
  override("currentSource", function() return M.current end)
  override("holdMusic", function(held) A.music_pause(held and true or false) end)
  override("isSuspended", function() return false end)
  override("setSuspended", function() end)
  override("update", function() end)
  override("ensureMusicPlaying", function() end)
  override("awaitingFirstBuffer", function() return false end)
  override("applyOptions", function() return false end)
  override("setStereo", function() end)
  override("getStereo", function() return false end)
  override("prepareMusic", function() return false end)
  override("prewarmSfx", function() return false end)
  override("prewarmCry", function() return false end)
  override("pumpEffects", function() end)
  override("prewarmPinned", function(fn, ...) if fn then return fn(...) end end)
  override("prewarmFront", function(fn, ...) if fn then return fn(...) end end)
  override("shutdown", function() A.music_stop() end)
  override("invalidate", function() end)
  override("rebuildPlayback", function() end)
  override("stats", function() return {} end)

  override("newSfx", function(d, name, pitch, tempo)
    pitch = pitch or 0
    tempo = tempo or 0x80
    local entry
    if pitch ~= 0 or tempo ~= 0x80 then
      local vkey = ("%s@%02x%02x"):format(name, pitch, tempo)
      entry = index.sfx[vkey]
      if not entry then
        warnOnce("sfxmod:" .. vkey, "sfx variant not in cache: " .. vkey .. " (playing the default)")
      end
    end
    entry = entry or index.sfx[name]
    if not entry then warnOnce("sfx:" .. tostring(name), "sfx not in cache: " .. tostring(name)); return nil end
    return newClipSource(entry.file)
  end)
  override("newCry", function(d, species, resolved)
    local entry = index.cry[species]
    if not entry then warnOnce("cry:" .. tostring(species), "cry not in cache: " .. tostring(species)); return nil end
    if resolved and (resolved.pitch ~= entry.pitch or resolved.length ~= entry.length) then
      warnOnce("crymod:" .. tostring(species), "derived cry variant for " .. tostring(species) .. "; playing the base cry")
    end
    return newClipSource(entry.file)
  end)
  override("newLowHealthAlarm", function()
    local s = newClipSource("alarm.pcm")
    if s then s.looping = true end
    return s
  end)

  -- everything else in ChipAudio would touch love.thread / love.audio queues: neutralise it
  for k, v in pairs(ChipAudio) do
    if type(v) == "function" and not keep[k] then ChipAudio[k] = function() end end
  end

  -- ---- love.audio / love.sound surface used by Music.lua and Sound.lua ----
  local DummySource = {}
  DummySource.__index = function(t, k) return function() return nil end end
  love.audio = love.audio or {}
  love.audio.newSource = function(src, mode)
    warnOnce("newSource", "love.audio.newSource(" .. type(src) .. ") is not supported (only the prerendered cache is)")
    return nil, "unsupported"
  end
  love.audio.newQueueableSource = function() return setmetatable({}, DummySource) end
  love.audio.stop = function() A.music_stop() end
  love.audio.setVolume = function(v) A.master(v) end
  love.audio.getVolume = function() return 1 end
  love.audio.pause = function() end
  love.audio.play = function() end
  love.audio.getActiveSourceCount = function() return 0 end

  -- per-frame: top up the audsrv queue and retrigger looping effects
  -- A.update costs about 2.7 ms (two audio-library RPCs, a PCM queue DMA and a host file read per call). The queue holds about 230 ms
  -- of audio and a low-data callback tops it up as well, so topping up every 8th frame (133 ms, up to 8 chunks per call) is enough.
  local tick = 0
  function M.update()
    tick = tick + 1
    -- the music ring refill is level-based and cheap when the ring is full, so it runs every frame: a slow frame rate must not starve it
    local r = A.update()
    if tick % 4 ~= 0 then return 0 end
    for src in pairs(loopers) do
      if src.voice == nil or not A.playing(src.voice) then src.voice = A.play(src.clip, src.vol, src.rate) end
    end
    return r
  end
  return true
end

return M
