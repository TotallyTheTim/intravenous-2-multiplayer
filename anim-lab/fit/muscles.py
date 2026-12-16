"""Muscle shape borrowed from the anatomy study (zeroran, CC-BY-4.0, see CREDITS.md), one body part at a time.
Both bodies hang on the same skeleton, so for each bone the study's radius is read around and along it; what is left after
taking away the smooth tube is the muscle. It is pressed onto our body as far as asked, its hollows optionally shaded.
    python fit/muscles.py        tries every part three ways, writes out/goon/fit/muscles.json (the game is not touched)"""
import json, pathlib, sys, multiprocessing as mp
import numpy as np
sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent))
import score as S, body as B

H = 51.0; NT, NA = 28, 48
TRUNK = ("Hips", "Spine", "Chest", "Neck", "Clavicle.L", "Clavicle.R")
SEGMENTS = {"torso": TRUNK, **{f"{n}.{q}": (f"{n}.{q}",) for q in "LR" for n in ("UpperArm", "ForeArm", "UpperLeg", "LowerLeg")}}

def ramp(x, lo, hi, soft): return np.clip((x - lo) / soft + 0.5, 0, 1) * np.clip((hi - x) / soft + 0.5, 0, 1)

def local(v, a, c):
    """along the bone (0..1), angle round it (0 = the front), distance from it, the way out."""
    d = (c - a) / np.linalg.norm(c - a)
    front = np.array((0.0, -1.0, 0.0)) - d * -d[1]; front /= np.linalg.norm(front); side = np.cross(d, front)
    t = (v - a) @ d / np.linalg.norm(c - a); out = v - a - np.outer((v - a) @ d, d)
    return t, np.arctan2(out @ side, out @ front), np.linalg.norm(out, axis=1), out

def axis(name, heads, tails):
    if name == "torso": return heads[B.B["Hips"]] - np.array((0, 0, 3.0)), heads[B.B["Neck"]] + np.array((0, 0, 3.0))
    return heads[B.B[name]], tails[B.B[name]]

def blur(g, st, sa):
    for ax, s, wrap in ((0, st, False), (1, sa, True)):
        if not s: continue
        r = int(3 * s) + 1; k = np.exp(-0.5 * (np.arange(-r, r + 1) / s) ** 2); k /= k.sum()
        p = np.pad(g, [(r, r) if i == ax else (0, 0) for i in range(2)], mode="wrap" if wrap else "edge")
        g = np.apply_along_axis(lambda u: np.convolve(u, k, "valid"), ax, p)
    return g

_maps = None
def maps():
    """segment -> (NT x NA) relative bulge of the study."""
    global _maps
    if _maps is None:
        folder = S.LAB / "out" / "goon" / "bases" / "anatomy"
        t = np.fromfile(folder / "goon.bin", np.float32).reshape(-1, 17).astype(float)
        sk = S.G.lua("return J((function() " + (folder / "goon.lua").read_text(encoding="utf-8") + " end)())")
        heads, tails = np.array(sk["heads"]), np.array(sk["tails"])
        # points over the whole surface, not only the corners
        v = t[:, :3].reshape(-1, 3, 3); W = np.zeros((len(t), len(B.NAMES)))
        for k in range(4): np.add.at(W, (np.arange(len(t)), t[:, 8 + k].astype(int)), t[:, 12 + k])
        W = W.reshape(-1, 3, len(B.NAMES))
        bary = np.array([(a, b, 6 - a - b) for a in range(7) for b in range(7 - a)]) / 6
        v = np.einsum("sk,tkj->tsj", bary, v).reshape(-1, 3); W = np.einsum("sk,tkj->tsj", bary, W).reshape(-1, len(B.NAMES))
        _maps = {}
        for name, bones in SEGMENTS.items():
            mine = W[:, [B.B[n] for n in bones]].sum(1) > 0.5
            tt, ang, r, _ = local(v[mine], *axis(name, heads, tails))
            i = np.clip((tt * NT).astype(int), 0, NT - 1); j = ((ang / (2 * np.pi) + 0.5) * NA).astype(int) % NA
            g = np.zeros((NT, NA)); np.maximum.at(g, (i, j), r)                       # the outer skin
            have = (g > 0).astype(float); filled = blur(g, 1.5, 2) / np.maximum(blur(have, 1.5, 2), 1e-6)
            g = np.where(g > 0, g, filled)
            tube = blur(g, 5, 9) if name == "torso" else blur(g, 3.5, 6)     # a chest muscle is wider than a bicep
            _maps[name] = np.clip(blur(g, 0.6, 0.8) / np.maximum(tube, 1e-6) - 1, -0.3, 0.3)
    return _maps

def sample(g, t, ang):
    y = np.clip(t * NT - 0.5, 0, NT - 1); x = (ang / (2 * np.pi) + 0.5) * NA - 0.5
    y0 = np.floor(y).astype(int); x0 = np.floor(x).astype(int); fy, fx = y - y0, x - x0
    y1 = np.minimum(y0 + 1, NT - 1); x0, x1 = x0 % NA, (x0 + 1) % NA
    return (g[y0, x0] * (1 - fx) + g[y0, x1] * fx) * (1 - fy) + (g[y1, x0] * (1 - fx) + g[y1, x1] * fx) * fy

# part -> which segments, and how much of each place on them belongs to the part (t along, angle, the point)
def where(part, seg, t, ang, v):
    z, front = v[:, 2] / H, np.cos(ang)
    f, b = np.clip(front * 2, 0, 1), np.clip(-front * 2, 0, 1)
    if part == "chest": return f * ramp(z, 0.675, 0.81, 0.03) if seg == "torso" else None
    if part == "back": return b * ramp(z, 0.57, 0.82, 0.04) if seg == "torso" else None
    if part == "abs": return f * ramp(z, 0.55, 0.675, 0.03) if seg == "torso" else None
    if part == "glutes": return b * ramp(z, 0.46, 0.57, 0.03) if seg == "torso" else None
    if part == "neck and traps": return ramp(z, 0.815, 0.87, 0.03) * ramp(np.abs(v[:, 0]), -5.0, 4.0, 1.5) if seg == "torso" else None
    if part == "shoulders": return ramp(t, 0.08, 0.45, 0.16) if seg.startswith("UpperArm") else None
    if part == "upper arms": return ramp(t, 0.45, 0.88, 0.16) if seg.startswith("UpperArm") else None
    for key, name in (("forearms", "ForeArm"), ("thighs", "UpperLeg"), ("calves", "LowerLeg")):
        if part == key: return ramp(t, 0.12, 0.86, 0.18) if seg.startswith(name) else None

PARTS = ["chest", "back", "shoulders", "upper arms", "forearms", "abs", "neck and traps", "thighs", "calves", "glutes"]
TRIES = (("gentle", 1.0, 0.0), ("strong", 2.0, 0.0), ("strong + shaded grooves", 2.0, 1.6))

def apply(v, W, heads, tails, tri, chosen):
    """chosen: part -> (bulge strength, groove shading). returns the moved vertices and each vertex's extra relief."""
    move = np.zeros_like(v); shade = np.zeros(len(v))
    for seg, bones in SEGMENTS.items():
        share = W[:, [B.B[n] for n in bones]].sum(1); mine = share > 0.05
        if not mine.any(): continue
        t, ang, r, out = local(v[mine], *axis(seg, heads, tails)); bulge = None
        for part, (amount, groove) in chosen.items():
            m = where(part, seg, t, ang, v[mine])
            if m is None or not m.any(): continue
            if bulge is None: bulge = sample(maps()[seg], t, ang)
            k = m * share[mine]
            far = 0.55 * amount                                     # never more than about a pixel
            push = np.clip(bulge * amount * np.minimum(r, 6.0 if seg == "torso" else 4.0), -far, far)
            move[mine] += out / np.maximum(r, 1e-6)[:, None] * (push * k)[:, None]
            shade[mine] += np.clip(bulge * groove * 4, -0.5, 0.25) * k
    import morph                                        # evened over the neighbours, so no single point sticks out
    return v + morph.smoothed(move, tri, 4), morph.smoothed(shade[:, None], tri, 2)[:, 0]

if __name__ == "__main__":
    import refine as R, morph as M
    OUT = R.OUT; last = json.loads((OUT / "refine.json").read_text())[-1]
    p = dict(last["params"], muscles={}); nudges = {f: np.array(n) for f, n in last["nudges"].items()}; D = S.Drawer()
    rows = []
    with mp.Pool(R.WORKERS, initializer=R.init) as pool:
        frames = S.TRAIN + S.TEST
        for part in PARTS:
            bodies = [p] + [dict(p, muscles=dict(p["muscles"], **{part: (a, g)})) for _, a, g in TRIES]
            results = R.settle_many(pool, D, bodies, nudges, (0.5,), frames)
            scores = [R.numbers(D, q, n, c) for q, (_, n, c) in zip(bodies, results)]
            gain = [r[0] - results[0][0] for r in results]
            best = max((1, 2, 3), key=lambda i: results[i][0]); kept = gain[best] > 0.0012
            row = dict(part=part, kept=TRIES[best - 1][0] if kept else None,
                       tries=[dict(name=name, train=100 * s["train"]["pixel"], test=100 * s["test"]["pixel"], gain=100 * g)
                              for name, s, g in zip(["without"] + [t[0] for t in TRIES], scores, gain)])
            rows.append(row)
            print(f"{part:16s}" + "  ".join(f"{t['name']}: {t['train']:.2f}/{t['test']:.2f}" for t in row["tries"]), "->", row["kept"] or "not kept", flush=True)
            if kept: p = bodies[best]
            _, nudges, cuts = results[best if kept else 0]
            (OUT / "muscles.json").write_text(json.dumps(dict(rows=rows, params=p, nudges={f: n.tolist() for f, n in nudges.items()}, cuts=np.asarray(cuts).tolist())))
