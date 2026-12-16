-- offline pass/fail and timing for cloth.lua: python -B run.py tests
package.path = arg[1] .. "/?.lua;" .. package.path
local H = require("harness")
local C, R, U = H.C, H.R, H.U
local sqrt, max, min = math.sqrt, math.max, math.min
local passed, failed = 0, 0
local function check(ok, what, extra)
	if ok then passed = passed + 1 else failed = failed + 1 end
	print((ok and "PASS  " or "FAIL  ") .. what .. (extra and ("  (" .. extra .. ")") or ""))
end
local CARRIER, CAP, BEANIE, CHEF, PHONES, APRON, TIE = 1, 2, 3, 4, 5, 6, 7

local function man(outfit, x, y)
	local goon = H.goon(x, y)
	goon.outfit = outfit
	return goon, H.outfit(outfit)
end
local function run(goon, o, seconds, mats, place, body)
	for _ = 1, math.floor(seconds * 60) do
		H.tick(1 / 60)
		C.update(goon, o.rig, place, body and R.matrices(body.rag) or mats, body)
		local s = C.state(goon)
		if s then for _, id in ipairs(s.list) do if s.off[id] then C.fall(s, s.rigs[id], 1 / 60) end end end
	end
	return C.state(goon)
end
local function sane(rig)
	for _, p in ipairs(rig.p) do
		for k = 1, 3 do if p[k] ~= p[k] or math.abs(p[k]) > 5000 then return false end end
	end
	return true
end
local function off(rig, i) local p, t = rig.p[i], rig.target[i] return sqrt((p[1] - t[1]) ^ 2 + (p[2] - t[2]) ^ 2 + (p[3] - t[3]) ^ 2) end
local function top(rig) local z = 0 for _, p in ipairs(rig.p) do z = max(z, p[3]) end return z end
local stand = H.idle(0)

print("-- what has gear")
local FRONT, HOOD, JACKET = 9, 10, 11
local want = {merc = {CARRIER, CAP, HOOD}, gideon = {CARRIER, HOOD}, truck = {CAP, FRONT}, chef = {CHEF, APRON}, dj = {CAP, PHONES}, bodyg = {TIE, JACKET},
	bandit1 = {FRONT}, bandit2 = {BEANIE, FRONT}, bandit4 = {FRONT, HOOD}, ped1 = {CAP}, ped3 = {JACKET}, police = {}, motor = {}, ped2 = {}}
for name, ids in pairs(want) do
	local o = H.outfit(name)
	local M = C.load(o.rig.model.file, o.rig.model.index)
	check(table.concat(M.ids, ",") == table.concat(ids, ","), "gear of " .. name, table.concat(M.ids, ","))
end

print("-- whole and unhurt: nothing extra")
do
	local goon, o = man("merc")
	run(goon, o, 2, stand)
	check(#C.state(goon).list == 0 and C.wrap(goon, nil, stand) == nil, "intact goon has no rig and is drawn as before")
	local wound = {}
	check(C.wrap(goon, wound, stand) == wound, "a wounded but geared-up goon keeps the wounds' own draw object")
	local walkFalse = 0
	for f = 1, 300 do
		H.tick(1 / 60)
		C.update(goon, o.rig, {x = f * 1.3, y = 0, rot = f * 0.02, px = 48, py = 48, size = 96}, H.walk(math.floor(f / 2)), nil)
		walkFalse = walkFalse + #C.state(goon).list
	end
	check(walkFalse == 0, "walking and turning 5 s: nothing lets go")
end

print("-- plate carrier")
do
	local goon, o = man("gideon")
	run(goon, o, 0.2, stand)
	H.hole(goon, 0, -4, 34)          -- into the plate, not a strap
	run(goon, o, 0.3, stand)
	check(#C.state(goon).list == 0, "a hole in the plate cuts no strap")
	H.hole(goon, -3, -3.6, 39.5)
	local s = run(goon, o, 1.5, stand)
	local r = s.rigs[CARRIER]
	check(r and r.broke == 1 and s.broken["1:1"] and not s.off[CARRIER], "a hole in the right shoulder strap cuts that one strap")
	local drop = r.target[1][3] - r.p[1][3]
	check(drop > 2.5 and drop <= 5.6, "its corner sags", string.format("%.1f px down", drop))
	check(r.target[2][3] - r.p[2][3] < 1.6, "the other shoulder only slumps a little", string.format("%.1f px", r.target[2][3] - r.p[2][3]))
	check(not C.busy(goon), "and comes to rest")
	H.hole(goon, 3, -3.6, 39.5)
	run(goon, o, 1.5, stand)
	local d1, d2 = r.target[1][3] - r.p[1][3], r.target[2][3] - r.p[2][3]
	check(d1 > 7 and d2 > 7, "both shoulder straps: the front folds down", string.format("%.1f and %.1f px", d1, d2))
	check(not s.off[CARRIER], "still hanging by its sides")
	H.hole(goon, -4.9, -3.3, 32.6) H.hole(goon, 4.9, -3.3, 32.6)
	run(goon, o, 4, stand)
	check(s.off[CARRIER] and r.dropped, "all four cut: it drops off")
	check(top(r) < 9 and r.done and sane(r), "lies on the floor and stops", string.format("top %.1f px", top(r)))
	local x, y = 0, 0
	for _, p in ipairs(r.p) do x, y = x + p[1] / #r.p, y + p[2] / #r.p end
	check(sqrt(x * x + y * y) < 30, "near his feet", string.format("%.1f px", sqrt(x * x + y * y)))
end

print("-- follows a living man")
do
	local goon, o = man("gideon")
	run(goon, o, 0.1, stand)
	H.hole(goon, -3, -3.6, 39.5)
	local worst, pinned = 0, 0
	local place = {x = 0, y = 0, rot = 0, px = 48, py = 48, size = 96}
	for f = 1, 400 do
		H.tick(1 / 144)                     -- a fast screen: most frames have no physics step
		place.x, place.y, place.rot = f * 0.6, f * 0.3, f * 0.015
		C.update(goon, o.rig, place, H.walk(math.floor(f / 6)), nil)
		local r = C.state(goon).rigs[CARRIER]
		for i = 1, #r.p do worst = max(worst, off(r, i)) end
	end
	local r = C.state(goon).rigs[CARRIER]
	check(sane(r) and worst < 12, "walking and turning with a cut strap: stays on him", string.format("furthest point %.1f px", worst))
	place.x = place.x + 500
	H.tick(1 / 60) C.update(goon, o.rig, place, stand, nil)
	worst = 0
	for i = 1, #r.p do worst = max(worst, off(r, i)) end
	check(worst < 12, "put elsewhere by the game: goes along", string.format("%.1f px", worst))
	local x, y, z = C.fromBody(place, C.toBody(place, 3, -4, 40))
	check(math.abs(x - 3) + math.abs(y + 4) + math.abs(z - 40) < 1e-6, "sprite frame and body frame convert both ways")
end

print("-- hats")
for _, name in ipairs({{"truck", CAP}, {"chef", CHEF}, {"dj", PHONES}}) do
	local goon, o = man(name[1])
	run(goon, o, 0.1, stand)
	H.hole(goon, 0, -3, 36)
	run(goon, o, 0.2, stand)
	check(not C.state(goon).off[name[2]], name[1] .. ": a body hit leaves the " .. C.GEAR[name[2]].name .. " on")
	local tries = 0
	while not C.state(goon).off[name[2]] and tries < 6 do
		tries = tries + 1
		H.hole(goon, 0.5, -2.8, 48, 2)
		run(goon, o, 0.05, stand)
	end
	local s = run(goon, o, 4, stand)
	local r = s.rigs[name[2]]
	check(s.off[name[2]] and r.done and sane(r) and top(r) < 10, name[1] .. ": head hits knock it off and it lies", string.format("after %d, top %.1f px", tries, top(r)))
end
do
	local goon, o = man("truck")
	U.wounds[goon].D.lost[H.bone.Head], U.wounds[goon].D.version = true, 1
	H.hole(goon, 0.5, -2.8, 48, 2)
	run(goon, o, 0.3, stand)
	check(not C.state(goon).off[CAP], "a head already off keeps its cap (it goes with the piece)")
	local goon2, o2 = man("gideon")
	run(goon2, o2, 0.1, stand)
	H.hole(goon2, -3, -3.6, 39.5)
	run(goon2, o2, 0.3, stand)
	U.wounds[goon2].D.split, U.wounds[goon2].D.version = true, 1
	run(goon2, o2, 0.3, stand)
	check(C.state(goon2).off[CARRIER], "cut in two with a loose carrier: it falls")
end

print("-- explosions")
do
	local goon, o = man("merc")
	U.goons.blasts = {{x = 25, y = 0, t = H.clock.t}}
	local s = run(goon, o, 3, stand)
	check(s.off[CAP], "a near blast takes the cap")
	check(s.rigs[CARRIER] and s.rigs[CARRIER].broke >= 1, "and cuts straps", s.rigs[CARRIER] and s.rigs[CARRIER].broke .. " of 4")
	local far, o2 = man("merc")
	U.goons.blasts = {{x = 400, y = 0, t = H.clock.t}}
	check(#run(far, o2, 0.5, stand).list == 0, "a far one does nothing")
	U.goons.blasts = {}
end

print("-- dying (real ragdoll, hat shaken off by the hard stop)")
local function die(outfit, seed, way)
	local goon, o = man(outfit)
	math.randomseed(seed)
	local rag = R.new(H.skel, stand, {0, 0}, nil, "dead")
	R.die(rag, {dx = 0, dy = 1, m = way == "thrown" and 70 or 6, offset = 1, way = way, zone = "chest"})
	local body = {rag = rag}
	H.tick(1) C.update(goon, o.rig, nil, R.matrices(rag), body)
	for _ = 1, 400 do
		R.update(rag, 1 / 60)
		H.tick(1 / 60)
		C.update(goon, o.rig, nil, R.matrices(rag), body)
		local s = C.state(goon)
		for _, id in ipairs(s.list) do if s.off[id] then C.fall(s, s.rigs[id], 1 / 60) end end
		local s2, resting = C.state(goon), true
		for _, id in ipairs(s2.list) do if s2.off[id] and not s2.rigs[id].done then resting = false end end
		if rag.done and resting and not C.busy(goon) then break end
	end
	R.remove(rag)                        -- or the next one lands on him
	return goon, o, C.state(goon), body
end
do
	local ways = {"sack", "step", "stumble", "spin", "legs", "thrown"}
	for _, g in ipairs({{"truck", CAP}, {"chef", CHEF}, {"bandit2", BEANIE}}) do
		local lost, n, bad = 0, 0, 0
		for _, way in ipairs(ways) do
			for seed = 1, 10 do
				local _, _, s = die(g[1], seed, way)
				n = n + 1
				if s.off[g[2]] then lost = lost + 1 if not sane(s.rigs[g[2]]) or top(s.rigs[g[2]]) > 14 then bad = bad + 1 end end
			end
		end
		local share = lost / n
		check(bad == 0 and (g[2] == BEANIE and share > 0.15 and share < 0.6 or g[2] ~= BEANIE and share > 0.5 and share < 0.9),
			"falling: " .. C.GEAR[g[2]].name .. (g[2] == BEANIE and " is tight, comes off in some falls" or " is lost in most falls"), string.format("%d of %d deaths", lost, n))
	end
	for _, g in ipairs({{"chef", APRON}, {"bodyg", TIE}}) do
		local goon, o, s = die(g[1], 3, "stumble")
		local r = s.rigs[g[2]]
		local worst = 0
		for i = 1, #r.p do worst = max(worst, off(r, i)) end
		check(r and sane(r) and worst < 9 and not C.busy(goon), C.GEAR[g[2]].name .. " sways while he falls, then rests", string.format("furthest %.1f px", worst))
	end
	-- a strap shot on a corpse: the settled body is drawn again until the carrier rests
	local goon, o, s, body = die("gideon", 5, "sack")
	H.hole(goon, -3, -3.6, 39.5) H.hole(goon, 3, -3.6, 39.5)
	H.tick(1 / 60) C.update(goon, o.rig, nil, R.matrices(body.rag), body)
	check(C.busy(goon), "straps shot on a corpse: busy, so it is redrawn")
	local frames = 0
	while C.busy(goon) and frames < 600 do frames = frames + 1 H.tick(1 / 60) C.update(goon, o.rig, nil, R.matrices(body.rag), body) end
	local r = s.rigs[CARRIER]
	local worst = 0
	for i = 1, #r.p do worst = max(worst, off(r, i)) end
	check(frames < 600 and sane(r) and worst < 17, "then rests, hinged on him (a flap turned right over is 16 px)", string.format("%.1f s, furthest %.1f px", frames / 60, worst))
end

print("-- hinged cloth: shirt fronts, jacket fronts, hoods")
local function opening(s) local out = {} for id, f in pairs(s.flaps) do out[id] = math.max(f.o[1], f.o[2]) end return out end
do
	local goon, o = man("bandit1")
	run(goon, o, 2, stand)
	check(C.wrap(goon, nil, stand) == nil, "standing still the shirt is shut and drawn with the body")
	local widest = 0
	for f = 1, 300 do
		H.tick(1 / 60)
		C.update(goon, o.rig, {x = f * 1.6, y = 0, rot = 0, px = 48, py = 48, size = 96}, H.walk(math.floor(f / 2)), nil)
		widest = max(widest, C.state(goon).flaps[FRONT].o[1], C.state(goon).flaps[FRONT].o[2])
	end
	check(widest > 0.04 and widest < 0.45, "on the move it flutters a little, never wide open", string.format("%.2f", widest))
	local ways = {"sack", "step", "stumble", "spin", "legs", "thrown"}
	local n, open, sum, late = 0, 0, 0, 0
	for _, way in ipairs(ways) do
		for seed = 1, 4 do
			local g, _, s = die("bandit1", seed, way)
			local v = opening(s)[FRONT]
			n, sum = n + 1, sum + v
			if v > 0.55 then open = open + 1 end
			if C.busy(g) then late = late + 1 end
		end
	end
	check(open >= n * 0.7, "falling: it splays open and stays so", string.format("%d of %d, mean %.2f", open, n, sum / n))
	check(late == 0, "and comes to rest", late .. " still moving")
	local g, o2, s, body = die("bandit1", 2, "sack")
	local m = R.matrices(body.rag)
	local w = C.wrap(g, nil, m, 0, 0)
	H.shader.bones = m
	for i = #H.drawn, 1, -1 do H.drawn[i] = nil end
	w.geometry(H.shader, o2.rig.model)
	check(#H.drawn == 2 and H.drawn[1].hide[FRONT + 1] == 1 and #H.drawn[2].bones <= H.NB, "open: body without the fronts, fronts drawn with their own matrices", #H.drawn .. " draws")
	local bad = false
	for _, mat in ipairs(H.drawn[2].bones) do for k = 1, 16 do if mat[k] ~= mat[k] then bad = true end end end
	check(not bad, "matrices are numbers")
	C.mask(g)
	check(H.shader.hide[FRONT + 1] == 0, "severed pieces keep their shirt")
	C.mask()
	U.wounds[g].D.split, U.wounds[g].D.version = true, 1
	run(g, o2, 0.1, stand)
	check(C.wrap(g, nil, stand) == nil, "cut in two: the halves are drawn shut")
	local t0 = os.clock()
	local g3, o3 = man("bandit1")
	for f = 1, 20000 do H.tick(1 / 60) C.update(g3, o3.rig, nil, stand, nil) end
	print(string.format("      cost of a shirt goon: %.1f us a frame", (os.clock() - t0) / 20000 * 1e6))
end

print("-- drawing")
do
	local goon, o = man("merc")
	run(goon, o, 0.1, stand)
	H.hole(goon, 0.5, -2.8, 48, 2)
	H.hole(goon, -3, -3.6, 39.5)
	run(goon, o, 0.3, stand)
	local seen = {}
	local mark = {send = function() end}
	love.graphics.getShader = function() return mark end
	local skinMesh = {typeOf = function(_, t) return t == "Mesh" end}
	local wound = {geometry = function() seen.geo = {unpack(H.shader.hide)} end, paint = function() love.graphics.draw(skinMesh) end}
	local w = C.wrap(goon, wound, stand)
	H.shader.bones = stand
	for i = #H.drawn, 1, -1 do H.drawn[i] = nil end
	w.geometry(H.shader, o.rig.model)
	check(seen.geo[2] == 1 and seen.geo[3] == 1, "the body is drawn without the loose carrier and cap")
	local loosePieces = #H.drawn
	local draw = love.graphics.draw
	for i = #H.drawn, 1, -1 do H.drawn[i] = nil end
	w.paint({}, 96, stand)
	check(#H.drawn == 1 + loosePieces and love.graphics.draw == draw, "bullet holes are painted on the loose pieces too", #H.drawn .. " draws")
	for i = #H.drawn, 1, -1 do H.drawn[i] = nil end
	w.geometry(H.shader, o.rig.model)
	check(H.shader.hide[2] == 0 and H.shader.hide[3] == 0, "nothing stays hidden afterwards")
	local s = C.state(goon)
	check(#H.drawn == (s.off[CAP] and 1 or 2), "loose gear still on him is drawn in his picture, fallen gear is not")
	C.mask(goon)
	check(H.shader.hide[3] == 1, "a severed head drawn next shows no lost cap")
	C.mask()
	check(H.shader.hide[3] == 0, "mask cleared")
	-- fallen things as their own sprites
	local made, shown = 0, 0
	game = {playerActor = {getAvatar = function() return "level" end}}
	C.host({draw3d = function(_, _, _, _, _, extra) made = made + 1 extra.wound.geometry(H.shader) end, makePair = function() return {} end,
		show = function() shown = shown + 1 end, release = function() end, toSheet = function() end})
	local av = {owner = goon, addShadowSpritebatch = function() end}
	for _ = 1, 400 do H.tick(1 / 60) C.objects(av, {}) end
	check(made > 1 and shown == 400 and s.rigs[CAP].done, "the cap flies as its own sprite, is shown every frame, drawn only while moving", made .. " pictures for 400 frames")
	C.release(av)
	check(s.rigs[CAP].av == nil, "released with the goon")
end

print("-- budget and timing")
do
	local many = {}
	for i = 1, 40 do
		local goon, o = man("gideon")
		run(goon, o, 0.02, stand)
		H.hole(goon, -3, -3.6, 39.5)
		H.tick(1 / 60) C.update(goon, o.rig, nil, stand, nil)
		many[i] = {goon, o}
	end
	local most = 0
	for f = 1, 30 do
		H.tick(1 / 60)
		for _, g in ipairs(many) do C.update(g[1], g[2].rig, {x = f, y = 0, rot = 0, px = 48, py = 48, size = 96}, stand, nil) end
		most = max(most, C.stats.steps)
	end
	check(most <= C.BUDGET * 3 and C.stats.skipped > 0, "40 hurt goons: physics for at most " .. C.BUDGET .. " rigs a frame, the rest ride along", most .. " steps")
	local ok = true
	for _, g in ipairs(many) do ok = ok and sane(C.state(g[1]).rigs[CARRIER]) end
	check(ok, "none of them flies apart")
	local function time(n, fn)
		collectgarbage("collect")
		local t = os.clock()
		for i = 1, n do fn(i) end
		return (os.clock() - t) / n * 1e6
	end
	local quiet, qo = man("merc")
	run(quiet, qo, 0.02, stand)
	local tq = time(100000, function() H.tick(1 / 60) C.update(quiet, qo.rig, nil, stand, nil) end)
	local hurt, ho = many[1][1], many[1][2]
	local r = C.state(hurt).rigs[CARRIER]
	local ta = time(20000, function(i) H.tick(1 / 60) r.still = 0 C.update(hurt, ho.rig, {x = i % 3, y = 0, rot = 0, px = 48, py = 48, size = 96}, stand, nil) end)
	local tw = time(20000, function() C.wrap(hurt, nil, stand).geometry(H.shader, ho.rig.model) end)
	local tall = time(300, function(i) H.tick(1 / 60) for _, g in ipairs(many) do C.update(g[1], g[2].rig, {x = i % 5, y = 0, rot = 0, px = 48, py = 48, size = 96}, stand, nil) end end)
	print(string.format("      per goon and frame: unhurt %.1f us, hurt and moving %.1f us, matrices for drawing %.1f us; 40 hurt goons %.2f ms a frame", tq, ta, tw, tall / 1000))
	check(tq < 20 and ta < 200 and tall < 4000, "cheap enough")
end
do
	local gl = os.clock()
	local f = assert(io.open(H.here .. "/renderer.lua", "rb"))
	local src = f:read("*a") f:close()
	check(loadstring(src, "renderer") ~= nil, "renderer.lua compiles")
end
print(string.format("%d passed, %d failed", passed, failed))
