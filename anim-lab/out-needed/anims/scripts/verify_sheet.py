import json, sys
from PIL import Image, ImageDraw
from common import *
d = json.load(open(ANIMS / "anims.json"))["animations"]
rows = []
for x in d:
    if x["rating"] != "close" or x["who"] != sys.argv[1]: continue
    g = Image.open(ANIMS / x["game"]["src"]).convert("RGBA")
    o = Image.open(ANIMS / x["clips"][0]["picture"]["src"]).convert("RGBA")
    im = Image.new("RGBA", (max(g.width, o.width), g.height + o.height), (90, 92, 100, 255)); im.alpha_composite(g, (0, 0)); im.alpha_composite(o, (0, g.height))
    im = im.resize((im.width * 2, im.height * 2), Image.NEAREST); ImageDraw.Draw(im).text((2, 1), x["shown"] + " / " + x["clips"][0]["id"], fill=(255, 255, 0)); rows.append(im)
W = max(r.width for r in rows); per = 8
for p in range(0, len(rows), per):
    part = rows[p:p + per]; half = (len(part) + 1) // 2
    H = max(sum(r.height + 6 for r in part[:half]), sum(r.height + 6 for r in part[half:]))
    s = Image.new("RGB", (2 * W + 8, H), (200, 60, 60))
    for c, col in enumerate((part[:half], part[half:])):
        y = 0
        for r in col: s.paste(r, (c * (W + 8), y)); y += r.height + 6
    s.save(ANIMS / "work" / f"verify_{sys.argv[1]}_{p // per}.png")
print(len(rows))
