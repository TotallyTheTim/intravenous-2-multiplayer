"""Steve as the game's artwork draws him (bare hands): mask, bare arms, chest rig, belt, holster, pockets.
Three tries of each, added one after the other, scored on his death frames. Colours still come from his sprites.
python fit/steve_art.py    writes out/goon/fit/steve_art/ (the installed model is not touched)"""
import json, pathlib, sys
import numpy as np
sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent))
import score as S, steve as V, steve_paint as P, steve_heads as H, steve_gear as R, steve_head as SH

OUT = V.OUT / "steve_art"
SKIN, HOOD, VEST, SHIRT, DARK, PANTS, BOOT, GEAR = 0, 1, 2, 3, R.DARK, 5, R.BOOT, R.GEAR

def repaint(rows, mat, where, fields, colour):
    """cut the triangles picked by where(top, centres) along the lines, then give each the material colour() says."""
    t = rows.reshape(-1, 3, 17).copy(); top = R.dominant(t); pick = where(top, t[:, :, :3].mean(1))
    tri = t[pick].copy(); tri[:, :, 16] = mat[pick][:, None] * 100 + tri[:, :, 16]        # the old material rides along
    for f in fields: tri = H.clip(tri, f)
    old = np.rint(tri[:, 0, 16]).astype(int) // 100; tri[:, :, 16] %= 100
    new = colour(tri[:, :, :3].mean(1), old, R.dominant(tri))
    return np.concatenate([t[~pick], tri]).reshape(-1, 17), np.concatenate([mat[~pick], new])

def mask(rows, mat, wide, tall, mid):
    """only the eyes show: balaclava over nose and mouth."""
    def shape(x, z): return 1 - ((np.abs(x) / wide) ** 4 + (np.abs(z - mid) / tall) ** 4) ** 0.25
    def colour(c, old, top):
        x, z = c[:, 0], c[:, 2]; m = np.full(len(c), HOOD)
        m[shape(x, z) > -0.14] = DARK; m[shape(x, z) > 0] = SKIN
        m[(shape(x, z) > 0) & ((H.eye(x, z) > 0) | (H.brow(x, z) > 0))] = DARK
        return m
    return repaint(rows, mat, lambda top, c: (top == "Head") & (c[:, 1] < -1.4) & (c[:, 2] > 45.0) & (c[:, 2] < 49.5),
                   [lambda x, z: shape(x, z) + 0.14, shape, H.eye, H.brow], colour)

def refine(rows, mat, where, times=2):
    """split the triangles where(centres) picks in four, so a cut across them follows the surface."""
    for _ in range(times):
        t = rows.reshape(-1, 3, 17).copy(); t[:, :, 16] = mat[:, None] * 100 + t[:, :1, 16]        # the material rides along
        t = SH.finer(t.reshape(-1, 17), where(t[:, :, :3].mean(1))).reshape(-1, 3, 17)
        mat = np.rint(t[:, 0, 16]).astype(int) // 100; t[:, :, 16] %= 100; rows = t.reshape(-1, 17)
    return rows, mat

def arms(rows, mat, strap, sleeve):
    """bare arms and shoulders. strap: how far out the tank top reaches at the top; sleeve: cloth left on the upper arm."""
    def hole(x, z): return np.abs(x) - np.minimum(strap + 0.9 * np.clip(39.5 - z, 0, None), 6.4)
    arm = lambda top: np.char.startswith(top, "UpperArm") | np.char.startswith(top, "ForeArm") | np.char.startswith(top, "Hand")
    def where(top, c): return (arm(top) & (np.abs(c[:, 0]) > 4)) | (np.isin(top, ("Chest", "Clavicle.L", "Clavicle.R", "Spine")) & (c[:, 2] > 33.5))
    def colour(c, old, top):
        high = c[:, 2] > 34.5; out = (hole(c[:, 0], c[:, 2]) > 0) & high
        m = np.where(out | (arm(top) & ~high & (np.abs(c[:, 0]) > 5)), SKIN, np.where(arm(top) & high, DARK, old))
        if sleeve: m[out & (np.abs(c[:, 0]) < sleeve)] = DARK
        return m
    rows, mat = refine(rows, mat, lambda c: (np.abs(c[:, 0]) > 3) & (np.abs(c[:, 0]) < 10) & (c[:, 2] > 31) & (c[:, 2] < 43))
    fields = [hole, lambda x, z: z - 34.5] + ([lambda x, z: np.abs(x) - sleeve] if sleeve else [])
    return repaint(rows, mat, where, fields, colour)

NECKLINE, NECK = 41.8, 2.9

def neckline(rows, mat):
    def colour(c, old, top):
        return np.where((old == SKIN) | (np.abs(c[:, 0]) > 4.5), old, np.where((c[:, 2] >= NECKLINE) & (np.abs(c[:, 0]) < NECK), HOOD, DARK))
    def where(top, c): return np.isin(top, ("Chest", "Neck", "Clavicle.L", "Clavicle.R", "Head")) & (c[:, 2] > 38) & (c[:, 2] < 44.5)
    return repaint(rows, mat, where, [lambda x, z: z - NECKLINE, lambda x, z: np.abs(x) - NECK], colour)

def clothes(rows, mat, rig_top, legs):
    """one cloth per garment: rig below rig_top, tank top above it, one pair of trousers."""
    def colour(c, old, top):
        m = np.where(c[:, 2] >= rig_top, DARK, VEST); m[c[:, 2] < 29.5] = legs
        m[np.char.startswith(top, "UpperLeg") | np.char.startswith(top, "LowerLeg")] = legs
        return np.where((old == SKIN) | (old == BOOT), old, m)
    def where(top, c): return np.isin(top, ("Hips", "Spine", "Chest", "Clavicle.L", "Clavicle.R", "UpperLeg.L", "UpperLeg.R", "LowerLeg.L", "LowerLeg.R"))
    return repaint(rows, mat, where, [lambda x, z: z - rig_top, lambda x, z: z - 29.5], colour)

# ---------- added pieces, wrapped onto whatever is under them ----------
class Surf:
    """triangles to lay things on; hit() finds where rays meet them."""
    def __init__(self, tris): self.tri = tris; self.prep()
    def prep(self):
        t = self.tri; self.a = t[:, 0, :3]; self.e1 = t[:, 1, :3] - self.a; self.e2 = t[:, 2, :3] - self.a
    def add(self, tris): self.tri = np.concatenate([self.tri, tris]); self.prep()
    def hit(self, o, d):
        """first hit of each ray: place, normal towards the ray, the corner whose bones to move with. A miss takes the nearest hit ray's."""
        o = np.asarray(o, float); d = np.broadcast_to(np.asarray(d, float), o.shape)
        P = np.full_like(o, np.nan); N = np.zeros_like(o); C = np.zeros((len(o), 17)); ok = np.zeros(len(o), bool)
        for i, (oo, dd) in enumerate(zip(o, d)):
            h = np.cross(dd, self.e2); det = (self.e1 * h).sum(1); good = np.abs(det) > 1e-9
            f = np.where(good, 1 / np.where(good, det, 1), 0); s_ = oo - self.a; u = f * (s_ * h).sum(1)
            q = np.cross(s_, self.e1); v = f * (q @ dd); t = f * (self.e2 * q).sum(1)
            good &= (u >= -1e-6) & (v >= -1e-6) & (u + v <= 1 + 1e-6) & (t > 0)
            if not good.any(): continue
            k = np.nonzero(good)[0][np.argmin(t[good])]; w = np.array((1 - u[k] - v[k], u[k], v[k]))
            P[i] = oo + dd * t[k]; n = w @ self.tri[k, :, 3:6]; n /= max(np.linalg.norm(n), 1e-9); N[i] = -n if n @ dd > 0 else n
            C[i] = self.tri[k, np.argmax(w)]; ok[i] = True
        if not ok.all():
            have = np.nonzero(ok)[0]
            for i in np.nonzero(~ok)[0]:
                j = have[np.argmin(np.linalg.norm(o[have] - o[i], axis=1))]; P[i], N[i], C[i] = P[j], N[j], C[j]
        return P, N, C, ok

def front(x, z): return np.stack([x, np.full_like(x, -30.0), z], 1), np.array((0.0, 1.0, 0.0))
def behind(x, z): return np.stack([x, np.full_like(x, 30.0), z], 1), np.array((0.0, -1.0, 0.0))
def beside(y, z, side): return np.stack([np.full_like(y, 30.0 * side), y, z], 1), np.array((-float(side), 0.0, 0.0))
def over(x, degrees):
    """rays onto a shoulder, turning from in front (0) over the top (90) to behind (180)."""
    a = np.radians(degrees); out = np.stack([0 * a, -np.cos(a), np.sin(a)], 1)
    return np.array((x, 0.0, 37.0)) + out * 25, -out

def path(*legs):
    """legs of (origins, direction) joined into one list of rays."""
    return np.concatenate([o for o, _ in legs]), np.concatenate([np.broadcast_to(d, o.shape) for o, d in legs])

def tight(p, n, times=8):
    """pull a line taut over what it lies on: points in a dip lift to their neighbours' height, none sinks."""
    p = p.copy()
    for _ in range(times): p[1:-1] += n[1:-1] * np.clip((((p[:-2] + p[2:]) / 2 - p[1:-1]) * n[1:-1]).sum(1), 0, None)[:, None]
    return p

def strap(surf, rays, width, thick, mat, found=None, pull=8):
    if found is None:
        p, n, c, ok = surf.hit(*rays); p, n, c = p[ok], n[ok], c[ok]
    else: p, n, c = found
    for _ in range(3): n[1:-1] = (n[:-2] + n[1:-1] + n[2:]) / 3
    n /= np.linalg.norm(n, axis=1, keepdims=True)
    p = tight(p, n, pull)
    side = np.cross(n, np.gradient(p, axis=0)); side /= np.maximum(np.linalg.norm(side, axis=1, keepdims=True), 1e-9)
    cols = []
    for e in (-0.5, 0.0, 0.5):                                                # each edge and the middle find the surface themselves
        q = p + side * width * e; pe, _, ce, hit = surf.hit(q + n * 2.5, -n)
        far = ~hit | (np.linalg.norm(pe - q, axis=1) > 1.6); pe[far], ce[far] = q[far], c[far]
        pe = tight(pe, n, pull)
        cols.append((pe - n * 0.15, pe + n * thick, ce))
    tris, mats = [], []
    for i in range(len(p) - 1):
        quads = []
        for l, r in ((0, 1), (1, 2)):
            quads.append(([cols[l][1][i], cols[r][1][i], cols[r][1][i + 1], cols[l][1][i + 1]], [cols[l][2][i], cols[r][2][i], cols[r][2][i + 1], cols[l][2][i + 1]]))
        for k in (0, 2):
            quads.append(([cols[k][0][i], cols[k][1][i], cols[k][1][i + 1], cols[k][0][i + 1]], [cols[k][2][i], cols[k][2][i], cols[k][2][i + 1], cols[k][2][i + 1]]))
        t, m = R.solid(quads, (p[i] + p[i + 1]) / 2 - (n[i] + n[i + 1]) * 0.6, None, mat); tris.append(t); mats.append(m)
    return np.concatenate(tris), np.concatenate(mats)

def patch(surf, rays_at, depth, mat, flap=None, inset=0.82, n=6):
    """a pouch wrapped onto the surface. rays_at(u, v) gives rays for u, v in -1..1."""
    g = np.linspace(-1, 1, n); u, v = (a.ravel() for a in np.meshgrid(g, g))
    o, d = rays_at(u, v); base, _, cb, _ = surf.hit(o, d)
    oi, _ = rays_at(u * inset, v * inset); top, _, ct, _ = surf.hit(oi, d)
    deep = top @ d; uu, vv = u * inset, v * inset                             # how far in each point is, along the ray
    basis = np.stack([0 * uu + 1, uu, vv, uu * uu, vv * vv], 1); smooth = basis @ np.linalg.lstsq(basis, deep, rcond=None)[0]
    face = np.minimum(smooth + 0.5 * min(0.0, (deep - smooth).min()) - depth, deep - 0.3)
    low, mid, out = base + d * 0.25, base - d * depth * 0.55, top + d * (face - deep)[:, None]
    ids = np.arange(n * n).reshape(n, n); tris, mats = [], []
    centre = (low.mean(0) + out.mean(0)) / 2
    for j in range(n - 1):
        for i in range(n - 1):
            q = [ids[j, i], ids[j, i + 1], ids[j + 1, i + 1], ids[j + 1, i]]
            t, m = R.solid([([out[k] for k in q], [ct[k] for k in q])], out[q].mean(0) + d * 2.0, None, mat)
            if flap is not None and v[q].mean() > 0.3: m[:] = flap
            tris.append(t); mats.append(m)
    rim = list(ids[0]) + list(ids[1:, -1]) + list(ids[-1, -2::-1]) + list(ids[-2:0:-1, 0])
    for a, b in zip(rim, rim[1:] + rim[:1]):
        walls = [([low[a], low[b], mid[b], mid[a]], [cb[a], cb[b], cb[b], cb[a]]), ([mid[a], mid[b], out[b], out[a]], [cb[a], cb[b], ct[b], ct[a]])]
        t, m = R.solid(walls, centre, None, mat); tris.append(t); mats.append(m)
    return np.concatenate(tris), np.concatenate(mats)

def on_front(x, z, w, h): return lambda u, v: front(x + u * w / 2, z + v * h / 2)

class World:
    """the unmoved body; what is put on the torso becomes part of what the next thing lies on."""
    def __init__(self, rows):
        t = rows.reshape(-1, 3, 17); top = R.dominant(t); self.all = t
        self.torso = Surf(t[np.isin(top, ("Hips", "Spine", "Chest", "Clavicle.L", "Clavicle.R"))])
        self.leg = {q: Surf(t[top == f"UpperLeg.{q}"]) for q in "LR"}
        verts = {q: t[top == f"UpperLeg.{q}", :, :3].reshape(-1, 3) for q in "LR"}
        self.verts = verts
    def mid(self, q, z):
        v = self.verts[q]; v = v[np.abs(v[:, 2] - z) < 0.8]; v = v[np.linalg.norm(v[:, :2] - np.median(v[:, :2], axis=0), axis=1) < 4.0]
        return (v.max(0) + v.min(0)) / 2

def pouches(w, n, width, height, depth, z, mat):
    xs = (np.arange(n) - (n - 1) / 2) * (width + 0.25)
    out = R.join(*[patch(w.torso, on_front(x, z, width, height), depth, mat, flap=DARK) for x in xs]); w.torso.add(out[0])
    return out

def shoulder_straps(w, width, mat, buckle=False):
    out = []
    for x in (-3.0, 3.0):
        xs = lambda k: np.full(k, x)
        rays = path(front(xs(14), np.linspace(34.9, 38.6, 14)), over(x, np.linspace(17, 163, 34)), behind(xs(16), np.linspace(38.6, 33.0, 16)))
        out.append(strap(w.torso, rays, width, 0.35, mat))
    out = R.join(*out); w.torso.add(out[0])
    if buckle: out = R.join(out, *[patch(w.torso, on_front(x, 37.0, width + 0.4, 1.1), 0.35, DARK, n=4) for x in (-3.0, 3.0)])
    return out

def cross(w, width, mat, shoulders=False):
    out = []
    for q in (-1, 1):
        back = behind(np.linspace(q * 4.2, -q * 4.4, 44), np.linspace(38.8, 31.0, 44))
        if shoulders:
            rays = path(behind(np.linspace(-q * 4.4, q * 4.2, 44), np.linspace(31.0, 38.6, 44)), over(q * 4.2, np.linspace(162, 18, 30)),
                        front(np.full(20, q * 4.2), np.linspace(38.4, 31.5, 20)))
        else: rays = back
        out.append(strap(w.torso, rays, width, 0.35, mat)); w.torso.add(out[-1][0])
    return R.join(*out)

def harness(w, width=1.3, thick=0.8, x=3.4):
    """one raised strap per side: up across the back, over the other shoulder and down the chest to the rig."""
    out = []
    for q in (-1, 1):
        rays = path(behind(np.linspace(-q * 4.6, q * x, 40), np.linspace(31.0, 38.6, 40)), over(q * x, np.linspace(162, 18, 34)),
                    front(np.full(20, q * x), np.linspace(38.4, 33.9, 20)))    # down onto the pouches
        out.append(strap(w.torso, rays, width, thick, CROSS, pull=3)); w.torso.add(out[-1][0])
    return R.join(*out, *[patch(w.torso, on_front(q * x, 34.6, width + 0.8, 1.5), 0.45, DARK, n=4) for q in (-1, 1)])          # where they are clipped on

def edged_cross(w, width, edge=0.55):
    """the two back straps with a black line down each side, as the sprites draw them."""
    out = []
    for q in (-1, 1):
        rays = behind(np.linspace(q * 4.6, -q * 4.6, 44), np.linspace(39.6, 31.0, 44))
        under = strap(w.torso, rays, width + 2 * edge, 0.3, EDGE); face = strap(w.torso, rays, width, 0.55, CROSS)
        out += [under, face]; w.torso.add(face[0])
    return R.join(*out)

def ring(surf, centre, z, height, mat, thick=0.35, steps=72):
    """a band round the body or a thigh at height z."""
    a = np.linspace(-np.pi, np.pi, steps); out = np.stack([np.cos(a), np.sin(a), 0 * a], 1)
    mid = np.array((centre[0], centre[1], z)); p, n, c, ok = surf.hit(mid + out * 9.0, -out)
    r = np.linalg.norm(p - mid, axis=1); wide = np.concatenate([r[-9:], r, r[:9]]); usual = np.array([np.median(wide[i:i + 19]) for i in range(steps)])
    good = ok & (np.abs(r - usual) < 0.8)
    r = np.interp(a, a[good], r[good], period=2 * np.pi)
    p = mid + out * r[:, None]; n = np.where(good[:, None], n, out)
    return strap(surf, None, height, thick, mat, found=(p, n, c))

def hug(w, q, z, height, mat, thick=0.4, steps=96):
    """a strap drawn tight round one thigh: it takes the leg's own outline at its top, middle and bottom edge, and at every
    point the same bones as the skin there, so it has no slack standing or walking."""
    t = w.all; mid = w.mid(q, z)[:2]; a = np.linspace(-np.pi, np.pi, steps + 1); out = np.stack([np.cos(a), np.sin(a)], 1); levels = []
    for zz in (z - height / 2, z, z + height / 2):
        d = t[:, :, 2] - zz; tri = t[(d.min(1) < 0) & (d.max(1) > 0)]
        tri = tri[(np.linalg.norm(tri[:, :, :2].mean(1) - mid, axis=1) < 6) & (np.sign(tri[:, :, 0].mean(1)) == np.sign(mid[0]))]
        ends = []                                                           # where each triangle's edges cross this height
        for v in tri:
            cut = [H.blend(v[i], v[j], (zz - v[i, 2]) / (v[j, 2] - v[i, 2])) for i, j in ((0, 1), (1, 2), (2, 0)) if (v[i, 2] - zz) * (v[j, 2] - zz) < 0]
            if len(cut) == 2: ends.append(cut)
        ends = np.array(ends); p1 = ends[:, 0, :2] - mid; e = ends[:, 1, :2] - mid - p1
        radius = np.full(len(a), np.nan); corner = [None] * len(a)
        for i, o in enumerate(out):
            det = o[0] * -e[:, 1] + o[1] * e[:, 0]; ok = np.abs(det) > 1e-9; inv = np.where(ok, 1 / np.where(ok, det, 1), 0)
            r = (-e[:, 1] * p1[:, 0] + e[:, 0] * p1[:, 1]) * inv; s_ = (-o[1] * p1[:, 0] + o[0] * p1[:, 1]) * inv
            ok &= (r > 0) & (s_ >= -1e-6) & (s_ <= 1 + 1e-6)
            if ok.any():
                k = np.nonzero(ok)[0][np.argmin(r[ok])]; radius[i] = r[k]; corner[i] = H.blend(ends[k, 0], ends[k, 1], float(np.clip(s_[k], 0, 1)))
        good = ~np.isnan(radius) & (radius < 1.6 * np.nanmedian(radius)); radius = np.interp(a, a[good], radius[good], period=2 * np.pi)
        for i in np.nonzero(~good)[0]: corner[i] = corner[np.nonzero(good)[0][np.argmin(np.abs(np.angle(np.exp(1j * (a[good] - a[i])))))]]
        def at(extra, zz=zz, radius=radius): return np.concatenate([mid + out * (radius + extra)[:, None], np.full((len(a), 1), zz)], 1)
        levels.append((at(-0.1), at(thick), corner))
    tris, mats = [], []
    for i in range(steps):
        quads = [([levels[l][1][i], levels[l][1][i + 1], levels[l + 1][1][i + 1], levels[l + 1][1][i]], [levels[l][2][i], levels[l][2][i + 1], levels[l + 1][2][i + 1], levels[l + 1][2][i]]) for l in (0, 1)]
        quads += [([levels[l][0][i], levels[l][1][i], levels[l][1][i + 1], levels[l][0][i + 1]], [levels[l][2][i], levels[l][2][i], levels[l][2][i + 1], levels[l][2][i + 1]]) for l in (0, 2)]
        centre = np.array((mid[0], mid[1], z))
        t_, m_ = R.solid(quads[:2], centre, None, mat); tris.append(t_); mats.append(m_)
        for quad, l in zip(quads[2:], (0, 2)):
            t_, m_ = R.solid([quad], np.array((*np.mean(quad[0], 0)[:2], z)), None, mat); tris.append(t_); mats.append(m_)
    return np.concatenate(tris), np.concatenate(mats)

def belt(w, height, buckle, sheath=False):
    out = [ring(w.torso, (0.0, 0.3), 29.6, height, DARK)]; w.torso.add(out[0][0])
    out.append(patch(w.torso, on_front(0.0, 29.6, buckle, height + 0.4), 0.4, GEAR, n=4))
    if sheath: out.append(patch(w.leg["L"], lambda u, v: beside(w.mid("L", 25.5)[1] + u * 0.7, 25.5 + v * 2.5, 1), 1.1, DARK))
    return R.join(*out)

def holster(w, kind):
    leg = w.leg["R"]; band = lambda z, h: hug(w, "R", z, h, DARK)
    face = lambda z, wd, h, d, mat: patch(leg, lambda u, v: front(w.mid("R", z)[0] + u * wd / 2, z + v * h / 2), d, mat)
    side = lambda z, wd, h, d, mat: patch(leg, lambda u, v: beside(w.mid("R", z)[1] + u * wd / 2, z + v * h / 2, -1), d, mat)
    if kind == 0: return R.join(band(24.5, 0.8), band(20.5, 0.8), face(22.5, 2.2, 5.0, 1.0, DARK))
    if kind == 1: return R.join(band(25.0, 1.1), band(20.0, 1.1), side(22.5, 2.6, 6.0, 1.1, DARK))
    return R.join(band(24.0, 1.0), side(22.8, 1.9, 4.4, 0.9, DARK), side(25.8, 1.3, 2.0, 0.8, GEAR))

def pockets(w, kind):
    side = lambda z, wd, h, d, mat: patch(w.leg["L"], lambda u, v: beside(w.mid("L", z)[1] + u * wd / 2, z + v * h / 2, 1), d, mat)
    face = lambda z, wd, h, d, mat: patch(w.leg["L"], lambda u, v: front(w.mid("L", z)[0] + u * wd / 2, z + v * h / 2), d, mat)
    if kind == 0: return side(21.0, 2.6, 3.4, 0.7, PANTS)
    if kind == 1: return R.join(side(21.0, 3.2, 4.6, 0.8, PANTS), side(23.0, 3.3, 0.9, 1.0, DARK))
    return R.join(side(21.0, 2.8, 4.0, 0.7, VEST), face(20.5, 2.4, 3.2, 0.6, VEST))

# ---------- the tries, in the order they are added ----------
EDGE, CROSS = 8, 9                                                             # the back straps and their black edges
SOLE = SHIRT                                             # the shirt's colour slot holds the sole
SHOES = {
    "low shoe": dict(top_at=4.6, width=0.9, length=1.18, sole=SOLE),
    "ankle boot": dict(top_at=7.0, width=0.88, length=1.2, height=0.92, sole=SOLE),
    "mid boot, broad toe": dict(top_at=10.5, width=1.05, length=1.12, toe=1.2, height=1.08, sole=SOLE),
}
PAINT = {
    "mask": {"narrow slit": lambda r, m: mask(r, m, 1.6, 0.62, 47.42), "eye opening": lambda r, m: mask(r, m, 1.78, 0.78, 47.40), "nose bridge showing": lambda r, m: mask(r, m, 1.72, 1.0, 47.2)},
    "bare arms": {"wide tank top": lambda r, m: arms(r, m, 4.6, 0), "narrow straps": lambda r, m: arms(r, m, 3.6, 0), "short sleeve cap": lambda r, m: arms(r, m, 4.4, 9.0)},
    "clothes": {"rig to the chest": lambda r, m: clothes(r, m, 36.0, PANTS), "rig to the ribs": lambda r, m: clothes(r, m, 34.5, PANTS), "high rig": lambda r, m: clothes(r, m, 37.5, PANTS)},
    "shoes": {name: (lambda kw: lambda r, m: R.shoes(r, m, **kw))(kw) for name, kw in SHOES.items()},
}
PIECES = {
    "chest pouches": {"four flat": lambda w: pouches(w, 4, 2.2, 3.4, 0.8, 33.0, GEAR), "four deep, with flaps": lambda w: pouches(w, 4, 2.3, 4.2, 1.2, 32.8, GEAR),
                      "three wide": lambda w: pouches(w, 3, 3.0, 3.8, 1.0, 32.8, GEAR)},
    "shoulder straps": {"thin": lambda w: shoulder_straps(w, 1.0, VEST), "wide": lambda w: shoulder_straps(w, 1.7, VEST), "with buckles": lambda w: shoulder_straps(w, 1.3, GEAR, True)},
    "back cross": {"thin": lambda w: cross(w, 0.9, DARK), "wide": lambda w: cross(w, 1.7, GEAR), "over the shoulders": lambda w: cross(w, 1.3, DARK, True),
                   "wide, edged": lambda w: edged_cross(w, 1.5),
                   "over both shoulders": lambda w: harness(w)},
    "belt": {"thin, small buckle": lambda w: belt(w, 1.0, 1.6), "wide, big buckle": lambda w: belt(w, 1.7, 2.6), "with knife sheath": lambda w: belt(w, 1.2, 2.0, True)},
    "thigh holster": {"two straps, front": lambda w: holster(w, 0), "two straps, side": lambda w: holster(w, 1), "one strap, side": lambda w: holster(w, 2)},
    "cargo pockets": {"small": lambda w: pockets(w, 0), "with flap": lambda w: pockets(w, 1), "two": lambda w: pockets(w, 2)},
}
ORDER = list(PAINT) + list(PIECES)
ARTWORK = {"bare arms": "wide tank top"}       # where the artwork is plain about it, it wins over the score

SKIN_TONES = ((156, 74, 82), (181, 118, 90), (196, 159, 116))         # edge, lit and brightest skin in his sprites

def steady(rows):
    """his vest and back plate were partly tied to the thighs and hips, so they swung out with every step, and unevenly, so
    anything on them crumpled. Above the waist the torso now turns smoothly from spine to chest with height; neck and arm
    shares stay as they were."""
    t = rows.copy(); spine, chest = R.NAME["Spine"], R.NAME["Chest"]
    keep = [R.NAME[n] for n in ("Neck", "Head", "UpperArm.L", "UpperArm.R", "ForeArm.L", "ForeArm.R")]
    how = np.clip((t[:, 2] - 30) / 2.5, 0, 1) * np.clip((7.5 - np.abs(t[:, 0])) / 2.0, 0, 1) * (t[:, 2] < 45)
    for i in np.nonzero(how > 0)[0]:
        w = {}
        for bone, share in zip(t[i, 8:12].astype(int), t[i, 12:16]): w[bone] = w.get(bone, 0) + share
        fixed = {k: v for k, v in w.items() if k in keep}; rest = max(0.0, 1 - sum(fixed.values()))
        up = np.clip((t[i, 2] - 30) / 8, 0, 1); new = {k: v * (1 - how[i]) for k, v in w.items() if k not in keep}
        new[spine] = new.get(spine, 0) + how[i] * rest * (1 - up); new[chest] = new.get(chest, 0) + how[i] * rest * up
        new.update(fixed)
        top = sorted(new.items(), key=lambda kv: -kv[1])[:4]; top += [(0, 0.0)] * (4 - len(top)); total = sum(v for _, v in top)
        t[i, 8:12] = [k for k, _ in top]; t[i, 12:16] = [v / total for _, v in top]
    return t

def pieces(rows):
    """which separate piece of mesh each triangle belongs to (pieces share no corner places)."""
    _, place = np.unique(np.round(rows.reshape(-1, 3, 17)[:, :, :3], 3).reshape(-1, 3), axis=0, return_inverse=True)
    place = place.reshape(-1, 3); above = np.arange(place.max() + 1)
    def find(a):
        while above[a] != a: above[a] = above[above[a]]; a = above[a]
        return a
    for a, b, c in place: above[find(b)] = find(a); above[find(c)] = find(a)
    return np.array([find(a) for a in place[:, 0]])

def strip(rows, mat):
    """take off the old vest (a shell over the torso, with five plates) and wipe its paint from the body underneath."""
    part = pieces(rows); body = np.bincount(part[rows.reshape(-1, 3, 17)[:, :, 2].min(1) < 1.0]).argmax()      # the piece that reaches the floor
    tri = rows.reshape(-1, 3, 17)[part == body]; mat = mat[part == body].copy(); top = R.dominant(tri); c = tri[:, :, :3].mean(1)
    mat[np.isin(top, ("Hips", "Spine", "Chest", "Clavicle.L", "Clavicle.R"))] = DARK                             # the tank top; rig and trousers are painted on it
    face = (top == "Head") & (c[:, 1] < -1.4) & (c[:, 2] > 45.0)
    mat[np.isin(top, ("Neck", "Head")) & ~face] = HOOD
    return tri.reshape(-1, 17), mat

class Art(R.Gear):
    def __init__(self):
        super().__init__(); look = self.st.look
        rows, self.base_mat = strip(self.base_rows, self.base_mat)
        self.base_rows = steady(rows)
        def tanned(mat, keys):
            ds, ramps, cuts = look(mat, keys); ramps[SKIN, 2:] = SKIN_TONES
            boot = ramps[BOOT]; grey = boot @ S.LUMA
            ramps[SOLE] = (boot * 0.85 + grey[:, None] * 0.15) * 0.68; cuts[SOLE] = cuts[BOOT]     # muted, darker brown
            return ds, ramps, cuts
        self.st.look = tanned
    def make(self, chosen):
        rows, mat = self.base_rows, np.where(self.base_mat == SHIRT, PANTS, self.base_mat)    # SHIRT's slot is the sole now
        for f in PAINT:
            if f in chosen: rows, mat = PAINT[f][chosen[f]](rows, mat)
        rows, mat = neckline(rows, mat)
        world = World(self.base_rows)
        for f in PIECES:
            if f in chosen:
                t, m = PIECES[f][chosen[f]](world)
                rows = np.concatenate([rows, t.reshape(-1, 17)]); mat = np.concatenate([mat, m])
        return rows, mat

def main():
    OUT.mkdir(exist_ok=True); g = Art(); have = {}; base = now = g.score({})
    log = {"without": base, "steps": {}}
    print(f"start: {base[0]:.2f} fitted, {base[1]:.2f} held back")
    for f in ORDER:
        tries = {name: g.score(dict(have, **{f: name})) for name in (PAINT.get(f) or PIECES[f])}
        have[f] = ARTWORK.get(f) or max(tries, key=lambda n: tries[n][0])
        log["steps"][f] = dict(before=now, tries=tries, chosen=have[f])
        print(f"{f:16s}" + " | ".join(f"{n} {v[0] - now[0]:+.2f}/{v[1] - now[1]:+.2f}" for n, v in tries.items()) + f"   -> {have[f]}")
        now = tries[have[f]]
    log.update(chosen=have, together=now); print(f"end: {now[0]:.2f} fitted, {now[1]:.2f} held back")
    (OUT / "scores.json").write_text(json.dumps(log, indent=1))

if __name__ == "__main__":
    main()
