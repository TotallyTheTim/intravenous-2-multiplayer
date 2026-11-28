"""Game vs sim track for one recorded scene: every ~0.25 s print game pos, sim pos, error (per goon)."""
import sys
from calib import replay, parse
import json, pathlib
mp, name = sys.argv[1], sys.argv[2]
errs, s, frames = replay(mp, name)
t, k, last = 0.0, 0, -1
for i, (dt, d, cmds) in enumerate(frames):
    t += dt
    if int(t / 0.25) != last:
        last = int(t / 0.25)
        row = []
        for g in d:
            st = s.trace[i][1][g] if i < len(s.trace) else None
            row.append(f"{g[-2:]} G({d[g][0]:.0f},{d[g][1]:.0f} v{(d[g][2]**2+d[g][3]**2)**.5:.0f} md{d[g][7]:.2f} p{d[g][6]:.0f}) S({st[0]:.0f},{st[1]:.0f} p{st[3]:.0f}) e{errs[g][i]:.0f}")
        print(f"{t:5.2f} " + " | ".join(row))
