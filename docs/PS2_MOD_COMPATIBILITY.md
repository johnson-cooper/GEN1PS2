# PS2 mod compatibility (working notes)

Status of the user's test list (`red_deluxe_plus-1.4.0-HGSS-Shiny.g1rcart`, treated only as a list of mods; custom carts are not supported)
plus Nuzlocke. Versions below are the current repo HEADs cloned for testing; the cart pins older versions (sha256), which were not fetched.

Method: mods are cloned (shallow) into `mods_src/` (git-ignored), copied into `mods/`, loaded by the engine's own loader on the PS2 build in PCSX2.
Mod discovery works through a read-only `love.filesystem` overlay (`runtime/savefs_ps2.lua`): virtual `mods/...` -> the mods folder, other paths -> game files.

| Mod (id, tested version) | Loads | Played through scripted route | Heap cost (measured, EE) | Notes |
|---|---|---|---|---|
| example_balance_tweaks (upstream example) | yes, 0 errors | - | - | proves the loader path |
| damage_numbers 0.4.0 | yes | yes, no errors (with 5 others) | +0.4 MB | uses setShader (ignored on PS2) |
| minimap 0.1.0 | yes | yes, no errors | +1.9 MB | uses setShader |
| dialogue_portraits 1.1.0 | yes | yes, no errors | +2.5 MB | newImageData (supported) |
| groovy_palette 0.8.0-beta.2 | yes | yes, no errors | +1.4 MB | shader/ffi/os.execute references: untested visually |
| SHINY_POKEMON 1.0.8 | yes (sandbox warns love.filesystem.write rerouted) | yes, no errors | +2.0 MB | ImageData recolor; shiny effects not visually checked |
| nuzlocke 2.0.0-beta.29.3.0 | yes | yes, no errors (rules not exercised) | +4.5 MB | largest of the small ones |
| gen1_wild_qol 1.35.0 | not tried | - | - | 120 Lua files, 407 PNGs (4.4 MB); uses setCanvas/newMesh/ffi |
| gen1_wild_ui 1.44.0 | not tried | - | - | 148 Lua files, 560 PNGs (7.6 MB); newShader x5, canvases x6 |
| voxel_characters 1.6.0 | not tried | - | - | companion: needs a *voxel host mod* (BATTLE_ART_VOXEL_FORK / Dramatic Shape) running; meshes+shader+canvas |
| BATTLE_ART_VOXEL_FORK | excluded for now | - | - | user: no 3D battles |
| BATTLE_CINEMATICS | excluded | - | - | 3D battle camera |
| Music1_HGSS, MUSIC_PLAYER | excluded | - | - | user: do not port the music mods |
| surround_audio | not planned | - | - | needs real stereo/surround source pipeline |
| sound_effect_replacer | removed from scope | - | - | user decision: not being ported |

## Memory (the blocker found)
Baseline (no mods) already uses ~19.5 MB of the EE's 32 MB; the six small mods add ~12.7 MB in total. With the default Lua GC the heap climbed to 27-28 MB
(1.7 MB headroom). Measured GC modes with all six loaded: default (pause 200) 27-28 MB, generational 30 MB, **incremental pause 120: 19.5 MB (10.7 MB headroom)**.
The port now defaults to incremental 120/200 and has a memory guard (full collect if headroom < 3 MB). Further reductions needed before the big mods
(Wild UI / Wild QOL): stripped precompiled bytecode, pruning unused engine modules, lazy loading of rarely used data tables (`battle_anims` 0.6 MB, `maps` 1.9 MB host-measured
but iterated at load by UnionCenters/UnionSafety), bounded ImageData/atlas caches.

## Memory diet and mod manager results (latest)
- Stripped bytecode pack (423 modules): about 0.7 MB less live Lua heap and about 2.6 s faster boot on PCSX2.
- Null stand-ins for unused engine modules: about 0.75 MB. Incremental GC pause 120: arena 27.5 MB -> 19.5 MB.
- Six-mod autopilot run: live heap about 10.8 MB, no frame errors.
- MOD MANAGER on the console: list, toggle (SELECT), PENDING CHANGES screen and RESTART NOW? confirm all render and
  respond to the pad. The enable/disable state persists across boots (verified: Shiny Pokemon stayed off after reboot).
- `ps2.restart()` (IOP reset + LoadExecPS2) relaunches the ELF; `love.event.quit("restart")` is wired to it.
  Verified on PCSX2 with a dev flag (three consecutive restarts).
- Nuzlocke declares `game_version >=0.1.81 <0.1.84`. The engine checkout reports the "0.0.0-dev" placeholder, which the Loader treats as "skip the range check". ManagerState now does the same (local patch in `upstream/src/mods/ManagerState.lua`; keep in the GPL source notes). Verified on PCSX2: Nuzlocke toggles, the restart prompt runs through to a restart, and Shiny Pokemon re-enables.

## Small-mod bring-up (PCSX2, autopilot into Oak's lab)
- All six mods (Shiny Pokemon, Damage Numbers, Dialogue Portraits, Groovy Palette, Minimap, Nuzlocke) load with 0 errors; live Lua heap about 10.2 MB.
- Dialogue Portraits: FIXED and visually verified (BLUE portrait renders inside the INSET dialogue box). Cause: the PS2 `love.graphics.newImage(path)` returned a blank 8x8 image for a missing file where LÖVE throws; the mod's optional `CustomArt/<NAME>.png` probe then won over the generated portrait. `love_ps2.lua` now throws for a missing `mods/...` image.
- Minimap: the mod polls `love.keyboard.isDown("m")`. `bootstrap.lua` now aliases `m` to pad L2. NOT yet verified visually (the autopilot sat in a dialogue, where the minimap hides itself).
- Not yet verified on screen: Damage Numbers and Shiny Pokemon (need a battle), Groovy Palette, Nuzlocke behaviour (only loading and toggling confirmed).
- Dev battle shortcut: `runtime/dev_battle.flag` containing `<frame> <SPECIES> <level>` warps to Pallet Town with a starter and starts a wild battle through `WorldAPI:startWildBattle` (combine with `dev_script.lua` pad presses). Delete the flag after use.
- Damage Numbers: VERIFIED in a PCSX2 wild battle (a "20" floats over the enemy after Pikachu's attack). Battle with all six mods: update 0.7 ms, draw 14-16 ms per frame.
- Baseline check: the battle layout (HUD placement, enemy sprite over the player HUD, the scribbly Yellow-style Pikachu back sprite) is identical with no mods installed, so it is the engine's own layout, not a mod effect.
- Still unverified on screen: Shiny Pokemon (random encounter chance, needs a forced shiny), Minimap (L2 alias, needs a free overworld), Groovy Palette, Nuzlocke rules.

## Wild QOL / Wild UI (PCSX2)
- Both load with 0 errors alongside the six small mods (8 mods: live Lua heap 12.6 MB, EE headroom about 8.6 MB, battle draw about 16 ms).
- Wild QOL: loads and runs; its individual features are not yet verified on screen.
- Wild UI: backdrop and labels FIXED, verified in a PCSX2 wild battle (Pallet Town cobblestone backdrop, four-button command layout, HP bars, tile-font names/levels/HP numbers visible). Root cause was the same class of bug as Dialogue Portraits: `love.image.newImageData(path)` returned a blank 8x8 image for a missing file instead of throwing, so Gen1Arena's candidate probing (`wild_town.png`, `static_town.png`, then `town.png`) stopped at the first missing name and drew a blank backdrop (black screen, black text). `love_ps2.lua` now throws for a missing `mods/...` ImageData. The mod keys backdrops off `battle.checkpointOrigin.kind`; the dev battle now fakes a `wild_encounter` origin.
- Also added: `setBlendMode` tracking (a "replace" rect with alpha 0, used by Wild UI to punch transparency, is skipped because there is no canvas to punch).
- Still open for Wild UI: the glyph-tint shader is a no-op (labels draw black, fine on this backdrop; coloured/typed labels untested), no TTF path for the small move labels (falls back to the tile font), the "static"/scripted-encounter and trainer/gym backdrops, menus, and performance in longer battles are unchecked. Top-left name label overlaps a bright wall in the backdrop (cosmetic, from the mod's art).
- Wild UI is installed again in `mods/`.

## Voxel characters + Battle Art Voxel Fork (Dramatic Shape host)
- Sources: `mods_src/DramaticShapeVoxelMod` (absol89/DramaticShapeVoxelMod 1.11.2, id BATTLE_ART_VOXEL_FORK) and `mods_src/gen1recomp-voxel-characters` 1.6.0. Both are parked in `mods_parked/` (not in `mods/`).
- 3D battles: the host's staged-3D-battle setting (`battles`, lib/OverworldBattle.lua) now defaults to OFF in our copy (local patch, 5th arg `2`). The PS2 runtime also cannot satisfy `Voxel3D.available()` (no `setDepthMode`, no shaders), so the 3D world/battle path cannot start regardless.
- Compile problem fixed: `lib/CommunityFlora.lua` `MOUND.buildTrunks` (1,900 lines of 3D tree meshing) exceeds Lua 5.4's 200-active-locals limit; stubbed in our copy (returns no trees). Everything else compiles under Lua 5.4.
- Result on PCSX2: the host loads and voxel_characters finds it and patches its billboards, but the host is about 8.9 MB of Lua source (no PNGs needed to load) and pushes the console out of memory ("not enough memory" at `mods.loaded`; the engine shows its error screen). With VOXEL off and 3D battles off it adds nothing visible, and the voxel characters need the 3D world, so there is no benefit to the player on the current renderer.
- Making it useful would need: (1) a PS2-native mesh/depth renderer (GS Z-buffer, triangle lists with vertex colours, a Voxel3D API shim), (2) a much smaller host (precompiled, stripped bytecode loaded through the mod loader; prune unused feature libs), and (3) a limited feature set (characters as extruded/layered sprites rather than a full diorama). Treat as a separate project.

## Minimap disabled for now
The Minimap mod is moved out of `mods/` into `mods_disabled/gen1recomp-minimap` (the loader only scans `mods/`). To turn it back on, move
the folder back. Its L2 alias in `bootstrap.lua` stays and is harmless. Note: the mod manager's per-game enable list is saved on the memory card
(`mc0:/POKERED`), not in `build/bin/saves`, so folder placement is the reliable switch for dev builds.
