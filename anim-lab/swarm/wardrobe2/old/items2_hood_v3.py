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

# ---------------------------------------------------------------- the real hood (replaces the flat U strap "hood_collar")
def _spline(u, us, vs):
    """smooth (Catmull-Rom) curve through vs at us."""
    us = np.asarray(us, float); vs = np.asarray(vs, float)
    m = np.gradient(vs, us, axis=0)
    i = np.clip(np.searchsorted(us, u, side="right") - 1, 0, len(us) - 2)
    h = (us[i + 1] - us[i])[..., None]; t = ((u - us[i]) / h[..., 0])[..., None]
    return ((2 * t**3 - 3 * t**2 + 1) * vs[i] + (t**3 - 2 * t**2 + t) * h * m[i] + (-2 * t**3 + 3 * t**2) * vs[i + 1] + (t**3 - t**2) * h * m[i + 1])

def hood(b, wide=3.5, low=37.12, back=0.03, lip=1.6, vol=1.37, inner=0.41, lipw=0.31, front=-0.51, neck=2.3, stand=0.63, crest=0.36, shade=-0.43, slouch=0.59, flat=0.75, n=36,
         lip_mat=L.HOOD, bag_mat=L.ACCENT, in_mat=L.DARK, **_):
    """a hood lying down: a neck edge, a shaded mouth, the folded bag and a rolled lip that runs from the front of one
    shoulder, down the back, to the other. wide/low: the lip's half width and lowest height; back: pushed out behind;
    lip/vol: how high the roll and the bag stand off the body; inner/lipw: the shares of the mouth and of the lip."""
    w = b.world(); s = np.linspace(-1, 1, n + 1); u = np.abs(s); side = np.sign(s)[:, None]
    # outer edge of the lip: control points from the middle of the back (u 0) to the front of the neck (u 1)
    P = _spline(u, (0, 0.28, 0.55, 0.76, 0.9, 1.0),
                [(0, 4.3 + back, low), (0.55 * wide, 4.0 + back, low + 0.7), (0.93 * wide, 3.0 + 0.6 * back, low + 2.6),
                 (wide, 1.3, 41.0), (0.82 * wide, 0.0, 42.2), (0.58 * wide, front, 42.8)])
    N = _spline(u, (0, 0.35, 0.7, 1.0), [(0, 2.7, 42.8), (neck * 0.8, 2.1, 42.9), (neck, 0.5, 42.9), (neck * 0.85, front + 0.2, 42.7)])
    P[:, 0] *= side[:, 0]; N[:, 0] *= side[:, 0]
    a, c = 1 - lipw, inner                      # t across: 0 neck edge .. c mouth .. a lip .. 1 outer edge
    ts  = [0.0,  c * 0.5, c,   c + (a - c) * 0.3, c + (a - c) * 0.7, a,          a + lipw * 0.25, a + lipw * 0.65, 1.0]
    hs  = [0.15, 0.2,     0.3, vol * 0.85,        vol,               vol * 0.55, lip,             lip,             0.35]
    mats = [in_mat, in_mat, bag_mat, bag_mat, bag_mat, lip_mat, lip_mat, lip_mat]
    C = np.array((0.0, 0.0, 36.5))
    flat = np.stack([N + (P - N) * t for t in ts], 1)                     # (n+1, rows, 3)
    rows, cols = flat.shape[0], flat.shape[1]
    d = flat - C; d /= np.linalg.norm(d, axis=2, keepdims=True)
    hit, _, _, ok = w.torso.hit(C + d.reshape(-1, 3) * 30, -d.reshape(-1, 3))
    rad = np.where(ok, np.linalg.norm(hit - C, axis=1), 0.0).reshape(rows, cols)
    want = np.linalg.norm(flat - C, axis=2)
    taper = np.clip((1 - u) / 0.25, 0.35, 1.0)[:, None]                   # the roll thins towards its front ends
    # the bag's slack: most of it in the middle, hanging down towards the lip, with a soft crease down the centre seam
    tt = np.array(ts)[None]
    fat = 1 + slouch * np.clip(1 - u[:, None] ** 2, 0, 1) ** 1.5 * np.clip((tt - inner * 0.6) / (a - inner * 0.6), 0, 1) * (tt < a)
    fat += 0.6 * slouch * np.clip(1 - u[:, None] ** 2, 0, 1) * (tt >= a) * (tt < 1)     # the rolled hem rides on the slack
    fat *= 1 - 0.1 * np.exp(-(u[:, None] / 0.09) ** 2) * ((tt > inner) & (tt < a))
    r = np.where(ok.reshape(rows, cols), rad + np.array(hs)[None] * taper * fat, want)
    for _ in range(2): r[1:-1] = (r[:-2] + 2 * r[1:-1] + r[2:]) / 4       # one smooth piece, not every bump of the carrier
    r = np.maximum(r, rad + 0.15)
    V = C + d * r[..., None]
    # the folded bag stands out behind the back (seen from above on a standing man; lying, it only rises)
    tt = np.array(ts)[None]; V[..., 1] += stand * np.clip(1 - u[:, None] ** 2, 0, 1) * np.clip(tt / a, 0, 1)
    base = C + d * np.where(ok.reshape(rows, cols), rad - 0.2, want - 1.2)[..., None]
    nu = np.gradient(V, axis=0); nv = np.gradient(V, axis=1); nrm = np.cross(nu, nv)
    nrm /= np.maximum(np.linalg.norm(nrm, axis=2, keepdims=True), 1e-9)
    flip = np.sign((nrm * d).sum(2, keepdims=True).mean()); nrm *= flip if flip else 1
    # lit nearly as one flat surface: the painted pattern, not the turn of the lip, says where it is light (else one side of
    # the hem goes dark and the arc reads slanted)
    nrm = nrm * (1 - flat) + np.array((0.0, 1.0, 0.45)) / 1.097 * flat
    nrm /= np.maximum(np.linalg.norm(nrm, axis=2, keepdims=True), 1e-9)
    skin = b.tri[np.isin(R.dominant(b.tri), ("Chest", "Clavicle.L", "Clavicle.R"))].reshape(-1, 17)     # what it moves with
    near = [[skin[np.argmin(((skin[:, :3] - V[i, j]) ** 2).sum(1))] for j in range(cols)] for i in range(rows)]
    def vert(pos, nv_, src):
        row = src.copy(); row[:3] = pos; row[3:6] = nv_; return row
    def quad(ps, ns, srcs):
        v = [vert(p, q, s_) for p, q, s_ in zip(ps, ns, srcs)]
        return [np.stack([v[0], v[1], v[2]]), np.stack([v[0], v[2], v[3]])]
    tris, ms = [], []
    for i in range(rows - 1):
        for j in range(cols - 1):
            ix = ((i, j), (i + 1, j), (i + 1, j + 1), (i, j + 1))
            t = quad([V[k] for k in ix], [nrm[k] for k in ix], [near[k[0]][k[1]] for k in ix]); tris += t; ms += [mats[j]] * 2
    def wall(edge, mat, out):                                             # closes an edge down to the body
        for (i, j), (k, l) in zip(edge, edge[1:]):
            face = np.cross(V[k, l] - V[i, j], base[i, j] - V[i, j]); face /= max(np.linalg.norm(face), 1e-9)
            if face @ out(i, j) < 0: face = -face
            t = quad([V[i, j], V[k, l], base[k, l], base[i, j]], [face] * 4, [near[i][j], near[k][l], near[k][l], near[i][j]]); tris.extend(t); ms.extend([mat] * 2)
    wall([(i, cols - 1) for i in range(rows)], lip_mat, lambda i, j: V[i, j] - V[i, 0])
    wall([(i, 0) for i in range(rows)], in_mat, lambda i, j: V[i, j] - V[i, -1])
    for i in (0, rows - 1):
        wall([(i, j) for j in range(cols)], lip_mat, lambda i, j: V[i, j] - V[rows // 2, j])
    b.add(tris, ms)
    pat = np.array([0.0, -0.1, shade, 0.0, shade * 0.6, crest, crest, crest, crest * 0.3])     # by row, neck edge to outer edge
    _PAINT[0] = V.reshape(-1, 3).copy(); _PAINT[1] = np.tile(pat, rows)

_PAINT = [None, None]
def _painted(fallback):
    def fn(p, axes):
        out = fallback(p, axes)
        if _PAINT[0] is None: return out
        d2 = (p ** 2).sum(1)[:, None] + (_PAINT[0] ** 2).sum(1)[None] - 2 * p @ _PAINT[0].T
        j = d2.argmin(1); on = d2[np.arange(len(p)), j] < 0.02
        out = np.array(out, float); out[on] = _PAINT[1][j[on]]
        return out
    return fn
for _slot in ("hood", "accent"): T.BY_SLOT[_slot] = _painted(T.BY_SLOT[_slot])

L.ITEMS["hood_collar"] = (7, hood)
