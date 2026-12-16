"""Compose view_model.py renders: whole body on top, boots before / after below."""
from PIL import Image, ImageDraw
O = "out/operator/"
def row(tag, names):
    ims = [Image.open(f"{O}view_{tag}_{n}.png").convert("RGBA") for n in names]
    r = Image.new("RGBA", (sum(i.width for i in ims), ims[0].height), (92, 96, 108, 255)); x = 0
    for i in ims: r.alpha_composite(i, (x, 0)); x += i.width
    return r
rows = [("model now", row("now", ["front", "angle", "side", "back"])),
        ("boots now", row("now", ["boot_front", "boot_side", "boot_angle", "boot_top"]))]
s = Image.new("RGB", (rows[0][1].width, sum(r.height + 28 for _, r in rows)), (38, 40, 48)); d = ImageDraw.Draw(s); y = 0
for label, r in rows: d.text((10, y + 8), label, fill=(230, 230, 230)); s.paste(r, (0, y + 28)); y += r.height + 28
s.save(O + "model_view.png")
