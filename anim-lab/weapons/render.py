"""A copy in numpy of how the mod's renderer draws a held mesh: 4x samples, a pixel on at 0.329 cover, the most
common material, the mean normal, then the five-tone ramp by the same light, thresholds and ambient occlusion."""
import re, math
import numpy as np
from PIL import Image

MATS_OLD_ORDER = None
def held_lua(path):
    s = open(path).read()
    body = s[s.index("ramps = {") + 9:s.index("}, guns")]
    ramps = [[tuple(map(int, c)) for c in re.findall(r"\{(\d+),(\d+),(\d+)\}", r)] for r in re.findall(r"\{((?:\{[\d,]+\},?)+)\}", body)]
    names = re.findall(r'"(\w+)"', s[:s.index("ramps")])
    return names, ramps
LIGHT = np.array((0.0, 0.34, 1.0)); LIGHT /= np.linalg.norm(LIGHT)
CUTS = (0.2, 0.45, 0.68, 0.93)

def load(path, count):
    a = np.fromfile(path, "<f4").reshape(-1, 17).astype(float)
    pos = a[:, :3].copy(); nor = a[:, 3:6].copy()
    pos[:, 0] *= -1; nor[:, 0] *= -1; pos[:, 1] *= -1; nor[:, 1] *= -1            # screen: right, up (forward), height
    mat = np.floor(a[::3, 6] * count).astype(int)
    return pos.reshape(-1, 3, 3), nor.reshape(-1, 3, 3)[:, 0], mat

def rot(axis, deg):
    c, s = math.cos(math.radians(deg)), math.sin(math.radians(deg))
    return {"x": np.array([[1, 0, 0], [0, c, -s], [0, s, c]]), "y": np.array([[c, 0, s], [0, 1, 0], [-s, 0, c]]),
            "z": np.array([[c, -s, 0], [s, c, 0], [0, 0, 1]])}[axis]

def draw(mesh, ramps, W, H, ox, oy, zoom=1.0, R=None, ss=4):
    """mesh from load(); (ox, oy) = the picture position (pixels) of the gun's point r=0, f=10.4."""
    pos, nor, mat = mesh
    if R is not None: pos = pos @ R.T; nor = nor @ R.T
    BW, BH = W * ss, H * ss
    Z = np.full((BH, BW), -1e9); M = np.full((BH, BW), -1); N = np.zeros((BH, BW, 3))
    xy = np.stack([(pos[..., 0] * zoom + ox) * ss, (oy - pos[..., 1] * zoom) * ss], -1)
    for k in range(len(pos)):
        p = xy[k]
        x0, y0 = max(int(math.floor(p[:, 0].min())), 0), max(int(math.floor(p[:, 1].min())), 0)
        x1, y1 = min(int(math.ceil(p[:, 0].max())), BW), min(int(math.ceil(p[:, 1].max())), BH)
        if x1 <= x0 or y1 <= y0: continue
        d = (p[1,1]-p[2,1])*(p[0,0]-p[2,0]) + (p[2,0]-p[1,0])*(p[0,1]-p[2,1])
        if abs(d) < 1e-9: continue
        X, Y = np.meshgrid(np.arange(x0, x1) + .5, np.arange(y0, y1) + .5)
        u = ((p[1,1]-p[2,1])*(X-p[2,0]) + (p[2,0]-p[1,0])*(Y-p[2,1])) / d
        v = ((p[2,1]-p[0,1])*(X-p[2,0]) + (p[0,0]-p[2,0])*(Y-p[2,1])) / d
        w = 1 - u - v
        z = (u*pos[k,0,2] + v*pos[k,1,2] + w*pos[k,2,2]) * zoom
        win = (u >= -1e-6) & (v >= -1e-6) & (w >= -1e-6) & (z > Z[y0:y1, x0:x1])
        Z[y0:y1, x0:x1][win] = z[win]; M[y0:y1, x0:x1][win] = mat[k]; N[y0:y1, x0:x1][win] = nor[k]
    blk = lambda a: a.reshape(H, ss, W, ss, *a.shape[2:]).swapaxes(1, 2).reshape(H, W, ss * ss, *a.shape[2:])
    m, z, n = blk(M), blk(Z), blk(N)
    cov = m >= 0; frac = cov.mean(-1); on = frac >= 0.329
    height = np.where(cov, z, 0).sum(-1) / np.maximum(cov.sum(-1), 1) / zoom
    h = np.where(frac > 0, height, -1000.0)
    pad = np.pad(h, 2, constant_values=-1000.0)
    near = np.max([pad[2+dy:2+dy+H, 2+dx:2+dx+W] for dy in range(-2, 3) for dx in range(-2, 3)], axis=0)
    out = np.zeros((H, W, 4), np.uint8)
    for y, x in zip(*np.nonzero(on)):
        k = cov[y, x]; mm = int(np.bincount(m[y, x][k]).argmax())
        nm = n[y, x][k].mean(0); nm /= np.linalg.norm(nm) + 1e-12
        lam = min(max(float(nm @ LIGHT), 0), 1)
        occ = min(max((near[y, x] - height[y, x] - 1.5) / 9, 0), 1)
        light = lam ** 1.19289 - 0.21081 * occ + 0.1
        out[y, x] = (*ramps[mm][sum(light >= c for c in CUTS)], 255)
    return Image.fromarray(out, "RGBA")
