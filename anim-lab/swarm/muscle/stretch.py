"""shoulder edge stretch over the ragdoll agent's fall dumps (swarm/active/shoulder_skin.py's measure) on the naked mesh."""
from lib import *
import muscle as M

def measure(V, dump):
    bi, bw = V[:, 8:12].astype(int), V[:, 12:16]; pos = np.c_[V[:, :3], np.ones(len(V))]
    w_of = lambda bones: (bw * np.isin(bi, bones)).sum(1)
    ok = (w_of([5, 6, 9, 10]) > 0.15) & (w_of([2, 5, 6, 9, 10]) > 0.6)
    tri = np.arange(len(V)).reshape(-1, 3); tri = tri[ok[tri].all(1)]
    E = np.concatenate([tri[:, [0, 1]], tri[:, [1, 2]], tri[:, [2, 0]]])
    rest = np.linalg.norm(V[E[:, 0], :3] - V[E[:, 1], :3], axis=1); E, rest = E[rest > 0.3], rest[rest > 0.3]
    used, E = np.unique(E, return_inverse=True); E = E.reshape(-1, 2)
    out = []
    for line in open(dump):
        bones = np.array(line.split(), float)[1:].reshape(-1, 4, 4)
        b = np.tile(np.eye(4), (max(int(bi.max()) + 1, len(bones)), 1, 1)); b[:len(bones)] = bones
        p = np.einsum("vk,vkij,vj->vi", bw[used], b[bi[used]], pos[used])[:, :3]
        out.append(np.percentile(np.linalg.norm(p[E[:, 0]] - p[E[:, 1]], axis=1) / rest, 99))
    w = np.array(out)
    return f"{len(E)} edges, {len(w)} poses: p99 stretch median {np.median(w):.2f}, worst {w.max():.2f}, over 2x {100 * (w > 2).mean():.1f}%"

st = studio(); base = L.fine(st.base).astype(float)
for label, rows in (("as is", base), ("softened", M.soften_shoulders(M.refine(L.fine(st.base)).astype(float)))):
    for dump in ("sh_now.txt", "sh_base.txt"):
        print(label, dump, measure(rows, LAB / "swarm" / "active" / dump))
