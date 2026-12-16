"""Phase 4 (v2): calibrate ONE shared body shape against many different animations, fitting a pose per frame.
   python calib.py [outer_iterations]      writes out/calib_sheet.png, out/calib.json   (all local, git-ignored)"""
import json, sys, time, multiprocessing as mp
import numpy as np
from PIL import Image
import render3d as R
from catalog import load, RAW, OUT

SHEET = "bs_actor_animations"
FIT_SS = 2
# (animation, how many distinct frames to sample, weapon model)
CALIB = [("player_unarmed_idle", 2, "none"), ("player_unarmed_walk", 3, "none"), ("player_unarmed_run", 4, "none"),
         ("player_crawl", 4, "none"), ("player_get_up", 4, "none"),
         ("player_death_1", 4, "none"), ("player_death_2", 3, "none"), ("player_death_3", 3, "none"), ("player_death_4", 3, "none"),
         ("player_unarmed_melee", 3, "none"), ("player_kick", 2, "none"),
         ("player_mk23_walk", 2, "pistol"), ("player_mk23_shoot", 2, "pistol"), ("player_mk23_reload_fast", 4, "pistol"),
         ("player_ak_walk", 2, "rifle"), ("player_ak_shoot", 2, "rifle"), ("player_ak_reload_fast", 4, "rifle"),
         ("player_870_reload_fast", 3, "shotgun"), ("player_sawedoff_shoot", 2, "pistol")]

def ref_of(im, rect):
    x, y, w, h = rect
    crop = np.array(im.crop((x, y, x + w, y + h)).convert("RGBA"))
    m = np.zeros((R.CANVAS, R.CANVAS), bool); oy, ox = R.CANVAS // 2 - h // 2, R.CANVAS // 2 - w // 2
    m[oy:oy + h, ox:ox + w] = crop[..., 3] > 0
    full = np.zeros((R.CANVAS, R.CANVAS, 4), np.uint8); full[oy:oy + h, ox:ox + w] = crop
    return m, full

def frames():
    cat = load()[SHEET]; im = Image.open(RAW / f"textures__spritesheets__{SHEET}.png").convert("RGBA"); out = []
    for anim, k, weapon in CALIB:
        fr = cat[anim]; uniq = []
        for i in sorted(fr):
            if list(fr[i]) not in uniq: uniq.append(list(fr[i]))
        pick = [uniq[int(round(j * (len(uniq) - 1) / max(1, k - 1)))] for j in range(k)] if len(uniq) > k else uniq
        for rect in pick:
            m, full = ref_of(im, rect); out.append(dict(anim=anim, weapon=weapon, mask=m, rgba=full))
    return out

def mask_for(pose, shape, weapon):
    _, pid, _ = R.render(R.build(pose, shape, weapon), ss=FIT_SS)
    return R.mask_of(pid, ss=FIT_SS)

def iou(a, b):
    u = (a | b).sum(); return (a & b).sum() / u if u else 0.0

def loss(pose, shape, weapon, ref):
    reg = sum(((pose[k] - R.POSE0[k]) / (hi - lo)) ** 2 for k, (lo, hi) in R.POSE_BOUNDS.items() if k not in ("x", "y", "yaw", "pitch", "roll"))
    return 1 - iou(mask_for(pose, shape, weapon), ref) + 0.002 * reg

def climb(pose, shape, weapon, ref, rounds=40, min_step=0.4):
    keys = [k for k in R.POSE_BOUNDS if weapon != "none" or k not in ("wyaw", "wpitch")]
    steps = {k: (hi - lo) / 8 for k, (lo, hi) in R.POSE_BOUNDS.items()}
    best = loss(pose, shape, weapon, ref)
    for _ in range(rounds):
        improved = False
        for k in keys:
            for sg in (1, -1):
                q = dict(pose); lo, hi = R.POSE_BOUNDS[k]; q[k] = float(np.clip(q[k] + sg * steps[k], lo, hi))
                if q[k] == pose[k]: continue
                l = loss(q, shape, weapon, ref)
                if l < best - 1e-9: pose, best, improved = q, l, True; break
        if not improved:
            steps = {k: v * 0.5 for k, v in steps.items()}
            if max(steps.values()) < min_step: break
    return pose, best

def starts(weapon, seed):
    rng = np.random.default_rng(seed); out = []
    base = dict(R.POSE0)
    if weapon != "none": base.update(aswL=50, abendL=50, aswR=60, abendR=60, aoutL=15, aoutR=15)
    out.append(dict(base))
    for pitch in (85, -85):
        for yaw in (0, 180): out.append({**base, "pitch": pitch, "yaw": yaw})
    for _ in range(2):
        out.append({k: (float(rng.uniform(lo, hi)) if k not in ("x", "y") else 0.0) for k, (lo, hi) in R.POSE_BOUNDS.items() if k not in ("pitch", "yaw")} | {"pitch": 0.0, "yaw": 0.0})
    return out

def job(args):
    ref, weapon, shape, init, seed, rounds = args
    cands = [init] if init else starts(weapon, seed)
    best = None
    for c in cands:
        p, l = climb({**R.POSE0, **c}, shape, weapon, ref, rounds=rounds)
        if best is None or l < best[1]: best = (p, l)
    p, l = best
    return p, float(iou(mask_for(p, shape, weapon), ref))

def fit_shape(poses, fr, shape, rounds=2):
    def total(s): return np.mean([iou(mask_for(p, s, f["weapon"]), f["mask"]) for p, f in zip(poses, fr)])
    best = total(shape); steps = {k: (hi - lo) / 10 for k, (lo, hi) in R.SHAPE_BOUNDS.items()}
    for _ in range(rounds):
        for k in R.SHAPE_BOUNDS:
            for sg in (1, -1):
                q = dict(shape); lo, hi = R.SHAPE_BOUNDS[k]; q[k] = float(np.clip(q[k] + sg * steps[k], lo, hi))
                if q[k] == shape[k]: continue
                v = total(q)
                if v > best + 1e-6: shape, best = q, v; break
        steps = {k: v * 0.6 for k, v in steps.items()}
    return shape, best

def job2(args):
    """Re-fit one frame's pose from its current pose (short) under a candidate shape."""
    ref, weapon, shape, init = args
    p, l = climb({**R.POSE0, **init}, shape, weapon, ref, rounds=8, min_step=1.0)
    return p, float(iou(mask_for(p, shape, weapon), ref))

SUBSET = [("player_unarmed_idle", 0), ("player_unarmed_walk", 0), ("player_unarmed_run", 2), ("player_crawl", 0), ("player_crawl", 1),
          ("player_crawl", 3), ("player_get_up", 1), ("player_get_up", 3), ("player_death_1", 0), ("player_death_1", 3),
          ("player_death_2", 0), ("player_death_3", 0), ("player_death_4", 0), ("player_death_4", 2), ("player_unarmed_melee", 0),
          ("player_mk23_walk", 0), ("player_mk23_reload_fast", 0), ("player_ak_reload_fast", 0), ("player_870_reload_fast", 0)]

def shape_search(n_cand=120, seed=1):
    """Hill-climb the shared shape; every candidate re-fits the poses of a diverse subset first (poses adapt to shape)."""
    fr = frames(); old = json.loads((OUT / "calib.json").read_text()); poses = old["poses"]; shape = {**R.SHAPE0, **old["shape"]}
    idx = []; seen = {}
    for n, f in enumerate(fr):
        k = seen.get(f["anim"], 0); seen[f["anim"]] = k + 1
        if (f["anim"], k) in SUBSET: idx.append(n)
    rng = np.random.default_rng(seed); t0 = time.time()
    with mp.Pool(max(1, mp.cpu_count() - 2)) as pool:
        def evaluate(s, ps):
            res = pool.map(job2, [(fr[i]["mask"], fr[i]["weapon"], s, ps[i]) for i in idx]); return [r[0] for r in res], float(np.mean([r[1] for r in res]))
        sub_p, best = evaluate(shape, poses); sub = dict(zip(idx, sub_p)); poses = [sub.get(i, p) for i, p in enumerate(poses)]
        print(f"start mean IoU on {len(idx)} frames: {best:.3f}", flush=True)
        keys = list(R.SHAPE_BOUNDS); scale = 0.25
        for c in range(n_cand):
            q = dict(shape)
            for k in rng.choice(keys, size=rng.integers(1, 3), replace=False):
                lo, hi = R.SHAPE_BOUNDS[k]; q[k] = float(np.clip(q[k] + rng.normal(0, scale) * (hi - lo) * 0.3, lo, hi))
            new_p, v = evaluate(q, poses)
            if v > best + 1e-4:
                shape, best = q, v; sub = dict(zip(idx, new_p)); poses = [sub.get(i, p) for i, p in enumerate(poses)]
                print(f"cand {c}: IoU {best:.3f}  ({time.time() - t0:.0f}s)", {k: round(v, 1) for k, v in shape.items()}, flush=True)
            if c % 30 == 29: scale *= 0.7
        # final: refit ALL frames with the best shape, multi-start from current poses
        res = pool.map(job2, [(f["mask"], f["weapon"], shape, poses[i]) for i, f in enumerate(fr)])
        poses = [r[0] for r in res]; ious = [r[1] for r in res]
    sheet(fr, poses, shape, ious, OUT / "calib_sheet2.png")
    by = {}
    for f, v in zip(fr, ious): by.setdefault(f["anim"], []).append(round(v, 3))
    (OUT / "calib2.json").write_text(json.dumps({"shape": shape, "iou_by_anim": by, "mean": float(np.mean(ious)), "poses": poses}, indent=1))
    print("FINAL mean IoU", round(float(np.mean(ious)), 3)); print({k: round(v, 2) for k, v in shape.items()})
    for a, v in by.items(): print(f"  {a}: {v}")

def sheet(fr, poses, shape, ious, path, scale=3):
    cell = R.CANVAS * scale; cols = 3; rows = (len(fr) + cols - 1) // cols
    im = Image.new("RGBA", (cols * (3 * cell + 8), rows * (cell + 4)), (40, 40, 48, 255))
    for n, (f, p, v) in enumerate(zip(fr, poses, ious)):
        _, pid, nrm = R.render(R.build(p, shape, f["weapon"])); sm = R.shade(pid, nrm); mk = R.mask_of(pid)
        diff = np.tile(np.array([40, 40, 48, 255], np.uint8), (R.CANVAS, R.CANVAS, 1)); ref = f["mask"]
        diff[ref & mk] = (200, 200, 200, 255); diff[ref & ~mk] = (220, 60, 60, 255); diff[~ref & mk] = (60, 120, 230, 255)
        x0 = (n % cols) * (3 * cell + 8); y0 = (n // cols) * (cell + 4)
        for j, arr in enumerate((f["rgba"], sm, diff)):
            im.alpha_composite(Image.fromarray(arr, "RGBA").resize((cell, cell), Image.NEAREST), (x0 + j * cell, y0))
    im.save(path)

if __name__ == "__main__" and len(sys.argv) > 1 and sys.argv[1] == "shape":
    shape_search(int(sys.argv[2]) if len(sys.argv) > 2 else 120)
elif __name__ == "__main__":
    outer = int(sys.argv[1]) if len(sys.argv) > 1 else 3
    fr = frames(); shape = dict(R.SHAPE0); poses = [None] * len(fr); t0 = time.time()
    print(len(fr), "calibration frames,", mp.cpu_count(), "cpus")
    with mp.Pool(max(1, mp.cpu_count() - 2)) as pool:
        for it in range(outer):
            jobs = [(f["mask"], f["weapon"], shape, poses[i], i, 40 if it == 0 else 25) for i, f in enumerate(fr)]
            res = pool.map(job, jobs); poses = [r[0] for r in res]; ious = [r[1] for r in res]
            print(f"iter {it}: poses fitted, mean IoU {np.mean(ious):.3f}  ({time.time() - t0:.0f}s)", flush=True)
            shape, m = fit_shape(poses, fr, shape)
            print(f"iter {it}: shape fitted, mean IoU {m:.3f}  ({time.time() - t0:.0f}s)", flush=True)
    sheet(fr, poses, shape, ious, OUT / "calib_sheet.png")
    by = {}
    for f, v in zip(fr, ious): by.setdefault(f["anim"], []).append(round(v, 3))
    (OUT / "calib.json").write_text(json.dumps({"shape": shape, "iou_by_anim": by, "mean": float(np.mean(ious)), "poses": poses}, indent=1))
    print("shape:", {k: round(v, 2) for k, v in shape.items()})
    for a, v in by.items(): print(f"  {a}: {v}")
