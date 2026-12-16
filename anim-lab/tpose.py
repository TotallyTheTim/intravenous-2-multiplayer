"""Calibrate limb lengths + thickness on the 'rest pose' frame: player_death_2 late frames (arms out, legs in a V, nothing occluded).
   Blood / spark decals are masked out. Joint CMA over the shape and that frame's pose; the result seeds all other fits."""
import json, sys, numpy as np
from PIL import Image
import render3d as R, calib, fit2
from catalog import load, RAW, OUT

HEAD_BLOOD = None
def clean_mask(rgba):
    r, g, b, a = [rgba[..., i].astype(int) for i in range(4)]
    blood = (r > 70) & (r > g * 2 + 25) & (b < 90) & (g < 80)
    spark = (r > 225) & (g > 225) & (b > 225)
    head_zone = np.zeros_like(blood); head_zone[:rgba.shape[0], :] = True
    return (a > 0) & ~spark & (~blood | HEAD_BLOOD)

def rest_frame(idx=12):
    cat = load()["bs_actor_animations"]["player_death_2"]; im = Image.open(RAW / "textures__spritesheets__bs_actor_animations.png").convert("RGBA")
    x, y, w, h = cat[idx]; crop = np.array(im.crop((x, y, x + w, y + h)))
    global HEAD_BLOOD
    HEAD_BLOOD = np.zeros((h, w), bool); HEAD_BLOOD[:min(h, 48), :] = True   # blood on the head (crop rows <= 47 of this frame) is the head's outline; tendrils below are decals
    m = np.zeros((R.CANVAS, R.CANVAS), bool); oy, ox = R.CANVAS // 2 - h // 2, R.CANVAS // 2 - w // 2
    m[oy:oy + h, ox:ox + w] = clean_mask(crop); full = np.zeros((R.CANVAS, R.CANVAS, 4), np.uint8); full[oy:oy + h, ox:ox + w] = crop
    return m, full

SK = list(R.SHAPE_BOUNDS)
if __name__ == "__main__":
    idx = int(sys.argv[1]) if len(sys.argv) > 1 else 12
    ref, full = rest_frame(idx); base = json.loads((OUT / "calib2.json").read_text()); shape0 = {**R.SHAPE0, **base["shape"]}
    TIGHT = dict(W=(15, 22), D=(6, 12), Lc=(6, 11), Ls=(6, 11), Hw=(6, 11), neck=(5, 10), lu=(6, 10), lf=(5, 9), tl=(7, 11), sl=(7, 11))
    bounds = {k: TIGHT.get(k, R.SHAPE_BOUNDS[k]) for k in SK}
    nS = len(SK); slo = np.array([bounds[k][0] for k in SK]); shi = np.array([bounds[k][1] for k in SK])
    def unpack(z):
        sh = {k: float(slo[i] + np.clip(z[i], 0, 1) * (shi[i] - slo[i])) for i, k in enumerate(SK)}; return sh, fit2.to_pose(z[nS:])
    def f(z):
        sh, p = unpack(z); return fit2.soft_loss(p, sh, "none", ref)
    zs = np.array([(shape0.get(k, R.SHAPE0[k]) - slo[i]) / (shi[i] - slo[i]) for i, k in enumerate(SK)])
    rng = np.random.default_rng(0); best = None
    for pitch in (85, -85):
        init = {**R.POSE0, "yaw": 180.0, "pitch": float(pitch), "y": 4.0, "aswL": -20, "aswR": -20, "aoutL": 85, "aoutR": 85, "abendL": 10, "abendR": 10, "loutL": 12, "loutR": 12, "lkneeL": 0, "lkneeR": 0}
        l, z = fit2.cma(np.concatenate([zs, fit2.to_z(init)]), f, 0.12, 160, rng)
        print("pitch", pitch, "loss", round(l, 4), flush=True)
        if best is None or l < best[0]: best = (l, z)
    sh, p = unpack(best[1]); _, pid, nrm = R.render(R.build(p, sh, "none"), ss=3); m = R.mask_of(pid, ss=3)
    iou = (m & ref).sum() / (m | ref).sum(); print("rest-pose IoU", round(float(iou), 3)); print({k: round(v, 2) for k, v in sh.items()})
    (OUT / "tpose.json").write_text(json.dumps({"shape": sh, "pose": p, "iou": float(iou)}, indent=1))
    sm = R.shade(pid, nrm); diff = np.tile(np.array([40, 40, 48, 255], np.uint8), (64, 64, 1)); diff[ref & m] = (200, 200, 200, 255); diff[ref & ~m] = (220, 60, 60, 255); diff[~ref & m] = (60, 120, 230, 255)
    ys, xs = np.nonzero(ref | m); y0, y1, x0, x1 = max(0, ys.min() - 2), ys.max() + 3, max(0, xs.min() - 2), xs.max() + 3
    row = [Image.fromarray(a[y0:y1, x0:x1], "RGBA").resize(((x1 - x0) * 10, (y1 - y0) * 10), Image.NEAREST) for a in (full, sm, diff)]
    sheet = Image.new("RGBA", (sum(r.width for r in row) + 20, row[0].height), (40, 40, 48, 255)); x = 0
    for r in row: sheet.alpha_composite(r, (x, 0)); x += r.width + 10
    sheet.save(OUT / "tpose.png")
