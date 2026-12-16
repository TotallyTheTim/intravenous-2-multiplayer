"""Top-down render of the exported poses -> game-style pixels, beside the original frames.  python topdown.py [poses.npz]"""
import sys
import numpy as np
from PIL import Image
import pathlib
from catalog import load, RAW, OUT
ROOT = pathlib.Path(__file__).parent
from pixelate import game_palette

SS, S = 8, 64
LIGHT = np.array([-0.3, 0.45, 0.84]); LIGHT /= np.linalg.norm(LIGHT)
tex = np.array(Image.open(ROOT / "texture" / "operator.png").convert("RGB")).astype(float)
GUN_LEN = 9.0

def box(c0, c1, r=1.1, z=1.0):
    """pistol + suppressor: a flat bar from c0 to c1 (two top triangles)."""
    d = c1 - c0; n = np.array([-d[1], d[0], 0.0]); n /= np.linalg.norm(n) + 1e-9
    p = np.array([c0 + n * r, c0 - n * r, c1 - n * r, c1 + n * r]); p[:, 2] += z
    return p, np.array([[0, 1, 2], [0, 2, 3]])

def raster(d, name):
    co, no, tri, uv = (d[f"{name}|{k}"] for k in ("co", "no", "tri", "uv"))
    n = S * SS; depth = np.full((n, n), -1e9); col = np.zeros((n, n, 3)); nrm = np.zeros((n, n, 3))
    def draw(P, shade):
        q = np.column_stack([(P[:, 0] + S / 2) * SS - 0.5, (S / 2 - P[:, 1]) * SS - 0.5])
        x0, y0 = np.maximum(np.floor(q.min(0)).astype(int), 0); x1, y1 = np.minimum(np.ceil(q.max(0)).astype(int), n - 1)
        if x1 < x0 or y1 < y0: return
        gx, gy = np.meshgrid(np.arange(x0, x1 + 1), np.arange(y0, y1 + 1))
        den = (q[1, 1] - q[2, 1]) * (q[0, 0] - q[2, 0]) + (q[2, 0] - q[1, 0]) * (q[0, 1] - q[2, 1])
        if abs(den) < 1e-9: return
        a = ((q[1, 1] - q[2, 1]) * (gx - q[2, 0]) + (q[2, 0] - q[1, 0]) * (gy - q[2, 1])) / den
        b = ((q[2, 1] - q[0, 1]) * (gx - q[2, 0]) + (q[0, 0] - q[2, 0]) * (gy - q[2, 1])) / den
        L = np.stack([a, b, 1 - a - b], -1); inside = L.min(-1) >= -1e-4
        z = L @ P[:, 2]; yy, xx = gy[inside], gx[inside]; zz = z[inside]; win = zz > depth[yy, xx]
        yy, xx = yy[win], xx[win]; depth[yy, xx] = zz[win]; c, nn = shade(L[inside][win]); col[yy, xx] = c; nrm[yy, xx] = nn
    leg = d[f"{name}|leg"]
    for t, tu in zip(tri, uv):
        if leg[t].all(): continue
        def shade(L, t=t, tu=tu):
            st = L @ tu; px = np.clip((st[:, 0] * tex.shape[1]).astype(int), 0, tex.shape[1] - 1); py = np.clip(((1 - st[:, 1]) * tex.shape[0]).astype(int), 0, tex.shape[0] - 1)
            return tex[py, px], L @ no[t]
        draw(co[t], shade)
    if f"{name}|gun" in d:
        g = d[f"{name}|gun"]; P, T = box(g + np.array([0, -1.0, 0]), g + np.array([0, GUN_LEN, 0]))
        for k, t in enumerate(T):
            def shade(L):
                v = (L @ P[t])[:, 1] - g[1]; side = (L @ P[t])[:, 0] - g[0]
                c = np.where((side < 0)[:, None], np.array([188, 228, 214.]), np.array([86, 122, 128.]))
                c[v < 3] = (40, 44, 58); return c, np.tile([0, 0, 1.0], (len(L), 1))
            draw(P[t], shade)
    return depth, col, nrm

def sprite(d, name, pal, line=2.6, gain=1.12):
    depth, col, nrm = raster(d, name); cov = depth > -1e8
    nrm /= np.linalg.norm(nrm, axis=-1, keepdims=True) + 1e-9
    lam = np.clip(nrm @ LIGHT, 0, 1); band = np.where(lam > 0.9, 1.18, np.where(lam > 0.62, 1.0, 0.72))   # three flat tones
    lit = np.clip(col * band[..., None] * gain, 0, 255)
    blk = lambda a: a.reshape(S, SS, S, SS, *a.shape[2:]).swapaxes(1, 2).reshape(S, S, SS * SS, *a.shape[2:])
    C, L, Z = blk(cov), blk(lit), blk(np.where(cov, depth, np.nan))
    on = C.mean(-1) >= 0.45
    full = pal; G = blk((np.abs(col - np.array([188, 228, 214.])).sum(-1) < 40) & cov)
    pal = pal[pal @ np.array([0.3, 0.59, 0.11]) < 170]                 # no gun-metal whites on the body
    idx = np.argmin(((L[..., None, :] - pal[None, None, None]) ** 2 * np.array([2, 4, 3])).sum(-1), axis=-1)   # snap every sample...
    out = np.zeros((S, S, 4), np.uint8); height = np.full((S, S), -1e3)
    for y, x in zip(*np.nonzero(on)):
        v = idx[y, x][C[y, x]]; out[y, x, :3] = pal[np.bincount(v).argmax()]; out[y, x, 3] = 255   # ...and keep the commonest colour (crisp, no mush)
        height[y, x] = np.median(Z[y, x][C[y, x]])
    dark = pal[np.argmin(pal.sum(1))]
    pad_h = np.pad(height, 1, constant_values=-1e3); pad_on = np.pad(on, 1)
    edge = np.zeros_like(on)
    for dy, dx in ((0, 1), (1, 0), (0, -1), (-1, 0)):
        nh = pad_h[1 + dy:S + 1 + dy, 1 + dx:S + 1 + dx]; no_ = pad_on[1 + dy:S + 1 + dy, 1 + dx:S + 1 + dx]
        edge |= on & (~no_ | (nh > height + line))                  # silhouette rim + where something clearly higher overlaps
    for y, x in zip(*np.nonzero(G.mean(-1) > 0.25)): out[y, x] = (*full[np.argmin(((full - np.array([188, 228, 214])) ** 2).sum(1))], 255)
    inner = np.zeros_like(on)
    for dy, dx in ((0, 1), (1, 0), (0, -1), (-1, 0)):
        nh = pad_h[1 + dy:S + 1 + dy, 1 + dx:S + 1 + dx]; inner |= on & pad_on[1 + dy:S + 1 + dy, 1 + dx:S + 1 + dx] & (nh > height + line)
    rim = ~on & (pad_on[0:S, 1:S + 1] | pad_on[2:, 1:S + 1] | pad_on[1:S + 1, 0:S] | pad_on[1:S + 1, 2:])
    out[inner, :3] = dark; out[rim, :3] = dark; out[rim, 3] = 255        # outline sits around the shape, not eating into it
    return out

def crop(a):
    ys, xs = np.nonzero(a[..., 3]); return a[ys.min():ys.max() + 1, xs.min():xs.max() + 1]

if __name__ == "__main__":
    d = np.load(sys.argv[1] if len(sys.argv) > 1 else OUT / "operator" / "poses.npz")
    cat = load()["bs_actor_animations"]; sheet_img = Image.open(RAW / "textures__spritesheets__bs_actor_animations.png").convert("RGBA")
    pal = game_palette(40)
    pairs = [("idle", "player_unarmed_idle", 1), ("walk_a", "player_unarmed_walk", 4), ("walk_mid", "player_unarmed_walk", 7), ("walk_b", "player_unarmed_walk", 11),
             ("pistol", "player_mk23_walk", 1), ("pistol_b", "player_mk23_walk", 8)]
    cells = []; Z = 9
    for name, anim, i in pairs:
        x, y, w, h = cat[anim][i]; ref = crop(np.array(sheet_img.crop((x, y, x + w, y + h)))); ours = crop(sprite(d, name, pal))
        smooth = d  # keep reference to data
        dep, col, nr = raster(d, name); cov = dep > -1e8
        sm = np.dstack([np.clip(col * (0.6 + 0.6 * np.clip(nr @ LIGHT, 0, 1))[..., None], 0, 255), cov * 255]).astype(np.uint8)
        sm = np.array(Image.fromarray(crop(sm), "RGBA").resize((ours.shape[1] * Z, ours.shape[0] * Z), Image.LANCZOS))
        ims = [Image.fromarray(a, "RGBA").resize((a.shape[1] * Z, a.shape[0] * Z), Image.NEAREST) for a in (ref, ours)] + [Image.fromarray(sm, "RGBA")]
        print(f"{name:9s} original {ref.shape[1]}x{ref.shape[0]}  ours {ours.shape[1]}x{ours.shape[0]}")
        cells.append(ims)
    colw = max(im.width for c in cells for im in c) + 30
    rowh = [max(im.height for im in c) + 24 for c in cells]
    out = Image.new("RGBA", (colw * 3, sum(rowh)), (58, 60, 70, 255)); y = 0
    for c, rh in zip(cells, rowh):
        for k, im in enumerate(c): out.alpha_composite(im, (k * colw + (colw - im.width) // 2, y + (rh - im.height) // 2))
        y += rh
    out.save(OUT / "operator" / "topdown.png"); print("->", OUT / "operator" / "topdown.png", out.size)
