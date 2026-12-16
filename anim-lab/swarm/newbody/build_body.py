"""The goons' new base: muscled surface M and, with the same corners, the surface cloth hangs on C -> body.npz."""
import sys, pathlib, subprocess
sys.dont_write_bytecode = True
NEW = pathlib.Path(__file__).resolve().parent; LAB = NEW.parent.parent; sys.path[:0] = [str(NEW.parent / "muscle"), str(LAB / "fit")]
import numpy as np, lib, muscle as M, body as B, steve_gear as R, steve_heads as H, steve_art as A
def sm(x): x = np.clip(x, 0, 1); return x * x * (3 - 2 * x)
subprocess.run(["C:/Program Files/Blender Foundation/Blender 5.3/blender.exe", "-b", "--factory-startup", "--disable-autoexec", "-P", str(NEW / "dec.py"), "--",
                str(NEW / "warped2.npz"), str(NEW / "dec4.npz"), "24000"], check=True, capture_output=True)
g = dict(__file__=str(NEW / "render.py")); exec((NEW / "render.py").read_text().split("def dress(rows)")[0].replace('"dec.npz"', '"dec4.npz"'), g)
new = g["rows"]
# ---- hands and boot feet from the old body, cut on the same planes so the two meet
art = A.Art(); old = art.base_rows.reshape(-1, 3, 17).astype(float)
dense = lib.L.fine(art.base_rows).astype(float)[:, :3]; dense = np.unique(np.round(dense, 3), axis=0)
armu = lambda p: (np.abs(p[:, 0]) - 7.7) * .55 + (40.3 - p[:, 2]) * .835
WR, AN = 15.4, 5.2
def limbs(rows):
    top = np.repeat(R.dominant(rows.reshape(-1, 3, 17)), 3)
    return np.char.startswith(top, "Hand") | np.char.startswith(top, "ForeArm"), np.char.startswith(top, "Foot") | np.char.startswith(top, "LowerLeg")
arm, leg = limbs(new); p = new[:, :3]
s = np.maximum(arm * sm((armu(p) - (WR - 3.0)) / 2.6), leg * sm((AN + 3.0 - p[:, 2]) / 2.6))
near = np.nonzero(s > 0)[0]
for k in range(0, len(near), 1000):
    i = near[k:k + 1000]; d2 = ((p[i, None] - dense[None]) ** 2).sum(-1) if False else (p[i] ** 2).sum(1)[:, None] + (dense ** 2).sum(1)[None] - 2 * p[i] @ dense.T
    j = np.argpartition(d2, 6, axis=1)[:, :6]; w = 1 / (np.take_along_axis(d2, j, 1).clip(0) + .08); w /= w.sum(1)[:, None]
    q = (dense[j] * w[..., None]).sum(1); new[i, :3] = p[i] + (q - p[i]) * s[i, None]
def cut(rows, field_new, keep_positive, where):
    t = rows.reshape(-1, 3, 17); mine = where(t)
    sub = lib.L.clip(t[mine], field_new)
    keep = field_new(sub[:, :, :3].mean(1)) >= 0
    return np.concatenate([t[~mine], sub[keep]]).reshape(-1, 17)
is_ = lambda *n: (lambda t: np.isin(R.dominant(t), [a + q for a in n for q in (".L", ".R")]))
rows = new.reshape(-1, 3, 17)
rows = rows[~is_("Hand", "Foot")(rows)].reshape(-1, 17)
rows = cut(rows, lambda p: WR - armu(p), True, is_("ForeArm"))
rows = cut(rows, lambda p: p[:, 2] - AN, True, is_("LowerLeg"))
hands = cut(old[is_("Hand", "ForeArm")(old)].reshape(-1, 17), lambda p: armu(p) - (WR - .25), True, is_("Hand", "ForeArm"))
feet = cut(old[is_("Foot", "LowerLeg")(old)].reshape(-1, 17), lambda p: (AN + .25) - p[:, 2], True, is_("Foot", "LowerLeg"))
rows = np.concatenate([rows, hands, feet])
rows = M.soften_shoulders(A.steady(rows.astype(float)))
# ---- the surface cloth hangs on: the grooves bridged (outward only), eased, and a little room
first, inv = M.weld(rows); v = rows[first, :3].copy(); n = len(v); F = inv.reshape(-1, 3)
e = M.edges_of(F); e = np.unique(e[e[:, 0] != e[:, 1]], axis=0); a, b = e[:, 0], e[:, 1]
deg = np.maximum(np.bincount(a, minlength=n) + np.bincount(b, minlength=n), 1)
def mean(p): return np.stack([np.bincount(a, p[b, k], n) + np.bincount(b, p[a, k], n) for k in range(3)], 1) / deg[:, None]
def normals(p):
    tri = p[F]; f = np.cross(tri[:, 1] - tri[:, 0], tri[:, 2] - tri[:, 0]); out = np.zeros((n, 3))
    for k in range(3): np.add.at(out, F[:, k], f)
    out /= np.maximum(np.linalg.norm(out, axis=1), 1e-9)[:, None]
    ref = np.zeros((n, 3)); np.add.at(ref, inv, rows[:, 3:6])
    if (out * ref).sum() < 0: out = -out
    return out
W = np.zeros((n, 32))
for k in range(4): np.add.at(W, (np.arange(n), rows[first, 8 + k].astype(int)), rows[first, 12 + k])
share = lambda *names: W[:, [B.B[x] for x in names]].sum(1)
both = lambda *m: share(*[x + q for x in m for q in (".L", ".R")])
ends = np.maximum(sm((armu(v) - 12.5) / 2.5) * (np.abs(v[:, 0]) > 9), sm((8.5 - v[:, 2]) / 2.5))   # hands and boots stay as they are
ease = np.clip(1 - ends - both("Hand", "Foot") - share("Head"), 0, 1)
nm = normals(v)
for _ in range(12): nm = mean(nm); nm /= np.maximum(np.linalg.norm(nm, axis=1), 1e-9)[:, None]
room = .24 * both("UpperLeg", "LowerLeg") + .2 * share("Hips", "Spine", "Chest", "Clavicle.L", "Clavicle.R") + .14 * both("UpperArm", "ForeArm") + .04
c = v.copy()
for it in range(400):                                   # drape: pulled taut, never nearer the muscle than the room left for it
    c += .6 * ease[:, None] * (mean(c) - c)
    c += nm * (np.clip(room - ((c - v) * nm).sum(1), 0, None) * ease)[:, None]
for _ in range(4): c += .5 * ease[:, None] * (mean(c) - c); c -= .52 * ease[:, None] * (mean(c) - c)
nc = normals(c)
C = rows.copy(); C[:, :3] = c[inv]; C[:, 3:6] = nc[inv]
np.savez(NEW / "body.npz", C=C, M=rows)
print("base triangles", len(rows) // 3, "cloth stands off the skin by", np.round(np.percentile(np.linalg.norm(c - v, axis=1), [50, 90, 99]), 2))
