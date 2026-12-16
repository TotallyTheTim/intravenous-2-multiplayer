"""A built goon (default: the installed one in data/) on the same per-pixel score, with the same pose fitting.
    python fit/yardstick.py [data dir]"""
import sys, pathlib, multiprocessing as mp
import numpy as np
sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent))
import score as S, morph as M, refine as R

def init(folder):
    M.BASE_DIR = pathlib.Path(folder); R.init()

if __name__ == "__main__":
    folder = sys.argv[1] if len(sys.argv) > 1 else str(S.G.DATA)
    M.BASE_DIR = pathlib.Path(folder); D = S.Drawer(); p = dict(M.defaults(), keep_paint=True); nudges = {f: np.zeros((16, 3)) for f in S.FRAMES}
    with mp.Pool(R.WORKERS, initializer=init, initargs=(folder,)) as pool:
        for passes in ((1.0, 0.5), (1.0, 0.5, 0.25), (0.5, 0.25)): _, nudges, cuts = R.settle(pool, D, p, nudges, passes)
    s = R.numbers(D, p, nudges, cuts)
    for k, v in s.items(): print(k, {n: round(100 * x, 1) for n, x in v.items()})
