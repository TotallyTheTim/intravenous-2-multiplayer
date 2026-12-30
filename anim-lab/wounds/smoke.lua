-- wounds.lua and wound_gfx.lua run end to end against stand-ins for love and the game (no drawing is checked)
local H = assert(loadfile(arg[1] .. "/harness.lua"))()
local ffi = require("ffi")
local clock, logs, drawn, emitted, pushed = 100, {}, 0, 0, 0
local obj = setmetatable({}, {__index = function() return function() return true end end})
love = {timer = {getTime = function() return clock end, getDelta = function() return 1 / 60 end},
	data = {newByteData = function(n) local b = ffi.new("uint8_t[?]", n) return {getFFIPointer = function() return b end} end},
	graphics = setmetatable({newCanvas = function() return obj end, newQuad = function() return obj end, newShader = function() return obj end,
		newMesh = function() return obj end, draw = function() drawn = drawn + 1 end}, {__index = function() return function() end end})}
actor = {DAMAGE_TYPE = {MELEE = 1, BULLET = 2, EXPLOSION = 3}}
local bulletClass = {update = function(self) self.x, self.y = self.x + self.xNormal * self.step, self.y + self.yNormal * self.step end, setShootPos = function() end}
objects = {getClassData = function() return bulletClass end}
world = {PHYS_CATEGORIES = {WALL = 2}}
game = {playerActor = {aiming = false, getAvatar = function() return obj end}, worldObject = {getPhysics = function() return {rayCast = function() end} end},
	dealExplosionDamage = function() end}
gibGenerator = {emit = function(_, _, _, at) assert(type(at.angle) == "number", "emit without angle") emitted = emitted + 1 end}
local I23 = H.identity() for i = #I23 + 1, 23 do I23[i] = I23[1] end      -- the renderer keeps 23 bones
local U = {enabled = true, identity = I23, read = function(p) local f = io.open(H.mod .. p, "rb") if f then local d = f:read("*a") f:close() return d end end}
local function chunk(name, ...) return assert(loadfile(arg[1] .. "/" .. name))(...) end
local W = chunk("wounds.lua", U, function(s) logs[#logs + 1] = s print("log: " .. s) end, H.C, H.R, chunk)
W.install()
local fails = 0
local function check(n, ok, d) if not ok then fails = fails + 1 end print((ok and "PASS " or "FAIL ") .. n .. (d and ("  [" .. d .. "]") or "")) end
local goon = {health = 100, gibs = {1}, gibConfig = {}, getPos = function() return 500, 500 end, createBlood = function() end, getRenderHeight = function() return 10 end,
	onHitBullet = function(self) self.headshot = true return "orig" end}
local rig = {model = {file = "outfits/bandit1.bin", index = "outfits/bandit1.idx"}, meta = H.skel}
local place = {x = 500, y = 500, rot = 0, px = 48, py = 48, size = 96}
local function bullet(x, y, nx, ny, dmg, ammo, weapon, step)
	local b = setmetatable({class = "bullet", x = x, y = y, shootX = x, shootY = y, xNormal = nx, yNormal = ny, step = step or 0, damage = dmg,
		weapon = weapon or {ammoType = ammo, damage = dmg}, getDamage = function() return dmg end, getDamageType = function() return 2 end}, {__index = bulletClass})
	b:setShootPos()
	return b
end
W.watch(goon)
local b = bullet(500, 400, 0, 1, 32, "9x19MM") b.aimTarget = goon b.x, b.y = 500, 498
check("the game's onHitBullet still returns its value", goon:onHitBullet(b) == "orig")
W.update(goon, rig, place, H.idle(), nil)
local w = W.draw(goon)
check("a hit while standing gives holes and a draw object", w ~= nil and #U.wounds[goon].holes >= 1, w and (#U.wounds[goon].holes .. " holes"))
w.geometry(obj, {mesh = obj, ramps = {{0, 0, 0}}})
check("the new surface waits for the next picture", w.late == true)
w.geometry(obj, {mesh = obj, ramps = {{0, 0, 0}}}) w.paint({depth = obj, work = obj, col = obj, info = obj}, 96, I23)
check("geometry and paint hooks run", drawn >= 3 and not w.late)
-- he dies and lies; automatic fire across him
goon.dead, goon.health = true, 0
local rag = H.fallen(0, 1, 3)
for _, p in pairs(rag.p) do p[1], p[2] = p[1] - 500, p[2] + 500 end
rag.done = true
local body = {rag = rag, gx = 500, gy = 500, cx = -500, cy = 500}
W.update(goon, rig, nil, nil, body)
local before, v0 = #U.wounds[goon].holes, U.wounds[goon].version
U.impulse, U.momentum = function() pushed = pushed + 1 return true end, function() return 9 end
local cx = -rag.p.chest[1]
for i = 1, 12 do
	clock = clock + 0.1
	local gun = bullet(cx - 4 + i % 9, rag.p.chest[2] - 100, 0, 1, 45, "5.56x45MM", nil, 200)
	gun:update()
	W.update(goon, rig, nil, nil, body)
end
check("bullets over the dead body add holes", U.wounds[goon].version > v0, string.format("%d -> %d holes", before, #U.wounds[goon].holes))
check("each pushes it through U.impulse", pushed >= 6, pushed .. " pushes")
W.draw(goon).geometry(obj, {mesh = obj, ramps = {{0, 0, 0}}})
-- shotgun into the dead body's arm, then a mine under him
local gun = {ammoType = "12G", damage = 13}
for i = 1, 10 do bullet(-rag.p.elL[1] + (i % 3 - 1), rag.p.elL[2] - 40, 0, 1, 13, "12G", gun, 80):update() end
W.update(goon, rig, nil, nil, body)
game.dealExplosionDamage(300, {class = "motion_sensor_mine", getCenter = function() return -rag.p.pelvis[1] + 30, rag.p.pelvis[2] end})
W.update(goon, rig, nil, nil, body)
local s = U.wounds[goon]
check("a mine by the body takes legs, pieces are made", s.D.lost ~= nil and #s.pieces >= 2, #s.pieces .. " pieces")
W.host({draw3d = function(_, _, _, _, _, extra) extra.wound.geometry(obj, {mesh = obj, ramps = {{0, 0, 0}}}) extra.wound.paint({depth = obj, work = obj, col = obj, info = obj}, 48, H.identity()) end,
	makePair = function() return {} end, show = function() pushed = pushed + 0 end, release = function() end, toSheet = function() end})
local av = {owner = goon, addShadowSpritebatch = function() end}
for _ = 1, 120 do W.pieces(av, {}) end
check("pieces are drawn, fly and settle", s.pieces[1] and s.pieces[1].done)
W.release(av)
local tied = 0
for _, P in ipairs(s.pieces) do if P.tie then tied = tied + 1 end end
check("strands are off: every piece comes straight off", tied == 0, tied .. " joined")
check("nothing was logged as an error", #logs == 0)
print(fails == 0 and "smoke ok" or (fails .. " failed"))
-- a bend and a torso split through the game side
do
	local g = {health = 0, dead = true, gibs = {1}, gibConfig = {}, getPos = goon.getPos, createBlood = goon.createBlood, getRenderHeight = goon.getRenderHeight, onHitBullet = function() end}
	logs = {}
	clock = clock + 5            -- the earlier bullets are long gone
	W.watch(g)
	local rag = H.fallen(0, 1, 7)
	for _, p in pairs(rag.p) do p[1], p[2] = p[1] - 500, p[2] + 500 end
	local body = {rag = rag, gx = 500, gy = 500, cx = -500, cy = 500}
	W.update(g, rig, nil, nil, body)
	local s = U.wounds[g]
	s.pending[1] = {act = "break", name = "forearm.L", f = 0.5, vx = 60, vy = 0, vz = 50}
	s.pending[2] = {act = "split", name = "waist", vx = 60, vy = 0, vz = 120}
	s.pending[3] = {act = "break", name = "shin.R", f = 0.5, vx = 60, vy = 0, vz = 50}
	W.update(g, rig, nil, nil, body)
	W.update(g, rig, nil, nil, body)
	local m = H.R.matrices(body.rag)
	check("torso splits and the other limb breaks on the lower half", #s.pieces == 1 and #s.D.breaks == 1 and s.D.breaks[1].limb == "shin.R", #s.pieces .. " piece, " .. #s.D.breaks .. " break")
	check("the body's matrices carry the spare bone", s.D.breaks[1] and m[s.D.breaks[1].slot] ~= nil and #m >= s.D.breaks[1].slot)
	W.draw(g).geometry(obj, {mesh = obj, ramps = {{0, 0, 0}}})
	for _ = 1, 60 do W.pieces({owner = g, addShadowSpritebatch = function() end}, {}) end
	check("the split upper half is not joined on", not s.pieces[1].tie)
check("no errors", #logs == 0, logs[1])
end
print(fails == 0 and "smoke ok (all)" or (fails .. " failed"))
