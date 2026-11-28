"""Clash report over every exported map: where squads lose time (standing outside breaks, body overlaps, door waits /
bumps / re-opens, snags, doubling back). Needs `py -3.12` (matplotlib).

Run: py -3.12 bench/clashes.py [--run] [--seconds 300] [--jobs 6] [--top 10]
  --run: first run bench.py on every ok map in maps/export_status.json into out/clash/<map>/ (default settings).
Writes out/CLASHES.md + out/clash_png/spot_<n>.png.
"""
import collections, json, math, pathlib, subprocess, sys
from concurrent.futures import ThreadPoolExecutor

HERE = pathlib.Path(__file__).parent
OUT = HERE / "out"
CELL = 40  # px (2.5 tiles) clustering grid
SAMPLE = 0.25  # s per clash.txt sample (bench.lua CLASH_EVERY)
NOTES = "<!-- hand-written analysis below: kept when the report is regenerated -->"


def arg(name, default):
    return type(default)(sys.argv[sys.argv.index(name) + 1]) if name in sys.argv else default


def ok_maps():
    st = json.loads((HERE / "maps" / "export_status.json").read_text())
    return sorted(k for k, v in st.items() if v.startswith("ok") and (HERE / "maps" / f"squad_map_{k}.json").exists())


def run_all(maps, seconds, jobs):
    def one(mp):
        r = subprocess.run([sys.executable, str(HERE / "bench.py"), mp, str(seconds), f"--out=clash/{mp}"],
                           capture_output=True, text=True)
        line = (r.stdout.splitlines() or ["?"])[0]
        print(mp, "FAIL " + r.stdout[-300:] + r.stderr[-300:] if r.returncode else line, flush=True)
    with ThreadPoolExecutor(jobs) as ex:
        list(ex.map(one, maps))


def knots(trace):
    """Doubling back (knots.py rule): clone heading turns > 135 deg between 0.5 s samples, not near a squad turnaround."""
    tr = collections.defaultdict(lambda: collections.defaultdict(list))
    turns, last_leg, t = collections.defaultdict(list), {}, 0.0
    for line in trace.read_text().splitlines():
        if line.startswith("T "):
            t = float(line[2:])
            continue
        p = line.split("|")
        tr[p[0]][p[1]].append((t, float(p[4]), float(p[5]), int(p[2])))
        rest = p[6]
        leg = rest.split("leg=")[1].split()[0] if "leg=" in rest else None
        turn_in = rest.split("turnIn=")[1].split()[0] if "turnIn=" in rest else "false"
        if leg and p[2] == "1":
            prev = last_leg.get(p[0])
            if prev and prev[0] != leg and prev[1] == "true":
                turns[p[0]].append(t)
            last_leg[p[0]] = (leg, turn_in)
    out = []
    for sq, members in tr.items():
        for g, pts in members.items():
            for (t0, x0, y0, r0), (t1, x1, y1, r1), (t2, x2, y2, r2) in zip(pts, pts[1:], pts[2:]):
                a, b = (x1 - x0, y1 - y0), (x2 - x1, y2 - y1)
                la, lb = math.hypot(*a), math.hypot(*b)
                if r1 != 1 and la > 4 and lb > 4 and (a[0] * b[0] + a[1] * b[1]) / (la * lb) < -0.7:
                    if not any(abs(t1 - tt) < 2.0 for tt in turns[sq]):
                        out.append((sq, x1, y1))
    return out, tr


def analyse(mp):
    d = OUT / "clash" / mp
    if not (d / "clash.txt").exists():
        return None
    cells = collections.defaultdict(lambda: {"lost": 0.0, "ovl": 0.0, "causes": collections.Counter(), "snag": 0,
                                             "door": collections.Counter(), "back": 0, "pts": [], "size": 0, "route": ""})
    tot = collections.Counter()
    snag_prev = {}
    for line in (d / "clash.txt").read_text().splitlines():
        t, sq, gid, rank, size, route, x, y, moved, ovl, mode, door, brk = line.split("|")
        x, y, moved, ovl = float(x), float(y), float(moved), float(ovl)
        k = (sq, int(x // CELL), int(y // CELL))
        c = cells[k]
        c["size"], c["route"] = int(size), route
        tot["samples"] += 1
        if mode in ("unsnag", "native path") and snag_prev.get(gid) != mode:
            c["snag"] += 1
        snag_prev[gid] = mode
        if ovl > 0:
            c["ovl"] += ovl
            tot["ovl"] += ovl
        if moved < 1.0 and brk == "false":
            cause = f"door {door}" if door != "-" else f"{'leader' if rank == '1' else 'clone'} {mode}"
            c["lost"] += SAMPLE
            c["causes"][cause] += SAMPLE
            c["pts"].append((x, y))
            tot["lost"] += SAMPLE
            tot["door" if door != "-" else "squad"] += SAMPLE
    for line in (d / "doors.txt").read_text().splitlines():
        t, ev, did, actor, x, y, extra = line.split("|")
        if actor == "-":
            continue
        for k in [k for k in cells if k[1] == int(float(x) // CELL) and k[2] == int(float(y) // CELL)][:1]:
            cells[k]["door"][ev] += 1
    back, tr = knots(d / "trace.txt")
    for sq, x, y in back:
        cells[(sq, int(x // CELL), int(y // CELL))]["back"] += 1
    tot["back"] = len(back)
    tot["goon_s"] = tot["samples"] * SAMPLE
    return cells, tot, tr


def spots(mp, cells):
    """Greedy: the worst cell absorbs its 8 neighbours of the same squad."""
    left = dict(cells)
    res = []
    while left:
        k = max(left, key=lambda q: left[q]["lost"] + left[q]["ovl"] + 2 * left[q]["back"])
        sq, cx, cy = k
        grp = [q for q in list(left) if q[0] == sq and abs(q[1] - cx) <= 1 and abs(q[2] - cy) <= 1]
        s = {"map": mp, "squad": sq, "lost": 0.0, "ovl": 0.0, "causes": collections.Counter(), "snag": 0,
             "door": collections.Counter(), "back": 0, "pts": [], "size": left[k]["size"], "route": left[k]["route"],
             "x": (cx + 0.5) * CELL, "y": (cy + 0.5) * CELL}
        for q in grp:
            c = left.pop(q)
            for f in ("lost", "ovl", "snag", "back"):
                s[f] += c[f]
            s["causes"] += c["causes"]
            s["door"] += c["door"]
            s["pts"] += c["pts"]
        if s["lost"] + s["ovl"] < 2 and not s["back"]:
            break
        res.append(s)
    return res


def plot(s, n, tr):
    import matplotlib
    matplotlib.use("Agg")
    import matplotlib.pyplot as plt
    data = json.loads((HERE / "maps" / f"squad_map_{s['map']}.json").read_text())
    rows, pfr, T = data["rows"], data.get("pf"), 16
    R = 176
    x0, x1, y0, y1 = s["x"] - R, s["x"] + R, s["y"] - R, s["y"] + R
    fig, ax = plt.subplots(figsize=(7, 7))
    for cy in range(max(0, int(y0 // T)), min(len(rows), int(y1 // T) + 2)):
        for cx in range(max(0, int(x0 // T)), min(len(rows[0]), int(x1 // T) + 2)):
            c, p = rows[cy][cx], pfr[cy][cx] if pfr else "0"
            col = "#222" if c == "#" else "#fff" if c == " " else {"2": "#888", "5": "#b9a", "6": "#9bd", "7": "#cb9"}.get(p)
            if col:
                ax.add_patch(plt.Rectangle(((cx - 1) * T, (cy - 1) * T), T, T, lw=0, color=col))
    for dr in data.get("doors", []):
        if dr.get("garage"):
            continue
        a = math.radians(dr.get("closed") or 0)
        jx, jy = dr.get("jx", dr["x"] - 24 * math.cos(a)), dr.get("jy", dr["y"] - 24 * math.sin(a))
        ax.plot([jx, jx + 48 * math.cos(a)], [jy, jy + 48 * math.sin(a)], color="#a0522d", lw=3)
        ax.plot([jx], [jy], "o", color="#a0522d", ms=3)
    colors = ["#e6194b", "#3cb44b", "#4363d8", "#f58231", "#911eb4"]
    for gid, pts in tr.get(s["squad"], {}).items():
        seg = [(x, y, r) for _, x, y, r in pts if x0 - 40 < x < x1 + 40 and y0 - 40 < y < y1 + 40]
        for r in set(p[2] for p in seg):
            xs = [p[0] if p[2] == r else float("nan") for p in seg]
            ys = [p[1] if p[2] == r else float("nan") for p in seg]
            ax.plot(xs, ys, color=colors[(r - 1) % 5], lw=0.7, alpha=0.6)
    if s["pts"]:
        sx, sy = zip(*s["pts"])
        ax.scatter(sx, sy, s=6, color="black", alpha=0.35, zorder=5)
    ax.set_xlim(x0, x1)
    ax.set_ylim(y1, y0)
    ax.set_aspect("equal")
    ax.set_title(f"#{n} {s['map']} {s['route']} (x{s['size']}): {s['lost'] + s['ovl']:.0f} s lost\n"
                 "trails: red leader, green/blue/orange/purple rank 2-5; black dots = standing samples;\n"
                 "brown = closed door leaf (dot = hinge); grey/tan/blue = obstructed / low / window", fontsize=8)
    p = OUT / "clash_png" / f"spot_{n:02d}.png"
    p.parent.mkdir(parents=True, exist_ok=True)
    fig.savefig(p, dpi=90, bbox_inches="tight")
    plt.close(fig)
    return p


def main():
    maps = ok_maps()
    if "--run" in sys.argv:
        run_all(maps, arg("--seconds", 300), arg("--jobs", 6))
    allspots, per_map, trs = [], [], {}
    for mp in maps:
        r = analyse(mp)
        if not r:
            continue
        cells, tot, tr = r
        trs[mp] = tr
        dsum = (OUT / "clash" / mp / "doors_summary.txt").read_text().split()
        dd = dict(zip(dsum[::2], map(int, dsum[1::2])))
        stats = (OUT / "clash" / mp / "squads_stats.txt").read_text().splitlines()[1]
        per_map.append((mp, tot, dd, stats))
        allspots += spots(mp, cells)
    allspots.sort(key=lambda s: -(s["lost"] + s["ovl"] + 2 * s["back"]))
    top = arg("--top", 10)
    L = ["# Patrol Squads clash report (bench)", "",
         f"{len(per_map)} maps, 300 s each, default settings (mod as in files/main.lua), doors + raw pf grid modelled.",
         "Seconds lost = goon-seconds standing (< 1 px per 0.25 s) outside the squad's breaks, plus seconds two squad",
         "members' bodies overlap (< 20 px). Location = 40 px cells, the worst cell absorbing its neighbours.", "",
         "## Worst spots", "",
         "| # | map | location (px / tile) | route | size | s lost | overlap s | doubling back | main causes | door events |",
         "|---|---|---|---|---|---|---|---|---|---|"]
    for n, s in enumerate(allspots[:40], 1):
        causes = ", ".join(f"{k} {v:.0f}" for k, v in s["causes"].most_common(3))
        door = ", ".join(f"{k} {v}" for k, v in s["door"].most_common(4)) or "-"
        L.append(f"| {n} | {s['map']} | {s['x']:.0f},{s['y']:.0f} / {math.ceil(s['x'] / 16)},{math.ceil(s['y'] / 16)} | "
                 f"{s['route']} | {s['size']} | {s['lost']:.0f} | {s['ovl']:.0f} | {s['back']} | {causes} | {door} |")
    L += ["", "## Per map", "", "| map | goon-s | lost s (door / squad) | overlap s | doubling back | door opens / ally waits / busy clears / bumps / auto-closes | mod stats |",
          "|---|---|---|---|---|---|---|"]
    for mp, tot, dd, stats in sorted(per_map, key=lambda r: -r[1]["lost"] / max(1, r[1]["goon_s"])):
        L.append(f"| {mp} | {tot['goon_s']:.0f} | {tot['lost']:.0f} ({tot['door']:.0f} / {tot['squad']:.0f}) | {tot['ovl']:.0f} | "
                 f"{tot['back']} | {dd.get('npc_open', 0)} / {dd.get('ally_wait', 0)} / {dd.get('busy_clear', 0)} / "
                 f"{dd.get('bump', 0)} / {dd.get('autoclose', 0)} | {stats} |")
    g = sum(t["goon_s"] for _, t, _, _ in per_map)
    lost = sum(t["lost"] for _, t, _, _ in per_map)
    door = sum(t["door"] for _, t, _, _ in per_map)
    L += ["", f"All maps: {lost:.0f} of {g:.0f} goon-s lost ({100 * lost / max(1, g):.1f} %), {door:.0f} s with a door involved."]
    pngs = [plot(s, n, trs[s["map"]]) for n, s in enumerate(allspots[:top], 1)]
    L += ["", "## Zoomed PNGs", ""] + [f"- #{n}: `out/clash_png/{p.name}`" for n, p in enumerate(pngs, 1)]
    md = OUT / "CLASHES.md"
    keep = md.read_text(encoding="utf-8").split(NOTES, 1) if md.exists() else []
    md.write_text("\n".join(L) + "\n\n" + NOTES + (keep[1] if len(keep) > 1 else "\n"), encoding="utf-8")
    print(OUT / "CLASHES.md")
    print("\n".join(L[8:8 + top + 1]))


if __name__ == "__main__":
    main()
