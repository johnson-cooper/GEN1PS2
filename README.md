# GEN1PS2: Pokémon Red on the PlayStation 2

A native PS2 port of **Pokémon Red**, built on the Lua game engine from the Pokemon Gen 1 Recompilation Project (gen1recomp).
The engine and map behaviour are Lua; this repository adds the PS2 side: a C host (graphics, input, audio, memory card, USB/MMCE boot),
a LÖVE-compatibility layer in Lua, a build and asset pipeline, and an optional "3D World" mod that draws the overworld as a tilted voxel diorama.

> Based on the Pokemon Gen 1 Recompilation Project by BOIS CLUB GAMES, LLC (https://github.com/bryanthaboi/gen1recomp)

**This repository contains no game data.** No ROM, no extracted graphics, tables, audio or maps, no screenshots of the game, and none of the upstream
project's source files. You supply your own legally obtained ROM and build everything locally. See [Legal](#legal).

## Status (read this first)

This is a work in progress. The port has been **confirmed working on real PlayStation 2 hardware** (reported by the project owner) and is developed and
tested day to day in the PCSX2 emulator. Detailed hardware measurements (frame rate per map, memory use, audio timing) have not been recorded yet, so
the performance numbers in the docs are PCSX2 figures unless they say otherwise.

What works:
- Boots a native ELF, runs the real Lua engine on the EE (title screen, intro, naming screen, overworld, battles, menus).
- gsKit rendering with a 160x144 viewport, PNG decoding, sprite batches, tinting and scissoring.
- Input through the DualShock 2.
- Audio: music, effects and cries are rendered on the host once and streamed/mixed natively (the EE is too slow to synthesise them live).
- Saves to a memory card or a mass-storage device.
- Mods (a subset; memory is the limit, see `docs/PS2_MOD_COMPATIBILITY.md`).
- Optional 3D World mod: tilted perspective overworld with extruded buildings, trees, ledges, cliffs and props, and 3D characters.
  35° tilt is the default (60 fps target on dense maps); 50° is an option; a runtime governor lowers prop detail and then the tilt if a map is too heavy.
  No pre-baking step is needed for it (see [step 8](#8-optional-pre-bake-per-map-elevation)).
- Optional Strategy Guide mod: an offline illustrated walkthrough (START > GUIDE or L2+R2) with live Pokémon, item, trainer and map tabs.
  Tested in PCSX2, not yet on hardware ([details](mods/ps2-strategy-guide/README.md)).

Known limitations: the 3D World is approximate and not pixel-matched to any reference (no depth buffer on the PS2 GS, so it draws in painter's order);
some maps are heavy and step down to 15° or flat detail; a few shapes (cliff pillars, thin spikes, roof corners) are imperfect; indoor furniture
classes and the crossed-card trees were written but have not been checked in-game. Battles are 2D. Pokémon Red only (no Blue/Yellow/Gen 2+ support).

Honest history and measurements are in [`PORT_STATUS.md`](PORT_STATUS.md) and [`docs/`](docs/).

## Playing it (for players)

You need your own legally obtained Pokémon Red ROM (SHA-1 `ea9bcae617fdf159b045185467ae58b2e4a48b9a`) and a PS2 that can run an ELF from USB or an MMCE card (or PCSX2).

**Easiest: the website.** Open the project's GitHub Pages site (`https://johnson-cooper.github.io/GEN1PS2/`), choose your ROM, and download the finished folder. It all runs in your browser; your ROM is never uploaded and no game data is hosted.
Unzip it, copy `APPS/GME_gen1ps2` (and `ART`, `credits.txt`) to the root of a FAT32/exFAT USB drive or MMCE card, and start `gen1ps2.ELF` from your app launcher (PS2BM, OPL, wLaunchELF).

**Offline alternative.** Download the release zip and, with Python 3 and Pillow (`pip install pillow`):
```
python tools/gen1ps2.py build --rom "Pokemon Red.gb" --out MyPokemonRed
```
Optional extra mods, downloaded from their authors and patched for the PS2 where needed (see [`docs/MODS.md`](docs/MODS.md)):
```
python tools/gen1ps2.py mods list
python tools/gen1ps2.py mods install Gen1WildQOL
```

Nothing in the release or in this repository contains game data, and the folder you build contains data from your ROM, so it must not be shared. Details, what is and is not shippable, and the website plan: [`docs/DISTRIBUTION.md`](docs/DISTRIBUTION.md).

## How it fits together

```
your ROM (not in repo) ──► upstream extractors (host) ──► local_game_data/generated   (private)
upstream gen1recomp @ pinned commit + patches/upstream-ps2.patch  ──►  engine Lua source (upstream/)
vendor/lua (Lua 5.4, 64-bit int / 32-bit float)  ──►  EE interpreter + host tools
native/ps2/*.c  ──ps2build──►  build/bin/pokered.elf
runtime/*.lua   (bootstrap, love_ps2 shim, compat51, lazy modules, savefs, audio)
mods/ps2-3d-world, mods/ps2-3d-characters, mods/ps2-strategy-guide   (this project's own mods)
```

- `native/ps2/main.c`: gsKit/libpng graphics, the 3D "voxel" box renderer (`draw_box`, tile classes, tilt governor support), pad, Lua bindings.
- `native/ps2/audio.c`: streamed music voice plus a small C mixer. `mcio.c`: memory card I/O. `bootdev.c`: boot device detection (USB, MMCE, host).
- `runtime/love_ps2.lua`: enough of `love.graphics`/`love.filesystem` for the engine. `runtime/bootstrap.lua`: boot sequence, governors, dev flags.
- `vendor/lua`: Lua 5.4.6 (MIT) configured for 64-bit integers and 32-bit floats. The PS2Build `lua` package is 32-bit integer, which breaks game maths.
- `patches/upstream-ps2.patch`: the PS2 changes to the upstream Lua engine (perf memoisation, tilt/zoom, scenery hooks, loader tweaks).
- `tools/`: asset packer (bytecode, audio render, card icon), host harness, PotatoVoxel study scripts, bake tools.

## Requirements

- Windows 10/11 (the workflow below was developed there; the pieces are portable but untested elsewhere).
- Your own **Pokémon Red (USA/Europe)** ROM, SHA-1 `ea9bcae617fdf159b045185467ae58b2e4a48b9a`, 1,048,576 bytes.
- PS2Build (the `ps2build` CLI with the GCC toolchain and the ps2dev SDK; packages used: `audio`, `patches`, `filexio`, `mc`, `gskit`, `dmakit`, `pad`, `png`, `z`, `m`).
- Git, Python 3 with Pillow (`pip install pillow`; the upstream ROM extractor needs it).
- MSYS2 mingw-w64 GCC (for the host Lua used by the packers), `C:\msys64\mingw64\bin` on PATH.
- PCSX2 (2.x) for testing, or a PS2 with a USB drive / MMCE card for hardware.

## Build

Run these from the repository root in PowerShell (adjust paths).

### 1. Get the upstream engine and apply the PS2 patches

```powershell
git clone https://github.com/bryanthaboi/gen1recomp upstream
git -C upstream checkout 53ad85ca5480cb6d52a578e01c24854ae21ae242
git -C upstream apply --whitespace=nowarn ../patches/upstream-ps2.patch
```

The pinned commit is what the patch was made against. Newer upstream versions may need the patch updated.
The upstream proprietary Launcher files are not used or copied.

### 2. Build the host Lua (used by extractors and packers)

```powershell
New-Item -ItemType Directory -Force build\host | Out-Null
gcc -O2 -Ivendor/lua -o build/host/lua54f.exe (Get-ChildItem vendor/lua/*.c) tools/host/lua.c
```

`lua54f.exe` must report `string.format('%.9g', 0.1)` as `0.100000001` (32-bit floats) and a 64-bit `math.maxinteger`,
so the bytecode it writes matches the EE interpreter.

### 3. Extract game data from your ROM (private, never commit)

```powershell
copy ps2port.local.json.example ps2port.local.json   # edit rom_path
New-Item -ItemType Directory -Force local_game_data\generated | Out-Null
python upstream\tools\build_rom_data.py --rom "C:\path\to\Pokemon Red.gb" `
    --out local_game_data\generated\data --assets local_game_data\generated\assets
cd upstream
..\build\host\lua54f.exe ..\tools\host\extract_lua.lua "C:\path\to\Pokemon Red.gb" ..\local_game_data\lua_extract
cd ..
```

Then merge the Lua extractor's `data/generated/*.lua` and `audio/programs.bin` over `local_game_data\generated\data` (the Lua extractor is authoritative for text
labels and audio programs; the Python step supplies images). Link the engine to the generated data:

```powershell
cmd /c mklink /J upstream\data\generated  (Resolve-Path local_game_data\generated\data)
cmd /c mklink /J upstream\assets\generated (Resolve-Path local_game_data\generated\assets)
```

(If `upstream\data\generated` or `upstream\assets\generated` already exist as folders, remove or rename them first.)

### 4. Pack bytecode, render audio, make the card icon

From `upstream\`:

```powershell
..\build\host\lua54f.exe ..\tools\ps2_asset_packer\bytecode_pack.lua ..\build\bytecode
$env:POKEPORT_AUDIO_RATE = "22050"
..\build\host\lua54f.exe ..\tools\ps2_asset_packer\render_audio.lua ..\local_game_data\audio_pcm
..\build\host\lua54f.exe ..\tools\ps2_asset_packer\make_card_icon.lua ..\runtime\card
```

### 5. Compile the ELF

```powershell
ps2build build          # reads ps2.yaml, writes build\bin\pokered.elf
```

(`ps2.yaml` builds the vendored Lua as a static library, then `pokered` from `native/ps2/*.c`, and embeds the IOP modules.)

### 6. Run in PCSX2

PCSX2 roots `host:` at the ELF folder, so create junctions next to it:

```powershell
cd build\bin
cmd /c mklink /J runtime  ..\..\runtime
cmd /c mklink /J upstream ..\..\upstream
cmd /c mklink /J mods     ..\..\mods
cmd /c mklink /J bytecode ..\bytecode
cmd /c mklink /J audio_pcm ..\..\local_game_data\audio_pcm
New-Item -ItemType Directory -Force saves | Out-Null
cd ..\..
& "C:\path\to\pcsx2-qt.exe" -elf "$PWD\build\bin\pokered.elf"
```

Recreate the junctions if you ever clean `build\`. `ps2.log` output and Lua errors appear in the PCSX2 log (`emulog.txt`) as `[lua]` lines.
`tools/capture_pcsx2.ps1 -Out shot.png` grabs a screenshot of the PCSX2 window.

### 7. Enable the 3D World (optional)

The mods in `mods/ps2-3d-world` and `mods/ps2-3d-characters` are picked up from `mods/`. Turn tilt on in OPTIONS (35° is the default for new saves).
Third-party gen1recomp mods are not included; install any you want into `mods/` yourself. Gen1WildQOL (by wild1walker, MIT licensed) needed PS2-specific changes
(per-frame option-read cache, a hoisted `require`, and a keyed-proxy rewrite in its facade), which are shipped as
`patches/Gen1WildQOL-ps2.patch` under that mod's MIT licence (copyright notice: "Copyright (c) 2026 wild1walker"). Apply it from inside your copy of the mod folder:

```powershell
git -C mods\Gen1WildQOL apply --ignore-whitespace ..\..\patches\Gen1WildQOL-ps2.patch
```

I also modified the Nuzlocke mod (menu repeat); its repository states no licence, so that change is not distributed here.
The recommended mods that cannot be shipped (links, licences, patches, an optional Nuzlocke edit) are listed in [`docs/MODS.md`](docs/MODS.md); `python tools/gen1ps2.py mods install NAME` downloads and patches them.

### 8. Optional: pre-bake per-map elevation

**Not required.** The 3D World works without any baking; per the project's [voxel report](docs/PS2_VOXEL_FINAL_REPORT.md) no scenery bake is needed, and the game analyses each map when it loads.
The bake is only an optional experiment to shave load time: the elevation analysis costs roughly 90–860 ms per map in PCSX2, and baked files (`bake/elev/<MAP>.bin`) skip it.
If you want it, `tools/bake_all.sh` runs the game in PCSX2 in chunks and rebuilds the files from the emulator log (PCSX2 discards file writes, so data is logged as hex and
decoded by `tools/bake_extract.lua`). Maps without a baked file, or with a mismatching one, simply use the normal load-time analysis, so a partial bake is harmless.
The files are derived from your game data and must not be distributed. The script restarts PCSX2 repeatedly and keeps files it already made
(`tools/bake_all.sh <chunk> <start_index>`); very low free memory can stall a chunk, in which case re-run it.

### 9. Real hardware

The port has been confirmed working on a real PS2. `tools/make_usb_folder.ps1` assembles a self-contained `dist\POKERED` folder (ELF, runtime, bytecode, audio, mods,
trimmed upstream, saves) for a FAT32/exFAT USB drive or an MMCE card. Copy it to the device and launch `pokered.elf` with a loader that can run ELFs from that device.
Hardware results (which console model, loader and storage device you used, and how it ran) are very welcome as issues.

## Developer notes

- Dev flags: creating files under `runtime/` such as `stats.flag`, `dev_tilt.flag`, `dev_map.flag` ("MAP_ID x y"), `bake.flag` changes boot behaviour (see `runtime/bootstrap.lua`).
  Delete them when finished; a leftover `bake.flag` makes the game boot into bake mode.
- gsKit/PCSX2 gotchas: forcing Z-buffer off or `PrimAlphaEnable` at init blanked the display; the default `PrimAlpha` blends inverted, so it is set explicitly (details in `PORT_STATUS.md`).
- Performance numbers, the allocator/GC findings and frame-pacing notes are in `docs/PS2_PERFORMANCE.md`; mod memory limits in `docs/PS2_MOD_COMPATIBILITY.md`.
- The 3D World plan, milestones and measurements are in `docs/PS2_VOXEL_PLAN.md` and `docs/PS2_VOXEL_FINAL_REPORT.md`. `docs/POTATOVOXEL_STUDY.md` records what was learned from the PotatoVoxel mod (reference only; none of its code or assets are included here).
- Host harness: `tools/host/boot_red.lua` (run from `upstream/`) boots the engine headless under the PS2 numeric config.

## Legal

- This project is not affiliated with or endorsed by Nintendo, Game Freak, The Pokémon Company or Creatures Inc. Pokémon and related names are trademarks of their owners.
- No copyrighted game material is in this repository. The build reads a ROM you must own. Extracted data, rendered audio, any baked files, screenshots and the ELF built from them stay on your machine. `.gitignore` excludes them; please keep it that way.
- Licence: the upstream engine is **GPLv3 with additional terms** ([`LICENSE.MD`](LICENSE.MD), copied from upstream). The PS2 code, patches and tools here are provided under the same terms.
  Per those terms, the credit line above must stay in this README and in any in-app credits, the license file and notices must be kept, and the upstream Launcher (listed in `LICENSE.MD`, term 2) is proprietary and is not used or included.
- `vendor/lua` is Lua 5.4 under the MIT license (`vendor/lua/LICENSE`). Other tools (PS2Build, ps2dev, gsKit, PCSX2) have their own licenses.

## Credits

- **Pokemon Gen 1 Recompilation Project** by BOIS CLUB GAMES, LLC (https://github.com/bryanthaboi/gen1recomp): the engine, data extractors and mod API.
- **PotatoVoxel** and the DramaticShapeVoxelMod it derives from: the reference for classifying tiles by what their art depicts (study only).
- The ps2dev community, PS2Build and gsKit for the toolchain and graphics library; the PCSX2 team for the emulator.
- Large parts of this port were written with the help of Claude (Anthropic); every performance and compatibility claim above is backed by measurement in the docs, or marked as unverified.
