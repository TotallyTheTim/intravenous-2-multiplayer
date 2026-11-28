"""Stalls per goon: stretches where a push goon moves < 3 px per sample for 0.5+ s while 20+ px from his goal (the G
line's goal), outside door stops (he is no door's opener). Prints start, goon, length, where, goal, task, and the X
line's path idx / realPath at the start. Run: py -3.12 stalls.py <trace> [--t0=12] [<trace> ...]"""
import sys

ARGV = [a for a in sys.argv[1:] if not a.startswith("--")]
OPT = dict(a[2:].split("=", 1) for a in sys.argv[1:] if a.startswith("--") and "=" in a)
T0 = float(OPT.get("t0", 0))


def stalls(path):
    pos, run, out, xl = {}, {}, [], {}
    for b in open(path).read().split("\nT ")[1:] + ["9999"]:
        ls = [l.split() for l in b.splitlines()]
        t = float(ls[0][0])
        opener = {p[7] for p in ls[1:] if p and p[0] == "N" and len(p) > 7 and p[7] != "nil"}
        for p in ls[1:]:
            if p and p[0] == "X":
                xl[p[1]] = p
        for p in ls[1:]:
            if not p or p[0] != "G":
                continue
            g, x, y = p[1], float(p[2]), float(p[3])
            far = p[4] != "-" and (float(p[4]) - x) ** 2 + (float(p[5]) - y) ** 2 > 20 ** 2
            still = g in pos and abs(x - pos[g][0]) + abs(y - pos[g][1]) < 3
            if still and far and g not in opener and t >= T0:
                if g not in run:
                    x_ = xl.get(g, [])
                    run[g] = (t, x, y, p[4] + "," + p[5], p[7], " ".join(x_[2:4] + x_[16:18]) if len(x_) > 17 else "")
            elif g in run:
                r = run.pop(g)
                if t - r[0] >= 0.5:
                    out.append((r[0], g, t - r[0]) + r[1:])
            pos[g] = (x, y)
    return sorted(out)


for f in ARGV:
    r = stalls(f)
    print(f, "stalls", len(r), "total %.1f s" % sum(s[2] for s in r))
    for t0, g, d, x, y, goal, task, xs in r:
        print(f"  {t0:5.1f} {g} {d:4.1f} s at {x:.0f},{y:.0f} -> {goal} {task}  path {xs}")
