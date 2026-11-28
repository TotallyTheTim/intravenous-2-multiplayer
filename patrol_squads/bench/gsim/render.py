"""MP4 of a sim run: the level drawn from the game's own sprites (view.background), door leaves where the Box2D
bodies are, goons as the game's bandit idle / walk frames turned to their aim. Game art is read at runtime from
intravenous2.exe; outputs stay in bench/out (local only)."""
import math, pathlib, subprocess, tempfile

from PIL import Image, ImageDraw, ImageFont

import view
from lj import game_file

HERE = pathlib.Path(__file__).parent
SHEET = "textures/spritesheets/bs_actor_animations.png"
_atlas = None
_cache = {}
# the map's weapon ids -> the bandit sprite sets (no hs2000 set: the mk23 pistol is the closest)
WEAPON_SPRITE = {"hs2000": "mk23", "sw457s": "sw457", "sawn_off_shotgun": "sawedoff", "mini_uzi": "uzi", "remington_870": "870",
                 "auto5": "auto5", "mp5": "mp5", "p89": "p89", "mk23": "mk23", "ak47": "ak", "m4": "m4", "famas": "famas"}


def _anim(name):
    """Frames of one animation (sorted by number), or None."""
    global _atlas
    if _atlas is None:
        t = game_file(SHEET.replace(".png", ".txt")).decode().splitlines()
        _atlas = {l.split(" = ")[0]: list(map(int, l.split(" = ")[1].split())) for l in t if " = " in l}
    if name not in _cache:
        ks = sorted((k for k in _atlas if k.startswith(name + "_") and k[len(name) + 1:].isdigit()), key=lambda k: int(k.rsplit("_", 1)[1]))
        im = view.sheet(SHEET)
        _cache[name] = [im.crop((_atlas[k][0], _atlas[k][1], _atlas[k][0] + _atlas[k][2], _atlas[k][1] + _atlas[k][3])) for k in ks] or None
    return _cache[name]


def goon_frames(weapon="mini_uzi", variant=1):
    """{"idle": [...], "walk": [...], "legs": [...]} for a bandit (1-4) holding that weapon. Sprites face up."""
    w = WEAPON_SPRITE.get(weapon, "mk23")
    b = f"bandit{variant}"
    out = {}
    for kind, cands in (("idle", ("idle_breathe_regular", "idle_breathe", "idle")), ("walk", ("walk_regular", "walk"))):
        for c in cands:
            fr = _anim(f"{b}_{w}_{c}")
            if fr:
                out[kind] = fr
                break
        else:
            out[kind] = _anim(f"{b}_uzi_idle_breathe_regular" if kind == "idle" else f"{b}_uzi_walk_regular")
    out["legs"] = _anim(f"{b}_legs_walk") or []
    return out


def _rot(img, s, x, y, angle_deg, oy_frac=0.62):
    ox, oy = s.width / 2, s.height * oy_frac
    pad = Image.new("RGBA", (s.width * 2, s.height * 2), (0, 0, 0, 0))
    pad.alpha_composite(s, (int(s.width - ox), int(s.height - oy)))
    r = pad.rotate(-(angle_deg + 90), resample=Image.NEAREST, center=(s.width, s.height))
    img.alpha_composite(r, (int(x - s.width), int(y - s.height)))


def draw_goon(img, x, y, angle_deg, moving, t, scale, colour=None, weapon="mini_uzi", variant=1, move_deg=None):
    fs = goon_frames(weapon, variant)
    if moving and fs["legs"]:  # legs walk where the body moves, the torso turns to the aim
        lg = fs["legs"][int(t * 14) % len(fs["legs"])]
        _rot(img, lg.resize((lg.width * scale, lg.height * scale), Image.NEAREST), x, y,
             angle_deg if move_deg is None else move_deg, 0.5)
    fr = fs["walk" if moving else "idle"]
    s = fr[int(t * (14 if moving else 8)) % len(fr)]
    _rot(img, s.resize((s.width * scale, s.height * scale), Image.NEAREST), x, y, angle_deg)
    if colour:
        d = ImageDraw.Draw(img)
        d.ellipse([x - 14 * scale, y - 14 * scale, x + 14 * scale, y + 14 * scale], outline=colour, width=2)


def render(mp, frames, bbox, out, title="", scale=2, fps=15):
    """frames: [{"t", "goons": [(id, x, y, angle, speed, colour, label)], "doors": [(jx, jy, angle, w)], "lines": [...],
    "text": str}]"""
    x0, y0, x1, y1 = bbox
    bg = view.background(mp, skip_classes=("door",)).crop((x0, y0, x1, y1))
    bg = bg.resize((bg.width * scale, bg.height * scale), Image.NEAREST)
    try:
        font = ImageFont.truetype("consola.ttf", 14)
    except OSError:
        font = ImageFont.load_default()
    tmp = pathlib.Path(tempfile.mkdtemp())
    P = lambda x, y: ((x - x0) * scale, (y - y0) * scale)
    # barrel sweep (pixels): area = the building's room floor, swept = every wedge a barrel passed over (to the wall)
    area_m = Image.new("L", bg.size, 0)
    swept_m = Image.new("L", bg.size, 0)
    ad, sd = ImageDraw.Draw(area_m), ImageDraw.Draw(swept_m)
    has_area, area_px = False, 1
    for k, f in enumerate(frames):
        for (tx, ty) in f.get("area", []):
            ax, ay = P(tx - 8, ty - 8)
            ad.rectangle([ax, ay, ax + 16 * scale - 1, ay + 16 * scale - 1], fill=255)
            has_area = True
        if f.get("area"):
            area_px = max(1, area_m.histogram()[255])
        for fan in f.get("fans", []):
            o = P(*fan[0])
            for a_, b_ in zip(fan[1:], fan[2:]):
                sd.polygon([o, P(*a_), P(*b_)], fill=255)
            if len(fan) == 2:
                sd.line([o, P(*fan[1])], fill=255, width=scale)
        img = bg.copy().convert("RGBA")
        if has_area:
            from PIL import ImageChops
            hit = ImageChops.multiply(area_m, swept_m)
            miss = ImageChops.subtract(area_m, swept_m)
            green = Image.new("RGBA", img.size, (60, 220, 90, 255))
            red = Image.new("RGBA", img.size, (240, 40, 30, 255))
            img = Image.composite(green, img, hit.point(lambda v: 60 if v else 0))
            img = Image.composite(red, img, miss.point(lambda v: 95 if v else 0))
            f["_cov"] = 100 * hit.histogram()[255] // area_px
        d = ImageDraw.Draw(img)
        for (ax, ay, bx, by) in f.get("rays", []):
            d.line([*P(ax, ay), *P(bx, by)], fill=(255, 170, 40, 220), width=2)
        for jx, jy, a, w in f.get("doors", []):
            ax, ay = P(jx, jy)
            bx, by = P(jx + math.cos(a) * w, jy + math.sin(a) * w)
            d.line([ax, ay, bx, by], fill=(150, 95, 50, 255), width=3 * scale)
            d.line([ax, ay, bx, by], fill=(205, 150, 90, 255), width=scale)
        for (ax, ay, bx, by, col) in f.get("lines", []):
            d.line([*P(ax, ay), *P(bx, by)], fill=col, width=1)
        for g in f["goons"]:
            gid, x, y, ang, spd, col, label = g[:7]
            extra = g[7] if len(g) > 7 else {}
            px, py = P(x, y)
            draw_goon(img, px, py, ang, spd > 20, f["t"], scale, col, extra.get("weapon", "mini_uzi"),
                      1 + sum(map(ord, gid)) % 4, extra.get("move"))
            if label:
                d.text((px + 14 * scale, py - 10 * scale), label, fill=(255, 255, 255, 255), font=font, stroke_width=2, stroke_fill=(0, 0, 0, 255))
        d.rectangle([0, 0, img.width, 22], fill=(0, 0, 0, 170))
        cov = f"  swept {f['_cov']}%" if "_cov" in f else ""
        d.text((6, 3), f"{title}  t={f['t']:5.1f}s{cov}  {f.get('text', '')}"[:200], fill=(255, 255, 255, 255), font=font)
        img.convert("RGB").save(tmp / f"f{k:05d}.png")
    out = pathlib.Path(out)
    out.parent.mkdir(parents=True, exist_ok=True)
    subprocess.run(["ffmpeg", "-y", "-loglevel", "error", "-framerate", str(fps), "-i", str(tmp / "f%05d.png"),
                    "-vf", "pad=ceil(iw/2)*2:ceil(ih/2)*2", "-c:v", "libx264", "-crf", "24", "-preset", "veryfast",
                    "-pix_fmt", "yuv420p", "-movflags", "+faststart", str(out)], check=True)
    for p in tmp.iterdir():
        p.unlink()
    tmp.rmdir()
    return out
