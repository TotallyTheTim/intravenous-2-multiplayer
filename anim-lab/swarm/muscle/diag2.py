from lib import *
import steve_gear as R, body as B, muscle as M
def joints(m, sk):
    out = {}
    for child, par in (("UpperArm", "Clavicle"), ("ForeArm", "UpperArm"), ("Clavicle", "Chest")):
        for q in ".L", ".R":
            c, p = B.B[child + q], B.B[par if par == "Chest" else par + q]
            x = np.append(sk[c, :3], 1.0); out[child + q] = round(float(np.linalg.norm((m[c] @ x - m[p] @ x)[:3])), 2)
    return out
def comps(rows):
    first, inv = M.weld(rows); tri = inv.reshape(-1, 3); n = inv.max() + 1
    par = np.arange(n)
    def f(i):
        while par[i] != i: par[i] = par[par[i]]; i = par[i]
        return i
    for a, b, c in tri:
        par[f(b)] = f(a); par[f(c)] = f(a)
    lab = np.array([f(i) for i in range(n)])[inv].reshape(-1, 3)[:, 0]
    top = R.dominant(rows.reshape(-1, 3, 17))
    for l in np.unique(lab):
        s = lab == l
        if s.sum() > 40: print("  part", s.sum(), "tris", sorted({str(t) for t in top[s]}))
    e = np.sort(np.concatenate([tri[:, [0, 1]], tri[:, [1, 2]], tri[:, [2, 0]]]), axis=1); e = e[e[:, 0] != e[:, 1]]
    u, c = np.unique(e, axis=0, return_counts=True); op = u[c == 1]; mid = rows[first[op], :3].mean(1)
    sh = np.linalg.norm(np.abs(mid[:, :]) * [1, 0, 0] + mid * [0, 1, 1] - [7.7, .5, 40], axis=1) < 5
    print("  open edges", len(op), "near shoulders", int(sh.sum()))
st = studio()
base = st.base.astype(float)
print("raw base"); comps(base)
print("fine"); comps(L.fine(st.base).astype(float))
D = st.st.D
for k in (1, 3, 5):
    rows, mat = mesh(st); st.use(rows, mat); st.lying(k); print("down", k, "gap at joints (px)", joints(D.mats, D.skel))
