"""Door stops per goon: from a trace, each time a push goon stands still (< 3 px per 0.1 s) while he is the opener of a
door (N lines); prints when, goon, door, how long he stood. Run: py -3.12 doorstops.py <trace> [<trace> ...]"""
import sys


def stops(path):
    pos, still, out = {}, {}, []
    for b in open(path).read().split("\nT ")[1:] + ["9999"]:
        ls = [l.split() for l in b.splitlines()]
        t = float(ls[0][0])
        opener = {p[7]: p[1] for p in ls[1:] if p and p[0] == "N" and len(p) > 7 and p[7] != "nil"}
        for p in ls[1:]:
            if not p or p[0] != "G":
                continue
            g, x, y = p[1], float(p[2]), float(p[3])
            if g in pos and abs(x - pos[g][0]) + abs(y - pos[g][1]) < 3:
                if g in opener:
                    still.setdefault(g, [t, opener[g]])
            elif g in still:
                t0, d = still.pop(g)
                if t - t0 > 0.15:
                    out.append((t0, g, d, t - t0))
            pos[g] = (x, y)
    return out


for f in sys.argv[1:]:
    r = stops(f)
    print(f, "door stops", len(r), "total %.1f s" % sum(x[3] for x in r))
    for t0, g, d, dur in r:
        print(f"  {t0:5.1f} {g} {d} {dur:.2f}")
