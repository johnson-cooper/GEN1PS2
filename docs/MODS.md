# Mods

The release ships only mods that are safe to redistribute. The others are recommended but are **not** included: their authors publish them, and some carry
Pokémon artwork or no licence, so you download them yourself from the author's repository. `gen1ps2.py` can do the download and the patching for you.

```
python tools/gen1ps2.py mods list
python tools/gen1ps2.py mods install Gen1WildQOL Gen1WildUI      # or: mods install --all
```

Each link below is pinned to the exact commit the PS2 port was tested with. Newer versions of a mod may work, but a patch may then fail to apply.
Mods run inside the console's memory budget (about 20 MB of Lua heap with six mods, see `PS2_MOD_COMPATIBILITY.md` in the repository docs), so installing all of them at once may not fit.

## Included in the release

| Mod | Licence | Notes |
|---|---|---|
| `ps2-3d-world`, `ps2-3d-characters` | this project (GPLv3 + upstream terms) | the 3D overworld and 3D characters |
| `ps2-strategy-guide` | MIT (this project) | in-game walkthrough: START > GUIDE, or L2+R2. See `mods/ps2-strategy-guide/README.md` |
| `gen1recomp-damage-numbers` | MIT | [source, v0.4.0](https://github.com/eduardocalafell/gen1recomp-damage-numbers/tree/68714d34b8fa9d91f0e294911d5f9af9be982549) |
| `gen1recomp-shiny-pokemon` | MIT | [source, v1.0.8](https://github.com/masterwebx/gen1recomp-shiny-pokemon/tree/2141b2ed35f4261d7306d8bb4d66a8c50e87125f) |

(The release script copies the two MIT mods from the build folder; they are code only.)

## Recommended, not included

| Mod | Licence situation | Pinned source | PS2 patch |
|---|---|---|---|
| **Gen1WildQOL** | MIT code, but bundles ~400 Pokémon sprite PNGs the licence cannot cover | [v1.35.0 (`95c5b8f`)](https://github.com/wild1walker/Gen1WildQOL/tree/95c5b8fbdb2a9174d3df0833b5b4e39742298ded) · [releases](https://github.com/wild1walker/Gen1WildQOL/releases) | **yes**, `patches/Gen1WildQOL-ps2.patch` |
| **Gen1WildUI** | MIT code, but bundles Pokémon item icons and battle backdrops | [`28316cc`](https://github.com/wild1walker/Gen1WildUI/tree/28316cc61241750199cdaf234feec5246ebd3ebc) · [releases](https://github.com/wild1walker/Gen1WildUI/releases) | no |
| **gen1recomp-dialogue-portraits** | no licence stated by the author | [`421a125`](https://github.com/Nezara/gen1recomp-dialogue-portraits/tree/421a125d8dded6f4046e80dbac99b36ad0b2abd0) | no |
| **gen1recomp-groovy-palette-frames** | MIT code + a separate art licence (`LICENSE-ART.md`, read it) | [v0.8.0-beta.2 (`c51bf2d`)](https://github.com/MadeinTaly/gen1recomp-groovy-palette-frames/tree/c51bf2dd162ab8dd0660c65853de466073b9a001) | no |
| **Nuzlocke** | no licence stated by the author | [`aa50982`](https://github.com/bryanthaboi/nuzlocke/tree/aa50982ea2c51c9adada80e4e584e923a8729730) | optional edit (below) |

If you want to ask for permission or report a licence problem, use each repository's issue tracker.

## Gen1WildQOL: the PS2 patch (needed)

Without it the mod works but spends a large share of the frame on per-NPC option reads and `require` lookups, and its facade breaks keyed proxies on the PS2.
The patch (MIT, same as the mod; copyright 2026 wild1walker) changes three files: `modules/QualityOfLife/bundle_npc_walk.lua` (resolve `require` once),
`runtime/optionset.lua` (cache option reads for the current frame) and `runtime/facade.lua` (keyed-proxy rewrite).

Automatic: `python tools/gen1ps2.py mods install Gen1WildQOL` downloads the pinned commit into `mods/Gen1WildQOL` and applies the patch.

By hand (needs Git, which is only used for `git apply`):

```
# 1. download and unzip the pinned commit (or clone it and run: git checkout 95c5b8fbdb2a9174d3df0833b5b4e39742298ded)
#    https://github.com/wild1walker/Gen1WildQOL/archive/95c5b8fbdb2a9174d3df0833b5b4e39742298ded.zip
# 2. put the folder in mods/Gen1WildQOL, then from the release folder:
git -C mods/Gen1WildQOL apply --ignore-whitespace ../../patches/Gen1WildQOL-ps2.patch
```

If the patch does not apply, you probably have a different version: use the pinned one above.

## Nuzlocke: optional controller-friendly menu edit

Nuzlocke works on the PS2 unpatched. I changed its rules menu so that held UP/DOWN repeats, L/R page up/down by six rows, and START saves the staged rules.
Because the author has not published a licence, the modified file is not distributed. If you want the same behaviour, add the following to `main.lua` of the pinned version yourself
(these are the lines I added; find the rules-menu screen constructor and its `update` function):

1. In the menu state table, after `inGameSaveFlash = 0`, add a comma and:
   ```lua
   repeatState = require("src.ui.MenuRepeat").new(
       require("src.ui.MenuRepeat").GEN2_DELAY,
       require("src.ui.MenuRepeat").GEN2_RATE)
   ```
2. In `update`, after `local editingAtStart = self.editingNumber`:
   ```lua
   local repeatDir = require("src.ui.MenuRepeat").direction(
       self.repeatState, self.game.input, { "up", "down" })
   if self.editingNumber then repeatDir = nil end
   ```
3. Replace the two `wasPressed("down")` / `wasPressed("up")` branches by `elseif repeatDir == "down" then moveCursor(1)` and `elseif repeatDir == "up" then moveCursor(-1)`,
   and add after them branches for `wasPressed("r")` (`for _ = 1, 6 do moveCursor(1) end`), `wasPressed("l")` (`moveCursor(-1)` six times) and `wasPressed("start")` (call the mod's existing save function for the staged rules).

`src.ui.MenuRepeat` is part of the upstream engine, so no other files are needed. This edit is a convenience, not a requirement.

## Installing mods by hand

Any gen1recomp mod is a folder with a `manifest.json`. Copy it to `mods/` next to `pokered.elf`, rebuild or re-copy the USB folder, and enable it in the in-game MODS manager.
The port can also run mods precompiled to bytecode to save memory (`tools/ps2_asset_packer/strip_mods.lua` in the repository), which is optional.
