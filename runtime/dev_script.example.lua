-- Dev-only scripted pad input for PCSX2 smoke tests (frame numbers are bootstrap frame counts).
-- Masks use libpad bits: START 0x08, CROSS(A) 0x4000, CIRCLE(B) 0x2000, UP 0x10, DOWN 0x40.
local s = {
  { 240, 0x0008, 6 },   -- Start: skip intro
  { 700, 0x0008, 6 },   -- Start at title -> main menu
  { 900, 0x4000, 6 },   -- A: NEW GAME
}
for f = 1000, 3600, 20 do s[#s + 1] = { f, 0x4000, 6 } end -- mash A through Oak's speech
return s
