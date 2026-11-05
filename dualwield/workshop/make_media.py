# Workshop GIFs + preview from the 1x akimbo frames (pixelart-bench akimbo_anims), at the game's frame timing.
# python make_media.py  -> writes into this folder. Read-only on the art.
import json, pathlib
import numpy as np
from PIL import Image, ImageDraw, ImageFont

HERE = pathlib.Path(__file__).parent
ART = HERE.parents[2] / "pixelart-bench/work/sprite-forge-isabellagreco/akimbo_anims/families"
BG, GRID, TXT, DIM = (34, 37, 46), (40, 44, 54), (232, 214, 120), (150, 156, 170)
FONT = ImageFont.truetype("consolab.ttf", 16)
CHARS = [("sean", "Sean"), ("player", "Steve (masked)"), ("plyhair", "Steve (no mask)")]
FAMS = [("mk23", "MK23"), ("p89", "P89"), ("sw457", "SW457S"), ("mk4unsup", "MK4"), ("mk4sup", "MK4 supp.")]
_man = {}


def man(fam):
    if fam not in _man:
        _man[fam] = json.loads((ART / fam / "manifest.json").read_text())["states"]
    return _man[fam]


def frames(fam, ch, state, hold_ms=None):
    """[(rgba, (ox, oy), ms)] for one state; hold_ms = show frame 1 only, that long (aim)."""
    st = man(fam)[state]
    d = ART / fam / ch / state
    files = sorted(d.glob("*.png"))
    if hold_ms:
        files = files[:1]
    return [(Image.open(p).convert("RGBA"), tuple(st["offsets"][i]), hold_ms or st["frame_ms"])
            for i, p in enumerate(files)]


def seq(fam, ch, parts):
    """parts: [(state, repeats, caption)] or [("aim", ms, caption)]"""
    out = []
    for state, n, cap in parts:
        f = frames(fam, ch, state, n) if state == "aim" else frames(fam, ch, state) * n
        out += [(im, off, ms, cap) for im, off, ms in f]
    return out


def bbox(seqs):
    """union bbox (game px, relative to the actor origin) of every frame's opaque pixels"""
    x0 = y0 = 1e9
    x1 = y1 = -1e9
    for s in seqs:
        for im, (ox, oy), *_ in s:
            l, t, r, b = im.getbbox()
            w, h = im.size
            x0, y0 = min(x0, l - w / 2 - ox), min(y0, t - h / 2 - oy)
            x1, y1 = max(x1, r - w / 2 - ox), max(y1, b - h / 2 - oy)
    return x0, y0, x1, y1


def floor(w, h, scale):
    img = Image.new("RGB", (w, h), BG)
    d = ImageDraw.Draw(img)
    step = 16 * scale  # the game's floor tile
    for x in range(0, w, step):
        d.line([(x, 0), (x, h)], GRID)
    for y in range(0, h, step):
        d.line([(0, y), (w, y)], GRID)
    return img


def render(panels, scale, path, title=None, pad=6, min_w=0):
    """panels: [(label, seq)] played in sync; shorter ones hold their last frame."""
    x0, y0, x1, y1 = bbox([s for _, s in panels])
    pw, ph = int(x1 - x0 + 2 * pad) * scale, int(y1 - y0 + 2 * pad) * scale
    pw = max(pw, min_w, *(int(FONT.getlength(l)) + 20 for l, _ in panels))
    cx = (pw - int(x1 - x0 + 2 * pad) * scale) // 2  # centre the sprite in a widened panel
    top = 26 if any(l for l, _ in panels) or title else 0
    bot = 24
    W, H = pw * len(panels), ph + top + bot
    n = max(len(s) for _, s in panels)
    ref = panels[0][1]
    imgs, durs, t_exact, t_done = [], [], 0.0, 0
    for i in range(n):
        img = floor(W, H, scale)
        d = ImageDraw.Draw(img)
        for k, (label, s) in enumerate(panels):
            im, (ox, oy), ms, cap = s[min(i, len(s) - 1)]
            w, h = im.size
            big = im.resize((w * scale, h * scale), Image.NEAREST)
            px = k * pw + cx + round((-x0 + pad - w / 2 - ox) * scale)
            py = top + round((-y0 + pad - h / 2 - oy) * scale)
            img.paste(big, (px, py), big)
            if label:
                d.text((k * pw + 8, 5), label, TXT, font=FONT)
            if k:
                d.line([(k * pw, 0), (k * pw, H)], (20, 22, 28), 2)
        cap = ref[min(i, len(ref) - 1)][3]
        if title:
            d.text((8, 5), title, TXT, font=FONT)
        if cap:
            d.text((8, H - bot + 2), cap, DIM, font=FONT)
        imgs.append(img)
        # GIF delays are 10 ms steps: round the running total so the clip keeps real time
        t_exact += ref[min(i, len(ref) - 1)][2]
        end = int(round(t_exact / 10) * 10)
        durs.append(max(20, end - t_done))
        t_done += durs[-1]
    pal = imgs[0].quantize(colors=255, method=Image.Quantize.MEDIANCUT, dither=Image.Dither.NONE)
    q = [im.quantize(palette=pal, dither=Image.Dither.NONE) for im in imgs]
    q[0].save(path, save_all=True, append_images=q[1:], duration=durs, loop=0, optimize=True, disposal=1)
    print(f"{path.name}: {W}x{H}, {n} frames, {sum(durs) / 1000:.1f} s, {path.stat().st_size / 1e6:.2f} MB")


FIRE = [("fire_left", 1, "fire: left, right, left, right"), ("fire_right", 1, "fire: left, right, left, right")] * 2


def showcase(fam, ch):
    return seq(fam, ch, [("idle_breathe", 2, "idle"), ("walk", 2, "walk"), ("aim", 300, "aim")] + FIRE +
               [("aim", 300, "aim"), ("reload_empty", 1, "empty reload: two mags out, one gun at a time"),
                ("aim", 600, "")])


def main():
    out = HERE / "gifs"
    out.mkdir(exist_ok=True)
    render([("", showcase("mk23", "sean"))], 6, out / "01_showcase.gif", "Dual Wield: Sean, MK23", min_w=380)
    render([("", seq("mk23", "sean", [("aim", 400, "aim"), ("reload_empty", 1, "empty reload (game timing)"),
                                       ("aim", 800, "")]))], 6, out / "02_empty_reload.gif",
           "Empty reload: each gun in turn", min_w=380)
    render([("", seq("mk23", "sean", [("aim", 400, "aim"), ("fire_left", 1, "one shot"), ("aim", 300, ""),
                                       ("reload_half", 1, "one-gun reload"), ("aim", 800, "")]))], 6,
           out / "03_one_gun_reload.gif", "One shot, then reload: one gun", min_w=380)
    render([(c, seq("mk23", ch, [("aim", 500, ""), ("melee", 1, "melee"), ("aim", 500, ""),
                                  ("melee", 1, "melee"), ("aim", 700, "")])) for ch, c in CHARS], 5,
           out / "04_melee.gif")
    render([(c, seq("mk23", ch, [("aim", 500, ""), ("take_item", 1, "take item"), ("aim", 600, ""),
                                  ("interact", 1, "interact"), ("aim", 700, "")])) for ch, c in CHARS], 5,
           out / "05_take_interact.gif")
    render([(c, showcase("mk23", ch)) for ch, c in CHARS], 4, out / "06_characters.gif")
    render([(c, seq(f, "sean", [("idle_breathe", 1, "idle"), ("aim", 300, "aim")] + FIRE +
                    [("aim", 300, ""), ("reload", 1, "reload"), ("aim", 600, "")])) for f, c in FAMS], 4,
           out / "07_guns.gif", min_w=170)
    preview(HERE / "preview_512.png")


def preview(path, S=512):
    img = floor(S, S, 8).convert("RGBA")
    # vignette, like the co-op preview's dark frame
    yy, xx = np.mgrid[0:S, 0:S]
    v = np.clip(1.15 - np.hypot(xx - S / 2, yy - S / 2) / (S * 0.62), 0.35, 1)
    a = np.array(img).astype(float)
    a[..., :3] *= v[..., None]
    img = Image.fromarray(a.astype("uint8"))
    im = Image.open(ART / "mk23/sean/fire_left/01.png").convert("RGBA")
    im = im.crop(im.getbbox())
    sc = 9
    big = im.resize((im.width * sc, im.height * sc), Image.NEAREST)
    img.alpha_composite(big, ((S - big.width) // 2, S - big.height - 24))
    # neon title: glow (blurred thick copy) + crisp core, 1x text upscaled for pixel edges
    from PIL import ImageFilter
    for text, y, size in (("DUAL WIELD", 22, 22), ("PISTOLS", 92, 14)):
        f = ImageFont.truetype("consolab.ttf", size)
        tw = int(f.getlength(text)) + 4
        small = Image.new("L", (tw, size + 6))
        ds = ImageDraw.Draw(small)
        ds.fontmode = "1"
        ds.text((2, 0), text, 255, font=f)
        k = 3 if size > 16 else 3
        mask = small.resize((tw * k, (size + 6) * k), Image.NEAREST)
        x = (S - mask.width) // 2
        glow = Image.new("RGBA", (S, S))
        glow.paste((255, 40, 90, 255), (x, y), mask.filter(ImageFilter.MaxFilter(5)))
        img.alpha_composite(glow.filter(ImageFilter.GaussianBlur(7)))
        img.alpha_composite(glow.filter(ImageFilter.GaussianBlur(2)))
        core = Image.new("RGBA", (S, S))
        core.paste((255, 210, 220, 255), (x, y), mask)
        img.alpha_composite(core)
    img.convert("RGB").save(path, optimize=True)
    print(f"{path.name}: {S}x{S}, {path.stat().st_size / 1e3:.0f} KB")


if __name__ == "__main__":
    main()
