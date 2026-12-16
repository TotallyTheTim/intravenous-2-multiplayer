-- IK test bench: runs the mod's own Lua (pose, acts, gait, motion) through every IK case, checks every frame and
-- writes the joints for iktest.py to draw. arg[1] = output folder, arg[2..] = folders of mod files, first one wins
local out = arg[1]
local function read(n)
	for i = 2, #arg do
		local f = io.open(arg[i] .. "/" .. n, "rb")
		if f then local d = f:read("*a") f:close() return d end
	end
	error("no file " .. n)
end
local function chunk(n, ...) return assert(loadstring(read(n), n))(...) end
local K = chunk("pose.lua")
local acts = chunk("acts.lua", K)
local gait = chunk("gait.lua", K)
local motion = chunk("motion.lua", K, acts, gait)
local ffi = require("ffi")
local sin, cos, abs, max, min, sqrt, pi, rad = math.sin, math.cos, math.abs, math.max, math.min, math.sqrt, math.pi, math.rad

local function clip(name, count)
	local d = read("data/" .. name)
	local f = ffi.cast("const float*", d)
	local frames = {}
	for i = 0, #d / (count * 64) - 1 do
		local fr = {}
		for b = 0, count - 1 do local m = {} for k = 0, 15 do m[k + 1] = f[(i * count + b) * 16 + k] end fr[b + 1] = m end
		frames[i + 1] = fr
	end
	return frames
end
local rigs = {}
for who, meta in pairs({player = "data/skel_p.lua", goon = "data/goon.lua"}) do
	local s = loadstring(read(meta))()
	local tag = who == "player" and "p" or "g"
	rigs[who] = {S = K.skeleton(s.names, s.heads), base = {}}
	for _, k in ipairs({"idle", "walk", "run"}) do rigs[who].base[k] = clip("base_" .. tag .. "_" .. k .. ".bin", #s.names) end
	for _, k in ipairs({"vault", "vault_m"}) do
		local ok, c = pcall(clip, "base_" .. tag .. "_" .. k .. ".bin", #s.names)
		if ok then rigs[who].base[k] = c end
	end
end

---------------------------------------------------------------------------------------------- what the hands reached for
local reached = {}
local realIk = K.ik
K.ik = function(S, P, upper, lower, finish, target, pole, w)
	local short = realIk(S, P, upper, lower, finish, target, pole, w)
	if upper:find("Arm") and (not w or w >= 0.999) then
		local at = K.fk(S, P)
		reached[upper:sub(-1)] = K.len(K.sub(at[S.i[finish]], target))
	end
	return short
end

---------------------------------------------------------------------------------------------- the checks
local LIMBS = {
	{"knee", "UpperLeg.", "LowerLeg.", "Foot."}, {"elbow", "UpperArm.", "ForeArm.", "Hand."},
}
local JOINTS = {"Hips", "Chest", "Neck", "Head", "UpperArm.L", "ForeArm.L", "Hand.L", "UpperArm.R", "ForeArm.R", "Hand.R",
	"UpperLeg.L", "LowerLeg.L", "Foot.L", "UpperLeg.R", "LowerLeg.R", "Foot.R"}
local LIMIT = {elbow = 0, slide = 0.35, miss = 2.5, pop = 7.0, snap = 4.0, fold = 30, floor = -0.6, wall = 1.0, flip = 0, backknee = 0,
	stretch = 0.05, wrist = 95, twist = 50, grab = 0.12, grip = 0.6}
local ORDER = {"elbow", "slide", "flip", "backknee", "fold", "stretch", "wrist", "twist", "floor", "wall", "grab", "grip", "miss", "pop", "snap"}
-- the wall of the game: one 16 px tile; the climb starts 12 px before its near face and ends 18 px past the far one
local WALL = {t = 16, low = 23, high = 54}
local function toW(o, rot, p) local x, y = gait.toWorld(o, rot, p[1], p[2]) return {x, y, p[3]} end

local function newCheck() return {elbow = 0, slide = 0, miss = 0, pop = 0, snap = 0, fold = 180, floor = 0, wall = 0, flip = 0, backknee = 0, stretch = 0,
	wrist = 0, twist = 0, grab = 9, grip = 0} end

-- an arm that wraps into a loop seen from above: the elbow out past the shoulder, raised like a wing, or across the
-- chest. Measured in the chest's own axes, only while the body is upright
local function elbows(res, S, P, at, t)
	local r = P.r[S.i["Chest"]]
	local left, back, up = K.turn(r, {1, 0, 0}), K.turn(r, {0, 1, 0}), K.turn(r, {0, 0, 1})
	if up[3] < 0.6 then return end
	local width = K.len(K.sub(at[S.i["UpperArm.L"]], at[S.i["UpperArm.R"]]))
	for _, q in ipairs({"L", "R"}) do
		local side = q == "L" and 1 or -1
		local s, e, h = at[S.i["UpperArm." .. q]], at[S.i["ForeArm." .. q]], at[S.i["Hand." .. q]]
		local l1 = K.len(K.sub(e, s))
		local out, rise, hrise = K.dot(K.sub(e, s), left) * side, K.dot(K.sub(e, s), up), K.dot(K.sub(h, s), up)
		local hout = K.dot(K.sub(h, s), left) * side
		local why
		if out > 0.62 * l1 and hout < 0.25 * l1 then why = "wing out"
		elseif rise > max(0, hrise) + 0.3 * l1 then why = "raised"
		elseif out < -(width / 2 + 1) then why = "across chest" end
		if why then
			res.elbow = res.elbow + 1
			res.elbowAt = res.elbowAt or (why .. " " .. q .. " t=" .. string.format("%.2f", t))
		end
	end
end
local function inspect(res, S, at, frame, prev, sc)
	for _, limb in ipairs(LIMBS) do
		for _, q in ipairs({"L", "R"}) do
			local a, b, c = at[S.i[limb[2] .. q]], at[S.i[limb[3] .. q]], at[S.i[limb[4] .. q]]
			local u, v = K.sub(a, b), K.sub(c, b)
			local ang = math.deg(math.acos(max(-1, min(1, K.dot(u, v) / (K.len(u) * K.len(v))))))
			res.fold = min(res.fold, ang)
			local l1 = K.len(K.sub(S.heads[S.i[limb[3] .. q]], S.heads[S.i[limb[2] .. q]]))
			res.stretch = max(res.stretch, abs(K.len(u) - l1))
			-- which side of the limb's line the joint is on
			local line = K.norm(K.sub(c, a))
			local off = K.sub(b, a)
			off = K.sub(off, K.scale(line, K.dot(off, line)))
			local key = limb[1] .. q
			if K.len(off) > 1.8 then
				local d = K.norm(off)
				if prev and prev.bend[key] and K.dot(prev.bend[key], d) < -0.25 and K.len(off) > 2.5 then res.flip = res.flip + 1 end
				frame.bend[key] = d
				-- a knee bending backwards: behind the leg's line while the foot points forward (standing and walking)
				if limb[1] == "knee" and sc.upright and d[2] > 0.6 and abs(d[3]) < 0.6 then res.backknee = res.backknee + 1 end
			end
		end
	end
	local P = sc.pose
	local function worst(key, v, what) if v > res[key] then res[key], res[key .. "At"] = v, what .. " t=" .. string.format("%.2f", frame.t) end end
	for _, q in ipairs({"L", "R"}) do
		local c = K.dot(K.dir(S, P, "Hand." .. q), K.dir(S, P, "ForeArm." .. q))
		worst("wrist", math.deg(math.acos(max(-1, min(1, c)))), "wrist " .. q)
	end
	local chest, hips = P.r[S.i["Chest"]], P.r[S.i["Hips"]]
	if K.turn(chest, {0, 0, 1})[3] > 0.6 and K.turn(hips, {0, 0, 1})[3] > 0.6 then
		local x, y = K.turn(chest, {1, 0, 0}), K.turn(hips, {1, 0, 0})
		worst("twist", math.deg(abs((math.atan2(x[2], x[1]) - math.atan2(y[2], y[1]) + pi) % (2 * pi) - pi)), "chest")
	end
	for _, name in ipairs(JOINTS) do
		local p = at[S.i[name]]
		if p[3] < res.floor then res.floor, res.floorAt = p[3], name .. " t=" .. string.format("%.2f", frame.t) end
		if prev and prev.model[name] then
			local d = K.len(K.sub(p, prev.model[name]))
			if d > res.pop then res.pop, res.popAt = d, name .. " t=" .. string.format("%.2f", frame.t) end
		end
		if prev and prev.model[name] and prev.before and prev.before[name] then
			local a, b = prev.before[name], prev.model[name]
			worst("snap", K.len({p[1] - 2 * b[1] + a[1], p[2] - 2 * b[2] + a[2], p[3] - 2 * b[3] + a[3]}), name)
		end
		frame.model[name] = p
	end
	frame.before = prev and prev.model
end

---------------------------------------------------------------------------------------------- running a situation
local DT = 1 / 60
local SEGMENTS = {{"Hips", "Chest"}, {"Chest", "Head"}}
for _, q in ipairs({"L", "R"}) do
	for _, s in ipairs({{"UpperLeg.", "LowerLeg."}, {"LowerLeg.", "Foot."}, {"UpperArm.", "ForeArm."}, {"ForeArm.", "Hand."}}) do
		SEGMENTS[#SEGMENTS + 1] = {s[1] .. q, s[2] .. q}
	end
end
local function run(sc, clipOnly)
	local rig = rigs[sc.rig or "player"]
	local S = rig.S
	local rec, res, frames, prev = {}, newCheck(), {}, nil
	local n = math.floor(sc.dur / DT + 0.5)
	local phase = 0
	local lx, ly
	local held, last = {L = 0, R = 0}, {}
	for i = 0, n - 1 do
		local t = i * DT
		local f = sc.at(t, t / sc.dur)           -- x, y (the actor), rot, name, p, target, ledge
		reached = {}
		local o = {f.x, f.y}
		local c = {S = S, base = rig.base, name = f.name, p = f.p or 0, t = 10 + t, dt = i == 0 and 0 or DT, origin = o, rot = f.rot or 0,
			target = f.target, ledge = f.ledge}
		local pose
		if clipOnly then                        -- the mod as it was: the clip's legs, turned the way of travel
			local moved = lx and sqrt((f.x - lx) ^ 2 + (f.y - ly) ^ 2) or 0
			local speed = moved / DT
			if i == 0 and sc.speed0 then speed = sc.speed0 end
			c.origin, c.speed, c.phase = nil, speed, phase
			phase = (phase + moved / (speed > 70 and 34 or 22)) % 1
			rec.phase = phase
			local turn = 0
			if moved > 0.01 then
				turn = (math.atan2(f.x - lx, -(f.y - ly)) - (f.rot or 0) + pi) % (2 * pi) - pi
				if abs(turn) > rad(105) then turn = (turn + 2 * pi) % (2 * pi) - pi end
			end
			rec.turnSm = (rec.turnSm or turn) + (turn - (rec.turnSm or turn)) * min(1, DT * 10)
			pose = motion.frame(rec, c)
			for _, q in ipairs({"L", "R"}) do K.turnBone(S, pose, "UpperLeg." .. q, K.axis({0, 0, 1}, -rec.turnSm)) end
		else
			pose = motion.frame(rec, c)
		end
		lx, ly = f.x, f.y
		local at = K.fk(S, pose)
		if pose.prop and pose.prop.name == "mag" then res.magFrames = (res.magFrames or 0) + 1 end
		local frame = {t = t, x = f.x, y = f.y, rot = f.rot or 0, model = {}, bend = {}, ledge = f.ledge, target = f.target,
			down = {}, feet = {}}
		sc.pose = pose
		if t >= (sc.settle or 0.25) then inspect(res, S, at, frame, prev, sc) end
		if sc.upright and not clipOnly then elbows(res, S, pose, at, t) end
		if t >= (sc.settle or 0.25) then
		else
			for _, name in ipairs(JOINTS) do frame.model[name] = at[S.i[name]] end
		end
		for _, q in ipairs({"L", "R"}) do
			local w = toW(o, f.rot or 0, at[S.i["Foot." .. q]])
			frame.feet[q] = w
			local down
			if rec.gait and not clipOnly then down = rec.gait.feet[q].down and rec.planted >= 1
			else down = at[S.i["Foot." .. q]][3] < 3.4 and sc.upright end
			frame.down[q] = down
			if down and prev and prev.down[q] and t >= (sc.settle or 0.25) then
				local d = sqrt((w[1] - prev.feet[q][1]) ^ 2 + (w[2] - prev.feet[q][2]) ^ 2)
				res.slide = max(res.slide, d)
				res.slid = (res.slid or 0) + d
			end
		end
		-- hands that were meant to be somewhere
		if sc.hands and f.hold then
			for q, d in pairs(reached) do
				if sc.hands:find(q) and d > res.miss then res.miss, res.missAt = d, q .. " t=" .. string.format("%.2f", t) end
			end
		end
		-- the wall he climbs: no part of a limb inside it, the palms rest on its top
		if f.ledge then
			local d, H, half = f.ledge.d, f.ledge.h, f.ledge.t / 2
			for _, sg in ipairs(SEGMENTS) do
				local a, b = at[S.i[sg[1]]], at[S.i[sg[2]]]
				for k = 0, 6 do
					local p = K.lerp(a, b, k / 6)
					local depth = min(half - abs(d + p[2]), H - p[3])
					if depth > res.wall then res.wall, res.wallAt = depth, sg[1] .. " t=" .. string.format("%.2f", t) end
				end
			end
			for _, q in ipairs({"L", "R"}) do
				local p = at[S.i["Hand." .. q]]
				if abs(d + p[2]) <= half + 1 and p[3] > H + 0.3 and p[3] < H + 1.7 then
					local w = toW(o, f.rot or 0, p)
					held[q] = held[q] + DT
					if last[q] then res.grip = max(res.grip, sqrt((w[1] - last[q][1]) ^ 2 + (w[2] - last[q][2]) ^ 2)) end
					last[q] = w
				else
					last[q] = nil
				end
			end
		end
		frames[#frames + 1] = frame
		prev = frame
	end
	if sc.wall then res.grab = max(held.L, held.R) end          -- one-handed vault: seconds the planting hand is on the ledge
	return res, frames
end

---------------------------------------------------------------------------------------------- the situations
local function still(name, extra)
	return function(t, u)
		local f = {x = 0, y = 0, rot = 0, name = name, p = u, hold = true}
		if extra then for k, v in pairs(extra(t, u)) do f[k] = v end end
		return f
	end
end
-- walking: a path given by the speed and the way of travel relative to where he looks
local function moving(name, speed, rel, o)
	o = o or {}
	local x, y, last = 0, 0, 0
	return function(t, u)
		local rot = o.rot and o.rot(t, u) or 0
		local v = o.speed and o.speed(t, u) or speed
		local heading = rot + (o.rel and o.rel(t, u) or rel)
		local dt = t - last
		last = t
		x, y = x + sin(heading) * v * dt, y - cos(heading) * v * dt
		return {x = x, y = y, rot = rot, name = v > 3 and name or (o.idle or name), p = (t * 1.3) % 1, hold = true}
	end
end

local SCENES = {}
local function scene(group, name, dur, at, o)
	o = o or {}
	o.group, o.name, o.dur, o.at = group, name, dur, at
	SCENES[#SCENES + 1] = o
end
for _, who in ipairs({"player", "goon"}) do
	local walk = who == "player" and "player_p89_walk" or "goon_slow_p89_walk"
	local runA = who == "player" and "player_p89_walk" or "goon_p89_walk"
	local L = {rig = who, upright = true, hands = "R", compare = true, speed0 = 55}
	local function add(name, dur, at, extra)
		local o = {} for k, v in pairs(L) do o[k] = v end
		if extra then for k, v in pairs(extra) do o[k] = v end end
		scene("legs " .. who, who .. " " .. name, dur, at, o)
	end
	add("walk forward", 2, moving(walk, 55, 0))
	add("run forward", 2, moving(runA, 115, 0), {speed0 = 115})
	add("walk backwards", 2, moving(walk, 45, pi))
	add("strafe left", 2, moving(walk, 45, -pi / 2))
	add("strafe right", 2, moving(walk, 45, pi / 2))
	add("diagonal", 2, moving(walk, 55, rad(45)))
	add("turn on the spot", 2.4, moving(walk, 0, 0, {rot = function(t) return rad(200) * min(1, max(0, t - 0.4) / 1.4) end}), {speed0 = 0})
	add("start and stop", 2.6, moving(walk, 55, 0, {speed = function(t) return (t > 0.5 and t < 1.7) and 55 or 0 end, idle = walk:gsub("walk", "idle_breathe")}), {speed0 = 0})
	add("walk a curve", 2.5, moving(walk, 55, 0, {rot = function(t) return rad(72) * t end}))
	add("reverse direction", 2.4, moving(walk, 55, 0, {rel = function(t) return t < 1.2 and 0 or pi end}))
	add("slow creep", 2.4, moving(walk, 24, 0), {speed0 = 24})
	if who == "player" then add("walk carrying a body", 2, moving("player_carry_body", 40, 0), {speed0 = 40}) end
end

-- climbing as the game does it (player_climbing_over_wall): position goes with the square of the time, from 12 px
-- before the wall's near face to 18 px past its far face
local function vaultScene(label, name, high, dur, thick, rot)
	local h, T = high and WALL.high or WALL.low, thick or WALL.t
	local d0, d1 = 12 + T / 2, 18 + T / 2
	rot = rot or 0
	scene("vault", label, dur + 0.7, function(t)
		local u = max(0, min(1, (t - 0.25) / dur))
		local d = d0 - (d0 + d1) * u * u
		local gone = d0 - d
		return {x = sin(rot) * gone, y = -cos(rot) * gone, rot = rot, name = (u > 0 and u < 1) and name or "player_p89_idle_breathe", p = u,
			ledge = (u < 1) and {d = d, h = h, t = T} or nil, hold = false}
	end, {settle = 0.25, strip = true, side = true, wall = h, wallT = T})
end
vaultScene("low wall", "player_climb_over_wall", false, 1.0)
vaultScene("low wall, fast", "player_climb_over_wall", false, 0.6)
vaultScene("low wall, facing east", "player_climb_over_wall", false, 1.0, 16, math.pi / 2)
vaultScene("thin obstacle", "player_climb_over_wall", false, 1.0, 8)
vaultScene("deep obstacle", "player_climb_over_wall", false, 1.0, 22)
vaultScene("high fence", "player_climb_over_high_wall", true, 2.0)

local function V(f, r, z) return {-r, -f, z} end
local function reach(group, label, name, dur, target, o)
	o = o or {}
	o.settle, o.upright = o.settle or 0, o.upright ~= false
	scene(group, label, dur, still(name, function() return {target = target} end), o)
end
reach("doors and switches", "door handle ahead", "player_p89_interact", 1.0, V(20, -3, 27), {hands = "L"})
reach("doors and switches", "handle to the left", "player_p89_interact", 1.0, V(12, -12, 27), {hands = "L"})
reach("doors and switches", "handle to the right", "player_p89_interact", 1.0, V(14, 10, 27), {hands = "L"})
reach("doors and switches", "light switch high", "player_unarmed_interact", 1.0, V(18, 2, 36), {hands = "R"})
reach("doors and switches", "lockpick", "player_lockpick_loop", 1.2, V(17, 0, 24), {hands = "LR"})
reach("doors and switches", "knock", "player_knock", 1.0, V(19, 3, 36), {hands = "R"})
reach("doors and switches", "kick door", "player_p89_kick_door", 1.0, nil, {upright = false})
reach("items", "pick up from the floor", "player_p89_take_item", 0.9, V(16, -3, 3), {hands = "L"})
reach("items", "pick up beside", "player_unarmed_take_item", 0.9, V(8, 12, 3), {hands = "R"})
reach("items", "plant a mine", "player_mine_use", 1.2, V(16, 0, 5), {hands = "LR"})
reach("takedowns and bodies", "choke from behind", "player_choke_goon", 1.6, V(12, 0, 39), {hands = "LR"})
reach("takedowns and bodies", "knife takedown", "player_kill_goon", 1.2, V(12, 0, 39), {hands = "LR"})
reach("takedowns and bodies", "finish off on the floor", "player_finish_off", 1.2, V(15, 0, 6), {hands = "R"})
reach("takedowns and bodies", "take hold of a body", "player_grab_body", 1.0, V(14, 0, 5), {hands = "LR"})
for _, w in ipairs({"p89", "mp5", "ak47", "870", "r700", "sawedoff", "famas"}) do
	scene("two-hand hold", w .. " aim", 1.0, still("player_" .. w .. "_aim"), {hands = "LR", upright = true})
	scene("two-hand hold", w .. " fire", 0.6, still("player_" .. w .. "_fire"), {hands = w == "r700" and "L" or "LR", upright = true})
	scene("two-hand hold", w .. " walk", 1.6, moving("player_" .. w .. "_walk", 55, 0), {hands = "LR", upright = true})
	scene("reload", w .. " reload", 1.6, still("player_" .. w .. "_reload_empty"), {hands = "LR", upright = true})
end
-- every reload the game has, whole
for _, w in ipairs({"p89", "mk23", "vp9", "sw457", "mk4sup", "mk4unsup", "muzi", "mp5", "ak47", "m4", "famas", "tranq",
		"multilauncher", "flaregun", "taser", "sawedoff", "870", "auto5", "m4s90"}) do
	for _, a in ipairs({"reload", "reload_empty", "reload_unloaded", "reload_unloaded_chambered"}) do
		local mags = {p89 = 1, mk23 = 1, vp9 = 1, sw457 = 1, mk4sup = 1, mk4unsup = 1, muzi = 1, mp5 = 1, ak47 = 1, m4 = 1, famas = 1}
		scene("reload all", w .. " " .. a .. " all", 2.0, still("player_" .. w .. "_" .. a), {upright = true, settle = 0, magazine = mags[w]})
	end
	scene("reload all", w .. " slide rack", 1.0, still("player_" .. w .. "_slide_rack"), {upright = true, settle = 0})
end
for _, w in ipairs({"revolver", "r700", "870", "auto5"}) do
	for _, a in ipairs({"reload_start", "reload_insert", "reload_end", "reload_loop", "reload_finish", "reload_cock"}) do
		scene("reload all", w .. " " .. a .. " all", 1.0, still("player_" .. w .. "_" .. a), {upright = true, settle = 0})
	end
end
for _, w in ipairs({"870", "revolver"}) do
	scene("reload", w .. " shell by shell", 1.0, still("player_" .. w .. "_reload_insert"), {hands = "L", upright = true})
end

-- the thing moves all round him: the body has to lean, turn or give up smoothly
local function sweep(label, name, dur, hands, spot)
	scene("sweep", label, dur, function(t, u) return {x = 0, y = 0, rot = 0, name = name, p = 0.5, target = spot(u), hold = true} end,
		{settle = 0.25, upright = true, hands = hands})
end
for _, a in ipairs({{"interact", "player_p89_interact", 28}, {"interact unarmed", "player_unarmed_interact", 34},
		{"take item", "player_p89_take_item", 3}, {"lockpick", "player_lockpick_loop", 24}}) do
	sweep(a[1] .. ": near to far", a[2], 3, "", function(u) return V(8 + 44 * u, -4, a[3]) end)
	sweep(a[1] .. ": all round", a[2], 5, "", function(u) local g = (u - 0.5) * 2 * pi return V(20 * cos(g), 20 * sin(g), a[3]) end)
end
sweep("choke: neck height", "player_choke_goon", 3, "LR", function(u) return V(12, 0, 28 + 14 * u) end)
sweep("knife: neck beside", "player_kill_goon", 3, "", function(u) return V(12, -10 + 20 * u, 39) end)
sweep("grab body: all round", "player_grab_body", 5, "", function(u) local g = (u - 0.5) * 2 * pi return V(15 * cos(g), 15 * sin(g), 5) end)
for _, who in ipairs({"player_p89_interact", "player_p89_take_item", "player_grab_body"}) do
	scene("out of reach", who .. " far", 1.0, still(who, function() return {target = V(60, 0, 20)} end), {settle = 0, upright = true})
	scene("out of reach", who .. " behind", 1.0, still(who, function() return {target = V(-22, 6, 20)} end), {settle = 0, upright = true})
end

---------------------------------------------------------------------------------------------- write
local function num(x) if x ~= x or x == math.huge or x == -math.huge then return "0" end return string.format("%.2f", x) end
local function vec(p) return "[" .. num(p[1]) .. "," .. num(p[2]) .. "," .. num(p[3]) .. "]" end
local function frameJson(f)
	local j = {}
	for name, p in pairs(f.model) do j[#j + 1] = '"' .. name .. '":' .. vec(p) end
	local s = '{"t":' .. num(f.t) .. ',"x":' .. num(f.x) .. ',"y":' .. num(f.y) .. ',"rot":' .. num(f.rot) .. ',"j":{' .. table.concat(j, ",") .. "}"
	if f.ledge then s = s .. ',"wall":[' .. num(f.ledge.d) .. "," .. num(f.ledge.h) .. "," .. num(f.ledge.t) .. "]" end
	if f.target then s = s .. ',"target":' .. vec(f.target) end
	return s .. ',"down":[' .. (f.down.L and 1 or 0) .. "," .. (f.down.R and 1 or 0) .. "]}"
end
local function framesJson(frames)
	local o = {}
	for i = 1, #frames, 2 do o[#o + 1] = frameJson(frames[i]) end
	return "[" .. table.concat(o, ",") .. "]"
end

local all, failed = {}, 0
for _, sc in ipairs(SCENES) do
	local ok, res, frames = pcall(run, sc)
	if not ok then
		print("ERROR " .. sc.name .. " " .. tostring(res))
		failed = failed + 1
	else
		local bad = {}
		if sc.magazine and (res.magFrames or 0) < 8 then bad[#bad + 1] = "no magazine seen" end
		for _, k in ipairs(ORDER) do
			local v, lim = res[k], LIMIT[k]
			local broke
			if k == "fold" and sc.wall then lim = 24 end          -- the pack's own vault folds a knee to 26
				if k == "fold" or k == "floor" or k == "grab" then broke = v < lim else broke = v > lim + 0.001 end
			if k == "slide" and not sc.upright then broke = false end
			if broke then
				bad[#bad + 1] = k .. "=" .. num(v) .. (res[k .. "At"] and (" (" .. res[k .. "At"] .. ")") or "")
			end
		end
		if #bad > 0 then failed = failed + 1 end
		print(string.format("%-4s %-28s slide %.2f  miss %.1f  pop %.1f  %s", #bad == 0 and "PASS" or "FAIL", sc.name, res.slide, res.miss, res.pop,
			table.concat(bad, "  ")))
		local m = {}
		for _, k in ipairs(ORDER) do m[#m + 1] = '"' .. k .. '":' .. num(res[k]) end
		local j = '{"group":"' .. sc.group .. '","name":"' .. sc.name .. '","fails":"' .. table.concat(bad, "; ") .. '","m":{' .. table.concat(m, ",")
			.. ',"slid":' .. num(res.slid or 0) .. '},"wall":' .. num(sc.wall or 0) .. ',"frames":' .. framesJson(frames)
		if false then
			local cres, cframes = run(sc, true)
			j = j .. ',"clip":{"slide":' .. num(cres.slide) .. ',"slid":' .. num(cres.slid or 0) .. ',"frames":' .. framesJson(cframes) .. "}"
		end
		all[#all + 1] = j .. "}"
	end
end
local f = assert(io.open(out .. "/results.json", "wb"))
f:write("[" .. table.concat(all, ",\n") .. "]")
f:close()
print(string.format("%d situations, %d failed", #SCENES, failed))
