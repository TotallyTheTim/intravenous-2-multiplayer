"""python -B film.py <scene>: out/gore/film frames, today's version left and the new one right -> <scene>.webp (moving), <scene>_sheet.png, <scene>_close.png"""
import sys, pathlib
from PIL import Image, ImageDraw
OUT = pathlib.Path(__file__).resolve().parent.parent / "out" / "gore" / "film"
scene, Z = sys.argv[1], 3
def load(tag, c=""):
    fs = sorted(f for f in OUT.glob(f"{tag}_{c}*.rgba") if f.stem.rsplit("_", 1)[1].startswith("c") == bool(c))
    r = []
    for f in fs:
        b = f.read_bytes(); n = int((len(b) / 4) ** .5); r.append(Image.frombytes("RGBA", (n, n), b).convert("RGB"))
    return r
A, B = load(scene + "_old"), load(scene + "_new")
n = A[0].width; k = min(len(A), len(B))
labels = (OUT / f"{scene}_new.txt").read_text(encoding="utf8").split("\n")
def pair(i, z):
    im = Image.new("RGB", (n * z * 2 + 6, n * z), "white")
    im.paste(A[i].resize((n * z,) * 2, 0), (0, 0)); im.paste(B[i].resize((n * z,) * 2, 0), (n * z + 6, 0)); return im
film = [pair(i, Z) for i in range(k)]
film[0].save(OUT / f"{scene}.webp", save_all=True, append_images=film[1:], duration=50, loop=0, lossless=True)
ends = [i for i in range(k) if i == k - 1 or labels[i] != labels[i + 1]]
pick = sorted({j for a, b in zip([0] + [e + 1 for e in ends[:-1]], ends) for j in (a + 1, a + 4, a + 9, b) if j <= b}) if "--all" in sys.argv else ends
sheet = Image.new("RGB", (film[0].width * 2 + 10, (len(pick) + 1) // 2 * (film[0].height + 20)), "white")
d = ImageDraw.Draw(sheet)
for q, i in enumerate(pick):
    x, y = q % 2 * (film[0].width + 10), q // 2 * (film[0].height + 20)
    sheet.paste(film[i], (x, y + 18)); d.text((x + 4, y + 3), f"{i} {labels[i]}", fill="black")
sheet.save(OUT / f"{scene}_sheet.png"); print(k, pick, len(load(scene + "_new", "c")))
