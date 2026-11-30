"""Men facing away from where they walk, or walking against the squad (the leader's heading), per 0.4 s step."""
import math, sys
from collections import defaultdict
def ang(a): return (a + 180) % 360 - 180
r = defaultdict(dict); log = ""
for l in open(sys.argv[1]):
    if l.startswith("LOG"): log = l; continue
    q = l.split(); t = float(q[0])
    if t <= float(sys.argv[2]): r[t][q[1]] = (float(q[2]), float(q[3]), int(q[4]), q[5], float(q[6]))
ts = sorted(r); grid = []; k = 0; t = ts[0]
while t <= ts[-1]:
    while k + 1 < len(ts) and abs(ts[k + 1] - t) <= abs(ts[k] - t): k += 1
    grid.append(ts[k]); t = round(t + 0.4, 3)
bad = defaultdict(list)
for a, b in zip(grid, grid[1:]):
    P, Q = r[a], r[b]
    lead = [g for g in P if P[g][2] == 1]
    lh = None
    if lead and lead[0] in Q:
        g = lead[0]; dx, dy = Q[g][0] - P[g][0], Q[g][1] - P[g][1]
        if math.hypot(dx, dy) / (b - a) > 15: lh = math.degrees(math.atan2(dy, dx))
    for g in P:
        if g not in Q: continue
        dx, dy = Q[g][0] - P[g][0], Q[g][1] - P[g][1]; sp = math.hypot(dx, dy) / (b - a)
        if sp < 15: continue
        h = math.degrees(math.atan2(dy, dx))
        face = abs(ang(Q[g][4] - h)); against = abs(ang(h - lh)) if lh is not None and P[g][2] != 1 else 0
        if face > 100 or against > 120:
            bad[g].append(f"{a:.1f}(r{P[g][2]} sp{sp:.0f} walk{h:.0f} face{Q[g][4]:.0f}{' lead' + str(round(lh)) if lh is not None else ''})")
print(log[:300])
for g, v in bad.items(): print(g, len(v), " ".join(v[:14]))
