-- Recoil of a body still on its feet: what a hit does to him in the drawing. The part that is hit is knocked along the
-- shot, turns the trunk about the hips when it is off the middle, and springs back; hits add up. No game calls, and it
-- never moves his feet: the game still owns where he stands and what he does.
-- Space: the model's (x, y on the floor, z up). Matrices as the renderer's: row major, 16 numbers, one per bone.
local F = {}
local sin, cos, sqrt, max, min, abs = math.sin, math.cos, math.sqrt, math.max, math.min, math.abs
-- {stiffness (1/s2), damping (1/s), most (radians or px)}
F.SPRING = {lean = {210, 13, 0.62}, twist = {190, 12, 0.85}, head = {330, 15, 0.8}, arm = {130, 9, 1.35}, leg = {240, 15, 0.7}, slip = {260, 17, 2.6}}
local LIMB = {armL = {"UpperArm.L", "ForeArm.L", "Hand.L"}, armR = {"UpperArm.R", "ForeArm.R", "Hand.R"}}
local LEG = {legL = {"UpperLeg.L", "LowerLeg.L", "Foot.L"}, legR = {"UpperLeg.R", "LowerLeg.R", "Foot.R"}}
local TRUNK = {"Spine", "Chest", "Clavicle.L", "Clavicle.R", "Flap.L", "Flap.R", "Neck", "Head", "UpperArm.L", "ForeArm.L", "Hand.L", "UpperArm.R", "ForeArm.R", "Hand.R"}

function F.new() return {s = {}, live = false} end
local function spring(st, key, kind, axis)
	local q = st.s[key]
	if not q then q = {kind = kind, x = 0, y = 0, vx = 0, vy = 0} st.s[key] = q end
	return q
end
-- part = "head" | "torso" | "armL" | "armR" | "legL" | "legR"; (dx, dy) = unit way of the shot in the model; side = how far
-- (px) the hit is off his middle along the model's x, fore = along y; m = the momentum that stays in him (knock.lua's px/s)
function F.hit(st, part, dx, dy, side, fore, m)
	st.live = true
	local k = min(1, m / 70) ^ 0.62                       -- a pistol 6 -> 0.22, a rifle 14 -> 0.37, a close load -> 1
	local function kick(key, kind, x, y) local q = spring(st, key, kind) q.vx, q.vy = q.vx + x, q.vy + y end
	local trunk = (part == "torso" and 1 or part == "head" and 0.45 or part:match("^arm") and 0.6 or 0.35) * k
	kick("lean", "lean", dx * 12 * trunk, dy * 12 * trunk)
	kick("slip", "slip", dx * 62 * trunk, dy * 62 * trunk)
	kick("twist", "twist", (side * dy - fore * dx) * 2.6 * trunk * (part:match("^arm") and 1.5 or 1), 0)
	kick("head", "head", dx * (part == "head" and 24 or -7) * k, dy * (part == "head" and 24 or -7) * k)
	if LIMB[part] then kick(part, "arm", dx * 25 * k, dy * 25 * k) end
	if LEG[part] then kick(part, "leg", dx * 14 * k, dy * 14 * k) kick("lean", "lean", -dx * 5 * k, -dy * 5 * k) end
end
local function step(q, dt)
	local s = F.SPRING[q.kind]
	q.vx, q.vy = q.vx - (q.x * s[1] + q.vx * s[2]) * dt, q.vy - (q.y * s[1] + q.vy * s[2]) * dt
	q.x, q.y = q.x + q.vx * dt, q.y + q.vy * dt
	local l = sqrt(q.x * q.x + q.y * q.y)
	if l > s[3] then q.x, q.y, q.vx, q.vy = q.x / l * s[3], q.y / l * s[3], q.vx * 0.5, q.vy * 0.5 end
	return abs(q.x) + abs(q.y) > 0.004 or abs(q.vx) + abs(q.vy) > 0.05
end
-- turn the listed matrices by the 3x3 r about the point c, then shift
local function turn(m, r, c, sx, sy)
	local a1, a2, a3, a4, a5, a6, a7, a8, a9, a10, a11, a12 = m[1], m[2], m[3], m[4] - c[1], m[5], m[6], m[7], m[8] - c[2], m[9], m[10], m[11], m[12] - c[3]
	m[1], m[2], m[3], m[4] = r[1] * a1 + r[2] * a5 + r[3] * a9, r[1] * a2 + r[2] * a6 + r[3] * a10, r[1] * a3 + r[2] * a7 + r[3] * a11, r[1] * a4 + r[2] * a8 + r[3] * a12 + c[1] + sx
	m[5], m[6], m[7], m[8] = r[4] * a1 + r[5] * a5 + r[6] * a9, r[4] * a2 + r[5] * a6 + r[6] * a10, r[4] * a3 + r[5] * a7 + r[6] * a11, r[4] * a4 + r[5] * a8 + r[6] * a12 + c[2] + sy
	m[9], m[10], m[11], m[12] = r[7] * a1 + r[8] * a5 + r[9] * a9, r[7] * a2 + r[8] * a6 + r[9] * a10, r[7] * a3 + r[8] * a7 + r[9] * a11, r[7] * a4 + r[8] * a8 + r[9] * a12 + c[3]
end
-- tipping toward (x, y) by its length (radians), after a turn `yaw` about the upright axis
local function tip(x, y, yaw)
	local a = sqrt(x * x + y * y)
	local c, s = cos(yaw), sin(yaw)
	if a < 1e-6 then return {c, -s, 0, s, c, 0, 0, 0, 1} end
	local ux, uy, ca, sa = -y / a, x / a, cos(a), sin(a)          -- the axis: square to the way it tips, on the floor
	local r = {ca + ux * ux * (1 - ca), ux * uy * (1 - ca), uy * sa, ux * uy * (1 - ca), ca + uy * uy * (1 - ca), -ux * sa, -uy * sa, ux * sa, ca}
	return {r[1] * c + r[2] * s, -r[1] * s + r[2] * c, r[3], r[4] * c + r[5] * s, -r[4] * s + r[5] * c, r[6], r[7] * c + r[8] * s, -r[7] * s + r[8] * c, r[9]}
end
F.tip = tip
-- move the springs on and turn the posed matrices m (changed in place). meta = the skeleton at rest, also = more matrix
-- numbers that go with the trunk (the gun in his hands). Returns true while anything still moves
function F.apply(st, m, meta, index, dt, also)
	if not st.live then return false end
	dt = min(dt, 0.1)
	local n = math.max(1, math.ceil(dt / 0.008))
	local moving = false
	for _ = 1, n do moving = false for _, q in pairs(st.s) do if step(q, dt / n) then moving = true end end end
	if not moving then st.live = false st.s = {} return false end
	local h = meta.heads
	local function joint(name)
		local i = index[name]
		local a, p = m[i], h[i]
		return {a[1] * p[1] + a[2] * p[2] + a[3] * p[3] + a[4], a[5] * p[1] + a[6] * p[2] + a[7] * p[3] + a[8], a[9] * p[1] + a[10] * p[2] + a[11] * p[3] + a[12]}
	end
	local s = st.s
	local lean, twist, slip = s.lean, s.twist, s.slip
	if lean then
		local r, c = tip(lean.x, lean.y, twist and twist.x or 0), joint("Spine")
		for _, name in ipairs(TRUNK) do local i = index[name] if i then turn(m[i], r, c, slip.x, slip.y) end end
		for _, i in ipairs(also or {}) do if m[i] then turn(m[i], r, c, slip.x, slip.y) end end
	end
	if s.head then
		local r, c = tip(s.head.x, s.head.y, 0), joint("Neck")
		turn(m[index.Neck], r, c, 0, 0) turn(m[index.Head], r, c, 0, 0)
	end
	for _, set in ipairs({LIMB, LEG}) do
		for part, bones in pairs(set) do
			local q = s[part]
			if q then
				local r, c = tip(-q.x, -q.y, 0), joint(bones[1])          -- it hangs down: its end goes along the shot
				for _, name in ipairs(bones) do turn(m[index[name]], r, c, 0, 0) end
				if part == "armR" then for _, i in ipairs(also or {}) do if m[i] then turn(m[i], r, c, 0, 0) end end end      -- what that hand holds
			end
		end
	end
	return true
end
return F
