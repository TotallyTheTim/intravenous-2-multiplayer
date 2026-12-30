-- Wounds: the game side. Listens to bullets and explosions, keeps each body's holes, flesh and bone and lost parts, and
-- hands the renderer what to draw. Visual only: the game's calls are passed through unchanged.
--   local W = chunk("wounds.lua", U, log, chunk("wound_core.lua"), Ragdoll, chunk)
local U, log, C, Ragdoll, chunk = ...
local ffi = require("ffi")
local W = {IMPULSE = true}            -- false: something else already pushes downed bodies for bullets
local random, sqrt, max, min, floor, abs = math.random, math.sqrt, math.max, math.min, math.floor, math.abs
local Gfx = chunk("wound_gfx.lua", C, U)
local Blood = chunk("blood.lua")
local Bits = chunk("bits.lua")
local Gel = chunk("gel.lua")
local Flinch = chunk("flinch.lua")
C.gel = Gel
W.blood = Blood.new(C.rng(os.time() % 100000 + 31))
W.bits = Bits.new(C.rng(os.time() % 100000 + 53))
W.threads = Gel.new(C.rng(os.time() % 100000 + 71))      -- of all heads together
W.stamp = nil                         -- stamp(x, y, shade): where landed blood goes. Without it none is thrown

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
		s = {holes = {}, events = {}, done = {}, replayed = {}, pending = {}, D = C.damage(), I = C.integrity(), version = 0, volleys = {}, pieces = {}, spray = 0, blood = 0}
		S[goon] = s
	end
	return s
end
local preparing = {}
local function modelFor(rig)
	local model = rig.model
	if not model.file then return nil end
	local M = models[model.file]
	if M == nil then
		W.ready(rig)
		preparing[model.file](true)
		M = models[model.file]
	end
	return M or nil
end
-- the renderer calls it when a look is first seen: what his wounds need is made a little every frame (W.flow), or the
-- rest of it at once when he is hit before it is done
function W.ready(rig)
	local model = rig.model
	if not model.file or models[model.file] ~= nil or preparing[model.file] then return end
	local till
	local work = coroutine.create(function()
		local bytes = U.read("data/" .. model.file)
		local index = model.index and U.read("data/" .. model.index)
		local M = bytes and rig.meta and C.model(bytes, index, rig.meta) or false
		if M then C.warm(M) end
		return M
	end)
	preparing[model.file] = function(all)
		till = not all and love.timer.getTime() + 0.001
		local rest = C.rest
		C.rest = function() if till and love.timer.getTime() > till then coroutine.yield() end end
		local ok, M = coroutine.resume(work)
		C.rest = rest
		if not ok then log("wounds, no model of " .. model.file .. ": " .. tostring(M)) end
		if coroutine.status(work) == "dead" then models[model.file], preparing[model.file] = ok and M or false, nil end
	end
end

local H                                -- the renderer's own functions, see W.host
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
		part = b.um3dPart, pellet = C.PELLETS[cal] and ammo ~= "12GS" or false, shrapnel = shrapnel}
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
			local near = (cx - x0 - dx * k) ^ 2 + (cy - y0 - dy * k) ^ 2 < 48 * 48
			for _, P in ipairs(s.pieces) do
				if near then break end
				if P.cx then
					k = max(0, min(1, ((-P.cx - x0) * dx + (P.cy - y0) * dy) / (dx * dx + dy * dy)))
					near = (-P.cx - x0 - dx * k) ^ 2 + (P.cy - y0 - dy * k) ^ 2 < 30 * 30
				end
			end
			if near then s.events[#s.events + 1] = e end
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
-- how much of the way from 1 to 2 is free of walls (1 = all of it)
function W.wall(x1, y1, x2, y2)
	local near = 1
	pcall(function()
		local cats = world.PHYS_CATEGORIES
		game.worldObject:getPhysics():rayCast(x1, y1, x2, y2, function(f, _, _, _, _, k)
			if not f:isSensor() and floor(f:getFilterData() / cats.WALL) % 2 == 1 then near = min(near, k) return k end
			return 1
		end)
	end)
	return near
end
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
			gibGenerator:emit(goon.gibs[random(1, #goon.gibs)], own, {x = wx, y = wy, xNormal = e.nx, yNormal = e.ny, angle = math.atan2(e.ny, e.nx)})
		end
	end)
end

-- our own drops (blood.lua): from the height of the wound, along the shot
local function throw(kind, x, y, z, dx, dy, scale)
	if W.stamp then Blood.spray(W.blood, kind, x, y, z, dx, dy, scale) end
end
local function splinters(n, x, y, z, dx, dy, cone)
	if W.stamp then Bits.burst(W.bits, n, x, y, z, dx, dy, cone) end
end
-- the head is a shell round jelly (C.skull) and moves as one soft piece (gel.lua): what a round into it does
local function skull(goon, s, e, hit, x, y, dist)
	local _, _, bone = C.round(e.ammo, e.damage, e.pellet, dist, e.shrapnel)
	C.skull(s.I, hit, bone, e.pellet, rng)
	local K = s.I.skull
	K.nx, K.ny = e.nx, e.ny
	Gel.hit(K, e.pellet and "shot" or bone > 1.8 and "heavy" or bone > 1 and "light" or "pistol", hit.a[1], hit.a[2], x, y)
	if W.stamp and not e.pellet and not K.burst then Gel.throw(W.threads, goon, bone > 1 and 2 or 0.7, x, y, max(3, hit.w[3]), e.nx, e.ny, 0.7, bone > 1 and 210 or 130) end
	s.version = s.version + 1
end
local function full(s) local K = s.I.skull return K and K.p >= 1 and not K.burst end
-- more than the shell can hold: it splits along the way the round went
local function burst(goon, s, M, mats)
	local K = s.I.skull
	K.burst = true
	K.gel.live = true
	local p = C.joint(M, mats, "Head")
	local x, y, z = -p[1], p[2], max(4, p[3])
	if W.stamp then Gel.throw(W.threads, goon, 3, x, y, z, K.nx, K.ny, 0.6, 170) end
	splinters(2, x, y, z, K.nx, K.ny, 1.4)
	throw("tear", x, y, z, K.nx, K.ny, 1.6)
	s.stumps = s.stumps or {}
	s.stumps[#s.stumps + 1] = {bone = M.index.Head, c = {0, 0.3, 46}, n = {0, 0, 1}, t = 0, beat = 0.1, left = 7, big = true}
	s.version = s.version + 1
end
-- once a frame: the head swings on
local function wobble(goon, s, mats, dt)
	local K = s.I.skull
	if not (K and K.gel) then return end
	local body = s.body
	local moves = Gel.step(K, dt, mats and mats[s.M.index.Head], body)
	if moves then s.soft = (s.soft or 0) + 1 if body then body.drawn = false end end
	if not W.stamp then return end
	local x, y, z = K.gel.wx, K.gel.wy, 40
	if body and mats then
		local p, q = C.joint(s.M, mats, "Head"), K.at
		x, y, z = -p[1], p[2], p[3] + 2
		moves = moves or not q or abs(q[1] - x) + abs(q[2] - y) > 0.1
		K.at = {x, y}
	end
	Gel.pull(W.threads, goon, x, y, z, dt, W.stamp, not moves)
end
local function sort(e) return e.shrapnel and "pistol" or e.pellet and "shot" or select(2, C.calibre(e.ammo)) > 1 and "rifle" or "pistol" end
-- an open stump pumps for a while, weaker with every beat; what flies trails drops; then it only seeps
local function bleed(s, mats, dt)
	if not W.stamp then return end
	for i = #(s.stumps or {}), 1, -1 do
		local b = s.stumps[i]
		b.t = b.t + dt
		if b.t > b.beat and mats and b.left > 0 then
			b.beat, b.left = b.t + 0.34, b.left - 1
			local m = mats[b.bone]
			local x, y, z = C.mulp(m, b.c[1], b.c[2], b.c[3])
			local nx, ny = m[1] * b.n[1] + m[2] * b.n[2] + m[3] * b.n[3], m[5] * b.n[1] + m[6] * b.n[2] + m[7] * b.n[3]
			throw("spurt", -x, y, max(2, z), -nx, ny, 0.3 + b.left * 0.22)
			if b.left == 3 then s.pools = s.pools or {} s.pools[#s.pools + 1] = Blood.pool(W.blood.rng, -x - nx * 3, y + ny * 3, b.big and 13 or 8) end
		end
		if b.left <= 0 then table.remove(s.stumps, i) end
	end
	for _, P in ipairs(s.pieces) do
		if P.p and not P.done and P.time < 1.2 then
			local a = P.p[1]
			if W.blood.rng.next() < dt * 30 then throw("drip", -a[1], a[2], a[3], 1, 0, 1) end
		elseif P.done and not P.pooled then
			P.pooled = true
			s.pools = s.pools or {}
			s.pools[#s.pools + 1] = Blood.pool(W.blood.rng, -P.p[1][1], P.p[1][2], P.name == "split" and 11 or 4)
		end
	end
	for _, q in ipairs(s.pools or {}) do Blood.grow(q, dt, W.stamp) end
end
-- once a frame, for all of it
function W.flow(dt)
	local _, go = next(preparing)
	if go then go() end
	if not W.stamp then return end
	Blood.step(W.blood, dt, W.stamp, W.blocked)
	Bits.step(W.bits, dt, W.stamp, W.blocked)
end

-- queued: it happens once he lies as a body (dead). (nx, ny) = world direction over the floor
local function queue(s, act, nx, ny, speed, up)
	if #s.pending > 12 then return end
	s.pending[#s.pending + 1] = {act = act.act, name = act.name, f = act.f, vx = nx * speed, vy = ny * speed, vz = up}
end
local MOSTPIECES = 10
local function takeOff(s, M, mats, name, f, vx, vy, vz, tear)     -- vx, vy in body coordinates
	local piece = C.sever(M, s.D, name, rng, f, tear)
	if not piece then return nil end
	-- what hung from a stump that has now gone hangs from nothing
	for _, P in ipairs(s.pieces) do
		local tie = P.tie
		if tie and (s.D.out[tie.bone] or (s.D.split and (tie.bone == M.index.Chest or tie.bone == M.index.Neck))) then C.cutStrands(P) P.done = false end
	end
	C.launch(piece, mats, vx, vy, vz, rng)
	piece.holes, piece.version = {}, 1
	for i, h in ipairs(s.holes) do piece.holes[i] = h end
	local gx, gy, l = -piece.p[1][1], piece.p[1][2], max(1, sqrt(vx * vx + vy * vy))
	piece.reach = 90
	for _, far in ipairs({90, 60, 40, 24}) do              -- a wall in the way: it goes less far
		if not walled(gx, gy, gx - vx / l * far, gy + vy / l * far) then break end
		piece.reach = far * 0.5
	end
	if #s.pieces >= MOSTPIECES then
		local old = table.remove(s.pieces, 1)
		if old.av and H then H.release(old.av) end
		if old.obj then old.obj.release() end
	end
	s.pieces[#s.pieces + 1] = piece
	s.version = s.version + 1
	return piece
end
-- a section has given way: the blow takes the part clean off (with C.STRANDS it may hang by what is left)
local function tear(goon, s, M, mats, a, body)
	local push = sqrt(a.mx ^ 2 + a.my ^ 2)
	local ux, uy = 0, 0
	if push > 0 then ux, uy = a.mx / push, a.my / push end
	local strands = C.STRANDS and a.strands[1]
	local free = push > a.hold or not strands
	local big = a.name == "split"
	-- what still hangs gets only the blow's own push, what is torn away is thrown by it. Nothing drives the two apart
	local hung = strands and not free
	local speed = hung and min(push * 0.5, big and 30 or 60) or max(100, min(260, push * 1.6)) * (big and 0.9 or 1)
	-- and away from him, out along the bone: beside the body it would not be seen that it is off
	local vx, vy = ux * speed, uy * speed
	local cut = not (hung or big) and C.CUTS and C.CUTS[a.name]
	if cut then
		local b, root = mats[M.index[cut.bone]], body.rag.p.chest
		local j = M.meta.heads[M.index[cut.bone]]
		local x, y = b[1] * j[1] + b[2] * j[2] + b[3] * j[3] + b[4] - root[1], b[5] * j[1] + b[6] * j[2] + b[7] * j[3] + b[8] - root[2]
		local l = sqrt(x * x + y * y)
		if l > 1 then vx, vy = vx + x / l * speed * 0.45, vy + y / l * speed * 0.45 end
	end
	local piece = takeOff(s, M, mats, a.name, a.f, vx, vy, hung and 0 or 45 + speed * 0.35, {profile = a.profile})
	if not piece then return end
	if hung then                                              -- no tumble either: it stays as it was, but for the push
		for i, p in ipairs(piece.p) do
			local w = piece.was[i]
			w[1], w[2], w[3] = p[1] - ux * speed * C.STEP, p[2] - uy * speed * C.STEP, p[3]
		end
	end
	local m = mats[piece.stump.bone]
	local n = piece.stump.n
	local ox, oy = m[1] * n[1] + m[2] * n[2] + m[3] * n[3], m[5] * n[1] + m[6] * n[2] + m[7] * n[3]
	if strands then
		C.strands(M, piece, a, mats, rng)
		piece.A = {unpack(m)}
	end
	local at = piece.p[1]
	throw("tear", -at[1], at[2], max(3, at[3]), -(ux ~= 0 and ux or ox), uy ~= 0 and uy or oy, big and 2.2 or 1)
	splinters(big and 3 or 2, -at[1], at[2], max(3, at[3]), -(ux ~= 0 and ux or ox), uy ~= 0 and uy or oy, 1.8)
	if W.stamp then                                          -- a few rags on what stays, the limb itself comes off clean
		for _ = 1, big and 3 or 2 do
			Gel.hang(W.threads, goon, piece.stump.bone, piece.stump.c, n, rng.next() * 1.8 - 0.9, 1, big and 6 or 4)
		end
	end
	s.stumps = s.stumps or {}
	s.stumps[#s.stumps + 1] = {bone = piece.stump.bone, c = piece.stump.c, n = n, t = 0, beat = 0.1, left = 7, big = big}
	for _ = 1, (big and 4 or 2) + (free and 2 or 0) do
		s.spray = 0
		spatter(goon, s, {nx = -(ux ~= 0 and ux or ox), ny = uy ~= 0 and uy or oy}, -at[1], at[2], big and 1.8 or 1.2)
	end
end
local function settle(goon, s, M, body)
	local list = s.pending
	s.pending = {}
	for _, a in ipairs(list) do
		local mats = Ragdoll.matrices(body.rag)
		if a.mx then                                      -- out of the flesh and bone
			if a.act == "break" then
				local brk = C.breakBone(M, s.D, a.name, a.f, slotsFor(M), rng)
				if brk then C.shake(brk, a.mx * 1.2, a.my * 1.2, 50) s.version = s.version + 1 end
			else
				tear(goon, s, M, mats, a, body)
			end
		else
			local vx, vy = -a.vx, a.vy
			if a.act == "break" then
				local brk = C.breakBone(M, s.D, a.name, a.f, slotsFor(M), rng)
				if brk then C.shake(brk, vx * 1.2, vy * 1.2, a.vz) s.version = s.version + 1 end
			else
				takeOff(s, M, mats, a.name, a.f, vx, vy, a.vz)
			end
		end
		body.drawn = false
	end
end

-- a track through flesh and bone, at rest where the bullet went in
local function wound(s, M, e, hit, len, deep, dist)
	local R, power, bone = C.round(e.ammo, e.damage, e.pellet, dist, e.shrapnel)
	local k = C.kick(e.damage, e.pellet)
	k = k * (not e.pellet and 0.6 or dist < 45 and 1.3 or 1)      -- a bullet goes through: it pushes little
	-- the push in the body's frame (x mirrored)
	C.wound(M, s.I, hit, {R = R, power = power, bone = bone, len = len, deep = deep, mx = -e.nx * k, my = e.ny * k, t = e.t})
	for _, P in ipairs(s.pieces) do                          -- through the flesh a part still hangs by
		if P.tie and C.hitStrands(P, hit.p, R, power, hit.a) > 0 then P.done, P.dirty = false, true end
	end
end
-- a bullet over what has come off: holes in it, a push, and what it hangs by may part
local function strikePieces(goon, s, M, e)
	local x0, y0 = intoModel(nil, e.seg[1], e.seg[2], 0, 0)
	local x1, y1 = intoModel(nil, e.seg[3], e.seg[4], 0, 0)
	local dx, dy = x1 - x0, y1 - y0
	for _, P in ipairs(s.pieces) do
		local p = P.p and P.p[1]
		local k = p and max(0, min(1, ((p[1] - x0) * dx + (p[2] - y0) * dy) / max(1e-6, dx * dx + dy * dy)))
		if p and (p[1] - x0 - dx * k) ^ 2 + (p[2] - y0 - dy * k) ^ 2 < 40 * 40 then
			local holes, first = C.strikePiece(M, P, C.pieceMatrices(P, #M.meta.names), {x0, y0, x1, y1}, e.damage, e.ammo, e.pellet)
			if first then
				for _, h in ipairs(holes) do C.addHole(P.holes, h) end
				P.version = P.version + 1
				local v = C.kick(e.damage, e.pellet) * 2.2
				C.push(P, first.w, -e.nx * v, e.ny * v, 30)
				if P.tie then
					local R, power = C.round(e.ammo, e.damage, e.pellet, 60, e.shrapnel)
					C.hitStrands(P, first.p, R + 1, power, first.a)
				end
				P.dirty = true
				s.spray = 0
				spatter(goon, s, e, -first.w[1], first.w[2], 0.8)
				return true
			end
		end
	end
	return false
end

local PARTS = {"torso", "head", "armL", "armR", "legL", "legR"}
local ZONES = {[C.HEAD] = "head", [C.ARM_L] = "shoulder", [C.ARM_R] = "shoulder", [C.LEG_L] = "legs", [C.LEG_R] = "legs"}
-- what throws him if this round kills: the part it went into. nil = the renderer works it out from the line
function W.zone(goon) local s = S[goon] return s and s.zone and now() - s.zone.t < 0.5 and s.zone.name or nil end
-- he is still on his feet: the hits of this frame knock the parts they went into (flinch.lua). m is changed in place.
-- also = the matrices of what he holds
function W.recoil(goon, m, dt, also)
	local s = S[goon]
	if not (s and s.M) then return end
	local k = s.kick
	if k then
		s.kick, s.flinch = nil, s.flinch or Flinch.new()
		local l = max(1e-6, sqrt(k.dx * k.dx + k.dy * k.dy))
		Flinch.hit(s.flinch, k.part, k.dx / l, k.dy / l, k.side / k.n, k.fore / k.n, k.m)
	end
	if s.flinch then Flinch.apply(s.flinch, m, s.M.meta, s.M.index, dt, also) end
end

-- the holes of one bullet that the game's hit, or its path over a body down, gives this body
local function apply(goon, s, M, mats, place, body, e)
	if s.done[e.serial] then return end
	local x, y, dx, dy = intoModel(place, e.x, e.y, e.nx, e.ny)
	local holes, first, more
	local window
	local lying = body and C.lying(M, mats)
	if lying then
		if not e.seg then return end       -- only its real path over him counts
		local x0, y0 = intoModel(place, e.seg[1], e.seg[2], 0, 0)
		local x1, y1 = intoModel(place, e.seg[3], e.seg[4], 0, 0)
		holes, first, more = C.strike(M, mats, {x0, y0, x1, y1}, e.damage, e.ammo, e.pellet, rng, s.D.gone, s.D.lost)
	else
		-- the first pellets of a headshot kill him, the game lets the rest fly past: those belong to the head as well
		if e.pellet then
			local h = s.headshot
			if e.crit then s.headshot = {weapon = e.weapon, t = e.t}
			elseif h and h.weapon == e.weapon and e.t - h.t < 0.12 then e.crit = true end
		end
		local kind = e.crit and "head" or nil
		if e.part then kind = C.part(M, mats, e.part) or kind end
		if not kind then
			local low = s.low                              -- the pellets of one shot go to the same height
			if not (low and e.pellet and low.weapon == e.weapon and e.t - low.t < 0.12) then
				low = {weapon = e.weapon, t = e.t, yes = rng.next() < C.LOW * ((e.aimedAt or e.aiming) and 0.5 or 1)}
				s.low = low
			end
			kind = C.reach(M, mats, {x = x, y = y, dx = dx, dy = dy}, (e.aimedAt or e.aiming) and not e.shrapnel, low.yes)
		end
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
		local spread = e.pellet and min(6, 0.8 + sqrt((e.x - e.sx) ^ 2 + (e.y - e.sy) ^ 2) * 0.025) or nil
		holes, first, more = C.shot(M, mats, {x = x, y = y, dx = dx, dy = dy, spread = spread}, kind, e.damage, e.ammo, e.pellet, rng, s.D.gone, window)
	end
	if not first then
		if body and e.seg and s.pieces[1] and strikePieces(goon, s, M, e) then s.done[e.serial] = true end
		return
	end
	s.done[e.serial] = true
	local v
	if e.pellet and e.weapon then            -- the pellets of one shot add up
		v = s.volleys[e.weapon]
		if not v or e.t - v.t > 0.12 then v = C.volley() v.neck = M.index.Neck s.volleys[e.weapon] = v end
		v.t = e.t
		v.holes, v.craters = v.holes or {}, v.craters or {}
	end
	for _, h in ipairs(holes) do
		local c = v and v.craters[h.region]
		if not (c and (h.x - c.x) ^ 2 + (h.y - c.y) ^ 2 + (h.z - c.z) ^ 2 < (c.r * 2) ^ 2) then     -- not inside the big one
			C.addHole(s.holes, h)
			if v then v.holes[h] = true end
		end
	end
	s.version = s.version + 1
	local wx, wy
	if place then wx, wy = e.x, e.y else wx, wy = -first.w[1], first.w[2] end
	spatter(goon, s, e, wx, wy, e.pellet and 0.5 or min(1.4, e.damage / 45))
	throw(sort(e), wx, wy, max(2, first.w[3]), e.nx, e.ny, 1)
	-- a knock on what already hangs loose
	for _, brk in ipairs(s.D.breaks) do
		if brk.bone == first.bone then C.shake(brk, dx * 60, dy * 60, 40) end
	end
	local dist = sqrt((wx - e.sx) ^ 2 + (wy - e.sy) ^ 2)
	local dead = goon.dead or goon.health <= 0
	-- what it does inside: from where it went in to where it came out
	local out = holes[2]
	local len = out and sqrt((out.x - holes[1].x) ^ 2 + (out.y - holes[1].y) ^ 2 + (out.z - holes[1].z) ^ 2) or (first.region == C.TORSO and 10 or 6)
	if W.worn and C.onSkull(first) then skull(goon, s, e, first, wx, wy, dist)
	else wound(s, M, e, first, len, out ~= nil, dist) end
	for _, q in ipairs(more or {}) do                     -- and on into what is behind it, with what it has left
		for _, h in ipairs(q.holes) do C.addHole(s.holes, h) end
		local a, b = q.holes[1], q.holes[2]
		local on = setmetatable({damage = q.damage}, {__index = e})
		if W.worn and C.onSkull(q.first) then skull(goon, s, on, q.first, wx, wy, dist)
		else wound(s, M, on, q.first, b and sqrt((b.x - a.x) ^ 2 + (b.y - a.y) ^ 2 + (b.z - a.z) ^ 2) or 6, b ~= nil, dist) end
	end
	s.zone = {t = now(), name = ZONES[first.region]}
	if place and not dead then
		local hips = C.joint(M, mats, "Hips")
		local k = s.kick or {part = PARTS[first.region], dx = 0, dy = 0, side = 0, fore = 0, n = 0, m = 0}
		local l = max(1e-6, sqrt(dx * dx + dy * dy))
		k.dx, k.dy, k.side, k.fore, k.n = k.dx + dx / l, k.dy + dy / l, k.side + first.w[1] - hips[1], k.fore + first.w[2] - hips[2], k.n + 1
		k.m = k.m + (U.momentum and U.momentum(e.weapon and e.weapon.id, e.weapon and e.weapon.ammoTypeData and e.weapon.ammoTypeData.id) or 6)
		s.kick = k
	end
	for _, c in ipairs(s.I.cracks or {}) do               -- bone has just given way: splinters of it fly
		splinters(c.torso and 1 or 2, wx, wy, max(2, first.w[3]), e.nx, e.ny, 1.1)
	end
	s.I.cracks = nil
	-- the close shotgun: the pellets of one shot add up
	if v then
		local act = C.pellet(v, first, dist)
		if act then
			if act.kind == "head" and W.worn then act = nil
			elseif act.kind == "head" and dead then
				try("the head", C.headChunk, M, s.D, act, rng)
				s.version = s.version + 1
			elseif not W.worn and (act.kind == "crater" or act.kind == "head") then       -- (the worn flesh shows it: C.wear)
				-- one big ragged hole in place of that shot's small ones there
				for i = #s.holes, 1, -1 do
					if v.holes[s.holes[i]] and s.holes[i].region == act.region then table.remove(s.holes, i) end
				end
				local crater = {x = act.x, y = act.y, z = act.z, ax = act.ax, ay = act.ay, az = act.az, r = act.r or 3.2, code = 2,
					region = act.region, bone = act.hit.bone, tri = act.hit.tri}
				v.craters[act.region] = crater
				C.addHole(s.holes, crater)
			end
			for _ = 1, 3 do s.spray = 0 spatter(goon, s, e, wx, wy, 1.6) end
		end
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
	local n, where = C.blast(b.kind, b.d, rng)
	local gx, gy = goon:getPos()
	if body then gx, gy = -body.cx, body.cy end
	local ox, oy = gx - b.x, gy - b.y
	local l = max(1, sqrt(ox * ox + oy * oy))
	local ux, uy = -ox / l, oy / l                                        -- away from it, in body coordinates
	local c = C.joint(M, mats, "Chest")
	local from = {c[1] - ux * b.d, c[2] - uy * b.d, b.kind == "mine" and 2 or 14}
	for _ = 1, n do
		local h = C.fragment(M, mats, from, where, rng, s.D.gone)
		if h then
			C.addHole(s.holes, h)
			local R, power, bone = C.round(nil, 0, false, 0, true)
			C.wound(M, s.I, {p = {h.x, h.y, h.z}, a = {h.ax, h.ay, h.az}, region = h.region}, {R = R, power = power, bone = bone, len = 5, t = now()})
		end
	end
	-- the blast itself, on the side of him that faces it
	local lx, ly = 0, -1
	if body then
		local p = body.rag.p
		local sx, sy, sz = p.shL[1] - p.shR[1], p.shL[2] - p.shR[2], p.shL[3] - p.shR[3]
		local vx, vy, vz = p.neck[1] - p.pelvis[1], p.neck[2] - p.pelvis[2], p.neck[3] - p.pelvis[3]
		local fx, fy, fz = sy * vz - sz * vy, sz * vx - sx * vz, sx * vy - sy * vx
		lx = -(ux * sx + uy * sy) / max(1e-6, sqrt(sx * sx + sy * sy + sz * sz))
		ly = (ux * fx + uy * fy) / max(1e-6, sqrt(fx * fx + fy * fy + fz * fz))
	end
	C.blastWounds(M, s.I, b.kind, b.d, lx, ly, ux, uy, rng, now())
	for _, P in ipairs(s.pieces) do                  -- what was off already is thrown about, and what hung on may go
		local dx, dy = P.p[1][1] + b.x, P.p[1][2] - b.y
		local d = sqrt(dx * dx + dy * dy)
		if d < 90 then
			local v = 150 * (1 - d / 90) + 20
			C.push(P, nil, dx / max(1, d) * v, dy / max(1, d) * v, v)
			if d < 55 then C.cutStrands(P) end
			P.dirty = true
		end
	end
	s.version = s.version + 1
	for _ = 1, 3 do s.spray = 0 spatter(goon, s, {nx = ox / l, ny = oy / l}, gx, gy, 1.8) end
	throw("blast", gx, gy, 14, ox, oy, max(0.2, min(1.6, 50 / max(20, b.d))))
	if body then body.drawn = false end
end

-- which ragdoll points of this goon no longer work (see C.lame); nil while nothing is off or broken. The same table is
-- on his ragdoll as rag.um3dLame, for code that only has that
function W.lame(goon)
	local s = S[goon]
	return s and s.lame
end
local function lamed(s, M, body)
	if s.lameAt ~= s.D.version then
		s.lameAt = s.D.version
		s.lame = s.D.version > 0 and C.lame(M, s.D) or nil
	end
	if body then body.rag.um3dLame = s.lame end
end

-- once per drawn frame for every goon, before drawing him. place + mats = the pose of a living one,
-- body = his ragdoll record once he is down
function W.update(goon, rig, place, mats, body)
	local s = state(goon)
	local M = modelFor(rig)
	if not M then s.events = {} return end
	s.M, s.rig, s.body = M, rig, body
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
	if s.obj and s.obj.late and body then body.drawn = false end          -- his new surface comes a picture after the hit
	local due = (s.I.any or full(s)) and body and goon.dead and not goon.carried
	if not (s.events[1] or s.blast or s.pending[1] or due) then lamed(s, M, body) s.wasDown = body and true or false return end
	if body then mats = Ragdoll.matrices(body.rag) end
	local events = s.events
	s.events = {}
	table.sort(events, function(a, b) return (a.direct and 0 or 1) < (b.direct and 0 or 1) end)
	for _, e in ipairs(events) do
		if not (body and goon.carried) then try("a wound", apply, goon, s, M, mats, not body and place or nil, body, e) end
	end
	if s.blast then try("an explosion", explode, goon, s, M, mats, body) end
	if body and goon.dead and not goon.carried then
		if full(s) and not s.D.lost[M.index.Neck] then try("a skull", burst, goon, s, M, mats) end
		if s.I.any then
			try("flesh and bone", function()
				for _, a in ipairs(C.judge(M, s.I, s.D)) do s.pending[#s.pending + 1] = a end
			end)
		end
		if s.pending[1] then try("a limb", settle, goon, s, M, body) end
	end
	lamed(s, M, body)
	s.wasDown = body and true or false
	if body then body.drawn = false end
end
local function hang(goon, mats, dt)
	if not (mats and W.stamp and W.threads.h[1]) then return end
	Gel.droop(W.threads, goon, function(bone, c, n)
		local m = mats[bone]
		local x, y, z = C.mulp(m, c[1], c[2], c[3])
		return -x, y, z, -(m[1] * n[1] + m[2] * n[2] + m[3] * n[3]), m[5] * n[1] + m[6] * n[2] + m[7] * n[3]
	end, dt, W.stamp, true)
end
-- mats = his matrices in the world's coordinates (x mirrored). Without them they are taken from his ragdoll (body) when
-- needed; with `turn` they are his picture's, and it gives the rotation (9 numbers) and shift (3) into the world
W.bleed = function(goon, mats, dt, body, turn)
	local s = S[goon]
	if turn then
		if not (s and s.I.skull) then return end                  -- on his feet only the head has something to do
		local r, t = turn()
		local a, o, i = mats[s.M.index.Head], {}, s.M.index.Head
		for row = 0, 2 do
			for col = 1, 4 do o[row * 4 + col] = r[row * 3 + 1] * a[col] + r[row * 3 + 2] * a[4 + col] + r[row * 3 + 3] * a[8 + col] end
			o[row * 4 + 4] = o[row * 4 + 4] + t[row + 1]
		end
		mats = {[i] = o}
	end
	if s and body and (s.stumps and s.stumps[1] or s.I.skull or W.threads.h[1]) then mats = Ragdoll.matrices(body.rag) end
	if s and s.M then wobble(goon, s, mats, dt) hang(goon, mats, dt) bleed(s, mats, dt) end
end

-- his surface as the wounds have left it (C.wear): made again after a hit, the head alone while it swings
local function wornOf(s)
	if not W.worn then return nil end
	local M, K, f = s.M, s.I.skull, s.flesh
	if f and f.M == M and f.version == s.version then
		if f.soft ~= s.soft and K then
			C.wearHead(M, s.I, f.v, f.w)
			ffi.copy(f.hv, f.v + f.from * 17, f.count * 68)
			ffi.copy(f.hf, f.w + f.from, f.count * 4)
		end
		f.soft = s.soft
		return f
	end
	local any = K ~= nil
	for _, g in pairs(s.I.sec) do any = any or g.rest < 0.985 end
	if not any then return nil end
	if not f or f.M ~= M then
		f = {M = M, vd = love.data.newByteData(M.nv * 68), wd = love.data.newByteData(M.nv * 4)}
		f.v, f.w = ffi.cast("float*", f.vd:getFFIPointer()), ffi.cast("float*", f.wd:getFFIPointer())
		s.flesh = f
	end
	ffi.copy(f.v, M.v, M.nv * 68)
	C.wear(M, s.I, f.v, f.w)
	if s.D.breaks[1] then C.rebind(s.D, f.v, M.nv) end       -- after it: the wear goes by the skeleton's own bones
	if K and not f.hd then
		f.from, f.count = M.headVerts[1], M.headVerts[#M.headVerts] - M.headVerts[1] + 1
		f.hd, f.hw = love.data.newByteData(f.count * 68), love.data.newByteData(f.count * 4)
		f.hv, f.hf = f.hd:getFFIPointer(), f.hw:getFFIPointer()
	end
	f.version, f.soft = s.version, s.soft
	return f
end
-- what draw3d takes as extra.wound; nil while he is whole
function W.draw(goon)
	local s = S[goon]
	if not (s and s.M and (s.holes[1] or s.D.version > 0)) then return nil end
	if not s.obj or s.objModel ~= s.M then
		s.objModel = s.M
		s.obj = Gfx.object(s.M, function()
			return {holes = s.holes, gone = s.D.gone, caps = s.D.caps, D = s.D, version = s.version, shape = s.D.version, worn = wornOf(s)}
		end, function() return s.version end)
	end
	return s.obj
end

---------------------------------------------------------------------------------------------- severed pieces
-- H = {draw3d, makePair, show, release, toSheet, corpseShadowSize}: the renderer's own functions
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
local window, drawn = 0, 0
local MOSTDRAWN = 6                   -- piece pictures made again per frame, over all bodies
-- what the strands are pulled from: the stump as the body lies, or as it is carried
local function follow(s, goon, P, mats)
	local tie, body = P.tie, s.body
	if not (body and tie and tie.alive > 0) then return mats end
	local p, q = body.rag.p.pelvis, body.rag.p.chest
	local key = p[1] + p[2] * 3 + p[3] * 7 + q[1] * 11 + q[2] * 13 + q[3] * 17
	if P.key and abs(key - P.key) < 0.05 and not goon.carried then return mats end
	P.key = key
	mats = mats or Ragdoll.matrices(body.rag)
	local m = mats[tie.bone]
	local x, y, z = C.mulp(m, tie.c[1], tie.c[2], tie.c[3])
	local at = tie.at
	if at and (x - at[1]) ^ 2 + (y - at[2]) ^ 2 > 100 then          -- the game moved him: the part goes along
		for i, j in ipairs(P.p) do
			local w = P.was[i]
			j[1], j[2], w[1], w[2] = j[1] + x - at[1], j[2] + y - at[2], w[1] + x - at[1], w[2] + y - at[2]
		end
	end
	C.hold(P, m)
	P.A = {unpack(m)}
	P.done = false
	return mats
end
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
	local t = now()
	if t - window > 1 / 90 then window, drawn = t, 0 end
	local mats
	for _, P in ipairs(s.pieces) do
		if not P.av then
			cells = cells % (COLS * COLS) + 1
			P.cell = cells
			P.av = {owner = {carried = false, getRenderHeight = function() return goon:getRenderHeight() - 1 end},
				addShadowSpritebatch = function(_, b) av:addShadowSpritebatch(b) end, removeShadowSpritebatch = function() end}
			P.dirty, P.m = true, nil
		end
		mats = follow(s, goon, P, mats)
		local tie = P.tie
		if not P.done then
			local held = tie and tie.alive
			C.fly(P, love.timer.getDelta(), goon.carried)
			P.dirty = true
			if held and tie.alive < held then
				s.spray = 0
				spatter(goon, s, {nx = 0, ny = 1}, -P.p[1][1], P.p[1][2], tie.alive == 0 and 1 or 0.3)
			end
		end
		if P.dirty and (drawn < MOSTDRAWN or not P.m) then
			drawn = drawn + 1
			local m, cx, cy = C.pieceMatrices(P, #s.M.meta.names)
			local hung
			if tie then
				P.verts = C.strandVerts(s.M, P, P.A, m[P.main], #U.identity, P.verts)
				hung = P.verts[1] ~= nil
			end
			for i = 1, #m do m[i][4], m[i][8] = m[i][4] - cx, m[i][8] - cy end
			for i = #m + 1, #U.identity do m[i] = U.identity[i] end
			for _, b in ipairs(s.D.breaks) do m[b.slot] = m[b.bone] end
			if hung then m[#U.identity] = {1, 0, 0, -cx, 0, 1, 0, -cy, 0, 0, 1, 0, 0, 0, 0, 1} end
			P.cx, P.cy, P.m = cx, cy, m
			P.obj = P.obj or Gfx.object(s.M, function()
				return {holes = P.holes, gone = {}, caps = P.cap, only = P.tris, strands = P.verts, version = P.version, shape = 1, worn = wornOf(s)}
			end)
			H.draw3d(m, one, s.rig.model, PS, 4, {down = true, wound = P.obj})
			H.toSheet(sheet, PS, COLS, P.cell, one)
			P.dirty = false
		end
		-- what still hangs lies over him (a limb flung across his chest stays in sight), what is off lies under
		local hung = tie and tie.alive > 0
		local high = goon:getRenderHeight() + (hung and 1 or -1)
		if goon.carried and hung then high = game.playerActor:getRenderHeight() + 3 end
		H.show(P.av, pair, quads[P.cell], -P.cx, P.cy, 0, PS / 2, PS / 2, 1, high)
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
