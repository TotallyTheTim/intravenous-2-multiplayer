"""out/wounds/*.rgba -> wounds/previews/*.png|gif (about 700 px wide)"""
import pathlib
from PIL import Image, ImageDraw, ImageFont
HERE = pathlib.Path(__file__).resolve().parent; RAW = HERE.parent / "out" / "wounds"; OUT = HERE / "previews"; OUT.mkdir(exist_ok=True)
sizes = dict(l.split() for f in RAW.glob("index_*.txt") for l in f.read_text().splitlines() if l)
def load(n):
    w = int(sizes[n]); return Image.frombytes("RGBA", (w, w), (RAW / f"{n}.rgba").read_bytes())
FONT = ImageFont.truetype("C:/Windows/Fonts/arialbd.ttf", 22); BG = (96, 88, 84)
def cell(n, w, h, smooth=False, box=None):
    im = load(n)
    if n.endswith(("_front", "_back")): im = im.transpose(Image.ROTATE_180)
    b = box or im.getbbox() or (0, 0, 1, 1); im = im.crop(b)
    k = min(w / im.width, h / im.height)
    if not smooth: k = max(1, int(k))
    im = im.resize((max(1, int(im.width * k)), max(1, int(im.height * k))), Image.LANCZOS if smooth else Image.NEAREST)
    c = Image.new("RGB", (w, h), BG); c.paste(im, ((w - im.width) // 2, (h - im.height) // 2), im); return c
def sheet(rows, width=720):
    """rows = [(title, [(label, image)])]"""
    H = sum(34 + max(i.height for _, i in r) + 26 for _, r in rows)
    s = Image.new("RGB", (width, H), (28, 26, 28)); d = ImageDraw.Draw(s); y = 0
    for title, r in rows:
        d.text((10, y + 6), title, font=FONT, fill=(240, 230, 220)); y += 34; x = 0
        for label, im in r:
            s.paste(im, (x, y)); d.text((x + 8, y + im.height + 1), label, font=FONT, fill=(190, 180, 175)); x += im.width + 6
        y += max(i.height for _, i in r) + 26
    return s
def row(n, extra=None):
    r = [("close: front (entry)", cell(f"{n}_front", 236, 330, True)), ("close: back (exit)", cell(f"{n}_back", 236, 330, True))]
    return r + [("game px, fallen", cell(f"{n}_game_back", 236, 330))]
sheet([("Aimed, crit: head (9mm)", row("head")), ("Aimed, no crit: heart (9mm)", row("heart")), ("Unaimed x3: nipple height (9mm)", row("unaimed"))]).save(OUT / "01_aimed_unaimed.png")
sheet([(t, [("in", cell(f"{n}_front", 172, 250, True)), ("out", cell(f"{n}_back", 172, 250, True)), ("game: on back", cell(f"{n}_game_back", 182, 250)), ("game: on face", cell(f"{n}_game_face", 176, 250))])
       for n, t in (("w22", ".22 LR (stays in)"), ("w9", "9x19"), ("w45", ".45 ACP"), ("w556", "5.56 rifle"), ("w762", "7.62x51"), ("w50", ".50 AE"), ("buck", "12G buckshot at range"))]).save(OUT / "02_weapon_classes_entry_exit.png")
sheet([("Game pixels, standing (as the game camera sees him)", [(t, cell(f"{n}_game_standing", 236, 260)) for n, t in (("head", "head"), ("heart", "heart"), ("unaimed", "unaimed"))])]).save(OUT / "03_standing_game_view.png")
def gif(name, title, out, count=14):
    frames = [load(f"{name}_{i:02d}") for i in range(1, count + 1)]
    boxes = [f.getbbox() for f in frames]
    b = (min(x[0] for x in boxes), min(x[1] for x in boxes), max(x[2] for x in boxes), max(x[3] for x in boxes))
    seq = []
    for i in range(count):
        r = [("game pixels", cell(f"{name}_{i+1:02d}", 354, 420, False, b))]
        if f"{name}_close" in sizes: r.append(("close, at rest", cell(f"{name}_close", 360, 420, True)))
        seq.append(sheet([(title, r)]))
    seq[0].save(OUT / out, save_all=True, append_images=seq[1:], duration=[120] * (count - 1) + [1800], loop=0)
    seq[-1].save(OUT / out.replace(".gif", "_end.png"))
gif("arm", "Shotgun, 1.3 m: arm comes off", "04_shotgun_arm.gif")
gif("grenade", "Grenade, 1 m", "05_grenade.gif")
gif("mine", "Mine, 1.3 m: lower legs", "06_mine.gif")
gif("burst", "Automatic fire into a dead body", "07_burst_dead_body.gif", 16)
sheet([("Game outfits: rifle holes + a lost forearm or shin", [(n, cell(f"o_{n}_front", 114, 260, True)) for n in ("police", "motor", "merc", "chef", "ped1", "bodyg")]),
       ("Same, game pixels", [(n, cell(f"o_{n}_game", 114, 200)) for n in ("police", "motor", "merc", "chef", "ped1", "bodyg")])]).save(OUT / "08_other_outfits.png")
print(sorted(p.name for p in OUT.iterdir()))
