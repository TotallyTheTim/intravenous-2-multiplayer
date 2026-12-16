-- Wounds: the game side. Listens to bullets and explosions, keeps each body's holes and lost parts, and hands the
-- renderer what to draw. Visual only: the game's calls are passed through unchanged.
--   local W = chunk("wounds.lua", U, log, chunk("wound_core.lua"), Ragdoll, chunk)
local U, log, C, Ragdoll, chunk = ...
local W = {IMPULSE = true}            -- false: something else already pushes downed bodies for bullets
local random, sqrt, max, min, floor = math.random, math.sqrt, math.max, math.min, math.floor
local Gfx = chunk("wound_gfx.lua", C, U)

U.wounds = U.wounds or setmetatable({}, {__mode = "k"})       -- goon -> state; kept across reloads
local S = U.wounds
U.woundGen = (U.woundGen or 0) + 1
local GEN = U.woundGen
local rng = C.rng(os.time() % 100000 + 7)
local models = {}                     -- mesh file -> core model
local history = {}                    -- the last stretches flown by bullets
local KEEP = 0.35
local now = function() return love.timer.getTime() end
local said = {}
local function try(what, f, ...)
	local ok, a, b = pcall(f, ...)
	if not ok and not said[what] then said[what] = true log("wounds, " .. what .. ": " .. tostring(a)) end
	if ok then return a, b end
end

local function state(goon)
	local s = S[goon]
	if not s then
		s = {holes = {}, events = {}, done = {}, replayed = {}, pending = {}, count = {}, D = C.damage(), version = 0, volleys = {}, pieces = {}, spray = 0, blood = 0}
		S[goon] = s
	end
	return s
end
local function modelFor(rig)
	local model = rig.model
	if not model.file then return nil end
	local M = models[model.file]
	if M == nil then
		local bytes = U.read("data/" .. model.file)
		local index = model.index and U.read("data/" .. model.index)
		M = bytes and rig.meta and C.model(bytes, index, rig.meta) or false
		models[model.file] = M
	end
	return M or nil
end

---------------------------------------------------------------------------------------------- what the game does
local serial = U.woundSerial or 0
-- the line a bullet is on, as it is now (copied: the game reuses its bullet objects)
local function info(b)
	local nx, ny = b.xNormal or 0, b.yNormal or 0
	local w = b.weapon
	local damage = w and w.damage or b.damage or 25
	local ok, d = pcall(b.getDamage, b)
	if ok and type(d) == "number" then damage = d end
	local ammo = b.ammoTypeData and b.ammoTypeData.id
	local cal = w and w.ammoType
	local shrapnel = b.class == "shrapnel"
	return {serial = b.um3dSerial or b, nx = nx, ny = ny, x = b.x or b.shootX, y = b.y or b.shootY, sx = b.shootX or b.x,
		sy = b.shootY or b.y, damage = damage, ammo = shrapnel and "22LR" or cal, weapon = w, firer = b.firer, t = now(),
		pellet = C.PELLETS[cal] and ammo ~= "12GS" or false, shrapnel = shrapnel}
end
local function lethal(b)
	if not (b.class == "bullet" or b.class == "shrapnel") then return false end       -- not rubber, darts, tazer
	local ok, t = pcall(b.getDamageType, b)
	return not (ok and actor and actor.DAMAGE_TYPE and t == actor.DAMAGE_TYPE.MELEE)
end
-- a stretch a bullet really flew this step (the game has already ended it at walls)
local function flew(b, x0, y0)
	local x1, y1 = b.x, b.y
	if not (x1 and x0 and lethal(b)) or (x1 == x0 and y1 == y0) then return end
	local e = info(b)
	e.seg = {x0, y0, x1, y1}
	history[#history + 1] = e
	if #history > 160 then table.remove(history, 1) end
	for goon, s in pairs(S) do
		if s.down and goon.dead and not goon.carried and goon ~= e.firer and not s.done[e.serial] then
			local cx, cy = s.down.x, s.down.y
			local dx, dy = x1 - x0, y1 - y0
			local k = max(0, min(1, ((cx - x0) * dx + (cy - y0) * dy) / (dx * dx + dy * dy)))
			if (cx - x0 - dx * k) ^ 2 + (cy - y0 - dy * k) ^ 2 < 48 * 48 then s.events[#s.events + 1] = e end
		end
	end
end
local function wrapBullets(name)
	local ok, class = pcall(objects.getClassData, name)
	if not (ok and class) then log("wounds: no class " .. name) return end
	U.woundOrig = U.woundOrig or {}
	local o = U.woundOrig[name]
	if not o then
		o = {update = rawget(class, "update"), setShootPos = rawget(class, "setShootPos")}
		U.woundOrig[name] = o
	end
	if o.setShootPos then
		class.setShootPos = function(self, ...)
			serial = serial + 1
			U.woundSerial = serial
			self.um3dSerial = serial
			return o.setShootPos(self, ...)
		end
	end
	if o.update then
		class.update = function(self, ...)
			local x0, y0 = self.x, self.y
			local a, b = o.update(self, ...)
			if U.enabled then try("a bullet's path", flew, self, x0, y0) end
			return a, b
		end
	end
end
-- the ragdoll's matrices, folded where a bone is broken (the spare bone numbers go after the skeleton's own)
local function bends()
	if not (Ragdoll and Ragdoll.matrices) then return end
	Ragdoll.um3dMatrices = Ragdoll.um3dMatrices or Ragdoll.matrices
	Ragdoll.matrices = function(rag)
		local out = Ragdoll.um3dMatrices(rag)
		local D = rag.um3dWounds
		if D and D.breaks[1] then
			local t = now()
			local top = #out
			for _, b in ipairs(D.breaks) do top = max(top, b.slot) end
			for i = #out + 1, top do out[i] = {1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1} end
			for _, b in ipairs(D.breaks) do
				C.bend(b, out, t - (b.t or t))
				b.t = t
			end
		end
		return out
	end
end
local function slotsFor(M)
	local list = {}
	for i = #M.meta.names + 1, min(#M.meta.names + 4, U.identity and #U.identity or 23) do list[#list + 1] = i end
	return list
end
function W.install()
	bends()
	wrapBullets("bullet")
	wrapBullets("shrapnel")
	if game.dealExplosionDamage then
		U.woundOrigBlast = U.woundOrigBlast or game.dealExplosionDamage
		game.dealExplosionDamage = function(range, thing, ...)
			if U.enabled then try("a blast", W.blast, thing) end
			return U.woundOrigBlast(range, thing, ...)
		end
	end
end

local KINDS = {frag_grenade = "grenade", motion_sensor_mine = "mine"}
local function walled(x1, y1, x2, y2)
	local hit = false
	pcall(function()
		local cats = world.PHYS_CATEGORIES
		game.worldObject:getPhysics():rayCast(x1, y1, x2, y2, function(f)
			if not f:isSensor() and floor(f:getFilterData() / cats.WALL) % 2 == 1 then hit = true return 0 end
			return 1
		end)
	end)
	return hit
end
local blasted = setmetatable({}, {__mode = "k"})
function W.blast(thing)
	local kind = thing and KINDS[thing.class]
	if not kind or (blasted[thing] and now() - blasted[thing] < 0.5) then return end
	blasted[thing] = now()
	local x, y = thing:getCenter()
	for goon, s in pairs(S) do
		local gx, gy = goon:getPos()
		if s.down then gx, gy = s.down.x, s.down.y end
		local d = sqrt((gx - x) ^ 2 + (gy - y) ^ 2)
		if d < 180 and not goon.carried and not walled(x, y, gx, gy) then
			s.blast = {kind = kind, x = x, y = y, d = d, wasDead = goon.dead, t = now()}
		end
	end
end

-- every goon the renderer draws is watched for the hits the game gives him
function W.watch(goon)
	state(goon)
	if goon.um3dWound == GEN or not goon.onHitBullet then return end
	goon.um3dWoundOrig = goon.um3dWoundOrig or goon.onHitBullet
	goon.um3dWound = GEN
	local before = goon.onHitBullet          -- whatever wraps it already (knockback) stays in the chain
	goon.onHitBullet = function(self, b, ...)
		local e
		if U.enabled and b then
			try("a hit", function()
				if not lethal(b) then return end
				e = info(b)
				e.direct = true
				local ply = game.playerActor
				e.aimedAt = b.aimTarget == self
				e.aiming = e.firer == ply and ply.aiming or false
			end)
		end
		local a, c = before(self, b, ...)
		if e then
			e.crit = e.aimedAt and self.headshot or false
			local s = state(self)
			if not s.done[e.serial] then s.events[#s.events + 1] = e end
		end
		return a, c
	end
end

---------------------------------------------------------------------------------------------- what a body gets
-- world -> the coordinates the given matrices work in. place = the sprite's (living), nil = a ragdoll's (x mirrored)
local function intoModel(place, x, y, dx, dy)
	if not place then return -x, y, -dx, dy end
	local c, s = math.cos(place.rot), math.sin(place.rot)
	local rx, ry = x - place.x, y - place.y
	local qx, qy = c * rx + s * ry + place.px - place.size / 2, -s * rx + c * ry + place.py - place.size / 2
	return -qx, qy, -(c * dx + s * dy), -s * dx + c * dy
end

local function spatter(goon, s, e, wx, wy, strength)
	if now() - s.spray < 0.06 then return end
	s.spray = now()
	try("blood", function()
		local gx, gy = goon:getPos()
		if goon.createBlood and s.blood < 10 then
			s.blood = s.blood + 1
			local far = 8 + random() * 14 * strength
			goon:createBlood("death_1_blood", wx - gx + e.nx * far, wy - gy + e.ny * far)
		end
		local cfg = goon.gibConfig
		if gibGenerator and cfg and goon.gibs and goon.gibs[1] then
			local own = {}
			for k, v in pairs(cfg) do own[k] = v end
			own.force = 30 + random() * 40 * strength
			gibGenerator:emit(goon.gibs[random(1, #goon.gibs)], own, {x = wx, y = wy, xNormal = e.nx, yNormal = e.ny})
		end
	end)
end

-- queued: it happens once he lies as a body (dead). (nx, ny) = world direction over the floor
local function queue(s, act, nx, ny, speed, up)
	if #s.pending > 12 then return end
	s.pending[#s.pending + 1] = {act = act.act, name = act.name, f = act.f, vx = nx * speed, vy = ny * speed, vz = up}
end
local function takeOff(s, M, mats, name, f, vx, vy, vz)     -- vx, vy in body coordinates
	local piece = C.sever(M, s.D, name, rng, f)
	if not piece then return false end
	C.launch(piece, mats, vx, vy, vz, rng)
	piece.holes, piece.version = {}, 1
	for i, h in ipairs(s.holes) do piece.holes[i] = h end
	local gx, gy, l = -piece.p[1][1], piece.p[1][2], max(1, sqrt(vx * vx + vy * vy))
	piece.reach = 90
	for _, far in ipairs({90, 60, 40, 24}) do              -- a wall in the way: it goes less far
		if not walled(gx, gy, gx - vx / l * far, gy + vy / l * far) then break end
		piece.reach = far * 0.5
	end
	s.pieces[#s.pieces + 1] = piece
	s.version = s.version + 1
	return true
end
local function settle(s, M, body)
	local list = s.pending
	s.pending = {}
	for _, a in ipairs(list) do
		local mats = Ragdoll.matrices(body.rag)
		local vx, vy = -a.vx, a.vy
		if a.act == "break" then
			local brk = C.breakBone(M, s.D, a.name, a.f, slotsFor(M), rng)
			if brk then C.shake(brk, vx * 1.2, vy * 1.2, a.vz) s.version = s.version + 1 end
		else
			takeOff(s, M, mats, a.name, a.f, vx, vy, a.vz)
		end
		body.drawn = false
	end
end

-- the holes of one bullet that the game's hit, or its path over a body down, gives this body
local function apply(goon, s, M, mats, place, body, e)
	if s.done[e.serial] then return end
	local x, y, dx, dy = intoModel(place, e.x, e.y, e.nx, e.ny)
	local holes, first
	local window
	local lying = body and C.lying(M, mats)
	if lying then
		if not e.seg then return end       -- only its real path over him counts
		local x0, y0 = intoModel(place, e.seg[1], e.seg[2], 0, 0)
		local x1, y1 = intoModel(place, e.seg[3], e.seg[4], 0, 0)
		holes, first = C.strike(M, mats, {x0, y0, x1, y1}, e.damage, e.ammo, e.pellet, rng, s.D.gone, s.D.lost)
	else
		local kind = e.crit and "head" or (e.aimedAt or e.aiming) and "heart" or "body"
		if e.shrapnel then kind = "body" end
		if e.seg and not e.direct then            -- a stretch of flight: only where it reached
			local x0, y0 = intoModel(place, e.seg[1], e.seg[2], 0, 0)
			local x1, y1 = intoModel(place, e.seg[3], e.seg[4], 0, 0)
			local lx, ly = x1 - x0, y1 - y0
			local l2 = lx * lx + ly * ly
			window = function(h)
				local k = ((h.w[1] - x0) * lx + (h.w[2] - y0) * ly) / max(1e-6, l2)
				return k >= -0.05 and k <= 1.05
			end
		end
		holes, first = C.shot(M, mats, {x = x, y = y, dx = dx, dy = dy}, kind, e.damage, e.ammo, e.pellet, rng, s.D.gone, window)
	end
	if not first then return end
	s.done[e.serial] = true
	for _, h in ipairs(holes) do C.addHole(s.holes, h) end
	s.version = s.version + 1
	local wx, wy
	if place then wx, wy = e.x, e.y else wx, wy = -first.w[1], first.w[2] end
	spatter(goon, s, e, wx, wy, e.pellet and 0.5 or min(1.4, e.damage / 45))
	-- a knock on what already hangs loose
	for _, brk in ipairs(s.D.breaks) do
		if brk.bone == first.bone then C.shake(brk, dx * 60, dy * 60, 40) end
	end
	local dist = sqrt((wx - e.sx) ^ 2 + (wy - e.sy) ^ 2)
	local dead = goon.dead or goon.health <= 0
	-- the close shotgun: the pellets of one shot add up
	if e.pellet and e.weapon then
		local v = s.volleys[e.weapon]
		if not v or e.t - v.t > 0.12 then v = C.volley() s.volleys[e.weapon] = v end
		v.t = e.t
		local act = C.pellet(v, first, dist)
		if act then
			if act.kind == "head" and dead then
				try("the head", C.headChunk, M, s.D, act, rng)
				s.version = s.version + 1
			elseif act.kind == "crater" or act.kind == "head" then
				C.addHole(s.holes, {x = act.x, y = act.y, z = act.z, ax = act.ax, ay = act.ay, az = act.az, r = act.r or 3, code = 2,
					region = act.region, bone = act.hit.bone, tri = act.hit.tri})
			end
			for _ = 1, 3 do s.spray = 0 spatter(goon, s, e, wx, wy, 1.6) end
		end
		local cut = dead and C.judgePellet(M, v, first, dist, rng)
		if cut then queue(s, cut, e.nx, e.ny, random(110, 165), random(80, 130)) end
	elseif dead then
		local cut = C.judge(M, first, e.ammo, e.damage, dist, s.count, rng)
		if cut then queue(s, cut, e.nx, e.ny, random(75, 120), random(60, 100)) end
	end
	-- a corpse jerks with every bullet. The killing shot's own throw is the renderer's
	-- (hits the game registers, and the shot that brought him down, are pushed by the renderer already)
	if body and W.IMPULSE and not e.direct and not s.replayed[e.serial] then
		if U.impulse and U.momentum then
			local ammo = e.weapon and e.weapon.ammoTypeData and e.weapon.ammoTypeData.id
			U.impulse(goon, wx, wy, e.nx, e.ny, U.momentum(e.weapon and e.weapon.id, ammo))
		else
			local p = first.w
			local home = body.gx and {-body.gx, body.gy}
			C.impulse(body.rag, p, -e.nx, e.ny, C.kick(e.damage, e.pellet), home, 18)
		end
		body.drawn = false
	end
end

local function explode(goon, s, M, mats, body)
	local b = s.blast
	local dead = goon.dead or goon.health <= 0
	if not dead and now() - b.t < 0.25 then return end       -- the game has not decided yet whether he died of it
	s.blast = nil
	local hurt = actor and actor.DAMAGE_TYPE and goon.lastDamageType == actor.DAMAGE_TYPE.EXPLOSION
	if not (b.wasDead or hurt) then return end
	local cuts, n, where = C.blast(b.kind, b.d, rng)
	local gx, gy = goon:getPos()
	if body then gx, gy = -body.cx, body.cy end
	local ox, oy = gx - b.x, gy - b.y
	local l = max(1, sqrt(ox * ox + oy * oy))
	local ux, uy = -ox / l, oy / l                                        -- away from it, in body coordinates
	if dead then
		local split, breaks = C.blastMore(b.kind, b.d, rng)
		local wx, wy = ox / l, oy / l
		for _, name in ipairs(cuts) do
			if name == "head" and body then C.headChunk(M, s.D, {ax = ux, ay = uy}, rng)
			else queue(s, {act = "sever", name = name, f = rng.range(0.2, 0.8)}, wx + rng.range(-0.5, 0.5), wy + rng.range(-0.5, 0.5), random(70, 170), random(110, 190)) end
		end
		if split then queue(s, {act = "split", name = split}, wx, wy, random(70, 110), random(100, 150)) end
		for _, name in ipairs(breaks) do queue(s, {act = "break", name = name, f = rng.range(0.3, 0.7)}, wx, wy, random(60, 140), 60) end
	end
	local from
	local c = C.joint(M, mats, "Chest")
	from = {c[1] - ux * b.d, c[2] - uy * b.d, b.kind == "mine" and 2 or 14}
	for _ = 1, n do
		local h = C.fragment(M, mats, from, where, rng, s.D.gone)
		if h then C.addHole(s.holes, h) end
	end
	s.version = s.version + 1
	for _ = 1, #cuts * 2 do s.spray = 0 spatter(goon, s, {nx = ox / l, ny = oy / l}, gx, gy, 1.8) end
	if body then body.drawn = false end
end

-- once per drawn frame for every goon, before drawing him. place + mats = the pose of a living one,
-- body = his ragdoll record once he is down
function W.update(goon, rig, place, mats, body)
	local s = state(goon)
	local M = modelFor(rig)
	if not M then s.events = {} return end
	s.M, s.rig = M, rig
	if body then
		local p, q = body.rag.p.pelvis, body.rag.p.chest
		s.down = s.down or {}
		s.down.x, s.down.y = -(p[1] + q[1]) / 2, (p[2] + q[2]) / 2
	else
		s.down, s.wasDown = nil, false
	end
	local fresh = body and not s.wasDown
	if fresh and goon.dead then           -- what was still flying when he went down
		local t = now()
		for _, e in ipairs(history) do
			if t - e.t < KEEP and e.firer ~= goon and not s.done[e.serial] then s.events[#s.events + 1] = e s.replayed[e.serial] = true end
		end
	end
	if body then
		body.rag.um3dWounds = s.D
		for _, brk in ipairs(s.D.breaks) do
			if brk.time < 1.5 then body.drawn = false end
		end
	end
	if not (s.events[1] or s.blast or s.pending[1]) then s.wasDown = body and true or false return end
	if body then mats = Ragdoll.matrices(body.rag) end
	local events = s.events
	s.events = {}
	table.sort(events, function(a, b) return (a.direct and 0 or 1) < (b.direct and 0 or 1) end)
	for _, e in ipairs(events) do
		if not (body and goon.carried) then try("a wound", apply, goon, s, M, mats, not body and place or nil, body, e) end
	end
	if s.blast then try("an explosion", explode, goon, s, M, mats, body) end
	if body and s.pending[1] and goon.dead and not goon.carried then try("a limb", settle, s, M, body) end
	s.wasDown = body and true or false
	if body then body.drawn = false end
end

-- what draw3d takes as extra.wound; nil while he is whole
function W.draw(goon)
	local s = S[goon]
	if not (s and s.M and (s.holes[1] or s.D.version > 0)) then return nil end
	if not s.obj or s.objModel ~= s.M then
		s.objModel = s.M
		s.obj = Gfx.object(s.M, function()
			return {holes = s.holes, gone = s.D.gone, caps = s.D.caps, D = s.D, version = s.version, shape = s.D.version}
		end)
	end
	return s.obj
end

---------------------------------------------------------------------------------------------- severed pieces
-- H = {draw3d, makePair, show, release, toSheet, corpseShadowSize}: the renderer's own functions
local H
function W.host(h) H = h end
local PS, COLS = 64, 12
local sheet = U.woundSheet or love.graphics.newCanvas(PS * COLS, PS * COLS, {format = "rgba8", dpiscale = 1, msaa = 0})
sheet:setFilter("nearest", "nearest")
local one = love.graphics.newCanvas(PS, PS, {format = "rgba8", dpiscale = 1, msaa = 0})
one:setFilter("nearest", "nearest")
U.woundSheet = sheet
local quads = {}
for i = 1, COLS * COLS do quads[i] = love.graphics.newQuad((i - 1) % COLS * PS, floor((i - 1) / COLS) * PS, PS, PS, PS * COLS, PS * COLS) end
local cells = 0
local pair, level
-- after the goon's own picture has been shown. av = his avatar, anim = his picture animation
function W.pieces(av, anim)
	local goon = av.owner
	local s = S[goon]
	if not (H and s and s.pieces[1]) then return end
	local lv = game.playerActor and game.playerActor:getAvatar()
	if not pair or level ~= lv then
		pair = H.makePair("um_wound3d_" .. GEN, sheet, anim)
		pair.image, level = sheet, lv
	end
	for _, P in ipairs(s.pieces) do
		if not P.av then
			cells = cells % (COLS * COLS) + 1
			P.cell = cells
			P.av = {owner = {carried = false, getRenderHeight = function() return goon:getRenderHeight() - 1 end},
				addShadowSpritebatch = function(_, b) av:addShadowSpritebatch(b) end, removeShadowSpritebatch = function() end}
			P.dirty = true
		end
		if not P.done then C.fly(P, love.timer.getDelta()) P.dirty = true end
		local m, cx, cy
		if P.dirty then
			m, cx, cy = C.pieceMatrices(P, #s.M.meta.names)
			for i = 1, #m do m[i][4], m[i][8] = m[i][4] - cx, m[i][8] - cy end
			for i = #m + 1, #U.identity do m[i] = U.identity[i] end
			P.cx, P.cy = cx, cy
			P.obj = P.obj or Gfx.object(s.M, function()
				return {holes = P.holes, gone = {}, caps = P.cap, only = P.tris, version = P.version, shape = 1}
			end)
			H.draw3d(m, one, s.rig.model, PS, 4, {down = true, wound = P.obj})
			H.toSheet(sheet, PS, COLS, P.cell, one)
			P.dirty = false
		end
		H.show(P.av, pair, quads[P.cell], -P.cx, P.cy, 0, PS / 2, PS / 2, 1, goon:getRenderHeight() - 1)
	end
end
function W.release(av)
	local s = av.owner and S[av.owner]
	if not (H and s) then return end
	for _, P in ipairs(s.pieces) do
		if P.av then H.release(P.av) P.av = nil end
	end
end

return W
