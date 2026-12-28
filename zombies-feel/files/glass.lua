-- The visor in front of your eyes: cracks, rain and blood. Draws two maps that containment.lua's shader reads:
-- wet:   r g = which way the drop bends the picture (0.5 = not), b = blood, a = coverage.
-- crack: r g = tilt of the shard (0.5 = none), b = the groove of a crack (r g = lean of its wall).
local M = {}
local G, g, atlas, wet, crack
local random, sin, cos, min, max, floor, sqrt, pi, abs = math.random, math.sin, math.cos, math.min, math.max, math.floor, math.sqrt, math.pi, math.abs
local exp = math.exp
local W, H = 960, 540    -- drops
local CW, CH = 1920, 1080 -- cracks, fine lines
local CELL = 64
local drops, cracks, planes, quads = {}, {}, {}, {}
local hits = 0
local acc, dirty = 0, true

M.T = {
	RAIN = 5, MAX = 320,    -- new drops per second in full rain
	DRY = { 40, 90 }, DRY_BLOOD = { 70, 130 }, -- seconds until a drop is gone
	SLIDE = 4.3, SLIDE_BLOOD = 5.2, -- radius from which its weight beats the grip of the glass
	HITS = 7,
}
local T = M.T

local function rnd(a, b) return a + random() * (b - a) end

---------------------------------------------------------------- drops

local function add(x, y, r, blood, cell, rot, stretch, life)
	if not life then local l = blood > 0 and T.DRY_BLOOD or T.DRY life = rnd(l[1], l[2]) end
	drops[#drops + 1] = { x = x, y = y, r = r, b = blood, cell = cell or (blood > 0 and 1 or 0), rot = rot or pi / 2, st = stretch or rnd(1, 1.15),
		age = 0, life = life, v = 0, vx = 0, way = 0, runs = false, sw = rnd(0.5, 6), trail = rnd(0, 12) }
end

local function fade(d, sec) d.life = min(d.life, d.age + sec) d.out = min(d.out or 1e9, sec) end

local function rainDrop()
	local x, y = random() * W, random() * H
	local cx, cy = (x / W - 0.5) * 2, (y / H - 0.5) * 2
	if cx * cx + cy * cy < 0.3 and random() < 0.65 then return end -- keeps the middle, where you aim, mostly clear
	add(x, y, 1.3 + 3.9 * random() ^ 2.6, 0)
end

-- a body bursts next to you: dx, dy points from you to it, k = how close and how much
function M.blood(dx, dy, k)
	local cx, cy = W * (0.5 + dx * 0.3), H * (0.5 + dy * 0.3)
	for _ = 1, floor(26 * k) do
		local far, side = random() ^ 1.6 * 300, (random() + random() - 1) * 130
		local r = 1 + 7.5 * random() ^ 4 * (0.6 + 0.4 * k)
		local px, py = cx + dx * (far - 120) - dy * side, cy + dy * (far - 120) + dx * side
		if r > 3.2 and random() < 0.6 then add(px, py, r, 1, random(2, 3), math.atan2(dy, dx) + rnd(-0.4, 0.4), rnd(1, 1.7)) -- smeared: stays where it hit
		else add(px, py, r, 1) end
	end
end

local function slide(d, step)
	local thick = d.b > 0.4
	local grip = thick and T.SLIDE_BLOOD or T.SLIDE
	d.sw = d.sw - step
	if d.sw < 0 then -- runs a while, then catches on the glass a while
		d.runs = not d.runs and d.r > grip
		d.sw = d.runs and rnd(0.8, 3) or rnd(1.5, 7)
		d.way = rnd(-0.35, 0.35)
	end
	if d.r <= grip then d.runs = false end
	local want = d.runs and (6 + (d.r - grip) * 11) * (thick and 0.45 or 1) or 0
	d.v = d.v + (want - d.v) * min(1, step * (d.runs and 1.6 or 3))
	d.vx = d.vx + (d.way * d.v - d.vx) * min(1, step * 1.5)
	d.st = d.st + (1.08 + min(0.6, d.v / 55) - d.st) * min(1, step * 2.5)
	if d.v < 0.3 then return end
	d.x, d.y = d.x + d.vx * step, d.y + d.v * step
	d.trail = d.trail - d.v * step
	if d.trail < 0 then -- leaves a thinning trail and gets lighter
		d.trail = rnd(5, 16)
		add(d.x + rnd(-0.5, 0.5), d.y - d.r * d.st, d.r * rnd(0.2, 0.36), d.b, nil, nil, rnd(1.1, 1.7), rnd(5, 14))
		d.r = d.r * 0.985
	end
	for i = 1, #drops do -- swallows what it runs over
		local o = drops[i]
		if o ~= d and not o.eaten and o.cell < 2 and o.r < d.r and o.y > d.y then
			local ox, oy, t = o.x - d.x, o.y - d.y, d.r + o.r * 0.4
			if ox * ox + oy * oy < t * t then
				local a, b = d.r ^ 3, o.r ^ 3
				d.b, d.grow = (d.b * a + o.b * b) / (a + b), min(9, (a + b) ^ (1 / 3))
				o.eaten = true
				fade(o, 0.25)
			end
		end
	end
	if d.grow then
		d.r = d.r + (d.grow - d.r) * min(1, step * 6)
		if d.grow - d.r < 0.05 then d.grow = nil end
	end
end

---------------------------------------------------------------- cracks
-- The visor starts as one plane. A blow splits the plane it lands in: cracks run out from it until they reach the edge of
-- that plane, which is an older crack or the rim, so everything always joins up. Close to the blow the slivers snap across
-- as well. Each plane that comes loose gets its own tilt. No line is drawn: a crack is a groove that bends the picture.

local function newGlass() return { { pts = { { -20, -20 }, { CW + 20, -20 }, { CW + 20, CH + 20 }, { -20, CH + 20 } }, tx = 0, ty = 0, fx = 0, fy = 0, age = 9 } } end

local function area(pts)
	local s, q = 0, pts[#pts]
	for _, p in ipairs(pts) do s, q = s + q[1] * p[2] - p[1] * q[2], p end
	return s / 2
end

local function inside(pts, x, y)
	local r, q = false, pts[#pts]
	for _, p in ipairs(pts) do
		if (p[2] > y) ~= (q[2] > y) and x < (q[1] - p[1]) * (y - p[2]) / (q[2] - p[2]) + p[1] then r = not r end
		q = p
	end
	return r
end

-- a crack from x, y towards a until it meets the outline: its points, and on which side, how far along, it ended
local function ray(pts, x, y, a)
	local path, dir, len = { { x, y, 0 } }, a, 0
	for _ = 1, 80 do
		a = a + rnd(-0.16, 0.16) + (dir - a) * 0.35
		local step = rnd(35, 95)
		local rx, ry, best, side, along = cos(a) * step, sin(a) * step, nil, nil, nil
		for i = 1, #pts do
			local p, q = pts[i], pts[i % #pts + 1]
			local sx, sy = q[1] - p[1], q[2] - p[2]
			local den = rx * sy - ry * sx
			if abs(den) > 1e-6 then
				local qx, qy = p[1] - x, p[2] - y
				local t, u = (qx * sy - qy * sx) / den, (qx * ry - qy * rx) / den
				if t > 0 and t <= 1 and u >= 0 and u <= 1 and t < (best or 2) then best, side, along = t, i, u end
			end
		end
		local f = best or 1
		x, y, len = x + rx * f, y + ry * f, len + step * f
		path[#path + 1] = { x, y, len }
		if best then return { path = path, side = side, along = along, len = len } end
	end
end

local function cut(path, d) -- the point at length d, and how many points come before it
	for i = 2, #path do
		local p, q = path[i - 1], path[i]
		if q[3] >= d then
			local f = (d - p[3]) / max(1e-6, q[3] - p[3])
			return { p[1] + (q[1] - p[1]) * f, p[2] + (q[2] - p[2]) * f, d }, i - 1
		end
	end
end

local function split(plane, x, y, power)
	local pts, rays, n = plane.pts, {}, random(4, 6)
	local a0 = random() * 2 * pi
	for i = 1, n do
		rays[i] = ray(pts, x, y, a0 + (i + rnd(-0.32, 0.32)) * 2 * pi / n)
		if not rays[i] then return end
	end
	local out = {}
	local function piece(p, k)
		if #p < 3 or area(p) < 30 then return end
		out[#out + 1] = { pts = p, fx = plane.tx, fy = plane.ty, tx = plane.tx * 0.5 + rnd(-1, 1) * k, ty = plane.ty * 0.5 + rnd(-1, 1) * k, age = 0 }
	end
	local function groove(path, wide)
		local s = { age = 0 }
		for i, p in ipairs(path) do s[i] = { p[1], p[2], max(1.1, wide * exp(-p[3] / 260)) * rnd(0.65, 1.3), p[3] } end
		cracks[#cracks + 1] = s
	end
	for _, r in ipairs(rays) do groove(r.path, power) end
	for i = 1, n do
		local A, B = rays[i], rays[i % n + 1]
		local ia, ib, pa, pb = 1, 1, A.path[1], nil -- where the last snap left off
		local d = rnd(28, 95)
		for snap = 1, 2 do
			local da, db = d * rnd(0.7, 1.35), d * rnd(0.7, 1.35)
			if random() > 0.95 - snap * 0.25 or max(da, db) > min(A.len, B.len) * 0.75 then break end
			local qa, ja = cut(A.path, da)
			local qb, jb = cut(B.path, db)
			local p = { pa }
			for j = ia + 1, ja do p[#p + 1] = A.path[j] end
			p[#p + 1], p[#p + 2] = qa, qb
			for j = jb, ib + 1, -1 do p[#p + 1] = B.path[j] end
			p[#p + 1] = pb
			piece(p, 1)
			groove({ { qa[1], qa[2], da }, { (qa[1] + qb[1]) / 2 + rnd(-4, 4), (qa[2] + qb[2]) / 2 + rnd(-4, 4), d }, { qb[1], qb[2], db } }, power * 0.7)
			ia, ib, pa, pb, d = ja, jb, qa, qb, d * rnd(2.2, 3.4)
		end
		local p = { pa }
		for j = ia + 1, #A.path do p[#p + 1] = A.path[j] end
		if A.side ~= B.side or B.along < A.along then
			local j = A.side
			repeat j = j % #pts + 1 p[#p + 1] = pts[j] until j == B.side
		end
		for j = #B.path, ib + 1, -1 do p[#p + 1] = B.path[j] end
		p[#p + 1] = pb
		piece(p, 0.6)
	end
	return out
end

-- nx, ny: the way the blow went (attacker to you), so the glass breaks on the attacker's side
function M.hit(nx, ny, dmg)
	if hits >= T.HITS then return end -- no whole glass left to break
	local x, y, at, most
	for _ = 1, 10 do -- of a few likely places, the one in the largest whole plane
		local qx = CW * max(0.08, min(0.92, 0.5 - nx * rnd(0.18, 0.38) + rnd(-0.13, 0.13)))
		local qy = CH * max(0.1, min(0.9, 0.5 - ny * rnd(0.18, 0.38) + rnd(-0.13, 0.13)))
		for i, s in ipairs(planes) do
			local k = inside(s.pts, qx, qy) and area(s.pts)
			if k and k > (most or 9000) then x, y, at, most = qx, qy, i, k end
		end
	end
	local new = at and split(planes[at], x, y, 3.2 + dmg * 0.13)
	if not new then return end
	table.remove(planes, at)
	for _, s in ipairs(new) do planes[#planes + 1] = s end
	hits, dirty = hits + 1, true
end

local function drawCracks()
	g.setCanvas(crack)
	g.clear(0.5, 0.5, 0, 0)
	g.setBlendMode("replace", "premultiplied")
	for _, s in ipairs(planes) do
		if not s.tris then
			local flat = {}
			for _, p in ipairs(s.pts) do flat[#flat + 1] = p[1] flat[#flat + 1] = p[2] end
			local ok, t = pcall(G.love.math.triangulate, flat)
			s.tris = ok and t or {}
			if not ok then M.bad = (M.bad or 0) + 1 end
		end
		local k = min(1, s.age / 0.35)
		k = k * k * (3 - 2 * k)
		g.setColor(127.5 + 110 * max(-1, min(1, s.fx + (s.tx - s.fx) * k)), 127.5 + 110 * max(-1, min(1, s.fy + (s.ty - s.fy) * k)), 0, 255)
		for _, t in ipairs(s.tris) do g.polygon("fill", t) end
	end
	for _, c in ipairs(cracks) do
		local reach = c.age * 5200
		for i = 2, #c do
			local p, q = c[i - 1], c[i]
			if p[4] <= reach then
				local dx, dy = q[1] - p[1], q[2] - p[2]
				local l = max(0.01, sqrt(dx * dx + dy * dy))
				local ux, uy = -dy / l, dx / l
				for side = -1, 1, 2 do -- two walls that lean away from each other
					g.setColor(127.5 + 125 * ux * side, 127.5 + 125 * uy * side, 255, 255)
					g.polygon("fill", p[1], p[2], q[1], q[2], q[1] + ux * side * q[3], q[2] + uy * side * q[3], p[1] + ux * side * p[3], p[2] + uy * side * p[3])
				end
			end
		end
	end
	g.setBlendMode("alpha", "alphamultiply")
end

---------------------------------------------------------------- per frame

function M.reset()
	drops, acc = {}, 0
	M.renew()
end

function M.renew() cracks, planes, hits, dirty = {}, newGlass(), 0, true end -- a new filter comes with a new visor

function M.update(step, rain)
	acc = min(3, acc + rain * T.RAIN * step)
	while acc >= 1 do acc = acc - 1 rainDrop() end
	local alive = 0
	for i = #drops, 1, -1 do -- newest first: the ones past the limit are the oldest, and they fade like the rest
		local d = drops[i]
		d.age = d.age + step * (rain > 0 and d.b > 0.4 and 1.6 or 1) -- rain rinses blood
		alive = alive + 1
		if alive > T.MAX and not d.out then fade(d, 5) end
		if d.cell < 2 and not d.eaten then slide(d, step) end
	end
	local n = 0
	for i = 1, #drops do
		local d = drops[i]
		if d.age < d.life and d.y < H + 14 then n = n + 1 drops[n] = d end
	end
	for i = #drops, n + 1, -1 do drops[i] = nil end

	for _, list in ipairs({ planes, cracks }) do -- they never heal
		for _, c in ipairs(list) do
			if c.age < 0.6 then c.age, dirty = c.age + step, true end
		end
	end
end

function M.count() return #drops, hits, #planes, M.bad or 0 end

-- inside the caller's push("all")
function M.draw()
	if dirty then dirty = false drawCracks() end
	g.setCanvas(wet)
	g.clear(0.5, 0.5, 0, 0)
	for _, d in ipairs(drops) do
		local left = (d.life - d.age) / (d.out or d.life * 0.45) -- dries slowly: thinner and thinner, never gone at once
		g.setColor(255, 255, 255, 255 * min(1, left, d.age * 9))
		local k = d.r * 2 / (CELL * 0.72)
		g.draw(atlas, quads[d.b > 0.4 and max(1, d.cell) or 0], d.x, d.y, d.rot, k * d.st, k / sqrt(d.st), CELL / 2, CELL / 2)
	end
	g.setCanvas()
	return wet, crack
end

function M.init(c)
	G = c.G
	g = G.love.graphics
	atlas = g.newImage(c.path("mask/drops.png"))
	atlas:setFilter("linear", "linear")
	for i = 0, 3 do quads[i] = g.newQuad(i * CELL, 0, CELL, CELL, CELL * 4, CELL) end
	wet, crack = g.newCanvas(W, H), g.newCanvas(CW, CH)
	wet:setFilter("linear", "linear")
	crack:setFilter("linear", "linear")
	M.renew()
end

return M
