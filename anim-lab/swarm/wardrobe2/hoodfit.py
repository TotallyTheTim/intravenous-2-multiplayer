"""Fit the hood: one shape for all wearers, colours and shade limits per wearer.
    python -B hoodfit.py shape N | colour | show"""
import sys, json, pathlib, pickle, multiprocessing
import numpy as np
import harness as H, fast as F, items2
HERE = H.HERE
WEARERS = ("gideon", "merc", "bandit4")
COL = dict(gideon=dict(hood="1e1921 372f32 573e3b 7d6247", accent="1e1921 2b252f 372f32", light="573e3b 7d6247"),
           merc=dict(hood="1e1921 352e3f 514c64 5f6373", accent="19141c 1e1921 352e3f", light="514c64 5f6373"),
           bandit4=dict(hood="1e1921 1e323c 2c4266 26716d 59ab90", accent="1e1921 1e323c 2c4266", light="2c4266 26716d 59ab90"))
CUTS = {c: dict(hood=[0.2, 0.65], accent=[0.9, 1.2], hood_s=[-0.2, 0.1], accent_s=[0.2, 0.6]) for c in WEARERS}   # lying and standing (_s), by eye
CUTS["bandit4"]["accent"] = [-0.15, 0.9]
SHAPE0 = dict(wide=3.6, low=36.4, back=0.3, lip=2.0, vol=1.3, inner=0.38, lipw=0.3, front=-0.4, neck=2.3, stand=1.2, crest=0.4, shade=-0.4, slouch=0.5)
# the ranges keep it a hood (bulk behind the neck) and no wider than the sprites' hem
RANGE = dict(wide=(3.0, 4.4), low=(35.6, 37.6), back=(-0.6, 2.0), lip=(1.6, 2.8), vol=(0.9, 1.8), inner=(0.25, 0.5), lipw=(0.22, 0.4),
             front=(-1.6, 0.4), neck=(1.9, 2.8), stand=(0.6, 2.4), crest=(0.3, 0.5), shade=(-0.5, -0.25), slouch=(0.25, 0.9))
KEYS = [("top", ("idle", 0))] and [("idle", 0), 4, 6, 8, 1, 2, 3, 5, 7]
WEIGHT = {("idle", 0): 4.0, 4: 1.5, 6: 2.0, 8: 2.0}
lab = pieces = regions = None

def rgb(hexes): return np.array([list(bytes.fromhex(h)) for h in hexes.split()], float)

def setup():
    global lab, pieces, regions
    if lab is not None: return
    lab = H.Lab()
    for c in WEARERS: lab.colour[c]['amp'][15] = 1.0; lab.colour[c]['amp'][13] = 1.0     # the hood's painted shading
    for c in WEARERS: lab.evaluate(c)                     # lines the top sprite up
    pieces = {c: F.Piece(lab, c) for c in WEARERS}
    regions = {}                                          # where a hood can be, per view: fixed for every try
    for c in WEARERS:
        look = lab.look_of(c, {}); big = pieces[c].with_piece(dict(SHAPE0, wide=4.6, low=36.0))
        plain = F.views(lab, c, big, look, KEYS)
        for k, v in plain.items():
            n = len(pieces[c].outfit["full"]["idx"])
            regions[c, k] = F.grow(np.isin(v[5], (13, 15)), 2)

def look_of(c, cuts):
    return lab.look_of(c, dict(ramps=dict(hood=COL[c]["hood"], accent=COL[c]["accent"]), cuts={k: v for k, v in cuts.items() if "_" not in k},
                               standing={k[:-2]: v for k, v in cuts.items() if k.endswith("_s")}))

def measure(c, shape, cuts, detail=False):
    o = pieces[c].with_piece(shape); vs = F.views(lab, c, o, look_of(c, cuts), KEYS)
    got = {}
    for k, v in vs.items():
        a = F.arc(v, rgb(COL[c]["light"]), regions[c, k]) if k in WEIGHT else None
        got[k] = dict(all=F.score_view(v), region=F.region_colour(v, regions[c, k]), arc=a)
    death = np.mean([got[k]["all"] for k in KEYS if not isinstance(k, tuple)], 0); top = np.array(got["idle", 0]["all"])
    mix = lambda t: 0.45 * t[0] + 0.35 * t[1] + 0.2 * t[2]
    total = (2 * mix(death) + mix(top)) / 3
    w = [(WEIGHT[k], got[k]["region"], got[k]["arc"]) for k in WEIGHT]
    region = sum(a * b for a, b, _ in w) / sum(a for a, _, _ in w)
    arcs = sum(a * x for a, _, x in w if x is not None) / max(sum(a for a, _, x in w if x is not None), 1e-9)
    value = total + 0.15 * region + 24 * arcs
    out = dict(value=float(value), total=float(total), region=float(region), arc=float(arcs))
    if detail: out["views"] = got
    return out

def fitted(c):   # FITTED limits once there are any
    f = HERE / 'hood_cuts.json'
    return json.loads(f.read_text())[c] if f.exists() else CUTS[c]

def shape_job(shape):
    setup(); return shape, [measure(c, shape, fitted(c)) for c in WEARERS]

def search(pool, start, n, rng):
    best = start; bv = np.mean([m["value"] for m in pool.apply(shape_job, (start,))[1]])
    print("start", round(float(bv), 2), flush=True)
    for rnd in range(n):
        scale = 0.22 * (1 - rnd / (n + 1))
        tries = []
        for i in range(24):
            s = dict(best)
            for k in rng.choice(list(RANGE), rng.integers(1, 4), replace=False):
                lo, hi = RANGE[k]; s[k] = float(np.clip(s[k] + rng.normal() * scale * (hi - lo), lo, hi))
            tries.append(s)
        for s, ms in pool.imap_unordered(shape_job, tries):
            v = np.mean([m["value"] for m in ms])
            if v > bv: best, bv = s, v
        print("round", rnd, round(float(bv), 2), {k: round(v, 2) for k, v in best.items()}, flush=True)
        (HERE / "hood_shape.json").write_text(json.dumps(best))
    return best

def colour_job(c):
    """per wearer: the shade limits of the lip and the bag, one at a time."""
    setup(); shape = json.loads((HERE / "hood_shape.json").read_text())
    cuts = {k: list(v) for k, v in CUTS[c].items()}; best = measure(c, shape, cuts)["value"]
    for _ in range(2):
        for slot in ("hood", "accent", "hood_s", "accent_s"):
            for i in (0, 1):
                for v in (-0.15, -0.05, 0.05, 0.15, 0.3, 0.45, 0.6, 0.75, 0.9, 1.05, 1.2, 1.4):
                    t = {k: list(x) for k, x in cuts.items()}; t[slot][i] = v
                    if t[slot][0] > t[slot][1]: continue
                    got = measure(c, shape, t)["value"]
                    if got > best + 1e-6: best, cuts = got, t
    return c, cuts

if __name__ == "__main__":
    mode = sys.argv[1]
    with multiprocessing.Pool(12) as pool:
        if mode == "shape":
            start = json.loads((HERE / "hood_shape.json").read_text()) if (HERE / "hood_shape.json").exists() else SHAPE0
            search(pool, start, int(sys.argv[2]), np.random.default_rng(int(sys.argv[3]) if len(sys.argv) > 3 else 1))
        elif mode == "colour":
            (HERE / "hood_cuts.json").write_text(json.dumps(dict(pool.map(colour_job, WEARERS))))
            print((HERE / "hood_cuts.json").read_text())
