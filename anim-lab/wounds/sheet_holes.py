"""python -B sheet_holes.py : one shot per weapon through the real hook path, previews/20_holes.png"""
import pathlib, subprocess, sys
from PIL import Image, ImageDraw, ImageFont
HERE = pathlib.Path(__file__).resolve().parent; RAW = HERE.parent / "out" / "wounds"
r = subprocess.run([sys.executable, "-B", str(HERE / "run.py"), "preview", "holes"], capture_output=True, text=True)
counts = {l.split()[1]: tuple(map(int, l.split()[2:5])) for l in r.stdout.splitlines() if l.startswith("COUNT")}
print(r.stdout, r.stderr[-1500:])
sizes = dict(l.split() for l in (RAW / "index_holes.txt").read_text().splitlines())
def load(n): return Image.frombytes("RGBA", (int(sizes[n]),) * 2, (RAW / f"{n}.rgba").read_bytes())
F = ImageFont.truetype("C:/Windows/Fonts/arialbd.ttf", 19); S = ImageFont.truetype("C:/Windows/Fonts/arial.ttf", 16); BG = (96, 88, 84)
def paste(sheet, im, x, y, w, h, smooth):
    k = min(w / im.width, h / im.height)
    if not smooth: k = max(1, int(k))
    im = im.resize((max(1, int(im.width * k)), max(1, int(im.height * k))), Image.LANCZOS if smooth else Image.NEAREST)
    c = Image.new("RGB", (w, h), BG); c.paste(im, ((w - im.width) // 2, (h - im.height) // 2), im); sheet.paste(c, (x, y))
CASES = [("p9", "Pistol 9mm, unaimed"), ("crit", "Pistol 9mm, crit headshot"), ("p45", "Pistol .45"), ("de", "Deagle .50"), ("r556", "Rifle 5.56"),
         ("ak", "AK 7.62x39"), ("snip", "Sniper 7.62x51"), ("sg1", "Shotgun 1 m"), ("sg4", "Shotgun 4 m"), ("sg10", "Shotgun 10 m"),
         ("corpse", "9mm into a body on the floor")]
RH = 238
sheet = Image.new("RGB", (600, 30 + RH * len(CASES)), (28, 26, 28)); d = ImageDraw.Draw(sheet)
for x, t in ((8, "game pixels"), (208, "close: in"), (408, "close: out")): d.text((x, 6), t, font=F, fill=(190, 180, 175))
for i, (k, title) in enumerate(CASES):
    y = 30 + i * RH; nin, nout, big = counts[k]
    text = f"{title}: {nin} in, {nout} out" + (f", {big} big crater" if big else "")
    d.text((8, y + 3), text, font=F, fill=(240, 230, 220))
    g = load(f"h_{k}_game"); paste(sheet, g.crop(g.getbbox()), 0, y + 28, 196, RH - 30, False)
    for j, side in enumerate(("front", "back")):
        im = load(f"h_{k}_{side}").transpose(Image.ROTATE_180); b = im.getbbox()
        im = im.crop((b[0] + (b[2] - b[0]) * 0.14, b[1], b[2] - (b[2] - b[0]) * 0.14, b[1] + (b[3] - b[1]) * 0.55))
        paste(sheet, im, 200 + j * 200, y + 28, 196, RH - 30, True)
sheet.save(HERE / "previews" / "20_holes.png")
print("saved", sheet.size)
