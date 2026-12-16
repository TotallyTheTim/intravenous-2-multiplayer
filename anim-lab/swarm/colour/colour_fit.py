"""Give every outfit its sprites' colours back and place them like the sprites do.
Shapes come from out/wardrobe/fit/results.json (nothing there is changed). Per surface: the colours that surface really has
in the character's death sprites (up to 5), a pattern strength chosen so that our neighbouring pixels differ as often as the
sprite's, and shade limits that give the sprites' share of each colour.  Deaths 5 and 6 (4 for civilians) are not looked at.

    python swarm/colour/colour_fit.py [character ...]     writes swarm/colour/{results.json, data/outfits/}"""
import collections, json, multiprocessing, pathlib, sys, time
import numpy as np
from PIL import Image
sys.dont_write_bytecode = True
HERE = pathlib.Path(__file__).resolve().parent; LAB = HERE.parent.parent
sys.path[:0] = [str(HERE), str(LAB / "fit"), str(LAB)]
import wardrobe_fit as F, wardrobe_lib as L, wardrobe_chars as W, score as S, body as B
import goon_preview as G
import detail as T

G.CAVITY = 1.0                       # in the mod: look.cavity = 1, the pattern itself carries the strength
RIM = 0.22                           # surfaces turned sideways are darker (look.rim in the renderer)
AMPS = (0.0, 0.5, 0.9, 1.3, 1.8)
BLACK = 0.5
NSLOT = len(L.SLOT)

def axes():
    sk = S.base_data()["skel"]
    return {q: (sk[B.B[f"UpperLeg.{q}"], :3], sk[B.B[f"LowerLeg.{q}"], :3], sk[B.B[f"LowerLeg.{q}"], 3:]) for q in "LR"}

class Outfit:
    def __init__(self, studio, cid, options):
        self.st, self.cid = studio, cid
        self.look = studio.character(cid)
        self.rows, self.mat = studio.mesh(self.look, options)
        corners = self.rows.reshape(-1, 17)[:, :3].astype(float); slot = np.repeat(self.mat, 3)
        self.base = np.zeros(len(corners))
        ax = axes()
        for name, fn in T.BY_SLOT.items():
            pick = slot == L.SLOT.index(name)
            if pick.any(): self.base[pick] = fn(corners[pick], ax)

    def corner_detail(self, amp):
        return np.clip(self.base * amp[np.repeat(self.mat, 3)], -0.5, 0.5)

    def draw(self, amp, rim, standing=False):
        st = self.st; st.use(self.rows, self.mat)
        st.D.tri[:, 20] = self.corner_detail(amp).reshape(-1, 3).mean(1)
        def rimmed(d):
            d["light"] = d["light"] - rim * (1 - np.clip(st.D.out[..., 6], 0, 1))
            return d
        ds = {k: rimmed(st.lying(k)) for k in self.look["deaths"]}
        up = [rimmed(st.standing(c, f)) for c, f in st.STANDING] if standing else []
        return ds, up

    # ---------- the sprites' side ----------
    def usable(self, k, d, m):
        r = self.look["refs"][k]
        return d["on"] & (d["m"] == m) & r["on"] & ~r["edge"] & ~r["ignore"]

    def colours(self, ds, old):
        """per surface: the colours the sprites have there, most used first, not those another surface owns."""
        owner = collections.defaultdict(set)
        for m, f in old.items():
            for c in f: owner[tuple(int(v) for v in c)].add(m)
        fam = dict(old)
        for m in sorted({int(v) for v in np.unique(self.mat)}):
            name = L.SLOT[m]
            if name in ("skin", "dark", "trim", "accent", "sole"): continue
            got = collections.Counter()
            for k in self.look["fitted"]:
                px = self.look["refs"][k]["rgb"][self.usable(k, ds[k], m)]
                got.update(map(tuple, px.astype(int).tolist()))
            n = sum(got.values())
            if n < 40: continue
            mine = {c for c, o in owner.items() if m in o}
            keep = []
            for c, v in got.most_common():
                if v < max(0.035 * n, 6) or len(keep) == 5: break
                if owner.get(c) and m not in owner[c] and c != (0, 0, 0) and c != (30, 25, 33) and v < 0.1 * n: continue   # a neighbour's, unless common
                if c[0] > 60 and c[1] < 30 and c[0] > 2.2 * c[1] and c not in mine: continue          # blood
                if any(sum((a - b) ** 2 for a, b in zip(c, o)) < 60 for o in keep): continue          # the same colour twice
                keep.append(c)
            if len(keep) >= 2: fam[m] = np.array(sorted(keep, key=lambda c: np.dot(c, S.LUMA)), float)
        return fam

    def targets(self, pairs, fam):
        got = {m: np.zeros(len(fam[m])) for m in fam}
        for d, rgb, use in pairs:
            for m in np.unique(d["m"][d["on"] & use]):
                px = rgb[d["on"] & use & (d["m"] == m)]
                off = ((px[:, None] - fam[m][None]) ** 2) @ S.LUMA
                i = off.argmin(1); got[m] += np.bincount(i[off.min(1) < 14 ** 2], minlength=len(fam[m]))
        for m, f in fam.items():
            if f[0].max() == 0: got[m][0] *= BLACK       # much of the sprites' black is drawn line, not cloth
        return got

    def lying_targets(self, ds, fam):
        return self.targets([(ds[k], self.look["refs"][k]["rgb"], self.usable(k, ds[k], ds[k]["m"])) for k in self.look["fitted"]], fam)

    def standing_targets(self, up, fam):
        pairs = []
        for d, s in zip(up, self.look["walk"]):
            rgb = s[..., :3].astype(float); on = s[..., 3] > 200
            pairs.append((d, rgb, on & ~S.boundary(on)))
        return self.targets(pairs, fam)

    # ---------- how splotchy ----------
    def texture(self, pictures, m, fam):
        """(share of neighbouring pixel pairs with the same colour, largest one-colour patch as share of the surface)."""
        same = pairs = 0; patch = total = 0
        for rgb, use in pictures:
            if use.sum() < 2: continue
            q = np.where(use, (((rgb[..., None, :] - fam[m]) ** 2) @ S.LUMA).argmin(-1), -1)
            for a, b in ((q[:, 1:], q[:, :-1]), (q[1:], q[:-1])):
                both = (a >= 0) & (b >= 0); pairs += both.sum(); same += (a[both] == b[both]).sum()
            big = 0
            for v in range(len(fam[m])):
                if (q == v).any(): big = max(big, int(F.largest_piece(q == v).sum()))
            patch += big; total += use.sum()
        return (same / max(pairs, 1), patch / max(total, 1))

    def sprite_texture(self, ds, m, fam):
        return self.texture([(self.look["refs"][k]["rgb"], self.usable(k, ds[k], m)) for k in ds], m, fam)

    def our_texture(self, ds, m, fam, ramps, cuts):
        return self.texture([(self.st.paint(ds[k], ramps, cuts)[0], self.usable(k, ds[k], m)) for k in ds], m, fam)

def surfaces(o, ds, fam, targets, ramps, cuts, keys):
    out = {}
    for m, t in targets.items():
        if t.sum() < 40: continue
        sub = {k: ds[k] for k in keys}
        a, b = o.sprite_texture(sub, m, fam), o.our_texture(sub, m, fam, ramps, cuts)
        out[L.SLOT[m]] = dict(colours=["%02x%02x%02x" % tuple(int(x) for x in c) for c in fam[m]],
                              game_same=round(float(a[0]), 3), game_patch=round(float(a[1]), 3), same=round(float(b[0]), 3), patch=round(float(b[1]), 3))
    return out

def fit_one(studio, cid, options, old):
    o = Outfit(studio, cid, options); look = o.look; fit, held = look["fitted"], look["held"]
    old_fam = studio.families(look)
    flat = np.zeros(NSLOT)
    ds0, _ = o.draw(flat, 0.0)
    old_ramps, old_cuts = np.array(old["ramps"], float), np.array(old["cuts"], float)
    fam = o.colours(ds0, old_fam)
    ramps, cuts0 = studio.palette(fam)
    tries = []
    for amp in AMPS:
        ds, _ = o.draw(np.full(NSLOT, amp), RIM)
        targets = o.lying_targets(ds, fam); cuts = cuts0.copy()
        studio.tune([ds[k] for k in fit], fam, targets, cuts, ramps)
        cost = {}
        for m, t in targets.items():
            if t.sum() < 40: continue
            sub = {k: ds[k] for k in fit}
            a, b = o.sprite_texture(sub, m, fam), o.our_texture(sub, m, fam, ramps, cuts)
            cost[m] = abs(a[0] - b[0]) + abs(a[1] - b[1]) + 0.3 * studio.mismatch([ds[k] for k in fit], m, ramps, cuts, fam[m], t)
        tries.append(cost)
    amp = np.full(NSLOT, 0.9)
    for m in tries[0]: amp[m] = AMPS[int(np.argmin([c.get(m, 9) for c in tries]))]
    for name in ("skin", "dark", "trim", "sole"): amp[L.SLOT.index(name)] = 0
    ds, up = o.draw(amp, RIM, standing=True)
    targets = o.lying_targets(ds, fam); cuts = cuts0.copy()
    group = [ds[k] for k in fit]
    studio.tune(group, fam, targets, cuts, ramps)
    standing = cuts.copy(); studio.tune(up, fam, o.standing_targets(up, fam), standing, ramps)

    out = dict(ramps=ramps.tolist(), cuts=cuts.tolist(), cuts_standing=standing.tolist(), amp=amp.tolist(), rim=RIM)
    out["score"] = dict(before=[studio.score(look, ds0, old_ramps, old_cuts, k) for k in (fit, held)],
                        after=[studio.score(look, ds, ramps, cuts, k) for k in (fit, held)])
    keys = fit + held
    out["before"] = surfaces(o, ds0, fam, targets, old_ramps, old_cuts, keys)
    out["after"] = surfaces(o, ds, fam, targets, ramps, cuts, keys)
    return o, out, (ds0, ds, up)

def install(results, outfits):
    """the same files as fit/wardrobe_install.py, with the pattern in the second texture coordinate."""
    data = HERE / "data" / "outfits"; data.mkdir(parents=True, exist_ok=True)
    cell = 16
    swatch = np.zeros((256, cell * NSLOT, 3), np.uint8)
    swatch[..., 0] = np.repeat(np.arange(NSLOT), cell)[None]; swatch[..., 1] = (255 - np.arange(256))[:, None]
    Image.fromarray(swatch, "RGB").save(data / "matid.png")
    def lua(v):
        if isinstance(v, list): return "{" + ",".join(lua(x) for x in v) + "}"
        return repr(round(float(v), 5))
    entries = []
    for cid, o in outfits.items():
        r = results[cid]
        rows = o.rows.reshape(-1, 3, 17).astype(float).copy(); mat = o.mat.astype(int)
        bones, w = rows[:, :, 8:12], rows[:, :, 12:16]
        rows[:, :, 16] = bones[np.arange(len(rows)), 0, w[:, 0].argmax(-1)][:, None]
        rows[:, :, 6] = (mat[:, None] + 0.5) / NSLOT
        rows[:, :, 7] = o.corner_detail(np.array(r["amp"])).reshape(-1, 3) + 0.5
        assert np.isfinite(rows).all() and bones.max() < 19
        uniq, idx = np.unique(rows.reshape(-1, 17).astype(np.float32), axis=0, return_inverse=True)
        uniq.tofile(data / f"{cid}.bin"); idx.ravel().astype(np.uint32).tofile(data / f"{cid}.idx")
        entries.append(f"\t\t{cid} = {{ramps = {lua(np.floor(np.array(r['ramps'])).tolist())},\n\t\t\tcuts = {lua(r['cuts_standing'])},\n"
                       f"\t\t\tcutsDown = {lua(r['cuts'])},\n\t\t\tcavity = 1, rim = {r['rim']}}},\n")
    names = "{" + ",".join(json.dumps(s) for s in L.SLOT) + "}"
    (data / "outfits.lua").write_text(f"return {{\n\tnames = {names},\n\tlooks = {{\n" + "".join(entries) + "\t},\n}\n", encoding="utf-8")

_studio = None
def work(cid):
    global _studio
    old = json.loads((LAB / "out" / "wardrobe" / "fit" / "results.json").read_text())
    _studio = _studio or F.Studio()
    o, r, _ = fit_one(_studio, cid, old["options"], old["characters"][cid])
    a, b = r["before"].get("legs"), r["after"].get("legs")
    legs = f"legs same {a['same']:.2f}->{b['same']:.2f} (game {b['game_same']:.2f}) patch {a['patch']:.2f}->{b['patch']:.2f} (game {b['game_patch']:.2f}) {len(b['colours'])} colours" if b else ""
    s = r["score"]
    print(f"{cid:8s} score {s['before'][0]:.1f}/{s['before'][1]:.1f} -> {s['after'][0]:.1f}/{s['after'][1]:.1f}  {legs}", flush=True)
    o.st = o.look = None                                   # only the mesh and its pattern go back
    return cid, r, o

def main():
    start = time.time()
    with multiprocessing.Pool(8) as pool: done = pool.map(work, sys.argv[1:] or W.GOONS + W.CIVILIANS, chunksize=1)
    results = {c: r for c, r, _ in done}
    (HERE / "results.json").write_text(json.dumps(results, indent=1))
    install(results, {c: o for c, _, o in done})
    print(f"{time.time() - start:.0f} s")

if __name__ == "__main__":
    main()
