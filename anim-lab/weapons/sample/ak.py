"""Sample for one gun (AK): the current pixel-painted mesh beside one shaded per part, in the mod's reload poses.
python ak.py  ->  ak_sample.png, ak_reload.gif      (writes nothing outside weapons/; reads the mod's files only)"""
import math, pathlib, re, sys
import numpy as np
from PIL import Image, ImageDraw, ImageFont
HERE = pathlib.Path(__file__).resolve().parent
sys.path.insert(0, str(HERE.parent))
from lib import *
from contact import NAMES, icon, held
WEAPONS, SAMPLE = HERE, pathlib.Path(__file__).resolve().parent
from guns_spec import GUNS
from gen import oriented, extrude, plate, ears, area, lum, SKIN_AND_HEAD
from render import held_lua, rot
import poses

DATA = poses.MOD / "data"
PS, SS, MID = 96, 4, 48
LIGHT = np.array((0.0, 0.34, 1.0)); LIGHT /= np.linalg.norm(LIGHT)
HELDCUTS = (0.2, 0.45, 0.68, 0.93)

# ------------------------------------------------------------------ the character (steve), as the renderer reads it
def steve():
    s = (DATA / "steve.lua").read_text()
    num = r"(-?[\d.]+)"
    ramps = [[tuple(float(v) for v in c) for c in re.findall(r"\{%s,%s,%s\}" % (num, num, num), r)]
             for r in re.findall(r"\{((?:\{[^{}]*\},?){5})\}", s[s.index("ramps"):s.index("bias")])]
    bias = [float(v) for v in re.search(r"bias = \{([^}]*)\}", s).group(1).split(",")]
    cuts = [tuple(float(v) for v in c.split(",")) for c in re.findall(r"\{([^{}]+)\}", s[s.index("cuts ="):s.index("cutsDown")])]
    names = re.findall(r'"(\w+)"', s[:s.index("ramps")])
    a = np.fromfile(DATA / "steve.bin", "<f4").reshape(-1, 17)
    tex = np.array(Image.open(DATA / "steve_matid.png").convert("RGBA"))
    h, w = tex.shape[:2]
    mat = tex[np.clip(((1 - a[::3, 7]) * h).astype(int), 0, h - 1), np.clip((a[::3, 6] * w).astype(int), 0, w - 1), 0].astype(int)
    return dict(a=a, mat=mat, ramps=ramps, bias=bias, cuts=cuts, names=names)
BODY = steve()
NB = len(BODY["ramps"])                       # held materials follow the body's

def skinned(bones):
    a = BODY["a"]
    M = np.stack(bones + [np.eye(4)] * (40 - len(bones)))
    idx = a[:, 8:12].astype(int); w = a[:, 12:16]
    skin = np.einsum("vk,vkij->vij", w, M[idx])
    p = np.einsum("vij,vj->vi", skin[:, :3, :3], a[:, 0:3]) + skin[:, :3, 3]
    n = np.einsum("vij,vj->vi", skin[:, :3, :3], a[:, 3:6])
    return p, n

# ------------------------------------------------------------------ rasterising, then the mod's passes
class Buffers:
    def __init__(self, W, H):
        self.W, self.H = W, H
        self.Z = np.full((H * SS, W * SS), -1e9); self.M = np.full((H * SS, W * SS), -1); self.P = np.zeros((H * SS, W * SS), int)
        self.N = np.zeros((H * SS, W * SS, 3))
    def add(self, xy, z, normals, mats, parts):
        """xy (t,3,2) in picture pixels, z (t,3), normals (t,3,3) screen space, mats and parts (t)."""
        BH, BW = self.Z.shape
        xy = xy * SS
        lo = np.floor(xy.min(1)).astype(int); hi = np.ceil(xy.max(1)).astype(int)
        for k in range(len(xy)):
            x0, y0 = max(lo[k, 0], 0), max(lo[k, 1], 0); x1, y1 = min(hi[k, 0], BW), min(hi[k, 1], BH)
            if x1 <= x0 or y1 <= y0: continue
            p = xy[k]
            d = (p[1,1]-p[2,1])*(p[0,0]-p[2,0]) + (p[2,0]-p[1,0])*(p[0,1]-p[2,1])
            if abs(d) < 1e-9: continue
            X = np.arange(x0, x1) + .5; Y = np.arange(y0, y1)[:, None] + .5
            u = ((p[1,1]-p[2,1])*(X-p[2,0]) + (p[2,0]-p[1,0])*(Y-p[2,1])) / d
            v = ((p[2,1]-p[0,1])*(X-p[2,0]) + (p[0,0]-p[2,0])*(Y-p[2,1])) / d
            w = 1 - u - v
            zz = u*z[k,0] + v*z[k,1] + w*z[k,2]
            win = (u >= -1e-6) & (v >= -1e-6) & (w >= -1e-6) & (zz > self.Z[y0:y1, x0:x1])
            if not win.any(): continue
            self.Z[y0:y1, x0:x1][win] = zz[win]; self.M[y0:y1, x0:x1][win] = mats[k]; self.P[y0:y1, x0:x1][win] = parts[k]
            n = normals[k]
            self.N[y0:y1, x0:x1][win] = u[win, None]*n[0] + v[win, None]*n[1] + w[win, None]*n[2]
    def copy(self):
        b = Buffers.__new__(Buffers); b.W, b.H = self.W, self.H
        for k in "ZMPN": setattr(b, k, getattr(self, k).copy())
        return b

def shade(buf, held_ramps, body=True):
    W, H = buf.W, buf.H
    ramps = BODY["ramps"] + held_ramps
    bias = BODY["bias"] + [0.1] * len(held_ramps)
    cuts = BODY["cuts"] + [HELDCUTS] * len(held_ramps)
    blk = lambda a: a.reshape(H, SS, W, SS, *a.shape[2:]).swapaxes(1, 2).reshape(H, W, SS * SS, *a.shape[2:])
    m, p, z, n = blk(buf.M), blk(buf.P), blk(buf.Z), blk(buf.N)
    cov = m >= 0; count = cov.sum(-1); frac = count / (SS * SS)
    h = np.where(count > 0, np.where(cov, z, 0).sum(-1) / np.maximum(count, 1), -1000.0)
    mat = np.zeros((H, W), int); part = np.full((H, W), -1); nrm = np.zeros((H, W, 3))
    for y, x in zip(*np.nonzero(count)):
        k = cov[y, x]
        mat[y, x] = np.bincount(m[y, x][k]).argmax(); part[y, x] = np.bincount(p[y, x][k]).argmax()
        v = n[y, x][k].sum(0); nrm[y, x] = v / (np.linalg.norm(v) + 1e-12)
    skin = mat == 0
    on = (count > 0) & (frac >= np.where(skin, 0.33, 0.32939) - 0.001)
    pad = np.pad(h, 2, constant_values=-1000.0)
    near = np.max([pad[2+dy:2+dy+H, 2+dx:2+dx+W] for dy in range(-2, 3) for dx in range(-2, 3)], axis=0)
    out = np.zeros((H, W, 4), np.uint8)
    shirt, vest = 3, 2
    for y, x in zip(*np.nonzero(on)):
        mm = mat[y, x]
        lam = min(max(float(nrm[y, x] @ LIGHT), 0), 1)
        occ = min(max((near[y, x] - h[y, x] - 1.5) / 9, 0), 1)
        light = lam ** 1.19289 - 0.21081 * occ + 0.04931 * min(max((h[y, x] - 40.10876) / 8, -1), 1) + bias[mm]
        level = sum(light >= c for c in cuts[mm])
        crease = under = False
        for dx, dy in ((1, 0), (0, 1), (-1, 0), (0, -1)):
            a, b = y + dy, x + dx
            if not (0 <= a < H and 0 <= b < W): continue
            if part[a, b] >= 0 and part[a, b] != part[y, x] and h[a, b] > h[y, x] + 0.92212: crease = True
            if mm == shirt and mat[a, b] == vest and frac[a, b] > 0 and h[a, b] > h[y, x] - 0.2: under = True
        if crease: level = max(level - 1, 0)
        if under: level = max(level - 2, 0)
        out[y, x] = (*[int(c) for c in ramps[mm][level]], 255)
    # border: the outline goes round the body only; partly covered edge pixels of the body become it
    def is_on(a, b): return 0 <= a < H and 0 <= b < W and on[a, b]
    N4 = ((1, 0), (0, 1), (-1, 0), (0, -1))
    def sunk(a, b):
        if not is_on(a, b) or mat[a, b] == 0 or mat[a, b] >= NB or frac[a, b] >= 0.8125: return False
        return any(not is_on(a + dy, b + dx) for dx, dy in N4)
    edge = out.copy(); line = (22, 26, 36, 255); lines = np.zeros((H, W), bool)
    for y in range(H):
        for x in range(W):
            if on[y, x]:
                if sunk(y, x): edge[y, x] = line; lines[y, x] = True
            elif any(is_on(y + dy, x + dx) and mat[y+dy, x+dx] != 0 and mat[y+dy, x+dx] < NB and not sunk(y + dy, x + dx) for dx, dy in N4):
                edge[y, x] = line; lines[y, x] = True
    final = edge.copy()
    for y, x in zip(*np.nonzero(lines)):
        if sum(0 <= y+dy < H and 0 <= x+dx < W and edge[y+dy, x+dx, 3] > 0 for dx, dy in N4) <= 1: final[y, x] = 0
    return Image.fromarray(final, "RGBA")

# ------------------------------------------------------------------ the two AK meshes, as (mat, part, a, b, c, normal) in gun space
def voxel_ak():
    names, ramps = held_lua(WEAPONS / "out" / "held" / "held.lua")
    a = np.fromfile(WEAPONS / "out" / "held" / "ak47.bin", "<f4").reshape(-1, 3, 17).astype(float)
    faces = []
    for t in a:
        v = [np.array((-q[0] / 1.1, 10.4 - q[1], q[2])) for q in t]
        n = np.array((-t[0, 3] * 1.1, -t[0, 4], t[0, 5])); n /= np.linalg.norm(n)
        faces.append((int(t[0, 6] * len(names)), 40, *v, n))
    return faces, ramps

# five tones per material, darkest first. Level 4 = a flat top, 3 = a shoulder, 2/1 = the edges, 0 = a sheer side
RAMP = {
    "receiver": [(16,0,24), (16,0,24), (40,44,60), (136,163,188), (175,233,223)],
    "barrel":   [(16,0,24), (16,0,24), (40,44,60), (70,84,86), (136,163,188)],
    "dark":     [(16,0,24), (16,0,24), (16,0,24), (40,44,60), (40,44,60)],
    "band":     [(16,0,24), (40,44,60), (40,44,60), (40,44,60), (70,84,86)],
    "wood":     [(73,25,25), (84,37,34), (103,67,53), (136,110,106), (189,164,153)],
    "akmag":    [(16,0,24), (73,25,25), (101,42,54), (139,88,84), (139,88,84)],
}
ORDER = list(RAMP)

def roof(f0, f1, half, z0, z1, ridge=0.55, edge=0.55, r=0.0):
    """a bar along the gun seen from above as: steep dark edge, shoulder, flat ridge."""
    rz = min(ridge / 1.1, half * 0.45); e = min(edge / 1.1, (half - rz) * 0.6)
    drop_e = min(e * 2.0, (z1 - z0) * 0.5)                          # about 62 degrees
    drop_s = min((half - rz - e) * 0.85, (z1 - z0) * 0.3)           # about 40 degrees
    za = z1 - drop_s; zb = za - drop_e
    sec = [(-half, z0), (half, z0), (half, zb), (half - e, za), (rz, z1), (-rz, z1), (-(half - e), za), (-half, zb)]
    return extrude([np.array((r + x, f0, z), float) for x, z in sec], [np.array((r + x, f1, z), float) for x, z in sec])
def tube(f0, f1, half, rz, z, n=8):
    sec = [(half / math.cos(math.pi / n) * math.cos(2*math.pi*(i + .5)/n), z + rz * math.sin(2*math.pi*(i + .5)/n)) for i in range(n)]
    return extrude([np.array((x, f0, zz), float) for x, zz in sec], [np.array((x, f1, zz), float) for x, zz in sec])
def bevel(pts, half, flat=0.4):
    """a side outline [(f, z)] with its top and bottom edges bevelled (plate() has sheer ones only)."""
    zs = [z for _, z in pts]; mid = (max(zs) + min(zs)) / 2; c = min(half * (1 - flat) * 1.7, (max(zs) - min(zs)) * 0.3)
    low = [(f, z - c if z > mid else z + c) for f, z in pts]
    rings = [[np.array((x, f, z), float) for f, z in p] for x, p in ((-half, low), (-half * flat, pts), (half * flat, pts), (half, low))]
    n = len(pts); out = []; ccw = area(pts) > 0
    for s in range(3):
        for i in range(n):
            j = (i + 1) % n
            a, b, cc, d = rings[s][i], rings[s+1][i], rings[s+1][j], rings[s][j]
            df, dz = pts[j][0] - pts[i][0], pts[j][1] - pts[i][1]
            want = np.array((0, dz, -df) if ccw else (0, -dz, df), float)
            for tri in ((a, b, cc), (a, cc, d)):
                nn = np.cross(tri[1] - tri[0], tri[2] - tri[0]); L = np.linalg.norm(nn)
                if L < 1e-9: continue
                nn /= L
                if nn @ want < 0: nn = -nn
                out.append((*tri, nn))
    for i, j, k in ears(pts):
        out.append((rings[0][i], rings[0][j], rings[0][k], np.array((-1.0, 0, 0))))
        out.append((rings[3][i], rings[3][j], rings[3][k], np.array((1.0, 0, 0))))
    return out

def shaded_ak():
    g = GUNS["ak47"]
    s = (g["fmax"] - 9.6) / g["grip"]
    F = lambda u: g["fmax"] - u * s
    Z = lambda v: g["tipz"] + (g["axis"] - v) * s
    P = lambda pts: [(F(u), Z(v)) for u, v in pts]
    W = lambda px: px / 2 / 1.1
    def bar(u0, u1, v0, v1, px, **kw): return roof(F(u1), F(u0), W(px), Z(v1), Z(v0), **kw)
    def rod(u0, u1, v0, v1, px): return tube(F(u1), F(u0), W(px), max((Z(v0) - Z(v1)) / 2, 0.55), (Z(v0) + Z(v1)) / 2)
    parts = [                                             # (material, triangles): each its own part, so the game's crease lines divide them
        ("barrel",   rod(0, 3.5, 3.6, 7.2, 3.2)),                   # muzzle brake
        ("band",     rod(3.5, 9, 4.2, 6.6, 2.8)),
        ("barrel",   rod(8, 27, 4.2, 7.0, 3.0)),
        ("dark",     bar(9, 11.4, 0.4, 5, 2.6)),                    # front sight
        ("barrel",   rod(16, 27, 1.8, 4.4, 3.0)),                   # gas tube
        ("barrel",   bar(23.5, 26.5, 1.4, 7.4, 3.2)),                # gas block
        ("wood",     bar(26.5, 39, 2.0, 9.4, 5.0, ridge=1.1, edge=0.9)),        # handguard
        ("dark",     bar(38.5, 41.5, 0.6, 4, 3.4)),                   # rear sight
        ("receiver", bar(39, 62, 1.8, 9, 4.0, ridge=1.7, edge=0.7)),           # dust cover and receiver
        ("dark",     bar(61.5, 64, 2.4, 9, 3.2)),                   # rear of the receiver
        ("dark",     bar(49, 51, 1.4, 4, 4.0, ridge=1.7)),          # dust cover seam
        ("akmag",    bevel(P([(40.6, 8.6), (48.6, 8.6), (46.4, 15), (42.4, 22), (40, 24.4), (36, 21.4), (40, 15)]), W(2.8))),
        ("dark",     plate(P([(48, 12.6), (52, 13.4), (58, 12), (58, 13.2), (52, 14.6), (48, 13.8)]), W(1.1))),
        ("dark",     bevel(P([(57.6, 9), (62, 9), (64.6, 17), (60.4, 18.4), (58.6, 13)]), W(2.8))),
        ("wood",     bevel(P([(63.6, 4.6), (72, 7), (83, 7), (83, 17), (78.6, 17), (68, 11), (63.6, 9)]), W(3.8))),
        ("dark",     bar(82.6, 84.4, 6.8, 17, 3.8)),                # butt plate
    ]
    faces = []
    for i, (mat, tris) in enumerate(parts):
        faces += [(ORDER.index(mat), 40 + i, a, b, c, n) for a, b, c, n in tris]
    return faces, [RAMP[k] for k in ORDER]

# ------------------------------------------------------------------ drawing
def add_held(buf, faces, R=None, p=None, origin=(0.0, 0.0), zoom=1.0, view=None):
    """a mesh in gun space, placed by the mod's gun transform (R, p); picture pixel = (-x + origin, y + origin)."""
    if not faces: return
    V = np.array([[f[2], f[3], f[4]] for f in faces]); N = np.array([f[5] for f in faces])
    v = np.stack([-V[..., 0] * 1.1, -(V[..., 1] - 10.4), V[..., 2]], -1)          # the mesh frame
    n = np.stack([-N[:, 0] / 1.1, -N[:, 1], N[:, 2]], -1); n /= np.linalg.norm(n, axis=-1)[:, None]
    if R is not None: v = v @ R.T + p; n = n @ R.T
    sv = v * (-1, -1, 1); sn = n * (-1, -1, 1)                                     # screen: right, up, height
    if view is not None: sv = sv @ view.T; sn = sn @ view.T
    xy = np.stack([sv[..., 0] * zoom + origin[0], origin[1] - sv[..., 1] * zoom], -1)
    buf.add(xy, sv[..., 2] * zoom if zoom != 1 else sv[..., 2], np.repeat(sn[:, None], 3, 1),
            np.array([NB + f[0] for f in faces]), np.array([f[1] for f in faces]))

def body_buffers(frame):
    pos, nor = skinned(frame["bones"])
    pos = pos.reshape(-1, 3, 3); nor = nor.reshape(-1, 3, 3)
    nor = nor / (np.linalg.norm(nor, axis=-1)[..., None] + 1e-12)
    pos = pos * (-1, -1, 1); nor = nor * (-1, -1, 1)
    xy = np.stack([pos[..., 0] + MID, MID - pos[..., 1]], -1)
    buf = Buffers(PS, PS)
    buf.add(xy, pos[..., 2], nor, BODY["mat"], np.zeros(len(pos), int))
    return buf

def props_faces(name):
    """the current mesh of a held prop (the magazine in the left hand), in prop space -> as gun space about the prop's middle."""
    names, ramps = held_lua(WEAPONS / "out" / "held" / "held.lua")
    a = np.fromfile(WEAPONS / "out" / "held" / f"p_{name}.bin", "<f4").reshape(-1, 3, 17).astype(float)
    faces = []
    for t in a:
        v = [np.array((-q[0] / 1.1, 10.4 - q[1], q[2])) for q in t]          # so add_held gives back the file's corners
        n = np.array((-t[0, 3] * 1.1, -t[0, 4], t[0, 5])); n /= np.linalg.norm(n)
        faces.append((int(t[0, 6] * len(names)), 90, *v, n))
    return faces, ramps

def pose_picture(frame, body, gun_faces, gun_ramps):
    buf = body.copy()
    pf, pramps = props_faces("mag") if "prop" in frame else ([], [])
    pf = [(f[0] + len(gun_ramps), *f[1:]) for f in pf]
    _, R, p = frame["gun"]
    add_held(buf, gun_faces, R, p, (MID, MID))
    if pf:
        _, R2, p2 = frame["prop"]
        add_held(buf, pf, R2, p2, (MID, MID))
    return shade(buf, list(gun_ramps) + list(pramps))

def top_picture(faces, ramps, W=18, H=36):
    buf = Buffers(W, H)
    front = max(f[i][1] for f in faces for i in (2, 3, 4))
    add_held(buf, faces, origin=(W / 2 + 0.5, 2 + (front - 10.4)))
    return shade(buf, ramps)

def close_picture(faces, ramps, width=380, height=200):
    view = rot("x", -52) @ rot("z", 62)
    V = np.array([[f[2], f[3], f[4]] for f in faces]).reshape(-1, 3)
    sv = np.stack([V[:, 0] * 1.1, V[:, 1] - 10.4, V[:, 2]], -1) @ view.T
    lo, hi = sv.min(0), sv.max(0)
    zoom = min((width - 8) / (hi[0] - lo[0]), (height - 8) / (hi[1] - lo[1]))
    W, H = int((hi[0] - lo[0]) * zoom) + 8, int((hi[1] - lo[1]) * zoom) + 8
    buf = Buffers(W, H)
    add_held(buf, faces, origin=(4 - lo[0] * zoom, 4 + hi[1] * zoom), zoom=zoom, view=view)
    buf.Z = np.where(buf.M >= 0, buf.Z / zoom, buf.Z)            # heights back in game units for the crease and shadow tests
    return shade(buf, ramps)

# ------------------------------------------------------------------ layout
HEAD = (89, 171, 144)
def head_at(im):
    a = np.array(im); m = (a[..., 3] > 0) & (np.abs(a[..., :3].astype(int) - HEAD).sum(-1) < 6)
    ys, xs = np.nonzero(m)
    return (float(np.median(xs)), float(np.median(ys))) if len(xs) else (im.width / 2, im.height - 12)
def framed(im, W=40, H=52, k=6, bg=(100, 102, 110)):
    """the picture with the head at the same spot, scaled up."""
    x, y = head_at(im)
    c = Image.new("RGBA", (W, H)); c.paste(im, (int(round(W / 2 - x)), int(round(H - 13 - y))), im)
    out = Image.new("RGB", (W * k, H * k), bg); big = c.resize((W * k, H * k), Image.NEAREST); out.paste(big, (0, 0), big)
    return out
def scaled(im, k, bg=(100, 102, 110)):
    out = Image.new("RGB", (im.width * k, im.height * k), bg); b = im.resize(out.size, Image.NEAREST); out.paste(b, (0, 0), b)
    return out
def font(size):
    try: return ImageFont.truetype("C:/Windows/Fonts/segoeui.ttf", size)
    except OSError: return ImageFont.load_default()

def game_frames():
    atl = atlas("bs_actor_animations"); out = []
    others = {s: atlas(s) for s in SHEETS}
    for i in range(1, 60):
        for s in SHEETS:
            k = f"player_ak_reload_fast_empty_{i}"
            if k in others[s]: out.append(crop(s, others[s][k])); break
        else: break
    return out

def shares(colours):
    n = max(len(colours), 1)
    return sum(lum(c) < 60 for c in colours) / n, sum(lum(c) > 130 for c in colours) / n
def gun_colours(faces, ramps):
    """the gun's pixels from above over the part of it the held sprite shows (the first 22 rows)."""
    im = np.array(top_picture(faces, ramps))[2:24]
    return [p[:3] for p in im.reshape(-1, 4) if p[3]]

def quick():
    new, nramps = shaded_ak(); print(shares(gun_colours(new, nramps)))
    im = top_picture(new, nramps); scaled(im, 12).save(REF / "ak_quick.png")

def main():
    vox, vramps = voxel_ak(); new, nramps = shaded_ak()
    game = game_frames(); n = len(game)
    frames = poses.dump([("ak47", "reload_empty", round(i / (n - 1), 3), 0) for i in range(n)])
    rows = []
    for i in range(n):
        body = body_buffers(frames[i])
        rows.append((game[i], pose_picture(frames[i], body, vox, vramps), pose_picture(frames[i], body, new, nramps)))
        print("frame", i + 1, "/", n, flush=True)

    W = 800; bg = (42, 44, 51); cw = 40 * 6; gap = (W - 3 * cw) // 4
    X = [gap + j * (cw + gap) for j in range(3)]
    picks = [0, 3, 8, 13, 19, n - 2]
    sheet = Image.new("RGB", (W, 5000), bg); d = ImageDraw.Draw(sheet)
    def heads(y, names):
        for j, t in enumerate(names): d.text((X[j] + 4, y), t, fill=(255, 255, 255), font=font(22))
        return y + 32
    d.text((gap, 10), "AK sample: reload poses from the game camera", fill=(255, 220, 90), font=font(28))
    y = heads(56, ["game", "current (voxel)", "new (shaded)"])
    for i in picks:
        d.text((gap, y), f"reload frame {i + 1} of {n}", fill=(160, 170, 180), font=font(18)); y += 24
        for j in range(3): sheet.paste(framed(rows[i][j]), (X[j], y))
        y += 52 * 6 + 10
    # top view
    d.text((gap, y + 6), "Top view (aiming)", fill=(255, 220, 90), font=font(26)); y += 46
    y = heads(y, ["game", "current (voxel)", "new (shaded)"])
    sprite = held("ak47").crop((8, 0, 17, 22))
    gp = Image.new("RGBA", (18, 36)); gp.paste(sprite, (5, 2))
    px = gp.load()
    for yy in range(36):
        for xx in range(18):
            if px[xx, yy][3] and tuple(px[xx, yy][:3]) in SKIN_AND_HEAD: px[xx, yy] = (0, 0, 0, 0)
    for j, im in enumerate((gp, top_picture(vox, vramps), top_picture(new, nramps))):
        sheet.paste(scaled(im, 11), (X[j] + (cw - 18 * 11) // 2, y))
    y += 36 * 11 + 8
    g = gun_colours(vox, vramps), gun_colours(new, nramps)
    sp = sprite.load(); game_px = [sp[a, b][:3] for a in range(sprite.width) for b in range(sprite.height) if sp[a, b][3] and tuple(sp[a, b][:3]) not in SKIN_AND_HEAD]
    stats = [shares(game_px), shares(g[0]), shares(g[1])]
    for j, (dk, lt) in enumerate(stats): d.text((X[j] + 4, y), f"dark {dk:.0%}, light {lt:.0%}", fill=(200, 205, 215), font=font(20))
    y += 40
    # close-ups
    d.text((gap, y), "Close-up", fill=(255, 220, 90), font=font(26)); y += 40
    art = icon("ak47").transpose(Image.FLIP_LEFT_RIGHT)
    for label, im in (("game: inventory icon (the only close-up art)", scaled(art, 5, (45, 47, 55))),
                      ("current (voxel)", close_picture(vox, vramps, 760, 330)), ("new (shaded)", close_picture(new, nramps, 760, 330))):
        d.text((gap, y), label, fill=(255, 255, 255), font=font(22)); y += 32
        if im.mode == "RGBA": im = scaled(im, 1)
        sheet.paste(im, ((W - im.width) // 2, y)); y += im.height + 16
    sheet = sheet.crop((0, 0, W, y)); sheet.save(SAMPLE / "ak_sample.png")
    print("shares dark/light: game %s voxel %s new %s" % tuple("%.0f/%.0f" % (a * 100, b * 100) for a, b in stats), "size", sheet.size)

    gif = []
    for i in range(n):
        f = Image.new("RGB", (W, 52 * 6 + 36), bg); d = ImageDraw.Draw(f)
        for j, t in enumerate(("game", "current (voxel)", "new (shaded)")):
            d.text((X[j] + 4, 2), t, fill=(255, 255, 255), font=font(22)); f.paste(framed(rows[i][j]), (X[j], 36))
        gif.append(f)
    gif[0].save(SAMPLE / "ak_reload.gif", save_all=True, append_images=gif[1:], duration=[90] * (n - 1) + [700], loop=0)

if __name__ == "__main__": quick() if "quick" in sys.argv else main()
