"""Learned look: shading rank per body part is mapped to the game's own colours by quantile matching (so each part's colour
distribution matches the original art), plus a line shader (dark where part / depth / normal change).
   python stylize.py [calib.json]   -> out/style/compare.png + metrics"""
import json, sys, collections
import numpy as np
from PIL import Image
import render3d as R, calib
from catalog import OUT
from pixelate import game_palette
from learn_look import frame_features

PAL = None
def pal():
    global PAL
    if PAL is None: PAL = game_palette(40)
    return PAL
def lum(c): return c @ np.array([0.30, 0.59, 0.11])

def passes(pose, shape, weapon):
    """cov, part, normal, depth on the sprite canvas (from the supersampled render)."""
    d, pid, nrm = R.render(R.build(pose, shape, weapon), ss=3); S = R.CANVAS
    c, p, n = frame_features(pose, shape, weapon)
    dz = np.where(pid >= 0, d, np.nan).reshape(S, 3, S, 3)
    with np.errstate(all="ignore"): dep = np.nanmean(dz, axis=(1, 3))
    return c, p, n, np.nan_to_num(dep, nan=-50.0)

def light(n):
    return np.clip((n * R.LIGHT).sum(-1), 0, 1)

def learn(samples):
    """samples: list of (part, L, pal_idx) arrays from training frames -> per-part (sorted L, colour sequence by luminance)."""
    P = pal(); tab = {}
    by = collections.defaultdict(lambda: ([], []))
    for part, L, ci in samples:
        for pp in np.unique(part):
            m = part == pp; by[pp][0].append(L[m]); by[pp][1].append(ci[m])
    for pp, (Ls, cs) in by.items():
        L = np.sort(np.concatenate(Ls)); ci = np.concatenate(cs)
        order = np.argsort(lum(P[ci])); tab[pp] = (L, ci[order])
    return tab

def stylize(c, part, n, dep, tab, line_thr=(2.2, 0.55)):
    P = pal(); S = R.CANVAS; out = np.zeros((S, S, 4), np.uint8); L = light(n)
    # cavity-ish term: lower surfaces (farther from camera) shade darker, like the originals' recessed arms/legs
    L = np.clip(L - 0.012 * np.clip(dep.max() - dep, 0, 30), 0, 1)
    dark = P[np.argmin(P.sum(1))]
    for pp in np.unique(part[c]):
        if pp < 0: continue
        m = c & (part == pp)
        if pp in tab:
            Ls, seq = tab[pp]; q = np.searchsorted(Ls, L[m]) / max(1, len(Ls)); out[m, :3] = P[seq[np.minimum((q * len(seq)).astype(int), len(seq) - 1)]]
        else: out[m, :3] = P[np.argsort(lum(P))[len(P) // 4]]
    out[..., 3] = np.where(c, 255, 0)
    # line shader: mark the farther / occluded side of every part, depth or normal discontinuity + the silhouette rim
    pad = lambda a, v: np.pad(a, 1, constant_values=v)
    cp, pp_, dp, npd = pad(c, False), pad(part, -1), pad(dep, -50.0), np.pad(n, ((1, 1), (1, 1), (0, 0)))
    edge = np.zeros_like(c)
    for dy, dx in ((0, 1), (1, 0), (0, -1), (-1, 0)):
        sl = (slice(1 + dy, S + 1 + dy), slice(1 + dx, S + 1 + dx))
        nb_c, nb_p, nb_d, nb_n = cp[sl], pp_[sl], dp[sl], npd[sl]
        rim = c & ~nb_c
        farther = c & nb_c & (nb_d > dep + line_thr[0])           # a neighbour clearly closer to the camera covers us
        crease = c & nb_c & ((n * nb_n).sum(-1) < line_thr[1]) & (nb_d >= dep - 0.5)
        edge |= rim | farther | crease
    out[edge, :3] = dark
    return out

def metrics(out, ref_rgba, ref_mask, c):
    P = pal(); S = R.CANVAS
    def hist(rgba, m):
        idx = np.argmin(((rgba[..., :3].astype(float)[..., None, :] - P[None, None]) ** 2).sum(-1), axis=-1)[m]
        return np.bincount(idx, minlength=len(P)) / max(1, m.sum()), (rgba[..., :3].astype(float).sum(-1) < 90)[m].mean() if m.any() else 0
    h1, d1 = hist(out, c); h2, d2 = hist(ref_rgba, ref_mask)
    u = (c | ref_mask).sum()
    return dict(iou=(c & ref_mask).sum() / u if u else 0, hist=float(np.minimum(h1, h2).sum()), dark_gap=abs(d1 - d2), dark_ref=d2, dark_out=d1)

if __name__ == "__main__":
    src = OUT / (sys.argv[1] if len(sys.argv) > 1 else "calib.json")
    d = json.loads(src.read_text()); shape = {**R.SHAPE0, **d["shape"]}; fr = calib.frames(); P = pal()
    ps = [passes(p, shape, f["weapon"]) for f, p in zip(fr, d["poses"])]
    samples = []
    for (c, part, n, dep), f in zip(ps, fr):
        idx = np.argmin(((f["rgba"][..., :3].astype(float)[..., None, :] - P[None, None]) ** 2).sum(-1), axis=-1); m = c & f["mask"]
        samples.append((part[m], light(n)[m], idx[m]))
    tab = learn(samples)
    res = []; outs = []
    for (c, part, n, dep), f in zip(ps, fr):
        o = stylize(c, part, n, dep, tab); outs.append(o); res.append(metrics(o, f["rgba"], f["mask"], c))
    by = collections.defaultdict(list)
    for f, r in zip(fr, res): by[f["anim"]].append(r)
    print("per animation (iou / colour-histogram match / dark-share gap):")
    for a, rs in by.items(): print(f"  {a:28s} {np.mean([r['iou'] for r in rs]):.3f}  {np.mean([r['hist'] for r in rs]):.3f}  {np.mean([r['dark_gap'] for r in rs]):.3f}")
    print(f"MEAN iou {np.mean([r['iou'] for r in res]):.3f}  hist {np.mean([r['hist'] for r in res]):.3f}  dark_gap {np.mean([r['dark_gap'] for r in res]):.3f}  (ref dark {np.mean([r['dark_ref'] for r in res]):.2f}, ours {np.mean([r['dark_out'] for r in res]):.2f})")
    (OUT / "style").mkdir(exist_ok=True); pick = [0, 4, 9, 13, 20, 24, 30, 36, 42, 50]; sc = 5
    rows = []
    for i in pick:
        f = fr[i]; ys, xs = np.nonzero(f["mask"] | (outs[i][..., 3] > 0)); x0, x1, y0, y1 = xs.min(), xs.max() + 1, ys.min(), ys.max() + 1
        a = Image.fromarray(f["rgba"][y0:y1, x0:x1], "RGBA"); b = Image.fromarray(outs[i][y0:y1, x0:x1], "RGBA")
        row = Image.new("RGBA", ((x1 - x0) * sc * 2 + 12, (y1 - y0) * sc + 6), (40, 40, 48, 255))
        row.alpha_composite(a.resize((a.width * sc, a.height * sc), Image.NEAREST), (3, 3)); row.alpha_composite(b.resize((b.width * sc, b.height * sc), Image.NEAREST), (a.width * sc + 9, 3)); rows.append(row)
    cols = 5; cw = max(r.width for r in rows); ch = max(r.height for r in rows)
    sheet = Image.new("RGBA", (cols * cw, ((len(rows) + cols - 1) // cols) * ch), (40, 40, 48, 255))
    for k, r in enumerate(rows): sheet.alpha_composite(r, ((k % cols) * cw, (k // cols) * ch))
    sheet.save(OUT / "style" / "compare.png"); print("sheet -> out/style/compare.png")
