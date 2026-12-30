-- Splinters of bone that fly off a body: light, they bounce, tumble and stay on the floor (the arithmetic only: no love,
-- no game). What has come to rest is stamped into the floor and costs nothing more.
-- Space and units as blood.lua. stamp(x, y, shade, colour), put(x, y, colour)
local X = {}
local floor, max, sqrt, cos, sin = math.floor, math.max, math.sqrt, math.cos, math.sin
X.G, X.MOST = 420, 80
local BONE, WET = {214, 194, 168}, {139, 10, 12}
local BOUNCE, DRAG = 0.45, 4
function X.new(rng) return {d = {}, rng = rng} end
-- n splinters from (x, y, z), most of them within `cone` of (dx, dy)
function X.burst(S, n, x, y, z, dx, dy, cone)
	local r = S.rng
	local way = math.atan2(dy, dx)
	n = floor(n + r.next())
	for _ = 1, n do
		if #S.d >= X.MOST then return end
		local a, t = way + r.normal(cone * 0.5), r.next()
		local v = 40 + 220 * t * t
		S.d[#S.d + 1] = {x = x + r.range(-2, 2), y = y + r.range(-2, 2), z = max(1, z + r.range(-2, 2)), vx = cos(a) * v, vy = sin(a) * v,
			vz = r.range(30, 130), a = r.range(1.2, 2.4), turn = r.next() * 6.28, spin = r.range(-14, 14)}
	end
end
function X.draw(p, put)
	local c, s, x, y = cos(p.turn), sin(p.turn), floor(p.x), floor(p.y - p.z * 0.25)
	for i = -2, 2 do if i * i <= p.a * p.a then put(x + floor(i * c + 0.5), y + floor(i * s + 0.5), i > p.a * 0.6 and WET or BONE) end end
end
function X.step(S, dt, stamp, blocked)
	local keep, n = S.d, 0
	for i = 1, #keep do
		local p = keep[i]
		local x, y = p.x + p.vx * dt, p.y + p.vy * dt
		if blocked and blocked(p.x, p.y, x, y, p) then p.vx, p.vy = -p.vx * BOUNCE, -p.vy * BOUNCE           -- off a wall
		else p.x, p.y = x, y end
		p.vz = p.vz - X.G * dt
		p.z = p.z + p.vz * dt
		p.turn = p.turn + p.spin * dt
		if p.z <= 0 then
			p.z = 0
			if p.vz < -45 then p.vz, p.vx, p.vy, p.spin = -p.vz * BOUNCE, p.vx * 0.65, p.vy * 0.65, p.spin * 0.7
			else
				p.vz = 0
				local k = math.exp(-DRAG * dt)
				p.vx, p.vy, p.spin = p.vx * k, p.vy * k, p.spin * k * k
				p.still = sqrt(p.vx * p.vx + p.vy * p.vy) < 6 and (p.still or 0) + dt or 0
			end
		end
		if p.still and p.still > 0.25 then X.draw(p, function(px, py, col) stamp(px, py, 0.5, col) end)
		else n = n + 1 keep[n] = p end
	end
	for i = #keep, n + 1, -1 do keep[i] = nil end
	return n
end
return X
