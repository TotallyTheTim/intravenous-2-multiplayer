"""Buddy teams in game (Patrol Squads 0.8.0, phase 1): one game, a level with goons; finds a buddy pair, puts the
(invulnerable) player in their sight and logs states, mags, reloads, cover and blocked shots; then puts one buddy in
the other's line of fire. python buddy_test.py [map] [seconds]   (needs the PC: the game grabs input)"""
import os, subprocess, sys, time, pathlib
H = pathlib.Path(__file__).resolve().parents[1] / "iv2-harness"
sys.path.insert(0, str(H))
import mp_scenarios as m

GAME = r"C:\Program Files (x86)\Steam\steamapps\common\Intravenous 2"
SAVE = pathlib.Path(os.environ["APPDATA"]) / "intravenous2"
ARGV = [a for a in sys.argv[1:] if not a.startswith("--")]
MAP = ARGV[0] if ARGV else "iv2_map3"
SECONDS = int(ARGV[1]) if len(ARGV) > 1 else 25
RANGE = int(next((a[8:] for a in sys.argv if a.startswith("--range=")), "210"))
GIF = "--gif" in sys.argv  # record the pair's fight to bench/out/gifs/buddy_reload.gif; every other goon frozen


def ps():
    return set(subprocess.run(["powershell", "-NoProfile", "-Command", "(Get-Process intravenous2 -EA SilentlyContinue).Id"],
                              capture_output=True, text=True).stdout.split())


def q(lua, wait=0.6):
    return m.lua_out(pid, lua, wait) if hasattr(m, "query") else m.cmd(pid, lua, wait)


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
    s = {}
    for _ in range(90):
        m.cmd(pid, 'local ls = COOP.native.G.loadingScreen if ls.finished and not COOP.agentContinued then COOP.agentContinued = true ls:attemptGoToGame() end', 0.8)
        s = m.probe(pid)
        if s.get("inlevel") == "true":
            break
    for _ in range(6):
        m.cmd(pid, 'local ls = COOP.native.G.loadingScreen if ls and ls.finished then ls:attemptGoToGame() end', 0.6)
    m.advance_cutscene([pid], 40)
    m.cmd(pid, m.CLOSE_LOADOUT, 1)
    subprocess.run(["bash", str(H / "mp.sh"), "focus", pid])
    time.sleep(2)
    # opening dialogue -> loadout menu -> play: clear whatever is up until the level clock runs
    STEP = ("(function() local G = COOP.native.G local d = G.dialogueHandler "
            "if d and d.isActive and d:isActive() then COOP.debug.press('1') COOP.debug.press('space') return 'talk' end "
            "local l = G.loadoutSelectionMenu if l and l.loadoutMenuOpen and l.loadoutFrame then l.loadoutFrame:kill() return 'loadout' end "
            "return string.format('%.2f', G.game.levelTime or 0) end)()")
    prev = None
    for _ in range(40):
        st = m.lua_out(pid, STEP, 0.7)
        if prev and st not in ("talk", "loadout") and prev not in ("talk", "loadout") and st != prev:
            break
        prev = st
    print("level clock running:", st, flush=True)
    print("inlevel", s.get("inlevel"), flush=True)

    # player can't die; mod loaded?
    m.cmd(pid, "COOP.buddyGod = function() local p = COOP.players[1] if p then p.health = p.maxHealth or 100 end end "
               "table.insert(COOP.frameFns, COOP.buddyGod)", 0.5)
    print("tactics loaded:", m.lua_out(pid, "tostring(COOP.native.G.game._buddyTactics ~= nil)", 0.5), flush=True)
    time.sleep(1.5)
    GROUPS = r'''(function() local G = COOP.native.G local w = G.game.worldObject local seen, out = {}, {}
for _, n in ipairs(w:getNPCs()) do if n._buddies and not seen[n._buddies] then seen[n._buddies] = true
local ids = {} for _, b in ipairs(n._buddies) do ids[#ids + 1] = b:getID() end out[#out + 1] = #ids .. ":" .. table.concat(ids, ",") end end
return #out .. " groups | " .. table.concat(out, " ; ") end)()'''
    DIAG = r"""(function() local G = COOP.native.G local T = G.game._buddyTactics local w = G.game.worldObject local n, u = 0, 0
for _, x in ipairs(w:getNPCs()) do n = n + 1 if not x.dead and x.NPC and x.IDLE_STATE == 'goon_idle' and x.getWeapon and x:getWeapon() then u = u + 1 end end
local ok, err = pcall(T.regroup) local pt = G.game.playthrough
return string.format('npcs=%d usable=%d regroup=%s %s mutator=%s', n, u, tostring(ok), tostring(err), tostring(pt and pt:hasDifficultyMutator('buddyteams'))) end)()"""
    print("diag:", m.lua_out(pid, DIAG, 1.0), flush=True)
    print("groups:", m.lua_out(pid, GROUPS, 1.0), flush=True)

    # pick a pair; player at a free spot 160-260 px from the first one, in its sight
    SETUP = (r'''(function() local G = COOP.native.G local w = G.game.worldObject local p = COOP.players[1]
local pick
for _, n in ipairs(w:getNPCs()) do if n._buddies and #n._buddies >= 2 and not n.dead then pick = n._buddies break end end
if not pick then return "no pair" end
local a = pick[1] local ax, ay = a:getCenter() COOP.buddySpots = {} COOP.buddyPair = pick
for r = RLO, RHI, 25 do for k = 0, 15 do local ang = k / 16 * math.pi * 2 local x, y = ax + math.cos(ang) * r, ay + math.sin(ang) * r
local hit = a:runGenericRaycast(ax, ay, x, y, p, G.world.BITMASK_WORLD, a)
local cx, cy = a.grid:worldToGrid(x, y) local v = a.pfGrid[a.grid:getTileIndex(cx, cy)]
if not hit.fixture and v == 0 then COOP.buddySpots[#COOP.buddySpots + 1] = { x, y } end end end
return string.format("pair %s + %s, %d spots", pick[1]:getID(), pick[2]:getID(), #COOP.buddySpots) end)()''').replace("RLO", str(max(60, RANGE - 50))).replace("RHI", str(RANGE + 50))
    HOOK = r"""local G = COOP.native.G local g = G.actor.registeredByID.goon COOP.tk = {}
if not g._tkBase then g._tkBase = g.takeDamage g.takeDamage = function(self, dmg, typ, att, ...)
if att and att ~= self and att.NPC and dmg and dmg > 0 then local same = false for _, m in ipairs(self._buddies or {}) do if m == att then same = true end end
COOP.tk[#COOP.tk + 1] = string.format('%s(L%s) -> %s(L%s) %d%s', att:getID(), tostring(att:getExperienceLevel()), self:getID(), tostring(self:getExperienceLevel()), dmg, same and ' SAME GROUP' or '') end
return g._tkBase(self, dmg, typ, att, ...) end end"""
    m.cmd(pid, HOOK, 0.4)
    HW = r"""local G = COOP.native.G local c = G.npcStates.registeredByID.goon_combat COOP.hw = {}
if not c._hwBase then c._hwBase = c.handleWeapon c.handleWeapon = function(self, e, ...)
local a = self.actor if (a._buddyCoverUntil or 0) > G.game.levelTime then local w = a:getWeapon()
local why = self.fireCooldown > 0 and 'cd' or (w:isReloading() and 'reloading') or (not self:isTargetWithinSpreadRange(e) and 'spread') or (self.fireWait > 0 and 'wait') or (w:getWeaponBlock() > 0 and 'block') or 'FIRE'
COOP.hw[why] = (COOP.hw[why] or 0) + 1 end
return c._hwBase(self, e, ...) end end
local cv = G.npcStates.registeredByID.goon_combat_cover COOP.cvu = 0
if cv and not cv._cvBase then cv._cvBase = cv.update cv.update = function(self, ...) local w = self.actor:getWeapon() if w and w:isReloading() then COOP.cp = (COOP.cp or 0) + 1 end if (self.actor._buddyCoverUntil or 0) > G.game.levelTime then COOP.cvu = COOP.cvu + 1 end return cv._cvBase(self, ...) end end"""
    m.cmd(pid, HW, 0.4)
    print("setup:", m.lua_out(pid, SETUP, 1.5), flush=True)
    # per frame: every reload start / stop of the pair, with state, mag and the other one's reload
    m.cmd(pid, r"""COOP.rev = {} COOP.rwas = {} table.insert(COOP.frameFns, function() local pair = COOP.buddyPair if not pair then return end
for i, b in ipairs(pair) do local w = b:getWeapon() local r = w and w:isReloading() or false
if r ~= (COOP.rwas[i] or false) and #COOP.rev < 400 then local o = pair[3 - i] local ow = o and o:getWeapon()
COOP.rev[#COOP.rev + 1] = string.format('%.2f %s %s %s mag=%d pre=%s other_rel=%s', COOP.native.G.game.levelTime, b:getID():sub(-4), r and 'START' or 'stop', b.state and b.state.id or '?', w:getMag(), tostring(b._buddyPreCover and true or false), tostring(ow and ow:isReloading())) end
COOP.rwas[i] = r end end)""", 0.5)
    FIXED = next((a[8:] for a in sys.argv if a.startswith("--fixed=")), None)  # ax,ay,bx,by,px,py: same fight every run
    if FIXED:
        ax, ay, bx, by, px, py = FIXED.split(",")
        PIN = (f"local a, b = COOP.buddyPair[1], COOP.buddyPair[2] a:setPos({ax}, {ay}) b:setPos({bx}, {by}) "
               "for _, g in ipairs({ a, b }) do if g.body then g.body:setLinearVelocity(0, 0) end g:setPath(nil) g:setTargetPos(nil, nil) "
               "local w = g:getWeapon() if w then w.mag = w.magSize end end "
               f"COOP.buddySpots = {{ {{ {px}, {py} }} }}")
        m.cmd(pid, PIN, 0.6)
        print("fixed:", m.lua_out(pid, "(function() local o = {} for _, g in ipairs(COOP.buddyPair) do local x, y = g:getPos() local w = g:getWeapon() "
                                       "o[#o + 1] = string.format('%s %.0f,%.0f mag=%s', g:getID(), x, y, tostring(w and w:getMag())) end return table.concat(o, ' | ') end)()", 0.5), flush=True)
    for k in range(1, 13):
        m.cmd(pid, f"local s = COOP.buddySpots[{k}] if s then local p = COOP.players[1] p:setPos(s[1], s[2]) if p.body then p.body:setLinearVelocity(0, 0) end "
                   "for _, b in ipairs(COOP.buddyPair) do b:setSightPos(s[1], s[2]) if b.state and b.state.goToCombat then b.state:goToCombat() end end end", 1.5)
        seen = m.lua_out(pid, "tostring(COOP.buddyPair[1]:getEnemyInSight() and true or false)", 0.4)
        print(f"  spot {k}: seen={seen}", flush=True)
        if seen == "true":
            break
    if FIXED:  # (again: the goons were mid-walk; the fight starts here)
        m.cmd(pid, PIN, 0.3)
        print("fixed again:", m.lua_out(pid, "(function() local o = {} for _, g in ipairs(COOP.buddyPair) do local x, y = g:getPos() "
                                             "o[#o + 1] = string.format('%s %.0f,%.0f', g:getID(), x, y) end return table.concat(o, ' | ') end)()", 0.3), flush=True)
    if "--side" in sys.argv:  # buddy shoulder to shoulder with the first one, square to the player, so both can fire
        print("side:", m.lua_out(pid, r"""(function() local a, b = COOP.buddyPair[1], COOP.buddyPair[2] local p = COOP.players[1]
local ax, ay = a:getCenter() local px, py = p:getCenter() local dx, dy = px - ax, py - ay local d = math.sqrt(dx * dx + dy * dy)
local G = COOP.native.G
for _, s in ipairs({ 45, -45, 60, -60, 35, -35, 80, -80, 100, -100, 120, -120 }) do local x, y = ax - dy / d * s, ay + dx / d * s
local cx, cy = a.grid:worldToGrid(x, y) local free = a.pfGrid[a.grid:getTileIndex(cx, cy)] == 0
if free and not p:runGenericRaycast(px, py, x, y, p, G.world.BITMASK_WORLD, p).fixture then b:setPos(x, y) if b.body then b.body:setLinearVelocity(0, 0) end
return string.format("buddy at %.0f,%.0f (side %d), player %.0f px away at %.0f,%.0f", x, y, s, d, px, py) end end
return "no free side spot" end)()""", 1.0), flush=True)
    LOG = r'''(function() local G = COOP.native.G local T = G.game._buddyTactics local o = {} local t = G.game.levelTime
for _, b in ipairs(COOP.buddyPair or {}) do local w = b:getWeapon() local x, y = b:getPos()
local e = b:getBestEnemy() local q = COOP.players[1] local qx, qy = q:getPos() o[#o + 1] = string.format("d=%.0f %s %s hp=%.0f mag=%s/%s rel=%s cover=%s pre=%s seen=%s pos=%.0f,%.0f", math.sqrt((qx - x) ^ 2 + (qy - y) ^ 2), b:getID():sub(-6), b.state and b.state.id or "?", b.health or -1,
tostring(w and w:getMag()), tostring(w and w.magSize), tostring(w and w:isReloading()), tostring((b._buddyCoverUntil or 0) > t), tostring(b._buddyPreCover and true or false), tostring(b:getEnemyInSight() and true or false), x, y) end
local s = T.stats return string.format("t=%.1f lof=%d held=%d covers=%d pre=%d crel=%d seenrej=%d far=%d early=%d fallback=%d | ", t, s.lofBlocked, s.topupHeld, s.covers, s.preCover or 0, s.coverReload or 0, s.coverSeen or 0, s.coverTooFar or 0, s.early or 0, s.fallback or 0) .. table.concat(o, " || ") end)()'''
    # line of fire: second buddy straight between the first and the player
    if GIF:
        m.cmd(pid, "local keep = {} for _, b in ipairs(COOP.buddyPair) do keep[b] = true end "
                   "for _, n in ipairs(COOP.native.G.game.worldObject:getNPCs()) do if not keep[n] then n.finishUpdate = function() end end end", 0.5)
        OUTD = pathlib.Path(__file__).parent / "bench" / "out" / "gifs"
        OUTD.mkdir(parents=True, exist_ok=True)
        UM = str(pathlib.Path.home() / ".claude/plugins/cache/universal-modder/universal-modder/0.2.0/bin/um")
        rec = subprocess.Popen(["bash", UM, "win", "record", "--pid", pid, "--exe", "intravenous2", "--seconds", str(SECONDS),
                                "--fps", "24", "--no-audio", "--out", str(OUTD / "buddy_reload")], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    else:
        LOF = r'''(function() local pair = COOP.buddyPair if not pair then return "no pair" end local a, b = pair[1], pair[2]
    local p = COOP.players[1] local ax, ay = a:getCenter() local px, py = p:getCenter()
    b:setPos((ax + px) / 2, (ay + py) / 2) if b.body then b.body:setLinearVelocity(0, 0) end
    COOP.lof0 = COOP.native.G.game._buddyTactics.stats.lofBlocked COOP.bhp0 = b.health return "buddy placed in the line" end)()'''
        PROBE = r"""(function() local a = COOP.buddyPair[1] local st = a.state local o = {}
    local ok1, e1 = pcall(st.handleReloading, st, a:getWeapon()) o[#o + 1] = 'reload=' .. tostring(ok1) .. ' ' .. tostring(e1)
    local ok2, e2 = pcall(st.update, st, 1 / 60) o[#o + 1] = 'update=' .. tostring(ok2) .. ' ' .. tostring(e2)
    local ok3, e3 = pcall(a.finishUpdate, a, 1 / 60) o[#o + 1] = 'finish=' .. tostring(ok3) .. ' ' .. tostring(e3)
    return table.concat(o, ' | ') end)()"""
        print("probe:", m.lua_out(pid, PROBE, 1.0), flush=True)
        print("lof setup:", m.lua_out(pid, LOF, 0.5), flush=True)
        for _ in range(8):
            print(m.lua_out(pid, LOG, 0.3), flush=True)
            time.sleep(0.7)
        print("lof result:", m.lua_out(pid, "(function() local b = COOP.buddyPair[2] return string.format('blocked shots +%d, buddy hp %.0f -> %.0f', "
                                         "COOP.native.G.game._buddyTactics.stats.lofBlocked - COOP.lof0, COOP.bhp0, b.health) end)()", 0.5), flush=True)
    FIRE = r"""(function() local G = COOP.native.G local t = G.game.levelTime local o = {}
for _, b in ipairs(COOP.buddyPair or {}) do local st = b.state local w = b:getWeapon() local e = b:getBestEnemy()
local spread = e and st.isTargetWithinSpreadRange and st:isTargetWithinSpreadRange(e)
o[#o + 1] = string.format('%s cov=%s rel=%s mag=%s sight=%s inAABB=%s spread=%s cd=%.2f wait=%.2f blk=%.2f lofAgo=%.2f tasks=%s id=%s hr=%s', b:getID():sub(-4),
tostring((b._buddyCoverUntil or 0) > t), tostring(w and w:isReloading()), tostring(w and w:getMag()), tostring(b:getEnemyInSight() and true or false),
tostring(e and b:getWithinVisionAABB(e) and true or false), tostring(spread), st.fireCooldown or -1, st.fireWait or -1, w and w:getWeaponBlock() or -1,
t - (b._lofBlockedAt or -99), tostring(st.tasksPresent), tostring(st.id), tostring((b._buddyCoverUntil or 0) > t and w and not w:isReloading() and st.handleReloading and st:handleReloading(w))) end return string.format('%.2f ', t) .. table.concat(o, ' || ') end)()"""
    if "--fire" in sys.argv:
        t0 = time.time()
        while time.time() - t0 < SECONDS:
            print(m.lua_out(pid, FIRE, 0.15), flush=True)
    t0 = time.time()
    while time.time() - t0 < (0 if "--fire" in sys.argv else SECONDS):
        print(m.lua_out(pid, LOG, 0.3), flush=True)
        time.sleep(0.2)

    if GIF:
        rec.wait(timeout=SECONDS + 60)
        mkv = OUTD / "buddy_reload.mkv"
        gif = OUTD / "buddy_reload.gif"
        subprocess.run(["ffmpeg", "-y", "-loglevel", "error", "-i", str(mkv), "-vf",
                        "fps=12,scale=720:-1:flags=lanczos,split[a][b];[a]palettegen=max_colors=96[p];[b][p]paletteuse=dither=bayer",
                        str(gif)])
        print("gif:", gif, gif.exists() and f"{gif.stat().st_size / 1e6:.1f} MB", flush=True)
    print("stats:", m.lua_out(pid, "(function() local s = COOP.native.G.game._buddyTactics.stats local o = {} for k, v in pairs(s) do o[#o + 1] = k .. '=' .. v end return table.concat(o, ' ') end)()", 0.5), flush=True)
    print("covering handleWeapon outcomes:", m.lua_out(pid, "(function() local o = {} for k, v in pairs(COOP.hw) do o[#o + 1] = k .. '=' .. v end return table.concat(o, ' ') .. ' | frames covering while in cover state: ' .. COOP.cvu .. ' | reloader cover points: ' .. tostring(COOP.cp) end)()", 0.6), flush=True)
    print("reload events:", *m.lua_out(pid, "table.concat(COOP.rev, ' ## ')", 1.0).split(" ## "), sep="\n  ", flush=True)
    print("goon-on-goon hits:", m.lua_out(pid, "table.concat(COOP.tk, ' ; ')", 0.6), flush=True)
    print("errors:", m.lua_out(pid, "tostring(COOP.log and COOP.log.errors or 0)", 0.5), flush=True)
finally:
    if pid:
        subprocess.run(["powershell", "-NoProfile", "-Command", f"Stop-Process -Id {pid} -Force"])
        print("game", pid, "closed", flush=True)
