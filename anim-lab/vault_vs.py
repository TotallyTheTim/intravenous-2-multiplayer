"""The game's vault beside the pack's climb on our guy (local only: shows game art).  python vault_vs.py"""
import json
import numpy as np
from PIL import Image, ImageDraw
import draw, skin
from catalog import load, RAW

c = load()["bs_actor_animations"]["player_climb"]; img = Image.open(RAW / "textures__spritesheets__bs_actor_animations.png").convert("RGBA")
keys = sorted(c, key=int)[2:]                                     # the game plays frames 3-19
game = [img.crop((x, y, x + w, y + h)) for x, y, w, h in (c[k] for k in keys)]
data = dict(np.load("out/operator/vault.npz")); n = int(data["meta|frames"]); S = 64
p = dict(json.load(open("skin.json"))["p_anim"], legparts=data["meta|legparts"].tolist())
skin.d = {k: (np.zeros_like(v) if k.endswith("|leg") else v) for k, v in data.items()}; skin.STATIC.clear()
ours = [Image.fromarray(draw.render(skin.buffers(f"f{i:02d}", np.zeros(8)), p, skin.KEEP)[0], "RGBA") for i in range(n)]
def centred(im):
    im = im.crop(im.getbbox()); out = Image.new("RGBA", (S, S)); out.alpha_composite(im, ((S - im.width) // 2, (S - im.height) // 2)); return out
pairs = [(centred(game[i]), centred(ours[i])) for i in range(n)]; Z = 8; box = (10, 8, 54, 56); w, h = (box[2] - box[0]) * Z, (box[3] - box[1]) * Z
frames = []
for i, (a, b) in enumerate(pairs):
    s = Image.new("RGBA", (w * 2 + 8, h + 28), (58, 60, 70, 255)); d = ImageDraw.Draw(s)
    d.text((8, 8), f"game vault  {i + 1}/{n}", fill=(235, 235, 235)); d.text((w + 16, 8), "ours (pack climb)", fill=(235, 235, 235))
    for k, im in enumerate((a, b)): s.alpha_composite(im.crop(box).resize((w, h), Image.NEAREST), (k * (w + 8), 28))
    frames.append(s.convert("RGB"))
ms = int(round(1110 / n / 10)) * 10                                # the game's vault takes 1.11 s
frames[0].save("out/operator/vault_vs_game.gif", save_all=True, append_images=frames[1:], duration=[ms] * (n - 1) + [500], loop=0)
tile = Image.new("RGBA", (9 * 44 * 4, 4 * 48 * 4 + 40), (58, 60, 70, 255))
for i, (a, b) in enumerate(pairs):
    for row, im in enumerate((a, b)):
        tile.alpha_composite(im.crop(box).resize((176, 192), Image.NEAREST), (i % 9 * 176, (i // 9 * 2 + row) * 192 + (i // 9) * 20))
tile.save("out/operator/vault_frames.png"); print("frames", n, "at", ms, "ms")
