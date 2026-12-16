"""every triangle of the installed outfits is in the flap build (position, material, pattern), and how many were added."""
import pathlib, numpy as np
L = pathlib.Path(__file__).resolve().parent
def load(d, c):
    v = np.fromfile(d / f"{c}.bin", np.float32).reshape(-1, 17); i = np.fromfile(d / f"{c}.idx", np.uint32)
    return v[i].reshape(-1, 3, 17).copy()
def sig(t):
    t = t.copy(); t[:, :, 6] %= 2
    return {tuple(sorted(x.tobytes() for x in np.round(a[:, [0, 1, 2, 6, 7]], 2) + 0.0)) for a in t}
for f in sorted((L / "data" / "outfits").glob("*.bin")):
    new = load(f.parent, f.stem); old = load(L.parent.parent / "mod" / "um_player3d" / "files" / "data" / "outfits", f.stem)
    a, b = sig(old), sig(new)
    g = np.floor((new[:, 0, 6] + .5) * .5).astype(int)
    print(f"{f.stem:8s} installed {len(old)} built {len(new)} missing {len(a - b)} gear { {int(k): int((g == k).sum()) for k in np.unique(g) if k} }")

import sys
if len(sys.argv) > 1:
    c = sys.argv[1]
    new = load(L / "data" / "outfits", c); old = load(L.parent.parent / "mod" / "um_player3d" / "files" / "data" / "outfits", c)
    b = sig(new)
    miss = np.array([t for t in old if not sig(t[None]) <= b])
    cen = miss[:, :, :3].mean(1); mat = (miss[:, 0, 6] % 2 * 16).astype(int); gr = np.floor((miss[:, 0, 6] + .5) * .5).astype(int)
    print("mats", {int(k): int((mat == k).sum()) for k in np.unique(mat)}, "gear", np.unique(gr), "lo", cen.min(0).round(1), "hi", cen.max(0).round(1))
    # same place in the new one?
    ncen = new[:, :, :3].mean(1); d = np.array([np.linalg.norm(ncen - x, axis=1).min() for x in cen]); print("nearest new centroid: median", np.median(d).round(3), "max", d.max().round(2))
