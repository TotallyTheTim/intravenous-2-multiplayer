"""out_fade/*.rgb (from fade_film.lua) -> out_fade/fade.gif"""
import pathlib
from PIL import Image, ImageDraw, ImageFont
OUT = pathlib.Path(__file__).resolve().parent / "out_fade"
CW, CH, GW = 400, 360, 66
font = ImageFont.truetype("C:/Windows/Fonts/arialbd.ttf", 18)
TEXT = ["before: shading swaps the moment he is killed", "now: fades over 0.6 seconds"]
frames = []
for f in sorted(OUT.glob("*.rgb")):
    raw, at = f.read_bytes(), 0
    im = Image.new("RGB", (600, 2 * (CH - 40 + 28)), (28, 26, 28)); d = ImageDraw.Draw(im)
    for row in range(2):
        y = row * (CH - 40 + 28)
        close = Image.frombytes("RGB", (CW, CH), raw[at:at + CW * CH * 3]); at += CW * CH * 3
        game = Image.frombytes("RGB", (GW, GW), raw[at:at + GW * GW * 3]); at += GW * GW * 3
        d.text((10, y + 4), TEXT[row], font=font, fill=(240, 230, 220))
        im.paste(close.crop((0, 20, CW, CH - 20)), (0, y + 28))
        im.paste(game.resize((GW * 3, GW * 3), Image.NEAREST), (401, y + 28 + 50))
    frames.append(im)
pick = frames[::max(1, len(frames) // 8)][:8]
pal = Image.new("RGB", (600, pick[0].height * len(pick)))
for i, p in enumerate(pick): pal.paste(p, (0, i * p.height))
pal = pal.quantize(255, method=Image.MEDIANCUT)
q = [f.quantize(palette=pal, dither=Image.Dither.NONE) for f in frames]
dur = [90] * len(q); dur[-1] = 1500
q[0].save(OUT / "fade.gif", save_all=True, append_images=q[1:], duration=dur, loop=0)
frames[11].save(OUT / "check.png")
print(len(frames), OUT / "fade.gif")
