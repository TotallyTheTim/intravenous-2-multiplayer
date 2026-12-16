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

# ---------------------------------------------------------------- the hood, down: a soft roll round the neck and a short flap
def hoodie(b, fat=1.0, neck=1.0, back=3.6, high=42.6, half=3.8, drop=6.0, thick=0.9, flat=0.6,
           lit=0.5, side=-0.05, shade=-0.5, cloth=-0.15, rigid=False, **_):
    """a hoodie's hood lying down, after the reference photo: a thick soft roll (a neck pillow) round the back and sides
    of the neck, resting on the shoulders and thinning towards the collarbones, and below it a flat folded flap on the
    upper back, ending in a blunt soft point at shoulder blade height, with a centre seam."""
    keep = b.tri[np.isin(R.dominant(b.tri), ("Chest", "LClavicle", "RClavicle", "Neck"))]
    T3 = keep[:, :, :3]
    body = keep.reshape(-1, 17); body = body[np.isin(R.dominant(keep).repeat(3), ("Chest", "LClavicle", "RClavicle"))].copy()

    def under(o, d):
        """how far along d from o the outermost surface lies; None where there is none."""
        a0, e1, e2 = T3[:, 0], T3[:, 1] - T3[:, 0], T3[:, 2] - T3[:, 0]
        h = np.cross(d, e2); det = (e1 * h).sum(1); ok = np.abs(det) > 1e-9
        a0, e1, e2, h, det = a0[ok], e1[ok], e2[ok], h[ok], det[ok]
        q0 = o - a0; u = (q0 * h).sum(1) / det; q = np.cross(q0, e1); v = (q @ d) / det; t = (e2 * q).sum(1) / det
        hit = (u >= -1e-6) & (v >= -1e-6) & (u + v <= 1 + 1e-6) & (np.abs(t) < 3.5)
        return t[hit].max() if hit.any() else None

    pts, pats, tris = [], [], []
    count = [0]
    def strip(P0, P1, N0, N1, pat):
        """a band between two rows of points, of one flat shade."""
        eps = 3e-4 * count[0]; count[0] += 1
        def vert(p, n):
            row = body[np.argmin(((body[:, :3] - (np.array((0.0, 3.0, 40.0)) if rigid else p)) ** 2).sum(1))].copy()
            p = p + eps * n; row[:3] = p; row[3:6] = n
            pts.append(row[:3].copy()); pats.append(pat); return row
        for i in range(len(P0) - 1):
            q0, q1, q2, q3 = vert(P0[i], N0[i]), vert(P1[i], N1[i]), vert(P1[i + 1], N1[i + 1]), vert(P0[i + 1], N0[i + 1])
            tris.extend([np.stack([q0, q1, q2]), np.stack([q0, q2, q3])])
    unit = lambda v: v / np.maximum(np.linalg.norm(v, axis=-1, keepdims=True), 1e-9)
    N_up = np.array((0.0, 0.6, 0.8))

    # the roll: from the middle of the back round to the front, mirrored. (point, outward, radius)
    right = [((0.0, back, high), (0.0, 0.7, 0.7), 1.45), ((2.3 * neck, back - 0.6, high + 0.3), (0.2, 0.6, 0.75), 1.4),
             ((3.2 * neck, 0.9, high + 0.8), (0.4, 0.2, 0.9), 1.1), ((2.7 * neck, -1.3, high + 0.3), (0.25, -0.45, 0.85), 0.75),
             ((1.3, -2.7, high - 1.4), (0.05, -0.85, 0.55), 0.4)]
    ctrl = [(np.array(p) * (-1, 1, 1), np.array(d) * (-1, 1, 1), r) for p, d, r in right[:0:-1]] + [(np.array(p), np.array(d), r) for p, d, r in right]
    P_ = np.array([c[0] for c in ctrl]); D_ = np.array([c[1] for c in ctrl]); R_ = np.array([c[2] for c in ctrl]) * fat
    n = 41
    def curve(A):
        k = np.linspace(0, len(A) - 1, n); i = np.minimum(k.astype(int), len(A) - 2); t = (k - i)
        t = t[:, None] if A.ndim == 2 else t
        p0, p1, p2, p3 = A[np.maximum(i - 1, 0)], A[i], A[i + 1], A[np.minimum(i + 2, len(A) - 1)]
        return 0.5 * (2 * p1 + (p2 - p0) * t + (2 * p0 - 5 * p1 + 4 * p2 - p3) * t ** 2 + (3 * p1 - p0 - 3 * p2 + p3) * t ** 3)
    C, D, rad = curve(P_), unit(curve(D_)), curve(R_)
    lift = np.array([under(c, d) for c, d in zip(C, D)], float)
    lift = np.nan_to_num(lift, nan=-0.3)
    pad = np.pad(lift, 3, mode="edge"); lift = np.convolve(pad, np.ones(7) / 7, "valid")
    C = C + D * (lift + rad * 0.55)[:, None]
    tang = unit(np.gradient(C, axis=0))
    D = unit(D - tang * (D * tang).sum(1)[:, None])
    Sd = unit(np.cross(tang, D))
    axis_in = np.array((0.0, 0.0, 45.0)) - C                       # which side of the tube faces the neck
    Sd *= np.where((Sd * axis_in).sum(1) > 0, -1.0, 1.0)[:, None]  # +S: away from the neck
    bands = [(-180, -110, shade), (-110, -45, shade), (-45, -15, side), (-15, 25, lit), (25, 65, lit), (65, 105, cloth + 0.2), (105, 140, cloth), (140, 180, cloth)]
    for lo, hi, pat in bands:
        rows, nrms = [], []
        for th in (np.radians(lo), np.radians(hi)):
            nr = np.cos(th) * D + np.sin(th) * Sd
            rows.append(C + nr * rad[:, None]); nrms.append(unit(nr * (1 - flat) + N_up * flat))
        for i0, i1, dim in ((0, 9, 0.35), (9, 13, 0.15), (13, 27, 0.0), (27, 31, 0.15), (31, n - 1, 0.35)):
            strip(rows[0][i0:i1 + 1], rows[1][i0:i1 + 1], nrms[0][i0:i1 + 1], nrms[1][i0:i1 + 1], pat - dim if pat > 0 else pat)

    # the flap: it lies on the back under the roll
    us = np.array((-1.0, -0.86, -0.55, -0.25, -0.09, 0.09, 0.25, 0.55, 0.86, 1.0)); vs = np.linspace(0, 1, 13)
    G = np.zeros((len(vs), len(us), 3)); Y = np.zeros((len(vs), len(us)))
    for j, v in enumerate(vs):
        w = half * max(1 - v ** 2.2, 0.0) ** 0.6 + 0.35
        for i, u in enumerate(us):
            x, z = u * w, high + 0.4 - drop * v - 0.6 * (1 - u * u) * v ** 2
            t = under(np.array((x, 3.0, z)), np.array((0.0, 1.0, 0.0)))
            Y[j, i] = 3.0 + (t if t is not None else 1.5)
            G[j, i] = (x, 0.0, z)
    Y = np.maximum(Y, (np.roll(Y, 1, 0) + np.roll(Y, -1, 0) + Y) / 3); Y[0] = Y[1]; Y[-1] = Y[-2]
    bulge = thick * (0.45 + 0.55 * (1 - us ** 2))[None] * (1 - 0.5 * vs)[:, None]
    bulge[:, [0, -1]] = 0.15; bulge[-1] = 0.15
    bulge[2:-1, 4:6] -= 0.35                                       # the centre seam is a groove
    G[:, :, 1] = Y + 0.25 + bulge
    mid = C[n // 2]                                                # the top rows run up into the roll
    for j, k in ((0, 0.9), (1, 0.55), (2, 0.2)):
        G[j, :, 1] += (mid[1] - G[j, :, 1]) * k * (1 - 0.4 * us ** 2)
        G[j, :, 2] += (mid[2] - 0.2 - G[j, :, 2]) * k * (1 - 0.4 * us ** 2)
    nrm = unit(np.cross(np.gradient(G, axis=1), np.gradient(G, axis=0)))
    nrm *= np.where(nrm[..., 1] < 0, -1.0, 1.0)[..., None]
    nrm = unit(nrm * (1 - flat) + np.array((0.0, 0.8, 0.6)) * flat)
    for j in range(len(vs) - 1):
        for i in range(len(us) - 1):
            v, u = vs[j], (us[i] + us[i + 1]) / 2
            if abs(u) > 0.7 or j >= len(vs) - 2: pat = shade                         # the edge: its shadow on the back
            elif v < 0.17: pat = cloth                                               # runs on from the roll
            elif abs(u) < 0.1: pat = shade * 0.75                                    # the centre seam
            elif v < 0.62 and abs(u) < 0.6: pat = cloth + 0.2                        # the fold that catches the light
            else: pat = cloth
            strip(G[j, i:i + 2], G[j + 1, i:i + 2], nrm[j, i:i + 2], nrm[j + 1, i:i + 2], pat)
    for edge in (G[:, 0], G[:, -1], G[-1]):                                          # close it to the body
        low = edge - (0.0, 0.6, 0.0)
        strip(edge, low, np.tile(N_up, (len(edge), 1)), np.tile(N_up, (len(edge), 1)), shade)
    b.add(tris, [L.HOOD] * len(tris))
    _PAINT[0] = np.array(pts); _PAINT[1] = np.array(pats)

L.ITEMS["hood_collar"] = (7, hoodie)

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

