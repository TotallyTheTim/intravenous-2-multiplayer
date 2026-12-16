"""Steve's colours and outfit fitted to his death frames (poses from steve.py stay as they are).
For each part of the body it tries each cloth; the colours and shade thresholds of every cloth are then read off the sprites.
Deaths 5 and 6 are never looked at.   python fit/steve_paint.py    writes out/goon/fit/steve_paint/"""
import json, pathlib, sys
import numpy as np
from PIL import Image
sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent))
import score as S, body as B, steve as V, steve_heads as H
import goon_preview as G

OUT = V.OUT / "steve_paint"; BASE = V.OUT / "steve_backup" / "model_head3.bin"
TRAIN_K, TEST_K = (1, 2, 3, 4, 7, 8), (5, 6)
CLOTHS = {0: "skin", 1: "hood", 2: "vest", 3: "shirt", 4: "dark", 5: "pants", 6: "boot"}
ROW = 51.0

# ---------- the parts ----------
def parts(rows):
    """name -> triangles of model.bin. Decided on the unmoved body; the face is left alone."""
    t = rows.reshape(-1, 3, 17); c = t[:, :, :3].mean(1); x, y, z = np.abs(c[:, 0]), c[:, 1], c[:, 2] / ROW
    W = np.zeros((len(t), len(B.NAMES)))
    for v in range(3):
        for k in range(4): np.add.at(W, (np.arange(len(t)), t[:, v, 8 + k].astype(int)), t[:, v, 12 + k] / 3)
    top = np.array([B.NAMES[i] for i in W.argmax(1)]); is_ = lambda *n: np.isin(top, n)
    head = is_("Head", "Neck"); torso = is_("Hips", "Spine", "Chest", "Clavicle.L", "Clavicle.R"); front = y < 0
    face = head & front & (H.opening(c[:, 0], c[:, 2], 1.14) > 0)
    def along(bone):                                  # share of the way down a limb bone, left and right together
        sk = S.BASE["skel"]; out = np.full(len(t), -1.0)
        for q in "LR":
            i = B.B[f"{bone}.{q}"]; a, e = sk[i, :3], sk[i, 3:]; mine = top == f"{bone}.{q}"
            out[mine] = np.clip((c[mine] - a) @ (e - a) / ((e - a) @ (e - a)), 0, 1)
        return out
    ua, fa, ul, ll = (along(n) for n in ("UpperArm", "ForeArm", "UpperLeg", "LowerLeg"))
    band = lambda u, lo, hi: (u >= lo) & (u < hi)
    out = {
        "hood": head & ~face,
        "collar": torso & (z >= 0.80),
        "chest": torso & front & (z >= 0.70) & (z < 0.80) & (x < 5), "chest sides": torso & front & (z >= 0.70) & (z < 0.80) & (x >= 5),
        "belly": torso & front & (z >= 0.60) & (z < 0.70),
        "upper back": torso & ~front & (z >= 0.70) & (z < 0.80), "lower back": torso & ~front & (z >= 0.60) & (z < 0.70),
        "waist": torso & (z >= 0.54) & (z < 0.60), "hips": torso & (z < 0.54),
        "shoulders": band(ua, 0, 0.3), "sleeves": band(ua, 0.3, 0.6), "upper arms": band(ua, 0.6, 1.01),
        "forearms": fa >= 0, "hands": is_("Hand.L", "Hand.R"),
        "thighs, front": (ul >= 0) & (ul < 0.7) & front, "thighs, back": (ul >= 0) & (ul < 0.7) & ~front,
        "knees": (ul >= 0.7) | band(ll, 0, 0.15), "shins": band(ll, 0.15, 0.55), "boot tops": band(ll, 0.55, 0.8),
        "boots": band(ll, 0.8, 1.01) | is_("Foot.L", "Foot.R"),
    }
    return out

# ---------- drawing and fitting ----------
class Studio:
    def __init__(self):
        meta, raw = V.setup(); self.meta = meta
        rows = np.fromfile(BASE, np.float32).reshape(-1, 17).astype(float); self.rows = rows
        tex = np.array(Image.open(S.G.DATA / "matid.png").convert("RGB")); th, tw, _ = tex.shape
        t = rows.reshape(-1, 3, 17); uv = t[:, :, 6:8].mean(1)
        self.mat = tex[np.clip(((1 - uv[:, 1]) * th).astype(int), 0, th - 1), np.clip((uv[:, 0] * tw).astype(int), 0, tw - 1), 0].astype(int)
        self.D = S.Drawer()
        self.D.body({}, (raw[0], t[..., :3], t[..., 3:6], t[..., 8:12], t[..., 12:16], self.mat.astype(float), np.zeros(len(t))))
        fit = json.loads((V.OUT / "steve_fit.json").read_text())
        self.frames = {int(n[5:].rstrip("x")): n for n in fit["chosen"]}
        self.nudges = {n: np.array(v) for n, v in fit["nudges"].items()}
        self.parts = parts(rows)
        self.outline = np.array(meta["outline"], float)

    def buffers(self, mat, draw):
        """the passes up to the colour choice: everything that does not depend on palette or thresholds."""
        self.D.tri[:, 18] = mat; d = draw(); o = self.D.out; m, on, h = d["m"], d["on"], o[..., 3]
        skin, vest, shirt = self.meta["skin"], self.meta["vest"], self.meta["shirt"]
        is_skin = on & (m == skin); right, down = S.shifted(is_skin)[0], S.shifted(is_skin)[1]
        d["skin_level"] = np.where(~right | ~down, 2, np.where(np.clip(o[..., 4:7] @ self.D.light, 0, 1) > 0.75, 4, 3))
        under = np.zeros_like(on)
        for mm, hh, ff in zip(S.shifted(m, -1), S.shifted(h, -1000.0), S.shifted(d["frac"], 0.0)): under |= (mm == vest) & (ff > 0) & (hh > h - 0.2)
        d["under"] = under & (m == shirt)
        return d

    def levels(self, d, cuts):
        m = d["m"]; level = (d["light"][..., None] >= cuts[m]).sum(-1)
        level = np.where(m == self.meta["skin"], d["skin_level"], level)
        level = np.where(d["crease"], np.maximum(level - int(self.meta["drop"]), 0), level)
        return np.where(d["under"], np.maximum(level - 2, 0), level)

    def paint(self, d, ramps, cuts):
        """the game's passes from the colour choice on: rgb and alpha."""
        m, on = d["m"], d["on"]; rgb = np.where(on[..., None], ramps[m, self.levels(d, cuts)], 0.0); a = on.copy()
        ons = S.shifted(on); edge = ~(ons[0] & ons[1] & ons[2] & ons[3]); bare = m == self.meta["skin"]
        sunk = on & ~bare & (d["frac"] < self.meta["rimHalf"]) & edge; rgb[sunk] = self.outline
        inner = S.shifted(on & ~sunk & ~bare); ring = (inner[0] | inner[1] | inner[2] | inner[3]) & ~on
        rgb[ring] = self.outline; a |= ring
        dark = a & (np.abs(rgb - self.outline).sum(-1) < 8); solid = sum(v.astype(int) for v in S.shifted(a))
        a &= ~(dark & (solid <= 1)); rgb[~a] = 0
        return rgb, a

    def look(self, mat, keys):
        """palette and lying thresholds of every cloth, read off the frames in keys."""
        ds = {k: self.buffers(mat, lambda k=k: self.D.draw(self.frames[k], self.nudges[self.frames[k]])) for k in TRAIN_K + TEST_K}
        ramps = np.array(self.meta["ramps"], float); cuts = np.tile(np.array(self.meta["cuts"], float), (8, 1))
        for m in range(7):
            light, rgb, seen_light, level_of = [], [], [], []
            for k in keys:
                d, r = ds[k], self.D.refs[self.frames[k]]
                mine = d["on"] & (d["m"] == m); seen = mine & r["on"] & ~r["edge"] & ~r["ignore"] & ~d["under"] & ~d["crease"]
                light += d["light"][mine].tolist(); seen_light += d["light"][seen].tolist(); rgb += r["rgb"][seen].tolist(); level_of += d["skin_level"][seen].tolist()
            if len(rgb) < 25: continue
            rgb = np.array(rgb)
            if m != self.meta["skin"]:                   # blood and bare skin next to the cloth are not its colour
                cloth = rgb[:, 0] <= rgb[:, 1] * (2.0 if CLOTHS[m] == "boot" else 1.3)
                if cloth.sum() < 25: continue
                rgb = rgb[cloth]
            luma = rgb @ S.LUMA
            if m == self.meta["skin"]:
                level_of = np.array(level_of)
                for l in (2, 3, 4):
                    if (level_of == l).any(): ramps[m, l] = np.median(rgb[level_of == l], 0)
                continue
            if m == 4: continue                          # eyes and seams: stays the darkest there is
            centre = np.array([rgb[np.argsort(luma)[int(q * (len(rgb) - 1))]] for q in (0.08, 0.3, 0.5, 0.7, 0.92)])
            for _ in range(12):
                near = (((rgb[:, None] - centre[None]) ** 2) @ S.LUMA).argmin(1)
                centre = np.array([rgb[near == i].mean(0) if (near == i).any() else centre[i] for i in range(5)])
            order = np.argsort(centre @ S.LUMA); ramps[m] = centre[order]
            share = np.bincount(near, minlength=5)[order] / len(near)
            cuts[m] = np.quantile(np.array(light), np.clip(np.cumsum(share)[:4], 0, 1))
        ramps[7] = np.clip(ramps[2] * 1.15, 0, 255)       # gear (pouches, straps): the rig's cloth, a little lighter
        cuts[7] = cuts[2]
        return ds, ramps, cuts

    def score(self, ds, ramps, cuts, keys):
        out = [self.D.measure(self.frames[k], *self.paint(ds[k], ramps, cuts), None) for k in keys]
        return {n: 100 * float(np.mean([r[n] for r in out])) for n in out[0]}

    def trial(self, mat):
        ds, ramps, cuts = self.look(mat, TRAIN_K)
        return self.score(ds, ramps, cuts, TRAIN_K)["pixel"], ds, ramps, cuts

    def as_installed(self):
        ds = {k: self.buffers(self.mat, lambda k=k: self.D.draw(self.frames[k], self.nudges[self.frames[k]])) for k in TRAIN_K + TEST_K}
        return ds, np.array(self.meta["ramps"], float), np.tile(np.array(self.meta["cuts"], float), (8, 1))

def main():
    OUT.mkdir(exist_ok=True); st = Studio()
    def both(ds, ramps, cuts): return tuple(round(st.score(ds, ramps, cuts, k)["pixel"], 1) for k in (TRAIN_K, TEST_K))
    log = {"installed": both(*st.as_installed())}; print("as installed (trained, unseen):", log["installed"])
    mat = st.mat.copy(); best, ds, ramps, cuts = st.trial(mat); log["colours"] = both(ds, ramps, cuts); print("colours from his sprites:", log["colours"])
    chosen = {}
    for sweep in (1, 2, 3):
        gained = 0
        for name, tris in st.parts.items():
            if not tris.any() or name == "hood": continue       # his hood stays his hood
            results = []
            for m in (c for c in CLOTHS if c != 4):              # trim is for eyes and seams, not for whole parts
                trial = mat.copy(); trial[tris] = m
                results.append((st.trial(trial)[0], m, trial))
            value, m, trial = max(results, key=lambda r: r[0])
            if value > best + 0.15:
                best, mat = value, trial; chosen[name] = CLOTHS[m]; gained += 1
                print(f"  {sweep}. {name}: {CLOTHS[m]}  -> {best:.2f}")
        if not gained: break
    _, ds, ramps, cuts = st.trial(mat); log["outfit"] = both(ds, ramps, cuts); print("with the outfit:", log["outfit"])
    np.save(OUT / "mat.npy", mat)
    (OUT / "look.json").write_text(json.dumps(dict(chosen=chosen, ramps=np.round(ramps, 1).tolist(), cutsDown=cuts.tolist(), scores=log)))

if __name__ == "__main__":
    main()
