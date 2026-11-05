# 07_guns.gif for the Workshop page: the five gun families (Sean) idling, firing and reloading, on a floor tiled from
# the game's own bs_floors_walls sheet, labelled in the game's HUD font (b1.ttf). python make_guns_gif.py
# Needs the game files extracted to pixelart-bench/reference/game (textures/spritesheets, fonts): local only.
import random
from PIL import Image, ImageDraw, ImageFont
from make_media import FAMS, FIRE, HERE, bbox, seq

REF = HERE.parents[2] / "pixelart-bench/reference/game"
SCALE, PAD, PW, TOP = 4, 6, 170, 36
# the dark grey tile_8 set, mostly plain with a few cracked ones (the light and quartered ones are other rooms)
FLOOR = [f"tile_8_{n}" for n in (17, 20, 22, 24, 29, 30, 39, 41, 42, 47, 17, 20, 29, 41, 32, 40)]


def tiles(names):
    sheet = Image.open(REF / "textures/spritesheets/bs_floors_walls.png").convert("RGB")
    quads = {}
    for line in (REF / "textures/spritesheets/bs_floors_walls.txt").read_text().splitlines():
        name, _, rest = line.partition("=")
        quads[name.strip()] = tuple(map(int, rest.split()))
    return [sheet.crop((x, y, x + w, y + h)) for x, y, w, h in (quads[n] for n in names)]


def floor(w, h):
    plain = tiles(FLOOR)
    rnd = random.Random(7)
    small = Image.new("RGB", (-(-w // (16 * SCALE)) * 16, -(-h // (16 * SCALE)) * 16))
    for x in range(0, small.width, 16):
        for y in range(0, small.height, 16):
            small.paste(rnd.choice(plain), (x, y))
    return small.resize((small.width * SCALE, small.height * SCALE), Image.NEAREST).crop((0, 0, w, h))


def label(text):
    """b1 at the HUD's 9 px size, 1-bit, with the HUD's dark drop shadow, scaled like the sprites"""
    f = ImageFont.truetype(str(REF / "fonts/b1.ttf"), 9)
    w, h = int(f.getlength(text)) + 3, 14
    im = Image.new("RGBA", (w, h))
    d = ImageDraw.Draw(im)
    d.fontmode = "1"
    d.text((1, 2), text, (20, 18, 24, 255), font=f)
    d.text((0, 1), text, (240, 236, 226, 255), font=f)
    return im.resize((w * 2, h * 2), Image.NEAREST)


def main():
    panels = [(c, seq(f, "sean", [("idle_breathe", 1, ""), ("aim", 300, "")] + FIRE +
                      [("aim", 300, ""), ("reload", 1, ""), ("aim", 600, "")])) for f, c in FAMS]
    x0, y0, x1, y1 = bbox([s for _, s in panels])
    sw = int(x1 - x0 + 2 * PAD) * SCALE
    W, H = PW * len(panels), int(y1 - y0 + 2 * PAD) * SCALE + TOP
    bg = floor(W, H)
    for k, (c, _) in enumerate(panels):
        lb = label(c)
        bg.paste(lb, (k * PW + (PW - lb.width) // 2, 6), lb)
    n, ref = max(len(s) for _, s in panels), panels[0][1]
    imgs, durs, t_exact, t_done = [], [], 0.0, 0
    for i in range(n):
        img = bg.copy()
        for k, (_, s) in enumerate(panels):
            im, (ox, oy), *_ = s[min(i, len(s) - 1)]
            w, h = im.size
            big = im.resize((w * SCALE, h * SCALE), Image.NEAREST)
            px = k * PW + (PW - sw) // 2 + round((-x0 + PAD - w / 2 - ox) * SCALE)
            img.paste(big, (px, TOP + round((-y0 + PAD - h / 2 - oy) * SCALE)), big)
        imgs.append(img)
        t_exact += ref[min(i, len(ref) - 1)][2]  # GIF delays are 10 ms steps: keep real time overall
        end = int(round(t_exact / 10) * 10)
        durs.append(max(20, end - t_done))
        t_done += durs[-1]
    pal = imgs[0].quantize(colors=255, method=Image.Quantize.MEDIANCUT, dither=Image.Dither.NONE)
    q = [im.quantize(palette=pal, dither=Image.Dither.NONE) for im in imgs]
    path = HERE / "gifs/07_guns.gif"
    q[0].save(path, save_all=True, append_images=q[1:], duration=durs, loop=0, optimize=True, disposal=1)
    print(f"{path.name}: {W}x{H}, {n} frames, {sum(durs) / 1000:.1f} s, {path.stat().st_size / 1e6:.2f} MB")


if __name__ == "__main__":
    main()
