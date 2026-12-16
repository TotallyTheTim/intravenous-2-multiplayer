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

-- one death or one hit on a lying body. The shot travels toward +y (the man faces -y: hit from in front)
local function simulate(damage, pellets, o)
	o = o or {}
	local around = nil
	if o.wall then around = {polys = {{-60, o.wall, 60, o.wall, 60, o.wall + 12, -60, o.wall + 12}}, circles = {}, anchor = {0, 0}} end
	local rag = R.new(meta, pose, {0, damage > 0 and 1 or 0}, around, o.style or "dead")
	local rest = copy(rag.p)
	if o.lying then
		while not rag.done do R.update(rag, 0.05) end
	end
	local first = copy(rag.p)
	-- the pellets of one shot arrive one after another in one frame
	local total = 0
	if damage > 0 then
		local at = rag.p.chest
		for i = 1, pellets do
			R.hit(rag, at[1] + (pellets > 1 and (i - pellets / 2) * 0.7 or 0), at[2] - 3, 0, 1, total + damage, total)
			total = total + damage
		end
	end
	local fastest, stretch, inWall, t = 0, 0, 0, 0
	local before = copy(rag.p)
	repeat
		R.update(rag, 1 / 60)
		t = t + 1 / 60
		for name, p in pairs(rag.p) do
			fastest = max(fastest, dist(p, before[name]) * 60)
			if o.wall then inWall = max(inWall, p[2] - o.wall) end
		end
		for _, b in ipairs(BONES) do stretch = max(stretch, abs(dist(rag.p[b[1]], rag.p[b[2]]) - dist(rest[b[1]], rest[b[2]]))) end
		before = copy(rag.p)
	until rag.done or t > 6
	local p = rag.p
	local moved = (p.chest[2] + p.pelvis[2] - first.chest[2] - first.pelvis[2]) / 2       -- along the shot
	local function yaw(q) return math.atan2(q.shL[2] - q.shR[2], q.shL[1] - q.shR[1]) end
	local spin = abs((yaw(p) - yaw(first) + pi) % (2 * pi) - pi)
	return {moved = moved, spin = math.deg(spin), t = t, settled = rag.done, fastest = fastest, stretch = stretch, inWall = inWall, p = copy(p), first = first}
end

local function many(damage, pellets, o)
	local sum = {moved = 0, spin = 0, t = 0, fastest = 0, stretch = 0, inWall = 0, settled = true}
	local n = 14
	for i = 1, n do
		math.randomseed(1000 + i)
		local r = simulate(damage, pellets, o)
		sum.moved, sum.spin, sum.t = sum.moved + r.moved / n, sum.spin + r.spin / n, sum.t + r.t / n
		sum.fastest, sum.stretch, sum.inWall = max(sum.fastest, r.fastest), max(sum.stretch, r.stretch), max(sum.inWall, r.inWall)
		sum.settled = sum.settled and r.settled
		if i == 1 then sum.one = r end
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
local rows = {"<h2>Knockback</h2><p>Every weapon on the same standing man, 14 runs each, with the mod's ragdoll. Base damage is the game's "
	.. "(pellets of one shot together). Moved = how far along the shot the trunk ends up; 'no shot' is the fall without any push. "
	.. "Wall = furthest any joint got past a wall 24 px behind him. Previews: grey where he stood, dark where he ended; the shot travels upward.</p>",
	"<table><tr><th>weapon</th><th>base damage</th><th>push px/s</th><th>moved along the shot px</th><th>turned</th><th>settles s</th><th>fastest joint px/s</th>"
	.. "<th>worst stretch px</th><th>past wall px</th><th>lying body moved px</th><th></th><th></th><th></th></tr>"}
local failed = 0
local none = many(0, 1)
local function row(name, id)
	local per, full, pellets = 0, 0, 1
	local r, walled, lying
	if id then
		per, full = N.base(id)
		pellets = floor and 1 or math.floor(full / per + 0.5)
		r, walled, lying = many(per, pellets), many(per, pellets, {wall = 24}), many(per, pellets, {lying = true})
	else r, walled, lying = none, many(0, 1, {wall = 24}), many(0, 1, {lying = true}) end
	local bad = {}
	if not (r.settled and walled.settled and lying.settled) then bad[#bad + 1] = "did not settle" end
	if max(r.stretch, walled.stretch, lying.stretch) > 2.5 then bad[#bad + 1] = "stretch" end
	if walled.inWall > 1.0 then bad[#bad + 1] = "through wall" end
	if r.fastest > 660 then bad[#bad + 1] = "limb explosion" end
	if r.moved > 75 or lying.moved > 35 then bad[#bad + 1] = "cartoonish distance" end
	if #bad > 0 then failed = failed + 1 end
	print(string.format("%-4s knock %-18s dmg %3d push %3.0f moved %4.1f turned %3.0f settle %.1f fast %3.0f stretch %.1f wall %.1f lying %4.1f %s",
		#bad == 0 and "PASS" or "FAIL", name, full, R.force(full), r.moved, r.spin, r.t, r.fastest, max(r.stretch, walled.stretch), walled.inWall, lying.moved,
		table.concat(bad, ", ")))
	rows[#rows + 1] = string.format("<tr class=%s><td>%s</td><td>%s</td><td>%.0f</td><td>%.1f</td><td>%.0f&deg;</td><td>%.1f</td><td>%.0f</td><td>%.1f</td>"
		.. "<td>%.1f</td><td>%.1f</td><td>%s</td><td>%s</td><td>%s</td></tr>", #bad == 0 and "p" or "f", name,
		id and (pellets > 1 and (per .. " x " .. pellets .. " = " .. full) or tostring(full)) or "-", R.force(full), r.moved, r.spin, r.t, r.fastest,
		max(r.stretch, walled.stretch), walled.inWall, lying.moved, svg(r.one), svg(walled.one, 24), svg(lying.one))
end
row("no shot", nil)
for _, id in ipairs(ORDER) do row(id, id) end
rows[#rows + 1] = "</table>"
local f = assert(io.open(out .. "/knock.html", "wb"))
f:write(table.concat(rows, "\n"))
f:close()
print(string.format("knockback: %d weapons, %d failed", #ORDER + 1, failed))
