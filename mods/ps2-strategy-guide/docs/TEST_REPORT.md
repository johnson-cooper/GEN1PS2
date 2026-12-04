# Test report (2026-12-04)

## Desktop harness (`tests/run.lua`, real game data, stubbed drawing)
918818 checks, 0 failures: every section and tab in six save/option states, 222/222 maps covered, no text off screen,
save unchanged, no batch leaks, 101 open/close cycles.
Wild odds were compared against All 151's own roll code and the engine's: 338 species shares at 100% and at 500%
rarity, worst difference under 0.005 percentage points (the resolution of its random draw).

## PCSX2 (software renderer)
| Check | Result |
|---|---|
| Load, guide alone and with all other project mods | 0 errors |
| Open by L2+R2 and by START > GUIDE, close back | works, also with all mods |
| Draw time per frame | overworld 6.1 ms; text, Pokemon and map pages 5.2 to 6.9 ms |
| Opening (all mods) | 135 ms first, 163 ms again |
| Section change | 24 to 44 ms; "Rare Pokemon" 271 ms (it scans every map) |
| Sweep of every section and tab | worst frame 129 ms |
| Memory | see MEMORY_BUDGET.md |
| All 151 | mod species appear in the walkthrough and the Pokemon tab |

Compatibility was exercised by loading ps2-3d-world, ps2-3d-characters, Gen1WildQOL, Gen1WildUI, shiny, damage
numbers, dialogue portraits, palette frames and nuzlocke together, opening, browsing and closing. It does not cover
each of those mods' own features while the guide is in use.

Not covered in PCSX2: battles and cutscenes while pressing the shortcut (refused by the guard, checked on desktop),
large text and low-memory options (desktop only), long idle, a long play session.

## Physical hardware: NOT YET VALIDATED
Emulator results do not prove hardware behaviour. Please check on a console:
- [ ] NTSC and PAL, on a CRT and a flat panel: text readable, nothing cut off by overscan
- [ ] Boot from USB, MMCE/SD and any other loader you use; opening time acceptable
- [ ] Open, browse every tab, close; repeat many times; no slowdown or crash
- [ ] Big maps (Route 17, caves) scroll smoothly
- [ ] With the 3D mods on, in a memory-heavy city
- [ ] L2+R2 opens; single L2 or R2 still changes speed
- [ ] Save, reboot: bookmarks and last section remain
- [ ] Audio keeps playing without breaks while reading
