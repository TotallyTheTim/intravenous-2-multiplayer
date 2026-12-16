"""Skin continuity at the shoulders: how far the mesh's edges there are pulled apart over many falls (bandit1 mesh, linear
blend skinning as the game does it). python -B shoulder_skin.py <mod files> <dump>  ->  stretch = edge length / at rest"""
import sys
from pathlib import Path
import numpy as np
DATA = Path(sys.argv[1]) / "data"
V = np.fromfile(DATA / "outfits/bandit1.bin", "<f4").reshape(-1, 17).astype(float)
I = np.fromfile(DATA / "outfits/bandit1.idx", "<u4").reshape(-1, 3).astype(int)
bi, bw = V[:, 8:12].astype(int), V[:, 12:16]
pos = np.c_[V[:, :3], np.ones(len(V))]
CHEST, SH = [2], [5, 6, 9, 10]            # Chest; Clavicle and UpperArm, both sides
w_of = lambda bones: (bw * np.isin(bi, bones)).sum(1)
near = (w_of(SH) > 0.15) & (w_of(CHEST + SH) > 0.6)
tri = I[near[I].all(1)]
E = np.unique(np.sort(np.r_[tri[:, [0, 1]], tri[:, [1, 2]], tri[:, [2, 0]]], 1), axis=0)
rest = np.linalg.norm(V[E[:, 0], :3] - V[E[:, 1], :3], axis=1)
E, rest = E[rest > 0.3], rest[rest > 0.3]
worst, bad, lying_bad, n, nl = [], 0, 0, 0, 0
for line in open(sys.argv[2]):
    r = np.array(line.split(), float)
    bones = r[1:].reshape(-1, 4, 4)
    b = np.tile(np.eye(4), (max(int(bi.max()) + 1, len(bones)), 1, 1)); b[:len(bones)] = bones
    m = np.einsum("vk,vkij->vij", bw, b[bi])
    p = np.einsum("vij,vj->vi", m, pos)[:, :3]
    s = np.linalg.norm(p[E[:, 0]] - p[E[:, 1]], axis=1) / rest
    q = np.percentile(s, 99)
    worst.append(q); bad += q > 2.0; n += 1
    if r[0]: nl += 1; lying_bad += q > 2.0
w = np.array(worst)
print(f"{len(E)} shoulder edges, {n} poses: 99th percentile stretch median {np.median(w):.2f}, worst {w.max():.2f}; poses over 2x: {100*bad/n:.1f}% (at rest {lying_bad}/{nl})")
