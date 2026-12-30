"""python -B crop.py <scene> x0 y0 x1 y1 frame ...: enlarged pieces of the new film -> out/gore/film/crop.png"""
import sys, pathlib
from PIL import Image
O = pathlib.Path(__file__).resolve().parent.parent / "out" / "gore" / "film"
b = tuple(map(int, sys.argv[2:6])); fr = sys.argv[6:]; z = 480 // (b[2] - b[0])
w, h = (b[2] - b[0]) * z, (b[3] - b[1]) * z; c = min(3, len(fr))
s = Image.new("RGB", (c * (w + 6), -(-len(fr) // c) * (h + 6)))
for k, i in enumerate(fr):
    r = (O / f"{sys.argv[1]}_new_{int(i) + 1:03d}.rgba").read_bytes(); n = int((len(r) / 4) ** .5)
    s.paste(Image.frombytes("RGBA", (n, n), r).convert("RGB").crop(b).resize((w, h), 0), (k % c * (w + 6), k // c * (h + 6)))
s.save(O / "crop.png")
