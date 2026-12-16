"""New pieces, registered in the wardrobe's item table (fit/ is not edited). Lengths in game pixels; the body faces -y."""
import numpy as np
import wardrobe_lib as L, steve_art as A, steve_gear as R
import build as Q
import detail as T

@L.item("hood_bag", 7.5)
def hood_bag(b, half=4.2, top=43.0, drop=7.0, depth=1.4, tip=0.45, mouth=True, mat=L.HOOD, edge=0.0, **_):
    """a hood hanging down the back: wide at the neck, rounding off to a soft point, its mouth a dark fold at the top."""
    w = b.world()
    def rays(u, v):
        t = (1 - v) / 2                                              # 0 at the neck, 1 at the tip
        return A.behind(u * half * (1 - (1 - tip) * t ** 2), top - t * drop - 0.8 * (1 - u * u) * t)
    t, m = A.patch(w.torso, rays, depth, mat, flap=L.DARK if mouth else None, inset=0.8, n=7); b.add(t, m)
    if edge:                                                        # a light seam round its lower outline
        w.torso.add(t)
        u = np.linspace(-1, 1, 30); k = 1 - np.abs(u) ** 2
        e = A.behind(u * half * (1 - (1 - tip) * k ** 2) * 0.95, top - drop * k + 0.4)
        t, m = A.strap(w.torso, e, edge, 0.3, L.HOOD, pull=1); b.add(t, m)

@L.item("hood_up", 8.5)
def hood_up(b, thick=0.8, wide=2.4, **_):
    """the hood over the head, the face open."""
    opening = lambda p: np.where(p[:, 1] < -0.6, ((np.abs(p[:, 0]) / wide) ** 4 + (np.abs(p[:, 2] - 46.6) / 2.8) ** 4) ** 0.25 - 1, 1.0)
    b.shell(L.HOOD, ("Head", "Neck"), None, (opening, L.above(42.6)), thick)

@L.item("hood_rim", 7.6)
def hood_rim(b, wide=1.2, thick=0.6, reach=3.6, drop=5.0, span=1.0, **_):
    """the edge of a hood lying on the back: a U from the sides of the neck down between the shoulder blades."""
    w = b.world(); u = np.linspace(-1, 1, 30)
    rays = A.behind(u * reach, 42.8 - drop * (1 - np.abs(u) ** (2 * span)))
    t, m = A.strap(w.torso, rays, wide, thick, L.HOOD, pull=3); b.add(t, m)

@L.item("yoke", 7.4)
def yoke(b, z=39.5, thick=0.3, half=5.4, **_):
    """a band of the hood's colour across the shoulders (a jacket's yoke)."""
    b.shell(L.HOOD, ("Chest", "Clavicle.L", "Clavicle.R"), lambda c, t: c[:, 1] > 0.0, (lambda p: half - np.abs(p[:, 0]), L.above(z)), thick)

Q.GEAR.update({"hood_bag": 10, "hood_rim": 10, "hood_up": 10})

@L.item("collar_ring", 8.6)
def collar_ring(b, mat=L.SHIRT, z=42.6, r=2.3, thick=0.75, y=0.35, **_):
    """a standing collar: a ring round the neck."""
    a = np.linspace(-np.pi, np.pi, 25)
    b.tube(mat, [(r * np.sin(q), y - r * 0.95 * np.cos(q), z + 0.35 * np.cos(q) * -1) for q in a], thick, bone="Neck", sides=8)

@L.item("belt", 6.5)
def belt(b, mat=L.DARK, z=29.8, half=0.7, thick=0.3, **_):
    b.shell(mat, ("Hips", "Spine"), lambda c, t: np.ones(len(c), bool), (L.band(z, half, 2),), thick=thick)

@L.item("toque", 8)
def toque(b, height=5.0, radius=3.3, fwd=0.9, band=2.75, **_):
    """the cook's tall round hat, set forward."""
    L.dome(b, L.HAT, 48.6, 46.8, 48.0, 0.3)
    y = 0.2 - fwd; z = 49.6
    b.tube(L.HAT, [(0, y + 0.3 * fwd, z), (0, y, z + height * 0.42), (0, y - 0.15, z + height * 0.62), (0, y - 0.25, z + height * 0.85), (0, y - 0.3, z + height)],
           (band, band + 0.1, radius, radius * 0.93, radius * 0.5), sides=16)

@L.item("squares", 8.7)
def squares(b, mat=L.TOP, x=1.7, z=35.0, size=1.5, both=True, **_):
    """two small raised squares on the front (the cook's jacket showing by the apron)."""
    w = b.world()
    for s in ((-1, 1) if both else (1,)):
        t, m = A.patch(w.torso, A.on_front(s * x, z, size, size), 0.45, mat, n=4); b.add(t, m)

Q.GEAR.update({"toque": 4})

# ---------------------------------------------------------------- the hood: a small thick-walled bowl behind the neck
def hood(b, yc=6.2, zc=40.0, a=4.1, depth_r=3.4, tilt=50.0, r=1.4, sink=1.6, crest=125.0, flat=1.0, n=40,
         wall_mat=L.HOOD, inner_mat=L.HOOD, hollow_mat=L.HOOD, skin=True, lift=0.0, tall=0.75, **_):
    """an empty hood lying open behind the neck: a round thick wall (an elliptical torus, half width a, half length
    depth_r, tube radius r) in a plane tilted `tilt` degrees down and back from level, around a dark dished hollow, with
    an outer bowl underneath. Rigid: all of it moves with the chest, so it keeps its shape in every pose."""
    t = np.radians(tilt)
    c = np.array((0.0, yc, zc)); X = np.array((1.0, 0.0, 0.0))
    V = np.array((0.0, np.cos(t), -np.sin(t)))                     # towards the far (back) edge
    N = np.array((0.0, np.sin(t), np.cos(t)))                      # out of the bowl: up and back
    src = b.near(c, ("Chest",)).copy()
    back = b.tri[np.isin(R.dominant(b.tri), ("Chest", "LClavicle", "RClavicle"))].reshape(-1, 17)
    back = back[(back[:, 1] > 0.5) & (back[:, 5] > 0)].copy()
    T3 = b.tri[np.isin(R.dominant(b.tri), ("Chest", "LClavicle", "RClavicle", "Neck"))][:, :, :3]
    def under_at(p):
        """how far along N from each point of p (in the hood's plane) the outermost surface lies; nan where there is none."""
        a0, e1, e2 = T3[:, 0], T3[:, 1] - T3[:, 0], T3[:, 2] - T3[:, 0]
        h = np.cross(N, e2); det = (e1 * h).sum(1); ok = np.abs(det) > 1e-9
        a0, e1, e2, h, det = a0[ok], e1[ok], e2[ok], h[ok], det[ok]
        out = np.full(len(p), np.nan)
        for i, o in enumerate(p):
            d = o - a0; u = (d * h).sum(1) / det; q = np.cross(d, e1); v = (q @ N) / det; t = (e2 * q).sum(1) / det
            hit = (u >= -1e-6) & (v >= -1e-6) & (u + v <= 1 + 1e-6) & (t > -4) & (t < 4)
            if hit.any(): out[i] = t[hit].max()
        return out
    # profile across the wall, inside to outside: (share of the ring's radius, extra radius, height, pattern, material)
    hollow = [(0.0, 0.0, -sink, -0.55), (0.55, -r * 0.6, -sink * 0.8, -0.55), (1.0, -r, -0.15 * r, -0.55)]
    wall = [(1.0, -r, -0.15 * r, -0.5), (1.0, -r * 0.9, 0.44 * r, -0.5), (1.0, -r * 0.9, 0.44 * r, -0.4), (1.0, -r * 0.75, 0.66 * r, -0.4),
            (1.0, -r * 0.75, 0.66 * r, 0.5), (1.0, r * 0.9, 0.44 * r, 0.5), (1.0, r * 0.9, 0.44 * r, -0.4), (1.0, r * 0.96, 0.25 * r, -0.4),
            (1.0, r, 0.0, -0.4), (1.0, r * 0.75, -0.7 * r, -0.45)]
    under = [(1.0, r * 0.75, -0.7 * r, -0.2), (0.75, 0.0, -sink - r * 0.6, -0.25), (0.0, 0.0, -sink - r, -0.25)]
    pts, pats, tris, mats = [], [], [], []
    phi = np.linspace(0, 2 * np.pi, n + 1)                          # 0 at the back edge, pi at the neck
    k = [0]
    plane = lambda share, extra: c + np.outer(np.sin(phi) * (share * a + extra), X) + np.outer(np.cos(phi) * (share * depth_r + extra), V)
    base = np.nan_to_num(under_at(plane(1.0, 0.0)), nan=0.0)[:-1]
    base = sum(np.roll(base, i) for i in range(-3, 4)) / 7; base = np.append(base, base[0]) + lift
    rest = base + r * 0.6 * tall                                           # the middle of the tube, above what it lies on
    floor = {}
    for share, extra in ((0.0, 0.0), (0.55, -r * 0.6)):
        floor[share] = np.where(np.isnan(under_at(plane(share, extra))), base - 0.3, under_at(plane(share, extra))) + 0.45
    def strip(p, q, mat):
        pa, pb = p[3], q[3]
        eps = 2e-3 * k[0]; k[0] += 1                                # its own corners: the pattern stays per strip
        ring = []
        for share, extra, h, pat in (p, q):
            height = floor[share] if share in floor and h < -0.3 * r else base + (r * 0.6 + h) * tall
            pos = plane(share, extra) + np.outer(height + eps, N)
            if pat == 0.5: val = np.where(np.cos(phi) > np.cos(np.radians(crest)), 0.5, -0.4)      # the light on the top of the wall, `crest` degrees each side of the back
            else: val = np.full(len(phi), pat)
            ring.append((pos, val))
        return ring
    grids = []
    for profile, mat in ((hollow, hollow_mat), (wall, None), (under, wall_mat)):
        for j in range(len(profile) - 1):
            p, q = profile[j], profile[j + 1]
            if np.allclose(p[:3], q[:3]): continue
            m = mat if mat is not None else (inner_mat if j < 2 else wall_mat)
            grids.append((strip(p, q, m), m))
    centre_line = plane(1.0, 0.0) + np.outer(rest, N)
    for ((P0, v0), (P1, v1)), m in grids:
        nr = np.cross(np.gradient(P0 * 0.5 + P1 * 0.5, axis=0), P1 - P0)
        nr /= np.maximum(np.linalg.norm(nr, axis=1, keepdims=True), 1e-9)
        # outwards: away from the tube's middle on the wall, out of the bowl inside it, into the body underneath
        mid = (P0 + P1) / 2
        ref = mid - centre_line
        hh = (mid - centre_line) @ N
        if m == hollow_mat: ref = np.broadcast_to(N, mid.shape)
        elif hh.mean() < -0.75 * r: ref = -np.broadcast_to(N, mid.shape) + (mid - c) * 0.2
        nr *= np.where((nr * ref).sum(1) < 0, -1.0, 1.0)[:, None]
        nr = nr * (1 - flat) + N * flat
        nr /= np.linalg.norm(nr, axis=1, keepdims=True)
        def vert(P_, val, i):
            row = (back[np.argmin(((back[:, :3] - P_[i]) ** 2).sum(1))] if skin else src).copy(); row[:3] = P_[i]; row[3:6] = nr[i]; pts.append(row[:3].copy()); pats.append(val[i]); return row
        for i in range(len(phi) - 1):
            q0, q1, q2, q3 = vert(P0, v0, i), vert(P1, v1, i), vert(P1, v1, i + 1), vert(P0, v0, i + 1)
            tris += [np.stack([q0, q1, q2]), np.stack([q0, q2, q3])]; mats += [m, m]
    b.add(tris, mats)
    _PAINT[0] = np.array(pts); _PAINT[1] = np.array(pats)

L.ITEMS["hood_collar"] = (7, hood)

_PAINT = [None, None]
def _painted(fallback):
    def fn(p, axes):
        out = fallback(p, axes)
        if _PAINT[0] is None: return out
        d2 = (p ** 2).sum(1)[:, None] + (_PAINT[0] ** 2).sum(1)[None] - 2 * p @ _PAINT[0].T
        j = d2.argmin(1); on = d2[np.arange(len(p)), j] < 2e-4
        out = np.array(out, float); out[on] = _PAINT[1][j[on]]
        return out
    return fn
for _slot in ("hood", "accent"): T.BY_SLOT[_slot] = _painted(T.BY_SLOT[_slot])

