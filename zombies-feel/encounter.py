"""Repeatable fights with a scripted player, on the running test game (test_drive.py start first).
encounter.py <case> <policy> <seconds> <out base>   records <out>.mkv, prints telemetry, writes <out>_sheet.png
cases: one | six | runner | floor | horde     policies: stand | fight | flee | stomp | held (shoot while grabbed)"""
import json, pathlib, subprocess, sys, time
import test_drive as t

SETUP = r'''
local case, policy = "%s", "%s"
local Z, p, w = game._zf, game.playerActor, game.worldObject
local r = Z.run()
math.randomseed(7)
-- the aim is faked inside the game, so the PC's own mouse and focus are never touched
_G.ZM = _G.ZM or { 960, 540 }
love.mouse.getPosition = function() return ZM[1], ZM[2] end
love.mouse.getX = function() return ZM[1] end
love.mouse.getY = function() return ZM[2] end
if p.dead then return "player is dead" end
local want = ({ horde = {}, floor = { "walker", "walker", "walker" }, one = { "walker" }, runner = { "runner" }, six = { "walker", "walker", "runner", "walker", "walker", "walker" } })[case]
local px, py = 1520, 400
p.body:setPosition(px, py) p:setPos(px, py) p.health = 105
if p.weapon then p.weapon.mag = 200 end
for a in pairs(r.held or {}) do r.held[a] = nil end r.grab = nil r.attackers = {} r.grabRest = 0
local cast, used = {}, {}
for i, k in ipairs(want) do
	for _, a in ipairs(r.list) do
		if not used[a] and Z.zf(a).kind == k and not a.dead and not a._zf.feign and not a._zf.lying then
			used[a] = true cast[#cast + 1] = a break
		end
	end
end
for _, a in ipairs(r.list) do -- the rest stay out of the fight
	if not used[a] and (a.x - px) ^ 2 + (a.y - py) ^ 2 < 700 ^ 2 then a.body:setPosition(2300 + math.random(200), 1700 + math.random(200)) a:setPath(nil) a._zf.mode = "wander" a._zf.t = 5 end
end
local angs = { -0.2, 0.5, 2.6, 3.4, -0.7, 2.1 }
for i, a in ipairs(cast) do
	local x, y = px + math.cos(angs[i]) * (190 + i * 12), py + math.sin(angs[i]) * 70
	a.body:setPosition(x, y) a:setPos(x, y) a:setPath(nil)
	local z = a._zf z.seenAt, z.gox, z.goy, z.cool = z.clock, px, py, 0 if not r.held then z.sx, z.sy = px, py end Z.setMode(a, z, "chase")
	a:setupHealth(Z.T.HP[z.kind], Z.T.HP[z.kind])
end
if case == "horde" then -- everyone on the map hears you, 20 start in the garden
	local n = 0
	for _, a in ipairs(r.list) do local z = a._zf if not z.lying then n = n + 1
		if n <= 20 then local x, y = px - 60 - (n %% 7) * 32, py + 60 + math.floor(n / 7) * 30 a.body:setPosition(x, y) a:setPos(x, y) cast[#cast + 1] = a end
		a:setPath(nil) z.seenAt, z.gox, z.goy, z.cool = z.clock, px, py, 0 Z.setMode(a, z, "chase") end end
end
if case == "floor" then -- a crawler, a faker at your feet, a faker further off
	for i, o in ipairs({ { 130, 0 }, { -45, 20 }, { -120, -30 } }) do cast[i].body:setPosition(px + o[1], py + o[2]) cast[i]:setPos(px + o[1], py + o[2]) end
	cast[1]._zf.noLegs = true Z.knockDown(cast[1], cast[1]._zf, 1, 0, 60, 0.5)
	for i = 2, 3 do local z = cast[i]._zf Z.setMode(cast[i], z, "feign") z.feign = "wait" z.wake = i * 1.5 - 1 Z.lie(cast[i], z, cast[i].ANIM_UNCONSCIOUS_STILL, 1) end
end
if policy == "held" then Z.zf(cast[1]).aim = 0 cast[1].body:setPosition(px + 27, py) cast[1]:setPos(px + 27, py) Z.startHold(cast[1], cast[1]._zf, p) end
for k in pairs(r.stats) do r.stats[k] = 0 end
local E = { t = 0, shots = 0, dmg = 0, kills = 0, log = {}, dts = {}, hp = p.health, modes = {} } _G.ZE = E
local down, nextShot, strafe, heldFor = false, 0, 1, 0
local function mouse(b) local x, y = love.mouse.getPosition() love.event.push(b and "mousepressed" or "mousereleased", x, y, 1, false, 1) end
game._zfTick = function(dt)
	E.t = E.t + dt E.dts[#E.dts + 1] = dt
	if p.health < E.hp then E.dmg = E.dmg + E.hp - p.health end
	if p.health < 50 then p.health = 105 end
	E.hp = p.health
	local best, bd, threat, cx, cy, n = nil, 1e9, nil, 0, 0, 0
	for i, a in ipairs(cast) do
		if a.dead then if not E["k" .. i] then E["k" .. i] = E.t E.kills = E.kills + 1 end
		else
			local d = math.sqrt((a.x - p.x) ^ 2 + (a.y - p.y) ^ 2)
			if d < bd then best, bd = a, d end
			cx, cy, n = cx + a.x, cy + a.y, n + 1
			if d < 110 and (a._zf.mode == "windup" or a._zf.mode == "lunge") then threat = a end
			if a._zf.mode ~= E.modes[i] then E.modes[i] = a._zf.mode E.log[#E.log + 1] = string.format("%%.2f %%d %%s d%%.0f", E.t, i, a._zf.mode, d) end
		end
	end
	if best then
		local sx, sy = camera:convertToScreen(best.x, best.y) -- aim close to the player: the camera leads towards the mouse
		local px, py = camera:convertToScreen(p.x, p.y)
		local l = math.max(1, math.sqrt((sx - px) ^ 2 + (sy - py) ^ 2)) local k = math.min(l, 130) / l
		ZM[1], ZM[2] = px + (sx - px) * k, py + (sy - py) * k
	end
	local mx, my = 0, 0
	heldFor = r.held and next(r.held) and heldFor + dt or 0
	if (policy == "fight" or policy == "flee") and heldFor > 0.45 then heldFor = 0 p:attemptMelee() end -- a player's reaction time
	if (policy == "fight" or policy == "flee") and best then
		if threat then local g = threat._zf.aim or 0 mx, my = -math.sin(g) * strafe, math.cos(g) * strafe
		elseif policy == "flee" or bd < 120 then
			cx, cy = p.x - cx / n, p.y - cy / n
			local l = math.max(1, math.sqrt(cx * cx + cy * cy)) mx, my = cx / l, cy / l
			local vx, vy = p.body:getLinearVelocity()
			if vx * vx + vy * vy < 400 then strafe = E.t %% 2 < 1 and 1 or -1 mx, my = my * strafe, -mx * strafe end
		end
	end
	p:handleMoveDirectionSet(mx, my)
	if policy == "stomp" and E.t > nextShot then nextShot = E.t + 0.8 p:attemptMelee() end
	if (policy == "fight" or policy == "held") and E.t > nextShot then
		if down then mouse(false) down = false nextShot = E.t + 0.28
		elseif best and bd < 170 then mouse(true) down = true nextShot = E.t + 0.07 E.shots = E.shots + 1 end
	end
end
return #cast .. " placed"
'''
STAT = r'''
local E, s = ZE, {} for k, v in pairs(game._zf.run().stats) do s[#s + 1] = k .. "=" .. tostring(v) end table.sort(s)
table.sort(E.dts) local n = #E.dts
game._zfTick = function() game.playerActor.health = 105 end game.playerActor:handleMoveDirectionSet(0, 0)
love.event.push("mousereleased", 0, 0, 1, false, 1)
return string.format("t=%.1f kills=%d shots=%d dmg_taken=%.0f p50=%.1fms p99=%.1fms %s\n%s", E.t, E.kills, E.shots, E.dmg, E.dts[math.ceil(n * .5)] * 1000, E.dts[math.ceil(n * .99)] * 1000, table.concat(s, " "), table.concat(E.log, "\n"))
'''

def sheet(base, start, fps=8, cols=6, rows=5, crop="560:420"):
    subprocess.run(["ffmpeg", "-y", "-v", "error", "-ss", str(start), "-i", base + ".mkv", "-vf",
                    f"crop={crop},fps={fps},scale=320:-1,tile={cols}x{rows}", "-frames:v", "1", base + "_sheet.png"])

if __name__ == "__main__":
    case, policy, secs, out = sys.argv[1], sys.argv[2], float(sys.argv[3]), sys.argv[4]
    rec = subprocess.Popen(["bash", t.UM, "win", "record", "--exe", "intravenous2", "--out", out, "--seconds", str(int(secs + 3)), "--fps", "60"],
                           stdout=subprocess.DEVNULL, stderr=subprocess.STDOUT)
    time.sleep(2)
    print(t.lua(SETUP % (case, policy)))
    time.sleep(secs)
    print(t.lua(STAT)); rec.wait(60)
    log = t.SAVE / "zf_log.txt"
    print(log.read_text() if log.exists() else "no errors")
