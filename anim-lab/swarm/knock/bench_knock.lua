-- Offline ragdoll knockback test with the mod's own ragdoll.lua and knock.lua: every weapon, several runs each.
-- arg[1] = mod files folder, arg[2] = output folder (writes knock.html)
local root, out = arg[1], arg[2]
local function read(n) local f = assert(io.open(root .. "/" .. n, "rb")) local d = f:read("*a") f:close() return d end
local function chunk(n, ...) return assert(loadstring(read(n), n))(...) end
local K = chunk("pose.lua")
local R = chunk("ragdoll.lua")
local N = chunk("knock.lua")
local ffi = require("ffi")
local sqrt, abs, max, min, pi = math.sqrt, math.abs, math.max, math.min, math.pi

local meta = loadstring(read("data/goon.lua"))()
local S = K.skeleton(meta.names, meta.heads)
local idle = {}
do
	local d = read("data/base_g_idle.bin")
	local f = ffi.cast("const float*", d)
	for b = 0, #meta.names - 1 do local m = {} for k = 0, 15 do m[k + 1] = f[b * 16 + k] end idle[b + 1] = m end
end
local pose = K.matrices(S, K.fromMatrices(S, idle))

local function dist(a, b) return sqrt((a[1] - b[1]) ^ 2 + (a[2] - b[2]) ^ 2 + (a[3] - b[3]) ^ 2) end
local BONES = {{"pelvis", "chest"}, {"chest", "neck"}, {"neck", "head"}, {"chest", "shL"}, {"chest", "shR"}, {"shL", "elL"}, {"elL", "wrL"},
	{"shR", "elR"}, {"elR", "wrR"}, {"pelvis", "hipL"}, {"pelvis", "hipR"}, {"hipL", "knL"}, {"knL", "anL"}, {"hipR", "knR"}, {"knR", "anR"}}
local function copy(p) local o = {} for k, v in pairs(p) do o[k] = {v[1], v[2], v[3]} end return o end

-- one death or one hit on a lying body. The shot travels toward +y (the man faces -y: hit from in front).
-- o.blast = distance of a grenade in front of him
local function simulate(m, pellets, o)
	o = o or {}
	local around = nil
	if o.wall then around = {polys = {{-60, o.wall, 60, o.wall, 60, o.wall + 12, -60, o.wall + 12}}, circles = {}, anchor = {0, 0}} end
	local rag = R.new(meta, pose, {0, 0}, around, "dead")
	local rest = copy(rag.p)
	local stood = copy(rag.p)
	local way = "-"
	if o.lying then
		R.die(rag, {way = "sack", zone = "chest"})
		while not rag.done do R.update(rag, 0.05) end
	end
	local first = o.lying and copy(rag.p) or stood
	if o.blast then
		if not o.lying then R.die(rag, {way = "sack", zone = "chest"}) end
		R.blast(rag, 0, -o.blast, 1 - o.blast / 260)
		way = "blast"
	elseif o.lying then
		for i = 1, (m > 0 and pellets or 0) do
			R.impulse(rag, rag.p.chest[1] + (pellets > 1 and (i - pellets / 2) * 0.7 or 0), rag.p.chest[2] - 3, 0, 1, m, m * i)
		end
	else
		local _, w = R.die(rag, {dx = 0, dy = m > 0 and 1 or 0, m = m * pellets, offset = o.offset or 0, vx = o.vx, vy = o.vy, zone = o.zone, way = o.way})
		way = w
	end
	local fastest, stretch, inWall, high, t = 0, 0, 0, 0, 0
	local before = copy(rag.p)
	repeat
		R.update(rag, 1 / 60)
		t = t + 1 / 60
		for name, p in pairs(rag.p) do
			fastest = max(fastest, dist(p, before[name]) * 60)
			if o.wall then inWall = max(inWall, p[2] - o.wall) end
		end
		high = max(high, rag.p.anL[3], rag.p.anR[3], rag.p.knL[3] - 4, rag.p.knR[3] - 4)
		for _, b in ipairs(BONES) do stretch = max(stretch, abs(dist(rag.p[b[1]], rag.p[b[2]]) - dist(rest[b[1]], rest[b[2]]))) end
		before = copy(rag.p)
	until rag.done or t > 6
	local p = rag.p
	local mx = (p.chest[1] + p.pelvis[1] - first.chest[1] - first.pelvis[1]) / 2
	local my = (p.chest[2] + p.pelvis[2] - first.chest[2] - first.pelvis[2]) / 2
	if R.remove then R.remove(rag) end          -- the next death is not to fall on this one
	return {along = my, moved = sqrt(mx * mx + my * my), t = t, settled = rag.done, fastest = fastest, stretch = stretch, inWall = inWall, high = high,
		p = copy(p), first = first, way = way}
end

local function many(m, pellets, o)
	local sum = {moved = 0, along = 0, t = 0, fastest = 0, stretch = 0, inWall = 0, high = 0, least = 1e9, most = 0, settled = true, ways = {}, shown = {}}
	local n = 24
	for i = 1, n do
		math.randomseed(1000 + i * 7)
		local r = simulate(m, pellets, o)
		sum.moved, sum.along, sum.t = sum.moved + r.moved / n, sum.along + r.along / n, sum.t + r.t / n
		sum.fastest, sum.stretch, sum.inWall = max(sum.fastest, r.fastest), max(sum.stretch, r.stretch), max(sum.inWall, r.inWall)
		sum.high, sum.least, sum.most = max(sum.high, r.high), min(sum.least, r.moved), max(sum.most, r.moved)
		sum.settled = sum.settled and r.settled
		sum.ways[r.way] = (sum.ways[r.way] or 0) + 1
		if not sum.shown[r.way] and #sum.shown < 4 then sum.shown[r.way] = true sum.shown[#sum.shown + 1] = r end
	end
	return sum
end

-- top-down preview: the man as he stood (grey) and as he ended up (dark); the shot comes from below, travelling up
local function svg(r, wall)
	local s = {'<svg width="120" height="170" viewBox="-35 -20 70 100" style="background:#eceae4;margin:2px">'}
	local function at(p) return string.format("%.1f", -p[1]), string.format("%.1f", 65 - p[2]) end
	if wall then local _, y = at({0, wall + 6, 0}) s[#s + 1] = '<rect x="-35" y="' .. y .. '" width="70" height="6" fill="#aaa08c"/>' end
	for _, set in ipairs({{r.first, "#b9b4a8"}, {r.p, "#303030"}}) do
		for _, b in ipairs(BONES) do
			local x1, y1 = at(set[1][b[1]])
			local x2, y2 = at(set[1][b[2]])
			s[#s + 1] = '<line x1="' .. x1 .. '" y1="' .. y1 .. '" x2="' .. x2 .. '" y2="' .. y2 .. '" stroke="' .. set[2] .. '" stroke-width="1.6"/>'
		end
		local x, y = at(set[1].head)
		s[#s + 1] = '<circle cx="' .. x .. '" cy="' .. y .. '" r="3" fill="' .. set[2] .. '"/>'
	end
	return table.concat(s) .. '<line x1="0" y1="80" x2="0" y2="70" stroke="#c33" stroke-width="2"/></svg>'
end

local ORDER = {"mk4", "p89", "mp5", "vp9", "usp", "ak47", "hk417", "r700", "revolver", "deagle", "remington_870", "sawn_off_shotgun", "auto5"}
local rows = {"<h2>Knockback</h2><p>Each row: 24 deaths of the same standing man with the mod's ragdoll. Momentum = what the shot leaves in him "
	.. "(px/s, not damage). Moved = where the trunk ends from where it stood; along = the part of it along the shot. Leg height = the highest a foot "
	.. "gets. Previews: four of the ways he went down; grey where he stood, dark where he ended; the shot travels upward.</p>",
	"<table><tr><th>case</th><th>momentum</th><th>moved px (least-most)</th><th>along shot</th><th>ways down (of 24)</th><th>settles s</th>"
	.. "<th>fastest joint px/s</th><th>leg height px</th><th>stretch</th><th>past wall</th><th>lying body moved</th><th>examples</th></tr>"}
local failed, count = 0, 0
local function row(name, m, pellets, o, limit)
	o = o or {}
	count = count + 1
	local r = many(m, pellets, o)
	local w = {} for k, v in pairs(o) do w[k] = v end
	w.wall = 24
	local walled = many(m, pellets, w)
	w.wall, w.lying = nil, true
	local lying = many(m, pellets, w)
	local bad = {}
	if not (r.settled and walled.settled and lying.settled) then bad[#bad + 1] = "did not settle" end
	if max(r.stretch, walled.stretch, lying.stretch) > 3 then bad[#bad + 1] = "stretch" end
	if walled.inWall > 1.2 then bad[#bad + 1] = "through wall" end
	if not o.blast and (r.fastest > 560 or r.high > 17) then bad[#bad + 1] = "leg or limb whips up" end
	if r.moved < limit[1] or r.moved > limit[2] then bad[#bad + 1] = "distance outside " .. limit[1] .. ".." .. limit[2] end
	if lying.moved > limit[3] then bad[#bad + 1] = "lying body moves too far" end
	if #bad > 0 then failed = failed + 1 end
	local ways = {}
	for k, v in pairs(r.ways) do ways[#ways + 1] = k .. " " .. v end
	table.sort(ways)
	ways = table.concat(ways, ", ")
	print(string.format("%-4s knock %-22s m %3.0f moved %4.1f (%2.0f-%2.0f) along %5.1f  fast %3.0f leg %4.1f str %.1f wall %.1f lying %4.1f [%s] %s",
		#bad == 0 and "PASS" or "FAIL", name, m * pellets, r.moved, r.least, r.most, r.along, r.fastest, r.high, max(r.stretch, walled.stretch),
		walled.inWall, lying.moved, ways, table.concat(bad, ", ")))
	local pics = {}
	for _, one in ipairs(r.shown) do pics[#pics + 1] = svg(one) end
	rows[#rows + 1] = string.format("<tr class=%s><td>%s</td><td>%.0f</td><td>%.1f (%.0f-%.0f)</td><td>%.1f</td><td>%s</td><td>%.1f</td><td>%.0f</td>"
		.. "<td>%.1f</td><td>%.1f</td><td>%.1f</td><td>%.1f</td><td>%s</td></tr>", #bad == 0 and "p" or "f", name, m * pellets, r.moved, r.least,
		r.most, r.along, ways, r.t, r.fastest, r.high, max(r.stretch, walled.stretch), walled.inWall, lying.moved, table.concat(pics))
end
row("falls, not hit", 0, 1, nil, {0, 24, 2})
for _, id in ipairs(ORDER) do
	local m = N.momentum(id)
	local _, pellets = 0, N.WEAPONS[id][2]
	row(id, m, pellets, nil, pellets > 1 and {32, 80, 30} or {0, 26, 8})
end
row("870, a third of the load", N.momentum("remington_870"), 3, nil, {0, 34, 12})
row("870 slug", N.momentum("remington_870", "12GS"), 1, nil, {30, 75, 25})
row("ak47, running at it", N.momentum("ak47"), 1, {vy = -90}, {0, 45, 8})
for _, d in ipairs({20, 80, 160}) do row("grenade at " .. d .. " px", 0, 1, {blast = d}, d == 160 and {20, 110, 100} or {40, 150, 130}) end
rows[#rows + 1] = "</table>"
local f = assert(io.open(out .. "/knock.html", "wb"))
f:write(table.concat(rows, "\n"))
f:close()
print(string.format("knockback: %d cases, %d failed", count, failed))
