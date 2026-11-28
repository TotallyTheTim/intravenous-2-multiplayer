"""The move-in in game (houses.lua cordon -> waitSpots -> moveIn, as bench/gsim/approach.py): the goons called for a
house clear walk to their waiting spots in the planned order and start delays; run out of view, walk and aim at the
opening in the yellow; lost paths re-asked, door tiles stepped off. Everyone else frozen, goons blind to the player.
Records bench/out/houses/move_<map>.mp4. python move_test.py [map] [seconds] [--bbox=x0,y0,x1,y1] (the game grabs input)"""
import os, subprocess, sys, time, pathlib
H = pathlib.Path(__file__).resolve().parents[1] / "iv2-harness"
sys.path.insert(0, str(H))
import mp_scenarios as m

GAME = r"C:\Program Files (x86)\Steam\steamapps\common\Intravenous 2"
SAVE = pathlib.Path(os.environ["APPDATA"]) / "intravenous2"
ARGV = [a for a in sys.argv[1:] if not a.startswith("--")]
OPT = dict(a[2:].split("=", 1) for a in sys.argv[1:] if a.startswith("--") and "=" in a)
MAP = ARGV[0] if ARGV else "iv2_map3"
SECONDS = int(ARGV[1]) if len(ARGV) > 1 else 25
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
    SETUP = r"""(function() local G = COOP.native.G local T = G.game._buddyTactics local w = G.game.worldObject
local B = T.buildings(w) if not B then return "no buildings" end
local H = T.H local pick
for _, b in ipairs(B.buildings) do local n, sx, sy = 0, 0, 0
  for _, r in ipairs(b.rooms) do for _, i in ipairs(r.tiles) do local x, y = B.g.centre(i) n, sx, sy = n + 1, sx + x, sy + y end end
  local cx, cy = sx / n, sy / n if cx > X0 and cx < X1 and cy > Y0 and cy < Y1 then pick = b break end end
if not pick then return "building not found among " .. #B.buildings end
local e = pick.entrances[1]
local dry = H.plan(B, pick, { { id = "a", x = e.ox, y = e.oy, gun = "SMG" }, { id = "b", x = e.ox, y = e.oy, gun = "SMG" } }, 0, 0)
local last = dry.rooms[#dry.rooms] local p = COOP.players[1]
G.game._houseBlind = true G.game._houseManual = true
local push, err = T.startClear(last.cx, last.cy, 8)
if not push then return "no push: " .. tostring(err) end
local team, byk, keep = {}, {}, {}
for _, g in ipairs(push.all) do local gx, gy = g:getCenter() team[#team + 1] = { id = g:getID(), x = gx, y = gy } byk[#team] = g keep[g] = true end
T.endPush(push, "move-in test")
local c = H.cordon(B, pick, team, function(k, px, py) return T.walkDist(byk[k], px, py) end)
local spots, exposed, seenBy, weight = H.waitSpots(B, pick, c)
local function speedAt(x, y) return weight(B.g.index(x, y)) > 0 and 80 or 160 end
local byId = {} for _, g in ipairs(push.all) do byId[g:getID()] = g end
local function pathOf(id, x, y, sx, sy)
  local g = byId[id] local gr = g.grid
  local ax, ay = gr:worldToGrid(x, y) local bx, by = gr:worldToGrid(sx, sy)
  local pth = G.game.getPath(ax, ay, bx, by)
  if not pth or #pth == 0 then for _, d in ipairs({ { 1, 0 }, { -1, 0 }, { 0, 1 }, { 0, -1 }, { 1, 1 }, { -1, -1 }, { 1, -1 }, { -1, 1 } }) do
    pth = G.game.getPath(ax + d[1], ay + d[2], bx, by) if pth and #pth > 0 then break end end end
  local pts = { x, y }
  for k = 2, #(pth or {}) - 1 do local cx, cy = gr:convertIndexToCoordinates(pth[k]) pts[#pts + 1] = cx * 16 - 8 pts[#pts + 1] = cy * 16 - 8 end
  pts[#pts + 1] = sx pts[#pts + 1] = sy return pts end
local plan = H.moveIn(c, spots, pathOf, speedAt)
for _, n in ipairs(w:getNPCs()) do if not keep[n] then n.finishUpdate = function() end end end
local en = c.door
local sx, sy, sn = 0, 0, 0 for _, sp in ipairs(spots[c.posts[1]] or {}) do sx, sy, sn = sx + sp.x, sy + sp.y, sn + 1 end
if sn > 0 then p:setPos(sx / sn, sy / sn + 40) else p:setPos(en.ox, en.oy) end
COOP.mv = { plan = plan, byId = byId, B = B, seenBy = seenBy, weight = weight, t0 = G.game.levelTime, door = en, log = {} }
local o = {} for k, m in ipairs(plan) do o[#o + 1] = string.format("#%d %s %s d%.2f route %d pts %.0f px", k, m.id, m.post.kind, m.delay, #m.path / 2, m.len) end
return string.format("building %d, %d goons: ", pick.id, #plan) .. table.concat(o, ", ") end)()"""
    SETUP = SETUP.replace("X0", x0).replace("X1", x1).replace("Y0", y0).replace("Y1", y1)
    print("setup:", m.lua_out(pid, SETUP, 3.0), flush=True)
    # the walk-in, every frame: start at the planned delay; run (moveSpeed 80 = 160 px/s) out of view, walk (40) in the
    # yellow facing the opening that sees him; no path and not there -> ask again (off a door tile first)
    # the walk-in, every frame: start at the planned delay; follow the planned route in legs of LEG px (a long walk in
    # one request can fail: the maze goon); run (moveSpeed 80 = 160 px/s) out of view, walk (40) in the yellow facing the
    # opening that sees him; no path -> ask again (off a door tile first); no progress for 6 s -> give up, stay.
    # At the spot: hold it, facing his window / door; drifted > 16 px -> back.
    DRIVE = r"""COOP.mvT = 0 COOP.mvFn = function() local G = COOP.native.G local mv = COOP.mv if not mv then return end
local t = G.game.levelTime - mv.t0 local B, W = mv.B, mv.B.g.W local re = t - COOP.mvT > 0.2 if re then COOP.mvT = t end
local LEG = 320
local function hasPath(g) return (g.state.path and #g.state.path > 0) or (g.path and #g.path > 0) end
local function go(g, i, tx, ty, stuck)
  if B.doorOf[i] or stuck then local best, bd for _, n in ipairs({ i + 1, i - 1, i + W, i - W, i + W + 1, i + W - 1, i - W + 1, i - W - 1 }) do
    if B.m.walk(n) and not B.doorOf[n] then local cx, cy = B.g.centre(n) local d = (cx - tx) ^ 2 + (cy - ty) ^ 2 if not bd or d < bd then best, bd = n, d end end end
    if best then tx, ty = B.g.centre(best) end end
  g.state:initPathSearchTask(tx, ty) end
for _, m in ipairs(mv.plan) do local g = mv.byId[m.id] if g and not g.dead and t >= m.delay then
  local x, y = g:getCenter() local i = B.g.index(x, y)
  local d2 = (x - m.spot.x) ^ 2 + (y - m.spot.y) ^ 2
  local ox, oy = m.post.wx, m.post.wy
  if m.arrived then
    g:setTargetViewAngle(math.atan2(oy - y, ox - x))
    if d2 > 16 ^ 2 and re and not hasPath(g) then go(g, i, m.spot.x, m.spot.y) end
    g.moveSpeed = 80
  elseif m.gaveUp then
  elseif d2 <= 20 ^ 2 or (d2 <= 40 ^ 2 and m.bestK and m.bestK >= #m.path - 1 and t - m.bestT > 2) then
    -- there (or as close as the bodies around the spot let him: route done, 40 px, 2 s no progress)
    m.spot = { x = x, y = y } m.arrived = t mv.log[#mv.log + 1] = string.format("%s at %.1f", m.id, t)
  else
    -- where he is along the planned route (its nearest point); progress = that point moving on (a route round a
    -- building gets no nearer in a straight line for a while)
    local pts, near, nd = m.path, 1, math.huge
    for k = 1, #pts, 2 do local dd = (pts[k] - x) ^ 2 + (pts[k + 1] - y) ^ 2 if dd < nd then near, nd = k, dd end end
    if not m.bestK or near > m.bestK + 2 then m.bestK, m.bestT = near, t end
    if t - m.bestT > 6 then m.gaveUp = true mv.log[#mv.log + 1] = string.format("%s GAVE UP %.0f px short (route point %d/%d)", m.id, math.sqrt(d2), (near + 1) / 2, #pts / 2) end
    if not m.started or (re and not hasPath(g)) or (m.legT and t - m.legT > 1.5) then
      m.started, m.legT = true, t
      -- the next leg: the planned route's point LEG px past the point nearest him (or the spot)
      local tx, ty, acc = m.spot.x, m.spot.y, 0
      for k = near + 2, #pts, 2 do acc = acc + math.sqrt((pts[k] - pts[k - 2]) ^ 2 + (pts[k + 1] - pts[k - 1]) ^ 2)
        if acc >= LEG then tx, ty = pts[k], pts[k + 1] break end end
      -- no path for 0.8 s (his tile gives none: against furniture, in a doorway): a step off it first
      if hasPath(g) then m.noPath = nil else m.noPath = m.noPath or t end
      go(g, i, tx, ty, m.noPath and t - m.noPath > 0.8)
    end
    if mv.weight(i) > 0 then g.moveSpeed = 40 local o = mv.seenBy[i] if o then g:setTargetViewAngle(math.atan2(o.wy - y, o.wx - x)) end
    else g.moveSpeed = 80 end
  end
end end end
table.insert(COOP.frameFns, COOP.mvFn)"""
    m.cmd(pid, DRIVE, 0.4)
    OUT.mkdir(parents=True, exist_ok=True)
    rec = subprocess.Popen(["bash", UM, "win", "record", "--pid", pid, "--exe", "intravenous2", "--seconds", str(SECONDS),
                            "--fps", "24", "--no-audio", "--out", str(OUT / f"move_{MAP}")], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    AIM = ("local mv = COOP.mv if mv then local e = mv.door COOP.debug.aimAt(e.door.x, e.door.y) end")
    POS = r"""(function() local mv = COOP.mv local G = COOP.native.G if not mv then return "no plan" end local o = {}
for k, m in ipairs(mv.plan) do local g = mv.byId[m.id] local x, y = g:getCenter()
o[#o + 1] = string.format("#%d %.0f,%.0f->%.0f,%.0f%s", k, x, y, m.spot.x, m.spot.y, m.arrived and " OK" or (m.gaveUp and " X" or "")) end
return string.format("%.1f | ", G.game.levelTime - mv.t0) .. table.concat(o, " | ") end)()"""
    t0 = time.time()
    while time.time() - t0 < SECONDS:
        m.cmd(pid, AIM, 0.05)
        print(m.lua_out(pid, POS, 0.3), flush=True)
        time.sleep(1.7)
    rec.wait(timeout=60)
    print("arrivals:", m.lua_out(pid, "(function() return COOP.mv and table.concat(COOP.mv.log, ' | ') or 'none' end)()", 0.6), flush=True)
    print("errors:", m.lua_out(pid, "tostring(COOP.log and COOP.log.errors or 0)", 0.5), flush=True)
    mkv = OUT / f"move_{MAP}.mkv"
    if mkv.exists():
        subprocess.run(["ffmpeg", "-y", "-loglevel", "error", "-i", str(mkv), "-vf", "scale=960:-2", "-c:v", "libx264", "-crf", "26",
                        "-preset", "veryfast", "-pix_fmt", "yuv420p", "-movflags", "+faststart", str(OUT / f"move_{MAP}.mp4")])
        print("video:", OUT / f"move_{MAP}.mp4", flush=True)
finally:
    if pid:
        subprocess.run(["powershell", "-NoProfile", "-Command", f"Stop-Process -Id {pid} -Force"])
        print("game", pid, "closed", flush=True)
