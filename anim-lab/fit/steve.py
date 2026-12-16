"""Steve's installed model in the poses of his eight death animations, on the same per-pixel score as the goon. His body is not
changed: only the poses are fitted, and (second pass) the shading thresholds.   python fit/steve.py"""
import json, pathlib, sys, multiprocessing as mp
import numpy as np
from PIL import Image, ImageDraw, ImageFont
sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent))
import score as S, body as B, refine as R
import goon_preview as G

DATA = G.DATA; OUT = S.LAB / "out" / "goon" / "fit"
# joints read off the last frame of each death, in its pixels, in score.JOINTS order; L = the character's left as first guessed
AT = {
    1: "10,46 10,41 9,36 9,26  4,37 2,32 7,30  14,37 16,32 10,30  6.5,25 3.5,16 8,8  12,25 13,15 13.5,7",
    2: "18,48 18,43 18,37 18,27  11.5,39 5.5,35 2.5,30.5  24.5,39 29,33 33.5,28.5  15,25 11.5,17 13.5,9  21,25 23,17 21.5,6",
    3: "8,48 8.5,43 9,37 9,26  15,39 17,33 18,27  4,38 4,33 1.5,27  11,25 12.5,16 16.5,8  6,25 4,16 4.5,6",
    4: "10,4 10,8 9.5,13 9.5,22  4.5,11 1.5,17 2.5,21  14.5,11 16.5,16 14,21  6.5,23 2.5,27 4,33  12,23 12.5,31 10,37",
    5: "23,47 23,43 23,37 23,27  17,38 9,36 2,32  29,38 36,37 42,40  19.5,26 17,17 18.5,9  26,26 27,16 26,5",
    6: "14,4 14,9 14,14 13.5,23  7,12 4,18 1.5,25  20,12 23,18 24.5,25  10.5,24 9,32 9.5,39  16.5,24 19,32 20,41",
    7: "13,54 14,49 16,43 13,31  20,46 21,42 19,44  12,46 15,39 11,35  15,31 16,26 17,19  11,30 8,23 5,13",
    8: "11.5,6 11.5,10 11.5,15 11,24  7,12 2,11 6,8  17,12 22,8 18,3  8.5,26 4,31 7,38  14,26 14.5,34 12,42",
}
SWAP = [0, 1, 2, 3, 7, 8, 9, 4, 5, 6, 13, 14, 15, 10, 11, 12]          # the other way round: left and right exchanged
NAMES = [f"death{k}{'x' if other else ''}" for k in AT for other in (False, True)]

def setup():
    """make the scorer about Steve: his frames, palette, bias and skeleton."""
    S.FRAMES.clear()
    for k, at in AT.items():
        pts = at.split()
        for other, name in ((False, f"death{k}"), (True, f"death{k}x")):
            S.FRAMES[name] = dict(sprite=(f"player_death_{k}", -1), lying=True, at=" ".join(pts[i] for i in SWAP) if other else at)
    meta = G.table("meta.lua"); bones = json.loads((OUT / "steve_bones.json").read_text())
    sk = [h + t for h, t in zip(bones["heads"], bones["tails"])]; sk = np.array(sk + [sk[B.B["Chest"]]] * 2, float)
    assert bones["names"] == list(B.NAMES[:19])
    S.BASE = dict(goon=dict(ramps=meta["ramps"], bias=meta["bias"]), meta=meta, skel=sk)
    rows = np.fromfile(DATA / "model.bin", np.float32).reshape(-1, 3, 17).astype(float)
    tex = np.array(Image.open(DATA / "matid.png").convert("RGB")); th, tw, _ = tex.shape
    uv = rows[:, :, 6:8].mean(1)
    mat = tex[np.clip(((1 - uv[:, 1]) * th).astype(int), 0, th - 1), np.clip((uv[:, 0] * tw).astype(int), 0, tw - 1), 0].astype(float)
    return meta, (sk, rows[..., :3], rows[..., 3:6], rows[..., 8:12], rows[..., 12:16], mat, np.zeros(len(rows)))

W = None
def init():
    global W
    meta, raw = setup(); W = S.Drawer(); W.body({}, raw)

def pose_job(job):
    name, nudge, cuts, passes = job
    def value(n): return W.score(name, n, cuts)["pixel"] - S.pose_cost(n)
    best, n = value(nudge), nudge.copy()
    for step in passes:
        dirs = ((step, 0, 0), (-step, 0, 0), (0, step, 0), (0, -step, 0), (0, 0, 3 * step), (0, 0, -3 * step))
        for j, d in [(slice(None), d) for d in dirs[:4]] + [(j, d) for j in range(16) for d in dirs]:
            trial = n.copy(); trial[j] += d
            v = value(trial)
            if v > best + 1e-5: best, n = v, trial
    return name, n

def fit_cuts(D, names, nudges, start):
    """per material, the thresholds that give it the sprite's mix of shades where it lies."""
    cuts = start.copy(); light = {}; share = {}
    for f in names:
        d = D.draw(f, nudges[f]); r = D.refs[f]
        for m in range(7):
            mine = d["on"] & (d["m"] == m); seen = mine & r["on"] & ~r["edge"] & ~r["ignore"]
            light.setdefault(m, []).extend(d["light"][mine].tolist())
            share[m] = share.get(m, np.zeros(5)) + np.bincount(((r["rgb"][seen][:, None] - D.ramps[m][None]) ** 2).sum(-1).argmin(1), minlength=5)
    for m in range(7):
        if light.get(m) and share[m].sum() > 20: cuts[:, m] = np.quantile(np.array(light[m]), np.clip(np.cumsum(share[m] / share[m].sum())[:4], 0, 1))
    return cuts

def pick(D, nudges, cuts):
    """which side is up is seen in the sprites (1, 2, 5 on his back; 3, 4, 6, 8 face down): AT is read that way.
    Only death 7, curled on his side, is left to the score."""
    seven = max(("death7", "death7x"), key=lambda f: D.score(f, nudges[f], cuts)["pixel"] - S.pose_cost(nudges[f]))
    return [seven if k == 7 else f"death{k}" for k in AT]

if __name__ == "__main__":
    meta, raw = setup(); D = S.Drawer(); D.body({}, raw)
    own = np.tile(np.array(meta["cuts"], float), (2, 8, 1))
    zero = {n: np.zeros((16, 3)) for n in NAMES}; nudges = dict(zero)
    with mp.Pool(R.WORKERS, initializer=init) as pool:
        nudges = dict(pool.map(pose_job, [(n, nudges[n], own, (1.0, 0.5)) for n in NAMES], chunksize=1))
        cuts = fit_cuts(D, pick(D, nudges, own), nudges, own)
        for passes in ((1.0, 0.5), (0.5, 0.25)):
            nudges = dict(pool.map(pose_job, [(n, nudges[n], cuts, passes) for n in NAMES], chunksize=1))
            cuts = fit_cuts(D, pick(D, nudges, cuts), nudges, cuts)
    chosen = pick(D, nudges, cuts)

    def picture(name, nudge, c):
        rgb, a, _ = D.paint(D.draw(name, nudge), c); return rgb, a
    def frame(rgb, a): return np.dstack([rgb, a * 255]).astype(np.uint8)
    rows = {"The game": [], "His model, joints as read, shading as in the mod": [], "Poses and shading fitted": [], "Each pixel: green = right colour, red = wrong or missing": []}
    before, after = [], []
    for k, name in zip(AT, chosen):
        r = D.refs[name]
        s = S.sprite(f"player_death_{k}", -1); h, w = s.shape[:2]; f = np.zeros((64, 64, 4), np.uint8); f[32 - h // 2:32 - h // 2 + h, 32 - w // 2:32 - w // 2 + w] = s
        rows["The game"].append(f)
        rgb, a = picture(name, zero[name], own); before.append(D.score(name, zero[name], own)); rows["His model, joints as read, shading as in the mod"].append(frame(rgb, a))
        rgb, a = picture(name, nudges[name], cuts); after.append(D.score(name, nudges[name], cuts)); rows["Poses and shading fitted"].append(frame(rgb, a))
        used = (r["on"] | a) & ~r["ignore"]; off = np.sqrt(((rgb - r["rgb"]) ** 2) @ S.LUMA); bad = np.where(r["on"] & a, np.clip(off / 90, 0, 1), 1.0)
        heat = np.zeros((64, 64, 4), np.uint8); heat[used, 3] = 255; heat[used, 0] = (60 + 195 * bad[used]).astype(np.uint8); heat[used, 1] = (200 * (1 - bad[used])).astype(np.uint8); heat[used, 2] = 60
        rows["Each pixel: green = right colour, red = wrong or missing"].append(heat)
    font = ImageFont.truetype("arial.ttf", 26); small = ImageFont.truetype("arial.ttf", 22)
    sheet = Image.new("RGB", (8 * 240, 4 * 355), (20, 20, 22)); d = ImageDraw.Draw(sheet)
    for i, (title, images) in enumerate(rows.items()):
        d.text((10, i * 355 + 6), title, font=font, fill=(240, 240, 240))
        for j, im in enumerate(images):
            tile = Image.new("RGBA", (240, 315), (72, 70, 74, 255))
            c = Image.fromarray(im, "RGBA").crop((8, 1, 56, 64)).resize((240, 315), Image.NEAREST); tile.paste(c, (0, 0), c)
            if i in (1, 2): ImageDraw.Draw(tile).text((8, 290), "death %d:  %.0f" % (list(AT)[j], 100 * (before if i == 1 else after)[j]["pixel"]), font=small, fill=(255, 255, 255))
            sheet.paste(tile, (j * 240, i * 355 + 38))
    sheet.save(OUT / "steve_deaths.png")
    for label, rows_ in (("as read", before), ("fitted", after)):
        print(label, {k: round(100 * float(np.mean([x[k] for x in rows_])), 1) for k in rows_[0]}, "per death", [round(100 * x["pixel"]) for x in rows_])
    print("other way round chosen for", [n for n in chosen if n.endswith("x")])
    (OUT / "steve_fit.json").write_text(json.dumps(dict(chosen=chosen, nudges={n: v.tolist() for n, v in nudges.items()}, cuts=cuts.tolist())))
