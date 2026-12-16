"""All goon bases side by side in the game's death poses, under the real frames. Each base's build is kept in
out/goon/bases/<name>/ (a copy of data/goon* and meta.lua).   python goon_bases.py name:Label ..."""
import pathlib, sys
import numpy as np
from PIL import Image, ImageDraw, ImageFont
import goon_preview as P

CELL, SCALE, LABEL = (34, 56), 7, 260
def cell(img):
    """a 64 px picture cut to the common window and blown up."""
    return Image.fromarray(img[4:60, 15:49], "RGBA").resize((CELL[0] * SCALE, CELL[1] * SCALE), Image.NEAREST)
def centred(sprite):
    h, w = sprite.shape[:2]; full = np.zeros((64, 64, 4), np.uint8); full[32 - h // 2:32 - h // 2 + h, 32 - w // 2:32 - w // 2 + w] = sprite; return full

real = [centred(s) for s in P.sprites("cutsDown")]
rows = [("The game's sprites", [cell(r) for r in real])]
for arg in sys.argv[1:]:
    name, label = arg.split(":", 1)
    P.DATA = P.OUT / "bases" / name; G = P.Goon()
    shots = [P.paint(*G.lit("death", k), G.goon, G.meta, "cutsDown")[0] for k in P.DEATHS]
    a = [(r[..., 3] > 200, s[..., 3] > 0) for r, s in zip(real, shots)]
    print(name, "same outline %.0f%%" % (100 * np.mean([(x & y).sum() / (x | y).sum() for x, y in a])))
    rows.append((label, [cell(s) for s in shots]))
w, h = CELL[0] * SCALE, CELL[1] * SCALE
sheet = Image.new("RGB", (LABEL + w * len(real), (h + 6) * len(rows)), (20, 20, 22)); d = ImageDraw.Draw(sheet)
font = ImageFont.truetype("arial.ttf", 26)
for i, (label, cells) in enumerate(rows):
    y = i * (h + 6); d.rectangle((0, y, sheet.width, y + h), fill=(72, 70, 74)); d.text((14, y + h // 2 - 16), label, font=font, fill=(235, 235, 235))
    for j, c in enumerate(cells): sheet.paste(c, (LABEL + j * w, y), c)
sheet.save(P.OUT / "bases" / "compare.png"); print("wrote", P.OUT / "bases" / "compare.png", sheet.size)
