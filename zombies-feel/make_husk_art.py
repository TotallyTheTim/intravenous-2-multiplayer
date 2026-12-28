"""Draws the fungal growths the zombies wear: files/husk/growth.png, a grid of 48 px cells read by files/husk.lua.
Original art, generated from overlapping lumps. 1 px = 1 world px, the zombie faces up, the head (or body) centre is the cell centre."""
import pathlib
import numpy as np
from PIL import Image

C, COLS, ROWS = 48, 6, 4
rng = np.random.default_rng(7)
yy, xx = np.mgrid[0:C, 0:C] + 0.0
xx -= C / 2 - 0.5; yy -= C / 2 - 0.5
hexs = lambda s: np.array([[int(h[i:i + 2], 16) for i in (0, 2, 4)] for h in s.split()])
RAMP = {  # dark crevice -> wet highlight
    "ochre": hexs("1c1016 432120 6b3f2a 93693a bd9553 e0cb93"),
    "pale": hexs("1f151b 4b3437 7c5b52 a98a72 cdb392 ecdcbc"),
    "meat": hexs("18080f 42101c 70202a 9c3a3c c46a60 e6a895"),
    "grey": hexs("17121a 372a31 5a454a 806662 a68b7c ccb59c"),
    "bone": hexs("20120f 4a3428 72593f 917a58 a8946e bba983"),
    "tip": hexs("300810 6e141a a82a22 d8502e f08850 ffd090"),
    "pus": hexs("4a2018 8a4a28 c09040 e4cc60 f4ec98 ffffe0"),
}


def lumps(parts):
    """parts: (x, y, z, r, ramp). The highest lump wins a pixel; where two meet, the seam goes dark."""
    n = len(parts)
    h = np.full((n, C, C), -99.0); nz = np.zeros((n, C, C))
    for i, (x, y, z, r, _) in enumerate(parts):
        q = 1 - ((xx - x) ** 2 + (yy - y) ** 2) / (r * r)
        inside = q > 0
        nz[i][inside] = np.sqrt(q[inside]); h[i][inside] = z + r * nz[i][inside]
    top = h.argmax(0); best = h.max(0); mask = best > -50
    second = np.sort(h, 0)[-2] if n > 1 else np.full((C, C), -99.0)
    s = np.take_along_axis(nz, top[None], 0)[0]
    zs = np.array([p[2] for p in parts])[top]
    tone = 0.1 + s * 3.0 + np.clip(zs * 0.32, -0.8, 1.5) - 1.7 * ((best - second) < 0.6)  # high lumps catch the light, the rim falls off
    tone += rng.normal(0, 0.28, (C, C))
    idx = np.clip(np.round(tone), 0, 5).astype(int)
    pal = np.stack([RAMP[p[4]] for p in parts])
    img = np.zeros((C, C, 4), np.uint8)
    img[..., :3] = pal[top, idx]; img[..., 3] = 255 * mask
    img[~mask] = 0
    return img


def outline(img, col=(20, 12, 18)):
    a = img[..., 3] > 0
    e = np.zeros_like(a)
    e[1:] |= a[:-1]; e[:-1] |= a[1:]; e[:, 1:] |= a[:, :-1]; e[:, :-1] |= a[:, 1:]
    img[e & ~a] = (*col, 255)
    return img


def over(a, b):
    m = b[..., 3] > 0
    a = a.copy(); a[m] = b[m]
    return a


def bloom(cx, cy, rx, ry, n, ramp, lo=2.0, hi=3.7, dome=5.0, raw=0.14):
    """cauliflower: small lobes packed over a dome"""
    out, tries = [], 0
    while len(out) < n and tries < 4000:
        tries += 1
        a, d = rng.uniform(0, 2 * np.pi), np.sqrt(rng.uniform(0, 1))
        x, y, r = np.cos(a) * d * rx, np.sin(a) * d * ry, rng.uniform(lo, hi)
        if all((x - p[0] + cx) ** 2 + (y - p[1] + cy) ** 2 > (0.62 * (r + p[3])) ** 2 for p in out):
            out.append((cx + x, cy + y, dome * (1 - d * d) + rng.uniform(-0.6, 0.6), r, "meat" if rng.random() < raw else ramp))
    return [(cx, cy, -3, min(rx, ry) * 0.95, ramp)] + out


def limb(x, y, ang, length, r0, r1, ramp, curl=0.0, wob=0.35, z=0.0, tip=None, knob=0.0):
    out, t = [], 0.0
    ph = rng.uniform(0, 6)
    while t < length:
        k = t / length
        r = r0 + (r1 - r0) * k + knob * max(0, np.sin(t * 1.5 + ph))
        out.append((x, y, z + k * 1.5, max(0.75, r), tip if tip and k > 0.74 else ramp))
        ang += curl / length + rng.normal(0, wob) * 0.3
        x += np.cos(ang) * 0.9; y += np.sin(ang) * 0.9; t += 0.9
    return out


def dots(img, pts, col):
    for x, y in pts:
        i, j = int(round(y + C / 2 - 0.5)), int(round(x + C / 2 - 0.5))
        if 0 <= i < C and 0 <= j < C: img[i, j] = (*col, 255)
    return img


def quills(img, cx, cy, r0, r1, n, a0=0.0, a1=2 * np.pi, col=(38, 24, 28)):
    """stiff hairs poking out from under a lump"""
    q = np.zeros_like(img)
    for a in np.linspace(a0, a1, n, endpoint=False) + rng.normal(0, 0.16, n):
        L = rng.uniform(r0 + 1, r1)
        dots(q, [(cx + np.cos(a) * d, cy + np.sin(a) * d) for d in np.arange(r0 - 3, L, 0.7)], col)
    return over(q, img)


def pustules(img, n, r=1.5):
    ys, xs = np.nonzero(img[..., 3])
    for k in rng.choice(len(ys), n, replace=False):
        x, y = xs[k] - C / 2 + 0.5, ys[k] - C / 2 + 0.5
        img = over(img, lumps([(x, y, 0, r + 1.0, "meat")])); img = over(img, lumps([(x, y, 1.5, r, "pus")]))
    return img


def maw(img, cx, cy, rx, ry, teeth):
    """wet hole with teeth round the rim"""
    d = ((xx - cx) / rx) ** 2 + ((yy - cy) / ry) ** 2
    img = img.copy()
    img[d < 1.9] = (*RAMP["meat"][2], 255); img[(d < 1.9) & (yy < cy)] = (*RAMP["meat"][3], 255)
    img[d < 1.0] = (24, 4, 12, 255)
    for a in np.linspace(0, 2 * np.pi, teeth, endpoint=False) + 0.2:
        dots(img, [(cx + np.cos(a) * (rx + 0.2), cy + np.sin(a) * (ry + 0.2))], RAMP["bone"][4])
    return img


def heads():
    U = -np.pi / 2
    # a 24 x 10 px body has to stay readable underneath: the mass is about as wide as the shoulders' inner half
    a = outline(lumps(bloom(-1, 0.5, 6, 5.4, 19, "ochre", 1.7, 3.0)))
    yield quills(maw(a, 0.5, -2.2, 2.9, 0.9, 0), -1, 0.5, 7, 10.5, 11)
    b = lumps(bloom(1.5, -1, 7, 6, 24, "ochre", 1.5, 3.3) + bloom(-6.5, 2.5, 2.8, 2.6, 6, "ochre", 1.2, 2.1, 2))
    yield quills(pustules(outline(b), 2, 1.2), 1.5, 0, 8, 12, 8, 0.2, 2.8)
    t = lumps(bloom(-4.8, 0, 4.4, 4.8, 13, "ochre", 1.5, 2.7) + bloom(5, -1, 4, 4.4, 11, "ochre", 1.5, 2.7) + [(0, 1, -1, 3, "meat")])
    yield quills(maw(outline(t), 0.2, -0.8, 1.3, 3.6, 9), 0, 1, 7, 10, 9, 0.3, 2.9)
    f = bloom(0, 1.5, 4.8, 3.8, 12, "ochre", 1.3, 2.3, 2)  # a hand that is a head
    for k, an in enumerate((-2.95, -2.25, -1.6, -0.95, -0.2)):
        f += limb(np.cos(an) * 4, 0.5 + np.sin(an) * 3.4, an, (7, 11, 12, 10, 8)[k], 1.5, 1.15, "ochre", (0.5, 0.3, -0.2, -0.4, -0.6)[k], 0.1, 1, None, 0.35)
    yield maw(outline(lumps(f)), 0, 2, 2.6, 0.9, 5)
    g = outline(lumps(bloom(0.5, 0, 5.6, 5.2, 24, "grey", 1.2, 2.3)))
    yield quills(pustules(g, 3, 1.1), 0.5, 0, 6, 9.5, 14)
    s = []  # skull split open like a pod
    for side in (-1, 1):
        s += [(side * (3.4 + np.sin(k * 0.5)), -5 + k * 1.25, 1 - abs(k - 4) * 0.3, 2.4 - abs(k - 4) * 0.18, "pale" if k % 3 else "meat") for k in range(9)]
    s = maw(outline(lumps(s)), 0, 0, 1.9, 4.8, 12)
    tong = lumps(limb(0, 2, U, 12, 1.2, 0.75, "meat", 0.9, 0.5, 3))
    yield over(s, outline(tong, (60, 10, 22)))


def under():  # drawn below the head mass: roots, feelers. Sways.
    for n, L, ramp in ((6, 13, "ochre"), (5, 15, "pale"), (8, 11, "meat")):
        p = []
        for a in np.linspace(0.1, np.pi - 0.1, n) + rng.normal(0, 0.12, n):
            p += limb(np.cos(a) * 4, np.sin(a) * 2, a, L * rng.uniform(0.6, 1), 1.4, 0.75, ramp, rng.uniform(-1.6, 1.6), 0.6)
        yield outline(lumps(p))
    p = []  # red-tipped stalks
    for a, L in ((-1.9, 17), (-1.25, 14), (-2.6, 9), (-0.5, 10)):
        p += limb(np.cos(a) * 3, np.sin(a) * 3, a, L, 1.5, 1.2, "grey", rng.uniform(-0.7, 0.7), 0.35, 0, "tip")
    yield outline(lumps(p))
    yield outline(lumps(sum((limb(sx * 8, 0, a, 15, 1.9, 0.9, "ochre", sx * -1.1, 0.4) for sx, a in ((-1, -2.3), (1, -0.8), (1, -0.2))), [])))
    b = lumps([(np.cos(a) * 5.2, np.sin(a) * 4.6, rng.uniform(0, 1), rng.uniform(1.7, 2.9), "meat" if i % 3 else "ochre") for i, a in enumerate(np.arange(0, 6.2, 0.62))])
    b = maw(outline(b), 0, 0, 3.4, 2.9, 0)  # what a head shot leaves
    yield dots(b, [(-3, -2), (-2, -3), (3, 1), (2, 3), (-3, 2)], RAMP["bone"][4])


def backs():  # body space, spine along y, squashed by husk.lua when the body stands
    yield outline(lumps(bloom(-7.5, -3, 4.6, 5.5, 13, "ochre", 1.4, 2.8, 2.5) + bloom(-3, 5, 3, 4, 6, "ochre", 1.2, 2, 1)))
    s = [(np.sin(k * 0.6) * 0.8, -9 + k * 2.3, 2, 1.7, "bone") for k in range(9)]
    r = sum((limb(sx * 1.5, -6 + k * 3.4, 0.25 if sx > 0 else np.pi - 0.25, 7.5 - k * 0.5, 1.0, 0.8, "bone", sx * 0.5, 0.05, 1) for k in range(5) for sx in (-1, 1)), [])
    bed = [(rng.uniform(-6, 6), rng.uniform(-9, 9), -2.5, rng.uniform(2, 3.3), "meat") for _ in range(34)]
    yield outline(lumps(bed + r + s))
    yield pustules(outline(lumps(bloom(7, -4, 4.6, 5, 12, "ochre", 1.3, 2.9, 2.5) + limb(5, 0, 1.9, 13, 2.0, 0.8, "ochre", 0.6, 0.4))), 3, 1.2)
    p = [(rng.normal(0, 4.4), rng.uniform(-9, 9), rng.uniform(-1, 1), rng.uniform(1.1, 2.4), "grey" if rng.random() < 0.7 else "meat") for _ in range(38)]
    yield quills(pustules(outline(lumps(p)), 5, 1.1), 0, 0, 8, 13, 12)


def wounds():
    for n in (4, 6, 8):
        p = [(rng.normal(0, 1.7), rng.normal(0, 1.4), rng.uniform(-1, 0.6), rng.uniform(1.2, 2.2), "meat") for _ in range(n)]
        w = outline(lumps(p), (58, 8, 18))
        yield dots(w, [(x, y) for x in range(-2, 3, 2) for y in (-1, 0)][: n - 2], RAMP["bone"][4])


if __name__ == "__main__":
    atlas = np.zeros((ROWS * C, COLS * C, 4), np.uint8)
    for r, row in enumerate((heads, under, backs, wounds)):
        for c, img in enumerate(row()):
            assert not (img[0, :, 3].any() or img[-1, :, 3].any() or img[:, 0, 3].any() or img[:, -1, 3].any()), (r, c, "touches the cell edge")
            atlas[r * C:(r + 1) * C, c * C:(c + 1) * C] = img
    out = pathlib.Path(__file__).resolve().parent / "files" / "husk" / "growth.png"
    out.parent.mkdir(exist_ok=True)
    Image.fromarray(atlas).save(out)
    print(out, atlas.shape)
