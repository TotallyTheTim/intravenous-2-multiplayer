"""House clearing in the game-faithful sim: the mod's own tactics.lua drives goons that run the game's own movement,
pathfinding and door code. Same setup as house_test.py in game: the player waits in the plan's last room, the
nearest TEAM goons get the push (T.startClear), everyone else stands still.

Run: py -3.12 bench/gsim/house.py <map> <x> <y> [--team=8] [--seconds=80] [--video] [--offscreen]
  x, y: a point inside the building. --offscreen: goons update round-robin like off-camera goons in game.
"""
import json, math, os, pathlib, re, sys  # noqa: F401
from sim import Sim

HERE = pathlib.Path(__file__).parent
ARGV = [a for a in sys.argv[1:] if not a.startswith("--")]
OPT = dict((a[2:].split("=", 1) + [""])[:2] for a in sys.argv[1:] if a.startswith("--"))


def goons_from_dump(s, near, radius=1400):
    """The level's walking goons (dynamic bodies in the geometry dump) within radius of the building."""
    out = []
    for b in s.geo["bodies"]:
        if b["type"] == "dynamic" and b.get("cls") == "goon" and math.dist((b["x"], b["y"]), near) < radius:
            out.append((b["id"], b["x"], b["y"]))
    return out


VIDEO = "video" in OPT
ROLE = {"stack": (255, 210, 60), "enter": (255, 90, 60), "dom": (255, 60, 60), "hold": (90, 200, 255),
        "window": (180, 120, 255), "keep": (120, 255, 120), "push": (200, 200, 200)}


def role_colour(task):
    for k, c in ROLE.items():
        if task.startswith(k):
            return c
    return (255, 255, 255)


def snapshot(s):
    """One video frame: goons (pos, aim, speed, push role) and door leaves near the building."""
    x0, y0, x1, y1 = s.bbox
    raw = s.L.run(f'''local o = {{}}
for _, g in ipairs(SIM.goons) do if g.x > {x0} and g.x < {x1} and g.y > {y0} and g.y < {y1} then
  o[#o + 1] = string.format("G %s %.1f %.1f %.1f %s %s", g.id, g.x, g.y, g.viewAngle or 0, (tostring(g._hcPush and (g._hcTask or "push") or "-"):gsub(" ", "_")),
    g._hcGoal and string.format("%.0f,%.0f", g._hcGoal.x, g._hcGoal.y) or "-")
  local ln = {{}} for _, o in ipairs(g._blobN or {{}}) do ln[#ln + 1] = o.id end
  o[#o] = o[#o] .. " " .. (#ln > 0 and table.concat(ln, ",") or "-") end end
for _, d in ipairs(SIM.doors) do if d.jointX > {x0} and d.jointX < {x1} and d.jointY > {y0} and d.jointY < {y1} then
  o[#o + 1] = string.format("D %.1f %.1f %.4f %.0f", d.jointX, d.jointY, d.body.a, d.width) end end
local p = SIM.push o[#o + 1] = "P " .. tostring(p.phase) .. " " .. tostring(p.log[#p.log] or "")
-- barrel sweep (Tim): each push goon's barrel ray (his view angle) to the first wall / closed door, the sweep since the
-- last frame in 2 degree steps; "C x y" = a building room tile a barrel passed over for the first time, "R" = the ray
local B, b = p.B, p.cordon and p.cordon.b
if B and b then
  if not SIM._sweep then SIM._sweep, SIM._pa = {{}}, {{}}
    for _, r in ipairs(b.rooms) do for _, i in ipairs(r.tiles) do local x, y = B.g.centre(i) o[#o + 1] = string.format("A %d %d", x, y) end end end
  local mine = {{}} for _, r in ipairs(b.rooms) do for _, i in ipairs(r.tiles) do mine[i] = true end end
  local open = {{}} for _, d in ipairs(SIM.doors) do if d.opened or d.moving then open[d.id] = true end end
  for _, g in ipairs(p.all) do if not g.dead and g._hcPush == p then
    local a1 = math.rad(g.viewAngle or 0) local a0 = SIM._pa[g.id] or a1
    local da = (a1 - a0 + math.pi) % (2 * math.pi) - math.pi
    local n = math.max(1, math.ceil(math.abs(da) / math.rad(1)))
    local fan = {{ string.format("F %.0f %.0f", g.x, g.y) }}
    for k = 0, n do local a = a0 + da * k / n local dx, dy = math.cos(a), math.sin(a) local ex, ey = g.x, g.y
      for d = 6, 400, 2 do local i = B.g.index(g.x + dx * d, g.y + dy * d) if SIM.tactics.H.opaque(B, i, open) then break end
        ex, ey = g.x + dx * d, g.y + dy * d end
      fan[#fan + 1] = string.format("%.0f %.0f", ex, ey)
      if k == n then o[#o + 1] = string.format("R %.0f %.0f %.0f %.0f", g.x, g.y, ex, ey) end end
    o[#o + 1] = table.concat(fan, " ")
    SIM._pa[g.id] = a1 end end
end
return table.concat(o, string.char(10))''').decode()
    f = {"t": s.t, "goons": [], "doors": [], "lines": [], "text": ""}
    pos, links = {}, []
    for line in raw.split(chr(10)):
        p = line.split(" ")
        if p[0] == "G":
            gid, x, y, a, task, goal = p[1], float(p[2]), float(p[3]), float(p[4]), p[5], p[6]
            pos[gid] = (x, y)
            if len(p) > 7 and p[7] != "-":  # fluid movement: merged teammates (the blob's links)
                links += [(gid, o) for o in p[7].split(",") if gid < o]
            b = s.goons[gid]
            spd = math.hypot(*b.linearVelocity) * 30
            col = None if task == "-" else role_colour(task)
            vx, vy = b.linearVelocity
            f["goons"].append((gid, x, y, a, spd, col and col + (255,), None if task == "-" else f"{gid[-2:]} {task.replace('_', ' ')}",
                               {"weapon": s.weapons.get(gid, "mini_uzi"), "move": math.degrees(math.atan2(vy, vx)) if spd > 20 else None}))
            if goal != "-" and task != "-":
                gx, gy = map(float, goal.split(","))
                f["lines"].append((x, y, gx, gy, (255, 255, 255, 70)))
        elif p[0] == "D":
            f["doors"].append((float(p[1]), float(p[2]), float(p[3]), float(p[4])))
        elif p[0] == "P":
            f["text"] = " ".join(p[1:])
        elif p[0] == "A":
            f.setdefault("area", []).append((int(p[1]), int(p[2])))
        elif p[0] == "F":  # a barrel's sweep since the last frame: his position, then the ray ends
            v = list(map(float, p[1:]))
            f.setdefault("fans", []).append([(v[k], v[k + 1]) for k in range(0, len(v), 2)])
        elif p[0] == "R":
            f.setdefault("rays", []).append(tuple(map(float, p[1:5])))
    for ga, gb in links:
        if ga in pos and gb in pos:
            f["lines"].append((*pos[ga], *pos[gb], (90, 230, 255, 200)))
    return f


def measure(s, met, hist, prev_md, dt=4 / 60):
    """Push goons, every 4 frames: pressed (two closer than 22 px), bumps (side-steps started), stuck (a goal more
    than 28 px away and under 4 px moved in the last second)."""
    raw = s.L.run('''local o = {} for _, g in ipairs(SIM.push.all) do local gl = g._hcGoal
o[#o + 1] = string.format("%s %.1f %.1f %.3f %s", g.id, g.x, g.y, g.moveDuration or 0,
  (gl and game.levelTime >= gl.at) and string.format("%.0f %.0f", gl.x, gl.y) or "- -") end return table.concat(o, string.char(10))''').decode()
    rows = [r.split() for r in raw.split(chr(10)) if r]
    pts = [(float(r[1]), float(r[2])) for r in rows]
    for i in range(len(pts)):
        for j in range(i + 1, len(pts)):
            dd = math.dist(pts[i], pts[j])
            if dd < 22:
                met["pressed"] += dt
            if dd < 16:
                met["through"] += dt
            if dd < 25:
                met["touch"] += dt
    for r, p in zip(rows, pts):
        g, md = r[0], float(r[3])
        if md > 0 and prev_md.get(g, 0) <= 0:
            met["bumps"] += 1
        prev_md[g] = md
        h = hist.setdefault(g, [])
        h.append((s.t, p))
        while h and s.t - h[0][0] > 1.0:
            h.pop(0)
        if r[4] != "-" and math.dist(p, (float(r[4]), float(r[5]))) > 28 and s.t - h[0][0] > 0.9 and math.dist(h[0][1], p) < 4:
            met["stuck"] += dt


def stand_up(s, x, y):
    """A seated goon (on a chair) gets up onto the nearest free floor tile of his room: the game makes him dynamic
    where he sits and he slides off the chair on the open side; spawned on the chair in the sim, Box2D shoved goon_44
    out through a thin wall (2026-11-26 replay: a shortcut the game doesn't have)."""
    W, rows = s.map["width"], s.map["rows"]
    chairs = [(b["x"], b["y"]) for b in s.geo["bodies"] if b["type"] == "static" and b.get("cls") in ("sitable_object", "map_obstacle")
              and math.dist((b["x"], b["y"]), (x, y)) < 80]
    tx, ty = int(x // 16), int(y // 16)
    seen, q = {(tx, ty)}, [(tx, ty)]
    while q:
        cx, cy = q.pop(0)
        px, py = cx * 16 + 8, cy * 16 + 8
        # (a tile with no wall next to it: wall bodies are thicker than their tiles, a body 12 px from one is in it)
        clear = all(rows[cy + dy][cx + dx] not in "#x " for dx in (-1, 0, 1) for dy in (-1, 0, 1))
        if rows[cy][cx] == "." and clear and all(math.dist((px, py), c) > 22 for c in chairs) and math.dist((px, py), (x, y)) > 16:
            return px, py
        for nx, ny in ((cx + 1, cy), (cx - 1, cy), (cx, cy + 1), (cx, cy - 1)):
            if (nx, ny) not in seen and 0 <= ny < len(rows) and 0 <= nx < W and rows[ny][nx] not in "# " and math.dist((nx * 16, ny * 16), (x, y)) < 96:
                seen.add((nx, ny))
                q.append((nx, ny))
    return x, y


def run(mp, x, y, team=8, seconds=80.0, offscreen=False):
    s = Sim(mp, tactics=True)
    if os.environ.get("BLOB"):  # tuning sweeps: BLOB="sep=44,push=2"
        s.L.run("local B = SIM.tactics.BLOB " + " ".join(f"B.{kv.split('=')[0]} = {kv.split('=')[1]}" for kv in os.environ["BLOB"].split(",")))
    if "old" in OPT:  # the movement before fluid (files, give-way, step-aside)
        s.L.run("SIM.tactics.FLUID = false")
    s.weapons = {n["id"]: n.get("weapon") for n in s.map["npcs"]}  # each goon's gun (for the sprites)
    if offscreen:
        s.L.run("SIM.allInView = false")
    starts = OPT.get("starts")
    replay = OPT.get("replay")
    seated = {}
    if replay:  # the exact in-game start (house_test.py's house_start.txt): every goon, his gun, the doors
        frozen_ids = []
        # (with --starts too: the push team where the trace's first block has them, 0.1 s into the push; the start
        # file is written a moment before the push and the goons were walking)
        at = {}
        if starts and not replay:
            for line in open(starts).read().split(chr(10) + "T ")[0].splitlines():
                q = line.split()
                if q and q[0] == "G":
                    at[q[1]] = (float(q[2]), float(q[3]))
        for line in open(replay).read().splitlines():
            p = line.split()
            if p and p[0] == "G" and p[5] != "true" and p[1] in {b["id"] for b in s.geo["bodies"] if b.get("cls") == "goon"}:
                gx, gy = at.get(p[1], (float(p[2]), float(p[3])))
                if p[6].startswith("goon_idle_sitting"):
                    seated[p[1]] = stand_up(s, gx, gy)  # (gets up after the plan: the game plans with him on the chair)
                s.add(p[1], gx, gy, float(p[7]), 80)
                cat = p[4]
                # (his idle state and mission flag: tactics' usable() skips seated / mission goons; older dumps: the
                # current state stands in)
                idle = p[8] if len(p) > 8 else (p[6] if p[6].startswith("goon_idle") else "goon_idle")
                mfod = "true" if len(p) > 9 and p[9] == "true" else "nil"
                s.L.run(f'local g = SIM.byId["{p[1]}"] g.weapon = setmetatable({{ category = "{cat}", SHOTGUN = {"true" if cat == "SHOTGUN" else "false"}, '
                        f'PISTOL = {"true" if cat == "HANDGUN" else "false"} }}, {{ __index = SIM.fakeWeapon }}) g.IDLE_STATE = "{idle}" g.missionFailureOnDeath = {mfod}')
                frozen_ids.append(p[1])
            elif p and p[0] == "D" and p[1] in s.doors:
                s.set_door(p[1], p[2] == "true", float(p[3]))  # (radians: door.setPivot; degrees put gates at nonsense angles)
        s.replay_ids = frozen_ids
        if "simgrid" not in OPT and not os.environ.get("SIMGRID"):  # the game's pathfinding grid as dumped (doors, pushed props): the sim plans on the same tiles
            fl = [q for q in (l.split() for l in open(replay).read().splitlines()) if q and q[0] == "F"]
            if fl:
                s.L.run("local t = {" + ",".join(f"[{q[1]}]={q[2]}" for q in fl) + "} for i, v in pairs(t) do SIM.pfGrid[i] = v end")
        if "sqdbg" in OPT:
            print("sqdbg PF:", s.L.run("local w = game.worldObject local PF = w.PATHFIND_TILE_STATE or world.PATHFIND_TILE_STATE return tostring(w.PATHFIND_TILE_STATE) .. ' ' .. tostring(PF and PF.FREE) .. ' ' .. type(w:getPFGridValue(14000)) .. ' sq=' .. tostring(SIM.tactics.SQUARE_DOORS)")) ; print("sqdbg:", s.L.run("local w = game.worldObject local o = {} local n = 0 for _, d in ipairs(w:getObjects()) do n = n + 1 if n < 4 then local l = d:getPFGridUpdateIndexes() or {} local v = {} for _, i in ipairs(l) do v[#v + 1] = tostring(w:getPFGridValue(i)) end o[#o + 1] = d.id .. ' DOOR=' .. tostring(d.DOOR) .. ' op=' .. tostring(d.opened) .. ' mv=' .. tostring(d.moving) .. ' [' .. table.concat(v, ',') .. ']' end end return n .. ' doors; ' .. table.concat(o, ' ; ')"))
        if "pfcmp" in OPT:  # the game's pathfinding grid (F lines) vs the sim's: print the tiles that differ
            gf = {int(q[1]): q[2] for q in (l.split() for l in open(replay).read().splitlines()) if q and q[0] == "F"}
            sv = s.L.run("local o = {} for i in pairs(SIM.pfGrid) do o[#o + 1] = i .. '=' .. tostring(SIM.pfGrid[i]) end return table.concat(o, ' ')")
            sf = dict(kv.split("=") for kv in str(sv).split())
            W = int(s.L.run("return game.worldObject:getNPCs()[1].grid._gridWidth"))
            diff = [(i, gf[i], sf.get(str(i), "nil")) for i in sorted(gf) if gf[i] != sf.get(str(i), "nil")]
            print("pfcmp:", len(gf), "game tiles,", len(diff), "differ")
            print("door 158:", s.L.run("local d = SIM.doorById['door_u_158'] return string.format('joint %.1f,%.1f body %.1f,%.1f a %.3f w %s h %s opened %s', d.jointX, d.jointY, d.body.x, d.body.y, d.body.a, d.width, d.height, tostring(d.opened))"))
            from collections import Counter
            print("pfcmp kinds:", Counter((g, v) for _, g, v in diff).most_common(10))
            dt = s.L.run("local o = {} for _, d in ipairs(SIM.doors) do for _, l in ipairs({ d.pfGridUpdateIndexes or {}, d.pfGridUpdateIndexesCW or {}, d.pfGridUpdateIndexesCCW or {} }) do for _, i in ipairs(l) do o[#o + 1] = i .. '=' .. d.id end end end return table.concat(o, ' ')")
            dmap = dict(kv.split("=") for kv in str(dt).split())
            print("pfcmp door tiles:", Counter((g, v, str(i) in dmap) for i, g, v in diff).most_common(10))
            for i, g, v in diff[:60]:
                print(f"  tile {i} ({(i % W) * 16 + 8},{(i // W) * 16 + 8}) game {g} sim {v}")
    elif starts:  # the push team where the game had it (first block of an in-game house_trace.txt)
        for line in open(starts).read().split(chr(10) + "T ")[0].splitlines():
            p = line.split()
            if p and p[0] == "G":
                s.add(p[1], float(p[2]), float(p[3]), 0, 80)
    else:
        for gid, gx, gy in goons_from_dump(s, (x, y)):
            s.add(gid, gx, gy, 0, 80)
    r = s.L.run(f'''local T = SIM.tactics local w = game.worldObject
game._houseManual = true game._houseBlind = true
local B = T.buildings(w) local b = B and T.H.buildingAt(B, {x}, {y})
if not b then return "no building at {x},{y}" end
local team = {{}} for _, g in ipairs(SIM.goons) do team[#team + 1] = {{ id = g.id, x = g.x, y = g.y, gun = "SMG" }} end
local dry = T.H.plan(B, b, {{ team[1], team[2] }}, 0, 0) local last = dry.rooms[#dry.rooms]
SIM.player = {{ x = last.cx, y = last.cy }}
T.dbgWalk = {{}}
local ok, push, err = xpcall(T.startClear, debug.traceback, last.cx, last.cy, {team}) if not ok then return "startClear: " .. tostring(push) end
SIM.walkLog = table.concat(T.dbgWalk, string.char(10)) T.dbgWalk = nil
if not push then return "no push: " .. tostring(err) end
SIM.push = push
local keep = {{}} for _, g in ipairs(push.all) do keep[g] = true end
for _, g in ipairs(SIM.goons) do if not keep[g] then g.finishUpdate = function() end g.update = function() end end end
local ids = {{}} for _, g in ipairs(push.all) do ids[#ids + 1] = g.id end
local x0, y0, x1, y1 = 1e9, 1e9, -1e9, -1e9
for _, r in ipairs(b.rooms) do for _, i in ipairs(r.tiles) do local tx, ty = B.g.centre(i) x0, y0, x1, y1 = math.min(x0, tx), math.min(y0, ty), math.max(x1, tx), math.max(y1, ty) end end
SIM.bbox = {{ x0, y0, x1, y1 }}
return string.format("building %d (%d rooms), player %.0f,%.0f, team %s", b.id, #b.rooms, last.cx, last.cy, table.concat(ids, ","))''').decode()
    print(r, flush=True)
    for gid, (sx, sy) in seated.items():  # seated goons stand up (sim: onto free floor; see stand_up)
        s.goons[gid].position = (sx / 30.0, sy / 30.0)
        s.L.run(f'local g = SIM.byId["{gid}"] g.x, g.y, g._bx, g._by = {sx}, {sy}, {sx}, {sy}')
    if OPT.get("walklog"):
        open(OPT["walklog"], "w").write(s.L.run("return SIM.walkLog or ''").decode())
    s.push_ids = []
    if not r.startswith("building"):
        return s, r
    frames, video = [], []
    met = {"pressed": 0.0, "bumps": 0, "stuck": 0.0, "through": 0.0, "touch": 0.0, "hits": 0}
    # body contacts between push teammates (Box2D begin-contact events)
    teamset = set()
    orig_begin = s.listener.BeginContact.__func__ if hasattr(s.listener.BeginContact, "__func__") else None

    def begin(c, _o=s.listener.BeginContact):
        a, b = c.fixtureA.userData, c.fixtureB.userData
        if a in teamset and b in teamset:
            met["hits"] += 1
            if os.environ.get("HITLOG"):
                print(f"HIT {s.t:.1f} {a} {b} " + s.L.run(f'local o = {{}} for _, id in ipairs({{"{a}", "{b}"}}) do local g = SIM.byId[id] local x, y = g:getCenter() o[#o + 1] = string.format("%s %.0f,%.0f %s", id, x, y, tostring(g._hcTask)) end return table.concat(o, " | ")').decode(), flush=True)
        _o(c)
    s.listener.BeginContact = begin
    s.team = teamset
    hist, prev_md = {}, {}
    bb = [float(v) for v in s.L.run("return table.concat(SIM.bbox, ' ')").decode().split()]
    M = 200
    s.bbox = (int(bb[0] - M), int(bb[1] - M), int(bb[2] + M), int(bb[3] + M))
    trace_out = OPT.get("trace")
    tr = open(trace_out, "w") if trace_out else None
    TR = """local p = SIM.push local o = {{ string.format('T %.2f %s %d', game.levelTime - p.t0, p.phase, p.k) }}
for _, g in ipairs(p.all) do local x, y = g:getCenter() local gl = g._hcGoal
o[#o + 1] = string.format('G %s %.1f %.1f %s %s %s %s %s', g.id, x, y, gl and string.format('%.0f', gl.x) or '-', gl and string.format('%.0f', gl.y) or '-',
 gl and tostring(game.levelTime >= gl.at) or '-', tostring(g._hcTask), 'goon_combat')
 o[#o + 1] = string.format('X %s %s %s %s %s %s %s %s %s %s %s %s %s', g.id, g.path and #g.path or 0, tostring(g.pathIdx), g._blobFwd and string.format('%.2f', g._blobFwd) or '-', g._blobD and string.format('%.2f,%.2f', g._blobD[1], g._blobD[2]) or '-', tostring(g.canUsePath), tostring(g.pathBlocked), string.format('%.2f', g.pathBlockTime or 0), tostring(g.moveDuration and string.format('%.2f', g.moveDuration)), gl and gl.asked and string.format('%.1f', game.levelTime - gl.asked) or '-', tostring(gl and gl.fails), tostring(gl and gl.near), tostring(g._hcYield ~= nil)) .. string.format(' %s %s %s %s', tostring(g.__RR == true), g.realPathX and string.format('%.0f', g.realPathX) or '-', g.realPathY and string.format('%.0f', g.realPathY) or '-', tostring(g.pathGridIdx)) o[#o + 1] = string.format('S %s %.1f %.1f %.3f %.2f %.3f %.1f %s', g:getID(), g.moveSpeed or -1, g.desiredSpeed or -1, g.slowdown or -1, (g.health or 0) / (g.maxHealth or 1), g.dampDouble or -1, (function() local vx, vy = g.body:getLinearVelocity() return math.sqrt(vx * vx + vy * vy) end)(), tostring(g.state and g.state.id)) end
for _, d in ipairs(SIM.doors) do local near = false
 for _, g in ipairs(p.all) do local x, y = g:getCenter() if (x - d.jointX) ^ 2 + (y - d.jointY) ^ 2 < 80 ^ 2 then near = true end end
 if near then o[#o + 1] = string.format('N %s %s %s %s %s %.1f %s %s', d.id, tostring(d.opened), tostring(d.moving), tostring(d.closing), tostring(d.bumpClose), math.deg(d.body.a), tostring(d.opener and d.opener.id), tostring(type(d.interactorNPC) == 'table' and d.interactorNPC.id or d.interactorNPC)) end end
return table.concat(o, string.char(10))""".replace("{{", "{").replace("}}", "}")
    # --cue=t:kind[:args];... test cues (Tim: "huh, what's that?"): footsteps:x,y / gunfire:x,y (the nearest goon heard
    # it; the game's hearing does the radius and walls), door:id (toggled by nobody), down:goon_id
    cues = sorted((float(c.split(":")[0]), c.split(":")[1:]) for c in OPT.get("cue", "").split(";") if c)
    while s.t < seconds:
        while cues and s.t >= cues[0][0]:
            _, (kind, *arg) = cues.pop(0)
            if kind in ("footsteps", "gunfire"):
                cx, cy = arg[0].split(",")
                s.L.run(f'''local p = SIM.push local best, bd for _, g in ipairs(p.all) do if not g.dead then local d = (g.x - {cx}) ^ 2 + (g.y - {cy}) ^ 2
if not bd or d < bd then best, bd = g, d end end end SIM.tactics.cue(p, {cx}, {cy}, {"true" if kind == "gunfire" else "false"}, "{kind}", best)''')
            elif kind == "door":
                s.L.run(f'''local d = SIM.doorById["{arg[0]}"] if d.opened then SIM.setDoor(d.id, false, d.closedRotationRad)
else SIM.setDoor(d.id, true, d.closedRotationRad + math.pi / 2) end''')
            elif kind == "down":
                s.L.run(f'local g = SIM.byId["{arg[0]}"] g.dead = true g.finishUpdate = function() end g.update = function() end')
        s.step()
        if tr and s.frame % 6 == 0:
            tr.write(s.L.run(TR).decode() + chr(10))
        if VIDEO and s.frame % 4 == 0 and ("setup" in OPT or s.L.run("local c = SIM.push.cordon return tostring(not c or c.done == true)").decode() == "true"):
            video.append(snapshot(s))  # (from the breach on, the cordon's walk-in left out; --setup: from the start)
        if s.frame % 4 == 0:
            if not teamset:
                teamset.update(s.L.run("local o = {} for _, g in ipairs(SIM.push.all) do o[#o + 1] = g.id end return table.concat(o, ' ')").decode().split())
            measure(s, met, hist, prev_md)
            st = s.L.run('''local p = SIM.push local live = false for _, g in ipairs(p.all) do if g._hcPush == p then live = true end end
local o = { p.phase, tostring(p.k), tostring(live) }
for _, g in ipairs(p.all) do o[#o + 1] = string.format("%s:%s", g.id, tostring(g._hcTask or "-")) end return table.concat(o, " ")''').decode()
            frames.append((s.t, st))
            if "verbose" in OPT and s.frame % 120 == 0:
                print(f"{s.t:5.1f}", s.L.run('''local p = SIM.push local o = { p.phase .. " k" .. tostring(p.k) }
for _, g in ipairs(p.all) do local gl = g._hcGoal
o[#o + 1] = string.format("%s %.0f,%.0f->%s p%s t%s", g.id:sub(-2), g.x, g.y, gl and string.format("%.0f,%.0f", gl.x, gl.y) or "-",
  g.path and #g.path or 0, tostring(g._hcTask or "")) end return table.concat(o, " | ")''').decode(), flush=True)
            if "false" in st.split()[2]:
                done_t = done_t if "done_t" in dir() else s.t  # (1.5 s more on video: where they ended up)
                if not VIDEO or s.t - done_t > 1.5:
                    break
    if tr:
        tr.close()
    log = s.L.run("return table.concat(SIM.push.log, string.char(10))").decode()
    m = re.search(r"building clear in ([0-9.]+) s", log)
    met["clear"] = float(m.group(1)) if m else None
    met["trespass"] = log.count("!!")
    met["timeouts"] = log.count("(timeout)")
    s.metrics = met
    if VIDEO:
        import render
        out = HERE.parent / "out" / "houses" / f"gsim_{mp}_{int(x)}_{int(y)}_t{team}{'_off' if offscreen else ''}{'_old' if 'old' in OPT else ''}.mp4"
        render.render(mp, video, s.bbox, out, title=f"{mp} team {team}")
        print("video:", out)
    return s, log


SUITE = [("iv1_3", 700, 1350, None), ("iv1_3", 700, 1350, "../out/houses/game_trace_iv1_3.txt"), ("iv2_map3", 2200, 900, None)]


def suite():
    print(f"{'case':34} {'clear':>6} {'hits':>5} {'touch':>6} {'pressed':>7} {'through':>7} {'stuck':>6} {'tresp':>5} {'tmout':>5}")
    for mp, x, y, starts in SUITE:
        if starts:
            OPT["starts"] = starts
        else:
            OPT.pop("starts", None)
        s, log = run(mp, x, y, 8, 90.0)
        m = s.metrics
        name = f"{mp} {'game starts' if starts else 'dump starts'}"
        print(f"{name:34} {m['clear'] or -1:6.1f} {m['hits']:5d} {m['touch']:6.1f} {m['pressed']:7.1f} {m['through']:7.1f} {m['stuck']:6.1f} {m['trespass']:5d} {m['timeouts']:5d}", flush=True)


if __name__ == "__main__" and ARGV and ARGV[0] == "suite":
    suite()
elif __name__ == "__main__":
    mp, x, y = ARGV[0], float(ARGV[1]), float(ARGV[2])
    s, log = run(mp, x, y, int(OPT.get("team", 8)), float(OPT.get("seconds", 80)), "offscreen" in OPT)
    print(log)
    print(f"sim time {s.t:.1f} s; errors:", [l[:200] for l in s.log[2:8]])
