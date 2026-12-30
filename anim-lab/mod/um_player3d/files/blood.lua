-- Blood in flight and where it lands: the arithmetic (no love, no game). Drops leave a wound with a height and a speed,
-- fall, and land as whole game pixels: round when they come straight down, drawn out along their way when they come in
-- low (width / length = the sine of the angle). What lands is handed to stamp(x, y, shade) and stays.
-- Space: the world's floor (x, y as the game has them), z up, game pixels, seconds.
local B = {}
local floor, max, min, sqrt, cos, sin = math.floor, math.max, math.min, math.sqrt, math.cos, math.sin
B.G, B.DRAG, B.MOST = 420, 1.6, 900
-- n = drops for one round (one pellet), cone = half the spread (radians), speed and up = least and most (px/s), big = the
-- share of drops two pixels wide, back = the share thrown back at the shooter
B.KINDS = {
	pistol = {n = 9, cone = 0.42, speed = {50, 190}, up = {10, 70}, big = 0.32, back = 0.25},
	rifle = {n = 24, cone = 0.2, speed = {110, 420}, up = {0, 60}, big = 0.32, back = 0.08},
	shot = {n = 11, cone = 0.5, speed = {30, 330}, up = {0, 80}, big = 0.4, back = 0.12},
	blast = {n = 60, cone = 3.2, speed = {30, 260}, up = {40, 190}, big = 0.4, back = 0},
	blunt = {n = 12, cone = 0.9, speed = {25, 110}, up = {20, 80}, big = 0.4, back = 0.1},
	tear = {n = 60, cone = 0.55, speed = {20, 300}, up = {10, 120}, big = 0.5, back = 0.1},      -- a part coming off
	spurt = {n = 5, cone = 0.22, speed = {45, 95}, up = {15, 45}, big = 0.45, back = 0},
	drip = {n = 1, cone = 3.2, speed = {0, 8}, up = {0, 0}, big = 0.5, back = 0},
}
function B.new(rng) return {d = {}, rng = rng} end
function B.spray(S, kind, x, y, z, dx, dy, scale)
	local K, r = B.KINDS[kind], S.rng
	local l = sqrt(dx * dx + dy * dy)
	if l < 1e-6 then dx, dy = 1, 0 else dx, dy = dx / l, dy / l end
	local n = K.n * (scale or 1)
	n = floor(n + r.next())
	for _ = 1, n do
		if #S.d >= B.MOST then table.remove(S.d, 1) end
		local a = r.normal(K.cone * 0.5)
		if r.next() < K.back then a = a + math.pi + r.normal(0.5) end
		local t = r.next()
		local v = K.speed[1] + (K.speed[2] - K.speed[1]) * t * t           -- most are slow, a few go far
		local c, s = cos(a), sin(a)
		S.d[#S.d + 1] = {x = x + r.range(-1, 1), y = y + r.range(-1, 1), z = max(0.5, z + r.range(-1, 1)), vx = (dx * c - dy * s) * v, vy = (dx * s + dy * c) * v,
			vz = r.range(K.up[1], K.up[2]), big = r.next() < K.big, shade = r.next()}
	end
end
-- a drop in the air as pixels: put(x, y). A big one is three to five of them, drawn out along its way when it is fast
function B.drop(p, put)
	local x, y = floor(p.x), floor(p.y - p.z * 0.25)
	put(x, y)
	if not p.big then return end
	local flat = math.abs(p.vx) > math.abs(p.vy)
	local bx, by = flat and (p.vx > 0 and -1 or 1) or 0, flat and 0 or (p.vy > 0 and -1 or 1)     -- behind it
	put(x + bx, y + by) put(x + by, y + bx)
	if p.shade > 0.4 then put(x + bx + by, y + by + bx) end
	if p.vx * p.vx + p.vy * p.vy > 10000 then put(x + 2 * bx, y + 2 * by) end
end
-- blocked(x0, y0, x1, y1) -> true when a wall is in the way (optional): it stops there
function B.step(S, dt, stamp, blocked)
	local keep, n = S.d, 0
	local slow = math.exp(-B.DRAG * dt)
	for i = 1, #keep do
		local p = keep[i]
		local x, y = p.x + p.vx * dt, p.y + p.vy * dt
		p.vz = p.vz - B.G * dt
		p.z = p.z + p.vz * dt
		local wall = blocked and blocked(p.x, p.y, x, y, p)
		if not wall then p.x, p.y = x, y end
		p.vx, p.vy = p.vx * slow, p.vy * slow
		if p.z <= 0 or wall then
			local h = sqrt(p.vx * p.vx + p.vy * p.vy)
			local len = wall and 1 or min(p.big and 9 or 5, sqrt(h * h + p.vz * p.vz) / max(20, -p.vz) * (p.big and 2.2 or 1.2))
			local ux, uy = h > 1 and p.vx / h or 0, h > 1 and p.vy / h or 0
			local flat = math.abs(ux) > math.abs(uy)          -- whole pixels, no holes: one step along the longer side, the second row beside it
			local l = max(math.abs(ux), math.abs(uy), 0.5)
			local sx, sy = flat and 0 or 1, flat and 1 or 0
			ux, uy = ux / l, uy / l
			for k = 0, max(1, floor(len * l + 0.5)) - 1 do
				stamp(floor(p.x + ux * k), floor(p.y + uy * k), p.shade)
				if p.big and k < max(1, len * 0.6) then
					stamp(floor(p.x + ux * k) + sx, floor(p.y + uy * k) + sy, p.shade)
					if h < 40 then stamp(floor(p.x + ux * k) + 1, floor(p.y + uy * k) + 1, p.shade) stamp(floor(p.x + ux * k) + sy, floor(p.y + uy * k) + sx, p.shade) end
				end
			end
		else
			n = n + 1
			keep[n] = p
		end
	end
	for i = #keep, n + 1, -1 do keep[i] = nil end
	return n
end
-- a pool: a ragged round patch that grows; returns the pixels that are new since the last call
function B.pool(rng, x, y, most) return {x = x, y = y, r = 0, most = most, seed = rng.next() * 6.28, had = {}} end
function B.grow(P, dt, stamp)
	if P.r >= P.most then return false end
	P.r = min(P.most, P.r + dt * (0.6 + (P.most - P.r) * 0.55))
	local R = math.ceil(P.r * 1.3)
	for j = -R, R do for i = -R, R do
		local a = math.atan2(j, i)
		local edge = P.r * (1 + 0.16 * sin(a * 3 + P.seed) + 0.1 * sin(a * 5 - P.seed * 2) + 0.06 * sin(a * 9 + P.seed * 3))
		local key = j * 256 + i
		if i * i + j * j < edge * edge and not P.had[key] then P.had[key] = true stamp(floor(P.x) + i, floor(P.y) + j, 0.45) end
	end end
	return true
end
B.COLOURS = {{122, 8, 10}, {104, 6, 9}, {84, 5, 8}, {150, 14, 14}}
function B.colour(shade) return B.COLOURS[shade < 0.35 and 1 or shade < 0.7 and 2 or shade < 0.92 and 3 or 4] end
return B
