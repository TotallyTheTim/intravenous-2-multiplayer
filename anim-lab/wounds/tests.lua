local H = assert(loadfile(arg[1] .. "/harness.lua"))()
local C, M, R = H.C, H.M, H.R
local fails, total = 0, 0
local function check(name, ok, detail)
	total = total + 1
	if not ok then fails = fails + 1 end
	print((ok and "PASS " or "FAIL ") .. name .. (detail and ("  [" .. detail .. "]") or ""))
end
local idle = H.idle()
local function z(h) return h.at[3] end
local function shot(kind, ammo, dmg, x, seed, mats)
	return H.shoot({}, mats or idle, x or 0, 0, 0, -1, kind, dmg or 32, ammo or "9x19MM", false, C.rng(seed or 5))
end
-- front = -y; a bullet going +y enters the front
local function front(kind, ammo, dmg, x, seed) return H.shoot({}, idle, x or 0, 0, 0, 1, kind, dmg or 32, ammo or "9x19MM", false, C.rng(seed or 5)) end
local head, heart, nip = C.anchor(M, idle, "head"), C.anchor(M, idle, "heart"), C.anchor(M, idle, "body")
print(string.format("anchors z: head %.1f heart %.1f nipple %.1f", head[3], heart[3], nip[3]))
local hs = front("head")
check("headshot lands in the head", hs[1] and hs[1].region == C.HEAD, hs[1] and string.format("z %.1f", z(hs[1])))
hs = front("head", nil, nil, 9)
check("headshot with the line beside the head still hits the head", hs[1] and hs[1].region == C.HEAD)
hs = front("heart", nil, nil, 1)
check("aimed non-crit lands at heart height on the torso", hs[1] and hs[1].region == C.TORSO and math.abs(z(hs[1]) - heart[3]) < 1.2, hs[1] and string.format("z %.1f x %.1f", z(hs[1]), hs[1].x))
local zs, n, worst = 0, 0, 0
for i = 1, 60 do
	hs = front("body", nil, nil, (i % 7) - 3, 100 + i)
	if hs[1] then n = n + 1 zs = zs + z(hs[1]) worst = math.max(worst, math.abs(z(hs[1]) - nip[3])) end
end
check("unaimed: nipple height with small deviation", n == 60 and math.abs(zs / n - nip[3]) < 1 and worst < 3.6, string.format("%d hits, mean %.2f, worst off %.2f", n, zs / n, worst))
hs = front("body", nil, nil, 3.5, 9)
check("sideways position follows the bullet line", hs[1] and math.abs(hs[1].at[1] - 3.5) < 0.6, hs[1] and string.format("line x 3.5, hole x %.2f", hs[1].at[1]))
hs = front("body", "9x19MM", 32, 1)
check("9mm: entry and a bigger exit", #hs == 2 and hs[2].code == 2 and hs[2].r > hs[1].r * 1.3, #hs == 2 and string.format("in %.2f out %.2f", hs[1].r, hs[2].r))
check("entry faces the shooter, exit the far side", #hs == 2 and hs[1].at[2] < hs[2].at[2])
local r = {}
for _, w in ipairs({{"9x19MM", 32}, {"45ACP", 39}, {"50AE", 86}, {"5.56x45MM", 45}, {"7.62x39MM", 48}, {"7.62x51MM", 120}}) do
	local e, x = C.sizes(w[1], w[2])
	r[#r + 1] = string.format("%s %.2f/%.2f", w[1], e, x)
end
local function sz(a, d) return C.sizes(a, d) end
check("rifle clearly bigger than pistol, exit much bigger", sz("5.56x45MM", 45) > sz("9x19MM", 32) * 1.5 and select(2, sz("5.56x45MM", 45)) > select(2, sz("9x19MM", 32)) * 2.3
	and sz("7.62x51MM", 120) > sz("7.62x39MM", 48), table.concat(r, ", "))
local many = front("body", "5.56x45MM", 45, 7)
check("one bullet, one way in and at most one out (through an arm too)", #many <= 2 and many[1] and many[1].code == 1, #many .. " holes")
hs = front("body", "22LR", 27, 1)
check(".22 stays in the torso (no exit)", #hs == 1)
-- the close shotgun on an arm
local arm = C.joint(M, idle, "UpperArm.L")
local elbow = C.joint(M, idle, "ForeArm.L")
local ax = (arm[1] + elbow[1]) / 2
local function volley(x, dist, mats)
	local v, rng, acts, holes = C.volley(), C.rng(11), {}, {}
	for i = 1, 10 do
		local _, first = H.shoot(holes, mats or idle, x + rng.range(-1.2, 1.2), 0, 0, 1, "body", 13, "12G", true, rng)
		if first then local a = C.pellet(v, first, dist) if a then acts[#acts + 1] = a end end
	end
	return acts, holes
end
local function kinds(a) local t = {} for _, x in ipairs(a) do t[#t + 1] = x.kind .. ":" .. x.region end return table.concat(t, " ") end
local a = volley(ax, 40)
local armed
for _, x in ipairs(a) do if x.kind == "sever" and x.region == C.ARM_L then armed = x end end
check("close shotgun on the arm takes it off", armed ~= nil, kinds(a))
local D = C.damage()
local piece = armed and C.sever(M, D, C.cutAt(M, armed.bone), C.rng(2))
check("severed arm: body loses triangles, piece keeps them, caps on both", piece and #piece.tris > 500 and #piece.cap > 0 and #D.caps > 0, piece and (#piece.tris .. " tris"))
check("the same arm cannot come off twice", piece and C.sever(M, D, piece.name, C.rng(2)) == nil)
if piece then
	C.launch(piece, idle, 40, 60, 80, C.rng(4))
	for _ = 1, 200 do if piece.done then break end C.fly(piece, 0.05) end
	local worstz = 0
	for _, p in ipairs(piece.p) do worstz = math.max(worstz, p[3]) end
	check("the piece flies, comes to rest on the floor", piece.done and worstz < 4, string.format("t %.2f, top z %.1f, moved %.1f", piece.time, worstz,
		math.sqrt((piece.p[1][1] - piece.home[1]) ^ 2 + (piece.p[1][2] - piece.home[2]) ^ 2)))
end
a = volley(0, 40)
check("close shotgun to the chest makes a crater, no limb", a[1] and a[1].kind == "crater" and a[1].r >= 4, kinds(a))
a = volley(0, 120)
check("shotgun at range: separate pellet holes only", #a == 0, kinds(a))
-- explosions: the same flesh and bone
local function blast(kind, d, seed, lx, ly, M_)
	local I, D = C.integrity(), C.damage()
	C.blastWounds(M_ or M, I, kind, d, lx or 0, ly or -1, 0, 1, C.rng(seed), 1)
	local out = {}
	for _, a in ipairs(C.judge(M_ or M, I, D)) do out[#out + 1] = a end
	return out, I, D
end
local function names(acts) local t = {} for _, a in ipairs(acts) do t[#t + 1] = a.act .. " " .. a.name end return table.concat(t, ", ") end
local function count(kind, d, f) local n = 0 for i = 1, 40 do if f(blast(kind, d, i)) then n = n + 1 end end return n / 40 end
local function has(acts, act, pattern) for _, a in ipairs(acts) do if a.act == act and a.name:match(pattern) then return a end end end
check("mine underfoot: both legs torn off high up", count("mine", 20, function(a) return has(a, "tear", "^leg%.L") and has(a, "tear", "^leg%.R") end) == 1, names(blast("mine", 20, 1)))
check("mine close: both lower legs go, thighs mostly stay", count("mine", 46, function(a) return has(a, "tear", "%.L") and has(a, "tear", "%.R") end) >= 0.8
	and count("mine", 46, function(a) return has(a, "tear", "^leg") end) < 0.2, names(blast("mine", 46, 1)))
check("grenade close: two or more parts", count("grenade", 20, function(a) local n = 0 for _, x in ipairs(a) do if x.act == "tear" then n = n + 1 end end return n >= 2 end) >= 0.9, names(blast("grenade", 20, 3)))
local mid = count("grenade", 60, function(a) return #a > 0 end)
check("grenade nearby: something tears or breaks, usually", mid >= 0.7, string.format("%.0f%%", mid * 100))
check("grenade farther: fragment holes only", count("grenade", 130, function(a) return #a == 0 end) == 1)
local split = count("grenade", 24, function(a) return has(a, "tear", "split") end)
check("grenade at his feet tears the torso sometimes", split > 0.1 and split < 0.9, string.format("%.0f%%", split * 100))
local ok, ex = true, ""
for _, name in ipairs({"leg.L", "leg.R", "arm.L", "arm.R", "shin.L", "shin.R", "forearm.L", "forearm.R", "foot.L", "foot.R", "head"}) do
	if not C.sever(M, C.damage(), name, C.rng(1)) then ok = false ex = ex .. name .. " " end
end
check("every cut removes something", ok, ex)

---- automatic fire over a dying and a lying body
local function spray(rag, n, label)
	local rng = C.rng(21)
	local holes, hit, kicked = {}, 0, 0
	local c = rag.p.chest
	local home = {rag.p.pelvis[1], rag.p.pelvis[2]}
	for i = 1, n do
		local x = c[1] + rng.range(-5, 5)
		local seg = {x, c[2] - 120, x + rng.range(-4, 4), c[2] + 120}
		local mats = R.matrices(rag)
		local hs, first
		if C.lying(M, mats) then
			hs, first = C.strike(M, mats, seg, 45, "5.56x45MM", false, rng)
		else
			hs, first = H.shoot({}, mats, x, c[2], seg[3] - seg[1], seg[4] - seg[2], "body", 45, "5.56x45MM", false, rng)
		end
		if first then
			hit = hit + 1
			for _, h in ipairs(hs) do C.addHole(holes, h) end
			local before = {rag.p.chest[1], rag.p.chest[2]}
			C.impulse(rag, first.w, 0, 1, C.kick(45), home, 18)
			for _ = 1, 6 do R.update(rag, 1 / 60) end
			kicked = math.max(kicked, math.sqrt((rag.p.chest[1] - before[1]) ^ 2 + (rag.p.chest[2] - before[2]) ^ 2))
		end
	end
	for _ = 1, 300 do if rag.done then break end R.update(rag, 0.05) end
	local drift = math.sqrt((rag.p.pelvis[1] - home[1]) ^ 2 + (rag.p.pelvis[2] - home[2]) ^ 2)
	check(label .. ": burst hits keep adding holes", hit >= n * 0.5 and #holes >= 8, string.format("%d of %d hit, %d holes kept (cap %d)", hit, n, #holes, C.MAXHOLES))
	check(label .. ": each hit jerks it, it stays near its spot and settles", kicked > 0.1 and kicked < 8 and drift < 30 and rag.done, string.format("most moved per hit %.2f, drift %.1f", kicked, drift))
end
spray(H.fallen(0, 1, 3), 30, "lying body")
math.randomseed(4)
local dying = R.new(H.skel, H.idle(), {0, 1}, nil, "dead")
for _ = 1, 6 do R.update(dying, 1 / 60) end
spray(dying, 20, "dying body (still falling)")
local rag = H.fallen(0, 1, 3)
local far = C.crossings(M, R.matrices(rag), {rag.p.chest[1] + 60, -200, rag.p.chest[1] + 60, 200})
check("a bullet that passes wide misses", #far == 0)
local short = C.crossings(M, R.matrices(rag), {rag.p.chest[1], -200, rag.p.chest[1], rag.p.chest[2] - 80})
check("a bullet stopped by a wall before the body misses", #short == 0)
local holes = {}
for i = 1, 100 do C.addHole(holes, {x = i, y = 0, z = 0, r = 1, code = 1, region = 1, ax = 0, ay = 1, az = 0}) end
check("holes per body are capped", #holes == C.MAXHOLES)
-- cost
local t = os.clock()
for i = 1, 200 do front("body", nil, nil, (i % 9) - 4, i) end
check("one bullet against the mesh under 2 ms (offline LuaJIT)", (os.clock() - t) / 200 < 0.002, string.format("%.2f ms", (os.clock() - t) * 5))
C.sections(M)
local I = C.integrity()
local e = H.at(C.integrity(), {}, 0, 37, 45, "5.56x45MM")
t = os.clock()
for i = 1, 400 do C.wound(M, I, e, {R = 1.7, power = 0.68, bone = 1.1, len = 10, t = 1}) C.judge(M, I, C.damage()) end
check("one track through flesh and bone, judged, under 0.3 ms", (os.clock() - t) / 400 < 0.0003, string.format("%.3f ms", (os.clock() - t) * 2.5))
print(string.format("%d/%d passed", total - fails, total))

---- every outfit mesh the game's goons and civilians use (data/outfits)
local outfits = assert(loadstring(H.read(H.mod .. "data/outfits/outfits.lua")))()
local names = {}
for n in pairs(outfits.looks) do names[#names + 1] = n end
table.sort(names)
local bad, count = {}, 0
for _, name in ipairs(names) do
	local O = C.model(H.read(H.mod .. "data/outfits/" .. name .. ".bin"), H.read(H.mod .. "data/outfits/" .. name .. ".idx"), H.skel)
	count = count + 1
	local function no(what) bad[#bad + 1] = name .. " " .. what end
	for _, k in ipairs({{"head", C.HEAD}, {"heart", C.TORSO}, {"body", C.TORSO}}) do
		local hs = C.shot(O, idle, {x = 0.8, y = 0, dx = 0, dy = 1}, k[1], 32, "9x19MM", false, C.rng(5))
		if not (hs[1] and hs[1].region == k[2]) then no(k[1] .. " misses")
		elseif #hs < 2 then no(k[1] .. " no exit") end
	end
	for _, cut in ipairs({"leg.L", "leg.R", "arm.L", "arm.R", "shin.L", "shin.R", "forearm.L", "forearm.R", "foot.L", "foot.R", "head"}) do
		local D = C.damage()
		local P = C.sever(O, D, cut, C.rng(1))
		if not (P and #P.tris > 20 and #P.cap > 0 and #D.caps > 0) then no(cut) end
	end
	local D = C.damage()
	local before = D.version
	C.headChunk(O, D, {ax = 0, ay = 1}, C.rng(3))
	if D.version == before then no("head chunk") end
	-- the same damage does the same on every build: a rifle line splits the chest, two close charges take arm and head
	local I, hl = C.integrity(), {}
	local z = C.anchor(O, idle, "body")[3]
	for i = 0, 7 do H.at(I, hl, -5.2 + i * 1.49, z + (i % 2) * 0.6, 45, "5.56x45MM", false, 100, O) end
	local acts = C.judge(O, I, C.damage())
	local split
	for _, a in ipairs(acts) do if a.name == "split" then split = a end end
	if not split then no("rifle line no split") end
	for _, o in ipairs(C.sections(O)) do
		if o.a > 9 or o.b > 9 then no("section " .. o.cut .. " too wide") break end
	end
end
check("all outfit meshes: head/heart/unaimed holes with exits, every cut, head chunk", #bad == 0, count .. " outfits " .. table.concat(bad, "; "))
print(string.format("%d/%d passed", total - fails, total))

---- cuts anywhere, shoulder, torso split, broken bones
local function tris(f, name) local D = C.damage() local P = C.sever(M, D, name, C.rng(1), f) return P and #P.tris or 0, P, D end
check("a limb comes off anywhere along it: higher cut takes more", tris(0.2, "arm.L") > tris(0.8, "arm.L") and tris(0.2, "shin.R") > tris(0.8, "shin.R"),
	string.format("arm %d > %d, shin %d > %d", tris(0.2, "arm.L"), tris(0.8, "arm.L"), tris(0.2, "shin.R"), tris(0.8, "shin.R")))
check("shoulder comes off with the arm", tris(nil, "shoulder.L") > tris(0.2, "arm.L"), tris(nil, "shoulder.L") .. " tris")
do
	local D = C.damage()
	local a, b = C.sever(M, D, "forearm.L", C.rng(1), 0.5), C.sever(M, D, "arm.L", C.rng(2), 0.4)
	check("a stump can be cut again higher up", a and b and #b.pts == 3 and #b.cap > #a.cap, b and a and (#b.tris .. " tris, pts " .. #b.pts .. ", cap " .. #b.cap .. " vs " .. #a.cap))
end
for _, name in ipairs({"waist", "chest"}) do
	local n, P, D = tris(nil, name)
	local kept = M.nt - n
	check(name .. " split: both halves real", P and n > M.nt * 0.2 and kept > M.nt * 0.12, P and string.format("upper %d, lower %d tris", n, kept))
	C.launch(P, idle, 60, 40, 120, C.rng(4))
	for _ = 1, 300 do if P.done then break end C.fly(P, 0.05) end
	local worst = 0
	for i, s in ipairs(P.sticks) do local a, b = P.p[s[1]], P.p[s[2]] worst = math.max(worst, math.abs(math.sqrt((a[1] - b[1]) ^ 2 + (a[2] - b[2]) ^ 2 + (a[3] - b[3]) ^ 2) - P.len[i])) end
	local mats = C.pieceMatrices(P, H.NB)
	local moved = math.sqrt((P.p[1][1] - P.home[1]) ^ 2 + (P.p[1][2] - P.home[2]) ^ 2)
	check(name .. " split: upper half falls as its own ragdoll and rests", P.done and worst < 2.5 and moved > 8 and #mats == H.NB, string.format("moved %.0f px, stick error %.2f", moved, worst))
end
do
	local D = C.damage()
	local slots = {H.NB + 1, H.NB + 2, H.NB + 3, H.NB + 4}
	local ok = true
	for _, name in ipairs({"forearm.L", "shin.R", "arm.R", "leg.L"}) do ok = C.breakBone(M, D, name, 0.5, slots, C.rng(3)) and ok end
	check("four limbs can be broken, not twice", ok and not C.breakBone(M, D, "shin.R", 0.5, slots, C.rng(3)) and #D.breaks == 4)
	local mats = H.idle()
	for i = 1, 4 do mats[slots[i]] = {1,0,0,0, 0,1,0,0, 0,0,1,0, 0,0,0,1} end
	local worst, gap = 10, 0
	for _ = 1, 200 do
		local m = H.idle()
		for i = 1, 4 do m[slots[i]] = mats[slots[i]] end
		for _, b in ipairs(D.breaks) do C.bend(b, m, 1 / 60) end
		mats = m
	end
	for _, b in ipairs(D.breaks) do
		local o, m = H.idle()[b.bone], mats[b.slot]
		local p = {C.mulp(o, b.c[1], b.c[2], b.c[3])}
		local q = {C.mulp(m, b.c[1], b.c[2], b.c[3])}
		gap = math.max(gap, math.abs(p[1] - q[1]) + math.abs(p[2] - q[2]) + math.abs(p[3] - q[3]))
		local tip = {b.c[1] + b.n[1] * 5, b.c[2] + b.n[2] * 5, b.c[3] + b.n[3] * 5}
		local u, v = {C.mulp(o, tip[1], tip[2], tip[3])}, {C.mulp(m, tip[1], tip[2], tip[3])}
		local d = ((u[1]-p[1])*(v[1]-q[1]) + (u[2]-p[2])*(v[2]-q[2]) + (u[3]-p[3])*(v[3]-q[3])) / 25
		worst = math.min(worst, math.acos(math.max(-1, math.min(1, d))))
	end
	check("a broken limb stays joined at the break and hangs folded", gap < 0.01 and worst > 0.65, string.format("gap %.3f, least fold %.0f deg", gap, math.deg(worst)))
end
---------------------------------------------------------------- damage adds up
local nipple = C.anchor(M, idle, "body")[3]
local function line(n, ammo, dmg, gap, z)
	local I, hl, D = C.integrity(), {}, C.damage()
	for i = 0, n - 1 do H.at(I, hl, -gap * (n - 1) / 2 + i * gap, (z or nipple) + (i % 3 - 1) * 0.5, dmg, ammo) end
	return C.judge(M, I, D), I, D
end
local function rest(I, kind) local low = 1 for id, g in pairs(I.sec) do local o = C.sections(M)[id] if o.kind == kind or o.cut == kind then low = math.min(low, g.rest) end end return low end
local function shots(ammo, dmg)
	for n = 1, 30 do
		local acts = line(n, ammo, dmg, 10.5 / math.max(1, n - 1))
		if has(acts, "tear", "split") then return n end
	end
	return 99
end
local function torn(acts) return has(acts, "tear", "split") end
local a3, I3 = line(3, "5.56x45MM", 45, 4)
local a8, I8, D8 = line(8, "5.56x45MM", 45, 1.5)
check("rifle line across the chest: 3 rounds hold, 8 split it", not torn(a3) and torn(a8), string.format("flesh left %.2f after 3, %.2f after 8; splits from %d rounds", rest(I3, "torso"), rest(I8, "torso"), shots("5.56x45MM", 45)))
check("a heavier rifle needs fewer, a pistol many more", shots("7.62x51MM", 120) < shots("5.56x45MM", 45) and (shots("9x19MM", 32) or 99) >= 2 * shots("5.56x45MM", 45),
	string.format("7.62x51 %d, 5.56 %d, 9mm %s", shots("7.62x51MM", 120), shots("5.56x45MM", 45), tostring(shots("9x19MM", 32))))
local Is, hs_ = C.integrity(), {}
for i = 1, 30 do H.at(Is, hs_, 2 + (i % 3) * 0.2, nipple, 45, "5.56x45MM") end
check("thirty rifle rounds into one spot bore through, they do not split him", not torn(C.judge(M, Is, C.damage())), string.format("flesh left %.2f", rest(Is, "torso")))
if a8 then
	local a = torn(a8)
	local P = C.sever(M, D8, "split", C.rng(3), a.f, {profile = a.profile})
	check("the split goes through at the height of the holes, both halves real, cannot split twice",
		P and math.abs(a.f - nipple) < 2.5 and #P.tris > M.nt * 0.15 and M.nt - #P.tris > M.nt * 0.15 and not C.sever(M, D8, "split", C.rng(3), a.f),
		P and string.format("at z %.1f (holes %.1f), upper %d of %d tris, %d strands wanted", a.f, nipple, #P.tris, M.nt, #a.strands))
end
-- a forearm: one bullet after another
local elbow, wrist = C.joint(M, idle, "ForeArm.L"), C.joint(M, idle, "Hand.L")
local fx, fz = (elbow[1] + wrist[1]) / 2, (elbow[3] + wrist[3]) / 2
local function arm(n, ammo, dmg)
	local I, hl = C.integrity(), {}
	for i = 1, n do H.at(I, hl, fx + (i % 2) * 0.3 - 0.15, fz, dmg, ammo) end
	local got = C.judge(M, I, C.damage())
	local worst = ""
	for _, a in ipairs(got) do worst = a.act end
	return worst, rest(I, "forearm.L")
end
local function steps(ammo, dmg)
	local t = {}
	for n = 1, 8 do local w, r = arm(n, ammo, dmg) t[#t + 1] = string.format("%d:%s %.2f", n, w == "" and "-" or w, r) end
	return table.concat(t, " ")
end
check("one pistol round does nothing to a limb, a rifle round alone does not take it off", arm(1, "9x19MM", 32) == "" and arm(1, "5.56x45MM", 45) ~= "tear", steps("9x19MM", 32))
check("rifle rounds add up: the forearm breaks, then tears", arm(4, "5.56x45MM", 45) == "tear", steps("5.56x45MM", 45))
-- the shotgun: pellets spread round the aim
local function charge(x, z, dist, seed, D_, I_)
	local I, hl, rng = I_ or C.integrity(), {}, C.rng(seed)
	local spread = 0.6 + dist * 0.025
	for _ = 1, 9 do H.at(I, hl, x + rng.normal(spread * 0.7), z + rng.normal(spread * 0.7), 13, "12G", true, dist) end
	return C.judge(M, I, D_ or C.damage()), I
end
local upper, lower = C.joint(M, idle, "UpperArm.L"), C.joint(M, idle, "ForeArm.L")
local armx, armz = (upper[1] + lower[1]) / 2, (upper[3] + lower[3]) / 2
local neck, chin = C.joint(M, idle, "Neck"), C.joint(M, idle, "Head")
local nz = (neck[3] + chin[3]) / 2
local function rate(x, z, dist, act, pattern)
	local n = 0
	for i = 1, 60 do if has(charge(x, z, dist, i), act, pattern) then n = n + 1 end end
	return n / 60
end
-- how many shells on one spot take a limb off: the share gone after 1, 2 and 3, by distance
local function shells(x, z, dist, pattern)
	local off = {0, 0, 0}
	for i = 1, 60 do
		local I = C.integrity()
		for n = 1, 3 do
			if has(charge(x, z, dist, i * 7 + n, nil, I), "tear", pattern) then for k = n, 3 do off[k] = off[k] + 1 end break end
		end
	end
	return off[1] / 60, off[2] / 60, off[3] / 60
end
local hip, knee, ankle = C.joint(M, idle, "UpperLeg.L"), C.joint(M, idle, "LowerLeg.L"), C.joint(M, idle, "Foot.L")
local limbs = {{"upper arm", armx, armz, "arm"}, {"forearm", fx, fz, "arm"}, {"thigh", (hip[1] + knee[1]) / 2, (hip[3] + knee[3]) / 2, "leg"}, {"shin", (knee[1] + ankle[1]) / 2, (knee[3] + ankle[3]) / 2, "shin"}}
for _, l in ipairs(limbs) do
	local two, say = 1, {}
	for _, dist in ipairs({35, 60, 90, 140}) do
		local a, b, c = shells(l[2], l[3], dist, l[4])
		say[#say + 1] = string.format("%d px: %.0f/%.0f/%.0f%%", dist, a * 100, b * 100, c * 100)
		if dist <= 90 then two = math.min(two, b) end
	end
	check("two shells from near take the " .. l[1] .. " off", two >= 0.85, table.concat(say, "  "))
end
-- a round aimed at a part of him goes into that part
for _, name in ipairs({"head", "chest", "belly", "armL", "armR", "legL", "legR", "shinL", "shinR"}) do
	local q, ok = C.part(M, idle, name), 0
	for i = 1, 60 do
		local _, first = C.shot(M, idle, {x = q.at[1], y = -60, dx = 0, dy = 1}, q, 31, "9x19MM", false, C.rng(i))
		if first and first.region == q.region then ok = ok + 1 end
	end
	check("aimed at " .. name .. ": it is hit there", ok >= 57, ok .. " of 60")
end
-- no aim given: what the bullet's own line over the floor reaches; never the head (the game says when that is hit)
for _, l in ipairs({{"through his middle", M.meta.heads[M.index.Chest or M.index.Hips][1], C.TORSO}, {"through his left arm", C.part(M, idle, "armL").at[1] + 0.5, C.ARM_L}, {"through his right arm", C.part(M, idle, "armR").at[1] - 0.5, C.ARM_R}}) do
	local ok, head = 0, 0
	for i = 1, 100 do
		local rng, line = C.rng(i), {x = l[2], y = -60, dx = 0, dy = 1}
		local _, first = C.shot(M, idle, line, C.reach(M, idle, line, false, false), 31, "9x19MM", false, rng)
		if first and first.region == l[3] then ok = ok + 1 end
		if first and first.region == C.HEAD then head = head + 1 end
	end
	check("a line " .. l[1] .. " hits that", ok >= 75 and head == 0, ok .. " of 100, head " .. head)
end
do
	local leg = 0
	for i = 1, 100 do
		local line = {x = C.part(M, idle, "legL").at[1], y = -60, dx = 0, dy = 1}
		local _, first = C.shot(M, idle, line, C.reach(M, idle, line, false, true), 31, "9x19MM", false, C.rng(i))
		if first and (first.region == C.LEG_L or first.region == C.LEG_R) then leg = leg + 1 end
	end
	check("a low one hits a leg", leg >= 85, leg .. " of 100")
	-- from his side, through the arm into the chest
	local q, on, pist = C.part(M, idle, "armL"), 0, 0
	for i = 1, 60 do
		local line = {x = q.at[1] + 60, y = q.at[2], dx = -1, dy = 0}
		local _, first, more = C.shot(M, idle, line, q, 45, "5.56x45MM", false, C.rng(i))
		if first and first.region == C.ARM_L and more[1] and more[1].first.region ~= C.ARM_L and more[1].damage < 45 then on = on + 1 end
		_, first, more = C.shot(M, idle, line, q, 31, "9x19MM", false, C.rng(i))
		pist = pist + #more
	end
	check("a rifle round goes through the arm into what is behind it, a pistol's does not", on >= 55 and pist == 0, on .. " of 60, pistol " .. pist)
end
local near, far = rate(armx, armz, 35, "tear", "arm"), rate(armx, armz, 140, "tear", "arm")
check("close shotgun on the arm: broken and torn; at range it stays on", near > 0.85 and far == 0, string.format("torn %.0f%% at 1 m, %.0f%% at 4 m", near * 100, far * 100))
near, far = rate(0, nz, 35, "tear", "head"), rate(0, nz, 140, "tear", "head")
check("close shotgun on the neck: the head goes or hangs; at range it stays", near > 0.75 and far == 0, string.format("%.0f%% at 1 m, %.0f%% at 4 m", near * 100, far * 100))
local hung, off = 0, 0
for i = 1, 60 do
	local a = has(charge(armx, armz, 35, i), "tear", "arm")
	if a then
		if a.strands[1] and math.sqrt(a.mx ^ 2 + a.my ^ 2) <= a.hold then hung = hung + 1 else off = off + 1 end
	end
end
check("with strands switched on, some of those torn would hang and some come clean off and some are taken clean off", hung > 3 and off > 3, string.format("%d hang, %d off", hung, off))
-- the strands
local function hanging(seed, push, mats)
	mats = mats or idle
	local D, rng = C.damage(), C.rng(seed)
	local P = C.sever(M, D, "forearm.L", rng, 0.4)
	C.launch(P, mats, 20, 0, 20, rng)
	local a = {name = "forearm", rest = 0.3, mx = push or 0, my = 0, hold = 100, mass = 0.8, strands = {
		{p = {P.stump.c[1] + 0.5, P.stump.c[2], P.stump.c[3]}, w = 0.8}, {p = {P.stump.c[1] - 0.5, P.stump.c[2], P.stump.c[3]}, w = 0.6},
		{p = {P.stump.c[1], P.stump.c[2] + 0.6, P.stump.c[3]}, w = 0.4}}}
	local ripped = C.strands(M, P, a, mats, rng)
	return P, D, ripped
end
local function gap(P) local a, b = P.p[1], P.tie.at return math.sqrt((a[1] - b[1]) ^ 2 + (a[2] - b[2]) ^ 2 + (a[3] - b[3]) ^ 2) end
local function fly(P, sec, carried) for _ = 1, sec * 60 do if P.done then break end C.fly(P, 1 / 60, carried) end end
local P = hanging(5)
fly(P, 4)
-- slack strings: no push, no pull
local Q = hanging(5)
for i, p in ipairs(Q.p) do Q.was[i] = {p[1], p[2], p[3]} end
for _, st in ipairs(Q.tie.strands) do st.L, st.brk = 60, 90 end          -- far longer than the fall: never taut
local S0 = hanging(5)
for i, p in ipairs(S0.p) do S0.was[i] = {p[1], p[2], p[3]} end
C.cutStrands(S0)
fly(Q, 3) fly(S0, 3)
local d0 = math.sqrt((Q.p[1][1] - S0.p[1][1]) ^ 2 + (Q.p[1][2] - S0.p[1][2]) ^ 2)
check("slack strings neither push nor pull: the part falls as if it were free", d0 < 0.3 and Q.tie.alive == 3, string.format("%.2f px from where it falls without them", d0))
Q = hanging(5) fly(Q, 3)
for _, st in ipairs(Q.tie.strands) do st.brk, st.hp = 40, 100 end
for i = 1, #Q.p do Q.p[i][1], Q.was[i][1] = Q.p[i][1] + 14, Q.was[i][1] + 14 end
local before_ = gap(Q) Q.done = false fly(Q, 2)
check("drawn out past their length they pull it back, and no nearer than slack", gap(Q) < before_ - 4 and gap(Q) > 1.5, string.format("gap %.1f -> %.1f", before_, gap(Q)))
check("a hanging part swings down, stays joined and goes to sleep", P.done and P.tie.alive == 3 and gap(P) < 5, string.format("%d strands, gap %.1f", P.tie.alive, gap(P)))
P = hanging(5) fly(P, 4)
C.push(P, nil, 500, 200, 120) fly(P, 2)
check("a hard knock tears it off", P.tie.alive == 0 and gap(P) > 6, string.format("gap %.1f", gap(P)))
P = hanging(5) fly(P, 4)
local n = 0
for _ = 1, 6 do if P.tie.alive > 0 then C.hitStrands(P, P.tie.strands[1].a, 1.7, 0.7) n = n + 1 end end
check("further rounds through the flesh shoot it off", P.tie.alive == 0 and n <= 4, n .. " rounds")
P = hanging(5) fly(P, 4)
local moved = 0
for i = 1, 600 do                              -- dragged along at walking pace
	local m = {unpack(idle[P.tie.bone])}
	m[4] = m[4] + i * 40 / 60
	C.hold(P, m)
	P.done = false
	C.fly(P, 1 / 60)
	if P.tie.alive == 0 then break end
	moved = i * 40 / 60
end
check("dragged along it follows, stretched", moved > 100 or P.tie.alive == 0, string.format("%d strands after %.0f px", P.tie.alive, moved))
local arm_, leg_ = hanging(5), hanging(5)
leg_.tie.mass = 4
local function carried(Q)
	local m = {unpack(idle[Q.tie.bone])}
	m[12] = m[12] + 5
	C.hold(Q, m)
	for i = 1, 900 do C.fly(Q, 1 / 60, true) if Q.tie.alive == 0 then return i / 60 end end
	return 99
end
local ta, tl = carried(arm_), carried(leg_)
check("carried, the weight works it loose: the heavier sooner", tl < ta and tl < 6, string.format("light %.1f s, heavy %.1f s", ta, tl))
local _, _, ripped = hanging(6, 300)
P = hanging(6, 300)
C.push(P, nil, 300, 0, 80) fly(P, 2)
check("a blow past what the flesh holds: the strands stretch and part", ripped and P.tie.alive == 0)
P = hanging(7)
local verts = C.strandVerts(M, P, idle[P.tie.bone], C.pieceMatrices(P, H.NB)[P.main], 23)
local finite = #verts > 0 and #verts % 17 == 0
for _, v in ipairs(verts) do if v ~= v or math.abs(v) > 1e4 then finite = false end end
check("strand triangles", finite, #verts / 17 .. " vertices")
-- thirty parts hanging and swinging at once
local many = {}
for i = 1, 30 do many[i] = hanging(i) end
local t = os.clock()
for _ = 1, 60 do for _, Q in ipairs(many) do C.fly(Q, 1 / 60) end end
local cost = (os.clock() - t) / 60
local asleep = 0
for _ = 1, 240 do for _, Q in ipairs(many) do C.fly(Q, 1 / 60) end end
for _, Q in ipairs(many) do if Q.done then asleep = asleep + 1 end end
check("thirty hanging parts: under 3 ms a frame while they move, then asleep", cost < 0.003 and asleep == 30, string.format("%.2f ms a frame, %d of 30 asleep", cost * 1000, asleep))
-- a bullet into what is off
P = hanging(8) fly(P, 4)
local mats = C.pieceMatrices(P, H.NB)
local mx, my = (P.p[1][1] + P.p[2][1]) / 2, (P.p[1][2] + P.p[2][2]) / 2
local hs2, first = C.strikePiece(M, P, mats, {mx, my - 80, mx, my + 80}, 45, "5.56x45MM", false)
check("a bullet over a severed part makes holes in it", first and #hs2 >= 1)
---- the skull: layers that give one after the other
do
	local hit = {region = C.HEAD, p = {0, -3.5, 48}, a = {0, 1, 0}}
	local function rounds(ammo, damage, pellet)
		local I, n = {}, 0
		repeat n = n + 1 C.skull(I, hit, select(3, C.round(ammo, damage, pellet, 50)), pellet, C.rng(n)) until I.skull.p >= 1 or n > 50
		return n
	end
	local buck, rifle, pistol = rounds("12G", 13, true), rounds("5.56x45MM", 45), rounds("9x19MM", 25)
	check("the skull bursts within one shell, after 2-3 rifle rounds, after a run of pistol rounds", buck <= 6 and rifle >= 2 and rifle <= 3 and pistol >= 5,
		string.format("%d pellets, %d rifle, %d pistol", buck, rifle, pistol))
	check("a deep head wound shows skin, bone, brain in that order", C.wearCode(0.1, 48, C.HEAD) == 1 and C.wearCode(0.45, 48, C.HEAD) == 4 and C.wearCode(0.8, 48, C.HEAD) == 6)
	check("ribs only show at the bottom of a chest wound", C.wearCode(0.9, 29, C.TORSO) ~= 4 and C.wearCode(1, 26.5, C.TORSO) == 4)
end
do
	local Bits = assert(loadfile(arg[1] .. "/bits.lua"))()
	local S, stamped = Bits.new(C.rng(4)), 0
	Bits.burst(S, 40, 500, 500, 40, 0, 1, 1)
	local n, far = #S.d, 0
	for _ = 1, 600 do Bits.step(S, 1 / 60, function(x, y) stamped = stamped + 1 far = math.max(far, math.abs(x - 500), math.abs(y - 500)) end) end
	check("splinters come to rest within 10 s and are stamped on the floor", n >= 40 and #S.d == 0 and stamped > 40 and far < 400, string.format("%d left, %d px, furthest %d", #S.d, stamped, far))
end
---- the head as one soft piece: does it move as measured in the films, does it settle, do its threads
do
	local G = assert(loadfile(arg[1] .. "/gel.lua"))()
	local want = {pistol = {0.28, 0.23}, light = {0.14, 0.09}, heavy = {0.4, 0.13}, shot = {0.44, 0.14}}      -- heads, seconds to the far end
	for kind, q in pairs(want) do
		local K = {seed = 3, p = 0}
		for _ = 1, kind == "shot" and 8 or 1 do G.hit(K, kind, 0, 1, 500, 500) end
		local top, at, t = 0, 0, 0
		while K.gel.live and t < 10 do
			t = t + 1 / 60
			G.step(K, 1 / 60, nil, false)
			if K.gel.y > top then top, at = K.gel.y, t end
		end
		check("a " .. kind .. " round swings the head as in the films, and it settles", math.abs(top / G.HEAD - q[1]) < 0.04 and math.abs(at - q[2]) < 0.05 and t < 4,
			string.format("%.2f heads at %.2f s, still after %.1f s", top / G.HEAD, at, t))
	end
	local S, stamped, t = G.new(C.rng(2)), 0, 0
	G.throw(S, "him", 8, 500, 500, 20, 0, 1, 1.5, 170)
	local far = 0
	while S.t[1] and t < 20 do
		t = t + 1 / 60
		G.pull(S, "him", 500, 500, 2, 1 / 60, function() stamped = stamped + 1 end, true)
		for _, p in ipairs(S.t) do far = math.max(far, math.sqrt((p.x - 500) ^ 2 + (p.y - 500) ^ 2)) end
	end
	check("threads stay near the head and all snap back or stick to the floor", not S.t[1] and stamped > 0 and far < 45, string.format("%.1f s, %d px far", t, far))
	-- the .308 film: open in 0.1 s, down and still by 0.45 s, no swinging back; the splits creep on until 4.7 s
	local K, turns, was, quick = {seed = 3, p = 1}, 0, 0
	G.hit(K, "heavy", 0, 1, 500, 500) K.burst = true
	local flat = {1, 0, 0, 0, 0, 0, -1, 0, 0, 1, 0, 0, 0, 0, 0, 1}
	for i = 1, 360 do
		G.step(K, 1 / 60, flat, true)
		if K.gel.vy * was < 0 and math.abs(K.gel.y) > 0.4 then turns = turns + 1 end
		was = K.gel.vy
		if i == 6 then quick = K.gel.o end
		if i == 27 then t = K.gel.sag end
	end
	check("an open head opens at once, drops, and does not bounce", quick > 0.9 and t > 0.95 and turns <= 1 and K.gel.split == 1 and not K.gel.live, string.format("open %.2f at 0.1 s, down %.2f at 0.45 s, %d turns", quick, t, turns))
	-- one split, along the shot: a slit going in, wide coming out, the same whichever way he is shot; a later round leaves it be
	local thin, least = 0, 99
	for i = 0, 7 do
		local a = i * math.pi / 4
		local lx, ly = math.cos(a), math.sin(a)
		local Q = {seed = i, p = 1}
		G.hit(Q, "shot", lx, ly, 0, 0) Q.burst = true
		for _ = 1, 30 do G.step(Q, 1 / 60, flat, true) end
		G.hit(Q, "pistol", -ly, lx, 0, 0)
		local function gap(s)
			local r = {}
			for _, c in ipairs({-2.2, 2.2}) do
				local _, x, y = G.open(Q, lx * s - ly * c, 0.3 + ly * s + lx * c, 51)
				r[#r + 1] = (y - 0.3) * lx - x * ly
			end
			return r[2] - r[1] - 4.4
		end
		thin, least = math.max(thin, gap(-3.5)), math.min(least, gap(3))
	end
	check("a burst head splits along the shot: narrow going in, wide coming out", thin < 2.5 and least > 4, string.format("at most %.1f px in, at least %.1f px out", thin, least))
	G.hang(S, "him", 1, {0, 0, 0}, {0, 0, 1}, 0, 1, 6)
	for i = 1, 400 do G.droop(S, "him", function() return 500, 500, 2, 1, 0 end, 1 / 60, function() end, true) end
	check("rags on a stump come to rest", not S.h[1])
end
print(string.format("%d/%d passed", total - fails, total))
