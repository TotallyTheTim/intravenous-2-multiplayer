"""Everything the um_player3d mod needs, written to mod/um_player3d/files/data.  python export_game.py"""
import json, subprocess, pathlib, sys
import numpy as np
from PIL import Image
import shade, opt_light as O
from catalog import load, RAW, OUT

HERE = pathlib.Path(__file__).resolve().parent; DATA = HERE / "mod" / "um_player3d" / "files" / "data"; DATA.mkdir(parents=True, exist_ok=True)
B = "C:/Program Files/Blender Foundation/Blender 5.3/blender.exe"; BLEND = str(OUT / "operator" / "operator.blend")
def blender(*a):
    r = subprocess.run([B, "-b", BLEND, "-P", str(HERE / a[0]), "--", *a[1:]], capture_output=True, text=True)
    if "Traceback" in r.stdout + r.stderr: raise SystemExit((r.stdout + r.stderr)[-2000:])
blender("export_model.py", str(DATA))
sys.path.insert(0, str(HERE / "fit")); import steve_heads; steve_heads.chosen(DATA / "model.bin")     # the narrower head, angular jaw
NPZ = OUT / "operator" / "game_idle.npz"
blender("anim_export.py", str(OUT / "packs" / "ual1" / "UAL1_Standard.glb"), "Idle_Loop", "10", str(NPZ))
def clip(npz, file):                                                        # frames x bones x 4x4, row major
    d = np.load(npz); n = int(d["meta|frames"])
    np.array([d[f"f{i:02d}|bones"] for i in range(n)], np.float32).tofile(DATA / file)
    return d, n
d, n = clip(NPZ, "idle.bin"); nb = d["f00|bones"].shape[0]
WALK = OUT / "operator" / "game_walk.npz"
blender("anim_export.py", str(OUT / "packs" / "ual1" / "UAL1_Standard.glb"), "Walk_Loop", "16", str(WALK))
_, walk_n = clip(WALK, "walk.bin")

tex = np.array(Image.open(HERE / "texture" / "operator.png").convert("RGB")).astype(float)
mat = np.zeros(tex.shape[:2], np.uint8)
for y in range(0, tex.shape[0], 64):
    mat[y:y + 64] = shade.REFM[np.argmin(((tex[y:y + 64, :, None, :] - shade.REFC[None, None]) ** 2).sum(-1), axis=-1)]
Image.fromarray(mat, "L").convert("RGB").save(DATA / "matid.png")

p = json.load(open(HERE / "skin.json"))["p_anim"]; NAMES = O.NAMES
ramps = {k: np.clip(np.array(shade.RAMPS[k]) * [p[f"tint_{c}_{k}"] for c in "rgb"], 0, 255) for k in NAMES}
if "ramps" in p: ramps.update({k: np.array(v, float) for k, v in p["ramps"].items()})
ramps["skin"] = np.array(p.get("skinramp"), float)
heights = d["f00|co"][:, 2]
def lua(v):
    if isinstance(v, (list, tuple)): return "{" + ",".join(lua(x) for x in v) + "}"
    if isinstance(v, str): return json.dumps(v)
    return repr(round(float(v), 5))
cuts = np.cumsum([p["c0"], p["d1"], p["d2"], p["d3"]]).tolist()
# the legs turn toward where the player moves, about the hips (model coordinates: the rest pose as in Blender)
corners = np.fromfile(DATA / "model.bin", np.float32).reshape(-1, 17); legs = [int(i) for i in d["meta|legparts"]]
hips = corners[np.isin(corners[:, 16], legs)][:, :2].mean(0)
meta = dict(bones=nb, idleFrames=n, walkFrames=walk_n, legBones=legs, hipX=float(hips[0]), hipY=float(hips[1]), names=NAMES, ramps=[np.floor(ramps[k]).tolist() for k in NAMES], bias=[p["bias_" + k] for k in NAMES], cuts=cuts,
            light=[p["side"], p["tilt"], 1.0], power=p["power"], ao=p["ao"], lift=p["lift"], midHeight=float(np.percentile(heights, 75)), line=p["line"],
            drop=round(p["drop"]), cover=p["cover"], skinCover=p.get("sk_cover", p["cover"]), rimHalf=p["rim_half"], outline=[int(p[f"out_{c}"]) for c in "rgb"],
            skin=NAMES.index("skin"), vest=NAMES.index("vest"), shirt=NAMES.index("shirt"))
(DATA / "meta.lua").write_text("return {\n" + "".join(f"\t{k} = {lua(v)},\n" for k, v in meta.items()) + "}\n", encoding="utf-8")

# where the head sits in the game's standing sprite, so ours can be put on the same spot
c = load()["bs_actor_animations"]["player_unarmed_idle"]; img = Image.open(RAW / "textures__spritesheets__bs_actor_animations.png").convert("RGBA")
x, y, w, h = c[sorted(c, key=int)[0]]; a = np.array(img.crop((x, y, x + w, y + h)))
r, g, b = (a[..., i].astype(int) for i in range(3)); ys, xs = np.nonzero((a[..., 3] > 0) & (g > r + 25) & (g >= b - 12) & (g > 70))
co = d["f00|co"]; headpart = int(d["meta|headparts"][0]); head = co[d["f00|part"] == headpart]
rest = np.fromfile(DATA / "model.bin", np.float32).reshape(-1, 17); rest = rest[rest[:, 16] == headpart][:, :3]      # faces -y here
(DATA / "anchor.lua").write_text(f"return {{ gameHeadX = {np.median(xs) + 0.5}, gameHeadY = {np.median(ys) + 0.5}, gameW = {w}, gameH = {h}, "
                                 f"ourHeadX = {32 + head[:, 0].mean():.2f}, ourHeadY = {32 - head[:, 1].mean():.2f}, "
                                 f"restHeadX = {32 - rest[:, 0].mean():.2f}, restHeadY = {32 + rest[:, 1].mean():.2f} }}\n", encoding="utf-8")
print((DATA / "anchor.lua").read_text().strip()); print("bones", nb, "frames", n, "| files", sorted(f.name for f in DATA.iterdir()))
