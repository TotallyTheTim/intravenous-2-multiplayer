"""Where and when push teammates collide, and how their routes met.

For every Box2D contact between two push teammates: time, place, both tasks and drill phase, and the kind of meeting
from their velocities: head-on (> 135 deg apart), crossing (45-135), same way (overtaking / closing up, < 45),
into a standing man (one under 15 px/s). The last 1.5 s of both tracks are drawn on the level map: one image per
building with every contact numbered, plus a table.

Run: py -3.12 bench/gsim/crossings.py [suite index 0-2]
"""
import collections, math, sys

from PIL import Image, ImageDraw, ImageFont

import house, sim, view

KIND_COL = {"head-on": (255, 60, 60, 255), "crossing": (255, 170, 0, 255), "same way": (80, 200, 255, 255),
            "into standing": (200, 80, 255, 255), "both standing": (160, 160, 160, 255)}
Q = """local o = {} for _, g in ipairs(SIM.push.all) do
o[#o + 1] = string.format("%s %.1f %.1f %.1f %.1f %s", g.id, g.x, g.y, g.vx or 0, g.vy or 0, (tostring(g._hcTask):gsub(" ", "_"))) end
return table.concat(o, string.char(10))"""


def kind(va, vb):
    sa, sb = math.hypot(*va), math.hypot(*vb)
    if sa < 15 and sb < 15:
        return "both standing"
    if sa < 15 or sb < 15:
        return "into standing"
    c = (va[0] * vb[0] + va[1] * vb[1]) / (sa * sb)
    ang = math.degrees(math.acos(max(-1, min(1, c))))
    return "head-on" if ang > 135 else "crossing" if ang > 45 else "same way"


def run(k):
    mp, x, y, st = house.SUITE[k]
    if st:
        house.OPT["starts"] = st
    else:
        house.OPT.pop("starts", None)
    track = collections.defaultdict(list)  # id -> [(t, x, y)]
    events = []
    orig_measure = house.measure

    def measure(s, met, hist, prev_md, dt=4 / 60):
        for r in s.L.run(Q).decode().split(chr(10)):
            p = r.split()
            track[p[0]].append((s.t, float(p[1]), float(p[2])))
        orig_measure(s, met, hist, prev_md, dt)

    orig_begin = sim.Contacts.BeginContact

    def begin(self, c):
        a, b = c.fixtureA.userData, c.fixtureB.userData
        s = self.sim
        if getattr(s, "team", None) and a in s.team and b in s.team:
            rows = {r.split()[0]: r.split() for r in s.L.run(Q).decode().split(chr(10))}
            ra, rb = rows[a], rows[b]
            va, vb = (float(ra[3]), float(ra[4])), (float(rb[3]), float(rb[4]))
            phase = s.L.run("return SIM.push.phase").decode()
            events.append({"t": s.t, "a": a, "b": b, "x": (float(ra[1]) + float(rb[1])) / 2, "y": (float(ra[2]) + float(rb[2])) / 2,
                           "ta": ra[5], "tb": rb[5], "kind": kind(va, vb), "phase": phase})
        orig_begin(self, c)

    house.measure = measure
    sim.Contacts.BeginContact = begin
    s, log = house.run(mp, x, y, 8, 70.0)
    house.measure, sim.Contacts.BeginContact = orig_measure, orig_begin
    return mp, s, events, track


def draw(mp, s, events, track, out):
    x0, y0, x1, y1 = s.bbox
    sc = 2
    bg = view.background(mp, skip_classes=("door",)).crop((x0, y0, x1, y1))
    bg = bg.resize((bg.width * sc, bg.height * sc), Image.NEAREST)
    dark = Image.new("RGBA", bg.size, (0, 0, 0, 110))
    bg.alpha_composite(dark)
    d = ImageDraw.Draw(bg)
    P = lambda px, py: ((px - x0) * sc, (py - y0) * sc)
    try:
        font = ImageFont.truetype("consola.ttf", 15)
    except OSError:
        font = ImageFont.load_default()
    for n, e in enumerate(events, 1):
        col = KIND_COL[e["kind"]]
        for gid in (e["a"], e["b"]):
            pts = [P(px, py) for t, px, py in track[gid] if e["t"] - 1.5 <= t <= e["t"]]
            if len(pts) > 1:
                d.line(pts, fill=col[:3] + (150,), width=2)
        cx, cy = P(e["x"], e["y"])
        d.ellipse([cx - 9, cy - 9, cx + 9, cy + 9], outline=col, width=3)
        d.text((cx + 10, cy - 8), str(n), fill=(255, 255, 255, 255), font=font, stroke_width=2, stroke_fill=(0, 0, 0, 255))
    yk = 6
    for k_, c in KIND_COL.items():
        d.rectangle([6, yk, 22, yk + 14], fill=c)
        d.text((28, yk - 1), k_, fill=(255, 255, 255, 255), font=font, stroke_width=2, stroke_fill=(0, 0, 0, 255))
        yk += 20
    bg.convert("RGB").save(out)


if __name__ == "__main__":
    ks = [int(a) for a in sys.argv[1:]] or [0, 2]
    for k in ks:
        mp, s, ev, tr = run(k)
        out = house.HERE.parent / "out" / f"crossings_{mp}_{k}.png"
        draw(mp, s, ev, tr, out)
        print(f"== {mp} (case {k}): {len(ev)} contacts -> {out}")
        print("by kind:", collections.Counter(e["kind"] for e in ev).most_common())
        print("by tasks:", collections.Counter(tuple(sorted((e["ta"], e["tb"]))) for e in ev).most_common(8))
        print("by phase:", collections.Counter(e["phase"] for e in ev).most_common(6))
        for n, e in enumerate(ev, 1):
            print(f"  {n:2d} t={e['t']:5.1f} {e['kind']:13s} {e['a'][-2:]}({e['ta']}) x {e['b'][-2:]}({e['tb']}) at {e['x']:.0f},{e['y']:.0f}  [{e['phase']}]")
