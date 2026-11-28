"""House clearing in game (Patrol Squads 0.8.x): one game, Politician's House outbuilding (4 rooms). The player
(invulnerable) waits in the last room; the 4 nearest goons get a push; everyone else is frozen; goons in the push
ignore the player (test: watch the drill, not a fight). Records bench/out/houses/game_<map>.mp4 and prints the push
log. python house_test.py [map] [seconds] [--team=4] [--bbox=x0,y0,x1,y1]  (needs the PC: the game grabs input)"""
import os, subprocess, sys, time, pathlib
H = pathlib.Path(__file__).resolve().parents[1] / "iv2-harness"
sys.path.insert(0, str(H))
import mp_scenarios as m

GAME = r"C:\Program Files (x86)\Steam\steamapps\common\Intravenous 2"
SAVE = pathlib.Path(os.environ["APPDATA"]) / "intravenous2"
ARGV = [a for a in sys.argv[1:] if not a.startswith("--")]
OPT = dict(a[2:].split("=", 1) for a in sys.argv[1:] if a.startswith("--") and "=" in a)
MAP = ARGV[0] if ARGV else "iv2_map3"
SECONDS = int(ARGV[1]) if len(ARGV) > 1 else 60
TEAM = int(OPT.get("team", "4"))
BBOX = OPT.get("bbox", "2056,744,2376,1080")  # the outbuilding in the sim (building 1)
OUT = pathlib.Path(__file__).parent / "bench" / "out" / "houses"
UM = str(pathlib.Path.home() / ".claude/plugins/cache/universal-modder/universal-modder/0.2.0/bin/um")


def ps():
    return set(subprocess.run(["powershell", "-NoProfile", "-Command", "(Get-Process intravenous2 -EA SilentlyContinue).Id"],
                              capture_output=True, text=True).stdout.split())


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
    m.cmd(pid, 'local g = COOP.native.G g.loadingScreen.finished = false COOP.agentContinued = nil g.game.loadMap("' + MAP + '")', 1)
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
    prev = None
    for _ in range(40):
        st = m.lua_out(pid, STEP, 0.7)
        if prev and st not in ("talk", "loadout") and prev not in ("talk", "loadout") and st != prev and float(st) > 0.5:
            break
        prev = st
    print("level clock running:", st, flush=True)
    if float(st if st not in ("talk", "loadout") else 0) < 0.5:
        subprocess.run(["bash", str(H / "mp.sh"), "shot", pid, "house_paused"])
        print("paused: see iv2-harness/house_paused_small.png", flush=True)
        raise SystemExit(1)
    m.cmd(pid, "COOP.houseGod = function() local p = COOP.players[1] if p then p.health = p.maxHealth or 100 end end "
               "table.insert(COOP.frameFns, COOP.houseGod)", 0.4)

    x0, y0, x1, y1 = BBOX.split(",")
    SETUP = r'''(function() local G = COOP.native.G local T = G.game._buddyTactics local w = G.game.worldObject
local B = T.buildings(w) if not B then return "no buildings" end
local H = T.H local pick
for _, b in ipairs(B.buildings) do local n, sx, sy = 0, 0, 0
  for _, r in ipairs(b.rooms) do for _, i in ipairs(r.tiles) do local x, y = B.g.centre(i) n, sx, sy = n + 1, sx + x, sy + y end end
  local cx, cy = sx / n, sy / n if cx > X0 and cx < X1 and cy > Y0 and cy < Y1 then pick = b break end end
if not pick then return "building not found among " .. #B.buildings end
local e = pick.entrances[1]
local dry = H.plan(B, pick, { { id = "a", x = e.ox, y = e.oy, gun = "SMG" }, { id = "b", x = e.ox, y = e.oy, gun = "SMG" } }, 0, 0)
local last = dry.rooms[#dry.rooms] local p = COOP.players[1] p:setPos(last.cx, last.cy) if p.body then p.body:setLinearVelocity(0, 0) end
G.game._houseBlind = true
if TRIGGER then
  -- the trigger's test: TEAM goons outside saw the player go in (sighting planted), nobody sees him now
  G.game._houseManual = nil
  local cand = {}
  for _, g in ipairs(w:getNPCs()) do local x, y = g:getCenter()
    if not g.dead and g.IDLE_STATE == "goon_idle" and g.getWeapon and g:getWeapon() and not H.buildingAt(B, x, y) then cand[#cand + 1] = { g = g, d = (x - last.cx) ^ 2 + (y - last.cy) ^ 2 } end end
  table.sort(cand, function(a, b) return a.d < b.d end)
  local keep = {} for k = 1, math.min(TEAM, #cand) do local g = cand[k].g keep[g] = true g:setSightPos(last.cx, last.cy) if g.state and g.state.goToCombat then g.state:goToCombat() end end
  for _, n in ipairs(w:getNPCs()) do if not keep[n] then n.finishUpdate = function() end n.NPC = false end end -- frozen: out of the test (and of any push)
  local en = pick.entrances[1] p:setPos((en.door.x + last.cx) / 2 + (en.ox - en.door.x) * 3, (en.door.y + last.cy) / 2 + (en.oy - en.door.y) * 3)
  return string.format("trigger test: building %d, %d goons with a sighting inside", pick.id, math.min(TEAM, #cand))
end
G.game._houseManual = true
COOP.houseStartDump() T.dbgWalk = {}
local push, err = T.startClear(last.cx, last.cy, TEAM)
G.love.filesystem.write('house_walk.txt', table.concat(T.dbgWalk, string.char(10)) .. string.char(10)) T.dbgWalk = nil
if not push then return "no push: " .. tostring(err) end
local en = dry.entrance p:setPos((en.x + last.cx) / 2 + (en.ox - en.x) * 3, (en.y + last.cy) / 2 + (en.oy - en.y) * 3) -- camera: frame the door and the rooms (goons are blind to the player in this test)
if p.body then for _, f in ipairs(p.body:getFixtures()) do f:setSensor(true) end end -- (Tim: the player never blocks a goon; the sim's player has no body)
local keep = {} for _, g in ipairs(push.all) do keep[g] = true end
for _, n in ipairs(w:getNPCs()) do if not keep[n] then n.finishUpdate = function() end end end
local ids = {} for _, g in ipairs(push.all) do ids[#ids + 1] = g:getID() end
return string.format("building %d (%d rooms), player at %.0f,%.0f, team %s", pick.id, #pick.rooms, last.cx, last.cy, table.concat(ids, ",")) end)()'''
    SETUP = SETUP.replace("if TRIGGER then", "if true then" if "--trigger" in sys.argv else "if false then")
    SETUP = SETUP.replace("X0", x0).replace("X1", x1).replace("Y0", y0).replace("Y1", y1).replace("TEAM", str(TEAM))
    x0_, y0_, x1_, y1_ = BBOX.split(",")
    # the start state for the sim's replay (house.py --replay=): the player, every goon (pos, gun category, in the push,
    # path state), every door (opened, leaf angle in rad) -> %APPDATA%/intravenous2/house_start.txt
    DUMP_PRE = r"""COOP.houseStartDump = function() local G = COOP.native.G local w = G.game.worldObject local o = {}
local p = COOP.players[1] local px, py = p:getCenter() o[#o + 1] = string.format('P %.1f %.1f', px, py)
for _, g in ipairs(w:getNPCs()) do local x, y = g:getCenter() local wp = g.getWeapon and g:getWeapon()
 local cat = wp and (wp.SHOTGUN and 'SHOTGUN' or wp.PISTOL and 'HANDGUN' or wp.category) or 'HANDGUN'
 o[#o + 1] = string.format('G %s %.1f %.1f %s %s %s %.1f %s %s', g:getID(), x, y, type(cat) == 'string' and cat or 'SMG', tostring(g.dead), g.state and g.state.id or '?', g.viewAngle or 0, tostring(g.IDLE_STATE), tostring(g.missionFailureOnDeath == true)) end
for _, d in ipairs(w:getObjects()) do if d.DOOR and d.body and d.jointX then o[#o + 1] = string.format('D %s %s %.5f', d:getID(), tostring(d.opened), d.body:getAngle()) end end
-- the pathfinding grid round the building as the game has it now (index value), for the sim to compare
local any = w:getNPCs()[1] local grid = any.grid local W = grid._gridWidth
for ty = math.floor(Y0 / 16) - 20, math.floor(Y1 / 16) + 20 do for tx = math.floor(X0 / 16) - 20, math.floor(X1 / 16) + 20 do
  local i = grid:worldToIndex(tx * 16 + 8, ty * 16 + 8) local v = i and w:getPFGridValue(i) if v then o[#o + 1] = 'F ' .. i .. ' ' .. tostring(v) end end end
G.love.filesystem.write('house_start.txt', table.concat(o, string.char(10)) .. string.char(10)) return #o end"""
    m.cmd(pid, DUMP_PRE.replace("X0", x0_).replace("X1", x1_).replace("Y0", y0_).replace("Y1", y1_), 0.6)
    (SAVE / "house_trace.txt").unlink(missing_ok=True)
    TRACE = r"""COOP.houseTraceT = 0 COOP.houseTrace = function() local G = COOP.native.G local p = G.game._housePush if not p then return end
local t = G.game.levelTime if t - COOP.houseTraceT < 0.1 then return end COOP.houseTraceT = t
local o = { string.format('T %.2f %s %d', t - p.t0, p.phase, p.k) }
for _, g in ipairs(p.all) do local x, y = g:getCenter() local gl = g._hcGoal
o[#o + 1] = string.format('G %s %.1f %.1f %s %s %s %s %s', g:getID(), x, y, gl and string.format('%.0f', gl.x) or '-', gl and string.format('%.0f', gl.y) or '-',
 gl and tostring(t >= gl.at) or '-', tostring(g._hcTask), g.state and g.state.id or '?')
 o[#o + 1] = string.format('X %s %s %s %s %s %s %s %s %s %s %s %s %s', g:getID(), g.path and #g.path or 0, tostring(g.pathIdx), g._blobFwd and string.format('%.2f', g._blobFwd) or '-', g._blobD and string.format('%.2f,%.2f', g._blobD[1], g._blobD[2]) or '-', tostring(g.canUsePath), tostring(g.pathBlocked), string.format('%.2f', g.pathBlockTime or 0), tostring(g.moveDuration and string.format('%.2f', g.moveDuration)), gl and gl.asked and string.format('%.1f', t - gl.asked) or '-', tostring(gl and gl.fails), tostring(gl and gl.near), tostring(g._hcYield ~= nil)) .. string.format(' %s %s %s %s', tostring(g.__RR == true), g.realPathX and string.format('%.0f', g.realPathX) or '-', g.realPathY and string.format('%.0f', g.realPathY) or '-', tostring(g.pathGridIdx)) o[#o + 1] = string.format('S %s %.1f %.1f %.3f %.2f %.3f %.1f %s', g:getID(), g.moveSpeed or -1, g.desiredSpeed or -1, g.slowdown or -1, (g.health or 0) / (g.maxHealth or 1), g.dampDouble or -1, (function() local vx, vy = g.body:getLinearVelocity() return math.sqrt(vx * vx + vy * vy) end)(), tostring(g.state and g.state.id)) end
for _, id in ipairs(p.doors) do local d = G.game.getObjectByID(id) if d then o[#o + 1] = string.format('D %s %s %s', id, tostring(d:isOpened()), tostring(d.moving)) end end
local w0 = G.game.worldObject
for _, d in ipairs(w0:getObjects()) do if d.DOOR and d.body and d.jointX then local near = false
 for _, g in ipairs(p.all) do local x, y = g:getCenter() if (x - d.jointX) ^ 2 + (y - d.jointY) ^ 2 < 80 ^ 2 then near = true end end
 if near then o[#o + 1] = string.format('N %s %s %s %s %s %.1f %s %s', d:getID(), tostring(d.opened), tostring(d.moving), tostring(d.closing), tostring(d.bumpClose), math.deg(d.body:getAngle()), tostring(d.opener and d.opener.getID and d.opener:getID()), tostring(type(d.interactorNPC) == 'table' and d.interactorNPC.getID and d.interactorNPC:getID() or d.interactorNPC)) end end end
G.love.filesystem.append('house_trace.txt', table.concat(o, '\n') .. '\n') end
table.insert(COOP.frameFns, COOP.houseTrace)"""
    m.cmd(pid, TRACE, 0.4)
    # --cue=t:kind[:args];...  (as house.py --cue): footsteps:x,y / gunfire:x,y = the game's noise:emit with the player
    # as emitter (real hearing: reaction time, walls, range), door:id = the player toggles it, down:goon_id = he dies
    if OPT.get("cue"):
        lst = []
        for c in OPT["cue"].split(";"):
            t, kind, *arg = c.split(":")
            lst.append("{t=%s,k='%s',a='%s'}" % (t, kind, arg[0] if arg else ""))
        CUES = r'''COOP.houseCues = {LIST} COOP.houseCue = function() local G = COOP.native.G local p = G.game._housePush if not p or not COOP.houseCues[1] then return end
local t = G.game.levelTime - p.t0 local c = COOP.houseCues[1] if t < c.t then return end table.remove(COOP.houseCues, 1)
local pl = COOP.players[1]
if c.k == 'footsteps' or c.k == 'gunfire' then local x, y = c.a:match('([%d.]+),([%d.]+)')
  pcall(G.noise.emit, G.noise, tonumber(x), tonumber(y), c.k == 'gunfire' and 900 or 220, pl, c.k == 'gunfire' and G.noise.SOUND_TYPES.GUNFIRE or G.noise.SOUND_TYPES.FOOTSTEP)
elseif c.k == 'door' then local d = G.game.getObjectByID(c.a) if d then pcall(d.interactDoor, d, pl) end
elseif c.k == 'down' then local g = G.game.getObjectByID(c.a) if g then pcall(g.die, g) end end
print('house cue ' .. c.k .. ' ' .. c.a .. ' at ' .. string.format('%.1f', t)) end
table.insert(COOP.frameFns, COOP.houseCue)'''.replace("{LIST}", "{" + ",".join(lst) + "}")
        m.cmd(pid, CUES, 0.4)

    print("setup:", m.lua_out(pid, SETUP, 2.0), flush=True)
    print("push team:", m.lua_out(pid, "(function() local p = COOP.native.G.game._housePush if not p then return 'none' end local o = {} for _, g in ipairs(p.all) do o[#o + 1] = g:getID() end return table.concat(o, ',') end)()", 0.5), flush=True)
    OUT.mkdir(parents=True, exist_ok=True)
    rec = subprocess.Popen(["bash", UM, "win", "record", "--pid", pid, "--exe", "intravenous2", "--seconds", str(SECONDS),
                            "--fps", "24", "--no-audio", "--out", str(OUT / f"game_{MAP}")], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    POS = r'''(function() local G = COOP.native.G local p = G.game._housePush or G.game._houseLast if not p then return "no push" end local o = {}
for _, g in ipairs(p.all) do local x, y = g:getCenter() local gl = g._hcGoal
o[#o + 1] = string.format("%s %s %.0f,%.0f->%s", g:getID():sub(-4), g.state and g.state.id:sub(6, 12) or "?", x, y, gl and string.format("%.0f,%.0f", gl.x, gl.y) or "-") end
return string.format("%.1f %s k=%s | ", G.game.levelTime - p.t0, p.phase, tostring(p.k)) .. table.concat(o, " | ") end)()'''
    # the camera pans toward the aim: aim at the entrance (the stack and breach), not the room the player sits in
    # (the push has no plan until the cordon is in place: its door then)
    AIM = ("local p = (COOP.native.G.game._housePush or COOP.native.G.game._houseLast) if p then local e = p.plan and p.plan.entrance "
           "if not e and p.cordon then local d = p.cordon.c.door e = { x = d.door.x, y = d.door.y, ox = d.ox, oy = d.oy } end "
           "if e then COOP.debug.aimAt(e.x + (e.ox - e.x) * 4, e.y + (e.oy - e.y) * 4) end end")
    WATCH = OPT.get("watch")  # --watch=x,y[,seconds]: aim there first (an off-camera spot to see in the recording)
    if WATCH:
        wx, wy, *ws = WATCH.split(",")
        AIM0 = f"COOP.debug.aimAt({wx}, {wy})"
        WATCH_S = float(ws[0]) if ws else 20
    t0 = time.time()
    while time.time() - t0 < SECONDS:
        m.cmd(pid, AIM0 if WATCH and time.time() - t0 < WATCH_S else AIM, 0.05)
        print(m.lua_out(pid, POS, 0.3), flush=True)
        time.sleep(1.7)
    rec.wait(timeout=60)
    print("doors open at the end:", m.lua_out(pid, "(function() local p = COOP.native.G.game._housePush local o = {} for _, id in ipairs(p.doors) do local d = COOP.native.G.game.getObjectByID(id) o[#o + 1] = tostring(id):sub(-6) .. '=' .. tostring(d and d.opened) end return table.concat(o, ' ') end)()", 0.6), flush=True)
    print("push log:", m.lua_out(pid, "(function() local p = COOP.native.G.game._housePush return p and table.concat(p.log, ' | ') or 'none' end)()", 0.6), flush=True)
    print("errors:", m.lua_out(pid, "tostring(COOP.log and COOP.log.errors or 0)", 0.5), flush=True)
    mkv = OUT / f"game_{MAP}.mkv"
    if mkv.exists():
        subprocess.run(["ffmpeg", "-y", "-loglevel", "error", "-i", str(mkv), "-vf", "scale=960:-2", "-c:v", "libx264", "-crf", "26",
                        "-preset", "veryfast", "-pix_fmt", "yuv420p", "-movflags", "+faststart", str(OUT / f"game_{MAP}.mp4")])
        print("video:", OUT / f"game_{MAP}.mp4", flush=True)
finally:
    if pid:
        subprocess.run(["powershell", "-NoProfile", "-Command", f"Stop-Process -Id {pid} -Force"])
        print("game", pid, "closed", flush=True)
