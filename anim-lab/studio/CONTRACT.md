# Clothing studio: coordinator's contract

Goal: a garment change is a small visual task. Edit parameters -> see it at game pixel size beside the sprite in about
1 s -> user approves -> one command builds, tests, installs, verifies, and can roll back.

## Ownership (write only your own files; ask the coordinator for anything else)
| Agent | Owns | Delivers |
|---|---|---|
| 1 Archaeologist | `studio/look.py`, `studio/PATHS.md` | shortest path; generate outfits.lua ramps/cuts from fitted results + per-garment overrides, no hand edits |
| 2 Performance | `studio/bench.py`, `studio/cache.py`, `studio/BENCH.md` | baselines first, then caching/speed; measures every other part |
| 3 Editor | `studio/editor/` | warm local server + browser UI |
| 4 Garments | `studio/garments/`, `studio/lib/garment.py` | declarative garments, weights, material/gear assignment; hood first; mesh import |
| 5 Renderer | `studio/lib/scene.py`, `studio/lib/render.py`, `mod/.../renderer.lua` (only dev/selftest hooks) | one renderer, parity with the game |
| 6 Delivery | `studio/ship.py`, `studio/tests/`, `swarm/cloth/flaps.py` | one build/test/install/verify/rollback command |

## Interfaces (change only through the coordinator)
```python
# studio/lib/scene.py (agent 5)
ctx = scene.outfit(name)          # everything that never changes for an outfit, cached; ctx.body for shrink-wrapping
scene.POSES                       # 'top', 'death1'..'death8', 'smooth_back', 'smooth_34'
scene.sprite(name, pose)          # game reference as uint8 HxWx4, or None
# studio/lib/render.py (agent 5)
render.render(ctx, pose, pieces)  # pieces = list of built garments that replace/add to the outfit -> uint8 HxWx4
# studio/lib/garment.py (agent 4)
spec = garment.load(name)         # studio/garments/<name>.json
piece = garment.build(spec, ctx.body, params=None)
#   piece.rows: float32 (n,17) corners, same layout as the outfit .bin; piece.slot: material name;
#   piece.gear: cloth.lua gear id; piece.replaces: item name (e.g. 'hood_collar')
spec['params']                    # {name: {value, min, max, label}}  -> the editor makes sliders from this
spec['colors']                    # ramps (5 shades) and cuts per material slot, editable
spec['wearers']                   # outfit names
# studio/ship.py (agent 6)
python studio/ship.py <garment> [--install] | --rollback
```
Until another agent's module exists, stub it behind this interface; do not copy its job.

## Rules
- Python: the installed python + numpy (check what else is already installed). No downloads or pip installs without
  asking the coordinator. Nothing new on the network; servers bind 127.0.0.1 only.
- `swarm/cloth/flaps.py` is the only outfit builder. Never run `swarm/cloth/build.py`, `fit/wardrobe_install.py`,
  `swarm/newbody/build_outfits.py` directly, or `swarm/colour/colour_fit.py` in a way that writes into `mod/`.
- Backup of everything before this work: `out/backups/studio_pre_20261213_231240/`.
- Only agent 6 launches the game or installs (agent 5 asks agent 6 for in-game captures). Never close a game you did
  not start; never touch saves; um_bridge stays off. Commit nothing. Extracted game art stays in `out/`, `raw/`,
  `studio/` local; publish nothing.
- No optimising looks against a score. The user judges shape; get shape approved before colours.
- Never leave background processes running when you report (except the editor server if asked for).
- Don't wait on long blocking polls; report measured numbers, never estimates presented as results.
- Send `main` a short message when a part is usable, with paths. Report under 300 words.

## Hood facts
`hood_collar`, worn by gideon, merc, bandit4. Installed: 264-triangle strap. Preferred so far ("looks better", not
final): the neck-pillow `hoodie()` in `swarm/wardrobe2/items2.py` as shown in `swarm/wardrobe2/hood_new.png` /
`hood_back_and_34.png` (items2.py was edited afterwards for a death-4 fix: check it still matches). Open complaints:
death 4 shape differs from the sprite, colours off on some goons, roll and flap read as two parts.
User's reference photo: `studio/ref/hood_photo.webp`; their words: "a full hoodie ... a pillow resting against the back
of the neck". Game cloth.lua gear 10 would swing it over the head face down: hinge must be retuned or hood fixed.
