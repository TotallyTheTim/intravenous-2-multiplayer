"""Drops on the visor: 4 cells of 64 px. r g = surface normal, b = blood, a = coverage. 0 water bead, 1 blood bead, 2-3 blood splats."""
import pathlib
import numpy as np
from PIL import Image

N, S = 64, 4
rng = np.random.default_rng(5)
yy, xx = (np.mgrid[0:N * S, 0:N * S] + 0.5) / (N * S) * 2 - 1


def cell(field, blood):
    cov = np.clip(field * 9, 0, 1)
    h = np.sqrt(np.clip(field, 0, 1))  # dome: flat top, steep rim
    gy, gx = np.gradient(h, 2 / (N * S))
    k = 1 / np.sqrt(gx ** 2 + gy ** 2 + 1.2)
    out = np.dstack([0.5 - gx * k * 0.5, 0.5 - gy * k * 0.5, np.full_like(h, blood), cov])
    out[cov <= 0, :2] = 0.5
    im = out.reshape(N, S, N, S, 4).mean((1, 3))
    return (np.clip(im, 0, 1) * 255 + 0.5).astype(np.uint8)


def bead(wob):
    a = np.arctan2(yy, xx)
    r = np.hypot(xx, yy) / (0.72 * (1 + sum(w * np.sin(a * (i + 2) + p) for i, (w, p) in enumerate(wob))))
    return 1 - r ** 2


def splat(seed):
    r = np.random.default_rng(seed)
    f = bead([(r.uniform(.03, .09), r.uniform(0, 6)) for _ in range(6)]) * 0 - 1
    f = np.maximum(f, 1 - (np.hypot(xx, yy) / 0.46) ** 2)
    for _ in range(11):  # thrown forward: fingers and satellites to the right
        a, d, s = r.normal(0, .8), r.uniform(.3, .78), r.uniform(.05, .17)
        for t in np.linspace(0.4, 1, 6):
            w = s * (0.55 + 0.45 * t)
            f = np.maximum(f, 1 - (np.hypot(xx - np.cos(a) * d * t, yy - np.sin(a) * d * t) / w) ** 2)
    return f


wob = lambda: [(rng.uniform(.01, .035), rng.uniform(0, 6)) for _ in range(3)]
sheet = np.concatenate([cell(bead(wob()), 0), cell(bead(wob()), 1), cell(splat(3), 1), cell(splat(8), 1)], 1)
Image.fromarray(sheet).save(pathlib.Path(__file__).parent / "files/mask/drops.png")
