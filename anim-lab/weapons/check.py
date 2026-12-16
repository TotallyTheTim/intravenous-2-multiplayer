"""New meshes against the old ones: format, muzzle, barrel line, and something to hold where the hands go. python check.py"""
import numpy as np, sys
from lib import HERE, REF
from render import held_lua
names, ramps = held_lua(HERE / "out/held/held.lua"); old_names, _ = held_lua(REF / "old/held.lua")
src = (HERE / "out/held/held.lua").read_text(); old = (REF / "old/held.lua").read_text()
assert src.split("guns = ")[1] == old.split("guns = ")[1], "gun or prop list differs"
SUPPORT = dict(muzi=6, vector=7, mp5=7, ak47=9, ar15=9, m4=9, famas=7, multilauncher=9, auto5=9, m4s90=9, sawedoff=6, r700=9); SUPPORT["870"] = 9
bad = []; worst = [0, 0]
def load(p):
    a = np.fromfile(p, "<f4"); assert a.size % (17 * 3) == 0, p; a = a.reshape(-1, 17); assert np.isfinite(a).all()
    f = 10.4 - a[:, 1]; return a, f, -a[:, 0] / 1.1, a[:, 2]
def covered(a, f0):                                      # the mesh's triangles that reach the slice at f0
    t = (10.4 - a[:, 1]).reshape(-1, 3); return ((t.min(1) <= f0) & (t.max(1) >= f0)).any()
files = sorted((REF / "old").glob("*.bin"))
assert [p.name for p in files] == sorted(p.name for p in (HERE / "out/held").glob("*.bin"))
for p in files:
    a, f, r, z = load(HERE / "out/held" / p.name); o, of, orr, oz = load(p)
    mat = (a[:, 6] * len(names)).astype(int); assert mat.min() >= 0 and mat.max() < len(names)
    assert (a[:, 12] == 1).all() and (a[:, 8] == (22 if p.stem.startswith("p_") else 21)).all()
    if p.stem.startswith("p_"): continue
    tip, otip = f > f.max() - 0.3, of > of.max() - 0.3
    d = f.max() - of.max(); dz = (z[tip].min() + z[tip].max()) / 2 - (oz[otip].min() + oz[otip].max()) / 2
    worst = [max(worst[0], abs(d)), max(worst[1], abs(dz))]
    if abs(d) > 0.05 or abs(dz) > 0.35: bad.append((p.stem, "muzzle", round(float(d), 2), round(float(dz), 2)))
    for at in [9.0, 10.0] + ([10.4 + SUPPORT[p.stem] - 1] if p.stem in SUPPORT else []):
        if not covered(a, at): bad.append((p.stem, "nothing to hold at", at))
    print(f"{p.stem:14s} tris {len(a)//3:5d}  muzzle f {f.max():5.2f} (old {of.max():5.2f})  rear {f.min():5.2f} (old {of.min():5.2f})  z {z.min():5.2f}..{z.max():4.2f}")
print("materials", len(names), "(old", len(old_names), ")  worst muzzle error f %.3f z %.3f" % tuple(worst))
print("problems:", bad or "none")
