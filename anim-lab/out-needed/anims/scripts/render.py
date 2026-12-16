"""Draws a clip file the way the mod would: the mod's own model data (read only), bone matrices from the .bin, straight
from above, 4x supersampled, one material and shade per game pixel, dark border. A simplified copy of renderer.lua."""
import re, json
import numpy as np
from PIL import Image
from common import *
DATA = LAB / "mod" / "um_player3d" / "files" / "data"
S, SS = 128, 4

def lua(text):
    t = re.sub(r"--[^\n]*", "", text.split("return", 1)[1])
    out, stack, i = [], [], 0
    tok = re.findall(r'"[^"]*"|[{}=,]|[^\s{}=,"]+', t)
    def val():
        nonlocal i
        x = tok[i]; i += 1
        if x == "{":
            lst, dct = [], {}
            while tok[i] != "}":
                if i + 1 < len(tok) and tok[i + 1] == "=": k = tok[i]; i += 2; dct[k] = val()
                else: lst.append(val())
                if tok[i] == ",": i += 1
            i += 1
            return dct if dct else lst
        return x[1:-1] if x[0] == '"' else float(x)
    return val()

meta = lua((DATA / "meta.lua").read_text())
class Model:
    def __init__(s, binf, matf, look):
        a = np.fromfile(DATA / binf, np.float32).reshape(-1, 17)
        s.pos, s.nor, uv = a[:, :3], a[:, 3:6], a[:, 6:8]
        s.bi, s.bw = a[:, 8:12].astype(int), a[:, 12:16]
        s.part = a[::3, 16].astype(int)
        mat = np.array(Image.open(DATA / matf).convert("RGB"))[..., 0]
        h, w = mat.shape
        c = uv.reshape(-1, 3, 2).mean(1)                                   # one material per triangle
        s.mat = mat[np.clip(((1 - c[:, 1]) * h).astype(int), 0, h - 1), np.clip((c[:, 0] * w).astype(int), 0, w - 1)].astype(int)
        s.ramps = np.array(look["ramps"]); s.bias = np.array(look["bias"]); s.cuts = np.array(look["cuts"])
        if s.cuts.ndim == 1: s.cuts = np.tile(s.cuts, (len(s.ramps), 1))
        s.names = look["names"]
_cache = {}
def model(rig):
    if rig not in _cache:
        if rig == "player":
            look = lua((DATA / "steve.lua").read_text()); _cache[rig] = Model("steve.bin", "steve_matid.png", look)
        else:
            look = lua((DATA / "goon.lua").read_text()); look["cuts"] = look.get("cuts", meta["cuts"])
            names = ["skin", "hood", "vest", "shirt", "dark", "pants", "boot", "gun"]
            m = Model("goon.bin", "goon_matid.png", dict(look, names=names)); _cache[rig] = m
    return _cache[rig]

def load_clip(path, rig):
    nb = 19 if rig == "player" else 21
    return np.fromfile(path, np.float32).reshape(-1, nb, 4, 4)

def posed(m, mats):
    M = mats[m.bi]                                                            # corners x 4 x 4 x 4
    skin = (M * m.bw[:, :, None, None]).sum(1)
    p = np.einsum("nij,nj->ni", skin[:, :3, :3], m.pos) + skin[:, :3, 3]
    n = np.einsum("nij,nj->ni", skin[:, :3, :3], m.nor)
    p[:, :2] *= -1; n[:, :2] *= -1
    return p, n

def raster(p, n, mat, part):
    W = S * SS
    t = p.reshape(-1, 3, 3); tn = n.reshape(-1, 3, 3)
    xy = np.stack([(t[..., 0] + S / 2) * SS, (S / 2 - t[..., 1]) * SS], -1)
    lo = np.floor(xy.min(1)).astype(int); hi = np.ceil(xy.max(1)).astype(int); size = (hi - lo).max(1)
    idx, zs, tri = [], [], []
    for K in (2, 4, 6, 10, 18, 40, 100):
        prev = {2: 0, 4: 2, 6: 4, 10: 6, 18: 10, 40: 18, 100: 40}[K]
        sel = np.nonzero((size > prev) & (size <= K))[0]
        if not len(sel): continue
        gy, gx = np.mgrid[0:K, 0:K]; off = np.stack([gx.ravel(), gy.ravel()], -1)
        P = lo[sel][:, None] + off[None]                                   # tris x K*K x 2
        c = P + 0.5
        a, b, d = xy[sel, 0][:, None], xy[sel, 1][:, None], xy[sel, 2][:, None]
        e = lambda u, v: (v[..., 0] - u[..., 0]) * (c[..., 1] - u[..., 1]) - (v[..., 1] - u[..., 1]) * (c[..., 0] - u[..., 0])
        w0, w1, w2 = e(b, d), e(d, a), e(a, b); area = w0 + w1 + w2
        inside = (((w0 >= 0) & (w1 >= 0) & (w2 >= 0)) | ((w0 <= 0) & (w1 <= 0) & (w2 <= 0))) & (np.abs(area) > 1e-9)
        inside &= (P[..., 0] >= 0) & (P[..., 0] < W) & (P[..., 1] >= 0) & (P[..., 1] < W)
        ti, pi = np.nonzero(inside)
        bw = np.stack([w0[ti, pi], w1[ti, pi], w2[ti, pi]], -1) / area[ti, pi][:, None]
        idx.append(P[ti, pi, 1] * W + P[ti, pi, 0]); zs.append((t[sel[ti], :, 2] * bw).sum(1)); tri.append(sel[ti])
    idx, zs, tri = np.concatenate(idx), np.concatenate(zs), np.concatenate(tri)
    order = np.argsort(zs, kind="stable")
    buf = np.full(W * W, -1); buf[idx[order]] = tri[order]
    z = np.full(W * W, -1000.0); z[idx[order]] = zs[order]
    return buf.reshape(W, W), z.reshape(W, W), tn.mean(1)

OUTLINE = [int(x) for x in meta["outline"]]
def shade(m, buf, z, tn):
    B = buf.reshape(S, SS, S, SS).transpose(0, 2, 1, 3).reshape(S, S, SS * SS)
    Z = z.reshape(S, SS, S, SS).transpose(0, 2, 1, 3).reshape(S, S, SS * SS)
    on = B >= 0; count = on.sum(-1)
    cover = np.where(on, 1, 0).sum(-1) / 16.0
    mats = np.where(on, m.mat[B], -1); parts = np.where(on, m.part[B], -1)
    def major(a, k):
        c = np.stack([(a == i).sum(-1) for i in range(k)], -1); return c.argmax(-1)
    mat = major(mats, len(m.ramps)); part = major(parts, int(m.part.max()) + 1)
    h = np.where(on, Z, 0).sum(-1) / np.maximum(count, 1)
    N = (np.where(on[..., None], tn[B], 0)).sum(-2); N /= np.maximum(np.linalg.norm(N, axis=-1, keepdims=True), 1e-6)
    solid = cover >= meta.get("cover", 0.4) - 0.001
    h = np.where(solid, h, -1000.0)
    L = np.array(meta["light"], float); L /= np.linalg.norm(L)
    lam = np.clip(N @ L, 0, 1)
    pad = np.pad(h, 2, constant_values=-1000.0); near = h.copy()
    for dy in range(5):
        for dx in range(5): near = np.maximum(near, pad[dy:dy + S, dx:dx + S])
    occ = np.clip((near - h - 1.5) / 9, 0, 1)
    light = lam ** meta["power"] - meta["ao"] * occ + meta["lift"] * np.clip((h - meta["midHeight"]) / 8, -1, 1) + m.bias[mat]
    level = (light[..., None] >= m.cuts[mat]).sum(-1)
    crease = np.zeros_like(solid)
    for ax, d in ((0, 1), (0, -1), (1, 1), (1, -1)):
        crease |= solid & np.roll(solid, d, ax) & (np.roll(part, d, ax) != part) & (np.roll(h, d, ax) > h + meta["line"])
    level = np.where(crease, np.maximum(level - int(meta["drop"]), 0), level)
    img = np.zeros((S, S, 4), np.uint8)
    img[solid, :3] = m.ramps[mat, level][solid]; img[solid, 3] = 255
    skin = m.names.index("skin")
    edge = np.zeros_like(solid)
    for ax, d in ((0, 1), (0, -1), (1, 1), (1, -1)):
        edge |= ~solid & np.roll(solid & (mat != skin), d, ax)
    img[edge] = OUTLINE + [255]
    return img

def render_mats(rig, mats, gun=None):
    m = model(rig); p, n = posed(m, mats)
    img = shade(m, *raster(p, n, m.mat, m.part))
    if gun is not None:                                                       # [x0,y0,x1,y1] in model space, drawn as a bar
        from PIL import ImageDraw
        im = Image.fromarray(img); d = ImageDraw.Draw(im)
        x0, y0, x1, y1 = gun; P = lambda x, y: (-x + S / 2, S / 2 + y)
        d.line([P(x0, y0), P(x1, y1)], fill=(20, 22, 34, 255), width=4); d.line([P(x0, y0), P(x1, y1)], fill=(150, 200, 195, 255), width=2)
        img = np.array(im)
    return img

def render_clip(rig, path, frames=None):
    c = load_clip(path, rig); g = pathlib.Path(str(path) + ".gun.json")
    guns = json.loads(g.read_text()) if g.exists() else None
    return [render_mats(rig, c[i], guns[i] if guns else None) for i in (range(len(c)) if frames is None else frames)]
