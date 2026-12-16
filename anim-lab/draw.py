"""Per-material drawing for the operator's pixel render, built up in 10 single changes that are scored part by part.
   python draw.py            run all 10 passes (table + out/operator/passes.png)
   python draw.py final 1,3  render the final sheet with only the listed changes switched on"""
import json, sys
import numpy as np
from PIL import Image
import shade, topdown as T, opt_light as O
from catalog import load, RAW, OUT

S, NAMES = O.S, O.NAMES
ID = {k: i for i, k in enumerate(NAMES)}
CLOTH = [ID["vest"], ID["shirt"], ID["pants"], ID["boot"], ID["dark"]]
PARTS = {"cloth": CLOTH, "skin": [ID["skin"]], "hood": [ID["hood"]], "gun": [ID["gun"]]}
CHANGES = {1: ("skin", "rounded across the limb instead of top light"), 2: ("skin", "add a top-light highlight on the rounded shape"),
           3: ("skin", "remove single speckle pixels"), 4: ("skin", "soft edge in own dark tone, no outline colour"),
           5: ("skin", "rosier ramp"), 6: ("gun", "lit side / dark side along the barrel"), 7: ("gun", "notches and bright tip"),
           8: ("gun", "thin navy edge from its own ramp"), 9: ("hood", "rounded highlight spot"), 10: ("cloth", "darken the turning edge")}
ROSY = [(52, 20, 40), (96, 38, 58), (138, 62, 72), (168, 92, 80), (196, 136, 104)]
N4 = ((0, 1), (1, 0), (0, -1), (-1, 0))
def shift(a, dy, dx, fill): return np.pad(a, 1, constant_values=fill)[1 + dy:S + 1 + dy, 1 + dx:S + 1 + dx]

def depth_in(mask):
    """1 for pixels on the region's edge, 2 one further in, ..."""
    d = np.zeros((S, S), int); cur = mask.copy(); k = 1
    while cur.any():
        inner = cur.copy()
        for dy, dx in N4: inner &= shift(cur, dy, dx, False)
        d[cur & ~inner] = k; cur = inner; k += 1
    return d

def render(b, p, on_):
    h, m, q = b["h"], b["m"], b["q"]
    on = b["frac"] >= np.where(m == ID["skin"], p.get("sk_cover", p["cover"]), p["cover"])   # skin can ask for fuller pixels
    L = np.array([p["side"], p["tilt"], 1.0]); L /= np.linalg.norm(L)
    lam = np.clip(b["n"] @ L, 0, 1); light = lam ** p["power"]
    pad = np.pad(h, 2, constant_values=-1e3); near = pad[2:-2, 2:-2]
    for dy in range(5):
        for dx in range(5): near = np.maximum(near, pad[dy:dy + S, dx:dx + S])
    occ = np.clip((near - h - 1.5) / 9, 0, 1)
    light = light - p["ao"] * occ + p["lift"] * np.clip((h - np.median(h[on])) / 8, -1, 1) + np.array([p["bias_" + k] for k in NAMES])[m]
    level = np.digitize(light, np.cumsum([p["c0"], p["d1"], p["d2"], p["d3"]]))
    line = np.zeros_like(on)
    for dy, dx in N4:
        nh, nq = shift(h, dy, dx, -1e3), shift(q, dy, dx, -1); line |= on & (nq >= 0) & (nq != q) & (nh > h + p["line"])
    skin = on & (m == ID["skin"])
    if 1 in on_:                                                   # skin: cylinder-like, dark at both edges, light in the middle
        d = depth_in(skin); level = np.where(skin, np.clip(d + int(round(p.get("sk_off", 1))), int(round(p.get("sk_lo", 2))), int(round(p.get("sk_hi", 3)))), level)
        if 2 in on_: level = np.where(skin & (d >= 2) & (lam > p.get("sk_hl", 0.8)), np.minimum(level + 1, 4), level)
        level = np.where(skin, np.clip(level - (occ > p.get("sk_occ", 0.45)), 0, 4), level)
    if p.get("sk_side"):                                           # thin arms: a lit flank and a shadow flank instead of rings
        shade_side = skin & (~shift(skin, 0, 1, False) | ~shift(skin, 1, 0, False))
        level = np.where(skin, np.where(shade_side, 2, np.where(lam > 0.75, 4, 3)), level)
    level = np.where(line, np.maximum(level - int(round(p["drop"])), 0), level)
    under = np.zeros_like(on)                                      # the vest throws a thin shadow on the t-shirt beside it
    for dy, dx in N4: under |= on & (m == ID["shirt"]) & (shift(m, dy, dx, -1) == ID["vest"]) & (shift(h, dy, dx, -1e3) > h - 0.2)
    level = np.where(under, np.maximum(level - 2, 0), level)
    if 10 in on_:
        cloth = on & np.isin(m, CLOTH); level = np.where(cloth & (depth_in(on) == 1), np.maximum(level - 1, 0), level)
    if 9 in on_:                                                   # hood: one rounded highlight, a little toward the front
        hood = on & (m == ID["hood"])
        if hood.any():
            ys, xs = np.nonzero(hood); cy, cx = ys.mean() - 0.8, xs.mean()
            yy, xx = np.mgrid[0:S, 0:S]; r = np.hypot((yy - cy) / 1.25, xx - cx)
            level = np.where(hood, np.select([r < 1.2, r < 2.3, r < 3.6], [4, 3, 2], 1), level)
    if 3 in on_:                                                   # skin: no lone pixels
        for y, x in zip(*np.nonzero(skin)):
            nb = [level[y + dy, x + dx] for dy, dx in N4 if skin[y + dy, x + dx]]
            if nb and level[y, x] not in nb: level[y, x] = int(np.median(nb))
    gun = on & (m == ID["gun"])
    if gun.any() and (6 in on_ or 7 in on_):
        top = np.nonzero(gun)[0].min()
        for y in np.unique(np.nonzero(gun)[0]):
            xs = np.nonzero(gun[y])[0]
            if 6 in on_:
                for k, x in enumerate(xs): level[y, x] = (4, 3, 1, 1)[min(k, 3)] if len(xs) > 1 else 3
            if 7 in on_:
                if (y - top) % 4 == 3: level[y, xs] = np.maximum(level[y, xs] - 2, 0)
                if y - top < 2: level[y, xs] = 4
    ramps = {k: np.clip(np.array(shade.RAMPS[k]) * [p[f"tint_{c}_{k}"] for c in "rgb"], 0, 255) for k in NAMES}
    if "ramps" in p: ramps.update({k: np.array(v, float) for k, v in p["ramps"].items()})     # fixed ramps, no tint
    if 5 in on_: ramps["skin"] = np.array(p.get("skinramp", ROSY), float)
    table = np.array([ramps[k] for k in NAMES]).astype(np.uint8)
    out = np.zeros((S, S, 4), np.uint8); out[on, :3] = table[m[on], level[on]]; out[on, 3] = 255
    label = np.where(on, m, -1)
    cols = {n: np.array([p[f"{n}_{c}"] for c in "rgb"] + [255], np.uint8) for n in ("out", "skinout")}
    legmask = np.isin(q, p["legparts"]) if "legparts" in p else np.isin(m, [ID["pants"], ID["boot"]])   # by bone when known
    inside = m != ID["skin"] if p.get("rim_in") == 1 else legmask if p.get("rim_in") == 2 else np.zeros_like(on)
    edge = np.zeros_like(on)                                       # border on the shape's own edge pixels, so nothing grows
    for dy, dx in N4: edge |= on & ~shift(on, dy, dx, False)
    out[edge & inside] = cols["out"]
    if "legrim" in p: out[edge & inside & legmask] = (*p["legrim"], 255)          # thin legs: a softer border keeps their colour
    sunk = np.zeros_like(on)                                       # a partly covered edge pixel becomes the border itself
    if "rim_half" in p:
        for dy, dx in N4: sunk |= on & ~shift(on, dy, dx, False)
        sunk &= (b["frac"] < p["rim_half"]) & (m != ID["skin"])
        out[sunk] = cols["out"]
    for dy, dx in N4:
        nb, nm = shift(on, dy, dx, False), shift(m, dy, dx, 0); rim = ~on & nb & (out[..., 3] == 0)
        for y, x in zip(*np.nonzero(rim)):
            if nm[y, x] == ID["skin"] and not p.get("skin_rim", 1): continue          # no outline around skin: it doubled the hands
            mm = nm[y, x]
            if p.get("rim_in") == 1 or (p.get("rim_in") == 2 and shift(legmask & on, dy, dx, False)[y, x]): continue
            if shift(sunk, dy, dx, False)[y, x]: continue                        # that side already has its border
            c = cols["skinout"] if mm == ID["skin"] else cols["out"]
            if mm == ID["skin"] and 4 in on_: c = np.array([*table[mm, 0], 255])
            if mm == ID["gun"] and 8 in on_: c = np.array([*table[mm, 0], 255])
            out[y, x] = c; label[y, x] = mm
    ink = (out[..., 3] > 0) & (np.abs(out[..., :3].astype(int) - np.array(cols["out"][:3], int)).sum(-1) < 8)
    for _ in range(2):
        solid = out[..., 3] > 0; near = sum(shift(solid, dy, dx, False).astype(int) for dy, dx in N4)
        out[ink & solid & (near <= 1)] = 0
    return out, label

def credit(o, rlab, ron):
    both = (o[..., 3] > 0) & ron; c = np.zeros((S, S))
    c[both] = np.clip((35 - np.linalg.norm(O.lab(o[..., :3][both]) - rlab[both], axis=-1)) / 23, 0, 1); return c

def gun_score(o, label, ref):
    """gun compared in its own position: the narrow top of the original frame against our barrel, best whole-pixel offset."""
    ours = (label == ID["gun"]) & (o[..., 3] > 0)
    ra = ref[..., 3] > 0; width = ra.sum(1); rows = np.nonzero(width)[0]; stop = next((y for y in rows if width[y] > 6), rows[-1])
    rg = ra.copy(); rg[stop:] = False
    if not ours.any() or not rg.any(): return None
    rl = O.lab(ref[..., :3]); ol = O.lab(o[..., :3]); ys, xs = np.nonzero(ours); best = 0.0
    for dy in range(-6, 7):
        for dx in range(-6, 7):
            yy, xx = ys + dy, xs + dx; k = (yy >= 0) & (yy < S) & (xx >= 0) & (xx < S)
            hit = rg[yy[k], xx[k]]; de = np.linalg.norm(ol[ys[k], xs[k]] - rl[yy[k], xx[k]], axis=-1)
            union = ours.sum() + rg.sum() - hit.sum(); best = max(best, (np.clip((35 - de) / 23, 0, 1) * hit).sum() / union)
    return best

def setup():
    d = np.load(OUT / "operator" / "poses.npz"); cat = load()["bs_actor_animations"]
    img = Image.open(RAW / "textures__spritesheets__bs_actor_animations.png").convert("RGBA"); p = O.start(); p.update(json.load(open("light.json")))
    frames = {}
    for name, anim, i in shade.PAIRS:
        x, y, w, h = cat[anim][i]; ref = np.array(img.crop((x, y, x + w, y + h))); ref[ref[..., 3] < 128] = 0
        b = O.buffers(d, name); full = O.place(T.crop(ref), O.render(b, p)); frames[name] = (b, full, O.lab(full[..., :3]), full[..., 3] > 0)
    return frames, p

def evaluate(frames, p, on_):
    tot = {k: [0.0, 0] for k in PARTS}; guns = []; alls = []
    for name, (b, full, rlab, ron) in frames.items():
        o, label = render(b, p, on_); c = credit(o, rlab, ron)
        for k, ids in PARTS.items():
            sel = np.isin(label, ids); tot[k][0] += c[sel].sum(); tot[k][1] += sel.sum()
        alls.append(c.sum() / ((o[..., 3] > 0) | ron).sum())
        g = gun_score(o, label, full)
        if g is not None and name.startswith("pistol"): guns.append(g)
    r = {k: v[0] / max(1, v[1]) for k, v in tot.items()}; r["gun"] = float(np.mean(guns)); r["all"] = float(np.mean(alls)); return r

def picture(frames, p, on_, names, scale=6):
    cells = []
    for n in names:
        o = render(frames[n][0], p, on_)[0]; ys, xs = np.nonzero((o[..., 3] > 0) | frames[n][3]); y0, y1, x0, x1 = ys.min(), ys.max() + 1, xs.min(), xs.max() + 1
        cells.append(Image.fromarray(o[y0:y1, x0:x1], "RGBA").resize(((x1 - x0) * scale, (y1 - y0) * scale), Image.NEAREST))
    return cells

def sheet(columns, path, pad=14):
    cw = max(c.width for col in columns for c in col) + pad; rh = [max(col[r].height for col in columns) + pad for r in range(len(columns[0]))]
    s = Image.new("RGBA", (cw * len(columns), sum(rh)), (58, 60, 70, 255))
    for i, col in enumerate(columns):
        y = 0
        for r, im in enumerate(col): s.alpha_composite(im, (i * cw + (cw - im.width) // 2, y + (rh[r] - im.height) // 2)); y += rh[r]
    s.save(path); return s.size

def originals(frames, names, scale=6):
    out = []
    for n in names:
        full = frames[n][1]; ys, xs = np.nonzero(frames[n][3]); y0, y1, x0, x1 = ys.min(), ys.max() + 1, xs.min(), xs.max() + 1
        out.append(Image.fromarray(full[y0:y1, x0:x1], "RGBA").resize(((x1 - x0) * scale, (y1 - y0) * scale), Image.NEAREST))
    return out

if __name__ == "__main__":
    frames, p = setup(); show = ["idle", "walk_a", "pistol"]
    if len(sys.argv) > 1 and sys.argv[1] == "final":
        keep = {int(x) for x in sys.argv[2].split(",") if x}
        for label, s in (("before", set()), ("after", keep)):
            print(label, {k: round(v, 3) for k, v in evaluate(frames, p, s).items()})
        names = [n for n, *_ in shade.PAIRS]
        sheet([originals(frames, names, 8), picture(frames, p, set(), names, 8), picture(frames, p, keep, names, 8)], OUT / "operator" / "final.png")
        json.dump(sorted(keep), open("draw_keep.json", "w"))
    else:
        base = evaluate(frames, p, set()); print("pass  part   " + "  ".join(f"{k:>6s}" for k in base) + "   change")
        print(" 0    -      " + "  ".join(f"{v:6.3f}" for v in base.values()) + "   starting point (tuned light)")
        keep, prev = set(), base; cols = [originals(frames, show), picture(frames, p, keep, show)]
        for i, (part, text) in CHANGES.items():
            trial = keep | {i}; r = evaluate(frames, p, trial); better = r[part] >= prev[part] - 0.005
            print(f"{i:2d}    {part:6s} " + "  ".join(f"{v:6.3f}" for v in r.values()) + f"   {text} -> {part} {r[part] - prev[part]:+.3f}")
            cols.append(picture(frames, p, trial, show))
            if better or i in (1, 6): keep, prev = trial, r          # 1 and 6 are the bases that 2 and 7 build on: judged by eye
        print("kept by score:", sorted(keep)); print("sheet", sheet(cols, OUT / "operator" / "passes.png"))
