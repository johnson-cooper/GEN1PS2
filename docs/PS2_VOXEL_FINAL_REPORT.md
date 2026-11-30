# PS2 voxel world status, November 29, 2026

## Roof, terrain and camera revision

The current ELF SHA-256 is `CF394DA5727498474F304ADEE5800C18F15CE74D2EEF4EB69D517B3DBB05732B`. The current bytecode pack contains 424 modules. The host test now identifies all 138 roof starts in the OVERWORLD tileset across the 224-map data set. Six profiles cover short and two-story houses, civic blocks, repeated-story towers and deep civic roofs. The largest packed map occupied 58,424 bytes before native shape flags.

Houses have front and back slopes with tapered ridge ends. Silph Co. uses one 24-row footprint, with repeated window courses and a separate entrance row. The Pewter Museum and the partly visible Route 10 building have deep lattice roofs. Blank tiles within a facade and passable doors no longer break building recognition. Mountain tiles share corner heights with adjacent slopes. Water, shoreline art and dry terrain are selected at eight-pixel resolution. Interiors use shallow horizontal surfaces for wall and furniture art, with upright silhouettes for designated plants and appliances.

The governor retains the player's selected camera level while it applies a temporary angle cap. Recovery eases back toward the selection. Switching maps or explicitly selecting a new level clears the old cap. Host coverage includes the 50° → 15° → 50° sequence and manual cycling while capped.

### Emulator verification

The camera test exercised the governor with a controlled high-load sample, then a low-load sample. The effective angle measured 35° and then 50° at frames 990 and 1050. A second reduction on Route 3 followed by entry to Pallet measured 35° and then 50° at frames 1120 and 1190. The selected level remained 3 throughout. The test used a private bootstrap and restored the release bootstrap afterward.

Cold-boot samples at TALL, shadows off and 50° gave the following timings over frames 361–480. The release still has intermittent 33 ms frames.

| Scene | EE work avg / max (ms) | Frame period avg / max (ms) |
| --- | ---: | ---: |
| Route 22 pond (22,8) | 10.4 / 19.4 | 16.7 / 33.4 |
| Saffron, Silph Co. entrance (20,22) | 13.6 / 21.5 | 17.8 / 33.4 |
| Route 3 (40,7) | 12.9 / 18.7 | 17.5 / 33.4 |
| Red's room (3,3) | 9.4 / 13.1 | 16.5 / 16.7 |
| Viridian Pokémon Center (5,5) | 13.0 / 17.6 | 17.1 / 33.4 |
| Silph Co. 2F (4,6) | 12.4 / 25.9 | 16.7 / 33.4 |

[Route 22 shoreline](voxel-captures/route22-shore.png) · [Silph Co. entrance](voxel-captures/saffron-silph.png) · [Interior comparison](voxel-captures/interior-review.png)

## Previous release measurements and history


The optional 3D World mod now recognizes 119 building footprints across the live Red map data. Four profiles cover short houses, Pallet houses and two civic roof patterns. The window and door bands retain their vertical alignment. Roof courses and lattice detail repeat in map pixels, side walls close the exposed ends, signs have thin boards, fence posts have dark caps and the perimeter drums carry a ring. The maps, collision cells and character ordering still belong to the existing engine.

[Pallet baseline](voxel-captures/pallet-before.png) · [Red’s house](voxel-captures/pallet-house.png) · [Oak’s lab](voxel-captures/pallet-lab.png) · [Cerulean](voxel-captures/cerulean.png)

## Loading and memory

Connected maps retain their gameplay data. PS2 constructs each renderer on first use within the expanded camera bounds. The live analyzer reuses block slices and emits columns in feet-row order. Native code recolors the existing RED++ terrain atlas one tile at a time. Legacy elevation files are never read during gameplay, including after a scripted block replacement.

The host check covered 224 maps, ordering, bounds, single coverage of every solid tile and a Pallet block swap and restoration. The largest packed grid and column list together occupied 102,996 bytes. The runtime limits each grid to 16,384 tiles and each map to 128 KiB including native column flags. Resident grids and columns together have a 1 MiB limit. Each map has up to seven seven-byte profile records. A failed allocation falls back to ground tiles and waits for a rebuild. Lua analysis scratch and unrelated engine allocations are additional.

The renderer keeps the existing 640 KiB GS texture pool. A drum marking uses one 8×8 padding slot per participating atlas. The release build submits the queued packet before the GS command buffer has less than 8 KiB available for another column. The detail governor continues to adjust quality on sustained overload.

## Emulator measurements

All measurements used PCSX2 and the private card copy. The reference angle was 50 degrees, height TALL and shadows OFF. Cold entry includes the dev warp from the title screen. Steady samples use 120 rendered frames. In the original build, Cerulean’s entry frame took 10.91 s with the mod and 7.06 s with it removed. Saffron took 9.91 s and 7.14 s respectively. In the first optimized build Cerulean took 1.47 s. The connected-city stall is shorter and still visible.

The visual sweep covered Pallet, Viridian, Pewter, Lavender, Cerulean, Saffron, Routes 2–4, Viridian Forest, Mt Moon, Red’s rooms, the Center, Mart and Oak’s lab. On this build Route 3 averaged 14.8 ms EE work and 19.6 ms frame period in the frame-480 window. Route 4 averaged 14.2 ms and 17.8 ms. Both recorded 33.4 ms frames. The full 50-degree scene set did not sustain 60 fps.

### Release measurements

The final ELF reproduced the Cerulean result. Its Saffron cold-entry frame took 1.79 s. Both tests used the same warp destinations and saved mod options as their original baselines. The final release samples below cover frames 361–480 at TALL and 50 degrees.

| Scene | EE work avg / max (ms) | Frame period avg / max (ms) |
| --- | ---: | ---: |
| Pallet, requested (6,5), spawned (5,5) | 12.8 / 19.0 | 17.1 / 33.4 |
| Cerulean (20,18) | 14.8 / 20.3 | 20.9 / 33.7 |
| Saffron (20,18) | 14.6 / 23.1 | 18.4 / 33.4 |
| Route 3 (40,7) | 15.1 / 22.5 | 18.8 / 33.4 |
| Route 4 (40,7) | 14.3 / 19.3 | 17.8 / 33.4 |

The matched original Route 3 sample averaged 15.0 ms EE work and 18.2 ms frame period. Route 4 averaged 14.6 ms and 18.1 ms. Route 3 was slightly slower in the release sample, including its worst EE frame (22.5 ms versus 18.5 ms). Route 4 was slightly faster. These are individual 120-frame windows.

During two scripted interactions in PCSX2, Route 2 Cut changed block 50 to 109 and the Silph Co. 2F Card Key door changed block 84 to 14. Both returned to the overworld with live scenery allocated. A pixel-by-pixel emulator check of the native atlas conversion against the Lua path passed for palette thresholds, tile aliases and transparency.

The private emulator completed three laps through 12 maps (36 scripted transitions). After each lap native scenery occupied 323,879 bytes. The EE heap arena measured 24.7 MiB at all three lap boundaries, with 23.8, 23.5 and 23.5 MiB used. During idle frames afterward the arena grew to 26.0 MiB with 3.6 MiB between the heap break and RAM top. The result establishes stable scenery storage on this route. Whole-game memory over an extended playthrough remains unverified.

Private height overrides at the same Pallet spawn produced average frame periods of 17.1 ms (LOW), 17.4 ms (NORMAL) and 17.1 ms (TALL). Average EE work was 12.8 ms for all three. Separate native profiler runs at TALL measured 2,864,304 scenery packet bytes per 120 frames at Pallet and 10,604,160 at Route 3, with zero scenery queue flushes in both windows.

## Build and use

Three consecutive scripted wild encounters returned to the overworld at Pallet (9,6) in a single emulator session. The private framebuffer capture helper completed that run. Afterward the private bootstrap matched the deployed bootstrap byte for byte, and both runtime directories were clear of test flags.

The tested ELF SHA-256 is `21A95C160F26DDE3EA51AB16D8431956275680E0C72B4013A23CF24392F2D6B8`. The matching bytecode pack contains 424 modules.

1. Build the project with PS2Build using the root ps2.yaml. The executable is build/bin/pokered.elf.
2. From upstream run `../build/host/lua54f.exe ../tools/ps2_asset_packer/bytecode_pack.lua ../build/bytecode`. The release pack contains 424 modules. Run `../build/host/lua54f.exe ../tools/pv/check_scenery.lua` from the same directory for the host checks.
3. Edit mods/ps2-3d-world, then copy its main.lua to mods_src/ps2-3d-world. The build/bin junction loads mods/. Keep the matching runtime and bytecode with the ELF.
4. Enable **3D World (PS2)** in the mod manager, apply and restart, then select a tilted view. The character mod has its own toggle. The test runs used the owner’s shadows-off setting. No scenery bake is required.
5. For a framebuffer capture, use tools/pv/measure_scene.ps1 with a private portable PCSX2 staging directory. It expects bin/pokered.elf, a private bin/runtime, and emu/pcsx2-qt.exe with PINE enabled. For this workspace the test root is build/pvtest-2e54803d. Specify -TestRoot, -Map, -X, -Y and -Output. Each PNG has an accompanying emulator log.

Physical PS2 performance, audio under sustained load, and full visual coverage of every map remain unverified. The reference’s soft cast shadows and depth blur are outside this implementation. The original session’s chronological experiments and separate gameplay checks are recorded in PS2_VOXEL_PLAN.md.
