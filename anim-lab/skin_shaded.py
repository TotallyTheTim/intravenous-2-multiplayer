"""skin.py's arm angles, but the rounded shading is kept: drawing settings fixed, colours fitted with a minimum brightness step
   between neighbouring shades.   python skin_shaded.py  -> out/operator/skin.png (columns: game | flat fit | shaded fit)"""
import json
import numpy as np
from PIL import Image
import draw, skin, shade, opt_light as O, topdown as T
from catalog import load, RAW, OUT

S_ = json.load(open("skin.json")); flat = S_["p"]; angles = {n: np.array(a) for n, a in S_["angles"].items()}
cat = load()["bs_actor_animations"]; img = Image.open(RAW / "textures__spritesheets__bs_actor_animations.png").convert("RGBA")
p0 = O.start(); p0.update(json.load(open("light.json"))); names = [n for n, *_ in shade.PAIRS]; REF = {}
for name, anim, i in shade.PAIRS:
    x, y, w, h = cat[anim][i]; ref = np.array(img.crop((x, y, x + w, y + h))); ref[ref[..., 3] < 128] = 0
    full = O.place(T.crop(ref), draw.render(skin.buffers(name, np.zeros(8)), p0, skin.KEEP)[0]); REF[name] = (full, O.lab(full[..., :3]), full[..., 3] > 0)
bufs = {n: skin.buffers(n, angles[n]) for n in names}; W = np.array([0.3, 0.59, 0.11])
def spread(ramp):
    """dark -> light, at least 22 brightness between shades 1..4"""
    ramp = ramp[np.argsort(ramp @ W)].copy()
    for i in range(2, 5):
        lack = 22 - (ramp[i] - ramp[i - 1]) @ W
        if lack > 0: ramp[i] += lack
    return np.clip(ramp, 0, 255)
p = dict(flat, sk_off=1, sk_lo=2, sk_hi=3, sk_hl=0.8, sk_occ=0.45, skinramp=spread(np.array(draw.ROSY, float)).tolist())
def mean(q, ns, k="user"): return skin.mean([skin.measure(bufs[n], q, *REF[n]) for n in ns], k)
rng = np.random.default_rng(5); best = mean(p, names, "strict")
for it in range(2000):
    q = dict(p); ramp = np.array(q["skinramp"]); step = max(0.25, 1 - it / 2000)
    if rng.random() < 0.7: ramp[rng.integers(5)] += rng.normal(0, 22 * step, 3)
    else: ramp += rng.normal(0, 14 * step, 3)
    q["skinramp"] = spread(np.clip(ramp, 0, 255)).tolist(); v = mean(q, names, "strict")
    if v > best: best, p = v, q
for label, q in (("flat fit  ", flat), ("shaded fit", p)): print(label, f"skin {mean(q, names):.3f} | strict {mean(q, names, 'strict'):.3f}")
print("ramp", [[int(v) for v in c] for c in p["skinramp"]])
S_["p_shaded"] = p; json.dump(S_, open("skin.json", "w"), indent=1)
cols = [draw.originals({n: (None,) + REF[n] for n in names}, names, 8)]
for q in (flat, p):
    col = []
    for n in names:
        o = draw.render(bufs[n], q, skin.KEEP)[0]; ys, xs = np.nonzero((o[..., 3] > 0) | REF[n][2]); y0, y1, x0, x1 = ys.min(), ys.max() + 1, xs.min(), xs.max() + 1
        col.append(Image.fromarray(o[y0:y1, x0:x1], "RGBA").resize(((x1 - x0) * 8, (y1 - y0) * 8), Image.NEAREST))
    cols.append(col)
draw.sheet(cols, OUT / "operator" / "skin.png")
