"""Fluid (blob) movement test cases: push goons on fake house-clear goals, the mod's own pushUpdate, fluid on vs the
old file / give-way movement. Each case prints numbers + pass/fail and writes a side-by-side MP4 (left: old,
right: fluid) to bench/out/blob/.

Run: py -3.12 bench/gsim/blob_test.py [case ...] [--novideo] [--fluid-only]
"""
import math, os, pathlib, subprocess, sys

from sim import Sim
import house

HERE = pathlib.Path(__file__).parent
OUT = HERE.parent / "out" / "blob"
ARGV = [a for a in sys.argv[1:] if not a.startswith("--")]
OPT = {a[2:] for a in sys.argv[1:] if a.startswith("--")}
SEED = next((o.split("=", 1)[1] for o in OPT if o.startswith("seed=")), None)


def spots(cx, cy, n, gap=36, front_far=False):
    """n goal spots round a point, gap apart (two by two). front_far: the starts' front pair (goons 2 and 4, further
    east) gets the far pair of spots, like the push fills spots (nobody has to squeeze past a man at his spot)."""
    s = [(cx + (k // 2) * gap - (n // 2 - 1) * gap / 2, cy + (k % 2) * gap - gap / 2) for k in range(n)]
    return [s[0], s[2], s[1], s[3]] if front_far and n == 4 else s


# goons: (x, y); goals: per goon (x, y) or None; doors: opened at the start (id, angle); bbox: video crop
CASES = {
    # two goons 150 px apart heading for the same area: they should close up and move as one
    "merge": dict(mp="iv1_3", goons=[(1042, 1110), (1060, 1240)], goals=spots(1420, 1160, 2), seconds=10,
                  bbox=(980, 1040, 1500, 1300)),
    # a blob of four splits: two west, two east
    "unmerge": dict(mp="iv1_3", goons=[(1230, 1140), (1266, 1140), (1230, 1176), (1266, 1176)],
                    goals=[(1060, 1140), (1060, 1176), (1440, 1140), (1440, 1176)], seconds=8, bbox=(980, 1040, 1500, 1300)),
    # four from a room through one doorway into the hallway
    "doorway": dict(mp="iv1_3", goons=[(542, 1297), (582, 1312), (544, 1340), (584, 1344)], goals=spots(800, 1325, 4, front_far=True),
                    doors=[("door_u_200", 0)], seconds=14, bbox=(480, 1180, 1000, 1440)),
    # four down the apartment hallway, west end to east end
    "hallway": dict(mp="iv1_3", goons=[(664, 1312), (700, 1312), (664, 1346), (700, 1346)], goals=spots(930, 1350, 4, front_far=True),
                    seconds=12, bbox=(600, 1240, 1020, 1430)),
    # one man down the hallway: the game's own path following, for the wiggle baseline
    "solo": dict(mp="iv1_3", goons=[(682, 1330)], goals=[(930, 1350)], seconds=6, bbox=(600, 1240, 1020, 1430)),
    # the hallway group splits: two through the top-right door (bathroom), two through the bottom-right door (doors
    # open; the front man of each pair gets the far spot)
    "split": dict(mp="iv1_3", goons=[(664, 1312), (700, 1312), (664, 1346), (700, 1346)],
                  goals=[(962, 1294), (966, 1258), (950, 1432), (950, 1468)],
                  doors=[("door_u_89", -90), ("door_u_161", 90)], seconds=10, bbox=(600, 1220, 1020, 1520)),
    # partner cases (open street; pairs b1+b2, b3+b4, b5+b6):
    # partners start diagonally apart and end in pairs side by side: they have to find each other on the way
    "scramble": dict(mp="iv1_3", goons=[(1020, 1120), (1056, 1176), (1056, 1120), (1020, 1176)],
                     goals=[(1400, 1120), (1436, 1120), (1400, 1176), (1436, 1176)], seconds=8, bbox=(960, 1040, 1500, 1260)),
    # single file down the street, partners not next to each other (b1, b3, b2, b4 from the back), ending in a 2x2:
    # how each pair forms up on the way
    "file4": dict(mp="iv1_3", goons=[(1040, 1150), (1112, 1150), (1076, 1150), (1148, 1150)],
                  goals=[(1400, 1132), (1400, 1168), (1436, 1132), (1436, 1168)], seconds=8, bbox=(960, 1040, 1500, 1260)),
    # three pairs round the corner into the side street (front pair to the far spots)
    "corner6": dict(mp="iv1_3", goons=[(1008, 1120), (1008, 1160), (1040, 1120), (1040, 1160), (1076, 1120), (1076, 1160)],
                    goals=[(1530, 1440), (1566, 1440), (1530, 1476), (1566, 1476), (1530, 1512), (1566, 1512)], seconds=12,
                    bbox=(960, 1040, 1640, 1560)),
    # two pairs from different sides (west street, side street to the south-east) bound for the hallway inside the
    # north door: their routes join in the street (rally at the junction, then on as one group)
    "converge4": dict(mp="iv1_3", goons=[(1020, 1120), (1020, 1176), (1530, 1440), (1566, 1440)],
                      goals=[(800, 1316), (836, 1316), (800, 1348), (836, 1348)], seconds=14, bbox=(760, 1040, 1640, 1500)),
    # a crowd of six from one room through one doorway into the hallway (front men get the far spots; the hallway's
    # bottom row stays off the side doors' leaves)
    "doorway6": dict(mp="iv1_3", goons=sorted([(532, 1232), (532, 1268), (550, 1304), (550, 1340), (586, 1322), (622, 1340)],
                                             key=lambda p: (p[0] - 640) ** 2 + (p[1] - 1330) ** 2),
                     goals=[(868, 1312), (868, 1346), (832, 1312), (832, 1346), (796, 1312), (760, 1312)],
                     doors=[("door_u_200", 0)], seconds=16, bbox=(480, 1180, 1000, 1440)),
    # two pairs head-on in the street
    "crossing": dict(mp="iv1_3", goons=[(1060, 1140), (1060, 1176), (1440, 1140), (1440, 1176)],
                     goals=[(1440, 1140), (1440, 1176), (1060, 1140), (1060, 1176)], seconds=10, bbox=(980, 1040, 1500, 1300)),
}


def run(name, fluid, video=True):
    c = CASES[name]
    s = Sim(c["mp"], tactics=True)
    if os.environ.get("BLOB"):  # tuning sweeps: BLOB="sep=44,push=2"
        s.L.run("local B = SIM.tactics.BLOB " + " ".join(f"B.{kv.split('=')[0]} = {kv.split('=')[1]}" for kv in os.environ["BLOB"].split(",")))
    s.weapons = {}
    ids = [f"b{k + 1}" for k in range(len(c["goons"]))]
    import random
    rnd = random.Random(int(SEED)) if SEED else None  # --seed=N: starts jittered +-5 px (robustness, sweeps)
    for gid, (x, y) in zip(ids, c["goons"]):
        if rnd:
            x, y = x + rnd.uniform(-5, 5), y + rnd.uniform(-5, 5)
        s.add(gid, x, y, 0, 80)
    start_open = s.L.run('local o = {} for _, d in ipairs(SIM.doors) do if d.opened then o[#o + 1] = d.id end end return table.concat(o, " ")').decode().split()
    for did, ang in c.get("doors", []):
        s.set_door(did, True, math.radians(ang))  # (the cases give degrees; door.setPivot takes radians)
    goals = "".join(f'{{ "{gid}", {gx}, {gy} }},' for gid, (gx, gy) in zip(ids, c["goals"]))
    s.L.run(f'''local T = SIM.tactics T.FLUID = {"true" if fluid else "false"}
game._houseBlind = true
local push = {{ all = {{}}, B = T.buildings(game.worldObject), log = {{}}, phase = "{name}", k = 0, roomIdx = {{}}, cleared = {{}}, jobs = {{}} }}
for _, r in ipairs({{ {goals} }}) do local g = SIM.byId[r[1]]
  g._hcPush, g._hcTask, g._hcGoal = push, "move", {{ x = r[2], y = r[3], at = game.levelTime + 0.2 }}
  push.all[#push.all + 1] = g end
-- partners (the push's fixed buddy pairs): b1+b2, b3+b4, b5+b6
for k = 1, #push.all - 1, 2 do push.all[k]._hcBuddy, push.all[k + 1]._hcBuddy = push.all[k + 1], push.all[k] end
SIM.push = push''')
    s.bbox = c["bbox"]
    team = set(ids)
    met = {"hits": 0, "minD": 1e9, "touch": 0.0, "arrive": None, "linked": 0, "moving": 0}
    orig = s.listener.BeginContact

    def begin(ct, _o=orig):
        if ct.fixtureA.userData in team and ct.fixtureB.userData in team:
            met["hits"] += 1
            met.setdefault("hitlog", []).append(f"{s.t:.1f} {ct.fixtureA.userData}-{ct.fixtureB.userData}")
        _o(ct)
    s.listener.BeginContact = begin
    frames, last = [], None
    while s.t < c["seconds"]:
        s.step()
        if s.frame % 2:
            continue
        p = {g: s.pos(g) for g in ids}
        for i, a in enumerate(ids):
            for b in ids[i + 1:]:
                d = math.dist(p[a], p[b])
                met["minD"] = min(met["minD"], d)
                if d < 25:
                    met["touch"] += 2 * s.dt
        if met["arrive"] is None and all(math.dist(p[g], c["goals"][k]) < 40 for k, g in enumerate(ids)):
            met["arrive"] = s.t
        # straggling, while the group travels (until the first man is at his spot): how much further one man is from
        # his nearest teammate than the group's typical spacing (max - median nearest-neighbour distance)
        if s.t > 0.5 and all(math.dist(p[g], c["goals"][k]) > 20 for k, g in enumerate(ids)) and len(ids) > 2:
            nn = sorted(min(math.dist(p[a], p[b]) for b in ids if b != a) for a in ids)
            st = nn[-1] - nn[len(nn) // 2]
            met["strag"] = met.get("strag", 0.0) + st
            met["stragN"] = met.get("stragN", 0) + 1
            met["stragMax"] = max(met.get("stragMax", 0.0), st)
        # partner gap: distance between buddies (b1+b2, b3+b4, ...) while travelling (until the first man is at his spot)
        if s.t > 0.5 and all(math.dist(p[g], c["goals"][k]) > 20 for k, g in enumerate(ids)):
            for k in range(0, len(ids) - 1, 2):
                dpair = math.dist(p[ids[k]], p[ids[k + 1]])
                met["pairSum"] = met.get("pairSum", 0.0) + dpair
                met["pairN"] = met.get("pairN", 0) + 1
                met["pairMax"] = max(met.get("pairMax", 0.0), dpair)
        # wiggle: how much each moving man's heading (velocity) and aim turn per second, every 2 frames
        if s.t > 0.5:
            va = s.L.run('local o = {} for _, g in ipairs(SIM.push.all) do o[#o + 1] = string.format("%.2f", g.viewAngle or 0) end return table.concat(o, " ")').decode().split()
            prev = met.setdefault("_prev", {})
            for k, g in enumerate(ids):
                vx, vy = s.goons[g].linearVelocity
                sp = math.hypot(vx, vy) * 30
                hd = math.degrees(math.atan2(vy, vx))
                aim = float(va[k])
                if g in prev and sp > 30 and prev[g][2] > 30:
                    met["turnH"] = met.get("turnH", 0.0) + abs((hd - prev[g][0] + 180) % 360 - 180)
                    met["turnA"] = met.get("turnA", 0.0) + abs((aim - prev[g][1] + 180) % 360 - 180)
                    met["turnT"] = met.get("turnT", 0.0) + 2 * s.dt
                    # zigzag: the middle of three headings off the mean of its neighbours (a smooth curve: ~0)
                    h3 = met.setdefault("_h3", {}).setdefault(g, [])
                    h3.append((hd, aim))
                    if len(h3) > 3:
                        h3.pop(0)
                    if len(h3) == 3:
                        for j, key in ((0, "zigH"), (1, "zigA")):
                            a0, a1, a2 = h3[0][j], h3[1][j], h3[2][j]
                            mid = a0 + ((a2 - a0 + 180) % 360 - 180) / 2
                            met[key] = met.get(key, 0.0) + abs((a1 - mid + 180) % 360 - 180)
                        met["zigN"] = met.get("zigN", 0) + 1
                elif g in met.get("_h3", {}):
                    met["_h3"][g] = []
                prev[g] = (hd, aim, sp)
        if s.t > 0.5:
            row = s.L.run('local o = {} for _, g in ipairs(SIM.push.all) do o[#o + 1] = (g.path and "m" or "-") .. #(g._blobN or {}) end return table.concat(o, " ")').decode().split()
            for r in row:
                if r[0] == "m":
                    met["moving"] += 1
                    met["linked"] += r[1:] != "0"
        if video and s.frame % 4 == 0:
            frames.append(house.snapshot(s))
        last = p
    met["linkedShare"] = met["linked"] / max(1, met["moving"])
    met["stragAvg"] = met.get("strag", 0.0) / max(1, met.get("stragN", 0))
    met["wiggleH"] = met.get("turnH", 0.0) / max(1e-6, met.get("turnT", 0.0))  # deg/s of heading change while moving
    met["wiggleA"] = met.get("turnA", 0.0) / max(1e-6, met.get("turnT", 0.0))  # deg/s of aim change while moving
    met["zigH"] = met.get("zigH", 0.0) / max(1, met.get("zigN", 0))  # mean deg off the smooth line, per 2 frames
    met["zigA"] = met.get("zigA", 0.0) / max(1, met.get("zigN", 0))
    met["pairAvg"] = met.get("pairSum", 0.0) / max(1, met.get("pairN", 0))
    met.pop("_prev", None)
    met.pop("_h3", None)
    # doors that opened on the way (the case's own open doors excluded): bumped open in passing
    opened = set(s.L.run('local o = {} for _, d in ipairs(SIM.doors) do if d.opened or d.moving then o[#o + 1] = d.id end end return table.concat(o, " ")').decode().split())
    met["doors"] = sorted(opened - {d for d, _ in c.get("doors", [])} - set(start_open))
    met["final"] = last
    met["errors"] = [l[:160] for l in s.log[2:6]]
    out = None
    if video:
        import render
        tag = os.environ.get("TAG", "")  # e.g. TAG=v3 BLOB=band=0: a labelled variant for side-by-sides
        out = OUT / f"{name}_{'fluid' if fluid else 'old'}{'_' + tag if tag else ''}.mp4"
        render.render(c["mp"], frames, c["bbox"], out, title=f"{name} {'FLUID ' + tag if fluid else 'old'}")
    return met, out


def verdict(name, m):
    """(pass, why) for the fluid run."""
    c = CASES[name]
    ok, why = m["hits"] == 0, [f"hits {m['hits']}"]
    if name == "merge":
        ok &= m["linkedShare"] >= 0.5
        why.append(f"linked {m['linkedShare']:.0%} of moving time (>= 50%)")
    elif name == "unmerge":
        f = m["final"]
        w = ((f["b1"][0] + f["b2"][0]) / 2, (f["b1"][1] + f["b2"][1]) / 2)
        e = ((f["b3"][0] + f["b4"][0]) / 2, (f["b3"][1] + f["b4"][1]) / 2)
        ok &= math.dist(w, e) > 200
        why.append(f"halves {math.dist(w, e):.0f} px apart (> 200)")
    else:
        ok &= m["arrive"] is not None
        why.append(f"all there at {m['arrive']:.1f} s" if m["arrive"] else "not all arrived")
        if name == "hallway":
            ok &= m["minD"] >= 26
            why.append(f"min gap {m['minD']:.0f} px (>= 26)")
    if m["doors"]:
        ok = False
        why.append(f"bumped open {m['doors']}")
    if m["errors"]:
        ok = False
        why.append(f"errors {m['errors']}")
    return ok, ", ".join(why)


def side_by_side(a, b, out):
    subprocess.run(["ffmpeg", "-y", "-loglevel", "error", "-i", str(a), "-i", str(b), "-filter_complex",
                    "[0:v][1:v]hstack=inputs=2,pad=ceil(iw/2)*2:ceil(ih/2)*2", "-c:v", "libx264", "-crf", "24",
                    "-preset", "veryfast", "-pix_fmt", "yuv420p", "-movflags", "+faststart", str(out)], check=True)
    return out


if __name__ == "__main__":
    video = "novideo" not in OPT
    names = ARGV or list(CASES)
    print(f"{'case':9} {'mode':5} {'hits':>4} {'touch':>5} {'minD':>5} {'arrive':>6} {'linked':>6}  verdict")
    fails = 0
    for n in names:
        res = {}
        for fluid in ([True] if "fluid-only" in OPT else [False, True]):
            m, out = run(n, fluid, video)
            res[fluid] = out
            ok, why = verdict(n, m)
            if fluid and not ok:
                fails += 1
            arr = f"{m['arrive']:6.1f}" if m["arrive"] else "     -"
            tag = ("PASS" if ok else "FAIL") if fluid else ""
            print(f"{n:9} {'fluid' if fluid else 'old':5} {m['hits']:4d} {m['touch']:5.1f} {m['minD']:5.0f} {arr} {m['linkedShare']:6.0%}  {tag} {why}"
                  f"  straggle avg {m['stragAvg']:.0f} max {m.get('stragMax', 0):.0f} px  turn {m['wiggleH']:.0f}/{m['wiggleA']:.0f} deg/s  zigzag {m['zigH']:.2f}/{m['zigA']:.2f} deg  partner {m['pairAvg']:.0f}/{m.get('pairMax', 0):.0f} px", flush=True)
        if video and len(res) == 2:
            print("  video:", side_by_side(res[False], res[True], OUT / f"{n}_old_vs_fluid.mp4"))
    sys.exit(1 if fails else 0)
