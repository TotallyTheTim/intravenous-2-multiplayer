import json, numpy as np
from PIL import Image, ImageDraw
import draw, skin
data = dict(np.load("out/operator/walk.npz")); n = int(data["meta|frames"]); S = json.load(open("skin.json"))
base = dict(S["p_anim"], legparts=data["meta|legparts"].tolist(), headparts=data["meta|headparts"].tolist())
skin.d = {k: (np.zeros_like(v) if k.endswith("|leg") else v) for k, v in data.items()}; skin.STATIC.clear()
bufs = [skin.buffers(f"f{i:02d}", np.zeros(8)) for i in range(n)]
fr = []
for b in bufs:
    on = b["frac"] >= base["cover"]; edge = np.zeros_like(on)
    for dy, dx in draw.N4: edge |= on & ~draw.shift(on, dy, dx, False)
    fr += b["frac"][edge].tolist()
half = float(np.median(fr)); print("median coverage of edge pixels %.2f" % half)
cells = []
for label, t in (("all outside", None), ("half in, half out", half), ("mostly inside", 0.95)):
    p = dict(base) if t is None else dict(base, rim_half=t)
    o = [draw.render(b, p, skin.KEEP)[0] for b in bufs]
    print("%-18s %.0f px per frame" % (label, np.mean([(a[..., 3] > 0).sum() for a in o])))
    cells.append((label, [Image.fromarray(o[i][14:46, 14:50], "RGBA").resize((360, 320), Image.NEAREST) for i in (0, 4, 8)]))
s = Image.new("RGBA", (370 * 3, 3 * 320 + 24), (58, 60, 70, 255)); d = ImageDraw.Draw(s)
for k, (label, ims) in enumerate(cells):
    d.text((370 * k + 8, 6), label, fill=(235, 235, 235))
    for r, im in enumerate(ims): s.alpha_composite(im, (370 * k, 24 + 320 * r))
s.save("out/operator/rim_test.png")
S["p_anim"]["rim_half"] = half; json.dump(S, open("skin.json", "w"), indent=1)
