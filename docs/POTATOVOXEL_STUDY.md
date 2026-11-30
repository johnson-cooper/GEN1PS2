# PotatoVoxel study (refs/potato_voxel) and what carries over to the PS2 port

Source read: `refs/potato_voxel/` (lib/TileShape.lua, Structures.lua, Buildings.lua, ChunkMesher.lua, GeometryBuilder.lua,
TerrainAtlas.lua, Voxel3D.lua, ShadowMap.lua, Water.lua, VoxelScene.lua, DayNight.lua, data/voxel_heights.lua, assets/vox/README.md).
Licence note: the repo carries no licence (a fork of the unlicensed DramaticShapeVoxelMod). It is a reference only; geometry in this port is generated here,
not copied. The user has said the licence is not a concern, but nothing from the repo is bundled.

## How it works

1. **Classify every tile by what its art depicts, not by one rule** (TileShape.lua). Resolution order: a hand-authored group in `data/voxel_heights.lua`,
   else water cell, else walkable cell = ground, else a per-tile fallback. Collision is per 16x16 CELL (judged by the cell's bottom-left tile), so the other
   three tiles of a cell are not trusted. Every class carries an ART MODE:
   - `flat`   ground / water / void: one quad.
   - `top`    ledge / roof / bed: the art is drawn on the TOP face (the drawing depicts a surface seen from above).
   - `upright` wall / tree / fence / sign: the art folds up onto the SOUTH face, 8 px band by band (the drawing depicts a surface seen face-on).
2. **Detect structures** (Structures.lua, "the 3dSen idea"):
   - flood-fill each connected region of solid tiles;
   - the BACKGROUND of a region is the white that connects to walkable ground in the assembled scene (white is also a paint colour inside buildings,
     so brightness alone says nothing);
   - tiles that are mostly background are sprite-like: their clusters become per-pixel voxel objects at the art's real drawn height, thin depth
     (a fence is a row of true posts with air between), standing on synthesised ground;
   - everything else is a VOLUME whose height is MEASURED from the drawing and is repeat-aware (a 6-row house is 48 px, a 40-row forest is rows of 16 px trees).
3. **Buildings are voxelised from their own sprite** (Buildings.lua + the `buildings` list of tile grids in voxel_heights.lua, ~31 templates).
   Per template a band table says roofRows / roofBack / roofFront / slab / frontEave / roofCycle / ledge. The silhouette is flooded in from the border through
   light pixels only; the topmost drawn row of each column IS the roof elevation profile (the drawn taper is the slope, so gable ends step down);
   facade panes (windows, doors) are the non-black regions sealed by black frames and sink one voxel; the awning juts out; the roof lays its top-facing rows
   flat. The shell is culled and runs of texel-adjacent faces are merged into quads (a 90k-voxel house ships as about 2k quads). One model per template is
   stamped at every placement.
4. **Round scenery** (trees, grey bollards, planters, trash cans): a hull cut from the art's darkest-pixel outline. Each pixel row is a disc, the front view IS the
   sprite, the plan view is the sprite's width profile turned in depth. Authored `.vox` replacements exist for the grey bollard (16x16x16 hollow drum),
   the small Kanto tree (3 px trunk, 14 px ball tapering to the top), ledges (beveled lips), pines, cave mouths. Side faces are never stretched.
5. **Ledges** are "top art": a 6 px lip with the lip drawing on top, and beveled authored models. Cliffs / masonry are a 32 px class ("cliff"), walls 16 px.
6. **Textures sample the tileset atlas** (128x48, 24 KB), not a rendered copy of the map. Palette-mapped atlas copies are baked per (atlas, palette).
   Animated tiles (water, flowers) are animated by rewriting the tile's slot in a private atlas copy.
7. **Geometry is built once per map, asynchronously, cached** (ChunkMesher, MeshCache, GeometryStream): a per-frame budget slices the build, neighbours and
   the border ring are built as disjoint deltas, far maps are evicted.
8. **Rendering**: a real depth buffer (no y-sort), per-vertex face shading baked into the mesh, a sun shadow-map pass (shadows climb walls and drape over roofs),
   a sky, a day/night clock, and a screen-space water mirror pass. Characters are upright cards.

## What we already have (and the gap)

- Colour key of props + keyed copies in the tileset padding, textured floor under props (this port).
- Round props as small models (trees, drums, posts), gable roofs with ridged slopes and stepped ends, side walls, volume merging of repeat units.
- Per-tile-ID gating (trees 64/65, bollard 42/43, posts 14, ledges 13/29/39/54/55, cliffs 2/36/52).

Gap versus PotatoVoxel:
- Buildings: we fold the whole facade up as a box with a generic gable; they measure the drawn silhouette per column and have per-template bands
  (taper, eave, awning, sunken panes). Ground-coloured corners disappear for free because the silhouette is flooded and everything outside it is empty.
- Background keying: they derive the background from walkable ground connectivity over the assembled map; we key per 8x8 tile from its own border.
- Ledges and cliffs: authored low lips with art on top and beveled shapes; ours are low boxes of the same art.
- Greedy meshing and a prebuilt per-map cache (we re-emit boxes every frame).

## What is worth porting to the PS2 (priority order)

1. Per-column roof profile from the sprite silhouette (cheap, at map load): replaces the generic gable, fixes ground-coloured roof corners and the stepped
   ends in one go. Needs the silhouette flood on the composited building, then a column height list.
2. Ledge / roof "top art" mode: draw the art on the top face for ledge tiles instead of folding it up.
3. Background by connectivity to walkable ground (assembled-map flood) instead of per-tile keying.
4. A per-map prebuilt packet list (the PS2 equivalent of their mesh cache): do the analysis at load, keep only quads to emit; merge adjacent coplanar quads.
5. Baked per-vertex face shading (already used in spirit) and, optionally, a cheap fake shadow decal for tall objects. A real shadow map is out of scope.
Out of scope on the PS2: depth-buffer pass, water mirror, sky / day-night, MagicaVoxel mesh import at runtime.

## Headless spike (2026-11-29): can their geometry be baked for the PS2?
`tools/pv_headless_spike.lua` runs PotatoVoxel's `GeometryBuilder.emit` under the host Lua (engine `Data:load()` works headless: 224 maps; tileset PNGs are dumped to `.rgba` with PIL and fed through a small ImageData shim). Results for VIRIDIAN_CITY:
- No pixel data (volumes only): 8,488 quads, 8,200 of them flat ground; the raised geometry is only the roof slopes (288 quads).
- With pixel data, full carve (desktop): 264,899 quads (257,555 raised) -- about 130 times the PS2 budget.
- With their handheld profile (billboard hulls + crossed cards, `HULL_BILLBOARDS` / `BILLBOARD_CROSS`): 56,899 quads (49,555 raised), mean quad area 10.5 px^2, only 7,344 quads bigger than 4x4 px. A 208x192 px window holds 1,858-6,744 quads depending on where the camera sits (including the ground).
- The PS2 renderer here draws roughly 700-1,700 quads a frame inside the budget (about 3.5 us per quad), so their handheld profile is 1x-4x over per window before any decimation. Culling faces a fixed south camera never sees, merging texel-adjacent faces and capping per-object quads is the next step; their volumes alone are tiny, the cost is per-pixel props and building voxelisation.
