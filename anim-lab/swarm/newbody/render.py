import sys, pathlib
sys.dont_write_bytecode = True
NEW = pathlib.Path(__file__).resolve().parent; sys.path.insert(0, str(NEW.parent / "muscle"))
from lib import *
import body as B, steve_gear as R
st = studio(); base = L.fine(st.base).astype(float)
D = np.load(NEW / "dec.npz"); V, F, Nn = D["v"], D["f"], D["n"]
# ---- skin weights from our body: nearest points of the same limb
ours = base[:, :3]; onrm = base[:, 3:6]
_, first = np.unique(np.round(ours, 3), axis=0, return_index=True)
P0 = ours[first]; N0 = onrm[first]; top = np.repeat(R.dominant(base.reshape(-1, 3, 17)), 3)[first]
NB = len(B.NAMES); W0 = np.zeros((len(first), NB))
for k in range(4): np.add.at(W0, (np.arange(len(first)), base[first, 8 + k].astype(int)), base[first, 12 + k])
UV0 = base[first, 6:8]
def seg(p, a, b):
    ab = b - a; t = np.clip((p - a) @ ab / (ab @ ab), 0, 1); return np.linalg.norm(p - a - t[:, None] * ab, axis=1)
skel = np.asarray(st.g.skel)
def S(n): return skel[B.B[n]]
# which limb each new vertex belongs to: nearest bone line, the trunk's lines counted fat
groups = {"trunk": ("Hips", "Spine", "Chest", "Neck", "Head", "Clavicle.L", "Clavicle.R")}
for q in (".L", ".R"):
    groups["arm" + q] = ("UpperArm" + q, "ForeArm" + q, "Hand" + q); groups["leg" + q] = ("UpperLeg" + q, "LowerLeg" + q, "Foot" + q)
dist = []
for n, bones in groups.items():
    dd = np.min([seg(V, S(b)[:3], S(b)[3:]) for b in bones if not b.startswith("Clav")], axis=0)
    dist.append(dd - (4.2 if n == "trunk" else 0.0))
limb = np.argmin(dist, axis=0); names = list(groups)
allowed = {"trunk": groups["trunk"] + ("UpperArm.L", "UpperArm.R", "UpperLeg.L", "UpperLeg.R")}
for q in (".L", ".R"):
    allowed["arm" + q] = groups["arm" + q] + ("Clavicle" + q, "Chest"); allowed["leg" + q] = groups["leg" + q] + ("Hips",)
W = np.zeros((len(V), NB)); uv = np.zeros((len(V), 2))
for g, n in enumerate(names):
    mine = np.nonzero(limb == g)[0]; cand = np.nonzero(np.isin(top, allowed[n]))[0]; C_, CN = P0[cand], N0[cand]
    for s in range(0, len(mine), 500):
        m = mine[s:s + 500]
        d2 = (V[m] ** 2).sum(1)[:, None] + (C_ ** 2).sum(1)[None] - 2 * V[m] @ C_.T
        d2 = np.where(Nn[m] @ CN.T > 0.1, d2, d2 + 9.0)
        near = np.argpartition(d2, 8, axis=1)[:, :8]
        w = 1.0 / (np.take_along_axis(d2, near, 1).clip(0) + 0.05); w /= w.sum(1)[:, None]
        W[m] = (W0[cand][near] * w[..., None]).sum(1); uv[m] = UV0[cand][near[:, 0]]
e = np.concatenate([F[:, [0, 1]], F[:, [1, 2]], F[:, [2, 0]]]); a, b = e[:, 0], e[:, 1]
n = len(V); deg = np.bincount(a, minlength=n) + np.bincount(b, minlength=n)
for _ in range(8):
    acc = np.stack([np.bincount(a, W[b, k], n) + np.bincount(b, W[a, k], n) for k in range(NB)], 1)
    W = 0.5 * W + 0.5 * acc / np.maximum(deg, 1)[:, None]
order = np.argsort(-W, axis=1)[:, :4]; ww = np.take_along_axis(W, order, 1); ww /= ww.sum(1)[:, None]
rows = np.zeros((len(V), 17)); rows[:, :3] = V; rows[:, 3:6] = Nn; rows[:, 6:8] = uv; rows[:, 8:12] = order; rows[:, 12:16] = ww
rows = rows[F.reshape(-1)]
def dress(rows):
    b = L.Body(rows)
    for item in ("face", "briefs"): L.ITEMS[item][1](b)
    r, m = b.rows(); return r.reshape(-1, 17).astype(float), m.astype(int)
new = dress(rows)
np.save(NEW / "newbody_rows.npy", rows.astype(np.float32))
def views(rows, mat):
    relief = np.zeros(len(rows)); return {n: posed(st, rows, mat, k, relief) for n, k in POSES}, mat, relief
both = [("current body", mesh(st)), ("new body, fitted to our skeleton", new)]
sets = [(t, views(*m), len(m[1])) for t, m in both]
# ---- page
Wd = 760; HO = 24 + 400; HS = 24 + 400 + 24 + 300 + 24 + 200
im = Image.new("RGB", (Wd, HO + 2 * HS), (40, 40, 46)); d = ImageDraw.Draw(im)
d.text((8, 4), "original: \"Body blocking,Stylized Male\" by Nooxy, CC BY 4.0", font=font(15), fill=(255, 220, 140))
d.rectangle([0, 24, Wd, HO - 1], fill=BG)
for i, v in enumerate(("front", "back")):
    p = Image.open(NEW / f"orig_{v}.png").resize((317, 400), Image.LANCZOS); im.paste(p, (32 + i * 380, 24), p)
y = HO
for title, (buf, mat, relief), tris in sets:
    d.rectangle([0, y, Wd, y + 23], fill=(70, 58, 40)); d.text((8, y + 4), f"{title} ({tris:,} triangles): front / back", font=font(15), fill=(255, 220, 140))
    _, P, N = buf["standing"]
    for i, v in enumerate(("front", "back")): im.paste(smooth(P, N, mat, relief, v, 380, 400), (i * 380, y + 24))
    y += 424; d.text((8, y + 4), "ragdoll poses, smooth, from above", font=font(15), fill=(255, 220, 140))
    for i, (n_, k) in enumerate(POSES[1:]):
        _, P, N = buf[n_]; im.paste(smooth(P, N, mat, relief, "top", 253, 300, light=(-0.4, 0.4, 0.82)), (i * 253, y + 24))
    y += 324; d.text((8, y + 4), "game pixels (x4): standing, then the three poses", font=font(15), fill=(255, 220, 140))
    for i, (n_, k) in enumerate(POSES): im.paste(pixels(*game(st, buf[n_][0], k is not None), 4)(47, 50), (i * 190, y + 24))
    y += 224
im.save(NEW / "compare.png"); print(NEW / "compare.png", im.size, "new tris", len(rows) // 3, "dressed", len(new[1]), "current", len(both[0][1][1]))
