"""Every building houses.lua H.build finds on a level: rooms shaded per building (hatched = open-fronted, found
by roof or enclosure), doors (red) and openings (orange, with width) as entrances."""
import sys
from PIL import Image, ImageDraw, ImageFont
import house, view
from sim import Sim

COLS = [(255, 90, 90), (90, 200, 255), (255, 200, 60), (180, 120, 255), (90, 255, 140), (255, 140, 220), (120, 255, 255), (255, 160, 90)]


def one(mp):
    s = Sim(mp, tactics=True)
    b0 = next(b for b in s.geo["bodies"] if b.get("cls") == "goon")
    s.add("gx", b0["x"], b0["y"])
    raw = s.L.run(r'''local B = SIM.tactics.buildings(game.worldObject) local o = {}
for k, b in ipairs(B.buildings or B) do
  for _, r in ipairs(b.rooms) do o[#o + 1] = "R " .. k .. " " .. (r.openFront and 1 or 0) .. " " .. table.concat(r.tiles, ",") end
  for _, en in ipairs(b.entrances) do local e = en.door
    o[#o + 1] = string.format("E %d %s %.1f %.1f %d", k, e.opening and "open" or "door", e.x, e.y, e.width or 48) end
end
return table.concat(o, "\n")''').decode().split("\n")
    W = s.map["width"]
    img = view.background(mp)
    sc = min(1.0, 2400 / max(img.size))
    img = img.resize((int(img.width * sc), int(img.height * sc)), Image.LANCZOS)
    ov = Image.new("RGBA", img.size, (0, 0, 0, 0))
    od = ImageDraw.Draw(ov)
    h = 8 * sc
    stats = {"b": set(), "open": 0, "doors": 0, "openings": 0}
    for r in raw:
        p = r.split(" ")
        if p[0] == "R":
            k, of = int(p[1]), p[2] == "1"
            stats["b"].add(k)
            stats["open"] += of
            col = COLS[k % len(COLS)]
            for t in p[3].split(","):
                i = int(t)
                x, y = ((i % W) * 16 - 8) * sc, ((i // W) * 16 - 8) * sc
                od.rectangle([x - h, y - h, x + h, y + h], fill=col + ((60 if of else 95),))
                if of and (i // W + i % W) % 3 == 0:
                    od.line([x - h, y + h, x + h, y - h], fill=col + (200,), width=1)
    img.alpha_composite(ov)
    d = ImageDraw.Draw(img)
    try:
        font = ImageFont.truetype("consola.ttf", 12)
    except OSError:
        font = ImageFont.load_default()
    for r in raw:
        p = r.split(" ")
        if p[0] == "E":
            x, y = float(p[3]) * sc, float(p[4]) * sc
            if p[2] == "door":
                stats["doors"] += 1
                d.rectangle([x - 4, y - 4, x + 4, y + 4], outline=(255, 40, 40, 255), width=2)
            else:
                stats["openings"] += 1
                d.ellipse([x - 6, y - 6, x + 6, y + 6], outline=(255, 150, 0, 255), width=3)
                d.text((x + 7, y - 6), f"{int(p[5]) // 16}t", fill=(255, 200, 80, 255), font=font, stroke_width=2, stroke_fill=(0, 0, 0, 255))
    d.text((8, 8), f"{mp}: {len(stats['b'])} buildings ({stats['open']} open-fronted rooms), {stats['doors']} door entrances (red), "
                   f"{stats['openings']} openings (orange, width in tiles)", fill=(255, 255, 255, 255), font=font, stroke_width=2, stroke_fill=(0, 0, 0, 255))
    out = house.HERE.parent / "out" / f"buildings_{mp}.png"
    img.convert("RGB").save(out)
    print(mp, len(stats["b"]), "buildings,", stats["open"], "open rooms,", stats["doors"], "doors,", stats["openings"], "openings ->", out)


if __name__ == "__main__":
    for mp in sys.argv[1:] or ["iv1_3", "iv2_map3"]:
        one(mp)
