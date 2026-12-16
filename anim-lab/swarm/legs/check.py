"""Leg checks and clip-against-IK gifs, offline. python swarm\\legs\\check.py [--no-gifs]  (exit 1 = a check failed)"""
import json, math, subprocess, sys
from pathlib import Path
from PIL import Image, ImageDraw, ImageFont

HERE = Path(__file__).resolve().parent
LAB = HERE.parents[1]
MOD = LAB / "mod" / "um_player3d" / "files"
OUT = HERE / "out"
COL = {"L": (50, 110, 215), "R": (215, 70, 55), "": (70, 70, 70)}
BONES = [("Hips", "Chest"), ("Chest", "Neck"), ("Neck", "Head")]
for s in "LR":
    BONES += [("Chest", "UpperArm." + s), ("UpperArm." + s, "ForeArm." + s), ("ForeArm." + s, "Hand." + s),
              ("Hips", "UpperLeg." + s), ("UpperLeg." + s, "LowerLeg." + s), ("LowerLeg." + s, "Foot." + s)]
W, SH, TH = 298, 250, 230


def world(f, p):
    c, s = math.cos(f["rot"]), math.sin(f["rot"])
    return (f["x"] - c * p[0] - s * p[1], f["y"] - s * p[0] + c * p[1])


def panel(f, key, view, dist):
    h = SH if view == "side" else TH
    im = Image.new("RGB", (W, h), (238, 236, 230))
    d = ImageDraw.Draw(im)
    j = f[key]
    if view == "side":          # seen from his right, forward to the right; ticks = the ground going by
        k = 5.4
        gy = h - 22
        pt = lambda n: (W / 2 - j[n][1] * k, gy - j[n][2] * k)
        d.line([(0, gy + 8), (W, gy + 8)], fill=(150, 145, 135))
        for i in range(-5, 6):
            x = W / 2 + (i * 10 - dist % 10) * k
            d.line([(x, gy + 8), (x, gy + 16)], fill=(150, 145, 135), width=2)
        order = sorted(BONES, key=lambda b: j[b[0]][0] + j[b[1]][0])      # his left (+x) is farther: first
        order.reverse()
    else:                       # as on the game screen, camera over him
        k = 5.6
        def pt(n):
            x, y = world(f, j[n])
            return (W / 2 + (x - f["x"]) * k, h / 2 + (y - f["y"]) * k)
        for i in range(-5, 6):
            x = W / 2 + (i * 10 - f["x"] % 10) * k
            y = h / 2 + (i * 10 - f["y"] % 10) * k
            d.line([(x, 0), (x, h)], fill=(218, 215, 206))
            d.line([(0, y), (W, y)], fill=(218, 215, 206))
        order = sorted(BONES, key=lambda b: j[b[0]][2] + j[b[1]][2])
        order = [b for b in order if "Leg" not in b[1] and "Foot" not in b[1]]
        order = [b for b in BONES if "Leg" in b[1] or "Foot" in b[1]] + order
    for a, b in order:
        side = b[-1] if b[-2] == "." else ""
        leg = "Leg" in b or "Foot" in b
        upper = not leg
        col = COL[side] if not upper else tuple((c + 238 * 1) // 2 for c in COL[side])
        d.line([pt(a), pt(b)], fill=col, width=6 if not upper else 3)
        if not upper:
            x, y = pt(b)
            d.ellipse([x - 4, y - 4, x + 4, y + 4], fill=col)
    hx, hy = pt("Head")
    d.ellipse([hx - 11, hy - 11, hx + 11, hy + 11], outline=(130, 130, 130), width=2)
    down = f["down" if key == "ik" else "cdown"]
    for i, q in enumerate("LR"):
        x, y = pt("Foot." + q)
        if view == "top":       # the toes' end of the foot
            d.ellipse([x - 7, y - 7, x + 7, y + 7], outline=COL[q], width=3)
        if down[i]:
            d.rectangle([x - 4, y - 4, x + 4, y + 4], fill=(20, 20, 20))
    if view == "top":
        d.polygon([(W - 20, 8), (W - 27, 22), (W - 13, 22)], fill=(120, 120, 120)) if False else None
        c, s = math.sin(f["rot"]), -math.cos(f["rot"])
        d.line([(24, 24), (24 + c * 16, 24 + s * 16)], fill=(40, 40, 40), width=3)
        d.ellipse([21 + c * 16, 21 + s * 16, 27 + c * 16, 27 + s * 16], fill=(40, 40, 40))
    return im


def gif(sc, path):
    try:
        font = ImageFont.truetype("arialbd.ttf", 19)
    except OSError:
        font = ImageFont.load_default()
    out, dist, last = [], 0.0, None
    for f in sc["frames"]:
        if last:
            fx, fy = math.sin(f["rot"]), -math.cos(f["rot"])
            dist += (f["x"] - last["x"]) * fx + (f["y"] - last["y"]) * fy
        last = f
        im = Image.new("RGB", (600, 62 + SH + TH), (90, 86, 80))
        d = ImageDraw.Draw(im)
        d.text((8, 5), "%s: %s (half speed)" % (sc["who"], sc["name"]), fill="white", font=font)
        d.text((8, 33), "CLIP (the 3D animation)", fill="white", font=font)
        d.text((310, 33), "IK (new legs)", fill="white", font=font)
        for col, key in enumerate(("clip", "ik")):
            im.paste(panel(f, key, "side", dist), (col * 302, 60))
            im.paste(panel(f, key, "top", dist), (col * 302, 62 + SH))
        out.append(im)
    out[0].save(path, save_all=True, append_images=out[1:], duration=66, loop=0)


SHOW = {"player": ["walk", "run", "backpedal", "strafe left", "diagonal", "turn on the spot", "start and stop", "carry a body"],
        "goon": ["walk", "run", "strafe right"]}


def main():
    OUT.mkdir(exist_ok=True)
    r = subprocess.run([sys.executable, str(LAB / "out" / "anims" / "scripts" / "runlua.py"), str(HERE / "check.lua"), MOD.as_posix(),
                        HERE.as_posix(), (OUT / "results.json").as_posix()])
    if "--no-gifs" not in sys.argv:
        for sc in json.loads((OUT / "results.json").read_text()):
            if sc["name"] in SHOW[sc["who"]]:
                p = OUT / ("%s_%s.gif" % (sc["who"], sc["name"].replace(" ", "_")))
                gif(sc, p)
        print("gifs in", OUT)
    raise SystemExit(r.returncode)


if __name__ == "__main__":
    main()
