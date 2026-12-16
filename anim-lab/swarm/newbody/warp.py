import sys, pathlib
sys.dont_write_bytecode = True
HERE = pathlib.Path(__file__).resolve().parent; sys.path.insert(0, str(HERE.parent / "muscle"))
NEW = HERE
from lib import *
HERE = NEW
import body as B, steve_gear as R
st = studio(); base = L.fine(st.base).astype(float); skel = np.asarray(st.g.skel)
d = np.load(HERE / "remesh.npz"); V = d["v"]; F = d["f"]
# ---- source joints (file units), y read off the mesh
def joint(x, z, r=0.09):
    s = (V[:, 0] - x) ** 2 + (V[:, 2] - z) ** 2 < r * r
    return np.array((x, (V[s, 1].min() + V[s, 1].max()) / 2, z))
J = {}
for q, sg in (("L", 1), ("R", -1)):
    for n, x, z in (("S", .47, 3.56), ("E", .655, 3.01), ("W", 1.05, 2.57), ("T", 1.22, 2.22), ("H", .21, 2.40), ("K", .215, 1.30), ("A", .21, .22)):
        J[n + q] = joint(sg * x, z, .06 if n in "WT" else .09)
    J["O" + q] = np.array((sg * .32, V[V[:, 2] < .1, 1].min() + .04, .03))
SEG = {"UpperArm": "SE", "ForeArm": "EW", "Hand": "WT", "UpperLeg": "HK", "LowerLeg": "KA", "Foot": "AO"}
NAMES = ["Torso", "Head"] + [n + "." + q for q in "LR" for n in SEG]
K = {n: i for i, n in enumerate(NAMES)}
# ---- label every vertex, then let the labels bleed along the surface
def segdist(p, a, b):
    ab = b - a; t = np.clip((p - a) @ ab / (ab @ ab), 0, 1); return np.linalg.norm(p - a - t[:, None] * ab, axis=1)
x, z = V[:, 0], V[:, 2]; lab = np.zeros(len(V), int)
lab[z > 3.91] = K["Head"]
for q, sg in (("L", 1), ("R", -1)):
    side = x * sg > 0
    leg = side & ((z < 2.28) | ((z < 2.45) & (x * sg > .2))) & (x * sg < .6) & ~((x * sg > .5) & (z > 1.9))
    lab[leg] = K["UpperLeg." + q]; lab[leg & (z < 1.30)] = K["LowerLeg." + q]; lab[leg & (z < .24)] = K["Foot." + q]
    S, E, Wr, T = (J[n + q] for n in "SEWT")
    u1 = (E - S) / np.linalg.norm(E - S); u2 = (Wr - E) / np.linalg.norm(Wr - E); u3 = (T - Wr) / np.linalg.norm(T - Wr)
    dist = np.minimum(np.minimum(segdist(V, S, E), segdist(V, E, Wr)), segdist(V, Wr, T + (T - Wr) * .3))
    arm = side & ((((V - S) @ u1 > .02) & (dist < .19)) | ((x * sg > .66) & (z > 2.0) & (z < 3.4)))
    lab[arm] = K["UpperArm." + q]
    fore = arm & ((V - E) @ (u1 + u2) > 0); lab[fore] = K["ForeArm." + q]
    lab[fore & ((V - Wr) @ (u2 + u3) > 0)] = K["Hand." + q]
e = np.concatenate([F[:, [0, 1]], F[:, [1, 2]], F[:, [2, 0]]]); a, b = e[:, 0], e[:, 1]
def smooth_on(w, a, b, n, its):
    deg = np.bincount(a, minlength=n) + np.bincount(b, minlength=n)
    for _ in range(its):
        acc = np.stack([np.bincount(a, w[b, k], n) + np.bincount(b, w[a, k], n) for k in range(w.shape[1])], 1)
        w = 0.5 * w + 0.5 * acc / np.maximum(deg, 1)[:, None]
    return w
W = smooth_on(np.eye(len(NAMES))[lab], a, b, len(V), 60)
# ---- our body: corners and their dominant bone
ours = base[:, :3]; top = np.repeat(R.dominant(base.reshape(-1, 3, 17)), 3)
ARMSET = [n + q for n in ("UpperArm", "ForeArm", "Hand") for q in (".L", ".R")]
# ---- torso: heights piecewise, width and depth slice by slice
ZS = [0, 2.20, 2.43, 3.56, 3.72, 3.92, 4.456]; ZT = [0, 23.4, 26.26, 40.29, 41.9, 44.4, 51.1]
srcz = np.interp(V[:, 2], ZS, ZT)
ss = ~np.isin(lab, [K[n] for n in NAMES if "Arm" in n or "Hand" in n]); os_ = ~np.isin(top, ARMSET)
zz = np.arange(23.0, 46.1, 1.0)
def profile(p, h):
    out = []
    for c in zz:
        s = np.abs(h - c) < 0.9
        out.append((np.percentile(np.abs(p[s, 0]), 98.5), np.percentile(p[s, 1], 1.5), np.percentile(p[s, 1], 98.5)))
    out = np.array(out)
    for _ in range(2): out[1:-1] = (out[:-2] + 2 * out[1:-1] + out[2:]) / 4
    return out
ps, po = profile(V[ss], srcz[ss]), profile(ours[os_], ours[os_, 2])
sx = np.clip(po[:, 0] / ps[:, 0], 9, 17); sy = np.clip((po[:, 2] - po[:, 1]) / (ps[:, 2] - ps[:, 1]), 9, 18)
def torso(p):
    h = np.interp(p[:, 2], ZS, ZT)
    cs = np.interp(h, zz, (ps[:, 1] + ps[:, 2]) / 2); co = np.interp(h, zz, (po[:, 1] + po[:, 2]) / 2)
    return np.stack([p[:, 0] * np.interp(h, zz, sx), co + (p[:, 1] - cs) * np.interp(h, zz, sy), h], 1)
# ---- head: box on box
hs = V[lab == K["Head"]]; ho = ours[(top == "Head") & (ours[:, 2] > 44.6)]; hs = hs[hs[:, 2] > 3.95]
lo1, hi1 = np.percentile(hs, .5, 0), np.percentile(hs, 99.5, 0); lo2, hi2 = np.percentile(ho, .5, 0), np.percentile(ho, 99.5, 0)
hsc = (hi2 - lo2) / (hi1 - lo1); hsc[2] = (51.1 - 44.4) / (4.456 - 3.92)
def head(p):
    out = (p - (lo1 + hi1) / 2) * hsc + (lo2 + hi2) / 2; out[:, 2] = 44.4 + (p[:, 2] - 3.92) * hsc[2]; return out
# ---- limbs: along the bone by length, across it by girth, station by station
def frame(h, t, foot):
    u = (t - h) / np.linalg.norm(t - h)
    e1 = np.array((1.0, 0, 0)) if foot else np.cross(u, (0.0, 1, 0))
    e1 = e1 - u * (e1 @ u); e1 /= np.linalg.norm(e1)
    e2 = np.cross(u, e1)
    if e1[0] < 0: e1 = -e1
    if (e2[2] if foot else e2[1]) < 0: e2 = -e2
    return u, e1, e2, np.linalg.norm(t - h)
def limb(n, q):
    bone = n + "." + q; i = B.B[bone]; H, T = skel[i, :3], skel[i, 3:]; sH, sT = (J[c + q] for c in SEG[n])
    foot = n == "Foot"
    u, e1, e2, ln = frame(sH, sT, foot); U, E1, E2, LN = frame(H, T, foot)
    def coords(p, h, u_, e1_, e2_, l): r = p - h; return r @ u_ / l, r @ e1_, r @ e2_
    st_s = coords(V[lab == K[bone]], sH, u, e1, e2, ln); st_o = coords(ours[top == bone], H, U, E1, E2, LN)
    stations = np.array((0.5,)) if n in ("Hand", "Foot") else np.linspace(.12, .88, 7)
    def extents(c):
        t, a_, b_ = c; out = []
        for s in stations:
            sel = np.abs(t - s) < (9 if len(stations) == 1 else .12)
            if sel.sum() < 12: sel = np.abs(t - s) < .25
            out.append((np.percentile(a_[sel], 2), np.percentile(a_[sel], 98), np.percentile(b_[sel], 2), np.percentile(b_[sel], 98)))
        return np.array(out)
    es, eo = extents(st_s), extents(st_o)
    k1 = (eo[:, 1] - eo[:, 0]) / (es[:, 1] - es[:, 0]); k2 = (eo[:, 3] - eo[:, 2]) / (es[:, 3] - es[:, 2])
    m = (LN / ln + 0)
    if n == "Hand":                                   # one size all round: a hand squashed to our mitten's box reads as a paddle
        k = np.full(1, (LN / ln) * 1.0); k1 = np.maximum(k, k1 * .9); k2 = k.copy()
    c1s, c1o = es[:, :2].mean(1), eo[:, :2].mean(1); c2s, c2o = es[:, 2:].mean(1), eo[:, 2:].mean(1)
    print(bone, "length x%.1f" % m, "girth x", np.round(k1, 1), np.round(k2, 1))
    def f(p):
        t, a_, b_ = coords(p, sH, u, e1, e2, ln)
        a2 = np.interp(t, stations, c1o) + (a_ - np.interp(t, stations, c1s)) * np.interp(t, stations, k1)
        b2 = np.interp(t, stations, c2o) + (b_ - np.interp(t, stations, c2s)) * np.interp(t, stations, k2)
        return H + np.outer(t * LN, U) + np.outer(a2, E1) + np.outer(b2, E2)
    return f
T = {"Torso": torso, "Head": head}
for q in "LR":
    for n in SEG: T[n + "." + q] = limb(n, q)
print("torso x-scale", np.round(sx, 1)); print("torso depth-scale", np.round(sy, 1)); print("head", np.round(hsc, 1))
new = np.zeros_like(V); tot = np.zeros(len(V))
for n, i in K.items():
    s = W[:, i] > 0.002
    new[s] += W[s, i, None] * T[n](V[s]); tot[s] += W[s, i]
new /= tot[:, None]
new += 0
np.savez(HERE / "warped.npz", v=new, f=F, lab=lab)
