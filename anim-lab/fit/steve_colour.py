"""Colour Steve surface by surface. Every surface takes its shades from the sprites' own palette, and its shade limits are
moved round by round until it shows as many dark and light pixels of each as the sprites do, lying and standing.
python fit/steve_colour.py    writes out/goon/fit/steve_art/colour.json (the installed model is not touched)"""
import json, pathlib, sys
import numpy as np
sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent))
import score as S, steve_paint as P, steve_art as A

SKIN, HOOD, VEST, SOLE, DARK, PANTS, BOOT, GEAR, EDGE, CROSS = range(10)
FOCUS = (1, 4, 8)                                                        # the poses the colours are trained on, pixel by pixel
NAMES = {SKIN: "skin", HOOD: "mask", DARK: "tank top, belt", VEST: "chest rig", GEAR: "pouches, straps", PANTS: "trousers", BOOT: "boots"}
BLACK, INK, SLATE, NAVY, TEAL, MINT = (0, 0, 0), (30, 25, 33), (30, 50, 60), (44, 66, 103), (38, 113, 109), (89, 171, 144)
CLOTH = (BLACK, INK, SLATE, NAVY, TEAL)                                  # darkest first, as the shade levels run
FAMILY = {SKIN: ((97, 44, 68), (155, 71, 79), (180, 118, 89), (196, 158, 115), (217, 184, 136)),
          BOOT: ((71, 46, 46), (101, 71, 57), (149, 103, 70)),
          HOOD: (INK, SLATE, NAVY, TEAL, MINT), DARK: CLOTH, VEST: CLOTH, GEAR: CLOTH, PANTS: CLOTH}
SOLE_RAMP = ((34, 23, 27), (45, 30, 32), (58, 39, 40), (71, 46, 46), (84, 58, 50))     # muted, darker than the boot
ROUNDS = 30

def pad(a):
    """room for the two materials of the back straps."""
    return np.concatenate([a, a[[GEAR] * (10 - len(a))]]) if len(a) < 10 else a

def standing(st, clip, frame):
    meta = st.meta; n = int(meta["bones"]); pose = np.tile(np.eye(4), (21, 1, 1))
    pose[:n] = np.fromfile(S.G.DATA / f"{clip}.bin", np.float32).reshape(-1, n, 4, 4)[frame]
    def draw():
        D = st.D; skin = (pose[D.ubones] * D.uw[..., None, None]).sum(1)
        p = np.einsum("cij,cj->ci", skin[:, :3, :], D.upos)[D.corner]; nr = np.einsum("cij,cj->ci", skin[:, :3, :3], D.unrm)[D.corner]
        t = D.tri; t[:, 0:18:6] = (32 - p[..., 0]) * S.G.SS - 0.5; t[:, 1:18:6] = (32 + p[..., 1]) * S.G.SS - 0.5; t[:, 2:18:6] = p[..., 2]
        t[:, 3:18:6] = -nr[..., 0]; t[:, 4:18:6] = -nr[..., 1]; t[:, 5:18:6] = nr[..., 2]
        D.e.call("raster", t, len(t), 64, S.G.SS, D.out)
        return dict(D.shade(meta["midHeight"]), lying=False)
    return draw

def which(rgb, family):
    """the family colour nearest each pixel, and how far off it is."""
    off = (((rgb[:, None] - np.array(family, float)[None]) ** 2) @ S.LUMA)
    return off.argmin(1), np.sqrt(off.min(1))

class Colouring:
    def __init__(self, poses=True):
        self.g = A.Art(); st = self.st = self.g.st
        if poses and (A.OUT / "poses.json").exists():                      # limbs lined up with the sprites (steve_pose.py)
            st.nudges.update({n: np.array(v) for n, v in json.loads((A.OUT / "poses.json").read_text()).items()})
        st.levels = self.levels                                            # skin follows the shade limits like everything else
        chosen = json.loads((A.OUT / "scores.json").read_text())["chosen"]
        rows, self.mat = self.g.make(chosen); t = rows.reshape(-1, 3, 17); self.rows = rows
        st.D.body({}, (self.g.skel, t[..., :3], t[..., 3:6], t[..., 8:12], t[..., 12:16], self.mat.astype(float), np.zeros(len(t))))
        self.lying = {k: st.buffers(self.mat, lambda k=k: st.D.draw(st.frames[k], st.nudges[st.frames[k]])) for k in P.TRAIN_K + P.TEST_K}
        self.up = [st.buffers(self.mat, standing(st, c, f)) for c, fs in (("idle", (0, 3, 6)), ("walk", (0, 2, 4, 6, 8, 10, 12, 14))) for f in fs]
        self.walk = []
        for name, frames in (("player_unarmed_idle", range(8)), ("player_unarmed_walk", range(12))):
            for f in frames:
                try: s = S.sprite(name, f)
                except Exception: continue
                h, w = s.shape[:2]; full = np.zeros((64, 64, 4), np.uint8); full[32 - h // 2:32 - h // 2 + h, 32 - w // 2:32 - w // 2 + w] = s
                self.walk.append(full)

    def levels(self, d, cuts):
        level = (d["light"][..., None] >= cuts[d["m"]]).sum(-1)
        level = np.where(d["crease"], np.maximum(level - int(self.st.meta["drop"]), 0), level)
        return np.where(d["under"], np.maximum(level - 2, 0), level)

    # ---------- what the sprites show ----------
    def target_lying(self, m, keys):
        """shade counts of this surface in the death frames. Skin and boots are told by their colour alone."""
        family = FAMILY[m]; got = []
        for k in keys:
            r = self.st.D.refs[self.st.frames[k]]; use = r["on"] & ~r["edge"] & ~r["ignore"]
            if m not in (SKIN, BOOT): use &= self.lying[k]["on"] & (self.lying[k]["m"] == m)
            got.append(r["rgb"][use])
        rgb = np.concatenate(got); i, off = which(rgb, family)
        return np.bincount(i[off < 9], minlength=len(family)).astype(float)

    def target_standing(self, m):
        """the same from the standing and walking sprites: the head is the middle of the picture."""
        family = FAMILY[m]; yy, xx = np.mgrid[0:64, 0:64]; head = np.hypot(xx - 31.5, yy - 30.5) < 4.5; got = []
        for s in self.walk:
            use = s[..., 3] > 128
            if m == HOOD: use = use & head
            elif m not in (SKIN, BOOT): use = use & ~head
            got.append(s[use][:, :3].astype(float))
        i, off = which(np.concatenate(got), family)
        return np.bincount(i[off < 9], minlength=len(family)).astype(float)

    def closeness(self, keys, m, ramps, cuts):
        """how near this surface's pixels are to the sprite's pixel in the same place (1 is the same colour)."""
        total, n = 0.0, 0
        for k in keys:
            d = self.lying[k]; r = self.st.D.refs[self.st.frames[k]]; rgb, a = self.st.paint(d, ramps, cuts)
            use = d["on"] & (d["m"] == m) & r["on"] & a & ~r["ignore"] & (np.abs(rgb - self.st.outline).sum(-1) > 3)
            off = np.sqrt(((rgb[use] - r["rgb"][use]) ** 2) @ S.LUMA); total += np.clip(1 - off / 90, 0, 1).sum(); n += use.sum()
        return total / max(n, 1)

    def pixels(self, keys, m, ramps, cuts, target, mix=0.35, rounds=6):
        """move one shade limit at a time while it gets more pixels right without losing the mix of dark and light."""
        ds = [self.lying[k] for k in keys]; n = len(FAMILY[m])
        light = np.concatenate([d["light"][d["on"] & (d["m"] == m)] for d in ds])
        if not len(light) or not target.sum(): return
        worth = lambda: self.closeness(keys, m, ramps, cuts) - mix * self.mismatch(ds, m, ramps, cuts, target)[0]
        best = worth()
        for _ in range(rounds):
            moved = False
            for i in range(n - 1):
                low = cuts[m, i - 1] if i else 0.0; high = cuts[m, i + 1] if i < n - 2 else 9.0
                keep = cuts[m, i]
                for v in np.unique(np.quantile(light, np.linspace(0, 1, 33))):
                    v = float(v)
                    if not low <= v <= high: continue
                    cuts[m, i] = v; got = worth()
                    if got > best + 1e-6: best, keep, moved = got, v, True
                cuts[m, i] = keep
            if not moved: break

    # ---------- what he shows ----------
    def shown(self, ds, m, ramps, cuts):
        out = []
        for d in ds:
            rgb, a = self.st.paint(d, ramps, cuts)
            mine = d["on"] & (d["m"] == m) & (np.abs(rgb - self.st.outline).sum(-1) > 3)
            out.append(rgb[mine])
        return np.concatenate(out)

    def mismatch(self, ds, m, ramps, cuts, target):
        """share of pixels in the wrong shade, and brightness against the sprites'."""
        family = np.array(FAMILY[m], float); rgb = self.shown(ds, m, ramps, cuts)
        i, off = which(rgb, family); share = np.bincount(i[off < 9], minlength=len(family)) / max(len(rgb), 1)
        want = target / target.sum()
        return 0.5 * np.abs(share - want).sum() + 0.5 * (off >= 9).mean(), float((rgb @ S.LUMA).mean()), float(want @ (family @ S.LUMA))

    def tune(self, ds, m, ramps, cuts, target):
        family = FAMILY[m]; n = len(family)
        ramps[m] = [family[min(i, n - 1)] for i in range(5)]
        light = np.concatenate([d["light"][d["on"] & (d["m"] == m)] for d in ds])
        if not len(light) or not target.sum(): return []
        want = np.cumsum(target / target.sum())[:n - 1]; q = want.copy(); best = None; trail = []
        for _ in range(ROUNDS):
            limit = np.maximum.accumulate(np.quantile(light, q)); cuts[m] = 9.0; cuts[m, :n - 1] = limit
            i, _ = which(self.shown(ds, m, ramps, cuts), family)
            have = np.cumsum(np.bincount(i, minlength=n) / max(len(i), 1))[:n - 1]
            err = self.mismatch(ds, m, ramps, cuts, target)[0]; trail.append(err)
            if best is None or err < best[0]: best = (err, cuts[m].copy())
            q = np.clip(q + 0.5 * (want - have), 0, 1)
        cuts[m] = best[1]
        return trail

def main():
    c = Colouring(); st = c.st
    was = json.loads((A.OUT / "look.json").read_text())
    old_ramps = pad(np.array(was["ramps"], float)); old_down = pad(np.array(was["cutsDown"], float))
    old_up = pad(np.array(json.loads((P.OUT / "look.json").read_text())["cuts"], float))
    ramps = old_ramps.copy(); ramps[SOLE] = SOLE_RAMP
    down, up = old_down.copy(), old_up.copy(); log = {}
    train = [c.lying[k] for k in P.TRAIN_K]; test = [c.lying[k] for k in P.TEST_K]
    for m, name in NAMES.items():
        row = log[name] = {}
        for pose, ds, cuts, old, target in (("lying", train, down, old_down, c.target_lying(m, P.TRAIN_K)), ("standing", c.up, up, old_up, c.target_standing(m))):
            if target.sum() < 20: target = c.target_lying(m, P.TRAIN_K)                  # not to be seen standing: as lying
            before = c.mismatch(ds, m, old_ramps, old, target); trail = c.tune(ds, m, ramps, cuts, target); after = c.mismatch(ds, m, ramps, cuts, target)
            row[pose] = dict(before=before, after=after, rounds=len(trail), trail=[round(float(v), 3) for v in trail],
                             shades={str(f): round(float(v), 3) for f, v in zip(FAMILY[m], target / target.sum())})
            print(f"{name:18s} {pose:8s} wrong shade {before[0]:.0%} -> {after[0]:.0%}   brightness {before[1]:.0f} -> {after[1]:.0f} (sprite {after[2]:.0f})")
    ramps[EDGE] = [BLACK] * 5; ramps[CROSS] = (SLATE, SLATE, NAVY, NAVY, TEAL)        # set by eye: they have to stand out
    for cc, ds in ((down, train), (up, c.up)):
        light = np.concatenate([d["light"][d["on"] & (d["m"] == CROSS)] for d in ds])
        cc[CROSS] = np.quantile(light, (0.2, 0.45, 0.75, 0.93)) if len(light) else cc[GEAR]
    focus = [c.lying[k] for k in FOCUS]; rest = [k for k in P.TRAIN_K + P.TEST_K if k not in FOCUS]
    def near(keys, cc): return round(float(np.mean([st.D.measure(st.frames[k], *st.paint(c.lying[k], ramps, cc), None)["pixel"] for k in keys])) * 100, 2)
    log["focus"] = dict(before=[near(FOCUS, down), near(rest, down)])
    for m in NAMES: c.pixels(FOCUS, m, ramps, down, c.target_lying(m, FOCUS))
    log["focus"]["after"] = [near(FOCUS, down), near(rest, down)]
    print("poses 1, 4, 8 and the others, before and after training on the three:", log["focus"])
    for m in (SKIN, BOOT):
        row = log[NAMES[m]]["held back"] = dict(before=c.mismatch(test, m, old_ramps, old_down, c.target_lying(m, P.TEST_K)), after=c.mismatch(test, m, ramps, down, c.target_lying(m, P.TEST_K)))
    cuts_old = old_down; cuts_new = down; scores = {}
    for label, rr, cc in (("before", old_ramps, cuts_old), ("after", ramps, cuts_new)):
        scores[label] = [round(float(np.mean([st.D.measure(st.frames[k], *st.paint(c.lying[k], rr, cc), None)["pixel"] for k in keys])) * 100, 2) for keys in (P.TRAIN_K, P.TEST_K)]
    print("per-pixel score fitted / held back:", scores)
    (A.OUT / "colour.json").write_text(json.dumps(dict(ramps=ramps.tolist(), cuts=up.tolist(), cutsDown=down.tolist(), log=log, scores=scores)))

if __name__ == "__main__":
    main()
