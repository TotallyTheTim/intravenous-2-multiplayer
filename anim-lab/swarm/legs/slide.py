r"""Foot travel over the ground, in game, from the log of swarm\legs\leglog.lua. python slide.py file.csv
sole = heel or toe moving while at ground height (what reads as sliding). Player by segment, everyone else together."""
import sys, math, collections
A = collections.defaultdict(list)
for line in open(sys.argv[1]).read().splitlines():
    r = line.split(",")
    v = [float(x) for x in r[9:]]
    A[r[2]].append((r[0], float(r[3]), (float(r[5]), float(r[6])), r[8], [v[13 + i * 3:16 + i * 3] for i in range(4)]))
T = collections.OrderedDict()
player = max(A, key=lambda k: sum("vp9" in f[3] for f in A[k]))
for who, fs in A.items():
    for a, b in zip(fs, fs[1:]):
        step = math.dist(a[2], b[2])
        if b[1] - a[1] > 0.15 or step > 30: continue          # out of view, or teleported
        s = T.setdefault(b[0] if who == player else "goons", collections.defaultdict(float))
        s["body"] += step; s["time"] += b[1] - a[1]
        if step > 0.01: s["moving"] += b[1] - a[1]; s["moved"] += step
        for p, c in zip(a[4], b[4]):
            if p[2] < 0.4 and c[2] < 0.4:
                d = math.dist(p[:2], c[:2])
                s["n"] += 1; s["sole"] += d; s["max"] = max(s["max"], d)
                if step > 0.01: s["msole"] += d; s["mn"] += 1
for tag, s in T.items():
    print("%-12s body %6.1f px at %5.1f px/s | sole %6.1f px, mean %.3f max %.2f px/frame, %5.1f px per 100 px walked" % (
        tag, s["body"], s["moved"] / max(s["moving"], 1e-9), s["sole"], s["sole"] / max(s["n"], 1), s["max"],
        100 * s["msole"] / max(s["moved"], 1e-9) / 2))
