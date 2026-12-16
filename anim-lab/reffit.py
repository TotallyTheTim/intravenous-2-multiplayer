"""Fit the rig to the muscular front-view reference (clean, no gore), orthographic front view.
   python reffit.py [seed_count]  -> out/ref_fit.json, out/ref_fit.png"""
import json, sys, multiprocessing as mp
import numpy as np
from PIL import Image
import render3d as R, fit2
from catalog import OUT

REF = r"C:\Users\TimHuijkman\AppData\Local\Temp\claude\9b01d68d20a6dbba\6148c3d0-c14e-40fc-80ca-df74b241de06\images\1.png"
M = np.array([[1, 0, 0], [0, 0, 1], [0, 1, 0]], float)
SK = list(R.SHAPE0); BAND = {k: (v * 0.72, v * 1.28) for k, v in R.SHAPE0.items()}
slo = np.array([BAND[k][0] for k in SK]); shi = np.array([BAND[k][1] for k in SK])
nS = len(SK); nP = len(fit2.KEYS)

def ref_mask():
    a = np.array(Image.open(REF).convert("RGBA")); bg = a[0, 0, :3].astype(int)
    m = np.abs(a[..., :3].astype(int) - bg).sum(-1) > 30; ys, xs = np.nonzero(m); y0, x0, y1, x1 = ys.min(), xs.min(), ys.max() + 1, xs.max() + 1
    h, w = (y1 - y0) // 8, (x1 - x0) // 8; art = np.zeros((h, w), bool)
    for j in range(h):
        for i in range(w): art[j, i] = m[y0 + 8 * j + 4, x0 + 8 * i + 4]
    out = np.zeros((R.CANVAS, R.CANVAS), bool); oy, ox = (R.CANVAS - h) // 2, (R.CANVAS - w) // 2; out[oy:oy + h, ox:ox + w] = art
    return out

FREE = [k + s for s in "LR" for k in ("asw", "aout", "abend", "aroll", "lout", "lsw", "lknee")]
def unpack(z):
    sh = {k: float(slo[i] + np.clip(z[i], 0, 1) * (shi[i] - slo[i])) for i, k in enumerate(SK)}
    p = dict(R.POSE0)
    for j, k in enumerate(FREE):
        lo, hi = R.POSE_BOUNDS[k]; p[k] = lo + np.clip(z[nS + j], 0, 1) * (hi - lo)
    p["x"] = (np.clip(z[nS + len(FREE)], 0, 1) - 0.5) * 8
    return sh, p, (np.clip(z[-1], 0, 1) - 0.5) * 30

def front_ells(pose, shape, dz):
    return [R.Ell(M @ e.c + np.array([0, dz, 0]), M @ e.R, e.r, e.part) for e in R.build(pose, shape, "none")]

def loss(z, ref, ss=2):
    sh, p, dz = unpack(z); _, pid, _ = R.render(front_ells(p, sh, dz), ss=ss)
    cov = (pid >= 0).reshape(R.CANVAS, ss, R.CANVAS, ss).mean(axis=(1, 3)); r = ref.astype(float); u = np.maximum(cov, r).sum()
    return 1 - np.minimum(cov, r).sum() / u + 0.002 * (np.abs(z[:nS] - 0.5) ** 2).sum()

def job(seed):
    roll = 90 if seed % 2 == 0 else -90
    ref = ref_mask(); rng = np.random.default_rng(seed)
    init = {}
    for s in "LR": init.update({"asw" + s: 0, "aout" + s: 85, "abend" + s: 100, "aroll" + s: roll, "lout" + s: 16, "lsw" + s: 0, "lknee" + s: 0})
    zs = np.array([(R.SHAPE0[k] - slo[i]) / (shi[i] - slo[i]) for i, k in enumerate(SK)])
    z0 = np.concatenate([zs, [(init[k] - R.POSE_BOUNDS[k][0]) / (R.POSE_BOUNDS[k][1] - R.POSE_BOUNDS[k][0]) for k in FREE], [0.5, 0.5]])
    l, z = fit2.cma(z0, lambda x: loss(x, ref), 0.15, 420, rng, lam=30)
    return l, z

if __name__ == "__main__":
    n = int(sys.argv[1]) if len(sys.argv) > 1 else 3
    with mp.Pool(n) as pool: res = pool.map(job, range(n))
    l, z = min(res, key=lambda r: r[0]); sh, p, dz = unpack(z); ref = ref_mask()
    _, pid, nrm = R.render(front_ells(p, sh, dz), ss=3); m = R.mask_of(pid, ss=3); iou = float((m & ref).sum() / (m | ref).sum())
    print("front-view IoU", round(iou, 3), "all seeds:", [round(1 - r[0], 3) for r in res]); print({k: round(v, 2) for k, v in sh.items()})
    (OUT / "ref_fit.json").write_text(json.dumps({"shape": sh, "pose": p, "dz": dz, "iou": iou}, indent=1))
    sm = R.shade(pid, nrm); diff = np.tile(np.array([40, 40, 48, 255], np.uint8), (64, 64, 1)); diff[ref & m] = (200, 200, 200, 255); diff[ref & ~m] = (220, 60, 60, 255); diff[~ref & m] = (60, 120, 230, 255)
    refrgba = np.array(Image.open(REF).convert("RGBA")); ys, xs = np.nonzero(ref | m); y0, y1, x0, x1 = ys.min() - 1, ys.max() + 2, xs.min() - 1, xs.max() + 2
    pic = Image.open(REF).convert("RGBA"); sc = 10
    refimg = pic.resize((pic.width * (x1 - x0 - 2) * sc // pic.width * 1, pic.height * (y1 - y0 - 2) * sc // pic.height), Image.NEAREST)
    cells = [refimg] + [Image.fromarray(a[y0:y1, x0:x1], "RGBA").resize(((x1 - x0) * sc, (y1 - y0) * sc), Image.NEAREST) for a in (sm, diff)]
    H = max(c.height for c in cells); sheet = Image.new("RGBA", (sum(c.width for c in cells) + 30, H), (40, 40, 48, 255)); x = 0
    for c in cells: sheet.alpha_composite(c, (x, 0)); x += c.width + 10
    sheet.save(OUT / "ref_fit.png")
