"""Fluid patrol (patrol.lua, blob mode) in the game vs the sim, same start. One game on iv1_3: the N nearest goons are
put on bench/gsim/patrol_test.py's start spots for CASE, every other NPC frozen, goons blind to the player (sensor body,
camera only). Writes %APPDATA%/intravenous2/patrol_trace.txt, records bench/out/patrol/game_<case>.mp4, runs the sim
case with the same trace and prints both side by side.
python patrol_game_test.py [case] [seconds]   (needs the PC: the game grabs input)"""
import math, os, pathlib, re, subprocess, sys, time
from collections import defaultdict

HERE = pathlib.Path(__file__).resolve().parent
H = HERE.parent / "iv2-harness"
sys.path.insert(0, str(H))
sys.path.insert(0, str(HERE / "bench" / "gsim"))
import mp_scenarios as m
from patrol_test import CASES, place, lua_route

GAME = r"C:\Program Files (x86)\Steam\steamapps\common\Intravenous 2"
SAVE = pathlib.Path(os.environ["APPDATA"]) / "intravenous2"
ARGV = [a for a in sys.argv[1:] if not a.startswith("--")]
CASE = ARGV[0] if ARGV else "street5"
C = CASES[CASE]
SECONDS = int(ARGV[1]) if len(ARGV) > 1 else C["seconds"]
OUT = HERE / "bench" / "out" / "patrol"
UM = str(pathlib.Path.home() / ".claude/plugins/cache/universal-modder/universal-modder/0.2.0/bin/um")
GTRACE, STRACE = SAVE / "patrol_trace.txt", OUT / f"sim_{CASE}_trace.txt"


def read(path):
    """{t: {member index: (x, y, rank, phase, view angle)}}, log"""
    rows, log, order = {}, "", []
    for line in path.read_text().splitlines():
        if line.startswith("LOG "):
            log = line[4:]
            continue
        q = line.split()
        t, gid, x, y, rk, ph = q[:6]
        if gid not in order:
            order.append(gid)
        if float(t) > SECONDS:
            continue
        rows.setdefault(round(float(t), 1), {})[order.index(gid)] = (float(x), float(y), int(rk), ph, float(q[6]) if len(q) > 6 else 0.0)
    return rows, log


def ang(a):
    return (a + 180) % 360 - 180


def score(rows, log, step=0.4):
    """Both traces the same way, positions resampled every `step` s (a multiple of both sample rates: the game 0.1 s,
    the sim 0.133 s; snapping to 0.2 s made fake zigzag) with the real time between samples. contact: pair-seconds
    under 25 px (bodies are 24: standing 24.8 apart counts), touches: times a pair closes under 25 px. Wiggle for men
    walking (over 20 px/s at three samples in a row): heading zigzag (deg, the middle heading off its neighbours'
    mean), pace zigzag (px/s), aim zigzag (deg); for followers on legs, followers in the 3 s after a reform, leaders."""
    reforms = [float(x) for x in re.findall(r"([\d.]+) reform", log)]
    if reforms and reforms[0] > 0.5:  # (game log: level time; the trace starts at the first reform)
        reforms = [x - reforms[0] for x in reforms]
    since = lambda t: min([t - x for x in reforms if x <= t] or [99])
    ts = sorted(rows)
    grid, k, t = [], 0, ts[0]
    while t <= ts[-1]:
        while k + 1 < len(ts) and abs(ts[k + 1] - t) <= abs(ts[k] - t):
            k += 1
        grid.append((ts[k], rows[ts[k]]))
        t = round(t + step, 3)
    m = defaultdict(float)
    close = set()
    for (a, p), (b, _) in zip(grid, grid[1:]):
        ids = sorted(p)
        for x, i in enumerate(ids):
            for j in ids[x + 1:]:
                if math.dist(p[i][:2], p[j][:2]) < 25:
                    m["contact"] += b - a
                    if (i, j) not in close:
                        m["touches"] += 1
                        close.add((i, j))
                else:
                    close.discard((i, j))
    for (t0, p0), (t1, p1), (t2, p2), (t3, p3) in zip(grid, grid[1:], grid[2:], grid[3:]):
        for i in p0:
            if not all(i in q for q in (p1, p2, p3)) or min(t1 - t0, t2 - t1, t3 - t2) <= 0:
                continue
            P = (p0[i], p1[i], p2[i], p3[i])
            v = [(P[n + 1][0] - P[n][0], P[n + 1][1] - P[n][1]) for n in range(3)]
            sp = [math.hypot(*u) / d for u, d in zip(v, (t1 - t0, t2 - t1, t3 - t2))]
            if min(sp) <= 20:
                continue
            h = [math.degrees(math.atan2(u[1], u[0])) for u in v]
            key = "lead" if P[1][2] == 1 else ("turn" if since(t1) < 3 else "leg")
            m[key + "H"] += abs(ang(h[1] - (h[0] + ang(h[2] - h[0]) / 2)))
            m[key + "P"] += abs(sp[1] - (sp[0] + sp[2]) / 2)
            m[key + "A"] += abs(ang(P[2][4] - (P[1][4] + ang(P[3][4] - P[1][4]) / 2)))
            m[key + "N"] += 1
    return m


def line(name, m, log):
    f = lambda k: f"{m[k + 'H'] / max(1, m[k + 'N']):4.1f}/{m[k + 'P'] / max(1, m[k + 'N']):4.1f}/{m[k + 'A'] / max(1, m[k + 'N']):5.2f}"
    return f"{name:5} contact {m['contact']:5.1f}s touches {m['touches']:3.0f} | wiggle heading/pace/aim: legs {f('leg')} after turns {f('turn')} leaders {f('lead')}"


def compare(gpath=None):
    g, glog = read(gpath or GTRACE)
    s, slog = read(STRACE)
    print(f"\n== {CASE}: game vs sim (same start)")
    print(line("game", score(g, glog), glog))
    print(line("sim", score(s, slog), slog))
    print(" t     per man: game pos -> off from sim (px)")
    for t in range(0, SECONDS + 1, 4):
        if t in g and t in s:
            d = [math.dist(g[t][i][:2], s[t][i][:2]) for i in sorted(g[t]) if i in s[t]]
            print(f"{t:3d}  phase {g[t][0][3]:6}/{s[t][0][3]:6}  leader {g[t][0][0]:.0f},{g[t][0][1]:.0f}  off " + " ".join(f"{x:4.0f}" for x in d))
    print("game log:", glog[:600])
    print("sim  log:", slog[:600])


if "--compare" in sys.argv:
    compare(OUT / f"game_{CASE}_trace.txt")
    raise SystemExit
if "--table" in sys.argv:  # every case with both traces: game vs sim
    for c in CASES:
        gp, sp_ = OUT / f"game_{c}_trace.txt", OUT / f"sim_{c}_trace.txt"
        if gp.exists() and sp_.exists():
            SECONDS = CASES[c]["seconds"]
            (g, gl), (s_, sl) = read(gp), read(sp_)
            print(c)
            print("  " + line("game", score(g, gl), gl))
            print("  " + line("sim", score(s_, sl), sl))
    raise SystemExit


def ps():
    return set(subprocess.run(["powershell", "-NoProfile", "-Command", "(Get-Process intravenous2 -EA SilentlyContinue).Id"],
                              capture_output=True, text=True).stdout.split())


# the sim first (no game needed): same case, same start
OUT.mkdir(parents=True, exist_ok=True)
sim = subprocess.Popen(["py", "-3.12", str(HERE / "bench" / "gsim" / "patrol_test.py"), CASE, "--mode=blob"],
                       env={**os.environ, "PTRACE": str(STRACE)}, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)

before = ps()
subprocess.Popen([GAME + r"\intravenous2.exe"], cwd=GAME, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, creationflags=0x00000008)
pid = None
for _ in range(60):
    time.sleep(1)
    new = ps() - before
    if new:
        pid = new.pop()
        break
print("pid", pid, flush=True)
try:
    for _ in range(90):
        if (SAVE / f"coop_alive_{pid}.txt").exists():
            break
        time.sleep(1)
    time.sleep(4)
    m.cmd(pid, 'local g = COOP.native.G g.loadingScreen.finished = false COOP.agentContinued = nil g.game.loadMap("iv1_3")', 1)
    for _ in range(90):
        m.cmd(pid, 'local ls = COOP.native.G.loadingScreen if ls.finished and not COOP.agentContinued then COOP.agentContinued = true ls:attemptGoToGame() end', 0.8)
        if m.probe(pid).get("inlevel") == "true":
            break
    subprocess.run(["bash", str(H / "mp.sh"), "focus", pid])
    STEP = ("(function() local G = COOP.native.G local d = G.dialogueHandler "
            "local ls = G.loadingScreen if ls and ls.finished and ls.attemptGoToGame then ls:attemptGoToGame() end "
            "if d and d.isActive and d:isActive() then COOP.debug.press('1') COOP.debug.press('space') return 'talk' end "
            "local l = G.loadoutSelectionMenu if l and l.loadoutMenuOpen and l.loadoutFrame then l.loadoutFrame:kill() return 'loadout' end "
            "return string.format('%.2f', G.game.levelTime or 0) end)()")
    prev = st = None
    for _ in range(40):
        st = m.lua_out(pid, STEP, 0.7)
        if prev and st not in ("talk", "loadout") and prev not in ("talk", "loadout") and st != prev and float(st) > 0.5:
            break
        prev = st
    print("level clock running:", st, flush=True)
    m.cmd(pid, "COOP.houseGod = function() local p = COOP.players[1] if p then p.health = p.maxHealth or 100 end end "
               "table.insert(COOP.frameFns, COOP.houseGod)", 0.4)

    spots = place(C["route"], C["n"])
    xs = [pt["x"] for pt in C["route"]]
    ys = [pt["y"] for pt in C["route"]]
    SETUP = r'''(function() local G = COOP.native.G local P = G.game._squadPatrol local w = G.game.worldObject
if not P then return "no patrol module (main.lua)" end
G.game._houseBlind = true P.squads = {}
local spots = { SPOTS } local cand = {}
for _, g in ipairs(w:getNPCs()) do if not g.dead and g.IDLE_STATE == "goon_idle" and g.state and g.state.id == "goon_idle" and g.getWeapon and g:getWeapon() then
  local x, y = g:getCenter() cand[#cand + 1] = { g = g, d = (x - spots[1][1]) ^ 2 + (y - spots[1][2]) ^ 2 } end end
table.sort(cand, function(a, b) return a.d < b.d end)
if #cand < #spots then return "only " .. #cand .. " goons" end
local mem, keep = {}, {}
for k, s in ipairs(spots) do local g = cand[k].g mem[k], keep[g] = g, true
  g:setPos(s[1], s[2]) if g.body then g.body:setLinearVelocity(0, 0) end
  if g.setPath then g:setPath(nil) end if g.clearPatrolRoute then g:clearPatrolRoute() end
  g.moveSpeed = 43 if g.state and g.state.goToCombat then g.state:goToCombat() end end
local near = {}
for _, n in ipairs(w:getNPCs()) do if not keep[n] then n.finishUpdate = function() end
  local x, y = n:getCenter() if x > XMIN - 120 and x < XMAX + 120 and y > YMIN - 120 and y < YMAX + 120 then near[#near + 1] = string.format("%s %.0f,%.0f", n:getID(), x, y) end end end
local p = COOP.players[1] p:setPos(SPOTS1X, SPOTS1Y - 60) if p.body then p.body:setLinearVelocity(0, 0) for _, f in ipairs(p.body:getFixtures()) do f:setSensor(true) end end
P.newSquad(mem, ROUTE, 2)
G.love.filesystem.write('patrol_trace.txt', '') COOP.ptT0 = G.game.levelTime COOP.ptLast = -1
COOP.ptTrace = function() local t = G.game.levelTime - COOP.ptT0 if t - COOP.ptLast < 0.1 then return end COOP.ptLast = t
  local o = {} for _, sq in ipairs(P.squads) do for _, g in ipairs(sq.members) do local x, y = g:getCenter()
  o[#o + 1] = string.format('%.2f %s %.1f %.1f %d %s %.0f', t, g:getID(), x, y, g._pt.rank, sq.phase, g.viewAngle or 0) end end
  G.love.filesystem.append('patrol_trace.txt', table.concat(o, '\n') .. '\n') end
table.insert(COOP.frameFns, COOP.ptTrace)
local gr = {} for _, x in ipairs({2100, 2300, 2500}) do local row = {} for y = 2528, 2656, 16 do local i = mem[1].grid:worldToIndex(x, y) row[#row + 1] = y .. "=" .. tostring(i and w:getPFGridValue(i)) end gr[#gr + 1] = x .. ": " .. table.concat(row, " ") end
COOP.ptGrid = table.concat(gr, " || ")
local ids = {} for _, g in ipairs(mem) do ids[#ids + 1] = g:getID() .. "(" .. tostring(g.state and g.state.id) .. ")" end
return "squad " .. table.concat(ids, ",") .. " | others near the route: " .. (#near > 0 and table.concat(near, "; ") or "none") end)()'''
    SETUP = (SETUP.replace("SPOTS1X", str(spots[0][0])).replace("SPOTS1Y", str(spots[0][1]))
             .replace("SPOTS", ",".join("{ %.1f, %.1f }" % s for s in spots)).replace("ROUTE", lua_route(C["route"]))
             .replace("XMIN", str(min(xs))).replace("XMAX", str(max(xs))).replace("YMIN", str(min(ys))).replace("YMAX", str(max(ys))))
    print("setup:", m.lua_out(pid, SETUP, 2.0), flush=True)
    rec = subprocess.Popen(["bash", UM, "win", "record", "--pid", pid, "--exe", "intravenous2", "--seconds", str(SECONDS),
                            "--fps", "24", "--no-audio", "--out", str(OUT / f"game_{CASE}")], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    # camera: the player is a sensor at the start; the aim pans the view to the squad's middle
    AIM = ("(function() local P = COOP.native.G.game._squadPatrol local sq = P.squads[1] local sx, sy, n = 0, 0, 0 "
           "for _, g in ipairs(sq.members) do local x, y = g:getCenter() sx, sy, n = sx + x, sy + y, n + 1 end "
           "local p = COOP.players[1] p:setPos(sx / n - 12, sy / n - 80) COOP.debug.aimAt(sx / n, sy / n) "
           "local L for _, g in ipairs(sq.members) do if g._pt.rank == 1 then L = g end end local pp = {} "
           "if L and L.path then for k = 1, math.min(#L.path, 6) do local q = L.path[k] pp[#pp + 1] = type(q) == 'table' and string.format('%.0f,%.0f', q.x or q[1] or 0, q.y or q[2] or 0) or tostring(q) end end "
           "local lx, ly = L:getCenter() "
           "return string.format('%s k=%s %.0f,%.0f err=%s | lead %s %.0f,%.0f path %s', sq.phase, tostring(sq.k), sx / n, sy / n, tostring(P.lastError), L:getID(), lx, ly, table.concat(pp, ' ')) end)()")
    t0 = time.time()
    while time.time() - t0 < SECONDS:
        print(f"{time.time() - t0:5.1f}", m.lua_out(pid, AIM, 0.3), flush=True)
        time.sleep(0.7)
    rec.wait(timeout=60)
    print("patrol log:", m.lua_out(pid, "table.concat(COOP.native.G.game._squadPatrol.squads[1].log, ' | ')", 0.6), flush=True)
    print("game grid:", m.lua_out(pid, "COOP.ptGrid", 0.5), flush=True)
    print("patrol error:", m.lua_out(pid, "tostring(COOP.native.G.game._squadPatrol.lastError)", 0.5), flush=True)
    print("mod errors:", m.lua_out(pid, "tostring(COOP.log and COOP.log.errors or 0)", 0.5), flush=True)
    m.cmd(pid, "COOP.native.G.love.filesystem.append('patrol_trace.txt', 'LOG ' .. table.concat(COOP.native.G.game._squadPatrol.squads[1].log, ' | ') .. '\\n')", 0.5)
    mkv = OUT / f"game_{CASE}.mkv"
    if mkv.exists():
        subprocess.run(["ffmpeg", "-y", "-loglevel", "error", "-i", str(mkv), "-vf", "scale=960:-2", "-c:v", "libx264", "-crf", "26",
                        "-preset", "veryfast", "-pix_fmt", "yuv420p", "-movflags", "+faststart", str(OUT / f"game_{CASE}.mp4")])
        print("video:", OUT / f"game_{CASE}.mp4", flush=True)
finally:
    if pid:
        subprocess.run(["powershell", "-NoProfile", "-Command", f"Stop-Process -Id {pid} -Force"])
        print("game", pid, "closed", flush=True)
    print(sim.communicate()[0][-600:], flush=True)
if GTRACE.exists() and STRACE.exists():
    import shutil
    shutil.copy(GTRACE, OUT / f"game_{CASE}_trace.txt")
    compare(OUT / f"game_{CASE}_trace.txt")
