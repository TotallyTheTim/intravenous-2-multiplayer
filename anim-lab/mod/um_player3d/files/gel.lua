-- A head that is hit moves like the ballistic gel heads in slow motion films: one soft piece that swings away, swells,
-- pulls long and thin, comes back and shivers out. What bursts out of it stays tied to it by threads that stretch, snap
-- back or stick to the floor (the arithmetic only: no love, no game).
-- K = I.skull (wound_core.lua). Space of the shape: the head at rest, z up, MID its middle. Threads: as blood.lua
local G = {}
local floor, max, min, sqrt, cos, sin, abs, pi = math.floor, math.max, math.min, math.sqrt, math.cos, math.sin, math.abs, math.pi
-- read off films frame by frame, brought back to real time. push = how far it swings, swell = how much wider it gets
-- (both in heads), T = seconds from one swing to the next, wide = how far the split is blown open
G.ROUNDS = {
	pistol = {push = 0.28, swell = 0.08, T = 0.9, wide = 0.7},
	light = {push = 0.14, swell = 0.3, T = 0.34, wide = 0.85},            -- 5.56: hardly moves, swells and is back at once
	heavy = {push = 0.4, swell = 0.42, T = 0.5, wide = 1.15},             -- .308: opens
	shot = {push = 0.44, swell = 0.28, T = 0.55, wide = 1.3, share = 1 / 8},      -- a whole 12 gauge shell, by the pellet
}
G.HEAD, G.DAMP, G.G = 8, 0.5, 420                           -- a head is 8 px across; what a swing loses; gravity
local NECK, TOP = 44.6, 52.2
function G.hit(K, kind, lx, ly, wx, wy)
	local q, g = G.ROUNDS[kind], K.gel
	if not g then g = {x = 0, y = 0, vx = 0, vy = 0, b = 0, vb = 0, o = 0, sag = 0, t = 0, split = 0, dx = 0, dy = 0, dz = -1} K.gel = g end
	local l = sqrt(lx * lx + ly * ly) + 1e-6
	g.w = 2 * pi / q.T * 0.85                              -- 0.85: damped, it is at its far end sooner
	local v = g.w * 2.1 * (q.share or 1)                     -- 2.1: what the first quarter swing loses
	g.vx, g.vy, g.vb = g.vx + lx / l * v * q.push * G.HEAD, g.vy + ly / l * v * q.push * G.HEAD, g.vb + v * q.swell
	g.wx, g.wy = wx, wy
	if not K.burst then g.lx, g.ly, g.wide = lx / l, ly / l, q.wide end      -- the round that opens it says how it splits
	g.live = true
end
-- m = the head's matrix (to know which way is down once he lies), lying = he is on the floor
function G.step(K, dt, m, lying)
	local g = K.gel
	if not (g and g.live) then return false end
	local w = g.w
	local kk, c = w * w, 2 * (K.burst and 0.9 or G.DAMP) * w     -- an open head has nothing left to spring back with
	g.vx, g.vy = g.vx + (-kk * g.x - c * g.vx) * dt, g.vy + (-kk * g.y - c * g.vy) * dt
	g.vb = g.vb + (-kk * g.b - c * g.vb) * dt
	g.x, g.y, g.b = g.x + g.vx * dt, g.y + g.vy * dt, max(-0.35, min(0.6, g.b + g.vb * dt))
	if K.burst then
		-- .308 film: open within two frames, down on itself in 0.3 s, still at 0.45 s; then only the splits creep on
		g.t = g.t + dt
		g.o = 1 - (1 - g.o) * math.exp(-30 * dt)
		g.split = min(1, 0.35 * min(1, g.t / 0.3) + 0.65 * g.t / G.CREEP)
		if lying and m then g.sag = 1 - (1 - g.sag) * math.exp(-8 * dt) g.dx, g.dy, g.dz = -m[9], -m[10], -m[11] end
	end
	local still = abs(g.vx) + abs(g.vy) < 0.8 and abs(g.x) + abs(g.y) < 0.12 and abs(g.vb) < 0.1 and abs(g.b) < 0.02
	if still and (not K.burst or g.sag > 0.97 and g.split == 1) then g.live = false end
	-- lying and only creeping: a new shape a few times a second is enough
	if still and g.sag > 0.97 then
		local n = floor(g.split * 14)
		if n == g.n then return false end
		g.n = n
	end
	return true
end
local function hash(a, b)
	local s = sin(a * 12.9898 + b * 78.233) * 43758.5453
	return s - floor(s)
end
-- the skull lies in plates: which one is at this side of the head, and how close to a crack (0 = on it)
local function plate(K, x, y, z)
	if not K.plates then
		K.plates = {}
		for i = 1, 11 do                                     -- spread evenly, then shaken
			local h = 1 - 2 * (i - 0.5) / 11
			local a, r = i * 2.4 + hash(i, K.seed), sqrt(1 - h * h)
			K.plates[i] = {cos(a) * r, sin(a) * r, h}
		end
	end
	local one, two, who = -2, -2, 0
	for i = 1, 11 do
		local p = K.plates[i]
		local d = p[1] * x + p[2] * y + p[3] * z
		if d > one then one, two, who = d, one, i elseif d > two then two = d end
	end
	return who, one - two
end
G.plate = plate
-- the open head: one split along the way the round went. A slit where it goes in, wider and deeper all the way to where
-- it comes out: there the inside is driven out after it. The halves stay on. Gives the wear there and the new place
function G.open(K, x, y, z)
	local g = K.gel
	local h = (z - NECK) / (TOP - NECK)
	if h < 0.04 then return 0, x, y, z end
	local px, py = x, y - 0.3
	local s, c = px * g.lx + py * g.ly, py * g.lx - px * g.ly       -- along the shot, across it
	local out = min(1, max(0, (s + 4) / 8))                  -- 0 where it went in .. 1 where it came out
	-- torn, not cut: the line wanders a little, smoothly
	local tooth = 0.5 + 0.5 * sin(s * 1.7 + K.seed) * cos(h * 5 + K.seed * 2)
	c = c + (tooth - 0.5) * 0.8
	local d, side = abs(c), c < 0 and -1 or 1
	local root = 0.55 - 0.35 * out - 0.2 * g.split           -- how far down it is torn, and it tears on
	local u = min(1, max(0, (h - root) / (1 - root) * 2.5))
	local band = (0.5 + 0.7 * out) * g.wide                  -- what the round took with it
	local half = g.o * g.wide * (0.6 + 1.7 * out) * u
	local w = 0
	if u == 0 then
		if d < 0.8 and h > root - 0.12 then w = 0.28 end         -- the end of the tear
	elseif d < band then
		local k = d / band
		c = c * (1 + half / band)
		z = z - (1 - k) * (h - root) * 6 * g.o * (1 - out)
		-- one mass of it, driven out of the hole along the shot; it goes on sliding out
		s = s + g.o * g.wide * max(0, out - 0.6) * 2.5 * (1.5 + 1.5 * g.split + tooth) * (1 - k * 0.8)
		z = z + g.sag * g.wide * max(0, out - 0.4) * (1 + 4 * g.split) * (1 - k)      -- lying, it sags out of the top
		w = out > 0.75 and k < 0.4 and 0.8 or k < 0.8 and 0.95 or 0.28
	else
		c = c + side * half
		if d < band + 0.25 + 0.5 * tooth then w = 0.28 end
	end
	return w, s * g.lx - c * g.ly, 0.3 + s * g.ly + c * g.lx, z
end
-- where the soft head has taken a point of it
function G.shape(K, x, y, z)
	local g = K.gel
	local h = min(1.2, max(0, (z - NECK) / (TOP - NECK)))
	if h == 0 then return x, y, z end
	local wide = 1 + g.b * min(1, h * 2.5)
	x, y, z = x * wide, 0.3 + (y - 0.3) * wide, NECK + (z - NECK) / (1 + g.b)
	x, y = x + g.x * h * 1.5, y + g.y * h * 1.5              -- (1.5: the push is that of its middle)
	if g.sag > 0 then                                        -- it lies like a wet bag: flat, wide, and down
		local s = g.sag * min(1, h * 2)
		local px, py, pz = x, y - 0.3, z - 48
		local d = px * g.dx + py * g.dy + pz * g.dz
		local f, e = 1 + 0.35 * s, d * (1 - 0.5 * s) + 1.5 * s
		x, y, z = (px - g.dx * d) * f + g.dx * e, 0.3 + (py - g.dy * d) * f + g.dy * e, 48 + (pz - g.dz * d) * f + g.dz * e
	end
	return x, y, z
end

---------------------------------------------------------------------------------------------- threads
-- S.t = {{key (whose head), a (where on it), x, y, z, vx, vy, vz (the end that flies), stuck}}
G.MOST, G.LONG, G.CREEP = 60, 22, 4.7                        -- 4.7 s: how long the 12 gauge head goes on sagging and tearing
local JELLY = {{226, 150, 146}, {198, 104, 106}, {150, 28, 34}}
function G.new(rng) return {t = {}, h = {}, rng = rng} end
function G.throw(S, key, n, x, y, z, dx, dy, cone, speed)
	local r, way = S.rng, math.atan2(dy, dx)
	n = floor(n + r.next())
	for _ = 1, n do
		if #S.t >= G.MOST then return end
		local a = way + r.normal(cone * 0.5)
		local v = speed * r.range(0.45, 1)
		S.t[#S.t + 1] = {key = key, x = x, y = y, z = z, vx = cos(a) * v, vy = sin(a) * v, vz = r.range(20, 90), fat = r.next() < 0.5, side = r.range(-2, 2), age = 0, rx = x, ry = y, rz = z}
	end
end
-- the head of `key` is at (x, y, z), its threads pull at that. still = it no longer moves
function G.pull(S, key, x, y, z, dt, stamp, still)
	local keep, n = S.t, 0
	for i = 1, #keep do
		local p, gone = keep[i], false
		if p.key == key then
			p.age = p.age + dt
			p.rx, p.ry, p.rz = x + p.side, y + p.side * 0.5, z
			local ex, ey, ez = p.x - p.rx, p.y - p.ry, p.z - p.rz
			local l = sqrt(ex * ex + ey * ey + ez * ez) + 1e-6
			if p.stuck then
				p.quiet = still and (p.quiet or 0) + dt or 0
				if l > G.LONG or p.quiet > 0.4 then           -- it tears, or lies there for good
					gone = true
					G.draw(p, function(px, py, c) stamp(px, py, 0.5, c) end, l > G.LONG and 0.5)
				end
			else
				local f = max(0, l - 3) * 26
				p.vx, p.vy, p.vz = p.vx - ex / l * f * dt, p.vy - ey / l * f * dt, p.vz - ez / l * f * dt - G.G * dt
				local k = math.exp(-4 * dt)
				p.x, p.y, p.z = p.x + p.vx * dt, p.y + p.vy * dt, p.z + p.vz * dt
				p.vx, p.vy = p.vx * k, p.vy * k
				if p.z <= 0 then p.z, p.stuck = 0, true
				elseif p.age > 0.2 and l < 2.5 then gone = true end      -- back in the jelly it came from
			end
		end
		if not gone then n = n + 1 keep[n] = p end
	end
	for i = #keep, n + 1, -1 do keep[i] = nil end
end
-- put(x, y, colour). from = how far along it starts (a torn one leaves its outer half)
function G.draw(p, put, from)
	local x0, y0, x1, y1 = p.rx, p.ry - p.rz * 0.25, p.x, p.y - p.z * 0.25
	local l = sqrt((x1 - x0) ^ 2 + (y1 - y0) ^ 2)
	local n = max(1, math.ceil(l * 1.3))
	for i = 0, n do
		local t = i / n
		if t >= (from or 0) then
			local x, y = floor(x0 + (x1 - x0) * t), floor(y0 + (y1 - y0) * t + sin(t * pi) * min(3, l * 0.12))
			put(x, y, JELLY[3])
			-- thick at both ends, thin where it is pulled out
			if p.fat and abs(t - 0.5) > 0.12 + l * 0.008 then put(x, y - 1, JELLY[2]) end
		end
	end
	local x, y = floor(x1), floor(y1)
	put(x + 1, y, JELLY[3]) put(x, y + 1, JELLY[3]) put(x, y, JELLY[2])
	if p.fat then put(x - 1, y, JELLY[2]) put(x, y - 1, JELLY[1]) end
end
---------------------------------------------------------------------------------------------- meat that hangs off
-- S.h = strips tied to a place c on a bone: five points in a row that fall, drape over the floor and slowly get longer.
local LINKS = 4
-- n = the way that end of the bone points: lying, a strip fans out from there by `fan` radians. out = where it starts
function G.hang(S, key, bone, c, n, fan, out, long)
	if #S.h >= G.MOST then return end
	S.h[#S.h + 1] = {key = key, bone = bone, c = c, n = n, fan = fan, out = out, long = long, age = 0, bend = S.rng.range(-0.3, 0.3)}
end
-- at(bone, c, n) = where that place is now, and which way n points over the floor
function G.droop(S, key, at, dt, stamp, still)
	local keep, n = S.h, 0
	for i = 1, #keep do
		local p, gone = keep[i], false
		if p.key == key then
			local x, y, z, ax, ay = at(p.bone, p.c, p.n)
			local flat = sqrt(ax * ax + ay * ay)             -- 0 upright: all round him. 1 lying: round the end
			local way = (flat > 0.3 and math.atan2(ay, ax) or p.way or 0) + p.fan
			p.way = way - p.fan
			x, y, z = x + cos(way) * p.out, y + sin(way) * p.out, max(0, z)
			if not p[1] then for k = 0, LINKS do p[k + 1] = {x + cos(way) * k * 0.3, y + sin(way) * k * 0.3, z, cos(way) * 70 * k / LINKS, sin(way) * 70 * k / LINKS, 0} end end
			p.age = p.age + dt
			local link = p.long / LINKS * (0.4 + 0.6 * sqrt(min(1, p.age / G.CREEP)))
			local k = math.exp(-5 * dt)                      -- wet and heavy: it swings once and hangs
			for j = 2, LINKS + 1 do
				local q = p[j]
				q[7], q[8], q[9] = q[1], q[2], q[3]
				local a = way + p.bend * (j - 2)             -- it slides off outward, never back over the wound
				q[1], q[2] = q[1] + (p[j - 1][1] + cos(a) * link - q[1]) * 0.12, q[2] + (p[j - 1][2] + sin(a) * link - q[2]) * 0.12
				q[1], q[2], q[3] = q[1] + q[4] * dt, q[2] + q[5] * dt, q[3] + q[6] * dt - G.G * dt * dt
			end
			for _ = 1, 4 do
				p[1][1], p[1][2], p[1][3] = x, y, z
				for j = 2, LINKS + 1 do
					local a, b = p[j - 1], p[j]
					local ex, ey, ez = b[1] - a[1], b[2] - a[2], b[3] - a[3]
					local l = sqrt(ex * ex + ey * ey + ez * ez) + 1e-6
					local f = (link - l) / l * (j == 2 and 1 or 0.5)
					b[1], b[2], b[3] = b[1] + ex * f, b[2] + ey * f, max(0, b[3] + ez * f)
					if j > 2 then a[1], a[2], a[3] = a[1] - ex * f, a[2] - ey * f, max(0, a[3] - ez * f) end
				end
			end
			for j = 2, LINKS + 1 do
				local q = p[j]
				local s = q[3] <= 0 and 0.35 * k or k
				q[4], q[5], q[6] = (q[1] - q[7]) / dt * s, (q[2] - q[8]) / dt * s, (q[3] - q[9]) / dt * k
			end
			if p.age > G.CREEP and still then
				gone = true
				G.strip(p, function(px, py, c) stamp(px, py, 1, c) end)
			end
		end
		if not gone then n = n + 1 keep[n] = p end
	end
	for i = #keep, n + 1, -1 do keep[i] = nil end
end
local EDGE, MEAT, FAT = {92, 12, 18}, {158, 34, 38}, {214, 150, 122}
-- put(x, y, colour)
function G.strip(p, put)
	if not p[1] then return end
	for pass = 1, 2 do                                       -- first a dark edge all round, then the meat
		for j = 1, LINKS do
			local a, b = p[j], p[j + 1]
			local x0, y0, x1, y1 = a[1], a[2] - a[3] * 0.25, b[1], b[2] - b[3] * 0.25
			local n = max(1, math.ceil(sqrt((x1 - x0) ^ 2 + (y1 - y0) ^ 2) * 1.5))
			for i = 0, n do
				local x, y = floor(x0 + (x1 - x0) * i / n), floor(y0 + (y1 - y0) * i / n)
				if pass == 1 then
					put(x - 1, y, EDGE) put(x + 1, y, EDGE) put(x, y - 1, EDGE) put(x, y + 1, EDGE)
				else
					put(x, y, MEAT)
					if j == LINKS then put(x, y, FAT) end     -- skin still on the end of it
				end
			end
		end
	end
end
return G
