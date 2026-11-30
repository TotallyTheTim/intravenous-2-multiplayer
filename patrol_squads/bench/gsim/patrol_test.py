"""Patrol squads in the game-faithful sim: files/patrol.lua drives squads (leader walks route points, the rest
follow his trail), MODE fluid vs rigid, on iv1_3's real geometry. Scores per run: squadmate bumps (Box2D contacts
begun), contact time (two closer than 25 px), stuck time (a follower 30+ px off his spot, under 5 px/s, 1 s+),
mean lag (follower to his spot), widest spread, route points reached.

Run: py -3.12 bench/gsim/patrol_test.py [case ...] [--video] [--mode=fluid|rigid|both]
"""
import concurrent.futures as cf
import math
import os
import pathlib
import subprocess
import sys

HERE = pathlib.Path(__file__).parent
sys.path.insert(0, str(HERE))

ARGV = [a for a in sys.argv[1:] if not a.startswith("--")]
OPT = dict((a[2:].split("=", 1) + [""])[:2] for a in sys.argv[1:] if a.startswith("--"))
OUT = HERE.parent / "out" / "patrol"


def P(x, y, wait=0, look=None):
    return {"x": x, "y": y, "wait": wait, "look": look}


STREET = [P(2620, 2592), P(2040, 2592, 3, 90)]
CASES = {
    # straight street (start_route's long leg), out and back, 2-5 men
    **{f"street{n}": dict(n=n, route=STREET, seconds=40) for n in (2, 3, 4, 5)},
    # 90 degree corner (post_barrel_route)
    "corner": dict(n=5, route=[P(420, 2928), P(848, 2928), P(848, 2560, 3, -90)], seconds=30),
    # U round a block (barrel_route)
    "ubend": dict(n=4, route=[P(1408, 2420), P(1408, 2912), P(1920, 2928), P(1936, 2864, 3, -90)], seconds=40),
    # indoors through room 6's closed door into the hallway (single file, a door to open)
    "doorway": dict(n=4, route=[P(560, 1318), P(860, 1330, 3, 0)], seconds=25),
    # a dead end down the hallway: in, turn round, out
    "deadend": dict(n=4, route=[P(720, 1330), P(950, 1345, 2, 0), P(720, 1330, 2, 180)], seconds=35),
    # waiting points (alley1: 5 s waits at both ends)
    "waits": dict(n=4, route=[P(1296, 1696, 5, 150), P(1568, 1696), P(1568, 1376, 5, 270)], seconds=40),
    # a narrow alley, there and back
    "alley": dict(n=3, route=[P(1840, 2128, 3, 135), P(1872, 1808, 3, 295)], seconds=40),
    # two squads meeting head-on in the street
    "headon": dict(n=3, route=[P(2620, 2584), P(2040, 2584, 3, 90)],
                   other=dict(n=3, route=[P(2040, 2600), P(2620, 2600, 3, 90)]), seconds=30),
    # a goon standing in the street
    "passby": dict(n=4, route=STREET, block=(2330, 2596), seconds=30),
}


def place(route, n):
    """Leader ahead on the first leg, the rest behind him towards point 1, 32 px apart."""
    a, b = route[0], route[1]
    ux, uy = b["x"] - a["x"], b["y"] - a["y"]
    d = math.hypot(ux, uy)
    ux, uy = ux / d, uy / d
    return [(a["x"] + ux * 32 * (n - 1 - r), a["y"] + uy * 32 * (n - 1 - r)) for r in range(n)]


def lua_route(route):
    pts = ",".join("{ x = %s, y = %s, wait = %s, look = %s }" % (p["x"], p["y"], p["wait"], "nil" if p["look"] is None else p["look"])
                   for p in route)
    return "{ points = { %s }, circular = false }" % pts


def run(name, mode, video=False):
    from sim import Sim
    c = CASES[name]
    s = Sim("iv1_3", tactics=True)
    s.weapons = {}
    files = HERE.parent.parent / "files"
    s.L.set_global("CH_patrol", (files / "patrol.lua").read_bytes())
    squads = [(c["n"], c["route"])] + ([(c["other"]["n"], c["other"]["route"])] if "other" in c else [])
    ids_all, squad_ids = [], []
    for k, (n, route) in enumerate(squads):
        ids = [f"s{k + 1}m{r + 1}" for r in range(n)]
        for gid, (x, y) in zip(ids, place(route, n)):
            s.add(gid, x, y, 0, 80)
        squad_ids.append(ids)
        ids_all += ids
    if "block" in c:
        s.add("stander", *c["block"], 0, 80)
        s.L.run('local g = SIM.byId["stander"] g.update = function() end g.finishUpdate = function() end')
    mk = []
    for k, (n, route) in enumerate(squads):
        mem = ",".join(f'SIM.byId["{g}"]' for g in squad_ids[k])
        mk.append(f"SIM.patrol.newSquad({{ {mem} }}, {lua_route(route)}, 2)")
    s.L.run(f'''game._houseBlind = true
SIM.patrol = SIM.modEnv.require("patrol")
SIM.patrol.MODE = "{mode}"
SIM.patrol.T = SIM.tactics
{" ".join(f"SIM.patrol.K.{kv.split('=')[0]} = {kv.split('=')[1]}" for kv in os.environ.get("PK", "").split(",") if kv)}
SIM.patrol.install(npcStates.registeredByID.goon_combat)
for _, g in ipairs(SIM.goons) do g.moveSpeed = 43 end
{chr(10).join(mk)}''')
    team = {g: k for k, ids in enumerate(squad_ids) for g in ids}
    met = {"bumps": 0, "contact": 0.0, "stuck": 0.0, "lagSum": 0.0, "lagN": 0, "spread": 0.0}
    orig = s.listener.BeginContact

    def begin(ct, _o=orig):
        a, b = ct.fixtureA.userData, ct.fixtureB.userData
        if a in team and b in team and team[a] == team[b]:
            met["bumps"] += 1
            met.setdefault("bumpLog", []).append(f"{s.t:.1f}:{a[-2:]}-{b[-2:]}")
        _o(ct)
    s.listener.BeginContact = begin
    frames, still = [], {}
    while s.t < c["seconds"]:
        s.step()
        if s.frame % 4:
            continue
        fe = s.L.run('local o = {} for _, sq in ipairs(SIM.patrol.squads) do for _, g in ipairs(sq.members) do local p = g._pt if p.rank > 1 and p.ferr then o[#o + 1] = string.format("%s %.1f %.1f %.1f", sq.phase, p.ferr, p.ferrB, p.ferrL) end end end return table.concat(o, "|")').decode()
        for row in filter(None, fe.split("|")):
            ph, e, eb, el = row.split()
            key = "fw" if ph == "walk" else "fs"
            met[key + "Sum"] = met.get(key + "Sum", 0.0) + float(e)
            met[key + "B"] = met.get(key + "B", 0.0) + abs(float(eb))
            met[key + "L"] = met.get(key + "L", 0.0) + abs(float(el))
            met[key + "N"] = met.get(key + "N", 0) + 1
        info = s.L.run('''local o = {} for _, sq in ipairs(SIM.patrol.squads) do for _, g in ipairs(sq.members) do local p = g._pt
o[#o + 1] = string.format("%s %d %s %s %s %.1f %s", g.id, p.rank, p.tx and string.format("%.1f", p.tx) or "-", p.ty and string.format("%.1f", p.ty) or "-", sq.phase, g.viewAngle or 0, p.direct and "D" or (g._hcGoal and "B" or "-")) end end
return table.concat(o, "\\n")''').decode().splitlines()
        p = {g: s.pos(g) for g in ids_all}
        dt = 4 * s.dt
        for ids in squad_ids:
            for i, a in enumerate(ids):
                for b in ids[i + 1:]:
                    if math.dist(p[a], p[b]) < 25:
                        met["contact"] += dt
            cx = sum(p[g][0] for g in ids) / len(ids)
            cy = sum(p[g][1] for g in ids) / len(ids)
            met["spread"] = max(met["spread"], max(math.dist(p[g], (cx, cy)) for g in ids))
        # jitter, every moving man (over 20 px/s): heading turn (deg/s), zigzag (the middle of 3 headings off its
        # neighbours' mean, deg), pace change (px/s per s), aim turn (deg/s)
        jp = met.setdefault("_j", {})
        for line in info:
            q = line.split()
            gid, va = q[0], float(q[5])
            vx, vy = s.goons[gid].linearVelocity
            sp = math.hypot(vx, vy) * 30
            hd = math.degrees(math.atan2(vy, vx))
            h = jp.setdefault(gid, [])
            h.append((hd, sp, va))
            if len(h) > 3:
                h.pop(0)
            if len(h) >= 2 and sp > 20 and h[-2][1] > 20:
                met["turn"] = met.get("turn", 0.0) + abs((hd - h[-2][0] + 180) % 360 - 180)
                met["pace"] = met.get("pace", 0.0) + abs(sp - h[-2][1])
                met["aim"] = met.get("aim", 0.0) + abs((va - h[-2][2] + 180) % 360 - 180)
                met["jt"] = met.get("jt", 0.0) + dt
                if len(h) == 3 and h[0][1] > 20:
                    mid = h[0][0] + ((h[2][0] - h[0][0] + 180) % 360 - 180) / 2
                    met["zig"] = met.get("zig", 0.0) + abs((h[1][0] - mid + 180) % 360 - 180)
                    met.setdefault("_zt", []).append((s.t, abs((h[1][0] - mid + 180) % 360 - 180), abs(h[1][1] - (h[0][1] + h[2][1]) / 2)))
                    amid = h[0][2] + ((h[2][2] - h[0][2] + 180) % 360 - 180) / 2
                    za = abs((h[1][2] - amid + 180) % 360 - 180)
                    met["zigA"] = met.get("zigA", 0.0) + za
                    if "zigsplit" in OPT:
                        rk, ph = q[1], q[4]
                        key = f"{'lead' if rk == '1' else 'foll'}-{ph}"
                        zs = met.setdefault("zs", {})
                        zp = abs(h[1][1] - (h[0][1] + h[2][1]) / 2)
                        o_ = zs.get(key, (0, 0, 0))
                        zs[key] = (o_[0] + za, o_[1] + 1, o_[2] + zp)
                    met["zigP"] = met.get("zigP", 0.0) + abs(h[1][1] - (h[0][1] + h[2][1]) / 2)
                    met["zigN"] = met.get("zigN", 0) + 1
        rows = []
        for line in info:
            gid, rank, tx, ty, phase, va = line.split()[:6]
            rows.append((gid, int(rank), tx, ty, phase, float(va), line.split()[6]))
            if int(rank) == 1 and phase == "walk":  # front gap: the leader to his nearest squadmate, walking
                mates = [g for ids in squad_ids if gid in ids for g in ids if g != gid]
                if mates:
                    met["frontSum"] = met.get("frontSum", 0.0) + min(math.dist(p[gid], p[g]) for g in mates)
                    met["frontN"] = met.get("frontN", 0) + 1
            if int(rank) > 1 and tx != "-":
                d = math.dist(p[gid], (float(tx), float(ty)))
                vx, vy = s.goons[gid].linearVelocity
                sp = math.hypot(vx, vy) * 30
                if phase == "walk":
                    met["lagSum"] += d
                    met["lagN"] += 1
                if d > 30 and sp < 5:
                    still[gid] = still.get(gid, 0) + dt
                    if still[gid] > 1:
                        met["stuck"] += dt
                else:
                    still[gid] = 0
        if os.environ.get("PTRACE"):  # (patrol_game_test.py: game vs sim, same start)
            met.setdefault("_trace", []).extend(f"{s.t:.2f} {g_} {p[g_][0]:.1f} {p[g_][1]:.1f} {rk_} {ph_} {_v:.0f} {_a} {_b} {_m}" for g_, rk_, _a, _b, ph_, _v, _m in rows)
        if video:
            f = {"t": s.t, "goons": [], "doors": [], "lines": [], "text": ""}
            cols = [(90, 200, 255), (255, 170, 60)]
            for gid, rank, tx, ty, phase, va, _m in rows:
                x, y = p[gid]
                vx, vy = s.goons[gid].linearVelocity
                sp = math.hypot(vx, vy) * 30
                col = cols[team[gid] % 2] if rank > 1 else (255, 255, 255)
                f["goons"].append((gid, x, y, va, sp, col + (255,), f"{rank}", {"weapon": "mini_uzi", "move": math.degrees(math.atan2(vy, vx)) if sp > 20 else None}))
                if tx != "-":
                    f["lines"].append((x, y, float(tx), float(ty), (255, 255, 255, 90)))
            # the blob's links (merged teammates: tactics' _blobN), as in the clear's fluid videos
            lk = s.L.run('local o = {} for _, sq in ipairs(SIM.patrol.squads) do for _, g in ipairs(sq.members) do for _, n in ipairs(g._blobN or {}) do if g.id < n.id then o[#o + 1] = g.id .. " " .. n.id end end end end return table.concat(o, "|")').decode()
            for line in filter(None, lk.split("|")):
                a_, b_ = line.split()
                if a_ in p and b_ in p:
                    f["lines"].append((*p[a_], *p[b_], (90, 230, 255, 220)))
            tr = s.L.run('local o = {} for _, sq in ipairs(SIM.patrol.squads) do local t = sq.trail for k = math.max(1, #t - 40), #t do o[#o + 1] = string.format("%.0f %.0f", t[k].x, t[k].y) end o[#o + 1] = "|" end return table.concat(o, " ")').decode()
            for seg in tr.split("|"):
                v = list(map(float, seg.split()))
                pts = [(v[k], v[k + 1]) for k in range(0, len(v) - 1, 2)]
                for a, b in zip(pts, pts[1:]):
                    f["lines"].append((*a, *b, (255, 255, 120, 110)))
            if "stander" in s.goons:
                x, y = s.pos("stander")
                f["goons"].append(("stander", x, y, 90, 0, (200, 60, 60, 255), "x", {"weapon": "mini_uzi"}))
            for did, b in s.doors.items():
                pass
            f["doors"] = [tuple(map(float, l.split())) for l in s.L.run('local o = {} for _, d in ipairs(SIM.doors) do o[#o + 1] = string.format("%.1f %.1f %.4f %.0f", d.jointX, d.jointY, d.body.a, d.width) end return table.concat(o, "\\n")').decode().splitlines()]
            f["text"] = f"{mode}  bumps {met['bumps']}  contact {met['contact']:.1f}s  stuck {met['stuck']:.1f}s"
            frames.append(f)
    met["lag"] = met["lagSum"] / max(1, met["lagN"])
    met["front"] = met.get("frontSum", 0.0) / max(1, met.get("frontN", 0))
    for key in ("fw", "fs"):  # formation error walking / standing: px off the ideal place, its depth / side parts
        n_ = max(1, met.get(key + "N", 0))
        met[key] = (met.get(key + "Sum", 0.0) / n_, met.get(key + "B", 0.0) / n_, met.get(key + "L", 0.0) / n_)
    jt = max(1e-6, met.get("jt", 0.0))
    met["turnRate"], met["paceRate"], met["aimRate"] = met.get("turn", 0.0) / jt, met.get("pace", 0.0) / jt, met.get("aim", 0.0) / jt
    met["zigA"] = met.get("zigA", 0.0) / max(1, met.get("zigN", 0))
    met["zigP"] = met.get("zigP", 0.0) / max(1, met.get("zigN", 0))
    met["zig"] = met.get("zig", 0.0) / max(1, met.get("zigN", 0))
    met.pop("_j", None)
    log = s.L.run('local o = {} for _, sq in ipairs(SIM.patrol.squads) do for _, l in ipairs(sq.log) do o[#o + 1] = l end end return table.concat(o, " | ")').decode()
    met["points"] = log.count(" at point ")
    # wiggle after turns: heading / pace zigzag in the 6 s after each reform (or turnaround)
    import re as _re
    turns = [float(m_.group(1)) for m_ in _re.finditer(r"(\d+\.\d) (?:reform|turnaround)", log)]
    zt = [z for z in met.pop("_zt", []) if any(0 <= z[0] - t0 < 6 for t0 in turns)]
    met["turnZigH"] = sum(z[1] for z in zt) / max(1, len(zt))
    met["turnZigP"] = sum(z[2] for z in zt) / max(1, len(zt))
    met["log"] = log
    if os.environ.get("PTRACE"):
        pathlib.Path(os.environ["PTRACE"]).write_text(chr(10).join(met.pop("_trace", [])) + chr(10) + "LOG " + log + chr(10))
    met["err"] = s.L.run("return tostring(SIM.patrol.lastError)").decode()
    out = None
    if video:
        import render
        xs = [pt["x"] for r in squads for pt in r[1]] + ([c["block"][0]] if "block" in c else [])
        ys = [pt["y"] for r in squads for pt in r[1]] + ([c["block"][1]] if "block" in c else [])
        bbox = (min(xs) - 140, min(ys) - 140, max(xs) + 140, max(ys) + 140)
        OUT.mkdir(parents=True, exist_ok=True)
        out = OUT / f"{name}_{mode}{os.environ.get('TAG', '')}.mp4"
        render.render("iv1_3", frames, bbox, out, title=f"{name} {mode.upper()}", scale=1 if (bbox[2] - bbox[0]) > 900 else 2)
    return met, out


def one(args):
    name, mode, video = args
    m, out = run(name, mode, video)
    return name, mode, m, out


if __name__ == "__main__":
    names = ARGV or list(CASES)
    modes = ["rigid", "fluid"] if OPT.get("mode", "both") == "both" else OPT["mode"].split(",")
    video = "video" in OPT
    jobs = [(n, m, video) for n in names for m in modes]
    res = {}
    with cf.ProcessPoolExecutor(min(8, len(jobs))) as ex:
        for name, mode, m, out in ex.map(one, jobs):
            res[(name, mode)] = (m, out)
    print(f"{'case':10} {'mode':6} {'bumps':>5} {'contact':>7} {'stuck':>6} {'lag':>5} {'spread':>6} {'points':>6} {'front':>5}  err")
    for name in names:
        for mode in modes:
            m, out = res[(name, mode)]
            if "zigsplit" in OPT:
                print("   zig split (aim, n, pace)", {k: (round(v[0] / v[1], 2), v[1], round(v[2] / v[1], 2)) for k, v in m.get("zs", {}).items()})
            if "bumps" in OPT:
                print("   ", " ".join(m.get("bumpLog", [])), "|", m["log"][:300])
            print(f"{name:10} {mode:6} {m['bumps']:5d} {m['contact']:7.1f} {m['stuck']:6.1f} {m['lag']:5.1f} {m['spread']:6.0f} {m['points']:6d} {m['front']:5.0f}  turn {m['turnRate']:.0f} aim {m['aimRate']:.0f} pace {m['paceRate']:.0f}  {m['err'][:60]}")
    if "sum" in OPT:
        for mode in modes:
            r = [res[(n, mode)][0] for n in names]
            print(f"TOTAL {mode}: bumps {sum(m['bumps'] for m in r)} contact {sum(m['contact'] for m in r):.1f} stuck {sum(m['stuck'] for m in r):.1f} "
                  f"points {sum(m['points'] for m in r)} front {sum(m['front'] for m in r) / len(r):.0f} spread {sum(m['spread'] for m in r) / len(r):.0f} "
                  f"| FORMATION walking {sum(m['fw'][0] for m in r) / len(r):.1f} px (depth {sum(m['fw'][1] for m in r) / len(r):.1f} side {sum(m['fw'][2] for m in r) / len(r):.1f}) standing {sum(m['fs'][0] for m in r) / len(r):.1f} "
                  f"| after turns: heading {sum(m['turnZigH'] for m in r) / len(r):.2f} pace {sum(m['turnZigP'] for m in r) / len(r):.2f} | jitter: heading {sum(m['zig'] for m in r) / len(r):.2f} deg aim {sum(m['zigA'] for m in r) / len(r):.2f} deg pace {sum(m['zigP'] for m in r) / len(r):.2f} px/s")
    if video and len(modes) == 2:
        from blob_test import side_by_side
        for name in names:
            a, b = res[(name, modes[0])][1], res[(name, modes[1])][1]
            side_by_side(a, b, OUT / f"{name}_{modes[0]}_vs_{modes[1]}.mp4")
        print("videos:", OUT)
