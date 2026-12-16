import json, sys, pathlib
from PIL import Image, ImageDraw
HERE = pathlib.Path(__file__).resolve().parent.parent
cat = json.load(open(HERE / "out" / "catalog.json"))
def frame(name, i):
    for a, d in cat.items():
        if name in d:
            x, y, w, h = d[name][sorted(d[name], key=int)[i]]
            return Image.open(HERE / "raw" / f"textures__spritesheets__{a}.png").convert("RGBA").crop((x, y, x + w, y + h))
S = 14; ims = []
for n, i in (("bandit1_death_2", -1), ("bandit1_death_5", -1), ("bandit1_death_7", -1), ("bandit1_unarmed_idle", 0), ("bandit1_unarmed_run", 3), ("bandit1_p89_idle_breathe", 0)):
    f = frame(n, i); w, h = f.size; c = Image.new("RGBA", (w * S + 30, h * S + 30), (110, 110, 115, 255)); c.paste(f.resize((w * S, h * S), Image.NEAREST), (30, 30), f.resize((w * S, h * S), Image.NEAREST))
    d = ImageDraw.Draw(c)
    for x in range(0, w + 1, 2): d.line([(30 + x * S, 24), (30 + x * S, 30)], fill=(255,) * 4); d.text((30 + x * S - 3, 8), str(x), fill=(255,) * 4)
    for y in range(0, h + 1, 2): d.line([(24, 30 + y * S), (30, 30 + y * S)], fill=(255,) * 4); d.text((4, 30 + y * S - 5), str(y), fill=(255,) * 4)
    ims.append(c); print(n, w, h)
o = Image.new("RGBA", (sum(i.width + 14 for i in ims), max(i.height for i in ims)), (30, 30, 30, 255)); x = 0
for i in ims: o.paste(i, (x, 0)); x += i.width + 14
o.save(sys.argv[1]); print(o.size)
