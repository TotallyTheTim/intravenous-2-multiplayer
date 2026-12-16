"""Our walk next to the game's own, as one GIF (local only: it shows the game's art).  python vs_game.py -> out/operator/walk_vs_game.gif"""
import json
import numpy as np
from PIL import Image, ImageDraw
import draw, skin
from catalog import load, RAW

cat = load()["bs_actor_animations"]; img = Image.open(RAW / "textures__spritesheets__bs_actor_animations.png").convert("RGBA"); S = 64
def frames(name):
    c = cat[name]; keys = sorted(c, key=int) if isinstance(c, dict) else range(len(c))
    return [img.crop((x, y, x + w, y + h)) for x, y, w, h in (c[k] for k in keys)]
def centred(im):
    out = Image.new("RGBA", (S, S)); out.alpha_composite(im, ((S - im.width) // 2, (S - im.height) // 2)); return out
upper, legs = frames("player_unarmed_walk"), frames("player_legs_walk")
print("game frames: upper", len(upper), "legs", len(legs), "| sizes", sorted({f.size for f in upper})[:4], sorted({f.size for f in legs})[:4])
data = dict(np.load("out/operator/walk.npz")); n = int(data["meta|frames"])
p = dict(json.load(open("skin.json"))["p_anim"], legparts=data["meta|legparts"].tolist(), headparts=data["meta|headparts"].tolist())
def ours(whole):
    skin.d = {k: (np.zeros_like(v) if whole and k.endswith("|leg") else v) for k, v in data.items()}; skin.STATIC.clear()
    return [Image.fromarray(draw.render(skin.buffers(f"f{i:02d}", np.zeros(8)), p, skin.KEEP)[0], "RGBA") for i in range(n)]
our_whole, our_upper = ours(True), ours(False)
g_upper = [centred(upper[i % len(upper)]) for i in range(n)]
g_whole = []
for i in range(n):
    f = centred(legs[i * len(legs) // n]); f.alpha_composite(g_upper[i]); g_whole.append(f)
# start our cycle where its arms best match the game's first frame
mask = lambda im: np.array(im)[..., 3] > 0
def overlap(s): return sum((mask(our_upper[(i + s) % n]) & mask(g_upper[i])).sum() / (mask(our_upper[(i + s) % n]) | mask(g_upper[i])).sum() for i in range(n)) / n
shift = max(range(n), key=overlap); print("phase shift", shift, "| upper-body silhouette overlap %.0f%%" % (100 * overlap(shift)))
Z, box = 8, (14, 14, 50, 50)
def cell(im): return im.crop(box).resize(((box[2] - box[0]) * Z, (box[3] - box[1]) * Z), Image.NEAREST)
w = (box[2] - box[0]) * Z; h = (box[3] - box[1]) * Z; out = []
for i in range(n):
    j = (i + shift) % n; s = Image.new("RGBA", (w * 2 + 8, h * 2 + 56), (58, 60, 70, 255)); d = ImageDraw.Draw(s)
    for row, (a, b, label) in enumerate(((g_whole[i], our_whole[j], "whole body"), (g_upper[i], our_upper[j], "upper body only"))):
        y = row * (h + 28); d.text((8, y + 8), f"game - {label}", fill=(235, 235, 235)); d.text((w + 16, y + 8), f"ours - {label}", fill=(235, 235, 235))
        s.alpha_composite(cell(a), (0, y + 28)); s.alpha_composite(cell(b), (w + 8, y + 28))
    out.append(s.convert("RGB"))
out[0].save("out/operator/walk_vs_game.gif", save_all=True, append_images=out[1:], duration=100, loop=0)
sheet = Image.new("RGB", (out[0].width * 4, out[0].height))
for k, i in enumerate((0, 3, 7, 10)): sheet.paste(out[i], (k * out[0].width, 0))
sheet.save("out/operator/walk_vs_game.png")
