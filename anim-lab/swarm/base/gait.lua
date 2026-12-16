-- Legs that stand on the ground. Feet are kept at points of the world: planted while they carry weight, swung to the
-- next spot when they do not, so they never slide. Where they land follows the real movement (forward, back,
-- sideways, turning, starting, stopping); the walk and run clips give the timing, the foot's arc and roll.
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
-- of one clip: how long each foot is down, the height of its swing, and how it is rolled (heel and toe)
local function analyse(S, clip)
	local n = #clip
	local low = 1e9
	local z, roll = {L = {}, R = {}}, {L = {}, R = {}}
	for i = 1, n do
		local P = K.fromMatrices(S, clip[i])
		local at = K.fk(S, P)
		for q in pairs(SIDE) do
			local b = S.i["Foot." .. q]
			z[q][i], roll[q][i] = at[b][3], P.r[b]
			low = min(low, at[b][3])
		end
	end
	local out = {ankle = low, lift = {}, roll = {}}
	local q = "L"
	local high = 0
	for i = 1, n do high = max(high, z[q][i] - low) end
	-- the swing: the longest run of frames off the ground
	local best, from = 0, 1
	for i = 1, n do
		local len = 0
		while len < n and z[q][(i + len - 1) % n + 1] - low > high * 0.3 do len = len + 1 end
		if len > best then best, from = len, i end
	end
	from = from - 1                          -- lift off a frame before it shows
	for k = 0, best + 1 do
		local i = (from + k - 1) % n + 1
		out.lift[#out.lift + 1] = max(0, z[q][i] - low)
		out.roll[#out.roll + 1] = roll[q][i]
	end
	out.lift[1], out.lift[#out.lift] = 0, 0
	out.high = max(1, high)
	return out
end
local function curve(list, u)
	local f = clamp(u, 0, 1) * (#list - 1)
	local i = floor(f)
	if i >= #list - 1 then return list[#list], list[#list], 0 end
	return list[i + 1], list[i + 2], f - i
end
local known = setmetatable({}, {__mode = "k"})
local function info(S, base)
	local c = known[base]
	if c then return c end
	local idle = K.fk(S, K.fromMatrices(S, base.idle[1]))
	c = {walk = analyse(S, base.walk), run = analyse(S, base.run), home = {}, leg = {}}
	for q in pairs(SIDE) do
		local f = idle[S.i["Foot." .. q]]
		c.home[q] = {f[1] * 0.8, f[2] * 0.8}
		local a, b, d = S.heads[S.i["UpperLeg." .. q]], S.heads[S.i["LowerLeg." .. q]], S.heads[S.i["Foot." .. q]]
		c.leg[q] = K.len(K.sub(b, a)) + K.len(K.sub(d, b))
	end
	known[base] = c
	return c
end

---------------------------------------------------------------------------------------------- the feet in the world
local OFFSET = {L = 0, R = 0.5}
local function speeds(speed)
	local run = smooth((speed - 70) / 30)
	local duty = 0.62 - 0.2 * run
	-- the path under one foot while it is down: longer strides as he goes faster, as far as the legs reach
	local travel = clamp(7 + speed * 0.22, 9, 20) + 2 * run
	return run, duty, travel
end

local function place(f, x, y, yaw) f.x, f.y, f.yaw = x, y, yaw end
local function newFeet(C, o, rot)
	local g = {feet = {}, phase = 0, vx = 0, vy = 0, still = true, run = 0}
	for q in pairs(SIDE) do
		local x, y = toWorld(o, rot, C.home[q][1], C.home[q][2])
		g.feet[q] = {x = x, y = y, yaw = rot, z = 0, down = true, u = 0}
	end
	return g
end

-- moves the feet one frame. rec = the actor's table (keeps .gait). Returns the gait record
function G.step(rec, S, base, o, rot, dt)
	local C = info(S, base)
	local g = rec.gait
	if not g or not g.o or (o[1] - g.o[1]) ^ 2 + (o[2] - g.o[2]) ^ 2 > 30 * 30 then
		g = newFeet(C, o, rot)
		g.o, g.rot = {o[1], o[2]}, rot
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
	local moving = speed > (g.still and 9 or 5)

	if moving then
		local run, duty, travel = speeds(speed)
		local heading = atan2(g.vx, -g.vy)
		local rel = wrap(heading - rot)                              -- 0 = going where he looks, pi = backwards
		local side = abs(sin(rel))
		travel = travel * (1 - 0.45 * side)                          -- sideways: short quick steps, legs don't cross
		local cycle = travel / duty                                  -- pixels of ground per two steps
		g.run, g.duty, g.travel = run, duty, travel
		if g.still then                                              -- starting: the foot left behind goes first
			local far, q = -1e9, "L"
			for name, f in pairs(g.feet) do
				local behind = -((f.x - o[1]) * g.vx + (f.y - o[2]) * g.vy) / speed
				if behind > far then far, q = behind, name end
			end
			g.phase = (duty - OFFSET[q]) % 1
			g.still = false
		end
		g.phase = (g.phase + speed * dt / cycle) % 1
		local swing = (1 - duty) * cycle / speed                     -- seconds a swing takes
		-- where the toes point: a little into the way he goes (backwards: the way he comes from)
		local turn = abs(rel) > rad(105) and wrap(rel - pi) or rel
		local yaw = rot + clamp(turn, -rad(32), rad(32)) * (1 - 0.5 * side)
		for q, f in pairs(g.feet) do
			local p = (g.phase + OFFSET[q]) % 1
			local down = p < duty
			local u = down and 0 or (p - duty) / (1 - duty)
			local other = g.feet[q == "L" and "R" or "L"]
			-- where it should be if it lands now or at the end of its swing
			local hx = SIDE[q] * (3.6 + 3.4 * side)
			local hy = 1.0
			local function spot(ahead)
				local x, y = toWorld(o, rot, hx, hy)
				local lead = travel * 0.5 + speed * ahead
				return x + g.vx / speed * lead, y + g.vy / speed * lead
			end
			if f.down then
				local tx, ty = toWorld(o, rot, hx, hy)
				local strain = sqrt((f.x - tx) ^ 2 + (f.y - ty) ^ 2)
				-- lift when its turn comes, or when the body has run away from it (a sharp turn)
				if (not down and u < 0.6) or (strain > travel * 0.5 + 7 and other.down) then
					f.down, f.from = false, {f.x, f.y, f.yaw}
					f.u0 = down and 0 or u
					f.timed = down and 0 or nil
				end
			end
			if not f.down then
				local v
				if f.timed then
					f.timed = f.timed + dt / max(0.1, swing)
					v = min(1, f.timed)
				else
					v = down and 1 or clamp((u - f.u0) / max(0.05, 1 - f.u0), 0, 1)
				end
				local tx, ty = spot((1 - v) * swing)
				local e = smooth(v)
				f.x, f.y = f.from[1] + (tx - f.from[1]) * e, f.from[2] + (ty - f.from[2]) * e
				f.yaw = f.from[3] + wrap(yaw - f.from[3]) * e
				f.u = v
				if v >= 1 then f.down, f.timed = true, nil end
			end
		end
	else
		-- standing: feet stay; one steps when the body has left it behind or turned away from it
		if not g.still then g.still, g.settle = true, 0 end
		g.run = 0
		local busy = not g.feet.L.down or not g.feet.R.down
		local worst, pick = 0, nil
		for q, f in pairs(g.feet) do
			if f.down then
				local x, y = toWorld(o, rot, C.home[q][1], C.home[q][2])
				local off = sqrt((f.x - x) ^ 2 + (f.y - y) ^ 2) / 5.5 + abs(wrap(f.yaw - rot)) / rad(48)
				if off > 1 and off > worst then worst, pick = off, q end
			end
		end
		if pick and not busy then
			local f = g.feet[pick]
			f.down, f.from, f.timed = false, {f.x, f.y, f.yaw}, 0
		end
		for q, f in pairs(g.feet) do
			if not f.down then
				if not f.timed then f.from, f.timed = {f.x, f.y, f.yaw}, 0 end
				f.timed = f.timed + dt / 0.17
				local v = min(1, f.timed)
				local tx, ty = toWorld(o, rot, C.home[q][1], C.home[q][2])
				local e = smooth(v)
				f.x, f.y = f.from[1] + (tx - f.from[1]) * e, f.from[2] + (ty - f.from[2]) * e
				f.yaw = f.from[3] + wrap(rot - f.from[3]) * e
				f.u = v
				if v >= 1 then f.down, f.timed = true, nil end
			end
		end
	end
	return g
end

-- puts the pose's legs on the feet. w = how much (0..1); the hips sink as far as the legs need
function G.apply(S, P, g, w, dt)
	local C, o, rot = g.C, g.o, g.rot
	w = w or 1
	if w <= 0.01 then return P end
	local arc = g.run > 0.5 and C.run or C.walk
	local want = {}
	local moving = not g.still
	for q, f in pairs(g.feet) do
		local mx, my = toModel(o, rot, f.x, f.y)
		local z, roll = C.walk.ankle, nil
		if not f.down then
			local a, b, k = curve(arc.lift, f.u)
			local lift = (a + (b - a) * k)
			-- a clear arc even when the clip barely lifts, the run's high heel kick kept in bounds
			if moving then lift = clamp(lift * 0.6, 0, 8) + sin(f.u * pi) * 1.8 else lift = sin(f.u * pi) * 2 end
			z = z + lift
			if moving then
				local r1, r2, rk = curve(arc.roll, f.u)
				roll = K.mix3(r1, r2, rk)
			end
		end
		want[q] = {mx, my, z, roll = roll, yaw = -wrap(f.yaw - rot), down = f.down}
	end
	-- hips: low enough for both feet, a little bob with each step
	local drop = 0
	for q, t in pairs(want) do
		local at = K.fk(S, P)
		local hip = at[S.i["UpperLeg." .. q]]
		local dx, dy = t[1] - hip[1], t[2] - hip[2]
		local flat = dx * dx + dy * dy
		local len = C.leg[q] * 0.99
		local high = t[3] + sqrt(max(len * len - flat, len * len * 0.3))
		drop = max(drop, hip[3] - high)
	end
	if moving then drop = drop + 0.5 * cos(g.phase * 4 * pi) + 0.4 end
	drop = clamp(drop, 0, 8)
	local k = min(1, (dt or 0.016) * (drop > (g.drop or 0) and 30 or 9))
	g.drop = (g.drop or drop) + (drop - (g.drop or drop)) * k
	P.t = {P.t[1], P.t[2], P.t[3] - g.drop * w}
	for q, t in pairs(want) do
		local at = K.fk(S, P)
		local b = S.i["Foot." .. q]
		local target = {t[1], t[2], t[3]}
		if w < 1 then target = K.lerp(at[b], target, w) end
		local turn = K.axis({0, 0, 1}, t.yaw)
		local pole = K.turn(turn, {SIDE[q] * 0.18, -1, 0.05})
		K.ik(S, P, "UpperLeg." .. q, "LowerLeg." .. q, "Foot." .. q, target, pole)
		-- kneeling deep: the knee rests on the ground, it does not go through
		local low = K.fk(S, P)[S.i["LowerLeg." .. q]][3]
		local k = smooth((4 - low) / 6)
		if k > 0 then
			K.ik(S, P, "UpperLeg." .. q, "LowerLeg." .. q, "Foot." .. q, target, K.turn(turn, {SIDE[q] * (0.18 + 1.2 * k), -1 + 0.6 * k, 0.05 + k}))
		end
		-- the foot flat on the ground and pointing its way; rolled as the clip does while it swings
		local r = t.roll or K.ID
		P.r[b] = K.mul(turn, w < 1 and K.mix3(P.r[b], r, w) or r)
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
