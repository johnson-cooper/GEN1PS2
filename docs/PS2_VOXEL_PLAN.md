# PS2 voxel renderer plan (lean host for voxel_characters)

Status: investigation and design only. No renderer code written yet. Findings come from reading the host
(absol89/DramaticShapeVoxelMod 1.11.2, id BATTLE_ART_VOXEL_FORK) and voxel_characters 1.6.0, and from PCSX2 runs.

## What the host actually is
- 325 Lua libraries, 6.3 MB of source in `lib/` (8.9 MB with data and main). The biggest areas have nothing to do with
  characters: League/Parade/Stadium scenes, interiors, flora, structures, water, sky, caves, Pokemon Tower.
- It registers a render pipeline ("VOXEL") that replaces the engine's 2D overworld with a 3D diorama: tiles meshed into
  voxel columns (`ChunkMesher`), a camera (`Voxel3D.viewProjection`), shaders, depth buffer, shadow map, AA, tilt-shift.
- It refuses to start unless `Voxel3D.available()`: needs `love.graphics.newCanvas` + `setDepthMode` + a compiled shader.
  The PS2 layer has none of these, so the 3D world and the staged 3D battles cannot start (battles also default OFF now).
- voxel_characters does not draw anything itself. It patches the host's character billboards and `Voxel3D.draw` ("life channel")
  to swap flat sprite cards for meshes built from the sprite's own pixels, plus breath/sway animation.

## Host complexity options (what to keep, what to drop on PS2)
| Option | Host choices | PS2 lean tier |
|---|---|---|
| VOXEL | OFF, FULL, 15, 35, 50, 75, 1ST, 3RD | OFF, 35, 50 (fixed pitch presets); no first person |
| R.DIST | SHORT, MEDIUM, FAR, FULL | SHORT only (current map + one ring) |
| AA | OFF, 2X, 4X | OFF (GS has no cheap supersample at 640x448) |
| T-SHIFT, V-CURVE, V-GRID | blur/curve/wire | drop |
| SHADOWS | cast or fallback blob | blob only |
| DAYTIME, sky, fog, water, caves, towers, flora, signs | many | drop, keep flat tint |
| Battle scene (3D staging) | ON/OFF | permanently OFF (user decision) |

## Proposed architecture (clean split)
1. Native C: `ps2.gfx3d` on top of gsKit.
   - Z-buffer (16-bit) enabled once; VRAM budget: 640x448x32 double buffer = 2.3 MB + Z 0.6 MB leaves about 1.1 MB for textures
     (current pool must shrink or the 3D path renders at 640x224 / reduced size).
   - Primitives: gouraud/flat triangle lists with per-vertex colour, textured triangles with perspective (Q), a camera matrix
     (look-at + perspective) transformed on the EE with VU0 macro mode or plain C floats.
   - Overworld ground: do not mesh tiles. Draw the engine's own 160x144 overworld as a perspective textured plane (this is the
     engine's TILT effect), then draw characters/objects as 3D on top with Z.
2. Lua "voxel lite" mod (written for this port, informed by the host): camera presets, ground plane, character
   billboards + extruded-sprite meshes, blob shadows. Provides only the small API voxel_characters touches.
3. Character meshes: greedy-meshed front/side/top faces from each 16x16 sprite, cached per sprite frame (about 60-300 triangles).
   Built in Lua once, stored as flat float arrays handed to native code.

## Memory plan (current baseline)
- Eight loaded mods: about 12.6 MB live Lua heap, EE headroom about 8.6 MB of the 32 MB.
- The host alone is about 8.9 MB of source and overflows memory. Even a pruned host must stay under about 2 MB of loaded Lua.
- Savings available without touching the sandbox:
  1. A pruned lean host (drop League/Parade/Interior/Flora/Structures/Water/Sky/Cave libs: roughly 85% of the source).
  2. Lazy module loading inside mods (most Wild UI / Wild QOL modules are not needed until a feature opens).
  3. Cap the ImageData/atlas caches and free large Lua tables after use.
- Tried (with your approval): letting the mod sandbox accept precompiled, stripped bytecode
  (`upstream/src/mods/Sandbox.lua` guarded by `PS2_ALLOW_BYTECODE_MODS`; `tools/ps2_asset_packer/strip_mods.lua`).
  Result on PCSX2 with the eight installed mods: sources 5.34 MB -> 2.20 MB of bytecode, but live Lua heap went UP
  (12.6 -> 14.1 MB) and 70 more engine modules were loaded (bytecode misses 34 -> 104), with 0 mod errors. The mods take
  different code paths once their debug info/chunk names are stripped, so the saving is not real. Reverted to source.
  The flag line is removed from `bootstrap.lua`, so the sandbox patch is inert. (Possible follow-up: dump WITH debug info.)
- One unexplained intermittent crash (TLB miss at about 11.6 s, during mod loading) happened once right after restarting
  PCSX2; a rerun with identical files was clean. Treat as unconfirmed until it repeats.

## Milestone 1 result (done): native 3D path, no Z-buffer
- Design change: the texture pool is only 640 KB (two 32-bit 640x448 frame buffers take most of the 4 MB VRAM), so a 573 KB
  16-bit Z-buffer would leave about 67 KB. Instead `native/ps2/gfx3d.inc` (`ps2.gfx3d`) uses painter's algorithm: meshes live in
  native memory (Lua keeps an integer handle), each draw transforms, back-face culls, depth-sorts triangles and submits flat-lit
  gouraud triangles; callers draw characters far-to-near.
- Demo (`runtime/voxel_demo.lua`, enabled by `runtime/dev_voxel.flag`): an original 14x16 bitmap voxelized to 4 layers.
  Greedy meshing cut it from 1,064 to 212 triangles (about 8 KB native per character, 0 KB of Lua heap after building).
  15 rotating characters render correctly in PCSX2 (occlusion, culling, lighting) at about 9.4 ms of Lua+native submit per
  frame, about 0.6 ms per character. Building one mesh took about 80 ms (do it once per sprite frame and cache).
- Not yet done: textured ground plane, real sprite pixels, depth cue, speed tuning (qsort per draw), API shim for voxel_characters.
- Lua heap: the demo adds well under 0.5 MB; the 8-mod baseline stays about 12.6 MB live.

## Milestone 2 result (done): tilted ground plane
- The engine's own TILT mode (src/render/Tilt.lua, option row TILT 15/35/50, now un-hidden) already separates the world into a
  ground pass (world canvas) and an upright billboard pass. The PS2 layer cannot blit canvases, so instead:
  `ps2.gfx.ground(on, wvw, wvh, angle, focal)` (native, `native/ps2/main.c`) warps every tile quad / image drawn while the
  world canvas is active through the same `groundPoint` math as two affine-textured triangles (8px tiles, so distortion is
  invisible); `runtime/bootstrap.lua` toggles it from a `love.__ps2_canvas_hook` fired by `setCanvas`.
- Billboards: the engine already offsets each upright sprite to its projected foot point. Two PS2-specific corrections in the
  hook: centre the world-canvas coordinates on the 160x144 screen, and cancel the pass's `UPRIGHT_MARGIN` (160 px) shift that
  the engine normally undoes in a canvas blit we do not perform.
- Verified in PCSX2 (Pallet Town, tilt 35): perspective ground, upright player and NPC standing on it, correct occlusion order.
- Cost: draw about 36 ms/frame vs about 9-14 ms flat (about 2,100 tile quads/frame; the tilted view renders a canvas 284x255,
  1.77x the screen). Not yet at 60 fps. Next: shrink `Tilt.VIEW_MARGIN`, cull tile rows the projection never shows, cache the
  projected tile grid, skip hidden-by-sprite draws.
- Optimization pass (profiled with `tools/host/tilt_bench.sh` and the `TILTPROF` hook, enable with a 4th flag number `1`):
  the engine billboards every neighbour-map NPC even when it projects hundreds of pixels off-screen, about 0.7 ms each
  (`OS:billboard` was 17-19 ms/frame). `bootstrap.lua` now wraps `OverworldState.billboard` and skips billboards whose projected
  foot is outside the 160x144 screen plus a margin. Result (Pallet Town, 8 mods, PCSX2): draw 37 -> 19-22 ms/frame; flat
  is about 16 ms in the same scene, so tilt costs about 6 ms extra. Remaining tilt cost: native tile warp about 5.6 ms
  (2,100 quads/frame, most culled by the projection) and Lua map drawing for the 1.77x larger view. Overriding
  `Tilt.VIEW_MARGIN` at runtime did not shrink the canvas (computed elsewhere); a follow-up is to cap the grown view in
  `Renderer` and skip tile rows the projection never reaches.
- Dev: `runtime/dev_tilt.flag` = `<frame> <level>` warps to Pallet Town and sets the tilt level (delete after use).

## Milestone 3 result (done): 3D characters in tilt mode
- `ps2.gfx3d.sprite_mesh(imageId, qx, qy, 16, 16, depth, flip)` (native, `native/ps2/gfx3d.inc`) builds a voxel mesh from a
  sprite-sheet frame already in RAM (extruded 3 voxels, only front/top/left/right faces, greedy-merged: about 110-190 triangles,
  about 4-6 KB native per frame, no Lua heap). `camera_tilt` expresses the engine's TILT ground camera as the orbit camera
  (elevation = 90 deg - tilt angle) and `draw` leans the mesh toward the camera so the silhouette matches the original sprite.
  Counting sort replaces qsort (O(n), no comparator calls).
- Hook: the engine's `OverworldState.billboard` wrapper in `runtime/bootstrap.lua` sets the foot position; `love_ps2.lua` routes
  a 16-wide-sheet 16x16 draw made inside a billboard to the voxel path, cached per (image id, frame, flip) with a 150-mesh
  bound. Colours come from the already zone-recoloured sheet, so palettes and COLORS modes carry over.
- Verified in PCSX2: player and NPC render as chunky 3D bodies standing on the tilted ground with side shading, correct
  occlusion order (engine y-sort). Tilt mode with 3D characters runs at about 17-18.5 ms frame period (see PS2_PERFORMANCE.md).
- **Packaged as a mod you can turn on and off.** `mods/ps2-3d-characters` (id `ps2_3d_characters`, source copy in
  `mods_src/`, this project's own code) appears in the mod manager like any other mod. It only publishes settings
  (`Tilt.ps2_voxel = { enabled, depth }`, refreshed every input step); the native renderer does the drawing. Options: `3D
  CHARACTERS` ON/OFF and `BODY DEPTH` THIN/NORMAL/THICK (2/3/4 voxels; the mesh cache key includes the depth). Disabled, or with
  the folder absent, no meshes are built and the flat billboards return (checked in PCSX2: 0 meshes, flat sprites, 8 other mods
  unaffected). It only draws while TILT is on in OPTIONS. `runtime/voxel_chars.off` remains as a developer kill switch.
- Red has no overworld Pokemon followers, so there is no POKEMON option (it would do nothing).
- Not done: walking/turn animation beyond the sprite frames, blob shadows, the third-party voxel_characters mod itself (needs the
  host API; this lean built-in path replaces it).

## Milestones
1. `ps2.gfx3d` prototype: Z-buffer on, a rotating coloured cube in PCSX2; measure frame time and VRAM.
2. Perspective-textured ground plane fed from the engine canvas.
3. Character mesher + extruded sprites + blob shadow in a standalone lean mod.
4. Provide the host API subset and test voxel_characters against it; prune what it does not call.
5. Options rows (angle preset, R.DIST) wired into the manager; document limits.

## Milestone 4 result: extruded world, as a mod (`ps2_3d_world`, PCSX2 only)
- **Mod, not built in.** `mods/ps2-3d-world` (id `ps2_3d_world`, copy in `mods_src/`) publishes `Tilt.ps2_world = { enabled, height, sides }` and
  draws nothing itself. Options: `3D WORLD` ON/OFF, `BLOCK HEIGHT` LOW/NORMAL/TALL (4/6/9 px), `SIDE WALLS` OFF/ON. Absent or disabled, the tilted ground
  is drawn exactly as before (the elevation grids are never built). Only active in TILT view; flat mode is untouched (9.2 ms work, unchanged).
- **What is raised:** every 16 px collision cell the engine says is not walkable (houses, trees, fences, signs, interior walls, furniture, cave rock),
  except water (animated tiles). The engine's own `Map:isWalkableCell` decides, so it follows the game's rules and Cut-tree/door block swaps
  (`TileRenderer:rebuild` drops the grid). One byte per 8 px tile, built once per map in Lua (`TileRenderer.lua`, `ps2Elevation`).
- **PS2-specific design:** no Z-buffer (640 KB texture pool), so raised tiles rely on the north-to-south order the tile batches already have (far to
  near); no new textures (south wall = the tile's bottom texel row stretched, side wall = its edge texel column; top = the tile itself); no per-frame
  Lua work; walls darkened by vertex colour (0.80 south, 0.62 side) instead of lighting; a hard cap of 200 raised tiles per frame; projection by a
  per-row table (about 500 divisions rebuilt only when the camera changes); textured quads are written straight into the GIF queue
  (`fast_tex_quad`, 1.6 us vs gsKit's 2.3 us); rows the projection cannot show are skipped by bisection over the tile batch.
- **Cost (PCSX2, Pallet Town, TILT 35):** about 140 raised tiles per frame, native batch time 3.35 ms vs 3.05 ms world-off before the batch
  optimisations (so the batch is now cheaper than it was without the mod); frame work 13.1 ms with side walls ON vs 11.8 ms with the mod off, 16.9 ms
  period (about 59 fps); side walls OFF (default) about 13.0 ms and 16.8 ms. Each raised tile costs about 8 us (top + south wall [+ side wall]).
- **Not done / ideas:** an indexed mesh path for real 3D props (trees as blocks with canopies), roofs with slope, shadows, per-tile heights
  (e.g. low fences vs tall houses: currently one height), culling raised tiles hidden behind taller ones, a second raised layer (stairs/ledges).

## Milestone 4b (supersedes the per-tile lift above): volumes, after the DramaticShapeVoxelMod's approach
The first version lifted every solid tile and painted its art on top, which looked like slabs. The DramaticShapeVoxelMod ("3dSen" idea) groups solid tiles
into volumes that rise to the height they are drawn and folds the art up onto the south face. A PS2-sized version of that is now in
`native/ps2/main.c` (`draw_box`) with the volume finder in `upstream/src/render/TileRenderer.lua` (`ps2Elevation`):
- **Volumes:** per 8 px tile column, runs of solid tiles (collision cells the engine marks non-walkable, minus water) are cut into volumes of at most 6
  art rows, sorted far to near. Built once per map; one 18-byte record each.
- **Shape by art rows R:** R <= 2 (trees, fences, signs, furniture): all rows stand up on the south face, the top tile is the roof. R >= 3 (houses, cave and
  room walls): the lower R/2 rows stand up as the front wall at true scale (the real doors and windows), and the upper rows (which ARE the roof in the 2D
  picture) are laid on top, stretched over the footprint. Height is `HEIGHT` px per standing row (LOW 4, NORMAL 6, TALL 8).
- **Lighting without lights:** roof 0.92, side wall (the one facing the screen centre) a flat tone at 0.60, front face darkening 14% toward the ground,
  a translucent cast shadow down-right of every volume of 2+ rows, and one contact-shadow strip per building. All flat vertex colours, alpha-blended quads.
- **PS2 budget:** no Z-buffer (volumes are drawn after the ground, far to near); no new textures or per-frame Lua; a two-division early reject before a
  volume is projected; quads written straight into the GIF queue; at most 420 volume quads per frame; **a budget governor** in `bootstrap.lua` watches the
  smoothed EE work per frame and steps the world's detail down (side walls, then shadows, then the volumes) above 14.2 ms, back up below 12.8 ms with
  back-off, so a heavy map keeps 60 fps by dropping detail rather than frames.
- **Mod options:** 3D WORLD, HEIGHT, SHADOWS, SIDE WALLS (`mods/ps2-3d-world`). Verified in PCSX2 on Pallet Town (house with roof, front wall and shadow;
  fences, signs, trees), Viridian City (Poke Center/Mart roofs, fences), Red's house interior (shelves, table, TV, counters with shadows).
- **Cost (PCSX2):** Pallet Town TILT at full detail 12.0 ms work, 16.6 ms period (60 fps), no errors. In larger towns (Viridian, Pewter) the base engine
  work is already 13-14 ms with the world off, so the governor settles at a lower detail level (Pewter was flat in the screenshot): more headroom there needs a
  cheaper engine frame, not a cheaper world.
- **Not done:** colour-keyed transparency for sprite-like tiles (fences and trees still show their tile background), tree canopies as real props, per-tile
  heights, hidden-volume culling, different roof treatment for gabled roofs.

### Milestone 4c - colour-keyed props, wall tones (PotatoVoxel review)
- PotatoVoxel (Nexhas28) uses the same volume idea (art folded onto the south face) plus alpha discard so props are silhouettes, baked per-face
  shade, and cheap tree cards. Adopted here: colour key for props and per-face tones. Not adopted: shadow maps, async meshing (need a Z-buffer/GPU shaders).
- Props (volumes of at most two rows: trees, fences, signs) are drawn from a keyed copy of their tile: the background is found by flood fill from the
  tile border over its lightest colour and made transparent. The copy lives in the unused padding rows of the tileset texture (no extra VRAM; a
  separate 32 KB texture overflowed the 640 KB pool and flushed it every frame). The ground under a keyed tile is drawn in its background colour.
- The engine draws the tile window once per palette zone, each with its own recoloured tileset image, so key tables are kept per image (TS_MAX 8).
- Side walls: flat tone from the brightest mid-tone of the base, first wall and roof tiles (was one texel of the roof, often black); west 0.78, east 0.62.
- Verified in PCSX2 only: Pallet Town 60 fps (work 12.3 ms), Route 1 and Viridian 58-60 fps (work 13-14 ms), zero pool flushes, no Lua errors.

### Milestone 4d - gables, repeat units, interleaved volumes (PotatoVoxel deep dive)
- Buildings (columns of 3+ rows without a repeating pattern): front wall = lower rows at true scale up to the eave; roof = 2 art rows (3 for 6-row
  buildings) as a gable (ridge at mid-depth, back slope darker, gable end on the side wall), as PotatoVoxel's buildVolume does.
- Repeat read: a tile pattern repeating up a column (period 2..6) is a stack of separate objects (trees, cliff faces), not one tall box (TileRenderer.lua).
- Occlusion without a Z-buffer: drawbatch only QUEUES volumes (per palette zone, with its scissor and tileset image); boxes_upto(foot y) draws those
  at or above each character's feet right before the engine draws it (OS.billboard wrapper), the rest when the upright pass ends. Characters north of
  a building are now covered by it instead of standing on its roof.
- Governor floor is level 1 (volumes stay on) unless the smoothed work is over 17 ms: stepping to level 0 looked like the world flickering to 2D.
- One-row props get a lid (brightest texel of their art); signs/fences are 0.65 rows tall. Known: a black eave band on some buildings is original art.
- Doors: a walkable warp cell with a solid cell directly north is folded into the volume (TileRenderer.lua ps2Elevation), so the door art stands up
  in the front wall and the column keeps the neighbours' height and roof instead of lying flat on the ground (verified: Red's house, Viridian Center).
- Facades are 2 art rows (windows plus the 2-tile door) for buildings of 6+ rows: everything above is roof (the awning/eave band lands on the slope's
  front edge); ridge rise is capped at 2 rows. Fixes Oak's lab door (verified in PCSX2: Oak's lab and the two Pallet houses).
- Props (keyed, R<=2): lid (brightest texel, 3.5-4.5 px deep) at the top of the silhouette, dark side face on the exposed end, shadow from the back face
  (not the whole 2-row footprint). 4th roof art row of tall buildings (R>=6) is a vertical fascia at the eave, slope uses 3 rows.
- Characters get a soft contact shadow (3 translucent rects) at level >= 2. Dev: stats.flag containing `boxdump` logs tall volumes (tile ids per column).
- Measured (PCSX2): Pallet Town 60 fps / 12.4 ms; Pewter and Viridian 17.5-18.6 ms period at 13.8-14.6 ms work, i.e. NOT 60 fps there yet (engine base cost).

### Milestone 4e - performance pass for big towns (PCSX2 measurements)
- Where Pewter's 3D-world time went: the volume flush walked about 1,440 boxes per frame (every column of every queued map, 6 maps) to draw 142 quads;
  a cheap horizontal reject against the world canvas cut that to 90 boxes (2.46 -> 1.13 ms). The same reject is in the ground tile loop.
- 3D characters (gfx3d.inc): flat triangles go through `g3_fast_tri`; the sorted, shaded, projected triangle list is cached per mesh/camera/yaw/lean/
  scale/tint and foot position (0.5 unit) and only translated (12 entries): 1.32 -> 0.30 ms for 3 characters. Cache entries die with their mesh.
- proj_xyz caches the (y, z) scale shared by the columns of one building (invalidated by ground()); no measurable change (the cost was elsewhere).
- Governor: states 5..1 (all, no side walls, no shadows, no 3D characters, flat ground). It sheds only on sustained smoothed work above 15.4 ms and
  recovers below 12.2 ms. Measured: shedding everything optional in Pewter only moved work from 13.6 to 13.1 ms, so late frames there are the base game's.
- Measured now (PCSX2, saved zoom option): Pallet Town 16.5-16.7 ms period (12 ms work); Pewter and Viridian 16.8-18.2 ms (13.5-14 ms work, periodic spikes
  from NPC updates and animation): NOT a stable 60 fps in the two heaviest towns. Dev: stats.flag "spikes" logs late frames with per-stage times,
  "prof" adds boxes/gfx3d per-frame cost lines, "boxdump" lists tall volumes.

### Milestone 4f - lawn stripes, rounded props, safer reads
- Mown-lawn stripes: in a window batch with the 3D world's shadow level on, every other 2-row band of grass tiles (average colour clearly green, per-tileset
  table) is drawn at 90% brightness. No extra quads.
- Keyed props are lit like cylinders: bright left half, darker right half (2 quads per prop row). Keying only when the tile's lightest border colour is
  light (a brown or dark border is the art, not a background). A prop's side face takes the lid's bright texel, not the tile's median (that was black).
- Unkeyed props: the top is a 6 px strip, not the whole 2-row footprint; their ground tile is drawn under the slab (grid value 2 = prop cell).
- Tile loop: per-row visible x range (the canvas is wider than the screen) cuts ~0.3 ms.
- `ps2.fs.read` reads into a Lua buffer (a malloc'd temporary used to fail permanently with "out of memory reading <mod file>" when the heap was briefly full at boot).
- Not drawn by the volume code (checked with runtime/noprops.flag): the large tree blocks and log stacks seen in Pewter at this zoom come from the engine's
  own ground/billboard drawing.
- Measured: Pallet Town and Route 1 hold 60 fps; Viridian 17.5 ms, Pewter 17-18 ms (13.5-14 ms work).

### Milestone 4g - ground tile runs (GS region repeat)
- Horizontally adjacent copies of the same plain 8x8 ground tile (same row, same shade) are one quad: CLAMP_1 = REGION_REPEAT with MINU/MINV = 7 and MAXU/MAXV =
  the tile's own origin repeats the tile along the run (exact: a row is linear in screen x). Ground quads now use a 12-doubleword packet with the CLAMP write first
  (the slot the NOP used), every ground quad writes its CLAMP, and drawbatch restores gsKit's clamp afterwards (gsKit_set_clamp RESET) when a run was used.
- Pewter: 572 -> 424 quads per frame, tile batch 1.91 -> 1.58 ms; screenshots identical.
- Measured now (PCSX2): Pallet 16.5, Route 1 16.5, Viridian 16.5-16.8, Pewter 16.5-17.4 ms period (13.2-13.7 ms work). Pewter is still marginal.

### Milestone 4h - governor retune, column merging (off), host file retries
- Governor: sheds when smoothed work stays above 13.8 ms (late frames start at about 14 ms of average work), recovers below 12.4 ms; floor is state 3 (no side walls,
  no shadows, no prop lighting split) - the 3D characters are never shed except under real overload (they cost 0.3 ms and shedding them read as flicker).
- Identical building columns can be merged into one wide volume with region-repeat tiles (`g_box_merge`, code kept, off): it saved only 2% of volume quads
  because identical columns are rare. quad4 always writes its CLAMP explicitly (cached gsKit value).
- `ps2.fs.read` and the PNG decoder retry (4 attempts) on a failed open, a bogus size or a short read: the emulator's host: file system occasionally returned
  those under load ("out of memory reading <mod file>", "ImageData load failed ... invalid argument").
- Measured now (PCSX2, stats line included): Pallet 16.5, Route 1 16.5-16.7, Viridian 16.5-17.2, Pewter 16.5-17.1 ms period; work 11-13.5 ms. The windows above
  16.7 each contain the one slow frame the stats line itself causes.

### Milestone 4i - border trees, void fill, barrel look
- The tree row right outside an overworld map (RING = 2 tiles, only on sides without a connected neighbour) is part of the elevation: the grid is offset by the ring
  (Elev.ox/oy), ring boxes get pad bit 1 and a ground patch in their background colour, and are only drawn when their art can be colour-keyed.
- Props always show their front: stacked trees/posts are separate objects, so the one in front no longer hides the one behind (this is what makes the map's own edge
  tree column read as grey barrels with white lids, as in the reference).
- The engine's border fill (void) is a 32x32 image baked on a canvas, which does not exist here, so outside the map was black. It is now baked natively
  (`ps2.gfx.bake_block`, 16 tiles copied from the coloured tileset image) and drawn with GS REGION_REPEAT, one wide quad per 8 px row. Cached per tileset image.
- Measured (PCSX2): Pallet 16.5, Route 1 16.5, Viridian 16.5-17.2, Pewter 16.5-17.0 ms period (stats line included); ring boxes add about 0.3-0.7 ms near a map edge.
- Dev: runtime/noring.flag turns the border trees off, runtime/noprops.flag hides prop volumes.

### Milestone 4j - tall buildings, repeat detection, side-wall art
- Root cause of the "black band" on Oak's lab and similar buildings: volumes were capped at 6 art rows, so a taller building was split into two stacked
  volumes; the upper one had no front (the lower one was in front of it) and the lower one started its own roof, leaving a hole between them (it showed the
  clear colour, black; since the border fill now draws behind, it showed the void pattern). BOX_MAXR is now 10 (Box = 26 bytes, string.pack with 10 tile ids).
- Repeat detection is column-wide: the smallest period p <= 6 for which 3 of 4 rows equal the row p below. A column of one tile (map-edge cliffs and tree columns) is a
  stack of small props even when its bottom tile differs (they used to become tall flat-topped blocks).
- Side walls show the wall's own art: per wall row, the outer edge pixel column of the tile stretched across the depth (a row whose edge is near black or green keeps the flat tone).
- Measured (PCSX2, stats line included): Pallet 16.5-16.7, Pewter 16.5-17.2 ms.

### Milestone 4k - side walls beside props, void fill only when visible
- A side wall is hidden only by a real building/block cell (grid value 1); a prop (sign, fence post) next to the wall no longer suppresses it. This was the old
  "black wedge" beside Pallet's top-right building: the side face was skipped because a sign stood next to it.
- The void fill (border image repeat) is skipped when the whole view lies inside the map body: its 32 full-width quads per frame cost about 0.3-0.7 ms in towns
  (Viridian went from 17.0-18.4 ms back to 16.5-16.8 ms). Near a map edge it is drawn as before.
- Pewter's four large tree trunks are prop volumes (keyed trees with lid and lit sides, i.e. the barrel look); the outer trees of that row are not solid in the
  game's collision map and stay flat ground tiles.
- Measured (PCSX2, stats line included): Pallet 16.5-16.8, Route 1 (edge, void drawn) 16.5-16.7, Viridian 16.5-16.8, Pewter 16.5-17.1 ms.

### Milestone 4l - bigger barrel lids; tree-row investigation (open)
- Two-row keyed props (trees, posts) get a 7 px deep lid (was 4.5): the map-edge tree column reads as grey barrels with caps. No measurable cost
  (Pallet 16.5-16.7, Pewter 16.5-16.8 ms in the last windows).
- Open: in Pewter only part of a tree row (the central four) becomes volumes. Checked: all tree tiles (64/80/65/81) are keyed in every palette image
  (nslot 24-32 of 32 slots per tileset: the keyed-copy area is nearly full, so tilesets with many prop tiles could fail to key some), and boxes exist for the
  whole row in the elevation dump; the flat ones may belong to neighbour maps' windows (5 queued maps there). Not resolved.

### Milestone 4m - tree rows above buildings, keyed slots, back slope (resolves the Pewter tree-row item)
- Root cause of the "part flat, part huge" tree row in Pewter: in the columns where a tree row stands directly above a building, the solid run continued from the
  tree cells into the building cells, so trees + building became one tall box whose roof art was the tree tiles stretched over the building. The builder now
  remembers two-row tile pairs that stand alone somewhere on the map (isoPairs) and cuts those cells out of any longer run (cells align to even rows); the
  rest of the run is emitted as before.
- Keyed-copy slots: a tileset whose padding is used up (32 slots for a 128x48 tileset shared by 5 queued maps) is re-allocated 128 rows tall (160 slots); no pool
  flushes were seen (poolFlushes=0).
- The back roof slope is always drawn: with it skipped (a detail saving I added earlier) the far half of a building's footprint, whose ground is not drawn, shows a
  hole behind the ridge. A tall building now correctly hides the trees north of it.
- Measured (PCSX2, stats line included): Pewter 16.5-17.1, Viridian 16.5-16.7, Pallet 16.5-16.7 ms.

## Milestone 4n - PotatoVoxel deep dive, vanishing props, round props (2026-11-29)

Study of `refs/potato_voxel` (cloned for reference only; the repo carries no licence -- it is a fork of the unlicensed DramaticShapeVoxelMod -- so none of its code or `.vox` assets is copied into this port).

What it does (lib/Structures.lua header, data/voxel_heights.lua, assets/vox/README.md):
1. Flood-fills connected solid regions of the map; background pixels = the light colour connected to walkable ground (our colour key does the same job).
2. Tiles that are mostly background are sprite-like: per-pixel objects at their drawn height, thin depth (fence = row of true posts).
3. Everything else is a volume whose height comes from the drawn run, repetition capping it.
4. Round scenery (`cylinder` class: tree canopies, grey bollards) is a 16x16 cell (two tile columns) built as a revolve: each pixel row of the silhouette is a disc, so the front view is the sprite and the plan view is round. `pole_stone.vox` is a 16 px diameter, 16 px tall hollow drum with lit/shaded rim voxels.

Findings and changes here:
- Vanishing props: `boxes_flush` drew boxes far to near and stopped at BOX_QUAD_CAP (420 quads) per palette zone, so the NEAREST boxes disappeared on dense maps (Route 2 dropped 687 of 1422, Route 22 416 of 680). Cap is now 1600 and detail is tiered instead: full under 300 quads (or whenever the governor keeps side walls on), one octagon lid with no bands or side face up to 500, bare props beyond. Every visible box is now drawn (Route 2: 456 of 456).
- Round props: the two columns of a 16x16 round cell are paired (`pairpos`): one octagonal lid with chamfers only at the outer ends, one light-to-dark ramp across both columns. The lid colour is a mid tone of the art when its brightest texel is a green (a canopy highlight is the same lime as the ground).
- Cost: dense maps are heavier now (Route 2 ~14.4 ms work, Viridian ~15 ms at the 50 deg tilt on PCSX2); Pewter ~12.5-13.4 ms.
- Not done: true per-pixel revolve (needs per-voxel geometry beyond the PS2 budget); sprite-stack slices are the viable PS2 route (N stacked slice quads per round prop).

## Milestone 4o - tree model, shed-state side walls (2026-11-29)
- Trees (two-column round props whose lit texel is green) are one model per 16x16 cell, `draw_tree` in native/ps2/main.c: a trunk post plus three stacked drums (front skirt + hexagon top as two quads each), about 10 quads per tree, coloured from the art's own mid/lit texels. The proportions (3 px trunk under a ~14 px ball tapering at the top) follow PotatoVoxel's kanto_tree_small.vox as a reference; no PotatoVoxel code or asset bytes are used, the geometry is generated here. Tier 2 (bare) falls back to the old lid.
- Side walls shed by the governor are now one flat grey quad (plus the gable end) instead of nothing, which left the un-drawn footprint ground as a black wedge beside buildings.
- Measured on PCSX2 at the 35 deg tilt: Route 2 12.7-13.0 ms work, Viridian 12.1-12.4 ms, mostly 16.5 ms periods.
- Bollards (tile 42/43 pairs with a grey lit texel) are one drum (`draw_drum`: lit/shaded skirt halves plus a rimmed hexagon top). Bare-tier threshold raised to 800 quads so dense maps keep the models on the nearest props (Route 2 at 35 deg: 13.1-13.7 ms work, 809 quads).
- Brown round posts and barrels (lit texel r > b+50) are one narrow drum per tile column (`draw_drum`, ~7 quads each). The grey drum is limited to tile 42 so picket fences are not turned into drums. Measured at 35 deg on PCSX2: Viridian 10.8-11.0 ms work, Pewter 11.5-12.3 ms, every sampled window at 16.5-17.2 ms (no 33 ms frame in 6 windows).
- Roof gable ends are three stacked, narrowing steps (`gable_steps`) instead of one triangle; compiled and run, but no gabled building end was in the captured frames, so the look is not yet verified. 50 deg re-measure: Pewter 12.6-13.4 ms (about half the windows clean), Viridian 14.6-15.3 ms (about 55 fps, accepted). Route 2 re-measure failed (the capture lost the window).
- Gable steps verified in a Pewter capture at the 50 deg tilt: the roof ends show a stair-stepped silhouette. Viridian west shows the tree model with brown palette-zone colours, and boulders as stacked grey drums.
- Next: darker greens.
- `Tilt.VIEW_MARGIN` 0.35 -> 0.18 (upstream/src/render/Tilt.lua, local patch): the tilted world canvas covers less map beyond the screen. Viridian at 50 deg 14.6-15.3 -> 13.9-14.7 ms work; Pewter unchanged (12.4-13.0 ms). Corners checked in one Viridian capture only; if a map shows void at the screen corners at 50 deg, raise it again.
- Margin 0.08 was tried and gave no further gain (Viridian 14.7-15.4 ms, Route 2 15.0-15.5 ms at 50 deg), so 0.18 stays.
- Tree tiers darkened (skirts 0.32/0.42/0.52, tops 0.50/0.66/0.84, cap 0.92 of the art's mid/lit texel) for contrast against the lime ground; checked in a Viridian capture at 50 deg. A darker-texel variant (15th percentile) was tried and made the trees lighter, so it was reverted.
- New saves now default to the 50 degree tilt (upstream/src/core/SaveData.lua default options, local patch); existing saves keep their stored tilt.
- Bollard leftovers fixed: the right column (tile 43) draws nothing when the left column's drum draws, and the floor under tiles 43/58/59 is tile 42's background colour. Checked in a Route 2 capture.
- All grass tiles in the 3D world are drawn at 88% brightness (mown stripes, only with shadows on, at 80%) for darker greens. Viridian at 50 deg: 14.8-15.6 ms work (about +0.9 ms: a grass_tile lookup per ground tile). If that cost matters, cache the grass flag per run in the ground loop.
- The grass lookup now reads the per-tile cache inline. Pewter at 50 deg is unchanged (12.5-13.1 ms), so the grass tint itself is cheap; the earlier Viridian +0.9 ms compared different map positions (12,20 vs 20,20).

## Milestone 4p - user review fixes (2026-11-29)
- Ledges: the "trees you can walk across" were hop-down ledge cells (tiles 13/29/39/54/55 of the overworld tileset) whose pale green edge art matched the tree model. Any prop box containing a ledge tile is now low (0.45 of a prop's height) and never a tree / drum / post / octagon-lid model.
- Ground under keyed props: the floor is now the plain ground tile the art's background was painted from (the tile that agrees with every background pixel; grass tile 29 for trees, tile 0 for the path), textured, instead of one flat colour.
- Side walls: the governor no longer sheds them (a textured wall is only a few quads); only the mod's SIDE WALLS option turns them to flat grey.
- Brown posts use the art's mid tone for their top (the lightest texel was a pale grey). Signs keep a flat rectangular lid. The bare-tier threshold is 1100 quads.
- Not done yet: rock/cliff walls (extruded art looks wrong), building art with ground-coloured corners drawn opaque, tall thin lime spikes seen over a cliff in one screenshot (cause not found), props appearing and disappearing while moving (cause not found beyond the quad budget).
- Mountain-top floor tiles (Route 3's plateau) were drawn as brown stacked "trees": the tree model matched any pale-green-lit pair and the post model any brown-lit one. Models are now matched by tile id: trees only for tiles 64/65 (over 80/81), posts only for tile 14 (over 85), bollards only tile 42/43. Checked in a Route 3 capture: the plateau shows its rocky floor art again.
- Side walls are only drawn where the neighbouring column has no solid cell at any row of the box (taller neighbours hide the face); aimed at the thin sliver walls beside uneven cliff/hedge tops. Not yet confirmed against the lime spikes in the user's screenshot.
- Governor ladder rewritten after Route 3 (tall grass: about 1,300 ground quads a frame, plus ~480 boxes) measured 19-24 ms of work at 50 deg (locked 30 fps) and flapped between the flat and 3D states every few seconds at 35 deg (17 ms vs 11 ms): states are now 5/4 full props, 3 lite props, 2 bare props, 1 flat (only above 20 ms smoothed work). The tilt steps from 50 to 35 deg for the rest of the map when work stays above 20 ms (`tilt governor` log line); re-entering a map re-applies the saved level. Route 3 after: 14.1-14.8 ms work, 17.7-18.9 ms periods (about 55 fps), 3D world stays on, no flicker. The native side takes the sides argument of ps2.gfx.lift as 1 = full, 3 = lite, 2 = bare props.
- Mountain wall tiles (2, 36, 52) are capped at 1.6 rows of height. The diagonal rock pillars seen on Route 3 did not change, so they are not those blocks; cause not found.
- Ledges use PotatoVoxel's "top art" mode (docs/POTATOVOXEL_STUDY.md): a prop box with a ledge tile is a low lip (0.40 of a tile row of height) with each tile's art lying on the TOP face and a plain shaded front skirt of the art's mid tone, instead of the art folded up as a wall. Checked on Route 1 and Route 4 captures (counter 58-60 fps).
- Next from the study: per-column roof profile from the building silhouette (also removes ground-coloured roof corners), then background by connectivity to walkable ground.
- Roof ground-coloured corners: a gable box's top tile is keyed with `key_tile(..., topOnly=1)` (seeds only along the tile's top row, so the mint corner triangles outside the roof silhouette key out but an enclosed shingle highlight does not); the back slope and slope bands draw the keyed copy, and the existing keyed-prop floor in the ground loop fills the footprint under it. Checked on Pewter and Viridian captures: the pale rectangle behind roofs is gone. Side effect: the roof's drawn corner tips now flare out at the top as small diagonal points; a per-column profile (PotatoVoxel's silhouette taper) would shape them properly.
- The tilt governor only acts after frame 900 (it fired on the boot / map-load hitch and knocked every run down to 35 deg, so the 50 deg default never survived start-up). It now also steps the tilt down when props are already at the bare tier and smoothed work still exceeds 14.2 ms. Measured on PCSX2: Viridian settles at the 35 deg tilt with 11.0-11.4 ms work and every sampled window at 16.5-16.7 ms (60 fps) after about 40 s; Pewter stays at 50 deg (12.5-13.4 ms, 3 of 4 windows clean); Route 3 is still about 55 fps (14.1-14.9 ms at 35 deg with bare props: tall grass is about 1,300 ground quads a frame).
- The tilt governor can step down more than once: 50 -> 35 (props already bare and smoothed work above 14.2 ms) and 35 -> 15 (above 14.6 ms), each with a 600-frame cooldown, only after frame 900, and only for the rest of that map (re-entering a map re-applies the saved level). Route 3: 17.4 ms -> level 2 at 40 s, 14.6 ms -> level 1 at 52 s, then 12.8-13.6 ms work, 16.7-17.2 ms periods, counter 60.

## Milestone 4q - data-driven tile classes (2026-11-29)
- The 3D World mod (mods/ps2-3d-world/main.lua) now ships per-tileset tile classes (ledge, cliff, tree, bollard, post, sign) for OVERWORLD, FOREST and CAVERN, following the shape profile of the PotatoVoxel reference (tile ids and class names; hand-authored data there). Tilt.ps2_world.tile_classes publishes it; TileRenderer.ps2Elevation packs the tileset's table into 128 class bytes and calls `ps2.gfx.tile_classes` just before `elev_new`; the native Elev keeps them (`e->tc`).
- draw_box no longer guesses from colours or hard-coded ids: `TCL(tile)` decides ledge (low top-art lip), cliff (low wall), tree (stacked dome tiers; a single drum on the bare detail tier), bollard (drum), post (narrow drum), sign (flat top). The octagon lid only applies to classified round props. Maps whose tileset has no table (interiors) fall back to the generic flat props.
- Every detail tier keeps the models (the bare tier uses cheaper drums), so props no longer flicker between solid and flat as the governor moves.
- New saves default to the 35 degree tilt (SaveData default tilt = 2); 50 degrees stays selectable.
- Not yet done from the plan: baked per-map building profiles (roof taper / awning / window positions) and background-by-connectivity; the forest's 2x2-cell big trees and the cuttable bush have no model.
- Roof taper from the silhouette (PotatoVoxel: the topmost drawn row of each column is the roof profile): the keyed roof tile stores `tpm` (mean first-drawn row over its 8 pixel columns); the back slope crops those empty rows geometrically (it starts further in and the texture starts at that row). Viridian's roof edge is clean; Pewter's corner flares are largely unchanged, so the corner shape is not solved.
- The 35 -> 15 degree step triggers at 13.1 ms smoothed work (bare props), the 50 -> 35 step at 14.2 ms.
- Frame rate at the 35 degree default, PCSX2, after all of the above (five 2-second windows each): Pewter 4 clean; Viridian 4 clean; Route 2 1 clean before the 13.1 ms trigger, 5 of 5 after it (the governor reaches level 1 at about 90 s); Route 3 and Route 4 step to level 1 at about 35 s and run 3 of 5 clean. A 'clean' window has no 33 ms frame.

## Milestone 4r - baked per-map elevation (2026-11-29)
- Measured: `ps2Elevation` (the solid grid, door fold, repeat detection and volume packing) costs 90-860 ms per map at load on PCSX2 (Viridian 440, Route 2 400, Pewter 366, Route 23 856): a visible freeze at every map entry.
- The result is now baked per map: `<root>/bake/elev/<MAP_ID>.bin` (version, body size, grid size, tiles per row, ring, solid rows, packed volumes). `TileRenderer.loadBakedElev` reads it and skips the analysis; a missing or mismatched file (version, body size, tiles per row) falls back to the live analysis.
- Making the files: run the game once with `runtime/bake.flag` present (plus `dev_tilt.flag` "300 2"). A bake driver in `runtime/bootstrap.lua` warps through every map (about 3 s each, 224 maps). PCSX2's `host:` file system drops writes, so each map's bytes are printed to the log as `BAKEDATA <MAP> <chunk> <chunks> <hex>` lines and `tools/bake_extract.lua <emulog.txt> <out_dir>` rebuilds the `.bin` files. The files are derived from the player's own game data and are not meant to be distributed (same as the extracted data).

## Decision (2026-11-29): scope reset
- The goal of matching the PotatoVoxel reference's depth-buffer look is dropped. The PS2 has no Z-buffer path here; effects (shadow map, water mirror, sky, day/night, depth blur) stay out of scope.
- 35 degrees is the default tilt (60 fps on dense maps); 50 degrees stays an option; the governor steps down when needed.
- Renderer is driven by per-tileset tile classes (PotatoVoxel's profile by tile id), not colour heuristics.
- Per-map elevation is baked offline (189/224 maps baked; the rest fall back to live analysis).
- Not done: in-game check of furniture/crossed-card trees, baked per-face building quads (decimation demo: 2617 -> 43 regions), real-hardware test.

## Milestone 4s - audit and Pallet Town baseline (2026-11-29, goal1.txt restart)
Emulator (PCSX2) results only; no real PS2 test.
- Source/deploy: `mods/ps2-3d-world/` is the deployed copy the game loads (build/bin/mods junction) and had the newer tile classes; `mods_src/ps2-3d-world/main.lua` was stale and is now a copy of it. Edit `mods/`, then copy to `mods_src/`.
- Stale bytecode: `build/bytecode` is preferred over source. After editing anything under `upstream/src`, repack: `cd upstream && ../build/host/lua54f.exe ../tools/ps2_asset_packer/bytecode_pack.lua ../build/bytecode`. It was 25 minutes behind TileRenderer.lua when checked. Native changes need a PS2Build rebuild (`ps2.yaml`).
- Dev flags: `runtime/bake.flag` boots the multi-map bake driver; a leftover `tools/bake_all.sh` loop kept recreating it and restarting PCSX2 (stopped at the user's request; it had reached chunk 181/224, 189 maps baked, the rest use the live analysis). Test with `runtime/dev_tilt.flag` = "300 2" and `runtime/dev_map.flag` = "PALLET_TOWN 10 9"; do not copy dev_script.example.lua (it mashes A into the party menu).
- Pallet Town baseline, 35 deg tilt, 60 fps (PCSX2): work 10.4 ms avg, 13.7 max, period 16.5 ms; EE heap used 20.8 of 22.3 MB arena, 7.3 MB headroom.
- Failure found: Oak's lab (R=8 column boxes) was drawn as 6 roof rows over a 2-row facade, one huge shingle slab. Fixed in draw_box: R>=8 buildings use 4 facade rows (lab art is 4 roof / 4 facade). Result: window band and door now at their proportions; roof still a generic sloped plane with a flat grey side wall.
- Still failing: house/lab side walls are flat grey, fence posts are drums not a picket silhouette, interiors (Oak's lab bookshelves) draw as tall blue slabs, no per-template roof/facade bands beyond the R>=8 rule, no dense-town/cliff validation, no depth or occlusion study, no geometry-format rewrite.

## Milestone 4t - Viridian / Route 3 / Oak's lab interior checks (2026-11-29, PCSX2 only)
Helper: `tools/pv_shot.sh MAP X Y out.png [wait]` (refuses while a bake runs; PV_STATS="stats boxdump" adds the box dump, which only prints when the map has no baked file in build/bin/bake/elev, a real directory, not a junction).
- Oak's lab interior (OAKS_LAB 5,8): bookshelves, pokeball table and carpet read correctly; 60 fps, work avg 12.9 / max 16.5 ms.
- Viridian (20,20): 60 fps, work avg 11.9 / max 15.7 ms. Buildings in this town are 8-row boxes with 4 roof + 4 facade rows (box dump), which matches the R>=8 split. The tall grey sliver left of the gym is its west wall seen near edge-on (correct perspective, edge-pixel texture stretched), the black patch is a dark wall-edge texel row. Not a geometry hole.
- Route 3 (40,7): 60 fps, work avg 12.7 / max 16.1 ms. Cliff tops and plateau bands draw as flat banded surfaces; no pillars or spikes in this view.
- Not verified: Pewter, Routes 1/2/4, dense forest, caves, Poke Center / Mart interiors, battle return, transitions, memory plateau over a long walk, occlusion cases, mod disable/re-enable, cache corruption.
- Bake: maps 181-224 are not baked (189 of 224 files); they fall back to live analysis. To finish: `tools/bake_all.sh 20` starts at map 1 and rewrites everything; add a start argument before using it for 181+.

## Milestone 4u - civic roofs, furniture columns, cave walls (2026-11-29, PCSX2 only)
- draw_box: 8+ row buildings (Mart, Center, gym, lab) are flat-roofed drawings: ridge rise 0.6 rows instead of 2.6, which removes the tall grey gable-end wedges beside them (Pewter, Route 2/Viridian gate captures). A column containing any counter/table/bed/stool tile is low top-art furniture; a column containing a cliff-class tile never gets a gable roof.
- Mod tile tables (mods/ps2-3d-world/main.lua, copied to mods_src): CAVERN cliff += 4,5,16,17,23,40,41,49 (Mt Moon's wall pieces, from the box dump); POKECENTER counter += 58,59,74,75,76,77,6,22.
- Measured, PCSX2 at 35 deg: Pewter 10.9 ms (60 fps), Mt Moon 1F 10.5 ms (60), Viridian Poke Center 9.8 ms (60), Route 2 forest 14.7 ms avg with 33 ms frames (about 52-54 fps; heaviest scene so far).
- Not fixed: the two tall blue pillars at the Poke Center counter ends are unchanged (they are not the tiles added above; need a box dump with the pillar's tx), cave right-hand rock wall still shows stretched, scrambled folded-up art, fences are still drums, gable-less civic roofs have no per-template band table.

## Milestone 4v - occlusion check, perimeter trees (2026-11-29, PCSX2 only)
- Occlusion, Pallet Town: player placed north of Red's house (5,2) is hidden by the roof except the cap (correct); player beside the house with a sign and NPC in front draws correctly. Only these two placements were checked; south-of-building, behind a tree, fences/signs with NPCs, roof slopes and adjacent tall structures are still unverified.
- Tiles 42/43/58/59 of the overworld tileset are a 2x2 round dome (tile art cropped from local_game_data/generated/assets/tilesets/overworld.png) tiling Pallet Town's whole perimeter, i.e. the small tree. The mod's table (from the PotatoVoxel profile) called them "bollard", so the perimeter drew as rows of grey stone drums. They are now class `tree` (crossed-card model); bollard is empty. Still grey because the art itself is grey in that palette zone. Route 2's drum row at the gate, which also uses them, should be re-checked.
- Pallet Town after the change: 10.9 ms avg work, 60 fps.

## Milestone 4w - mod-absent baseline and status summary (2026-11-29, PCSX2 only)
- Mod absent (folder moved out of mods/, restored afterwards): Pallet Town at (10,9), 35 deg tilt draws the engine's flat tilted ground exactly as before, 60 fps, 9.1 ms avg work (max 12.9) versus 10.4 ms (max 13.7) with the 3D world on at the same spot: the 3D world costs about 1.3 ms there. The flat view also shows the perimeter tiles 42/43/58/59 as round trees. This tests "mod not loaded", not the in-game option toggle or re-enable (not tested: options persist on the memory card).
- Status against goal1.txt: audit done; Pallet / Viridian / Pewter / Route 2 / Route 3 / Mt Moon / Poke Center / Oak's lab captured; fixes in draw_box and the tile tables as listed in 4s-4v. NOT done: baked per-map geometry format and host baker, per-building band templates, fence/sign silhouettes, side-wall art, depth-buffer evaluation, memory-plateau and transition stress, battle return, cache corruption tests, unbaked maps 181-224 (tools/bake_all.sh has no start argument), real-hardware test.
- Reproduce: `cd upstream && ../build/host/lua54f.exe ../tools/ps2_asset_packer/bytecode_pack.lua ../build/bytecode` (after any upstream/src edit); PS2Build build of ps2.yaml (after native/ps2 edits); edit mods/ps2-3d-world then copy to mods_src/; `tools/pv_shot.sh MAP X Y out.png` to capture.

## Milestone 4x - autopilot traversal, memory and hitches (2026-11-29, PCSX2 only)
`runtime/autopilot.flag` + `stats.flag` run upstream's scripted route (Pallet, Oak's lab, Pallet, Route 1, Viridian, Viridian Mart...) with real map transitions; remove both flags afterwards.
- Mod ON, 6 maps: Lua arena 21.6 -> 26.9 MB, live use 20.4 -> 24.0 MB, break pointer 0x1d52000 (about 2.7 MB below RAM top, 32 MB), no "not enough memory" lines. Worst frame periods 1.2-1.7 s (map loads, cold; Game:load-era hitches included), so map transitions still stall for over a second.
- Mod OFF, same route (3d world folder moved out, restored): arena already 26.7 MB at Route 1 (4 maps), live use 22.3 -> 23.1 MB. So most of the growth belongs to the engine/dev-stats path, not the 3D world; the mod's own share was not isolated (needs same-map comparison, and the run did not reach Viridian).
- Not a plateau yet: the arena only grows across the first maps; a longer route (more than 6 maps, battle return) is needed before claiming a stable ceiling. Headroom of 2.7-5 MB is thin for gameplay peaks; treat the 3D world's budget as unproven.

## Milestone 4y - truncated cache (2026-11-29, PCSX2 only)
- build/bin/bake/elev/PALLET_TOWN.bin truncated to 3000 bytes (original restored afterwards): the game rejects it (size check in loadBakedElev), falls back to the live analysis, no Lua errors, 60 fps, 9.9 ms avg work. Only a truncated payload was tried; stale-version, bad-count and oversized-count files were not.
- Finding: the live analysis and the baked file give different box sets for Pallet Town (the live run drew an extra roof band over Oak's lab that the baked run did not), so the shipped bake is out of date relative to the current analyzer. The file header only carries BAKE_VER=2 plus sizes, no analyzer or tile-class fingerprint and no integrity check; a stale bake is silently trusted. Fix before relying on bakes: bump BAKE_VER (or add a fingerprint of the analysis source and tile-class table) and rebake all maps.

## Milestone 4z - Poke Center side panels (2026-11-29, PCSX2 only)
- The "pillars" beside the Poke Center counter are the 6-row columns at tx 10/11 and 20/21 (ids 16/41, 4/5, 20/21), not the tiles added in 4u. POKECENTER now lists 4,5,16,20,21,41 as `cliff` (low wall, never a gable). Result: plain blue panels with no roof/window debris, an NPC at the panel base orders correctly; still taller than the art implies. 10.1 ms avg work, 60 fps.
- Baking is dropped by decision (user, 2026-11-29): BAKE_VER stays 3 (old bakes ignored), live analysis only; maps 181-224 will not be baked.

## Milestone 5a - battle return (2026-11-29, PCSX2 only)
- dev_battle.flag "600 PIDGEY 3" + a mash-A dev_script from frame 900 (flags and script removed afterwards): log state sequence overworld -> wild -> overworld; after the battle Pallet Town redraws with houses, tree ring, fence and flowers intact; heap 21.7 MB used / 23.9 MB arena at that point, no errors. One battle only, one map. A small black artefact sat on the bottom screen edge (x about 640-700) in the capture; not investigated.

## Milestone 5b - fence pickets (2026-11-29, PCSX2 only)
- draw_box: the TC_POST drum branch is disabled (`if (0 && ...)`), so tile 14/85 pickets use the generic keyed thin slab: alpha gaps and outline of the art are kept, but they read flatter than the drums. Pallet Town 10.8 ms avg work, 60 fps. Only the Pallet fence was looked at; Viridian's and Route 22's fences, and the sign outlines, are unchecked. Revert by removing the `0 &&`.
- Side observation: with live analysis (all bakes ignored) Oak's lab shows a dark roof strip above its lattice that the old baked run did not; which is closer to the art was not checked.

## Milestone 5c - aligning to refs/ref1.jpg, ref2.jpg (2026-11-29, PCSX2 only)
Reference read (refs/ref2.jpg): perimeter 42/43/58/59 are grey hollow drums (so the 4v "tree" reclassification and 5b picket change were wrong and are reverted: bollard class and the post drum are back); fences are dark round posts with light feet; houses have tall pitched gables with fine roof courses over a thin white facade; civic blocks are raised flat lattice slabs with a tall dark side wall; big soft cast shadows; voxel-dome trees.
- Shadows default ON in the mod (mods + mods_src): cast shadows of buildings, fences, signs and characters appear; +0.2 ms.
- Pitched-roof ridge raised: rise 2.3/2.6 -> 3.0/3.8 rows (civic 8+ row blocks stay 0.6).
- pv_shot.sh takes PV_LEVEL (3 = 50 deg) for reference-angle shots. Pallet at 50 deg: 11.5-11.7 ms avg work, 60 fps.
- Still different from the reference: roof courses are the stretched art not fine ribs, gable-end walls are flat grey with black stepped corners, trees are crossed cards not voxel domes, fence posts brown not near-black, grass has no stripe/shade difference, no sky/depth-of-field.

## Milestone 5d - shadows back off, side-wall tone (2026-11-29, PCSX2 only)
- User rule: nothing taxing, no shadows. Mod default shadows is OFF again (mods + mods_src); the 5c shadow note is superseded.
- draw_box side walls: always the single shaded tone (0.50 east / 0.62 west of the wall's mid tone), no stretched edge-pixel stripes; no extra quads. Pallet at 50 deg, shadows off: 11.6 ms avg work, 60 fps. The vertical stripes still visible on the lab's left edge are the roof tile art itself.

## Milestone 5e - post colour, Poke Center panel geometry (2026-11-29, PCSX2 only)
- Fence/post drum body colour scaled to 60% (no extra quads); the lid is still the art's bright texel so from above the posts read as bright tops on dark bodies, not the reference's near-black posts. Pallet (6,5) at 50 deg: 12.0 ms avg work, 60 fps.
- Poke Center side panels: the tall look is the 6-row-deep top face of a low wall seen from above; geometry is as intended, no change.
- One of two boots right after a rebuild stalled at 7 s in mod loading (log ends with "TLB Miss ... pc=0x82000 addr=0x0" lines; the same three TLB Miss lines also appear in a healthy boot) and the retry booted normally. Cause unknown; not reproduced. tools/pv_shot.sh now gives up after 150 s or on a TLB Miss instead of waiting forever.

## Milestone 5f - cave wall class (2026-11-29, PCSX2 only)
- New tile class `cave` (code 12; TileRenderer.commitElev CODE table, native TC_CAVE, mod table): a column containing a cave-class tile uses the low top-art path (each tile's art lies flat on a thin lip, plain skirt) instead of the folded-up/stretched wall. CAVERN: cave = 4,5,16,17,23,40,41,49 (Mt Moon wall pieces), the other CAVERN tiles stay cliff. Mt Moon 1F at 50 deg: no stretched pillars, rock art intact; 11.3 ms avg work, 60 fps. Costs nothing extra (fewer quads than before). Only Mt Moon 1F was looked at; the other cave maps and their walls are unchecked. Cave walls now read as flat with a thin lip, not as tall rock.

## Milestone 5g - 50 degree regression sweep (2026-11-29, PCSX2 only, shadows off)
Avg work / worst work, avg period: Viridian (20,20) 11.2 / 14.5 ms, 16.5 ms; Pewter (20,18) 12.0 / 15.8, 16.5; Route 2 (8,40) 11.7 / 21.7, 16.5; Route 3 (40,7) 13.8 / 19.7, 17.4 with 33.4 ms frames (the heaviest; the tilt governor steps it down after about 900 frames). No new artefacts seen in Viridian beyond the known thin grey west-wall sliver at the gym (edge-on side wall; skipping it would expose the un-drawn footprint as a black wedge). Only Viridian was inspected visually this round; Pewter, Route 2 and Route 3 images were captured but not reviewed.

## Milestone 5h - dome trees (2026-11-29, PCSX2 only)
- `g_tree_dome` (native/ps2/main.c, default 1): keyed 2x2 trees (class tree, tiles 64/65 over 80/81) draw as the stacked three-tier hexagonal dome (`draw_tree`, about 10 quads, one per 16x16 cell) instead of crossed leaf-art cards. Closer to refs/ref2.jpg in shape (rounded stacked green), but flat/light with no leaf texture. Route 2 forest at 50 deg: 12.2 ms avg work (was 11.7), 16.7 ms period with a 33 ms frame in the window, so slightly heavier; set g_tree_dome = 0 to go back to cards. Only Route 2 looked at.

## Milestone 5i - more occlusion and map checks (2026-11-29, PCSX2 only, 50 deg, shadows off)
- Occlusion: north of Oak's lab the lab hides the player fully; south of Red's house the player draws in front of house and fence. 10.6 / 11.9 ms avg work, 60 fps.
- Maps (avg / worst work ms): Route 1 12.1 / 18.5, Route 4 14.5 / 18.4 (about 54 fps, governor steps the tilt down), Viridian Mart 8.8 / 12.1, Pewter gym 10.1 / 14.0. Reviewed images: Route 4 (plateau draws as banded brown strips from its tile art, plausible, no spikes), Mart interior (shelves, counters, upright SALE posters correct), Pewter gym (rock blocks and statues as clean raised pieces). Route 1 not reviewed. No new tile-class errors found, so no data change this round.
- Decision (with the user): no per-building template redesign; keep cheap data-driven fixes and texture/tone tricks that add no quads.

## Milestone 5j - depth-buffer evaluation (2026-11-29, calculation from the real boot log; nothing enabled)
- Boot log: `texture pool base=3440640 size=640 KB`, `GS 640x448`. 640 x 448 x 4 B = 1,146,880 B per 32-bit buffer; 3 x 1,146,880 = 3,440,640 = the pool base exactly: gsKit_init_global already allocates two display buffers plus a 32-bit Z buffer. A depth buffer therefore costs no additional GS memory; the remaining 4 MiB - 3.28 MiB leaves the 640 KB texture pool (a 1536 KB request fails and steps down to 640 KB).
- A 16-bit Z (PSMZ16) would free about 0.55 MiB for textures but needs gsKit setup changes; earlier notes record black-screen results when the ZBuffering/DoubleBuffering settings were overridden, so any change is a separate experiment.
- Using Z would need real per-vertex depth in the native packet emitters (they write a constant z today), ZTEST/ZWRITE handling around alpha-tested cutouts (fences, signs, tree edges), and ordering the translucent shadow pass after opaque. Gain: exact occlusion for overlapping scenery and characters. Cost: extra GS fill (Z read/write on every pixel; 640x448 at 60 fps) and per-vertex work, against the "nothing taxing" rule.
- Recommendation: do not enable. Occlusion by ordering was correct in every placement checked (north/south/beside Red's house, north of the lab, Poke Center panel with an NPC). Revisit only if a case appears that ordering cannot solve (e.g. a character between two overlapping tall structures).

## Milestone 5k - dynamic map state (2026-11-29, code review only; not exercised in the emulator)
- Every Map:setBlock caller in OverworldController (door swaps, Cut-tree swap, card-key doors, SS Anne water, scripted block replacement at lines about 426-431, 498-500, 2094-2097, 3536-3537, 5929-5930) is followed by `renderer:rebuild()`; Commands.lua:1371 does the same for script commands. TileRenderer:rebuild() calls elevFree(), so the 3D world's solid grid and box list are rebuilt from the live map on the next draw. A cut tree or opened gate therefore changes the scenery without a re-entry.
- Cost: a re-analysis (90-860 ms measured at map load) happens at each such swap; not measured in game. The swap itself was not triggered in PCSX2 (needs a save with Cut / a gate), so the visual result after a cut is untested.
- Consequence for baking (already dropped): with a baked file, rebuild() would reload the stored base-ROM grid via loadBakedElev and show the tree/door in its original state; live analysis (BAKE_VER 3, bakes ignored) avoids that. If bakes ever return, loadBakedElev must be skipped after the first load of a map.

## Milestone 5l - sign tone attempt (2026-11-29, PCSX2 only)
- A 0.45 shade was added to sign lids (both keyed and non-keyed prop lid quads, native/ps2/main.c, guarded by TCL == TC_SIGN). No visible change in Pallet (6,5), 11.2 ms avg work, 60 fps: the light-grey top seen on signs is the board art on the front face viewed from above, not a lid. The sign still reads as a grey block next to the reference's thin framed board; a real fix needs a thinner slab with the art on a vertical face only, which was not attempted. The two shade edits are harmless and can stay or be removed.

## Milestone 5m - in-game mod toggle (2026-11-29, PCSX2 only)
- Reached the real mod manager with `runtime/dev_screen.flag` = "ManagerState 500" and a dev_script of pad presses (DOWN 0x40, A 0x4000). The list shows 9 mods; "3D World (PS2) v0.1.0" has its own page (DISABLE / OPTIONS.. / PERMISSIONS.. / BACK). Pressing A on the first row changed it to ENABLE; pressing A again changed it back to DISABLE, i.e. the toggle works from the controller and the mod was left enabled (the toggle is saved on the memory card, so it was restored in the same run). Not checked: the overworld picture right after a disable inside the same session (the mod-absent boot, 5-9 ms lower work, was checked separately), the OPTIONS.. sub-screen, and re-entering the overworld afterwards.
- Entry order in the manager can differ from the first screen's list: 4 effective DOWN presses landed on Groovy Palette, 3 on 3D World.

## Milestone 5n - disable/enable lifecycle (2026-11-29, PCSX2 only)
- DISABLE in the mod manager is a staged change (ManagerState: edits stay pending until APPLY & RESTART). With the 3D World disabled in the manager and the manager closed, the same session still drew the extruded scenery (captured): disabling does not take effect live, by design of the manager. The disabled state IS saved: the next boot's mod page showed ENABLE (no OPTIONS row), so it persisted across a restart. The test left the mod disabled once; it was re-enabled (A on ENABLE) and a following fresh boot showed DISABLE + OPTIONS again, so the memory card setting is back to enabled. Lesson: a dev toggle run needs its re-enable verified on a fresh boot.
- Not checked: the world's disappearance on the boot after a disable (the mod-absent boot, 9.1 vs 10.4 ms work in Pallet, was checked separately by removing the folder), and the OPTIONS sub-screen.

## Milestone 5o - OPTIONS sub-screen (2026-11-29, PCSX2 only, read-only)
- Mod manager -> 3D World (PS2) -> OPTIONS.. opens "3D World (PS2) 1/5": 3D WORLD ON, HEIGHT TALL (marked CHANGED, i.e. the saved value differs from the default NORMAL), SHADOWS OFF, then ON/OFF-style rows below (5 entries; the last two, SIDE WALLS and one more, were not scrolled to). Controller navigation into the screen works; nothing was changed.
- Important for all earlier numbers: the saved HEIGHT option on this card is TALL (8 rows of lift), not NORMAL (6). Every capture and timing in these notes was taken with TALL; NORMAL/LOW were not measured.

## Milestone 5p - roof band contrast (2026-11-29, PCSX2 only)
- Roof slope bands are two halves (full tone and a darker upper half). The darker half's shade was 0.86; 0.70 was tried (stronger courses but dirty grey, unlike the reference's bright roofs); 0.80 kept. No geometry added; Pallet at 50 deg 10.9 ms avg work, 60 fps. The black stepped corners at gable ends are the roof sprite's own outline pixels on the end tiles, not a geometry fault.
- User redirect: stay on the voxel graphics, not the options menu / checklist items.

## Milestone 5q - roof brightness, post tone (2026-11-29, PCSX2 only, TALL height, 50 deg)
- Roof back slope 0.80 -> 0.92 and the darker rib half 0.80 -> 0.88: roofs are bright white-grey like refs/ref2.jpg instead of dull grey. Fence post drum body scaled 60% -> 40%. No geometry added.
- Pallet (9,8): 12.8 ms avg work, one 33 ms frame in the window (two fences, two buildings, a lab roof in view); the (6,5) view was 11.3 ms. The tan rectangles above the posts are the flat tile art on the floor under the props (the textured floor under keyed props), not the drum, so the posts cannot go fully dark without changing that floor layer.

## Milestone 5r - map-load freeze at connected cities (2026-11-29, PCSX2 only)
- Dev-warp into CERULEAN_CITY (9 connected maps) produced a single frame of 10.9 s with the old bakes ignored (BAKE_VER 3, live analysis) and 7.4 s with the old bakes used (BAKE_VER 2 temporarily). Temporary timing log (removed): live analysis ran for CERULEAN 369 ms, ROUTE_9 389, ROUTE_5 179, ROUTE_24 226, ROUTE_4 604, ROUTE_10 483, SAFFRON 356, ROUTE_25 372, ROUTE_3 510 ms = about 3.5 s. So: dropping the bakes costs about +3.5 s at this entry (about 0.2-0.6 s per map, every connected map is analysed at once); the other 7.4 s is the map/neighbour load itself and is not caused by the 3D world (not yet measured with the mod absent). Typical single maps stay near 0.4 s of analysis.
- Options if this matters: make the analysis cheaper/incremental (spread across frames, analyse connected maps lazily), or bring versioned bakes back after the geometry stops changing. Nothing changed; BAKE_VER stays 3.
- docs/pv_building_catalog_overworld.txt (tools/pv/building_catalog.lua): the overworld has only 13 distinct building grids in 3 families: small pitched houses (4 rows, with the 6-row Pallet variant), flat civic blocks (8 rows: Mart/Center/lab/gym/museum), and non-buildings (rock/cave grids 49/20). Basis for per-building templates.

## Milestone 5s - roof end columns (2026-11-29, PCSX2 only, TALL, 50 deg)
- TileRenderer ps2ElevationRaw (overworld tileset only, `PS2_NOROOFFIX` dev global turns it off): a column whose first tile is a roof end tile (5,6,8,9 / 21,22,24,25 / 56) takes the nearest interior column's tiles for its roof rows (3 rows for 6+ row boxes, else 2). The painted side-slope stripes and outline diagonals no longer fold onto the roof; houses (Lavender, Pallet) and civic blocks (lab) read as clean ribbed slabs. Pallet 10.8 ms avg, 60 fps; Lavender 14.5 ms avg with a 33 ms frame (its view is two buildings plus a row of Poke Mart/houses).
- Side effect to look at next: the roof's end now shows a plain vertical cut; the stepped gable end and the side wall are visible only on the side that faces the screen centre (perspective), so buildings near the centre show almost no side.
- Needs a rebake only if bakes are ever used again (the substitution is in the live analysis).

## Milestone 6 — live building profiles and city loading

Continued from the partially implemented ChatGPT session. Activated the four mod profiles on the live tile grid, preserved original facade rows, added repeated roof courses, patterned drums and thinner signs. Integrated lazy neighbor rendering and native live palette conversion. Host coverage includes all 224 maps, 119 building footprints and a block replacement/restoration. The matched PCSX2 Cerulean entry fell from 10.91 s to 1.47 s on the first optimized build. See PS2_VOXEL_FINAL_REPORT.md for capture links, memory limits, build commands and test qualifications.

The release ELF reproduced the Cerulean result and reduced Saffron's entry to 1.79 s. PCSX2 verification covered LOW/NORMAL/TALL, Cut and Card Key rebuilds, three battle returns, and 36 scripted transitions. Scenery storage stabilized on the repeated route. Frame pacing at 50 degrees and long-session whole-game memory remain open. Physical PS2 testing is pending.

## Milestone 7 — terrain edges, towers and camera recovery

The live analyzer covers all 138 roof starts in the Red OVERWORLD tileset, including blank facade patches, deep roof courses and repeated floors. Route 22 has shared mountain corner heights and a per-tile shoreline mask. Interiors have low furniture and walls with visible edges. The camera keeps the requested level through budget caps. A controlled PCSX2 test confirmed recovery to 50° on the same map and after a warp. The current build, timing windows and screenshots are recorded in PS2_VOXEL_FINAL_REPORT.md. HANDOFF_CLAUDE_VOXEL.md contains continuation instructions.
