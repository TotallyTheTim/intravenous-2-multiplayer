"""Knot measure from a bench trace: how often clones double back (heading turns > 135 deg between 0.5 s samples while
moving) outside squad turnarounds (a leg change after a turn-in leg), and how far they walk vs their squad's leader.
Run: python bench/knots.py <out dir name>"""
import collections, math, pathlib, re, sys

out = pathlib.Path(__file__).parent / "out" / (sys.argv[1] if len(sys.argv) > 1 else "iv1_3")
tr = collections.defaultdict(lambda: collections.defaultdict(list))  # squad -> goon id -> [(t, x, y, rank)]
turns = collections.defaultdict(list)
last_leg = {}
t = 0
for line in (out / "trace.txt").read_text().splitlines():
    if line.startswith("T "):
        t = float(line[2:])
        continue
    p = line.split("|")
    tr[p[0]][p[1]].append((t, float(p[4]), float(p[5]), int(p[2])))
    leg, turn_in = re.search(r"leg=(\w+)", line), re.search(r"turnIn=(\w+)", line)
    if leg and p[2] == "1":
        prev = last_leg.get(p[0])
        if prev and prev[0] != leg.group(1) and prev[1] == "true":
            turns[p[0]].append(t)
        last_leg[p[0]] = (leg.group(1), turn_in.group(1) if turn_in else "false")

rev_total, rows, walked = 0, [], collections.Counter()
for sq, members in tr.items():
    for g, pts in members.items():
        n = 0
        for (t0, x0, y0, r0), (t1, x1, y1, r1), (t2, x2, y2, r2) in zip(pts, pts[1:], pts[2:]):
            a, b = (x1 - x0, y1 - y0), (x2 - x1, y2 - y1)
            la, lb = math.hypot(*a), math.hypot(*b)
            walked[sq] += lb
            if r1 != 1 and la > 4 and lb > 4 and (a[0] * b[0] + a[1] * b[1]) / (la * lb) < -0.7:
                if not any(abs(t1 - tt) < 2.0 for tt in turns[sq]):
                    n += 1
        rev_total += n
        rows.append((n, sq, g))
rows.sort(reverse=True)
print(f"{out.name}: clones double back (outside turnarounds) {rev_total} times; {sum(len(v) for v in turns.values())} turnarounds")
for n, sq, g in rows[:5]:
    print(f"  {sq:10} {g:12} doubles back {n}x")
