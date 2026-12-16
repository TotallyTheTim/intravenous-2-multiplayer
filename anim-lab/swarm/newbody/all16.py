src = open("page3.py").read().split("SHOW = ")[0]
exec(src)
ids = F.W.GOONS + F.W.CIVILIANS
im = Image.new("RGB", (8 * 220, 4 * 340), BG); d_ = ImageDraw.Draw(im)
for i, c in enumerate(ids):
    lib.RAMPS = np.array(COL[c]["ramps"], float); rows, mat, rel = load(NOW, c); d, P, N = view(rows, mat, rel, None)
    x, y = (i % 8) * 220, (i // 8) * 680
    im.paste(figure(rows, mat, rel, P, N, "front", 220, 340), (x, y)); im.paste(figure(rows, mat, rel, P, N, "back", 220, 340), (x, y + 340))
    d_.text((x + 4, y + 2), c, font=font(14), fill=(255, 255, 255))
im.save(NEW / "all16.png")
