"""Try clothing pieces on an outfit and score it against its sprites: the 8 (or 4) death frames in the fitted poses, and
the top view (idle + walk torso frames). Offline; reads mod/, raw/, swarm/poses/fitted.json; writes only here."""
import sys, re, json, pathlib, pickle
sys.dont_write_bytecode = True
HERE = pathlib.Path(__file__).resolve().parent; LAB = HERE.parent.parent
sys.path[:0] = [str(HERE), str(LAB / "swarm" / "poses"), str(LAB / "swarm" / "cloth"), str(LAB / "swarm" / "newbody"), str(LAB / "swarm" / "muscle"), str(LAB / "fit"), str(LAB)]
import numpy as np
from PIL import Image, ImageDraw, ImageFont
import fit_poses as P
import flaps, build as Q, build_outfits as O
import score as S
import goon_preview as G
G.CAVITY = 1.0                                   # outfits are drawn with cavity = 1 in the mod (outfits.lua)
F, L, W, CF = Q.F, Q.L, Q.W, Q.CF
import items2                                   # the new pieces, registered before tagging

CACHE = HERE / "cache.pkl"
FITTED = json.loads((LAB / "swarm" / "poses" / "fitted.json").read_text())
TOP = (("idle", 0),)

class Lab:
    def __init__(self):
        if not CACHE.exists():
            data, _ = P.prepare(list(range(1, 9))); CACHE.write_bytes(pickle.dumps(data))
        P.init(str(CACHE)); self.data = P.DATA
        Q.tagging(); L.fine = lambda rows: rows
        self.options = json.loads((F.OUT / "results.json").read_text())["options"]
        self.colour = json.loads((LAB / "swarm" / "colour" / "results.json").read_text())
        self.studio = F.Studio(); self.axes = CF.axes(); self.studio.base = O.C.astype(self.studio.base.dtype)
        txt = (P.MOD / "outfits" / "outfits.lua").read_text()
        lua = lambda s: np.array(json.loads(s.replace("{", "[").replace("}", "]")), float)
        self.looks = {m[1]: dict(ramps=lua(m[2]), cuts=lua(m[3]), down=lua(m[4]), rim=float(m[5])) for m in re.finditer(
            r"(\w+) = \{ramps = (\{.*?\}),\s*cuts = (\{.*?\}),\s*cutsDown = (\{.*?\}),\s*cavity = [\d.]+, rim = ([\d.]+)", txt, re.S)}
        self.chars = {}; self.built = {}; self.shift = {}
        self.pose = {}
        for k in range(1, 9):
            m = np.tile(np.eye(4), (21, 1, 1)); m[:19] = np.array(FITTED[f"death{k}"]["matrices"]).reshape(19, 4, 4)
            m[19] = m[20] = m[2]
            joints = np.array(FITTED[f"death{k}"]["joints"])
            self.pose[k] = (m, max(2.0, P.D.meta["midHeight"] * joints[:, 2].mean() / 27.0))
        def relaxed(out, bend):                            # standing straight, arms by the sides, seen from above
            R = [np.eye(3)] * 19; at = np.zeros((19, 3))
            for bone, side in ((6, 1), (10, -1)):
                R[bone] = P.ry(side * np.radians(out)); R[bone + 1] = R[bone + 2] = R[bone] @ P.rx(np.radians(-bend))
            for b in range(19):
                a = P.PARENT[b]; at[b] = P.H[b] if a < 0 else at[a] + R[a] @ (P.H[b] - P.H[a])
            return P.matrices(np.array(R), at)
        self.pose["idle", 0] = (relaxed(22, 12), self.studio.st.meta["midHeight"])

    def char(self, cid):
        if cid not in self.chars: self.chars[cid] = self.studio.character(cid)
        return self.chars[cid]

    # a change: dict(add=[(item, options)], drop=[items], opts={item: options}, ramps={slot: "hex hex"}, cuts={slot: like_slot},
    #                paint={slot: slot it takes ramp and cuts from})
    def look_of(self, cid, ch):
        o = self.looks[cid]; look = dict(ramps=o["ramps"].copy(), cuts=o["cuts"].copy(), down=o["down"].copy(), rim=o["rim"])
        for slot, like in ch.get("like", {}).items():
            a, b = L.SLOT.index(slot), L.SLOT.index(like)
            for k in ("ramps", "cuts", "down"): look[k][a] = look[k][b]
        for slot, vals in ch.get("cuts", {}).items():
            a = L.SLOT.index(slot); v = (list(vals) + [9.0] * 4)[:4]; look["cuts"][a] = v; look["down"][a] = v
        for slot, vals in ch.get("standing", {}).items(): look["cuts"][L.SLOT.index(slot)] = (list(vals) + [9.0] * 4)[:4]
        for slot, hexes in ch.get("ramps", {}).items():
            c = [list(bytes.fromhex(h)) for h in hexes.split()]
            look["ramps"][L.SLOT.index(slot)] = [c[min(i, len(c) - 1)] for i in range(5)]
        return look

    def mesh(self, cid, ch):
        base = self.char(cid); look = dict(base)
        drop = set(ch.get("drop", ()))
        look["items"] = [(i, c) for i, c in base["items"] if i not in drop] + [(i, "new") for i in ch.get("add", {})]
        options = {k: dict(v) for k, v in self.options.items()}
        for i, v in {**ch.get("add", {}), **ch.get("opts", {})}.items(): options[i] = {**options.get(i, {}), **v}
        tri, mat, gear = Q.split(self.studio, look, options)
        rows = Q.finish(O.bare(tri, mat, gear), mat, gear, self.colour[cid]["amp"], self.axes)
        uniq, idx = np.unique(rows, axis=0, return_inverse=True)
        return uniq, idx.ravel().astype(np.uint32)

    def outfit(self, cid, ch):
        v, idx = self.mesh(cid, ch); v = v.astype(float); idx = idx.astype(int).reshape(-1, 3)
        u = v[:, 6]; gear = np.floor((u + 0.5) * 0.5).astype(int); mat = np.floor((u - 2 * gear) * 16).astype(int)
        lut = self.data["outfits"][cid]["lut"]; o = dict(lut=lut)
        for tag, keep in (("full", np.ones(len(idx), bool)), ("bare", ~np.isin(gear[idx[:, 0]], (2, 3, 4)))):
            t = idx[keep]; used, inv = np.unique(t, return_inverse=True); t2 = inv.reshape(-1, 3); w = v[used]
            bones = w[:, 8:12].astype(int)
            o[tag] = dict(pos=w[:, :3], nrm=w[:, 3:6], bones=bones, w=w[:, 12:16], idx=t2, mat=mat[used][t2[:, 0]].astype(float),
                          part=bones[np.arange(len(w)), w[:, 12:16].argmax(1)][t2[:, 0]].astype(float), relief=(w[:, 7] - 0.5)[t2].mean(1))
        return o

    def sprite_top(self, cid):
        out = []
        for c, f in TOP:
            n = f"{cid}_unarmed_{c}"
            if n in F.ANIM: out.append(((c, f), F.place(F.frame(n, f))))
        return out

    def installed(self, cid):
        """the mesh the mod has now, as mesh() returns it."""
        d = P.MOD / "outfits"
        return np.fromfile(d / f"{cid}.bin", np.float32).reshape(-1, 17), np.fromfile(d / f"{cid}.idx", np.uint32)

    def line_up(self, cid, key, sp):
        """where the top view sprite lies on the INSTALLED build, so every try is compared at the same place."""
        keep = self.mesh; self.mesh = lambda c, ch: self.installed(c)
        try: o = self.outfit(cid, {})
        finally: self.mesh = keep
        mats, mid = self.pose[key]; look = self.look_of(cid, {})
        _, a = P.picture(o["full"], dict(look, down=look["cuts"]), P.render(o["full"], mats, mid, 4)); on = sp[..., 3] > 200
        def fit(s): m = np.roll(on, s, (0, 1)); return (m & a).sum() / max((m | a).sum(), 1)
        return max(((dy, dx) for dy in range(-6, 7) for dx in range(-6, 7)), key=fit)

    def evaluate(self, cid, ch=None):
        """(scores, pictures {key: rgba}, meshes)."""
        ch = ch or {}; o = self.outfit(cid, ch); look = self.look_of(cid, ch); out = {}; pics = {}
        for k, ref in self.data["refs"][cid].items():
            mats, mid = self.pose[k]
            d = P.render(o["bare" if ref["knocked"] else "full"], mats, mid, 4)
            iou, part = P.compare(ref, *P.ours_parts(d, o["lut"]))
            rgb, a = P.picture(o["full"], look, d)
            out[k] = dict(colour=100 * P.colour_match(ref, rgb, a), over=100 * P.colour_overlap(ref, rgb, a), shape=100 * iou)
            pics[k] = np.dstack([rgb, a * 255]).astype(np.uint8)
        up = dict(look, down=look["cuts"])
        for key, sp in self.sprite_top(cid):
            mats, mid = self.pose[key]
            d = P.render(o["full"], mats, mid, 4); rgb, a = P.picture(o["full"], up, d)
            on = sp[..., 3] > 200; srgb = sp[..., :3].astype(float)
            if (cid, key) not in self.shift: self.shift[cid, key] = self.line_up(cid, key, sp)
            sh = self.shift[cid, key]; on = np.roll(on, sh, (0, 1)); srgb = np.roll(srgb, sh, (0, 1))
            off = np.sqrt(((rgb - srgb) ** 2) @ S.LUMA)
            used = on | a
            out["top", key] = dict(colour=100 * float(np.where(on & a, np.clip(1 - off / 90, 0, 1), 0).sum() / used.sum()),
                                   over=100 * float(np.clip(1 - off[on & a] / 70, 0, 1).mean()), shape=100 * float((on & a).sum() / used.sum()))
            pics["top", key] = np.dstack([rgb, a * 255]).astype(np.uint8)
            pics["spr", key] = np.roll(sp, sh, (0, 1))
        return out, pics

def mean(sc, m, top=False):
    v = [r[m] for k, r in sc.items() if isinstance(k, tuple) == top]
    return float(np.mean(v)) if v else 0.0

def total(sc):
    """one number: the deaths' colour-weighted match, overlap colour and outline, then the top view's, 2:1."""
    one = lambda t: 0.45 * mean(sc, "colour", t) + 0.35 * mean(sc, "over", t) + 0.2 * mean(sc, "shape", t)
    return (2 * one(False) + one(True)) / 3 if any(isinstance(k, tuple) for k in sc) else one(False)

def line(sc):
    return (f"total {total(sc):6.2f} | death colour {mean(sc, 'colour'):5.2f} over {mean(sc, 'over'):5.2f} shape {mean(sc, 'shape'):5.2f}"
            f" | top colour {mean(sc, 'colour', True):5.2f} over {mean(sc, 'over', True):5.2f} shape {mean(sc, 'shape', True):5.2f}")

BG = (112, 113, 122)
def crop(img, centre, z, w, h):
    im = Image.new("RGBA", (128, 128), BG + (255,)); im.alpha_composite(Image.fromarray(img, "RGBA"), (32, 32))
    cx, cy = centre
    return im.crop((32 + cx - w // 2, 32 + cy - h // 2, 32 + cx + w // 2, 32 + cy + h // 2)).resize((w * z, h * z), Image.NEAREST).convert("RGB")

def game_of(lab, cid, k, pics):
    if isinstance(k, tuple): return pics["spr", k[1]]
    return lab.data["refs"][cid][k]["show"]

def sheet(lab, path, rows, keys, z=5):
    """rows: [(cid, pics_current, pics_changed, label)]; per key a row current | changed | game."""
    w, h = 40, 52; font = ImageFont.truetype("arial.ttf", 13)
    cols = 3; block = cols * w * z + 10
    ims = []
    for cid, a, b, label in rows:
        im = Image.new("RGB", (block, 40 + len(keys) * (h * z + 6)), (30, 30, 34)); d = ImageDraw.Draw(im)
        d.text((3, 3), f"{cid}: {label}", font=font, fill=(255, 220, 140))
        for n, t in enumerate(("current", "changed", "game")): d.text((n * w * z + 4, 22), t, font=font, fill=(210, 210, 215))
        for j, k in enumerate(keys):
            game = game_of(lab, cid, k, a)
            on = lab.data["refs"][cid][k]["on"] if not isinstance(k, tuple) else game[..., 3] > 200
            ys, xs = np.nonzero(on); c = ((xs.min() + xs.max()) // 2, (ys.min() + ys.max()) // 2)
            hh = 30 if isinstance(k, tuple) else h
            for n, img in enumerate((a[k], b[k], game)): im.paste(crop(img, c, z, w, h), (n * w * z, 40 + j * (h * z + 6)))
            d.text((3, 42 + j * (h * z + 6)), f"top {k[1][0]} {k[1][1]}" if isinstance(k, tuple) else f"death {k}", font=font, fill=(255, 255, 255))
        ims.append(im)
    out = Image.new("RGB", (sum(i.width for i in ims) + 12 * (len(ims) - 1), ims[0].height), (60, 60, 66))
    x = 0
    for i in ims: out.paste(i, (x, 0)); x += i.width + 12
    out.save(path); print(path, out.size)
