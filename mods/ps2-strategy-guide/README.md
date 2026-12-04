# GEN1 Strategy Guide

An offline, read-only strategy guide for Pokemon Red inside GEN1PS2. Mod id `ps2_strategy_guide`, version 1.0.0,
Mod API 2. No other mod is required.

## Install and remove
Keep this folder at `mods/ps2-strategy-guide/` and build/run as usual. To remove it, switch it off in the mod manager
or delete the folder. It changes no engine file, no save format and no setting.

## Open
- **START menu > GUIDE**, or
- **L2 + R2** together while walking around (option `SHORTCUT`: L2+R2, SELECT+TRIANGLE or OFF).

With the L2+R2 shortcut, a single trigger still changes game speed, but on release instead of on press.

## Controls
| Button | Action |
|---|---|
| Up / Down | Scroll (hold to repeat); pan a map |
| Left / Right | Change tab; pan a zoomed map |
| L2 / R2 | Page up / down; zoom a map |
| L1 / R1 | Previous / next section |
| Cross | Follow a link / next map / reveal |
| Circle | Back, then close |
| Triangle | Contents |
| Square | Jump to where you are |
| SELECT | Progress checklist |
| START | Bookmark the section |

## What is in it
64 sections in 10 chapters covering all 222 maps. Tabs: Guide, Pokemon, Items, Trainers, Map. Location detection,
progress objectives read from your save, bookmarks, spoiler protection, two text sizes, low-memory mode.

Bookmarks and the last section are kept in the mod's save data, so they persist when you save the game.

## Mods that change wild Pokemon
The walkthrough's "Wild Pokemon here" lists and the Pokemon tab are built from your install, not typed in:

- encounter tables patched by any mod are shown as merged;
- the `encounter.table` preview hook is applied;
- Gen1WildQOL's **All 151** swaps species in while you play; its published placements are applied, and those
  entries are marked as added by a mod (the Mew event stays hidden until you unlock it);
- sentences that name a wild species are hidden when it can no longer be met there;
- any other mod that changes encounters during play is named, with a warning that the lists may differ.

## Limitations
- Old and Good Rod catches are only listed where a mod changes them for that map.
- Gifts, in-game trades, Game Corner prizes and much of the prose describe the original game. A mod that changes
  those (for example All 151's repeatable legendaries or link-cable item) is not reflected in the text.
- All 151 is read through the exports it publishes today; if a later version renames them, its swaps stop appearing
  and the guide warns that the mod changes encounters.
- Maps are schematic (terrain and markers), not screenshots.
- Not yet tested on physical PS2 hardware: see `docs/TEST_REPORT.md`.

## Checks
```
python tools/validate_guide.py
python tools/asset_budget.py
# from the project's upstream/ folder:
../build/host/lua54f.exe ../mods/ps2-strategy-guide/tests/run.lua
```

All walkthrough text is original. See `docs/CONTENT_SOURCES.md`.
