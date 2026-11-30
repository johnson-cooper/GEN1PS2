-- One-shot source patch (already applied): move-sound variants in the audio renderer + clip playback rate in the mixer.
local function patch(p, edits)
  local f = io.open(p, "rb"); local s = f:read("a"); f:close()
  for _, e in ipairs(edits) do
    local a, b = s:find(e[1], 1, true); assert(a, e[1])
    s = s:sub(1, a - 1) .. e[2] .. s:sub(b + 1)
  end
  f = io.open(p, "wb"); f:write(s); f:close()
end

patch("tools/ps2_asset_packer/render_audio.lua", {
  { 'print("sfx rendered:"', [[-- move-sound variants: every distinct (sfx, pitch, tempo) a move animation asks for (Data.moves[*].anim).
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
print("sfx rendered:"]] },
})

patch("native/ps2/audio.c", {
  { "typedef struct { int active; int clip; int pos; int vol; unsigned serial; } Voice;",
    "typedef struct { int active; int clip; unsigned pos; /* 16.16 fixed point */ unsigned step; int vol; unsigned serial; } Voice;" },
  { [[        for (int i = 0; i < n; i++) {
            if (vo->pos >= c->n) { vo->active = 0; break; }
            acc[i] += (c->pcm[vo->pos++] * vo->vol) >> 8;
        }]],
    [[        for (int i = 0; i < n; i++) {
            unsigned idx = vo->pos >> 16;
            if (idx >= (unsigned)c->n) { vo->active = 0; break; }
            int frac = (int)(vo->pos & 0xFFFF);
            int s0 = c->pcm[idx], s1 = (idx + 1 < (unsigned)c->n) ? c->pcm[idx + 1] : s0;
            int s = s0 + (((s1 - s0) * frac) >> 16); /* linear interpolation for pitch-shifted playback */
            acc[i] += (s * vo->vol) >> 8;
            vo->pos += vo->step;
        }]] },
  { "    double vol = luaL_optnumber(L, 2, 1.0);\n    lock();", "    double vol = luaL_optnumber(L, 2, 1.0);\n    double rate = luaL_optnumber(L, 3, 1.0);\n    if (rate < 0.25) rate = 0.25; else if (rate > 4.0) rate = 4.0;\n    lock();" },
  { "vo->active = 1; vo->clip = clip - 1; vo->pos = 0; vo->vol = (int)(vol * 256.0);",
    "vo->active = 1; vo->clip = clip - 1; vo->pos = 0; vo->step = (unsigned)(rate * 65536.0); vo->vol = (int)(vol * 256.0);" },
  { "for (int v = 1; v < MAX_VOICES; v++) if (voices[v].pos > voices[best].pos) best = v;",
    "for (int v = 1; v < MAX_VOICES; v++) if (voices[v].pos > voices[best].pos) best = v;" },
})

patch("runtime/audio_ps2.lua", {
  { "    self.voice = A.play(self.clip, self.vol)\n    if self.looping then loopers[self] = true end",
    "    self.voice = A.play(self.clip, self.vol, self.rate)\n    if self.looping then loopers[self] = true end" },
  { "  function ClipSource:setPitch() end", "  function ClipSource:setPitch(p) if type(p) == \"number\" and p > 0 then self.rate = p end end\n  function ClipSource:getPitch() return self.rate or 1 end" },
  { "  function ClipSource:clone() return setmetatable({ clip = self.clip, vol = self.vol, looping = self.looping }, ClipSource) end",
    "  function ClipSource:clone() return setmetatable({ clip = self.clip, vol = self.vol, looping = self.looping, rate = self.rate }, ClipSource) end" },
  { "      if src.voice == nil or not A.playing(src.voice) then src.voice = A.play(src.clip, src.vol) end",
    "      if src.voice == nil or not A.playing(src.voice) then src.voice = A.play(src.clip, src.vol, src.rate) end" },
  { [[  override("newSfx", function(d, name, pitch, tempo)
    local entry = index.sfx[name]
    if not entry then warnOnce("sfx:" .. tostring(name), "sfx not in cache: " .. tostring(name)); return nil end
    if (pitch or 0) ~= 0 or (tempo or 0) ~= 0 then
      warnOnce("sfxmod:" .. tostring(name), "sfx " .. tostring(name) .. " asked for pitch/tempo variant; playing the default")
    end
    return newClipSource(entry.file)
  end)]],
    [[  override("newSfx", function(d, name, pitch, tempo)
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
  end)]] },
})
print("patched")
