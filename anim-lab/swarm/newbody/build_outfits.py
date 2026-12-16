"""All 16 outfits on the new body, through swarm/cloth/build.py's own steps (same gear numbering, colours and pattern)."""
import sys, json, pathlib
sys.dont_write_bytecode = True
NEW = pathlib.Path(__file__).resolve().parent; LAB = NEW.parent.parent
sys.path[:0] = [str(LAB / "swarm" / "cloth"), str(LAB / "swarm" / "muscle")]
import numpy as np, build as Q
F, L, W, CF = Q.F, Q.L, Q.W, Q.CF
OUT = NEW / "work" / "mod" / "um_player3d" / "files" / "data" / "outfits"
body = np.load(NEW / "body.npz"); C, M = body["C"], body["M"]
_, first = np.unique(np.round(C[:, :3], 3), axis=0, return_index=True)
P = C[first, :3]; DP = M[first, :3] - C[first, :3]; NM = M[first, 3:6]
def sm(x): x = np.clip(x, 0, 1); return x * x * (3 - 2 * x)
def nearest(q, p, k):
    d2 = (q ** 2).sum(1)[:, None] + (p ** 2).sum(1)[None] - 2 * q @ p.T
    j = np.argpartition(d2, k, axis=1)[:, :k]; return j, np.sqrt(np.take_along_axis(d2, j, 1).clip(0))
def bare(tri, mat, gear):
    """put the muscles back on the skin, easing into the cloth's surface towards every garment edge."""
    rows = tri.reshape(-1, 17).copy(); slot = np.repeat(mat, 3); skin = (slot == L.SKIN) & (np.repeat(gear, 3) == 0)
    cloth = np.unique(np.round(rows[~skin, :3], 3), axis=0); idx = np.nonzero(skin)[0]
    for s in range(0, len(idx), 1500):
        i = idx[s:s + 1500]; q = rows[i, :3]
        d2 = (q ** 2).sum(1)[:, None] + (cloth ** 2).sum(1)[None] - 2 * q @ cloth.T
        t = sm(np.sqrt(d2.min(1).clip(0)) / 1.6)
        j, d = nearest(q, P, 4); w = 1 / (d ** 2 + 1e-4); w /= w.sum(1)[:, None]
        rows[i, :3] = q + (DP[j] * w[..., None]).sum(1) * t[:, None]
        nr = rows[i, 3:6] * (1 - t[:, None]) + (NM[j] * w[..., None]).sum(1) * t[:, None]
        rows[i, 3:6] = nr / np.maximum(np.linalg.norm(nr, axis=1), 1e-9)[:, None]
    return rows.reshape(-1, 3, 17)

_setup = None
def setup():
    """what every outfit is built from, loaded once per process."""
    global _setup
    if _setup is None:
        Q.tagging(); L.fine = lambda rows: rows
        options = json.loads((F.OUT / "results.json").read_text())["options"]
        colour = json.loads((LAB / "swarm" / "colour" / "results.json").read_text())
        studio = F.Studio(); axes = CF.axes(); studio.base = C.astype(studio.base.dtype)
        _setup = options, colour, studio, axes
    return _setup

def one(cid, amp=None, drop=(), add=None):
    """(triangles, corners (n, 17)) of one outfit. flaps.py's hook for studio garments: `amp` instead of the fitted pattern
    strengths, the items in `drop` left off, and `add(corners)` returns them with the garment pieces appended."""
    options, colour, studio, axes = setup()
    look = studio.character(cid)
    if drop:
        missing = set(drop) - {i for i, _ in look["items"]}
        if missing: raise ValueError(f"{cid} does not wear {sorted(missing)}")
        look = dict(look, items=[(i, c) for i, c in look["items"] if i not in drop])
    tri, mat, gear = Q.split(studio, look, options)
    rows = Q.finish(bare(tri, mat, gear), mat, gear, colour[cid]["amp"] if amp is None else amp, axes)
    if add is not None: rows = add(rows)
    return len(tri), rows

def main():
    for cid in (sys.argv[1:] or W.GOONS + W.CIVILIANS):
        n, rows = one(cid)
        uniq, idx = np.unique(rows, axis=0, return_inverse=True)
        uniq.tofile(OUT / f"{cid}.bin"); idx.ravel().astype(np.uint32).tofile(OUT / f"{cid}.idx")
        old = np.fromfile(LAB / "mod" / "um_player3d" / "files" / "data" / "outfits" / f"{cid}.idx", np.uint32)
        print(f"{cid:8s} {n} triangles (installed {len(old) // 3}), {len(uniq)} corners", flush=True)

if __name__ == "__main__":
    main()
