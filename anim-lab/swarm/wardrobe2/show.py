"""before (installed) | new hood | game, for the three wearers: python -B show.py out.png"""
import sys, json, numpy as np
from PIL import Image
import hoodfit as HF, fast as F, harness as H
HF.setup(); lab = HF.lab
shape = {}
cf = H.HERE / 'show_cuts.json'
parts = []
for c in HF.WEARERS:
    cuts = json.loads(cf.read_text())[c]
    v = np.fromfile(H.LAB / f"mod/um_player3d/files/data/outfits/{c}.bin", np.float32).reshape(-1, 17)
    i = np.fromfile(H.LAB / f"mod/um_player3d/files/data/outfits/{c}.idx", np.uint32)
    keep = lab.mesh; lab.mesh = lambda cid, ch: (v, i)
    was, before = lab.evaluate(c); lab.mesh = keep
    o = HF.pieces[c].with_piece(shape)
    after = {k: np.dstack([x[0], x[1] * 255]).astype(np.uint8) for k, x in F.views(lab, c, o, HF.look_of(c, cuts), HF.KEYS).items()}
    after["top", ("idle", 0)] = after.pop(("idle", 0))
    m = HF.measure(c, shape, cuts)
    print(c, "installed total %.2f" % H.total(was), "new", {k: round(x, 2) for k, x in m.items()})
    H.sheet(lab, H.HERE / f"_h_{c}.png", [(c, before, after, "hood")], [("top", ("idle", 0)), 6, 8, 4], 5)
    parts.append(Image.open(H.HERE / f"_h_{c}.png"))
w, h = parts[0].width, sum(p.height for p in parts) + 16
im = Image.new("RGB", (w, h), (60, 60, 66)); y = 0
for p in parts: im.paste(p, (0, y)); y += p.height + 8
im.save(sys.argv[1]); print(sys.argv[1], im.size)
