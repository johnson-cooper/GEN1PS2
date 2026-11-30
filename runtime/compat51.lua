-- Lua 5.1 / LuaJIT compatibility shims for running the Gen1Recomp engine on Lua 5.4 (PS2 port).
-- Original code for this port. Semantics follow LuaJIT BitOp: operands are normalised to signed
-- 32-bit integers and results are signed 32-bit.
local M = {}

local function tobit(x)
  x = math.tointeger(x) or math.tointeger(math.floor(x)) or 0
  x = x & 0xFFFFFFFF
  if x >= 0x80000000 then x = x - 0x100000000 end
  return x
end

local bit = {}
bit.tobit = tobit
function bit.bnot(a) return tobit(~tobit(a)) end
function bit.band(a, ...)
  a = tobit(a)
  for i = 1, select("#", ...) do a = a & tobit((select(i, ...))) end
  return tobit(a)
end
function bit.bor(a, ...)
  a = tobit(a)
  for i = 1, select("#", ...) do a = a | tobit((select(i, ...))) end
  return tobit(a)
end
function bit.bxor(a, ...)
  a = tobit(a)
  for i = 1, select("#", ...) do a = a ~ tobit((select(i, ...))) end
  return tobit(a)
end
function bit.lshift(a, n) return tobit((tobit(a) & 0xFFFFFFFF) << (tobit(n) & 31)) end
function bit.rshift(a, n) return tobit((tobit(a) & 0xFFFFFFFF) >> (tobit(n) & 31)) end
function bit.arshift(a, n)
  a, n = tobit(a), tobit(n) & 31
  return tobit(a >> n | ((a < 0 and n > 0) and (~0 << (32 - n)) or 0))
end
function bit.rol(a, n)
  a, n = tobit(a) & 0xFFFFFFFF, tobit(n) & 31
  return tobit((a << n) | (a >> (32 - n)))
end
function bit.ror(a, n) return bit.rol(a, 32 - (tobit(n) & 31)) end
function bit.bswap(a)
  a = tobit(a) & 0xFFFFFFFF
  return tobit(((a & 0xFF) << 24) | ((a & 0xFF00) << 8) | ((a >> 8) & 0xFF00) | (a >> 24))
end
function bit.tohex(a, n)
  n = n or 8
  local up = n < 0
  if up then n = -n end
  local s = string.format(up and "%08X" or "%08x", tobit(a) & 0xFFFFFFFF)
  return s:sub(-n)
end
M.bit = bit

function M.install(G)
  G = G or _G
  if not G.bit then G.bit = bit end
  if not package.loaded.bit then package.loaded.bit = bit end
  if not G.bit32 then G.bit32 = nil end
  G.unpack = G.unpack or table.unpack
  G.loadstring = G.loadstring or function(s, name) return load(s, name) end
  G.table.getn = G.table.getn or function(t) return #t end
  G.math.pow = G.math.pow or function(a, b) return a ^ b end
  G.math.mod = G.math.mod or math.fmod
  -- Lua 5.1/LuaJIT math functions that 5.4 dropped (no LUA_COMPAT_MATHLIB in the PS2 build)
  local m = G.math
  m.atan2 = m.atan2 or function(y, x) return math.atan(y, x) end
  m.cosh = m.cosh or function(x) return (math.exp(x) + math.exp(-x)) / 2 end
  m.sinh = m.sinh or function(x) return (math.exp(x) - math.exp(-x)) / 2 end
  m.tanh = m.tanh or function(x) local a, b = math.exp(x), math.exp(-x); return (a - b) / (a + b) end
  m.log10 = m.log10 or function(x) return math.log(x, 10) end
  m.frexp = m.frexp or function(x)
    if x == 0 then return 0, 0 end
    local e = math.floor(math.log(math.abs(x), 2)) + 1
    return x / 2.0 ^ e, e
  end
  G.math.ldexp = G.math.ldexp or function(m, e) return m * 2.0 ^ e end
  G.string.gfind = G.string.gfind or string.gmatch
  -- setfenv/getfenv for functions: Lua 5.4 stores the environment as the _ENV upvalue.
  -- Only function arguments are supported (level numbers are not).
  local function envIndex(f)
    for i = 1, 255 do
      local name = debug.getupvalue(f, i)
      if name == nil then return nil end
      if name == "_ENV" then return i end
    end
  end
  G.setfenv = G.setfenv or function(f, env)
    if type(f) ~= "function" then error("setfenv: only function arguments are supported", 2) end
    local i = envIndex(f)
    if i then
      debug.upvaluejoin(f, i, function() return env end, 1)
    end
    return f
  end
  G.getfenv = G.getfenv or function(f)
    if f == nil or type(f) ~= "function" then return G end
    local i = envIndex(f)
    if i then local _, v = debug.getupvalue(f, i); return v end
    return G
  end
  -- minimal `jit` table so `jit and jit.status` style probes do not crash
  if not G.jit then G.jit = nil end
  return M
end

return M
