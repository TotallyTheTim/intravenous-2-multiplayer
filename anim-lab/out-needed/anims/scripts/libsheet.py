"""All library clips from above, 8 of their 12 frames each, a few clips per picture, to choose candidates by eye."""
import time, sys
from render import *
from PIL import ImageDraw
files = sorted((ANIMS / "work" / "lib").glob("*.bin"))
t = time.time(); rows = []
for f in files:
    fr = render_clip("player", f)
    d = ANIMS / "work" / "libpng"; d.mkdir(exist_ok=True)
    strip = Image.new("RGBA", (128 * 12, 128), (90, 92, 100, 255))
    for i, a in enumerate(fr): strip.alpha_composite(Image.fromarray(a), (i * 128, 0))
    strip.save(d / f"{f.stem}.png")
    rows.append((f.stem, strip))
print(time.time() - t)
C, Z, per = 72, 3, 8
for p in range(0, len(rows), per):
    sheet = Image.new("RGBA", (110 + C * Z * 8, C * Z * per), (90, 92, 100, 255)); d = ImageDraw.Draw(sheet)
    for r, (name, strip) in enumerate(rows[p:p + per]):
        d.text((2, r * C * Z + 4), name.replace("__", "\n"), fill=(255, 255, 255)); d.line((0, r * C * Z, sheet.width, r * C * Z), fill=(40, 40, 50))
        for k, i in enumerate((0, 1, 3, 4, 6, 7, 9, 11)):
            cell = strip.crop((i * 128 + 28, 28, i * 128 + 28 + C, 28 + C)).resize((C * Z, C * Z), Image.NEAREST)
            sheet.alpha_composite(cell, (110 + k * C * Z, r * C * Z))
    sheet.convert("RGB").save(ANIMS / "work" / f"libsheet_{p // per:02d}.png")
