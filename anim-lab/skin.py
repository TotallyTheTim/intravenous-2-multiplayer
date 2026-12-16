"""Skin only. Fits (a) one skin colour ramp + drawing settings shared by all frames and (b) the arm angles of each frame.
   No pixel colour is copied from the game: the ramp is five colours used everywhere on every frame.
   python skin.py  -> skin.json, out/operator/skin.png"""
import json, time
import numpy as np
from PIL import Image
import shade, draw, opt_light as O, topdown as T
from catalog import load, RAW, OUT

S, NAMES, SS = O.S, O.NAMES, 4
SKIN = NAMES.index("skin"); KEEP = {1, 2, 5, 6}
d = np.load(OUT / "operator" / "poses.npz"); tex = T.tex
n_ = 8; BARY = np.array([(i / n_, j / n_, 1 - (i + j) / n_) for i in range(n_ + 1) for j in range(n_ + 1 - i)])

def material(rgb): return shade.REFM[np.argmin(((rgb[..., None, :] - shade.REFC[None, None]) ** 2).sum(-1), axis=-1)]
STATIC = {}
def static(name):
    if name not in STATIC:
        tri, uv, leg = d[f"{name}|tri"], d[f"{name}|uv"], d[f"{name}|leg"]; keep = ~leg[tri].all(1); tri, uv = tri[keep], uv[keep]
        st = BARY @ uv; px = np.clip((st[..., 0] * tex.shape[1]).astype(int), 0, tex.shape[1] - 1); py = np.clip(((1 - st[..., 1]) * tex.shape[0]).astype(int), 0, tex.shape[0] - 1)
        q = np.repeat(d[f"{name}|part"][tri[:, 0]], len(BARY))
        STATIC[name] = (tri, np.where(q == 99, NAMES.index("gun"), material(tex[py, px]).ravel()), q)   # part 99: a held gun
    return STATIC[name]

def rot(yaw, pitch):
    a, b = np.radians(yaw), np.radians(pitch)
    Rz = np.array([[np.cos(a), -np.sin(a), 0], [np.sin(a), np.cos(a), 0], [0, 0, 1]]); Rx = np.array([[1, 0, 0], [0, np.cos(b), -np.sin(b)], [0, np.sin(b), np.cos(b)]])
    return Rz @ Rx

def posed(name, a):
    """a: 8 angles (upper yaw, upper pitch, fore yaw, fore pitch) for left then right arm."""
    co, no = d[f"{name}|co"].copy(), d[f"{name}|no"].copy(); hands = []
    for k, q in enumerate("LR"):
        wU, wF = d[f"{name}|wU{q}"], d[f"{name}|wF{q}"]; Sh, E, H = d[f"{name}|S{q}"], d[f"{name}|E{q}"], d[f"{name}|H{q}"]
        R1, R2 = rot(*a[4 * k:4 * k + 2]), rot(*a[4 * k + 2:4 * k + 4]); w = np.clip(wU + wF, 0, 1)[:, None]
        co += w * ((co - Sh) @ R1.T + Sh - co); no += w * (no @ R1.T - no); E2 = Sh + R1 @ (E - Sh); H2 = Sh + R1 @ (H - Sh)
        co += wF[:, None] * ((co - E2) @ R2.T + E2 - co); no += wF[:, None] * (no @ R2.T - no); hands.append(E2 + R2 @ (H2 - E2))
    return co, no, (hands[0] + hands[1]) / 2

def buffers(name, a):
    tri, mat, part = static(name); co, no, gun = posed(name, a)
    P = (BARY @ co[tri]).reshape(-1, 3); N = (BARY @ no[tri]).reshape(-1, 3)
    if f"{name}|gun" in d:
        u, v = np.meshgrid(np.linspace(-1.1, 1.1, 12), np.linspace(-1.0, draw.T.GUN_LEN, 48)); G = gun + np.stack([u.ravel(), v.ravel(), np.ones(u.size)], 1)
        P = np.vstack([P, G]); N = np.vstack([N, np.tile([0, 0, 1.0], (len(G), 1))])
        mat = np.concatenate([mat, np.full(len(G), NAMES.index("gun"))]); part = np.concatenate([part, np.full(len(G), 99)])
    n = S * SS; x = np.clip(((P[:, 0] + S / 2) * SS).astype(int), 0, n - 1); y = np.clip(((S / 2 - P[:, 1]) * SS).astype(int), 0, n - 1)
    order = np.argsort(P[:, 2], kind="stable"); idx = (y * n + x)[order]
    top = np.full(n * n, -1); top[idx] = order                                  # highest point wins (assigned last)
    blk = lambda g: g.reshape(S, SS, S, SS).swapaxes(1, 2).reshape(S, S, SS * SS)
    top = blk(top); cov = top >= 0; k = np.where(cov, top, 0); cnt = cov.sum(-1); b = {"frac": cnt / SS ** 2}
    Nn = (N[k] * cov[..., None]).sum(2); b["n"] = Nn / (np.linalg.norm(Nn, axis=-1, keepdims=True) + 1e-9)
    b["h"] = np.where(cnt > 0, (P[:, 2][k] * cov).sum(-1) / np.maximum(cnt, 1), -1e3)
    for key, src, size in (("m", mat, len(NAMES)), ("q", part, 100)):
        votes = np.zeros((S, S, size), np.int16); yy, xx, s = np.nonzero(cov); np.add.at(votes, (yy, xx, src[k[yy, xx, s]]), 1); b[key] = votes.argmax(-1)
    b["q"] = np.where(cnt > 0, b["q"], -1); return b

def skin_mask_ref(full):
    r, g, b = (full[..., i].astype(float) for i in range(3))
    return (full[..., 3] > 0) & (r > 60) & (r > g * 1.18) & (r > b * 1.05)

def measure(buf, p, full, rlab, ron):
    o, label = draw.render(buf, p, KEEP); ours = (label == SKIN) & (o[..., 3] > 0); theirs = skin_mask_ref(full)
    c = draw.credit(o, rlab, ron)[ours].sum()
    return dict(user=c / max(1, ours.sum()), strict=c / max(1, max(ours.sum(), theirs.sum())), onskin=(ours & theirs).sum() / max(1, ours.sum()),
                found=(ours & theirs).sum() / max(1, theirs.sum()), n=int(ours.sum()), nref=int(theirs.sum()))

def mean(ms, k): return float(np.mean([m[k] for m in ms]))

if __name__ == "__main__":
    t0 = time.time(); cat = load()["bs_actor_animations"]; img = Image.open(RAW / "textures__spritesheets__bs_actor_animations.png").convert("RGBA")
    p = O.start(); p.update(json.load(open("light.json")))
    zero = np.zeros(8); names = [n for n, *_ in shade.PAIRS]; REF = {}
    for name, anim, i in shade.PAIRS:
        x, y, w, h = cat[anim][i]; ref = np.array(img.crop((x, y, x + w, y + h))); ref[ref[..., 3] < 128] = 0
        full = O.place(T.crop(ref), draw.render(buffers(name, zero), p, KEEP)[0]); REF[name] = (full, O.lab(full[..., :3]), full[..., 3] > 0)
    angles = {n: zero.copy() for n in names}; bufs = {n: buffers(n, zero) for n in names}
    def report(tag, ns=names):
        ms = [measure(bufs[n], p, *REF[n]) for n in ns]
        print(f"{tag:34s} skin score {mean(ms,'user'):.3f} | strict {mean(ms,'strict'):.3f} | our skin on their skin {mean(ms,'onskin'):.0%} | their skin covered {mean(ms,'found'):.0%} | pixels {mean(ms,'n'):.0f} vs {mean(ms,'nref'):.0f}  ({time.time()-t0:.0f}s)", flush=True)
        return ms
    before_bufs = dict(bufs); before_p = dict(p); report("start")
    rng = np.random.default_rng(3); TRAIN = ["idle", "walk_a", "pistol"]; TEST = ["walk_mid", "walk_b", "pistol_b"]
    p["skinramp"] = [list(map(float, c)) for c in draw.ROSY]; p.update(sk_off=1, sk_lo=2, sk_hi=3, sk_hl=0.8, sk_occ=0.45)
    def colour_fit(iters):
        global p
        def obj(q): return mean([measure(bufs[n], q, *REF[n]) for n in TRAIN], "strict")
        best = obj(p)
        for it in range(iters):
            q = json.loads(json.dumps(p)); ramp = np.array(q["skinramp"]); r = rng.random(); step = max(0.25, 1 - it / iters)
            if r < 0.5: ramp[rng.integers(5)] += rng.normal(0, 22 * step, 3)
            elif r < 0.62: ramp += rng.normal(0, 14 * step, 3)
            elif r < 0.75:
                for c in "rgb": q[f"skinout_{c}"] = float(np.clip(q[f"skinout_{c}"] + rng.normal(0, 20 * step), 0, 150))
            else:
                k, lo, hi, s = [("sk_off", -1, 2, 1), ("sk_lo", 0, 3, 1), ("sk_hi", 2, 4, 1), ("sk_hl", 0.3, 1.0, 0.15), ("sk_occ", 0.1, 1.0, 0.2), ("bias_skin", -0.3, 0.6, 0.15)][rng.integers(6)]
                q[k] = float(np.clip(q[k] + rng.normal(0, s), lo, hi))
            ramp = np.clip(ramp, 0, 255); q["skinramp"] = ramp[np.argsort(ramp @ [0.3, 0.59, 0.11])].tolist()          # stays dark -> light
            v = obj(q)
            if v > best: best, p = v, q
    def pose_fit(iters, step0):
        for n in names:
            def obj(a, buf): return measure(buf, p, *REF[n])["strict"] - 0.00006 * np.abs(a).sum()     # small pull toward the hand-made pose
            best = obj(angles[n], bufs[n])
            for it in range(iters):
                a = angles[n].copy(); k = rng.integers(8); a[k] += rng.normal(0, step0 * max(0.3, 1 - it / iters)); a = np.clip(a, -55, 55)
                if rng.random() < 0.35: a[(k + 4) % 8] = -a[k] if k % 2 == 0 else a[k]                 # mirrored move for both arms
                buf = buffers(n, a); v = obj(a, buf)
                if v > best: best, angles[n], bufs[n] = v, a, buf
    colour_fit(1200); report("1 skin colours and drawing")
    pose_fit(150, 18); report("2 arm angles per frame")
    colour_fit(900); report("3 colours again")
    pose_fit(150, 10); report("4 arm angles, finer")
    colour_fit(900); report("5 colours, final")
    print("-- colours were fitted on 3 frames; the other 3 never saw them --"); report("  fitted frames", TRAIN); report("  unseen-by-colour frames", TEST)
    json.dump(dict(p=p, angles={n: angles[n].round(2).tolist() for n in names}), open("skin.json", "w"), indent=1)
    cols = [draw.originals({n: (None,) + REF[n] for n in names}, names, 8)]
    for bb, pp in ((before_bufs, before_p), (bufs, p)):
        col = []
        for n in names:
            o = draw.render(bb[n], pp, KEEP)[0]; ys, xs = np.nonzero((o[..., 3] > 0) | REF[n][2]); y0, y1, x0, x1 = ys.min(), ys.max() + 1, xs.min(), xs.max() + 1
            col.append(Image.fromarray(o[y0:y1, x0:x1], "RGBA").resize(((x1 - x0) * 8, (y1 - y0) * 8), Image.NEAREST))
        cols.append(col)
    draw.sheet(cols, OUT / "operator" / "skin.png"); print("skin ramp", [[int(v) for v in c] for c in p["skinramp"]])
