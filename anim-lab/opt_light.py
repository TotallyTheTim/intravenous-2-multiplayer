"""10 passes of global light/colour tuning for the operator's pixel render, scored per pixel.
   Only global settings change (light direction, falloff, occlusion, thresholds, per-material exposure and tint, outline tint):
   no per-pixel colour is ever taken from the game's frames.
   Score: full credit for a pixel whose colour is close (dE <= 12), none when far (dE >= 35), linear between; a pixel only one
   of the two sprites has counts as wrong.   python opt_light.py  -> light.json, out/operator/light.png"""
import json, time
import numpy as np
from PIL import Image
import shade, topdown as T
from catalog import load, RAW, OUT

S, SS, NAMES = shade.S, shade.SS, shade.NAMES
NM = len(NAMES); SKIN = NAMES.index("skin")

def buffers(d, name):
    depth, col, nrm = T.raster(d, name); cov = depth > -1e8; part = shade.parts_raster(d, name)
    mat = shade.REFM[np.argmin(((col[..., None, :] - shade.REFC[None, None]) ** 2).sum(-1), axis=-1)]
    blk = lambda a: a.reshape(S, SS, S, SS, *a.shape[2:]).swapaxes(1, 2).reshape(S, S, SS * SS, *a.shape[2:])
    C, Z, M, Q, N = blk(cov), blk(depth), blk(mat), blk(part), blk(nrm)
    b = dict(frac=C.mean(-1), n=np.zeros((S, S, 3)), h=np.full((S, S), -1e3), m=np.zeros((S, S), int), q=np.full((S, S), -1))
    for y, x in zip(*np.nonzero(b["frac"] > 0.2)):
        k = C[y, x]; v = N[y, x][k].sum(0); b["n"][y, x] = v / (np.linalg.norm(v) + 1e-9); b["h"][y, x] = np.median(Z[y, x][k])
        b["m"][y, x] = np.bincount(M[y, x][k]).argmax(); b["q"][y, x] = np.bincount(Q[y, x][k]).argmax()
    return b

def start():
    p = dict(tilt=0.34, side=0.0, power=1.2, ao=0.25, lift=0.10, line=1.0, cover=0.45, drop=2.0, c0=0.21, d1=0.19, d2=0.19, d3=0.19, edge=0.0)
    for i, k in enumerate(NAMES):
        p["bias_" + k] = shade.BIAS.get(k, 0.0); g = 1.15 if k not in ("skin", "hood", "gun") else 1.0
        for c in "rgb": p[f"tint_{c}_{k}"] = g
    for n, v in (("out", (20, 20, 34)), ("skinout", (68, 26, 44))):
        for c, x in zip("rgb", v): p[f"{n}_{c}"] = x
    return p

BOUNDS = dict(tilt=(-0.9, 0.9), side=(-0.6, 0.6), power=(0.4, 4.0), ao=(0.0, 0.9), lift=(-0.2, 0.5), line=(0.3, 6.0), cover=(0.25, 0.7), drop=(0, 4),
              c0=(0.02, 0.6), d1=(0.04, 0.4), d2=(0.04, 0.4), d3=(0.04, 0.4), edge=(0.0, 0.6))
def bounds(k):
    if k in BOUNDS: return BOUNDS[k]
    if k.startswith("bias_"): return (-0.6, 0.6)
    if k.startswith("tint_"): return (0.6, 1.6)
    return (0, 110)

def render(b, p):
    on = b["frac"] >= p["cover"]; h, m, q = b["h"], b["m"], b["q"]
    L = np.array([p["side"], p["tilt"], 1.0]); L /= np.linalg.norm(L)
    light = np.clip(b["n"] @ L, 0, 1) ** p["power"]
    if on.any():
        pad = np.pad(h, 2, constant_values=-1e3); near = pad[2:-2, 2:-2]
        for dy in range(5):
            for dx in range(5): near = np.maximum(near, pad[dy:dy + S, dx:dx + S])
        light = light - p["ao"] * np.clip((near - h - 1.5) / 9, 0, 1) + p["lift"] * np.clip((h - np.median(h[on])) / 8, -1, 1)
        pon = np.pad(on, 1); border = on & ~(pon[:-2, 1:-1] & pon[2:, 1:-1] & pon[1:-1, :-2] & pon[1:-1, 2:])
        light = light - p["edge"] * border                                                  # darken the turning edge of forms
    light = light + np.array([p["bias_" + k] for k in NAMES])[m]
    cuts = np.cumsum([p["c0"], p["d1"], p["d2"], p["d3"]]); level = np.digitize(light, cuts)
    ph, pq = np.pad(h, 1, constant_values=-1e3), np.pad(q, 1, constant_values=-1); line = np.zeros_like(on)
    for dy, dx in ((0, 1), (1, 0), (0, -1), (-1, 0)):
        nh, nq = ph[1 + dy:S + 1 + dy, 1 + dx:S + 1 + dx], pq[1 + dy:S + 1 + dy, 1 + dx:S + 1 + dx]
        line |= on & (nq >= 0) & (nq != q) & (nh > h + p["line"])
    level = np.where(line, np.maximum(level - int(round(p["drop"])), 0), level)
    table = np.clip(np.array([np.array(shade.RAMPS[k]) * [p[f"tint_{c}_{k}"] for c in "rgb"] for k in NAMES]), 0, 255).astype(np.uint8)
    out = np.zeros((S, S, 4), np.uint8); out[on, :3] = table[m[on], level[on]]; out[on, 3] = 255
    pon, pm = np.pad(on, 1), np.pad(m, 1)
    cols = [np.array([p[f"{n}_{c}"] for c in "rgb"] + [255], np.uint8) for n in ("out", "skinout")]
    for dy, dx in ((0, 1), (1, 0), (0, -1), (-1, 0)):
        nb = pon[1 + dy:S + 1 + dy, 1 + dx:S + 1 + dx]; nm = pm[1 + dy:S + 1 + dy, 1 + dx:S + 1 + dx]
        rim = ~on & nb & (out[..., 3] == 0); out[rim] = cols[0]; out[rim & (nm == SKIN)] = cols[1]
    return out

def lab(rgb):
    c = rgb.astype(float) / 255; c = np.where(c > 0.04045, ((c + 0.055) / 1.055) ** 2.4, c / 12.92)
    xyz = c @ np.array([[0.4124, 0.2126, 0.0193], [0.3576, 0.7152, 0.1192], [0.1805, 0.0722, 0.9505]]) / np.array([0.9505, 1.0, 1.089])
    f = np.where(xyz > 0.008856, np.cbrt(xyz), 7.787 * xyz + 16 / 116)
    return np.stack([116 * f[..., 1] - 16, 500 * (f[..., 0] - f[..., 1]), 200 * (f[..., 1] - f[..., 2])], -1)

def place(ref, ours):
    """best whole-pixel offset of the reference crop on the canvas, by silhouette overlap with the starting render."""
    a = ours[..., 3] > 0; h, w = ref.shape[:2]; best = None
    for y in range(S - h + 1):
        for x in range(S - w + 1):
            m = ref[..., 3] > 0; i = (a[y:y + h, x:x + w] & m).sum(); s = i / (a.sum() + m.sum() - i)
            if best is None or s > best[0]: best = (s, y, x)
    full = np.zeros((S, S, 4), np.uint8); _, y, x = best; full[y:y + h, x:x + w] = ref
    return full

def compare(o, rlab, ron):
    on = o[..., 3] > 0; both = on & ron; union = (on | ron).sum()
    de = np.linalg.norm(lab(o[..., :3][both]) - rlab[both], axis=-1)
    return np.clip((35 - de) / 23, 0, 1).sum() / union, (de <= 15).sum() / union, (de <= 15).sum() / max(1, both.sum()), both.sum() / union

if __name__ == "__main__":
    t0 = time.time(); d = np.load(OUT / "operator" / "poses.npz"); cat = load()["bs_actor_animations"]
    img = Image.open(RAW / "textures__spritesheets__bs_actor_animations.png").convert("RGBA"); p0 = start()
    frames = {}
    for name, anim, i in shade.PAIRS:
        x, y, w, h = cat[anim][i]; ref = np.array(img.crop((x, y, x + w, y + h))); ref[ref[..., 3] < 128] = 0
        b = buffers(d, name); full = place(T.crop(ref), render(b, p0)); frames[name] = (b, full, lab(full[..., :3]), full[..., 3] > 0)
    TRAIN = ["idle", "walk_a", "pistol"]; TEST = ["walk_mid", "walk_b", "pistol_b"]
    def score(p, names):
        r = np.array([compare(render(frames[n][0], p), frames[n][2], frames[n][3]) for n in names]).mean(0); return r
    best, bs = dict(p0), score(p0, TRAIN)[0]; rng = np.random.default_rng(1); keys = list(p0)
    print(f"start     train score {bs:.3f} | held-out {score(p0, TEST)[0]:.3f}")
    for ps in range(1, 11):
        step = 0.22 * 0.82 ** (ps - 1)
        for it in range(900):
            q = dict(best)
            if it % 3 == 0: ks = [k for k in keys if k.endswith(NAMES[rng.integers(NM)])]          # one material together
            else: ks = [keys[rng.integers(len(keys))] for _ in range(rng.integers(1, 4))]
            for k in ks:
                lo, hi = bounds(k); q[k] = float(np.clip(q[k] + rng.normal() * step * (hi - lo), lo, hi))
            s = score(q, TRAIN)[0]
            if s > bs: best, bs = q, s
        tr, te = score(best, TRAIN), score(best, TEST)
        print(f"pass {ps:2d}   train score {tr[0]:.3f} close {tr[1]:.1%} | held-out score {te[0]:.3f} close {te[1]:.1%}   ({time.time() - t0:.0f}s)", flush=True)
    for label, p in (("before", p0), ("after", best)):
        a = score(p, TRAIN + TEST); print(f"{label:6s} all 6 frames: score {a[0]:.3f}, close pixels {a[1]:.1%} of all, {a[2]:.1%} of shared pixels, silhouette overlap {a[3]:.1%}")
    json.dump(best, open("light.json", "w"), indent=1)
    rows = []
    for name, *_ in shade.PAIRS:
        b, full, rlab, ron = frames[name]; a, c = render(b, p0), render(b, best); on = c[..., 3] > 0
        diff = np.zeros((S, S, 4), np.uint8); de = np.linalg.norm(lab(c[..., :3]) - rlab, axis=-1)
        diff[on | ron] = (210, 60, 60, 255); diff[on & ron & (de <= 35)] = (230, 180, 60, 255); diff[on & ron & (de <= 15)] = (80, 190, 100, 255)
        ys, xs = np.nonzero(ron | on | (a[..., 3] > 0)); y0, y1, x0, x1 = ys.min(), ys.max() + 1, xs.min(), xs.max() + 1
        rows.append([Image.fromarray(v[y0:y1, x0:x1], "RGBA").resize(((x1 - x0) * 8, (y1 - y0) * 8), Image.NEAREST) for v in (full, a, c, diff)])
    colw = max(im.width for r in rows for im in r) + 24; rh = [max(im.height for im in r) + 20 for r in rows]
    sheet = Image.new("RGBA", (colw * 4, sum(rh)), (58, 60, 70, 255)); y = 0
    for r, hh in zip(rows, rh):
        for k, im in enumerate(r): sheet.alpha_composite(im, (k * colw + (colw - im.width) // 2, y + (hh - im.height) // 2))
        y += hh
    sheet.save(OUT / "operator" / "light.png"); print("sheet", sheet.size, f"{time.time() - t0:.0f}s")
