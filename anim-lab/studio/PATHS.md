# Shortest path: garment definition -> working in game

Paths are relative to `anim-lab/`. Times are from logs and file dates, not benchmarks (agent 2 measures).

## Target path
    studio/garments/<name>.json                                  the only thing anyone edits
      -> editor: scene.outfit (cached) + garment.build + render.render      (preview, writes nothing)
      -> user approves
      -> ship.py <name> --install:
           for each wearer: outfit without `replaces` (cached) + piece.rows -> <id>.bin/.idx
           look.write(data/outfits/outfits.lua)
           tests -> back up -> copy into <game>\mods\um_player3d -> compare hashes; --rollback restores

## Manual steps today, and what removes each
| Today | Replaced by |
|---|---|
| Edit Python in `swarm/wardrobe2/items2.py` | the garment JSON |
| Port it into `fit/wardrobe_lib.py` and its pattern into `detail.py` (the builder never imports items2) | builder takes `piece.rows`/`replaces` directly; no port |
| Edit `amp` in `swarm/colour/results.json` | `"amp"` in the spec (`look.py`) |
| Hand-edit `outfits.lua` | `look.write()` |
| Hand-copy `.bin/.idx` into `mod/` | `ship.py` |
| Run the installer, check by eye which files landed | `ship.py` installs and hashes |
| `hoodfit.py` / `run_hood.sh` searches | dropped: the user judges shape; sliders instead |
| Retune `cloth.lua` for a new hood | `piece.gear = 0` = fixed to the body, no Lua change; 10 = hinge (tuned for the old strap) |

## Do not use
- `hoodfit.py`, `hood_shape*.json`, `bulk.json`, `h5.py`: parameters of an older hood. `hoodie(**_)` silently takes `back` and
  `neck` from them with other meanings.
- `swarm/cloth/build.py`, `fit/wardrobe_install.py`: old body; overwrite good builds. `colour_fit.py`: rewrites
  `results.json` (garment overrides survive, hand edits do not).

## Current build (the truth to stay byte-compatible with)
`python -B swarm/cloth/flaps.py [outfit ...]` -> `swarm/cloth/data/outfits/` (installed .bin/.idx are identical to it).
It runs `newbody/build_outfits.main` on `newbody/body.npz` with `build.split` patched. About 8 s per outfit, one at a time.
Check: `swarm/cloth/same.py`, `python -B swarm/cloth/run.py tests`.

Corner (17 float32): pos, normal, u = (slot+0.5)/16 + 2*gear, v = 0.5 + clip(pattern*amp, -0.5, 0.5), 4 bone ids,
4 weights, PartId = dominant bone of the triangle's first corner. `.idx` uint32; the builder runs `np.unique` over rows.
All 16 slots and gear ids 0-11 are taken. Bones < 19.

## What to cache
| What | Changes only when | Note |
|---|---|---|
| outfit surface without the replaced item (`studio.mesh` + `split`) | wardrobe_lib/fit/wardrobe_chars, build, flaps, build_outfits, body.npz, `out/wardrobe/{wardrobe_data.py,notes.json}`, fit `results.json` options | the expensive part |
| skinned base and depth/material buffers per pose | the above, `fitted.json` | then only the piece is rasterised and composited |
| sprites, sprite alignment, pose matrices | `raw/`, `catalog.json`, `fitted.json` | |
| shading | ramps/cuts/rim change | no geometry work at all: recolour cached buffers |
| pattern (column 7) | `amp`, `detail.py` | rebake only that column |

Key caches on a hash of those files; `wardrobe2/cache.pkl` (141 MB) is never invalidated.

Appending a piece to the cached base is exact for add-only pieces (strap/patch/solids). A piece that reshapes the surface
(`shell`) also changes the hidden under-gear triangles, and later items that wrap onto the torso can rest on it: the full
build in `ship.py` is what counts.

## look.py (done)
    look.looks(specs)     {outfit: ramps, cuts (standing), cutsDown, cavity, rim}   for render/editor
    look.table(specs)     results.json + overrides (names: cuts = lying, cuts_standing); table(...)[o]["amp"] for baking
    look.generate(specs)  bytes of outfits.lua;  look.write(path, specs)  refuses to overwrite an unexplained hand edit
`specs`: None = all of `studio/garments/`, `[]` = none, or names / spec dicts (unsaved editor values).

    "wearers": ["gideon", "merc"],
    "colors": {"hood": {"ramp": ["1e1921", "372f32"], "cuts": [0.2], "cutsDown": [0.3], "amp": 1.0},
               "gideon": {"hood": {"ramp": ["573e3b"]}, "rim": 0.11}}

Unknown keys and two garments disagreeing are errors. Slot colours and amp apply to everything of that slot on the outfit.
`python -B studio/look.py --test` passes; with no specs the output is byte-identical to the installed file.

## Traps
- With no argument every spec in `studio/garments/` counts, drafts included: `ship.py` should pass the names already
  shipped plus the one being shipped.
- Offline pattern strength needs `goon_preview.CAVITY = 1.0` (default 0.5); the mod uses cavity 1.
- Install deletes and recopies the game's mod folder and needs the game closed. `%APPDATA%` writes from tool shells are
  virtualised on this PC: run `install-mod.ps1` from the Terminal panel, or copy into the game folder only.
- Nothing under `swarm/`, `out/`, `raw/` is in git: rollback has to come from `ship.py`'s own backups.
- Scoring/Lua tests need the Steam game's and OBS's `lua51.dll`.
