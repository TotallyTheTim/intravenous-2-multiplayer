"""Muscle definition for the body, a function of the REST mesh only (so it rides the skinning and never swims).
Two parts: sculpt() moves corners along their normals (game pixels) and bends the normals to match; tone() is the
painted light and shade, one number per corner, added to the light like the clothes' pattern (swarm/colour/detail.py).
The body faces -y, +x is its left, z is up (crown 51). Lines are at least about a game pixel wide."""
import numpy as np
import steve_gear as R, steve_head as SH, body as B

TORSO = ("Hips", "Spine", "Chest", "Clavicle.L", "Clavicle.R", "Neck")
ARMS = ("UpperArm.L", "UpperArm.R", "ForeArm.L", "ForeArm.R")
LEGS = ("UpperLeg.L", "UpperLeg.R", "LowerLeg.L", "LowerLeg.R")
SH_, EL, WR = np.array((7.7, 0.5, 40.3)), np.array((12.5, 0.8, 33.3)), np.array((16.2, -0.3, 26.9))
HIP, KNEE, ANKLE = np.array((3.2, 0.3, 26.3)), np.array((4.9, 0.0, 14.8)), np.array((7.8, 2.0, 2.8))

def smooth(x): x = np.clip(x, 0, 1); return x * x * (3 - 2 * x)
def near(d, half): return smooth(1 - np.abs(d) / half)
def span(v, lo, hi, soft=0.8): return smooth((v - lo) / soft + 0.5) * smooth((hi - v) / soft + 0.5)
def blob(dx, dz): return smooth(1 - (dx * dx + dz * dz))                # 1 at the middle, 0 at the ellipse's edge
def seg(x, z, a, b):
    """distance in the x-z plane to the stroke a-b."""
    a, b = np.array(a, float), np.array(b, float); d = b - a; p = np.stack([x, z], -1) - a
    t = np.clip(p @ d / (d @ d), 0, 1)
    return np.linalg.norm(p - t[..., None] * d, axis=-1)

def limb(q, a, b):
    """q (mirrored to the left side): pixels along a->b, and the angle round it: 0 front, +pi/2 outer, pi back."""
    d = b - a; length = np.linalg.norm(d); d = d / length
    u = (q - a) @ d; r = q - a - u[:, None] * d
    front = np.array((0.0, -1.0, 0.0)); front = front - (front @ d) * d; front /= np.linalg.norm(front)
    out = np.cross(front, d); out = out if out[0] > 0 else -out
    return u, np.arctan2(r @ out, r @ front), length

def around(th, at): return np.angle(np.exp(1j * (th - at)))             # signed angle from `at`

def fields(p, n, group):
    """height (pixels, outward) and tone (light) at rest points p with rest normals n; group: 0 torso, 1 arm, 2 leg."""
    h = np.zeros(len(p)); t = np.zeros(len(p))
    x, y, z = p.T; ax = np.abs(x); q = np.stack([ax, y, z], 1)

    # ----- trunk -----
    m = group == 0
    front = smooth((-n[:, 1] + 0.15) / 0.5) * m; back = smooth((n[:, 1] + 0.15) / 0.5) * m
    # chest: two slabs, a firm line under each and down the breastbone
    pec = blob((ax - 3.2) / 3.5, (z - 38.3) / 2.6)
    low = 36.1 + 0.09 * np.clip(ax - 3.0, -3, 4) ** 2                       # the under edge curves up to the armpit
    h += front * (0.75 * smooth(pec * 1.7) * smooth((z - low) / 0.9 + 0.3))
    t += front * (0.16 * blob((ax - 3.2) / 2.6, (z - 38.7) / 1.6) - 0.50 * near(z - low + 0.15, 0.85) * span(ax, 0.3, 6.0))
    t += front * -0.34 * near(ax, 0.75) * span(z, 36.0, 40.6); h += front * -0.28 * near(ax, 0.9) * span(z, 35.8, 40.6)
    # collar bones
    cb = z - (41.0 + 0.10 * ax)
    h += front * 0.22 * near(cb, 0.7) * span(ax, 0.8, 6.0); t += front * (0.14 * near(cb, 0.6) - 0.16 * near(cb + 0.9, 0.7)) * span(ax, 0.8, 6.0)
    # abdomen: middle line, two side lines, three cross lines, the blocks between slightly raised
    belly = span(z, 29.6, 35.6)
    t += front * belly * (-0.34 * near(ax, 0.75) - 0.24 * near(ax - (2.55 + 0.12 * (z - 32)), 0.75))
    h += front * belly * -0.20 * near(ax, 0.8)
    for zz in (34.2, 32.3, 30.4):
        t += front * -0.20 * near(z - zz, 0.65) * span(ax, 0.3, 2.3)
        h += front * -0.09 * near(z - zz, 0.7) * span(ax, 0.3, 2.3)
    for zz in (35.1, 33.25, 31.35):
        b = blob((ax - 1.35) / 1.25, (z - zz) / 0.95); h += front * 0.20 * b; t += front * 0.10 * b
    # flanks: the oblique's line running down to the hip
    t += m * -0.22 * near(seg(ax, z, (5.6, 34.5), (3.6, 30.0)), 0.8) * smooth((-n[:, 1] + 0.6) / 0.5)
    # back: spine furrow, the long muscles beside it, shoulder blades, the wing's lower edge, the neck-to-shoulder slope
    spine = span(z, 29.0, 41.0, 1.2)
    t += back * -0.42 * near(x, 0.85) * spine; h += back * -0.40 * near(x, 1.2) * spine
    h += back * 0.32 * near(ax - 1.45, 1.2) * span(z, 29.3, 35.5, 1.5); t += back * 0.10 * near(ax - 1.45, 1.0) * span(z, 29.5, 35.0, 1.5)
    blade = blob((ax - 3.7) / 2.5, (z - 38.2 - 0.25 * (ax - 3.7)) / 2.0)
    h += back * 0.55 * blade; t += back * 0.18 * blade
    t += back * -0.36 * near(seg(ax, z, (1.5, 39.3), (3.3, 35.9)), 0.8)    # inner edge of the blade
    t += back * -0.30 * near(seg(ax, z, (3.3, 35.9), (6.4, 37.2)), 0.8)    # under it
    t += back * -0.24 * near(seg(ax, z, (6.6, 36.2), (2.0, 30.8)), 0.85)   # the lat
    h += back * 0.22 * blob((ax - 4.6) / 2.2, (z - 34.8) / 2.6)
    h += m * 0.40 * blob((ax - 3.0) / 3.0, (z - 41.9) / 1.6) * smooth((y + 0.8) / 1.5)
    t += back * -0.18 * near(seg(ax, z, (6.0, 41.0), (0.6, 35.0)), 0.75)   # trapezius, lower border
    # neck: the two cords down to the breastbone, the hollow between
    neck = near(seg(ax, z, (1.7, 44.4), (0.45, 41.9)), 0.6) * smooth((-y + 0.9) / 1.2) * m
    h += 0.16 * neck; t += 0.12 * neck - 0.18 * m * blob(x / 0.8, (z - 42.0) / 0.8) * (y < 0)
    # seat: the cleft and the fold under it (mostly under the briefs)
    t += back * -0.25 * near(x, 0.6) * span(z, 24.0, 27.8); h += back * 0.15 * blob((ax - 2.3) / 2.2, (z - 26.2) / 2.3)

    # ----- arms -----
    m = group == 1
    u, th, upper = limb(q, SH_, EL); v, tf, fore = limb(q, EL, WR)
    lw = m * smooth((u - upper) / 2.4 + 0.5); up = m * (1 - smooth((u - upper) / 2.4 + 0.5))
    notin = smooth((np.cos(around(th, np.pi / 2)) + 0.75) / 0.6)            # the deltoid wraps all but the armpit side
    delt = blob((u - 1.1) / 3.0, 0)
    h += up * 0.62 * delt * notin; t += up * 0.16 * blob((u - 0.9) / 2.0, 0) * notin
    edge = 3.9 - 1.5 * (1 - np.cos(around(th, np.pi / 2)))                  # its lower edge, a V with the point outside
    t += up * -0.42 * near(u - edge, 0.85) * notin; h += up * -0.14 * near(u - edge, 0.9) * notin
    bi = blob((u - 5.3) / 2.5, around(th, -0.15) / 1.5); tri = blob((u - 4.6) / 2.9, around(th, np.pi - 0.1) / 1.6)
    h += up * (0.48 * bi + 0.42 * tri); t += up * (0.14 * bi + 0.10 * tri)
    for side in (1.45, -1.55):                                              # the furrow between them
        t += up * -0.26 * near(around(th, side), 0.55) * span(u, 3.6, 7.6)
    t += up * -0.22 * near(u - upper + 0.3, 0.8) * (np.cos(th) > 0.3)       # inside of the elbow
    belly = blob((v - 1.9) / 3.0, 0)
    h += lw * (0.42 * belly * (0.7 + 0.3 * np.cos(around(th, 1.2))) - 0.10 * blob((v - 6.6) / 2.0, 0))
    t += lw * 0.12 * belly * blob(around(tf, 1.2) / 2.0, 0)
    t += lw * -0.24 * near(around(tf, 0.1), 0.6) * span(v, 0.8, 5.5) - lw * 0.20 * near(around(tf, 2.6), 0.6) * span(v, 0.8, 6.0)

    # ----- legs -----
    m = group == 2
    u, th, thigh = limb(q, HIP, KNEE); v, tc, shin = limb(q, KNEE, ANKLE)
    lw = m * smooth((u - thigh) / 2.4 + 0.5); up = m * (1 - smooth((u - thigh) / 2.4 + 0.5))
    rect = blob((u - 4.8) / 5.0, around(th, 0.05) / 1.1); outer = blob((u - 6.0) / 5.0, around(th, 1.35) / 1.1)
    drop = blob((u - 9.0) / 2.4, around(th, -0.75) / 1.0); ham = blob((u - 5.5) / 5.0, around(th, np.pi) / 1.5)
    h += up * (0.45 * rect + 0.30 * outer + 0.35 * drop + 0.30 * ham); t += up * (0.14 * rect + 0.10 * drop)
    t += up * -0.30 * near(around(th, 0.72), 0.42) * span(u, 2.5, 9.5)       # front / outer
    t += up * -0.28 * near(around(th, -0.65 + 0.07 * (u - 6)), 0.42) * span(u, 2.5, 8.0)    # front / inner
    t += up * -0.24 * near(around(th, np.pi), 0.4) * span(u, 4.0, 10.5)     # hamstrings
    cap = blob((u - thigh) / 1.3, around(th, 0) / 0.9) + 0
    h += m * 0.12 * cap; t += m * 0.14 * cap
    for off, depth in ((-1.7, -0.22), (1.6, -0.24)):
        t += m * depth * near(u - thigh - off, 0.8) * (np.cos(th) > 0.2)
    inner = blob((v - 3.4) / 3.3, around(tc, np.pi + 0.55) / 1.3); lat = blob((v - 2.9) / 2.8, around(tc, np.pi - 0.6) / 1.2)
    h += lw * (0.50 * inner + 0.40 * lat - 0.08 * blob((v - 10.0) / 3.0, 0)); t += lw * 0.16 * (inner + lat)
    t += lw * -0.34 * near(around(tc, np.pi), 0.34) * span(v, 1.5, 6.0)     # between the two heads
    t += lw * -0.26 * near(v - 6.4 + 0.8 * np.cos(around(tc, np.pi + 0.5)), 0.9) * (np.cos(tc) < -0.2)
    t += lw * -0.24 * near(around(tc, 0.75), 0.4) * span(v, 2.0, 10.0); h += lw * 0.18 * near(around(tc, 0.1), 0.5) * span(v, 1.5, 11.0)
    return h, np.clip(t, -0.5, 0.35)

def shares(rows):
    """per corner, how much of it is trunk, arm and leg (head, hands and feet count for none): from its bone weights,
    so the muscles fade from one into the next instead of stepping."""
    W = np.zeros((len(rows), 32)); i = np.arange(len(rows))
    for k in range(4): np.add.at(W, (i, rows[:, 8 + k].astype(int)), rows[:, 12 + k])
    return np.stack([W[:, [B.B[n] for n in names]].sum(1) for names in (TORSO, ARMS, LEGS)], 1)

def weld(rows):
    """corners at the same place get one normal, group and field value, so nothing cracks."""
    _, first, inv = np.unique(np.round(rows[:, :3], 3), axis=0, return_index=True, return_inverse=True)
    return first, inv.ravel()

def mean_at(inv, value):
    out = np.zeros((inv.max() + 1, *value.shape[1:])); np.add.at(out, inv, value)
    count = np.bincount(inv).reshape(-1, *[1] * (value.ndim - 1))
    return out / count

def surface_normals(pos, inv):
    tri = pos.reshape(-1, 3, 3); f = np.cross(tri[:, 1] - tri[:, 0], tri[:, 2] - tri[:, 0])
    out = np.zeros((inv.max() + 1, 3)); np.add.at(out, inv, np.repeat(f, 3, 0))
    return (out / np.maximum(np.linalg.norm(out, axis=1, keepdims=True), 1e-9))[inv]

def evaluate(rows):
    """height and tone per corner of bare-body rows."""
    first, inv = weld(rows)
    n = mean_at(inv, rows[:, 3:6]); n /= np.maximum(np.linalg.norm(n, axis=1, keepdims=True), 1e-9)
    share = mean_at(inv, shares(rows)); p = rows[first, :3]
    h = np.zeros(len(p)); t = np.zeros(len(p))
    for group in range(3):
        hh, tt = fields(p, n, np.full(len(p), group)); h += share[:, group] * hh; t += share[:, group] * tt
    return h[inv], t[inv], n[inv], inv

def refine(rows):
    """legs and forearms in smaller triangles too (the trunk and arms already are: wardrobe_lib.fine)."""
    return SH.finer(rows, np.isin(R.dominant(rows.reshape(-1, 3, 17)), LEGS + ("ForeArm.L", "ForeArm.R")))

def edges_of(tri):
    return np.sort(np.concatenate([tri[:, [0, 1]], tri[:, [1, 2]], tri[:, [2, 0]]]), axis=1)

def soften_shoulders(rows, rounds=60, reach=6.0):
    """wider blend between chest, collar bone and upper arm: weights averaged over the mesh's neighbours, fully within
    reach/2 of each shoulder joint, fading out at reach. No bone is added; four per corner stay."""
    first, inv = weld(rows); v = rows[first]; pos = v[:, :3]
    W = np.zeros((len(v), 32)); i = np.arange(len(v))
    for k in range(4): np.add.at(W, (i, v[:, 8 + k].astype(int)), v[:, 12 + k])
    e = edges_of(inv.reshape(-1, 3)); e = np.unique(e[e[:, 0] != e[:, 1]], axis=0)
    share = smooth(2 - 2 * np.linalg.norm(np.abs(pos * (1, 0, 0)) + pos * (0, 1, 1) - SH_, axis=1) / reach)[:, None]
    count = np.bincount(e.ravel(), minlength=len(v))[:, None]
    for _ in range(rounds):
        total = np.zeros_like(W); np.add.at(total, e[:, 0], W[e[:, 1]]); np.add.at(total, e[:, 1], W[e[:, 0]])
        W = W + share * 0.8 * (total / np.maximum(count, 1) - W)
    top = np.argsort(-W, axis=1)[:, :4]; w = np.take_along_axis(W, top, 1); w /= w.sum(1, keepdims=True)
    out = rows.copy(); out[:, 8:12] = np.where(w > 0, top, 0)[inv]; out[:, 12:16] = w[inv]
    return out

def hanging(rows):
    """corners lying in the middle of a coarser neighbour's edge (the body is not split evenly): (corner, end, end, t)."""
    first, inv = weld(rows); pos = rows[first, :3]; e = edges_of(inv.reshape(-1, 3)); e = e[e[:, 0] != e[:, 1]]
    e, c = np.unique(e, axis=0, return_counts=True); op = e[c == 1]
    verts = np.unique(op); a, b = pos[op[:, 0]], pos[op[:, 1]]; ab = b - a; l2 = np.maximum((ab * ab).sum(1), 1e-12)
    found = []
    for k in range(0, len(verts), 500):
        p = pos[verts[k:k + 500]][:, None]
        t = ((p - a) * ab).sum(-1) / l2; d = np.linalg.norm(a + t[..., None] * ab - p, axis=-1)
        d[(t < 0.02) | (t > 0.98)] = 9
        j = d.argmin(1)
        for r in np.nonzero(d[np.arange(len(j)), j] < 0.02)[0]:
            found.append((verts[k + r], op[j[r], 0], op[j[r], 1], t[r, j[r]], np.sqrt(l2[j[r]])))
    return inv, first, sorted(found, key=lambda f: -f[4])

def stitch(rows, tone, links):
    """hold each hanging corner on its neighbour's edge (place, normal, tone, weights): no cracks, at rest or posed."""
    inv, first, found = links
    v = rows[first].copy(); t = tone[first].copy()
    W = np.zeros((len(v), 32)); i = np.arange(len(v))
    for k in range(4): np.add.at(W, (i, v[:, 8 + k].astype(int)), v[:, 12 + k])
    for _ in range(2):
        for c, a, b, s, _l in found:
            v[c, :6] = v[a, :6] * (1 - s) + v[b, :6] * s; t[c] = t[a] * (1 - s) + t[b] * s; W[c] = W[a] * (1 - s) + W[b] * s
    top = np.argsort(-W, axis=1)[:, :4]; w = np.take_along_axis(W, top, 1); w /= w.sum(1, keepdims=True)
    out = rows.copy(); out[:, :6] = v[inv, :6]; out[:, 8:12] = np.where(w > 0, top, 0)[inv]; out[:, 12:16] = w[inv]
    out[:, 3:6] /= np.maximum(np.linalg.norm(out[:, 3:6], axis=1, keepdims=True), 1e-9)
    return out, t[inv]

def sculpt(rows, strength=0.6, bend=1.3, paint=0.65):
    """the muscles' shape; returns new rows and the tone per corner. bend: how much more the normals turn than the
    surface does (shape reads in the shading, the silhouette barely changes)."""
    links = hanging(rows)
    h, t, n, inv = evaluate(rows)
    out = rows.copy()
    before = surface_normals(rows[:, :3], inv)
    out[:, :3] += n * (h * strength)[:, None]
    turn = surface_normals(out[:, :3], inv) - before
    turn[np.sum(before * n, 1) < 0] *= -1                                    # faces wound the other way
    new = rows[:, 3:6] + bend * turn
    out[:, 3:6] = new / np.maximum(np.linalg.norm(new, axis=1, keepdims=True), 1e-9)
    return stitch(out, t * paint, links)
