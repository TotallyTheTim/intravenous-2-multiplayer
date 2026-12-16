-- What the body does for each of the game's animations. acts.parse(name) reads the animation's name,
-- acts.pose(c) builds the pose: a walking or standing base, then arms, legs, gun and props placed with IK.
local K = ...               -- pose.lua
local sin, cos, abs, max, min, floor, exp, pi = math.sin, math.cos, math.abs, math.max, math.min, math.floor, math.exp, math.pi
local rad = math.rad
local A = {}

local function V(f, r, z) return {-r, -f, z} end            -- forward, to his right, up
local function clamp(x, a, b) return max(a, min(b, x)) end
local function smooth(x) x = clamp(x, 0, 1) return x * x * (3 - 2 * x) end
local function span(p, a, b) return smooth((p - a) / (b - a)) end           -- 0 before a, 1 after b
local function pulse(p, a, b, c, d) return span(p, a, b) * (1 - span(p, c, d)) end

---------------------------------------------------------------------------------------------- the weapons
-- class: how it is held. grip: forward of the shoulders where the right hand is; support: where the left one is;
-- mag: {forward, up} of the magazine from the grip
A.guns = {
	p89 = {"pistol", mag = {0, -3}}, mk23 = {"pistol", mag = {0, -3}}, vp9 = {"pistol", mag = {0, -3}}, sw457 = {"pistol", mag = {0, -3}},
	mk4sup = {"pistol", mag = {0, -3}}, mk4unsup = {"pistol", mag = {0, -3}}, tranq = {"long", mag = {4, -2}},
	revolver = {"pistol", mag = {2, 0}}, flaregun = {"pistol", mag = {1, 0}}, taser = {"pistol", mag = {3, 0}},
	disruptor = {"pistol", mag = {0, -3}},
	muzi = {"smg", mag = {0, -4}, support = 6}, vector = {"smg", mag = {4, -4}, support = 7}, mp5 = {"smg", mag = {4, -3}, support = 7},
	ak47 = {"long", mag = {4, -3}, support = 9}, ar15 = {"long", mag = {4, -3}, support = 9}, m4 = {"long", mag = {4, -3}, support = 9},
	famas = {"long", mag = {-4, -2}, support = 7}, multilauncher = {"long", mag = {4, 0}, support = 9},
	["870"] = {"shotgun", mag = {4, -1}, support = 9}, auto5 = {"shotgun", mag = {4, -1}, support = 9},
	m4s90 = {"shotgun", mag = {4, -1}, support = 9}, sawedoff = {"shotgun", mag = {2, 0}, support = 6},
	r700 = {"long", mag = {2, 1}, support = 9},
	tknife = {"knife"}, mine = {"item"}, medkit = {"item"}, painkillers = {"item"}, unarmed = {"none"},
}
local CLASS = {
	pistol = {turn = -6, r = 1.0, grip = 11.0, two = true},
	smg = {turn = -11, r = 1.5, grip = 9.0},
	long = {turn = -15, r = 1.5, grip = 9.0},
	shotgun = {turn = -15, r = 1.5, grip = 9.0},
	knife = {turn = 0, r = 6, grip = 4.0},
	item = {turn = 0, r = 4, grip = 6.0},
}

---------------------------------------------------------------------------------------------- reading a name
local ORDER = {}
for w in pairs(A.guns) do ORDER[#ORDER + 1] = w end
table.sort(ORDER, function(a, b) return #a > #b end)
local parsed = {}
function A.parse(name)
	local c = parsed[name]
	if c then return c end
	local who, rest = name:match("^(%a+%d*)_(.+)$")
	c = {who = who or "actor", action = rest or name, weapon = nil}
	for _, flag in ipairs({"prone_", "bag_", "slow_"}) do
		if c.action:find("^" .. flag) then c.action = c.action:sub(#flag + 1) c[flag:sub(1, -2)] = true end
		if c.action:find("^prone_") then c.action = c.action:sub(7) c.prone = true end
	end
	for _, w in ipairs(ORDER) do
		if c.action:sub(1, #w + 1) == w .. "_" then c.weapon, c.action = w, c.action:sub(#w + 2) break end
	end
	for _, flag in ipairs({"prone_", "slow_"}) do
		if c.action:find("^" .. flag) then c.action = c.action:sub(#flag + 1) c[flag:sub(1, -2)] = true end
	end
	if c.action:find("_slow$") then c.action, c.slow = c.action:sub(1, -6), true end
	c.action = c.action:gsub("^reload_slow", "reload"):gsub("^reload_regular", "reload"):gsub("_slow_", "_")
	if c.action:find("^throwing_prone_") then c.action, c.prone = "throwing_" .. c.action:sub(16), true end
	parsed[name] = c
	return c
end

---------------------------------------------------------------------------------------------- building blocks
local function frameAt(clip, x)                 -- x in cycles, mixed between the two nearest frames
	local n = #clip
	local f = (x % 1) * n
	local i = floor(f)
	return clip[i % n + 1], clip[(i + 1) % n + 1], f - i
end
local function sample(S, clip, x)
	local a, b, k = frameAt(clip, x)
	return K.mix(S, K.fromMatrices(S, a), K.fromMatrices(S, b), k)
end
-- standing, walking or running, legs turned the way of travel
local function base(c)
	local S, B = c.S, c.base
	local idle = sample(S, B.idle, c.t * 0.75)
	local speed = c.speed or 0
	if speed < 4 then return idle end
	local run = smooth((speed - 62) / 16)
	local move = sample(S, B.walk, c.phase)
	if run > 0 then move = K.mix(S, move, sample(S, B.run, c.phase), run) end
	-- only the upper body is the clip's when he is drawn in the game: gait.lua places the legs
	return K.mix(S, idle, move, smooth(speed / 18)), run
end
local function shoulders(c, P)
	local at = K.fk(c.S, P)
	local l, r = at[c.S.i["UpperArm.L"]], at[c.S.i["UpperArm.R"]]
	return {(l[1] + r[1]) / 2, (l[2] + r[2]) / 2, (l[3] + r[3]) / 2}, at
end
local function hand(c, P, q, to, tip, pole, w)
	local miss = K.ik(c.S, P, "UpperArm." .. q, "ForeArm." .. q, "Hand." .. q, to, pole or (q == "R" and {-0.45, 0.4, -1} or {0.45, 0.4, -1}), w)
	if tip then
		local at = K.fk(c.S, P)
		K.aim(c.S, P, "Hand." .. q, K.sub(tip, at[c.S.i["Hand." .. q]]), w)
	end
	return miss
end
local function foot(c, P, q, to, w)
	local at = K.fk(c.S, P)
	local r = P.r[c.S.i["Foot." .. q]]
	K.ik(c.S, P, "UpperLeg." .. q, "LowerLeg." .. q, "Foot." .. q, to, {0, -1, 0.2}, w)
	P.r[c.S.i["Foot." .. q]] = r
end
local function lean(c, P, a) K.pitch(c.S, P, "Spine", a * 0.5) K.pitch(c.S, P, "Chest", a * 0.5) end
local function twist(c, P, a) K.yaw(c.S, P, "Chest", a) K.yaw(c.S, P, "Head", -a) end

-- the gun where it sits, then the hands on it. o = {f, r, z} shift, pitch (+ = muzzle down), yaw (+ = muzzle left),
-- roll, left = a point the left hand goes to instead of the gun, lw = how much
local function gunPoint(P, f, r, z) return K.add(P.gun.p, K.turn(P.gun.r, V(f, r, z))) end
local function hold(c, P, o)
	local g = A.guns[c.weapon] or A.guns.unarmed
	local k = CLASS[g[1]]
	if not k then return end
	o = o or {}
	local turned = rad(k.turn) * (o.turned or 1)
	twist(c, P, turned)
	local sm = shoulders(c, P)
	local grip = K.add(sm, V((o.grip or k.grip) + (o.f or 0), k.r + (o.r or 0), -2 + (o.z or 0)))
	local rot = K.mul(K.axis({0, 0, 1}, o.yaw or 0), K.mul(K.axis({1, 0, 0}, o.pitch or 0), K.axis({0, 1, 0}, o.roll or 0)))
	P.gun = {r = rot, p = grip, name = c.weapon}
	hand(c, P, "R", gunPoint(P, -2.5, 1.0, -1.5), gunPoint(P, 1.5, 0, -1.5))
	local lw, at = o.lw or 1, nil
	if o.one then return end
	if o.left then
		hand(c, P, "L", o.left, o.leftTip, nil, 1)
	elseif k.two then
		hand(c, P, "L", gunPoint(P, -1.5, -2.0, -2.5), gunPoint(P, 1.5, 0.5, -2.5), nil, lw)
	elseif g.support then
		hand(c, P, "L", gunPoint(P, g.support - 2, -2.5, -2.0), gunPoint(P, g.support + 0.5, 2.5, -2.0), nil, lw)
	end
end
-- the gun one-handed and lowered, the way a calm guard carries it
local function carry(c, P)
	local sm, at = shoulders(c, P)
	local hip = at[1]
	P.gun = {r = K.axis({1, 0, 0}, rad(52)), p = K.add(hip, V(2, 8.5, 2)), name = c.weapon}
	hand(c, P, "R", gunPoint(P, -2, 0.5, -0.5), gunPoint(P, 1.5, 0, -1.5), {-1, 0.8, -0.3})
end
local function prop(c, P, name, at, rot) P.prop = {name = name, p = at, r = rot or K.ID} end
local function handAt(c, P, q) return K.fk(c.S, P)[c.S.i["Hand." .. q]] end

-- where to reach: the given spot, else the fallback; with how much of the reach to make (0 when it is too far off)
local function aimAt(c, fallback)
	local t = c.target
	if not t then return fallback, 1, 0 end
	local f, r = -t[2], -t[1]
	local d = math.sqrt(f * f + r * r)
	local ang = math.atan2(-r, f)                                -- + = to his left
	local w = (1 - span(d, 30, 42)) * (1 - span(abs(ang), rad(100), rad(140)))
	if d > 26 then f, r = f * 26 / d, r * 26 / d end
	return V(f, r, t[3]), w, clamp(ang, rad(-45), rad(45))
end
-- turn and lean the body toward a spot by w, so that the arm does not have to stretch for it
local function face(c, P, spot, ang, w)
	twist(c, P, clamp(ang * 0.7, rad(-35), rad(35)) * w)
	local d = -spot[2]
	lean(c, P, rad(clamp((d - 12) * 2.0, 0, 24)) * w)
	if spot[3] < 22 then K.crouch(c.S, P, (22 - spot[3]) * 0.5 * w, 1.5 * w) lean(c, P, rad(18) * w) end
end

-- bend the body until the arm of side q gets to `spot`: forward at the waist, then the knees, then the hips toward
-- it (the feet stay). Worked out at full strength and then applied by w, so it comes and goes smoothly
local function leanToward(c, P, a, yaw)           -- bow at the waist in the direction `yaw` (+ = his left)
	local axis = K.turn(K.axis({0, 0, 1}, yaw), {1, 0, 0})
	K.turnBone(c.S, P, "Spine", K.axis(axis, a * 0.5))
	K.turnBone(c.S, P, "Chest", K.axis(axis, a * 0.5))
end
-- how far the chest is turned on the hips, + = to his left
local function twisted(c, P)
	local x, y = K.turn(P.r[c.S.i["Chest"]], {1, 0, 0}), K.turn(P.r[c.S.i["Hips"]], {1, 0, 0})
	return (math.atan2(x[2], x[1]) - math.atan2(y[2], y[1]) + pi) % (2 * pi) - pi
end
local MAXTWIST = rad(42)
local function untwist(c, P)
	local a = twisted(c, P)
	if abs(a) > MAXTWIST then twist(c, P, clamp(a, -MAXTWIST, MAXTWIST) - a) end
end
-- one measure k (0..1) bends him: turn, bow, knees, a step of the hips toward it. The least k that gets the arm there
-- is searched for, so the body follows a moving target without steps or jumps
local function within(c, P, q, spot, w)
	local S = c.S
	if not w or w <= 0.001 then return end
	local reach = K.reach(S, q) * 0.95
	local sh = K.fk(S, P)[S.i["UpperArm." .. q]]
	if K.len(K.sub(spot, sh)) <= reach then return end
	local want = math.atan2(spot[1] - P.t[1], -(spot[2] - P.t[2]))           -- + = to his left
	w = w * (1 - span(abs(want), rad(100), rad(160)))                       -- behind him: not at all
	local way = clamp(want, rad(-100), rad(100))
	local t0 = twisted(c, P)
	local yaw = clamp(way * 0.7 - t0, min(0, -MAXTWIST - t0), max(0, MAXTWIST - t0))
	local deep = clamp(sh[3] - spot[3] - reach * 0.4, 0, max(0, P.t[3] - 12))
	local dx, dy = spot[1] - sh[1], spot[2] - sh[2]
	local l = math.sqrt(dx * dx + dy * dy)
	local step = min(9, l) / (l + 1e-6)
	local function bend(Q, k, by)
		K.crouch(S, Q, deep * span(k, 0.1, 1) * by, dy * step * k * by, dx * step * k * by)
		twist(c, Q, yaw * span(k, 0, 0.6) * by)
		local pitch = rad(60) * min(1, k * 1.4) * by
		leanToward(c, Q, pitch, way)
		K.pitch(S, Q, "Head", -pitch * 0.45)
	end
	local lo, hi = 0, 1
	for _ = 1, 10 do
		local k = (lo + hi) / 2
		local Q = K.copy(P)
		bend(Q, k, 1)
		if K.len(K.sub(spot, K.fk(S, Q)[S.i["UpperArm." .. q]])) <= reach then hi = k else lo = k end
	end
	bend(P, hi, w)
end

---------------------------------------------------------------------------------------------- lying down
-- flat on the ground: up = on his back. w = how far down
local function lie(c, P, up, w, side)
	local S = c.S
	local rot = K.axis({1, 0, 0}, (up and -1 or 1) * rad(90) * w)
	if side then rot = K.mul(K.axis({0, 1, 0}, side * rad(90) * w), K.ID) end
	K.turnAll(S, P, rot, {P.t[1], P.t[2], 4})
	local z = P.t[3] + (5 - P.t[3]) * w
	-- hips near the ground and the body's middle where he stood
	local shift = side and 0 or (up and 6 or -6) * w
	P.t = {P.t[1] * (1 - w), P.t[2] * (1 - w) + shift, z}
end

local ACT = {}

local function aimPose(c, P, extra)
	local g = A.guns[c.weapon]
	if not g then return end
	local o = extra or {}
	o.f, o.z = (o.f or 0) + 2, (o.z or 0) + 1.5
	lean(c, P, rad(5))
	K.pitch(c.S, P, "Head", rad(6))
	hold(c, P, o)
end
function ACT.ready(c, P, run)
	if not A.guns[c.weapon] or c.weapon == "unarmed" then return end
	local kind = A.guns[c.weapon][1]
	if kind == "item" or kind == "knife" then
		local at = K.fk(c.S, P)
		local spot = K.add(at[1], V(5, 7, 4))
		hand(c, P, "R", spot, K.add(spot, V(4, -1, 0)))
		prop(c, P, c.weapon == "tknife" and "knife" or c.weapon, K.add(spot, V(1.5, 0, 0)))
		return
	end
	if c.calm and kind == "pistol" then return carry(c, P) end
	local o = {}
	if c.calm then o = {pitch = rad(30), z = -4, f = -2} end
	run = run or 0
	if run > 0 then
		-- the gun dips and swings with the stride
		local s = sin(c.phase * 2 * pi)
		o = {pitch = rad(28) * run, yaw = rad(10 + 14 * s) * run, f = -1.5 * run, r = -1.5 * s * run, z = (abs(s) - 0.5) * 2 * run, turned = 1 - 0.4 * run}
	end
	hold(c, P, o)
end
ACT.idle, ACT.idle_breathe, ACT.walk = ACT.ready, ACT.ready, ACT.ready
function ACT.aim(c, P) if A.guns[c.weapon] then aimPose(c, P) end end
function ACT.fire(c, P)
	local p = c.p
	local k = p < 0.12 and p / 0.12 or (1 - (p - 0.12) / 0.88) ^ 2.5
	local g = A.guns[c.weapon] or A.guns.unarmed
	local hard = (g[1] == "shotgun" or c.weapon == "r700" or c.weapon == "revolver") and 1.8 or g[1] == "pistol" and 1.2 or 0.8
	lean(c, P, -rad(4) * k * hard)
	aimPose(c, P, {f = -2.2 * k * hard, pitch = -rad(12) * k * hard, z = 0.8 * k * hard})
	if P.gun and c.weapon == "870" then                        -- work the pump after the shot
		local s = pulse(p, 0.35, 0.55, 0.65, 0.85)
		hand(c, P, "L", gunPoint(P, g.support - 2 - 4 * s, -2.5, -2), gunPoint(P, g.support - 4 * s, 2.5, -2))
	elseif P.gun and c.weapon == "r700" then                   -- and the bolt
		local w = pulse(p, 0.25, 0.4, 0.75, 0.95)
		local s = pulse(p, 0.4, 0.52, 0.6, 0.72)
		hand(c, P, "R", gunPoint(P, 0 - 4 * s, 3, 2), gunPoint(P, 3 - 4 * s, 1, 1), nil, w)
	end
end
function ACT.fire_nocycle(c, P) c.p = c.p * 0.5 ACT.fire(c, P) end
function ACT.fire_fan(c, P)
	ACT.fire(c, P)
	if P.gun then
		local s = abs(sin(c.p * pi * 3))
		hand(c, P, "L", gunPoint(P, -3 - 2 * s, -0.5, 3 - s), gunPoint(P, -1, 1, 2))
	end
end
ACT.prone_fire_fan = ACT.fire_fan

---------------------------------------------------------------------------------------------- reloading
-- RELOADS
-- from the game's reload frames (gen_reload.py): per frame {gun turn (deg, + = to his right), muzzle ahead,
-- muzzle right, left hand ahead, left hand right (both against the first frame), 0 on the gun / 1 off it / 2 at
-- the belt, magazine in that hand}
local RELOADS = {
	["p89"] = {fast = {{0.7,0,2.4,0,0,0,0}, {1.4,0,3.2,1.2,6.2,0,0}, {1.4,0,3.2,1,0.9,0,0}, {-4.6,-1,1.2,-0.4,0.8,0,0}, {-4.6,-1,1.2,-1,5.6,0,0}, {-4.6,-1,1.2,-1,5.6,0,0}, {-4.6,-1,1.2,-1,5.6,0,0}, {-4.6,-1,1.2,-1,5.6,0,0}, {-4.6,-1,1.2,-1,5.6,0,0}, {-4.6,-1,1.2,-1,5.6,0,0}, {-4.6,0,1.2,-1.2,-0.6,0,0}, {17.8,0,1.8,2,-0.6,0,0}, {17.8,0,1.8,1.2,3,0,0}, {1.4,0,4.8,0.2,6.2,0,0}, {1.4,0,4.8,1.2,6.2,0,0}, {1.4,0,3.8,1.2,5.2,0,0}, {0,0,0,1,0,0,0}, {0,0.5,0,0,0,0,0}},
		empty = {{0,0,0,0,0,0,0}, {0,0,0,0,0,0,0}, {-5.7,0,1.7,-3,3,0,0}, {-5.7,2,4.7,-4,7,0,0}, {-5.7,2,4.7,-5,7,0,0}, {-5.7,1,0,-5,2.8,0,0}, {-8.5,-1,0,-3.2,1.2,0,0}, {-8.5,-1,0,-0.4,-0.8,1,0}, {12.5,0,1,0.2,2.2,0,0}, {12.5,1,4,-0.8,5.2,0,0}, {1.4,1,4,0.2,6.2,0,0}, {1.4,1,4,0.6,4.6,0,0}, {1.4,1,4,0.6,4.6,0,0}, {0,1,1,0.4,0.8,0,0}, {0,1,0,1,0,0,0}, {0,1,0,0,0,0,0}, {-0.6,1,-0.2,2,0,0,0}, {-0.6,2,-0.2,0,0,0,0}}},
	["mk23"] = {fast = {{-0.1,0,2.5,0,0,0,0}, {0,0,4,1.2,6.2,0,0}, {-0.1,-1,4,0,4.6,0,0}, {-1.5,-1,1,-1.4,0.8,0,0}, {-1.5,-1,1,-5.6,-0.2,1,1}, {-1.5,-1,1,-14,2.6,2,0}, {-1.5,-1,1,-4.2,-0.6,1,0}, {-1.5,-1,1,-5.6,-0.2,1,1}, {-1.5,-1,1,-14,2.6,2,1}, {-1.5,-1,1,-3.8,2,0,0}, {-1.5,-1,1,-2.8,1.6,0,0}, {6.6,-1,2,1.2,2,0,0}, {6.6,-1,2,0.2,3.2,0,0}, {-0.1,-1,5,0.2,6.2,0,0}, {-0.1,-1,5,1.2,6.2,0,0}, {-0.1,0,5,0.2,6.2,0,0}, {0,0,0,1,0,0,0}, {0,0.5,0,0,0,0,0}},
		empty = {{0,0,0,0,0,0,0}, {0,0,0,0,0,0,0}, {-1.6,0,3,-2.6,1.6,1,1}, {-1.6,1,5,-8.6,7,1,1}, {-1.6,1,5,-14,2.6,2,1}, {-1.8,-1,0.5,-5.6,0.1,0,0}, {-7,-2,0.5,-3.8,2.5,0,0}, {-7,-2,1,-1.4,0.2,1,0}, {6.5,-1,2,-0.8,3.2,0,0}, {6.5,-1,4,-0.8,5.2,0,0}, {0.1,-1,5,-0.8,7,0,0}, {0.1,-1,5,-0.8,6.2,0,0}, {0.1,-1,5,-0.8,6.2,0,0}, {0,0,1,0.4,0.8,0,0}, {0,0,0,1,0,0,0}, {0,0,0,0,0,0,0}, {0.1,0,0,1,0,0,0}, {0.1,0.5,0,0,0,0,0}}},
	["vp9"] = {fast = {{-1,0,0,0,0,0,0}, {-0.5,0,0,3,1.8,0,0}, {-0.5,-1,-1,2,0.8,0,0}, {-0.5,-1,-2,2,-0.2,0,0}, {-22,1,-8,5.4,-5.2,1,0}, {-22,1,-8,4.4,-5.2,1,0}, {0.3,-6,-2,-1.2,-1.8,0,0}, {22,-9,1.3,-4.2,-2.6,0,0}, {22,-9,1.3,-4,-2.6,0,0}, {22,-9,1.3,-3.2,-1.8,0,1}, {22,-9,1.3,-14,2.6,2,1}, {22,-9,1.3,-4,-2.6,0,0}, {22,-9,1.3,-2.2,-1.8,0,0}, {22,-9,0.9,-0.2,-0.4,0,0}, {22,-9,0.9,0,0.2,0,0}, {22,-9,1.3,-0.6,0.8,0,0}, {22,-9,1.3,-1.6,1.8,0,0}, {22,-9,0.3,-0.2,-0.4,0,0}, {22,-9,0.3,0,-2.6,1,0}, {22,-9,0.3,-4,-2.4,0,0}, {0.3,-6,-2,-1.2,-1.8,0,0}, {-22,1,-8,4.4,-5.2,0,0}, {-22,1,-8,5.4,-5.2,1,0}, {-6,-1,-2,2.2,1.6,0,0}, {-0.5,-1,-1,2,0.8,0,0}, {-0.5,-1,-1,2,0.8,0,0}, {0,0,0,1.8,1.2,0,0}, {0,0,1,1,0,0,0}, {-3.3,0,1.2,3.2,6,0,0}, {-3.3,-0.5,1.2,-2.9,4.4,0,0}, {-2.7,-0.5,1.2,-4.3,3.8,0,0}, {-2.7,3,2,0.4,1.8,1,0}, {-2.7,3,2,0.4,0.8,1,0}, {-3.3,2.5,1.5,-1.4,3.6,0,0}}},
	["sw457"] = {fast = {{0,0,2.2,0,0,0,0}, {0,0,2.3,1.2,6.2,0,0}, {0,-0.5,2.3,0.1,-2,0,0}, {-6.5,-2,1.7,-1.4,0.8,0,0}, {-6.5,-2,1.7,-2,5.6,0,0}, {-6.5,-2,1.7,-2,5.6,0,0}, {-6.5,-2,1.7,-2,5.6,0,0}, {-6.5,-2,1.7,-2,5.6,0,0}, {-6.5,-2,1.7,-2,5.6,0,0}, {-6.5,-2,1.7,-2,5.6,0,0}, {-6.5,0,1.3,-1.6,0.8,0,0}, {22,0,1.3,0.6,-3,0,0}, {22,-1,1.3,0,1,0,0}, {0,-1,4.3,0.2,6.2,0,0}, {0,0,4.3,1.2,6.2,0,0}, {0,0,3.3,1.2,5.2,0,0}, {0,0,0,0,0,0,0}, {0,0,0,0,0,0,0}},
		empty = {{0,0,0,0,0,0,0}, {0,0,0,0,0,0,0}, {-11,0,3.7,-1.2,7,0,0}, {-11,2,6.7,0.6,7,0,0}, {-11,2,6.7,0.6,7,0,0}, {-11,1,1.7,-0.2,5.2,0,0}, {-11.6,-2,0,-3.2,-0.4,0,0}, {-11.6,-2,0,-1.4,-0.8,0,0}, {18.6,0,0.3,-1.4,-4,0,0}, {18.6,0,2.3,-0.2,0,0,0}, {0,1,3.3,0.2,6.2,0,0}, {0,1,3.3,0.6,4.6,0,0}, {0,1,3.3,0.6,4.6,0,0}, {0,1,1,0.4,0.8,0,0}, {0,1,0,1,0,0,0}, {0,1,0,0,0,0,0}, {-2.2,2,0.5,1,0,0,0}, {-2.8,2.5,0.5,0,0,0,0}}},
	["mk4sup"] = {fast = {{0,0,0,0,0,0,0}, {0,0,0,0,0,0,0}, {0,0,3,-3.4,1.8,0,0}, {0,1,5,-9,7,1,1}, {0,1,5,-14.4,1.8,2,1}, {0,-1,0.5,-6,-0.7,0,0}, {-5.9,-1,0.5,-3,-0.2,0,0}, {-5.9,-1,0.5,-2,0.3,0,0}, {10,-1,1,-1.6,0.8,0,0}, {10,-1,3,-1,1.4,0,0}, {0,-1,4,-1.2,6.4,0,0}, {0,-1,4,-1.2,5.4,0,0}, {0,0,3,0.2,3.8,0,0}, {0,0,1,0.2,1,0,0}, {0,0,0,1,0,0,0}, {0,0,0,0,0,0,0}, {0,0,0,1,0,0,0}, {0,0.5,0,0,0,0,0}},
		empty = {{0,0,2.5,0,0,0,0}, {0,0,4,1.2,6.2,0,0}, {0,-1,4,-0.4,-1,0,0}, {0,-1,2,-1.8,2.6,0,0}, {0,0,2,-4.6,-0.2,1,0}, {0,0,2,-6.4,1,0,0}, {0,-1,2,-4.2,-0.6,1,1}, {0,-1,2,-5.6,-0.2,1,1}, {0,-1,2,-14,2.6,2,1}, {0,-1,2,-3.6,2.2,0,0}, {0,-1,2,-2.2,2.2,0,0}, {11.9,-1,2,0.6,-3,0,0}, {11.9,-1,2,-0.2,1.8,0,0}, {0,-1,5,0.2,6.2,0,0}, {0,-1,5,1.2,6.2,0,0}, {0,0,5,0.2,6.2,0,0}, {0,0,0,1,0,0,0}, {0,0.5,0,0,0,0,0}}},
	["mk4unsup"] = {fast = {{0,0,0,0,0,0,0}, {0,0,0,0,0,0,0}, {0,0,2.3,-3,0,1,1}, {0,1,5.3,-9.4,7,1,1}, {0,1,5.3,-9.6,6.4,1,1}, {0,-1,0.3,-5.4,-2.2,1,1}, {-9,-1,0.3,-3.8,0.6,0,0}, {-9,-1,0.3,-1.8,-1.6,1,0}, {16.2,-1,0.3,-1.2,1.2,0,0}, {16.2,-1,2.3,-1,2,0,0}, {0,0,3.3,-1.2,5.4,0,0}, {0,0,3.3,-0.8,3.8,0,0}, {0,0,3.3,0.2,3.8,0,0}, {0,0,1,0.2,1,0,0}, {0,0,0,1,0,0,0}, {0,0,0,0,0,0,0}, {22,0,0.3,1,0,0,0}, {22,0.5,0.3,0,-0.6,0,0}},
		empty = {{8.3,0,2.5,0,0,0,0}, {15.9,0,3.5,0.4,1.8,0,0}, {15.9,-1,3.5,-0.4,-1.5,0,0}, {6.1,-1,2,-1.4,0.4,0,0}, {6.1,-1,2,-5.2,-1.8,0,0}, {6.1,-1,2,-6.4,-2.2,0,0}, {11.3,-1,2,-4.2,-2.6,0,0}, {11.3,-1,2,-15,2.6,2,1}, {8.6,-1,2,-15,2.6,2,1}, {8.6,-1,2,-3,-1.4,0,0}, {8.6,0,2,-1,-2.6,0,0}, {7.1,0,2,0.6,-3,0,0}, {15.9,-1,2,0,1,0,0}, {15.2,-1,5,-0.2,2.2,0,0}, {15.2,-1,5,0.8,2.2,0,0}, {13.5,0,4,0.2,1.8,0,0}, {0.4,0,0,0,-0.2,0,0}, {0.4,0,0,0,-0.2,0,0}}},
	["muzi"] = {fast = {{6.5,-0.5,3,0,0,0,0}, {0,-1,2.5,-0.6,-0.4,1,0}, {-10.7,-1,2.5,-5,2.9,0,0}, {-10.7,-1,2.5,-6.2,3,0,0}, {-1.7,-1,8.5,-6,7,0,0}, {-1.7,-1,8.5,-6,7,0,0}, {-1.7,-1,8.5,-6,7,0,0}, {-1.7,-1,8.5,-6,7,0,0}, {-1.7,-1,8.5,-6,7,0,0}, {-1.7,-1,8.5,-6,7,0,0}, {-1.7,-1,8.5,-6,7,0,0}, {-1.7,-1,8.5,-6,7,0,0}, {-7.6,-1,8.5,-6,7,0,0}, {-7.6,-1,6,-4.6,4.4,0,0}, {-4.8,-1,6,-4,4.2,1,0}, {1.3,-1,6,-3.4,6,0,0}, {1.3,-1,7,-4.8,7,0,0}, {0.3,-1,7,-5.8,7,0,0}, {-0.3,-1,6,-6,7,0,0}, {-0.3,0,1,-2.4,1.2,0,0}, {0,0,0,0,0,0,0}, {0.6,0,0,0,0,0,0}},
		empty = {{6.5,-0.5,3,0,0,0,0}, {0,-1,3,-0.6,-0.4,1,0}, {-10.7,-1,3,-5,3.4,0,0}, {-10.7,-1,3,-6.2,3,0,0}, {-1.7,-1,7.5,-6,7,0,0}, {-1.7,-1,8.5,-6,7,0,0}, {-1.7,-1,8.5,-6,7,0,0}, {-1.7,-1,8.5,-6,7,0,0}, {-1.7,-1,8.5,-6,7,0,0}, {-1.7,-1,8.5,-5.2,7,0,0}, {-1.7,-1,8.5,-6,7,0,0}, {-1.7,-1,8.5,-6,7,0,0}, {-1.7,-1,8.5,-6,7,0,0}, {-1.7,-1,8.5,-6,7,0,0}, {-6.3,-2,8.5,-5.8,7,0,0}, {-6.3,-2,6,-6.9,6.6,0,0}, {-4.7,-2,6,-6,5.8,0,0}, {1.3,-1,6,-3.4,6,0,0}, {1.3,-1,7,-4.8,7,0,0}, {0.3,-1,7,-5.8,7,0,0}, {-0.3,-1,7,-6,7,0,0}, {-9.6,0,2,-2.4,1.2,0,0}, {-10.7,0,2,0.8,4.4,0,0}, {-11.1,0,2,-2.2,5,0,0}, {-11.1,0,2,-4.2,5,0,0}, {-10.7,-1,2,0.8,4.4,0,0}, {-9.6,0,1,-2.6,0.6,0,0}, {0,0,0,0,0,0,0}, {0.6,0,0,0,0,0,0}}},
	["mp5"] = {fast = {{4.6,-0.5,2,0,0,0,0}, {9.2,-1,4,-2.4,2.6,0,0}, {9.2,-1,4,-1.4,3.6,0,0}, {9.2,-1,5,-0.2,2.2,0,0}, {9.2,-1,5,-1.4,-2,1,1}, {9.2,-1,5,-5.4,0.5,1,1}, {9.2,-1,5,-6,-1.6,1,1}, {9.2,-1,5,-15,2.4,2,0}, {9.2,-1,5,-6.2,-0.3,1,0}, {9.2,-1,5,-8.4,0,1,1}, {9.2,-1,5,-15,2.4,2,1}, {9.2,-1,5,-6,-1.6,1,1}, {9.2,-1,6,-2.2,-3.8,1,1}, {9.2,-1,6,-1.4,2,1,1}, {9.2,-1,6,-0.4,4.1,0,0}, {9.2,-1,5.5,-1.8,4.6,0,0}, {-0.4,-1,3,-4.4,2.6,0,0}, {-0.4,-1,3,-4.8,2.6,0,0}, {-0.4,0,0,0,0,0,0}, {0,0,0,1,0,0,0}, {-0.2,0.5,0,0,0,0,0}},
		empty = {{1,-0.5,1.5,0,0,0,0}, {2.1,-1,3,0.6,4.6,0,0}, {2.1,-1,3,-1.4,4.6,0,0}, {2.1,-2,3,-3.6,5.3,0,0}, {22,-2,2.5,-3.2,1,0,0}, {22,-2,2,-3.2,0.2,0,0}, {11.2,-1,2,-0.4,3.6,0,0}, {11.2,-1,5.5,-2.8,4.5,0,0}, {11.2,-1,5.5,-1.9,4.6,0,0}, {11.2,-1,6,-2.2,1.7,1,1}, {11.2,-1,6,-0.2,-1.8,1,1}, {11.2,-1,6,-5.6,-0.6,1,1}, {11.2,-1,6,-15,2.4,2,1}, {11.2,-1,6,-15,2.4,2,1}, {11.2,-1,6,-6.4,0,1,1}, {11.2,-1,6,-2.2,-2.8,1,1}, {11.2,-1,6,-1.2,1.2,1,1}, {11.2,-1,6,-0.4,4,0,0}, {11.2,-1,6,-2.2,1.2,1,0}, {2.1,-1,3,-4.6,2.6,0,0}, {2.1,-1,3,-3.8,3,0,0}, {5,-1,2,-3.2,0.2,0,0}, {5,-1,2,-2.4,3.6,0,0}, {-0.4,-1,3,-0.2,1.2,1,0}, {-0.4,-1,3,-1.2,1.2,1,0}, {-0.4,-1,1,-1,0,0,0}, {0,0,0,0,1,0,0}, {-0.2,0,0.5,0,0,0,0}}},
	["ak47"] = {fast = {{-0.1,-0.5,1,0,0,0,0}, {0,-1,2,-1,2,0,0}, {15.5,-3,8,-2.6,6.4,0,0}, {15.5,-3,8,-2.6,7,0,0}, {15.5,-3,8,-2.6,6.4,0,0}, {15.5,-3,8,-1.6,6.4,0,0}, {15.5,-3,8,-2.6,6.4,0,0}, {15.5,-3,9,-2.6,7,0,0}, {15.5,-3,9,-2.6,7,0,0}, {15.5,-3,9,-2.6,7,0,0}, {15.5,-3,9,-1.6,7,0,0}, {15.5,-3,8,-2.6,6.4,0,0}, {15.5,-3,8,-2.6,6.4,0,0}, {15.5,-3,8,-1.6,6.4,0,0}, {15.5,-2,8,-3.6,6.4,0,0}, {0,-3,3,-2.2,3.4,0,0}, {0,-3,3,-3.2,3.4,0,0}, {0,-3,3,-3.2,3.4,0,0}, {0,-2,3,-2.2,3.4,0,0}, {0,0,1,0.2,2,0,0}, {0,0,0,0,0,0,0}, {0,0,0,0,0,0,0}},
		empty = {{7.8,-1.5,3.5,0,0,0,0}, {15.7,-3,7,-2.6,5.4,0,0}, {15.7,-3,7,-2.6,5.4,0,0}, {15.5,-2,8,-1.6,6.4,0,0}, {15.5,-2,8,-1.6,6.4,0,0}, {15.5,-2,8,-1.6,6.4,0,0}, {15.5,-2,8,-1.6,6.4,0,0}, {15.5,-2,7,-1.6,5.4,0,0}, {15.5,-2,7,-1.6,5.4,0,0}, {15.5,-2,7,-0.6,5.4,0,0}, {15.5,-1,7,-1.6,5.4,0,0}, {15.5,-2,7,-0.6,5.4,0,0}, {15.5,-1,7,-2.6,5.4,0,0}, {0,-2,2,-1.2,2.4,0,0}, {0,-2,2,-2.2,2.4,0,0}, {0,-2,2,-2.2,2.4,0,0}, {0,-2,2,-1.2,2.4,0,0}, {0,-1,0,-2.8,1,0,0}, {-0.3,-1,0,-1,0,0,0}, {-0.3,-1,0,0,-1,0,0}, {-1,-2,0,-1.8,1,0,0}, {-1,-2,0,-2.8,1,0,0}, {-1.1,-1,0,-1,0,0,0}, {0,1,0,1.2,1,0,0}, {0,1,-1,1,-1,0,0}, {0,0.5,-1,0,-1,0,0}}},
	["m4"] = {fast = {{0,-0.8,0.5,0,0,0,0}, {0,-1.5,1,-0.9,-0.4,0,0}, {0,-1.5,1,-3.9,-0.4,0,0}, {0.3,-0.5,1.5,-5.7,-0.5,1,0}, {4.1,-0.5,3,-4.7,1.6,0,0}, {4.1,-1.5,3,-5.7,0.6,0,0}, {4.1,-1.5,3,-1.9,-0.4,1,0}, {0,-1.5,2,-4.7,0.6,0,0}, {0,-1.5,2,-7.1,1.6,0,0}, {0.2,0.5,2,-9.7,0,1,1}, {0.2,0.5,2,-18.3,0.4,2,0}, {0.2,0.5,2,-10.9,0.2,0,0}, {0.2,0.5,2,-9.7,0,1,1}, {0.2,0.5,2,-18.3,0.4,2,1}, {0.2,0.5,2,-9.9,-0.3,0,0}, {0.1,-0.5,2,-7.1,1.6,0,0}, {0.1,-0.5,2,-3.1,1,0,0}, {0.1,-1.5,2.5,-3.1,1.5,0,0}, {4.1,-2.5,3,-3.7,1.2,0,0}, {4.1,-2.5,3,-4.5,1,0,0}, {0.1,-1.5,3,-5.7,1.6,0,0}, {0.1,-0.5,2,-3.5,0.2,0,0}, {0.1,1,0.5,-0.9,-0.9,0,0}, {0.2,1.2,0.2,1,0,0,0}},
		empty = {{0,-0.5,0.5,0,0,0,0}, {0,-1,0,-3.4,-0.4,0,0}, {0,-1,1,-0.4,-1.4,0,0}, {0.3,1.5,1,-5.7,-1,1,1}, {0.3,2,2,-9,-1,1,1}, {0.3,2,2,-17.8,0.4,2,1}, {0.2,1,2,-6.6,0.6,0,0}, {0,-1,2,-3.6,1,0,0}, {0,-1.5,2,-3.1,1,0,0}, {4.1,-2,3,-3.2,1.2,0,0}, {4.1,-2,3,-4,1,0,0}, {-0.3,-1.5,3,-5.7,1.6,0,0}, {-0.3,-1.5,3,-4,0.2,0,0}, {3.7,-2,4,-7.2,1.6,0,0}, {3.7,-2,4,-7.6,2,0,0}, {4,-2,3,-7.2,0.6,0,0}, {4,-2,2,-7.2,-0.4,0,0}, {4,-2,2,-5.6,0,0,0}, {4.1,-2,3,-4.6,1,0,0}, {4.1,-2,3,-5.6,1,0,0}, {0.1,-2,1,-4.6,0,0,0}, {0.1,0,1,-1.4,0.2,0,0}, {0.1,0.5,0.5,1,0,0,0}}},
	["famas"] = {fast = {{-1.4,0.5,1,0,0,0,0}, {0,0,2,-2.2,1,1,1}, {2.1,0,4,-4.8,1.6,1,1}, {2.1,0,4,-4.2,2.2,1,1}, {6.8,0,5,-4.8,1.8,1,1}, {6.8,0,6,-4,3,1,1}, {6.8,0,6,-1.4,-0.8,1,1}, {6.8,0,6,-4.9,1.4,1,1}, {6.8,0,6,-6.6,1.4,1,1}, {6.8,0,6,-7.8,1.8,1,1}, {6.8,0,6,-6.6,1.4,1,1}, {6.8,0,6,-7.8,1.8,1,1}, {6.8,0,6,-6,2,1,1}, {6.8,0,6,-3.4,0.2,1,1}, {6.8,0,6,-2.8,0.8,1,1}, {6.8,0,6,-2.4,2.2,1,1}, {6.8,0,5,-4.4,2.6,0,0}, {6.8,0,5,-5.4,2.6,0,0}, {2.1,0,4,-4.8,1.6,1,0}, {0,0,2,-2,1.6,0,0}, {0,0,2,0,2,0,0}, {0,0,1,0,0,0,0}},
		empty = {{-1.4,0.5,1,0,0,0,0}, {0,0,2,-2.2,1,1,1}, {2.1,0,4,-4.8,1.6,1,1}, {2.1,0,4,-4.2,2.2,1,1}, {6.8,0,5,-4.8,1.8,1,1}, {6.8,0,6,-4,3,1,1}, {6.8,0,6,-1.4,-0.8,1,1}, {6.8,0,6,1.6,-7.4,1,1}, {6.8,0,6,0.6,-5.2,1,1}, {6.8,0,6,-4.9,1.4,1,1}, {6.8,0,6,-6.6,1.4,1,1}, {6.8,0,6,-7.8,1.8,1,1}, {6.8,0,6,-6,2,1,1}, {6.8,0,6,-3.4,0.2,1,1}, {6.8,0,6,-2.8,0.8,1,1}, {6.8,0,6,-2.4,2.2,1,1}, {6.8,0,5,-4.4,2.6,0,0}, {6.8,0,5,-5.4,2.6,0,0}, {2.1,0,4,-4.8,1.6,1,0}, {0,1,2,-2,1.6,0,0}, {0,1,1.5,1.6,1.6,0,0}, {0,0,1.5,0.6,2.1,0,0}, {0,0,2,-2,2.2,0,0}, {0,0,2,-1.2,2,0,0}, {0,0,2,0,2,0,0}, {0,0,1,0,0,0,0}}},
	["tranq"] = {fast = {{0,0,0,0,0,0,0}, {0,0,0,0,0,0,0}, {3.6,-2,2,-2.4,1,0,0}, {3.6,-2,2,-2.4,0.8,0,0}, {2,-1,1,-0.8,-0.2,0,0}, {0.2,-1,1,-1,0.2,0,0}, {-0.2,-1,1,-0.6,0,0,0}, {-0.2,-1,1,-0.6,0,0,0}, {-0.2,-1,1,-0.6,0,0,0}, {-0.2,-1,2,-0.6,1,0,0}, {-0.2,-1,2,-0.6,1,0,0}, {2,-2,2,-1.6,1,0,0}, {3.9,-2,2,-3.6,1,0,0}, {2,-2,1.5,-1.6,0.5,0,0}, {3.7,-2,1.5,-1.6,0.5,0,0}, {1.6,-1,1.5,-1.4,1,0,0}, {0.3,0,1.5,0.6,0.5,0,0}, {-0.2,0,0.5,0,0.5,0,0}, {-0.2,0,0.2,0,0,0,0}}},
	["multilauncher"] = {fast = {{0,0,0,0,0,0,0}, {0,0,0,0,0,0,0}, {-1.2,-4.5,-4.5,-0.9,-5.4,0,0}, {-17.2,-9,-8,-1.6,-8,1,0}, {-13,-9,-4.5,-1.6,-8,0,0}, {-17.2,-9,-4.5,-2.6,-7.4,0,0}, {-13,-9,-3.5,-8.6,-2.9,0,0}, {-4.2,-9,-2.5,-8.8,-4.9,0,0}, {-2.9,-9,-3.5,-8.6,-2.6,0,0}, {-4.2,-9,-3.2,-2.4,-3.6,0,0}, {-22,-9,-3.2,-1.6,-5.8,0,0}, {-22,-9,-2.2,-4.8,-3.4,0,0}, {0,-9,-1,-2.8,-0.8,0,0}, {0,-9,-1,-2.8,-0.8,0,0}, {0,-9,-1,-2.8,0.2,0,0}, {0,-9,0,-2.8,-0.8,0,0}, {0,-9,0,-1.8,0.2,0,0}, {0,-9,0,-1.8,0.4,0,0}, {0,-9,0,-0.8,0.4,0,0}, {0,-9,0,-1.2,0.6,0,0}, {0,-9,0,-1.6,-0.4,0,0}, {0,-2,0,-2,0.2,0,0}, {0,-1,0,0,0,0,0}}},
	["flaregun"] = {fast = {{0,0,0,0,0,0,0}, {0,0,0,0,0,0,0}, {0,1,0,1,-1,0,0}, {16.6,1,7.3,3.9,7,0,1}, {22,2,9,-2.8,-4.1,1,1}, {22,2,9,1.2,7,0,0}, {22,2,9,2.2,7,0,0}, {20.9,1,7.3,0.2,7,0,0}, {10.7,0,4.5,-1.2,3.6,0,0}, {10.7,0,4.5,-1.2,2.6,0,0}, {14.9,0,4.5,-1.2,3.6,0,0}, {14.9,0,4.5,-1.2,3.6,0,0}, {7.3,0,4.5,-1.2,3.6,0,0}, {7.3,0,4.5,-0.2,3.6,0,0}, {13.7,0,5.2,0,4.2,0,0}, {21.1,0,6.3,-0.8,7,0,0}, {21.1,0,6.3,-0.4,5.8,0,0}, {17.9,0,5.3,-0.8,5.2,0,0}, {17.9,0,0.3,0.8,-0.6,0,0}, {5.8,0,0.3,0,0.4,0,0}, {0,0,0.3,0,2,0,0}, {0,0,0.3,0,0,0,0}, {0,0,0.2,0,0,0,0}}},
	["taser"] = {fast = {{-1,0,1.2,0,0,0,0}, {-2,0,2.4,-1.2,3.6,0,0}, {-2,-1,2.4,-4,5,0,0}, {-2,-1,2.4,-4,5,0,0}, {-2,-1,2.4,-3,5,0,0}, {-2,-2,2.4,-4.6,4,0,0}, {-2,-2,2.4,-4.2,4,0,0}, {-2,-2,1.4,-2.2,2.6,0,0}, {-2,-4,-0.4,0.2,-0.8,0,0}, {0.1,-4,-0.4,2.4,0.2,0,0}, {0.1,-4,-0.4,1.4,0.2,0,0}, {1.7,-4,-0.4,2.4,0.2,0,0}, {0.1,-1,0,-1.4,1.8,0,0}, {0,-1,0,0,0.2,0,0}, {0,0,0,2.6,0.4,0,0}, {0,0,0,0,0,0,0}, {0,0,0,-0.2,0,0,0}, {0,-0.5,0,0,0,0,0}}},
	["sawedoff"] = {fast = {{0,0,0.5,0,0,0,0}, {0,0,1,-0.6,0.2,0,0}, {1.1,-4,2,-3.4,4.4,0,0}, {1.1,-5,2,-3.8,3.8,0,0}, {-9.2,-5,2,-2.8,4.2,0,0}, {-9.2,-3,2,-0.8,4.2,0,0}, {-9.2,-3,2,0.2,4.2,0,0}, {0,-5,1.5,-2.6,2.4,0,0}, {0,-5,1.5,-2.6,2.4,0,0}, {0,-5,2.2,-3.8,3.2,0,0}, {3,-5,2.2,-8.6,2,0,0}, {3,-5,2.2,-9.4,2.8,0,0}, {3,-6,2.2,-10.4,2.8,0,0}, {3,-6,2.2,-10.4,2.8,0,0}, {3,-5,2.2,-9.4,2.8,0,0}, {3,-5,3.2,-7.4,2.4,0,0}, {5.9,-6,6.2,-7.6,6.6,0,0}, {5.9,-6,6.2,-7.6,6.6,0,0}, {3,-6,5.2,-7.6,6,0,0}, {3,-6,5.2,-7.4,5.2,0,0}, {3,-6,5.2,-7.8,6,0,0}, {3,-6,5.2,-7.8,7,0,0}, {3,-6,5.2,-7.8,6.2,0,0}, {0.6,-3,4,-3.4,2.8,0,0}, {-5.4,-2,-0.9,-0.8,-1.6,0,0}, {-5.4,0,-0.9,-2.6,-2.6,0,0}, {0,1,0,1,0,0,0}, {0,1,0,1,0,0,0}}},
	["870"] = {fast = {{0,0,0.5,0,0,0,0}, {0,0,0,-2,0.2,0,0}, {0,0,0,-4.2,-1.8,0,0}, {-3.9,0,0,-2,2,0,0}, {-3.9,0,0,-2,2,0,0}, {-3.9,0,0,-0.8,1,0,0}, {0,0,0,-2,0.2,0,0}, {0,-1,0,0,0,0,0}, {-0.3,-2,0,-1.8,-0.2,0,0}, {-0.3,-2,0,-2.2,0.4,0,0}, {-0.7,-2,0,-1.8,-0.2,0,0}, {-3.7,-2,-1,-2.8,0.2,0,0}, {-4.6,-1,-1,-4,0.2,0,0}, {-4.6,-1,-1,-3,0.2,0,0}, {-4.5,-1,0,-2.8,1.2,0,0}, {-0.6,-1,0,-0.8,1.4,0,0}, {0,0,0,0,0,0,0}, {0,0,0,0,0,0,0}, {0.1,-1,0,-1,0,0,0}, {0.1,-2,0,-4.8,-0.8,0,0}, {0.1,-2,0,-5.6,-1.8,0,0}, {-3.9,0,1,-2,3,0,0}, {-3.9,0,1,-0.8,2,0,0}, {-3.9,0,0,0,1.2,0,0}, {-3.9,0,0,0,1.2,0,0}, {-3.9,0,0,-0.4,1.2,0,0}, {-3.9,0,0,0,1.2,0,0}, {0,0,0,1,0,0,0}, {0,0,0,0,0,0,0}, {0,0,0,-2.4,-0.4,0,0}, {0,0,0,1.6,0,0,0}, {0,0.5,0,0,0,0,0}}},
	["auto5"] = {fast = {{-0.2,-0.5,0,0,0,0,0}, {-0.4,0,0,-0.2,1.2,0,0}, {-1.5,0,-2,-0.8,-1.2,0,0}, {-1.5,0,-2,-0.6,-1.4,0,0}, {-1.5,0,-2,-1.8,-2.6,0,0}, {-1.5,0,-2,-3.4,-1.4,0,0}, {-1.5,0,-2,-4.4,-0.6,0,0}, {-1.6,1,-2,-2,-0.2,0,0}, {-1.6,1,-2,-1.2,-0.2,0,0}, {-1.6,1,-2,0.8,-0.2,0,0}, {-1.6,1,-2,0.4,-0.2,0,0}, {-1.7,1,-2,0,-0.2,0,0}, {-1.9,1,-2,-0.4,-0.2,0,0}, {-1.9,0,-2,-1.8,-0.2,0,0}, {-1.8,0,-2,-0.6,-0.6,0,0}, {-1.6,0,-2,-0.2,-1.4,0,0}, {-1.5,0,-2,0,-1.2,0,0}, {0,0,0,0,1,0,0}, {0,0,0,0,0,0,0}, {0,0,0,-1.2,-0.6,0,0}, {0,0,0,-1.8,-0.2,0,0}, {0,0,0.5,-2.6,0.9,0,0}, {0,0,1,-0.8,1,0,0}, {0,0,1,-0.6,1,0,0}, {0,0,0,-1.2,-0.6,0,0}, {0,0,0,-1.8,-0.2,0,0}, {0,0,0.5,-2.6,0.9,0,0}, {0,0,1,-0.8,1,0,0}, {0,0,1,-0.6,1,0,0}, {0,0,0,-1.2,-0.6,0,0}, {0,0,0,-1.8,-0.2,0,0}, {0,0,0.5,-2.6,0.9,0,0}, {0,0,1,-0.8,1,0,0}, {0,0,1,-0.6,1,0,0}, {0,0,0,-1.2,-0.6,0,0}, {0,0,0,-1.8,-0.2,0,0}, {0,0,0.5,-2.6,0.9,0,0}, {0,0,1,-0.8,1,0,0}, {0,0,1,0.2,2,0,0}, {0,0.5,0.5,0,-1,0,0}}},
	["m4s90"] = {fast = {{0,-0.8,-0.5,0,0,0,0}, {0,-0.5,-1,-1.5,-1,0,0}, {-0.4,-1,-2.3,-2.5,-2,0,0}, {-0.4,-0.5,-2.3,-2.2,-1.4,0,0}, {-0.4,0,-2.3,-4.4,-3.2,0,0}, {-0.4,0,-2.3,-8.2,-1,0,0}, {-0.4,0,-2.3,-10.1,-0.8,0,0}, {-0.9,0,-2.8,-7,-0.3,0,0}, {-0.9,0,-3.3,-5.2,-0.4,0,0}, {-0.7,0,-3.3,0,0,0,0}, {-0.7,0,-3.3,-1.2,0.1,0,0}, {-1.1,0,-2.8,-2.6,-0.8,0,0}, {-1.4,0,-2.8,-3.6,1.5,0,0}, {-1.4,0,-2.8,-5.6,1.5,0,0}, {-0.7,-0.5,-2.3,-1,0.2,0,0}, {-0.5,-0.5,-2.3,-0.7,0,0,0}, {-0.4,-0.5,-2.3,-0.5,-1,0,0}, {0,0,-0.5,0,0.5,0,0}, {0,0,-0.5,0,-0.5,0,0}, {0,0,-0.5,-5.6,-2.1,1,0}, {0,0,-0.5,-8.6,-0.9,0,0}, {0,0,0,-17.8,1.4,2,0}, {0,0,1,-3.4,0.6,0,0}, {0,0,1,-2.4,0.6,0,0}, {0,0,0,-5.6,-1.6,1,0}, {0,0,0,-8.2,-1,0,0}, {0,0,0,-17.8,1.4,2,0}, {0,0,1,-3.4,0.6,0,0}, {0,0,1,-2.4,0.6,0,0}, {0,0,0,-5.6,-1.6,1,0}, {0,0,0,-8.2,-1,0,0}, {0,0,0,-17.8,1.4,2,0}, {0,0,1,-3.4,0.6,0,0}, {0,0,1,-2.4,0.6,0,0}, {0,0,0,-5.6,-1.6,1,0}, {0,0,0,-8.2,-1,0,1}, {0,0,0,-17.8,1.4,2,1}, {0,0,1,-3.4,0.6,0,0}, {0,0,1,-2.4,0.6,0,0}, {0,0.5,0,0,-1,0,0}}},
}
-- per action: which table, the sprite frames it plays, and the step (1 = first) on which the magazine leaves
-- (out) and goes in (ins) and the bolt or slide is pulled (pull) and let go (rel)
local RELOAD_SEQ = {
	["p89"] = {reload = {"fast", {{1,18}}, out = 3, ins = 15},
		reload_empty = {"empty", {{1,18}}, out = 3, ins = 11},
		reload_empty_chambered = {"fast", {{1,2}, {6,18}}, ins = 9},
		reload_unloaded = {"empty", {{1,2}, {6,18}}, ins = 5}},
	["mk23"] = {reload = {"fast", {{1,18}}, out = 3, ins = 15},
		reload_empty = {"empty", {{1,18}}, out = 3, ins = 11},
		reload_empty_chambered = {"fast", {{1,2}, {6,18}}, ins = 9},
		reload_unloaded = {"empty", {{1,2}, {6,18}}, ins = 5}},
	["vp9"] = {reload_end = {"fast", {{19,28}}},
		reload_end_empty = {"fast", {{19,26}, {29,34}, {27,28}}},
		reload_insert = {"fast", {{14,18}}},
		reload_start = {"fast", {{1,13}}, out = 4},
		reload_start_empty = {"fast", {{1,18}}, out = 4}},
	["sw457"] = {reload = {"fast", {{1,18}}, out = 3, ins = 15},
		reload_empty = {"empty", {{1,18}}, out = 3, ins = 11},
		reload_empty_chambered = {"fast", {{1,2}, {6,18}}, ins = 9},
		reload_unloaded = {"empty", {{1,2}, {6,18}}, ins = 5}},
	["mk4sup"] = {reload = {"empty", {{1,18}}, out = 3, ins = 15},
		reload_empty = {"fast", {{1,18}}, out = 3, ins = 11},
		reload_empty_chambered = {"fast", {{1,2}, {6,18}}, ins = 9},
		reload_unloaded = {"empty", {{1,2}, {6,18}}, ins = 5}},
	["mk4unsup"] = {reload = {"empty", {{1,18}}, out = 3, ins = 15},
		reload_empty = {"fast", {{1,18}}, out = 3, ins = 11},
		reload_empty_chambered = {"fast", {{1,2}, {6,18}}, ins = 9},
		reload_unloaded = {"empty", {{1,2}, {6,18}}, ins = 5}},
	["muzi"] = {reload = {"fast", {{1,22}}, out = 5, ins = 16},
		reload_empty = {"empty", {{1,29}}, out = 5, ins = 18, pull = 24, rel = 26},
		reload_empty_chambered = {"empty", {{1,21}, {27,29}}, out = 4, ins = 17},
		reload_unloaded = {"empty", {{1,3}, {8,29}}, ins = 8, pull = 14, rel = 16},
		reload_unloaded_chambered = {"empty", {{1,3}, {8,21}, {27,29}}, ins = 8}},
	["mp5"] = {reload = {"fast", {{1,20}}, out = 4, ins = 15},
		reload_empty = {"empty", {{1,28}}, pull = 2, out = 10, ins = 18},
		reload_empty_chambered = {"empty", {{8,20}, {26,28}}, ins = 4},
		reload_empty_unloaded = {"empty", {{1,7}, {12,28}}, pull = 2, ins = 10},
		reload_unloaded_chambered = {"empty", {{12,20}, {26,28}}, ins = 5}},
	["ak47"] = {reload = {"fast", {{1,22}}, out = 4, ins = 13},
		reload_empty = {"empty", {{1,26}}, out = 4, ins = 10, pull = 21, rel = 23},
		reload_empty_chambered = {"empty", {{1,14}, {24,26}}, out = 4, ins = 10}},
	["m4"] = {reload = {"fast", {{1,24}}, out = 5, ins = 17},
		reload_empty = {"empty", {{1,23}}, out = 3, ins = 8},
		reload_empty_chambered = {"empty", {{1,18}}, out = 3, ins = 8},
		reload_tac = {"fast", {{1,6}, {10,24}}, out = 4, ins = 11},
		reload_unloaded_chambered = {"fast", {{1,4}, {13,24}}, out = 4, ins = 7}},
	["famas"] = {reload = {"fast", {{1,22}}, out = 6, ins = 16},
		reload_empty = {"empty", {{1,26}}, out = 6, ins = 16, pull = 22, rel = 24},
		reload_empty_chambered = {"empty", {{1,21}}, out = 6, ins = 16},
		reload_unloaded_chambered = {"fast", {{1,4}, {11,22}}, out = 4, ins = 7}},
}
-- /RELOADS
-- his chest pouches (the steve mesh: three on the lower ribs, x = -3.25, 0, 3.25, front at y -4.4, z 30.9 to 34.7,
-- skinned about two thirds to the spine, one third to the chest): a point on them in the posed body
local function onChest(c, P, x, y, z)
	local S, at = c.S, K.fk(c.S, P)
	local function by(name)
		local b = S.i[name]
		local h = S.heads[b]
		return K.add(at[b], K.turn(P.r[b], {x - h[1], y - h[2], z - h[3]}))
	end
	return K.lerp(by("Spine"), by("Chest"), 0.35)
end
-- where the wrist is when the fingers are in the mouth of the pouch at x (+ = his left)
local function atPouch(c, P, x) return K.add(onChest(c, P, x, -4.6, 35.8), V(1.6, -2.2, 0)) end
local function mouth(c, P, x) return onChest(c, P, x, -4.6, 34.2) end
local function belt(c, P) return atPouch(c, P, 0) end
-- while the magazine or the shells are changed the gun is turned across his chest (muzzle to his left) and rolled so
-- its side faces up, to show it off from above. Degrees; w = how far into that turn
local function show(g) if CLASS[g[1]].two then return 42, 58 end return 58, 68 end
-- the gun held in close and tipped, ready for the left hand
local function loading(c, P, w, o)
	local g = A.guns[c.weapon]
	local long = g[1] ~= "pistol"
	o = o or {}
	local t = {f = (long and -0.5 or -2) * w, pitch = rad(o.pitch or -8) * w, yaw = rad(o.yaw or (long and -9 or -8)) * w,
		r = (long and 1.5 or 0.5) * w, roll = rad(o.roll or 20) * w, z = 0.5 * w, left = o.left, leftTip = o.leftTip}
	local cw = o.show or 0
	if cw > 0 and g then
		local yaw, roll = show(g)
		t.yaw, t.roll = t.yaw + (rad(yaw) - t.yaw) * cw, t.roll + (rad(roll) - t.roll) * cw
		t.f, t.r = t.f - 1.5 * cw, t.r - 0.5 * cw
	end
	K.pitch(c.S, P, "Head", rad(14) * w)
	hold(c, P, t)
	return g
end
local function magWell(c, P, g, dz) return gunPoint(P, g.mag[1] - 1, -0.5, g.mag[2] - 1.5 + (dz or 0)) end
local function rack(c, P, g, s)
	local f = (g[1] == "pistol") and 1 or 4
	return gunPoint(P, f - 4 * s, -1, 2.5)
end
-- left hand: off the gun, magazine out, to the belt, the new one in, then maybe work the action
local function magazine(c, P, p, out, chamber)
	local w = pulse(p, 0.0, 0.12, 0.9, 1.0)
	local g = loading(c, P, w, {show = pulse(p, 0.02, 0.16, 0.66, 0.84)})
	if not g then return end
	local support = handAt(c, P, "L")
	local well = magWell(c, P, g)
	local drop = K.add(well, V(-1, -3, -7))
	local at, mag = support, false
	if out and p < 0.3 then
		at = K.lerp(support, well, span(p, 0.04, 0.15))
		at = K.lerp(at, drop, span(p, 0.17, 0.3))
		mag = p > 0.16
	elseif p < 0.44 then
		at = K.lerp(out and drop or support, belt(c, P), span(p, out and 0.3 or 0.08, 0.42))
	elseif p < 0.66 then
		at = K.lerp(belt(c, P), K.add(well, V(0, -1, -4)), span(p, 0.44, 0.6))
		at = K.lerp(at, well, span(p, 0.6, 0.66))
		mag = true
	elseif chamber and p < 0.92 then
		at = K.lerp(well, rack(c, P, g, 0), span(p, 0.68, 0.76))
		at = K.lerp(at, rack(c, P, g, 1), pulse(p, 0.76, 0.82, 0.83, 0.86))
		at = K.lerp(at, support, span(p, 0.84, 0.92))
	else
		at = K.lerp(well, support, span(p, 0.66, chamber and 0.9 or 0.85))
	end
	hand(c, P, "L", at, K.add(at, V(2, 1.5, 0)))
	if mag then prop(c, P, "mag", K.add(at, V(1.5, 0.5, 0.5)), P.gun.r) end
end
-- the left hand through a magazine change, timed on the game's own events: the old magazine out and down into a chest
-- pouch, a fresh one drawn up out of another, into the gun, then the bolt or slide, back on the gun.
-- Returns the hand's place, the point its fingers go to, and the magazine {p, r} when it is out of the gun
local function handPath(c, P, g, seq, x, n, cw)
	local two = CLASS[g[1]].two                     -- pistols: held in both hands
	local home = two and gunPoint(P, -1.5, -2.0, -2.5) or gunPoint(P, (g.support or 1.5) - 2, -2.5, -2.0)
	local well = two and magWell(c, P, g) or gunPoint(P, g.mag[1] - 1, -2.8, g.mag[2] - 0.5)
	-- turned across the chest, the underside of the magazine is what the hand can get at
	if cw > 0 then well = K.lerp(well, gunPoint(P, g.mag[1] - 1, -1.0, g.mag[2] - (two and 1.2 or 2.0)), cw) end
	local function bolt(s)
		local f = two and 1 or c.weapon == "m4" and -1 or 4
		if c.weapon == "ak47" then return gunPoint(P, 4 - 5 * s, 2.8, -0.3) end      -- handle on the right: reach under
		return gunPoint(P, f - 4 * s, -0.5, 2.5)
	end
	local function fwd(at) return K.add(at, V(2, 1.5, 0)) end
	local keys = {{1, home, fwd(home)}}
	local function key(at, spot, tip)
		at = max(at, keys[#keys][1] + 0.6)
		keys[#keys + 1] = {at, spot, tip or fwd(spot)}
		return at
	end
	local out, ins, pull, rel = seq.out, seq.ins, seq.pull, seq.rel
	if not ins and c.action == "reload_insert" then ins = n - 1 end
	local tOut, tStow, tGrab, tDrawn, tIns
	if out then
		key(out - 1, well)
		tOut = key(out, well)
		local span_ = ins and ins - out or 8
		key(out + span_ * 0.18, K.add(well, V(-1, -3, -2)))
		tStow = key(out + span_ * 0.38, atPouch(c, P, 3.25), mouth(c, P, 3.25))
	end
	if ins then
		local from = tStow or 1
		local span_ = ins - (tOut or 1)
		tGrab = key(out and out + span_ * 0.56 or max(1.8, ins - 4), atPouch(c, P, 0), mouth(c, P, 0))
		local up = K.add(atPouch(c, P, 0), V(1.2, -0.5, 4))
		tDrawn = key(out and out + span_ * 0.74 or max(tGrab + 1, ins - 2.2), up)
		tIns = key(ins, well)
		key(ins + 1, well)
		if pull and pull - ins > 6 then
			local rest = gunPoint(P, g.mag[1] - 2, -2.5, g.mag[2] - 2)
			key(ins + 4, rest) key(pull - 3, rest)
		end
	end
	if pull then
		rel = rel or pull + 2
		key(pull - 0.5, bolt(0)) key(pull, bolt(0)) key(pull + (rel - pull) * 0.7, bolt(1)) key(rel, bolt(1)) key(rel + 0.8, bolt(0))
	elseif rel then
		key(rel - 1, bolt(0)) key(rel, bolt(0.3))
	end
	-- back on the gun by the last frame, whatever had to be squeezed in before it
	while #keys > 1 and keys[#keys][1] > n - 0.6 do keys[#keys] = nil end
	key(min(n - 0.5, keys[#keys][1] + 3), home)
	local at, tip = keys[#keys][2], keys[#keys][3]
	for i = 1, #keys - 1 do
		local a, b = keys[i], keys[i + 1]
		if x >= a[1] and x <= b[1] then
			local k = smooth((x - a[1]) / (b[1] - a[1]))
			at, tip = K.lerp(a[2], b[2], k), K.lerp(a[3], b[3], k)
			break
		end
	end
	-- the magazine: seated in the gun, carried in the fingers, or standing in a pouch
	local upright = P.r[c.S.i.Spine]
	local carried = K.mul(P.gun.r, K.axis({1, 0, 0}, rad(62)))
	local held = K.add(K.add(at, K.scale(K.norm(K.sub(tip, at)), 2.4)), {0, 0, 0.8})
	local seated = gunPoint(P, g.mag[1], 0, g.mag[2] - 0.5)
	local function inPouch(px) return onChest(c, P, px, -4.6, 33.4) end
	local mag
	local swap = tStow and tGrab and (tStow + tGrab) / 2
	if tOut and x >= tOut and x < (swap or tStow + 0.3) then
		local a = span(x, tOut, tOut + (tStow - tOut) * 0.4)
		local b = span(x, tStow - (tStow - tOut) * 0.35, swap or tStow)
		mag = {p = K.lerp(K.lerp(seated, held, a), inPouch(3.25), b), r = K.mix3(K.mix3(P.gun.r, carried, a), upright, b)}
	elseif tGrab and x >= (swap or tGrab - 0.6) and x < tIns + 0.6 then
		local a = span(x, tGrab, tGrab + (tDrawn - tGrab) * 0.9)
		local b = span(x, tDrawn + (tIns - tDrawn) * 0.35, tIns)
		mag = {p = K.lerp(K.lerp(inPouch(0), held, a), seated, b), r = K.mix3(K.mix3(upright, carried, a), P.gun.r, b)}
	end
	return at, tip, mag
end
-- the whole reload as the game's frames have it: the gun stays up and nearly on aim, the left hand goes to the
-- magazine, down to the belt, back, and works the action
local function likeGame(c, P, frames, seq)
	local g = A.guns[c.weapon]
	local list = {}                                       -- the sprite frames this action plays, in order
	if seq then
		for _, run in ipairs(seq[2]) do
			for f = run[1], run[2] do list[#list + 1] = frames[min(f, #frames)] end
		end
	else list = frames end
	local n = #list
	local x = clamp(c.p, 0, 1) * (n - 1)
	local i = floor(x)
	local a, b, k = list[i + 1], list[min(i + 2, n)], x - i
	local function v(j) return a[j] + (b[j] - a[j]) * k end
	-- where the game's first frame is, in our aim: the left hand's place on the gun
	local Q = K.copy(P)
	aimPose(c, Q)
	if not Q.gun then return false end
	local home = handAt(c, Q, "L")
	local yaw = rad(v(1))
	local long = CLASS[g[1]].two and 8 or 20
	local ease = pulse(c.p, 0.0, 0.08, 0.92, 1.0)
	K.pitch(c.S, P, "Head", rad(10) * ease)
	-- working the bolt: the gun cants a little and the left shoulder comes forward
	local rk = 0
	if seq and seq.pull then rk = pulse(x + 1, seq.pull - 2, seq.pull - 0.5, (seq.rel or seq.pull + 2) + 0.5, (seq.rel or seq.pull + 2) + 2) end
	if rk > 0 then twist(c, P, -rad(16) * rk) end
	-- turned across the chest from just before the magazine comes out until just after the fresh one is in
	local cw = 0
	if seq then
		local from = seq.out or seq.ins and seq.ins - 3
		local to = seq.ins and seq.ins + 0.5 or seq.out and seq.out + 4
		if not from and c.action == "reload_insert" then from, to = 1, n end
		if from then cw = pulse(x + 1, max(1, from - 2.5), max(1.8, from), to, to + 2.5) end
	else
		cw = pulse(c.p, 0.05, 0.22, 0.76, 0.94)
	end
	cw = cw * ease * (1 - rk)
	local sy, sr = show(g)
	local off = (CLASS[g[1]].two and clamp(v(3) - long * sin(yaw), -3, 3) or v(3) - long * sin(yaw)) * ease
	aimPose(c, P, {roll = rad(25) * rk + rad(sr) * cw, yaw = -yaw * (1 - cw) + rad(sy) * cw, f = v(2) * ease * (1 - cw) - 3.5 * cw,
		r = off * (1 - cw) + 0.5 * cw, z = -1.5 * ease, left = home})
	local function spot(row)
		if row[6] == 2 then return K.add(belt(c, P), V(0, -1, 1)) end
		local z = row[6] == 0 and -1 or -3.5
		return K.add(home, V(row[4], row[5], z))
	end
	local at, tip, mag
	if seq then
		at, tip, mag = handPath(c, P, g, seq, x + 1, n, cw)
	else
		at = K.lerp(spot(a), spot(b), k)
		-- at both ends exactly the hands of the aim
		at = K.lerp(gunPoint(P, (g.support or 1.5) - 2, -2.5, -2.0), at, ease)
		mag = (k < 0.5 and a or b)[7] == 1
		-- at the turned gun the hand works its underside; trips to the pouch stay as they are
		if (k < 0.5 and a or b)[6] ~= 2 then at = K.lerp(at, gunPoint(P, g.mag[1], -1.0, g.mag[2] - 1.0), cw) end
	end
	-- elbow out to the left and low, so the upper arm stays short from above and never folds over
	hand(c, P, "L", at, tip or K.add(at, V(2, 1.5, 0)), {0.75 - 0.45 * rk, 0.35, -0.8})
	local size = CLASS[g[1]].two and 1.0 or 1.3         -- a little over life size, or it disappears at the game's size
	if mag == true then mag = {p = K.add(at, V(1.5, 0, 1)), r = P.gun.r} end
	if mag then
		local big = {}
		for i = 1, 9 do big[i] = mag.r[i] * size end
		prop(c, P, "mag", mag.p, big)
	end
	return true
end
local function full(c, P, variant, out, chamber)
	local t = RELOADS[c.weapon]
	local seq = RELOAD_SEQ[c.weapon] and RELOAD_SEQ[c.weapon][c.action]
	if seq then variant = seq[1] end
	local frames = t and (t[variant] or t.fast)
	-- a magazine gun is only taken from the frames where the game has that very action
	if frames and (seq or not RELOAD_SEQ[c.weapon]) and likeGame(c, P, frames, seq) then return end
	magazine(c, P, c.p, out, chamber)
end
function ACT.reload(c, P) full(c, P, "fast", true, false) end
function ACT.reload_tac(c, P) full(c, P, "fast", true, false) end
function ACT.reload_empty(c, P) full(c, P, "empty", true, c.weapon ~= "sawedoff") end
function ACT.reload_empty_chambered(c, P) full(c, P, "fast", true, false) end
function ACT.reload_unloaded(c, P) full(c, P, "fast", false, true) end
function ACT.reload_unloaded_chambered(c, P) full(c, P, "fast", false, false) end
function ACT.reload_empty_unloaded(c, P) full(c, P, "empty", false, true) end
-- pistols reloaded in three parts
function ACT.reload_start(c, P)
	if c.weapon == "revolver" or c.weapon == "r700" then
		local w = span(c.p, 0, 0.6)
		local g = loading(c, P, w, c.weapon == "r700" and {roll = 35, pitch = 0, yaw = 35} or {roll = -65, pitch = -20, yaw = 40})
		if g and c.weapon == "r700" then
			local s = span(c.p, 0.45, 0.9)
			hand(c, P, "R", gunPoint(P, 0 - 4 * s, 3, 2), gunPoint(P, 3 - 4 * s, 1, 1), nil, span(c.p, 0.1, 0.4))
		elseif g then
			hand(c, P, "L", gunPoint(P, 2, -2.5, 0), gunPoint(P, 4, 1, 0))
		end
		return
	end
	if A.guns[c.weapon] and A.guns[c.weapon][1] == "shotgun" then
		local w = span(c.p, 0, 0.8)
		local g = loading(c, P, w, {roll = 18, pitch = 0, yaw = 0, show = w})
		if g then
			local at = K.lerp(handAt(c, P, "L"), belt(c, P), span(c.p, 0.3, 1))
			hand(c, P, "L", at, K.add(at, V(2, 2, 0)))
		end
		return
	end
	magazine(c, P, c.p * 0.44, true, false)
end
ACT.reload_start_empty, ACT.reload_full_start = ACT.reload_start, ACT.reload_start
function ACT.reload_insert(c, P)
	if c.weapon == "revolver" or c.weapon == "r700" then
		local g = loading(c, P, 1, c.weapon == "r700" and {roll = 35, pitch = 0, yaw = 35} or {roll = -65, pitch = -20, yaw = 40})
		if not g then return end
		if c.weapon == "r700" then hand(c, P, "R", gunPoint(P, -4, 3, 2), gunPoint(P, -1, 1, 1)) end
		local port = gunPoint(P, g.mag[1], -0.5, 1.5)
		local at = K.lerp(belt(c, P), port, pulse(c.p, 0.05, 0.55, 0.75, 1.0))
		hand(c, P, "L", at, K.add(at, V(2, 2, 0)))
		if c.p > 0.05 and c.p < 0.6 then prop(c, P, "shell", K.lerp(mouth(c, P, 0), K.add(at, V(1.5, 0.5, 1)), span(c.p, 0.05, 0.2)), P.gun.r) end
		return
	end
	magazine(c, P, 0.44 + c.p * 0.24, true, false)
end
function ACT.reload_speedloader(c, P) ACT.reload_insert(c, P) end
function ACT.reload_end(c, P)
	if c.weapon == "revolver" or c.weapon == "r700" then
		local w = 1 - span(c.p, 0.35, 1)
		local g = loading(c, P, w, c.weapon == "r700" and {roll = 35, pitch = 0, yaw = 35} or {roll = -65 + 85 * span(c.p, 0.05, 0.3), pitch = -20, yaw = 40})
		if g and c.weapon == "r700" then
			local s = span(c.p, 0.0, 0.35)
			hand(c, P, "R", gunPoint(P, -4 + 4 * s, 3, 2), gunPoint(P, -1 + 4 * s, 1, 1), nil, 1 - span(c.p, 0.45, 0.8))
		end
		return
	end
	magazine(c, P, 0.68 + c.p * 0.32, true, false)
end
ACT.reload_full_end = ACT.reload_end
function ACT.reload_end_empty(c, P) magazine(c, P, 0.66 + c.p * 0.34, true, true) end
function ACT.reload_cock(c, P)
	aimPose(c, P, {f = -3})
	if P.gun then
		local s = pulse(c.p, 0.1, 0.4, 0.55, 0.85)
		hand(c, P, "L", gunPoint(P, -3 - 1.5 * s, -0.5, 3), gunPoint(P, -1, 1, 2), nil, pulse(c.p, 0, 0.25, 0.75, 1))
	end
end
-- shotguns fed shell by shell
function ACT.reload_loop(c, P)
	local g = loading(c, P, 1, {roll = 18, pitch = 0, yaw = 0, show = 1})
	if not g then return end
	local port = gunPoint(P, g.mag[1], -1, -2)
	local at = K.lerp(belt(c, P), port, pulse(c.p, 0.1, 0.55, 0.7, 0.98))
	hand(c, P, "L", at, K.add(at, V(2, 2, 0)))
	if c.p > 0.08 and c.p < 0.65 then prop(c, P, "shell", K.lerp(mouth(c, P, 0), K.add(at, V(1.5, 0.5, 0.5)), span(c.p, 0.1, 0.25)), P.gun.r) end
end
function ACT.reload_finish(c, P)
	local w = 1 - span(c.p, 0.3, 1)
	local g = loading(c, P, w, {roll = 12, pitch = 0, yaw = 0, show = w})
	if g then
		local s = pulse(c.p, 0.25, 0.45, 0.55, 0.75)
		hand(c, P, "L", gunPoint(P, (g.support or 1.5) - 2 - 4 * s, -2.5, -2), gunPoint(P, (g.support or 1.5) - 4 * s, 2.5, -2))
	end
end
function ACT.slide_rack(c, P)
	local w = pulse(c.p, 0.0, 0.2, 0.75, 1.0)
	local g = loading(c, P, w, {roll = -10, pitch = -4, yaw = -8})
	if not g then return end
	local at = K.lerp(rack(c, P, g, 0), rack(c, P, g, 1), pulse(c.p, 0.3, 0.5, 0.55, 0.65))
	hand(c, P, "L", K.lerp(handAt(c, P, "L"), at, pulse(c.p, 0.05, 0.3, 0.65, 0.9)), K.add(at, V(1, 2.5, 0)))
end

---------------------------------------------------------------------------------------------- reaching for things
-- the hand goes to the thing (door, switch, item); the gun stays in the other one
local function reachFor(c, P, spot, w, ang, both)
	local k = A.guns[c.weapon] and CLASS[A.guns[c.weapon][1]]
	face(c, P, spot, ang, w)
	untwist(c, P)
	local armed = k and A.guns[c.weapon][1] ~= "item" and A.guns[c.weapon][1] ~= "knife"
	local q = armed and "L" or "R"
	if armed then hold(c, P, {one = true, turned = 0.3, pitch = rad(20) * w, z = -2 * w, f = -2 * w}) end
	if armed and A.guns[c.weapon][1] ~= "pistol" then q = "L" end
	untwist(c, P)
	within(c, P, q, spot, w)
	hand(c, P, q, spot, K.add(spot, V(3, 0, -0.5)), nil, w)
	if both then within(c, P, q == "L" and "R" or "L", K.add(spot, V(-1, q == "L" and 3 or -3, -1)), w) end
	if both then hand(c, P, q == "L" and "R" or "L", K.add(spot, V(-1, q == "L" and 3 or -3, -1)), nil, nil, w) end
end
function ACT.interact(c, P)
	local spot, far, ang = aimAt(c, V(17, -3, 30))
	reachFor(c, P, spot, pulse(c.p, 0.0, 0.4, 0.6, 1.0) * far, ang)
end
function ACT.take(c, P)
	-- drawing the weapon: from the hip up to the ready
	local u = span(c.p, 0.1, 0.85)
	hold(c, P, {f = -9 * (1 - u), z = -12 * (1 - u), pitch = rad(75) * (1 - u), one = c.p < 0.5})
end
function ACT.take_item(c, P)
	local spot, far, ang = aimAt(c, V(16, -3, 6))
	local w = pulse(c.p, 0.0, 0.42, 0.55, 1.0) * far
	reachFor(c, P, spot, w, ang)
	if c.p > 0.5 and c.p < 0.9 then prop(c, P, "item", K.add(handAt(c, P, A.guns[c.weapon] and c.weapon ~= "unarmed" and "L" or "R"), V(2, 0, 0))) end
end
ACT.crawl_take_item, ACT.crawl_interact = ACT.take_item, ACT.interact
function ACT.holster_pistol(c, P)
	local u = span(c.p, 0.05, 0.75)
	c.weapon = c.weapon or "p89"
	hold(c, P, {f = -10 * u, z = -13 * u, pitch = rad(85) * u, one = true})
	if c.p > 0.8 then P.gun = nil end
end

---------------------------------------------------------------------------------------------- hitting and throwing
function ACT.melee(c, P)
	local p = c.p
	local back, hit = pulse(p, 0, 0.28, 0.3, 0.5), pulse(p, 0.3, 0.5, 0.6, 1.0)
	local g = A.guns[c.weapon]
	twist(c, P, rad(-30) * back + rad(35) * hit)
	lean(c, P, rad(14) * hit - rad(4) * back)
	if g and CLASS[g[1]] and g[1] ~= "item" and g[1] ~= "knife" then
		hold(c, P, {f = -5 * back + 6 * hit, r = 5 * back - 6 * hit, z = 3 * back, yaw = rad(-55) * back + rad(65) * hit, roll = rad(40) * hit, turned = 1})
	else
		local sm = shoulders(c, P)
		local at = K.add(sm, V(4 - 9 * back + 17 * hit, 9 + 3 * back - 9 * hit, -5 + 3 * hit))
		hand(c, P, "R", at, K.add(at, V(3, -1, 0)))
		local l = K.add(sm, V(9, -5, -4))
		hand(c, P, "L", l, K.add(l, V(3, 1, 0)))
		if c.weapon == "tknife" then prop(c, P, "knife", K.add(at, V(2, 0, 0))) end
		if c.weapon == "medkit" or c.weapon == "painkillers" or c.weapon == "mine" then prop(c, P, c.weapon, K.add(at, V(2, 0, 0))) end
	end
end
local function throwing(c, P)
	local p = c.p
	local back, go = pulse(p, 0, 0.35, 0.42, 0.55), pulse(p, 0.42, 0.56, 0.7, 1.0)
	twist(c, P, rad(-40) * back + rad(25) * go)
	lean(c, P, -rad(12) * back + rad(20) * go)
	local sm = shoulders(c, P)
	local at = K.add(sm, V(2 - 12 * back + 16 * go, 10 - 2 * go, -6 + 14 * back + 6 * go))
	hand(c, P, "R", at, K.add(at, V(2 - 4 * back + 2 * go, 0, 2 * back)), {-1, 0.5, -0.4})
	local l = K.add(sm, V(8 + 5 * back - 6 * go, -7, -3))
	hand(c, P, "L", l, K.add(l, V(3, 0, 0)))
	if p < 0.52 then prop(c, P, c.weapon == "tknife" and "knife" or "grenade", K.add(at, V(1, 0, 1.5))) end
end
ACT.throw, ACT.throw_grenade = throwing, throwing
function ACT.rethrow_grenade(c, P)
	local down = pulse(c.p, 0, 0.3, 0.32, 0.5)
	if c.p < 0.4 then
		local spot = V(12, 4, 5)
		face(c, P, spot, 0, down)
		hand(c, P, "R", spot, nil, nil, down)
	else
		c.p = 0.2 + (c.p - 0.4) / 0.6 * 0.8
		throwing(c, P)
	end
end
local function kick(c, P, spot, w)
	lean(c, P, -rad(12) * w)
	foot(c, P, "R", spot, w)
	local sm = shoulders(c, P)
	for _, q in ipairs({"L", "R"}) do
		local at = K.add(sm, V(3, q == "L" and -12 or 12, -8))
		hand(c, P, q, at, nil, nil, w * 0.8)
	end
end
function ACT.kick_door(c, P)
	local back, hit = pulse(c.p, 0, 0.3, 0.34, 0.5), pulse(c.p, 0.34, 0.5, 0.6, 0.95)
	if back > 0 then foot(c, P, "R", V(-3, 4, 14), back) lean(c, P, rad(8) * back) end
	if hit > 0 then kick(c, P, V(19, 2, 18), hit) end
end
ACT.kick_torso = ACT.kick_door
function ACT.kick_legs(c, P)
	local back, hit = pulse(c.p, 0, 0.3, 0.34, 0.5), pulse(c.p, 0.34, 0.5, 0.6, 0.95)
	if back > 0 then foot(c, P, "R", V(-4, 8, 8), back) end
	if hit > 0 then kick(c, P, V(17, -1, 7), hit) end
end
function ACT.kick_floor(c, P) kick(c, P, V(12, 3, 3), pulse(c.p, 0.1, 0.5, 0.6, 1)) end

---------------------------------------------------------------------------------------------- takedowns
local NECK = V(12, 0, 39)
local function neck(c) local t = c.target if t then return t end return NECK end
function ACT.choke_goon(c, P)
	local n = neck(c)
	local w = span(c.p, 0, 0.12)
	local pull = 0.5 + 0.5 * sin(c.t * 5)
	lean(c, P, -rad(9) * w)
	K.crouch(c.S, P, 2 * w, 0)
	-- right arm across the throat from his right side, left hand locking it
	within(c, P, "R", K.add(n, V(1.5 - pull, -4, 0)), w)
	within(c, P, "L", K.add(n, V(-2 - pull, 1.5, 2)), w)
	hand(c, P, "R", K.add(n, V(1.5 - pull, -4, 0)), K.add(n, V(1, -8, 0)), {-1, -0.2, -0.3}, w)
	hand(c, P, "L", K.add(n, V(-2 - pull, 1.5, 2)), K.add(n, V(1, 4, 2)), {1, 0.1, -0.3}, w)
end
function ACT.kill_goon(c, P)
	local n = neck(c)
	local w = pulse(c.p, 0.0, 0.18, 0.85, 1.0)
	local stab = pulse(c.p, 0.25, 0.4, 0.5, 0.62)
	hand(c, P, "L", K.add(n, V(1.5, -1, 3)), K.add(n, V(2, 3, 3)), nil, w)
	local at = K.add(n, V(-4 + 4 * stab, 6 - 7 * stab, -1))
	hand(c, P, "R", at, K.add(at, V(1, -3, 0)), nil, w)
	if w > 0.3 then prop(c, P, "knife", K.add(at, V(1, -1.5, 0)), K.axis({0, 0, 1}, rad(-70))) end
	twist(c, P, rad(-15) * stab)
end
function ACT.finish_off(c, P)
	local spot = c.target or V(14, 0, 6)
	local w = pulse(c.p, 0.0, 0.35, 0.7, 1.0)
	face(c, P, spot, 0, w)
	local up = pulse(c.p, 0.1, 0.4, 0.46, 0.66)
	within(c, P, "R", spot, w * (1 - 0.8 * up))
	-- raised in front of him: a straight line to the shoulder would fold the elbow through itself
	local at = K.add(K.lerp(spot, V(11, 9, 41), up), V(7 * sin(up * pi), 0, 0))
	hand(c, P, "R", at, K.add(at, V(3, 0, -2)), {-1, 0.3, 0.3}, w)
	prop(c, P, "knife", K.add(at, V(2, 0, -1)), K.axis({1, 0, 0}, rad(50)))
end
function ACT.grab_body(c, P)
	local spot, far, ang = aimAt(c, V(14, 0, 5))
	local w = pulse(c.p, 0.0, 0.4, 0.6, 1.0) * far
	reachFor(c, P, spot, w, ang, true)
end
-- a body over the right shoulder: the right arm holds its legs, the left swings free
function ACT.carry_body(c, P)
	lean(c, P, rad(7))
	K.pitch(c.S, P, "Head", rad(-4))
	local sm = shoulders(c, P)
	local at = K.add(sm, V(10, 4, -9))
	hand(c, P, "R", at, K.add(at, V(2, -3, 1)), {-1, 0.2, -0.6})
end

-- the one being choked, seen from his side: hands at the arm round his throat, head back, feet fighting
local function choked(c, P, w)
	lean(c, P, -rad(14) * w)
	K.pitch(c.S, P, "Head", -rad(16) * w)
	K.crouch(c.S, P, 3 * w, 2 * w)
	local at = K.fk(c.S, P)
	local n = at[c.S.i["Neck"]]
	local j = sin(c.t * 11) * w
	hand(c, P, "L", K.add(n, V(4, -3 - j, -1)), K.add(n, V(4, 1, 0)), {1, 0.3, -0.6}, w)
	hand(c, P, "R", K.add(n, V(4, 3 - j, -1)), K.add(n, V(4, -1, 0)), {-1, 0.3, -0.6}, w)
	foot(c, P, "L", K.add(at[c.S.i["Foot.L"]], V(3 * j, 0, max(0, j) * 3)), w)
	foot(c, P, "R", K.add(at[c.S.i["Foot.R"]], V(-3 * j, 0, max(0, -j) * 3)), w)
end
function ACT.receive_choke(c, P) choked(c, P, span(c.p, 0, 0.6)) end
function ACT.choked(c, P) choked(c, P, 1) end
function ACT.receive_kill(c, P)
	local w = span(c.p, 0.15, 0.45)
	lean(c, P, -rad(22) * w)
	K.pitch(c.S, P, "Head", -rad(30) * w)
	local sm = shoulders(c, P)
	hand(c, P, "R", K.add(sm, V(8, 3, 4)), K.add(sm, V(6, 0, 4)), nil, pulse(c.p, 0.1, 0.35, 0.6, 1))
	hand(c, P, "L", K.add(sm, V(6, -9, -6)), nil, nil, w)
	K.crouch(c.S, P, 10 * span(c.p, 0.5, 1), 3 * w)
end
function ACT.throat_cut(c, P)
	local w = span(c.p, 0, 0.25)
	K.pitch(c.S, P, "Head", -rad(25) * w + rad(45) * span(c.p, 0.45, 1))
	local at = K.fk(c.S, P)
	local n = at[c.S.i["Neck"]]
	hand(c, P, "L", K.add(n, V(4, -1, -1)), K.add(n, V(4, 3, 0)), nil, w)
	hand(c, P, "R", K.add(n, V(4, 1.5, -2)), K.add(n, V(4, -3, -1)), nil, w)
	K.crouch(c.S, P, 13 * span(c.p, 0.4, 1), 3 * w)
	lean(c, P, rad(25) * span(c.p, 0.6, 1))
end

---------------------------------------------------------------------------------------------- falling, lying, getting up
local function flail(c, P, w, up)
	local sm = shoulders(c, P)
	for _, q in ipairs({"L", "R"}) do
		local at = K.add(sm, V(up and 8 or 2, q == "L" and -13 or 13, -3))
		hand(c, P, q, at, nil, nil, w)
	end
end
function ACT.knockdown_back(c, P) local w = span(c.p, 0.05, 0.75) flail(c, P, pulse(c.p, 0, 0.2, 0.55, 1), true) lie(c, P, true, w) end
function ACT.knockdown_forward(c, P) local w = span(c.p, 0.05, 0.75) flail(c, P, pulse(c.p, 0, 0.2, 0.55, 1), true) lie(c, P, false, w) end
function ACT.knockdown_side(c, P) local w = span(c.p, 0.05, 0.75) flail(c, P, pulse(c.p, 0, 0.2, 0.55, 1), true) lie(c, P, true, w, 1) end
local function getUp(c, P, up, side)
	local w = 1 - span(c.p, 0.1, 0.9)
	-- push up on the hands, a knee under him, then stand
	local mid = pulse(c.p, 0.25, 0.5, 0.65, 0.95)
	K.crouch(c.S, P, 9 * mid, 0)
	lean(c, P, rad(35) * mid)
	local sm = shoulders(c, P)
	hand(c, P, "R", K.add(sm, V(10, 8, -22)), nil, nil, mid)
	lie(c, P, up, w, side)
end
function ACT.knockdown_getup_back(c, P) getUp(c, P, true) end
function ACT.knockdown_getup_forward(c, P) getUp(c, P, false) end
function ACT.knockdown_getup_side(c, P) getUp(c, P, true, 1) end
ACT.wake_up, ACT.regain_consciousness = ACT.knockdown_getup_back, ACT.knockdown_getup_back
ACT.pass_out, ACT.knockout = ACT.knockdown_back, ACT.knockdown_forward
function ACT.dead(c, P) flail(c, P, 0.7, false) lie(c, P, true, 1) end
ACT.lying_bloodied, ACT.hospitalbed_idle = ACT.dead, ACT.dead
function ACT.death(c, P) ACT.knockdown_back(c, P) end
function ACT.receive_shot(c, P)
	local w = pulse(c.p, 0, 0.15, 0.3, 1)
	lean(c, P, -rad(20) * w)
	twist(c, P, rad(25) * w)
	local sm = shoulders(c, P)
	hand(c, P, "L", K.add(sm, V(6, 0, -8)), nil, nil, w)
end

---------------------------------------------------------------------------------------------- on the belly
local function proneBase(c, P, speed)
	lie(c, P, false, 1)
	local S = c.S
	-- chest off the floor, head up to look ahead, legs a little apart
	K.pitch(S, P, "Spine", -rad(8))
	K.pitch(S, P, "Chest", -rad(10))
	K.pitch(S, P, "Neck", -rad(25))
	K.pitch(S, P, "Head", -rad(35))
	local s = speed > 3 and sin(c.phase * 2 * pi) or 0
	-- the knee drawn up and out is the one opposite the hand that reaches
	local l, r = max(0, -s), max(0, s)
	K.yaw(S, P, "UpperLeg.L", rad(10) + rad(40) * l)
	K.yaw(S, P, "UpperLeg.R", -rad(10) - rad(40) * r)
	K.yaw(S, P, "LowerLeg.L", -rad(65) * l)
	K.yaw(S, P, "LowerLeg.R", rad(65) * r)
	K.yaw(S, P, "Chest", -rad(9) * s)
	K.yaw(S, P, "Head", rad(9) * s)
	return s
end
local function elbows(c, P, s)          -- crawling: hands reach forward in turn, lifted on the way
	local sm = shoulders(c, P)
	local swing = s ~= 0 and cos(c.phase * 2 * pi) or 0
	for _, q in ipairs({"L", "R"}) do
		local side = q == "L" and -1 or 1
		local at = V(-sm[2] + 7 + 7 * s * -side, side * 6, 2 + 3 * max(0, swing * -side))
		hand(c, P, q, at, K.add(at, V(3, -side, 0)), {side == 1 and -1 or 1, 0.4, 0.2})
	end
end
local function prone(c, P)
	-- the game's walk animation is the crawl (also played while he turns on the spot)
	local moving = c.action == "walk"
	local s = proneBase(c, P, moving and 10 or 0)
	local g = A.guns[c.weapon]
	local action = c.action
	if action == "idle_breathe" then action = "idle" end
	local armed = g and CLASS[g[1]] and g[1] ~= "item" and g[1] ~= "knife"
	if not armed or moving then
		elbows(c, P, s)
		if armed and moving then      -- dragging the gun along in the right hand
			local h = handAt(c, P, "R")
			P.gun = {r = K.axis({0, 1, 0}, rad(35)), p = K.add(h, V(1, 0, 0.5)), name = c.weapon}
		end
		if g and not armed and action ~= "idle" then
			prop(c, P, c.weapon == "tknife" and "knife" or c.weapon, K.add(handAt(c, P, "R"), V(1.5, 0, 1)))
		end
	end
	if armed and not moving then
		local sm = shoulders(c, P)
		local fire = action == "fire" and (c.p < 0.15 and c.p / 0.15 or (1 - c.p) ^ 2) or 0
		local grip = V(-sm[2] + 9 - 2 * fire, 1.5, 6)
		local rot = K.axis({1, 0, 0}, -rad(10) * fire)
		local reloading = action:find("^reload") or action == "slide_rack"
		if reloading then
			local w = pulse(c.p, 0, 0.15, 0.85, 1)
			if action == "reload_loop" or action == "reload_insert" then w = 1 end
			rot = K.axis({0, 1, 0}, rad(55) * w)
			grip = K.add(grip, V(-2 * w, 0, 1.5 * w))
		end
		P.gun = {r = rot, p = grip, name = c.weapon}
		hand(c, P, "R", gunPoint(P, -2.5, 1, -1.5), gunPoint(P, 1.5, 0, -1.5), {-1, 0.2, -0.2})
		local left = g.support and gunPoint(P, g.support - 2, -2.5, -2) or gunPoint(P, -1.5, -2, -2.5)
		if reloading then
			local u = action == "reload_loop" or action == "reload_insert"
			local k = u and pulse(c.p, 0.1, 0.55, 0.7, 0.98) or pulse(c.p, 0.1, 0.3, 0.35, 0.55)
			local well = gunPoint(P, g.mag[1] - 1, -0.5, g.mag[2] - 1)
			local pouch = V(-sm[2] + 2, -8, 3)
			left = K.lerp(left, pouch, k)
			left = K.lerp(left, well, pulse(c.p, 0.45, 0.62, 0.7, 0.9))
			if c.p > 0.4 and c.p < 0.65 then prop(c, P, (action == "reload_loop" or action == "reload_insert") and "shell" or "mag", K.add(left, V(1, 0, 0.5))) end
		end
		hand(c, P, "L", left, K.add(left, V(2, 2, 0)), {1, 0.2, -0.2})
	end
	if action == "interact" or action == "take_item" or action == "use" then
		local w = pulse(c.p, 0, 0.4, 0.6, 1)
		local spot = c.target or V(22, -3, action == "take_item" and 2 or 8)
		hand(c, P, "L", action == "use" and V(8, 1, 9) or spot, nil, nil, w)
		if action == "use" then prop(c, P, c.weapon or "item", K.add(handAt(c, P, "L"), V(1, 0, 0.5))) end
	elseif action == "melee" or action == "throw" then
		local back, hit = pulse(c.p, 0, 0.3, 0.35, 0.5), pulse(c.p, 0.35, 0.5, 0.65, 1)
		local sm = shoulders(c, P)
		local at = V(-sm[2] + 4 - 4 * back + 12 * hit, 9 - 6 * hit, 6 + 8 * back)
		hand(c, P, "R", at, nil, nil, max(back, hit))
		P.gun = P.gun and {r = K.axis({0, 0, 1}, rad(50) * hit), p = K.add(at, V(1, 0, 0)), name = c.weapon} or nil
	elseif action == "take" then
		local u = span(c.p, 0.1, 0.9)
		if P.gun then P.gun.p = K.add(P.gun.p, V(-10 * (1 - u), 6 * (1 - u), -2 * (1 - u))) hand(c, P, "R", gunPoint(P, -2.5, 1, -1.5)) end
	end
end
function ACT.crawl_floor(c, P) elbows(c, P, proneBase(c, P, 10)) end
ACT.crawl = ACT.crawl_floor
ACT.enter_vent_crawl, ACT.leave_vent_crawl = ACT.crawl_floor, ACT.crawl_floor
function ACT.crawl_idle(c, P)
	K.pitch(c.S, P, "Head", rad(3) * sin(c.t * 1.7))
	elbows(c, P, proneBase(c, P, 0))
	K.pitch(c.S, P, "Chest", -rad(2) * sin(c.t * 1.7))          -- breathing
end
function ACT.crawl_interact(c, P) c.action = "interact" prone(c, P) end
function ACT.crawl_take_item(c, P) c.action = "take_item" prone(c, P) end
-- u: 0 standing, 1 flat. Down to the knees with the hands to the floor, then out onto the belly (ends as crawl_idle)
local function down(c, P, u)
	local S = c.S
	local kneel, flat = K.copy(P), K.copy(P)
	K.crouch(S, kneel, 13, 0)
	lean(c, kneel, rad(50))
	local sm = shoulders(c, kneel)
	for _, q in ipairs({"L", "R"}) do
		hand(c, kneel, q, V(-sm[2] + 9, q == "L" and -7 or 7, 4))
	end
	elbows(c, flat, proneBase(c, flat, 0))
	local Q = K.mix(S, K.mix(S, P, kneel, span(u, 0, 0.45)), flat, span(u, 0.4, 1))
	for k, v in pairs(Q) do P[k] = v end
	if c.held then          -- the gun stays with him on the way down and up
		P.gun = {r = K.axis({0, 1, 0}, rad(35) * u), p = K.add(handAt(c, P, "R"), V(1, 0, 0.5)), name = c.held}
	end
end
function ACT.crawl_enter(c, P) down(c, P, span(c.p, 0, 1)) end
function ACT.crawl_leave(c, P) down(c, P, 1 - span(c.p, 0, 1)) end
function ACT.enter_vent(c, P) down(c, P, span(c.p, 0.25, 1)) end
function ACT.leave_vent(c, P) down(c, P, 1 - span(c.p, 0, 0.75)) end

---------------------------------------------------------------------------------------------- climbing
-- c.ledge = {d = how far ahead the middle of the wall is (negative once over it), h = its height, t = how thick}
-- The game moves him from 12 px before the near face to 18 px past the far one, by the square of the time.
-- The motion is the animation pack's own one-handed vault (UAL2 ClimbUp_1m, base.vault; vault_m = the other hand).
-- Only two things are changed: the planting hand goes onto the real top, and the whole body is lifted and tipped about
-- that shoulder so the legs clear it
local LEDGE = {low = 23, high = 54, t = 16}                  -- 85 and 200 of the game's height units; a tile
A.LEDGE = LEDGE
-- found by search on the bench: lift, tip toward the planting hand, when they come and go, when the hand is down
local VAULT = {lift = 1, roll = 45, a = 0.24, b = 0.6, c = 0.85, d = 1, on = 0.08, full = 0.3, off = 0.66, gone = 0.79, side = 9}
A.VAULT = VAULT
local function vault(c, P, high)
	local S, V_ = c.S, VAULT
	local clips = c.base.vault
	if not clips then return end
	local H = c.ledge and c.ledge.h or (high and LEDGE.high or LEDGE.low)
	local half = (c.ledge and c.ledge.t or LEDGE.t) / 2
	local d0, d1 = 12 + half, 18 + half
	local d = c.ledge and c.ledge.d or d0 - (d0 + d1) * c.p * c.p
	local v = math.sqrt(clamp((d0 - d) / (d0 + d1), 0, 1))        -- how far through the climb's time
	-- the other hand leads when he arrives on the other foot
	local other = (c.phase or 0) % 1 >= 0.5 and c.base.vault_m ~= nil
	local clip = other and c.base.vault_m or clips
	local q, side = other and "R" or "L", other and 1 or -1       -- side: toward the planting hand, + = his right
	local f = v * (#clip - 1)
	local i = min(floor(f), #clip - 2)
	local Q = K.mix(S, K.fromMatrices(S, clip[i + 1]), K.fromMatrices(S, clip[i + 2]), f - i)
	P.t, P.r, P.gun, P.prop = Q.t, Q.r, nil, nil
	local up = span(v, V_.a, V_.b) * (1 - span(v, V_.c, V_.d))
	local over = max(0, H - LEDGE.low)                            -- a high wall: the whole body that much higher
	P.t = {P.t[1], P.t[2], P.t[3] + V_.lift * up + over * span(v, 0, V_.b) * (1 - span(v, V_.c, 1))}
	local pivot = K.fk(S, P)[S.i["UpperArm." .. q]]
	local tip = rad(V_.roll) * up * side
	K.turnAll(S, P, K.axis({0, 1, 0}, -tip), pivot)               -- the legs swing up and out, away from the hand
	K.roll(S, P, "Neck", tip * 0.6)                               -- he keeps looking ahead, head up
	local on = span(v, V_.on, V_.full) * (1 - span(v, V_.off, V_.gone))
	if on > 0.001 then
		local at = K.fk(S, P)
		local sh, elbow, hd = at[S.i["UpperArm." .. q]], at[S.i["ForeArm." .. q]], at[S.i["Hand." .. q]]
		local spot = V(d, side * V_.side, H + 1)                   -- on the middle of the top: a fixed spot of the world
		local goal = K.lerp(hd, spot, on)
		local pole = K.sub(elbow, K.scale(K.add(sh, hd), 0.5))     -- the elbow stays on the clip's side
		local short = K.len(K.sub(goal, sh)) - K.reach(S, q) * 0.98
		if short > 0 then P.t = K.add(P.t, K.scale(K.norm(K.sub(goal, sh)), short * on)) end       -- the body comes to it
		hand(c, P, q, goal, K.add(goal, V(3, 0, -0.5)), pole, min(1, on * 3))
	end
end
function ACT.climb_over_wall(c, P) vault(c, P, false) end
function ACT.climb_over_high_wall(c, P) vault(c, P, true) end

---------------------------------------------------------------------------------------------- the rest of what he does
local function mouth(c, P, what, w, q)
	q = q or "R"
	local at = K.fk(c.S, P)[c.S.i["Head"]]
	local spot = K.add(at, V(5, q == "R" and 1 or -1, 1))
	hand(c, P, q, spot, K.add(spot, V(-2, -2, 2)), {q == "R" and -1 or 1, 0.4, -0.9}, w)
	prop(c, P, what, K.add(spot, V(0, 0, 0.5)), K.axis({1, 0, 0}, -rad(60) * w))
end
function ACT.drink(c, P) local w = pulse(c.p, 0, 0.3, 0.75, 1) K.pitch(c.S, P, "Head", -rad(18) * w) mouth(c, P, "bottle", w) end
ACT.gesture_drink = ACT.drink
function ACT.use_inhaler(c, P) mouth(c, P, "inhaler", span(c.p, 0, 0.8)) end
function ACT.use_inhaler_loop(c, P) K.pitch(c.S, P, "Head", -rad(6) * sin(c.p * pi)) mouth(c, P, "inhaler", 1) end
function ACT.use_inhaler_finish(c, P) mouth(c, P, "inhaler", 1 - span(c.p, 0.2, 1)) end
ACT.use_inhaler_last_finish = ACT.use_inhaler_finish
function ACT.use(c, P)
	local w = pulse(c.p, 0, 0.25, 0.8, 1)
	if c.weapon == "painkillers" then K.pitch(c.S, P, "Head", -rad(20) * pulse(c.p, 0.3, 0.45, 0.6, 0.75)) return mouth(c, P, "painkillers", w) end
	if c.weapon == "mine" then return ACT.plant_bomb(c, P) end
	-- bandaging the left arm / side
	lean(c, P, rad(12) * w)
	K.pitch(c.S, P, "Head", rad(18) * w)
	local at = K.fk(c.S, P)
	local chest = at[c.S.i["Chest"]]
	local s = sin(c.t * 9)
	local l = K.add(chest, V(10, -3, -2))
	hand(c, P, "L", l, K.add(l, V(3, 3, 0)), nil, w)
	local r = K.add(l, V(1 + 2 * cos(c.t * 9), 3, 2 * s))
	hand(c, P, "R", r, K.add(r, V(1, -3, 0)), nil, w)
	prop(c, P, "medkit", K.add(r, V(1, -1, 0)))
end
function ACT.plant_bomb(c, P)
	local spot, far, ang = aimAt(c, V(15, 0, 5))
	local w = pulse(c.p, 0.0, 0.3, 0.75, 1.0) * far
	reachFor(c, P, spot, w, ang, true)
	if c.p < 0.8 then prop(c, P, "mine", K.add(handAt(c, P, "R"), V(1.5, -1, -0.5))) end
end
local function lockpick(c, P, w, jiggle)
	local spot, far, ang = aimAt(c, V(15, 0, 24))
	w = w * far
	K.crouch(c.S, P, 9 * w, 2 * w)
	lean(c, P, rad(16) * w)
	twist(c, P, ang * 0.5 * w)
	local s = jiggle * sin(c.t * 14)
	within(c, P, "R", K.add(spot, V(-1, 2, 0)), w)
	within(c, P, "L", K.add(spot, V(-1, -2.5, -1)), w)
	hand(c, P, "R", K.add(spot, V(-1, 2, 0.6 * s)), K.add(spot, V(2, 0, 0)), nil, w)
	hand(c, P, "L", K.add(spot, V(-1, -2.5 + 0.5 * s, -1)), K.add(spot, V(2, -1, -1)), nil, w)
end
function ACT.lockpick_enter(c, P) lockpick(c, P, span(c.p, 0, 1), 0) end
function ACT.lockpick_loop(c, P) lockpick(c, P, 1, 1) end
function ACT.lockpick_finish(c, P) lockpick(c, P, 1 - span(c.p, 0.2, 1), 0) end
function ACT.knock(c, P)
	local spot, far = aimAt(c, V(17, 3, 36))
	local tap = abs(sin(c.p * pi * 3))
	within(c, P, "R", spot, far)
	hand(c, P, "R", K.add(spot, V(-4 * tap, 0, 0)), K.add(spot, V(0, -2, 1)), nil, far)
end
ACT.knock_repeat = ACT.knock
function ACT.vomit(c, P)
	local w = pulse(c.p, 0, 0.2, 0.85, 1)
	local heave = sin(c.p * pi * 6)
	lean(c, P, rad(38 + 8 * heave) * w)
	K.pitch(c.S, P, "Head", rad(20) * w)
	K.crouch(c.S, P, 4 * w, 2 * w)
	local at = K.fk(c.S, P)
	local belly = at[c.S.i["Spine"]]
	hand(c, P, "R", K.add(belly, V(6, 1, 0)), K.add(belly, V(6, -3, 0)), nil, w)
	hand(c, P, "L", K.add(belly, V(8, -8, -8)), nil, nil, w)
end
function ACT.enter_closet(c, P)
	twist(c, P, rad(30) * sin(c.p * pi))
	K.crouch(c.S, P, 3 * sin(c.p * pi), 0)
end
function ACT.walk_in_manhole(c, P) K.crouch(c.S, P, 14 * span(c.p, 0.1, 1), 0) lean(c, P, rad(20) * span(c.p, 0.1, 1)) end

---------------------------------------------------------------------------------------------- talking
-- {right: f, r, z; left: f, r, z; head nod; head shake; how fast the hand moves} relative to the shoulders
local function hands(c, P, r, l, w)
	local sm = shoulders(c, P)
	if r then local at = K.add(sm, V(r[1], r[2], r[3])) hand(c, P, "R", at, K.add(at, V(3, 0, 0.5)), {-1, 0.4, -0.8}, w) end
	if l then local at = K.add(sm, V(l[1], l[2], l[3])) hand(c, P, "L", at, K.add(at, V(3, 0, 0.5)), {1, 0.4, -0.8}, w) end
end
local CALM = {
	{{12, 6, -9}, nil, nod = 0.4}, {nil, {12, -6, -9}, nod = 0.4}, {{11, 9, -7}, {11, -9, -7}, open = true}, {{9, 3, -4}, nil, chop = true},
	{{13, 7, -11}, {8, -8, -13}, shake = 0.5}, {{8, 4, 2}, nil, nod = 0.8}, {{10, 12, -10}, {10, -12, -10}, open = true, shake = 0.3}, {{14, 2, -6}, nil, chop = true},
}
local function gesture(c, P, g)
	local w = pulse(c.p, 0, 0.22, 0.75, 1)
	local beat = sin(c.p * pi * 4)
	local function move(v, s) if not v then return nil end return {v[1] + (g.chop and 3 * beat or beat), v[2] + (g.open and 2 * s * beat or 0), v[3] + 1.5 * beat} end
	hands(c, P, move(g[1], 1), move(g[2], -1), w)
	K.pitch(c.S, P, "Head", rad(14) * (g.nod or 0) * sin(c.p * pi * 4) * w)
	K.yaw(c.S, P, "Head", rad(22) * (g.shake or 0) * sin(c.p * pi * 5) * w)
end
for i = 1, 8 do ACT["gesture_calm_" .. i] = function(c, P) gesture(c, P, CALM[i]) end end
for i = 1, 6 do ACT["gesture_" .. i] = function(c, P) gesture(c, P, CALM[i]) end end
function ACT.gesture_calm_yes(c, P) K.pitch(c.S, P, "Head", rad(22) * abs(sin(c.p * pi * 3))) K.pitch(c.S, P, "Neck", rad(8) * abs(sin(c.p * pi * 3))) end
function ACT.gesture_calm_no(c, P) K.yaw(c.S, P, "Head", rad(34) * sin(c.p * pi * 4) * sin(c.p * pi)) end
for i = 1, 5 do
	ACT["gesture_mk23_interrogate_" .. i] = function(c, P)
		c.weapon = "mk23"
		local w = pulse(c.p, 0, 0.2, 0.8, 1)
		local s = sin(c.p * pi * (2 + i % 3))
		aimPose(c, P, {one = true, pitch = rad(4 * i - 8 + 9 * s) * w, yaw = rad((i - 3) * 7 + 6 * s) * w, f = 2 * s * w})
		local sm = shoulders(c, P)
		local l = K.add(sm, V(5 + (i % 2) * 6, -10 + i, -10 + (i % 3) * 3 + s))
		hand(c, P, "L", l, K.add(l, V(3, 0, 0)), nil, w)
		K.pitch(c.S, P, "Head", rad(8) * s * w)
	end
	ACT["gesture_m4_" .. i] = function(c, P)
		c.weapon = "m4"
		local w = pulse(c.p, 0, 0.2, 0.8, 1)
		local s = sin(c.p * pi * (2 + i % 3))
		hold(c, P, {pitch = rad(14 + 6 * s) * w, yaw = rad((i - 3) * 10) * w, one = i > 2})
		if i > 2 then
			local sm = shoulders(c, P)
			local l = K.add(sm, V(10, -8 - 2 * s, -6 + 3 * s))
			hand(c, P, "L", l, K.add(l, V(3, 0, 0)), nil, w)
		end
		K.yaw(c.S, P, "Head", rad(10) * s * w)
	end
end
local function phoneArm(c, P, w)
	local at = K.fk(c.S, P)[c.S.i["Head"]]
	local ear = K.add(at, V(0.5, 4.5, 1))
	hand(c, P, "R", K.add(ear, V(0, 1.5, -2)), K.add(ear, V(0, 0, 2)), {-1, -0.6, -0.8}, w)
	prop(c, P, "phone", K.add(ear, V(0.5, 0, 0)))
end
function ACT.phone_start(c, P) phoneArm(c, P, span(c.p, 0, 0.9)) end
function ACT.phone_idle(c, P) phoneArm(c, P, 1) end
function ACT.phone_end(c, P) phoneArm(c, P, 1 - span(c.p, 0.1, 1)) end
for i = 1, 3 do
	ACT["phone_gesture_" .. i] = function(c, P)
		phoneArm(c, P, 1)
		local w = pulse(c.p, 0, 0.2, 0.8, 1)
		local sm = shoulders(c, P)
		local l = K.add(sm, V(8 + i * 2, -12 + i * 3 + 2 * sin(c.p * pi * 4), -9))
		hand(c, P, "L", l, K.add(l, V(3, 0, 1)), nil, w)
		K.yaw(c.S, P, "Head", rad(8 * (i - 2)) * w)
	end
end

---------------------------------------------------------------------------------------------- sitting, story and passers-by
local function sit(c, P, w)
	local S = c.S
	local at = K.fk(S, P)
	local feet = {L = at[S.i["Foot.L"]], R = at[S.i["Foot.R"]]}
	P.t = {P.t[1], P.t[2] + 4 * w, P.t[3] - 11 * w}
	foot(c, P, "L", K.add(feet.L, V(8 * w, 0, 0)), 1)
	foot(c, P, "R", K.add(feet.R, V(8 * w, 0, 0)), 1)
	lean(c, P, rad(24) * sin(w * pi) - rad(3) * w)
end
local function lap(c, P, w)
	local at = K.fk(c.S, P)
	for _, q in ipairs({"L", "R"}) do
		local thigh = at[c.S.i["LowerLeg." .. q]]
		hand(c, P, q, K.add(thigh, V(-2, q == "L" and 1 or -1, 3)), K.add(thigh, V(3, 0, 2)), nil, w)
	end
end
local function seated(c, P, w) sit(c, P, w) lap(c, P, span(w, 0.6, 1)) end
function ACT.sit_down1(c, P) seated(c, P, span(c.p, 0, 1)) end
ACT.sit_down2 = ACT.sit_down1
function ACT.get_up1(c, P) seated(c, P, 1 - span(c.p, 0, 1)) end
ACT.get_up2, ACT.sitting_get_up = ACT.get_up1, ACT.get_up1
function ACT.sitting_idle(c, P) seated(c, P, 1) K.yaw(c.S, P, "Head", rad(10) * sin(c.t * 0.7)) end
function ACT.sitting_idle2(c, P) sit(c, P, 1) lean(c, P, rad(20)) lap(c, P, 1) K.pitch(c.S, P, "Head", rad(8) * sin(c.t)) end
function ACT.sitting_gesture_1(c, P) seated(c, P, 1) gesture(c, P, CALM[1]) end
function ACT.sitting_gesture_2(c, P) seated(c, P, 1) gesture(c, P, CALM[3]) end
for i = 1, 5 do
	ACT["sitting_" .. i] = function(c, P)
		seated(c, P, 1)
		lean(c, P, rad(({0, 14, -10, 8, 22})[i]))
		K.yaw(c.S, P, "Head", rad((i - 3) * 8) + rad(6) * sin(c.t * 0.6 + i))
		if i == 2 then hands(c, P, {9, 2, -9}, {9, -2, -9}, 1) elseif i == 4 then hands(c, P, {5, 8, 2}, nil, 1) end
	end
end
for i = 1, 5 do
	ACT["dance" .. i] = function(c, P)
		local beat = c.t * pi * 2 * 1.9
		local s, s2 = sin(beat), sin(beat / 2)
		K.crouch(c.S, P, 2 + 1.5 * abs(s), 0)
		twist(c, P, rad(12 + 4 * i) * s2)
		K.roll(c.S, P, "Spine", rad(6) * s2)
		if i == 1 then hands(c, P, {10, 7 + 2 * s, -6 + 3 * s}, {10, -7 + 2 * s, -6 - 3 * s}, 1)
		elseif i == 2 then hands(c, P, {4, 8 + 3 * s2, 12 + 2 * s}, {4, -8 + 3 * s2, 12 - 2 * s}, 1)
		elseif i == 3 then hands(c, P, {8 + 5 * s, 10, -4}, {8 - 5 * s, -10, -4}, 1)
		elseif i == 4 then hands(c, P, {3, 14, -2 + 6 * s2}, {3, -14, -2 - 6 * s2}, 1)
		else hands(c, P, {12, 4 * s2, -3}, {6, -11, -12}, 1) end
		K.yaw(c.S, P, "Head", rad(10) * s2)
	end
end
function ACT.chef_cook(c, P)
	local a = c.t * 6
	lean(c, P, rad(12))
	K.pitch(c.S, P, "Head", rad(14))
	hands(c, P, {14 + 2 * cos(a), 4 + 2 * sin(a), -12}, {13, -7, -13}, 1)
	prop(c, P, "bottle", K.add(handAt(c, P, "R"), V(2, -1, -1)))
end
function ACT.bottle_idle(c, P)
	local at = handAt(c, P, "R")
	prop(c, P, "bottle", K.add(at, V(1.5, 0, 0)))
end
function ACT.bottle_strike(c, P)
	ACT.melee(c, P)
	prop(c, P, "bottle", K.add(handAt(c, P, "R"), V(2, 0, 1)))
end
function ACT.idle_to_pistol(c, P) c.weapon = "p89" local u = span(c.p, 0.1, 0.9) hold(c, P, {f = -9 * (1 - u), z = -12 * (1 - u), pitch = rad(75) * (1 - u), one = c.p < 0.5}) end
function ACT.pistol_idle(c, P) c.weapon = "p89" ACT.ready(c, P) end
ACT.unarmed_idle, ACT.unarmed_walk = ACT.ready, ACT.ready
function ACT.idle_interacting(c, P) c.p = (c.t * 0.5) % 1 ACT.interact(c, P) end

-- a grenade or bottle held ready to throw, whatever else he is doing
local function holdThrown(c, P)
	local sm = shoulders(c, P)
	local at = K.add(sm, V(4, 9, -10))
	hand(c, P, "R", at, K.add(at, V(3, -1, 1)))
	prop(c, P, "grenade", K.add(at, V(1.5, 0, 0.5)))
end
ACT.throwing_idle, ACT.throwing_walk = holdThrown, holdThrown
function ACT.throwing_throw(c, P) throwing(c, P) end
function ACT.throwing_interact(c, P) c.weapon = "mine" ACT.interact(c, P) end
function ACT.throwing_take_item(c, P) c.weapon = "mine" ACT.take_item(c, P) end
function ACT.throwing_melee_r(c, P) c.weapon = nil ACT.melee(c, P) prop(c, P, "grenade", K.add(handAt(c, P, "R"), V(1.5, 0, 0.5))) end
function ACT.throwing_melee_l(c, P)
	local back, hit = pulse(c.p, 0, 0.28, 0.3, 0.5), pulse(c.p, 0.3, 0.5, 0.6, 1.0)
	holdThrown(c, P)
	twist(c, P, rad(30) * back - rad(35) * hit)
	local sm = shoulders(c, P)
	local at = K.add(sm, V(4 - 9 * back + 17 * hit, -9 - 3 * back + 9 * hit, -5 + 3 * hit))
	hand(c, P, "L", at, K.add(at, V(3, 1, 0)))
end
ACT.melee_r = function(c, P) c.weapon = nil ACT.melee(c, P) end
ACT.melee_l = function(c, P) c.weapon = "unarmed" ACT.throwing_melee_l(c, P) P.prop = nil end
function ACT.hurt_idle(c, P)
	lean(c, P, rad(16) + rad(3) * sin(c.t * 3))
	K.pitch(c.S, P, "Head", rad(10))
	K.crouch(c.S, P, 2, 1)
	local at = K.fk(c.S, P)
	local side = K.add(at[c.S.i["Spine"]], V(5, -3, 0))
	hand(c, P, "R", side, K.add(side, V(2, -3, 0)))
end
function ACT.gesture_hurt_1(c, P)
	ACT.hurt_idle(c, P)
	local w = pulse(c.p, 0, 0.25, 0.75, 1)
	hands(c, P, nil, {11, -6, -8 + 2 * sin(c.p * pi * 4)}, w)
end
function ACT.dj_interact(c, P)
	local s = sin(c.t * 6)
	lean(c, P, rad(8))
	K.pitch(c.S, P, "Head", rad(10) * abs(s))
	hands(c, P, {13, 5 + 2 * s, -11}, {3, -5, 6}, 1)
end
for i = 1, 6 do ACT["sitting_gesture_" .. i] = function(c, P) seated(c, P, 1) gesture(c, P, CALM[i]) end end
for i = 1, 10 do
	ACT["idle_breathe_" .. i] = function(c, P)        -- standing about, each in his own way
		local k = i % 5
		K.yaw(c.S, P, "Head", rad(8) * sin(c.t * 0.5 + i))
		if k == 1 then hands(c, P, {7, -2, -8}, {7, 2, -9}, 1)                   -- arms crossed
		elseif k == 2 then hands(c, P, {4, 3, 1}, nil, 1)                          -- hand at the mouth
		elseif k == 3 then hands(c, P, {0, 9, -13}, {0, -9, -13}, 1)               -- hands on hips
		elseif k == 4 then hands(c, P, {-5, 3, -13}, {-5, -3, -13}, 1)             -- hands behind the back
		else twist(c, P, rad(8) * sin(c.t * 0.3 + i)) end
	end
end
ACT.death_1, ACT.death_1_still, ACT.unconscious_still = ACT.dead, ACT.dead, ACT.dead
for i = 2, 8 do ACT["death_" .. i] = ACT.dead end
ACT.stand, ACT.run = ACT.ready, ACT.ready
ACT.grabbed_body_sean, ACT.grabbed_body_steve = ACT.dead, ACT.dead

A.ACT = ACT

-- which names are lying down however they are spelled
local LOW = {interact = true, take_item = true, use = true, take = true}
function A.known(a)
	local action = a.action:gsub("^bag_prone_", "")
	if a.prone then return true end
	return ACT[action] ~= nil
end

-- c = {S, base, name (the animation's), p, t, phase, speed, turn, target}
function A.pose(c)
	local a = A.parse(c.name)
	c.weapon, c.action, c.calm = a.weapon, a.action, a.slow
	if a.bag then c.action = a.action end
	if a.who == "actor" and (a.action == "death_1" or a.action:find("^death") or a.action:find("unconscious")) then c.action = "dead" end
	local lying = a.prone and c.action ~= "use_inhaler" and not c.action:find("inhaler") and c.action ~= "dead"
	if a.prone and c.action == "dead" then
		local P = sample(c.S, c.base.idle, 0)
		lie(c, P, false, 1)
		return P
	end
	if c.action:find("^crawl") or c.action:find("_vent_crawl$") then
		local f = ACT[c.action]
		if f then
			local P = sample(c.S, c.base.idle, 0)          -- never the standing walk under a crawl
			f(c, P)
			return P, true
		end
	end
	if lying or a.prone then
		local P = sample(c.S, c.base.idle, 0)
		if c.action:find("inhaler") then
			proneBase(c, P, 0)
			elbows(c, P, 0)
			mouth(c, P, "inhaler", c.action == "use_inhaler" and span(c.p, 0, 0.8) or c.action == "use_inhaler_loop" and 1 or 1 - span(c.p, 0.2, 1))
		else
			prone(c, P)
		end
		return P, true
	end
	local f = ACT[c.action]
	if c.action == "idle" and c.weapon == nil and a.who ~= "player" and a.who ~= "goon" then f = ACT.ready end
	local P, run = base(c)
	if f then f(c, P, run) elseif c.weapon then ACT.ready(c, P, run) end
	-- a wrist bends about a right angle and no further (the reloads set their own hands)
	if not (c.action:find("reload") or c.action:find("slide_rack")) then
		for _, q in ipairs({"L", "R"}) do
			local h, a = K.dir(c.S, P, "Hand." .. q), K.dir(c.S, P, "ForeArm." .. q)
			local bent = math.acos(clamp(K.dot(h, a), -1, 1))
			local n = K.cross(h, a)
			if bent > rad(90) and K.len(n) > 1e-4 then K.turnBone(c.S, P, "Hand." .. q, K.axis(K.norm(n), bent - rad(90))) end
		end
	end
	return P
end

return A
