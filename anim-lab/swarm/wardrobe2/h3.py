import sys, json, numpy as np
from PIL import Image
import hoodfit as HF, fast as F, harness as H, items2
HF.setup(); lab = HF.lab
shape = json.loads(open('hood_shape.json').read()); shape.update(json.loads(sys.argv[1]) if len(sys.argv) > 1 else {})
cutsf = H.HERE / 'hood_cuts.json'
parts = []
for c in HF.WEARERS:
    cuts = json.loads(cutsf.read_text())[c] if cutsf.exists() else HF.CUTS[c]
    

    v = np.fromfile(H.LAB / f"mod/um_player3d/files/data/outfits/{c}.bin", np.float32).reshape(-1, 17)
    i = np.fromfile(H.LAB / f"mod/um_player3d/files/data/outfits/{c}.idx", np.uint32)
    keep = lab.mesh; lab.mesh = lambda cid, ch: (v, i)
    before = lab.evaluate(c)[1]; lab.mesh = keep
    o = HF.pieces[c].with_piece(shape); look = HF.look_of(c, cuts)
    after = {k: np.dstack([x[0], x[1] * 255]).astype(np.uint8) for k, x in F.views(lab, c, o, look, HF.KEYS).items()}
    after.update({("spr", k[1]): before["spr", k[1]] for k in before if k[0] == "spr"} if False else {})
    after["top", ("idle", 0)] = after.pop(("idle", 0))
    m = HF.measure(c, shape, cuts)
    print(c, {k: round(x, 2) for k, x in m.items()})
    H.sheet(lab, f"_h_{c}.png", [(c, before, after, "new hood")], [("top", ("idle", 0)), 6, 8, 4], 5)
    parts.append(Image.open(f"_h_{c}.png"))
w = sum(p.width for p in parts) + 16
im = Image.new("RGB", (w, parts[0].height), (60, 60, 66)); x = 0
for p in parts: im.paste(p, (x, 0)); x += p.width + 8
im.save("hood_new.png"); print(im.size)
