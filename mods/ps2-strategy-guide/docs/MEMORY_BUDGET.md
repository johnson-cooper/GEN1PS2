# Memory budget

## On disk (`python tools/asset_budget.py`)
Chapter text about 52 KB, code about 90 KB, font atlas 1 KB, index and objectives 9 KB.

## Measured in PCSX2 (guide as the only mod)
| State | Lua live | Free arena |
|---|---|---|
| Before first open | 8969 KB | 14.71 MB |
| Guide open on a map page | 9309 KB (+340) | 12.45 MB |
| Closed | 9022 KB | 12.45 MB |

A run of 500 open/close cycles stayed at 8977 KB and 13.45 MB free at every 100-cycle checkpoint. The first use
raises the native heap's high-water mark by roughly 1.3 MB; that space is reused afterwards, not handed back.

With all ten project mods: 9.06 MB free before, 7.80 MB after 50 open/close cycles (the same one-time step).

Targets: under 750 KB of Lua while open (met: about 340 KB), under 100 KB retained after close (met in the desktop
harness: under 6 KB after 101 cycles; PCSX2 showed up to about 55 KB on the first open, then flat). The native
high-water step is larger than the Lua figures and is reported here separately for that reason.

Pictures: at most the eight gym leaders and a few species, loaded once and kept by the engine's image cache
(186 KB at 32 bit across every test). Low-memory mode and the PICTURES option avoid them.
