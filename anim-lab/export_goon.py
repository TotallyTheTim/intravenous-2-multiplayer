"""The plain enemy for the um_player3d mod: data/goon.bin, goon_matid.png, goon.lua.  python export_goon.py <base mesh.glb>
Only the T pose so far, so the mesh and its colours are all it needs."""
import json, subprocess, pathlib, shutil, sys, tempfile
import numpy as np
from PIL import Image
import shade as ramp_src, opt_light as O
from catalog import OUT

HERE = pathlib.Path(__file__).resolve().parent; DATA = HERE / "mod" / "um_player3d" / "files" / "data"; GOON = (HERE / OUT / "goon").resolve(); GOON.mkdir(parents=True, exist_ok=True)
B = "C:/Program Files/Blender Foundation/Blender 5.3/blender.exe"
def blender(*a):
    r = subprocess.run([B, *a], capture_output=True, text=True)
    if "Traceback" in r.stdout + r.stderr: raise SystemExit((r.stdout + r.stderr)[-2000:])
blender("-b", "-P", str(HERE / "make_operator.py"), "--", sys.argv[1], str(GOON), "goon", "repaint", *sys.argv[2:])
with tempfile.TemporaryDirectory() as tmp:
    blender("-b", str(GOON / "operator.blend"), "-P", str(HERE / "export_model.py"), "--", tmp)
    shutil.copy(pathlib.Path(tmp) / "model.bin", DATA / "goon.bin")
blender("-b", str(GOON / "operator.blend"), "-P", str(HERE / "goon_pose.py"), "--", str(DATA), str(GOON))
pose = json.load(open(GOON / "pose.json"))

# texture colours (make_operator.COL) -> the shading ramp they use; the goon reuses the operator's ramp slots
NAMES = O.NAMES
TEXCOL = {"skin": [(196, 138, 104)], "shirt": [(89, 99, 67), (54, 54, 40)], "pants": [(71, 46, 46)], "boot": [(78, 74, 78), (46, 42, 52)], "dark": [(18, 18, 22), (34, 22, 20)]}
ref = np.array([c for v in TEXCOL.values() for c in v], float); refm = np.array([NAMES.index(k) for k, v in TEXCOL.items() for c in v])
tex = np.array(Image.open(HERE / "texture" / "goon.png").convert("RGB")).astype(float); mat = np.zeros(tex.shape[:2], np.uint8)
for y in range(0, tex.shape[0], 64):
    mat[y:y + 64] = refm[np.argmin(((tex[y:y + 64, :, None, :] - ref[None, None]) ** 2).sum(-1), axis=-1)]
# the pistol's two colours are swatches in the free strip at the right of the sheet (goon_pose.py)
for v, name in ((0.30, "gun"), (0.10, "dark")):
    y, x = int((1 - v) * mat.shape[0]), int(0.97 * mat.shape[1]); mat[y - 30:y + 30, x - 20:x + 20] = NAMES.index(name)
shade = np.array(Image.open(HERE / "texture" / "goon_shade.png").convert("L"))          # red: material, green: muscle relief
for v in (0.30, 0.10):
    y, x = int((1 - v) * mat.shape[0]), int(0.97 * mat.shape[1]); shade[y - 30:y + 30, x - 20:x + 20] = 128
Image.fromarray(np.dstack([mat, shade, mat]), "RGB").save(DATA / "goon_matid.png")

src = (DATA / "meta.lua").read_text(encoding="utf-8")
p = json.load(open(HERE / "skin.json"))["p_anim"]
ramps = [ramp_src.RAMPS[k] for k in NAMES]                                         # placeholders: the fit below sets the colours
def lua(v): return "{" + ",".join(lua(x) for x in v) + "}" if isinstance(v, (list, tuple)) else repr(round(float(v), 5))
(DATA / "goon.lua").write_text(f"return {{ ramps = {lua(ramps)}, bias = {lua([0.2 if k == 'gun' else p['bias_' + k] for k in NAMES])}, idleFrames = {pose['frames']}, headX = {pose['headX']:.2f}, headY = {pose['headY']:.2f}, names = {{{','.join(json.dumps(n) for n in pose['names'])}}}, heads = {lua(pose['heads'])}, tails = {lua(pose['tails'])} }}\n", encoding="utf-8")
import goon_preview
goon_preview.fit(goon_preview.Goon())                                           # colours and shade thresholds from the game's sprites
print("goon written", (DATA / "goon.bin").stat().st_size)
