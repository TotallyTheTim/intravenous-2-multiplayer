# 3D characters for Intravenous 3

Mod that draws the player, goons and civilians as pixelated 3D models.

## Where things are
- `mod/um_player3d/` the mod itself (Lua, shaders, meshes). Installed with `../iv3-modbase/install-mod.ps1`.
- `studio/` clothing pipeline: live editor, renderer, garment specs, build and install (`ship.py`). Start with `studio/CONTRACT.md`, `studio/PATHS.md`, `studio/BENCH.md`.
- `swarm/` per-feature tools: outfit builder (`cloth/flaps.py`, the only authoritative one), colours, new body, poses, ragdoll, IK and so on.
- `fit/`, `wounds/`, `weapons/`, `shadows/`, `bench/` and the scripts in this folder: model fitting, wounds, guns, shadows, benches, exporters.
- `notes/` working notes and decisions from the sessions this was built in.
- `CREDITS.md` third-party credits. The goon body is modified from a CC BY 4.0 model and needs that credit in releases.

## Not in git
- `raw/` and `out/`: extracted game art, decompiled game code, renders. Never commit these; extract them again from your own copy of the game (`extract.py`, `catalog.py`).
- Preview images and GIFs (many contain game sprites) and large caches.
- `release/`: build output of `make_release.ps1`.

## New machine
1. Copy the contents of `out-needed/` into `out/` (scripts and fitted data the tools expect there).
2. Extract the game assets into `raw/` and `out/`.
3. Editor: `python -B studio/editor/server.py 8777`, then open http://127.0.0.1:8777/.

## State at first commit
- New hood (`studio/garments/hood_collar.json`) is not approved or installed.
- `studio` build and tests work; the in-game capture and renderer parity check have not been run.
- `chef_hat.json` is a demo.
- Unfinished: death 4 hood shape, death 8 pose.
