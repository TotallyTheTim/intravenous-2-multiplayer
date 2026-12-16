-- pass/fail checks of the dying. args: mod files, code folder, this folder
local C = assert(loadfile(arg[3] .. "/common.lua"))()
local R = C.R
local sqrt, max, min, abs = math.sqrt, math.max, math.min, math.abs
local base = assert(loadstring(assert(io.open(arg[3] .. "/base/ragdoll.lua", "rb")):read("*a"), "base"))()
local fails = 0
local function check(name, ok, note)
	if not ok then fails = fails + 1 end
	print((ok and "pass  " or "FAIL  ") .. name .. (note and ("   " .. note) or ""))
end
local function dist(a, b) return sqrt((a[1] - b[1]) ^ 2 + (a[2] - b[2]) ^ 2 + (a[3] - b[3]) ^ 2) end
local BONES = {{"pelvis", "chest"}, {"chest", "neck"}, {"neck", "head"}, {"shL", "elL"}, {"elL", "wrL"}, {"shR", "elR"}, {"elR", "wrR"},
	{"hipL", "knL"}, {"knL", "anL"}, {"hipR", "knR"}, {"knR", "anR"}}

-- run one body to rest, measuring
local function run(o, during)
	local rag, hit = C.body(o)
	local len = {} for i, b in ipairs(BONES) do len[i] = dist(rag.p[b[1]], rag.p[b[2]]) end
	local mid0 = {(rag.p.pelvis[1] + rag.p.chest[1]) / 2, (rag.p.pelvis[2] + rag.p.chest[2]) / 2}
	hit()
	local m = {T = rag.T, t = 0, stretch = 0, fast = 0, legfast = 0, high = 0, slide = 0, steps = 0, held = 0, weak = true, last = 1, nan = false}
	local before, planted = {}, {}
	local function copy() for n, p in pairs(rag.p) do before[n] = {p[1], p[2], p[3]} end end
	copy()
	repeat
		if during then during(rag, m.t) end
		(o.module or R).update(rag, 1 / 120)
		m.t = m.t + 1 / 120
		for n, p in pairs(rag.p) do
			if p[1] ~= p[1] or p[3] ~= p[3] then m.nan = true end
			m.fast = max(m.fast, dist(p, before[n]) * 120)
		end
		for _, q in ipairs({"L", "R"}) do
			local a, h = rag.p["an" .. q], rag.p.pelvis
			local rel = sqrt((a[1] - before["an" .. q][1] - h[1] + before.pelvis[1]) ^ 2 + (a[2] - before["an" .. q][2] - h[2] + before.pelvis[2]) ^ 2)
			m.legfast = max(m.legfast, rel * 120)
			m.high = max(m.high, a[3])
			local f = rag.bal and rag.bal.foot[q]
			local now = f and f.planted and not (rag.bal.swing and rag.bal.swing.q == q)
			local key = now and (f.x * 1000 + f.y)
			if now and planted[q] == key then m.slide = max(m.slide, sqrt((a[1] - before["an" .. q][1]) ^ 2 + (a[2] - before["an" .. q][2]) ^ 2)) end
			planted[q] = key
		end
		if rag.bal then m.steps, m.held = max(m.steps, rag.bal.steps), m.t end
		if (rag.strong or 0) > m.last + 1e-9 then m.weak = false end
		if (rag.age or 0) > 1 / 100 then m.last = rag.strong end
		for i, b in ipairs(BONES) do m.stretch = max(m.stretch, abs(dist(rag.p[b[1]], rag.p[b[2]]) - len[i])) end
		if not m.down and rag.p.pelvis[3] < 14 then m.down = m.t end
		copy()
	until rag.done or m.t > 6
	local p = rag.p
	m.mx, m.my = (p.pelvis[1] + p.chest[1]) / 2 - mid0[1], (p.pelvis[2] + p.chest[2]) / 2 - mid0[2]
	m.moved, m.done, m.rag, m.from = sqrt(m.mx ^ 2 + m.my ^ 2), rag.done, rag, mid0
	m.down = m.down or 9
	(o.module or R).remove(rag)
	return m
end

local N = 40
local all = {}
for _, from in ipairs({"front", "behind", "left", "right"}) do
	local d, good, stepped, long = C.DIRS[from], 0, 0, 0
	for s = 1, N do
		local r = run({from = from, seed = 100 + s})
		all[#all + 1] = r
		local c = r.rag.p.chest
		if (c[1] - r.from[1]) * d[1] + (c[2] - r.from[2]) * d[2] > 4 then good = good + 1 end
		if r.T > 0.45 then long = long + 1 if r.steps > 0 then stepped = stepped + 1 end end
	end
	check("shot from " .. from .. " goes down away from the shooter", good >= N * 0.9, good .. "/" .. N)
	check("shot from " .. from .. ": a foot steps to catch him (strength > 0.45 s)", stepped >= long * 0.85, stepped .. "/" .. long)
end
local function worst(k) local v = 0 for _, r in ipairs(all) do v = max(v, r[k]) end return v end
local function count(f) local n = 0 for _, r in ipairs(all) do if f(r) then n = n + 1 end end return n end
check("no NaN", count(function(r) return r.nan end) == 0)
check("all settle by themselves (before the 4 s cut)", count(function(r) return not r.done or r.t > 3.99 end) <= #all * 0.03,
	count(function(r) return r.t > 3.99 end) .. " of " .. #all .. " cut, longest " .. string.format("%.2f", worst("t")))
check("a shot: strength 0.2 to 0.8 s, random", count(function(r) return r.T < 0.2 or r.T > 0.8 end) == 0 and count(function(r) return r.T < 0.35 end) > 5 and count(function(r) return r.T > 0.65 end) > 5)
do
	local lo, hi, held, short, ko = 9, 0, 0, 0, {}
	for s = 1, 40 do
		local r = run({knife = true, seed = 1100 + s})
		lo, hi, held = min(lo, r.T), max(hi, r.T), held + r.held
		local u = run({unconscious = true, seed = 1200 + s})
		ko.T, ko.held, ko.done = max(ko.T or 0, u.T), max(ko.held or 0, u.held), (ko.done or 0) + (u.done and 1 or 0)
		ko.style = u.rag.style.tone
		short = max(short, abs(run({zone = "head", seed = 1300 + s}).T - 0.1))
	end
	check("thrown knife: 1.2 to 1.4 s, he fights it", lo >= 1.2 and hi <= 1.4 and hi - lo > 0.1 and held / 40 > 0.8, string.format("%.2f..%.2f, on his feet %.2f s", lo, hi, held / 40))
	check("head shot: 0.1 s", short < 1e-9)
	check("knocked out: a 0.2 s struggle, then sinks with its own higher tone", ko.T == 0.2 and ko.held > 0.05 and ko.held <= 0.21 and ko.style > 1.2, string.format("held %.2f s", ko.held))
end
do
	-- the hold on the body fades evenly: no step in the strength, and the hips sink all the way through it
	local worstStep, sank = 0, 0
	for s = 1, 20 do
		local last, hips, half = nil, {}, nil
		local r = run({T = 1.3, way = "sack", seed = 1400 + s}, function(g, t)
			if last and g.age < 1.3 then worstStep = max(worstStep, last - g.strong) end
			last = t > 0 and g.strong or nil
			hips[#hips + 1] = g.p.pelvis[3]
		end)
		local a, b, c = hips[1], hips[math.floor(0.45 * 120)] or 0, hips[math.floor(0.85 * 120)] or 0
		if b < a - 0.5 and c < b - 1 then sank = sank + 1 end
	end
	check("strength fades evenly, never cut", worstStep < 0.01, string.format("largest step %.4f", worstStep))
	check("knees give way gradually (hips lower at 0.45 s, lower again at 0.85 s)", sank >= 17, sank .. "/20")
end
do
	-- arms: no flailing; legs: no kicking
	local hand, above, foot = 0, 0, 0
	for _, from in ipairs({"front", "behind", "left", "right"}) do
		for s = 1, 15 do
			local before
			run({from = from, seed = 1500 + s}, function(g, t)
				local c = g.p.chest
				if g.bal then
					for _, n in ipairs({"wrL", "wrR"}) do
						local w = g.p[n]
						if before and t > 0.05 then hand = max(hand, dist({w[1] - c[1], w[2] - c[2], w[3] - c[3]}, before[n]) * 120) end
						above = max(above, w[3] - g.p.head[3])
					end
				end
				before = {}
				for _, n in ipairs({"wrL", "wrR"}) do before[n] = {g.p[n][1] - c[1], g.p[n][2] - c[2], g.p[n][3] - c[3]} end
				if g.braced then foot = max(foot, g.p.anL[3], g.p.anR[3]) end
			end)
		end
	end
	check("no arm flailing: hands stay below the head and move gently", above < 2 and hand < 170, string.format("%.1f px against the head, %.0f px/s", above, hand))
	check("no kicking in the air (ankle height after a shot on his feet)", foot < 9, string.format("%.1f px", foot))
end
check("strength only fades", count(function(r) return not r.weak end) == 0)
check("planted feet do not slide", worst("slide") < 0.3, string.format("%.3f px per step", worst("slide")))
check("limbs hold their length", worst("stretch") < 2.5, string.format("%.2f px", worst("stretch")))
local oldFast, oldLeg = 0, 0
for _, from in ipairs({"front", "behind", "left", "right"}) do
	for s = 1, N do local r = run({from = from, seed = 100 + s, module = base}) oldFast, oldLeg = max(oldFast, r.fast), max(oldLeg, r.legfast) end
end
check("no explosion (fastest joint, against the sack of before)", worst("fast") < oldFast * 1.1, string.format("%.0f px/s, before %.0f", worst("fast"), oldFast))
check("legs do not whip (ankle against the hips)", worst("legfast") < oldLeg * 1.1, string.format("%.0f px/s, before %.0f", worst("legfast"), oldLeg))
check("no leg kicked up (ankle height)", worst("high") < 16, string.format("%.1f px", worst("high")))
check("stays on the spot enough (moved)", worst("moved") < 75, string.format("most %.0f px (30 px = 1 m)", worst("moved")))

local function mean(k, o)
	local v = 0
	for s = 1, N do local q = {} for a, b in pairs(o) do q[a] = b end q.seed = 300 + s v = v + run(q)[k] end
	return v / N
end
local d0, d4, d11 = mean("down", {T = 0.1, way = "sack"}), mean("down", {T = 0.4, way = "sack"}), mean("down", {T = 1.3, way = "sack"})
check("the longer he has strength, the longer he stays up", d4 > d0 + 0.15 and d11 > d4 + 0.3, string.format("hips down after %.2f / %.2f / %.2f s (strength 0.1 / 0.4 / 1.3)", d0, d4, d11))

local heads, hmax, hbal = 0, 0, 0
for s = 1, N do
	local r = run({zone = "head", seed = 500 + s})
	heads, hmax, hbal = heads + r.T, max(hmax, r.down), hbal + r.held
end
check("head shot: no balancing", hbal == 0)
check("head shot: drops at once", hmax < 0.6, string.format("slowest %.2f s", hmax))

for _, w in ipairs({"remington_870"}) do
	local held, far = 0, 0
	for s = 1, N do local r = run({weapon = w, seed = 700 + s}) held, far = max(held, r.held), far + r.moved end
	check("close shotgun: no balancing, still thrown", held == 0 and far / N > 30, string.format("moved %.0f px", far / N))
end
do
	local held = 0
	for s = 1, 10 do
		local r = run({T = 1.1, seed = 800 + s}, function(rag, t) if abs(t - 0.25) < 1e-4 then R.blast(rag, 0, -40, 0.8) end end)
		held = max(held, r.held)
	end
	check("a grenade ends the balancing", held <= 0.26, string.format("held until %.2f s", held))
end

for _, key in ipairs({"legL", "knR", "anL"}) do
	local q = key:sub(-1)
	local pinned, held, two = 0, 0, 0
	for s = 1, N do
		local lame = {[key] = true}
		local rag
		local r = run({T = 1.1, way = "sack", lame = lame, seed = 900 + s}, function(g)
			if g.bal and g.bal.swing and g.bal.swing.q == q then pinned = pinned + 1 end
		end)
		held, two = held + r.down, two + run({T = 1.1, way = "sack", seed = 900 + s}).down
	end
	check("leg gone (" .. key .. "): it neither steps nor holds, he drops sooner", pinned == 0 and held < two * 0.9, string.format("down %.2f s against %.2f s", held / N, two / N))
end
do
	local both = run({T = 1.1, lame = {legL = true, legR = true}, seed = 5})
	check("both legs gone: no balancing", both.held == 0 and both.done)
	local head = run({T = 1.1, lame = {head = true}, seed = 5})
	local split = run({T = 1.1, lame = {split = true}, seed = 5})
	check("head gone or split: limp", head.held == 0 and split.held == 0 and head.rag.T == 0)
	local mid = run({T = 1.1, seed = 5}, function(g, t) if t > 0.3 then g.um3dLame = {legL = true, legR = true} end end)
	check("legs shot off while balancing: lets go", mid.held <= 0.31, string.format("%.2f s", mid.held))
end

-- a wall right behind him
do
	local worstIn, ok = 0, true
	for s = 1, 20 do
		local r = run({T = 1.1, seed = 1000 + s, around = {polys = {{-60, 12, 60, 12, 60, 24, -60, 24}}, circles = {}, anchor = {0, 0}}},
			function(g) for _, p in pairs(g.p) do worstIn = max(worstIn, p[2] - 12) end end)
		ok = ok and r.done
	end
	check("a wall behind him holds", ok and worstIn < 1.5, string.format("%.2f px in", worstIn))
end

-- the frame changes under a balancing body (the renderer does this once, the game when it moves him)
do
	local jump, moved = 0, false
	local prev
	run({T = 1.1, seed = 12}, function(g, t)
		if not moved and t > 0.3 then
			local before = {} for n, p in pairs(g.p) do before[n] = {p[1], p[2], p[3]} end
			R.reframe(g, {0, -1, 0, 1, 0, 0, 0, 0, 1}, {100, 50, 0})
			moved = true
			prev = {} for n, p in pairs(before) do prev[n] = {100 - p[2], 50 + p[1], p[3]} end
		elseif prev then
			for n, p in pairs(g.p) do jump = max(jump, dist(p, prev[n])) end
			prev = nil
		end
	end)
	check("turned and moved while balancing: no jump", moved and jump < 3, string.format("%.2f px in the next step", jump))
end
do
	local r = run({T = 1.1, seed = 13}, function(g, t)
		if t > 0.3 and t < 0.5 then R.pin(g, {pelvis = {0, 0, 30, 1}}) elseif g.pins then R.pin(g, nil) end
	end)
	check("picked up while balancing: lets go and settles", r.held <= 0.31 and r.done)
	local hit = run({T = 1.1, seed = 14}, function(g, t) if abs(t - 0.2) < 1e-4 then R.impulse(g, g.p.chest[1], g.p.chest[2], 0, 1, 9, 9) end end)
	check("another small hit while dying is taken in its stride", hit.done and not hit.nan)
end

-- unconscious: more tone than before
local function tone(module)
	-- how far knees, elbows and neck are from the relaxed pose half way down and lying, over 30 falls
	local off, settled, n = 0, 0, 0
	for s = 1, 30 do
		math.randomseed(40 + s)
		local rag = module.new(C.meta, C.pose, {0, 1}, nil, "out")
		local t = 0
		while not rag.done and t < 6 do
			module.update(rag, 1 / 60) t = t + 1 / 60
			if abs(t - 0.6) < 0.01 or (rag.done) then
				for _, j in ipairs({{"hipL", "knL", "anL", 0.95}, {"hipR", "knR", "anR", 0.95}, {"shL", "elL", "wrL", 1.35}, {"shR", "elR", "wrR", 1.35}}) do
					local a, b, c = rag.p[j[1]], rag.p[j[2]], rag.p[j[3]]
					local u, v = {b[1] - a[1], b[2] - a[2], b[3] - a[3]}, {c[1] - b[1], c[2] - b[2], c[3] - b[3]}
					local cs = (u[1] * v[1] + u[2] * v[2] + u[3] * v[3]) / (sqrt(u[1] ^ 2 + u[2] ^ 2 + u[3] ^ 2) * sqrt(v[1] ^ 2 + v[2] ^ 2 + v[3] ^ 2))
					off, n = off + abs(math.acos(max(-1, min(1, cs))) - j[4]), n + 1
				end
			end
		end
		if rag.done and t < 3.99 then settled = settled + 1 end
		module.remove(rag)
	end
	return off / n, settled
end
local now, settled = tone(R)
local was = tone(base)
check("unconscious keeps more tone than before", now < was * 0.92, string.format("%.2f rad from the relaxed pose, was %.2f", now, was))
check("unconscious settles", settled >= 29, settled .. "/30")
do
	math.randomseed(3)
	local rag = R.new(C.meta, C.pose, {0, 1}, nil, "out")
	for i = 1, 200 do R.update(rag, 1 / 60) end
	local changed = R.slacken(rag)
	local t = 0 while not rag.done and t < 6 do R.update(rag, 1 / 60) t = t + 1 / 60 end
	check("killed while out: goes slack, settles", changed and rag.done and not R.slacken(rag) and t < 3 and rag.T == 0, string.format("%.2f s", t))
	R.remove(rag)
end

-- joints: nothing folds flat, nothing snaps shut, and against before
do
	local measure = assert(loadfile(arg[3] .. "/joints.lua"))(C)
	local now, J = measure(R)
	local old = measure(base)
	print("      joint     sharpest fold (deg, 180 = straight)   fastest (deg/s)      99th percentile (deg/s)")
	print("                before    now                         before    now        before    now")
	for _, j in ipairs(J) do
		local a, b = old[j[1]], now[j[1]]
		print(string.format("      %-9s %6.0f %6.0f %35.0f %6.0f %13.0f %6.0f", j[1], a.fold, b.fold, a.speed, b.speed, a.p99, b.p99))
	end
	-- {least fold, most speed}
	local LIM = {elbow = {60, 700}, knee = {64, 700}, hip = {74, 620}, waist = {128, 420}, neck = {118, 560}, shoulder = {0, 800}}
	for _, j in ipairs(J) do
		local b, l = now[j[1]], LIM[j[1]]
		if l[1] > 0 then check(j[1] .. ": never folds flat", b.fold >= l[1], string.format("%.0f deg, at least %d", b.fold, l[1])) end
		check(j[1] .. ": never snaps", b.speed <= l[2], string.format("%.0f deg/s, at most %d", b.speed, l[2]))
	end
end

-- shoulders: attached to the chest, the arm neither through the trunk nor far behind the back (skin: shoulder_skin.py)
do
	local measure = assert(loadfile(arg[3] .. "/shoulder.lua"))(C)
	local now, old = measure(R), measure(base)
	check("shoulders stay on the chest (distance to chest and neck)", now.drift < 0.8, string.format("%.2f px at most, before %.2f", now.drift, old.drift))
	check("arms do not go through the trunk", now.deep / now.n < 0.01 and now.restIn <= now.restN * 0.01, string.format("%.1f%% of frames (before %.1f%%), at rest %d/%d (before %d/%d)",
		100 * now.deep / now.n, 100 * old.deep / old.n, now.restIn, now.restN, old.restIn, old.restN))
	check("elbows do not go far behind the back", now.behind < 10, string.format("%.1f px, before %.1f", now.behind, old.behind))
end

-- the dead still hold a little: settled bodies rest off their stops, and a broken part does not
do
	local function atStop(passive, lame)
		local keep = R.PASSIVE
		R.PASSIVE = passive
		local deep, n = 0, 0
		for s = 1, 60 do
			local r = run({from = ({"front", "behind", "left", "right"})[s % 4 + 1], seed = 1600 + s, lame = lame})
			local p = r.rag.p
			for _, q in ipairs({"L", "R"}) do
				for _, j in ipairs({{"sh", "el", "wr", 2.0}, {"hip", "kn", "an", 1.9}}) do
					local a, b, c = p[j[1] .. q], p[j[2] .. q], p[j[3] .. q]
					local u, v = {b[1] - a[1], b[2] - a[2], b[3] - a[3]}, {c[1] - b[1], c[2] - b[2], c[3] - b[3]}
					local bend = math.acos(max(-1, min(1, (u[1] * v[1] + u[2] * v[2] + u[3] * v[3]) / (dist(a, b) * dist(b, c)))))
					deep, n = deep + max(0, bend - (j[4] - 0.9)) + max(0, 0.45 - bend), n + 1
				end
			end
		end
		R.PASSIVE = keep
		return deep / n
	end
	local with, without = atStop(R.PASSIVE), atStop(0)
	check("the dead keep a passive hold: settled elbows and knees rest less far into their limits", R.PASSIVE > 0 and with < without * 0.75,
		string.format("%.3f rad past the soft range, %.3f without", with, without))
	local lame = {legL = true, legR = true, armL = true, armR = true, head = true, split = true}
	local a, b = atStop(0.035, lame), atStop(0, lame)
	check("broken or severed parts have none", abs(a - b) < 1e-9, string.format("%.4f against %.4f", a, b))
end

-- cost: ms per body per 60 Hz frame, while dying against the sack of before
local function cost(module, o)
	local bodies, frames, t = {}, 0, 0
	for s = 1, 20 do
		math.randomseed(s)
		local rag = module.new(C.meta, C.pose, {0, 0}, nil, "dead")
		module.die(rag, {dx = 0, dy = 1, m = 6, zone = "chest", way = "sack"})
		if o then rag.T = o end
		local c = os.clock()
		for i = 1, 66 do module.update(rag, 1 / 60) end
		t, frames = t + os.clock() - c, frames + 66
		module.remove(rag)
	end
	return t / frames * 1000
end
local a, b = cost(R, 1.2), cost(base)
check("cost while dying", a < b * 2.2 + 0.05, string.format("%.3f ms per body per frame, the sack of before %.3f", a, b))
assert(loadstring(assert(io.open(arg[3] .. "/renderer.lua", "rb")):read("*a"), "renderer"))
check("renderer.lua compiles", true)
print(fails == 0 and "ALL PASS" or (fails .. " FAILED"))
