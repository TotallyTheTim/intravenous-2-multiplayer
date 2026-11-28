"""Which called goon is nearest to the entrance door: walking distance along the game's own path (T.walkDist /
game.getPath), every called goon labelled, the nearest one's route drawn."""
import math
from PIL import Image, ImageDraw, ImageFont
import house, view
from sim import Sim

CASES = [("iv1_3", 700, 1350), ("iv2_map3", 2200, 900)]


def one(mp, x, y):
    s = Sim(mp, tactics=True)
    goons = [(b["id"], b["x"], b["y"]) for b in s.geo["bodies"] if b["type"] == "dynamic" and b.get("cls") == "goon"]
    for gid, gx, gy in goons:
        s.add(gid, gx, gy, 0, 80)
    raw = s.L.run(f'''local T = SIM.tactics game._houseManual = true
local B = T.buildings(game.worldObject) local b = T.H.buildingAt(B, {x}, {y})
local dry = T.H.plan(B, b, {{ {{ id = "a", x = 0, y = 0, gun = "SMG" }}, {{ id = "b", x = 0, y = 0, gun = "SMG" }} }}, 0, 0)
local last = dry.rooms[#dry.rooms]
local push = T.startClear(last.cx, last.cy, 8)
local e = push.plan.entrance
local o = {{ string.format("%.1f %.1f %.1f %.1f", e.x, e.y, last.cx, last.cy) }}
for _, g in ipairs(push.all) do
  local gx, gy = g:getCenter()
  local d = T.walkDist(g, e.x, e.y)
  local sx, sy = g.grid:worldToGrid(gx, gy) local ex, ey = g.grid:worldToGrid(e.x, e.y)
  local p = game.getPath(sx, sy, ex, ey) or {{}}
  local pts = {{}} for _, i in ipairs(p) do local cx, cy = g.grid:convertIndexToCoordinates(i) pts[#pts + 1] = (cx * 16 - 8) .. "," .. (cy * 16 - 8) end
  o[#o + 1] = string.format("%s %.1f %.1f %.0f %s", g.id, gx, gy, d, table.concat(pts, ";"))
end
return table.concat(o, string.char(10))''').decode().split(chr(10))
    ex, ey, px, py = map(float, raw[0].split())
    rows = []
    for r in raw[1:]:
        p = r.split()
        path = [tuple(map(float, q.split(","))) for q in (p[4].split(";") if len(p) > 4 and p[4] else [])]
        rows.append((p[0], float(p[1]), float(p[2]), float(p[3]), path))
    rows.sort(key=lambda r: r[3])
    allx = [r[1] for r in rows] + [ex, px]
    ally = [r[2] for r in rows] + [ey, py]
    x0, y0, x1, y1 = int(min(allx) - 120), int(min(ally) - 120), int(max(allx) + 120), int(max(ally) + 120)
    bg = view.background(mp).crop((x0, y0, x1, y1))
    sc = 900 / max(bg.width, bg.height)
    bg = bg.resize((int(bg.width * sc), int(bg.height * sc)), Image.LANCZOS)
    d = ImageDraw.Draw(bg)
    P = lambda a, b: ((a - x0) * sc, (b - y0) * sc)
    try:
        font = ImageFont.truetype("consola.ttf", 14)
    except OSError:
        font = ImageFont.load_default()
    best = rows[0]
    if best[4]:
        d.line([P(best[1], best[2])] + [P(*q) for q in best[4]], fill=(255, 220, 0, 255), width=3)
    for k, (gid, gx, gy, dist, path) in enumerate(rows):
        a, b = P(gx, gy)
        col = (255, 220, 0, 255) if k == 0 else (60, 255, 90, 255)
        d.ellipse([a - 7, b - 7, a + 7, b + 7], fill=col, outline=(0, 0, 0, 255))
        d.text((a + 9, b - 8), f"{gid[-2:]}: {dist:.0f}px walk (#{k + 1})", fill=(255, 255, 255, 255), font=font, stroke_width=2, stroke_fill=(0, 0, 0, 255))
    a, b = P(ex, ey)
    d.rectangle([a - 8, b - 8, a + 8, b + 8], outline=(255, 60, 60, 255), width=3)
    d.text((a + 10, b + 4), "entrance door", fill=(255, 120, 120, 255), font=font, stroke_width=2, stroke_fill=(0, 0, 0, 255))
    d.text((8, 8), f"{mp}: nearest to the door = {best[0]} ({best[3]:.0f} px walk, yellow route)", fill=(255, 255, 255, 255), font=font, stroke_width=2, stroke_fill=(0, 0, 0, 255))
    out = house.HERE.parent / "out" / f"door_nearest_{mp}.png"
    bg.convert("RGB").save(out)
    print(mp, [(r[0], round(r[3])) for r in rows], "->", out)


if __name__ == "__main__":
    for c in CASES:
        one(*c)
