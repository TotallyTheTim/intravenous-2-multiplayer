"""Top-down sim of Patrol Squads (16 px tiles, 24 px goon bodies, walk 35 px/s, catch-up 43 px/s).

Run: py -3.12 sim.py [out.png] [size]. Three maps; left column = raw tile path, right = route fixed up first:
- centre: where a hallway has room for two abreast, move the line so both sides keep NEED px of clearance
  (off a wall it hugs); where it doesn't, put it in the middle of the hallway (the squad then goes in line);
- smooth: average out the 8-way tile zigzag, keeping only points the whole body fits on.
Squad rules (same as the mod): a virtual anchor walks the route; each goon walks the route itself to its slot
(anchor + forward slot, sideways offset shrunk to fit); slots that would overlap slide back; no overtaking where two
can't stand side by side; never step into a squadmate further along; a dead end too narrow for the formation:
only the leader goes in, the rest queue outside and rejoin once it's out.
"""
import bisect
import heapq
import math
import sys

import matplotlib

matplotlib.use("Agg")
import matplotlib.pyplot as plt  # noqa: E402

TILE, BODY, SPEED, CATCH_UP, DT = 16, 24, 35.0, 43.0, 0.05
LAT, ROW = 14, 40  # sideways offset from the line; rows 40 apart = 16 px clear behind a body
SLACK, HALT = 12, 40  # anchor slows once a goon is SLACK px off its slot, stops at HALT
NEED = LAT + 4  # clearance each side of the line (for the body centre) a side-by-side pair needs
DEAD_END_MIN, DEAD_END_WINDOW = 6, 80

FORMATIONS = {
    2: [(0, -LAT), (0, LAT)],
    3: [(ROW, 0), (0, -LAT), (0, LAT)],
    4: [(ROW, -LAT), (ROW, LAT), (0, -LAT), (0, LAT)],
    5: [(2 * ROW, -LAT), (2 * ROW, LAT), (ROW, 0), (0, -LAT), (0, LAT)],
}


class Map:
    def __init__(self, name, w, h, solid, route, waits):
        self.name, self.w, self.h, self.route, self.waits = name, w, h, route, waits
        self.g = [[("#" if solid else ".") for _ in range(w)] for _ in range(h)]
        self.fill(0, 0, w - 1, 0)
        self.fill(0, h - 1, w - 1, h - 1)
        self.fill(0, 0, 0, h - 1)
        self.fill(w - 1, 0, w - 1, h - 1)
        self._clear = {}

    def fill(self, x0, y0, x1, y1, ch="#"):
        for y in range(y0, y1 + 1):
            for x in range(x0, x1 + 1):
                self.g[y][x] = ch

    def carve(self, x0, y0, x1, y1):
        self.fill(x0, y0, x1, y1, ".")

    def wall(self, tx, ty):
        return not (0 <= tx < self.w and 0 <= ty < self.h) or self.g[ty][tx] == "#"

    def free(self, x, y):
        return not self.wall(int(x // TILE), int(y // TILE))

    def clear(self, x, y):
        """The whole body fits with its centre at (x, y)."""
        key = (round(x), round(y))
        if key not in self._clear:
            r = BODY / 2 - 1
            self._clear[key] = all(self.free(x + dx, y + dy) for dx in (-r, 0, r) for dy in (-r, 0, r))
        return self._clear[key]


def compound():
    m = Map("Compound: yard, hall, 3-tile corridor, dead-end office", 50, 26, False,
            [(5, 4), (5, 20), (16, 20), (27, 14), (34, 20), (45, 14), (42, 6), (26, 8), (12, 8)], {4: 2.5, 6: 2.0})
    m.fill(22, 3, 48, 3)
    m.fill(22, 3, 22, 23)
    m.fill(22, 23, 48, 23)
    m.fill(23, 12, 43, 12)
    m.fill(23, 16, 32, 16)
    m.fill(35, 16, 47, 16)
    m.fill(29, 17, 29, 22)
    m.fill(39, 17, 39, 22)
    m.fill(23, 17, 28, 22)
    m.fill(40, 17, 47, 22)
    m.carve(22, 7, 22, 8)
    m.carve(22, 13, 22, 15)
    return m


def offices():
    m = Map("Offices: lobby, 3-tile hallway, 2-tile doors and corridor, dead-end rooms", 46, 28, True,
            [(5, 14), (17, 6), (30, 6), (41, 6), (39, 24), (36, 13), (22, 21), (12, 13)], {1: 2.0, 4: 2.0})
    m.carve(1, 8, 10, 19)  # lobby
    m.carve(11, 12, 44, 14)  # hallway, 3 tiles
    m.carve(14, 3, 21, 10)
    m.carve(17, 11, 18, 11)  # room A + 2-tile door
    m.carve(26, 3, 33, 10)
    m.carve(29, 11, 30, 11)  # room B
    m.carve(38, 3, 44, 10)
    m.carve(40, 11, 42, 11)  # east room, 3-tile door
    m.carve(40, 15, 41, 21)  # 2-tile corridor south
    m.carve(34, 22, 44, 26)  # south room
    m.carve(14, 17, 30, 25)
    m.carve(22, 15, 23, 16)  # storage + 2-tile door
    return m


def warehouse():
    m = Map("Warehouse: aisles 2 / 3 / 5 tiles wide, 2-tile cross aisle, pillars", 50, 30, False,
            [(3, 2), (45, 3), (45, 12), (25, 13), (21, 8), (8, 8), (3, 11), (3, 20), (25, 20), (45, 26), (3, 27)],
            {2: 2.0, 8: 2.0})
    m.fill(6, 4, 40, 6)
    m.fill(6, 9, 40, 11)
    m.fill(6, 15, 40, 17)
    m.fill(6, 23, 40, 23)
    m.carve(20, 4, 21, 17)  # 2-tile cross aisle through the shelves
    for x in (12, 22, 32):
        m.fill(x, 25, x, 26)  # pillars in the loading area
    return m


def astar(m, a, b):
    """8-way, no corner cutting, extra cost next to walls (the game's pathfinder also keeps room around a tile)."""
    def near(t):
        return any(m.wall(t[0] + dx, t[1] + dy) for dx in (-1, 0, 1) for dy in (-1, 0, 1))

    openq, came, cost = [(0, a)], {a: None}, {a: 0}
    while openq:
        _, cur = heapq.heappop(openq)
        if cur == b:
            break
        for dx, dy in ((1, 0), (-1, 0), (0, 1), (0, -1), (1, 1), (1, -1), (-1, 1), (-1, -1)):
            n = (cur[0] + dx, cur[1] + dy)
            if m.wall(*n) or (dx and dy and (m.wall(cur[0] + dx, cur[1]) or m.wall(cur[0], cur[1] + dy))):
                continue
            c = cost[cur] + math.hypot(dx, dy) + (2 if near(n) else 0)
            if c < cost.get(n, 1e9):
                cost[n], came[n] = c, cur
                heapq.heappush(openq, (c + math.hypot(b[0] - n[0], b[1] - n[1]), n))
    out, n = [], b
    while n:
        out.append(n)
        n = came[n]
    return out[::-1]


def route_tiles(m):
    tiles, marks = [], {}
    for i in range(len(m.route)):
        seg = astar(m, m.route[i], m.route[(i + 1) % len(m.route)])
        marks[len(tiles)] = i
        tiles += seg[:-1]
    tiles.append(m.route[0])
    return tiles, marks


def heading_normal(pts, k):
    n = len(pts)
    (ax, ay), (bx, by) = pts[max(0, k - 2)], pts[min(n - 1, k + 2)]
    h = math.hypot(bx - ax, by - ay) or 1
    return -(by - ay) / h, (bx - ax) / h


def room(m, x, y, nx, ny, side):
    """How far the body centre can move sideways (side = +1 right / -1 left) before it touches a wall."""
    d = 0
    while d < 120 and m.clear(x + nx * side * (d + 2), y + ny * side * (d + 2)):
        d += 2
    return d


def pinned_nodes(pts, marks):
    """Route points and sharp turnarounds (> 100 deg): the squad must still reach these."""
    pins = set(marks) | {0, len(pts) - 1}
    for k in range(2, len(pts) - 2):
        (ax, ay), (bx, by), (cx, cy) = pts[k - 2], pts[k], pts[k + 2]
        a1, a2 = math.atan2(by - ay, bx - ax), math.atan2(cy - by, cx - bx)
        if abs((a2 - a1 + math.pi) % (2 * math.pi) - math.pi) > math.radians(100):
            pins.add(k)
    return pins


def centre(m, pts, pins):
    out = []
    for k, (x, y) in enumerate(pts):
        nx, ny = heading_normal(pts, k)
        if k in pins or not m.clear(x, y):
            out.append((x, y))
            continue
        dr, dl = room(m, x, y, nx, ny, 1), room(m, x, y, nx, ny, -1)
        if dl + dr >= 2 * NEED:  # a pair fits: just get off whichever wall is too close
            shift = NEED - dl if dl < NEED else -(NEED - dr) if dr < NEED else 0
        else:  # too narrow for two: middle of the hallway, the squad goes in line
            shift = (dr - dl) / 2
        out.append((x + nx * shift, y + ny * shift))
    return out


def smooth(m, pts, pins, passes=4):
    for _ in range(passes):
        new = list(pts)
        for k in range(2, len(pts) - 2):
            if k in pins:
                continue
            x = sum(p[0] for p in pts[k - 2:k + 3]) / 5
            y = sum(p[1] for p in pts[k - 2:k + 3]) / 5
            if m.clear(x, y):
                new[k] = (x, y)
        pts = new
    return pts


class Geo:
    def __init__(self, m, pts):
        self.m, self.pts = m, pts
        self.arc = [0.0]
        for p, q in zip(pts, pts[1:]):
            self.arc.append(self.arc[-1] + math.dist(p, q))
        self.total = self.arc[-1]
        self._slot = {}

    def at(self, s):
        s = max(0.0, min(self.total, s))
        k = max(0, min(len(self.arc) - 2, bisect.bisect_right(self.arc, s) - 1))
        f = (s - self.arc[k]) / ((self.arc[k + 1] - self.arc[k]) or 1)
        (ax, ay), (bx, by) = self.pts[k], self.pts[k + 1]
        return ax + (bx - ax) * f, ay + (by - ay) * f

    def normal(self, s):
        (ax, ay), (bx, by) = self.at(s - 20), self.at(s + 20)
        h = math.hypot(bx - ax, by - ay) or 1
        return -(by - ay) / h, (bx - ax) / h

    def slot(self, s, lat):
        """(x, y, full): point `lat` px right of the route at arc s, shrunk 2 px at a time until the body fits."""
        key = (round(s), lat)
        if key not in self._slot:
            x, y = self.at(s)
            rx, ry = self.normal(s)
            l, out = lat, (x, y, lat == 0)
            while abs(l) > 0:
                if self.m.clear(x + rx * l, y + ry * l):
                    out = (x + rx * l, y + ry * l, l == lat)
                    break
                l -= 2 if l > 0 else -2
            self._slot[key] = out
        return self._slot[key]


LINE = BODY + 6  # spacing in line while turning round


def turnarounds(tiles, geo):
    """(in, tip, out) arcs wherever the path goes somewhere and comes back within a tile (dead end, U-turn)."""
    out = []
    for k in range(len(tiles)):
        js = [j for j in range(k + DEAD_END_MIN, min(len(tiles), k + DEAD_END_WINDOW))
              if max(abs(tiles[j][0] - tiles[k][0]), abs(tiles[j][1] - tiles[k][1])) <= 1]
        if not js or any(a <= geo.arc[k] <= b for a, _, b in out):
            continue
        for j in reversed(js):
            tip = max(range(k, j + 1), key=lambda i: math.dist(geo.pts[i], geo.pts[k]))
            if math.dist(geo.pts[tip], geo.pts[k]) < 2 * TILE or tip in (k, j):
                continue
            # A real turnaround retraces its way in: every tile on the way back is within a tile of the way in,
            # and both halves are about as long (not just the same hallway crossed again on a later trip).
            way_in = {(x + dx, y + dy) for x, y in tiles[k:tip + 1] for dx in (-1, 0, 1) for dy in (-1, 0, 1)}
            if all(tl in way_in for tl in tiles[tip:j + 1]) and 0.6 <= (j - tip) / (tip - k) <= 1.7:
                out.append((geo.arc[k], geo.arc[tip], geo.arc[j]))
                break
    return out


def mirror(x, a, c, b):
    """Same spot on the way back: in-path arc x -> out-path arc (before the entrance: past the exit)."""
    if x >= a:
        return c + (c - x) * (b - c) / ((c - a) or 1)
    return b + (a - x)


def simulate(m, tiles, marks, geo, size):
    slots = FORMATIONS[size]
    turns = turnarounds(tiles, geo)
    waits = {geo.arc[k]: m.waits[i] for k, i in marks.items() if i in m.waits}
    top = max(f for f, _ in slots)
    flipped = False  # after a turnaround the formation is mirrored: back row leads, sides swap

    def eff(i):
        f, l = slots[i]
        return (top - f, -l) if flipped else (f, l)

    s, pause, t = float(top), 0.0, 0.0
    u = [s - top + eff(i)[0] for i in range(size)]
    pos = [geo.slot(u[i], eff(i)[1])[:2] for i in range(size)]
    trails = [[] for _ in slots]
    snaps, hits, min_gap, inline_ticks, ticks, turned = [], [], 1e9, 0, 0, 0
    done_waits, done_turns = set(), set()
    still = 0.0

    def ahead(j, i):
        return u[j] > u[i] or (u[j] == u[i] and j < i)

    while s < geo.total and t < 600:
        # Turnaround ahead: everyone walks in only as far as there's room for them in the line, then turns there.
        turn = next((T for T in turns if T not in done_turns and min(u) <= T[1] and max(u) >= T[0] - 2 * ROW), None)
        order = sorted(range(size), key=lambda i: (-u[i], i))
        clamp = {i: turn[1] - q * LINE for q, i in enumerate(order)} if turn else {}

        targets, placed, prev = {}, [], None
        for i in order:
            f, l = eff(i)
            si = min(s - top + f, clamp.get(i, 1e18))
            if prev is not None:  # no overtaking where two can't stand side by side
                j, sj = prev
                if math.dist(geo.slot(sj, l)[:2], geo.slot(sj, eff(j)[1])[:2]) < BODY + 2:
                    si = min(si, sj)
            p = geo.slot(si, l)[:2]
            for _ in range(20):
                if all(math.dist(p, q) >= BODY + 2 for q in placed):
                    break
                si -= 4
                p = geo.slot(si, l)[:2]
            targets[i], prev = si, (i, si)
            placed.append(p)

        lag, squeezed, moved = 0.0, False, False
        for i in order:
            f, l = eff(i)
            nu = u[i] + max(-CATCH_UP * DT, min(CATCH_UP * DT, targets[i] - u[i]))
            nx, ny, full = geo.slot(nu, l)
            queued = not all(not ahead(j, i) or math.dist((nx, ny), pos[j]) >= BODY for j in range(size) if j != i)
            if not queued:
                moved |= abs(nu - u[i]) > 0.01
                u[i], pos[i] = nu, (nx, ny)
            squeezed |= not geo.slot(u[i], l)[2]
            if not queued:  # waiting behind a squadmate is not lagging: don't hold the squad for it
                lag = max(lag, abs(targets[i] - u[i]))
            trails[i].append(pos[i])
        still = 0.0 if moved else still + DT

        if turn and (all(u[i] >= clamp[i] - 8 for i in range(size)) or still > 3):
            a, c, b = turn
            done_turns.add(turn)
            turned += 1
            flipped = not flipped
            for i in range(size):
                u[i] = mirror(u[i], a, c, b)
                pos[i] = geo.slot(u[i], eff(i)[1])[:2]
            s = top + max(u[i] - eff(i)[0] for i in range(size))
            for ws, w in waits.items():  # a route point break at the turnaround: the squad takes it there
                if a <= ws <= b and ws not in done_waits:
                    done_waits.add(ws)
                    pause = max(pause, w)

        ticks += 1
        inline_ticks += squeezed
        for i in range(size):
            for j in range(i + 1, size):
                g = math.dist(pos[i], pos[j])
                min_gap = min(min_gap, g)
                if g < BODY - 2:
                    hits.append(((pos[i][0] + pos[j][0]) / 2, (pos[i][1] + pos[j][1]) / 2))
        if pause > 0:
            pause -= DT
        else:
            v = SPEED * max(0.0, min(1.0, (HALT - lag) / (HALT - SLACK)))
            nxt = s + v * DT
            for ws, w in waits.items():
                if s - top < ws <= nxt - top and ws not in done_waits:
                    done_waits.add(ws)
                    pause = w
            s = nxt
        if ticks % round(2.5 / DT) == 1:
            snaps.append(list(pos))
        t += DT
    return {"trails": trails, "snaps": snaps, "hits": hits, "gap": min_gap, "t": t, "turns": turned,
            "inline": inline_ticks / max(1, ticks), "stuck": t >= 600}


def panel(ax, m, geo, res, title):
    colors = ["#e6194b", "#3cb44b", "#4363d8", "#f58231", "#911eb4"]
    for y in range(m.h):
        for x in range(m.w):
            if m.g[y][x] == "#":
                ax.add_patch(plt.Rectangle((x * TILE, y * TILE), TILE, TILE, color="#444", lw=0))
    xs, ys = zip(*geo.pts)
    ax.plot(xs, ys, "k--", lw=0.8, alpha=0.6, label="route line")
    for i, tr in enumerate(res["trails"]):
        tx, ty = zip(*tr)
        ax.plot(tx, ty, color=colors[i], lw=1.2, alpha=0.85, label="leader" if i == 0 else f"clone {i}")
    for snap in res["snaps"]:
        sx, sy = zip(*snap)
        ax.plot(sx, sy, color="#999", lw=0.5)
        for i, p in enumerate(snap):
            ax.add_patch(plt.Circle(p, BODY / 2, fill=False, color=colors[i], lw=0.7))
    if res["hits"]:
        hx, hy = zip(*res["hits"])
        ax.scatter(hx, hy, marker="x", color="black", s=25, zorder=5, label="bodies overlap")
    for i, (x, y) in enumerate(m.route):
        ax.text((x + 0.5) * TILE, (y + 0.5) * TILE, str(i + 1), fontsize=8, ha="center", va="center",
                bbox=dict(boxstyle="circle", fc="yellow", alpha=0.7))
    stuck = "  STUCK" if res["stuck"] else ""
    ax.set_title(f"{title}: lap {res['t']:.0f}s, squeezed/in line {res['inline']:.0%}, "
                 f"overlap {len(res['hits']) * DT:.1f}s, closest {res['gap']:.0f}px, turned round {res['turns']}x{stuck}", fontsize=10)
    ax.set_xlim(0, m.w * TILE)
    ax.set_ylim(m.h * TILE, 0)
    ax.set_aspect("equal")
    ax.legend(loc="lower right", fontsize=7)


def main(out, size):
    maps = [compound(), offices(), warehouse()]
    fig, axes = plt.subplots(len(maps), 2, figsize=(22, 9 * len(maps)))
    for row, m in zip(axes, maps):
        tiles, marks = route_tiles(m)
        raw = [((x + 0.5) * TILE, (y + 0.5) * TILE) for x, y in tiles]
        pins = pinned_nodes(raw, marks)
        fixed = smooth(m, centre(m, raw, pins), pins)
        for ax, pts, label in ((row[0], raw, "raw tile path"), (row[1], fixed, "centred + smoothed")):
            geo = Geo(m, pts)
            res = simulate(m, tiles, marks, geo, size)
            panel(ax, m, geo, res, label)
            print(m.name, "|", label, "| lap", round(res["t"]), "s | in line", f"{res['inline']:.0%}",
                  "| overlap", round(len(res["hits"]) * DT, 1), "s | closest", round(res["gap"]),
                  "| STUCK" if res["stuck"] else "")
        row[0].text(0, -12, m.name, fontsize=13, weight="bold")
    fig.suptitle(f"Patrol squads, {size} goons, one lap from point 1. Circles = bodies every 2.5 s, grey line joins "
                 "one moment.", fontsize=14)
    fig.tight_layout()
    fig.savefig(out, dpi=80)
    print(out)


if __name__ == "__main__":
    main(sys.argv[1] if len(sys.argv) > 1 else "sim.png", int(sys.argv[2]) if len(sys.argv) > 2 else 5)
