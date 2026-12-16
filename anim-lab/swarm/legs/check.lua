-- Leg checks. arg: mod files folder, swarm\legs folder, output json. Files in legs\ win over the mod's own
local root, mine, out = arg[1], arg[2], arg[3]
local function read(n, dir) local f = io.open((dir or root) .. "/" .. n, "rb") if not f then return nil end local d = f:read("*a") f:close() return d end
local function chunk(n, ...) return assert(loadstring(read(n, mine) or read(n), n))(...) end
local K = chunk("pose.lua")
local acts = chunk("acts.lua", K)
local gait = chunk("gait.lua", K)
local motion = chunk("motion.lua", K, acts, gait)
local ffi = require("ffi")
local sin, cos, abs, max, min, sqrt, pi, rad = math.sin, math.cos, math.abs, math.max, math.min, math.sqrt, math.pi, math.rad
local function clip(name, count)
	local d = assert(read("data/" .. name)) local f = ffi.cast("const float*", d) local frames = {}
	for i = 0, #d / (count * 64) - 1 do local fr = {} for b = 0, count - 1 do local m = {} for k = 0, 15 do m[k + 1] = f[(i * count + b) * 16 + k] end fr[b + 1] = m end frames[i + 1] = fr end
	return frames
end
local rigs = {}
for who, meta in pairs({player = {"skel_p.lua", "p"}, goon = {"goon.lua", "g"}}) do
	local s = loadstring(read("data/" .. meta[1]))()
	local r = {S = K.skeleton(s.names, s.heads), base = {}}
	for _, k in ipairs({"idle", "walk", "run"}) do r.base[k] = clip("base_" .. meta[2] .. "_" .. k .. ".bin", #s.names) end
	rigs[who] = r
end
local function sampleClip(S, c, x)
	local n = #c local f = (x % 1) * n local i = math.floor(f)
	return K.mix(S, K.fromMatrices(S, c[i % n + 1]), K.fromMatrices(S, c[(i + 1) % n + 1]), f - i)
end

local SCENES = {}
-- speed(t), rel(t) = way of travel relative to the look, rot(t)
local function scene(who, name, dur, o) o.who, o.name, o.dur = who, name, dur SCENES[#SCENES + 1] = o end
local function k(v) return function() return v end end
for _, who in ipairs({"player", "goon"}) do
	local walk = who == "player" and "player_p89_walk" or "goon_slow_p89_walk"
	local fast = who == "player" and "player_p89_walk" or "goon_p89_walk"
	local function add(name, dur, speed, rel, o)
		o = o or {}
		o.speed, o.rel, o.rot, o.anim = speed, rel, o.rot or k(0), o.anim or walk
		scene(who, name, dur, o)
	end
	add("walk", 2.4, k(65), k(0))
	add("normal move", 2.4, k(100), k(0))
	add("sprint", 2.4, k(170), k(0), {anim = fast})
	add("run", 2.4, k(115), k(0), {anim = fast})
	add("backpedal", 2.4, k(45), k(pi))
	add("strafe left", 2.4, k(45), k(-pi / 2))
	add("strafe right", 2.4, k(45), k(pi / 2))
	add("diagonal", 2.4, k(55), k(rad(45)))
	add("diagonal back", 2.4, k(45), k(rad(135)))
	add("run sideways", 2.4, k(105), k(rad(90)), {anim = fast})
	add("slow creep", 2.4, k(22), k(0))
	add("turn on the spot", 2.6, k(0), k(0), {rot = function(t) return rad(200) * min(1, max(0, t - 0.4) / 1.4) end})
	add("fast turn", 1.6, k(0), k(0), {rot = function(t) return rad(180) * min(1, max(0, t - 0.4) / 0.25) end})
	add("start and stop", 2.8, function(t) return (t > 0.5 and t < 1.8) and 55 or 0 end, k(0))
	add("run and stop", 2.6, function(t) return (t > 0.3 and t < 1.6) and 115 or 0 end, k(0), {anim = fast})
	add("walk a curve", 2.5, k(55), k(0), {rot = function(t) return rad(90) * t end})
	add("reverse", 2.4, k(55), function(t) return t < 1.2 and 0 or pi end)
	add("zigzag strafe", 2.4, k(50), function(t) return (math.floor(t / 0.6) % 2 == 0) and -pi / 2 or pi / 2 end)
	add("walk, 30 Hz game ticks", 2.4, k(55), k(0), {tick = 1 / 30})
	if who == "player" then add("carry a body", 2.4, k(40), k(0), {anim = "player_carry_body"}) end
end

local DT = 1 / 60
local LEGS = {"UpperLeg.L", "LowerLeg.L", "Foot.L", "UpperLeg.R", "LowerLeg.R", "Foot.R"}
local JOINTS = {"Hips", "Chest", "Neck", "Head", "UpperArm.L", "ForeArm.L", "Hand.L", "UpperArm.R", "ForeArm.R", "Hand.R",
	"UpperLeg.L", "LowerLeg.L", "Foot.L", "UpperLeg.R", "LowerLeg.R", "Foot.R"}
local LIMIT = {sole = 0.65, slide = 9, knee = 0, pop = 11.0, cross = 2, floor = 0}      -- sole: px a frame at ground height; ankle moves as the foot rolls
local ORDER = {"sole", "knee", "pop", "cross", "floor"}

local function run(sc)
	local rig = rigs[sc.who] local S = rig.S
	local rec, res = {}, {sole = 0, soled = 0, slide = 0, knee = 0, pop = 0, cross = 0, floor = 0, slid = 0, clipslid = 0}
	local frames, prev, cprev = {}, nil, nil
	local x, y, sx, sy, acc = 0, 0, 0, 0, 0
	local ankle
	for i = 0, math.floor(sc.dur / DT + 0.5) - 1 do
		local t = i * DT
		local rot, v, rel = sc.rot(t), sc.speed(t), sc.rel(t)
		local h = rot + rel
		if i > 0 then x, y = x + sin(h) * v * DT, y - cos(h) * v * DT end
		acc = acc + DT
		if not sc.tick or acc >= sc.tick - 1e-6 then sx, sy, acc = x, y, 0 end
		local o = {sx, sy}
		local idle = sc.anim:find("carry") and sc.anim or sc.anim:gsub("walk", "idle_breathe")
		local c = {S = S, base = rig.base, name = v > 3 and sc.anim or idle, p = (t * 1.3) % 1, t = 10 + t, dt = i == 0 and 0 or DT, origin = o, rot = rot}
		local pose = motion.frame(rec, c)
		local at = K.fk(S, pose)
		local g = rec.gait
		local f = {t = t, x = sx, y = sy, rot = rot, ik = {}, clip = {}, down = {}, cdown = {}}
		-- the clip alone, at the same frame of the step, its legs turned the way of travel
		local C
		if v > 3 then C = sampleClip(S, v > 85 and rig.base.run or rig.base.walk, g and g.clipPhase or 0)
			local turn = (rel + pi) % (2 * pi) - pi
			if abs(turn) > rad(105) then turn = (turn + 2 * pi) % (2 * pi) - pi end
			for _, q in ipairs({"L", "R"}) do K.turnBone(S, C, "UpperLeg." .. q, K.axis({0, 0, 1}, -turn)) end
		else C = sampleClip(S, rig.base.idle, t * 0.75) end
		local cat = K.fk(S, C)
		for _, n in ipairs(JOINTS) do f.ik[n], f.clip[n] = at[S.i[n]], cat[S.i[n]] end
		ankle = ankle or g.C.ankle or g.C.walk.ankle
		-- the sole: heel and toe, in the world. What touches the ground must not move over it
		local sole = {}
		for _, q in ipairs({"L", "R"}) do
			local bone = S.i["Foot." .. q]
			for name, v in pairs({heel = {0, 1.5, -ankle}, toe = {0, -4.5, -ankle}}) do
				local d = K.turn(pose.r[bone], v)
				local ft = at[bone]
				local wx, wy = gait.toWorld(o, rot, ft[1] + d[1], ft[2] + d[2])
				sole[q .. name] = {wx, wy, ft[3] + d[3]}
			end
		end
		if t >= 0.25 and prev then
			for key, c in pairs(sole) do
				local was = prev.sole[key]
				if c[3] < 0.4 and was[3] < 0.4 then
					local d = sqrt((c[1] - was[1]) ^ 2 + (c[2] - was[2]) ^ 2)
					res.sole = max(res.sole, d) res.soled = res.soled + d
				end
			end
		end
		f.sole = sole
		for _, q in ipairs({"L", "R"}) do
			local hip, knee, foot = f.ik["UpperLeg." .. q], f.ik["LowerLeg." .. q], f.ik["Foot." .. q]
			local wx, wy = gait.toWorld(o, rot, foot[1], foot[2])
			local cf = f.clip["Foot." .. q]
			local cx, cy = gait.toWorld(o, rot, cf[1], cf[2])
			f.down[q] = g.feet[q].down
			f.cdown[q] = v > 3 and cf[3] < ankle + 1.05 or v <= 3
			f["w" .. q], f["c" .. q] = {wx, wy}, {cx, cy}
			if t >= 0.25 then
				-- slide: a foot on the ground moving over it (planted in the gait, or simply at ground height twice)
				if prev and (f.down[q] and prev.down[q] or foot[3] < ankle + 0.25 and prev.ik["Foot." .. q][3] < ankle + 0.25) then
					local d = sqrt((wx - prev["w" .. q][1]) ^ 2 + (wy - prev["w" .. q][2]) ^ 2)
					if d > res.slide then res.slideAt = string.format('%s t=%.2f down=%s/%s z=%.2f/%.2f drop=%.1f', q, t, tostring(prev.down[q]), tostring(f.down[q]), prev.ik['Foot.'..q][3]-ankle, foot[3]-ankle, g.drop or 0) end
					res.slide, res.slid = max(res.slide, d), res.slid + d
				end
				if prev and f.cdown[q] and prev.cdown[q] then
					res.clipslid = res.clipslid + sqrt((cx - prev["c" .. q][1]) ^ 2 + (cy - prev["c" .. q][2]) ^ 2)
				end
				-- knee: on the forward side of the hip-to-ankle line (the pelvis' forward, or the foot's), not knock-kneed
				local line = K.norm(K.sub(foot, hip))
				local off = K.sub(knee, hip)
				off = K.sub(off, K.scale(line, K.dot(off, line)))
				local side = q == "L" and 1 or -1
				local l = K.len(off)
				local why
				if l > 1.2 then
					local fwd = K.norm(K.sub({0, -1, 0}, K.scale(line, -line[2])))
					if K.dot(off, fwd) / l < 0.35 then why = "not forward"
					elseif side * off[1] < -0.55 * l then why = "inward" end
				end
				if why then res.knee = res.knee + 1 res.kneeAt = res.kneeAt or string.format("%s %s t=%.2f", why, q, t) end
				if foot[3] < ankle - 0.6 then res.floor = res.floor + 1 end
			end
		end
		if t >= 0.25 then
			if f.ik["Foot.L"][1] - f.ik["Foot.R"][1] < 1.0 then res.cross = res.cross + 1 res.crossAt = res.crossAt or string.format("t=%.2f", t) end
			for _, n in ipairs(LEGS) do
				local d = K.len(K.sub(f.ik[n], prev.ik[n]))
				if d > res.pop then res.pop, res.popAt = d, string.format("%s t=%.2f", n, t) end
			end
		end
		frames[#frames + 1] = f
		prev = f
	end
	return res, frames
end

local function num(v) return string.format("%.2f", v) end
local function vec(p) return "[" .. num(p[1]) .. "," .. num(p[2]) .. "," .. num(p[3]) .. "]" end
local function joints(j) local o = {} for n, p in pairs(j) do o[#o + 1] = '"' .. n .. '":' .. vec(p) end return "{" .. table.concat(o, ",") .. "}" end
local all, failed = {}, 0
for _, sc in ipairs(SCENES) do
	local res, frames = run(sc)
	local bad = {}
	for _, key in ipairs(ORDER) do
		if res[key] > LIMIT[key] + 0.001 then bad[#bad + 1] = key .. "=" .. num(res[key]) .. (res[key .. "At"] and " (" .. res[key .. "At"] .. ")" or "") end
	end
	if #bad > 0 then failed = failed + 1 end
	print(string.format("%-4s %-7s %-24s sole %.2f/frame %4.0f px  pop %.1f  knee %d  %s", #bad == 0 and "PASS" or "FAIL", sc.who, sc.name,
		res.sole, res.soled, res.pop, res.knee, table.concat(bad, "  ")))
	local fr = {}
	for i = 1, #frames, 2 do
		local f = frames[i]
		fr[#fr + 1] = string.format('{"x":%.2f,"y":%.2f,"rot":%.3f,"ik":%s,"clip":%s,"down":[%d,%d],"cdown":[%d,%d]}', f.x, f.y, f.rot, joints(f.ik), joints(f.clip),
			f.down.L and 1 or 0, f.down.R and 1 or 0, f.cdown.L and 1 or 0, f.cdown.R and 1 or 0)
	end
	all[#all + 1] = string.format('{"who":"%s","name":"%s","frames":[%s]}', sc.who, sc.name, table.concat(fr, ","))
end
local f = assert(io.open(out, "wb")) f:write("[" .. table.concat(all, ",\n") .. "]") f:close()
print(string.format("%d situations, %d failed", #SCENES, failed))
if failed > 0 then os.exit(1) end
