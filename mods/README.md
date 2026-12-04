# mods/
Put ordinary Gen1Recomp mods here (one folder per mod, with manifest.json). Dev builds read this folder through the build/bin/mods junction.
Third-party mods are not distributed with this project.

`ps2-3d-characters` is this project's own mod (source copy in `mods_src/`): it switches the native 3D voxel characters on and off
(needs TILT on in OPTIONS). See docs/PS2_VOXEL_PLAN.md.

Minimap is parked in `../mods_disabled/` for now (the loader only reads `mods/`); move `gen1recomp-minimap` back here to enable it.
3D World (PS2) is this project's own mod, like 3D Characters (see docs/PS2_VOXEL_PLAN.md).

`ps2-strategy-guide` is this project's own mod too: an offline, read-only walkthrough opened from START > GUIDE or with L2+R2
(see `ps2-strategy-guide/README.md`).
