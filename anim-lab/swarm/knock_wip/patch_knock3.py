def load(p):
    s=open(p,'rb').read().decode(); return s.replace('\r\n','\n'), '\r\n' in s
def save(p,s,crlf): open(p,'wb').write((s.replace('\n','\r\n') if crlf else s).encode())
m='mod/um_player3d/files/'
# ---- ragdoll
s,c=load(m+'ragdoll.lua')
i=s.index('---------------------------------------------------------------------------------------------- being shot')
j=s.index('function R.update(self, dt)')
s=s[:i]+r'''---------------------------------------------------------------------------------------------- being shot
-- What moves a body is the momentum that stays in it, given here in game pixels a second (knock.lua has the figures
-- per weapon): a pistol or a rifle round leaves very little (a jerk where it hits), a close load of buckshot or a
-- blast throws. How a standing man goes down without being thrown is one of a few ways, picked by where he is hit.
local CARRY = {head = 1.05, neck = 1.05, chest = 1.1, shL = 1.05, shR = 1.05, elL = 0.9, elR = 0.9, wrL = 0.8, wrR = 0.8,
	pelvis = 0.95, hipL = 0.9, hipR = 0.9, knL = 0.55, knR = 0.55, anL = 0.25, anR = 0.25}
local TRUNK = {head = 1, neck = 1, chest = 1, shL = 1, shR = 1, elL = 0.8, elR = 0.8, wrL = 0.7, wrR = 0.7, pelvis = 0.7, hipL = 0.6, hipR = 0.6}
local THROWN = 40      -- from this momentum on the legs do not fold first: the body leaves its feet

-- add speed to one point (px/s)
local function add(self, name, vx, vy, vz)
	local was = self.was[name]
	was[1], was[2], was[3] = was[1] - vx * STEP, was[2] - vy * STEP, was[3] - (vz or 0) * STEP
end
local function releaseLegs(self)
	self.thrown = true
	for name, v in pairs(self.later) do add(self, name, v[1], v[2]) end
	self.later = {}
end
local function wake(self)
	if self.done then self.time, self.left = 0.5, 0 end
	self.done = false
end

-- push this body at a point: (x, y) on the ground and (dx, dy) the direction, both in the ragdoll's frame; m = the
-- momentum of this hit, total = of the whole shot so far (its pellets arrive one by one). Wakes a settled body.
-- This is the one way in for anything that hits a body, standing or lying.
function R.impulse(self, x, y, dx, dy, m, total)
	local l = sqrt(dx * dx + dy * dy)
	if l < 1e-6 or m <= 0 then return end
	dx, dy = dx / l, dy / l
	total = max(total or m, m)
	local down = self.p.pelvis[3] <= 14
	if not down and total >= THROWN then releaseLegs(self) end
	local share = m / total
	for name, p in pairs(self.p) do
		local near = math.exp(-((p[1] - x) ^ 2 + (p[2] - y) ^ 2) / 128)
		local speed, up
		if down then            -- lying there: the part that is hit jerks up and along, the rest follows a little.
			-- The floor holds a lying body, so it has to leave it for a moment to move at all
			if total >= THROWN then
				speed, up = min(total * 0.95, 110) * (0.4 + 0.6 * near) * share, min(total * 0.7, 75) * (0.35 + 0.65 * near) * share
			else
				speed, up = m * (1.2 + 3.5 * near), m * 4 * near
			end
		elseif total >= THROWN then
			speed = min(total * 1.15, 130) * CARRY[name] * (0.85 + 0.3 * near) * share
			up = min(total * 0.5, 55) * CARRY[name] * share
		else                    -- goes through: a jerk at the hit and hardly any travel
			speed, up = m * (0.35 * (TRUNK[name] or 0) + 2.6 * near), 0
		end
		add(self, name, dx * speed, dy * speed, up)
	end
	wake(self)
end
R.hit = R.impulse

-- an explosion at (bx, by) on the ground, ragdoll frame; k = 1 at its heart, 0 at the edge of its reach
function R.blast(self, bx, by, k)
	k = max(0, min(1, k))
	if k <= 0 then return end
	local c = self.p.chest
	local dx, dy = (c[1] + self.p.pelvis[1]) / 2 - bx, (c[2] + self.p.pelvis[2]) / 2 - by
	local l = sqrt(dx * dx + dy * dy)
	if l < 1e-3 then dx, dy, l = 0, 1, 1 end
	dx, dy = dx / l, dy / l
	releaseLegs(self)
	self.blasted = self.time
	local speed, up = 45 + 175 * k ^ 1.5, 55 + 90 * k ^ 1.5
	local turn = (random() - 0.5) * 7                                 -- radians a second about its own middle
	local cx, cy = self.p.pelvis[1], self.p.pelvis[2]
	for name, p in pairs(self.p) do
		local s = speed * (0.9 + 0.2 * random()) * ((name == "anL" or name == "anR") and 0.75 or 1)
		add(self, name, dx * s - (p[2] - cy) * turn, dy * s + (p[1] - cx) * turn, up * (0.7 + 0.3 * (CARRY[name] or 1)))
	end
	wake(self)
end

-- the ways a standing man goes down when the hit does not throw him
local WAYS = {
	head = {{"sack", 1}},
	shoulder = {{"spin", 0.7}, {"step", 0.15}, {"sack", 0.15}},
	chest = {{"step", 0.3}, {"sack", 0.4}, {"stumble", 0.2}, {"spin", 0.1}},
	gut = {{"sack", 0.55}, {"stumble", 0.25}, {"step", 0.2}},
	legs = {{"legs", 0.75}, {"sack", 0.25}},
}
-- the moment a standing body dies of a shot. o = {dx, dy (the shot), m (momentum), offset (how far off his middle it
-- passed, + = to his left), vx, vy (how he was moving), zone, way (both picked here unless given)}. Returns zone, way
function R.die(self, o)
	local l = sqrt((o.dx or 0) ^ 2 + (o.dy or 0) ^ 2)
	local dx, dy = 0, 0
	if l > 1e-6 then dx, dy = o.dx / l, o.dy / l end
	local m, offset = o.m or 0, o.offset or 0
	local zone = o.zone
	if not zone then
		local r = random()
		zone = math.abs(offset) > 3.5 and "shoulder" or r < 0.12 and "head" or r < 0.62 and "chest" or r < 0.85 and "gut" or "legs"
	end
	local way = o.way
	if not way then
		if m >= THROWN then way = "thrown"
		else
			local r = random()
			for _, w in ipairs(WAYS[zone]) do
				way = w[1]
				r = r - w[2]
				if r <= 0 then break end
			end
		end
	end
	local vary = 0.7 + 0.6 * random()
	-- his own movement carries on
	local vx, vy = o.vx or 0, o.vy or 0
	local moving = sqrt(vx * vx + vy * vy)
	if moving > 8 then
		for name in pairs(self.p) do
			local k = (name == "anL" or name == "anR") and 0.15 or (name == "knL" or name == "knR") and 0.45 or 0.8
			add(self, name, vx * k, vy * k)
		end
		if moving > 45 then releaseLegs(self) end
	end
	local function trunk(sx, sy) for name, k in pairs(TRUNK) do add(self, name, sx * k, sy * k) end end
	local foot = random() < 0.5 and "L" or "R"
	if way == "thrown" then
		local side = self.p.chest
		R.impulse(self, side[1] - dx * 3, side[2] - dy * 3, dx, dy, m * (0.9 + 0.2 * random()))
	elseif way == "step" then
		trunk(dx * 30 * vary, dy * 30 * vary)
		self.stepping = {q = foot, x = dx * 7 * vary, y = dy * 7 * vary, over = 0.22}
		self.buckleFor = 0.42
	elseif way == "stumble" then
		trunk(dx * 52 * vary, dy * 52 * vary)
		self.stepping = {q = foot, x = dx * 14 * vary, y = dy * 14 * vary, over = 0.34}
		self.buckleFor = 0.55
	elseif way == "spin" then
		local sign = offset > 0.5 and 1 or offset < -0.5 and -1 or (random() < 0.5 and 1 or -1)
		if dy < 0 then sign = -sign end                    -- which way round depends on where it came from
		releaseLegs(self)
		local cx, cy, w = self.p.pelvis[1], self.p.pelvis[2], sign * 8 * vary
		for name, p in pairs(self.p) do
			local k = (name == "anL" or name == "anR") and 0.2 or (name == "knL" or name == "knR") and 0.5 or 1
			add(self, name, (-(p[2] - cy) * w + dx * 14) * k, ((p[1] - cx) * w + dy * 14) * k)
		end
	elseif way == "legs" then                              -- knocked from under him: he pitches toward the shot
		releaseLegs(self)
		for _, n in ipairs({"knL", "knR", "anL", "anR"}) do add(self, n, dx * 38 * vary, dy * 38 * vary) end
		for _, n in ipairs({"head", "neck", "chest", "shL", "shR"}) do add(self, n, -dx * 34 * vary, -dy * 34 * vary) end
	else                                                   -- sack: the legs just give way, a little to any side
		local a = random() * 6.2832
		trunk(math.cos(a) * 10 * random(), math.sin(a) * 10 * random())
		if zone == "head" then add(self, "head", dx * 40, dy * 40) end
	end
	if way ~= "thrown" and m > 0 then                      -- the jerk where the round goes in
		local at = zone == "head" and "head" or zone == "legs" and "knL" or "chest"
		if zone == "shoulder" then at = offset > 0 and "shL" or "shR" end
		add(self, at, dx * m * 2.5, dy * m * 2.5)
	end
	wake(self)
	return zone, way
end

-- legs do not whip: each part of them may only move so fast against the hips, and hardly upward
local LEGS = {knL = 1, knR = 1, anL = 1, anR = 1}
local function calmLegs(self)
	local pw, pp = self.was.pelvis, self.p.pelvis
	local hard = self.blasted and self.time - self.blasted < 0.35
	local most, rise = (hard and 260 or 150) * STEP, (hard and 110 or 55) * STEP
	for name in pairs(LEGS) do
		local p, w = self.p[name], self.was[name]
		local rx, ry, rz = (p[1] - w[1]) - (pp[1] - pw[1]), (p[2] - w[2]) - (pp[2] - pw[2]), (p[3] - w[3]) - (pp[3] - pw[3])
		local l = sqrt(rx * rx + ry * ry + rz * rz)
		if l > most then
			local k = most / l - 1
			w[1], w[2], w[3] = w[1] - rx * k, w[2] - ry * k, w[3] - rz * k
		end
		local vz = p[3] - w[3]
		if vz > rise then w[3] = p[3] - rise end
		-- and a leg that is already up does not go on up
		if not hard and p[3] > max(12, pp[3] + 6) and p[3] > w[3] then w[3] = p[3] end
	end
end

'''+s[j:]
def rep(a,b):
    global s
    assert s.count(a)==1,(s.count(a),a); s=s.replace(a,b)
rep('''local function step(self)
	local fastest = 0
''','''local calm
local function step(self)
	local fastest = 0
	calm(self)
''')
rep('''local function buckle(self)
	local p, w = self.p, self.was
	for _, q in ipairs({"L", "R"}) do
		local an, start = p["an" .. q], self.start["an" .. q]
		an[1], an[2] = start[1], start[2]
		w["an" .. q][1], w["an" .. q][2] = start[1], start[2]''','''local function buckle(self)
	local p, w = self.p, self.was
	for _, q in ipairs({"L", "R"}) do
		local an, start = p["an" .. q], self.start["an" .. q]
		local x, y = start[1], start[2]
		local s = self.stepping
		if s and s.q == q then                      -- one foot goes back to catch him
			local k = min(1, self.time / s.over)
			x, y = x + s.x * k, y + s.y * k
			an[3] = max(an[3], start[3] + 2.5 * math.sin(k * 3.14159))
		end
		an[1], an[2] = x, y
		w["an" .. q][1], w["an" .. q][2] = x, y''')
rep('''		if self.time < until_ and p_standing(self) and not self.thrown then buckle(self)''','''		if self.time < (self.buckleFor or until_) and p_standing(self) and not self.thrown then buckle(self)''')
i=s.index('---------------------------------------------------------------------------------------------- being shot')
# calm is defined after step: hand it in
rep('''function R.update(self, dt)''','''calm = calmLegs
function R.update(self, dt)''')
save(m+'ragdoll.lua',s,c)
# ---- knock.lua: momentum
s,c=load(m+'knock.lua')
a='return N\n'
s=s.replace(a,'''-- what one round (one pellet) leaves in a body, in game pixels a second. Not the damage: a fast rifle round mostly
-- goes on through, a pistol round is slow and light; a full load of buckshot up close adds up to a real throw, and at
-- range fewer pellets arrive, so less of one
local STAYS = {pistol = 6, smg = 5, rifle = 9, heavy = 14, buck = 11, slug = 90}
local HEAVY = {deagle = true, revolver = true, r700 = true, hk417 = true}
local RIFLE = {ak107 = true, ak47 = true, an94 = true, ar15 = true, asval = true, famas = true, g36c = true}
local SMG = {mac10 = true, mini_uzi = true, mp5 = true, mp5sd = true, mp7 = true, scorpionevo3 = true, ump40 = true, vector = true}
function N.momentum(id, ammo)
	local w = N.WEAPONS[id]
	if w and w[2] > 1 then
		if ammo == "12GS" then return STAYS.slug end
		return STAYS.buck * 10 / w[2]                -- ten or eighteen pellets, the same load
	end
	return STAYS[HEAVY[id] and "heavy" or RIFLE[id] and "rifle" or SMG[id] and "smg" or "pistol"]
end
return N
''')
save(m+'knock.lua',s,c)
# ---- renderer
s,c=load(m+'renderer.lua')
rep('''	return {b = b, weapon = w, firer = b.firer, per = per, full = full, nx = nx / l, ny = ny / l,''','''	local mom = Knock.momentum(w and w.id, b.ammoTypeData and b.ammoTypeData.id)
	local pellets = math.max(1, math.floor(full / math.max(per, 1) + 0.5))
	return {b = b, weapon = w, firer = b.firer, per = mom, full = mom * pellets, nx = nx / l, ny = ny / l,''')
rep('''	if not rec or rec.total <= rec.given then return end
	Ragdoll.hit(body.rag, -rec.x, rec.y, -rec.dx, rec.dy, rec.total, rec.given)
	rec.given = rec.total
	body.drawn, body.moved = false, nil
end''','''	if not rec or rec.total <= rec.given then return end
	Ragdoll.impulse(body.rag, -rec.x, rec.y, -rec.dx, rec.dy, rec.total - rec.given, rec.total)
	rec.given = rec.total
	body.drawn, body.moved = false, nil
end
-- for other code (bullet holes and the like): push a goon's body at a point on the floor, in world coordinates, with
-- the direction the hit travels; momentum from U.momentum (game px/s). Wakes a settled body. false if he has none
U.momentum = Knock.momentum
function U.impulse(goon, x, y, nx, ny, momentum, total)
	local body = G.bodies and G.bodies[goon]
	if not body then return false end
	Ragdoll.impulse(body.rag, -x, y, -nx, ny, momentum, total)
	body.drawn, body.moved = false, nil
	return true
end

---------------------------------------------------------------------------------------------- explosions
G.blasts = G.blasts or {}
local BLAST_REACH, BLAST_KEEP = 260, 0.6         -- the grenade hurts out to 350; a body is only moved this near
-- is there a wall between the blast and him
local function screened(x1, y1, x2, y2)
	local hit = false
	local cats = world.PHYS_CATEGORIES
	game.worldObject:getPhysics():rayCast(x1, y1, x2, y2, function(fixture)
		local body = fixture:getBody()
		if not fixture:isSensor() and body:getType() ~= "dynamic" and hasBit(fixture:getFilterData(), cats.WALL) then
			hit = true
			return 0
		end
		return 1
	end)
	return hit
end
local function blastBody(goon, body, blast)
	body.blasted = body.blasted or setmetatable({}, {__mode = "k"})
	if body.blasted[blast] then return end
	body.blasted[blast] = true
	local p = body.rag.p.pelvis
	local gx, gy = -p[1], p[2]
	local d = math.sqrt((gx - blast.x) ^ 2 + (gy - blast.y) ^ 2)
	if d >= BLAST_REACH then return end
	local ok, wall = pcall(screened, blast.x, blast.y, gx, gy)
	if ok and wall then return end
	Ragdoll.blast(body.rag, -blast.x, blast.y, 1 - d / BLAST_REACH)
	body.drawn, body.moved = false, nil
end
local function trackBlasts()
	local now = love.timer.getTime()
	for i = #G.blasts, 1, -1 do
		local blast = G.blasts[i]
		for goon, body in pairs(G.bodies or {}) do
			if not goon.carried and (goon.dead or goon.unconscious) then blastBody(goon, body, blast) end
		end
		if now - blast.t > BLAST_KEEP then table.remove(G.blasts, i) end
	end
end
if game.createEffect then
	U.orig_createEffect = U.orig_createEffect or game.createEffect
	game.createEffect = function(name, x, y, ...)
		if U.enabled and name == "grenade_explosion" then G.blasts[#G.blasts + 1] = {x = x, y = y, t = love.timer.getTime()} end
		return U.orig_createEffect(name, x, y, ...)
	end
end''')
# bullets of the same burst keep pushing the body they just dropped
rep('''local same = rec and rec.weapon == e.weapon and rec.firer == e.firer and math.abs(e.t - rec.t) < SAME_SHOT''','''local same = rec and rec.weapon == e.weapon and rec.firer == e.firer and math.abs(e.t - rec.t) < 0.6''')
# new bodies
a=s.index('local function newBody(goon, anim)'); b=s.index('	local r, t = toWorld(last.x, last.y, last.rot, last.hx, last.hy, GS)', a)
s=s[:a]+'''local function newBody(goon, anim)
	local last = G.last[goon]
	local standing = last ~= nil
	local rig = rigFor(goon)
	if not last then            -- went down unseen, or was already down when the level loaded
		local x, y = goon:getPos()
		last = {x = x, y = y, rot = math.rad(goon:getAngleRotation()) + (anim and anim.images and anim.images.rotOffset or 0), hx = HX, hy = HY,
			matrices = matricesOf(rig, K.fromMatrices(rig.S, rig.base.idle[1]))}
	end
	local dx, dy = 0, 0
	if standing then dx, dy = pushDirection(goon, last.x, last.y) end
	local explosion = actor.DAMAGE_TYPE and goon.lastDamageType == actor.DAMAGE_TYPE.EXPLOSION
	local rec = G.shot[goon]
	local shot = standing and goon.dead and rec and love.timer.getTime() - rec.t < 0.5 and not explosion
	-- a shot or a blast moves him by its own rules (below); anything else (a blade, a club) as before
	if shot or explosion then dx, dy = 0, 0 end
	local c, s = math.cos(last.rot), math.sin(last.rot)
	local ux, uy = c * dx + s * dy, -s * dx + c * dy             -- the push in the sprite's ground plane
	local gx, gy = goon:getPos()
	local rag = Ragdoll.new(rig.meta, last.matrices, {-ux, uy}, nil, goon.dead and "dead" or "out")
'''+s[b:]
a=s.index('	local rec = G.shot[goon]\n	if standing and rec and love.timer.getTime() - rec.t < 0.5'); b=s.index('	if not standing then\n		while not rag.done', a)
s=s[:a]+'''	local body = {rig = rig, rag = rag}
	if shot then
		try("knockback", function()
			restOfShot(goon)
			-- how far off his middle the shot passed, to his left = +
			local look = math.rad(goon:getAngleRotation())
			local offset = (rec.x - last.x) * math.sin(look) - (rec.y - last.y) * math.cos(look)
			Ragdoll.die(rag, {dx = -rec.dx, dy = rec.dy, m = rec.total, offset = offset, vx = -(last.vx or 0), vy = last.vy or 0})
			rec.given = rec.total
		end)
	elseif standing and explosion then
		try("blast", function()
			local now, hit = love.timer.getTime(), false
			for _, blast in ipairs(G.blasts) do
				if now - blast.t < BLAST_KEEP then blastBody(goon, body, blast) hit = true end
			end
			if not hit and goon.impactAngle then                      -- a blast we did not see: from where the game says
				local x, y = last.x + math.cos(goon.impactAngle) * 40, last.y + math.sin(goon.impactAngle) * 40
				Ragdoll.blast(rag, -x, y, 0.6)
			end
		end)
	end
'''+s[b:]
rep('''	return {rig = rig, rag = rag, cell = G.cells, cx = math.floor(cx + 0.5), cy = math.floor(cy + 0.5)}''','''	body.cell, body.cx, body.cy = G.cells, math.floor(cx + 0.5), math.floor(cy + 0.5)
	return body''')
rep('''		G.last[goon] = {x = ax, y = ay, rot = rot, hx = HX, hy = HY, matrices = m}''','''		local was, now = G.last[goon], love.timer.getTime()
		local vx, vy = 0, 0
		if was and was.t and now > was.t and now - was.t < 0.2 then
			local k = 1 / (now - was.t)
			vx, vy = ((ax - was.x) * k + was.vx) / 2, ((ay - was.y) * k + was.vy) / 2
			if vx * vx + vy * vy > 200 * 200 then vx, vy = 0, 0 end        -- he was moved, not walking
		end
		G.last[goon] = {x = ax, y = ay, rot = rot, hx = HX, hy = HY, matrices = m, t = now, vx = vx, vy = vy}''')
rep('''if self.owner == game.playerActor then try("following the bullets", trackBullets) end''','''if self.owner == game.playerActor then
		try("following the bullets", trackBullets)
		try("following the explosions", trackBlasts)
	end''')
save(m+'renderer.lua',s,c)
