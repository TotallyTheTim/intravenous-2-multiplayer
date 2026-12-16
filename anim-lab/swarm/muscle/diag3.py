from lib import *
import steve_gear as R, body as B, muscle as M
st = studio(); D = st.st.D
def angle(a): return np.degrees(np.arccos(np.clip((np.trace(a) - 1) / 2, -1, 1)))
for k in (1, 3, 5):
    rows, mat = mesh(st); d, P, N = posed(st, rows, mat, k, np.zeros(len(rows)))
    m = D.mats
    rel = lambda c, p: m[B.B[p]][:3, :3].T @ m[B.B[c]][:3, :3]
    for q in ".L", ".R":
        ar = rel("UpperArm" + q, "Clavicle" + q); axis = np.array((4.8 if q == ".L" else -4.8, .3, -7.0)); axis /= np.linalg.norm(axis)
        # swing-twist split about the arm
        w = np.sqrt(max(0, 1 + np.trace(ar))) / 2; v = np.array((ar[2,1]-ar[1,2], ar[0,2]-ar[2,0], ar[1,0]-ar[0,1])) / (4 * w + 1e-9)
        tw = np.degrees(2 * np.arctan2(v @ axis, w))
        print("down", k, q, "clavicle turn", angle(rel("Clavicle" + q, "Chest")).round(), "arm turn", angle(ar).round(), "of which twist", round(float(tw)))
    # T-junction cracks at the shoulders
    first, inv = M.weld(rows); tri = inv.reshape(-1, 3); pos = P.reshape(-1, 3)[first]; rest = rows[first, :3]
    e = np.sort(np.concatenate([tri[:, [0, 1]], tri[:, [1, 2]], tri[:, [2, 0]]]), axis=1); e = e[e[:, 0] != e[:, 1]]
    u, c = np.unique(e, axis=0, return_counts=True); op = u[c == 1]
    op = op[np.linalg.norm(np.abs((rest[op[:, 0]] + rest[op[:, 1]]) / 2) - [7.7, .5, 40], axis=1) < 5]
    worst = []
    for v in np.unique(op):
        seg = op[(op != v).all(1)]; a, b = rest[seg[:, 0]], rest[seg[:, 1]]; ab = b - a
        t = np.clip(((rest[v] - a) * ab).sum(1) / (ab * ab).sum(1), 0, 1); dist = np.linalg.norm(a + t[:, None] * ab - rest[v], axis=1); i = dist.argmin()
        if dist[i] < 0.02:
            x = pos[seg[i, 0]] * (1 - t[i]) + pos[seg[i, 1]] * t[i]; worst.append(np.linalg.norm(x - pos[v]))
    print("down", k, "T-junction cracks: n", len(worst), "max px", round(max(worst), 3), "over 0.2 px", sum(w > 0.2 for w in worst))
