# Distribution: what to ship, what never to ship, and how players get the game data

The finished USB folder (`dist\POKERED`) mixes three kinds of content. Only the first kind may be uploaded anywhere.

| Kind | Examples | Ship? |
|---|---|---|
| **Ours / GPL, no game content** | `pokered.elf`, `runtime/`, `mods/ps2-3d-*`, engine bytecode for `src/**`, patched engine Lua source, `LICENSE.MD` | **Yes** (GPLv3 with the upstream additional terms: keep the credit line, offer the source) |
| **Derived from the player's ROM** | `upstream/assets/generated/**` (graphics, audio programs), `upstream/data/generated/**` (tables), `bytecode/data/generated/**` (the same tables compiled), `audio_pcm/**` (rendered music/effects/cries), `bake/**` | **Never.** Each player builds these from their own ROM |
| **Not ours to redistribute** | the upstream Launcher (`LauncherView/Settings/Splash/ThemeVideo/Window.lua`, `OnlinePanel.lua`, `CartLabelArt.lua`, `CartShape.lua`, `LauncherMods.lua`, `RomImporter.lua`, `assets/launcher`, `assets/labels`, `recomplauncher.json`); mods that contain game artwork or have no licence | **No** (see below) |

## Mods

- Always fine: `ps2-3d-world`, `ps2-3d-characters` (ours) and mods that are code only with a licence that allows redistribution (`gen1recomp-damage-numbers`, `gen1recomp-shiny-pokemon`, both MIT).
- **Check before shipping the rest.** `Gen1WildQOL` and `Gen1WildUI` are MIT *code*, but they bundle hundreds of PNGs (follower sprites, item icons, battle backdrops) that are Pokémon/Nintendo artwork; an MIT licence on the code cannot cover that. `gen1recomp-dialogue-portraits` has no licence file, `gen1recomp-groovy-palette-frames` has a separate art licence (`LICENSE-ART.md`), and `nuzlocke` states no licence.
  The safest options are to ship those mods without their artwork, point players to each mod's own download page, or get the authors' permission.
- `tools/make_release.ps1 -Mods safe` (default) ships only the first group. `-Mods all` ships everything in the folder and makes you responsible for what is inside.

## The release package

`tools/make_release.ps1` copies from `dist\POKERED` (read-only, never modified) into `dist_release\POKERED` and writes `README.txt`, `LICENSE.MD` and a `MANIFEST.txt` (SHA-256 prefix, size, path of every file). `-Zip` also writes a zip for a GitHub Release.
Measured on the current build: 55 MB, no ROM-derived file, no Launcher file. Empty placeholder folders mark where the player's data goes.

Put the zip on a GitHub Release together with the source offer: the corresponding source is this repository plus upstream at the pinned commit (README, step 1). Include a short checksum list in the release notes.

## The game data (made by each player)

The game data is exactly the "derived from the player's ROM" row. Its layout mirrors the release folder:

```
<pack>/upstream/assets/generated/   graphics (PNG) + audio/programs.bin
<pack>/upstream/data/generated/     tables
<pack>/bytecode/data/generated/     tables as PS2 bytecode
<pack>/audio_pcm/                   music/, sfx/, cry/, index.lua
```

### Why the ELF does not extract by itself

A built-in extractor would run the upstream Lua ROM extractor, the Python image decoder (Pillow) and the audio renderer on the console. The tables take about a second on a desktop, but the image step depends on Python/Pillow, and the audio render (about 87 MB of PCM) is several times slower on the EE and would need most of the 32 MB of RAM. It is possible in principle, but it would be a large, risky change to the part that already runs well on hardware. Building the pack on the player's PC keeps the ELF unchanged.

### Command-line tool (works today)

The release carries `tools/gen1ps2.py` with everything it needs (the upstream ROM decoder, the Lua extractors and a prebuilt host Lua; sources for building one elsewhere):

```
python tools/gen1ps2.py verify "Pokemon Red.gb"
python tools/gen1ps2.py build --rom "Pokemon Red.gb" --out MyPokemonRed
python tools/gen1ps2.py mods list
```

`build` checks the ROM's SHA-1, copies the release payload to `--out` (without `tools/`), runs the upstream Python and Lua extractors, precompiles the tables with the PS2-format Lua,
renders the audio, and leaves a folder you can put on the USB drive as is. Tested on Windows (the Lua helper scripts also have POSIX code paths for macOS/Linux, which are untested; building the host Lua there needs a C compiler).
The same tool installs the recommended mods that cannot be shipped (`docs/MODS.md`).

### Website (GitHub Pages + WebAssembly): built

`web/` holds a static page that does the whole job in the player's browser; the ROM never leaves the machine and the site hosts only our code and the release package (no game data).

| Step | Engine | Verified |
|---|---|---|
| ROM check (SHA-1, size) | Web Crypto | yes |
| Graphics + base tables (`build_rom_data.py`, unchanged) | Pyodide + Pillow | yes: 18 + 495 files; PNGs are pixel-identical to the desktop output (byte differences are only the PNG encoder) |
| Text labels + audio programs (`extract_lua.lua`) | our PS2-format Lua (`vendor/lua`, 64-bit int / 32-bit float) built to WebAssembly with Emscripten (`web/lua_web.c`, `web/build_lua.*`) | yes: identical to the native build |
| Bytecode for the tables (`bytecode_pack.lua`) | same Lua/WASM, so the bytecode header matches the console | yes: byte-identical |
| Audio (`render_audio.lua`) | same Lua/WASM | yes: all 435 files byte-identical |
| Packaging | fflate streaming zip, downloaded from the page | yes |

The browser pipeline (`web/pipeline.mjs`) is shared with a Node test (`web/test_node.mjs`). Its output, compared with the copy of the game that runs on the console, differs only in PNG file bytes (same pixels); every table, bytecode file and audio file is byte-identical. Node run time: about 4 minutes with audio.
Hosting: `.github/workflows/pages.yml` builds the Lua with Emscripten, downloads `GEN1PS2-release.zip` from the latest GitHub Release, and publishes the site. Browsers cannot fetch GitHub Release assets cross-origin, which is why the workflow copies the package onto the Pages site itself.
To work on it locally: `web/build_lua.ps1` (or `.sh`) with Emscripten activated, then serve a folder containing `index.html`, `app.js`, `worker.mjs`, `pipeline.mjs`, `dist/lua.{js,wasm}` and `release/gen1ps2-release.zip`.

Release layout, for PS2 app launchers: `APPS/GME_gen1ps2/` (the game, with `gen1ps2.ELF`, `APPINFO.PBT`, `title.cfg`), `ART/` (cover), `credits.txt`. The launcher files and credits come from `release_extras/`; see the cover-art note below.

**Cover art.** The cover (`ART/gen1ps2.elf_COV.png`, also shown on the site as `web/img/cover.png`) is original artwork supplied by the maintainer. Whoever publishes a build is responsible for having the rights to anything they put in it; `make_release.ps1 -NoCover` leaves the cover out.

## Checklist before publishing a release

1. `tools/make_release.ps1 -Zip` and inspect `MANIFEST.txt` (no `generated`, `audio_pcm/*.pcm`, `bake`, Launcher files).
2. Decide which mods ship (see above).
3. Keep the README credit line, `LICENSE.MD`, and a link to the source.
4. State plainly in the release notes that no ROM or game data is included and that players must supply their own legally obtained copy.
5. Test the release by unpacking it fresh, running `gen1ps2.py build` with your own ROM, and booting the result (PCSX2 and hardware).
