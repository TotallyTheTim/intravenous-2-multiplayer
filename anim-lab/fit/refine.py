"""Apply the lessons to the simple body one at a time. Each value is tried with the poses given the same chance to adjust to it;
it is kept only if the per-pixel score on the training frames goes up. Sweeps repeat with finer steps until nothing gains.
    python fit/refine.py [sweeps]        writes out/goon/fit/refine.json after every step"""
import json, pathlib, sys, time, multiprocessing as mp
import numpy as np
sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent))
import score as S, body as B, morph as M

OUT = S.LAB / "out" / "goon" / "fit"
WORKERS = max(2, mp.cpu_count() - 2)
W = None

def init():
    global W
    W = S.Drawer()

def use(drawer, p): drawer.body(p, M.morph(p)[0])

def pose_job(job):
    """nudge one frame's joints with the body fixed: the whole body first, then each joint."""
    name, p, nudge, cuts, passes = job
    use(W, p)
    def value(n): return W.score(name, n, cuts)["pixel"] - S.pose_cost(n)
    best, n = value(nudge), nudge.copy()
    for step in passes:
        dirs = ((step, 0, 0), (-step, 0, 0), (0, step, 0), (0, -step, 0), (0, 0, 3 * step), (0, 0, -3 * step))
        for j, d in [(slice(None), d) for d in dirs[:4]] + [(j, d) for j in range(16) for d in dirs]:
            trial = n.copy(); trial[j] += d
            v = value(trial)
            if v > best + 1e-5: best, n = v, trial
    return name, n

def settle_many(pool, drawer, bodies, nudges, passes, frames):
    """for each body: thresholds, then poses, then thresholds again. all pose jobs run side by side."""
    first = []
    for p in bodies: use(drawer, p); first.append(S.fit_cuts(drawer, S.TRAIN, nudges))
    done = pool.map(pose_job, [(f, p, nudges[f], c, passes) for p, c in zip(bodies, first) for f in frames], chunksize=1)
    out = []
    for i, (p, cuts) in enumerate(zip(bodies, first)):
        moved = dict(nudges, **dict(done[i * len(frames):(i + 1) * len(frames)]))
        use(drawer, p); new = S.fit_cuts(drawer, S.TRAIN, moved)
        def value(c): return float(np.mean([drawer.score(f, moved[f], c)["pixel"] - S.pose_cost(moved[f]) for f in S.TRAIN]))
        x, y = value(cuts), value(new)
        out.append((y, moved, new) if y > x else (x, moved, cuts))
    return out

def settle(pool, drawer, p, nudges, passes, frames=None):
    return settle_many(pool, drawer, [p], nudges, passes, frames or S.TRAIN + S.TEST)[0]

def numbers(drawer, p, nudges, cuts):
    use(drawer, p)
    out = {}
    for group, frames in (("train", S.TRAIN), ("test", S.TEST)):
        rows = [drawer.score(f, nudges[f], cuts) for f in frames]
        out[group] = {k: float(np.mean([r[k] for r in rows])) for k in rows[0]}
    return out

def main():
    sweeps = int(sys.argv[1]) if len(sys.argv) > 1 else 3
    drawer = S.Drawer(); t0 = time.time(); history = []
    def log(label, p, nudges, cuts, kept):
        s = numbers(drawer, p, nudges, cuts)
        history.append(dict(label=label, kept=kept, params=dict(p), nudges={f: n.tolist() for f, n in nudges.items()}, cuts=cuts.tolist(), scores=s))
        (OUT / "refine.json").write_text(json.dumps(history))
        print(f"{label:52s} {'kept' if kept else '    '}  train {100 * s['train']['pixel']:5.1f} (exact {100 * s['train']['exact']:4.1f}, shape {100 * s['train']['shape']:4.1f})"
              f"   unseen {100 * s['test']['pixel']:5.1f}", flush=True)
    with mp.Pool(WORKERS, initializer=init) as pool:
        done = json.loads((OUT / "refine.json").read_text()) if "resume" in sys.argv else []
        if "again" in sys.argv:                          # from the last body, every lesson once more (new ones included)
            last = json.loads((OUT / "refine.json").read_text())[-1]; start = 0
            p = dict(M.defaults(), **{k: v for k, v in last["params"].items() if v is not None and k in M.defaults()})
            nudges = {f: np.array(n) for f, n in last["nudges"].items()}
            value, nudges, cuts = settle(pool, drawer, p, nudges, (1.0, 0.5))
            log("last body, clean clothing edges", p, nudges, cuts, True)
        elif done:                                                              # carry on after the last step written
            history = done; p = done[-1]["params"]; nudges = {f: np.array(n) for f, n in done[-1]["nudges"].items()}
            titles = [v[0] for v in M.LESSONS.values()]
            start = 1 + max([i for h in done for i, t in enumerate(titles) if t in h["label"]], default=-1)
            value, nudges, cuts = settle(pool, drawer, p, nudges, (0.5,))
        else:
            p = M.defaults(); nudges = {f: np.zeros((16, 3)) for f in S.FRAMES}; start = 0
            for passes in ((1.0, 0.5), (1.0, 0.5, 0.25)): value, nudges, cuts = settle(pool, drawer, p, nudges, passes)
            log("simple body, one mesh", p, nudges, cuts, True)
        for sweep in range(sweeps):
            gained = 0
            for index, (name, (title, same, values, step)) in enumerate(M.LESSONS.items()):
                if sweep == 0 and index < start: continue
                if sweep:                                                    # later sweeps: a little either side of now
                    now = p.get(name)
                    if now is None: values = []
                    else:
                        low, high = min(M.LESSONS[name][2] + ([same] if same is not None else [])), max(M.LESSONS[name][2])
                        values = [v for v in (now - step, now + step) if low <= v <= high + step]
                # the unchanged body gets the same extra pose pass as every trial, so a gain is the change's own
                bodies = [p] + [dict(p, **(v if isinstance(v, dict) else {name: v})) for v in values]
                results = settle_many(pool, drawer, bodies, nudges, (0.5,), S.TRAIN)
                pick = max(range(len(bodies)), key=lambda i: results[i][0])
                kept = pick > 0 and results[pick][0] > results[0][0] + 0.0012
                if name in ("smooth", "soft") and not sweep:      # wanted for its own sake: the most that costs almost nothing
                    fine = [i for i in range(1, len(bodies)) if results[i][0] > results[0][0] - 0.004]
                    if fine: pick = max(fine, key=lambda i: bodies[i][name]); kept = True
                if kept:
                    p = bodies[pick]; gained += 1
                    value, nudges, cuts = settle(pool, drawer, p, results[pick][1], (0.5,), S.TEST + S.TRAIN)
                else: value, nudges, cuts = results[0]
                if sweep == 0 or kept:
                    shown = f"gap {p['gape']}, fall {p['flap_roll']}" if name == "open" else round(p[name], 2)
                    log(f"{sweep + 1}. {title}: {shown}", p, nudges, cuts, kept)
            value, nudges, cuts = settle(pool, drawer, p, nudges, (0.5, 0.25))
            log(f"sweep {sweep + 1} done, poses settled", p, nudges, cuts, True)
            if sweep and not gained: break
    print(f"{time.time() - t0:.0f} s")

if __name__ == "__main__":
    main()
