# PS2 Port Audit

Based on the Pokemon Gen 1 Recompilation Project by BOIS CLUB GAMES, LLC
(https://github.com/bryanthaboi/gen1recomp). Upstream commit audited:
`53ad85ca5480cb6d52a578e01c24854ae21ae242` (2026-11-16).

Method: static analysis only (`tools/ps2_asset_packer/closure.py`, ripgrep). Nothing here was
verified by running the Lua engine on PS2 or PCSX2 yet. Dynamic `require` calls are not followed,
so module counts are lower bounds.

## 1. Red boot path (from `main.lua`)
`main.lua` is launcher-centric (RomImporter, LauncherWindow, carts, online, Discord, Switch/Android hooks).
It is **Replace**: the PS2 port needs its own host. The essential Red sequence, `main.lua:683-754`:

1. `GameVersion.set("red")`
2. `CacheFs.prefix = GameVersion.cachePrefix(); CacheFs.mountVersion("red")` — overlays extracted data/assets
   so `data/generated` and `assets/generated` resolve.
3. `SaveData` setup (cart arguments pass `nil`).
4. `package.loaded["src.core.Game"] = nil; Game = require("src.core.Game"); Game:load({})`
5. Per frame: `love.update(dt)` (fixed step via `FixedStep`, `GameSpeed`) and `love.draw()`; input via `src.core.Input`.

Headless/test drivers already exist (`POKEPORT_AUTOPILOT`, `POKEPORT_DRIVER`, `tests/`), which are the model for PS2 smoke tests.

## 2. Module closure (static `require("literal")` from `src.core.Game`)
| Scope | Modules | Source |
|---|---:|---:|
| Everything reachable | 811 | 13.7 MiB |
| After excluding Gen2/Gen3, carts, online, link, save_convert, update, sync, net, launcher, importer UI, GBA/RSE | 167 | 3.0 MiB |

`Game.lua` statically references Gen 2/3 code, so the unpruned closure is not viable on 32 MiB.
Pruned set is dominated by `src.core` (763 KB), `src.mods` (619 KB), `src.battle` (449 KB), `src.render` (447 KB),
`src.world` (425 KB). `src.ui` shows only 10 files because screens are loaded via dynamic requires; the Gen1
screen set must be enumerated by a runtime trace. Plan: precompile with Lua 5.4 `luac -s`, load lazily,
and stub excluded modules with a loader that raises a clear "unsupported on PS2" error.

Excluded-module stubs must still satisfy `require` calls guarded by `pcall`; non-pcall references need individual treatment (Investigate).

## 3. LÖVE API surface used in the unpruned closure (call counts)
Top items: `graphics.setColor` 841, `draw` 475, `rectangle` 252, `newImage` 152, `newQuad` 136,
`image.newImageData` 134, **`graphics.setShader` 120 / `newShader` 59**, `setScissor` 76, `filesystem.read` 76,
`push/pop` ~65 each, `timer.getTime` 59, `setBlendMode` 54, `setCanvas` 46, `clear` 39, `filesystem.getInfo` 39, `math.random` 34,
`circle/polygon/line/ellipse`, `sound.newSoundData` 23, `audio.newSource` 18 / `newQueueableSource` 11,
`thread.newThread` 15 / `getChannel` 18, `newCanvas` 18, `filesystem.mount` 11, `newSpriteBatch` 5, `data.hash` 8.
Desktop-only (Exclude): `window.*`, `system.http*`, `system.vibrate`, `getSafeArea`, `mouse`, `event.pump`.

Classification:
- **Preserve/implement natively:** graphics draw/quad/image/canvas/scissor/transform/blend, filesystem, timer, math.random, joystick, keyboard.
- **Adapt:** `image.newImageData` (134 uses: CPU pixel access — memory and speed risk), `newQueueableSource`/`newSoundData` (audio),
  `thread` (audio worker → cooperative jobs), `filesystem.mount` (virtual FS), `data.hash`/`encode`.
- **Replace:** shaders (`setShader`/`newShader`, mainly in palette/GBC/Tile renderer path: `src/render/{Renderer,TileRenderer,PaletteFX,GbcPalette,ShaderFX}.lua`).
  Gen 3 shader users (`game3/*`) are pruned. Needs GS CLUT/modulation equivalents.
- **Exclude:** http, window, mouse, vibrate, Discord, Switch/Android code.

## 4. LuaJIT / Lua 5.1 dependencies (in unpruned closure, files)
`bit.*` 83 files (provide `bit` lib over Lua 5.4 integers — **Preserve via shim**), `ffi` 22 (mostly game3/Sensors/HostShell/PadHints — mostly pruned or stubbed),
`loadstring` 27, `unpack` 27, `setfenv/getfenv` 18 (**Investigate**: sandbox + mods; Lua 5.4 needs an `_ENV`-based `setfenv`),
`jit.*` 4. `string.pack`/`love.data.pack`: unused. Runtime: Lua 5.4.6 vendored, 64-bit ints, 32-bit floats (see PORT_STATUS.md);
integer-vs-float semantics differ from LuaJIT (`//`, integer division results, `math.floor` returning integers, `%d` formatting) and must be tested.

## 5. Data pipeline
`python tools/build_rom_data.py --rom <red.gb> --version red --out <dir> --assets <dir>` works headless on Windows
(needs Pillow). Verified on this machine: 18 data Lua tables (2.0 MB) + 513 asset files (1.2 MB) into
`local_game_data/generated/`. **Sound is not produced there** — it is decoded by `src/import/RomExtractor.lua`
(`data/generated/audio.lua`), so audio data needs a separate Lua-side extraction step (run under desktop LÖVE/LuaJIT or a
standalone Lua harness).
Maps/sprites as Lua tables load through the Lua heap; `maps.lua`, `text.lua`, `battle_anims.lua` need measuring (lazy load/binary index likely).

## 6. Mods
`src/mods` closure is 619 KB pruned. Cart coupling (`CartManifest`, `CartStore`, `carts.*`) must be separated from Loader/Manifest/Registry
per the project brief — not done. `LauncherMods.lua` is a proprietary Launcher file: **do not use**; original mod manager required.

## 7. Licensing notes
Do not copy: `src/import/{LauncherView,LauncherSettings,OnlinePanel,CartLabelArt,CartShape}.lua`, `src/mods/LauncherMods.lua`,
launcher UI in `RomImporter.lua`, `assets/launcher/`, `assets/labels/`. The pruned closure above still includes
`src.import` (6 files) — these must be audited so no excluded Launcher file leaks into the build.
Required credit string (README, in-app credits, any frontend): "Based on the Pokemon Gen 1 Recompilation Project by BOIS CLUB GAMES, LLC (https://github.com/bryanthaboi/gen1recomp)".

## 8. Open risks
1. Lua heap size of loaded game data and modules on a 32 MiB machine (unmeasured).
2. `love.image.newImageData` CPU pixel paths → texture upload cost.
3. Shader replacement for GBC palettes.
4. Float32 timing/precision.
5. Dynamic `require` / `setfenv` in mod sandbox.
