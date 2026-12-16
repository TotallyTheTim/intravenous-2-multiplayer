"""the bowl hood by eye: python -B b1.py variants.json out.png  (variants: {name: shape})"""
import sys, json, numpy as np
from PIL import Image, ImageDraw
import hoodfit as HF, fast as F, harness as H, items2
HF.setup(); lab = HF.lab
P = H.P
V = json.load(open(sys.argv[1]))
cuts = json.load(open('show_cuts.json'))
KEYS = [("idle", 0), 6, 8, 4]
cells = {}
for c in HF.WEARERS:
    for n, s in V.items():
        o = HF.pieces[c].with_piece(s)
        vs = F.views(lab, c, o, HF.look_of(c, cuts[c]), KEYS)
        for k, x in vs.items(): cells[c, k, n] = np.dstack([x[0], x[1] * 255]).astype(np.uint8)
        cells[c, k, "game"] = None
        for k, x in vs.items():
            sp, son = x[2], x[3]
            cells[c, k, "game"] = np.dstack([sp * son[..., None], son * 255]).astype(np.uint8)
            cells[c, k, "cen"] = (lambda ys, xs: ((xs.min() + xs.max()) // 2, (ys.min() + ys.max()) // 2 if isinstance(k, tuple) else ys.min() + 15))(*np.nonzero(son))
names = list(V) + ["game"]
z = 6; w, h = 30, 26
im = Image.new("RGB", (len(HF.WEARERS) * (len(names) * w * z + 10), 20 + len(KEYS) * (h * z + 4)), (30, 30, 34)); d = ImageDraw.Draw(im)
for a, c in enumerate(HF.WEARERS):
    for i, n in enumerate(names):
        x = a * (len(names) * w * z + 10) + i * w * z
        d.text((x + 3, 4), f"{c} {n}", fill=(255, 255, 255))
        for j, k in enumerate(KEYS): im.paste(H.crop(cells[c, k, n], cells[c, k, "cen"], z, w, h), (x, 20 + j * (h * z + 4)))
im.save(sys.argv[2]); print(im.size)
