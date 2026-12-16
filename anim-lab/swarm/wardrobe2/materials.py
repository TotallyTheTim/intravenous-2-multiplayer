"""Material fit: per outfit and surface the colours (ramp), shade limits and pattern strength, plus the outfit's rim,
against the sprites in the fitted death poses and the top view (blood masked). See README.md.
    python -u -B materials.py [outfit ...]      writes materials/<id>.json"""
import sys, json, itertools, multiprocessing, time
import numpy as np
import harness as H, fast as F
L, P, S, G = H.L, H.P, H.S, H.G

AMPS = (0.0, 0.5, 0.9, 1.3, 1.8)
RIMS = (0.0, 0.11, 0.22, 0.35)
TOPW = 3                      # the top view's pixels count this many times
W_HIST, W_TEX = 22.0, 7.0     # what a wrong mix of colours / a wrong splotchiness costs, in score points
KEEP = ("skin", "sole", "hood", "accent_hood")       # surfaces left as they are
WEARERS = ("gideon", "merc", "bandit4")
OUT = H.HERE / "materials"
CAV = G.CAVITY

class Views:
    """everything about each view that does not depend on the materials."""
    def __init__(self, lab, cid, ch=None):
        self.lab, self.cid = lab, cid
        if cid in WEARERS: lab.colour[cid]["amp"][15] = lab.colour[cid]["amp"][13] = 1.0      # the hood's painted shading
        amp = lab.colour[cid]["amp"]; lab.colour[cid]["amp"] = [1.0] * 16        # relief = the bare pattern
        try: self.o = lab.outfit(cid, ch or {})
        finally: lab.colour[cid]["amp"] = amp
        for tag in ("full", "bare"):
            m = self.o[tag]
            m["base_relief"] = m["relief"].copy(); m["relief"] = m["relief"] * np.array(amp)[m["mat"].astype(int)]
        self.look = lab.look_of(cid, {**hood_look(cid), **(ch or {})})
        self.keys = list(lab.data["refs"][cid]) + [("idle", 0)]
        sprites = dict(lab.sprite_top(cid)); self.v = {}
        lab.shift.setdefault((cid, ("idle", 0)), lab.line_up(cid, ("idle", 0), sprites[("idle", 0)]))
        for k in self.keys:
            mats, mid = lab.pose[k]; top = isinstance(k, tuple)
            if top:
                o = self.o["full"]; sp = np.roll(sprites[k], lab.shift[cid, k], (0, 1))
                srgb, son, ig = sp[..., :3].astype(float), sp[..., 3] > 200, np.zeros(sp.shape[:2], bool)
            else:
                ref = lab.data["refs"][cid][k]; o = self.o["bare" if ref["knocked"] else "full"]
                srgb, son, ig = ref["rgb"], ref["on"], ref["ignore"]
            # once with the pattern at 1 (kept apart from the light), everything else is as evaluate() draws it
            d = P.render(dict(o, relief=o["base_relief"]), mats, mid, 4)
            relief = P.D.out[..., 7].copy()
            self.v[k] = dict(m=d["m"].copy(), on=d["on"].copy(), crease=d["crease"].copy(), frac=d["frac"].copy(), top=top,
                             base=d["light"] - CAV * relief, relief=relief, side=1 - np.clip(P.D.out[..., 6], 0, 1),
                             srgb=srgb, son=son, ig=ig, sedge=son & ~(son & np.roll(son, 1, 0) & np.roll(son, -1, 0) & np.roll(son, 1, 1) & np.roll(son, -1, 1)))
        self.drop = int(P.D.meta["drop"]); self.outline = np.array(P.D.meta["outline"], float); self.rimhalf = P.D.meta["rimHalf"]

    # ---------- the whole picture, as fit_poses.picture does ----------
    def paint(self, v, mat):
        m, on = v["m"], v["on"]; mm = np.clip(m, 0, 15)
        light = v["base"] + CAV * mat["amp"][mm] * v["relief"] - mat["rim"] * v["side"]
        cuts = mat["cuts_standing" if v["top"] else "cuts"]
        level = (light[..., None] >= cuts[mm]).sum(-1)
        level = np.where(v["crease"], np.maximum(level - self.drop, 0), level)
        rgb = np.where(on[..., None], mat["ramps"][mm, level], 0.0); a = on.copy()
        ons = S.shifted(on); edge = ~(ons[0] & ons[1] & ons[2] & ons[3]); bare = m == 0
        sunk = on & ~bare & (v["frac"] < self.rimhalf) & edge; rgb[sunk] = self.outline
        inner = S.shifted(on & ~sunk & ~bare); ring = (inner[0] | inner[1] | inner[2] | inner[3]) & ~on
        rgb[ring] = self.outline; a |= ring
        dark = a & (np.abs(rgb - self.outline).sum(-1) < 8); solid = sum(x.astype(int) for x in S.shifted(a))
        a &= ~(dark & (solid <= 1)); rgb[~a] = 0
        return rgb, a

    def score(self, mat):
        got = {}
        for k, v in self.v.items():
            rgb, a = self.paint(v, mat)
            got[k] = F.score_view((rgb, a, v["srgb"], v["son"], v["ig"], None))
        death = np.mean([g for k, g in got.items() if not isinstance(k, tuple)], 0); top = np.mean([g for k, g in got.items() if isinstance(k, tuple)], 0)
        mix = lambda t: 0.45 * t[0] + 0.35 * t[1] + 0.2 * t[2]
        return dict(total=float((2 * mix(death) + mix(top)) / 3), colour=float(death[0]), over=float(death[1]), top_colour=float(top[0]), top_over=float(top[1]))

class Surface:
    """the pixels of one material slot, over all views, as flat arrays."""
    def __init__(self, views, m, standing=None):
        cols = {k: [] for k in ("base", "relief", "side", "crease", "srgb", "w", "top")}
        pa, pb = [], []; n = 0
        for k, v in views.v.items():
            if standing is not None and v["top"] != standing: continue
            use = v["on"] & (v["m"] == m) & v["son"] & ~v["ig"] & ~v["sedge"]
            if not use.any(): continue
            idx = np.full(use.shape, -1); idx[use] = np.arange(use.sum()) + n; n += int(use.sum())
            for a, b in ((idx[:, 1:], idx[:, :-1]), (idx[1:], idx[:-1])):
                both = (a >= 0) & (b >= 0); pa.append(a[both]); pb.append(b[both])
            for c in ("base", "relief", "side", "crease", "srgb"): cols[c].append(v[c][use])
            cols["w"].append(np.full(use.sum(), TOPW if v["top"] else 1.0)); cols["top"].append(np.full(use.sum(), v["top"]))
        self.n = n
        if not n: return
        self.__dict__.update({k: np.concatenate(v) for k, v in cols.items()})
        self.pa, self.pb = np.concatenate(pa), np.concatenate(pb); self.drop = views.drop

    def palette(self, ramp):
        """the colours worth trying: what the sprites have on this surface, and what it has now."""
        keys, inv = np.unique(self.srgb.astype(int), axis=0, return_inverse=True)
        share = np.bincount(inv.ravel(), self.w) / self.w.sum()
        keep = []
        for i in np.argsort(-share):
            c = keys[i]
            if share[i] < 0.02 or len(keep) >= 10: break
            if c[0] > 55 and c[1] < 30 and c[0] > 2.2 * c[1]: continue                      # blood that got past the mask
            if any(((c - o) ** 2).sum() < 50 for o in keep): continue
            keep.append(c)
        for c in ramp:
            if len(keep) < 12 and not any(((c - o) ** 2).sum() < 50 for o in keep): keep.append(c.astype(int))
        self.pal = np.array(sorted(keep, key=lambda c: np.dot(c, S.LUMA)), float)
        # the sprite's pixels named by palette colour, their mix and how often neighbours agree
        self.sname = (((self.srgb[:, None] - self.pal[None]) ** 2) @ S.LUMA).argmin(1)
        self.mix = np.bincount(self.sname, self.w, len(self.pal)) / self.w.sum()
        self.same = float((self.sname[self.pa] == self.sname[self.pb]).mean()) if len(self.pa) else 0.0
        off = np.sqrt(((self.pal[:, None] - self.srgb[None]) ** 2) @ S.LUMA)               # (colours, pixels)
        self.gain = 100 * (0.45 * np.clip(1 - off / 90, 0, 1) + 0.35 * np.clip(1 - off / 70, 0, 1)) / 0.8
        return self.pal

    def light(self, amp, rim): return self.base + CAV * amp * self.relief - rim * self.side

    def worth(self, light, ramp, cuts):
        """(value, pixel match, mix error, texture error) for ramp = palette indices and len(ramp) - 1 cuts."""
        level = (light[:, None] >= cuts).sum(1)
        level = np.where(self.crease, np.maximum(level - self.drop, 0), level)
        name = ramp[level]
        pix = float((self.gain[name, np.arange(self.n)] * self.w).sum() / self.w.sum())
        hist = 0.5 * float(np.abs(np.bincount(name, self.w, len(self.pal)) / self.w.sum() - self.mix).sum())
        tex = abs(float((name[self.pa] == name[self.pb]).mean()) - self.same) if len(self.pa) else 0.0
        return pix - W_HIST * hist - W_TEX * tex, pix, hist, tex

    def shares(self, ramp):
        """the sprite pixels' share of each colour of the ramp (each pixel to its nearest)."""
        off = ((self.pal[ramp][None] - self.srgb[:, None]) ** 2) @ S.LUMA
        return np.bincount(off.argmin(1), self.w, len(ramp)) / self.w.sum()

    def fit(self, rim):
        best = None; subsets = [np.array(c) for n in (2, 3, 4, 5) for c in itertools.combinations(range(len(self.pal)), n)]
        want = [np.cumsum(self.shares(r))[:-1] for r in subsets]
        for amp in AMPS:
            light = self.light(amp, rim); srt = np.sort(light)
            at = lambda q: np.maximum.accumulate(srt[np.clip((q * (self.n - 1)).astype(int), 0, self.n - 1)])
            got = [(self.worth(light, r, at(q))[0], i) for i, (r, q) in enumerate(zip(subsets, want))]
            for v, i in sorted(got, reverse=True)[:6]:                           # the best ramps: move each limit
                r = subsets[i]; cuts = at(want[i]).copy(); v0 = v; grid = np.unique(np.r_[srt[0] - 0.01, at(np.linspace(0, 1, 25)), 9.0])
                for _ in range(3):
                    moved = False
                    for j in range(len(cuts)):
                        lo = cuts[j - 1] if j else -9; hi = cuts[j + 1] if j + 1 < len(cuts) else 9.5
                        for c in grid[(grid >= lo) & (grid <= hi)]:
                            t = cuts.copy(); t[j] = c; w = self.worth(light, r, t)[0]
                            if w > v0 + 1e-6: cuts, v0, moved = t, w, True
                    if not moved: break
                if best is None or v0 > best[0]: best = (v0, r, cuts, amp)
        return best

def hood_look(cid):
    """the hood's colours and limits (hoodfit.py)."""
    if cid not in WEARERS: return {}
    import hoodfit as HF
    cuts = HF.CUTS[cid]
    return dict(ramps=dict(hood=HF.COL[cid]["hood"], accent=HF.COL[cid]["accent"]), cuts={k: v for k, v in cuts.items() if "_" not in k},
                standing={k[:-2]: v for k, v in cuts.items() if k.endswith("_s")})

def installed_score(lab, cid):
    """the look the mod has now (installed mesh, ramps and limits), scored the same way."""
    keep = lab.mesh; lab.mesh = lambda c, ch: lab.installed(c)
    try: return H.total(lab.evaluate(cid)[0])
    finally: lab.mesh = keep

def current(views, lab, cid):
    look = views.look
    return dict(ramps=look["ramps"].copy(), cuts=look["down"].copy(), cuts_standing=look["cuts"].copy(), amp=np.array(lab.colour[cid]["amp"], float), rim=float(look["rim"]))

def fit_outfit(lab, cid, ch=None):
    views = Views(lab, cid, ch); now = current(views, lab, cid)
    present = sorted({int(x) for v in views.v.values() for x in np.unique(v["m"][v["on"]])})
    surf = {}
    for m in present:
        if L.SLOT[m] in KEEP or (cid in WEARERS and L.SLOT[m] in ("hood", "accent")): continue
        s = Surface(views, m)
        if s.n >= 25: s.palette(now["ramps"][m]); surf[m] = s
    best = None
    for rim in RIMS:
        mat = {k: (v.copy() if isinstance(v, np.ndarray) else v) for k, v in now.items()}; mat["rim"] = rim; chosen = {}
        for m, s in surf.items():
            v, r, cuts, amp = s.fit(rim); chosen[m] = (r, cuts, amp)
            col = s.pal[r]; mat["ramps"][m] = [col[min(i, len(col) - 1)] for i in range(5)]
            c = np.r_[cuts, [9.0] * 4][:4]; mat["cuts"][m] = c; mat["amp"][m] = amp
            # standing: the same colours, limits moved to the top sprite's mix where it shows enough of this surface
            mat["cuts_standing"][m] = c
            t = Surface(views, m, standing=True)
            if t.n >= 12:
                t.palette(col); names = (((s.pal[r][None] - t.srgb[:, None]) ** 2) @ S.LUMA).argmin(1)
                q = np.cumsum(np.bincount(names, minlength=len(r)) / t.n)[:-1]; srt = np.sort(t.light(amp, rim))
                top = srt[np.clip((q * (t.n - 1)).astype(int), 0, t.n - 1)]
                mat["cuts_standing"][m] = np.maximum.accumulate(np.r_[0.5 * top + 0.5 * cuts, [9.0] * 4][:4])
        sc = views.score(mat)
        look = float(np.average([s.worth(s.light(mat["amp"][m], rim), chosen[m][0], chosen[m][1])[0] for m, s in surf.items()], weights=[s.w.sum() for s in surf.values()]))
        if best is None or look + sc["total"] > best[0]: best = (look + sc["total"], mat, sc, chosen)
    _, mat, sc, chosen = best
    surfaces = {}
    for m, s in surf.items():
        r, cuts, amp = chosen[m]
        # the same three measures for what it has now
        ramp_now = now["ramps"][m]; names = (((ramp_now[:, None] - s.pal[None]) ** 2) @ S.LUMA).argmin(1)
        a = s.worth(s.light(now["amp"][m], now["rim"]), names, now["cuts"][m]); b = s.worth(s.light(amp, mat["rim"]), r, cuts)
        hexes = lambda cols: ["%02x%02x%02x" % tuple(int(x) for x in c) for c in cols]
        surfaces[L.SLOT[m]] = dict(pixels=s.n, ramp=hexes(s.pal[r]), amp=float(amp), pix=[round(a[1], 1), round(b[1], 1)],
                                   mix_wrong=[round(a[2], 2), round(b[2], 2)], texture_off=[round(a[3], 2), round(b[3], 2)])
    out = dict(installed=installed_score(lab, cid), before=views.score(now), after=sc, rim=[now["rim"], mat["rim"]], surfaces=surfaces,
               material={k: (np.round(v, 5).tolist() if isinstance(v, np.ndarray) else v) for k, v in mat.items()})
    return out, views, now, mat

_lab = None
def work(cid):
    global _lab
    t = time.time(); _lab = _lab or H.Lab()
    out, *_ = fit_outfit(_lab, cid)
    OUT.mkdir(exist_ok=True); (OUT / f"{cid}.json").write_text(json.dumps(out))
    a, b = out["before"], out["after"]
    print(f"{cid:8s} installed {out['installed']:.2f}  total {a['total']:.2f} -> {b['total']:.2f}  death colour {a['colour']:.1f} -> {b['colour']:.1f}  top {a['top_colour']:.1f} -> {b['top_colour']:.1f}  rim {out['rim']}  {time.time() - t:.0f} s", flush=True)

if __name__ == "__main__":
    ids = sys.argv[1:] or H.W.GOONS + H.W.CIVILIANS
    if not H.CACHE.exists(): H.Lab()
    with multiprocessing.Pool(min(8, len(ids))) as pool: list(pool.imap_unordered(work, ids, chunksize=1))
