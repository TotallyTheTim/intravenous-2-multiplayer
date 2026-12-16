"""Head only, enlarged, for each exported head angle.  python head_test.py 0 25 40 55"""
import json, sys
import numpy as np
from PIL import Image, ImageDraw
import draw, skin
S = json.load(open("skin.json")); cells = []
for a in sys.argv[1:]:
    data = dict(np.load(f"out/operator/head_{a}.npz")); p = dict(S["p_col"], legparts=data["meta|legparts"].tolist(), headparts=data["meta|headparts"].tolist()); skin.d = data; skin.STATIC.clear()
    o = draw.render(skin.buffers("f00", np.zeros(8)), p, skin.KEEP)[0]
    face = ((np.abs(o[..., :3].astype(int) - np.array([180, 118, 89])).sum(-1) < 80) & (o[..., 3] > 0))[18:46, 22:42]
    print("head", a, "deg: face-coloured pixels on the hood", int(face.sum()))
    cells.append((a, Image.fromarray(o[12:46, 14:50], "RGBA").resize((360, 340), Image.NEAREST)))
s = Image.new("RGBA", (370 * len(cells), 370), (58, 60, 70, 255)); d = ImageDraw.Draw(s)
for i, (a, im) in enumerate(cells): d.text((370 * i + 8, 6), f"head up {a} deg", fill=(235, 235, 235)); s.alpha_composite(im, (370 * i, 24))
s.save("out/operator/head_test.png")
