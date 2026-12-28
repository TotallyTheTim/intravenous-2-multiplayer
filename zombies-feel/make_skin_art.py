"""Art for skin.lua: the inhaler and the paper that hints are written on. python make_skin_art.py -> files/skin/*.png"""
import math, random
from pathlib import Path
from PIL import Image, ImageDraw
OUT = Path(__file__).parent / "files" / "skin"; OUT.mkdir(exist_ok=True)
# same palette and helpers as make_hud_art.py, copied: importing it would redraw all of its art
PAPER, STEEL = (206, 192, 150, 255), [(38, 40, 38), (64, 66, 62), (98, 100, 94), (146, 148, 138)]
PLASTIC = [(58, 62, 56), (92, 96, 84), (128, 130, 112), (160, 158, 136)]; LIQUID = [(62, 88, 92), (92, 124, 128), (120, 150, 156), (164, 186, 186)]
BLOOD, DRY = (112, 14, 14, 255), (70, 12, 12, 255)
def new(w, h): return Image.new("RGBA", (w, h), (0, 0, 0, 0))
def shade(p, x0, x1, y, ramp): # one lit row of an upright cylinder
    for x in range(x0, x1 + 1):
        t = (x - x0) / max(1, x1 - x0); v = 1 - (t - .3) / .7 if t > .3 else .3 + .7 * t / .3
        p[x, y] = ramp[min(len(ramp) - 1, int(max(0, v) * len(ramp)))] + (255,)
def outline(im):
    p = im.load(); o = im.copy(); q = o.load()
    for y in range(im.height):
        for x in range(im.width):
            if p[x, y][3] == 0 and any(0 <= x + a < im.width and 0 <= y + b < im.height and p[x + a, y + b][3] for a in (-1, 0, 1) for b in (-1, 0, 1)): q[x, y] = (0, 0, 0, 255)
    return o
def wear(im, seed, n, dark):
    r = random.Random(seed); p = im.load()
    for _ in range(n):
        x, y = r.randrange(im.width), r.randrange(im.height)
        for q in range(r.randint(1, 3)):
            if x + q < im.width and p[x + q, y][3] > 200: a = p[x + q, y]; p[x + q, y] = tuple((a[i] * 2 + dark[i]) // 3 for i in range(3)) + (255,)
def splat(im, seed, cx, cy, r, c, n): # only sticks to what is there
    g = random.Random(seed); m = new(*im.size); d = ImageDraw.Draw(m); d.ellipse([cx - r * .5, cy - r * .45, cx + r * .5, cy + r * .45], fill=c)
    for _ in range(n):
        a, q = g.random() * 6.28, r * g.random() ** .6; s = max(0, (1 - q / r) * r * .22); x, y = cx + math.cos(a) * q, cy + math.sin(a) * q * .8
        d.ellipse([x - s, y - s, x + s, y + s], fill=c)
    p, q = im.load(), m.load()
    for y in range(im.height):
        for x in range(im.width):
            if q[x, y][3] and p[x, y][3]: p[x, y] = q[x, y]

# ---- inhaler, 36 x 42: frame 0 empty, frame 1 full. skin.lua lays the bottom part of the second over the first
WX, WY, WW, WH = 9, 18, 9, 20 # the window; WY and WH also in skin.lua
def inhaler(full):
    im = new(36, 42); p = im.load(); d = ImageDraw.Draw(im)
    for y in range(2, 13): # canister
        k = 2 if y == 2 else 1 if y in (3, 6) else 0; shade(p, 7 + k, 20 - k, y, STEEL)
    for y in range(12, 41): shade(p, 4 if y < 16 else 5, 23 if y < 16 else 22, y, PLASTIC) # boot, with a thicker rim
    d.line([(5, 16), (22, 16)], fill=PLASTIC[0] + (255,))
    for x in range(22, 33): # mouthpiece: drops away from the boot, flares at the end, dark inside
        top = 22 + (x - 22) // 2 if x < 30 else 25
        for y in range(top, 41):
            v = (y - top) / (40 - top); p[x, y] = PLASTIC[3 if v < .14 else 2 if v < .45 else 1 if v < .8 else 0] + (255,)
    for y in range(26, 40): p[31, y] = p[32, y] = (24, 24, 22, 255)
    d.line([(33, 26), (33, 39)], fill=PLASTIC[1] + (255,)); d.line([(23, 23), (23, 40)], fill=PLASTIC[0] + (255,))
    splat(im, 5, 28, 39, 6, BLOOD, 18); splat(im, 9, 8, 13, 5, DRY, 14); d.line([(19, 13), (19, 17)], fill=BLOOD); d.line([(20, 13), (20, 21)], fill=DRY)
    wear(im, 3, 90, (30, 24, 16))
    d.rectangle([WX - 1, WY - 1, WX + WW, WY + WH], fill=(26, 27, 25, 255)); d.rectangle([WX, WY, WX + WW - 1, WY + WH - 1], fill=(44, 44, 40, 255))
    if full:
        for y in range(WY, WY + WH): shade(p, WX, WX + WW - 1, y, LIQUID)
    for i in range(1, 4): d.line([(WX + WW - 3, WY + i * 5 - 1), (WX + WW - 1, WY + i * 5 - 1)], fill=(24, 25, 23, 255) if full else (110, 110, 100, 255))
    d.line([(WX + 1, WY + 2), (WX + 1, WY + 7)], fill=(196, 208, 204, 255) if full else (84, 84, 78, 255)) # glass
    return outline(im)
s = new(72, 42); s.paste(inhaler(False), (0, 0)); s.paste(inhaler(True), (36, 0)); s.save(OUT / "inhaler.png")

# ---- note, 640 x 160: hints use its four corners, so what matters sits within 18 px of the top and bottom edge
def note():
    W, H = 640, 160; r = random.Random(11); im = new(W, H); p = im.load()
    def edge(n, amp): # a torn edge wanders, and is flat where the halves meet
        out, v = [], 0
        for i in range(n):
            if r.random() < .3: v = max(0, min(amp, v + r.choice((-1, 1))))
            out.append(1 + v)
        return out
    top, bot, le, ri = edge(W, 1), edge(W, 2), edge(H, 1), edge(H, 4)
    for y in range(H):
        for x in range(W):
            if top[x] <= y < H - bot[x] and le[y] <= x < W - ri[y]:
                rim = y == H - bot[x] - 1 or x == W - ri[y] - 1
                p[x, y] = (164, 148, 108, 255) if rim else PAPER
    wear(im, 6, 2600, (120, 96, 60))
    d = ImageDraw.Draw(im)
    d.polygon([(0, 0), (9, 0), (0, 9)], fill=(0, 0, 0, 0)); d.polygon([(1, 9), (9, 1), (9, 9)], fill=(168, 152, 112, 255)) # dog-ear
    splat(im, 21, W - 6, H - 6, 10, BLOOD, 26); splat(im, 4, 7, H - 6, 9, DRY, 16)
    return outline(im)
note().save(OUT / "note.png")
