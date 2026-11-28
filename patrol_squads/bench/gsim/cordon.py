"""The cordon plan (houses.lua H.cordon) drawn: window posts (all, small), the picked windows with the floor each one
newly covers (one colour each), the door group, and every called goon's line to his post with the walk."""
from PIL import Image, ImageDraw, ImageFont
import house, view
from sim import Sim

CASES = [("iv1_3", 700, 1350), ("iv2_map3", 2200, 900)]
COLS = [(255, 90, 90), (90, 200, 255), (255, 200, 60), (180, 120, 255), (90, 255, 140), (255, 140, 220), (120, 255, 255), (255, 160, 90)]


def one(mp, x, y):
    s = Sim(mp, tactics=True)
    for b in s.geo["bodies"]:
        if b["type"] == "dynamic" and b.get("cls") == "goon":
            s.add(b["id"], b["x"], b["y"], 0, 80)
    raw = s.L.run(f'''local T = SIM.tactics local H = T.H game._houseManual = true
local B = T.buildings(game.worldObject) local b = H.buildingAt(B, {x}, {y})
local dry = H.plan(B, b, {{ {{ id = "a", x = 0, y = 0, gun = "SMG" }}, {{ id = "b", x = 0, y = 0, gun = "SMG" }} }}, 0, 0)
local last = dry.rooms[#dry.rooms]
local push = T.startClear(last.cx, last.cy, 8) -- only for who is called
local team, byk = {{}}, {{}}
for _, g in ipairs(push.all) do local gx, gy = g:getCenter() team[#team + 1] = {{ id = g.id, x = gx, y = gy }} byk[#team] = g end
local c = H.cordon(B, b, team, function(k, px, py) return T.walkDist(byk[k], px, py) end)
local o = {{ string.format("F %d %d", c.floor, c.covered) }}
for _, w in ipairs(c.windows) do o[#o + 1] = string.format("W %.1f %.1f %.1f %.1f %d %s", w.x, w.y, w.wx, w.wy, w.n, w.picked and "1" or "0") end
for pi, p in ipairs(c.posts) do
  local who = {{}} for _, h in ipairs(p.who) do who[#who + 1] = h.id .. "=" .. string.format("%.0f", h.d) end
  local cov = {{}} if p.kind == "window" then for t in pairs(p.cover) do cov[#cov + 1] = t end end
  o[#o + 1] = string.format("P %s %.1f %.1f %.1f %.1f %d %d %s | %s", p.kind, p.x, p.y, p.wx, p.wy, p.count, p.added or 0, table.concat(who, ","), table.concat(cov, ","))
end
for _, t in ipairs(team) do o[#o + 1] = string.format("G %s %.1f %.1f", t.id, t.x, t.y) end
local spots, exposed = H.waitSpots(B, b, c)
for pi, p in ipairs(c.posts) do for k, sp in ipairs(spots[p] or {{}}) do o[#o + 1] = string.format("S %d %.1f %.1f %d %d %d %.0f %.0f %d %.0f", pi, sp.x, sp.y, sp.cover and 1 or 0, k, sp.best and 1 or 0, sp.dist, sp.yellow or -1, sp.shoulders, sp.score) end end
local ex = {{}} for t, w in pairs(exposed) do ex[#ex + 1] = t .. ":" .. w end o[#o + 1] = "X " .. table.concat(ex, ",")
o[#o + 1] = "T " .. table.concat(b.rooms[1] and (function() local l = {{}} for _, r in ipairs(b.rooms) do for _, i in ipairs(r.tiles) do l[#l + 1] = i end end return l end)() or {{}}, ",")
return table.concat(o, string.char(10))''').decode().split(chr(10))
    W = s.map["width"]
    cen = lambda i: ((i % W) * 16 - 8, (i // W) * 16 - 8)
    goons, posts, wins, tiles, spots, exposed, table = {}, [], [], [], [], [], []
    for r in raw:
        if r.startswith("F "):
            floor, covered = map(int, r.split()[1:])
        elif r.startswith("W "):
            wins.append(list(map(float, r.split()[1:6])) + [r.split()[6] == "1"])
        elif r.startswith("P "):
            head, cov = r[2:].split(" | ")
            p = head.split()
            who = [w.split("=") for w in p[7].split(",")] if len(p) > 7 and p[7] else []
            posts.append({"kind": p[0], "x": float(p[1]), "y": float(p[2]), "wx": float(p[3]), "wy": float(p[4]), "count": int(p[5]),
                          "added": int(p[6]), "who": who, "cover": [int(t) for t in cov.split(",") if t]})
        elif r.startswith("G "):
            p = r.split()
            goons[p[1]] = (float(p[2]), float(p[3]))
        elif r.startswith("S "):
            p = r.split()
            spots.append((int(p[1]), float(p[2]), float(p[3]), p[4] == "1", int(p[5]), p[6] == "1"))
            table.append((int(p[1]), int(p[5]), p[6] == "1", float(p[7]), float(p[8]), int(p[9]), float(p[10])))
        elif r.startswith("X "):
            exposed = [(int(t.split(":")[0]), float(t.split(":")[1])) for t in r[2:].split(",") if t]
        elif r.startswith("T "):
            tiles = [int(t) for t in r[2:].split(",") if t]
    xs = [v[0] for v in goons.values()] + [cen(t)[0] for t in tiles]
    ys = [v[1] for v in goons.values()] + [cen(t)[1] for t in tiles]
    x0, y0, x1, y1 = int(min(xs) - 100), int(min(ys) - 100), int(max(xs) + 100), int(max(ys) + 100)
    bg = view.background(mp).crop((x0, y0, x1, y1))
    sc = 1000 / max(bg.width, bg.height)
    bg = bg.resize((int(bg.width * sc), int(bg.height * sc)), Image.LANCZOS)
    ov = Image.new("RGBA", bg.size, (0, 0, 0, 0))
    od = ImageDraw.Draw(ov)
    P = lambda a, b: ((a - x0) * sc, (b - y0) * sc)
    half = 8 * sc
    wi = 0
    for p in posts:
        if p["kind"] == "window":
            col = COLS[wi % len(COLS)]
            p["col"] = col
            wi += 1
            for t in p["cover"]:
                a, b = P(*cen(t))
                od.rectangle([a - half, b - half, a + half, b + half], fill=col + (70,))
    for t, wgt in exposed:  # no-go: in view of an opening (yellow hatch; faint = only through a shut door, 25%)
        a, b = P(*cen(t))
        full = wgt >= 1
        od.rectangle([a - half, b - half, a + half, b + half], fill=(255, 200, 0, 45 if full else 18))
        od.line([a - half, b + half, a + half, b - half], fill=(255, 200, 0, 150 if full else 70), width=1)
    bg.alpha_composite(ov)
    d = ImageDraw.Draw(bg)
    try:
        font = ImageFont.truetype("consola.ttf", 13)
    except OSError:
        font = ImageFont.load_default()
    for w in wins:  # every window post (not picked: grey)
        a, b = P(w[0], w[1])
        d.ellipse([a - 4, b - 4, a + 4, b + 4], outline=(200, 200, 200, 255), width=1)
        d.text((a + 5, b - 6), str(int(w[4])), fill=(220, 220, 220, 255), font=font, stroke_width=2, stroke_fill=(0, 0, 0, 255))
    for p in posts:
        col = p.get("col", (255, 60, 60)) + (255,)
        a, b = P(p["x"], p["y"])
        for gid, dd in p["who"]:
            gx, gy = P(*goons[gid])
            d.line([gx, gy, a, b], fill=col, width=2)
            d.text(((gx + a) / 2 + 4, (gy + b) / 2 - 6), f"{gid[-2:]} {int(dd)}px", fill=(255, 255, 255, 255), font=font, stroke_width=2, stroke_fill=(0, 0, 0, 255))
        if p["kind"] == "door":
            d.rectangle([a - 9, b - 9, a + 9, b + 9], outline=col, width=3)
            d.text((a + 11, b + 4), f"DOOR x{p['count']}", fill=col, font=font, stroke_width=2, stroke_fill=(0, 0, 0, 255))
        else:
            d.ellipse([a - 8, b - 8, a + 8, b + 8], outline=col, width=3)
            d.text((a + 10, b + 4), f"+{p['added']} tiles", fill=col, font=font, stroke_width=2, stroke_fill=(0, 0, 0, 255))
    for pi, sx, sy, cov, rank, best in spots:  # waiting spots: pink = the post's best, pale = spares; label post.rank
        a, b = P(sx, sy)
        r = 6 if best else 4
        d.ellipse([a - r, b - r, a + r, b + r], fill=(255, 120, 200, 255) if best else (255, 200, 235, 180),
                  outline=(255, 255, 255, 255) if cov else (0, 0, 0, 255), width=2 if best else 1)
        d.text((a + 6, b - 7), f"{pi}.{rank}", fill=(255, 190, 230, 255) if best else (220, 200, 210, 255), font=font, stroke_width=2, stroke_fill=(0, 0, 0, 255))
    for gid, (gx, gy) in goons.items():
        a, b = P(gx, gy)
        d.ellipse([a - 5, b - 5, a + 5, b + 5], fill=(60, 255, 90, 255), outline=(0, 0, 0, 255))
    nwin = sum(1 for p in posts if p["kind"] == "window")
    d.text((8, 8), f"{mp}: {len(goons)} goons, door x{posts[0]['count']}, {nwin} windows (of {len(wins)}) see {covered}/{floor} floor tiles; grey numbers = tiles each window sees",
           fill=(255, 255, 255, 255), font=font, stroke_width=2, stroke_fill=(0, 0, 0, 255))
    out = house.HERE.parent / "out" / f"cordon_{mp}.png"
    bg.convert("RGB").save(out)
    for pi, rank, best, dist, yel, sh, sc_ in table:
        print(f"  {pi}.{rank:<2} {'BEST' if best else '    '} walk {dist:4.0f}  yellow {'-' if yel < 0 else int(yel):>4}  shoulders {sh}  score {sc_:5.0f}")
    print(mp, "spots", len(spots), "exposed tiles", len(exposed), "door x", posts[0]["count"], "windows", [(p["added"], [w[0] for w in p["who"]]) for p in posts[1:]], f"covered {covered}/{floor}", "->", out)


if __name__ == "__main__":
    for c in CASES:
        one(*c)
