"""swarm/cloth/out/*.rgb (from film.lua) -> out/cloth.gif, 600 px wide."""
import pathlib
from PIL import Image, ImageDraw, ImageFont
HERE = pathlib.Path(__file__).resolve().parent; OUT = HERE / "out"
CW, CH, GW = 400, 360, 66
TEXT = {"strap": "one shoulder strap shot: the carrier sags", "both": "both shoulder straps: it folds down", "gone": "sides shot too: it drops off",
        "hat": "head hit: the cap is knocked off and lies",
        "open": "shot: the open shirt splays as he drops", "cap": "the fall itself costs him his cap"}
font = ImageFont.truetype("C:/Windows/Fonts/arialbd.ttf", 22); small = ImageFont.truetype("C:/Windows/Fonts/arial.ttf", 15)
frames = []
for f in sorted(OUT.glob("*.rgb")):
    raw = f.read_bytes(); tag = f.stem.split("_", 1)[1]
    close = Image.frombytes("RGB", (CW, CH), raw[:CW * CH * 3]); game = Image.frombytes("RGB", (GW, GW), raw[CW * CH * 3:])
    im = Image.new("RGB", (600, 34 + CH), (28, 26, 28)); d = ImageDraw.Draw(im)
    d.text((10, 6), TEXT[tag], font=font, fill=(240, 230, 220))
    im.paste(close, (0, 34)); im.paste(game.resize((GW * 3, GW * 3), Image.NEAREST), (401, 34 + 70))
    d.text((406, 34 + 70 + GW * 3 + 4), "as in game (from above, x3)", font=small, fill=(190, 180, 175))
    if tag not in ("hat", "open", "cap"): d.text((6, 34 + CH - 20), "carrier tinted olive here only", font=small, fill=(190, 180, 175))
    frames.append(im)
pal = Image.new("RGB", (600, (34 + CH) * 6))
for i, k in enumerate(range(0, len(frames), max(1, len(frames) // 6))):
    if i < 6: pal.paste(frames[k], (0, i * (34 + CH)))
pal = pal.quantize(255, method=Image.MEDIANCUT)
q = [f.quantize(palette=pal, dither=Image.Dither.NONE) for f in frames]
q[0].save(OUT / "cloth.gif", save_all=True, append_images=q[1:], duration=[66] * (len(q) - 1) + [1500], loop=0, optimize=True)
print(len(frames), "frames", (OUT / "cloth.gif").stat().st_size // 1024, "KB", OUT / "cloth.gif")
