"""Phase 4: fit the rig's pose to each reference frame's silhouette (IoU), with hill-climbing; numpy only."""
import json, sys, time, pathlib
import numpy as np
from PIL import Image
import render3d as R
from catalog import load, RAW, OUT

def ref_mask(sheet_im, rect):
    x, y, w, h = rect
    a = np.array(sheet_im.crop((x, y, x + w, y + h)).convert("RGBA"))[..., 3] > 0
    m = np.zeros((R.CANVAS, R.CANVAS), bool)
    oy, ox = R.CANVAS // 2 - h // 2, R.CANVAS // 2 - w // 2
    m[oy:oy + h, ox:ox + w] = a
    return m, np.array(sheet_im.crop((x, y, x + w, y + h)).convert("RGBA")), (ox, oy)

def iou(a, b):
    u = (a | b).sum(); return (a & b).sum() / u if u else 0.0

def model_mask(p):
    d, pid, n = R.render(R.build(p)); return R.mask_of(pid), pid, n

def loss(p, ref):
    return 1 - iou(model_mask(p)[0], ref)

def fit(ref, start, rounds=40, free=None):
    p = {**R.DEFAULT, **start}; best = loss(p, ref)
    steps = {k: (hi - lo) / 8 for k, (lo, hi) in R.BOUNDS.items()}
    keys = free or list(R.BOUNDS)
    for r in range(rounds):
        improved = False
        for k in keys:
            for sgn in (1, -1):
                q = dict(p); q[k] = float(np.clip(q[k] + sgn * steps[k], *R.BOUNDS[k]))
                if q[k] == p[k]: continue
                l = loss(q, ref)
                if l < best - 1e-9: p, best, improved = q, l, True; break
        if not improved:
            steps = {k: v * 0.5 for k, v in steps.items()}
            if max(steps.values()) < 0.3: break
    return p, 1 - best

def fit_multi(ref, prev, rounds, starts=8, seed=0):
    """Hill-climb from the previous frame's pose, the default pose and random poses; keep the best."""
    rng = np.random.default_rng(seed); cands = [prev, {}]
    for _ in range(starts - 2):
        cands.append({k: float(rng.uniform(lo, hi)) for k, (lo, hi) in R.BOUNDS.items() if k not in ("sw", "td")})
    best = None
    for c in cands:
        p, s = fit(ref, c, rounds=rounds)
        if best is None or s > best[1]: best = (p, s)
    return best

def contact(anim, out_name, scale=6, rounds=40, sheet="bs_actor_animations", only=None):
    cat = load(); im = Image.open(RAW / f"textures__spritesheets__{sheet}.png").convert("RGBA")
    frames = cat[sheet][anim]; idx = sorted(frames)
    # animations reuse pictures: fit each distinct rect once
    seen = {}; results = {}; prev = {}
    t0 = time.time()
    for i in idx:
        key = tuple(frames[i])
        if key not in seen:
            ref, rgba, off = ref_mask(im, frames[i])
            p, s = fit_multi(ref, prev, rounds=rounds); prev = p
            seen[key] = (ref, rgba, p, s)
        results[i] = seen[key]
    cols = len(seen); cell = R.CANVAS * scale
    sheetim = Image.new("RGBA", (cols * cell, 3 * cell + 4), (40, 40, 48, 255)); report = []
    for c, (key, (ref, rgba, p, s)) in enumerate(seen.items()):
        d, pid, n = R.render(R.build(p)); sm = R.shade(pid, n)
        refim = np.zeros((R.CANVAS, R.CANVAS, 4), np.uint8); h, w = rgba.shape[:2]
        oy, ox = R.CANVAS // 2 - h // 2, R.CANVAS // 2 - w // 2; refim[oy:oy + h, ox:ox + w] = rgba
        mk = R.mask_of(pid); diff = np.tile(np.array([40, 40, 48, 255], np.uint8), (R.CANVAS, R.CANVAS, 1))
        diff[ref & mk] = (200, 200, 200, 255); diff[ref & ~mk] = (220, 60, 60, 255); diff[~ref & mk] = (60, 120, 230, 255)
        for r, arr in enumerate((refim, sm, diff)):
            sheetim.alpha_composite(Image.fromarray(arr, "RGBA").resize((cell, cell), Image.NEAREST), (c * cell, r * (cell + 2)))
        report.append(round(s, 3))
    sheetim.save(OUT / out_name)
    (OUT / (out_name + ".json")).write_text(json.dumps({"anim": anim, "iou": report, "params": [list(v[2].values()) for v in seen.values()]}))
    print(anim, "IoU per distinct frame:", report, f"mean {np.mean(report):.3f}", f"{time.time()-t0:.0f}s")

if __name__ == "__main__":
    contact(sys.argv[1], sys.argv[2], rounds=int(sys.argv[3]) if len(sys.argv) > 3 else 40)
