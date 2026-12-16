"""Pixel shading for the top-down view: per-material colour ramps (shadows lean plum/blue, lights lean warm/teal), a steep
overhead light, occlusion from nearby higher forms, coloured form lines and a tinted outline.   python shade.py"""
import numpy as np
from PIL import Image
import topdown as T
from catalog import load, RAW, OUT

SS, S = T.SS, T.S
RAMPS = {  # darkest -> lightest, chosen by hand for this character
    "skin":  [(46, 18, 36), (94, 36, 56), (142, 64, 68), (180, 104, 82), (212, 154, 110)],
    "hood":  [(10, 20, 32), (18, 40, 58), (30, 72, 84), (44, 110, 108), (90, 170, 142)],
    "vest":  [(12, 14, 28), (24, 32, 58), (38, 58, 92), (54, 86, 124), (86, 126, 158)],
    "shirt": [(10, 10, 20), (20, 22, 36), (30, 38, 54), (40, 60, 76), (62, 94, 104)],
    "dark":  [(4, 3, 8), (10, 9, 16), (18, 19, 30), (30, 33, 48), (48, 54, 72)],
    "pants": [(12, 13, 24), (22, 29, 44), (34, 46, 66), (48, 66, 88), (70, 92, 112)],
    "boot":  [(14, 12, 16), (23, 20, 24), (36, 31, 33), (52, 46, 46), (72, 64, 60)],
    "gun":   [(26, 30, 46), (66, 80, 98), (116, 146, 156), (164, 204, 196), (228, 246, 238)],
}
NAMES = list(RAMPS)
BIAS = dict(skin=0.24, hood=-0.14, gun=-0.16)        # arms hang low and need lift; the hood is the highest thing and blows out
# texture colours (make_operator.COL) -> ramp
TEXCOL = dict(skin=[(196, 138, 104)], hood=[(30, 70, 82), (44, 118, 116)], vest=[(40, 66, 112), (54, 86, 138), (44, 124, 120)], shirt=[(30, 38, 54)],
              dark=[(17, 21, 31), (18, 18, 22), (34, 26, 22), (34, 22, 20), (92, 96, 108)], pants=[(36, 52, 68), (27, 39, 53), (44, 64, 84)],
              boot=[(112, 76, 48), (140, 100, 66)], gun=[(188, 228, 214), (86, 122, 128), (40, 44, 58)])
REFC = np.array([c for v in TEXCOL.values() for c in v], float); REFM = np.array([NAMES.index(k) for k, v in TEXCOL.items() for c in v])
LIGHT = np.array([0.0, 0.34, 0.94]); LIGHT /= np.linalg.norm(LIGHT)                  # overhead, slightly from the front
P = dict(power=1.2, ao=0.25, lift=0.10, line=1.0, cuts=(0.21, 0.40, 0.59, 0.78), gain=1.15)

def parts_raster(d, name):
    """dominant bone per supersample, drawn with the same z-order as the colour pass."""
    part = d[f"{name}|part"]; dd = {k: d[k] for k in d.files if k.startswith(name + "|")}
    tri = dd[f"{name}|tri"]; n = len(part)
    keep_tex = T.tex
    ramp = np.zeros((1, 64, 3)); ramp[0, :, 0] = np.arange(64) * 4; T.tex = ramp          # paint bone index into red
    uv = np.zeros_like(dd[f"{name}|uv"]); uv[..., 0] = (part[tri[:, 0]][:, None] + 0.5) / 64
    dd[f"{name}|uv"] = uv; dd.pop(f"{name}|gun", None)
    _, col, _ = T.raster(dd, name); T.tex = keep_tex
    return (col[..., 0] / 4).round().astype(int)

def sprite(d, name, p=P):
    depth, col, nrm = T.raster(d, name); cov = depth > -1e8; part = parts_raster(d, name)
    nrm = nrm / (np.linalg.norm(nrm, axis=-1, keepdims=True) + 1e-9)
    lam = np.clip(nrm @ LIGHT, 0, 1) ** p["power"]
    mat = REFM[np.argmin(((col[..., None, :] - REFC[None, None]) ** 2).sum(-1), axis=-1)]
    mat = np.where(part == 99, NAMES.index("gun"), mat)
    blk = lambda a: a.reshape(S, SS, S, SS).swapaxes(1, 2).reshape(S, S, SS * SS)
    C, L, Z, M, Q = blk(cov), blk(lam), blk(depth), blk(mat), blk(part)
    on = C.mean(-1) >= 0.45
    light = np.zeros((S, S)); h = np.full((S, S), -1e3); m = np.zeros((S, S), int); q = np.full((S, S), -1)
    for y, x in zip(*np.nonzero(on)):
        k = C[y, x]; light[y, x] = np.median(L[y, x][k]); h[y, x] = np.median(Z[y, x][k])
        m[y, x] = np.bincount(M[y, x][k]).argmax(); q[y, x] = np.bincount(Q[y, x][k]).argmax()
    if on.any():
        pad = np.pad(h, 2, constant_values=-1e3)
        near = np.max([pad[dy:dy + S, dx:dx + S] for dy in range(5) for dx in range(5)], axis=0)         # highest thing within 2 px
        light -= p["ao"] * np.clip((near - h - 1.5) / 9, 0, 1)                                          # tucked under it -> darker
        light += p["lift"] * np.clip((h - np.median(h[on])) / 8, -1, 1)                                 # higher forms catch more light
    light += np.array([BIAS.get(k, 0.0) for k in NAMES])[m]                                             # per-material exposure
    level = np.digitize(light, p["cuts"])
    pad_h, pad_q = np.pad(h, 1, constant_values=-1e3), np.pad(q, 1, constant_values=-1)
    line = np.zeros_like(on)
    for dy, dx in ((0, 1), (1, 0), (0, -1), (-1, 0)):
        nh, nq = pad_h[1 + dy:S + 1 + dy, 1 + dx:S + 1 + dx], pad_q[1 + dy:S + 1 + dy, 1 + dx:S + 1 + dx]
        line |= on & (nq >= 0) & (nq != q) & (nh > h + p["line"])                                       # where one form overlaps another
    level = np.where(line, np.maximum(level - 2, 0), level)              # form lines stay in the material's own colour
    table = np.clip(np.array([np.array(RAMPS[k]) * (p["gain"] if k not in ("skin", "hood", "gun") else 1.0) for k in NAMES]), 0, 255).astype(np.uint8)
    out = np.zeros((S, S, 4), np.uint8); out[on, :3] = table[m[on], level[on]]; out[on, 3] = 255
    pad_on, pad_m = np.pad(on, 1), np.pad(m, 1)
    for dy, dx in ((0, 1), (1, 0), (0, -1), (-1, 0)):                                                   # outline, tinted next to skin
        nb = pad_on[1 + dy:S + 1 + dy, 1 + dx:S + 1 + dx]; nm = pad_m[1 + dy:S + 1 + dy, 1 + dx:S + 1 + dx]
        rim = ~on & nb & (out[..., 3] == 0)
        out[rim] = np.where((nm[rim] == NAMES.index("skin"))[:, None], (68, 26, 44, 255), (20, 20, 34, 255))
    return out

def stats(a):
    px = a[a[..., 3] > 0][:, :3].astype(float); lum = px @ np.array([0.3, 0.59, 0.11])
    return np.array([lum.mean(), (lum < 20).mean() * 100, (lum > 80).mean() * 100])

PAIRS = [("idle", "player_unarmed_idle", 1), ("walk_a", "player_unarmed_walk", 4), ("walk_mid", "player_unarmed_walk", 7), ("walk_b", "player_unarmed_walk", 11),
         ("pistol", "player_mk23_walk", 1), ("pistol_b", "player_mk23_walk", 8)]

if __name__ == "__main__":
    d = np.load(OUT / "operator" / "poses.npz"); before = np.load(OUT / "operator" / "before.npz")
    cat = load()["bs_actor_animations"]; img = Image.open(RAW / "textures__spritesheets__bs_actor_animations.png").convert("RGBA")
    cells, tot = [], np.zeros((3, 3))
    for name, anim, i in PAIRS:
        x, y, w, h = cat[anim][i]; ref = T.crop(np.array(img.crop((x, y, x + w, y + h)))); old = T.crop(before[name]); new = T.crop(sprite(d, name))
        for k, a in enumerate((ref, old, new)): tot[k] += stats(a) / len(PAIRS)
        cells.append([Image.fromarray(a, "RGBA").resize((a.shape[1] * 9, a.shape[0] * 9), Image.NEAREST) for a in (ref, old, new)])
    print("            mean brightness | % near-black | % bright")
    for n, r in zip(("original", "before", "now"), tot): print(f"  {n:8s}  {r[0]:6.1f} | {r[1]:5.1f} | {r[2]:5.1f}")
    colw = max(im.width for c in cells for im in c) + 30; rowh = [max(im.height for im in c) + 24 for c in cells]
    out = Image.new("RGBA", (colw * 3, sum(rowh)), (58, 60, 70, 255)); y = 0
    for c, rh in zip(cells, rowh):
        for k, im in enumerate(c): out.alpha_composite(im, (k * colw + (colw - im.width) // 2, y + (rh - im.height) // 2))
        y += rh
    out.save(OUT / "operator" / "shading.png"); print("->", out.size)
