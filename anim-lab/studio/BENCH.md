# Studio benchmarks

Machine: 16 logical CPUs, 31.5 GB, Windows 11, Python 3.13. Measured 2026-12-13 about 23:15-23:25 while other
agents were working (CPU load 35-77 %), so single runs are not finer than about +-15 %. Times are wall clock.

## Baselines: the old workflow (before the studio)

| Step | Time | How measured |
|---|---|---|
| Edit to preview, cold (hood, 3 wearers, `wardrobe2/show.py` to a sheet) | **76.8 s, 65.7 s** | 2 runs |
| Edit to preview, warm | none existed: every edit started a new process, so warm = cold | history: about 55 s per hand-tuning try |
| - floor if a warm process had existed | about 3.2 s (3 x 0.94 s hood build + 3 x 0.11 s for 9 views) | in-process timing |
| Smooth large view, 1 wearer (`close.py`) | 19.7 s, 17.9 s | 2 runs |
| Optimiser set-up, paid by each of 12 workers (`hoodfit.setup()`) | 65 s | 1 run |
| Build one outfit (`flaps.py gideon`, to scratch) | 11.6 s, 10.3 s | 2 runs |
| Build all 16 outfits (`flaps.py`, to scratch) | **126 s** | 1 run; 32/32 files byte-identical to the installed ones |
| Render one pose (python, 4x), outfit already built | 13-16 ms; 9 poses 0.13 s | median of 10 |
| Load the harness and score gideon's 9 views for the first time | 1.5 s + 14.4 s | 1 run |
| Install (`install-mod.ps1`) | 1.3-7.5 s | logs of earlier sessions, not run now |
| Install + launch + self-test + close (`install_check.ps1`) | 28-64 s until "CHECK DONE" was seen (4 runs, includes read delay) | logs, not run now |
| Garment request to validated in game | **not reached after 6 h 29 m** (about 3 h 50 m of it the PC asleep, about 2 h 20 m active) | transcript + Windows power events |
| Manual interventions for the hood | 8 messages during the work: 5 from the user, 3 from the coordinator; 5 shapes and 1 unfinished fix | transcript |
| Source files written for the hood | 30 in `swarm/wardrobe2` (one-off scripts included); installing would still have needed `wardrobe_lib.py`, `detail.py`, `outfits.lua` and 3 rebuilt outfits | transcript, README |

## Death-pose search: not worth speeding up

A full pass took 20-30 min (first search round alone 153 s per frame), from the pose agent's logs. A garment edit does
not run it: it reads the stored `swarm/poses/fitted.json`. The game does not use these poses either (corpses are
ragdolls). It is left as it is.

## New system (`python -B studio/bench.py`, hood_collar, 3 wearers)

Measured about 23:23-23:28 (CPU load 36-69 %) on the studio as it stood then; rerun after changes.

| Step | New | Old | How |
|---|---|---|---|
| Warm edit, 1 wearer, game-pixel views (build + 9 poses) | **90 ms** | about 55 s | median of 5 |
| Editor compute, 1 wearer, one slider move (build, render, PNG) | 111 ms pixel, 159 ms smooth | about 55 s | median of 5; no browser/HTTP time |
| Warm edit, 3 wearers, all 11 views | **0.76 s** (build 0.16, pixel 0.12, smooth 0.49) | 66-77 s | median of 5 |
| Cold start: fresh process, all views of all wearers | 3.8 s; **1.3 s** with the disk cache | 66-77 s | median of 3 |
| Build all 16 outfits, nothing cached (8 jobs) | 35 s | 126 s | 1 run, ship.build into a scratch cache |
| Build again, nothing changed | 0.23 s | 126 s | 1 run |
| Build after one hood shape change (3 outfits) | 11 s | 126 s | 1 run |
| Build one outfit, fresh process | 8 s | 10-12 s | 1 run |
| `ship.py` without install: build 16 + stage + tests | 54 s (40 + 0.4 + 12) | none existed | agent 6's `out/studio/ship/last_run.json`, not my run |

Not measured here: install + game check through ship.py, browser round trip, in-game validation.

## Cache (`studio/cache.py`)

`import cache; cache.attach()` keeps each outfit's own samples and the lined-up sprites on disk (81 MB for the three
hood wearers, capped at 600 MB). It saves 2.5 s per cold process and nothing on a warm edit. `cache.refresh()` tells a
long-running process whether data changed (memory caches dropped) or code changed (restart); it costs 11 ms.
`bench.py verify` passed: no lab file read while drawing is missing from the key, and fresh, filling and cached runs
gave the same 60 pictures. Builds are not cached here: `ship.py` already does that.

## What is left that costs time

The smooth views are two thirds of a 3-wearer edit (0.49 of 0.76 s). The editor draws one wearer at a time, so this is
about 0.16 s there: not worth optimising.
