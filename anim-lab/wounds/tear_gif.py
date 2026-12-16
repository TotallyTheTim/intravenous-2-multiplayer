"""python -B tear_gif.py rifle|arm|neck [args for preview.lua]: runs the scene and makes wounds/previews/tear_<name>.gif
(600 px wide: game pixels on top, the close view under it) and a sheet of some of its frames"""
import io, contextlib, pathlib, subprocess, sys
from PIL import Image, ImageDraw, ImageFont
HERE = pathlib.Path(__file__).resolve().parent; RAW = HERE.parent / "out" / "wounds"; OUT = HERE / "previews"
TITLES = dict(rifle="Rifle line across the chest", arm="Close shotgun: arm", neck="Close shotgun: neck")
name = sys.argv[1]
for f in RAW.glob(f"{name}_*.rgba"): f.unlink()
log = subprocess.run([sys.executable, "-B", str(HERE / "run.py"), "preview", "tear_" + name, *sys.argv[2:]], capture_output=True, text=True)
print("\n".join(l for l in log.stdout.splitlines() if not l.startswith("LABEL")))
if log.returncode: sys.exit(log.stderr)
labels = [l.split(" ", 3)[3] for l in log.stdout.splitlines() if l.startswith(f"LABEL {name} ")]
def load(n):
    data = (RAW / f"{n}.rgba").read_bytes(); w = int(round((len(data) / 4) ** 0.5))
    return Image.frombytes("RGBA", (w, w), data)
game = [load(f"{name}_{i:03d}") for i in range(1, len(labels) + 1)]
close = [load(f"{name}_c{i:03d}") for i in range(1, len(labels) + 1)]
def box(frames):
    b = [f.getbbox() for f in frames]
    x0, y0, x1, y1 = min(v[0] for v in b), min(v[1] for v in b), max(v[2] for v in b), max(v[3] for v in b)
    return max(0, x0 - 2), max(0, y0 - 2), min(frames[0].width, x1 + 2), min(frames[0].height, y1 + 2)
gb, cb = box(game), box(close)
FONT = ImageFont.truetype("C:/Windows/Fonts/arialbd.ttf", 22); SMALL = ImageFont.truetype("C:/Windows/Fonts/arialbd.ttf", 18); BG = (96, 88, 84)
def panel(im, b, height, smooth):
    im = im.crop(b); k = min(600 / im.width, height / im.height)
    if not smooth: k = max(1, int(k))
    im = im.resize((int(im.width * k), int(im.height * k)), Image.LANCZOS if smooth else Image.NEAREST)
    c = Image.new("RGB", (600, height), BG); c.paste(im, ((600 - im.width) // 2, (height - im.height) // 2), im); return c
seq = []
for i, label in enumerate(labels):
    s = Image.new("RGB", (600, 36 + 26 + 470 + 26 + 470), (28, 26, 28)); d = ImageDraw.Draw(s)
    d.text((10, 7), TITLES[name], font=FONT, fill=(240, 230, 220))
    d.text((10, 38), label, font=SMALL, fill=(235, 170, 150))
    s.paste(panel(game[i], gb, 470, False), (0, 62))
    d.text((10, 62 + 473), "above: game pixels    below: close", font=SMALL, fill=(190, 180, 175))
    s.paste(panel(close[i], cb, 470, True), (0, 62 + 470 + 26))
    seq.append(s)
pal = [f.convert("P", palette=Image.ADAPTIVE, colors=128, dither=Image.NONE) for f in seq]
gif = OUT / f"tear_{name}.gif"
pal[0].save(gif, save_all=True, append_images=pal[1:], duration=[700] + [90] * (len(pal) - 2) + [2200], loop=0, optimize=True)
pick = [seq[round(k * (len(seq) - 1) / 5)] for k in range(6)]
sheet = Image.new("RGB", (1800, seq[0].height * 2), (0, 0, 0))
for k, f in enumerate(pick): sheet.paste(f, ((k % 3) * 600, (k // 3) * seq[0].height))
sheet.resize((900, seq[0].height)).save(RAW / f"sheet_{name}.png")
print(gif, len(seq), "frames", gif.stat().st_size // 1024, "kB")
