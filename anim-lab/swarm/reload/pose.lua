-- Poses as one global turn per bone (from rest) and where the hips are. Model space: x = the character's left,
-- it faces -y, z is up, units are game pixels. Turns are row-major 3x3 tables.
local M = {}
local sqrt, sin, cos, acos, max, min, abs = math.sqrt, math.sin, math.cos, math.acos, math.max, math.min, math.abs

local function add(a, b) return {a[1] + b[1], a[2] + b[2], a[3] + b[3]} end
local function sub(a, b) return {a[1] - b[1], a[2] - b[2], a[3] - b[3]} end
local function scale(a, k) return {a[1] * k, a[2] * k, a[3] * k} end
local function dot(a, b) return a[1] * b[1] + a[2] * b[2] + a[3] * b[3] end
local function cross(a, b) return {a[2] * b[3] - a[3] * b[2], a[3] * b[1] - a[1] * b[3], a[1] * b[2] - a[2] * b[1]} end
local function len(a) return sqrt(dot(a, a)) end
local function norm(a) local l = len(a) if l < 1e-9 then return {0, 0, 1} end return {a[1] / l, a[2] / l, a[3] / l} end
local function lerp(a, b, k) return {a[1] + (b[1] - a[1]) * k, a[2] + (b[2] - a[2]) * k, a[3] + (b[3] - a[3]) * k} end
local function turn(r, v)
	return {r[1] * v[1] + r[2] * v[2] + r[3] * v[3], r[4] * v[1] + r[5] * v[2] + r[6] * v[3], r[7] * v[1] + r[8] * v[2] + r[9] * v[3]}
end
local function mul(a, b)
	local o = {}
	for i = 0, 2 do for j = 1, 3 do o[i * 3 + j] = a[i * 3 + 1] * b[j] + a[i * 3 + 2] * b[3 + j] + a[i * 3 + 3] * b[6 + j] end end
	return o
end
local ID = {1, 0, 0, 0, 1, 0, 0, 0, 1}
local function axis(u, a)            -- turn by a radians about the unit vector u
	local c, s, t = cos(a), sin(a), 1 - cos(a)
	local x, y, z = u[1], u[2], u[3]
	return {t * x * x + c, t * x * y - s * z, t * x * z + s * y, t * x * y + s * z, t * y * y + c, t * y * z - s * x,
		t * x * z - s * y, t * y * z + s * x, t * z * z + c}
end
local function arc(a, b)             -- the smallest turn taking direction a to direction b
	a, b = norm(a), norm(b)
	local v, c = cross(a, b), dot(a, b)
	if c > 0.999999 then return ID end
	if c < -0.999 then return axis(norm(cross(a, abs(a[1]) < 0.9 and {1, 0, 0} or {0, 1, 0})), math.pi) end
	return axis(norm(v), acos(max(-1, min(1, c))))
end
-- quaternions {w, x, y, z}, only for mixing
local function quat(m)
	local t = m[1] + m[5] + m[9]
	if t > 0 then
		local s = sqrt(t + 1) * 2
		return {s / 4, (m[8] - m[6]) / s, (m[3] - m[7]) / s, (m[4] - m[2]) / s}
	elseif m[1] > m[5] and m[1] > m[9] then
		local s = sqrt(1 + m[1] - m[5] - m[9]) * 2
		return {(m[8] - m[6]) / s, s / 4, (m[2] + m[4]) / s, (m[3] + m[7]) / s}
	elseif m[5] > m[9] then
		local s = sqrt(1 + m[5] - m[1] - m[9]) * 2
		return {(m[3] - m[7]) / s, (m[2] + m[4]) / s, s / 4, (m[6] + m[8]) / s}
	end
	local s = sqrt(1 + m[9] - m[1] - m[5]) * 2
	return {(m[4] - m[2]) / s, (m[3] + m[7]) / s, (m[6] + m[8]) / s, s / 4}
end
local function mix3(a, b, k)         -- from turn a to turn b by k
	if k <= 0 then return a elseif k >= 1 then return b end
	local p, q = quat(a), quat(b)
	local d = p[1] * q[1] + p[2] * q[2] + p[3] * q[3] + p[4] * q[4]
	local s = d < 0 and -1 or 1
	local w, x, y, z = p[1] + (q[1] * s - p[1]) * k, p[2] + (q[2] * s - p[2]) * k, p[3] + (q[3] * s - p[3]) * k, p[4] + (q[4] * s - p[4]) * k
	local n = sqrt(w * w + x * x + y * y + z * z)
	w, x, y, z = w / n, x / n, y / n, z / n
	return {1 - 2 * (y * y + z * z), 2 * (x * y - w * z), 2 * (x * z + w * y), 2 * (x * y + w * z), 1 - 2 * (x * x + z * z), 2 * (y * z - w * x),
		2 * (x * z - w * y), 2 * (y * z + w * x), 1 - 2 * (x * x + y * y)}
end

local PARENT = {Spine = "Hips", Chest = "Spine", Neck = "Chest", Head = "Neck"}
for _, q in ipairs({"L", "R"}) do
	PARENT["Clavicle." .. q], PARENT["UpperArm." .. q], PARENT["ForeArm." .. q], PARENT["Hand." .. q] = "Chest", "Clavicle." .. q, "UpperArm." .. q, "ForeArm." .. q
	PARENT["UpperLeg." .. q], PARENT["LowerLeg." .. q], PARENT["Foot." .. q], PARENT["Flap." .. q] = "Hips", "UpperLeg." .. q, "LowerLeg." .. q, "Chest"
end

-- names and heads at rest, parents come first in both of the game's skeletons
function M.skeleton(names, heads)
	local S = {names = names, heads = heads, i = {}, parent = {}, under = {}, n = #names}
	for b, name in ipairs(names) do S.i[name] = b end
	for b, name in ipairs(names) do S.parent[b] = PARENT[name] and S.i[PARENT[name]] end
	for b = 1, S.n do
		S.under[b] = {b}
		for c = b + 1, S.n do
			local a = c
			while a and a ~= b do a = S.parent[a] end
			if a == b then S.under[b][#S.under[b] + 1] = c end
		end
	end
	return S
end
function M.rest(S)
	local P = {r = {}, t = {S.heads[1][1], S.heads[1][2], S.heads[1][3]}}
	for b = 1, S.n do P.r[b] = ID end
	return P
end
function M.fromMatrices(S, ms)       -- one frame of a clip file
	local P = {r = {}}
	for b = 1, S.n do
		local m = ms[b]
		P.r[b] = {m[1], m[2], m[3], m[5], m[6], m[7], m[9], m[10], m[11]}
	end
	local m, h = ms[1], S.heads[1]
	P.t = {m[1] * h[1] + m[2] * h[2] + m[3] * h[3] + m[4], m[5] * h[1] + m[6] * h[2] + m[7] * h[3] + m[8], m[9] * h[1] + m[10] * h[2] + m[11] * h[3] + m[12]}
	return P
end
function M.copy(P)
	local o = {r = {}, t = {P.t[1], P.t[2], P.t[3]}}
	for b, r in pairs(P.r) do o.r[b] = r end
	if P.gun then o.gun = {r = P.gun.r, p = P.gun.p, name = P.gun.name} end
	if P.prop then o.prop = {r = P.prop.r, p = P.prop.p, name = P.prop.name} end
	return o
end
-- where each bone starts
function M.fk(S, P)
	local at = {P.t}
	for b = 2, S.n do
		local p = S.parent[b]
		local h, ph = S.heads[b], S.heads[p]
		at[b] = add(at[p], turn(P.r[p], {h[1] - ph[1], h[2] - ph[2], h[3] - ph[3]}))
	end
	return at
end
function M.matrices(S, P, out)
	local at = M.fk(S, P)
	out = out or {}
	for b = 1, S.n do
		local r, h, a = P.r[b], S.heads[b], at[b]
		out[b] = {r[1], r[2], r[3], a[1] - (r[1] * h[1] + r[2] * h[2] + r[3] * h[3]),
			r[4], r[5], r[6], a[2] - (r[4] * h[1] + r[5] * h[2] + r[6] * h[3]),
			r[7], r[8], r[9], a[3] - (r[7] * h[1] + r[8] * h[2] + r[9] * h[3]), 0, 0, 0, 1}
	end
	return out, at
end
-- turn a bone and all that hangs from it, about its own start
function M.turnBone(S, P, name, rot)
	local b = type(name) == "number" and name or S.i[name]
	if not b then return end
	for _, c in ipairs(S.under[b]) do P.r[c] = mul(rot, P.r[c]) end
end
function M.pitch(S, P, name, a) M.turnBone(S, P, name, axis({1, 0, 0}, a)) end      -- + = forward
function M.yaw(S, P, name, a) M.turnBone(S, P, name, axis({0, 0, 1}, a)) end        -- + = to the character's left
function M.roll(S, P, name, a) M.turnBone(S, P, name, axis({0, 1, 0}, a)) end       -- + = top toward the left
-- turn the whole body about a point
function M.turnAll(S, P, rot, pivot)
	for b = 1, S.n do P.r[b] = mul(rot, P.r[b]) end
	P.t = add(pivot, turn(rot, sub(P.t, pivot)))
end
-- the direction a bone points at rest: toward the next joint; hands and feet keep their parent's line / forward
local NEXT = {["UpperArm"] = "ForeArm", ["ForeArm"] = "Hand", ["UpperLeg"] = "LowerLeg", ["LowerLeg"] = "Foot"}
local function restDir(S, b)
	local name = S.names[b]
	local base, q = name:match("^(%a+)%.([LR])$")
	if base and NEXT[base] then return sub(S.heads[S.i[NEXT[base] .. "." .. q]], S.heads[b]) end
	if base == "Hand" then return sub(S.heads[b], S.heads[S.i["ForeArm." .. q]]) end
	if base == "Foot" then return {0, -1, -0.3} end
	return {0, 0, 1}
end
function M.dir(S, P, name) local b = S.i[name] return norm(turn(P.r[b], restDir(S, b))) end
function M.aim(S, P, name, want, w)
	local b = S.i[name]
	local rot = arc(turn(P.r[b], restDir(S, b)), want)
	if w and w < 1 then rot = mix3(ID, rot, w) end
	M.turnBone(S, P, b, rot)
end
-- a frame from a bone's line and the side its joint bends to (columns: line, side, the third)
local function frame(line, side)
	local x = norm(line)
	local y = sub(side, scale(x, dot(side, x)))
	if len(y) < 1e-4 then y = sub({1, 0, 0}, scale(x, x[1])) end
	y = norm(y)
	local z = cross(x, y)
	return {x[1], y[1], z[1], x[2], y[2], z[2], x[3], y[3], z[3]}
end
local function transpose(m) return {m[1], m[4], m[7], m[2], m[5], m[8], m[3], m[6], m[9]} end
-- turn bone b (and what hangs from it) so its rest line `rest` points along `line` with the joint's side kept:
-- no twist is left over from whatever the clip had, so elbows and knees cannot wring or flip
local function setBone(S, P, b, rest, restSide, line, side, w)
	local want = mul(frame(line, side), transpose(frame(rest, restSide)))
	if w and w < 1 then want = mix3(P.r[b], want, w) end
	M.turnBone(S, P, b, mul(want, transpose(P.r[b])))
end
-- two-bone IK: bend the limb so its end comes to `target`, elbow or knee toward `pole`. w = how much (0..1).
-- returns how far short it falls
-- joint limits of an elbow, in the chest's own axes: not swung out past the shoulder, not raised like a wing, not
-- across the chest. Where the pole would put it there, the elbow is turned about the shoulder-to-hand line toward
-- under the body, only as far as needed (so it moves without jumps). Not applied lying down
local function tuck(S, P, side, s, u, a, h, l1, v, to)
	local chest = S.i.Chest
	local r = P.r[chest]
	local left, back, up = turn(r, {1, 0, 0}), turn(r, {0, 1, 0}), turn(r, {0, 0, 1})
	if up[3] < 0.6 or h < 0.05 then return v end
	local along = scale(u, a)
	local outMax = max(0.45 * l1, dot(along, left) * side + 0.15 * l1)
	local inMin = min(-0.6 * l1, dot(along, left) * side - 0.15 * l1)
	local riseMax = max(0, dot(to, up)) + 0.2 * l1
	local function ok(d)
		local e = add(along, scale(d, h))
		local out = dot(e, left) * side
		return out <= outMax and out >= inMin and dot(e, up) <= riseMax
	end
	if ok(v) then return v end
	local want = add(add(scale(up, -1), scale(back, 0.25)), scale(left, 0.2 * side))
	want = sub(want, scale(u, dot(want, u)))
	if len(want) < 1e-3 then return v end
	want = norm(want)
	local lo, hi = 0, 1
	for _ = 1, 9 do
		local k = (lo + hi) / 2
		if ok(norm(lerp(v, want, k))) then hi = k else lo = k end
	end
	-- fades out as he bows over, so the elbow never snaps when the limit stops applying
	return norm(lerp(v, want, hi * min(1, (up[3] - 0.6) / 0.25)))
end
function M.ik(S, P, upper, lower, finish, target, pole, w)
	w = w or 1
	if w <= 0.001 then return 0 end
	local at = M.fk(S, P)
	local iu, il, ie = S.i[upper], S.i[lower], S.i[finish]
	local s = at[iu]
	local r1, r2 = sub(S.heads[il], S.heads[iu]), sub(S.heads[ie], S.heads[il])
	local l1, l2 = len(r1), len(r2)
	local leg = upper:find("Leg") ~= nil
	if w < 1 then target = lerp(at[ie], target, w) end
	local d = sub(target, s)
	local dist = len(d)
	local u = norm(d)
	-- an elbow or knee folds only so far (about 40 degrees between the bones) and never locks past straight
	local reach = min(max(dist, sqrt(max(l1 * l1 + l2 * l2 - 2 * l1 * l2 * 0.819, 0))), (l1 + l2) * 0.997)
	local a = (l1 * l1 - l2 * l2 + reach * reach) / (2 * reach)
	local h = sqrt(max(l1 * l1 - a * a, 0))
	-- the side the joint goes to: the pole, with a fixed second choice where the pole lies along the limb
	local second = leg and {0, 0, 1} or {0, 0.6, -1}
	local v = sub(pole, scale(u, dot(pole, u)))
	local weak = max(0, 1 - len(v) / (0.35 * len(pole) + 1e-9))
	if weak > 0 then
		local q = sub(second, scale(u, dot(second, u)))
		v = add(v, scale(q, weak * len(pole) / (len(q) + 1e-9)))
	end
	v = norm(v)
	if not leg then v = tuck(S, P, upper:sub(-1) == "L" and 1 or -1, s, u, a, h, l1, v, sub(add(s, scale(u, reach)), s)) end
	local e = add(add(s, scale(u, a)), scale(v, h))
	local restSide = leg and {0, -1, 0} or {0, 1, 0}         -- knees bend forward, elbows back
	-- the hinge's side as the two bones see it: at right angles to the limb, toward the pole
	setBone(S, P, iu, r1, restSide, sub(e, s), v)
	local ae = M.fk(S, P)[il]
	setBone(S, P, il, r2, restSide, sub(add(s, scale(u, reach)), ae), v)
	return max(dist - (l1 + l2), 0)
end
function M.reach(S, side)
	return len(sub(S.heads[S.i["ForeArm." .. side]], S.heads[S.i["UpperArm." .. side]])) + len(sub(S.heads[S.i["Hand." .. side]], S.heads[S.i["ForeArm." .. side]]))
end
-- lower the hips by `drop` and keep the feet where they are
function M.crouch(S, P, drop, back, side)
	local at = M.fk(S, P)
	local feet = {L = at[S.i["Foot.L"]], R = at[S.i["Foot.R"]]}
	local fr = {L = P.r[S.i["Foot.L"]], R = P.r[S.i["Foot.R"]]}
	P.t = {P.t[1] + (side or 0), P.t[2] + (back or 0), P.t[3] - drop}
	for _, q in ipairs({"L", "R"}) do
		M.ik(S, P, "UpperLeg." .. q, "LowerLeg." .. q, "Foot." .. q, feet[q], {0, -1, 0.1})
		P.r[S.i["Foot." .. q]] = fr[q]
	end
end
-- mix two poses (k = 0 -> a). Guns and held things move with them
function M.mix(S, a, b, k)
	if k >= 1 then return b end
	local o = {r = {}, t = lerp(a.t, b.t, k)}
	for i = 1, S.n do o.r[i] = mix3(a.r[i], b.r[i], k) end
	for _, key in ipairs({"gun", "prop"}) do
		local x, y = a[key], b[key]
		if x and y and x.name == y.name then o[key] = {r = mix3(x.r, y.r, k), p = lerp(x.p, y.p, k), name = y.name}
		elseif k > 0.5 then o[key] = y else o[key] = x end
	end
	return o
end

M.add, M.sub, M.scale, M.dot, M.cross, M.len, M.norm, M.lerp, M.turn, M.mul, M.axis, M.arc, M.mix3, M.ID = add, sub, scale, dot, cross, len, norm, lerp, turn, mul, axis, arc, mix3, ID
return M
