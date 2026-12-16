"""The simple body (one connected mesh, fit/base, made by simple_base.py) with each thing learned while building it as an adjustable change. Every change
moves or repaints the same vertices, so the body stays one piece. A value of None / the default leaves the body as it is."""
import pathlib
import numpy as np
from PIL import Image
import score as S, body as B, muscles
import goon_preview as G

H = 51.0
BASE_DIR = S.LAB / "out" / "goon" / "fit" / "base"
N = len(B.NAMES)
PARENT = dict(Spine="Hips", Chest="Spine", Neck="Chest", Head="Neck")
for q in ("L", "R"):
    PARENT.update({f"Clavicle.{q}": "Chest", f"UpperArm.{q}": f"Clavicle.{q}", f"ForeArm.{q}": f"UpperArm.{q}", f"Hand.{q}": f"ForeArm.{q}",
                   f"UpperLeg.{q}": "Hips", f"LowerLeg.{q}": f"UpperLeg.{q}", f"Foot.{q}": f"LowerLeg.{q}", f"Flap.{q}": "Chest"})
def group(*names): return [B.B[n + q] for n in names for q in (".L", ".R")]

# the lessons, in the order they are tried: name -> (what it is, value that changes nothing, values to try, finest step)
LESSONS = {
    # size and proportions
    "wide":      ("torso width, px a side",            0.0,  [-1.0, -0.5, 0.7, 1.4, 2.2, 3.0], 0.25),
    "deep":      ("torso depth, share",                1.0,  [0.85, 1.15, 1.35, 1.55], 0.05),
    "legs":      ("leg length, share",                 1.0,  [0.93, 0.86, 1.06], 0.02),
    "thighs":    ("leg thickness, share",              1.0,  [1.15, 1.3, 1.5, 1.7, 1.9], 0.05),
    "arms":      ("arm thickness, share",              1.0,  [1.15, 1.35, 1.5, 1.65, 1.85], 0.05),
    "hands":     ("hand size, share",                  1.0,  [1.2, 1.45, 1.7], 0.08),
    "feet":      ("boot size, share",                  1.0,  [1.15, 1.35, 1.6], 0.08),
    "neck":      ("neck thickness, share",             1.0,  [1.2, 1.45, 1.7], 0.08),
    "head":      ("head size, share",                  1.0,  [0.9, 1.08, 1.18, 1.3], 0.04),
    "head_drop": ("head sits lower, px",               0.0,  [-1.0, 1.0, 2.0, 3.0], 0.5),
    # surface
    "smooth":    ("surface smoothing, passes",         0,    [6, 12, 24, 40], 4),
    "soft":      ("softer joints, passes",             0,    [6, 14, 28], 4),
    # clothes
    "open":      ("shirt open and falling aside",      None, [dict(gape=g, flap_roll=r) for g in (1.4, 2.6, 3.8) for r in (0.0, 1.5, 3.0)], 0),
    "gape":      ("shirt open at the belly, half px",  0.6,  [0.3, 1.2, 2.0, 2.8, 3.6], 0.3),
    "flap_roll": ("shirt sides fall open on his back, px", 0.0, [0.8, 1.6, 2.5, 3.5], 0.4),
    "sleeve":    ("sleeve length, share of upper arm", 0.45, [0.3, 0.6, 0.75, 0.9], 0.07),
    "boot_top":  ("where the boots start on the shin", 0.84, [0.4, 0.55, 0.7], 0.07),
    "cloth":     ("loose clothes, px",                 0.0,  [0.25, 0.5, 0.8, 1.2], 0.12),
    # movement and light
    "shrug":     ("shoulders move with the arms",      1.0,  [0.0, 0.5, 1.5, 2.0], 0.25),
    "foot":      ("boots point past the shins",        0.0,  [0.3, 0.6, 1.0], 0.12),
    "relief":    ("groove shading strength",           1.0,  [0.0, 0.5, 1.6, 2.4], 0.25),
    "fold_back": ("fold down the back",                0.0,  [-0.4, -0.2, 0.2], 0.08),
    "fold_front": ("fold along the front",             0.0,  [-0.4, -0.2, 0.2], 0.08),
    "fold_side": ("folds down the sides",              0.0,  [-0.4, -0.2, 0.2], 0.08),
    "shine":     ("highlight on shoulders and back",   0.0,  [-0.2, 0.2, 0.4], 0.08),
}
def defaults(): return {k: v[1] for k, v in LESSONS.items() if k != "open"}

_base = None
def base():
    global _base
    if _base is None:
        t = np.fromfile(BASE_DIR / "goon.bin", np.float32).reshape(-1, 17).astype(float)
        key, first, inv = np.unique(t[:, :3].round(3), axis=0, return_index=True, return_inverse=True)
        v = t[first]; X = v[:, :3].copy()
        W = np.zeros((len(X), N))
        for k in range(4): np.add.at(W, (np.arange(len(X)), v[:, 8 + k].astype(int)), v[:, 12 + k])
        tri = inv.reshape(-1, 3)
        tex = np.array(Image.open(BASE_DIR / "goon_matid.png").convert("RGB")); th, tw, _ = tex.shape
        uv = t[:, 6:8].reshape(-1, 3, 2).mean(1)
        px = tex[np.clip(((1 - uv[:, 1]) * th).astype(int), 0, th - 1), np.clip((uv[:, 0] * tw).astype(int), 0, tw - 1)]
        goon = G.lua("return J((function() " + (BASE_DIR / "goon.lua").read_text(encoding="utf-8") + " end)())")
        skel = np.array([h + t for h, t in zip(goon["heads"], goon["tails"])], float)
        skel = np.concatenate([skel, np.tile(skel[B.B["Chest"]], (N - len(skel), 1))])
        per_vertex = np.zeros(len(X)); n = np.zeros(len(X))
        for k in range(3): np.add.at(per_vertex, tri[:, k], px[:, 1] / 255 - 0.5); np.add.at(n, tri[:, k], 1)
        _base = dict(X=X, W=W, tri=tri, mat=px[:, 0].astype(int), relief=px[:, 1] / 255 - 0.5, vrelief=per_vertex / np.maximum(n, 1), goon=goon, skel=skel)
    return _base

def shape(p, X, W):
    """the changes that move things, applied alike to vertices and to the joints inside them."""
    v = X.copy()
    # a roomier torso, the arms carried out with the shoulders
    z = v[:, 2] / H
    w = np.where((np.abs(v[:, 0]) > 0.13 * H) & (z > 0.35), 1.0, np.clip((z - 0.52) / 0.14, 0, 1)) * np.clip((0.875 - z) / 0.045, 0, 1)
    v[:, 0] += np.copysign(p["wide"] * np.minimum(np.abs(v[:, 0]) / (0.112 * H), 1) * w, v[:, 0])
    # a bigger head, sitting lower
    neck = 0.845 * H; k = 1 + (p["head"] - 1) * np.clip((v[:, 2] - neck) / 1.2, 0, 1)
    down = p["head_drop"] * np.clip((v[:, 2] / H - 0.80) / 0.08, 0, 1)
    v[:, 0] *= k; v[:, 1] *= k
    v[:, 2] = np.where(v[:, 2] > neck, neck + (v[:, 2] - neck) * p["head"], v[:, 2]) - down
    v[:, 2] -= (1 - p["legs"]) * np.minimum(v[:, 2], 0.50 * H)
    return v

def normals(v, tri):
    n = np.cross(v[tri[:, 1]] - v[tri[:, 0]], v[tri[:, 2]] - v[tri[:, 0]])
    out = np.zeros_like(v)
    for k in range(3): np.add.at(out, tri[:, k], n)
    return out / (np.linalg.norm(out, axis=1, keepdims=True) + 1e-9)

def cut(X, W, R, tri, field, where):
    """split every edge the line field = 0 crosses (between vertices in `where`), so that a colour can end on a straight edge.
    Neighbouring triangles share the new vertex: the mesh stays one piece."""
    e = np.sort(np.concatenate([tri[:, [0, 1]], tri[:, [1, 2]], tri[:, [2, 0]]]), axis=1)
    edges, which = np.unique(e, axis=0, return_inverse=True); which = which.reshape(3, -1).T      # edge k of a triangle: corner k -> k+1
    a, b = edges[:, 0], edges[:, 1]
    hit = where[a] & where[b] & (field[a] * field[b] < 0) & (np.abs(field[a]) > 1e-6) & (np.abs(field[b]) > 1e-6)
    if not hit.any(): return X, W, R, tri
    t = np.clip(field[a[hit]] / (field[a[hit]] - field[b[hit]]), 0.08, 0.92)
    new = np.full(len(edges), -1); new[hit] = len(X) + np.arange(hit.sum())
    mix = lambda u: np.concatenate([u, u[a[hit]] * (1 - t).reshape(-1, *[1] * (u.ndim - 1)) + u[b[hit]] * t.reshape(-1, *[1] * (u.ndim - 1))])
    X, W, R = mix(X), mix(W), mix(R)
    mid = new[which]; count = (mid >= 0).sum(1)
    out = [tri[count == 0]]
    for n in (1, 2, 3):
        rows = np.nonzero(count == n)[0]
        if not len(rows): continue
        cutmask = mid[rows] >= 0
        # turn each triangle so that its cut edges come first (one cut) or last-but-none (two cuts)
        turn = np.argmax(cutmask, 1) if n == 1 else (np.argmin(cutmask, 1) + 1) % 3 if n == 2 else np.zeros(len(rows), int)
        order = (turn[:, None] + np.arange(3)) % 3
        v = np.take_along_axis(tri[rows], order, 1); m = np.take_along_axis(mid[rows], order, 1)
        v0, v1, v2 = v.T; m0, m1, m2 = m.T
        if n == 1: pieces = ((v0, m0, v2), (m0, v1, v2))
        elif n == 2: pieces = ((v0, m0, m1), (m0, v1, m1), (v0, m1, v2))
        else: pieces = ((v0, m0, m2), (m0, v1, m1), (m2, m1, v2), (m0, m1, m2))
        out += [np.stack(q, 1) for q in pieces]
    return X, W, R, np.concatenate(out)

HEAD_Z, BELT, BAND = 0.835 * H, 0.53 * H, 1.1
def arm_side(skel, X, bone):
    a, c = skel[B.B[bone], :3], skel[B.B[bone], 3:]
    return (X - a) @ (c - a) / ((c - a) @ (c - a))

def clothes(p, b):
    """the mesh cut along every clothing edge, and the material of each triangle, decided on the unmoved body."""
    W, R, tri, skel = b["W"].copy(), b["vrelief"].copy(), b["tri"], b["skel"]
    X = smoothed(b["X"].copy(), tri, p["smooth"], 0.5, -0.53)          # before cutting: smoothing afterwards drags the edges ragged
    ix = lambda *n: [B.B[x] for x in n]
    def arm_w(W): return W[:, group("UpperArm", "ForeArm", "Hand")].sum(1)
    def trunk(W): return arm_w(W) <= 0.5
    def front(X, tri):
        n = normals(X, tri); return n[:, 1] < -0.2
    gape_at = lambda z: np.interp(z, [BELT + BAND, HEAD_Z], [p["gape"], max(p["gape"], 2.1)])
    for z in (BELT, BELT + BAND):
        X, W, R, tri = cut(X, W, R, tri, X[:, 2] - z, trunk(W))
    X, W, R, tri = cut(X, W, R, tri, X[:, 2] - HEAD_Z, trunk(W) & (np.abs(X[:, 0]) < 3.0))
    X, W, R, tri = cut(X, W, R, tri, np.abs(X[:, 0]) - gape_at(X[:, 2]), trunk(W) & front(X, tri) & (X[:, 2] > BELT + BAND - 0.2) & (X[:, 2] < HEAD_Z + 0.2))
    X, W, R, tri = cut(X, W, R, tri, np.abs(X[:, 0]) - 3.0, trunk(W) & (X[:, 2] > HEAD_Z - 0.2))
    neck = W[:, ix("Head", "Neck")].sum(1)
    X, W, R, tri = cut(X, W, R, tri, neck - 0.6, X[:, 2] > 0.80 * H)
    for q in ("L", "R"):
        X, W, R, tri = cut(X, W, R, tri, arm_side(skel, X, f"UpperArm.{q}") - p["sleeve"], W[:, B.B[f"UpperArm.{q}"]] > 0.3)
        X, W, R, tri = cut(X, W, R, tri, arm_side(skel, X, f"LowerLeg.{q}") - p["boot_top"], W[:, B.B[f"LowerLeg.{q}"]] > 0.3)
    c, w = X[tri].mean(1), W[tri].mean(1)
    facing = np.cross(X[tri[:, 1]] - X[tri[:, 0]], X[tri[:, 2]] - X[tri[:, 0]])[:, 1] < 0
    z, ax = c[:, 2], np.abs(c[:, 0])
    mat = np.where(z < BELT, B.PANTS, np.where(z < BELT + BAND, B.DARK, B.SHIRT))
    mat[(mat == B.SHIRT) & facing & (ax < gape_at(z))] = B.SKIN
    mat[((z > HEAD_Z) & (ax < 3.0)) | ((w[:, ix("Head", "Neck")].sum(1) > 0.6) & (z > 0.80 * H))] = B.SKIN
    arm = w[:, group("UpperArm", "ForeArm", "Hand")].sum(1) > 0.5
    for q in ("L", "R"):
        side = c[:, 0] > 0 if q == "L" else c[:, 0] <= 0
        upper = w[:, B.B[f"UpperArm.{q}"]] > w[:, ix(f"ForeArm.{q}", f"Hand.{q}")].sum(1)
        mine = arm & side
        mat[mine] = np.where(upper & (arm_side(skel, c, f"UpperArm.{q}") < p["sleeve"]), B.SHIRT, B.SKIN)[mine]
        leg = (w[:, ix(f"LowerLeg.{q}", f"Foot.{q}")].sum(1) > 0.5) & side
        boot = leg & ((arm_side(skel, c, f"LowerLeg.{q}") > p["boot_top"]) | (w[:, B.B[f"Foot.{q}"]] > 0.5))
        mat[boot] = B.BOOT
    return X, W, R, tri, mat, c, w, facing

def smoothed(values, tri, passes, step=0.5, back=None):
    """each vertex pulled toward its neighbours; with `back`, pushed out again every other pass so nothing shrinks."""
    if not passes: return values
    a = np.concatenate([tri[:, 0], tri[:, 1], tri[:, 2], tri[:, 1], tri[:, 2], tri[:, 0]])
    b = np.concatenate([tri[:, 1], tri[:, 2], tri[:, 0], tri[:, 0], tri[:, 1], tri[:, 2]])
    deg = np.maximum(np.bincount(a, minlength=len(values)), 1)[:, None]
    for _ in range(int(passes)):
        for k in ((step, back) if back else (step,)):
            avg = np.stack([np.bincount(a, weights=values[b, i], minlength=len(values)) for i in range(values.shape[1])], 1) / deg
            values = values + k * (avg - values)
    return values

def line(value, width=0.6): return np.exp(-(value / width) ** 2)

def morph(p):
    """the Drawer's raw body: (skeleton, pos, normals, bones, weights, material, relief), plus the shared mesh for export."""
    b = base(); skel = b["skel"]
    if p.get("keep_paint"):                                   # an already painted build (yardstick.py): leave its colours
        X, W, tri, mat = b["X"], b["W"].copy(), b["tri"], b["mat"].copy(); R = b["vrelief"]
        c, w = X[tri].mean(1), W[tri].mean(1); facing = np.cross(X[tri[:, 1]] - X[tri[:, 0]], X[tri[:, 2]] - X[tri[:, 0]])[:, 1] < 0
    else: X, W, R, tri, mat, c, w, facing = clothes(p, b)
    heads0, tails0 = skel[:, :3], skel[:, 3:]
    eye = np.eye(N)
    heads, tails = shape(p, heads0, eye), shape(p, tails0, eye)
    v = shape(p, X, W)
    # drawn folds: darker (or lighter) lines the game shades into the cloth
    cloth_tri = np.isin(mat, (B.SHIRT, B.PANTS)); torso = w[:, group("Clavicle") + [B.B[n] for n in ("Hips", "Spine", "Chest")]].sum(1) > 0.5
    back = ~facing & torso; upper = np.clip((c[:, 2] - 0.62 * H) / 3, 0, 1)
    relief = R[tri].mean(1) * p["relief"]
    relief += cloth_tri * (p["fold_back"] * line(c[:, 0]) * back + p["fold_front"] * line(np.abs(c[:, 0]) - max(p["gape"], 0.6) - 0.7) * facing * torso)
    relief += cloth_tri * p["fold_side"] * line(np.abs(c[:, 0]) - 3.4) * torso
    relief += cloth_tri * p["shine"] * upper * line(np.abs(c[:, 0]) - 4.0, 1.6) * (c[:, 2] < HEAD_Z)
    # thicker arms: out from each bone's own axis
    for q in ("L", "R"):
        for name in ("UpperArm", "ForeArm"):
            i = B.B[f"{name}.{q}"]; a, cc = heads[i], tails[i]; d = (cc - a) / np.linalg.norm(cc - a)
            out = v - a; out -= np.outer(out @ d, d)
            v += out * ((p["arms"] - 1) * W[:, i])[:, None]
    # thickness of legs, neck, hands and boots, each about its own bone; torso depth about the spine
    for names_, amount in (((f"UpperLeg.L", "UpperLeg.R", "LowerLeg.L", "LowerLeg.R"), p["thighs"]), (("Neck",), p["neck"])):
        for name in names_:
            i = B.B[name]; a, cc = heads[i], tails[i]; d = (cc - a) / np.linalg.norm(cc - a)
            out = v - a; out -= np.outer(out @ d, d)
            v += out * ((amount - 1) * W[:, i])[:, None]
    for q in ("L", "R"):
        for name, amount in (("Hand", p["hands"]), ("Foot", p["feet"])):
            i = B.B[f"{name}.{q}"]
            grown = (v - heads[i]) * ((amount - 1) * W[:, i])[:, None]
            if name == "Foot": grown[:, 2] = np.where(v[:, 2] < 1.0, 0.0, grown[:, 2])         # soles stay on the ground
            v += grown
    trunk_share = W[:, [B.B[n] for n in ("Hips", "Spine", "Chest")] + group("Clavicle")].sum(1)
    v[:, 1] *= 1 + (p["deep"] - 1) * np.clip(trunk_share, 0, 1)
    # loose clothes: cloth stands off the skin, more on the legs than the body
    cloth = np.zeros(len(X)); total = np.zeros(len(X))
    for k in range(3): np.add.at(cloth, tri[:, k], np.isin(mat, (B.SHIRT, B.PANTS, B.BOOT, B.DARK))); np.add.at(total, tri[:, k], 1)
    z = X[:, 2] / H
    v += normals(v, tri) * (p["cloth"] * (cloth / np.maximum(total, 1)) * np.where(z < 0.10, 1.3, np.where(z < 0.515, 1.0, 0.55)))[:, None]
    if p.get("muscles"):
        v, groove = muscles.apply(v, W, heads, tails, tri, p["muscles"]); relief = relief + groove[tri].mean(1)
    # boots point on past the shins
    for q in ("L", "R"):
        i = B.B[f"Foot.{q}"]; j = B.B[f"LowerLeg.{q}"]
        a = heads[i]; now = tails[i] - a; past = a - heads[j]
        yz = lambda u: np.arctan2(u[2], u[1])
        turn = (yz(past) - yz(now) + np.pi) % (2 * np.pi) - np.pi
        ang = p["foot"] * turn * W[:, i]
        r = v - a; c, s = np.cos(ang), np.sin(ang)
        v = a + np.column_stack([r[:, 0], c * r[:, 1] - s * r[:, 2], s * r[:, 1] + c * r[:, 2]])
    # the shirt's sides hang on their own two bones, so they can fall open; the mesh only stretches, nothing comes loose
    if p["flap_roll"] > 0:
        height = np.clip((X[:, 2] - BELT - BAND) / 1.5, 0, 1) * np.clip((skel[B.B["Neck"], 2] - 2.5 - X[:, 2]) / 2.0, 0, 1)
        body_share = W[:, [B.B[n] for n in ("Hips", "Spine", "Chest")] + group("Clavicle")].sum(1)
        for q, side in (("L", 1), ("R", -1)):
            f = np.clip((side * X[:, 0] - 1.5) / 2.5, 0, 1) * height * np.clip((body_share - 0.5) * 2, 0, 1)
            W *= (1 - f)[:, None]; W[:, B.B[f"Flap.{q}"]] += f
    for q in ("L", "R"): heads[B.B[f"Flap.{q}"]], tails[B.B[f"Flap.{q}"]] = heads[B.B["Chest"]], tails[B.B["Chest"]]
    W = smoothed(W, tri, p["soft"])
    top = np.argsort(-W, 1)[:, :4]; w4 = np.take_along_axis(W, top, 1); w4 /= w4.sum(1, keepdims=True)
    n = normals(v, tri)
    sk = np.concatenate([heads, tails], 1)
    return (sk, v[tri], n[tri], top[tri], w4[tri], mat.astype(float), relief), dict(v=v, n=n, top=top, w4=w4, tri=tri, mat=mat, relief=relief, skel=sk)
