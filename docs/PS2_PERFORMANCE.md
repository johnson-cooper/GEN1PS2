# PS2 performance notes (PCSX2 measurements)

All numbers are from PCSX2 (Direct3D 12 renderer), Pallet Town overworld, all eight mods loaded, unless stated. Real hardware has
not been measured. Target: 60 fps = one vsync (16.7 ms) per frame, logic at 1/60 s steps.

## Where the time went, and the fixes (in order of impact)

1. **The allocator.** newlib `malloc` costs about 7 us per small block and `free` about 4 us here (40,000 two-element tables:
   574 ms). Lua allocates and frees constantly, so this dominated frame time and made every GC cycle a long pause
   (the atomic step took 143 ms: it was freeing garbage). Fix: a size-class pool allocator for Lua (`l_alloc` in
   `native/ps2/main.c`): 8-byte classes up to 512 bytes, carved from 256 KB slabs, freed blocks go on per-class free lists, no
   per-block header (Lua passes the old size). Result: same benchmark 198 ms, collect 399 -> 92 ms, atomic step 143 -> 13 ms,
   full cycle 219 -> 72 ms, and about 8-16 bytes saved per object.
2. **Periodic stalls** (100-280 ms every ~6 s, growing with heap size) were the GC freeing garbage with the slow `free`. Gone
   with the pool allocator: 0 stalls in 3,100 frames. (Generational GC, a stopped GC, weak-table removal, file I/O and
   audio were each tested and ruled out as the cause.) Also set `mallopt(M_TRIM_THRESHOLD/M_TOP_PAD)` so the heap is not trimmed
   and regrown.
3. **Fixed-timestep logic with catch-up** (`runtime/bootstrap.lua` frame loop). Video is locked to vsync, so a scene that misses
   16.7 ms lands on 33 ms; the old loop then ran logic at half speed. Now logic runs 1/60 s steps from real time. An isolated
   late frame is dropped as a hiccup (running 2 updates in the next frame would push it over budget too and lock the game at
   30 fps); after 6 consecutive late frames it catches up (up to 4 steps), and every 45 catch-up frames it probes with a
   single step so a scene that can hold 60 recovers.
4. **Audio.** `A.update` cost 2.7 ms/frame: every `audio_stream_queue_pcm` is an RPC costing about 5 ms whatever its size, and the
   main thread waited on the lock while the callback thread was inside it. Now: refill only below LOW_WATER (4 KB) up to
   HIGH_WATER (9 KB) in ONE call; the state lock is held only while mixing; a separate stream mutex serializes library RPCs;
   the main-thread update try-locks and skips if the callback is refilling; music file reads are bounded to one chunk per
   update; Lua calls the update every 4th frame. Cost: 2.7 -> about 0.3 ms/frame. A race between two threads issuing RPCs
   (a TLB miss in `libsif _request_end` during boot) was found and fixed with that mutex.
5. **Per-frame engine overhead** (local patches, documented below): option reads indexed instead of scanned; display metrics,
   `fitScale`, `SafeArea.windowRect` memoized per frame (`PS2_FRAME`); zone tables cached; tilt-mode billboard culling.

6. **GC step size.** With the old `stepmul` 200 each incremental step marked about 100,000 slots (about 12 ms), so a frame that
   happened to run a step went to 40-60 ms. `collectgarbage("incremental", 120, 12)` makes each step small: worst frames drop
   to about 26-30 ms (and those are mostly the stats log line itself). Total GC cost is small: real garbage is about 5.6 KB per
   frame (`Renderer:endFrame` 2.9, `drawWorld` 1.5, billboards 0.7), so a cycle (about 70 ms of marking) happens every few
   hundred frames. Dev override: `runtime/gc.mode` = `inc:<pause>:<stepmul>[:<stepsize>]`.
7. **Mod hook dispatcher** (`upstream/src/mods/Hooks.lua`, local patch). The original allocated a closure and two tables per link
   per call (2.5 KB and about 295 us for an eight-link chain). Now call state is pooled and each link's `next` is cached: no
   allocation in steady state and about 30% less time (253 us for the same eight-link chain with arguments). Real chains here are
   0-3 links long (input.step 2, render.hud 3, render.letterbox 2), so the gain is modest; semantics (failure isolation,
   downstream-kept, vanilla-once) are unchanged and were checked with a host test.
8. **Native timers off by default.** `clock()` costs about 2 us per call and wrapped every image, rect, batch and flip call. They
   now run only when `runtime/stats.flag` contains `prof` (about 0.3-0.4 ms per frame).
9. **3D draw.** Face class (front/top/left/right) is stored per triangle, so shading is computed once per class per draw instead of
   a cross product, `sqrt` and divide per triangle, and projection uses one reciprocal per vertex.

10. **Audio thread (fixes the audio stutter).** The batching change in item 4 had moved stream refills to the audio library's
    low-data callback thread. Under PCSX2 that thread is scheduled so late that a refill (two stream RPCs) took 0.7-1.0 s, and the main
    thread's own refill was locked out meanwhile: the stream received only about 15 KB/s of the 44 KB/s it plays, i.e. it ran dry
    about once a second (heard as heavy stuttering; the `underruns` counter had undercounted it). Now a dedicated worker thread
    (`native/ps2/audio.c`, `audio_thread`) owns the stream: it wakes every 20 ms, tracks the queue level locally (the stream drains at
    exactly 44,100 bytes/s) and refills to about 14 KB in one call when the level is below 6 KB. The main thread was at priority 1, so a
    worker below it only ran while the main thread waited for vsync (RPCs again 0.2-1 s); the main thread is now moved to priority 3 and
    the worker runs at 2. Result: 43-44 chunks mixed per second (real time is 43.07), 1 underrun in 95 s (the first moments of boot),
    `ps2.audio.update()` costs 0.02-0.1 ms/frame (it only tops up the music ring), and every refill RPC sleeps in the worker instead of
    stalling a frame. The library's low-data callback is no longer registered.
11. **Wild QOL area banner: 3 ms every frame.** `upstream/tests/love_stub.lua` (the headless stub under the PS2 graphics layer) had
    `love.timer.getTime() = 0` forever. Wild QOL's AREA BANNER computes its slide-in/slide-out and expiry from that clock, so the plaque
    never expired: it sat at its fully slid-out position (off screen) and was drawn through `Font.drawBox` + `Font.draw` (about 40 draws and
    700 B of garbage) on every frame of the session. `runtime/love_ps2.lua` now installs a real `love.timer` (`os.clock` based).
    Found by bisecting the bundle (QualityOfLife -3.1 ms; `bundle_location_banners.lua` alone -3.2 ms) and then comparing stage timers
    (the extra time sat in `Game:draw` outside `drawWorld`). Flat overworld work 12.2 -> 9.4 ms with all features still on.
12. **Wild QOL option reads.** `mod.options:get` in the bundle built a prefixed key string and walked the live save on every call, several
    times per NPC per frame. The facade now memoises the prefixed key, and `optionset.read` remembers answers for the current frame
    (`love.__ps2_frame`, set by `bootstrap.lua`) and drops them on any write. Small gain (inside noise) but removes the garbage.

## Results (PCSX2, Pallet Town, all mods loaded, last 12 windows of 120 frames)

| Scene | Before this work | Now |
|---|---|---|
| Flat overworld | hitch every ~3.5 s (30 fps), 17.4 ms | frame period 16.8 ms, work 12.8 ms |
| Battle (Wild UI backdrop and HUD) | about 30 fps (earlier note) | frame period 16.8 ms, work 10.2 ms |
| TILT 35 with 3D characters | 36 ms draw (30 fps) | frame period 16.5-16.6 ms (60 fps), work 10.2-12.4 ms, no catch-up windows |
| TILT without 3D characters | - | not re-measured |

(The earlier 17.6-18.5 ms for TILT + 3D was the Wild QOL banner bug plus audio-thread preemption; flat work is now 9.4 ms, tilt 10-12 ms.)

3D characters cost about 1.2 ms per frame (three meshes of about 180 triangles). In tilt the ground pass emits about 2,100 quads per
frame; 75% are rejected natively (outside the screen trapezoid) and about 530 are drawn.

Remaining:
- Real hardware has not been measured; every number here is PCSX2. Audio is verified by stream counters (real-time refill rate,
  1 underrun) and not by ear.
- Headroom for the 3D environments to come: tilt + 3D characters leaves about 4-6 ms per frame. Measured costs (PCSX2, `ps2.gfx.bench`
  with `gc_probe.flag`): a gsKit textured quad 2.3 us, a projected ground quad about 3 us (about 530 per frame in tilt), a flat/gouraud
  triangle 0.75 us through gsKit (0.39 us written straight into the packet queue, `g3_fast_tri`, not yet used by `ps2.gfx3d`). The 3D
  draw as a whole costs about 2.2 us per triangle, so most of it is transform/cull/sort rather than emission; next steps are an
  indexed (shared-vertex) mesh format so each vertex is transformed once, and a fast textured-quad emitter for the ground.
- Wild QOL still costs about 1.2 ms over the no-QOL baseline (8.2 ms work flat): Gen1Follower and Gen151 are about 0.4 ms of it.
- Per-frame garbage could still be cut at `Renderer:endFrame` (closures and rect tables built every frame).

## Per-mod frame cost (flat overworld, one mod at a time, ms per frame update+draw, no-mod baseline 8.4)

Wild QOL +4.0 (+1.2 after fix 11; the rest was the area banner), Wild UI +0.8, Minimap +0.8 (now moved out of `mods/`, see `mods_disabled/`), Nuzlocke about 0, Damage Numbers about 0, Dialogue Portraits about 0, Groovy Palette about 0,
Shiny Pokemon about 0 (each within noise). Tooling: `tools/host/mod_cost.sh`, `mod_bisect.sh`, `qol_bisect.sh`, `tilt_bench.sh`.

## Dev switches (all off by default; create the file under `runtime/`)

`stats.flag` periodic stats (put `prof` in it to also turn on the native per-call timers, `hookprof` for self time per mod and hook); `dev_tilt.flag` `<frame> <level> [margin] [prof]` warp to Pallet Town and set TILT (4th
number 1 = stage profiler); `dev_sample.flag` `<frame>` time-weighted sampling profiler (needs `bytecode_pack.lua --keep-debug`);
`gc_probe.flag` GC/allocator/clock microbenchmarks; `gc.mode` (`stop`, `gen`, `inc:P:S`, `post:M:J`); `gc.flags` (`nostep`);
`no_weak.flag`; `audio.off`; `voxel_chars.off`; `ps2.gfx.bench(imageId, n, mode)` microbenchmark of native draw calls, run from the `gc_probe.flag` block (disable 3D characters in tilt mode).

## Local patches to upstream (keep for GPL source notes)

`upstream/src/mods/Hooks.lua` (pooled, allocation-free `Hooks:call`), `upstream/src/mods/Loader.lua` (option schema index), `src/render/Renderer.lua` (`displayMetrics`, `fitScale` per-frame memo),
`src/core/SafeArea.lua` (`windowRect` memo), `src/world/OverworldController.lua` (skip off-canvas ghosts/entities in the tilt
billboard list), `src/ui/OptionsMenu.lua` (hidden rows), `src/mods/ManagerState.lua` (dev engine range), `src/mods/Sandbox.lua`
(bytecode flag, currently inert).

Also locally patched (third-party mod code, keep for the source notes): `mods/Gen1WildQOL/runtime/facade.lua` (prefixed option key memo) and
`mods/Gen1WildQOL/runtime/optionset.lua` (per-frame read memo). `upstream/src/mods/Hooks.lua` also carries the dev-only `hookprof` wrapper
(inactive unless `runtime/stats.flag` contains `hookprof`).

13. **Tilt tile path (for the 3D world).** `drawbatch` rejects rows the projection cannot show before doing any per-tile maths and, for batches filled in
    ascending-y order, bisects to the visible run instead of testing about 3,000 tiles; textured quads in tilt are written straight into the GIF queue
    (`fast_tex_quad`, cached TEX0, 1.6 us vs 2.3 us); native batch time in tilt fell from about 3.05 to 2.5 ms before the 3D world, and the 3D world adds about 0.8 ms to that.

14. **Mod hook fast path and small engine wins (local patches).** `UnifiedCallbacks.lua`: per-frame hooks with no game-record arguments (`input.step`, `core.logic_speed`,
    `core.update`, `render.hud/letterbox/zones`, `screen.render_visible`) go straight to the dispatcher instead of through the record-view boundary (a dozen
    closures per link per call). `OverworldController.lua`: insertion sort for the y-sorted entity/ghost lists. `Loader.lua`: the `require` shim answers warm
    modules from its memo without a function call. `bundle_npc_walk.lua` (Wild QOL): caches the Game module instead of `pcall(require)` per NPC per frame. Together about 0.5 ms
    in a busy town. Dev: `hookprof` in `runtime/stats.flag` also prints `REQPROF` (require calls per frame by caller), and the `dev_sample.flag` profiler now also prints per-function totals; `runtime/dev_map.flag` = `MAP_ID x y` warps there with `dev_tilt.flag`.
15. **3D world governor** (see PS2_VOXEL_PLAN.md, Milestone 4b): detail level steps with smoothed work per frame (EMA, one hitch capped at 24 ms so a map load does not count as load).
