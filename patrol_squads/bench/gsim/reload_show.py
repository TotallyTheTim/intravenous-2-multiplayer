"""Reloads in the sim, on video: a buddy pair fighting an enemy marker at close / medium / far range.
Real (files/tactics.lua on sim goons): when to reload (combat.handleReloading with the buddy hooks: top-up waits,
staggered early reloads, empty always), cover duty for the buddy and its length, covering fire x2 spacing
(applyFireCooldown), the reloader's cover decision and budget (afterUpdate). Stand-ins (the sim has no shooting,
vision or cover points): each goon fires whenever its cooldown allows (one round a shot), and the cover search picks
the nearest wall-side floor spot away from the enemy within the budget; he then really walks there (his path).
Run: py -3.12 bench/gsim/reload_show.py   -> bench/out/reload/reload_show.mp4
"""
import pathlib
import subprocess
import sys

HERE = pathlib.Path(__file__).parent
sys.path.insert(0, str(HERE))

import render  # noqa: E402
from sim import Sim  # noqa: E402

OUT = HERE.parent / "out" / "reload"
SECONDS = 16 if "--turns" not in sys.argv else 14
Y = 2592  # the long street (start_route's leg), open floor
X0 = 2060

SETUP = r'''
local T = SIM.tactics
local COMBAT = npcStates.registeredByID.goon_combat
local A, B = SIM.byId.ra, SIM.byId.rb
local function W(mag)
  local w = { mag = mag, size = 30, rel = false, block = 0, time = 1.7, rangeMin = 1000 }
  function w:getMag() return self.mag end
  function w:getMagSize() return self.size end
  function w:getAlmostFullMagSize() return 24 end
  function w:isReloading() return self.rel end
  function w:reload() self.rel, self.block = true, self.time end
  function w:getWeaponBlock() return self.block end
  return w
end
local E = { x = EX, y = EY }
function E:getPos() return self.x, self.y end
function E:getCenter() return self.x, self.y end
SHOW = { E = E, cover = {}, shots = {}, home = {} }
for _, g in ipairs({ A, B }) do
  g._buddies = { A, B }
  g.getCoverPoint = function() return nil end
  g.getBestEnemy = function() return E end
  g.getEnemyInSight = function() local x, y = g:getCenter() return (not T.sightBlocked(x, y, E.x, E.y)) and E or nil end
  g.getBestHunch = function() return E.x, E.y end
  g.getBestHunchTime = function() return 0 end
  g.state.weaponFireCfg = { distanceStart = 100, distanceFinish = 600, min = 0.14, max = 0.3 }
  g.state.fireCooldown = 0
  g.state._reloadTalk = function() end -- (the reload callout: voice data the sim doesn't have)
  g.state.handleWeaponSuppression = function() SHOW.supp = (SHOW.supp or 0) + 1 end -- (suppressing fire: no gun data here)
  g.getWeapon = function() return g.weapon end
  -- stand-in cover search: the nearest floor tile beside a wall, not nearer the enemy, within his budget
  g.state.handleCoverSearch = function(st)
    local x, y = g:getCenter()
    local budget = g._buddyCoverBudget or 0
    local best, bd
    for dy = -160, 160, 16 do for dx = -160, 160, 16 do
      local px, py = x + dx, y + dy
      local d = math.sqrt(dx * dx + dy * dy)
      local i = g.grid:worldToIndex(px, py)
      local v = i and game.worldObject:getPFGridValue(i)
      -- (the mod's rule: within the budget and out of the enemy's sight - T.sightBlocked, what onCoverSearchFinished checks)
      if v and (v == 0 or v == 1) and d <= budget and T.sightBlocked(E.x, E.y, px, py, true) then
        local wd = T.walkDist(g, px, py) -- (the walk, as the mod's budget check)
        if wd <= budget and (not bd or wd < bd) then best, bd = { px, py }, wd end
      end
    end end
    if best then
      SHOW.cover[g.id] = best
      g.state:initPathSearchTask(best[1], best[2])
    else
      SHOW.cover[g.id] = "none"
    end
  end
end
A.weapon, B.weapon = W(MA), W(MB)
for _, g in ipairs({ A, B }) do local x, y = g:getCenter() SHOW.home[g.id] = { x, y } end
'''

STEP = r'''
local T = SIM.tactics
local COMBAT = npcStates.registeredByID.goon_combat
local dt = 1 / 60
local E = SHOW.E
local o = {}
for _, g in ipairs({ SIM.byId.ra, SIM.byId.rb }) do
  local w, st = g.weapon, g.state
  g:setPathBlocked(false) -- (combat.update does this every frame in game; the covering hold sets it again below)
  -- the reload clock
  if w.rel then
    w.block = w.block - dt
    if w.block <= 0 then
      w.rel, w.block, w.mag = false, 0, w.size
      SHOW.doneT = SHOW.doneT or {}
      SHOW.doneT[g.id] = game.levelTime
      -- (stand-in for the game's peek: reloaded behind cover, back out to his firing spot)
      if type(SHOW.cover[g.id]) == "table" then
        local h = SHOW.home[g.id]
        g.state:initPathSearchTask(h[1], h[2])
        SHOW.cover[g.id] = "back"
        g.state.id = "goon_combat"
      end
    end
  end
  -- the real decisions: reload? (and the hooks); cover run? (afterUpdate)
  local fire = st:handleReloading(w)
  T.afterUpdate(st, dt)
  local x, y = g:getCenter()
  if not SHOW.cover[g.id] or SHOW.cover[g.id] == "none" or w.rel == false then
    g:setTargetViewAngle(math.deg(math.atan2(E.y - y, E.x - x)))
  end
  -- stand-in firing: when the cooldown allows and not reloading
  st.fireCooldown = (st.fireCooldown or 0) - dt
  local shot = false
  local cvt = SHOW.cover[g.id]
  if type(cvt) == "table" then
    local dc = math.sqrt((cvt[1] - x) ^ 2 + (cvt[2] - y) ^ 2)
    if dc < 12 then
      st.id = "goon_combat_cover" -- (stand-in: the game's cover state once he's there)
    elseif not g:getPath() and game.levelTime - (SHOW.ask and SHOW.ask[g.id] or -9) > 0.5 then
      SHOW.ask = SHOW.ask or {} SHOW.ask[g.id] = game.levelTime
      st:initPathSearchTask(cvt[1], cvt[2]) -- (the game's cover move retries: the old demo stood still after a door)
    end
  end
  local sees = not T.sightBlocked(x, y, E.x, E.y)
  if fire and sees and not w.rel and w.mag > 0 and st.fireCooldown <= 0 then
    w.mag = w.mag - 1
    COMBAT.applyFireCooldown(st, E.x, E.y)
    shot = true
  end
  if SHOW.cover[g.id] == "back" and not g:getPath() then SHOW.cover[g.id] = nil end
  if SHOW.cover[g.id] == "none" and not w.rel then SHOW.cover[g.id] = nil end
  local cv = SHOW.cover[g.id]
  o[#o + 1] = string.format("%s %d %s %s %s %s %s", g.id, w.mag, tostring(w.rel), tostring((g._buddyCoverUntil or 0) > game.levelTime),
    tostring(shot), type(cv) == "table" and string.format("%.0f,%.0f", cv[1], cv[2]) or (cv == "back" and string.format("back:%.0f,%.0f", SHOW.home[g.id][1], SHOW.home[g.id][2])) or tostring(cv or "-"), tostring(g._buddyCoverBudget and math.floor(g._buddyCoverBudget) or "-"))
end
return table.concat(o, "|")
'''


def run(label, d, ma, mb):
    s = Sim("iv1_3", tactics=True)
    s.weapons = {"ra": "ak47", "rb": "ak47", "enemy": "mp5"}
    s.add("ra", X0, Y - 22, 0, 80)
    s.add("rb", X0, Y + 22, 0, 80)
    s.add("enemy", X0 + d, Y, 180, 80)
    s.L.run('local g = SIM.byId["enemy"] g.update = function() end g.finishUpdate = function() end')
    s.L.run(SETUP.replace("EX", str(X0 + d)).replace("EY", str(Y)).replace("MA", str(ma)).replace("MB", str(mb)))
    frames, log, prev = [], [], {}
    bbox = (X0 - 200, Y - 170, X0 + max(d, 200) + 120, Y + 170)
    while s.t < SECONDS:
        if TURNS:
            # (scripted: one second after A's reload ends, B's mag drops to 18 = 60 % - he then walks to cover, reloads there)
            s.L.run("local d = SHOW.doneT and SHOW.doneT.ra if d and not SHOW.bForced and game.levelTime >= d + 1 then "
                    "SHOW.bForced = true local w = SIM.byId.rb.weapon w.mag = math.min(w.mag, 18) end")
        out = s.L.run("local f = function() " + STEP + " end local ok, r = xpcall(f, debug.traceback) if not ok then error(r) end return r").decode()
        s.step()
        if "--dbg" in sys.argv and s.frame % 20 == 0 and 3.3 < s.t < 7.5:
            print(s.L.run("local g = SIM.byId.rb return string.format('%.2f pos %.0f,%.0f path=%s idx=%s canUse=%s blocked=%s ms=%s', game.levelTime, g.x, g.y, tostring(g.path and #g.path), tostring(g.pathIdx), tostring(g.canUsePath), tostring(g.pathBlocked), tostring(g.moveSpeed))").decode())
        rows = [r.split() for r in out.split("|")]
        for gid, mag, rel, cov, shot, cvp, budget in rows:
            st = ("RELOAD" if rel == "true" else "") + (" COVERING x2" if cov == "true" else "")
            if prev.get(gid) != (rel, cov, cvp):
                log.append(f"{s.t:5.2f} {gid} mag {mag} {st or 'firing'}{' -> cover ' + cvp if cvp not in ('-', 'none') else (' no cover in reach' if cvp == 'none' else '')}{' budget ' + budget if budget != '-' else ''}")
                prev[gid] = (rel, cov, cvp)
        if s.frame % 4:
            continue
        f = {"t": s.t, "goons": [], "doors": [], "lines": [], "text": label}
        for gid, mag, rel, cov, shot, cvp, budget in rows:
            x, y = s.pos(gid)
            vx, vy = s.goons[gid].linearVelocity
            ang = float(s.L.run(f'return SIM.byId["{gid}"].viewAngle or 0').decode())
            col = (255, 80, 60) if rel == "true" else (90, 200, 255) if cov == "true" else (255, 255, 255)
            tag = f"{'A' if gid == 'ra' else 'B'} {mag}/30" + (" RELOADING" if rel == "true" else "") + (" COVERING" if cov == "true" else "") + (" (in cover)" if cvp not in ("-", "none") and not cvp.startswith("back") and rel == "true" else "")
            f["goons"].append((gid, x, y, ang, (vx * vx + vy * vy) ** 0.5 * 30, col + (255,), tag, {"weapon": "ak47"}))
            if cvp not in ("-", "none"):
                back = cvp.startswith("back:")
                cx, cy = map(float, cvp.replace("back:", "").split(","))
                f["lines"].append((x, y, cx, cy, (120, 255, 120, 200) if back else (255, 220, 60, 220)))
            if shot == "true":
                f["lines"].append((x, y, X0 + d, Y, (255, 240, 150, 160)))
        f["goons"].append(("enemy", X0 + d, Y, 180, 0, (230, 40, 40, 255), "ENEMY", {"weapon": "mp5"}))
        frames.append(f)
    OUT.mkdir(parents=True, exist_ok=True)
    out = OUT / f"reload_{label.split()[0]}{'_' + label.split()[1] if TURNS else ''}.mp4"
    render.render("iv1_3", frames, bbox, out, title=label, scale=2 if bbox[2] - bbox[0] < 700 else 1)
    return out, log


TURNS = "--turns" in sys.argv

if __name__ == "__main__":
    cases = [("close 120 px", 120, 30, 22), ("medium 350 px", 350, 30, 22), ("far 850 px", 850, 30, 22)]
    if TURNS:  # medium range: A reloads now, B one second after A is done
        cases = [("turns medium 350 px", 350, 19, 30)]
    outs = []
    for label, d, ma, mb in cases:
        out, log = run(label, d, ma, mb)
        outs.append(out)
        print(f"== {label}")
        print("\n".join(log[:40]))
    if len(outs) == 1:
        import shutil
        shutil.copy(outs[0], OUT / ("reload_turns.mp4" if TURNS else "reload_show.mp4"))
        print("video:", OUT / ("reload_turns.mp4" if TURNS else "reload_show.mp4"))
        sys.exit(0)
    # stacked, same width
    F = "fontfile='C\\:/Windows/Fonts/arial.ttf'"
    inp = sum((["-i", str(o)] for o in outs), [])
    fc = ";".join(f"[{k}:v]scale=1100:-2,setsar=1[v{k}]" for k in range(len(outs))) + ";" + "".join(f"[v{k}]" for k in range(len(outs))) + f"vstack=inputs={len(outs)}:shortest=1"
    subprocess.run(["ffmpeg", "-y", "-loglevel", "error", *inp, "-filter_complex", fc, "-c:v", "libx264", "-crf", "25", "-preset", "veryfast",
                    "-pix_fmt", "yuv420p", "-movflags", "+faststart", str(OUT / ("reload_turns.mp4" if TURNS else "reload_show.mp4"))], check=True)
    print("video:", OUT / ("reload_turns.mp4" if TURNS else "reload_show.mp4"))
