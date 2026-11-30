-- Host-side audio cache renderer for the PS2 port (uses upstream's own Lua chip synth).
--
-- Real-time Lua synthesis (~0.08 s CPU per audio second on a desktop, several times worse on the EE)
-- does not fit in the PS2 frame budget, so music, sound effects and cries are rendered here once and
-- streamed/mixed natively on the console. Output (private, derived from the user's ROM; never commit):
--   <out>/index.lua            rate + per-name metadata
--   <out>/music/<song>.pcm     raw signed 16-bit little-endian mono
--   <out>/sfx/<name>.pcm
--   <out>/cry/<species>.pcm
--
-- Usage (from upstream/):
--   POKEPORT_AUDIO_RATE=22050 ../build/host/lua54f.exe ../tools/ps2_asset_packer/render_audio.lua <out_dir> [filter]
local outDir, filter = arg[1], arg[2]
local effectsOnly = filter == "@effects" -- re-render sfx + cries only, keep the music entries
if effectsOnly then filter = nil end
assert(outDir, "usage: render_audio.lua <out_dir> [name-filter]")
package.path = "./?.lua;./?/init.lua;" .. package.path
dofile("../runtime/compat51.lua").install()
love = require("tests.love_stub"); _G.POKEPORT_TEST_CHILD = true

-- minimal SoundData: float samples, interleaved
love.sound = love.sound or {}
love.sound.newSoundData = function(count, rate, bits, channels)
  local d = { n = count, rate = rate, ch = channels or 1, s = {} }
  -- LOVE: setSample(i, value) for mono, setSample(i, channel, value) otherwise (channel is 1-based)
  function d:setSample(i, a, b)
    if b ~= nil then self.s[i * self.ch + (a - 1)] = b else self.s[i] = a end
  end
  function d:getSample(i, c) return self.s[i * self.ch + ((c or 1) - 1)] or 0 end
  function d:getSampleCount() return self.n end
  function d:getChannelCount() return self.ch end
  function d:getSampleRate() return self.rate end
  return d
end

local Data = require("src.core.Data"); Data:load()
local A = Data.audio
do
  local f = assert(io.open("assets/generated/audio/programs.bin", "rb"))
  A.programBytes = f:read("a"); f:close()
end
local ChipSynth = require("src.core.ChipSynth")
local RATE = ChipSynth.SAMPLE_RATE
print("render rate", RATE)

local IS_WIN = package.config:sub(1, 1) == "\\"   -- Windows or POSIX shell
local function mkdir(p)
  if host_mkdir then host_mkdir(p); return end   -- WebAssembly build: native helper, no shell
  if IS_WIN then os.execute('mkdir "' .. p:gsub("/", "\\") .. '" 2>nul')
  else os.execute('mkdir -p "' .. p .. '"') end
end
mkdir(outDir); mkdir(outDir .. "/music"); mkdir(outDir .. "/sfx"); mkdir(outDir .. "/cry")

local function writePcm(path, samples, n)
  local out, buf = {}, {}
  for i = 1, n do
    local v = samples[i]
    v = math.floor(v * 32767 + 0.5)
    if v > 32767 then v = 32767 elseif v < -32768 then v = -32768 end
    buf[#buf + 1] = string.pack("<i2", v)
    if #buf >= 4096 then out[#out + 1] = table.concat(buf); buf = {} end
  end
  out[#out + 1] = table.concat(buf)
  local f = assert(io.open(path, "wb")); f:write(table.concat(out)); f:close()
end

local function safeName(s) return (tostring(s):gsub("[^%w_%-]", "_")) end
local function lit(v) return string.format("%q", v) end

local index = { music = {}, sfx = {}, cry = {} }
-- a filtered run must not drop the entries of everything it did not re-render: seed from the existing index
if filter or effectsOnly then
  local okOld, old = pcall(dofile, outDir .. "/index.lua")
  if okOld and type(old) == "table" then
    for _, g in ipairs({ "music", "sfx", "cry" }) do for k, v in pairs(old[g] or {}) do index[g][k] = v end end
  end
end

-- ------------------------------------------------------------------ music
local function sigOf(ch)
  local parts = { tostring(ch.bank), tostring(ch.address) }
  for _, c in ipairs(ch.callStack or {}) do
    parts[#parts + 1] = type(c) == "table" and (tostring(c.address or c[1]) .. "/" .. tostring(c.bank or c[2])) or tostring(c)
  end
  local keys = {}
  for k in pairs(ch.loopCounts or {}) do keys[#keys + 1] = k end
  table.sort(keys)
  for _, k in ipairs(keys) do parts[#parts + 1] = k .. "=" .. tostring(ch.loopCounts[k]) end
  return table.concat(parts, ",")
end

local MAX_SECONDS = 240
local function renderSong(name, def)
  local engine = ChipSynth.newEngine(Data, def, { allowLoops = true })
  local Channel = getmetatable(engine.channels[1])
  local cur = 0
  local seen = {}    -- per channel: sig -> first sample index
  local period = {}  -- per channel: { start, endd }
  local orig = Channel.nextEvent
  Channel.nextEvent = function(self, ...)
    local id = self.number or tostring(self)
    local s = sigOf(self)
    local t = seen[self]
    if not t then t = {}; seen[self] = t end
    local first = t[s]
    if first == nil then t[s] = cur
    elseif not period[self] then period[self] = { first, cur } end
    return orig(self, ...)
  end
  local samples, n = {}, 0
  local limit = MAX_SECONDS * RATE
  local nch = #engine.channels
  local loopEnd, loopStart
  local finished = false
  local sampleFn = engine.sample
  while n < limit do
    cur = n
    n = n + 1
    samples[n] = sampleFn(engine)
    if (n & 1023) == 0 then
      if engine:finished() then finished = true; break end
      -- all active channels have completed one loop period?
      local count, lastStart, maxP, lastEnd = 0, 0, 0, 0
      for _, ch in ipairs(engine.channels) do
        local p = period[ch]
        if p then
          count = count + 1
          if p[1] > lastStart then lastStart = p[1] end
          if p[2] - p[1] > maxP then maxP = p[2] - p[1] end
          if p[2] > lastEnd then lastEnd = p[2] end
        end
      end
      local alive = 0
      for _, ch in ipairs(engine.channels) do if not ch.ended then alive = alive + 1 end end
      if alive == 0 then finished = true; break end -- every channel ran off the end: a jingle, not a loop
      if count > 0 and count >= alive then
        loopStart, loopEnd = lastStart, lastStart + maxP
        if n >= loopEnd then break end
      end
    end
  end
  Channel.nextEvent = orig
  if finished then
    return samples, n, nil, nil
  end
  if loopEnd then
    return samples, math.min(n, loopEnd), loopStart, math.min(n, loopEnd)
  end
  return samples, n, 0, n -- never repeated within the cap: loop the whole render
end

local songs = {}
for name in pairs(A.songs or {}) do songs[#songs + 1] = name end
table.sort(songs)
for _, name in ipairs(songs) do
  if not effectsOnly and (not filter or name:find(filter, 1, true)) then
    local ok, samples, n, ls, le = pcall(renderSong, name, A.songs[name])
    if not ok then
      print("MUSIC FAIL", name, samples)
    else
      writePcm(outDir .. "/music/" .. safeName(name) .. ".pcm", samples, n)
      index.music[name] = { file = "music/" .. safeName(name) .. ".pcm", samples = n, loopStart = ls, loopEnd = le }
      print(("music %-40s %7.1fs loop=%s"):format(name, n / RATE, ls and (("%.1f-%.1f"):format(ls / RATE, le / RATE)) or "no"))
    end
  end
end

-- ------------------------------------------------------------------ effects
local function renderEffect(header, options)
  local sd = ChipSynth.renderEffectData(Data, header, options)
  if not sd then return nil end
  local ch = sd.ch or 1
  local n = sd.n
  local mono = {}
  for i = 0, n - 1 do
    if ch == 1 then mono[i + 1] = sd.s[i] or 0
    else
      local sum = 0
      for c = 0, ch - 1 do sum = sum + (sd.s[i * ch + c] or 0) end
      mono[i + 1] = sum / ch
    end
  end
  return mono, n
end

local names = {}
for name in pairs(A.sfx or {}) do names[#names + 1] = name end
table.sort(names)
for _, name in ipairs(names) do
  if not filter or name:find(filter, 1, true) then
    local header = A.sfx[name]
    local ok, samples, n = pcall(renderEffect, header, { frequencyOffset = 0, frameTicks = 0x80 + 0x80 })
    if ok and samples then
      writePcm(outDir .. "/sfx/" .. safeName(name) .. ".pcm", samples, n)
      index.sfx[name] = { file = "sfx/" .. safeName(name) .. ".pcm", samples = n }
    else
      print("SFX FAIL", name, samples)
    end
  end
end
-- move-sound variants: every distinct (sfx, pitch, tempo) a move animation asks for (Data.moves[*].anim).
-- Key "<Name>@<pitch %02x><tempo %02x>" matches Sound.lua's moveKey; plainFrames (state-dependent) is left 0.
do
  local seen, count = {}, 0
  local moveNames = {}
  for mname in pairs(Data.moves or {}) do moveNames[#moveNames + 1] = mname end
  table.sort(moveNames)
  for _, mname in ipairs(moveNames) do
    local anim = Data.moves[mname].anim
    if anim and anim.sound and A.sfx[anim.sound] then
      local pitch, tempo = anim.pitch or 0, anim.tempo or 0x80
      if pitch ~= 0 or tempo ~= 0x80 then
        local key = ("%s@%02x%02x"):format(anim.sound, pitch, tempo)
        if not seen[key] and (not filter or anim.sound:find(filter, 1, true)) then
          seen[key] = true
          local ok, samples, n = pcall(renderEffect, A.sfx[anim.sound],
            { frequencyOffset = pitch, frameTicks = 0x80 + tempo })
          if ok and samples then
            local file = "sfx/" .. safeName(key) .. ".pcm"
            writePcm(outDir .. "/" .. file, samples, n)
            index.sfx[key] = { file = file, samples = n }
            count = count + 1
          else
            print("VARIANT FAIL", key, samples)
          end
        end
      end
    end
  end
  print("move-sound variants rendered:", count)
end
print("sfx rendered:", (function() local c = 0 for _ in pairs(index.sfx) do c = c + 1 end return c end)())

local species = {}
for name in pairs(A.cries or {}) do species[#species + 1] = name end
table.sort(species)
for _, sp in ipairs(species) do
  if not filter or sp:find(filter, 1, true) then
    local cry = A.cries[sp]
    local ok, samples, n = pcall(renderEffect, cry.chip and cry or cry.header,
      { frequencyOffset = cry.pitch, cryLength = cry.length })
    if ok and samples then
      writePcm(outDir .. "/cry/" .. safeName(sp) .. ".pcm", samples, n)
      index.cry[sp] = { file = "cry/" .. safeName(sp) .. ".pcm", samples = n, pitch = cry.pitch, length = cry.length }
    else
      print("CRY FAIL", sp, samples)
    end
  end
end
print("cries rendered:", (function() local c = 0 for _ in pairs(index.cry) do c = c + 1 end return c end)())

-- index.lua
local lines = { "return {", ("  rate = %d,"):format(RATE) }
for _, group in ipairs({ "music", "sfx", "cry" }) do
  lines[#lines + 1] = "  " .. group .. " = {"
  local keys = {}
  for k in pairs(index[group]) do keys[#keys + 1] = k end
  table.sort(keys)
  for _, k in ipairs(keys) do
    local e = index[group][k]
    local parts = { "file = " .. lit(e.file), "samples = " .. e.samples }
    if e.loopStart then parts[#parts + 1] = "loopStart = " .. e.loopStart; parts[#parts + 1] = "loopEnd = " .. e.loopEnd end
    if e.pitch then parts[#parts + 1] = "pitch = " .. e.pitch end
    if e.length then parts[#parts + 1] = "length = " .. e.length end
    lines[#lines + 1] = ("    [%s] = { %s },"):format(lit(k), table.concat(parts, ", "))
  end
  lines[#lines + 1] = "  },"
end
lines[#lines + 1] = "}"
local f = assert(io.open(outDir .. "/index.lua", "wb")); f:write(table.concat(lines, "\n"), "\n"); f:close()
print("wrote index")
