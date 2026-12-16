"""Side-by-side of two GIFs plus three still pairs.  python compare_gif.py <before.gif> <after.gif>  -> out/operator/walk_compare.gif/.png"""
import sys
from PIL import Image, ImageSequence, ImageDraw
load = lambda f: [fr.convert("RGB") for fr in ImageSequence.Iterator(Image.open(f))]
a, b = load(sys.argv[1]), load(sys.argv[2]); W, H = a[0].width + b[0].width + 40, max(a[0].height, b[0].height) + 30
def pair(x, y):
    im = Image.new("RGB", (W, H), (38, 40, 48)); im.paste(x, (0, 30)); im.paste(y, (a[0].width + 40, 30))
    d = ImageDraw.Draw(im); d.text((10, 10), "before", fill=(220, 220, 220)); d.text((a[0].width + 50, 10), "after", fill=(220, 220, 220)); return im
f = [pair(x, y) for x, y in zip(a, b)]
f[0].save("out/operator/walk_compare.gif", save_all=True, append_images=f[1:], duration=100, loop=0)
s = Image.new("RGB", (W, H * 3), (38, 40, 48))
for k, i in enumerate((0, 4, 7)): s.paste(f[i], (0, k * H))
s.save("out/operator/walk_compare.png")
