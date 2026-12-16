"""poses and shading thresholds refitted for the body of the last refine.json step (after a change to how it is built)."""
import sys, json, pathlib, multiprocessing as mp
import numpy as np
sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent))
import score as S, refine as R

if __name__ == "__main__":
    path = R.OUT / "refine.json"; history = json.loads(path.read_text()); last = history[-1]
    p = last["params"]; nudges = {f: np.array(n) for f, n in last["nudges"].items()}; D = S.Drawer()
    with mp.Pool(R.WORKERS, initializer=R.init) as pool:
        for passes in ((1.0, 0.5), (0.5, 0.25)): _, nudges, cuts = R.settle(pool, D, p, nudges, passes)
    scores = R.numbers(D, p, nudges, cuts)
    history.append(dict(label="refitted", kept=True, params=p, nudges={f: n.tolist() for f, n in nudges.items()},
                        cuts=np.asarray(cuts).tolist(), scores=scores))
    path.write_text(json.dumps(history))
    print({k: {n: round(100 * x, 1) for n, x in v.items()} for k, v in scores.items()})
