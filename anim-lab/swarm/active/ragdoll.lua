-- A ragdoll on the goon's skeleton: points at the joints, sticks between them, gravity and a floor. Every part has its
-- weight; joints have soft limits (they give a little, then push back harder) and only bend the way a body's do; and the
-- muscles keep a loose, springy pull toward the relaxed "neutral body posture" that fades to a little rest tone.
-- It starts from the exact pose it is given; the bones are turned from that pose by how the points have moved since.
-- Space: the model's own (x, y on the ground, z up, faces -y, units = game pixels). Matrices are row major, 16 numbers.
local R = {}
local sqrt, random, max, min = math.sqrt, math.random, math.max, math.min
local STEP, DAMP = 1 / 120, 0.999

local function sub(a, b) return {a[1] - b[1], a[2] - b[2], a[3] - b[3]} end
local function dot(a, b) return a[1] * b[1] + a[2] * b[2] + a[3] * b[3] end
local function cross(a, b) return {a[2] * b[3] - a[3] * b[2], a[3] * b[1] - a[1] * b[3], a[1] * b[2] - a[2] * b[1]} end
local function norm(a)
	local l = sqrt(dot(a, a))
	if l < 1e-6 then return {0, 0, 1} end
	return {a[1] / l, a[2] / l, a[3] / l}
end
local function apply(m, p)       -- a 4x4 on a point
	return {m[1] * p[1] + m[2] * p[2] + m[3] * p[3] + m[4], m[5] * p[1] + m[6] * p[2] + m[7] * p[3] + m[8],
		m[9] * p[1] + m[10] * p[2] + m[11] * p[3] + m[12]}
end
local function turn(r, v)        -- a 3x3 on a direction
	return {r[1] * v[1] + r[2] * v[2] + r[3] * v[3], r[4] * v[1] + r[5] * v[2] + r[6] * v[3], r[7] * v[1] + r[8] * v[2] + r[9] * v[3]}
end
local function mul3(a, b)
	local out = {}
	for i = 0, 2 do for j = 0, 2 do
		out[i * 3 + j + 1] = a[i * 3 + 1] * b[j + 1] + a[i * 3 + 2] * b[3 + j + 1] + a[i * 3 + 3] * b[6 + j + 1]
	end end
	return out
end
local IDENTITY = {1, 0, 0, 0, 1, 0, 0, 0, 1}
local function arc(a, b)         -- the smallest turn that takes direction a to direction b
	local v, c = cross(a, b), dot(a, b)
	if c < -0.999 then
		local u = norm(cross(a, math.abs(a[1]) < 0.9 and {1, 0, 0} or {0, 1, 0}))
		return {2 * u[1] * u[1] - 1, 2 * u[1] * u[2], 2 * u[1] * u[3], 2 * u[2] * u[1], 2 * u[2] * u[2] - 1, 2 * u[2] * u[3],
			2 * u[3] * u[1], 2 * u[3] * u[2], 2 * u[3] * u[3] - 1}
	end
	local k = 1 / (1 + c)
	return {v[1] * v[1] * k + c, v[1] * v[2] * k - v[3], v[1] * v[3] * k + v[2],
		v[2] * v[1] * k + v[3], v[2] * v[2] * k + c, v[2] * v[3] * k - v[1],
		v[3] * v[1] * k - v[2], v[3] * v[2] * k + v[1], v[3] * v[3] * k + c}
end
local function frameOf(up, side) -- columns: up, side made square to it, and the third
	local u = norm(up)
	local d = dot(side, u)
	local s = norm({side[1] - u[1] * d, side[2] - u[2] * d, side[3] - u[3] * d})
	local w = cross(u, s)
	return {u[1], s[1], w[1], u[2], s[2], w[2], u[3], s[3], w[3]}
end
local function transpose(a) return {a[1], a[4], a[7], a[2], a[5], a[8], a[3], a[6], a[9]} end

-- which joint each point is: the head (or tail) of a bone
local POINTS = {pelvis = {"Hips"}, chest = {"Chest"}, neck = {"Neck"}, head = {"Head", true},
	shL = {"UpperArm.L"}, elL = {"ForeArm.L"}, wrL = {"Hand.L"}, shR = {"UpperArm.R"}, elR = {"ForeArm.R"}, wrR = {"Hand.R"},
	hipL = {"UpperLeg.L"}, knL = {"LowerLeg.L"}, anL = {"Foot.L"}, hipR = {"UpperLeg.R"}, knR = {"LowerLeg.R"}, anR = {"Foot.R"}}
local RADIUS = {pelvis = 3, chest = 3.5, neck = 2.5, head = 3.5, shL = 2.5, shR = 2.5, hipL = 2.5, hipR = 2.5, knL = 1.8, knR = 1.8}
-- weight of each point, % of the body (robslink.com body part weights, male; each part split over its two ends)
local MASS = {head = 6, neck = 4, chest = 14, shL = 4.7, shR = 4.7, pelvis = 13.4, hipL = 8.7, hipR = 8.7,
	elL = 2.6, elR = 2.6, wrL = 1.6, wrR = 1.6, knL = 7.6, knR = 7.6, anL = 3.8, anR = 3.8}
-- how hard the shot throws each point, in game pixels a second: it hits the upper body
local KICK = {head = 70, neck = 90, chest = 85, shL = 70, shR = 70, elL = 40, elR = 40, wrL = 30, wrR = 30, pelvis = 35, hipL = 20, hipR = 20,
	knL = -10, knR = -10, anL = 0, anR = 0}
-- {a, b, stiffness}: held at the length they start with
local STICKS = {{"pelvis", "chest"}, {"chest", "neck"}, {"neck", "head"}, {"chest", "head", 0.05},
	{"shL", "shR"}, {"shL", "neck"}, {"shR", "neck"}, {"shL", "chest"}, {"shR", "chest"},
	{"hipL", "hipR"}, {"hipL", "pelvis"}, {"hipR", "pelvis"}, {"hipL", "chest", 0.5}, {"hipR", "chest", 0.5},
	{"shL", "elL"}, {"elL", "wrL"}, {"shR", "elR"}, {"elR", "wrR"}, {"hipL", "knL"}, {"knL", "anL"}, {"hipR", "knR"}, {"knR", "anR"}}
-- {a, b, least distance}: keeps the limbs out of the body and each other
local APART = {{"knL", "knR", 4}, {"anL", "anR", 4}, {"elL", "chest", 6}, {"elR", "chest", 6}, {"wrL", "chest", 5}, {"wrR", "chest", 5},
	{"elL", "pelvis", 6}, {"elR", "pelvis", 6}, {"head", "shL", 6}, {"head", "shR", 6}}

-- ball joints: a direction as (outward or left, forward, up) in the trunk's frame; lo/hi = where it may go, rest = relaxed
local NECK = {lo = {-0.32, -0.3, 0.76}, hi = {0.32, 0.52, 1}, rest = {0, 0.35, 0.94}, tone = 0.004}
local SPINE = {lo = {-0.25, -0.15, 0.86}, hi = {0.25, 0.42, 1}, rest = {0, 0.25, 0.97}, tone = 0.006}
local SHOULDER = {lo = {-0.1, -0.35, -1}, hi = {1, 0.95, 0.35}, rest = {0.5, 0.6, -0.62}, tone = 0.0016}
local HIP = {lo = {-0.15, -0.2, -1}, hi = {0.55, 0.9, -0.15}, rest = {0.22, 0.55, -0.8}, tone = 0.0022}
-- hinges: bend angle range and relaxed bend (radians), and how far the bend plane may twist from the natural one
local ELBOW = {lo = 0.05, hi = 2.0, rest = 1.35, tone = 0.0022, twist = 1.4}
local KNEE = {lo = 0.05, hi = 1.9, rest = 0.95, tone = 0.0026, twist = 0.35}
-- two ways to go down. "out": knocked out, the muscles keep a good part of their tone and it sinks. "dead": it ends as
-- a sack of bones - no tension, it drops fast and lands with a thud. Before that there is what is left of the brain:
-- for self.T seconds (a shot 0.2 to 0.8, a thrown knife 1.2 to 1.4, the head 0.1, knocked out 0.2) strength fades
-- evenly from 1 to 0. While it lasts the muscles and the joints'
-- soft limits are strong (brace, limitUp, softUp, jointUp are what full strength adds), the body weighs less (lighter)
-- and a man on his feet tries to stay there (see balance below).
local STYLES = {
	out  = {gravity = 300, tone = 8, rest = 0.8, tense = 0.9, limit = 0.11, soft = 0.45, joint = 0.05, floor = 0.25, kick = 1, drop = 0, least = 1.2},
	dead = {gravity = 700, tone = 1.2, rest = 1, tense = 0, limit = 0.15, soft = 0.18, joint = 0.06, floor = 0.7, kick = 0.75, drop = 25,
		buckle = 0.4, grip = 0.8, jolt = 0.25, least = 0.6,
		brace = 6, limitUp = 0.1, softUp = 0.27, jointUp = 0.02, lighter = 320},
}
-- how fast each part is already going down when the legs of the dead give way (times the style's drop)
local DROP = {pelvis = 1, hipL = 1, hipR = 1, chest = 0.8, neck = 0.6, head = 0.5, shL = 0.6, shR = 0.6}
-- a shoulder is not a fixed hinge: the collarbone and blade lift with a raised arm and reach with one held forward.
-- This only turns the drawn collarbone; the physics points stay where they are
local SHRUG_UP, SHRUG_FWD = 0.6, 0.3
local SOFT = 0.3        -- how much of a joint's speed is taken off as it nears its limit
local LIMIT = 0.05      -- how hard a joint past its limit is pushed back, per step: soft, so it gives a little first
local FRICTION_JOINT = 0.035

local function square(v, to)            -- v made square to the unit vector `to`, unit length
	local d = dot(v, to)
	return norm({v[1] - to[1] * d, v[2] - to[2] * d, v[3] - to[3] * d})
end
-- the trunk's frames: side (to the character's left), forward, up
local function pelvisFrame(p)
	local u = norm(sub(p.chest, p.pelvis))
	local side = square(sub(p.hipL, p.hipR), u)
	return side, cross(side, u), u
end
local function chestFrame(p)
	local u = norm(sub(p.neck, p.chest))
	local side = square(sub(p.shL, p.shR), u)
	return side, cross(side, u), u
end
-- move two points apart or together by (dx, dy, dz), the lighter one more
local function shift(self, a, b, dx, dy, dz)
	local ma, mb = MASS[a], MASS[b]
	local ka, kb = mb / (ma + mb), ma / (ma + mb)
	local p, q = self.p[a], self.p[b]
	q[1], q[2], q[3] = q[1] + dx * kb, q[2] + dy * kb, q[3] + dz * kb
	p[1], p[2], p[3] = p[1] - dx * ka, p[2] - dy * ka, p[3] - dz * ka
end
-- take off part of the speed of `child` around `parent` that is heading in the direction `into`
local function brake(self, parent, child, into, k)
	local p, c, pw, cw = self.p[parent], self.p[child], self.was[parent], self.was[child]
	local v = {(c[1] - cw[1]) - (p[1] - pw[1]), (c[2] - cw[2]) - (p[2] - pw[2]), (c[3] - cw[3]) - (p[3] - pw[3])}
	local speed = dot(v, into)
	if speed <= 0 then return end
	local mp, mc = MASS[parent], MASS[child]
	local take = speed * min(1, k)
	for i = 1, 3 do
		cw[i] = cw[i] + into[i] * take * mp / (mp + mc)
		pw[i] = pw[i] - into[i] * take * mc / (mp + mc)
	end
end
-- swing `child` around `parent` toward the unit direction `want`, by the fraction k
local function toward(self, parent, child, want, k)
	local p, c = self.p[parent], self.p[child]
	local d = sub(c, p)
	local l = sqrt(dot(d, d))
	shift(self, parent, child, (want[1] * l - d[1]) * k, (want[2] * l - d[2]) * k, (want[3] * l - d[3]) * k)
end
-- even a dead muscle holds on to its bone: past the start of the soft range a joint is eased back, harder the closer it
-- is to the stop. Always there, dying, dead or lying (self.keep = 0 for a part the wounds have broken or taken)
R.PASSIVE = 0.035
local function ball(self, joint, parent, child, side, fwd, up, out, tone)
	local d = norm(sub(self.p[child], self.p[parent]))
	local at = {dot(d, side) * out, dot(d, fwd), dot(d, up)}
	local held, over = {}, 0
	for i = 1, 3 do
		held[i] = max(joint.lo[i], min(joint.hi[i], at[i]))
		over = over + math.abs(at[i] - held[i])
	end
	local function world(v)
		return norm({side[1] * out * v[1] + fwd[1] * v[2] + up[1] * v[3], side[2] * out * v[1] + fwd[2] * v[2] + up[2] * v[3],
			side[3] * out * v[1] + fwd[3] * v[2] + up[3] * v[3]})
	end
	toward(self, parent, child, world(joint.rest), joint.tone * tone)
	-- near or past an edge of its range: brake the movement that goes further out
	local eased, deep = {at[1], at[2], at[3]}, 0
	for i = 1, 3 do
		local lo, hi, v = joint.lo[i], joint.hi[i], at[i]
		local room = min(0.4, (hi - lo) / 2.5)
		local near, sign = 0, 1
		if v > hi - room then near = min(1, (v - hi + room) / room)
		elseif v < lo + room then near, sign = min(1, (lo + room - v) / room), -1 end
		if near > 0 then
			local e = {0, 0, 0}
			e[i] = sign
			local w = world(e)
			brake(self, parent, child, square(w, d), self.soft * near * self.keep)
			eased[i], deep = sign > 0 and hi - room or lo + room, max(deep, near)
		end
	end
	if deep > 0 and self.keep > 0 then toward(self, parent, child, world(eased), R.PASSIVE * deep * deep * self.keep) end
	if over > 0.001 then toward(self, parent, child, world(held), self.limit * min(1, over * 2)) end
end
-- the natural way a hinge bends: an elbow folds the hand forward and up, a knee folds the foot back
local function natural(self, key, root, mid)
	local t = norm(sub(self.p[mid], self.p[root]))
	local side = key == "elbow" and chestFrame(self.p) or pelvisFrame(self.p)
	local a = square(side, t)
	return t, norm(key == "elbow" and cross(t, a) or cross(a, t))
end
local function hinge(self, joint, key, side, root, mid, finish, tone)
	local id = key .. side
	local h = self.hinge[id]
	local t, n = natural(self, key, root, mid)
	local b = square(turn(arc(h.t, t), h.b), t)                 -- the bend plane rides along with the upper part
	local s = norm(sub(self.p[finish], self.p[mid]))
	local across = square(s, t)
	local angle = math.atan2(dot(s, b), dot(s, t))
	if math.abs(angle) > 0.25 and dot(across, b) > 0 then       -- the shoulder or hip turns with the lower part, a bit
		b = norm({b[1] + (across[1] - b[1]) * 0.03, b[2] + (across[2] - b[2]) * 0.03, b[3] + (across[3] - b[3]) * 0.03})
	end
	b = square({b[1] + (n[1] - b[1]) * 0.01, b[2] + (n[2] - b[2]) * 0.01, b[3] + (n[3] - b[3]) * 0.01}, t)
	local c = max(-1, min(1, dot(b, n)))
	if math.acos(c) > joint.twist then                          -- and no further than the joint allows
		local w = norm({b[1] - n[1] * c, b[2] - n[2] * c, b[3] - n[3] * c})
		local co, si = math.cos(joint.twist), math.sin(joint.twist)
		b = square({n[1] * co + w[1] * si, n[2] * co + w[2] * si, n[3] * co + w[3] * si}, t)
	end
	h.t, h.b = t, b
	angle = math.atan2(dot(s, b), dot(s, t))
	local function at(x) local co, si = math.cos(x), math.sin(x) return {t[1] * co + b[1] * si, t[2] * co + b[2] * si, t[3] * co + b[3] * si} end
	toward(self, mid, finish, at(joint.rest), joint.tone * tone)
	local bending = {b[1] * math.cos(angle) - t[1] * math.sin(angle), b[2] * math.cos(angle) - t[2] * math.sin(angle), b[3] * math.cos(angle) - t[3] * math.sin(angle)}
	local from, deep                                            -- where the soft range starts, and how far into it
	if angle > joint.hi - 0.9 then
		from, deep = joint.hi - 0.9, min(1, (angle - joint.hi + 0.9) / 0.9)
		brake(self, mid, finish, bending, self.soft * deep * self.keep)
	elseif angle < joint.lo + 0.4 then
		from, deep = joint.lo + 0.4, min(1, (joint.lo + 0.4 - angle) / 0.4)
		brake(self, mid, finish, {-bending[1], -bending[2], -bending[3]}, self.soft * deep * self.keep)
	end
	if from and self.keep > 0 then toward(self, mid, finish, at(from), R.PASSIVE * deep * deep * self.keep) end
	local held = max(joint.lo, min(joint.hi, angle))
	local want = at(held)
	local off = sqrt((s[1] - want[1]) ^ 2 + (s[2] - want[2]) ^ 2 + (s[3] - want[3]) ^ 2)
	if off > 0.05 then toward(self, mid, finish, want, self.limit * min(1, off * 1.5)) end
end

local function muscles(self)
	local style, strong = self.style, self.strong
	local tone = style.tone * (style.rest + style.tense * math.exp(-self.time / 0.7)) + (style.brace or 0) * strong
	self.limit, self.soft = style.limit + (style.limitUp or 0) * strong, style.soft + (style.softUp or 0) * strong
	local friction = style.joint + (style.jointUp or 0) * strong
	-- what the balance drives is not also pulled to the relaxed pose
	local driven = self.bal and 0.15 or 1
	local p = self.p
	local L = self.um3dLame
	local function whole(a, b) return L and (L[a] or (b and L[b])) and 0 or 1 end
	local side, fwd, up = pelvisFrame(p)
	self.keep = whole("split")
	ball(self, SPINE, "chest", "neck", side, fwd, up, 1, tone)
	-- the chest can only twist so far against the hips
	local cs = square(sub(p.shL, p.shR), up)
	local hs = square(side, up)
	local c = max(-1, min(1, dot(cs, hs)))
	local want = hs
	if math.acos(c) > 0.6 then
		local w = norm({cs[1] - hs[1] * c, cs[2] - hs[2] * c, cs[3] - hs[3] * c})
		want = {hs[1] * 0.825 + w[1] * 0.565, hs[2] * 0.825 + w[2] * 0.565, hs[3] * 0.825 + w[3] * 0.565}
	end
	local k = (math.acos(c) > 0.6 and self.limit or 0.004 * tone) * 0.5
	local half = sqrt(dot(sub(p.shL, p.shR), sub(p.shL, p.shR))) / 2
	local mid = {(p.shL[1] + p.shR[1]) / 2, (p.shL[2] + p.shR[2]) / 2, (p.shL[3] + p.shR[3]) / 2}
	for name, sign in pairs({shL = 1, shR = -1}) do
		for i = 1, 3 do p[name][i] = p[name][i] + (mid[i] + want[i] * half * sign - p[name][i]) * k end
	end
	local cside, cfwd, cup = chestFrame(p)
	self.keep = whole("head", "neck")
	ball(self, NECK, "neck", "head", cside, cfwd, cup, 1, tone)
	for q, out in pairs({L = 1, R = -1}) do
		self.keep = whole("arm" .. q, "sh" .. q)
		ball(self, SHOULDER, "sh" .. q, "el" .. q, cside, cfwd, cup, out, tone * driven)
		self.keep = whole("arm" .. q, "el" .. q)
		hinge(self, ELBOW, "elbow", q, "sh" .. q, "el" .. q, "wr" .. q, tone * (self.bal and 0.5 or 1))
		self.keep = whole("leg" .. q, "hip" .. q)
		ball(self, HIP, "hip" .. q, "kn" .. q, side, fwd, up, out, tone * driven)
		self.keep = whole("leg" .. q, "kn" .. q)
		hinge(self, KNEE, "knee", q, "hip" .. q, "kn" .. q, "an" .. q, tone * driven)
	end
	-- joints are not frictionless: the two ends of a part share a little of their motion, which calms the flopping
	for _, st in ipairs(self.sticks) do
		local a, b = st[1], st[2]
		local pa, pb, wa, wb = p[a], p[b], self.was[a], self.was[b]
		local ma, mb = MASS[a], MASS[b]
		for i = 1, 3 do
			local rel = (pb[i] - wb[i]) - (pa[i] - wa[i])
			wb[i] = wb[i] + rel * friction * ma / (ma + mb)
			wa[i] = wa[i] - rel * friction * mb / (ma + mb)
		end
	end
end

-- walls and furniture: convex shapes on the ground plane that nothing of the body may enter, however high it is.
-- around = {polys = {{x1, y1, x2, y2, ...}, ...}, circles = {{x, y, r}, ...}, anchor = {x, y} (a spot that is free)}
local function prepare(around)
	local solids = {anchor = around and around.anchor or {0, 0}, circles = around and around.circles or {}}
	for _, v in ipairs(around and around.polys or {}) do
		local n, mx, my = #v / 2, 0, 0
		for i = 1, #v, 2 do mx, my = mx + v[i] / n, my + v[i + 1] / n end
		local faces = {}
		for i = 1, #v, 2 do
			local x1, y1 = v[i], v[i + 1]
			local x2, y2 = v[(i + 1) % #v + 1], v[(i + 2) % #v + 1]
			local ex, ey = x2 - x1, y2 - y1
			local l = sqrt(ex * ex + ey * ey)
			if l > 0.01 then
				local nx, ny = ey / l, -ex / l
				if (mx - x1) * nx + (my - y1) * ny > 0 then nx, ny = -nx, -ny end       -- outward, whichever way round
				faces[#faces + 1] = {x1, y1, nx, ny}
			end
		end
		if #faces > 2 then solids[#solids + 1] = faces end
	end
	return solids
end
local PUSH = 0.45      -- the most a point is moved out per pass: whatever starts inside slides out, it does not jump

-- how far (x, y) has to move to get r clear of a solid, and which way; (wx, wy) is where it just was
local function out(solids, x, y, wx, wy, r)
	local tx, ty = 0, 0
	for _, faces in ipairs(solids) do
		local inside = true
		for _, f in ipairs(faces) do
			if (x - f[1]) * f[3] + (y - f[2]) * f[4] >= r then inside = false break end
		end
		if inside then
			-- leave by the face it came in through; if it was already in, by one that looks toward the free spot
			local best, depth
			for pass = 1, 2 do
				local ox, oy = wx, wy
				if pass == 2 then ox, oy = solids.anchor[1], solids.anchor[2] end
				for _, f in ipairs(faces) do
					local d = (x - f[1]) * f[3] + (y - f[2]) * f[4]
					local was = (ox - f[1]) * f[3] + (oy - f[2]) * f[4]
					if was >= (pass == 1 and r - 0.05 or 0) and (not depth or d > depth) then best, depth = f, d end
				end
				if best then break end
			end
			if not best then
				for _, f in ipairs(faces) do
					local d = (x - f[1]) * f[3] + (y - f[2]) * f[4]
					if not depth or d > depth then best, depth = f, d end
				end
			end
			tx, ty = tx + best[3] * (r - depth), ty + best[4] * (r - depth)
		end
	end
	for _, c in ipairs(solids.circles) do
		local dx, dy = x - c[1], y - c[2]
		local d = sqrt(dx * dx + dy * dy)
		if d < c[3] + r and d > 0.001 then tx, ty = tx + dx / d * (c[3] + r - d), ty + dy / d * (c[3] + r - d) end
	end
	return tx, ty
end
-- move a point out, without giving it speed, and stop the speed it had into the shape
local function shove(self, name, dx, dy)
	local l = sqrt(dx * dx + dy * dy)
	if l < 0.001 then return end
	local nx, ny, by = dx / l, dy / l, min(l, PUSH)
	local p, w = self.p[name], self.was[name]
	p[1], p[2] = p[1] + nx * by, p[2] + ny * by
	w[1], w[2] = w[1] + nx * by, w[2] + ny * by
	local vn = (p[1] - w[1]) * nx + (p[2] - w[2]) * ny
	if vn < 0 then w[1], w[2] = w[1] + nx * vn, w[2] + ny * vn end
	w[1], w[2] = w[1] + (p[1] - w[1]) * 0.03, w[2] + (p[2] - w[2]) * 0.03      -- a little scrape
end
local function collide(self)
	local solids = self.solids
	if not solids[1] and not solids.circles[1] then return end
	for name, p in pairs(self.p) do
		local w = self.was[name]
		shove(self, name, out(solids, p[1], p[2], w[1], w[2], max(RADIUS[name] or 0, 1.8)))
	end
	-- and the parts between the joints, so that a corner cannot poke through a limb
	for _, st in ipairs(self.sticks) do
		local a, b = st[1], st[2]
		local p, q, v, w = self.p[a], self.p[b], self.was[a], self.was[b]
		local dx, dy = out(solids, (p[1] + q[1]) / 2, (p[2] + q[2]) / 2, (v[1] + w[1]) / 2, (v[2] + w[2]) / 2, 1.8)
		shove(self, a, dx, dy)
		shove(self, b, dx, dy)
	end
end

-- the hard stops. FOLD: {end, joint, other end, the least angle between the two parts (degrees)}: the two ends are kept
-- that far apart, so nothing folds flat on itself. TURN: {end, joint, other end, rad/s}: how fast that angle may change.
-- (A bone the wounds have broken folds in the drawing only, past all of this.)
local FOLD = {{"shL", "elL", "wrL", 65}, {"shR", "elR", "wrR", 65}, {"hipL", "knL", "anL", 70}, {"hipR", "knR", "anR", 70},
	{"chest", "pelvis", "knL", 82}, {"chest", "pelvis", "knR", 82}, {"pelvis", "chest", "neck", 142}, {"chest", "neck", "head", 128},
	{"neck", "shL", "elL", 35}, {"neck", "shR", "elR", 35}}
local TURN = {{"shL", "elL", "wrL", 6.5}, {"shR", "elR", "wrR", 6.5}, {"hipL", "knL", "anL", 5.2}, {"hipR", "knR", "anR", 5.2},
	{"chest", "pelvis", "knL", 5}, {"chest", "pelvis", "knR", 5}, {"pelvis", "chest", "neck", 3}, {"chest", "neck", "head", 4.5},
	{"neck", "shL", "elL", 7}, {"neck", "shR", "elR", 7}}
local function angleAt(a, b, c)
	local ux, uy, uz, vx, vy, vz = a[1] - b[1], a[2] - b[2], a[3] - b[3], c[1] - b[1], c[2] - b[2], c[3] - b[3]
	local l = sqrt((ux * ux + uy * uy + uz * uz) * (vx * vx + vy * vy + vz * vz))
	if l < 1e-6 then return math.pi end
	return math.acos(max(-1, min(1, (ux * vx + uy * vy + uz * vz) / l)))
end
-- a joint that opened or closed too fast this step gets only part of the way: both ends are taken back toward where
-- they were against the joint. Worked in with the sticks, pass by pass, so the two settle it between them
local function calmJoints(self)
	local faster = self.blown and 1.3 or 1
	local P, W = self.p, self.was
	for _, j in ipairs(TURN) do
		local a, b, c = j[1], j[2], j[3]
		local p, q, r, pw, qw, rw = P[a], P[b], P[c], W[a], W[b], W[c]
		local turned = math.abs(angleAt(p, q, r) - angleAt(pw, qw, rw))
		local most = j[4] * faster * STEP
		if turned > most then
			local k = 1 - most / turned
			local ma, mb, mc = MASS[a], MASS[b], MASS[c]
			for i = 1, 3 do
				local da, dc = ((p[i] - q[i]) - (pw[i] - qw[i])) * k, ((r[i] - q[i]) - (rw[i] - qw[i])) * k
				local back = (da * ma + dc * mc) / (ma + mb + mc)
				p[i], q[i], r[i] = p[i] - da + back, q[i] + back, r[i] - dc + back
			end
		end
	end
end

-- skel = {names = {bone, ...}, heads = {{x,y,z}, ...}, tails = {...}} at rest; pose = a matrix per bone; push = {x, y}, unit or zero
local bodies, serial = setmetatable({}, {__mode = "k"}), 0
local disturb
function R.new(skel, pose, push, around, style)
	local index = {}
	for i, n in ipairs(skel.names) do index[n] = i end
	style = STYLES[style or "out"]
	local self = {later = {}, style = style, skel = skel, index = index, pose = pose, time = 0, left = 0, done = false, p = {}, was = {}, floor = {}, base = {},
		age = 0, strong = 0, brace = 0, limit = style.limit, soft = style.soft, T = 0, dir = {push[1], push[2]}}
	self.T = style.brace and 0.2 + 0.6 * random() or 0.2       -- a shot; knocked out: a moment
	serial = serial + 1
	self.id, bodies[self] = serial, true
	local px, py = push[1], push[2]
	-- the shot also turns the upper body one way and the hips the other; every limb gets its own share of it
	local hit = sqrt(px * px + py * py)
	local spin = (random() < 0.5 and -1 or 1) * (0.5 + random()) * hit
	local twist = {shL = 30, elL = 20, wrL = 15, shR = -30, elR = -20, wrR = -15, hipL = -14, hipR = 14}
	local share = {L = 0.65 + random() * 0.7, R = 0.65 + random() * 0.7}
	for name, at in pairs(POINTS) do
		local i = index[at[1]]
		local p = apply(pose[i], (at[2] and skel.tails or skel.heads)[i])
		self.p[name] = p
		self.floor[name] = min(RADIUS[name] or 1.3, p[3])
		self.base[name] = self.floor[name]
		local k = KICK[name] * style.kick
		local own = k * (share[name:sub(-1)] or 1) + (twist[name] or 0) * spin
		if style.buckle then
			self.later[name] = {px * own * (1 - style.jolt), py * own * (1 - style.jolt)}
			own = own * style.jolt
		end
		local vx, vy, vz = px * own + (random() - 0.5) * 12, py * own + (random() - 0.5) * 12, 0
		if name == "knL" or name == "knR" then vy = vy - 25 end                    -- the knees give way, forward
		if KICK[name] > 60 then vz = -10 end
		vz = vz - style.drop * (DROP[name] or 0)
		self.was[name] = {p[1] - vx * STEP, p[2] - vy * STEP, p[3] - vz * STEP}
	end
	self.start = {}
	for name, p in pairs(self.p) do self.start[name] = {p[1], p[2], p[3]} end
	local function length(a, b) local d = sub(self.p[a], self.p[b]) return sqrt(dot(d, d)) end
	self.sticks, self.apart = {}, {}
	for i, s in ipairs(STICKS) do self.sticks[i] = {s[1], s[2], length(s[1], s[2]), s[3] or 1} end
	for i, s in ipairs(APART) do self.apart[i] = {s[1], s[2], min(s[3], length(s[1], s[2]))} end
	self.folds = {}
	for i, f in ipairs(FOLD) do
		local a, b = length(f[1], f[2]), length(f[2], f[3])
		local least = sqrt(a * a + b * b - 2 * a * b * math.cos(math.rad(f[4])))
		self.folds[i] = {f[1], f[3], min(least, length(f[1], f[3]))}       -- (one that starts tighter stays as it is)
	end
	self.solids = prepare(around)
	self.hinge = {}
	for _, h in ipairs({{"elbow", "sh", "el", "wr"}, {"knee", "hip", "kn", "an"}}) do
		for _, q in ipairs({"L", "R"}) do
			local t, n = natural(self, h[1], h[2] .. q, h[3] .. q)
			local bent = sub(self.p[h[4] .. q], self.p[h[3] .. q])
			local across = square(norm(bent), t)
			self.hinge[h[1] .. q] = {t = t, b = (math.abs(dot(norm(bent), across)) > 0.25 and dot(across, n) > 0) and across or n}
		end
	end
	return self
end

local function hold(self, a, b, length, stiff, only)
	local p, q = self.p[a], self.p[b]
	local dx, dy, dz = q[1] - p[1], q[2] - p[2], q[3] - p[3]
	local d = sqrt(dx * dx + dy * dy + dz * dz)
	if d < 1e-6 or (only and d >= length) then return end
	local k = stiff * (length - d) / d
	shift(self, a, b, dx * k, dy * k, dz * k)
end

-- the first moment of dying on your feet: nothing holds the legs any more. The feet stay where they stood, the knees
-- fold forward and the hips drop between them, carrying the weight of everything above straight down.
local function buckle(self)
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
		w["an" .. q][1], w["an" .. q][2] = x, y
		local side, fwd = pelvisFrame(p)
		local kn = w["kn" .. q]
		kn[1], kn[2] = kn[1] - fwd[1] * 0.008, kn[2] - fwd[2] * 0.008      -- (the old spot moves back = the knee speeds up forward)
	end
	local feet = {(self.start.anL[1] + self.start.anR[1]) / 2, (self.start.anL[2] + self.start.anR[2]) / 2}
	for _, name in ipairs({"pelvis", "hipL", "hipR", "chest"}) do       -- the weight stays over the feet, not flung off them
		local now, was = p[name], w[name]
		was[1] = was[1] + (now[1] - was[1]) * 0.08
		was[2] = was[2] + (now[2] - was[2]) * 0.08
	end
end

-- still on the feet: only then can the knees give way under the body (a body already lying just gets the push)
local function p_standing(self) return self.start.pelvis[3] > 14 end

local calm
-- no kicking up: a foot or knee does not rise above a height that sinks with the hips (in flight the hips are high,
-- so a thrown body keeps its shape). One that already is higher may stay, but goes no higher
local CEIL = {knL = {11, 0.8, 3}, knR = {11, 0.8, 3}, anL = {6, 0.6, 1}, anR = {6, 0.6, 1}}
local function lowLegs(self)
	local hips = self.p.pelvis[3]
	for name, c in pairs(CEIL) do
		local p, w = self.p[name], self.was[name]
		local most = max(c[1], hips * c[2] + c[3], w[3])
		if p[3] > most then p[3] = most end
		-- one who kept his feet does not throw them in the air as he goes over
		if self.braced and not self.blown and (name == "anL" or name == "anR") then
			p[3] = min(p[3], max(self.floor[name] + 2, w[3]))
		end
	end
end
---------------------------------------------------------------------------------------------- what is left of the brain
-- A man shot on his feet keeps his balance as long as he has strength: the legs carry him (less and less: the knees
-- give), a foot steps to where he is falling, the arms fling out against it. When the strength is gone, or he is tipped
-- too far to come back, the legs let go and it is the plain sack again.
local LEG = {L = {"hipL", "knL", "anL", 1}, R = {"hipR", "knR", "anR", -1}}
local UPPER = {"pelvis", "hipL", "hipR", "chest", "neck", "head", "shL", "shR", "elL", "elR", "wrL", "wrR"}
local GIVEUP = 0.04      -- the fade has run out

-- add speed to one point (px/s)
local function add(self, name, vx, vy, vz)
	local was = self.was[name]
	was[1], was[2], was[3] = was[1] - vx * STEP, was[2] - vy * STEP, was[3] - (vz or 0) * STEP
end
local function flat(x, y)
	local l = sqrt(x * x + y * y)
	if l < 1e-6 then return 0, 0, 0 end
	return x / l, y / l, l
end
-- which parts the wounds have taken (wounds.lua sets rag.um3dLame: point names, legL/legR/armL/armR/head/split)
local function lameLeg(self, q)
	local L = self.um3dLame
	return self.hurt == q or (L and (L["leg" .. q] or L["hip" .. q] or L["kn" .. q] or L["an" .. q])) and true or false
end
local function lameArm(self, q)
	local L = self.um3dLame
	return L and (L["arm" .. q] or L["sh" .. q] or L["el" .. q]) and true or false
end

local function letGo(self)
	if not self.bal then return end
	self.bal, self.gave = nil, self.age
	-- he topples the way the round sent him: whatever sway he had against it is gone, the top goes over first
	if self.p.pelvis[3] > 12 then
		local dx, dy = self.dir[1], self.dir[2]
		for name, p in pairs(self.p) do
			local was = self.was[name]
			local v = ((p[1] - was[1]) * dx + (p[2] - was[2]) * dy) / STEP
			local top = p[3] > self.p.pelvis[3] + 4
			local more = max(0, -v) + (top and 36 or name:sub(1, 2) ~= "an" and 8 or 0)
			add(self, name, dx * more, dy * more)
		end
	end
end

-- the first step of dying: stay up, or drop
local function rouse(self)
	local p = self.p
	if self.T <= 0.15 or self.blown or self.pins or p.pelvis[3] <= 14 or p.chest[3] - p.pelvis[3] <= 5 then return end
	local bal = {h0 = p.pelvis[3], foot = {}, steps = 0, cool = 0.04, phase = random() * 6.2832, rate = 10 + 5 * random()}
	for q, n in pairs(LEG) do
		local a = p[n[3]]
		bal.foot[q] = {x = a[1], y = a[2], z = max(a[3], self.floor[n[3]]), planted = true,
			l1 = sqrt(dot(sub(p[n[2]], p[n[1]]), sub(p[n[2]], p[n[1]]))), l2 = sqrt(dot(sub(a, p[n[2]]), sub(a, p[n[2]])))}
	end
	self.bal, self.braced, self.brace = bal, true, 1
	-- he has not let go: take back the knees' giving way and the drop that R.new gave a sack, and take the whole push now
	for name, pt in pairs(p) do
		local was = self.was[name]
		was[3] = pt[3]
		if name == "knL" or name == "knR" then add(self, name, 0, 25) end
	end
	for name, v in pairs(self.later) do add(self, name, v[1] * 0.6, v[2] * 0.6) end
	self.later = {}
end

local function weightAt(self)
	local x, y, z, vx, vy, m = 0, 0, 0, 0, 0, 0
	for name, p in pairs(self.p) do
		local w, k = self.was[name], MASS[name]
		x, y, z, m = x + p[1] * k, y + p[2] * k, z + p[3] * k, m + k
		vx, vy = vx + (p[1] - w[1]) * k, vy + (p[2] - w[2]) * k
	end
	return x / m, y / m, z / m, vx / m / STEP, vy / m / STEP
end

-- move a driven point part of the way, mostly without giving it speed
local function guide(self, name, to, k)
	local p, w = self.p[name], self.was[name]
	for i = 1, 3 do
		local d = (to[i] - p[i]) * k
		p[i], w[i] = p[i] + d, w[i] + d * 0.85
	end
end

-- where the knee goes for this hip and ankle: two bones, the knee forward
local function kneeAt(hip, an, l1, l2, fwd)
	local d = sub(an, hip)
	local l = max(math.abs(l1 - l2) + 0.5, min(l1 + l2 - 0.15, sqrt(dot(d, d))))
	local u = norm(d)
	local a = (l1 * l1 - l2 * l2 + l * l) / (2 * l)
	local h = sqrt(max(0, l1 * l1 - a * a))
	local n = square(fwd, u)
	return {hip[1] + u[1] * a + n[1] * h, hip[2] + u[2] * a + n[2] * h, hip[3] + u[3] * a + n[3] * h}
end

local function startStep(self, q, tx, ty)
	local bal = self.bal
	local f, n = bal.foot[q], LEG[q]
	local a = self.p[n[3]]
	local _, _, far = flat(tx - a[1], ty - a[2])
	f.planted = false
	bal.swing = {q = q, x0 = a[1], y0 = a[2], x = tx, y = ty, t = 0, dur = (0.11 + 0.004 * far) * (1.35 - 0.35 * self.strong), lift = min(2, 0.8 + far * 0.1)}
	bal.steps = bal.steps + 1
end

-- hands and elbows go no faster than this against the chest (px/s)
local function calmArms(self, most)
	most = most * STEP
	local c, cw = self.p.chest, self.was.chest
	for _, name in ipairs({"elL", "elR", "wrL", "wrR"}) do
		local q, v = self.p[name], self.was[name]
		local rx, ry, rz = (q[1] - v[1]) - (c[1] - cw[1]), (q[2] - v[2]) - (c[2] - cw[2]), (q[3] - v[3]) - (c[3] - cw[3])
		local l = sqrt(rx * rx + ry * ry + rz * rz)
		if l > most then
			local k = most / l - 1
			v[1], v[2], v[3] = v[1] - rx * k, v[2] - ry * k, v[3] - rz * k
		end
	end
end
local function balance(self)
	local bal, strong = self.bal, self.strong
	local p, w = self.p, self.was
	local L = self.um3dLame
	if L and (L.head or L.split) then self.T = 0 return letGo(self) end
	local able = {L = not lameLeg(self, "L"), R = not lameLeg(self, "R")}
	local up = norm(sub(p.neck, p.pelvis))
	if strong < GIVEUP or self.blown or self.pins or not (able.L or able.R) or up[3] < 0.45 or p.pelvis[3] < bal.h0 * 0.4 then return letGo(self) end
	local side, fwd = pelvisFrame(p)
	local sx, sy = flat(side[1], side[2])
	local fx, fy = flat(fwd[1], fwd[2])
	local g = self.g
	local cx, cy, cz, vx, vy = weightAt(self)
	local tau = sqrt(max(8, cz) / g)
	local px, py = cx + vx * tau, cy + vy * tau                  -- where he would have to stand to stop the fall

	-- what stands: the middle of the planted feet, and how far the fall is past the line between them
	local n, mx, my, pts = 0, 0, 0, {}
	for q, f in pairs(bal.foot) do
		if f.planted and able[q] then
			-- a foot that the hip has left behind comes off the floor
			local hip, an = p[LEG[q][1]], p[LEG[q][3]]
			local d = sub(hip, an)
			if sqrt(dot(d, d)) > (f.l1 + f.l2) * 1.08 then f.planted = false
			else n, mx, my = n + 1, mx + f.x, my + f.y pts[#pts + 1] = f end
		end
	end
	local ox, oy, off = 0, 0, 0
	if n > 0 then
		mx, my = mx / n, my / n
		local ex, ey = pts[1].x, pts[1].y
		if n == 2 then
			local dx, dy = pts[2].x - ex, pts[2].y - ey
			local k = max(0, min(1, ((px - ex) * dx + (py - ey) * dy) / max(1e-6, dx * dx + dy * dy)))
			ex, ey = ex + dx * k, ey + dy * k
		end
		ox, oy, off = flat(px - ex, py - ey)

		-- the legs push him up and, from the foot under him, away: an upright pendulum, not a prop
		local H = bal.h0 * (0.5 + 0.5 * strong)                     -- the knees give as it fades
		local hold = strong ^ 0.7 * (n == 2 and 1 or 0.75)
		local vz = (p.pelvis[3] - w.pelvis[3]) / STEP
		local az = max(0, min(g * 1.4, g + 70 * (H - p.pelvis[3]) - 16 * vz)) * hold
		local lx, ly = (p.pelvis[1] - mx) / max(8, p.pelvis[3]), (p.pelvis[2] - my) / max(8, p.pelvis[3])
		local _, _, lean = flat(lx, ly)
		if lean > 0.5 then lx, ly = lx * 0.5 / lean, ly * 0.5 / lean end
		-- the ankles can only do so much; and the hit keeps him going the way it sent him
		local cap = 120 * strong
		local ax, ay = 45 * (mx - cx) - 9 * vx, 45 * (my - cy) - 9 * vy
		local _, _, want = flat(ax, ay)
		if want > cap then ax, ay = ax * cap / want, ay * cap / want end
		local bias = 20 + 28 * (1 - strong)
		ax, ay = ax + az * lx * 0.6 + self.dir[1] * bias, ay + az * ly * 0.6 + self.dir[2] * bias
		for _, name in ipairs(UPPER) do add(self, name, ax * STEP, ay * STEP, az * STEP) end
		-- the trunk held upright over the hips
		-- (tipped the way the hit sends him: he is losing it, not posing)
		local tip = 0.3 * (1.15 - strong)
		local tall = norm({fwd[1] * 0.1 + self.dir[1] * tip, fwd[2] * 0.1 + self.dir[2] * tip, 1})
		toward(self, "pelvis", "chest", tall, 0.035 * strong)
		toward(self, "chest", "neck", tall, 0.025 * strong)
		toward(self, "neck", "head", norm({fwd[1] * 0.3, fwd[2] * 0.3, 1}), 0.012 * strong)
	end

	-- a step toward the fall
	bal.cool = bal.cool - STEP
	if not bal.swing and bal.cool <= 0 and bal.steps < 3 and strong > 0.2 and able.L and able.R and (off > 3 or n < 2 or bal.steps == 0) then
		-- (the first one comes either way: the hit is answered with a foot before the weight has got there)
		local dx, dy = ox, oy
		if off < 3 then dx, dy = flat(self.dir[1], self.dir[2]) end
		local lat = dx * sx + dy * sy
		local q
		if n < 2 then q = not bal.foot.L.planted and "L" or "R"
		elseif math.abs(lat) > 0.75 then q = lat > 0 and "L" or "R"
		else           -- the foot that is left behind
			local a, b = p.anL, p.anR
			q = (a[1] - cx) * dx + (a[2] - cy) * dy < (b[1] - cx) * dx + (b[2] - cy) * dy and "L" or "R"
		end
		local f, other = bal.foot[q], bal.foot[q == "L" and "R" or "L"]
		local sign, hip = LEG[q][4], p[LEG[q][1]]
		local tx, ty = px + dx * 6 + sx * sign * 2.5, py + dy * 6 + sy * sign * 2.5
		if off < 3 then      -- a catching step: from where the foot is, the way he was sent
			tx, ty = p[LEG[q][3]][1] + dx * 9, p[LEG[q][3]][2] + dy * 9
		end
		local rx, ry, far = flat(tx - hip[1], ty - hip[2])
		local reach = (f.l1 + f.l2) * 0.68
		if far > reach then tx, ty = hip[1] + rx * reach, hip[2] + ry * reach end
		local wide = ((tx - other.x) * sx + (ty - other.y) * sy) * sign
		if wide < 4 then tx, ty = tx + sx * sign * (4 - wide), ty + sy * sign * (4 - wide) end
		local a = p[LEG[q][3]]
		local ux, uy = out(self.solids, tx, ty, a[1], a[2], 1.8)
		startStep(self, q, tx + ux, ty + uy)
	end
	local sw = bal.swing
	if sw then
		if not able[sw.q] then bal.swing = nil
		else
			sw.t = sw.t + STEP
			local k = min(1, sw.t / sw.dur)
			local e = k * k * (3 - 2 * k)
			local f = bal.foot[sw.q]
			local at = {sw.x0 + (sw.x - sw.x0) * e, sw.y0 + (sw.y - sw.y0) * e, f.z + sw.lift * math.sin(k * 3.14159)}
			-- no further than the leg is long
			local hip = p[LEG[sw.q][1]]
			local d = sub(at, hip)
			local l = sqrt(dot(d, d))
			if l > f.l1 + f.l2 then
				local c = (f.l1 + f.l2) / l
				at = {hip[1] + d[1] * c, hip[2] + d[2] * c, max(f.z, hip[3] + d[3] * c)}
			end
			sw.at = at
			if k >= 1 then
				f.x, f.y, f.planted = at[1], at[2], at[3] < f.z + 2
				bal.swing, bal.cool = nil, 0.05
			end
		end
	end
	for q, leg in pairs(LEG) do
		if able[q] then
			local f, hip, an = bal.foot[q], p[leg[1]], p[leg[3]]
			guide(self, leg[2], kneeAt(hip, an, f.l1, f.l2, fwd), 0.1 * strong)
		end
	end

	-- the arms: held out toward where he is going, to brace; quietly, and less as he fades
	local side2, fwd2, up2 = chestFrame(p)
	local dx, dy = ox, oy
	if off < 1 then dx, dy = flat(self.dir[1], self.dir[2]) end
	local back = -(dx * fx + dy * fy)
	local lat = dx * sx + dy * sy
	local _, _, speed = flat(vx, vy)
	local alarm = min(1, 0.35 + off / 8 + speed / 50)
	for q, leg in pairs(LEG) do
		if not lameArm(self, q) then
			local sign = leg[4]
			local o, f, u
			if back > 0.35 then o, f, u = 0.35, 0.7, -0.45                  -- going over backwards: the arms come forward
			elseif back < -0.35 then o, f, u = 0.25, 0.8, -0.5              -- on his face: hands out under it
			elseif sign * lat > 0 then o, f, u = 0.65, 0.35, -0.6           -- the side he falls to reaches down
			else o, f, u = 0.4, 0.35, -0.75 end
			local function dir(more)
				local g = f + more
				return norm({side2[1] * sign * o + fwd2[1] * g + up2[1] * u, side2[2] * sign * o + fwd2[2] * g + up2[2] * u,
					side2[3] * sign * o + fwd2[3] * g + up2[3] * u})
			end
			local k = 0.016 * strong * alarm
			toward(self, "sh" .. q, "el" .. q, dir(0), k)
			toward(self, "el" .. q, "wr" .. q, dir(0.35), k * 0.6)
		end
	end
	calmArms(self, 90)
end

-- planted and swinging feet are where the legs put them, whatever the sticks say
local function footing(self)
	local bal = self.bal
	local sw = bal.swing
	for q, f in pairs(bal.foot) do
		local name = LEG[q][3]
		local a, was = self.p[name], self.was[name]
		if sw and sw.q == q and sw.at then
			a[1], a[2], a[3] = sw.at[1], sw.at[2], sw.at[3]
		elseif f.planted and not lameLeg(self, q) then
			a[1], a[2], a[3] = f.x, f.y, f.z
			was[1], was[2], was[3] = f.x, f.y, f.z
		end
	end
end

local function step(self)
	local fastest = 0
	local style = self.style
	if self.age == 0 then rouse(self) end
	self.strong = 0
	if self.T > 0 and self.age < self.T then self.strong = 1 - self.age / self.T end
	if not self.bal then self.brace = max(0, self.brace - STEP / 0.15) end
	self.g = style.gravity - (style.lighter or 0) * self.strong * self.brace
	self.age = self.age + STEP
	calm(self)
	if self.braced and not self.pins and not self.blasted then calmArms(self, 180) end
	for name, p in pairs(self.p) do
		local was = self.was[name]
		local vx, vy, vz = (p[1] - was[1]) * DAMP, (p[2] - was[2]) * DAMP, (p[3] - was[3]) * DAMP
		was[1], was[2], was[3] = p[1], p[2], p[3]
		p[1], p[2], p[3] = p[1] + vx, p[2] + vy, p[3] + vz - self.g * STEP * STEP
	end
	muscles(self)
	if self.bal then balance(self) end
	local until_ = self.style.buckle
	if until_ and not self.braced then
		if self.time < (self.buckleFor or until_) and p_standing(self) and not self.thrown then buckle(self)
		elseif next(self.later) then              -- now the rest of the shot's push takes the upper body over
			for name, v in pairs(self.later) do
				local was = self.was[name]
				was[1], was[2] = was[1] - v[1] * STEP, was[2] - v[2] * STEP
			end
			self.later = {}
		end
	end
	for _ = 1, 6 do
		calmJoints(self)
		for _, s in ipairs(self.sticks) do hold(self, s[1], s[2], s[3], s[4]) end
		for _, s in ipairs(self.apart) do hold(self, s[1], s[2], s[3], 1, true) end
		for _, s in ipairs(self.folds) do hold(self, s[1], s[2], s[3], 1, true) end
		for name, p in pairs(self.p) do if p[3] < self.floor[name] then p[3] = self.floor[name] end end
		if not self.pins then lowLegs(self) end
		collide(self)
		if self.bal then footing(self) end
		if self.pins then
			for name, pin in pairs(self.pins) do
				local p, k = self.p[name], pin[4]
				p[1], p[2], p[3] = p[1] + (pin[1] - p[1]) * k, p[2] + (pin[2] - p[2]) * k, p[3] + (pin[3] - p[3]) * k
			end
		end
	end
	calmJoints(self)                              -- and once more, so the sticks do not have the last word
	if self.bal then footing(self) end
	for name, p in pairs(self.p) do
		local was = self.was[name]
		if p[3] <= self.floor[name] + 0.01 then      -- on the floor: it drags
			local drag = (name == "anL" or name == "anR") and self.style.grip or self.style.floor      -- soles catch
			was[1], was[2] = was[1] + (p[1] - was[1]) * drag, was[2] + (p[2] - was[2]) * drag
		end
		if self.time > 2.2 and self.age >= self.T then      -- what is still creeping comes to rest
			local k = min(0.25, (self.time - 2.2) * 0.2)
			was[1], was[2], was[3] = was[1] + (p[1] - was[1]) * k, was[2] + (p[2] - was[2]) * k, was[3] + (p[3] - was[3]) * k
		end
		local d = sub(p, was)
		fastest = max(fastest, dot(d, d))
	end
	self.time = self.time + STEP
	if self.pins then self.time, self.done = 0.6, false return end
	if self.time > 4 or (self.time > self.style.least and fastest < 0.0012 and not next(self.later) and not self.bal and self.age >= self.T) then
		self.done, self.bal = true, nil
	end
end

---------------------------------------------------------------------------------------------- being shot
-- What moves a body is the momentum that stays in it, given here in game pixels a second (knock.lua has the figures
-- per weapon): a pistol or a rifle round leaves very little (a jerk where it hits), a close load of buckshot or a
-- blast throws. How a standing man goes down without being thrown is one of a few ways, picked by where he is hit.
local CARRY = {head = 1.05, neck = 1.05, chest = 1.1, shL = 1.05, shR = 1.05, elL = 0.9, elR = 0.9, wrL = 0.8, wrR = 0.8,
	pelvis = 0.95, hipL = 0.9, hipR = 0.9, knL = 0.55, knR = 0.55, anL = 0.25, anR = 0.25}
local TRUNK = {head = 1, neck = 1, chest = 1, shL = 1, shR = 1, elL = 0.8, elR = 0.8, wrL = 0.7, wrR = 0.7, pelvis = 0.7, hipL = 0.6, hipR = 0.6}
local THROWN = 40      -- from this momentum on the legs do not fold first: the body leaves its feet

local function releaseLegs(self)
	self.thrown = true
	for name, v in pairs(self.later) do add(self, name, v[1], v[2]) end
	self.later = {}
end
local function wake(self)
	disturb(self)                                 -- what lies on it shifts with it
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
	if total >= THROWN then self.blown = true end             -- no balance survives a load like that
	if not down and total >= THROWN then releaseLegs(self) end
	local share = m / total
	for name, p in pairs(self.p) do
		local near = math.exp(-((p[1] - x) ^ 2 + (p[2] - y) ^ 2) / 128)
		local speed, up
		if down then            -- lying there: the part that is hit jerks up and along, the rest follows a little.
			-- The floor holds a lying body, so it has to leave it for a moment to move at all
			if total >= THROWN or total > m then      -- a load: its pellets together stay under one cap
				local function both(t) return min(t * 0.85, 90), min(t * 0.5, 52) end
				local s1, u1 = both(total)
				local s0, u0 = both(total - m)
				speed, up = (s1 - s0) * (0.4 + 0.6 * near), (u1 - u0) * (0.35 + 0.65 * near)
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
	self.blown = true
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
-- passed, + = to his left), vx, vy (how he was moving), zone, way (both picked here unless given), headshot (the game's
-- own word on it: true = the head, false = not the head, nil = it does not say)}. Returns zone, way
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
	if o.headshot then zone = "head" elseif o.headshot == false and zone == "head" then zone = "chest" end
	if o.knife then self.T = 1.2 + 0.2 * random() end          -- a knife: it takes him a while
	if zone == "head" then self.T = 0.1 end                    -- the lights go out
	if l > 1e-6 then self.dir = {dx, dy} end
	if zone == "legs" then self.hurt = offset > 0 and "L" or "R" end      -- that leg holds nothing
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
	local braced = self.T > 0.15 and way ~= "thrown"
	if way == "thrown" then
		self.blown = true
		local side = self.p.chest
		R.impulse(self, side[1] - dx * 3, side[2] - dy * 3, dx, dy, m * (0.9 + 0.2 * random()))
	elseif way == "step" then
		local k = braced and 0.75 or 1                -- the legs that hold him also carry this further
		trunk(dx * 30 * vary * k, dy * 30 * vary * k)
		self.stepping = {q = foot, x = dx * 7 * vary, y = dy * 7 * vary, over = 0.22}
		self.buckleFor = 0.42
	elseif way == "stumble" then
		local k = braced and 0.6 or 1
		trunk(dx * 52 * vary * k, dy * 52 * vary * k)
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
		if braced then trunk(dx * 24 * vary, dy * 24 * vary) end      -- still on his feet: the round sends him back
		if zone == "head" then add(self, "head", dx * 40, dy * 40) end
	end
	if way ~= "thrown" and m > 0 then                      -- the jerk where the round goes in
		local at = zone == "head" and "head" or zone == "legs" and "knL" or "chest"
		if zone == "shoulder" then at = offset > 0 and "shL" or "shR" end
		add(self, at, dx * m * 4.5, dy * m * 4.5)
	end
	wake(self)
	return zone, way
end

-- legs do not whip: each part of them may only move so fast against the hips, and hardly upward
local LEGS = {knL = 1, knR = 1, anL = 1, anR = 1}
local function calmLegs(self)
	local pw, pp = self.was.pelvis, self.p.pelvis
	local hard = self.blasted and self.time - self.blasted < 0.35
	local most, rise = (hard and 260 or self.braced and 100 or 150) * STEP, (hard and 110 or self.braced and 30 or 55) * STEP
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

calm = calmLegs
---------------------------------------------------------------------------------------------- corpse on corpse
-- A settled body (or an older one still falling) is a support: balls at its joints and along its trunk and thighs.
-- Once per update a moving body raises the floor under each of its points to the top of what lies there.
local clock = (love and love.timer and love.timer.getTime) or os.clock
local window, spent = 0, 0
local BUDGET, REACH, NEAR = 0.002, 60, 8       -- seconds per 1/60 s, px between middles, bodies looked at
local MIDS = {{"pelvis", "chest"}, {"chest", "neck"}, {"hipL", "knL"}, {"hipR", "knR"}}

local function balls(o)
	if o.cache then return o.cache end
	local c, x, y, n = {}, 0, 0, 0
	local function ball(px, py, pz, r) c[n + 1], c[n + 2], c[n + 3], c[n + 4], n = px, py, pz, r, n + 4 end
	for name, p in pairs(o.p) do ball(p[1], p[2], p[3], RADIUS[name] or 1.3) end
	for _, m in ipairs(MIDS) do
		local a, b = o.p[m[1]], o.p[m[2]]
		ball((a[1] + b[1]) / 2, (a[2] + b[2]) / 2, (a[3] + b[3]) / 2, 2.8)
	end
	c.x, c.y = (o.p.pelvis[1] + o.p.chest[1]) / 2, (o.p.pelvis[2] + o.p.chest[2]) / 2
	if o.done then o.cache = c end
	return c
end

local function support(self)
	if self.bal then
		for name in pairs(self.p) do self.floor[name] = self.base[name] end
		self.rests = nil
		return
	end
	local t = clock()
	if t - window > 1 / 60 then window, spent = t, 0 end
	if spent > BUDGET then return end                 -- over budget: last frame's floor stays
	local x, y = (self.p.pelvis[1] + self.p.chest[1]) / 2, (self.p.pelvis[2] + self.p.chest[2]) / 2
	local near, dist = {}, {}
	for o in pairs(bodies) do
		if o ~= self and not o.pins and not o.bal and (o.done or o.id < self.id) then
			local q = o.p.pelvis
			local d = (q[1] - x) ^ 2 + (q[2] - y) ^ 2
			if d < REACH * REACH then near[#near + 1], dist[o] = o, d end
		end
	end
	table.sort(near, function(a, b) return dist[a] < dist[b] end)
	local rests = {}
	for name, p in pairs(self.p) do
		local r, px, py, pz = RADIUS[name] or 1.3, p[1], p[2], p[3]
		local top = self.base[name]
		for i = 1, min(#near, NEAR) do
			local c = balls(near[i])
			for k = 1, #c, 4 do
				local dx, dy, rr = px - c[k], py - c[k + 1], (r + c[k + 3]) * 0.75      -- bodies sag into each other
				local d = dx * dx + dy * dy
				if d < rr * rr and pz > c[k + 2] - 4 then
					local h = c[k + 2] + sqrt(rr * rr - d)
					if h > top then top, rests[near[i]] = h, true end
				end
			end
		end
		self.floor[name] = max(self.base[name], min(top, pz + 2))
	end
	self.rests = rests
	spent = spent + clock() - t
end

-- what lay on this body wakes and falls again, and what lay on that, up the pile
function disturb(self)
	self.cache = nil
	for o in pairs(bodies) do
		if o.rests and o.rests[self] then
			o.rests, o.cache = nil, nil
			if o.done then o.time, o.left, o.done = 0.5, 0, false end
			disturb(o)
		end
	end
end
function R.remove(self) bodies[self] = nil disturb(self) end
-- no strength left, or none to begin with: the plain sack
function R.limp(self) self.T, self.bal = 0, nil end
-- a knocked-out man who is then killed loses what tone he had
function R.slacken(self)
	if self.style == STYLES.dead then return false end
	self.style, self.T, self.later = STYLES.dead, 0, {}
	self.age = STEP
	self.limit, self.soft = self.style.limit, self.style.soft
	if self.done then self.time, self.left = 0.5, 0 end
	self.done = false
	return true
end

function R.update(self, dt)
	self.left = self.left + min(dt, 0.05)
	if not self.done then
		self.cache = nil
		if not self.pins and self.left >= STEP then support(self) end
	end
	while self.left >= STEP and not self.done do
		step(self)
		self.left = self.left - STEP
	end
end

-- a matrix per bone: the starting pose, each bone carried along and turned by what its points have done
function R.matrices(self)
	local skel, index, pose = self.skel, self.index, self.pose
	local turned, moved, out = {}, {}, {}
	local function at(name, start) return (start and self.start or self.p)[name] end
	local function between(a, b, start) return sub(at(b, start), at(a, start)) end
	local function place(bone, rot, parent, origin)
		local i = index[bone]
		local h0 = apply(pose[i], skel.heads[i])
		local h
		if parent then
			local j = index[parent]
			local ph0 = apply(pose[j], skel.heads[j])
			local d = turn(turned[j], sub(h0, ph0))
			h = {moved[j][1] + d[1], moved[j][2] + d[2], moved[j][3] + d[3]}
		else
			h = origin
		end
		turned[i], moved[i] = rot, h
		local m, t = pose[i], turn(rot, h0)
		local o = {0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1}
		for r = 0, 2 do
			for c = 0, 3 do o[r * 4 + c + 1] = rot[r * 3 + 1] * m[c + 1] + rot[r * 3 + 2] * m[4 + c + 1] + rot[r * 3 + 3] * m[8 + c + 1] end
			o[r * 4 + 4] = o[r * 4 + 4] + h[r + 1] - t[r + 1]
		end
		out[i] = o
	end
	local function square(up0, up1, side0, side1)
		return mul3(frameOf(between(up0, up1), between(side0, side1)), transpose(frameOf(between(up0, up1, true), between(side0, side1, true))))
	end
	local function swing(bone, parent, a, b)
		local carried = turned[index[parent]]
		local rot = a and mul3(arc(norm(turn(carried, between(a, b, true))), norm(between(a, b))), carried) or carried
		place(bone, rot, parent)
	end
	local hips = square("pelvis", "chest", "hipR", "hipL")
	local h0 = apply(pose[index.Hips], skel.heads[index.Hips])
	local d = turn(hips, sub(h0, at("pelvis", true)))
	place("Hips", hips, nil, {self.p.pelvis[1] + d[1], self.p.pelvis[2] + d[2], self.p.pelvis[3] + d[3]})
	place("Spine", square("pelvis", "chest", "shR", "shL"), "Hips")
	place("Chest", square("chest", "neck", "shR", "shL"), "Spine")
	swing("Neck", "Chest", "neck", "head")
	swing("Head", "Neck")
	local up = norm(between("chest", "neck"))
	local left = between("shR", "shL")
	local along = dot(left, up)
	left = norm({left[1] - up[1] * along, left[2] - up[2] * along, left[3] - up[3] * along})
	local forward = cross(left, up)
	for _, q in ipairs({"L", "R"}) do
		swing("Clavicle." .. q, "Chest", "neck", "sh" .. q)
		local arm = norm(between("sh" .. q, "el" .. q))
		local raised = math.acos(math.max(-1, math.min(1, -dot(arm, up))))     -- 0 = hanging, pi = straight overhead
		local t = math.max(0, math.min(1, (raised - 0.6) / 2.0))
		local much = skel.shrug or 1
		local lift, reach = much * SHRUG_UP * t * t * (3 - 2 * t), much * SHRUG_FWD * math.max(0, dot(arm, forward))
		if lift > 0 or reach > 0 then
			local bone = index["Clavicle." .. q]
			local d = norm(between("neck", "sh" .. q))
			local to = norm({d[1] + up[1] * lift + forward[1] * reach, d[2] + up[2] * lift + forward[2] * reach, d[3] + up[3] * lift + forward[3] * reach})
			place("Clavicle." .. q, mul3(arc(d, to), turned[bone]), "Chest")
		end
		swing("UpperArm." .. q, "Clavicle." .. q, "sh" .. q, "el" .. q)
		swing("ForeArm." .. q, "UpperArm." .. q, "el" .. q, "wr" .. q)
		swing("Hand." .. q, "ForeArm." .. q)
		swing("UpperLeg." .. q, "Hips", "hip" .. q, "kn" .. q)
		swing("LowerLeg." .. q, "UpperLeg." .. q, "kn" .. q, "an" .. q)
		swing("Foot." .. q, "LowerLeg." .. q)
	end
	-- an open shirt (only skeletons that have the two flap bones): its sides slide outward as far as the chest faces up
	if index["Flap.L"] then
		local o = out[index.Chest]
		local lie = math.max(0, -o[10])                               -- how much the chest's front points at the sky
		for q, side in pairs({L = 1, R = -1}) do
			place("Flap." .. q, turned[index.Chest], "Chest")
			local i, dx, dy = index["Flap." .. q], side * (skel.roll or 0) * lie, 0.4 * (skel.roll or 0) * lie
			out[i][4] = out[i][4] + o[1] * dx + o[2] * dy
			out[i][8] = out[i][8] + o[5] * dx + o[6] * dy
			out[i][12] = out[i][12] + o[9] * dx + o[10] * dy
		end
	end
	return out
end

-- move the whole ragdoll into another frame: p' = r p + t (r: 3x3 row major, a proper turn)
function R.reframe(self, r, t)
	disturb(self)
	local function point(p) local q = turn(r, p) return {q[1] + t[1], q[2] + t[2], q[3] + t[3]} end
	for _, set in ipairs({self.p, self.was, self.start}) do
		for name, p in pairs(set) do set[name] = point(p) end
	end
	local pose = {}
	for i, m in ipairs(self.pose) do
		local o = {0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1}
		for row = 0, 2 do
			for c = 0, 3 do o[row * 4 + c + 1] = r[row * 3 + 1] * m[c + 1] + r[row * 3 + 2] * m[4 + c + 1] + r[row * 3 + 3] * m[8 + c + 1] end
			o[row * 4 + 4] = o[row * 4 + 4] + t[row + 1]
		end
		pose[i] = o
	end
	self.pose = pose
	for _, h in pairs(self.hinge) do h.t, h.b = turn(r, h.t), turn(r, h.b) end
	local d = turn(r, {self.dir[1], self.dir[2], 0})
	self.dir = {d[1], d[2]}
	local bal = self.bal
	if bal then
		for _, f in pairs(bal.foot) do local q = point({f.x, f.y, f.z}) f.x, f.y, f.z = q[1], q[2], q[3] end
		local sw = bal.swing
		if sw then
			local a, b = point({sw.x0, sw.y0, 0}), point({sw.x, sw.y, 0})
			sw.x0, sw.y0, sw.x, sw.y, sw.at = a[1], a[2], b[1], b[2], nil
		end
	end
end
-- walls and furniture as they are now (in the ragdoll's frame)
function R.setSolids(self, around) self.solids = prepare(around) end
-- held: points = {name = {x, y, z, how hard}}; nil lets go, and it falls from where it hangs
function R.pin(self, pins)
	if pins then self.T, self.bal, self.brace = 0, nil, 0 end
	if pins and not self.pins then disturb(self) end
	if self.pins and not pins then self.time, self.later, self.left = 0.5, {}, 0 end
	self.pins = pins
	if pins then self.done, self.later = false, {} end
end

-- the middle of the body on the ground, and how high it still is
function R.middle(self)
	local x0, x1, y0, y1, z = 1e9, -1e9, 1e9, -1e9, 0
	local n = 0
	for _, p in pairs(self.p) do
		x0, x1, y0, y1 = min(x0, p[1]), max(x1, p[1]), min(y0, p[2]), max(y1, p[2])
		z, n = z + p[3], n + 1
	end
	return (x0 + x1) / 2, (y0 + y1) / 2, z / n, max(x1 - x0, y1 - y0)
end

return R
