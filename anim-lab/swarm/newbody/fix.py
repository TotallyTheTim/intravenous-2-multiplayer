# touch-ups on the fitted surface (game px): thicker neck and traps, slimmer waist sides, finer ankles
import numpy as np
w = np.load("warped.npz"); v = w["v"].copy(); F = w["f"]; lab = w["lab"]; o = v.copy()
def sm(x): x = np.clip(x, 0, 1); return x * x * (3 - 2 * x)
x, y, z = o.T; ax = np.abs(x); n = len(v)
e = np.concatenate([F[:, [0, 1]], F[:, [1, 2]], F[:, [2, 0]]]); a, b = e[:, 0], e[:, 1]
deg = np.maximum(np.bincount(a, minlength=n) + np.bincount(b, minlength=n), 1)
def mean(p): return np.stack([np.bincount(a, p[b, k], n) + np.bincount(b, p[a, k], n) for k in range(3)], 1) / deg[:, None]
tri = o[F]; fn = np.cross(tri[:, 1] - tri[:, 0], tri[:, 2] - tri[:, 0]); vn = np.zeros((n, 3))
for k in range(3): np.add.at(vn, F[:, k], fn)
vn /= np.maximum(np.linalg.norm(vn, axis=1), 1e-9)[:, None]
trunk = ~np.isin(lab, [2, 3, 4, 8, 9, 10]) & (ax < 9)
# waist: pull the sides in, a little off the depth, and soften the oblique lumps
side = np.interp(z, [25.0, 26.5, 28.5, 30.5, 33.0, 35.5, 37.5], [1, .97, .87, .86, .93, .98, 1])
v[trunk, 0] *= side[trunk]; v[trunk, 1] = .3 + (y[trunk] - .3) * (1 - .4 * (1 - side[trunk]))
# neck: wider and deeper, the jaw left alone
g = np.interp(z, [41.2, 42.5, 43.8, 45.0, 46.0, 46.8], [0, .3, .9, .9, .3, 0]) * sm((2.8 - ax) / 1.3)
v[:, 0] *= 1 + .42 * g
back = sm((y + 1.6) / 1.6) + (1 - sm((y + 1.6) / 1.6)) * sm((44.0 - z) / 1.0)
v[:, 1] = v[:, 1] + (y - .9) * .24 * g * back
# traps: a slope from high on the neck out to the shoulder
rise = np.exp(-((ax - 3.3) / 2.1) ** 2) * sm((z - 39.8) / 1.6) * sm((45 - z) / 1.0) * sm((y + .8) / 2.0) * sm((vn[:, 2] + .1) / .6)
v[:, 2] += .8 * rise
# ankles
for sg in (1, -1):
    K, A = np.array((4.95 * sg, 0, 14.79)), np.array((7.75 * sg, 2.04, 2.81)); u = (A - K) / np.linalg.norm(A - K)
    mine = (x * sg > 0) & (z < 11)
    t = (v - K) @ u; axis = K + t[:, None] * u
    k = 1 - .16 * np.interp(v[:, 2], [2.0, 3.5, 6.0, 10.0], [0, 1, .8, 0])
    v[mine] = axis[mine] + (v - axis)[mine] * k[mine, None]
# Taubin smoothing where it was touched
m = np.maximum.reduce([sm((z - 26) / 2) * sm((34 - z) / 2) * sm((ax - 2.2) / 1.5) * trunk, sm((z - 39.5) / 1.5) * sm((46 - z) / 1.0) * sm((5.5 - ax) / 1.5) * sm((y + .8) / 1.5) * .8])[:, None]
m2 = (sm((z - 40.5) / 1.0) * sm((44.8 - z) / .8) * sm((5.5 - ax) / 1.5) * sm((y + .3) / 1.0))[:, None]
for _ in range(160): v += .6 * m2 * (mean(v) - v); v -= .61 * m2 * (mean(v) - v)
for _ in range(40):
    v += .6 * m * (mean(v) - v); v -= .62 * m * (mean(v) - v)
np.savez("warped2.npz", v=v, f=F, lab=lab)
