"""Replay a recorded game scenario in the sim with the game's own frame times and score it.

Score per goon: position error every frame; pass = 90% of frames within 12 px (a goon radius). Also arrival time.
Run: py -3.12 bench/gsim/calib.py iv1_3 walk [--plot]
"""
import json, math, pathlib, sys
from sim import Sim, M, DAMP, PADE

HERE = pathlib.Path(__file__).parent
MAPS = HERE.parent / "maps"


def parse(frames):
    """-> list of (dt, {id: (x,y,vx,vy,va,vis,plen,md,canuse)}, [cmds before this frame])"""
    out, pending = [], []
    for line in frames:
        if line.startswith(("DOORS", "INIT")):
            continue
        if line.startswith("C "):
            _, i, x, y = line.split()
            pending.append((int(i), float(x), float(y)))
            continue
        parts = line.split("|")
        d = {}
        for p in parts[1:]:
            q = p.split()
            d[q[0]] = tuple(float(v) for v in q[1:])
        out.append((float(parts[0]), d, pending))
        pending = []
    return out


def replay(mp, name):
    rec = json.loads((MAPS / f"calib_{mp}_{name}.json").read_text())
    frames = parse(rec["frames"])
    spec = rec["spec"]
    first = frames[0][1]
    ids = list(first)  # game ids in goon order (sorted like the setup)
    s = Sim(mp)
    for k, gid in enumerate(ids):
        x, y, vx, vy, va = first[gid][:5]
        s.add(gid, x, y, va, spec["goons"][k][3])
    # the game's bump coin flips: frames where a goon's sidestep timer starts
    oracle = {g: [] for g in ids}
    tk = 0.0
    for k in range(1, len(frames)):
        tk += frames[k - 1][0]
        for g in ids:
            a, b = frames[k - 1][1].get(g), frames[k][1].get(g)
            if a and b and a[7] <= 0 < b[7]:
                # where the goon went during the next ~60 ms of its side-step (picks the side, see core.lua)
                t2, k2, ka = 0.0, k, None
                while k2 + 1 < len(frames) and t2 < 0.28:
                    t2 += frames[k2][0]
                    k2 += 1
                    if ka is None and t2 >= 0.08:
                        ka = k2
                a2, c = frames[ka or k][1].get(g, b), frames[k2][1].get(g, b)
                oracle[g].append((round(tk, 4), c[0] - a2[0], c[1] - a2[1]))
    s.L.run("SIM.oracle = {" + ",".join(f'["{g}"]={{{",".join(str(t) for t, _, _ in f)}}}' for g, f in oracle.items()) + "}")
    s.L.run("SIM.sideOracle = {" + ",".join(f'["{g}"]={{{",".join(f"{{{t},{dx:.3f},{dy:.3f}}}" for t, dx, dy in f)}}}' for g, f in oracle.items()) + "}")
    for line in rec["frames"][:3]:
        if line.startswith("INIT "):
            for item in line[5:].split(","):
                g, mnx, mny, acc, tsm, dot = item.split()
                s.L.run(f'local g = SIM.byId["{g}"] if g then g.moveNX, g.moveNY, g.acceleration, g.topSpeedMult, g.moveToViewDotProduct = {mnx}, {mny}, {acc}, {tsm}, {dot} end')
    # doors as they were when the scene started (earlier scenes leave doors open)
    if rec["frames"] and rec["frames"][0].startswith("DOORS "):
        for item in rec["frames"][0][6:].split(","):
            if item:
                did, op, ang = item.split()
                s.set_door(did, op == "1", float(ang))
    # the game's path arrival times (a goon's path count becomes non-zero or changes)
    po = {g: [] for g in ids}
    tk = 0.0
    for k in range(1, len(frames)):
        tk += frames[k - 1][0]
        for g in ids:
            a, b = frames[k - 1][1].get(g), frames[k][1].get(g)
            if a and b and b[6] > 0 and (a[6] == 0 or b[6] != a[6]):
                po[g].append(round(tk, 4))
    s.L.run("SIM.pathOracle = {" + ",".join(f'["{g}"]={{{",".join(map(str, f))}}}' for g, f in po.items()) + "}")
    errs = {g: [] for g in ids}
    for k, (dt, d, cmds) in enumerate(frames):
        for i, x, y in cmds:
            s.goto(ids[i - 1], x, y)
        # the game's frame time and the per-goon lighting
        s.dt = dt
        for g, b in s.goons.items():
            b.linearDamping = DAMP / (1 + dt * DAMP) if PADE else DAMP
            vis = d.get(g, (0,) * 6)[5]
            s.L.run(f'SIM.byId["{g}"].getVisibility = function() return {vis} end')
        s.L.run(f"SIM.dt = {dt}")
        # the game's update schedule (round-robin off screen): goon:update dt / finishUpdate dt this frame (0 = skipped)
        if any(len(v) > 10 for v in d.values()):
            s.schedule = {g: (v[9], v[10], int(v[11]) if len(v) > 11 else 0) for g, v in d.items() if len(v) > 10}
        # compare the state the game recorded at the start of this frame with the sim's
        for g in ids:
            if g in d:
                gx, gy = d[g][0], d[g][1]
                sx, sy = s.pos(g)
                errs[g].append(math.hypot(gx - sx, gy - sy))
        s.step()
    return errs, s, frames


def score(errs):
    res = {}
    for g, e in errs.items():
        e2 = sorted(e)
        res[g] = {"n": len(e), "p50": e2[len(e2) // 2], "p90": e2[int(len(e2) * 0.9)], "max": e2[-1],
                  "within12": sum(1 for v in e if v <= 12) / len(e)}
    return res


if __name__ == "__main__":
    mp, name = sys.argv[1], sys.argv[2]
    errs, s, frames = replay(mp, name)
    for g, r in score(errs).items():
        print(f"{g}: within 12 px {r['within12'] * 100:.0f}%  p50 {r['p50']:.1f}  p90 {r['p90']:.1f}  max {r['max']:.1f}  ({r['n']} frames)")
    if s.log[1:]:
        print("sim log:", s.log[1:6])
