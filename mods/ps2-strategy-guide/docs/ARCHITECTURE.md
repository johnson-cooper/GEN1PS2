# Architecture

## Assessment of the host
- The game draws a 160x144 view at 3x; the guide draws under `scale(1/3)` for a 480x432 surface. No canvases or
  scissor, so clipping is done by hand.
- Only the top state of the stack updates, so a pushed state pauses the world without touching it.
- A top state with `onGamepadPressed` receives raw pad events, so the engine's bindings do not act underneath.
- Lua rectangle calls cost about 85 us each on the EE; a sprite batch draws in about 1 ms. All text and map geometry
  therefore go through batches.
- `love.graphics.newImage` caches every path for good, so the set of pictures is small and fixed.
- Exact grey colours are recoloured by the palette pass, so the guide's palette avoids r = g = b.

## Integration points (all public mod API)
`mod.options`, `mod.hooks:wrap("ui.start_menu.items")`, `mod.hooks:wrap("input.gamepad")`, `mod.ui`, `mod.save`,
`mod.assets`, `mod:read`, `mod.find`, `mod.world:effectiveEncounters`, `mod.log`. With the `engine_internals`
permission it also reads `src.mods.Runtime` to learn which mods wrap the encounter hooks (read only).

## Files
| File | Role |
|---|---|
| `main.lua` | options, the two hooks, lazy loader; the only code resident while closed |
| `core/app.lua` | the state: tabs, lists, input, drawing |
| `core/gamedata.lua` | index, progress, location, tab content, walkthrough directives |
| `core/wild.lua` | what can be met on a map in this install |
| `core/mapview.lua` | schematic maps from block data |
| `core/layout.lua` | wrapping and page markup |
| `core/render.lua` | font pens and rectangle batches |

Closing the guide drops the loaded core modules and releases its batches.

## Content markup
Plain text, one file per section. `#` heading, `##` subheading, `-` bullet, `!` tip, `?` warning, `+`/`*` required or
optional objective, `|` table row. Directives: `@map @obj @sprite @leader @team @shop @gift @mon @see`, and for live
encounters `@wild [MAPS]`, `@if SPECIES MAPS|*`, `@ifnot SPECIES MAPS|*` (both apply to the next line),
`@find SPECIES|other sources`, `@missing SPECIES,...`.

## Safety
The guide never writes story flags, inventory, party, position or the save format. It opens only from the plain
overworld (no script, transition, battle approach or link session) and refuses when the Lua heap is above 25 MB.
Errors while drawing or handling input close the guide and are logged.
