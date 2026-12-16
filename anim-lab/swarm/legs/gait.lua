-- Legs that stand on the ground. Feet are kept at points of the world: planted while they carry weight, swung to the
-- next spot when they do not, so they never slide. The walk and run clips give the look: stance share, stride length,
-- where in the swing the foot is, its height and roll, and which frame the arms are on. Where the feet land follows the
-- real movement (forward, back, sideways, turning, starting, stopping).
-- World: the game's screen (x right, y down), rot = heading clockwise from screen up. Model: x = the character's
-- left, -y = forward, z up. o = the point of the world under the model's origin.
local K = ...               -- pose.lua
local sin, cos, abs, max, min, floor, sqrt, pi = math.sin, math.cos, math.abs, math.max, math.min, math.floor, math.sqrt, math.pi
local atan2 = math.atan2
local rad = math.rad
local G = {}

local function clamp(x, a, b) return max(a, min(b, x)) end
local function smooth(x) x = clamp(x, 0, 1) return x * x * (3 - 2 * x) end
local function wrap(a) return (a + pi) % (2 * pi) - pi end
local function mixn(a, b, k) return a + (b - a) * k end

local function toModel(o, rot, x, y)
	local c, s = cos(rot), sin(rot)
	local dx, dy = x - o[1], y - o[2]
	return -(c * dx + s * dy), -s * dx + c * dy
end
local function toWorld(o, rot, mx, my)
	local c, s = cos(rot), sin(rot)
	return o[1] - c * mx - s * my, o[2] - s * mx + c * my
end
G.toModel, G.toWorld = toModel, toWorld

---------------------------------------------------------------------------------------------- what the clips say
local SIDE = {L = 1, R = -1}          -- model x of the side
local OFFSET = {L = 0, R = 0.5}
local N = 24                          -- samples of a stance and of a swing
-- a foot's turn split into its yaw (toes out) and the rest, so that the yaw stays with where the foot was put
local function yawless(r)
	local d = K.turn(r, {0, -1, 0})
	if d[1] * d[1] + d[2] * d[2] < 0.04 then return r, 0 end
	local a = atan2(d[1], -d[2])
	return K.mul(K.axis({0, 0, 1}, -a), r), a
end
-- of one clip, from the left foot: the stance is the longest run of frames on the ground
local function analyse(S, clip, stretch)
	local n = #clip
	local y, z, r = {}, {}, {}
	local low, high = 1e9, -1e9
	local b = S.i["Foot.L"]
	for i = 1, n do
		local P = K.fromMatrices(S, clip[i])
		local at = K.fk(S, P)
		y[i], z[i], r[i] = at[b][2], at[b][3], (yawless(P.r[b]))
		low, high = min(low, z[i]), max(high, z[i])
	end
	local tol = max(1.05, 0.09 * (high - low))
	local best, from = 0, 1
	for i = 1, n do
		local len = 0
		while len < n and z[(i + len - 1) % n + 1] - low <= tol do len = len + 1 end
		if len > best then best, from = len, i end
	end
	local span = max(1, best - 1)             -- frames from touchdown to lift off
	local function at(list, x, mix)           -- x in frames after touchdown
		local f = from - 1 + x
		local i = floor(f)
		return mix(list[i % n + 1], list[(i + 1) % n + 1], f - i)
	end
	local duty = span / n
	local td, lo = at(y, 0, mixn), at(y, span, mixn)
	local travel, mid = max(4, lo - td), (lo + td) / 2
	local c = {duty = duty, travel = travel * stretch, first = (from - 1) / n, stance = {}, swing = {}}
	for k = 0, N do
		local u = k / N
		c.stance[k] = {z = at(z, u * span, mixn) - low, roll = at(r, u * span, K.mix3)}
		local x = span + u * (n - span)
		-- how the clip's foot is ahead or behind of an even glide from one spot to the next, seen from the body
		local nom = -travel / 2 + travel / duty * smooth(u) - travel / duty * (1 - duty) * u
		c.swing[k] = {z = at(z, x, mixn) - low, roll = at(r, x, K.mix3), dev = at(y, x, mixn) - mid - nom}
	end
	return c, low
end
local function sample(list, u)
	local f = clamp(u, 0, 1) * N
	local i = min(N - 1, floor(f))
	return list[i], list[i + 1], f - i
end
local known = setmetatable({}, {__mode = "k"})
local function info(S, base)
	local c = known[base]
	if c then return c end
	local P = K.fromMatrices(S, base.idle[1])
	local idle = K.fk(S, P)
	c = {home = {}, leg = {}, idle = {}, toe = {}}
	c.walk, c.ankle = analyse(S, base.walk, 1.7)     -- longer than the clip: seen from above, both feet must show
	c.run = analyse(S, base.run, 1.35)
	for q in pairs(SIDE) do
		local b = S.i["Foot." .. q]
		local f = idle[b]
		c.home[q] = {f[1], f[2]}
		c.idle[q], c.toe[q] = yawless(P.r[b])
		local a, b2, d = S.heads[S.i["UpperLeg." .. q]], S.heads[S.i["LowerLeg." .. q]], S.heads[b]
		c.leg[q] = K.len(K.sub(b2, a)) + K.len(K.sub(d, b2))
	end
	known[base] = c
	return c
end

---------------------------------------------------------------------------------------------- the feet in the world
local function newFeet(C, o, rot)
	local g = {feet = {}, phase = 0, vx = 0, vy = 0, still = true, run = 0, move = 0, fwd = 1}
	for q in pairs(SIDE) do
		local x, y = toWorld(o, rot, C.home[q][1], C.home[q][2])
		g.feet[q] = {x = x, y = y, yaw = rot - C.toe[q], down = true, u = 0, s = 0.5, lift = 0, roll = C.idle[q]}
	end
	return g
end
local function liftOff(f, left)
	f.down, f.u, f.left, f.tx, f.push, f.from = false, 0, left, nil, 0, {f.x, f.y, f.yaw, f.lift, f.roll}
end
-- carry a swinging foot toward (tx, ty): v reaches 1 when f.left runs out
local function swingTo(f, tx, ty, yaw, dt)
	if not f.tx then f.tx, f.ty = tx, ty end
	local k = min(1, dt * 22)
	f.tx, f.ty = f.tx + (tx - f.tx) * k, f.ty + (ty - f.ty) * k
	f.u = f.u + (1 - f.u) * (f.left <= dt and 1 or dt / f.left)
	if f.u > 0.999 then f.u = 1 end
	local e = smooth(f.u)
	f.x, f.y = f.from[1] + (f.tx - f.from[1]) * e, f.from[2] + (f.ty - f.from[2]) * e
	f.yaw = f.from[3] + wrap(yaw - f.from[3]) * e
end

-- a swinging foot is kept off the other leg's side (eased in, so it does not jump)
local function keepSide(f, side, o, rot, dt)
	local mx, my = toModel(o, rot, f.x, f.y)
	local need = max(0, 2.0 - side * mx) * min(1, f.u * 3)
	f.push = f.push + clamp(need - f.push, -120 * dt, 120 * dt)
	if f.push > 0 then f.x, f.y = toWorld(o, rot, mx + side * f.push, my) end
end

-- moves the feet one frame. rec = the actor's table (keeps .gait). Returns the gait record
function G.step(rec, S, base, o, rot, dt)
	local C = info(S, base)
	local g = rec.gait
	if not g or not g.o or (o[1] - g.o[1]) ^ 2 + (o[2] - g.o[2]) ^ 2 > 30 * 30 then
		g = newFeet(C, o, rot)
		g.o, g.rot = {o[1], o[2]}, rot
		g.clipPhase = rec.phase or 0
		rec.gait = g
	end
	g.C = C
	if dt <= 0.0005 then return g end
	-- velocity, smoothed just enough to take the jitter out
	local k = min(1, dt * 14)
	g.vx = g.vx + ((o[1] - g.o[1]) / dt - g.vx) * k
	g.vy = g.vy + ((o[2] - g.o[2]) / dt - g.vy) * k
	local speed = sqrt(g.vx * g.vx + g.vy * g.vy)
	g.o[1], g.o[2], g.rot, g.speed = o[1], o[2], rot, speed
	local moving = speed > (g.still and 9 or 6)
	g.move = g.move + ((moving and 1 or 0) - g.move) * min(1, dt * 10)

	if moving then
		local run = smooth((speed - 70) / 30)
		local heading = atan2(g.vx, -g.vy)
		local rel = wrap(heading - rot)                              -- 0 = going where he looks, pi = backwards
		local side = abs(sin(rel))
		local duty = mixn(C.walk.duty, C.run.duty, run)
		local travel = mixn(C.walk.travel * clamp(0.6 + speed / 110, 0.6, 1.05), C.run.travel, run)
		travel = travel * (1 - 0.35 * side)                          -- sideways: short quick steps
		local cycle = travel / duty                                  -- pixels of ground per two steps
		g.run, g.duty, g.travel, g.fwd = run, duty, travel, max(0, cos(rel))
		if g.still then                                              -- starting: the foot left behind goes first
			local far, q = -1e9, "L"
			for name, f in pairs(g.feet) do
				local behind = -((f.x - o[1]) * g.vx + (f.y - o[2]) * g.vy) / speed
				if behind > far then far, q = behind, name end
			end
			g.phase = (duty - OFFSET[q] + 0.001) % 1
			g.still = false
		end
		g.phase = (g.phase + speed * dt / cycle) % 1
		g.clipPhase = (g.phase + mixn(C.walk.first, C.walk.first + wrap((C.run.first - C.walk.first) * 2 * pi) / (2 * pi), run)) % 1
		-- where the toes point: a little into the way he goes (backwards: the way he comes from)
		local turn = abs(rel) > rad(105) and wrap(rel - pi) or rel
		local yaw = rot + clamp(turn, -rad(32), rad(32)) * (1 - 0.5 * side)
		local ux, uy = g.vx / speed, g.vy / speed
		-- wide enough apart that neither foot reaches the other's side going sideways or diagonal
		local hx = max(3.4, travel * side * 0.5 + 2.2)
		for q, f in pairs(g.feet) do
			local p = (g.phase + OFFSET[q]) % 1
			local down = p < duty
			local other = g.feet[q == "L" and "R" or "L"]
			local cx, cy = toWorld(o, rot, SIDE[q] * hx, 1.0)
			if f.down then
				local strain = sqrt((f.x - cx) ^ 2 + (f.y - cy) ^ 2)
				local crossed = SIDE[q] * toModel(o, rot, f.x, f.y) < 1.2
				local u = down and 0 or (p - duty) / (1 - duty)
				-- lift when its turn comes, or when the body has run away from it (a sharp turn)
				if not down and u < 0.6 then
					liftOff(f, nil)
				elseif ((other.down or other.u > 0.6) and (strain > travel * 0.5 + 6 or crossed)) or strain > travel * 0.5 + 10 then
					liftOff(f, 0.13)
				end
			end
			if not f.down then
				if not down then f.left = (1 - p) * cycle / speed else f.left = (f.left or 0.1) - dt end
				local ahead = max(0, f.left)
				local tx, ty = cx + ux * (travel * 0.5 + speed * ahead), cy + uy * (travel * 0.5 + speed * ahead)
				swingTo(f, tx, ty, yaw, dt)
				keepSide(f, SIDE[q], o, rot, dt)
				if f.u >= 1 then f.down, f.left, f.s = true, nil, 0 end
			else
				-- how far through its time on the ground, for the roll
				local s = down and p / duty or 1
				f.s = f.s + clamp(s - f.s, -dt * 6, dt * 12)
			end
		end
	else
		-- standing: feet stay; one steps when the body has left it behind, turned away from it or crossed it
		if not g.still then             -- stopping: a foot in the air starts over, from where it is, toward home
			for _, f in pairs(g.feet) do if not f.down then liftOff(f, 0.17) end end
		end
		g.still = true
		g.run = 0
		local busy = not g.feet.L.down or not g.feet.R.down
		local worst, pick = 0, nil
		for q, f in pairs(g.feet) do
			if f.down then
				local x, y = toWorld(o, rot, C.home[q][1], C.home[q][2])
				local off = sqrt((f.x - x) ^ 2 + (f.y - y) ^ 2) / 5.5 + abs(wrap(f.yaw - rot + C.toe[q])) / rad(48)
				if SIDE[q] * toModel(o, rot, f.x, f.y) < 2.5 then off = off + 1 end
				if off > 1 and off > worst then worst, pick = off, q end
			end
		end
		if pick and not busy then liftOff(g.feet[pick], 0.17) end
		for q, f in pairs(g.feet) do
			if not f.down then
				f.left = min(f.left or 0.17, 0.17) - dt
				local tx, ty = toWorld(o, rot, C.home[q][1], C.home[q][2])
				swingTo(f, tx, ty, rot - C.toe[q], dt)
				keepSide(f, SIDE[q], o, rot, dt)
				if f.u >= 1 then f.down, f.left, f.s = true, nil, 0.5 end
			end
		end
	end
	return g
end

-- height and roll of a foot, from the clips
local function pose(C, g, q, f, dt)
	local run, move = g.run, g.still and 0 or 1
	local key, u = f.down and "stance" or "swing", f.down and f.s or f.u
	local a1, b1, k1 = sample(C.walk[key], u)
	local a2, b2, k2 = sample(C.run[key], u)
	local z = mixn(mixn(a1.z, b1.z, k1), mixn(a2.z, b2.z, k2), run)
	local roll = K.mix3(K.mix3(a1.roll, b1.roll, k1), K.mix3(a2.roll, b2.roll, k2), run)
	local dev = 0
	if not f.down then
		dev = mixn(mixn(a1.dev, b1.dev, k1), mixn(a2.dev, b2.dev, k2), run)
		if g.still then
			z = sin(f.u * pi) * 2
		else
			-- backwards and sideways the clip's heel kick makes no sense: a low step
			z = mixn(min(z, 2.5) + sin(f.u * pi) * 0.8, min(z, 13) + sin(f.u * pi) * 0.6, g.fwd)
		end
		dev = dev * min(1, sin(f.u * pi) * 1.0) * g.fwd * move * 0.25
		-- from whatever it was doing when it left the ground
		local w = smooth(f.u * 3)
		z = mixn(f.from[4], z, w)
		z = max(z, 2.2 * min(1, sin(f.u * pi) * 4))     -- clear of the ground while it moves: no skimming
	end
	if g.still then roll = C.idle[q] end
	if f.down then z = 0 end           -- on the ground; the roll lifts the ankle (pivot)
	-- never a jump: a change of gait eases in
	local rate = (f.down and 30 or 190) * dt
	f.lift = f.lift + clamp(z - f.lift, -rate, rate)
	if dt > 0 then f.roll = K.mix3(f.roll, roll, min(1, dt * 25)) end
	f.dev = dev
end

-- The foot's roll (the clips') turns it about the ankle, which would drag the sole over the ground. Instead it turns
-- about what stays on the ground: the toe while the heel is up, the heel while the toe is up. Returns how far the
-- ankle moves for that (model axes, before the foot's turn)
local TOE, HEEL = 4.5, -1.5          -- ahead of the ankle
local function pivot(roll, h)
	local d = K.turn(roll, {0, -1, 0})
	local flat = sqrt(d[1] * d[1] + d[2] * d[2])
	if flat < 0.2 then return 0, 0, 0 end
	local c, s = flat / sqrt(flat * flat + d[3] * d[3]), -d[3] / sqrt(flat * flat + d[3] * d[3])
	local a = s > 0 and TOE or HEEL
	local ahead, up = a - a * c + h * s, -h + a * s + h * c
	return d[1] / flat * ahead, d[2] / flat * ahead, up
end

-- puts the pose's legs on the feet. w = how much (0..1); the hips sink as far as the legs need
function G.apply(S, P, g, w, dt)
	local C, o, rot = g.C, g.o, g.rot
	w = w or 1
	if w <= 0.01 then return P end
	dt = dt or 0.016
	local want = {}
	local speed = g.speed or 0
	for q, f in pairs(g.feet) do
		pose(C, g, q, f, dt)
		local x, y = f.x, f.y
		if not f.down and speed > 1 then x, y = x - g.vx / speed * f.dev, y - g.vy / speed * f.dev end
		local mx, my = toModel(o, rot, x, y)
		local yaw = -wrap(f.yaw - rot)
		local px, py, pz = pivot(f.roll, C.ankle)
		local off = K.turn(K.axis({0, 0, 1}, yaw), {px, py, 0})
		want[q] = {mx + off[1], my + off[2], C.ankle + f.lift + pz, yaw = yaw, roll = f.roll}
	end
	-- hips: low enough for the feet that carry him, a little bob with each step of a run
	local drop, must = 0, 0
	local at = K.fk(S, P)
	for q, t in pairs(want) do
		local hip = at[S.i["UpperLeg." .. q]]
		local dx, dy = t[1] - hip[1], t[2] - hip[2]
		local len = C.leg[q] * 0.995
		local high = t[3] + sqrt(max(len * len - dx * dx - dy * dy, len * len * 0.3))
		local need = hip[3] - high
		if not g.feet[q].down then need = need * (1 - 0.6 * sin(g.feet[q].u * pi)) end
		drop = max(drop, need)
		if g.feet[q].down then must = max(must, need) end
	end
	if not g.still then drop = drop + (0.3 + 0.7 * g.run) * 0.5 * (1 + cos(g.phase * 4 * pi)) end
	drop = clamp(drop, 0, 8)
	local k = min(1, dt * (drop > (g.drop or 0) and 30 or 9))
	g.drop = (g.drop or drop) + (drop - (g.drop or drop)) * k
	g.drop = max(g.drop, min(must, 11))
	P.t = {P.t[1], P.t[2], P.t[3] - g.drop * w}
	for q, t in pairs(want) do
		at = K.fk(S, P)
		local b = S.i["Foot." .. q]
		local target = {t[1], t[2], t[3]}
		if w < 1 then target = K.lerp(at[b], target, w) end
		local turn = K.axis({0, 0, 1}, t.yaw)
		-- the knee: forward of the pelvis, turned only partly with the foot, a little outward, never inward
		local knee = K.axis({0, 0, 1}, clamp(t.yaw, -rad(35), rad(35)) * 0.7)
		K.ik(S, P, "UpperLeg." .. q, "LowerLeg." .. q, "Foot." .. q, target, K.turn(knee, {SIDE[q] * 0.16, -1, 0.05}))
		-- kneeling deep: the knee rests on the ground, it does not go through
		local low = K.fk(S, P)[S.i["LowerLeg." .. q]][3]
		local k = smooth((4 - low) / 6)
		if k > 0 then
			K.ik(S, P, "UpperLeg." .. q, "LowerLeg." .. q, "Foot." .. q, target, K.turn(knee, {SIDE[q] * (0.18 + 1.2 * k), -1 + 0.6 * k, 0.05 + k}))
		end
		local r = K.mul(turn, t.roll)
		P.r[b] = w < 1 and K.mix3(P.r[b], r, w) or r
	end
	return P
end

-- actions whose legs are their own: lying, falling, climbing, sitting, kicking, dancing
local OWN = {"^climb", "^kick", "^knockdown", "^crawl", "^enter_vent", "^leave_vent", "^sit", "^get_up", "^sitting", "^dance", "^death",
	"^dead", "^pass_out", "^knockout", "^wake_up", "^regain", "^lying", "^hospital", "^grabbed_body", "^walk_in_manhole", "^receive_choke",
	"^choked", "unconscious"}
function G.standing(a)
	if a.prone then return false end
	for _, pattern in ipairs(OWN) do
		if a.action:find(pattern) then return false end
	end
	return true
end

return G
