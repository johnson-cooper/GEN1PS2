# Pokémon Red — PS2 Port Status

Based on the Pokemon Gen 1 Recompilation Project by BOIS CLUB GAMES, LLC
(https://github.com/bryanthaboi/gen1recomp). See `upstream/LICENSE.MD` (GPLv3 + additional terms).
The upstream proprietary Launcher files are **not** used or copied.

## Current status

**The port is complete enough to play and runs great on real PlayStation 2 hardware** (confirmed by the project owner). It is no longer a bring-up:
the real Pokémon Red engine runs end to end on the console.

- **Gameplay:** the real Lua engine boots to the title screen, runs the intro, naming screen, overworld, battles, menus, saves and loads.
- **Video and input:** native gsKit renderer (colour, scissoring, tinting, sprite batches), DualShock 2 input.
- **Audio:** music, effects and cries are rendered on the host once and streamed/mixed natively.
- **Saves:** memory card (`mc0:/POKERED`) with a host-folder fallback; mass-storage/USB boot supported.
- **Mods:** the engine mod loader works; a subset of mods runs within the memory budget (`docs/PS2_MOD_COMPATIBILITY.md`).
- **3D World and 3D Characters** (this project's mods): tilted overworld with extruded buildings, trees, ledges, cliffs and props. 35° is the default (60 fps target), 50° is an option, and a governor lowers detail on heavy maps. No pre-baking is required.
- **Still open:** detailed on-hardware measurements (frame rate per map, memory, audio timing) have not been recorded; the furniture classes and crossed-card trees in the 3D World are written but not checked in-game; cliff pillars, thin spikes and some roof corners are imperfect; Red only (no Blue/Yellow/Gen 2+); no save-slot UI.

Everything below is the chronological engineering log, kept for the record. It starts at the first bring-up milestone, so older sections describe the state at that time
(for example "does not run yet", "not started", "untested"), and measurements are from PCSX2 unless a line says otherwise.

## Milestone 1 log: verified in PCSX2 (historical)
- ROM found, SHA-1 `ea9bcae617fdf159b045185467ae58b2e4a48b9a`, 1,048,576 bytes; matches `tools/rom_manifest.json` (`romSha1`).
  Path recorded in `ps2port.local.json` (git-ignored). ROM was not modified.
- Upstream commit: `53ad85ca5480cb6d52a578e01c24854ae21ae242` (cloned to `upstream/`, git-ignored).
- `ps2build build` (GCC, -O2) produces `build/bin/pokered.elf` (~0.5 MB).
- ELF boots in PCSX2: gsKit GS init (640x448), DualShock 2 pad opens (rom0 SIO2MAN/PADMAN),
  embedded Lua 5.4.6 runs a Lua frame loop at 60 FPS and draws a Lua-driven scaled 160x144 viewport.
  Lua heap with tracked allocator: ~20 KB used.
- Not verified: pad button reads (pad opens, no input injected yet), file reads, USB/HDD/MMCE, audio.

## Findings that shape the design
1. **PS2Build's `lua` package is built with `LUA_USE_PS2` = 32-bit ints + floats.** That conflicts with
   Pokémon battle math/RNG/save needs, so Lua 5.4.6 is vendored in `vendor/lua` (MIT) with
   **64-bit integers + 32-bit floats** (R5900 FPU is single-precision; define `POKERED_LUA_DOUBLE` to switch).
   Float precision for the fixed-step timer must be validated.
2. **gsKit:** forcing `ZBuffering OFF`, `DoubleBuffering`, `PrimAlphaEnable` overrides, or non-interlaced
   settings produced a black screen in PCSX2; stock defaults render correctly. Needs revisiting
   before VRAM tuning (a depth buffer costs ~1.1 MB of 4 MB).
3. Embedded `sio2man`/`padman` IRX from the SDK did not bind for libpad in PCSX2; `rom0:` modules work.
4. **Upstream is large:** ~784 Lua files / 11 MB in `src/core`, 18 MB in `src/import`, 6 MB in `src/ui`
   (much is cross-generation or launcher/online code). Loading source on a 32 MiB machine is not viable:
   needs a pruned Pokémon-Red-only module set, precompiled stripped bytecode (Lua 5.4, **not** LuaJIT-compatible),
   and lazy module loading. This is the main risk for the project.

## Audit + extraction (second pass, static only)
- `docs/PS2_PORT_AUDIT.md`: Red boot path, API inventory, pruned module closure (811 → 167 modules, 13.7 → 3.0 MiB source, static estimate).
- Upstream headless extractor run against the ROM: 18 data tables (2.0 MB) + 513 assets (1.2 MB) in `local_game_data/generated/` (git-ignored). Audio data is NOT included (Lua-side importer).
- `tools/ps2_asset_packer/closure.py` computes the require closure (`EXCLUDE` env regex for pruning).

## Host (Windows desktop) harness — NOT PS2 / NOT PCSX2 results
Host Lua 5.4.6 built from `vendor/lua` with the PS2 numeric config (64-bit int, 32-bit float): `build/host/lua54f.exe`
(also `lua54d.exe` with doubles). Built with mingw64 gcc (`C:\msys64\mingw64\bin`); `tools/host/lua.c` is the stock REPL.
- `runtime/compat51.lua`: LuaJIT-style `bit` (signed 32-bit semantics, spot-checked), `unpack`, `loadstring`, `setfenv/getfenv`
  (function args only), `math.pow`, `table.getn`.
- All 167 pruned-closure modules parse under Lua 5.4 (`tools/host/syntax_check.lua`).
- `tools/host/boot_red.lua` (run from `upstream/`; data/assets junctions point at `local_game_data/generated`):
  `Data:load` (224 maps, 151 species, 165 moves), `require Game`, `Game:load`, 120 updates and `Game:draw` all pass headless with the
  upstream `love_stub` under float32 Lua. Graphics calls are stubs, audio data absent.
- Host Lua heap (64-bit pointers, so PS2 will be smaller, unmeasured): 5.0 MB after `Data:load` (eager tables from 2 MB of source),
  ~9.2 MB after `Game:load` + 600 updates, 169 modules loaded from source (bytecode + lazy data should cut this). Against the planned
  7 MiB Lua budget this is over; budget or data loading must change.
- Upstream `tests/run_tests.lua` does **not** compile on Lua 5.4 (`too many local variables (limit is 200)` at line 2786), so upstream
  suites are not directly reusable without splitting. Other suites untested.
- Not yet checked: float32 vs double behavior differences in game logic (needs the test suites or a scripted driver).

## Engine boot inside PCSX2 (dev layout, source Lua from host:)
`runtime/bootstrap.lua` (loaded by `native/ps2/main.c` from `host:runtime/`) runs on the EE: compat51 shim → upstream `love_stub`
(no rendering) → `Data:load` → `require Game` → `Game:load` → per-frame `Game:update(1/60)`/`Game:draw()`.
Verified from the PCSX2 console log (not by visuals): all stages OK, "generated data loaded (224 maps, 151 species, 165 moves)",
"game loaded", then 3000+ frames without a Lua error.
- Timings in PCSX2 (emulated; real EE speed unknown): Data:load ~1.7 s, require Game ~1 s, Game:load ~1.1 s from source.
- Lua heap on EE: 5.5 MB after Data:load, 7.6 MB after Game:load, **peak 14.6 MB**, then GC back to ~8 MB; idle heap churns ~0.25 MB/s of garbage.
  Pruning/bytecode/lazy data not applied yet. Peak is above the 7 MiB Lua budget; total RAM headroom not yet measured.
- 107 failed opens: the engine preloads `assets/generated/battle/front/*.png` and the stub path resolves to
  `host:/E:/ps2gen1recomp/build/bin/assets/generated/...` (no `assets/` junction, and PNG decoding does not exist on PS2 yet).
- Dev quirks: PCSX2 roots `host:` at the ELF directory (`build/bin`), collapses `..`, and strips backslashes from argv[0];
  `build/bin/runtime` and `build/bin/upstream` are junctions to the project dirs (recreate after cleaning `build/`).
  Absolute `host:E:/...` paths do not open.
- Not yet: real rendering of Game output, input into the engine, image loading, audio, saves, title screen verification (no screenshot taken of engine output).

## Native image/texture path + first real rendering (PCSX2, screenshot-verified)
- `native/ps2/main.c`: libpng decode (simplified API) → padded power-of-two RGBA buffers in EE RAM (alpha scaled to GS 0..128);
  1.5 MB VRAM texture pool with whole-pool recycle (queue exec + `gsKit_finish`) when full; textured sprites with flips, per-draw
  tint, scissor, integer-scaled 160x144 viewport (3x, centred in 640x448). Lua API: `ps2.gfx.loadimage/image/rect/scissor/clear/flip/stats`.
- `runtime/love_ps2.lua`: `love.graphics` over `ps2.gfx` — newImage (path sources, cached), quads, sprite batches, translate/scale
  transforms (**rotation ignored**), filled rectangles (with alpha), setScissor (**currently ignored**). Canvases/shaders/ImageData-sourced
  images are **not implemented**; draws made while no canvas is bound (the desktop "window-space" presentation fills/blits) are skipped
  as a heuristic (`windowSkip`).
- Verified on screen: extracted Pokémon logo and font page draw correctly with alpha; the engine's real intro movie
  (Gengar/Nidorino fight with letterbox bars) renders from `Game:draw()`. Screenshots are local only (`local_game_data/`, git-ignored).
- gsKit/PCSX2 gotchas found: `PrimAlphaEnable = ON` at init blanks the whole display (so it is toggled per alpha draw);
  the default `PrimAlpha` value gives the inverted blend, so `(Cs-Cd)*As+Cd` is set explicitly; ZBuffering-off/DoubleBuffering overrides
  also produced black.
- Performance (PCSX2 status bar): intro scene ~36 FPS reported at that moment with 240 images + 360 rects per 120 frames... i.e. the
  engine cannot yet hold 60 FPS under emulation; not profiled. Real hardware unknown.
- Resource use now: 22+ images resident-eligible (≈270 KB RAM), 0 pool flushes seen so far (only intro assets loaded).
- Not yet: pad → engine input (title/menus unreachable), canvases/shaders (so tile/world compositing and GBC palette colors are
  unverified), text via fonts (not seen yet), audio, saves, real storage.

## Controller input → engine (PCSX2 verified via scripted injection)
- `runtime/bootstrap.lua` polls `ps2.pad.read()` each frame and sends LOVE-style `Game:gamepadpressed/released(nil, name)` events.
  Map: D-pad/left stick (dead zone 64) → dpup/dpdown/dpleft/dpright; Cross → `a` (GB A); Circle → `b` (GB B); Start → `start`;
  Select → `back`; Triangle → `y`; Square → `x`; L1/R1 → `leftshoulder`/`rightshoulder`; L2/R2 → `triggerleft`/`triggerright`.
  The engine's own default bindings decide what these do (shoulders/triggers = speed down/up).
- **A real DualShock 2 / PCSX2 pad was not tested by me.** The reached states were driven by `runtime/dev_script.lua`
  (dev-only scripted button masks fed through the same `pad_poll` path). The user reported seeing the title screen when running it.
- Verified on screen (screenshots, PCSX2, ~60 FPS reported): intro skipped with Start → animated title (Charmander/Rhydon cycling)
  → NEW GAME → Prof. Oak speech with text boxes advancing on A. Rendering is monochrome (no GBC palette/shader path yet).
- Next states to script/verify: naming screens, bedroom, Pallet Town walking, Oak's lab, first battle.

## Data pipeline correction + naming screen → bedroom (PCSX2, screenshot-verified)
- **The Python extractor alone is not enough.** `tools/build_rom_data.py` output lacked ROM text labels the current engine needs
  (`YourTextString`, `RivalsTextString`, ... → crash in `OakSpeech.lua:473`), and does not produce `audio.lua` / `audio/programs.bin`.
  Upstream's Lua extractor (`src/import/RomExtractor.lua`) is authoritative. `tools/host/extract_lua.lua` runs it headless on the host
  (host Lua 5.4, `CacheFs` redirected to a private dir, image writes skipped) in ~1.3 s and wrote 19 data tables + `audio/programs.bin`.
  Merged into `local_game_data/generated/` (Python tables kept in `data_python_backup/`). Images still come from the Python step; the two
  extractors' tables differ textually (e.g. maps/pokemon) and I have not diffed them semantically.
  Pipeline order now: `build_rom_data.py` (images) → `extract_lua.lua` (data tables, audio program bin, overwrite).
- Added a real `Quad` class (`setViewport`/`getViewport`) to `love_ps2.lua` (TileRenderer needs it). Drawing is now clipped to the
  160x144 viewport with the GS scissor (engine scissors are window-space, so they are replaced by the viewport clip).
- Verified on screen: Oak's speech → player naming (the scripted A-mashing typed "AAAAAAA" into the keyboard) → Red's bedroom with
  tiles/sprites/dialogue box ("…playing the SNES! …Okay!"). Walking to Pallet Town, Oak's lab, and battles are NOT yet reached or tested.
- **Performance (measured with `os.clock` in PCSX2, emulated EE):** overworld frame ≈ 15 ms in `Game:draw` (≈260 `love.graphics.draw`
  calls/frame, each through Lua) + 0.5 ms update; PCSX2 reports ~30 FPS in the bedroom vs 60 on title/menu screens. Next optimisation
  candidates: native tile-layer batching (SpriteBatch → one native call), fewer Lua→C calls per sprite.
- Known gaps seen in logs: `assets/generated/fonts/ed.png` missing (optional), `newImage` with non-path sources (ImageData) has no pixels,
  GBC palettes/shaders not implemented (monochrome output), no audio yet (`audio.lua` is now present, synth backend is not).

## Player sprite fix, native batches, and the upstream autopilot route on PS2 (PCSX2; log + screenshot verified)
- **Missing player sprite cause:** sprites (player/NPCs) are baked through `love.image.newImageData` + `mapPixel` (OBJ palette /
  colour-0 transparency), which was stubbed without pixels. Now implemented natively: `ps2.img.*` RGBA8 ImageData buffers
  (new/load/get/set/map/paste/clone/toimage), and a Lua `ImageData` class in `runtime/love_ps2.lua`; `newImage(ImageData)` uploads it.
  The player (seen from behind in the bedroom) draws.
- **Phantom input bug (mine):** in digital mode the pad's stick bytes read 0, which my dead-zone mapping treated as held Up+Left, walking the
  player around. The analog stick is now used only when `padInfoMode(...) == 7` (analog).
- **Performance:** per-draw Lua overhead cut (cached colour/canvas state, inline coordinates), then sprite batches moved fully native
  (`ps2.gfx.bnew/bset/bclear/drawbatch`, flat float arrays, off-screen culling in C). Pallet Town went 97 ms → ~9 ms per frame;
  measured route averages: `Game:draw` 5.5–9 ms, `Game:update` 0.4–2.7 ms (EE time under PCSX2, `os.clock`), PCSX2 shows 60 FPS.
  Typical outdoor frame: ~3,200 batched sprites submitted, ~370 emitted after culling.
- **Math compat:** added `math.atan2/cosh/sinh/tanh/log10/frexp` (BattleTransition crashed on `math.atan2`), plus `love.event` stubs.
- **Autopilot route ran end to end on the PS2 build** (dev flag file `runtime/autopilot.flag`, uses upstream `tests/autopilot.lua`, started in Pallet Town 5,6
  because the ROM-faithful new game starts in the bedroom): Pallet Town → Oak's Lab (escort script) → starter → rival battle → Route 1 wild
  battle (level-up/stat screens shown) → Viridian City → Poké Mart parcel → Pokémon Center heal. Log: `party: BULBASAUR L6 money 3000 dex seen 4`,
  `lastHeal VIRIDIAN_POKECENTER`. ~440 s of emulated play, no Lua errors until the script's final `love.event.quit` (now stubbed).
  Colour sprites (Bulbasaur/Charmander) render in battle; world tiles/UI are monochrome (no GBC palette pass yet).
- **Memory seen on the EE:** Lua heap ~17.7 MB steady, 19.7 MB peak over that route (host-measured earlier ~9 MB at boot; grows with maps, battle
  assets and caches). Total EE RAM headroom still not measured. The "Lua budget 7 MiB" is clearly exceeded; bytecode + lazy data remain to do.
- Save: autopilot's save dir is a stub (`/tmp/pokeport-stub-save`); real saving/persistence is NOT implemented on PS2 yet.
- To use the real game instead of the autopilot, leave `runtime/autopilot.flag` absent (default). scripted pad presses are off by default: copy `runtime/dev_script.example.lua` to `runtime/dev_script.lua` to enable them.

## Colour (PCSX2, screenshot-verified)
- The engine's default COLORS mode (`gbc` = SGB zones) is a shader post-pass over a finished canvas; neither shaders nor canvases exist in the
  PS2 layer. Two engine mechanisms are used instead:
  1. **Baked colour** — the bootstrap defaults the option to `redpp` ("ADVANCED": per-tile GBC palettes baked into tileset atlases and sprite
     sheets through ImageData, no shader at draw time) whenever the saved option is `nil`/`gbc`. Overworld tiles, NPC/player sprites and battle art
     are coloured (Oak's lab, Route 1 grass/flowers/ledges, rival and starter battle verified). Other baked modes (`ogred`) were not tried.
  2. **Zone colourization at draw time** — screens that rely on SGB zones (title, intro movie, Oak speech, naming, menus) get colour from the zone list the
     engine passes to `Renderer:endFrame` (wrapped in `bootstrap.lua`; applied from the next frame). `love_ps2.lua` recolours pure-grey (255/170/85/0)
     images via native `ps2.img.remap` (cached per image+palette; already-coloured art is left alone) and grey rectangles with the palette of
     the zone containing their centre. Verified: title (yellow/blue logo, red "Red Version", orange Charmander), intro movie, Oak speech.
- Caveats: zone lookup uses the draw's centre point, not exact per-pixel zone clipping; zones lag one frame behind content; on the title the trainer
  appears purple/white (the engine's zone palette for that region) — not compared against a real GBC; world-canvas zones (tilt, SGB world pass) are not handled;
  the DMG/CLASSIC/INV colour modes and the palette picker are untested; the colour option cannot yet be changed in a way that persists on PS2 (no saving).
- Performance impact of colour: Route 1 averaged ~4–5 ms update / ~7–8 ms draw per frame in the log (PCSX2 FPS counter briefly showed 42 outdoors).

## Audio (PCSX2 data-path verified; NOT audibly verified by me)
- **Design:** the engine's chip synth is Lua (`ChipSynth.lua`); measured ~0.08 s of host CPU per audio second (44.1 kHz mono), several times worse on
  the EE, so real-time synthesis does not fit the frame budget. Instead `tools/ps2_asset_packer/render_audio.lua` (host Lua, upstream's own synth)
  prerenders everything to a private cache `local_game_data/audio_pcm/` (22,050 Hz mono s16, **83 MB**, git-ignored): 45 songs with automatically
  detected loop points (channel program-state repeat detection), 104 sound effects, 154 cries + `index.lua`; a 1 s low-health alarm tone is generated
  separately. Run: `POKEPORT_AUDIO_RATE=22050 build/host/lua54f.exe ../tools/ps2_asset_packer/render_audio.lua ../local_game_data/audio_pcm` from `upstream/`.
- **Native:** `native/ps2/audio.c` — PS2Build's `audio` library (`audio.irx` embedded, PCM stream API) plus a small C mixer: one streamed music voice
  (file streaming with loop points), 8 effect voices (clips loaded on first use), master gain 0.78; `ps2.audio.update()` tops up the stream each frame
  (~230 ms target queue). `runtime/audio_ps2.lua` replaces the `ChipAudio` entry points (`playMusic`, `newSfx`, `newCry`, `newLowHealthAlarm`, ...) and provides the
  Source methods Music/Sound call (play/stop/isPlaying/setVolume/clone/...).
- **Gotchas found:** (1) the SDK's `audsrv` package is a *voice-only* build (`RS2_VOICE_ONLY.txt`: no PCM streaming thread) — its stream never drains; use the `audio` package.
  (2) `SifExecModuleBuffer` needs `SifInitIopHeap()` + `sbv_patch_enable_lmb()`/`sbv_patch_disable_prefix_check()` (`patches` library) on the stock BIOS — this was also why the
  embedded pad IRXs failed in the first session. (3) `rom0:LIBSD` must be loaded first.
- **Verified from PCSX2 logs (autopilot run, ~290 s):** stream consumed in real time (~43 chunks/s), mixed output non-silent (peak ≈ 14–23k of 32767 after gain change), music follows
  the game (Pallet Town → Meet Prof Oak → Oak's Lab → Meet Rival → Trainer Battle → Wild Battle → Defeated Wild Mon → Route 1 ...), effects/cries load and play. Underruns: 10–19 per
  150–290 s (stalls while loading maps/assets drain the queue). No listening test was possible here: correctness of pitch/tempo/loop seams is **unverified by ear**.
- **Known limits:** pitch/tempo-modified effects (e.g. `Battle_1B`, `Damage`, `Battle_12`) and derived cries play the *default* version; the Rival alternate-start variant falls back to the base song;
  mono 22.05 kHz (no stereo panning); loop seams are approximate (loop-start/end from program-state repeats, one clip per song); a cache miss is silent (logged once);
  `love.audio.newSource` for arbitrary files/SoundData (custom soundtrack mods) is not supported yet; jingles are played as looping songs and rely on the game to stop them.
- 83 MB of PCM is read from the host/storage device while streaming; real USB/HDD behaviour is untested.

## Audio fixes after user listening (effects missing / crackly music / transitions missing)
- **Effects & cries were garbage (my bug):** the renderer's SoundData stub ignored the `setSample(i, channel, value)` form, so every effect/cry was a
  full-scale square wave (all peaks exactly 32767). Fixed in `render_audio.lua`; `tools/host/pcm_stats.lua` reports per-file peaks (effects now ~9–12k).
- **Index overwritten (my bug):** a filtered render rewrote `index.lua` with music only, so effects/cries lookups missed. The renderer now merges into the existing
  index when filtered, and `@effects` re-renders sfx + cries only.
- **Move-sound variants:** every distinct (sfx, pitch, tempo) in `Data.moves[*].anim` is prerendered (130 files, key `<Name>@<pitch%02x><tempo%02x>`, matching
  `Sound.lua`'s `moveKey`). `plainFrames` (depends on other sounds playing) is not reproduced. The mixer now supports playback rate (linear interpolation) so
  `setPitch`/derived-cry rate changes work.
- **Crackle:** music renders are not clipped (≤0.25% of samples near full scale). Playback changes: music is read into a 1.5 s ring buffer by the main thread; the
  mixer also runs on the audio library's low-data callback thread (semaphore-protected), so frame stalls no longer starve the output (logged: `starved=0`,
  callback rescued 17 stalls in one run); 96-sample (4 ms) fade at music start, loop seam and end to remove clicks. Not verified by ear; remaining crackle could
  come from the audio library's 22.05 kHz→48 kHz conversion or loop seams between channels — please report.
- **Transitions (door fades, battle wipes) were missing (my bug):** the engine draws them in window space *after* presenting the canvas; my heuristic skipped all
  window-space draws. Now window-space draws after the frame's first canvas blit are drawn as overlays, rescaled from window units (640x576) to the 160x144 view.
  Transitions that depend on canvases/shaders/ImageData snapshots of the screen (e.g. the battle swirl) may still be wrong or absent; logged as
  `window overlays drawn (per 120f)`.

## Saving (PCSX2: memory card and host-folder fallback verified end to end; real hardware untested)
- The engine saves through `love.filesystem` as Lua text (`save.lua` + `.bak`/`.tmp` recovery copies, `options.lua`, optional `saves/<version>/...`).
  `runtime/savefs_ps2.lua` gives `love.filesystem` a persistent backend (write/append/read/load/getInfo/remove/createDirectory/getDirectoryItems/getSaveDirectory)
  with an in-memory index of existing files built at startup (game-asset reads never touch the card). Save root order: `mc0:/POKERED` (memory card), then `host:saves`.
- `native/ps2/main.c` `ps2.fs` gained stat/mkdir/remove/list/append; `native/ps2/mcio.c` implements the same calls on the memory card through libmc
  (`rom0:MCMAN`/`MCSERV` are loaded at start; paths starting `mc0:` are routed there). Deleting a save file is `mcDelete`; the engine's remove-then-write dance is unchanged.
- **Verified (PCSX2, host fallback):** a persistence counter increments across restarts (boot #1/#2/#3, overwrite works); the engine's real `Game:writeSave()` wrote
  `save.lua`/`options.lua` (+ `.bak`, tombstoned `.tmp`); after a full restart the title screen's CONTINUE logged `loaded save` and returned to the saved spot (Pallet Town,
  Oak's escort scene). Dev hooks: `runtime/dev_save.flag` (frame number) calls `Game:writeSave()`; `runtime/autopilot.flag` / `dev_script.example.lua` as before.
- **Memory card verified in PCSX2 (user-approved format):** the virtual card `Mcd001.ps2` was unformatted (`res=-2 format=0`); with the user's permission it was formatted once through an
  explicit, flag-triggered `ps2.fs.mc_format()` (never automatic; the flag was removed afterwards). A byte-for-byte backup of the original file is `memcards/Mcd001.ps2.pre-pokered-format.bak`
  next to it. Afterwards `mc0:/POKERED` was chosen as the save root, the boot counter persisted across restarts (#1, #2, #3), `Game:writeSave()` wrote to the card ("saved game"), and after
  a restart CONTINUE logged `loaded save` and resumed in Pallet Town (Oak's escort scene). Real-hardware cards, a full card and slot 2 are untested.
- PCSX2's `host:` cannot delete reliably (a deleted name can turn into a directory), so on `host:` "remove" writes a zero-length tombstone (ignored at startup); this is dev-only.
- **Memory-card icon (written, NOT seen in the BIOS):** `tools/ps2_asset_packer/make_card_icon.lua` generates `runtime/card/icon.sys` (964 bytes, Shift-JIS title "POKEMON RED / PS2 PORT") and `pokered.icn` (cube, 1 shape, 128x128 16-bit texture; original generic red/white ring art), built from the iconsys-format and "PS2 Icon format v0.5" documents; file size matches the spec layout. `savefs_ps2.lua` copies both into `mc0:/POKERED` when missing (logged). I could not open the BIOS memory-card browser (the PCSX2 pad is bound to a gamepad, and I did not change the user's input config), so whether the BIOS renders the icon is unverified; the animation-segment key values are my best reading of the spec.
- Not done: save-slot UI for several playthroughs; per-mod data on card; behaviour with a full card
  (writes would fail and the engine reports "save failed"); real HDD/USB save locations; saves written at the moment of a scene cut are mid-cutscene states (engine behaviour).

## Open items (replaces the old "Not started" and "Next steps" lists)
Done since those lists were written: the LÖVE compatibility layer, the Lua 5.1/LuaJIT shims, ROM extraction and asset packer, texture upload and VRAM pool, audio, saves,
storage-device boot, the mod loader, bytecode precompile and lazy module loading, and the 3D World.
Still open:
1. Record real-hardware measurements (frame rate by map, memory headroom, audio underruns, load times).
2. Check the interior furniture classes and the crossed-card trees in-game.
3. Fix the remaining 3D World shape issues (cliff pillars, thin spikes, roof corners); optionally build baked per-face building geometry (a decimation demo is in `tools/pv_decimate_demo.py`).
4. Save-slot UI, behaviour with a full memory card, per-mod data on the card.
5. Debug overlay and crash screen; benchmarks beyond the existing scripts.

## Dev helpers
- `tools/capture_pcsx2.ps1 -Out file.png` screenshots the PCSX2 window (title contains `pokered`).
- Launch: `pcsx2-qt.exe -elf E:\ps2gen1recomp\build\bin\pokered.elf` (PCSX2-MCP build in `E:\PCSX2-MCP-v1.0.0-win64`).

## Mod readiness assessment (latest)
- Engine mod loader works on PS2 (discovery via `love.filesystem` overlay; `mods loaded: [...] errors: 0`); six small mods load and survive the scripted route with no logged errors.
- **Memory is the blocker:** see `docs/PS2_MOD_COMPATIBILITY.md`. Port default GC was incremental 120/200 (now 120/12, see Performance section) (arena 27-28 MB -> 19.5 MB with six mods) + a memory guard; `ps2.mem.heap()` and `EE heap:` log lines report real usage.
- Not yet verified: the in-game MODS manager screen and enable/disable persistence with a controller; behaviour of mods that depend on shaders/canvases/meshes; options-menu rows that need
  unsupported features (tilt, shaderfx, zoom, window modes, wide battle layout) should be hidden or disabled; a real DualShock 2 and real hardware.

## Options menu audit (PS2)
- Rows the PS2 renderer cannot honour are hidden through a host hook: `HIDDEN_OPTION_ROWS` (set in `runtime/bootstrap.lua`, honoured by a small local patch in `upstream/src/ui/OptionsMenu.lua`; keep in the GPL source notes).
- Hidden: tilt, shaderfx, shaderfx2, zoom, voidFill, videoMode, orientation, faithfulRes, screenPos, fpsCap, vsync, uiLetterbox, touchControls, haptics, hotbar, battleLayout, battleFit, performance.
- Kept: text/battle speed rows, battle animation/style/HUD/BG, controls, UI layout, logic clock, colours, audio rows, ruleset, mods.
- Verified on PCSX2 (top-level menu renders: SPEED 4, CONTROLS 10, VIDEO 2, GRAPHICS 1). Sub-pages and each kept row's effect not yet checked row by row.

## Performance and 3D characters (latest, PCSX2 only)
- Details and numbers in `docs/PS2_PERFORMANCE.md`. Flat overworld, battles and TILT with 3D characters all hold a 16.5-16.6 ms frame
  period (60 fps) with the seven enabled mods (Minimap is moved out to `mods_disabled/` for now); engine work per frame is 9-12 ms. PCSX2 only; real hardware has not been measured.
- Audio stutter fix: the library's low-data callback thread was starved (0.7-1 s per refill); a dedicated audio worker thread now refills the
  stream in real time (43-44 chunks/s, 1 underrun in 95 s). Not verified by ear.
- Wild QOL's 3-4 ms cost was an engine-stub bug (`love.timer.getTime()` always 0, so the area banner never expired and drew off-screen forever); fixed with a real `love.timer`.
- Main fixes: pool allocator for Lua (newlib `malloc/free` were the cause of the 100-280 ms stalls), fixed-timestep logic, batched audio
  RPCs behind one mutex, fine-grained GC steps (`stepmul` 12; the port default above is superseded), allocation-free mod hook dispatch, native timers off unless profiling.
- 3D characters are a mod (`mods/ps2-3d-characters`, toggle and body depth in the mod manager) driving the native `ps2.gfx3d` renderer; they only draw in TILT view.
- **3D World mod (`ps2_3d_world`)**: solid scenery is extruded into raised blocks in TILT view, native, within a fixed budget (about +1.3 ms per frame at 140
  raised tiles, 200 max); options for height and side walls; default settings land at 16.8 ms period in Pallet Town. Details in `docs/PS2_VOXEL_PLAN.md` (Milestone 4). PCSX2 only.
- **3D World reworked (volumes, roofs, shadows, governor)**: see `docs/PS2_VOXEL_PLAN.md` Milestone 4b. Pallet Town TILT holds 60 fps at full detail; bigger towns settle at a lower detail level via the budget governor. PCSX2 only.
