"""Game vs sim, same start (house_test.py dump -> house.py --replay --trace): where do the goons part ways?
Per goon: mean / max distance between his game and sim positions at the same push time, and the first time it
passes SPLIT px (and where, what he was doing). Draws both tracks on the level (game solid, sim dotted, one colour
per goon, a ring where they split).

Run: py -3.12 bench/gsim/compare.py <game_trace> <sim_trace> [--png=out.png] [--bbox=x0,y0,x1,y1] [--t1=60]
"""
import math, sys

from PIL import Image, ImageDraw

import view

ARGV = [a for a in sys.argv[1:] if not a.startswith("--")]
OPT = dict((a[2:].split("=", 1) + [""])[:2] for a in sys.argv[1:] if a.startswith("--"))
SPLIT = 32


def load(path):
    """{goon: [(t, x, y, goal, task)]} with t = push time."""
    out, t = {}, None
    for line in open(path).read().splitlines():
        p = line.split()
        if not p:
            continue
        if p[0] == "T":
            t = float(p[1])
        elif p[0] == "G" and t is not None:
            goal = None if p[4] == "-" else (float(p[4]), float(p[5]))
            out.setdefault(p[1], []).append((t, float(p[2]), float(p[3]), goal, p[7]))
    return out


def at(track, t):
    """Position at time t (linear between samples), None outside the track."""
    if not track or t < track[0][0] or t > track[-1][0]:
        return None
    for a, b in zip(track, track[1:]):
        if a[0] <= t <= b[0]:
            f = 0 if b[0] == a[0] else (t - a[0]) / (b[0] - a[0])
            return a[1] + (b[1] - a[1]) * f, a[2] + (b[2] - a[2]) * f, a
    return track[-1][1], track[-1][2], track[-1]


def main():
    game, sim = load(ARGV[0]), load(ARGV[1])
    t0 = max(min(tr[0][0] for tr in game.values()), min(tr[0][0] for tr in sim.values()))
    t1 = min(float(OPT.get("t1", 1e9)), max(tr[-1][0] for tr in game.values()), max(tr[-1][0] for tr in sim.values()))
    print(f"compared {t0:.1f}-{t1:.1f} s of push time")
    print(f"{'goon':9} {'mean':>5} {'max':>5}  first split (> {SPLIT} px)")
    splits = {}
    for gid in sorted(game):
        if gid not in sim:
            print(f"{gid:9} not in the sim's push")
            continue
        ds, first, t = [], None, t0
        while t <= t1:
            a, b = at(game[gid], t), at(sim[gid], t)
            if a and b:
                d = math.dist(a[:2], b[:2])
                ds.append(d)
                if first is None and d > SPLIT:
                    first = (t, a, b)
            t += 0.1
        if not ds:
            continue
        txt = "-"
        if first:
            t, a, b = first
            txt = (f"t={t:.1f}s game {a[0]:.0f},{a[1]:.0f} ({a[2][4]} -> {a[2][3] and '%.0f,%.0f' % a[2][3]}) "
                   f"sim {b[0]:.0f},{b[1]:.0f} ({b[2][4]} -> {b[2][3] and '%.0f,%.0f' % b[2][3]})")
            splits[gid] = first
        print(f"{gid:9} {sum(ds) / len(ds):5.0f} {max(ds):5.0f}  {txt}")
    png = OPT.get("png")
    if png:
        x0, y0, x1, y1 = map(int, OPT.get("bbox", "440,900,1100,2060").split(","))
        S = 2
        img = view.background("iv1_3").crop((x0, y0, x1, y1))
        img = img.resize((img.width * S, img.height * S), Image.NEAREST).convert("RGBA")
        d = ImageDraw.Draw(img)
        cols = [(255, 80, 80), (80, 200, 255), (255, 210, 60), (120, 255, 120), (200, 120, 255), (255, 150, 60), (255, 255, 255), (60, 255, 200)]
        P = lambda x, y: ((x - x0) * S, (y - y0) * S)
        for k, gid in enumerate(sorted(game)):
            c = cols[k % len(cols)]
            g = [P(x, y) for t, x, y, _, _ in game[gid] if t0 <= t <= t1]
            if len(g) > 1:
                d.line(g, fill=c + (255,), width=3)
            for t, x, y, _, _ in sim.get(gid, [])[::3]:
                if t0 <= t <= t1:
                    px, py = P(x, y)
                    d.ellipse([px - 2, py - 2, px + 2, py + 2], fill=c + (255,))
            if gid in splits:
                t, a, b = splits[gid]
                px, py = P(a[0], a[1])
                d.ellipse([px - 10, py - 10, px + 10, py + 10], outline=c + (255,), width=3)
            if g:
                d.text((g[0][0] + 6, g[0][1] - 6), gid[-2:], fill=c + (255,), stroke_width=2, stroke_fill=(0, 0, 0, 255))
        img.convert("RGB").save(png)
        print("png:", png)


if __name__ == "__main__":
    main()
