"""Low-poly gun models with their own materials, and a small z-buffer rasteriser for them.
   Gun space, in game pixels: r = right, f = forward of the head's centre, z = up from the gun's line.
   python gunart.py  -> out/operator/gun_models.png (each model seen from above and from the side)"""
import math
import numpy as np
from PIL import Image, ImageDraw

RAMPS = {                                                    # darkest -> glint (metal tones as the game's guns use them)
    "steel":   [(16, 0, 24), (40, 44, 60), (70, 84, 86), (136, 163, 188), (181, 231, 203), (255, 255, 255)],
    "blued":   [(16, 0, 24), (40, 44, 60), (70, 84, 86), (102, 122, 142), (136, 163, 188), (181, 231, 203)],
    "polymer": [(16, 0, 24), (28, 30, 42), (40, 44, 60), (58, 68, 78), (70, 84, 86), (102, 122, 142)],
    "wood":    [(60, 26, 22), (86, 38, 24), (116, 58, 30), (168, 106, 46), (194, 136, 62), (226, 172, 92)],
    "glass":   [(16, 0, 24), (20, 56, 92), (34, 104, 148), (70, 168, 198), (150, 226, 236), (255, 255, 255)],
}
#               material: (left edge, right edge, lift of the inside)
EDGE = {"steel": (2, 1, 0), "blued": (2, 1, 1), "polymer": (2, 1, 1), "wood": (2, 1, 0), "glass": (2, 1, 0)}
WIDTH = 1.15                                                  # the edge tones sit inside the shape, so it needs the game's full 4 px
METAL = {"steel": 0.55, "blued": 0.4, "glass": 0.9, "wood": 0.12, "polymer": 0.1}     # how strong the glint is
NAMES = list(RAMPS)

def prism(mat, f0, f1, ring0, ring1=None):
    """extrude a cross-section [(r, z), ...] (counter-clockwise seen from the back) from f0 to f1, optionally tapering."""
    ring1 = ring1 or ring0; n = len(ring0); out = []
    a = [np.array((r, f0, z), float) for r, z in ring0]; b = [np.array((r, f1, z), float) for r, z in ring1]
    for i in range(n):
        j = (i + 1) % n; out += [(mat, a[i], b[i], b[j]), (mat, a[i], b[j], a[j])]
    for i in range(1, n - 1): out += [(mat, a[0], a[i], a[i + 1]), (mat, b[0], b[i + 1], b[i])]
    return out

def block(w, z0, z1, r=0.0, ch=0.5):
    """chamfered box section: the chamfers are what catch the light on one side and shade the other."""
    c = min(ch, w * 0.8, (z1 - z0) * 0.45)
    return [(r - w + c, z0), (r + w - c, z0), (r + w, z0 + c), (r + w, z1 - c), (r + w - c, z1), (r - w + c, z1), (r - w, z1 - c), (r - w, z0 + c)]
def ring(rad, z=0.0, r=0.0, n=10): return [(r + rad * math.cos(2 * math.pi * i / n - math.pi / 2), z + rad * math.sin(2 * math.pi * i / n - math.pi / 2)) for i in range(n)]
def B(mat, f0, f1, w, z0, z1, r=0.0, ch=0.5): return prism(mat, f0, f1, block(w, z0, z1, r, ch))
def C(mat, f0, f1, rad, z=0.0, r=0.0, rad1=None): return prism(mat, f0, f1, ring(rad, z, r), ring(rad1 or rad, z, r))
def marks(mat, at, w, z, r=0.0, length=0.7): return []      # cross-lines (serrations, rails, vents) read as notches at this size

def plate(mat, w, outline, r=0.0):
    """a side-view outline [(f, z), ...] given a thickness of 2w."""
    n = len(outline); L = [np.array((r - w, f, z), float) for f, z in outline]; R = [np.array((r + w, f, z), float) for f, z in outline]; out = []
    for i in range(n):
        j = (i + 1) % n; out += [(mat, L[i], R[i], R[j]), (mat, L[i], R[j], L[j])]
    for i in range(1, n - 1): out += [(mat, L[0], L[i], L[i + 1]), (mat, R[0], R[i + 1], R[i])]
    return out
def grip(f, z, mat="polymer", drop=5.2, w=1.1):          # raked pistol grip with a trigger and its guard in front
    return (plate(mat, w, [(f, z), (f + 2.6, z), (f + 1.2, z - drop), (f - 1.6, z - drop)])
            + plate("blued", 0.3, [(f + 2.6, z - 1.8), (f + 5.0, z - 1.8), (f + 5.0, z - 2.3), (f + 2.4, z - 2.3)])
            + plate("blued", 0.3, [(f + 4.5, z), (f + 5.0, z), (f + 5.0, z - 2.3), (f + 4.5, z - 2.3)])
            + plate("steel", 0.3, [(f + 3.2, z), (f + 3.8, z), (f + 3.3, z - 1.5), (f + 2.9, z - 1.3)]))

def p89():
    return (grip(8.6, -2.0) + B("polymer", 7.5, 17, 1.5, -2.4, -0.4) + B("steel", 8.5, 18.2, 2.0, -0.6, 1.2, ch=0.9) + C("blued", 18.2, 19.0, 0.9, 0.2)
            + marks("blued", (10.0, 11.4), 1.9, 1.25) + B("blued", 13.0, 15.6, 0.8, 1.0, 1.45, r=0.7, ch=0.1)          # serrations, ejection port
            + B("polymer", 8.6, 9.5, 0.6, 1.1, 1.9, r=-1.0) + B("polymer", 8.6, 9.5, 0.6, 1.1, 1.9, r=1.0) + B("steel", 17.0, 17.9, 0.5, 1.1, 1.9)
            + B("blued", 7.2, 8.6, 0.6, -0.2, 0.9))

def mk23():
    return (grip(8.6, -2.0, drop=5.6, w=1.2) + B("polymer", 7.5, 17, 1.6, -2.4, -0.4) + B("blued", 8.5, 18.0, 2.1, -0.6, 1.2, ch=0.9) + marks("polymer", (10.0, 11.4), 2.0, 1.25)
            + B("polymer", 13.0, 15.6, 0.8, 1.0, 1.45, r=0.7, ch=0.1) + B("steel", 16.6, 17.5, 0.5, 1.1, 1.9) + B("polymer", 8.6, 9.5, 1.6, 1.1, 1.8)
            + C("steel", 18.0, 18.8, 1.2, 0.2) + C("polymer", 18.8, 24.6, 2.0, 0.1) + C("blued", 24.6, 25.4, 1.6, 0.1))

def revolver():
    return (grip(8.2, -1.2, "wood", drop=5.0, w=1.3) + B("wood", 7.6, 10.2, 1.3, -1.6, 0.0, ch=0.9) + B("steel", 9.6, 14.6, 1.3, -1.6, 0.9) + C("steel", 10.6, 14.2, 2.7, -0.2)
            + B("blued", 11.0, 13.8, 0.35, 2.3, 2.7, r=-1.2, ch=0.1) + B("blued", 11.0, 13.8, 0.35, 2.3, 2.7, r=1.2, ch=0.1)       # flutes
            + C("steel", 14.2, 22.6, 1.35, 0.2) + B("blued", 14.2, 22.2, 0.45, 1.3, 1.9, ch=0.2) + B("steel", 21.4, 22.4, 0.45, 1.8, 2.5)
            + C("blued", 22.6, 23.2, 0.8, 0.2) + B("blued", 8.6, 10.0, 0.6, 0.4, 1.4))

def mp5():
    return (B("polymer", 2.0, 6.0, 1.9, -1.8, 0.4, ch=0.9) + C("blued", 6.0, 8.0, 0.9, -0.2) + C("blued", 7.6, 15.5, 1.9, 0.0)
            + B("polymer", 8.0, 9.4, 1.2, 1.4, 2.6) + marks("polymer", (10.6, 12.0), 0.8, 1.95) + B("steel", 13.6, 14.6, 1.0, 0.6, 1.6, r=-2.4)  # cocking handle
            + B("polymer", 14.6, 18.6, 2.3, -1.6, 1.0, ch=1.2) + marks("blued", (15.8, 17.2), 2.2, 1.05) + C("steel", 18.6, 20.5, 0.9, 0.2)
            + C("blued", 18.6, 19.6, 1.6, 0.6) + plate("blued", 0.9, [(12.0, -1.5), (14.2, -1.5), (15.4, -7.0), (13.2, -7.4)]) + grip(8.0, -1.4))

def m4():
    rail = marks("steel", [9.8 + 1.4 * i for i in range(4)], 0.9, 1.75, length=0.6)
    return (B("polymer", 2.0, 3.2, 2.2, -2.2, 0.6) + B("polymer", 3.2, 7.4, 1.8, -1.9, 0.4, ch=0.9) + C("blued", 7.4, 9.2, 1.0, 0.0)
            + B("blued", 9.0, 9.9, 2.6, 0.4, 1.3) + B("blued", 9.2, 15.2, 2.0, -1.2, 1.3, ch=0.8) + B("polymer", 9.4, 15.0, 0.9, 1.1, 1.7) + rail
            + B("polymer", 15.2, 21.4, 2.2, -1.8, 1.1, ch=1.3) + marks("blued", (16.4, 18.0, 19.6), 0.9, 1.2)
            + C("steel", 21.4, 25.0, 0.95, 0.1) + B("blued", 21.8, 22.8, 1.5, -0.5, 1.5) + C("blued", 25.0, 26.6, 1.3, 0.1) + plate("blued", 0.9, [(12.0, -1.0), (14.2, -1.0), (15.2, -6.8), (13.0, -7.0)]) + grip(8.2, -1.0))

def s870():
    return (grip(8.6, -1.2, "wood", drop=3.6) + prism("wood", 2.0, 8.8, block(2.3, -3.4, 0.4, ch=1.0), block(1.4, -1.6, 0.6, ch=0.8)) + B("polymer", 1.4, 2.2, 2.3, -2.4, 0.4)
            + B("steel", 8.8, 15.6, 2.1, -1.4, 1.0, ch=1.0) + B("blued", 11.4, 14.4, 0.8, 0.9, 1.35, r=0.9, ch=0.1) + B("steel", 8.8, 9.6, 0.6, 1.0, 1.6)
            + C("blued", 15.6, 26.0, 1.0, -1.0) + C("wood", 16.0, 22.4, 2.5, -0.9) + marks("wood", (17.2, 18.8, 20.4), 1.6, 1.0, r=-1.2, length=0.5)
            + C("steel", 15.6, 28.5, 1.15, 0.9) + B("steel", 27.4, 28.1, 0.45, 1.9, 2.5) + C("blued", 28.5, 28.9, 0.7, 0.9))

def r700():
    return (grip(8.6, -1.8, "wood", drop=3.4) + prism("wood", 1.6, 9.0, block(2.2, -4.0, 0.2, ch=1.0), block(1.5, -2.0, 0.2, ch=0.8)) + B("polymer", 1.0, 1.8, 2.2, -2.6, 0.2)
            + prism("wood", 9.0, 17.5, block(2.1, -2.2, 0.0, ch=1.0), block(1.5, -1.8, 0.0, ch=0.8)) + B("blued", 9.0, 15.0, 1.3, -0.4, 0.8)
            + C("steel", 15.0, 29.0, 1.05, 0.1) + C("blued", 29.0, 29.8, 1.3, 0.1) + B("steel", 9.6, 10.6, 1.7, 0.0, 0.8, r=2.7) + C("steel", 9.4, 10.8, 0.9, 0.2, 4.4)
            + B("blued", 10.0, 11.0, 0.8, 0.6, 2.0) + B("blued", 14.6, 15.6, 0.8, 0.6, 2.0)                              # scope rings
            + C("polymer", 7.6, 17.6, 1.35, 2.8) + C("polymer", 6.0, 8.2, 2.0, 2.8) + C("polymer", 16.4, 19.6, 1.5, 2.8, rad1=2.3)
            + C("glass", 19.6, 20.1, 1.8, 2.8) + B("steel", 11.8, 13.2, 0.8, 3.8, 4.5) + C("polymer", 11.8, 13.4, 0.8, 2.8, 1.9))

MODELS = {"p89": p89, "mk23": mk23, "revolver": revolver, "mp5": mp5, "m4": m4, "870": s870, "r700": r700}

def raster(tris, xy, depth, size):
    """tris projected to pixel coordinates xy (n,3,2) with depth (n,3); returns depth, material, normal per pixel."""
    W, H = size; Z = np.full((H, W), -1e9); M = np.full((H, W), -1); N = np.zeros((H, W, 3))
    for k, (mat, a, b, c) in enumerate(tris):
        p = xy[k]; x0, y0 = np.floor(p.min(0)).astype(int); x1, y1 = np.ceil(p.max(0)).astype(int)
        x0, y0, x1, y1 = max(x0, 0), max(y0, 0), min(x1, W), min(y1, H)
        if x1 <= x0 or y1 <= y0: continue
        d = (p[1, 1] - p[2, 1]) * (p[0, 0] - p[2, 0]) + (p[2, 0] - p[1, 0]) * (p[0, 1] - p[2, 1])
        if abs(d) < 1e-9: continue
        X, Y = np.meshgrid(np.arange(x0, x1) + 0.5, np.arange(y0, y1) + 0.5)
        u = ((p[1, 1] - p[2, 1]) * (X - p[2, 0]) + (p[2, 0] - p[1, 0]) * (Y - p[2, 1])) / d
        v = ((p[2, 1] - p[0, 1]) * (X - p[2, 0]) + (p[0, 0] - p[2, 0]) * (Y - p[2, 1])) / d
        w = 1 - u - v; inside = (u >= -1e-6) & (v >= -1e-6) & (w >= -1e-6)
        z = u * depth[k, 0] + v * depth[k, 1] + w * depth[k, 2]; win = inside & (z > Z[y0:y1, x0:x1])
        n = np.cross(b - a, c - a); n /= np.linalg.norm(n) + 1e-12
        if n @ ((a + b + c) / 3 - np.mean([t[1] for t in tris[max(k - 1, 0):k + 2]], axis=0)) < -1e9: n = -n
        Z[y0:y1, x0:x1][win] = z[win]; M[y0:y1, x0:x1][win] = NAMES.index(mat); N[y0:y1, x0:x1][win] = n
    return Z, M, N

LIGHT = np.array((-0.62, 0.22, 0.75)); LIGHT /= np.linalg.norm(LIGHT)          # from above, a little left and ahead
def shade(M, N, view=(0, 0, 1.0)):
    """level on the material's ramp for every pixel: diffuse steps plus a glint on metal."""
    view = np.array(view) / np.linalg.norm(view)
    N = np.where(((N @ view) < 0)[..., None], -N, N)                           # winding does not matter
    lam = np.clip(N @ LIGHT, 0, 1); half = LIGHT + view; half /= np.linalg.norm(half); spec = np.clip(N @ half, 0, 1) ** 14
    level = 0.6 + 3.3 * lam + np.array([METAL[n] for n in NAMES])[np.maximum(M, 0)] * spec * 2.6
    return np.clip(np.round(level), 0, 5).astype(int)
TABLE = np.array([RAMPS[n] for n in NAMES], np.uint8)

def layer(name, anchor, rot=None, pivot=0.0, S=64, SS=6, cover=0.42):
    """the gun as the sprite sees it: rgba and height per sprite pixel. anchor is in the exported frame's coordinates.
    Shaded like the game's guns: the edge pixels are the gun's own darker tones, with an unbroken stripe down the length."""
    tris = MODELS[name](); P = np.array([[a, b, c] for _, a, b, c in tris]) * (WIDTH, 1, 1)
    if rot is not None: P = (P - pivot) @ np.asarray(rot).T + pivot            # tilted and swung about the grip
    tris = [(t[0], *p) for t, p in zip(tris, P)]; P = P + anchor               # turned corners, so the light follows
    xy = np.stack([(P[..., 0] + S / 2) * SS, (S / 2 - P[..., 1]) * SS], -1)
    Z, M, N = raster(tris, xy, P[..., 2], (S * SS, S * SS)); level = shade(M, N)
    blk = lambda a: a.reshape(S, SS, S, SS, *a.shape[2:]).swapaxes(1, 2).reshape(S, S, SS * SS, *a.shape[2:])
    m, lv, z = blk(M), blk(level), blk(Z); cov = m >= 0; on = cov.mean(-1) >= cover
    mat = np.zeros((S, S), int); lev = np.zeros((S, S), int); h = np.full((S, S), -1e3)
    for y, x in zip(*np.nonzero(on)):
        k = cov[y, x]; mm = np.bincount(m[y, x][k], minlength=len(NAMES)).argmax(); mat[y, x] = mm
        lev[y, x] = int(round(np.percentile(lv[y, x][k & (m[y, x] == mm)], 60))); h[y, x] = z[y, x][k].max()
    rgba = np.zeros((S, S, 4), np.uint8); top = np.nonzero(on)[0].min()
    for y, x in zip(*np.nonzero(on)):
        left, right = not on[y, x - 1], not on[y, x + 1]; le, re_, lift = EDGE[NAMES[mat[y, x]]]; l = lev[y, x]
        wide = sum(int(on[y, x + d]) for d in (-2, -1, 1, 2)) >= 2        # leave one- and two-pixel bits alone
        if wide and left: l = min(l, le)
        elif wide and right: l = re_
        elif NAMES[mat[y, x]] in ("steel", "blued", "polymer") and wide:            # as the game: a pale stripe, then grey-blue
            pale = not on[y, x - 2]                                                  # the first pixel inside the left edge
            l = 4 if pale else 3
            if pale:                                                                 # one unbroken stripe on every metal gun
                rgba[y, x] = (*TABLE[NAMES.index("steel"), 5 if y - top == 1 else 4], 255); continue
        else: l = min(l + lift, 4)
        rgba[y, x] = (*TABLE[mat[y, x], max(l, 0)], 255)
    return rgba, h

def composite(body, body_h, name, anchor, rot=None, pivot=0.0):
    """the gun over the body wherever it is higher. No outline: its own edge tones separate it, as in the game."""
    g, gh = layer(name, anchor, rot, pivot); on = g[..., 3] > 0
    bh = np.where((body[..., 3] == 0) | (body_h < -900), -1e3, body_h)
    out = body.copy(); win = on & (gh > bh); out[win] = g[win]
    return out

def preview():
    """each model large, from above and from the side, smooth enough to judge the shape."""
    names = list(MODELS); cw, ch, k = 250, 330, 10
    sheet = Image.new("RGB", (cw * len(names), ch * 2), (58, 60, 70)); d = ImageDraw.Draw(sheet)
    for i, name in enumerate(names):
        tris = MODELS[name](); P = np.array([[a, b, c] for _, a, b, c in tris])
        for row, (roll, pitch) in enumerate(((0.0, 0.0), (-90.0, 0.0))):
            cr, sr = math.cos(math.radians(roll)), math.sin(math.radians(roll))
            R = np.array([[cr, 0, sr], [0, 1, 0], [-sr, 0, cr]]); Q = (P - (0, 15, 0)) @ R.T      # roll about the barrel to show the side
            xy = np.stack([Q[..., 0] * k * 2 + cw, ch - Q[..., 1] * k * 2], -1)
            Z, M, N = raster(tris, xy, Q[..., 2], (cw * 2, ch * 2)); N = N @ R.T                 # light it as seen, so the side view is lit too
            img = np.zeros((ch * 2, cw * 2, 4), np.uint8); on = M >= 0
            img[on] = np.concatenate([TABLE[M[on], shade(M, N)[on]], np.full((on.sum(), 1), 255, np.uint8)], 1)
            im = Image.fromarray(img, "RGBA").resize((cw, ch), Image.LANCZOS); sheet.paste(im, (i * cw, row * ch), im)
        d.text((i * cw + 8, 6), name, fill=(240, 240, 240))
    sheet.save("out/operator/gun_models.png")

if __name__ == "__main__": preview()
