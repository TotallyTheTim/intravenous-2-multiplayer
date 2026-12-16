"""death 4 (or any pose) close up, big pixels: python -B d4.py out.png [variants.json] [pose]"""
import sys, json, numpy as np
from PIL import Image, ImageDraw
import hoodfit as HF, fast as F, harness as H, items2
HF.setup(); lab = HF.lab
K = int(sys.argv[3]) if len(sys.argv) > 3 else 4
V = json.load(open(sys.argv[2])) if len(sys.argv) > 2 and sys.argv[2] != "-" else {"now": {}}
cuts = json.load(open('show_cuts.json'))
rows = []
for c in HF.WEARERS:
    keep = lab.mesh; lab.mesh = lambda cid, ch: lab.installed(cid); _, pics = lab.evaluate(c); lab.mesh = keep
    cells = [("before", pics[K])]
    for n, s in V.items():
        o = HF.pieces[c].with_piece(s); v = F.views(lab, c, o, HF.look_of(c, cuts[c]), [K])[K]
        cells.append((n, np.dstack([v[0], v[1] * 255]).astype(np.uint8)))
    sp, son, ig = v[2], v[3], v[4]
    g = np.dstack([sp * son[..., None], son * 255]).astype(np.uint8)
    cells.append(("game", g))
    ys, xs = np.nonzero(son); cen = ((xs.min() + xs.max()) // 2, ys.min() + 12)
    rows.append([(f"{c} {n}", H.crop(a, cen, 14, 24, 22)) for n, a in cells])
w, h = rows[0][0][1].size
im = Image.new("RGB", (len(rows[0]) * (w + 6), len(rows) * (h + 18)), (30, 30, 34)); d = ImageDraw.Draw(im)
for j, r in enumerate(rows):
    for i, (t, a) in enumerate(r):
        d.text((i * (w + 6) + 4, j * (h + 18) + 3), t, fill=(255, 255, 255)); im.paste(a, (i * (w + 6), j * (h + 18) + 16))
im.save(sys.argv[1]); print(im.size)
