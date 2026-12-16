"""The starting body: plain tubes on the skeleton, written as one OBJ and then fused, weighted and painted by the same
pipeline as any downloaded base (export_goon.py), so it comes out as a single connected mesh.
    python fit/simple_base.py        builds it into out/goon/fit/base/ and leaves data/ as it was"""
import json, pathlib, shutil, subprocess, sys, tempfile
import numpy as np
sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent))
import score as S, body as B
import goon_preview as G

OUT = S.LAB / "out" / "goon" / "fit"; BASE = OUT / "base"; H = 51.0
FILES = ("goon.bin", "goon.lua", "goon_matid.png", "goon_idle.bin", "goon_gun.bin")
# a natural standing human's joints (male3 as shaped), so no proportion lesson is baked in from the start
skel_from = OUT / "natural_skeleton.json"
if skel_from.exists(): skel = np.array(json.loads(skel_from.read_text()), float)
else:
    goon = G.lua("return J((function() " + (BASE / "goon.lua").read_text(encoding="utf-8") + " end)())")
    skel = np.array([h + t for h, t in zip(goon["heads"], goon["tails"])], float)[:19]
    skel_from.write_text(json.dumps(skel.tolist()))
skel = np.concatenate([skel, np.tile(skel[B.B["Chest"]], (len(B.NAMES) - len(skel), 1))])
p = dict(B.defaults(), trap=1.8, flap=0.0, flap_roll=0.0)                      # trap: the bridge that joins the arms to the neck
sk, pos = B.build(skel, p)[:2]
verts = pos.reshape(-1, 3); floor, roof = verts[:, 2].min(), verts[:, 2].max()
src = OUT / "simple_body.obj"
with open(src, "w") as f:
    for v in verts: f.write("v %.4f %.4f %.4f\n" % (v[0], v[1], v[2] - floor))
    for i in range(len(pos)): f.write("f %d %d %d\n" % (3 * i + 1, 3 * i + 2, 3 * i + 3))
def at(name, tail=False):
    v = sk[B.B[name], 3:] if tail else sk[B.B[name], :3]
    return [round(float(v[0] / H), 4), round(float(v[1] / H), 4), round(float((v[2] - floor) / H), 4)]
joints = dict(
    trunk=dict(pelvis=at("Hips"), spine=at("Spine"), chest=at("Chest"), neckbase=at("Neck"), neck=at("Head"), headtop=at("Head", True)),
    limbs=dict(shoulder=at("UpperArm.L"), elbow=at("ForeArm.L"), wrist=at("Hand.L"), fingers=at("Hand.L", True),
               hip=at("UpperLeg.L"), knee=at("LowerLeg.L"), ankle=at("Foot.L"), toe=at("Foot.L", True)),
    ribs=(0.055, 0.06), remesh=True, top=float((roof - floor) / H))
pathlib.Path(str(src) + ".joints.json").write_text(json.dumps(joints))
data = S.LAB / "mod" / "um_player3d" / "files" / "data"
with tempfile.TemporaryDirectory() as keep:
    for n in FILES: shutil.copy(data / n, keep)
    try:
        r = subprocess.run([sys.executable, "export_goon.py", str(src)], cwd=S.LAB, capture_output=True, text=True)
        print((r.stdout + r.stderr)[-600:])
        r.check_returncode()
        for n in FILES: shutil.copy(data / n, BASE)
    finally:
        for n in FILES: shutil.copy(pathlib.Path(keep) / n, data)
        (data / "goon.png").unlink(missing_ok=True)
# one piece?
t = np.fromfile(BASE / "goon.bin", np.float32).reshape(-1, 3, 17)
key, inv = np.unique(t[..., :3].reshape(-1, 3).round(3), axis=0, return_inverse=True)
par = list(range(len(key)))
def find(i):
    while par[i] != i: par[i] = par[par[i]]; i = par[i]
    return i
for a, b, c in inv.reshape(-1, 3):
    for o in (b, c): par[find(o)] = find(a)
print("triangles", len(t), "vertices", len(key), "connected pieces", len({find(i) for i in range(len(key))}))
