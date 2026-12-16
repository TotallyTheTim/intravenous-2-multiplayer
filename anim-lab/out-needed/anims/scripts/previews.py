"""work/preview/*.bin (written by lua/test.lua) -> ../img/<name>.gif (blend left, naive restart right) and <name>_strip.png."""
import numpy as np
from PIL import Image, ImageDraw
from common import *
from render import render_mats

IMG = ANIMS / "img"; IMG.mkdir(exist_ok=True); Z = 4; C = 80
def pictures(name):
    a = np.fromfile(ANIMS / "work" / "preview" / f"{name}.bin", np.float32).reshape(-1, 19, 4, 4)
    return [Image.fromarray(render_mats("player", m)).crop((64 - C // 2, 64 - C // 2, 64 + C // 2, 64 + C // 2)) for m in a]
def tile(p, text, hot):
    im = Image.new("RGBA", (C * Z, C * Z), (90, 92, 100, 255)); im.alpha_composite(p.resize((C * Z, C * Z), Image.NEAREST))
    d = ImageDraw.Draw(im); d.text((4, 3), text, fill=(255, 230, 0) if hot else (255, 255, 255)); return im
for name in ("sprint", "vault_left", "vault_right"):
    good, bad = pictures(name + "_blend"), pictures(name + "_naive")
    frames = []
    for i, (g, b) in enumerate(zip(good, bad)):
        im = Image.new("RGB", (2 * C * Z + 6, C * Z), (200, 60, 60))
        after = i >= 8
        im.paste(tile(g, "blended" + (" (switched)" if after else " (walking)"), after), (0, 0))
        im.paste(tile(b, "naive restart" + (" (switched)" if after else " (walking)"), after), (C * Z + 6, 0))
        frames.append(im)
    frames[0].save(IMG / f"{name}.gif", save_all=True, append_images=frames[1:], duration=[120] * (len(frames) - 1) + [600], loop=0)
    pick = [5, 6, 7, 8, 9, 10, 11, 13, 16, 20]
    strip = Image.new("RGB", (len(pick) * C * 3, 2 * C * 3 + 4), (200, 60, 60))
    for k, i in enumerate(pick):
        for r, (row, lab) in enumerate(((good, "blend"), (bad, "naive"))):
            t = Image.new("RGBA", (C * 3, C * 3), (90, 92, 100, 255)); t.alpha_composite(row[i].resize((C * 3, C * 3), Image.NEAREST))
            ImageDraw.Draw(t).text((3, 2), f"{lab} {(i - 7) * 50:+d} ms", fill=(255, 230, 0) if i >= 8 else (255, 255, 255))
            strip.paste(t, (k * C * 3, r * (C * 3 + 4)))
    strip.save(IMG / f"{name}_strip.png"); print(name, len(frames))
