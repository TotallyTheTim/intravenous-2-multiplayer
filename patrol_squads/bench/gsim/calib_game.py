"""Ground truth for the goon sim: run movement scenarios in the real game and record every physics frame.

One game, one map. Per scenario: every NPC not in it is switched off (body inactive, logic frozen); the scenario's
goons are teleported, their state logic reduced to running tasks (a puppet: no AI, no sight), and given the same
commands the sim gets. world.update is wrapped to log, every frame: dt and per goon x, y, vx, vy, view angle,
visibility (lighting slows goons), path length, bump-sidestep time left. -> bench/maps/calib_<map>_<scenario>.json

Run: py -3.12 bench/gsim/calib_game.py [map] [scenario ...]   (drives the game: only when Tim is away)
"""
import json, os, pathlib, subprocess, sys, time

HERE = pathlib.Path(__file__).parent
BENCH = HERE.parent
sys.path.insert(0, str(BENCH))
import export_maps as ex  # noqa: E402  (launch / kill / level_state)
m = ex.m
from scenarios import SCENARIOS  # noqa: E402

SAVE = ex.SAVE

SKIP_INTRO = ("(function() local G = COOP.native.G local d = G.dialogueHandler "
              "local ls = G.loadingScreen if ls and ls.finished and ls.attemptGoToGame then ls:attemptGoToGame() end "
              "if d and d.isActive and d:isActive() then COOP.debug.press('1') COOP.debug.press('space') return 'talk' end "
              "local l = G.loadoutSelectionMenu if l and l.loadoutMenuOpen and l.loadoutFrame then l.loadoutFrame:kill() return 'loadout' end "
              "return string.format('%.2f', G.game.levelTime or 0) end)()")

# Once per level: the recorder (world.update wrapper) and the player out of the way (invulnerable, far corner).
INSTALL = r'''local G = COOP.native.G local w = G.game.worldObject
COOP.calGod = COOP.calGod or function() local p = COOP.players[1] if p then p.health = p.maxHealth or 100 end end
table.insert(COOP.frameFns, COOP.calGod)
if not w._calWrapped then
  local orig = w.update
  w.update = function(self, dt, ...)
    local R = COOP.calRec
    if R and R.on then
      local f = { dt }
      for _, g in ipairs(R.goons) do
        local x, y = g.body:getPosition() local vx, vy = g.body:getLinearVelocity()
        f[#f + 1] = string.format("%s %.3f %.3f %.3f %.3f %.2f %.3f %d %.3f %s %.5f %.5f %d", g:getID(), x, y, vx, vy, g.viewAngle or 0,
          g.getVisibility and g:getVisibility() or 1, g.path and #g.path or 0, g.moveDuration or 0, g:getCanUsePath() and "1" or "0",
          g._calU or 0, g._calF or 0, g.__RR and 1 or 0)
        g._calU, g._calF = 0, 0
      end
      R.frames[#R.frames + 1] = table.concat(f, "|")
    end
    return orig(self, dt, ...)
  end
  w._calWrapped = true
end
return "ok"'''

# Per scenario. SPEC is a Lua table: { goons = { {x=, y=, a=, speed=} ... }, cmds = { {t=, i=, x=, y=} ... } }
SETUP = r'''local G = COOP.native.G local w = G.game.worldObject local S = SPEC
local npcs = {}
for _, n in ipairs(w:getNPCs()) do if n.class == "goon" and not n.dead and not n.unconscious and n.body and n.body:getType() == "dynamic" and not n.sitting then npcs[#npcs + 1] = n end end
if #npcs < #S.goons then return "only " .. #npcs .. " goons" end
table.sort(npcs, function(a, b) return a:getID() < b:getID() end)
local R = { on = false, frames = {}, goons = {}, t = 0, cmds = S.cmds, k = 1 }
for i, n in ipairs(npcs) do
  if i <= #S.goons then
    local s = S.goons[i]
    R.goons[i] = n
    n:setPath(nil) n:resetMoveDir() n:setPos(s.x, s.y) n.body:setLinearVelocity(0, 0) n.body:setActive(true)
    n:setViewAngle(s.a) n.targetViewAng = nil n.acceleration = 1 n.pathUseDelay = 0 n.canUsePath = true n.pathBlockTime = 0
    n.disabledCollisionsMap = {} n.collisionResolve = {} n.collisionResolveMap = {} n.pendingActorCollisions = {} n.rangedCollisionsResolve = {}
    if n.state and n.state.goToCombat and n.state.id ~= "goon_combat" then pcall(n.state.goToCombat, n.state) end
    local st = n.state
    st.update = function(self, dt) n.moveSpeed = s.speed self:updateTasks(dt) end
    -- which frames this goon's logic ran (off-screen goons are round-robin: ~30 Hz with dt = 1/30)
    local upd = n._calOrigUpdate or n.update n._calOrigUpdate = upd
    n.update = function(self, dt, ...) self._calU = dt return upd(self, dt, ...) end
    st.onFinishedWalking = function() end -- like a house-clearing push: arriving hands the goon to nothing
    n.finishUpdate = function(self, dt) self._calF = dt self.state:update(dt) end
    n.checkVision = function() end
  else
    n.finishUpdate = function() end n.body:setActive(false)
  end
end
COOP.calRec = R
local ds = {}
for _, o in ipairs(w:getObjects()) do if o.DOOR and o.class == "door" and o.body then
  ds[#ds + 1] = string.format("%s %d %.5f", o:getID(), o.opened and 1 or 0, o.body:getAngle()) end end
R.frames[1] = "DOORS " .. table.concat(ds, ",")
-- movement state carried over from before the scene (stale move direction feeds the back-facing slowdown)
local ini = {}
for _, g in ipairs(R.goons) do ini[#ini + 1] = string.format("%s %.5f %.5f %.5f %.5f %.5f", g:getID(), g.moveNX or 0, g.moveNY or 0,
  g.acceleration or 1, g.topSpeedMult or 1, g.moveToViewDotProduct or 1) end
R.frames[2] = "INIT " .. table.concat(ini, ",")
R.goal = {}
local function ask(i, x, y) R.frames[#R.frames + 1] = string.format("C %d %.1f %.1f", i, x, y) R.goons[i].state:initPathSearchTask(x, y) R.goal[i].asked = R.t end
R.tick = function(dt)
  R.t = R.t + dt
  while R.cmds[R.k] and R.t >= R.cmds[R.k].t do local c = R.cmds[R.k] R.goal[c.i] = { x = c.x, y = c.y } ask(c.i, c.x, c.y) R.k = R.k + 1 end
  -- tactics pushUpdate: not there yet, no path, last ask > 1 s ago -> ask again (after a door, a bump, a failed path)
  for i, gl in pairs(R.goal) do local g = R.goons[i] local x, y = g:getPos()
    if (gl.x - x) ^ 2 + (gl.y - y) ^ 2 > 20 ^ 2 and not g:getPath() and R.t - gl.asked > 1.0 then ask(i, gl.x, gl.y) end end
end
if not COOP.calTickIn then COOP.calTickIn = true table.insert(COOP.frameFns, function(dt) local R = COOP.calRec if R and R.on then R.tick(dt or G.love.timer.getDelta()) end end) end
R.on = true
return "ok " .. #R.goons'''

DUMP = r'''local G = COOP.native.G local R = COOP.calRec R.on = false
G.love.filesystem.write("calib_out.txt", table.concat(R.frames, "\n")) return #R.frames'''


def lua_spec(sc):
    g = ",".join(f"{{x={x},y={y},a={a},speed={sp}}}" for x, y, a, sp in sc["goons"])
    c = ",".join(f"{{t={t},i={i},x={x},y={y}}}" for t, i, x, y in sc["cmds"])
    return f"{{goons={{{g}}},cmds={{{c}}}}}"


def load_level(pid, mp):
    m.cmd(pid, f'local g = COOP.native.G g.loadingScreen.finished = false COOP.agentContinued = nil g.game.loadMap("{mp}")', 1)
    t0 = time.time()
    while time.time() - t0 < 150:
        ex.focus(pid)
        m.cmd(pid, 'local ls = COOP.native.G.loadingScreen if ls.finished and not COOP.agentContinued then COOP.agentContinued = true ls:attemptGoToGame() end', 0.8)
        s = ex.level_state(pid)
        if s.get("map") == mp and (s.get("t", 0) > 0.5 or s.get("finished")):
            break
    prev = None
    for _ in range(40):
        st = m.lua_out(pid, SKIP_INTRO, 0.7)
        if prev and st not in ("talk", "loadout") and prev not in ("talk", "loadout") and st != prev and float(st) > 0.5:
            return True
        prev = st
    return False


def run(mp, names):
    pid = ex.launch()
    try:
        if not load_level(pid, mp):
            print("level did not start", flush=True)
            return
        print("install:", m.lua_out(pid, "(function() " + INSTALL + " end)()", 1.0), flush=True)
        if "--shot" in sys.argv:  # reference picture of the apartment for the renderer
            m.cmd(pid, "local p = COOP.players[1] p:setPos(1000, 1300) if p.body then p.body:setLinearVelocity(0, 0) end", 0.5)
            for _ in range(6):
                m.cmd(pid, "COOP.debug.aimAt(1000, 1300)", 0.3)
            um = str(pathlib.Path.home() / ".claude/plugins/cache/universal-modder/universal-modder/0.2.0/bin/um")
            subprocess.run(["bash", um, "win", "shot", "--exe", "intravenous2", str(BENCH / "out" / f"ref_{mp}.png")])
            print("pos:", m.lua_out(pid, "(function() local c = COOP.native.G.camera return string.format('%.1f %.1f %.3f', c.x or 0, c.y or 0, c.scaleX or c.zoom or 0) end)()", 0.5), flush=True)
        for name in names:
            sc = SCENARIOS[mp][name]
            print(name, "setup:", m.lua_out(pid, "(function() local SPEC = " + lua_spec(sc) + " " + SETUP + " end)()", 1.0), flush=True)
            time.sleep(sc["seconds"])
            out = SAVE / "calib_out.txt"
            out.unlink(missing_ok=True)
            n = m.lua_out(pid, "(function() " + DUMP + " end)()", 1.0)
            for _ in range(20):
                if out.exists():
                    break
                time.sleep(0.3)
            frames = out.read_text().splitlines()
            data = {"map": mp, "scenario": name, "spec": sc, "frames": frames}
            (BENCH / "maps" / f"calib_{mp}_{name}.json").write_text(json.dumps(data))
            print(name, "frames:", n, flush=True)
    finally:
        ex.kill(pid)


if __name__ == "__main__":
    a = [x for x in sys.argv[1:] if not x.startswith("--")]
    mp = a[0] if a else "iv1_3"
    run(mp, a[1:] or list(SCENARIOS[mp]))
