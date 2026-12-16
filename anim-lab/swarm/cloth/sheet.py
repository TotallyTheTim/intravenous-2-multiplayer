import sys, pathlib
from PIL import Image
OUT = pathlib.Path(__file__).resolve().parent / "out"
im = Image.open(OUT / "cloth.gif"); idx = [int(x) for x in sys.argv[1:]] or [0, 12, 32, 45, 60, 90, 104, 115, 135, 143]
def grab(i):
    im.seek(min(i, im.n_frames - 1)); return im.convert("RGB")
W, H = grab(0).size
s = Image.new("RGB", (W * 2, H * ((len(idx) + 1) // 2)))
for k, i in enumerate(idx): s.paste(grab(i), ((k % 2) * W, (k // 2) * H))
s.save(OUT / "sheet.png")
