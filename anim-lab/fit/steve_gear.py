"""Gear for Steve: back straps, shoes, front pouches, belt, shoulder pads. Three versions of each, scored on his death frames.
python fit/steve_gear.py    scores them and writes out/goon/fit/steve_gear/"""
import json, pathlib, sys
import numpy as np
from PIL import Image
sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent))
import score as S, body as B, steve as V, steve_paint as P, steve_heads as H

OUT = V.OUT / "steve_gear"
DARK, VEST, BOOT, GEAR = 4, 2, 6, 7                      # GEAR: the gun's colour slot, which his body does not use
NAME = {n: i for i, n in enumerate(B.NAMES)}

def dominant(t):
    W = np.zeros((len(t), 32)); i = np.arange(len(t))
    for v in range(3):
        for k in range(4): np.add.at(W, (i, t[:, v, 8 + k].astype(int)), t[:, v, 12 + k] / 3)
    return np.array(B.NAMES)[W[:, :len(B.NAMES)].argmax(1)]

class Body:
    """the unmoved body: points on its surface, to lay gear against."""
    def __init__(self, rows):
        self.tri = rows.reshape(-1, 3, 17); self.top = dominant(self.tri)
        self.torso = self.cloud(np.isin(self.top, ("Hips", "Spine", "Chest", "Neck", "Clavicle.L", "Clavicle.R")))
    def cloud(self, mask, n=260):
        """many points on these triangles: place, normal, and the corner whose bones they move with."""
        t = self.tri[mask]; r = np.random.default_rng(1)
        area = np.linalg.norm(np.cross(t[:, 1, :3] - t[:, 0, :3], t[:, 2, :3] - t[:, 0, :3]), axis=1)
        i = r.choice(len(t), len(t) * 40, p=area / area.sum()); w = r.dirichlet((1, 1, 1), len(i))
        p = np.einsum("ik,ikj->ij", w, t[i, :, :3]); nr = np.einsum("ik,ikj->ij", w, t[i, :, 3:6])
        return p, nr / np.maximum(np.linalg.norm(nr, axis=1, keepdims=True), 1e-9), t[i, w.argmax(1)]
    def face(self, x, z, side, reach=0.45):
        """the surface at (x, z), seen from the front (side -1) or the back (+1)."""
        p, n, c = self.torso
        for r in (reach, reach * 2, reach * 4, reach * 8):
            near = np.nonzero((np.hypot(p[:, 0] - x, p[:, 2] - z) < r) & (n[:, 1] * side > 0.1))[0]
            if len(near): break
        i = near[np.argmax(p[near, 1] * side)]
        return np.array((x, p[i, 1], z)), n[near].mean(0) / np.linalg.norm(n[near].mean(0)), c[i]
    def over(self, x, y, reach=0.45):
        """the surface at (x, y), seen from above."""
        p, n, c = self.torso
        for r in (reach, reach * 2, reach * 4, reach * 8):
            near = np.nonzero((np.hypot(p[:, 0] - x, p[:, 1] - y) < r) & (n[:, 2] > 0.1) & (p[:, 2] < 45))[0]
            if len(near): break
        i = near[np.argmax(p[near, 2])]
        return np.array((x, y, p[i, 2])), n[near].mean(0) / np.linalg.norm(n[near].mean(0)), c[i]

# ---------- pieces: each gives (triangles of 17 numbers, material of each) ----------
def corner(p, n, src):
    v = src.copy(); v[:3] = p; v[3:6] = n; return v

def solid(quads, centre, src, mat):
    """faces of a small solid: each quad flat shaded, facing away from the centre. src: the corner to move with, one or per point."""
    out = []
    for q, s in quads:
        n = np.cross(q[1] - q[0], q[2] - q[0])
        if np.linalg.norm(n) < 1e-6: n = np.cross(q[2] - q[0], q[3] - q[0])
        n = n / max(np.linalg.norm(n), 1e-9)
        if n @ (np.mean(q, 0) - centre) < 0: n = -n; q = q[::-1]; s = s[::-1]
        for a, b, c in ((0, 1, 2), (0, 2, 3)):
            out.append(np.stack([corner(q[a], n, s[a]), corner(q[b], n, s[b]), corner(q[c], n, s[c])]))
    return np.array(out), np.full(len(out), mat)

def ribbon(points, width, proud, mat):
    """a strap along points of (place, outward, corner)."""
    ps = np.array([p for p, _, _ in points]); ns = np.array([n for _, n, _ in points])
    for _ in range(3): ns[1:-1] = (ns[:-2] + ns[1:-1] + ns[2:]) / 3; ps[1:-1] = (ps[:-2] + 2 * ps[1:-1] + ps[2:]) / 4
    ns /= np.linalg.norm(ns, axis=1, keepdims=True)
    tang = np.gradient(ps, axis=0); side = np.cross(ns, tang); side /= np.maximum(np.linalg.norm(side, axis=1, keepdims=True), 1e-9)
    ring = [(p + s * width / 2 - n * 0.2, p + s * width / 2 + n * proud, p - s * width / 2 + n * proud, p - s * width / 2 - n * 0.2) for p, s, n, proud in zip(ps, side, ns, np.broadcast_to(proud, len(ps)))]
    tris, mats = [], []
    for i in range(len(ring) - 1):
        a, b, sa, sb = ring[i], ring[i + 1], points[i][2], points[i + 1][2]
        quads = [([a[k], a[k + 1], b[k + 1], b[k]], [sa, sa, sb, sb]) for k in range(3)]
        t, m = solid(quads, (ps[i] + ps[i + 1]) / 2 - (ns[i] + ns[i + 1]) * 0.3, None, mat); tris.append(t); mats.append(m)
    return np.concatenate(tris), np.concatenate(mats)

def box(body, x, z, w, h, d, mat, side=-1, flap=0):
    """a pouch on the front: bevelled, moving as one; flap: the material of its lid."""
    p, n, src = body.face(x, z, side)
    zs = (z - h / 2, z + h / 2); back = [body.face(x + sx * w / 2, zz, side)[0][1] for sx in (-1, 1) for zz in zs]
    inner, outer = min(back, key=lambda v: v * side) - side * 0.3, p[1] + side * d
    def rect(y, sx, sz): return [np.array((x + i * w / 2 * sx, y, z + j * h / 2 * sz)) for i, j in ((-1, -1), (1, -1), (1, 1), (-1, 1))]
    a, b, c = rect(inner, 1, 1), rect(outer - side * 0.35, 1, 1), rect(outer, 0.78, 0.8)
    centre = np.array((x, (inner + outer) / 2, z))
    quads = [([r0[i], r0[(i + 1) % 4], r1[(i + 1) % 4], r1[i]], [src] * 4) for r0, r1 in ((a, b), (b, c)) for i in range(4)] + [(c, [src] * 4)]
    t, m = solid(quads, centre, src, mat)
    if flap: m[t[:, :, 2].min(1) > z + h * 0.12] = flap
    return t, m

def join(*parts):
    return np.concatenate([p[0] for p in parts]), np.concatenate([p[1] for p in parts])

def strap_line(body, a, b, side, n=26):
    return [body.face(a[0] + (b[0] - a[0]) * u, a[1] + (b[1] - a[1]) * u, side) for u in np.linspace(0, 1, n)]

def cross(body, width, mat, over=False, top=(4.2, 40.0), low=(4.4, 31.0)):
    out = []
    for q in (-1, 1):
        back = strap_line(body, (q * top[0], top[1]), (-q * low[0], low[1]), +1)
        out.append(ribbon(back, width, 0.55, mat))
        if over:                                              # over the shoulder and down the chest
            crest = [body.over(q * top[0], y) for y in np.linspace(2.6, -2.4, 12)]
            out.append(ribbon([back[0]] + crest + [body.face(q * top[0], z, -1) for z in np.linspace(39.5, 31.5, 18)], width, 0.55, mat))
    return join(*out)

def belt(body, z, height, proud, mat):
    p, n, c = body.torso; near = np.abs(p[:, 2] - z) < 0.5; p, n, c = p[near], n[near], c[near]
    mid = np.array((0.0, (p[:, 1].min() + p[:, 1].max()) / 2)); d = p[:, :2] - mid; ang = np.arctan2(d[:, 1], d[:, 0]); rad = np.linalg.norm(d, axis=1)
    ring = []
    for a in np.linspace(-np.pi, np.pi, 48):
        sel = np.nonzero(np.abs(np.angle(np.exp(1j * (ang - a)))) < 0.12)[0]; i = sel[np.argmax(rad[sel])]
        out = np.array((np.cos(a), np.sin(a), 0.0))
        ring.append((np.array((*(mid + out[:2] * rad[i]), z)), out, c[i]))
    return ribbon(ring, height, proud, mat)

def pads(body, radius, proud, mat, flat=False):
    """shoulder pads: a shell lifted off the shoulder."""
    out = []
    for q in "LR":
        head = S.BASE["skel"][NAME[f"UpperArm.{q}"], :3]
        t = body.tri; c = t[:, :, :3].mean(1); n = t[:, :, 3:6].mean(1)
        sel = (np.linalg.norm(c - head, axis=1) < radius) & (n[:, 2] > (0.55 if flat else -0.1)) & (c[:, 2] > head[2] - radius * 0.55) & (body.top != "Head") & (body.top != "Neck")
        shell = t[sel].copy()
        shell[:, :, :3] += shell[:, :, 3:6] * proud
        edges = {}
        for i, tr in enumerate(t[sel]):
            for a, b in ((0, 1), (1, 2), (2, 0)):
                edges.setdefault(tuple(sorted((tuple(np.round(tr[a, :3], 3)), tuple(np.round(tr[b, :3], 3))))), []).append((i, a, b))
        out.append((shell, np.full(len(shell), mat)))
        rim = [u[0] for u in edges.values() if len(u) == 1]
        if rim:
            walls = []
            for i, a, b in rim:
                lo, hi = t[sel][i], shell[i]
                walls += [np.stack([lo[a], lo[b], hi[b]]), np.stack([lo[a], hi[b], hi[a]])]
            out.append((np.array(walls), np.full(len(walls), mat)))
    return join(*out)

# ---------- shoes reshape the feet and repaint them with straight edges ----------
def shoes(rows, mat, top_at, width=1.0, length=1.0, height=1.0, toe=1.0, heel=None, sole=None):
    t = rows.reshape(-1, 3, 17).copy(); top = dominant(t)
    for q in "LR":
        pts = t[top == f"Foot.{q}", :, :3].reshape(-1, 3); cx = (pts[:, 0].min() + pts[:, 0].max()) / 2
        heel_y, toe_y, floor = pts[:, 1].max(), pts[:, 1].min(), pts[:, 2].min()
        mine = np.isin(top, (f"Foot.{q}", f"LowerLeg.{q}"))
        v = t[mine]; p = v[..., :3]
        share = np.clip((5.5 - p[..., 2]) / 2.0, 0, 1)                      # fades out above the ankle
        back = heel_y - 1.6; ahead = np.clip((back - p[..., 1]) / max(back - toe_y, 1e-6), 0, 1)
        p[..., 0] = cx + (p[..., 0] - cx) * (1 + share * (width * (1 + (toe - 1) * ahead) - 1))
        p[..., 1] = back + (p[..., 1] - back) * (1 + share * np.where(p[..., 1] < back, length - 1, 0))
        p[..., 2] = floor + (p[..., 2] - floor) * (1 + share * (height - 1))
        t[mine] = v
    legs = np.isin(top, ("Foot.L", "Foot.R", "LowerLeg.L", "LowerLeg.R"))
    cloth = mat[legs & (mat != BOOT)]; cloth = np.bincount(cloth).argmax() if len(cloth) else 5
    # cut the triangles along the lines, so the colours end straight; each keeps its material number in column 16's place
    tri = t[legs].copy(); low = tri[:, :, 2].min()
    floor_line, heel_line = low + 1.4, np.quantile(tri[:, :, 1][tri[:, :, 2] < 4], 0.98) - 2.6
    tri = H.clip(tri, lambda x, z: z - top_at)
    if sole is not None: tri = H.clip(tri, lambda x, z: z - floor_line)
    if heel is not None:                                                       # the heel's edge runs across y: swap x and y to cut it
        tri[:, :, [0, 1]] = tri[:, :, [1, 0]]
        tri = H.clip(tri, lambda y, z: y - heel_line); tri = H.clip(tri, lambda y, z: z - min(top_at, 4.0))
        tri[:, :, [0, 1]] = tri[:, :, [1, 0]]
    c = tri[:, :, :3].mean(1)
    m = np.where(c[:, 2] < top_at, BOOT, cloth)
    if heel is not None: m[(c[:, 2] < min(top_at, 4.0)) & (c[:, 1] > heel_line)] = heel
    if sole is not None: m[c[:, 2] < floor_line] = sole
    return np.concatenate([t[~legs], tri]).reshape(-1, 17), np.concatenate([mat[~legs], m])

# ---------- the versions ----------
FEATURES = {
    "back straps": {"thin cross": lambda b: cross(b, 0.9, DARK), "wide cross": lambda b: cross(b, 1.7, GEAR), "full harness": lambda b: cross(b, 1.3, DARK, over=True)},
    "front pouches": {"two on the belt": lambda b: join(box(b, -2.6, 31.2, 2.4, 2.6, 1.3, GEAR, flap=DARK), box(b, 2.6, 31.2, 2.4, 2.6, 1.3, GEAR, flap=DARK)),
                      "three on the belly": lambda b: join(*[box(b, x, 33.2, 1.9, 2.8, 1.1, VEST, flap=DARK) for x in (-2.3, 0.0, 2.3)]),
                      "chest and hips": lambda b: join(*[box(b, x, 36.6, 2.6, 2.2, 1.2, GEAR, flap=DARK) for x in (-2.8, 2.8)], *[box(b, x, 30.2, 1.8, 2.6, 1.4, DARK) for x in (-4.6, 4.6)])},
    "belt": {"thin dark": lambda b: belt(b, 30.0, 1.0, 0.4, DARK), "wide": lambda b: belt(b, 30.0, 1.8, 0.5, GEAR),
             "two bands": lambda b: join(belt(b, 30.0, 1.0, 0.45, DARK), belt(b, 33.4, 0.8, 0.4, DARK))},
    "shoulder pads": {"small": lambda b: pads(b, 3.0, 0.5, GEAR), "big": lambda b: pads(b, 4.0, 0.9, VEST), "flat patch": lambda b: pads(b, 3.4, 0.35, GEAR, flat=True)},
}
SHOES = {
    "low shoe, dark sole": dict(top_at=4.6, width=0.9, length=1.18, sole=DARK),
    "ankle boot, dark heel": dict(top_at=7.0, width=0.88, length=1.2, height=0.92, heel=DARK),
    "mid boot, broad toe": dict(top_at=10.5, width=1.05, length=1.12, toe=1.2, height=1.08, sole=DARK),
}

# ---------- scoring ----------
def gear_slot(st):
    """a patch of the material map for GEAR, in a corner nothing uses."""
    path = S.G.DATA / "matid.png"; tex = np.array(Image.open(path).convert("RGB")); h, w, _ = tex.shape
    uv = st.rows[:, 6:8]; px = np.stack([(uv[:, 0] * w).astype(int), ((1 - uv[:, 1]) * h).astype(int)], 1)
    for y in range(0, h - 24, 24):
        for x in range(0, w - 24, 24):
            if not ((px[:, 0] >= x - 8) & (px[:, 0] < x + 32) & (px[:, 1] >= y - 8) & (px[:, 1] < y + 32)).any():
                return (x, y), np.array(((x + 12) / w, 1 - (y + 12) / h))
    raise SystemExit("no free corner in the material map")

class Gear:
    def __init__(self):
        OUT.mkdir(exist_ok=True)
        self.st = P.Studio(); self.base_rows = self.st.rows.copy(); self.base_mat = np.load(P.OUT / "mat.npy")
        self.skel = V.setup()[1][0]
        self.at, uv = gear_slot(self.st)
        t = self.base_rows.reshape(-1, 3, 17); c = t[:, :, 6:8].mean(1); self.uv = {GEAR: uv}
        for m in (0, 1, 2, 3, 4, 5, 6):                       # a solid spot of every other material
            tex = np.array(Image.open(S.G.DATA / "matid.png").convert("RGB")); h, w, _ = tex.shape
            def at(u): return tex[np.clip(((1 - u[:, 1]) * h).astype(int), 0, h - 1), np.clip((u[:, 0] * w).astype(int), 0, w - 1), 0]
            good = (at(c) == m) & np.all([at(t[:, i, 6:8] * 0.6 + c * 0.4) == m for i in range(3)], axis=0)
            if good.any(): self.uv[m] = c[np.nonzero(good)[0][0]]

    def make(self, chosen):
        """rows and materials with the chosen version of each feature."""
        rows, mat = self.base_rows, self.base_mat
        if "shoes" in chosen: rows, mat = shoes(rows, mat, **SHOES[chosen["shoes"]])
        body = Body(self.base_rows)
        for f, name in chosen.items():
            if f == "shoes": continue
            t, m = FEATURES[f][name](body)
            rows = np.concatenate([rows, t.reshape(-1, 17)]); mat = np.concatenate([mat, m])
        return rows, mat

    def score(self, chosen):
        rows, mat = self.make(chosen); st = self.st; t = rows.reshape(-1, 3, 17)
        st.D.body({}, (self.skel, t[..., :3], t[..., 3:6], t[..., 8:12], t[..., 12:16], mat.astype(float), np.zeros(len(t))))
        ds, ramps, cuts = st.look(mat, P.TRAIN_K)
        return tuple(st.score(ds, ramps, cuts, k)["pixel"] for k in (P.TRAIN_K, P.TEST_K))

def main():
    g = Gear(); base = g.score({}); log = {"without": base, "tries": {}}
    print(f"without gear: {base[0]:.2f} on the six fitted, {base[1]:.2f} on the two held back")
    best = {}
    for f, versions in list(FEATURES.items()) + [("shoes", SHOES)]:
        for name in versions:
            v = g.score({f: name}); log["tries"].setdefault(f, {})[name] = v
            print(f"  {f:14s} {name:26s} {v[0] - base[0]:+.2f}  held back {v[1] - base[1]:+.2f}")
        best[f] = max(versions, key=lambda n: log["tries"][f][n][0])
    have, value = {}, base[0]
    for f in sorted(best, key=lambda f: -log["tries"][f][best[f]][0]):
        v = g.score(dict(have, **{f: best[f]}))
        if v[0] > value + 0.05: have[f], value = best[f], v[0]; print(f"keep {f}: {best[f]} -> {v[0]:.2f} / {v[1]:.2f}")
        else: print(f"left out {f}: {best[f]} ({v[0]:.2f} / {v[1]:.2f})")
    log.update(best=best, kept=have, together=g.score(have), all_best=g.score(best))
    print("kept together:", np.round(log["together"], 2), " every feature's best:", np.round(log["all_best"], 2))
    (OUT / "scores.json").write_text(json.dumps(log, indent=1))

if __name__ == "__main__":
    main()
