from PIL import Image, ImageDraw
O = "out/operator/"; s = Image.new("RGB", (1800, 2 * 560), (38, 40, 48)); d = ImageDraw.Draw(s)
for r, (label, files) in enumerate((("too thick", ["out/before_slim/view_front_thick.png", "out/before_slim/view_angle_thick.png", "out/before_slim/view_side_thick.png"]),
                                    ("now", [O + "view_now_front.png", O + "view_now_angle.png", O + "view_now_side.png"]))):
    d.text((10, r * 560 + 8), label, fill=(230, 230, 230)); bg = Image.new("RGBA", (1800, 530), (92, 96, 108, 255))
    for k, f in enumerate(files):
        if f: bg.alpha_composite(Image.open(f).convert("RGBA").crop((60, 40, 360, 305)).resize((600, 530), Image.LANCZOS), (k * 600, 0))
    s.paste(bg, (0, r * 560 + 28))
s.save(O + "vest_compare.png")
