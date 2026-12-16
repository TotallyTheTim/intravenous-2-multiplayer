"""Sizes of legs and upper body: the game's sprites against our walk, outline outside vs inside.  python body_size.py"""
import json
import numpy as np
from PIL import Image
import draw, skin
from catalog import load, RAW

cat = load()["bs_actor_animations"]; img = Image.open(RAW / "textures__spritesheets__bs_actor_animations.png").convert("RGBA")
def size(masks):
    r = []
    for m in masks:
        ys, xs = np.nonzero(m); r.append((xs.max() - xs.min() + 1, ys.max() - ys.min() + 1, m.sum(), np.median([w for w in m.sum(1) if w])))
    return "wide %.0f, long %.0f, %3.0f px, typical row width %.0f" % tuple(np.mean(r, axis=0))
def game(name): return [np.array(img.crop((x, y, x + w, y + h)))[..., 3] >= 128 for x, y, w, h in (cat[name].values() if isinstance(cat[name], dict) else cat[name])]
print(f"game  legs walk                    {size(game('player_legs_walk'))}")
print(f"game  upper body unarmed walk   {size(game('player_unarmed_walk'))}")
data = dict(np.load("out/operator/walk.npz")); n = int(data["meta|frames"]); base = dict(json.load(open("skin.json"))["p_anim"], legparts=data["meta|legparts"].tolist())
LEG = [draw.ID["pants"], draw.ID["boot"]]
for label, rim_in in (("outline outside", 0),):
    p = dict(base, rim_in=rim_in)
    for part, hide in (("legs", False), ("upper body", True)):
        skin.d = data if hide else {k: (np.zeros_like(v) if k.endswith("|leg") else v) for k, v in data.items()}; skin.STATIC.clear(); masks = []
        for i in range(n):
            o, lab = draw.render(skin.buffers(f"f{i:02d}", np.zeros(8)), p, skin.KEEP); a = o[..., 3] > 0
            if part == "legs": a = a & np.isin(lab, LEG)
            if a.any(): masks.append(a)
        print(f"ours  {part:11s} {label:16s} {size(masks)}")
# legs on their own, the way the game's leg layer is drawn (nothing hiding them)
for label, rim_in in (("outline outside", 0),):
    skin.d = {k: (~v if k.endswith("|leg") else v) for k, v in data.items()}; skin.STATIC.clear()
    masks = [draw.render(skin.buffers(f"f{i:02d}", np.zeros(8)), dict(base, rim_in=rim_in), skin.KEEP)[0][..., 3] > 0 for i in range(n)]
    print(f"ours  legs alone  {label:16s} {size(masks)}")
