-- Host probe: how fast does the Lua chip synth run, and what songs/sfx/cries exist? (run from upstream/)
package.path = "./?.lua;./?/init.lua;" .. package.path
dofile("../runtime/compat51.lua").install()
love = require("tests.love_stub"); _G.POKEPORT_TEST_CHILD = true
love.sound = love.sound or {}
love.sound.newSoundData = love.sound.newSoundData or function(n, rate, bits, ch)
  local d = { n = n, rate = rate, ch = ch, s = {} }
  function d:setSample(i, v) self.s[i] = v end
  function d:getSampleCount() return self.n end
  return d
end
local Data = require("src.core.Data"); Data:load()
local A = Data.audio
do local f = assert(io.open("assets/generated/audio/programs.bin", "rb")); A.programBytes = f:read("a"); f:close() end
local function count(t) local n = 0 for _ in pairs(t or {}) do n = n + 1 end return n end
print("audio keys:") for k, v in pairs(A) do print("  ", k, type(v) == "table" and count(v) or tostring(v)) end
local ChipSynth = require("src.core.ChipSynth")
print("sample rate", ChipSynth.SAMPLE_RATE)
local name, def = next(A.songs or {})
for n, d in pairs(A.songs or {}) do if n:find("PalletTown") then name, def = n, d end end
print("song", name, def and def.bank, def and def.address)
local t0 = os.clock()
local engine = ChipSynth.newEngine(Data, def, { allowLoops = true })
local N = ChipSynth.SAMPLE_RATE * 5
local acc = 0
for i = 1, N do acc = acc + engine:sample() end
print(("rendered 5s mono in %.2fs (host Lua 5.4 f32); finished=%s"):format(os.clock() - t0, tostring(engine:finished())))
