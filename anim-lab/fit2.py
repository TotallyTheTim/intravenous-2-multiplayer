"""Pose fitter v2: separable CMA-ES with restarts and a smooth (soft-IoU) loss. All three target metrics are reported.
   python fit2.py [shape_json] [out_json]   (default: out/calib2.json if it exists else out/calib.json -> out/calib3.json)"""
import json, sys, time, multiprocessing as mp
import numpy as np
import render3d as R, calib
from catalog import OUT

KEYS = list(R.POSE_BOUNDS); LO = np.array([R.POSE_BOUNDS[k][0] for k in KEYS]); HI = np.array([R.POSE_BOUNDS[k][1] for k in KEYS])
FIT_SS = 2

def to_pose(z): return {k: float(v) for k, v in zip(KEYS, LO + np.clip(z, 0, 1) * (HI - LO))}
def to_z(p): return np.array([(p.get(k, R.POSE0[k]) - lo) / (hi - lo) for k, lo, hi in zip(KEYS, LO, HI)])

def soft_loss(pose, shape, weapon, ref):
    _, pid, _ = R.render(R.build(pose, shape, weapon), ss=FIT_SS)
    cov = (pid >= 0).reshape(R.CANVAS, FIT_SS, R.CANVAS, FIT_SS).mean(axis=(1, 3))
    r = ref.astype(float); u = np.maximum(cov, r).sum()
    reg = sum(((pose[k] - R.POSE0[k]) / (R.POSE_BOUNDS[k][1] - R.POSE_BOUNDS[k][0])) ** 2 for k in KEYS if k not in ("x", "y", "yaw", "pitch", "roll", "sc", "sw"))
    return 1 - (np.minimum(cov, r).sum() / u if u else 0.0) + 0.0015 * reg

def cma(z0, f, sigma0, gens, rng, lam=18):
    n = len(z0); mu = lam // 2; w = np.log(mu + 0.5) - np.log(np.arange(1, mu + 1)); w /= w.sum(); mueff = 1 / (w ** 2).sum()
    cs = (mueff + 2) / (n + mueff + 5); ds = 1 + cs + 2 * max(0, np.sqrt((mueff - 1) / (n + 1)) - 1)
    cc = (4 + mueff / n) / (n + 4 + 2 * mueff / n); c1 = 2 / ((n + 1.3) ** 2 + mueff) * (n + 2) / 3
    cmu = min(1 - c1, 2 * (mueff - 2 + 1 / mueff) / ((n + 2) ** 2 + mueff) * (n + 2) / 3)
    m = z0.copy(); sg = sigma0; C = np.ones(n); ps = np.zeros(n); pc = np.zeros(n); chi = np.sqrt(n) * (1 - 1 / (4 * n) + 1 / (21 * n * n))
    best = (f(np.clip(m, 0, 1)), np.clip(m, 0, 1))
    for g in range(gens):
        Z = rng.standard_normal((lam, n)); X = np.clip(m + sg * Z * np.sqrt(C), 0, 1)
        fit = np.array([f(x) for x in X]); o = np.argsort(fit)[:mu]
        if fit[o[0]] < best[0]: best = (fit[o[0]], X[o[0]].copy())
        old = m.copy(); m = (w[:, None] * X[o]).sum(0); y = (m - old) / sg
        ps = (1 - cs) * ps + np.sqrt(cs * (2 - cs) * mueff) * y / np.sqrt(C)
        hs = np.linalg.norm(ps) / np.sqrt(1 - (1 - cs) ** (2 * (g + 1))) / chi < 1.4 + 2 / (n + 1)
        pc = (1 - cc) * pc + hs * np.sqrt(cc * (2 - cc) * mueff) * y
        C = (1 - c1 - cmu) * C + c1 * (pc ** 2 + (1 - hs) * cc * (2 - cc) * C) + cmu * (w[:, None] * ((X[o] - old) / sg) ** 2).sum(0)
        C = np.maximum(C, 1e-6); sg *= np.exp((cs / ds) * (np.linalg.norm(ps) / chi - 1)); sg = min(sg, 0.5)
    return best

def job(args):
    ref, weapon, shape, inits, seed, gens = args
    rng = np.random.default_rng(seed); f = lambda z: soft_loss(to_pose(z), shape, weapon, ref); best = None
    for k, init in enumerate(inits):
        l, z = cma(to_z(init), f, 0.30 if k else 0.18, gens, rng)
        if best is None or l < best[0]: best = (l, z)
    pose = to_pose(best[1]); _, pid, _ = R.render(R.build(pose, shape, weapon), ss=3); m = R.mask_of(pid, ss=3)
    u = (m | ref).sum(); return pose, float((m & ref).sum() / u if u else 0.0)

def inits_for(weapon, prev=None):
    base = dict(R.POSE0)
    if weapon != "none": base.update(aswL=50, abendL=50, aswR=60, abendR=60, aoutL=15, aoutR=15)
    out = [prev] if prev else []
    out += [dict(base), {**base, "pitch": 85, "yaw": 0}, {**base, "pitch": 85, "yaw": 180}, {**base, "pitch": -85}]
    return out

if __name__ == "__main__":
    a = sys.argv[1:] ; src = OUT / (a[0] if a else ("calib2.json" if (OUT / "calib2.json").exists() else "calib.json"))
    dst = OUT / (a[1] if len(a) > 1 else "calib3.json"); gens = int(a[2]) if len(a) > 2 else 70
    d = json.loads(src.read_text()); shape = {**R.SHAPE0, **d["shape"]}; fr = calib.frames(); t0 = time.time()
    jobs = [(f["mask"], f["weapon"], shape, inits_for(f["weapon"], d["poses"][i]), i, gens) for i, f in enumerate(fr)]
    with mp.Pool(max(1, mp.cpu_count() - 2)) as pool: res = pool.map(job, jobs)
    poses = [r[0] for r in res]; ious = [r[1] for r in res]; by = {}
    for f, v in zip(fr, ious): by.setdefault(f["anim"], []).append(round(v, 3))
    dst.write_text(json.dumps({"shape": shape, "iou_by_anim": by, "mean": float(np.mean(ious)), "poses": poses}, indent=1))
    print(f"mean IoU {np.mean(ious):.3f}  ({time.time() - t0:.0f}s)  from {src.name} -> {dst.name}")
    for k, v in by.items(): print(f"  {k}: {v}")
