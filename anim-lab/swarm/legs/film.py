"""The player's drawn pictures from the game (leg_film.lua), placed in the world: a ground grid that stays put.
python film.py <film folder> <out folder> <suffix>"""
import sys, glob, math, os
from PIL import Image, ImageDraw
src, out, suf = sys.argv[1:4]
for tag in ("walk", "sprint", "strafe"):
    files = sorted(glob.glob(os.path.join(src, tag + "_*.png")))
    F = []
    for f in files:
        _, n, x, y, px, py, r = os.path.basename(f)[:-4].split("_")
        F.append((Image.open(f).convert("RGBA"), int(x) / 100, int(y) / 100, int(px) / 100, int(py) / 100, int(r) / 10000))
    if not F: continue
    x0 = min(a[1] for a in F) - 50; x1 = max(a[1] for a in F) + 50
    y0 = min(a[2] for a in F) - 50; y1 = max(a[2] for a in F) + 50
    k = 5
    W, H = int((x1 - x0) * k), int((y1 - y0) * k)
    frames, sheet = [], []
    for im, x, y, px, py, rot in F:
        c = Image.new("RGB", (W, H), (150, 145, 135))
        d = ImageDraw.Draw(c)
        for gx in range(int(x0 // 8 * 8), int(x1) + 8, 8):
            d.line([((gx - x0) * k, 0), ((gx - x0) * k, H)], fill=(120, 115, 105))
        for gy in range(int(y0 // 8 * 8), int(y1) + 8, 8):
            d.line([(0, (gy - y0) * k), (W, (gy - y0) * k)], fill=(120, 115, 105))
        cs, sn = math.cos(rot), math.sin(rot)
        # canvas pixel -> picture pixel
        a, b = cs / k, sn / k
        dx, dy = x0 - x, y0 - y
        data = (a, b, cs * dx + sn * dy + px, -b, a, -sn * dx + cs * dy + py)
        pic = im.transform((W, H), Image.AFFINE, data, resample=Image.NEAREST)
        c.paste(pic, (0, 0), pic)
        frames.append(c)
    frames[0].save(os.path.join(out, "ingame_%s_%s.gif" % (tag, suf)), save_all=True, append_images=frames[1:], duration=100, loop=0)
    # strip: consecutive pictures, same ground
    pick = frames[4:12]
    s = Image.new("RGB", (W * len(pick) + 6 * len(pick), H), (0, 0, 0))
    for i, p in enumerate(pick): s.paste(p, (i * (W + 6), 0))
    s.save(os.path.join(out, "strip_%s_%s.png" % (tag, suf)))
    print(tag, len(F), W, H)
