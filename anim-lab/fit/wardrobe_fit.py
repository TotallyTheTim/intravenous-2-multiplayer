"""Dress the one body as each character and match it against that character's own sprites, round by round.

round 0  every item as first built, shade limits as the mod has them            ("before")
round 1  each item's shape chosen among its variants, once for all its wearers
round 2  shade limits per surface: the same share of dark and light as the sprites (lying)
round 3  limits moved pixel by pixel where that gets more pixels right without losing the mix
then the standing limits from the walking/idle sprites. Deaths 5 and 6 (4 for civilians) are never looked at.

    python fit/wardrobe_fit.py [character ...]      writes out/wardrobe/fit/results.json"""
import json, sys, pathlib, time
import numpy as np
sys.dont_write_bytecode = True
sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent))
import score as S, steve_art as A, steve_colour as C
import wardrobe_lib as L, wardrobe_chars as W
from PIL import Image

LAB = S.LAB; OUT = LAB / "out" / "wardrobe" / "fit"
NSLOT = len(L.SLOT)

def animations():
    cat = json.loads((LAB / "out" / "catalog.json").read_text())
    return {a: (s, f) for s, d in cat.items() for a, f in d.items()}
ANIM = animations()
_sheets = {}
def frame(name, i=-1):
    s, f = ANIM[name]
    if s not in _sheets: _sheets[s] = Image.open(LAB / "raw" / f"textures__spritesheets__{s}.png").convert("RGBA")
    x, y, w, h = f[sorted(f, key=int)[i]]
    return np.array(_sheets[s].crop((x, y, x + w, y + h)))

def own_colours(cid, ramps):
    """every ramp colour moved to the nearest colour that occurs in this character's own sprites."""
    have = set()
    for name, (_, frames) in ANIM.items():
        if name.startswith(cid + "_"):
            for i in range(len(frames)):
                px = frame(name, i).reshape(-1, 4)
                have.update(map(tuple, px[px[:, 3] > 200][:, :3].tolist()))
    def near(h):
        rgb = tuple(bytes.fromhex(h))
        return "%02x%02x%02x" % min(have, key=lambda c: (sum((a - b) ** 2 for a, b in zip(c, rgb)), c))
    return {slot: list(dict.fromkeys(near(h) for h in v)) for slot, v in ramps.items()}

def place(sprite, dx=0, dy=0, size=64):
    """the sprite centred on a size x size picture, shifted."""
    big = np.zeros((size * 3, size * 3, 4), np.uint8); h, w = sprite.shape[:2]
    y, x = size + size // 2 - h // 2 + dy, size + size // 2 - w // 2 + dx
    big[y:y + h, x:x + w] = sprite
    return big[size:2 * size, size:2 * size]

def largest_piece(on):
    """the body without what lies loose beside it (a knocked-off hat, drops of blood)."""
    left = set(zip(*np.nonzero(on))); best = []
    while left:
        stack = [left.pop()]; got = []
        while stack:
            y, x = stack.pop(); got.append((y, x))
            for n in ((y + 1, x), (y - 1, x), (y, x + 1), (y, x - 1), (y + 1, x + 1), (y - 1, x - 1), (y + 1, x - 1), (y - 1, x + 1)):
                if n in left: left.remove(n); stack.append(n)
        if len(got) > len(best): best = got
    out = np.zeros_like(on)
    for p in best: out[p] = True
    return out

def blood_like(full):
    r, g, b = (full[..., i].astype(int) for i in range(3))
    return (full[..., 3] > 200) & (r > 55) & (g < 40) & (b < 50) & (r > 2 * g)

def align(sprite, onto):
    """the shift that lays the sprite's body best over the mask `onto`."""
    best, at = -1, (0, 0)
    for dy in range(-16, 17):
        for dx in range(-8, 9):
            on = place(sprite, dx, dy)[..., 3] > 200
            v = (on & onto).sum() / max((on | onto).sum(), 1)
            if v > best: best, at = v, (dx, dy)
    return at

class Studio:
    def __init__(self):
        self.g = A.Art(); st = self.st = self.g.st; self.D = st.D; self.base = self.g.base_rows
        poses = A.OUT / "poses.json"
        if poses.exists(): st.nudges.update({n: np.array(v) for n, v in json.loads(poses.read_text()).items()})
        S.BASE["goon"]["bias"] = np.zeros(NSLOT)
        st.levels = self.levels
        self.player = {k: st.D.refs[st.frames[k]] for k in range(1, 9)}
        self.outline = st.outline
        self.blood = {}
        for k in range(1, 9):                                   # blood lies in the same places on every goon: read it off bandit1
            sp = frame(f"bandit1_death_{k}"); full = place(sp, *align(sp, self.player[k]["on"]))
            self.blood[k] = blood_like(full)
        self.meshes = {}

    # ---------- the game's side ----------
    def character(self, cid):
        look = W.look(cid)
        look["ramps"] = own_colours(cid, look["ramps"])
        look["deaths"] = [k for k in range(1, 9) if f"{cid}_death_{k}" in ANIM]
        civ = cid in W.CIVILIANS
        look["held"] = [4] if civ else [5, 6]
        look["fitted"] = [k for k in look["deaths"] if k not in look["held"]]
        refs = {}
        for k in look["deaths"]:
            sp = frame(f"{cid}_death_{k}"); at = align(sp, self.player[k]["on"]); full = place(sp, *at)
            on = largest_piece(full[..., 3] > 200)
            refs[k] = dict(self.player[k], on=on, rgb=full[..., :3].astype(float), edge=S.boundary(on), ignore=self.blood[k] & on, shift=at)
        look["refs"] = refs
        walk = []
        for name, i in ((f"{cid}_unarmed_idle", 0), (f"{cid}_unarmed_walk", 0), (f"{cid}_unarmed_walk", 4), (f"{cid}_unarmed_walk", 8), (f"{cid}_unarmed_walk", 12)):
            if name in ANIM: walk.append(place(frame(name, i)))
        look["walk"] = walk
        return look

    # ---------- our side ----------
    def mesh(self, look, options, hat=True):
        items = [(i, dict(options.get(i, {}), **(dict(back=True) if "backwards" in c else {}))) for i, c in look["items"] if hat or i not in L.HEADGEAR]
        if "dress_shirt" in dict(items):                       # the shirt shows exactly where the jacket is open
            suit = options.get("suit_jacket", {})
            items = [(i, dict(o, **{k: v for k, v in suit.items() if k.startswith("v_")})) if i in ("dress_shirt", "tie") else (i, o) for i, o in items]
        return L.dress(self.base, items, options.get("body", {}).get("build", 0.0))

    def use(self, rows, mat):
        t = rows.reshape(-1, 3, 17); self.mat = mat
        self.D.body({}, (self.g.skel, t[..., :3], t[..., 3:6], t[..., 8:12], t[..., 12:16], mat.astype(float), np.zeros(len(t))))

    def levels(self, d, cuts):
        level = (d["light"][..., None] >= cuts[d["m"]]).sum(-1)
        return np.where(d["crease"], np.maximum(level - int(self.st.meta["drop"]), 0), level)

    def buffers(self, draw):
        d = self.st.buffers(self.mat.astype(float), draw); d["under"] = np.zeros_like(d["on"])
        return d

    def lying(self, k):
        name = self.st.frames[k]
        return self.buffers(lambda: self.D.draw(name, self.st.nudges[name]))

    STANDING = (("idle", 0), ("walk", 0), ("walk", 4), ("walk", 8), ("walk", 12))
    def standing(self, clip, f): return self.buffers(C.standing(self.st, clip, f))

    def draw_all(self, look, options, keys=None, standing=False):
        """buffers per death frame; frames where the hat is off are drawn without it."""
        keys = keys or look["deaths"]; out = {}; up = []
        for hat in (True, False):
            mine = [k for k in keys if (k not in look["knocked"]) == hat]
            if not mine and not (hat and standing): continue
            self.use(*self.mesh(look, options, hat))
            for k in mine: out[k] = self.lying(k)
            if hat and standing: up = [self.standing(c, f) for c, f in self.STANDING]
        return (out, up) if standing else out

    # ---------- colour ----------
    def families(self, look):
        fam = {}
        for slot, hexes in look["ramps"].items():
            cols = sorted({tuple(int(h[i:i + 2], 16) for i in (0, 2, 4)) for h in hexes}, key=lambda c: np.dot(c, S.LUMA))
            if len(cols) > 5: cols = [cols[int(round(i))] for i in np.linspace(0, len(cols) - 1, 5)]
            fam[L.SLOT.index(slot)] = np.array(cols, float)
        for m in range(NSLOT):
            if m not in fam: fam[m] = fam.get(L.DARK)
        return fam

    def palette(self, fam):
        ramps = np.zeros((NSLOT, 5, 3))
        for m, f in fam.items(): ramps[m] = [f[min(i, len(f) - 1)] for i in range(5)]
        cuts = np.tile(np.array(self.st.meta["cuts"], float)[:4], (NSLOT, 1))
        for m, f in fam.items(): cuts[m, len(f) - 1:] = 9.0
        return ramps, cuts

    def paint(self, d, ramps, cuts): return self.st.paint(d, ramps, cuts)

    def targets(self, pairs, fam):
        """per slot, how many sprite pixels of each of its shades lie where our model has that surface."""
        got = {m: np.zeros(len(fam[m])) for m in fam}
        for d, rgb, use in pairs:
            for m in np.unique(d["m"][d["on"] & use]):
                px = rgb[d["on"] & use & (d["m"] == m)]
                off = ((px[:, None] - fam[m][None]) ** 2) @ S.LUMA
                i = off.argmin(1); got[m] += np.bincount(i[off.min(1) < 14 ** 2], minlength=len(fam[m]))
        return got

    def lying_targets(self, look, ds, fam):
        return self.targets([(ds[k], look["refs"][k]["rgb"], look["refs"][k]["on"] & ~look["refs"][k]["edge"] & ~look["refs"][k]["ignore"]
                              & (look["refs"][k]["rgb"].max(-1) > 14)) for k in look["fitted"]], fam)

    def standing_targets(self, look, up, fam):
        pairs = []
        for d, s in zip(up, look["walk"]):
            rgb = s[..., :3].astype(float); on = s[..., 3] > 200
            pairs.append((d, rgb, on & ~S.boundary(on) & (rgb.max(-1) > 14)))
        return self.targets(pairs, fam)

    def shown(self, ds, m, ramps, cuts):
        out = []
        for d in ds:
            rgb, a = self.paint(d, ramps, cuts)
            out.append(rgb[d["on"] & (d["m"] == m) & (np.abs(rgb - self.outline).sum(-1) > 3)])
        return np.concatenate(out)

    def mismatch(self, ds, m, ramps, cuts, fam, target):
        """share of this surface's pixels that are in the wrong shade (0 = the sprites' mix of dark and light)."""
        rgb = self.shown(ds, m, ramps, cuts)
        if not len(rgb) or not target.sum(): return 0.0
        i = (((rgb[:, None] - fam[None]) ** 2) @ S.LUMA).argmin(1)
        return float(0.5 * np.abs(np.bincount(i, minlength=len(fam)) / len(i) - target / target.sum()).sum())

    def tune(self, ds, fam, targets, cuts, ramps, rounds=30, slots=None):
        for m in (slots if slots is not None else list(targets)):
            n = len(fam[m]); target = targets[m]
            light = np.concatenate([d["light"][d["on"] & (d["m"] == m)] for d in ds])
            if n < 2 or not len(light) or target.sum() < 6: continue
            want = np.cumsum(target / target.sum())[:n - 1]; q = want.copy(); best = None
            for _ in range(rounds):
                cuts[m] = 9.0; cuts[m, :n - 1] = np.maximum.accumulate(np.quantile(light, q))
                rgb = self.shown(ds, m, ramps, cuts)
                if not len(rgb): break
                i = (((rgb[:, None] - fam[m][None]) ** 2) @ S.LUMA).argmin(1)
                have = np.cumsum(np.bincount(i, minlength=n) / len(i))[:n - 1]
                err = self.mismatch(ds, m, ramps, cuts, fam[m], target)
                if best is None or err < best[0]: best = (err, cuts[m].copy())
                q = np.clip(q + 0.5 * (want - have), 0, 1)
            if best: cuts[m] = best[1]

    def refine(self, look, ds, fam, targets, cuts, ramps, mix=0.35, passes=3):
        """one limit at a time, while more pixels come out the right colour and the mix stays."""
        keys = look["fitted"]
        def closeness(m):
            total, n = 0.0, 0
            for k in keys:
                d, r = ds[k], look["refs"][k]; rgb, a = self.paint(d, ramps, cuts)
                use = d["on"] & (d["m"] == m) & r["on"] & a & ~r["ignore"] & (np.abs(rgb - self.outline).sum(-1) > 3)
                off = np.sqrt(((rgb[use] - r["rgb"][use]) ** 2) @ S.LUMA); total += np.clip(1 - off / 90, 0, 1).sum(); n += use.sum()
            return total / max(n, 1)
        group = [ds[k] for k in keys]
        for m, target in targets.items():
            n = len(fam[m])
            light = np.concatenate([d["light"][d["on"] & (d["m"] == m)] for d in group])
            if n < 2 or not len(light) or target.sum() < 6: continue
            worth = lambda: closeness(m) - mix * self.mismatch(group, m, ramps, cuts, fam[m], target)
            best = worth()
            for _ in range(passes):
                moved = False
                for i in range(n - 1):
                    low = cuts[m, i - 1] if i else -9.0; high = cuts[m, i + 1] if i < n - 2 else 9.0
                    keep = cuts[m, i]
                    for v in np.unique(np.quantile(light, np.linspace(0, 1, 17))):
                        if not low <= v <= high: continue
                        cuts[m, i] = v; got = worth()
                        if got > best + 1e-6: best, keep, moved = got, float(v), True
                    cuts[m, i] = keep
                if not moved: break

    # ---------- scoring ----------
    def score(self, look, ds, ramps, cuts, keys):
        out = []
        for k in keys:
            name = self.st.frames[k]; mine = self.D.refs[name]; self.D.refs[name] = look["refs"][k]
            out.append(self.D.measure(name, *self.paint(ds[k], ramps, cuts), None)["pixel"])
            self.D.refs[name] = mine
        return 100 * float(np.mean(out))

    def wrong_share(self, look, ds, fam, targets, cuts, ramps, keys):
        """pixel-weighted share in the wrong shade, over all surfaces."""
        total, n = 0.0, 0
        for m, t in targets.items():
            if t.sum() < 6: continue
            total += self.mismatch([ds[k] for k in keys], m, ramps, cuts, fam[m], t) * t.sum(); n += t.sum()
        return float(total / max(n, 1))

    def quick(self, look, options):
        """score of one shape choice, colours roughly tuned, on the fitted frames."""
        ds = self.draw_all(look, options, look["fitted"]); fam = self.families(look); ramps, cuts = self.palette(fam)
        self.tune([ds[k] for k in look["fitted"]], fam, self.lying_targets(look, ds, fam), cuts, ramps, rounds=5)
        return self.score(look, ds, ramps, cuts, look["fitted"])

# the shapes each item may take; the first is what it starts as. Gear stays tight to the body in all of them.
def opts(*rows): return [dict(r) for r in rows]
VARIANTS = {
    "shirt_open": opts({}, dict(gap=0.6, top_gap=1.8), dict(gap=1.6, top_gap=3.4), dict(sleeve=5.0), dict(sleeve=7.5), dict(thick=0.5)),
    "tshirt": opts({}, dict(sleeve=5.0), dict(sleeve=7.5), dict(thick=0.45)),
    "uniform_shirt": opts({}, dict(sleeve=5.5), dict(sleeve=8.0)),
    "body": opts({}, dict(build=0.3), dict(build=0.6), dict(build=0.9)),
    "trousers": opts({}, dict(thick=0.45), dict(thick=0.8), dict(thick=0.1)), "jeans": opts({}, dict(thick=0.45), dict(thick=0.8)), "suit_trousers": opts({}, dict(thick=0.45), dict(thick=0.8)),
    "combat_trousers": opts({}, dict(thick=0.6), dict(thick=0.9), dict(pockets=False)), "shorts": opts({}, dict(to=15.5), dict(to=19.5), dict(to=15.5, thick=0.7)),
    "apron": opts({}, dict(wide=6.2), dict(wide=4.2), dict(low=15.0), dict(low=21.0)), "tank_top": opts({}, dict(strap=3.6), dict(thick=0.5)),
    "casual_jacket": opts({}),
    "boots": opts({}, dict(top_at=5.5), dict(top_at=9.0), dict(width=1.02, length=1.08), dict(width=0.82, length=1.25)),
    "dress_shoes": opts({}, dict(width=0.95, length=1.12), dict(top_at=6.0)), "sneakers": opts({}, dict(width=0.88, length=1.2), dict(top_at=6.5)),
    "hair_short": opts({}, dict(thick=0.6), dict(front=48.4), dict(front=50.0)), "hair_crop": opts({}, dict(thick=0.35), dict(front=48.8)),
    "cap_brim": opts({}, dict(brim=1.4), dict(brim=3.0), dict(front=47.8), dict(thick=0.7)),
    "hair_ginger": opts({}, dict(front=47.8), dict(bob=1.2), dict(thick=0.7)),
    "biker_jacket": opts({}, dict(pad=4.8), dict(pad=2.8), dict(stripe=1.6), dict(stripe=0.6), dict(thick=0.7)),
    "suit_jacket": opts({}, dict(v_low=33.5), dict(v_low=37.0), dict(v_wide=3.4), dict(thick=0.65)),
    "field_shirt": opts({}, dict(sleeve=6.0), dict(sleeve=8.5)), "sleeve_cuffs": opts({}, dict(at=6.2), dict(at=8.2), dict(wide=2.8)),
    "plate_carrier": opts({}, dict(half=4.6), dict(half=6.2), dict(thick=0.55), dict(pouch=False)),
    "gloves": opts({}, dict(cuff=10.0), dict(cuff=13.5)),
    "hood_collar": opts({}, dict(reach=3.8, wide=2.0), dict(reach=5.2, wide=3.0), dict(thick=1.5)),
    "badge": opts({}, dict(size=0.8), dict(size=1.4)), "balaclava": opts({}, dict(slit=0.55), dict(slit=0.95)),
    "track_jacket": opts({}, dict(stripe=1.0), dict(stripe=0.35)),
}

def choose_shapes(studio, looks):
    """item by item, the variant that does best over everyone who wears it."""
    options, log = {}, {}
    for name, variants in VARIANTS.items():
        wearers = [l for l in looks.values() if name == "body" or name in dict(l["items"])]
        if not wearers: continue
        got = []
        for v in variants:
            got.append(float(np.mean([studio.quick(l, dict(options, **{name: v})) for l in wearers])))
        best = int(np.argmax(got))
        if got[best] < got[0] + 0.05: best = 0                                     # no real gain: keep the first build
        options[name] = variants[best]
        log[name] = dict(tries=[[v, round(s, 2)] for v, s in zip(variants, got)], chosen=variants[best], wearers=[l["id"] for l in wearers])
        print(f"  {name:16s} {variants[best]}  {got[0]:.2f} -> {got[best]:.2f}", flush=True)
    return options, log

def fit_one(studio, look, options):
    out = dict(rounds=[]); fam = studio.families(look)
    ds0 = studio.draw_all(look, {}); ramps, cuts = studio.palette(fam); t0 = studio.lying_targets(look, ds0, fam)
    def note(label, ds, cuts, targets):
        out["rounds"].append(dict(round=label, fitted=studio.score(look, ds, ramps, cuts, look["fitted"]), held=studio.score(look, ds, ramps, cuts, look["held"]),
                                  wrong_shade=studio.wrong_share(look, ds, fam, targets, cuts, ramps, look["fitted"])))
    note("0 first build", ds0, cuts, t0)
    ds, up = studio.draw_all(look, options, standing=True); targets = studio.lying_targets(look, ds, fam)
    note("1 shapes", ds, cuts, targets)
    group = [ds[k] for k in look["fitted"]]
    studio.tune(group, fam, targets, cuts, ramps); note("2 dark/light share", ds, cuts, targets)
    studio.refine(look, ds, fam, targets, cuts, ramps); note("3 pixel by pixel", ds, cuts, targets)
    standing = cuts.copy(); st_targets = studio.standing_targets(look, up, fam)
    before = studio.wrong_share(look, dict(enumerate(up)), fam, st_targets, cuts, ramps, range(len(up)))
    studio.tune(up, fam, st_targets, standing, ramps)
    out["standing_wrong_shade"] = [before, studio.wrong_share(look, dict(enumerate(up)), fam, st_targets, standing, ramps, range(len(up)))]
    out["cuts"] = cuts.tolist(); out["cuts_standing"] = standing.tolist()
    out["ramps"] = ramps.tolist()
    out["surfaces"] = {L.SLOT[m]: dict(pixels=int(t.sum()), wrong_shade=round(studio.mismatch(group, m, ramps, cuts, fam[m], t), 3),
                                       shades={"%02x%02x%02x" % tuple(int(x) for x in c): round(float(s / t.sum()), 2) for c, s in zip(fam[m], t)})
                       for m, t in targets.items() if t.sum() >= 6}
    out["triangles"] = int(len(studio.mesh(look, options)[1]))
    return out

def main():
    OUT.mkdir(parents=True, exist_ok=True); start = time.time()
    studio = Studio()
    looks = {c: studio.character(c) for c in (sys.argv[1:] or W.GOONS + W.CIVILIANS)}
    print("shapes", flush=True)
    options, shape_log = choose_shapes(studio, looks)
    results = dict(options=options, shape_log=shape_log, characters={})
    for cid, look in looks.items():
        r = fit_one(studio, look, options); results["characters"][cid] = r
        a, b = r["rounds"][0], r["rounds"][-1]
        print(f"{cid:8s} fitted {a['fitted']:.1f} -> {b['fitted']:.1f}   held back {a['held']:.1f} -> {b['held']:.1f}   wrong shade {a['wrong_shade']:.0%} -> {b['wrong_shade']:.0%}"
              f"   standing {r['standing_wrong_shade'][0]:.0%} -> {r['standing_wrong_shade'][1]:.0%}", flush=True)
        (OUT / "results.json").write_text(json.dumps(results, indent=1))
    print(f"{time.time() - start:.0f} s")

if __name__ == "__main__":
    main()
