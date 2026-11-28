"""Who gets called for a house clear: every walking goon of the level, the team T.startClear picks (the n nearest
usable goons outside the building, no distance limit), and the circle out to the farthest one picked."""
import math, sys
from PIL import Image, ImageDraw, ImageFont
import house, view
from sim import Sim

CASES = [("iv1_3", 700, 1350), ("iv2_map3", 2200, 900)]


def one(mp, x, y, team=8):
    s = Sim(mp, tactics=True)
    goons = [(b["id"], b["x"], b["y"]) for b in s.geo["bodies"] if b["type"] == "dynamic" and b.get("cls") == "goon"]
    for gid, gx, gy in goons:
        s.add(gid, gx, gy, 0, 80)
    r = s.L.run(f'''local T = SIM.tactics game._houseManual = true
local B = T.buildings(game.worldObject) local b = T.H.buildingAt(B, {x}, {y})
local dry = T.H.plan(B, b, {{ {{ id = "a", x = 0, y = 0, gun = "SMG" }}, {{ id = "b", x = 0, y = 0, gun = "SMG" }} }}, 0, 0)
local last = dry.rooms[#dry.rooms]
local push = T.startClear(last.cx, last.cy, {team})
local o = {{ string.format("%.0f %.0f", last.cx, last.cy) }}
for _, g in ipairs(push.all) do o[#o + 1] = g.id end
return table.concat(o, " ")''').decode().split()
    px, py, picked = float(r[0]), float(r[1]), set(r[2:])
    far = max(math.dist((px, py), (gx, gy)) for gid, gx, gy in goons if gid in picked)
    R = max(far, 1000) + 120
    x0, y0 = int(max(0, px - R)), int(max(0, py - R))
    bg = view.background(mp, skip_classes=()).crop((x0, y0, int(px + R), int(py + R)))
    sc = 900 / bg.width
    bg = bg.resize((900, int(bg.height * sc)), Image.LANCZOS)
    d = ImageDraw.Draw(bg)
    P = lambda a, b: ((a - x0) * sc, (b - y0) * sc)
    try:
        font = ImageFont.truetype("consola.ttf", 14)
    except OSError:
        font = ImageFont.load_default()
    cx, cy = P(px, py)
    d.ellipse([cx - far * sc, cy - far * sc, cx + far * sc, cy + far * sc], outline=(255, 220, 0, 255), width=3)
    d.ellipse([cx - 1000 * sc, cy - 1000 * sc, cx + 1000 * sc, cy + 1000 * sc], outline=(90, 200, 255, 255), width=2)
    for gid, gx, gy in goons:
        gx2, gy2 = P(gx, gy)
        if not (0 <= gx2 <= bg.width and 0 <= gy2 <= bg.height):
            continue
        col = (60, 255, 90, 255) if gid in picked else (200, 200, 200, 255)
        d.ellipse([gx2 - 6, gy2 - 6, gx2 + 6, gy2 + 6], fill=col, outline=(0, 0, 0, 255))
        if gid in picked:
            d.text((gx2 + 8, gy2 - 7), f"{gid[-2:]} {math.dist((px, py), (gx, gy)):.0f}px", fill=(255, 255, 255, 255), font=font, stroke_width=2, stroke_fill=(0, 0, 0, 255))
    d.ellipse([cx - 7, cy - 7, cx + 7, cy + 7], fill=(255, 60, 60, 255))
    d.text((8, 8), f"{mp}: player (red), picked {len(picked)} (green), call radius 1000 px (blue), farthest called {far:.0f} px (yellow)", fill=(255, 255, 255, 255), font=font, stroke_width=2, stroke_fill=(0, 0, 0, 255))
    out = house.HERE.parent / "out" / f"recruit_{mp}.png"
    bg.convert("RGB").save(out)
    print(mp, "radius", round(far), "px; picked", sorted(picked), "->", out)
    return out


if __name__ == "__main__":
    for c in CASES:
        one(*c)
