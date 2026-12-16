"""Clothing from a JSON spec (studio/garments/<name>.json). numpy only; a build takes a few tens of ms.

    spec = garment.load("hood_collar")
    piece = garment.build(spec, ctx.body, params={"flap_length": 7.0})   # params: {name: number}, over the spec's values
    piece.rows     float32 (n, 17), three corners per triangle, the outfit .bin layout
    piece.slot, piece.gear, piece.replaces, piece.name, piece.spec, piece.colors

body: the outfit's mesh, as rows (n, 17) / (n, 3, 17), (rows, idx), or an object with .tri or .rows. Triangles of the gear
the piece replaces (u >= 2 * gear) are left out, so the old garment is never wrapped onto.

Spec keys (colours are look.py's business; only colors.<slot>.amp is read here, baked into column 7):
    template   "hood" | "hat" | "mesh" | "shell"
    replaces   item name; gives the default slot and gear
    slot       material; default: the replaced item's
    gear       {"id": "auto" | 0..11}; auto = the replaced item's cloth.lua gear, 0 = fixed to the body
    weights    {"bones": [...], "mode": "follow" | "rigid", "at": [x, y, z], "near": 8}
    params     {name: {value, min, max, label}}     sliders
    shape      template constants that are not sliders
    wearers, colors

Lengths are game pixels; the body faces -y, +x is its left, z is up (crown 51).
New template: a function(mesh, body, p, spec) registered with @template("name"), built from the primitives below."""
import json, pathlib, struct
import numpy as np

STUDIO = pathlib.Path(__file__).resolve().parent.parent
SLOTS = "skin hair hat top dark legs boot sole panel shirt vest glove cuff accent trim hood".split()
BONES = ("Hips Spine Chest Neck Head Clavicle.L UpperArm.L ForeArm.L Hand.L Clavicle.R UpperArm.R ForeArm.R Hand.R "
         "UpperLeg.L LowerLeg.L Foot.L UpperLeg.R LowerLeg.R Foot.R").split()
# cloth.lua's gear numbers (swarm/cloth/build.py GEAR + flaps.py FLAPS) and the wardrobe's slot per item
GEAR = {"plate_carrier": 1, "cap_brim": 2, "beanie": 3, "hair_ginger": 3, "chef_hat": 4, "headphones": 5, "apron": 6,
        "tie": 7, "sunglasses": 8, "shirt_open": 9, "hood_collar": 10, "suit_jacket": 11}
ITEM_SLOT = {"hood_collar": "hood", "chef_hat": "hat", "cap_brim": "hat", "beanie": "hat", "hair_ginger": "hat",
             "plate_carrier": "vest", "gloves": "glove", "sleeve_cuffs": "cuff", "tie": "accent", "apron": "shirt",
             "headphones": "trim", "sunglasses": "trim", "shirt_open": "top", "suit_jacket": "top"}


def unit(v):
    return v / np.maximum(np.linalg.norm(v, axis=-1, keepdims=True), 1e-9)


def smooth(x):
    x = np.clip(x, 0.0, 1.0)
    return x * x * (3 - 2 * x)


# ====================================================================== the body being dressed
class Body:
    def __init__(self, body, drop_gear=0):
        t = _triangles(body)
        if drop_gear:
            g = np.floor((t[:, 0, 6] + 0.5) * 0.5).astype(int)
            t = t[g != drop_gear]
        self.tri = t[t[:, :, 2].max(1) > 30.0]              # garments so far live above the waist
        if not len(self.tri): self.tri = t
        n = len(self.tri)
        key = np.repeat(np.arange(n), 12) * len(BONES) + self.tri[:, :, 8:12].astype(int).ravel()
        w = np.bincount(key, self.tri[:, :, 12:16].ravel(), n * len(BONES)).reshape(n, len(BONES))
        self.top = w.argmax(1)

    def region(self, bones):
        """the triangles whose main bone is one of these."""
        return self.tri[np.isin(self.top, [BONES.index(b) for b in bones])]

    def corners(self, bones):
        """the distinct corners of a region: (pos, normal, bone weights (n, 19))."""
        v = self.region(bones).reshape(-1, 17)
        _, first = np.unique((np.round(v[:, :3], 2) * (1.0, 1.0e3, 1.0e6)).sum(1), return_index=True)
        v = v[first]
        w = np.zeros((len(v), len(BONES)))
        np.add.at(w, (np.repeat(np.arange(len(v)), 4), v[:, 8:12].astype(int).ravel()), v[:, 12:16].ravel())
        return v[:, :3], v[:, 3:6], w


def _triangles(body):
    if isinstance(body, tuple):
        rows, idx = body
        return np.asarray(rows, float).reshape(-1, 17)[np.asarray(idx).reshape(-1, 3).astype(int)]
    for name in ("tri", "rows"):
        if not isinstance(body, np.ndarray) and hasattr(body, name):
            v = getattr(body, name)
            v = v() if callable(v) else v
            if isinstance(v, tuple): v = v[0]
            if hasattr(body, "idx"): return _triangles((v, body.idx))
            return np.asarray(v, float).reshape(-1, 3, 17)
    return np.asarray(body, float).reshape(-1, 3, 17)


# ====================================================================== primitives
def raycast(tri, o, d, reach=(-3.5, 3.5)):
    """outermost hit along d from each point of o (d: one direction or one per point), as a distance; nan where none."""
    o = np.atleast_2d(o).astype(float); d = np.broadcast_to(d, o.shape).astype(float)
    out = np.full(len(o), np.nan)
    if not len(tri): return out
    ends = np.concatenate([o + d * reach[0], o + d * reach[1]])
    lo, hi = ends.min(0) - 0.01, ends.max(0) + 0.01
    p = tri[:, :, :3]
    p = p[((p.max(1) >= lo) & (p.min(1) <= hi)).all(1)]
    if not len(p): return out
    a, e1, e2 = p[:, 0], p[:, 1] - p[:, 0], p[:, 2] - p[:, 0]
    n = np.cross(e1, e2)                                    # Moller-Trumbore, written so the ray parts are matrix products
    ex, ey = np.cross(e2, a), np.cross(a, e1)
    det = -(d @ n.T)
    with np.errstate(divide="ignore", invalid="ignore"):
        inv = np.where(np.abs(det) > 1e-9, 1.0 / det, 0.0)
    m = np.cross(o, d)                                      # (o - a) x d . e2 = m . e2 - (d x e2) . a ...
    u = (-(m @ e2.T) + d @ ex.T) * inv
    v = (m @ e1.T + d @ ey.T) * inv
    t = (o @ n.T - (a * n).sum(1)) * inv
    hit = (inv != 0) & (u >= -1e-6) & (v >= -1e-6) & (u + v <= 1 + 1e-6) & (t >= reach[0]) & (t <= reach[1])
    t = np.where(hit, t, -np.inf).max(1)
    return np.where(np.isfinite(t), t, np.nan)


def depth_map(tri, xs, zs):
    """the largest y of the triangles over each (x, z) of an even grid (rows z), nan where none: a ray cast along +y for
    every grid point, done the other way round (each triangle onto the points it covers), which is far quicker."""
    p = tri[:, :, :3]
    step = xs[1] - xs[0]
    cx, cz = (p[:, :, 0] - xs[0]) / step, (p[:, :, 2] - zs[0]) / step
    x0 = np.maximum(np.ceil(cx.min(1) - 1e-9), 0).astype(int); x1 = np.minimum(np.floor(cx.max(1) + 1e-9), len(xs) - 1).astype(int)
    z0 = np.maximum(np.ceil(cz.min(1) - 1e-9), 0).astype(int); z1 = np.minimum(np.floor(cz.max(1) + 1e-9), len(zs) - 1).astype(int)
    den = (cz[:, 1] - cz[:, 2]) * (cx[:, 0] - cx[:, 2]) + (cx[:, 2] - cx[:, 1]) * (cz[:, 0] - cz[:, 2])
    live = np.nonzero((x1 >= x0) & (z1 >= z0) & (np.abs(den) > 1e-9) & (p[:, :, 1].max(1) > -2.0) & (p[:, :, 1].min(1) < 7.0))[0]
    out = np.full(len(xs) * len(zs), -np.inf)
    if len(live):
        wide = x1[live] - x0[live] + 1
        count = wide * (z1[live] - z0[live] + 1)
        t = np.repeat(live, count); wide = np.repeat(wide, count)
        k = np.arange(count.sum()) - np.repeat(np.cumsum(count) - count, count)
        i, j = x0[t] + k % wide, z0[t] + k // wide
        u = ((cz[t, 1] - cz[t, 2]) * (i - cx[t, 2]) + (cx[t, 2] - cx[t, 1]) * (j - cz[t, 2])) / den[t]
        v = ((cz[t, 2] - cz[t, 0]) * (i - cx[t, 2]) + (cx[t, 0] - cx[t, 2]) * (j - cz[t, 2])) / den[t]
        w = 1 - u - v
        on = (u >= -1e-6) & (v >= -1e-6) & (w >= -1e-6)
        y = u[on] * p[t[on], 0, 1] + v[on] * p[t[on], 1, 1] + w[on] * p[t[on], 2, 1]
        keep = (y >= -2.0) & (y <= 7.0)
        np.maximum.at(out, (j[on] * len(xs) + i[on])[keep], y[keep])
    return np.where(np.isfinite(out), out, np.nan).reshape(len(zs), len(xs))


def height_field(tri, x_span, z_span, step=0.4):
    """the back of a region as y(x, z): the outermost surface, spread over straps and seams and then smoothed, so cloth
    laid on it neither dips between them nor takes over their edges. -> a function of (x, z) arrays."""
    xs = np.arange(x_span[0], x_span[1] + step, step); zs = np.arange(z_span[0], z_span[1] + step, step)
    y = depth_map(tri, xs, zs)
    for i in range(y.shape[1]):                              # where no ray hits (above the shoulder): carry the last hit on
        ok = np.isfinite(y[:, i])
        y[:, i] = np.interp(zs, zs[ok], y[ok, i]) if ok.any() else 3.0

    def around(a, r):
        pad = np.pad(a, r, "edge")
        return np.stack([pad[j:j + a.shape[0], i:i + a.shape[1]] for j in range(2 * r + 1) for i in range(2 * r + 1)])

    wide = around(y, 2).max(0)
    flat = around(around(wide, 2).mean(0), 1).mean(0)
    flat = np.maximum(flat, around(y, 1).max(0))

    def at(x, z):
        i = np.clip((x - xs[0]) / step, 0, len(xs) - 1.001); j = np.clip((z - zs[0]) / step, 0, len(zs) - 1.001)
        i0, j0 = i.astype(int), j.astype(int); a, b = i - i0, j - j0
        return ((flat[j0, i0] * (1 - a) + flat[j0, i0 + 1] * a) * (1 - b) + (flat[j0 + 1, i0] * (1 - a) + flat[j0 + 1, i0 + 1] * a) * b)

    return at


def nearest(q, p, k):
    """indices and distances of the k nearest of p for each point of q."""
    d2 = (q ** 2).sum(1)[:, None] + (p ** 2).sum(1)[None] - 2 * q @ p.T
    k = min(k, len(p))
    j = np.argpartition(d2, k - 1, axis=1)[:, :k]
    return j, np.sqrt(np.take_along_axis(d2, j, 1).clip(0))


def transfer_weights(points, body, bones, near=8):
    """bone ids and weights (n, 4) for each point: the nearest corners of those bones, blended by closeness."""
    p, _, w = body.corners(bones)
    j, d = nearest(points, p, near)
    k = 1.0 / (d ** 2 + 0.05)
    full = (w[j] * (k / k.sum(1)[:, None])[..., None]).sum(1)
    ids = np.argsort(-full, axis=1, kind="stable")[:, :4]
    ww = np.take_along_axis(full, ids, 1)
    ids = np.where(ww > 1e-3, ids, 0); ww = np.where(ww > 1e-3, ww, 0.0)
    return ids, ww / np.maximum(ww.sum(1), 1e-9)[:, None]


def shrink_wrap(points, body, bones, offset=0.3, amount=1.0):
    """pull points onto the body (offset above it) by amount 0..1; nothing is left nearer than offset."""
    p, n, _ = body.corners(bones)
    j, _ = nearest(points, p, 6)
    at, nr = p[j].mean(1), unit(n[j].mean(1))
    height = ((points - at) * nr).sum(1)
    move = amount * (offset - height)
    move = np.where(height + move < offset, offset - height, move)
    return points + nr * move[:, None]


def curve(ctrl, at):
    """Catmull-Rom through the control values ctrl (n, ...), at parameters 0..n-1."""
    ctrl = np.asarray(ctrl, float); at = np.asarray(at, float)
    i = np.clip(at.astype(int), 0, len(ctrl) - 2)
    t = (at - i).reshape((-1,) + (1,) * (ctrl.ndim - 1))
    p0, p1, p2, p3 = ctrl[np.maximum(i - 1, 0)], ctrl[i], ctrl[i + 1], ctrl[np.minimum(i + 2, len(ctrl) - 1)]
    return 0.5 * (2 * p1 + (p2 - p0) * t + (2 * p0 - 5 * p1 + 4 * p2 - p3) * t ** 2 + (3 * p1 - p0 - 3 * p2 + p3) * t ** 3)


def frames(path, up):
    """along a path: unit (normal, side) across it, the normal as near `up` as the path allows."""
    tang = unit(np.gradient(path, axis=0))
    nr = unit(up - tang * (up * tang).sum(1)[:, None])
    return nr, unit(np.cross(tang, nr))


def rings(path, radius, sides=12, up=(0.3, 0.9, 0.2), squash=1.0):
    """a tube's points (len(path), sides + 1, 3) round a path; radius: one or one per point. Roll, strap, hat crown."""
    path = np.asarray(path, float)
    nr, side = frames(path, np.broadcast_to(np.asarray(up, float), path.shape))
    a = np.linspace(0, 2 * np.pi, sides + 1)
    r = np.broadcast_to(radius, len(path))[:, None, None]
    return path[:, None] + r * (np.cos(a)[None, :, None] * nr[:, None] * squash + np.sin(a)[None, :, None] * side[:, None])


def clip(tri, field):
    """the part of the triangles (n, 3, 17) where field(points) >= 0, cut cleanly along the line."""
    f = field(tri[:, :, :3].reshape(-1, 3)).reshape(-1, 3)
    out = [tri[(f >= 0).all(1)]]
    for t, v in zip(tri[(f >= 0).any(1) & (f < 0).any(1)], f[(f >= 0).any(1) & (f < 0).any(1)]):
        poly = []
        for i in range(3):
            j = (i + 1) % 3
            if v[i] >= 0: poly.append(t[i])
            if (v[i] >= 0) != (v[j] >= 0):
                k = v[i] / (v[i] - v[j])
                c = (t[i] if k < 0.5 else t[j]).copy()      # bones and weights: the nearer corner's
                c[:8] = t[i][:8] + (t[j][:8] - t[i][:8]) * k
                poly.append(c)
        out.append(np.array([(poly[0], poly[i], poly[i + 1]) for i in range(1, len(poly) - 1)]))
    return np.concatenate(out)


class Mesh:
    """what a template makes: triangle corners with place, normal, pattern value and material."""

    def __init__(self, slot):
        self.slot, self.parts = slot, []

    def add(self, pos, nrm, pat=0.0, slot=None):
        pos = np.asarray(pos, float).reshape(-1, 3)
        nrm = np.broadcast_to(np.asarray(nrm, float).reshape(-1, 3), pos.shape)
        pat = np.broadcast_to(np.asarray(pat, float).ravel(), len(pos))
        mat = SLOTS.index(slot or self.slot)
        self.parts.append((pos, unit(nrm), pat, np.full(len(pos), mat)))

    def grid(self, points, pattern=0.0, out=None, normals=None, slot=None):
        """one smooth sheet through points (rows, cols, 3). out(points) -> a direction its front should face."""
        p = np.asarray(points, float)
        if normals is None: normals = grid_normals(p, out)
        pat = np.broadcast_to(pattern, p.shape[:2])
        j, i = np.meshgrid(np.arange(p.shape[0] - 1), np.arange(p.shape[1] - 1), indexing="ij")
        a = j * p.shape[1] + i; b = a + p.shape[1]
        ids = np.stack([a, b, b + 1, a, b + 1, a + 1], -1).reshape(-1)
        self.add(p.reshape(-1, 3)[ids], np.asarray(normals).reshape(-1, 3)[ids], pat.reshape(-1)[ids], slot)

    def fan(self, centre, ring, normal, pat=0.0, slot=None):
        """close an open end."""
        ring = np.asarray(ring, float)
        pos = np.stack([np.broadcast_to(centre, ring[:-1].shape), ring[:-1], ring[1:]], 1)
        self.add(pos, normal, pat, slot)

    def arrays(self):
        return [np.concatenate(k) for k in zip(*self.parts)]


def grid_normals(p, out=None):
    across = np.gradient(p, axis=1)
    if np.abs(p[:, 0] - p[:, -1]).max() < 1e-6:              # closed round: no seam in the shading
        across[:, 0] = across[:, -1] = (p[:, 1] - p[:, -2]) / 2
    n = unit(np.cross(across, np.gradient(p, axis=0)))
    if out is not None and (n * out(p)).sum() < 0: n = -n     # one sign for the whole sheet: no creases made by flips
    return n


# ====================================================================== templates
TEMPLATES = {}


def template(name):
    def reg(fn):
        TEMPLATES[name] = fn
        return fn
    return reg


@template("hood")
def hood(mesh, body, p, spec):
    """a hoodie's hood lying down as ONE sheet: a soft roll round the back and sides of the neck whose outer side runs
    on into the flap on the upper back. `softness` sets how early the roll lets go and how far its bulk tapers into the
    flap."""
    fat, rad_k, drop = p["roll_thickness"], p["roll_radius"], p["roll_drop"]
    length, half, point = p["flap_length"], p["flap_width"] / 2, p["flap_point"]
    seam, soft, thick = p["seam"], p["softness"], p["flap_thickness"]
    high = 42.6 - drop
    around = body.region(["Chest", "Clavicle.L", "Clavicle.R", "Neck"])

    # ---- the roll's middle line: back of the neck (index 4) round both sides to the collarbones
    right = np.array(spec["shape"]["roll"], float)          # x, y, z above `high`, outward xyz, radius
    right[:, 0] *= rad_k; right[:, 1] = 0.4 + (right[:, 1] - 0.4) * rad_k
    ctrl = np.concatenate([right[:0:-1] * (-1, 1, 1, -1, 1, 1, 1), right])
    ctrl[:, 2] += high
    mid = len(right) - 1
    # columns: the flap's own (u across it) sit on the middle of the roll; the rest carry the roll round to the front
    us = np.array((-1, -.86, -.62, -.38, -.18, -.08, 0, .08, .18, .38, .62, .86, 1.0))
    span = 1.55
    beyond = np.array((span + .35, span + .75, 2.9, 3.45, float(mid)))
    kap = np.concatenate([mid - beyond[::-1], mid + us * span, mid + beyond])
    f = np.clip(1 - (np.abs(kap - mid) - span) / 0.75, 0, 1)         # 1: this column runs on into the flap
    u = np.clip((kap - mid) / span, -1, 1)
    cv = curve(ctrl, kap)
    C, D, r = cv[:, :3], unit(cv[:, 3:6]), cv[:, 6] * fat
    at = np.arange(0.0, 2 * mid + 0.5, 0.5)                  # how far the body is under the line: read evenly, then smoothed,
    base = curve(ctrl, at)                                   # so the roll has no kinks from straps or uneven columns
    lift = raycast(around, base[:, :3], unit(base[:, 3:6]), (-3.5, 5.0))
    ok = np.isfinite(lift)                                   # a miss (a gap, or far inside): as beside it
    lift = np.interp(at, at[ok], lift[ok]) if ok.any() else np.full(len(at), -0.3)
    lift = (lift + lift[::-1]) / 2
    lift = np.convolve(np.pad(lift, 2, mode="edge"), np.array((1, 2, 3, 2, 1)) / 9, "valid")
    lift = np.interp(kap, at, lift)
    C = C + D * (lift + r * 0.55)[:, None]
    D, S = frames(C, D)
    S *= np.where((S * (np.array((0.0, 0.0, 45.0)) - C)).sum(1) > 0, -1.0, 1.0)[:, None]        # +S: away from the neck

    def on_tube(deg):
        a = np.radians(np.broadcast_to(deg, len(kap)))[:, None]
        return C + r[:, None] * (np.cos(a) * D + np.sin(a) * S)

    # ---- round the roll, from under its neck side to where the flap leaves it
    leave = 108 - 62 * soft
    degs = [-160, -118, -74, -30] + [-30 + (leave + 30) * t for t in (0.36, 0.7, 1.0)]
    roll = np.stack([on_tube(a) for a in degs])

    # ---- the flap, lying on the back; its top is pulled onto the roll
    vs = np.array((0.0, 0.07, 0.17, 0.3, 0.45, 0.6, 0.74, 0.87, 1.0))
    V, U = np.meshgrid(vs, u, indexing="ij")
    wide = half * np.maximum(1 - V ** (3.4 - 2.4 * point), 0) ** 0.6 + 0.35
    X = U * wide
    Z = high + 0.4 - length * V - (0.6 + 1.2 * (point - 0.5)) * (1 - U * U) * V ** 2

    back = height_field(around, (-half - 1.0, half + 1.0), (high - length - 2.5, high + 1.5))
    Y = back(X, Z)
    bulge = thick * (0.45 + 0.55 * (1 - U ** 2)) * (1 - 0.5 * V)
    bulge[(np.abs(U) > 0.99) | (V > 0.99)] = 0.15
    groove = seam * np.exp(-(U / 0.06) ** 2) * smooth(V / 0.2) * smooth((1 - V) / 0.15)
    F = np.stack([X, Y + 0.25 + bulge - groove, Z], -1)
    melt = (1 - np.clip(V / (0.14 + 0.68 * soft), 0, 1)) ** 2
    flap = F + (roll[-1] - F[0])[None] * melt[..., None]
    flap[..., 1] -= 1.5 * (1 - soft) * np.exp(-((V - 0.17) / 0.1) ** 2) * (1 - 0.6 * U ** 2)     # the waist under the roll
    under = back(flap[..., 0], flap[..., 2]) + 0.2                   # the blend never sinks it into the back
    flap[..., 1] = np.where(flap[..., 1] > 0, np.maximum(flap[..., 1], under), flap[..., 1])
    low = F[-1] - (0.0, 0.85, 0.0)                                   # the edge turns in under the flap

    # columns without a flap carry on round the roll instead
    rows = []
    for j, v in enumerate(vs[1:], 1):
        rows.append(on_tube(leave + (180 - leave) * v) * (1 - f[:, None]) + flap[j] * f[:, None])
    rows.append(on_tube(200) * (1 - f[:, None]) + low * f[:, None])
    sheet = np.concatenate([roll, np.stack(rows)])

    # ---- shading: normals of the one sheet, eased towards up-and-back so it reads at pixel size
    nr = grid_normals(sheet)
    crest, c = 4, len(kap) // 2
    if nr[crest, c] @ D[c] < 0: nr = -nr
    down = np.concatenate([np.zeros(len(degs)), vs[1:], [1.0]])
    aim = unit(np.array((0.0, 0.6, 0.8)) + down[:, None] * np.array((0.0, 0.2, -0.2)))
    flat = spec["shape"].get("flatten", 0.6)
    nr = unit(nr * (1 - flat) + aim[:, None] * flat)

    # ---- painted pattern, one value per corner (+ light, - dark)
    tone = {"lit": 0.5, "side": -0.05, "shade": -0.5, "cloth": -0.15, **spec["shape"].get("tone", {})}
    lit, side, shade, cloth = (tone[k] for k in ("lit", "side", "shade", "cloth"))
    ends = 0.35 * np.clip((np.abs(kap - mid) - 2.0) / 2.0, 0, 1)     # the light fades towards the front
    join = cloth + 0.2 - 0.45 * (1 - soft)                           # a stiff join has a dark crease
    pat = np.full(sheet.shape[:2], cloth)
    for j, t in enumerate((shade, shade, shade, side, lit, lit, join)):
        pat[j] = t - ends if t > 0 else t
    Uc = np.abs(U[1:])
    body_tone = np.where((V[1:] < 0.62) & (Uc < 0.65), cloth + 0.2, cloth)
    body_tone = np.where((Uc < 0.04) & (V[1:] > 0.15), cloth + (shade * 0.75 - cloth) * min(seam / 0.35, 1.0), body_tone)
    body_tone = np.where((Uc > 0.85) | (V[1:] > 0.8), shade, body_tone)
    body_tone[0] = (join + body_tone[0]) / 2
    round_tone = np.where(vs[1:] < 0.35, cloth, shade)[:, None]
    n_roll = len(degs)
    pat[n_roll:-1] = body_tone * f + round_tone * (1 - f)
    pat[-1] = shade

    mesh.grid(sheet, pat, normals=nr)
    for end, sign in ((0, -1), (-1, 1)):                             # close the roll's two front ends
        tang = unit(C[end] - C[end - sign])
        mesh.fan(C[end], sheet[:, end], tang, shade)


@template("shell")
def shell(mesh, body, p, spec):
    """a region of the body raised off it, with its edge closed. shape: {bones, above?, below?, line?: [[y, z]...]
    (keep what is above this hairline), thickness}."""
    s = spec["shape"].get("shell", spec["shape"])
    tri = body.region(s["bones"])
    if "above" in s: tri = clip(tri, lambda q: q[:, 2] - s["above"])
    if "below" in s: tri = clip(tri, lambda q: s["below"] - q[:, 2])
    if "line" in s:
        line = np.asarray(s["line"], float)
        tri = clip(tri, lambda q: q[:, 2] - np.interp(q[:, 1], line[:, 0], line[:, 1]))
    if not len(tri): return
    pos = tri[:, :, :3].reshape(-1, 3)
    _, inv = np.unique(np.round(pos, 3), axis=0, return_inverse=True); inv = inv.ravel()
    ns = np.zeros((inv.max() + 1, 3)); np.add.at(ns, inv, tri[:, :, 3:6].reshape(-1, 3))
    nr = unit(ns)[inv]
    high = pos + nr * p.get("thickness", s.get("thickness", 0.3))
    mesh.add(high, nr, 0.0)
    ids = inv.reshape(-1, 3)
    edges = np.concatenate([ids[:, [0, 1]], ids[:, [1, 2]], ids[:, [2, 0]]])
    at = np.arange(len(pos)).reshape(-1, 3)
    ends = np.concatenate([at[:, [0, 1]], at[:, [1, 2]], at[:, [2, 0]]])
    _, first, count = np.unique(np.sort(edges, axis=1), axis=0, return_index=True, return_counts=True)
    open_ = ends[first[count == 1]]
    a, b = open_[:, 0], open_[:, 1]
    quad = np.stack([pos[a], pos[b], high[b], pos[a], high[b], high[a]], 1)
    mesh.add(quad, unit(nr[a] + nr[b]).repeat(6, 0), -0.2)


@template("hat")
def hat(mesh, body, p, spec):
    """a skull cap (shell of the head above a hairline) with a tall crown turned about an axis: band, then the puff."""
    shell(mesh, body, {"thickness": 0.3}, spec)
    h_all, band, puff, fwd, lean, round_ = (p[k] for k in ("height", "band", "puff", "forward", "lean", "roundness"))
    start = spec["shape"].get("puff_from", 0.62)
    h = np.concatenate([np.linspace(0, start, 6)[:-1], start + (1 - start) * np.sin(np.linspace(0, np.pi / 2, 7))])
    up = smooth((h - 0.3) / (start - 0.3))
    top = np.clip((h - start) / (1 - start), 0, 1)
    r = (band + (puff - band) * up) * np.maximum(1 - top ** (2 + 6 * (1 - round_)), 0) ** 0.5
    y = 0.2 - fwd * np.clip(h / 0.4, 0, 1) - lean * h
    path = np.stack([np.zeros_like(h), y, spec["shape"].get("base", 49.4) + h * h_all], 1)
    path[0, 1] = 0.2
    pts = rings(path, r, sides=20, up=(0.0, 1.0, 0.0))
    out = lambda q: q - path[:, None]
    nr = grid_normals(pts, out)
    nr[-1] = (0.0, 0.0, 1.0)
    pat = np.where(h < 0.2, -0.15, 0.0)[:, None] + np.where(h < 0.25, 0.0, 0.14)[:, None] * np.cos(np.linspace(0, 16 * np.pi, 21))[None]
    mesh.grid(pts, pat, normals=nr)


@template("mesh")
def external(mesh, body, p, spec):
    """an OBJ or GLB, sized to `width` pixels, placed with its box centre at (x, y, z), turned, then shrink-wrapped."""
    path = pathlib.Path(spec["shape"]["file"])
    if not path.is_absolute(): path = STUDIO / "garments" / path
    names = spec["shape"].get("materials", {})
    groups = load_mesh(path)
    every = np.concatenate([g[0].reshape(-1, 3) for g in groups])
    centre = (every.max(0) + every.min(0)) / 2
    scale = p["width"] / max(np.ptp(every[:, 0]), 1e-9)
    R = _turn(p.get("yaw", 0.0), p.get("pitch", 0.0), p.get("roll", 0.0))
    for pos, nrm, name in groups:
        q = (pos.reshape(-1, 3) - centre) * scale @ R.T + (p["x"], p["y"], p["z"])
        n = unit(nrm.reshape(-1, 3) @ R.T)
        if p.get("wrap", 0.0) > 0 or p.get("offset", 0.0) > 0:
            uq, inv = np.unique(np.round(q, 4), axis=0, return_inverse=True)     # shared corners move together
            q = shrink_wrap(uq, body, spec["shape"].get("bones", ["Chest", "Neck", "Head", "Clavicle.L", "Clavicle.R"]),
                            p.get("offset", 0.2), p.get("wrap", 0.0))[inv.ravel()]
        mesh.add(q, n, 0.0, names.get(name, mesh.slot))


def _turn(yaw, pitch, roll):
    R = np.eye(3)
    for axis, deg in ((2, yaw), (0, pitch), (1, roll)):
        c, s = np.cos(np.radians(deg)), np.sin(np.radians(deg))
        i, j = [(1, 2), (2, 0), (0, 1)][axis]
        M = np.eye(3); M[i, i] = M[j, j] = c; M[i, j] = -s; M[j, i] = s
        R = M @ R
    return R


# ====================================================================== mesh files
def load_mesh(path):
    """[(corners (n, 3, 3), normals (n, 3, 3), material name)] in the game's axes (z up, facing -y)."""
    path = pathlib.Path(path)
    ext = path.suffix.lower()
    if ext not in (".obj", ".glb"): raise ValueError(f"{path.name}: only .obj and .glb")
    return (_obj if ext == ".obj" else _glb)(path)


def _flat(tri):
    n = unit(np.cross(tri[:, 1] - tri[:, 0], tri[:, 2] - tri[:, 0]))
    return np.repeat(n[:, None], 3, 1)


def _to_game(a):
    return a[..., [0, 2, 1]] * (1.0, -1.0, 1.0)             # y-up, facing +z  ->  z-up, facing -y


def _obj(path):
    v, vn, faces, name = [], [], {}, ""
    for line in path.read_text(encoding="utf-8", errors="replace").splitlines():
        s = line.split()
        if not s: continue
        if s[0] == "v": v.append([float(x) for x in s[1:4]])
        elif s[0] == "vn": vn.append([float(x) for x in s[1:4]])
        elif s[0] == "usemtl": name = s[1] if len(s) > 1 else ""
        elif s[0] == "f":
            c = []
            for word in s[1:]:
                k = (word.split("/") + ["", ""])[:3]
                i = int(k[0]); n = int(k[2]) if k[2] else 0
                c.append((i - 1 if i > 0 else len(v) + i, n - 1 if n > 0 else (len(vn) + n if n < 0 else -1)))
            faces.setdefault(name, []).extend((c[0], c[i], c[i + 1]) for i in range(1, len(c) - 1))
    v = _to_game(np.array(v)); vn = _to_game(np.array(vn)) if vn else None
    out = []
    for name, f in faces.items():
        f = np.array(f)
        tri = v[f[..., 0]]
        nrm = vn[f[..., 1]] if vn is not None and (f[..., 1] >= 0).all() else _flat(tri)
        out.append((tri, nrm, name))
    return out


def _glb(path):
    data = path.read_bytes()
    if data[:4] != b"glTF": raise ValueError(f"{path.name}: not a GLB")
    at, js, blob = 12, None, b""
    while at < len(data):
        n, kind = struct.unpack_from("<II", data, at)
        chunk = data[at + 8:at + 8 + n]
        if kind == 0x4E4F534A: js = json.loads(chunk)
        elif kind == 0x004E4942: blob = chunk
        at += 8 + n

    def read(i):
        a = js["accessors"][i]; view = js["bufferViews"][a["bufferView"]]
        dtype = {5120: "i1", 5121: "u1", 5122: "<i2", 5123: "<u2", 5125: "<u4", 5126: "<f4"}[a["componentType"]]
        width = {"SCALAR": 1, "VEC2": 2, "VEC3": 3, "VEC4": 4}[a["type"]]
        start = view.get("byteOffset", 0) + a.get("byteOffset", 0)
        size = np.dtype(dtype).itemsize * width
        stride = view.get("byteStride", size)
        raw = np.frombuffer(blob, np.uint8, stride * (a["count"] - 1) + size, start)
        raw = raw[(np.arange(a["count"])[:, None] * stride + np.arange(size)).ravel()]
        return np.frombuffer(raw.tobytes(), dtype).reshape(a["count"], width)

    def local(node):
        if "matrix" in node: return np.array(node["matrix"], float).reshape(4, 4).T
        M = np.eye(4)
        x, y, z, w = node.get("rotation", (0, 0, 0, 1))
        M[:3, :3] = np.array(((1 - 2 * (y * y + z * z), 2 * (x * y - z * w), 2 * (x * z + y * w)),
                              (2 * (x * y + z * w), 1 - 2 * (x * x + z * z), 2 * (y * z - x * w)),
                              (2 * (x * z - y * w), 2 * (y * z + x * w), 1 - 2 * (x * x + y * y)))) * node.get("scale", (1, 1, 1))
        M[:3, 3] = node.get("translation", (0, 0, 0))
        return M

    out = []

    def walk(i, parent):
        node = js["nodes"][i]; M = parent @ local(node)
        if "mesh" in node:
            for prim in js["meshes"][node["mesh"]]["primitives"]:
                if prim.get("mode", 4) != 4: continue
                pos = read(prim["attributes"]["POSITION"]).astype(float) @ M[:3, :3].T + M[:3, 3]
                idx = read(prim["indices"]).ravel().astype(int) if "indices" in prim else np.arange(len(pos))
                idx = idx.reshape(-1, 3)
                tri = _to_game(pos[idx])
                if "NORMAL" in prim["attributes"]:
                    nr = read(prim["attributes"]["NORMAL"]).astype(float) @ np.linalg.inv(M[:3, :3])
                    nrm = unit(_to_game(nr[idx]))
                else:
                    nrm = _flat(tri)
                m = prim.get("material")
                out.append((tri, nrm, "" if m is None else js["materials"][m].get("name", "")))
        for c in node.get("children", []): walk(c, M)

    scenes = js.get("scenes")
    roots = scenes[js.get("scene", 0)]["nodes"] if scenes else range(len(js.get("nodes", [])))
    for i in roots: walk(i, np.eye(4))
    return out


# ====================================================================== the interface
class Piece:
    def __init__(self, **kw):
        self.__dict__.update(kw)


def load(name):
    """studio/garments/<name>.json (or a path)."""
    path = pathlib.Path(name)
    if path.suffix != ".json": path = STUDIO / "garments" / f"{name}.json"
    spec = json.loads(path.read_text(encoding="utf-8"))
    spec.setdefault("name", path.stem)
    return spec


def values(spec, params=None):
    """{name: number}: the spec's slider values with `params` on top."""
    p = {k: float(v["value"]) for k, v in spec.get("params", {}).items()}
    for k, v in (params or {}).items():
        if k not in p: raise KeyError(f"{spec.get('name')}: no parameter {k}")
        p[k] = float(v["value"] if isinstance(v, dict) else v)
    return p


def build(spec, body, params=None, wearer=None):
    """spec (dict or name) -> Piece on this body."""
    if isinstance(spec, str): spec = load(spec)
    replaces = spec.get("replaces")
    slot = spec.get("slot") or ITEM_SLOT.get(replaces, "top")
    gear = spec.get("gear", {}).get("id", "auto")
    gear = GEAR.get(replaces, 0) if gear == "auto" else int(gear)
    if not 0 <= gear <= 11: raise ValueError(f"gear {gear}: 0..11")
    b = body if isinstance(body, Body) else Body(body, GEAR.get(replaces, 0))
    spec.setdefault("shape", {})
    mesh = Mesh(slot)
    TEMPLATES[spec["template"]](mesh, b, values(spec, params), spec)
    pos, nrm, pat, mat = mesh.arrays()

    w = spec.get("weights", {})
    bones = w.get("bones", ["Chest", "Clavicle.L", "Clavicle.R"])
    where = pos if w.get("mode", "follow") != "rigid" else np.broadcast_to(np.array(w.get("at", pos.mean(0)), float), pos.shape)
    uq, inv = np.unique(np.round(where, 3), axis=0, return_inverse=True)
    ids, ww = transfer_weights(uq, b, bones, w.get("near", 8))
    ids, ww = ids[inv.ravel()], ww[inv.ravel()]

    wearer = wearer or getattr(body, "name", None)
    colors = spec.get("colors", {})
    amp = np.ones(len(SLOTS))
    for i, s in enumerate(SLOTS):
        entry = dict(colors.get(s, {}), **colors.get(wearer, {}).get(s, {}))
        amp[i] = entry.get("amp", 1.0)

    rows = np.zeros((len(pos), 17))
    rows[:, :3], rows[:, 3:6] = pos, nrm
    rows[:, 6] = (mat + 0.5) / len(SLOTS) + 2 * gear
    rows[:, 7] = 0.5 + np.clip(pat * amp[mat], -0.5, 0.5)
    rows[:, 8:12], rows[:, 12:16] = ids, ww
    first = ids[::3, 0]                                      # as the builder: the first corner's main bone, per triangle
    rows[:, 16] = np.repeat(first, 3)
    if not np.isfinite(rows).all(): raise ValueError(f"{spec.get('name')}: the build made non-numbers")
    return Piece(name=spec.get("name"), rows=rows.astype(np.float32), slot=slot, gear=gear, replaces=replaces, spec=spec,
                 colors=spec.get("colors", {}))
