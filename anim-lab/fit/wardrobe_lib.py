"""Clothes as real 3D pieces on one body (Steve's, old vest stripped), one function per item.

A look is a list of item names. Every item either raises a shell off the surface under it (with side walls, so it has a
real edge) or lays a solid piece tight against it. Rows are model.bin corners (17 numbers); column 16 holds the material
slot while dressing. All lengths are game pixels; the body faces -y, +x is its left, z is up (crown 51).
Item options ending up in VARIANTS are chosen by wardrobe_fit.py, once per item for all its wearers."""
import sys, pathlib
import numpy as np
sys.dont_write_bytecode = True
sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent))
import steve_art as A, steve_gear as R, steve_heads as H, steve_head as SH, body as B

SKIN, HAIR, HAT, TOP, DARK, LEGS, BOOT, SOLE, PANEL, SHIRT, VEST, GLOVE, CUFF, ACCENT, TRIM, HOOD = range(16)
SLOT = "skin hair hat top dark legs boot sole panel shirt vest glove cuff accent trim hood".split()

# ---------- cutting and raising ----------
def clip(tri, field):
    """split every triangle the surface field(points) = 0 runs through, so a garment can end on it."""
    f = field(tri[:, :, :3].reshape(-1, 3)).reshape(-1, 3); inside = f >= 0; mixed = inside.any(1) & ~inside.all(1)
    if not mixed.any(): return tri
    out = []
    for t, v in zip(tri[mixed], f[mixed]):
        lone = int(np.argmax((v >= 0) != ((v >= 0).sum() == 2)))
        i, j, k = lone, (lone + 1) % 3, (lone + 2) % 3
        def cross(a, b): return H.blend(t[a], t[b], v[a] / (v[a] - v[b])) if (v[a] >= 0) else H.blend(t[b], t[a], v[b] / (v[b] - v[a]))
        p, q = cross(i, j), cross(i, k)
        out += [np.stack([t[i], p, q]), np.stack([p, t[j], t[k]]), np.stack([p, t[k], q])]
    return np.concatenate([tri[~mixed], np.array(out)])

class Body:
    """the mesh being dressed."""
    def __init__(self, rows):
        self.tri = rows.reshape(-1, 3, 17).copy(); self.tri[:, :, 16] = SKIN

    def rows(self):
        return self.tri.reshape(-1, 17).copy(), self.tri[:, 0, 16].astype(int).copy()

    def add(self, tris, mats):
        t = np.asarray(tris, float).reshape(-1, 3, 17).copy(); t[:, :, 16] = np.asarray(mats)[:, None]
        self.tri = np.concatenate([self.tri, t])

    def shell(self, mat, bones, where=None, fields=(), thick=0.25, walls=True):
        """the part of the surface on these bones where all fields are >= 0 (and where(centres, bone) holds),
        coloured mat and lifted thick off what is under it."""
        top = R.dominant(self.tri); cand = np.isin(top, bones)
        sub, rest = self.tri[cand], self.tri[~cand]
        for f in fields: sub = clip(sub, f)
        tri = np.concatenate([rest, sub]); n_rest = len(rest)
        c = sub[:, :, :3].mean(1); pick = np.ones(len(sub), bool)
        for f in fields: pick &= f(c) >= 0
        if where is not None: pick &= where(c, R.dominant(sub))
        index = n_rest + np.nonzero(pick)[0]
        if not len(index): self.tri = tri; return
        tri[index, :, 16] = mat
        if thick:
            pos = tri[:, :, :3].reshape(-1, 3); _, inv = np.unique(np.round(pos, 3), axis=0, return_inverse=True); inv = inv.ravel()
            nsum = np.zeros((inv.max() + 1, 3)); np.add.at(nsum, inv, tri[:, :, 3:6].reshape(-1, 3))
            nsum /= np.maximum(np.linalg.norm(nsum, axis=1, keepdims=True), 1e-9); normal = nsum[inv].reshape(-1, 3, 3)
            old = tri[index].copy(); corner = inv.reshape(-1, 3)[index]
            tri[index, :, :3] += normal[index] * thick
            if walls:
                edges = {}
                for i, cn in enumerate(corner):
                    for a, b in ((0, 1), (1, 2), (2, 0)):
                        key = (min(cn[a], cn[b]), max(cn[a], cn[b]))
                        if key[0] != key[1]: edges.setdefault(key, []).append((i, a, b))
                extra = []
                for use in edges.values():
                    if len(use) != 1: continue
                    i, a, b = use[0]; lo, hi = old[i], tri[index[i]]
                    quad = [lo[a, :3], lo[b, :3], hi[b, :3], hi[a, :3]]
                    if np.linalg.norm(quad[0] - quad[1]) < 1e-4: continue
                    t, _ = R.solid([(quad, [lo[a], lo[b], hi[b], hi[a]])], old[i, :, :3].mean(0), None, mat)
                    t[:, :, 16] = mat; extra.append(t)
                if extra: tri = np.concatenate([tri] + extra)
        self.tri = tri

    # ----- solid pieces -----
    def near(self, p, bones=None):
        """the corner of the surface nearest p: what a piece there moves with."""
        t = self.tri if bones is None else self.tri[np.isin(R.dominant(self.tri), bones)]
        v = t.reshape(-1, 17); return v[np.argmin(((v[:, :3] - p) ** 2).sum(1))]

    def block(self, mat, centre, size, turn=0.0, bone="Head", taper=1.0):
        """a box, turned about the vertical, its far end (towards -y) narrowed by taper."""
        centre = np.array(centre, float); sx, sy, sz = (s / 2 for s in size); c, s = np.cos(turn), np.sin(turn)
        src = self.near(centre, (bone,))
        def at(i, j, k):
            w = taper if j < 0 else 1.0; x, y = i * sx * w, j * sy
            return centre + (c * x - s * y, s * x + c * y, k * sz)
        faces = [[(i, -1, -1), (i, 1, -1), (i, 1, 1), (i, -1, 1)] for i in (-1, 1)] + [[(-1, j, -1), (1, j, -1), (1, j, 1), (-1, j, 1)] for j in (-1, 1)] \
              + [[(-1, -1, k), (1, -1, k), (1, 1, k), (-1, 1, k)] for k in (-1, 1)]
        t, m = R.solid([([at(*v) for v in f], [src] * 4) for f in faces], centre, src, mat); self.add(t, m)

    def tube(self, mat, path, radius, bone="Head", sides=8):
        """a round strip along the points of path; radius: one number or one per point."""
        path = np.array(path, float); r = np.broadcast_to(radius, len(path)); src = self.near(path[0], (bone,))
        rings = []
        for i, p in enumerate(path):
            d = path[min(i + 1, len(path) - 1)] - path[max(i - 1, 0)]; d /= max(np.linalg.norm(d), 1e-9)
            u = np.cross(d, (0.3, 0.9, 0.2)); u /= np.linalg.norm(u); v = np.cross(d, u)
            rings.append([p + (np.cos(a) * u + np.sin(a) * v) * r[i] for a in np.linspace(0, 2 * np.pi, sides, endpoint=False)])
        for i in range(len(path) - 1):
            quads = [([rings[i][k], rings[i][(k + 1) % sides], rings[i + 1][(k + 1) % sides], rings[i + 1][k]], [src] * 4) for k in range(sides)]
            t, m = R.solid(quads, (path[i] + path[i + 1]) / 2, src, mat); self.add(t, m)
        for i, j in ((0, 1), (len(path) - 1, len(path) - 2)):
            for k in range(1, sides - 1):
                q = [rings[i][0], rings[i][k], rings[i][k + 1], rings[i][k + 1]]
                t, m = R.solid([(q, [src] * 4)], path[j], src, mat); self.add(t, m)

    def ball(self, mat, centre, radius, bone="Head"):
        c = np.array(centre, float)
        self.tube(mat, [c + (0, 0, radius * z) for z in (-0.95, -0.6, 0, 0.6, 0.95)], [radius * w for w in (0.35, 0.8, 1.0, 0.8, 0.35)], bone)

    def world(self):
        """the dressed surface, for the gear that is wrapped onto it (pouches, straps)."""
        return A.World(self.tri.reshape(-1, 17))

# ---------- where things are ----------
TORSO = ("Hips", "Spine", "Chest", "Clavicle.L", "Clavicle.R")
ARMS = ("UpperArm.L", "UpperArm.R", "ForeArm.L", "ForeArm.R")
UPPER = TORSO + ARMS + ("Neck", "Head")
HANDS = ("Hand.L", "Hand.R")
LEGB = ("UpperLeg.L", "UpperLeg.R", "LowerLeg.L", "LowerLeg.R")
def arm_u(p):
    """how far along the arm: 0 shoulder, 8.5 elbow, 16 wrist (negative on the torso side of the shoulder)."""
    return (np.abs(p[:, 0]) - 7.7) * 0.55 + (40.3 - p[:, 2]) * 0.835
def sleeves(to):
    """a top ends at `to` along the arm; the torso is not cut by it."""
    return lambda p: np.where(np.abs(p[:, 0]) > 6.0, to - arm_u(p), 1.0)
def above(z): return lambda p: p[:, 2] - z
def below(z): return lambda p: z - p[:, 2]
def neckhole(z, wide):
    return lambda p: np.maximum.reduce([z + 0.12 * p[:, 0] ** 2 + np.maximum(p[:, 1], 0) * 0.9 - p[:, 2], np.abs(p[:, 0]) - wide, 36 - p[:, 2]])
def front_gap(low, high):
    """open at the front: half-width low at the waist, high at the collar."""
    def f(p):
        half = np.interp(p[:, 2], (29.0, 36.0, 42.0), (low, (low + high) / 2, high))
        return np.maximum(np.abs(p[:, 0]) - half, (p[:, 1] + 0.3) * 2)
    return f
def v_neck(bottom, wide):
    """positive outside a V that opens from height `bottom` to half-width wide at the collar."""
    return lambda p: np.maximum.reduce([np.abs(p[:, 0]) - (p[:, 2] - bottom) * wide / (42.5 - bottom), (p[:, 1] + 0.3) * 2, bottom - 1.5 - p[:, 2]])
def band(centre, half, axis=0):
    """positive within half of centre along one axis."""
    return lambda p: half - np.abs(p[:, axis] - centre)

# ---------- the items ----------
ITEMS = {}
def item(name, layer):
    """layer: the order things go on."""
    def reg(fn): ITEMS[name] = (layer, fn); return fn
    return reg

# feet (first: the foot shapes are remade, everything on them is still bare)
def shoe(b, top_at, width, length, height=1.0, toe=1.0):
    rows, mat = b.rows()
    rows, mat = R.shoes(rows, mat, top_at=top_at, width=width, length=length, height=height, toe=toe, sole=SOLE)
    b.tri = rows.reshape(-1, 3, 17); b.tri[:, :, 16] = mat[:, None]
@item("boots", 0)
def boots(b, top_at=7.0, width=0.9, length=1.18, **_): shoe(b, top_at, width, length)
@item("dress_shoes", 0)
def dress_shoes(b, top_at=4.6, width=0.86, length=1.22, **_): shoe(b, top_at, width, length, 0.92)
@item("sneakers", 0)
def sneakers(b, top_at=5.0, width=0.98, length=1.14, **_): shoe(b, top_at, width, length, 1.02)
@item("kitchen_shoes", 0)
def kitchen_shoes(b, **_): shoe(b, 4.4, 1.05, 1.1, 1.0, 1.15)

@item("face", 1)
def face(b, **_):
    """eyes and brows; every look has one."""
    front = lambda c, t: (c[:, 1] < -1.4)
    for field in (lambda p: H.eye(p[:, 0], p[:, 2]), lambda p: H.brow(p[:, 0], p[:, 2])):
        b.shell(DARK, ("Head",), front, (field,), thick=0)

# hair and facial hair
def scalp(front, back, side=None):
    """positive above the hairline."""
    side = back + 0.6 if side is None else side
    def f(p):
        line = np.interp(p[:, 1], (-2.6, -0.8, 1.5), (front, side, back))
        return p[:, 2] - line
    return f
@item("hair_short", 2)
def hair_short(b, thick=0.35, front=49.2, **_): b.shell(HAIR, ("Head",), fields=(scalp(front, 45.6, 47.2),), thick=thick)
@item("hair_crop", 2)
def hair_crop(b, thick=0.15, front=49.5, **_): b.shell(HAIR, ("Head",), fields=(scalp(front, 46.0, 47.6),), thick=thick)
@item("hair_ring", 2)
def hair_ring(b, thick=0.3, **_):
    b.shell(HAIR, ("Head",), lambda c, t: c[:, 1] > -0.8, (above(45.6), below(48.2)), thick=thick)
@item("beard", 2)
def beard(b, thick=0.35, **_):
    b.shell(HAIR, ("Head",), lambda c, t: c[:, 1] < 0.2, (below(46.0), above(43.8)), thick=thick)
@item("moustache", 2)
def moustache(b, **_):
    b.shell(HAIR, ("Head",), lambda c, t: (c[:, 1] < -2.3) & (np.abs(c[:, 0]) < 1.1), (above(45.75), below(46.3)), thick=0.3)

# legs
def leg_shell(b, mat, to, thick):
    b.shell(mat, TORSO[:2] + LEGB + ("Foot.L", "Foot.R"), lambda c, t: (b_boot(c, t)), (above(to), below(30.2)), thick)
def b_boot(c, t): return np.ones(len(c), bool)
def trousers_of(b, thick, to=0.0):
    top = R.dominant(b.tri); shod = np.isin(b.tri[:, 0, 16], (BOOT, SOLE))
    hold = b.tri[shod]; b.tri = b.tri[~shod]                                      # trousers end on the shoe, not over it
    b.shell(LEGS, ("Hips", "Spine") + LEGB + ("Foot.L", "Foot.R"), None, (above(to), below(30.2)), thick)
    b.tri = np.concatenate([b.tri, hold])
for name in ("trousers", "jeans", "suit_trousers"):
    item(name, 3)(lambda b, thick=0.22, **_: trousers_of(b, thick))
def outer_stripe(b, mat, wide, thick):
    """a strip down the outside of each leg."""
    b.shell(mat, LEGB, fields=(lambda p: wide - np.abs(p[:, 1] - 0.3 - np.clip((15 - p[:, 2]) * 0.1, 0, 2)),
                               lambda p: np.abs(p[:, 0]) - 3.2 - (26 - p[:, 2]) * 0.2), thick=thick)
@item("combat_trousers", 3)
def combat_trousers(b, thick=0.35, pockets=True, **_):
    trousers_of(b, thick)
    if pockets:
        w = b.world()
        for q, s in (("L", 1), ("R", -1)):
            t, m = A.patch(w.leg[q], lambda u, v: A.beside(w.mid(q, 21.0)[1] + u * 1.5, 21.0 + v * 2.0, s), 0.6, LEGS); b.add(t, m)
@item("track_bottoms", 3)
def track_bottoms(b, thick=0.3, **_): trousers_of(b, thick); outer_stripe(b, PANEL, 0.7, 0.08)
@item("shorts", 3)
def shorts(b, thick=0.35, to=17.5, **_): trousers_of(b, thick, to)
@item("socks", 3)
def socks(b, to=7.6, **_):
    b.shell(SHIRT, ("LowerLeg.L", "LowerLeg.R", "Foot.L", "Foot.R"), lambda c, t: b_boot(c, t), (below(to), above(4.4)), thick=0.2)

# tops
def top_of(b, to, thick, fields=(), mat=TOP, bones=TORSO + ARMS + ("Neck",)):
    b.shell(mat, bones, lambda c, t: c[:, 2] > 28.8, (above(29.3), sleeves(to), below(43.2)) + tuple(fields), thick)
@item("tshirt", 4)
def tshirt(b, sleeve=6.0, thick=0.25, collar=41.3, **_):
    top_of(b, sleeve, thick, (neckhole(collar, 2.8),))
def placket(b, mat, z0, z1, wide=0.35, thick=0.15, x=0.0):
    b.shell(mat, TORSO, lambda c, t: c[:, 1] < -0.5, (lambda p: wide - np.abs(p[:, 0] - x), above(z0), below(z1)), thick)
@item("shirt_open", 4)
def shirt_open(b, gap=1.0, top_gap=2.6, sleeve=6.0, thick=0.3, **_):
    top_of(b, sleeve, thick, (front_gap(gap, top_gap), neckhole(41.6, 2.6)))
@item("uniform_shirt", 4)
def uniform_shirt(b, sleeve=6.5, thick=0.3, patches=True, **_):
    top_of(b, sleeve, thick, (neckhole(41.7, 2.4),))
    b.shell(DARK, TORSO, lambda c, t: c[:, 1] < -0.5, (lambda p: 0.18 - np.abs(p[:, 0]), above(31), below(41)), 0.05)
    if patches:                                                                   # the squares on the shoulders
        b.shell(PANEL, ARMS + ("Clavicle.L", "Clavicle.R"), lambda c, t: (c[:, 2] > 36.5) & (np.abs(c[:, 0]) > 7.2), (lambda p: 3.6 - arm_u(p),), 0.3)
@item("tank_top", 4)
def tank_top(b, strap=4.6, thick=0.25, **_):
    straps = lambda p: np.maximum(strap + 0.9 * np.clip(39.5 - p[:, 2], 0, None) - np.abs(p[:, 0]), 34.5 - p[:, 2])
    b.shell(TOP, TORSO, fields=(above(29.3), straps, neckhole(40.3, 2.9)), thick=thick)
def jacket(b, thick, to=15.4, fields=()):
    top_of(b, to, thick, fields)
@item("casual_jacket", 4)
def casual_jacket(b, thick=0.4, **_): jacket(b, thick, fields=(neckhole(41.8, 2.4),))
@item("track_jacket", 4)
def track_jacket(b, thick=0.4, stripe=0.6, **_):
    jacket(b, thick, fields=(neckhole(42.2, 2.3),))
    b.shell(PANEL, ARMS + ("Clavicle.L", "Clavicle.R"), fields=(band(0.3, stripe, 1), lambda p: 15.4 - arm_u(p), above(26)), thick=0.1)
    placket(b, PANEL, 30, 41, 0.3)
@item("biker_jacket", 4)
def biker_jacket(b, thick=0.5, pad=3.8, stripe=1.0, **_):
    jacket(b, thick, fields=(neckhole(42.4, 2.2),))
    b.shell(PANEL, ARMS + ("Clavicle.L", "Clavicle.R"), fields=(lambda p: np.abs(p[:, 0]) - 4.6, above(35.5), lambda p: pad - arm_u(p)), thick=0.35)    # shoulder pads
    b.shell(PANEL, ARMS, fields=(lambda p: np.abs(p[:, 0]) - 6.3, band(0.2, stripe, 1), lambda p: arm_u(p) - pad - 0.7, lambda p: 14.6 - arm_u(p)), thick=0.2)  # sleeve pads
    b.shell(PANEL, ("Chest", "Neck"), lambda c, t: c[:, 1] < -0.6, (band(0.0, 2.2), above(41.7), below(43.0)), 0.25)                                      # collar
    placket(b, DARK, 30, 41.4, 0.25, 0.1)
def suit_front(b, v_low, v_wide, thick):
    jacket(b, thick, fields=(v_neck(v_low, v_wide), neckhole(42.3, 2.2)))
    v = v_neck(v_low, v_wide)
    b.shell(TOP, TORSO, lambda c, t: (c[:, 1] < -0.5) & (np.abs(c[:, 0]) < 5), (v, lambda p: 0.9 - v(p), above(v_low - 1), below(42.0)), 0.3)   # lapels
def front_point(b, x, z):
    """where a ray from the front first meets the mesh at (x, z), and the nearest corner of that triangle (for its bones)."""
    p = b.tri[:, :, :3]; a, e, f = p[:, 0], p[:, 1] - p[:, 0], p[:, 2] - p[:, 0]
    det = e[:, 0] * f[:, 2] - f[:, 0] * e[:, 2]; ok = np.abs(det) > 1e-9; det = np.where(ok, det, 1.0)
    u = ((x - a[:, 0]) * f[:, 2] - f[:, 0] * (z - a[:, 2])) / det; v = (e[:, 0] * (z - a[:, 2]) - (x - a[:, 0]) * e[:, 2]) / det
    hit = np.nonzero(ok & (u >= -1e-6) & (v >= -1e-6) & (u + v <= 1 + 1e-6))[0]
    y = a[hit, 1] + u[hit] * e[hit, 1] + v[hit] * f[hit, 1]; i = hit[int(np.argmin(y))]
    near = int(np.argmin(np.linalg.norm(p[i] - (x, y.min(), z), axis=1)))
    return float(y.min()), b.tri[i, near].copy()

def flap(b, mat, corners, lift):
    """a small raised triangle lying on the front of the body, corners given as (x, z)."""
    def vert(xz, up):
        y, row = front_point(b, *xz); row[:3] = xz[0], y - up, xz[1]; row[3:6] = 0.0, -1.0, 0.0
        return row
    c = [np.array(k, float) for k in corners]
    d1, d2 = c[1] - c[0], c[2] - c[0]
    if d1[0] * d2[1] - d1[1] * d2[0] < 0: c = c[::-1]
    mid = [(c[k] + c[(k + 1) % 3]) / 2 for k in range(3)]
    tris = [(c[0], mid[0], mid[2]), (mid[0], c[1], mid[1]), (mid[2], mid[1], c[2]), (mid[0], mid[1], mid[2])]
    out = [np.stack([vert(q, lift) for q in t]) for t in tris]
    ring = [c[0], mid[0], c[1], mid[1], c[2], mid[2]]
    for k in range(6):                                                            # the sides, down into the cloth
        q, r = ring[k], ring[(k + 1) % 6]
        top_q, top_r, low_q, low_r = vert(q, lift), vert(r, lift), vert(q, 0.0), vert(r, 0.0)
        d = r - q; n = np.array([d[1], 0.0, -d[0]]) / max(np.linalg.norm(d), 1e-9)
        for t in ((top_q, low_q, low_r), (top_q, low_r, top_r)):
            t = np.stack(t).copy(); t[:, 3:6] = n; out.append(t)
    b.add(out, [mat] * len(out))

@item("suit_jacket", 4)
def suit_jacket(b, thick=0.45, v_low=35.0, v_wide=2.4, **_): suit_front(b, v_low, v_wide, thick)
@item("dress_shirt", 5)
def dress_shirt(b, v_low=35.0, v_wide=2.4, collar=True, **_):
    v = v_neck(v_low, v_wide)
    b.shell(SHIRT, TORSO + ("Neck",), lambda c, t: (c[:, 1] < -0.3) & (np.abs(c[:, 0]) < 4), (lambda p: -v(p), above(v_low), below(43.0)), 0.2)
    if collar:                                                                    # two pointed flaps over the jacket's neck edge
        for x in (-1.0, 1.0):
            flap(b, SHIRT, ((0.45 * x, 42.4), (3.1 * x, 42.3), (2.0 * x, 40.0)), 0.5)
@item("tie", 6)
def tie(b, wide=0.6, **_):
    placket(b, ACCENT, 33.0, 41.8, wide, 0.25)
@item("field_shirt", 4)
def field_shirt(b, sleeve=7.2, thick=0.35, **_): top_of(b, sleeve, thick, (neckhole(41.8, 2.4),))
@item("sleeve_cuffs", 6)
def sleeve_cuffs(b, at=7.2, wide=2.0, thick=0.4, **_):
    b.shell(CUFF, ARMS, lambda c, t: np.abs(c[:, 0]) > 6, (lambda p: arm_u(p) - (at - wide / 2), lambda p: (at + wide / 2) - arm_u(p)), thick)
@item("hospital_gown", 4)
def hospital_gown(b, **_): top_of(b, 7.0, 0.25, (neckhole(41.0, 2.8),))
@item("plate_carrier", 6)
def plate_carrier(b, thick=0.8, z0=31.0, half=5.4, pouch=True, **_):
    body = lambda p: half - np.abs(p[:, 0])
    b.shell(VEST, TORSO, None, (body, above(z0), lambda p: np.where(np.abs(p[:, 0]) > 2.6, 40.4 - p[:, 2], 39.4 - p[:, 2])), thick)
    w = b.world(); t, m = A.shoulder_straps(w, 1.7, VEST); b.add(t, m)
    if pouch:
        for x in (-2.6, 0.0, 2.6):
            t, m = A.patch(w.torso, A.on_front(x, 33.4, 2.3, 3.0), 0.8, VEST, flap=DARK); b.add(t, m)
        for x in (-2.0, 2.0):                                                     # seams across the back plate
            t, m = A.strap(w.torso, A.path(A.behind(np.full(14, x), np.linspace(32.0, 38.0, 14))), 0.7, 0.3, DARK); b.add(t, m)
@item("apron", 7)
def apron(b, thick=0.35, low=18.0, wide=5.2, **_):
    half = lambda p: np.interp(p[:, 2], (31.0, 35.0), (wide, wide * 0.7)) - np.abs(p[:, 0])
    b.shell(SHIRT, TORSO[:3] + LEGB, lambda c, t: c[:, 1] < 0.2, (above(low), below(39.0), half), thick)
    w = b.world()
    for x in (-2.8, 2.8):
        t, m = A.strap(w.torso, A.path(A.front(np.full(10, x), np.linspace(38.6, 40.2, 10))), 0.9, 0.3, SHIRT); b.add(t, m)

@item("gloves", 6)
def gloves(b, cuff=11.5, **_):
    b.shell(GLOVE, ("ForeArm.L", "ForeArm.R"), None, (lambda p: arm_u(p) - cuff,), 0.35)
    b.shell(GLOVE, HANDS, None, (lambda p: 18.2 - arm_u(p),), 0.2)

@item("hood_collar", 7)
def hood_collar(b, wide=2.4, thick=1.0, reach=4.6, **_):
    """a hood lying round the back of the neck and over the tops of the shoulders."""
    a = np.radians(np.linspace(-115, 115, 34))
    xy = np.stack([reach * np.sin(a), 0.4 + reach * 0.82 * np.cos(a), np.full(len(a), 60.0)], 1)
    w = b.world()
    t, m = A.strap(w.torso, (xy, np.array((0.0, 0.0, -1.0))), wide, thick, HOOD, pull=4); b.add(t, m)

# head gear (not put on in the death pictures that show it lying beside him)
def dome(b, mat, front, back, side, thick): b.shell(mat, ("Head",), fields=(scalp(front, back, side),), thick=thick)
@item("balaclava", 8)
def balaclava(b, slit=0.7, thick=0.22, **_):
    opening = lambda p: np.where(p[:, 1] < -1.2, ((np.abs(p[:, 0]) / 1.75) ** 4 + (np.abs(p[:, 2] - 47.35) / slit) ** 4) ** 0.25 - 1, 1.0)
    b.shell(HAT, ("Head", "Neck"), None, (opening, above(42.8)), thick)
@item("beanie", 8)
def beanie(b, thick=0.5, front=48.7, **_): dome(b, HAT, front, 46.2, 47.4, thick)
@item("hair_ginger", 8)
def bobble_beanie(b, thick=0.5, front=48.6, bob=0.9, **_):
    """the woolly hat with the long tip and the bobble."""
    dome(b, HAT, front, 45.8, 47.2, thick)
    path = [(0.0, 0.6, 50.8), (0.9, 2.2, 50.6), (1.9, 3.3, 49.4), (2.6, 3.6, 48.0)]
    b.tube(HAT, path, (1.5, 1.1, 0.7, 0.45))
    b.ball(ACCENT, (2.8, 3.7, 47.4), bob)
@item("cap_brim", 8)
def cap_brim(b, thick=0.45, front=48.6, brim=2.2, back=False, **_):
    dome(b, HAT, front, 47.4, 48.0, thick)
    y = 1 if back else -1
    b.block(HAT, (0.0, y * (3.2 + brim / 2), 48.8), (4.4, brim + 0.6, 0.6), np.pi if back else 0.0, taper=0.7)
    b.ball(DARK if not back else HAT, (0.0, 0.1, 51.3 + thick), 0.35)
@item("chef_hat", 8)
def chef_hat(b, **_):
    dome(b, HAT, 48.8, 46.8, 48.0, 0.3)
    b.tube(HAT, [(0, 0.2, 49.8), (0, 0.3, 52.0), (0, 0.4, 53.0), (0, 0.5, 54.2)], (2.7, 2.8, 3.6, 2.6), sides=14)
@item("headphones", 9)
def headphones(b, size=1.0, **_):
    for s in (-1, 1):
        b.tube(TRIM, [(s * 3.0, 0.1, 47.3), (s * 4.3, 0.1, 47.3)], 1.45 * size, sides=12)
    b.tube(DARK, [(3.6 * np.sin(a), 0.1, 47.6 + 4.6 * np.cos(a)) for a in np.linspace(-1.45, 1.45, 14)], 0.45)
@item("sunglasses", 9)
def night_vision(b, out=1.4, **_):
    """goggles: two short tubes in front of the eyes on a band round the head."""
    for s in (-1, 1): b.tube(TRIM, [(s * 0.9, -3.0, 47.4), (s * 0.9, -3.4 - out, 47.4)], 0.75)
    b.block(TRIM, (0.0, -3.35, 47.4), (3.6, 0.9, 1.4))
    b.tube(DARK, [(3.05 * np.sin(a), 0.1 - 3.6 * np.cos(a), 47.6) for a in np.linspace(-np.pi, np.pi, 26)], 0.3)
@item("earpiece", 9)
def earpiece(b, **_):
    b.ball(TRIM, (3.0, 0.3, 47.0), 0.55)
    b.tube(TRIM, [(3.0, 0.4, 46.6), (2.6, 0.9, 44.8), (2.8, 1.2, 43.4), (3.6, 0.6, 42.4)], 0.32, bone="Neck")
@item("badge", 9)
def badge(b, size=1.0, **_):
    w = b.world()
    for x, z, wd, ht, m in ((2.6, 37.8, 2.0, 0.8, TRIM), (2.6, 36.6, 1.4, 0.7, TRIM), (-2.8, 37.6, 1.0, 1.0, ACCENT)):
        t, mm = A.patch(w.torso, A.on_front(x, z, wd * size, ht * size), 0.45, m, n=4); b.add(t, mm)
@item("bandage", 9)
def bandage(b, **_):
    b.shell(SHIRT, ("Head",), None, (lambda p: p[:, 2] - (47.6 + p[:, 0] * 0.45), lambda p: (49.6 + p[:, 0] * 0.45) - p[:, 2]), 0.45)

HEADGEAR = ("cap_brim", "hair_ginger", "beanie", "chef_hat")                     # what can be knocked off
OPTIONAL = ("beard", "moustache")

def build_up(b, build):
    """the body's build slider: thicker limbs and trunk (head, hands and feet keep their size)."""
    if build: b.shell(SKIN, TORSO + ARMS + LEGB, thick=build)

_fine = {}
def fine(rows):
    """the trunk and arms in smaller triangles: a garment's edge can then be cut as drawn (the base chest is coarse)."""
    key = rows.tobytes()
    if key not in _fine:
        out = rows
        for bones in (TORSO + ("Neck",), TORSO + ("Neck",), ARMS):
            out = SH.finer(out, np.isin(R.dominant(out.reshape(-1, 3, 17)), bones))
        _fine.clear(); _fine[key] = out
    return _fine[key]

def dress(base_rows, looks, build=0.0):
    """looks: [(item, options)] -> rows, material per triangle."""
    b = Body(fine(base_rows)); build_up(b, build)
    order = sorted([("face", {})] + list(looks), key=lambda x: ITEMS[x[0]][0])
    for name, options in order: ITEMS[name][1](b, **options)
    return b.rows()
