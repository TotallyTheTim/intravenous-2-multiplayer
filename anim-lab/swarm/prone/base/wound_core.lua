-- Wounds: the arithmetic. No love, no game: model data, where a bullet meets the skinned body, how big the hole is,
-- what comes off, the severed pieces' flight, and the push a corpse gets. LuaJIT (ffi only).
-- Model space as the renderer's matrices take it: x, y on the floor, z up, character's left = +x, 1 unit = 1 game pixel.
-- Matrices are row major, 16 numbers, one per bone, 1-based (PartId in the mesh is the 0-based bone).
local ffi = require("ffi")
local C = {}
local sqrt, abs, max, min, floor, exp, pi = math.sqrt, math.abs, math.max, math.min, math.floor, math.exp, math.pi

C.MAXHOLES = 32

-- own random numbers: the game's math.random sequence is not touched
function C.rng(seed)
	local n = floor(seed or 1) % 2147483647
	if n <= 0 then n = n + 2147483646 end
	local r = {}
	function r.next() n = (n * 16807) % 2147483647 return n / 2147483647 end
	function r.range(a, b) return a + (b - a) * r.next() end
	for _ = 1, 4 do r.next() end                 -- small seeds start near zero
	function r.normal(s) return (r.next() + r.next() + r.next() - 1.5) * 2 * s end
	return r
end

---------------------------------------------------------------------------------------------- vectors
local function len3(x, y, z) return sqrt(x * x + y * y + z * z) end
local function norm3(x, y, z)
	local l = len3(x, y, z)
	if l < 1e-9 then return 0, 0, 1 end
	return x / l, y / l, z / l
end
local function mulp(m, x, y, z)
	return m[1] * x + m[2] * y + m[3] * z + m[4], m[5] * x + m[6] * y + m[7] * z + m[8], m[9] * x + m[10] * y + m[11] * z + m[12]
end
local function muld(m, x, y, z)
	return m[1] * x + m[2] * y + m[3] * z, m[5] * x + m[6] * y + m[7] * z, m[9] * x + m[10] * y + m[11] * z
end
C.mulp = mulp
-- a point and a direction taken back through a bone's matrix, into the model at rest
local function unmul(m, ox, oy, oz, dx, dy, dz)
	local a, b, c, d, e, f, g, h, i = m[1], m[2], m[3], m[5], m[6], m[7], m[9], m[10], m[11]
	local A, B, Cc = e * i - f * h, f * g - d * i, d * h - e * g
	local det = a * A + b * B + c * Cc
	if abs(det) < 1e-9 then return nil end
	local k = 1 / det
	local r1, r2, r3 = A * k, (c * h - b * i) * k, (b * f - c * e) * k
	local r4, r5, r6 = B * k, (a * i - c * g) * k, (c * d - a * f) * k
	local r7, r8, r9 = Cc * k, (b * g - a * h) * k, (a * e - b * d) * k
	local x, y, z = ox - m[4], oy - m[8], oz - m[12]
	return r1 * x + r2 * y + r3 * z, r4 * x + r5 * y + r6 * z, r7 * x + r8 * y + r9 * z,
		r1 * dx + r2 * dy + r3 * dz, r4 * dx + r5 * dy + r6 * dz, r7 * dx + r8 * dy + r9 * dz
end

local function arc(ax, ay, az, bx, by, bz)        -- the smallest turn from direction a to direction b (3x3 row major)
	ax, ay, az = norm3(ax, ay, az)
	bx, by, bz = norm3(bx, by, bz)
	local vx, vy, vz = ay * bz - az * by, az * bx - ax * bz, ax * by - ay * bx
	local c = ax * bx + ay * by + az * bz
	if c < -0.999 then return {-1, 0, 0, 0, -1, 0, 0, 0, 1} end
	local k = 1 / (1 + c)
	return {vx * vx * k + c, vx * vy * k - vz, vx * vz * k + vy,
		vy * vx * k + vz, vy * vy * k + c, vy * vz * k - vx,
		vz * vx * k - vy, vz * vy * k + vx, vz * vz * k + c}
end

---------------------------------------------------------------------------------------------- the model
-- the pieces of the body a bullet goes through one at a time
local REGION = {Hips = 1, Spine = 1, Chest = 1, ["Clavicle.L"] = 1, ["Clavicle.R"] = 1, ["Flap.L"] = 1, ["Flap.R"] = 1,
	Neck = 2, Head = 2, ["UpperArm.L"] = 3, ["ForeArm.L"] = 3, ["Hand.L"] = 3, ["UpperArm.R"] = 4, ["ForeArm.R"] = 4, ["Hand.R"] = 4,
	["UpperLeg.L"] = 5, ["LowerLeg.L"] = 5, ["Foot.L"] = 5, ["UpperLeg.R"] = 6, ["LowerLeg.R"] = 6, ["Foot.R"] = 6}
C.TORSO, C.HEAD, C.ARM_L, C.ARM_R, C.LEG_L, C.LEG_R = 1, 2, 3, 4, 5, 6
local THICK = {14, 9, 6, 6, 8, 8}           -- the most a bullet travels inside one of them
local COST = {28, 24, 10, 10, 16, 16}       -- how much of its base damage that takes from the bullet

-- bytes: the mesh file as the renderer loads it (17 floats a vertex); index: the .idx (uint32) or nil;
-- meta: {names, heads, tails} of the skeleton the mesh is bound to
function C.model(bytes, index, meta)
	local M = {meta = meta, index = {}, region = {}, keep = {bytes, index}}
	M.v = ffi.cast("const float*", bytes)
	M.nv = floor(#bytes / 68)
	if index then
		M.idx = ffi.cast("const uint32_t*", index)
		M.nt = floor(#index / 12)
	else
		M.nt = floor(M.nv / 3)
	end
	for i, n in ipairs(meta.names) do M.index[n] = i M.region[i] = REGION[n] or 1 end
	M.bone = ffi.new("uint8_t[?]", M.nt)
	M.bucket, M.box = {}, {}
	local v, idx = M.v, M.idx
	local nb = #meta.names
	for t = 0, M.nt - 1 do
		local w = {}
		local best, bw = 1, -1
		for k = 0, 2 do
			local p = (idx and idx[t * 3 + k] or t * 3 + k) * 17
			for j = 0, 3 do
				local b = v[p + 8 + j] + 1
				w[b] = (w[b] or 0) + v[p + 12 + j]
				if w[b] > bw then best, bw = b, w[b] end
			end
		end
		if best > nb then best = 1 end
		M.bone[t] = best
		local list = M.bucket[best]
		if not list then
			list = {}
			M.bucket[best] = list
			M.box[best] = {1e9, 1e9, 1e9, -1e9, -1e9, -1e9}
		end
		list[#list + 1] = t
		local box = M.box[best]
		for k = 0, 2 do
			local p = (idx and idx[t * 3 + k] or t * 3 + k) * 17
			for a = 0, 2 do
				box[a + 1] = min(box[a + 1], v[p + a])
				box[a + 4] = max(box[a + 4], v[p + a])
			end
		end
	end
	-- a skin vertex's texture coordinate, for the caps (the first vertex of the head is skin)
	local head = M.bucket[M.index.Head]
	local p = head and (M.idx and M.idx[head[1] * 3] or head[1] * 3) * 17 or 0
	M.u, M.vv = v[p + 6], v[p + 7]
	return M
end
local function vert(M, t, k)
	return (M.idx and M.idx[t * 3 + k] or t * 3 + k) * 17
end
C.vert = vert

-- where a bone starts (tail = its end) in the pose
function C.joint(M, mats, name, tail)
	local i = M.index[name]
	local p = (tail and M.meta.tails or M.meta.heads)[i]
	return {mulp(mats[i], p[1], p[2], p[3])}
end

---------------------------------------------------------------------------------------------- a ray through the body
-- every place the line o + t d crosses the skinned body, nearest first. skip = triangles that are gone
function C.cast(M, mats, o, d, skip)
	local hits = {}
	local v = M.v
	for b, list in pairs(M.bucket) do
		local ox, oy, oz, dx, dy, dz = unmul(mats[b], o[1], o[2], o[3], d[1], d[2], d[3])
		if ox then
			local box, near, far, miss = M.box[b], -1e9, 1e9, false
			local oo, dd = {ox, oy, oz}, {dx, dy, dz}
			for a = 1, 3 do
				if abs(dd[a]) < 1e-9 then
					if oo[a] < box[a] or oo[a] > box[a + 3] then miss = true end
				else
					local t0, t1 = (box[a] - oo[a]) / dd[a], (box[a + 3] - oo[a]) / dd[a]
					if t0 > t1 then t0, t1 = t1, t0 end
					near, far = max(near, t0), min(far, t1)
				end
			end
			if not miss and near <= far then
				for i = 1, #list do
					local tri = list[i]
					if not (skip and skip[tri]) then
						local p0, p1, p2 = vert(M, tri, 0), vert(M, tri, 1), vert(M, tri, 2)
						local ax, ay, az = v[p0], v[p0 + 1], v[p0 + 2]
						local e1x, e1y, e1z = v[p1] - ax, v[p1 + 1] - ay, v[p1 + 2] - az
						local e2x, e2y, e2z = v[p2] - ax, v[p2 + 1] - ay, v[p2 + 2] - az
						local px, py, pz = dy * e2z - dz * e2y, dz * e2x - dx * e2z, dx * e2y - dy * e2x
						local det = e1x * px + e1y * py + e1z * pz
						if det > 1e-9 or det < -1e-9 then
							local k = 1 / det
							local tx, ty, tz = ox - ax, oy - ay, oz - az
							local u = (tx * px + ty * py + tz * pz) * k
							if u >= -1e-4 and u <= 1.0001 then
								local qx, qy, qz = ty * e1z - tz * e1y, tz * e1x - tx * e1z, tx * e1y - ty * e1x
								local w = (dx * qx + dy * qy + dz * qz) * k
								if w >= -1e-4 and u + w <= 1.0001 then
									local t = (e2x * qx + e2y * qy + e2z * qz) * k
									local ax_, ay_, az_ = norm3(dx, dy, dz)
									hits[#hits + 1] = {t = t, bone = b, region = M.region[b], tri = tri,
										p = {ox + dx * t, oy + dy * t, oz + dz * t}, a = {ax_, ay_, az_},
										w = {o[1] + d[1] * t, o[2] + d[2] * t, o[3] + d[3] * t}}
								end
							end
						end
					end
				end
			end
		end
	end
	table.sort(hits, function(a, b) return a.t < b.t end)
	return hits
end

-- the hits paired into passages: in where the line first meets a piece of the body, out where it last leaves it
function C.passages(hits)
	local out, done = {}, -1e9
	for i = 1, #hits do
		local a = hits[i]
		if a.t > done + 0.3 then
			local last = a
			for j = i + 1, #hits do
				local b = hits[j]
				if b.t - a.t > THICK[a.region] then break end
				if b.region == a.region then last = b end
			end
			out[#out + 1] = {entry = a, exit = last ~= a and last.t - a.t > 0.8 and last or nil}
			done = last.t
		end
	end
	return out
end

---------------------------------------------------------------------------------------------- calibre and size
-- mm of the bullet by the game's ammo type
local MM = {["22LR"] = 5.6, ["4.6x30MM"] = 4.6, ["5.7x28MM"] = 5.7, ["9x19MM"] = 9, ["9x19MMSS"] = 9, ["40SW"] = 10.2, ["10MMAUTO"] = 10,
	["45ACP"] = 11.5, ["44MAGNUM"] = 10.9, ["50AE"] = 12.7, ["5.45x39MM"] = 5.45, ["5.56x45MM"] = 5.56, ["7.62x39MM"] = 7.62,
	["7.62x51MM"] = 7.8, ["9x39MM"] = 9.3, ["12G"] = 8.4, ["20G"] = 6.1, pl_rslug = 18}
local RIFLE = {["5.45x39MM"] = 1.25, ["5.56x45MM"] = 1.3, ["7.62x39MM"] = 1.35, ["7.62x51MM"] = 1.55, ["9x39MM"] = 1.3}
C.PELLETS = {["12G"] = true, ["20G"] = true}
function C.calibre(ammo) return MM[ammo] or 9, RIFLE[ammo] or 1, C.PELLETS[ammo] or false end
-- radii in game pixels of the hole where it goes in, where it comes out (nil: it stays inside), and of the soak
function C.sizes(ammo, damage, pellet)
	local mm, rifle = C.calibre(ammo)
	local entry = pellet and 0.55 + mm * 0.025 or 0.55 + mm * 0.045
	local exit
	if pellet then
		exit = entry * 1.45
	else
		exit = entry * 1.45 + max(0, damage - 25) / 34 * rifle
		exit = min(exit, 3.4)
	end
	return entry, exit
end

---------------------------------------------------------------------------------------------- where on the body
-- heights: the head, the heart, and the chest at about nipple height, all taken off the posed bones
function C.anchor(M, mats, what)
	local h = M.meta.heads
	local i
	if what == "head" then
		i = M.index.Head
		local t = M.meta.tails[i]
		return {mulp(mats[i], (h[i][1] + t[1]) / 2, (h[i][2] + t[2]) / 2, h[i][3] + (t[3] - h[i][3]) * 0.55)}
	end
	i = M.index.Chest
	local n = h[M.index.Neck]
	local up = what == "heart" and 0.42 or 0.27
	return {mulp(mats[i], h[i][1] + (what == "heart" and 0.9 or 0), h[i][2], h[i][3] + (n[3] - h[i][3]) * up)}
end
C.DEVIATION = {head = {0.8, 1.6}, heart = {0.4, 0.8}, body = {1.3, 3}}      -- sigma and most, game pixels
function C.lying(M, mats)
	local a, b = C.joint(M, mats, "Hips"), C.joint(M, mats, "Neck")
	return a[3] < 14 and abs(b[3] - a[3]) < 8
end

local function holeFrom(hit, r, code)
	return {x = hit.p[1], y = hit.p[2], z = hit.p[3], ax = hit.a[1], ay = hit.a[2], az = hit.a[3], r = r, code = code,
		region = hit.region, bone = hit.bone, tri = hit.tri, at = hit.w}
end
-- hits -> holes: every passage gets its way in; a way out if the bullet still has the force for it
local function punch(hits, ammo, damage, pellet, window)
	local entry, exit = C.sizes(ammo, damage, pellet)
	local holes, power, first = {}, pellet and damage * 2.2 or damage, nil
	for _, s in ipairs(C.passages(hits)) do
		if not window or window(s.entry) then
			first = first or s.entry
			holes[#holes + 1] = holeFrom(s.entry, entry, 1)
			local cost = COST[s.entry.region]
			if s.exit and power > cost then holes[#holes + 1] = holeFrom(s.exit, exit, 2) end
			power = power - cost
			if power <= 0 then break end
		end
	end
	return holes, first
end

-- A shot at a body on its feet (or on the way down). line = {x, y, dx, dy}: the bullet's own line over the floor, in
-- model space. kind = "head" | "heart" | "body". The height is chosen here; sideways is where the line really is,
-- unless at that height it would pass the body by: then it is moved in just far enough.
function C.shot(M, mats, line, kind, damage, ammo, pellet, rng, skip, window)
	local dx, dy = line.dx, line.dy
	local l = sqrt(dx * dx + dy * dy)
	if l < 1e-6 then return {} end
	dx, dy = dx / l, dy / l
	local a = C.anchor(M, mats, kind)
	local dev = C.DEVIATION[kind]
	local z = a[3] + max(-dev[2], min(dev[2], rng.normal(dev[1])))
	-- how far to the side of the aimed spot the line passes
	local nx, ny = -dy, dx
	local off = (line.x - a[1]) * nx + (line.y - a[2]) * ny
	if kind == "head" then off = max(-1.8, min(1.8, off)) elseif kind == "heart" then off = max(-4, min(4, off)) end
	local d = {dx, dy, rng.normal(0.015)}
	for try = 0, 4 do
		local side = off * (1 - try / 4)
		local o = {a[1] + nx * side - dx * 60, a[2] + ny * side - dy * 60, z - d[3] * 60}
		local holes, first = punch(C.cast(M, mats, o, d, skip), ammo, damage, pellet, window)
		-- a headshot goes into the head, not into a shoulder or a raised arm on the way
		if first and (kind ~= "head" or first.region == C.HEAD) then return holes, first end
		if first and try == 4 then return holes, first end
	end
	return {}
end

---------------------------------------------------------------------------------------------- bullets over a body down
-- the limbs as fat lines: {from, to, radius}; "+" = the far end of the bone
local LIMBS = {{"Hips", "Chest", 5}, {"Chest", "Neck", 6.5}, {"Head", "Head+", 3.2},
	{"UpperArm.L", "ForeArm.L", 2.4}, {"ForeArm.L", "Hand.L+", 1.8}, {"UpperArm.R", "ForeArm.R", 2.4}, {"ForeArm.R", "Hand.R+", 1.8},
	{"UpperLeg.L", "LowerLeg.L", 2.8}, {"LowerLeg.L", "Foot.L", 2.2}, {"UpperLeg.R", "LowerLeg.R", 2.8}, {"LowerLeg.R", "Foot.R", 2.2}}
-- the closest the two floor segments come: distance, how far along each
local function closest(px, py, qx, qy, ax, ay, bx, by)
	local ux, uy, vx, vy, wx, wy = qx - px, qy - py, bx - ax, by - ay, px - ax, py - ay
	local a, b, c, d, e = ux * ux + uy * uy, ux * vx + uy * vy, vx * vx + vy * vy, ux * wx + uy * wy, vx * wx + vy * wy
	local den = a * c - b * b
	local s = den > 1e-9 and max(0, min(1, (b * e - c * d) / den)) or 0
	local t = c > 1e-9 and (b * s + e) / c or 0
	if t < 0 then t, s = 0, a > 1e-9 and max(0, min(1, -d / a)) or 0
	elseif t > 1 then t, s = 1, a > 1e-9 and max(0, min(1, (b - d) / a)) or 0 end
	local ex, ey = wx + ux * s - vx * t, wy + uy * s - vy * t
	return sqrt(ex * ex + ey * ey), s, t
end
-- seg = {x0, y0, x1, y1}: the stretch a bullet really flew (the game ends it at walls), in model space.
-- Returns the limbs it passes over, in the order it meets them: {s = along the stretch, x, y, z, limb point}
function C.crossings(M, mats, seg, cut)
	local out = {}
	for _, L in ipairs(LIMBS) do
		local an, bn, r = L[1], L[2], L[3]
		local a = an:sub(-1) == "+" and C.joint(M, mats, an:sub(1, -2), true) or C.joint(M, mats, an)
		local b = bn:sub(-1) == "+" and C.joint(M, mats, bn:sub(1, -2), true) or C.joint(M, mats, bn)
		if not (cut and cut[M.index[an]]) then
			local d, s, t = closest(seg[1], seg[2], seg[3], seg[4], a[1], a[2], b[1], b[2])
			if d < r then
				out[#out + 1] = {s = s, d = d, r = r, x = seg[1] + (seg[3] - seg[1]) * s, y = seg[2] + (seg[4] - seg[2]) * s,
					z = a[3] + (b[3] - a[3]) * t, lx = a[1] + (b[1] - a[1]) * t, ly = a[2] + (b[2] - a[2]) * t}
			end
		end
	end
	table.sort(out, function(a, b) return a.s < b.s end)
	return out
end
-- a bullet coming down onto a body that lies: it goes in from above, at a slant along its way
local SLANT = 0.7
function C.strike(M, mats, seg, damage, ammo, pellet, rng, skip, cut)
	local dx, dy = seg[3] - seg[1], seg[4] - seg[2]
	local l = sqrt(dx * dx + dy * dy)
	if l < 1e-6 then return {} end
	dx, dy = dx / l, dy / l
	local list = C.crossings(M, mats, seg, cut)
	if not list[1] then return {} end
	local c = list[min(#list, 1 + floor(rng.next() * min(2, #list)))]
	local along = rng.range(-1.6, 1.6)
	local d = {norm3(dx, dy, -SLANT)}
	for try = 0, 2 do
		local k = try / 2
		local tx, ty = c.x + (c.lx - c.x) * k + dx * along * (1 - k), c.y + (c.ly - c.y) * k + dy * along * (1 - k)
		local o = {tx - d[1] * 30, ty - d[2] * 30, c.z - d[3] * 30}
		local holes, first = punch(C.cast(M, mats, o, d, skip), ammo, damage, pellet)
		if first then return holes, first end
	end
	return {}
end

---------------------------------------------------------------------------------------------- the push on a corpse
C.STEP = 1 / 120            -- ragdoll.lua's step
-- the speed (game pixels a second) one bullet gives the flesh it hits; a shot's pellets add up
function C.kick(damage, pellet) if pellet then return 9 + damage * 0.35 end return min(48, 8 + damage * 0.45) end
C.KICKMOST = 110            -- for all pellets that arrive together
-- rag = a ragdoll of ragdoll.lua. at = hit point, (dx, dy) = the bullet's way over the floor. drift = the furthest the
-- body may be pushed from `home` (so that it never leaves the spot the game has it at)
function C.impulse(rag, at, dx, dy, speed, home, drift)
	local l = sqrt(dx * dx + dy * dy)
	if l < 1e-6 or speed <= 0 then return end
	dx, dy = dx / l, dy / l
	local side = 1
	if home and rag.p.pelvis then
		local gone = sqrt((rag.p.pelvis[1] - home[1]) ^ 2 + (rag.p.pelvis[2] - home[2]) ^ 2)
		if gone > (drift or 20) then side = 0.15 end
	end
	for name, p in pairs(rag.p) do
		local near = exp(-((p[1] - at[1]) ^ 2 + (p[2] - at[2]) ^ 2 + (p[3] - at[3]) ^ 2) / 60)
		local v = speed * (0.12 + near) * side
		local up = speed * (0.1 + 0.9 * near)
		local was = rag.was[name]
		was[1], was[2], was[3] = was[1] - dx * v * C.STEP, was[2] - dy * v * C.STEP, was[3] - up * C.STEP
	end
	if rag.done then rag.time, rag.left = 0.5, 0 end
	rag.done = false
end

---------------------------------------------------------------------------------------------- the close shotgun
C.NEAR, C.MID = 70, 110     -- game pixels from the muzzle (the body is 53 high: 30 px is about a metre)
-- volley = {n = {per region}, sum = {per region: x, y, z, along the shot}, total = 0, done = {}} kept per shot
function C.volley() return {region = {}, total = 0, done = {}} end
-- add one pellet's first hit; returns what the shot now does: {kind = "crater"|"sever"|"head", ...} or nil
function C.pellet(volley, hit, dist)
	volley.total = volley.total + 1
	local g = volley.region[hit.region]
	if not g then g = {n = 0, x = 0, y = 0, z = 0, ax = 0, ay = 0, az = 0, bones = {}} volley.region[hit.region] = g end
	g.n = g.n + 1
	g.x, g.y, g.z = g.x + hit.p[1], g.y + hit.p[2], g.z + hit.p[3]
	g.ax, g.ay, g.az = g.ax + hit.a[1], g.ay + hit.a[2], g.az + hit.a[3]
	g.bones[hit.bone] = (g.bones[hit.bone] or 0) + 1
	g.hit = hit
	if dist > C.MID then return end
	local reg = hit.region
	if volley.done[reg] then return end
	local need = reg == C.TORSO and 4 or 3
	if g.n < need then return end
	local at = {x = g.x / g.n, y = g.y / g.n, z = g.z / g.n, region = reg, hit = g.hit}
	at.ax, at.ay, at.az = norm3(g.ax, g.ay, g.az)
	local bone, most = hit.bone, 0
	for b, n in pairs(g.bones) do if n > most then bone, most = b, n end end
	at.bone = bone
	volley.done[reg] = true
	if reg == C.TORSO or dist > C.NEAR then
		at.kind, at.r = "crater", dist > C.NEAR and 2.8 or (dist < 45 and 5 or 4)
	elseif reg == C.HEAD then at.kind = "head"
	else at.kind = "sever" end
	return at
end

---------------------------------------------------------------------------------------------- taking parts off
-- name -> the bone that is cut, how far along it, and the bones that leave with it
local CUTS = {}
for _, q in ipairs({"L", "R"}) do
	CUTS["arm." .. q] = {bone = "UpperArm." .. q, f = 0.3, chain = {"UpperArm." .. q, "ForeArm." .. q, "Hand." .. q}}
	CUTS["forearm." .. q] = {bone = "ForeArm." .. q, f = 0.25, chain = {"ForeArm." .. q, "Hand." .. q}}
	CUTS["leg." .. q] = {bone = "UpperLeg." .. q, f = 0.45, chain = {"UpperLeg." .. q, "LowerLeg." .. q, "Foot." .. q}}
	CUTS["shin." .. q] = {bone = "LowerLeg." .. q, f = 0.3, chain = {"LowerLeg." .. q, "Foot." .. q}}
	CUTS["foot." .. q] = {bone = "LowerLeg." .. q, f = 0.82, chain = {"LowerLeg." .. q, "Foot." .. q}}
end
CUTS.head = {bone = "Neck", f = 0.55, chain = {"Neck", "Head"}}
C.CUTS = CUTS
-- the cut that goes with a hit on this bone
function C.cutAt(M, bone)
	local n = M.meta.names[bone]
	local q = n:sub(-1)
	if n:match("^UpperArm") then return "arm." .. q elseif n:match("^ForeArm") or n:match("^Hand") then return "forearm." .. q
	elseif n:match("^UpperLeg") then return "leg." .. q elseif n:match("^LowerLeg") then return "shin." .. q
	elseif n:match("^Foot") then return "foot." .. q end
	return nil
end

-- what a body has lost: gone = triangle -> true, caps = the stumps' vertices (17 floats each), lost = bone -> true
function C.damage() return {gone = {}, caps = {}, capList = {}, lost = {}, out = {}, cuts = {}, breaks = {}, version = 0} end

local function addVert(list, M, p, n, bone, part)
	local t = {p[1], p[2], p[3], n[1], n[2], n[3], M.u, M.vv, bone - 1, 0, 0, 0, 1, 0, 0, 0, part}
	for i = 1, 17 do list[#list + 1] = t[i] end
end
-- the ragged end where something came off: c = a point on the cut, n = the way out of the body that stays
local function cap(M, out, bone, c, n, ring, rng, widest)
	local e1x, e1y, e1z = norm3(-n[2], n[1], 0)
	if abs(n[1]) + abs(n[2]) < 1e-3 then e1x, e1y, e1z = 1, 0, 0 end
	local e2x, e2y, e2z = n[2] * e1z - n[3] * e1y, n[3] * e1x - n[1] * e1z, n[1] * e1y - n[2] * e1x
	local S = 10
	local rad, sum, count = {}, 0, 0
	for _, p in ipairs(ring) do
		local x, y, z = p[1] - c[1], p[2] - c[2], p[3] - c[3]
		local u, w = x * e1x + y * e1y + z * e1z, x * e2x + y * e2y + z * e2z
		local s = floor((math.atan2(w, u) / (2 * pi) + 0.5) * S) % S
		local r = sqrt(u * u + w * w)
		rad[s] = max(rad[s] or 0, r)
		sum, count = sum + r, count + 1
	end
	local mean = count > 0 and min(widest or 3.6, sum / count) or 1.6
	local pts = {}
	for s = 0, S - 1 do
		local a = ((s + 0.5) / S - 0.5) * 2 * pi
		local r = min(rad[s] or mean, mean * 1.45)
		local jag = rng.range(-0.25, 0.9)
		pts[s] = {c[1] + (e1x * math.cos(a) + e2x * math.sin(a)) * r + n[1] * jag,
			c[2] + (e1y * math.cos(a) + e2y * math.sin(a)) * r + n[2] * jag,
			c[3] + (e1z * math.cos(a) + e2z * math.sin(a)) * r + n[3] * jag}
	end
	local mid = {c[1] + n[1] * 0.9, c[2] + n[2] * 0.9, c[3] + n[3] * 0.9}     -- the bone's end sticks out a little
	for s = 0, S - 1 do
		addVert(out, M, mid, n, bone, 101)
		addVert(out, M, pts[s], n, bone, 100)
		addVert(out, M, pts[(s + 1) % S], n, bone, 100)
	end
end

-- take the triangles of `bones` beyond the plane (c, n) off the body. near = bones whose vertices form the cut's rim.
-- Returns the triangles taken (those of earlier cuts are not taken twice) and the rim points
local function slice(M, D, whole, plane, c, n, keep)
	local v, taken, ring = M.v, {}, {}
	local function side(t)
		local x, y, z = 0, 0, 0
		for k = 0, 2 do
			local p = vert(M, t, k)
			x, y, z = x + v[p], y + v[p + 1], z + v[p + 2]
		end
		return (x / 3 - c[1]) * n[1] + (y / 3 - c[2]) * n[2] + (z / 3 - c[3]) * n[3]
	end
	local function take(t)
		if not D.gone[t] then D.gone[t] = true taken[#taken + 1] = t end
	end
	for b in pairs(whole) do for _, t in ipairs(M.bucket[b] or {}) do take(t) end end
	for b in pairs(plane) do
		for _, t in ipairs(M.bucket[b] or {}) do
			local s = side(t)
			if keep and not keep(b, t) then s = -100 end
			if abs(s) < 1.1 then
				for k = 0, 2 do
					local p = vert(M, t, k)
					ring[#ring + 1] = {v[p], v[p + 1], v[p + 2]}
				end
			end
			if s > 0 then take(t) end
		end
	end
	return taken, ring
end

-- what a cut is: bone and how far along it, the plane, what goes whole, what the plane slices
local function along(M, a, b, f)
	local p, q = M.meta.heads[M.index[a]], M.meta.heads[M.index[b]]
	return {p[1] + (q[1] - p[1]) * f, p[2] + (q[2] - p[2]) * f, p[3] + (q[3] - p[3]) * f}
end
local function plan(M, name, f)
	local h, I = M.meta.heads, M.index
	local q = name:sub(-1)
	if name == "waist" or name == "chest" then
		local waist = name == "waist"
		local whole = {"Neck", "Head", "Clavicle.L", "Clavicle.R", "UpperArm.L", "ForeArm.L", "Hand.L", "UpperArm.R", "ForeArm.R", "Hand.R"}
		if waist then table.insert(whole, 1, "Chest") end
		return {c = waist and along(M, "Spine", "Chest", 0.55) or along(M, "Chest", "Neck", 0.25), n = {0, 0, 1}, stays = waist and "Spine" or "Chest",
			plane = waist and {"Spine", "Hips", "Flap.L", "Flap.R"} or {"Chest", "Spine", "Flap.L", "Flap.R"}, whole = whole, widest = 7, torso = true}
	end
	if name:match("^shoulder") then
		local joint = h[I["UpperArm." .. q]]
		return {c = along(M, "Clavicle." .. q, "UpperArm." .. q, 0.45), n = {norm3(joint[1] > h[I.Chest][1] and 1 or -1, 0, 0.25)}, stays = "Chest",
			widest = 4.5, plane = {"Clavicle." .. q, "Chest", "UpperArm." .. q, "Flap." .. q}, whole = {"ForeArm." .. q, "Hand." .. q},
			chain = {"UpperArm." .. q, "ForeArm." .. q, "Hand." .. q},
			keep = function(b, t)          -- of the chest only what is round the shoulder
				if M.meta.names[b] ~= "Chest" then return true end
				local p = vert(M, t, 0)
				return (M.v[p] - joint[1]) ^ 2 + (M.v[p + 1] - joint[2]) ^ 2 + (M.v[p + 2] - joint[3]) ^ 2 < 42
			end}
	end
	local cut = CUTS[name]
	if not cut then return nil end
	local bone = I[cut.bone]
	local a = h[bone]
	local t = cut.chain[2] and h[I[cut.chain[2]]] or M.meta.tails[bone]
	local at = f and max(0.12, min(0.9, f)) or cut.f
	local whole = {}
	for i = 2, #cut.chain do whole[#whole + 1] = cut.chain[i] end
	return {c = {a[1] + (t[1] - a[1]) * at, a[2] + (t[2] - a[2]) * at, a[3] + (t[3] - a[3]) * at}, n = {norm3(t[1] - a[1], t[2] - a[2], t[3] - a[3])},
		stays = cut.bone, plane = {cut.bone}, whole = whole, chain = cut.chain}
end

-- the half above a torso cut: a small ragdoll of its own
local function torso(M, pl)
	local h, I = M.meta.heads, M.index
	local pts, at = {}, {}
	local function add(key, bone, p) pts[#pts + 1] = {bone = I[bone], p = p, r = 3} at[key] = #pts end
	add("cut", pl.stays, pl.c)
	add("chest", "Chest", along(M, "Chest", "Neck", pl.stays == "Spine" and 0.1 or 0.6))
	add("neck", "Neck", h[I.Neck])
	add("top", "Head", M.meta.tails[I.Head])
	for _, q in ipairs({"L", "R"}) do
		add("sh" .. q, "UpperArm." .. q, h[I["UpperArm." .. q]])
		add("el" .. q, "ForeArm." .. q, h[I["ForeArm." .. q]])
		add("wr" .. q, "Hand." .. q, h[I["Hand." .. q]])
		pts[at["el" .. q]].r, pts[at["wr" .. q]].r = 1.6, 1.4
	end
	local sticks = {}
	for _, s in ipairs({{"cut", "chest"}, {"chest", "neck"}, {"neck", "top"}, {"chest", "top"}, {"chest", "shL"}, {"chest", "shR"}, {"shL", "shR"},
		{"neck", "shL"}, {"neck", "shR"}, {"cut", "shL"}, {"cut", "shR"}, {"cut", "neck"}, {"shL", "elL"}, {"elL", "wrL"}, {"shR", "elR"}, {"elR", "wrR"}}) do
		sticks[#sticks + 1] = {at[s[1]], at[s[2]]}
	end
	local bones, follow = {}, {}
	local function bone(n, a, b, s1, s2) if I[n] then bones[I[n]] = {at[a], at[b], s1 and at[s1], s2 and at[s2]} end end
	bone("Chest", "cut", "neck", "shR", "shL")
	bone("Neck", "neck", "top") bone("Head", "neck", "top")
	for _, q in ipairs({"L", "R"}) do
		bone("UpperArm." .. q, "sh" .. q, "el" .. q) bone("ForeArm." .. q, "el" .. q, "wr" .. q)
		follow[I["Hand." .. q]] = I["ForeArm." .. q]
		follow[I["Clavicle." .. q]] = I.Chest
	end
	follow[I.Spine], follow[I.Hips] = I.Chest, I.Chest
	for _, n in ipairs({"Flap.L", "Flap.R"}) do if I[n] then follow[I[n]] = I.Chest end end
	return pts, sticks, bones, follow, I.Chest
end

local function joinCaps(D)
	local caps = {}
	for _, c in ipairs(D.capList) do
		if not D.out[c.bone] then for i = 1, #c.verts do caps[#caps + 1] = c.verts[i] end end
	end
	D.caps = caps
end
-- cut `name` off ("arm.L" .. "foot.R", "head", "shoulder.L", "waist", "chest"); f = where along the limb (default: its
-- usual place). Returns the severed piece (nil if it is already gone)
function C.sever(M, D, name, rng, f)
	local pl = plan(M, name, f)
	if not pl then return nil end
	local I = M.index
	local first = I[pl.chain and pl.chain[1] or pl.whole[1]]
	if D.lost[first] then return nil end
	local whole, lost = {}, {}
	for _, n in ipairs(pl.whole) do
		local b = I[n]
		if b then whole[b] = true lost[#lost + 1] = b end
	end
	if pl.chain and not whole[first] then lost[#lost + 1] = first end
	local plane = {}
	for _, n in ipairs(pl.plane) do if I[n] and not D.lost[I[n]] then plane[I[n]] = true end end
	local tris, ring = slice(M, D, whole, plane, pl.c, pl.n, pl.keep)
	if not tris[1] then return nil end
	local already = {}
	for b in pairs(D.out) do already[b] = true end
	for _, b in ipairs(lost) do D.lost[b] = true end
	for b in pairs(whole) do D.out[b] = true end
	local stays = I[pl.stays]
	local own = {}
	for i = #D.capList, 1, -1 do                        -- older stumps on what leaves go with it
		local c = D.capList[i]
		if whole[c.bone] then
			for k = 1, #c.verts do own[#own + 1] = c.verts[k] end
			table.remove(D.capList, i)
		end
	end
	local verts = {}
	cap(M, verts, stays, pl.c, pl.n, ring, rng, pl.widest)
	D.capList[#D.capList + 1] = {bone = stays, verts = verts}
	joinCaps(D)
	cap(M, own, pl.torso and I.Chest or I[pl.chain[1]], pl.c, {-pl.n[1], -pl.n[2], -pl.n[3]}, ring, rng, pl.widest)
	for i = #D.breaks, 1, -1 do if D.lost[D.breaks[i].bone] then table.remove(D.breaks, i) end end
	D.version = D.version + 1
	D.cuts[#D.cuts + 1] = {name = name, c = pl.c, n = pl.n, bone = stays}
	local piece = {name = name, tris = tris, cap = own, stump = {c = pl.c, n = pl.n, bone = stays}}
	if pl.torso then
		piece.pts, piece.sticks, piece.bones, piece.follow, piece.main = torso(M, pl)
	else
		local chain = {}
		for i, n in ipairs(pl.chain) do
			if already[I[n]] then break end          -- that far went earlier
			chain[i] = I[n]
		end
		local joints = {pl.c}
		for i = 2, #chain do joints[#joints + 1] = M.meta.heads[chain[i]] end
		joints[#joints + 1] = M.meta.tails[chain[#chain]]
		piece.pts, piece.sticks, piece.bones, piece.follow, piece.main = {}, {}, {}, {}, chain[1]
		for i, j in ipairs(joints) do piece.pts[i] = {bone = chain[min(i, #chain)], p = j, r = 1.4} end
		for i = 1, #joints - 1 do piece.sticks[i] = {i, i + 1} end
		for i, b in ipairs(chain) do piece.bones[b] = {i, i + 1} end
	end
	return piece
end

---------------------------------------------------------------------------------------------- where a hit would cut
-- the limb a hit is on and how far along it (p = the hit at rest); "shoulder" for a hit round a shoulder joint
function C.where(M, bone, p)
	local n = M.meta.names[bone]
	local q = n:sub(-1)
	local h, I = M.meta.heads, M.index
	if M.region[bone] == C.TORSO then
		for _, s in ipairs({"L", "R"}) do
			local j = h[I["UpperArm." .. s]]
			if (p[1] - j[1]) ^ 2 + (p[3] - j[3]) ^ 2 < 14 then return "shoulder." .. s end
		end
		return nil
	end
	if n == "Neck" or n == "Head" then return nil end
	local function f(a, b)
		local u, v = h[I[a]], b and h[I[b]] or M.meta.tails[I[a]]
		local dx, dy, dz = v[1] - u[1], v[2] - u[2], v[3] - u[3]
		return max(0, min(1, ((p[1] - u[1]) * dx + (p[2] - u[2]) * dy + (p[3] - u[3]) * dz) / (dx * dx + dy * dy + dz * dz)))
	end
	if n:match("^UpperArm") then
		local t = f("UpperArm." .. q, "ForeArm." .. q)
		if t < 0.18 then return "shoulder." .. q end
		return "arm." .. q, t
	elseif n:match("^ForeArm") then return "forearm." .. q, f("ForeArm." .. q, "Hand." .. q)
	elseif n:match("^Hand") then return "forearm." .. q, 0.85
	elseif n:match("^UpperLeg") then return "leg." .. q, f("UpperLeg." .. q, "LowerLeg." .. q)
	elseif n:match("^LowerLeg") then return "shin." .. q, f("LowerLeg." .. q, "Foot." .. q)
	elseif n:match("^Foot") then return "foot." .. q end
end

---------------------------------------------------------------------------------------------- broken bones
C.BEND = {arm = {0.95, 2.2}, leg = {0.7, 1.7}}      -- least and most the break folds, radians
-- break limb `name` at f: it stays on and dangles from there. slots = the spare bone numbers the drawing has
function C.breakBone(M, D, name, f, slots, rng)
	local cut = CUTS[name]
	if not cut or name == "head" then return nil end
	local bone = M.index[cut.bone]
	if D.lost[bone] or #D.breaks >= #slots then return nil end
	local used = {}
	for _, b in ipairs(D.breaks) do
		if b.limb == name then return nil end
		used[b.slot] = true
	end
	local pl = plan(M, name, max(0.25, min(0.75, f or 0.5)))
	local children = {}
	for i = 2, #cut.chain do children[#children + 1] = M.index[cut.chain[i]] end
	local tip = M.meta.tails[M.index[cut.chain[#cut.chain]]]
	local slot
	for _, s in ipairs(slots) do if not used[s] then slot = s break end end
	local brk = {limb = name, bone = bone, c = pl.c, n = pl.n, children = children, slot = slot, side = rng.next() < 0.5 and -1 or 1,
		len = max(4, len3(tip[1] - pl.c[1], tip[2] - pl.c[2], tip[3] - pl.c[3])), range = C.BEND[name:match("arm") and "arm" or "leg"],
		time = 0, left = 0, kick = {0, 0, 0}}
	D.breaks[#D.breaks + 1] = brk
	D.version = D.version + 1
	return brk
end
-- a knock on the loose end (game pixels a second, in the coordinates of the matrices)
function C.shake(brk, vx, vy, vz) brk.kick = {vx, vy, vz} brk.time = 0 end
-- bend the posed matrices `out` at the break; dt moves the loose end on. Also fills the spare bone
function C.bend(brk, out, dt)
	local m = out[brk.bone]
	local c = {mulp(m, brk.c[1], brk.c[2], brk.c[3])}
	local nx, ny, nz = norm3(muld(m, brk.n[1], brk.n[2], brk.n[3]))
	local sx, sy, sz = norm3(-ny * brk.side, nx * brk.side, 0.05)           -- which way it folds when it has no say
	local L = brk.len
	if not brk.p then
		local lo = brk.range[1]
		brk.p = {c[1] + (nx * math.cos(lo) + sx * math.sin(lo)) * L, c[2] + (ny * math.cos(lo) + sy * math.sin(lo)) * L, c[3] + nz * L}
		brk.was = {brk.p[1], brk.p[2], brk.p[3]}
	end
	brk.left = brk.left + min(dt or 0, 0.05)
	local p, w = brk.p, brk.was
	local function hold()
		local x, y, z = norm3(p[1] - c[1], p[2] - c[2], p[3] - c[3])
		local cs = max(-1, min(1, x * nx + y * ny + z * nz))
		local angle = math.acos(cs)
		local want = max(brk.range[1], min(brk.range[2], angle))
		if want ~= angle then
			local ux, uy, uz = x - nx * cs, y - ny * cs, z - nz * cs
			if len3(ux, uy, uz) < 0.05 then ux, uy, uz = sx, sy, sz end
			ux, uy, uz = norm3(ux, uy, uz)
			x, y, z = nx * math.cos(want) + ux * math.sin(want), ny * math.cos(want) + uy * math.sin(want), nz * math.cos(want) + uz * math.sin(want)
		end
		p[1], p[2], p[3] = c[1] + x * L, c[2] + y * L, max(1.4, c[3] + z * L)
	end
	while brk.left >= C.STEP do
		brk.left = brk.left - C.STEP
		brk.time = brk.time + C.STEP
		local k = brk.kick
		local vx, vy, vz = (p[1] - w[1]) * 0.975 + k[1] * C.STEP, (p[2] - w[2]) * 0.975 + k[2] * C.STEP, (p[3] - w[3]) * 0.975 + k[3] * C.STEP
		brk.kick = {0, 0, 0}
		w[1], w[2], w[3] = p[1], p[2], p[3]
		p[1], p[2], p[3] = p[1] + vx, p[2] + vy, p[3] + vz - 550 * C.STEP * C.STEP
		if p[3] <= 1.45 then w[1], w[2] = w[1] + (p[1] - w[1]) * 0.12, w[2] + (p[2] - w[2]) * 0.12 end
		hold()
	end
	hold()
	local r = arc(nx, ny, nz, p[1] - c[1], p[2] - c[2], p[3] - c[3])
	local function turned(a)
		local o = {0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1}
		for row = 0, 2 do
			for col = 0, 3 do o[row * 4 + col + 1] = r[row * 3 + 1] * a[col + 1] + r[row * 3 + 2] * a[4 + col + 1] + r[row * 3 + 3] * a[8 + col + 1] end
			o[row * 4 + 4] = o[row * 4 + 4] + c[row + 1] - (r[row * 3 + 1] * c[1] + r[row * 3 + 2] * c[2] + r[row * 3 + 3] * c[3])
		end
		return o
	end
	out[brk.slot] = turned(out[brk.bone])
	for _, b in ipairs(brk.children) do out[b] = turned(out[b]) end
end
-- in a buffer of `count` vertices (17 floats each): those past a break move on to the spare bone
function C.rebind(D, f, count)
	for _, brk in ipairs(D.breaks) do
		local from, to = brk.bone - 1, brk.slot - 1
		for i = 0, count - 1 do
			local o = i * 17
			if (f[o] - brk.c[1]) * brk.n[1] + (f[o + 1] - brk.c[2]) * brk.n[2] + (f[o + 2] - brk.c[3]) * brk.n[3] > 0 then
				for j = 0, 3 do
					if f[o + 12 + j] > 0 and f[o + 8 + j] == from then f[o + 8 + j] = to end
				end
			end
		end
	end
end

---------------------------------------------------------------------------------------------- not every time
local BIG = {["7.62x51MM"] = true, ["50AE"] = true}
-- one bullet (not a pellet) on a dead body: nil, or {act = "sever"|"break", name, f}. count = hits so far per limb
function C.judge(M, hit, ammo, damage, dist, count, rng)
	local name, f = C.where(M, hit.bone, hit.p)
	if not name then return nil end
	local rifle = (select(2, C.calibre(ammo))) > 1 or damage >= 60
	count[name] = (count[name] or 0) + 1
	local n = count[name]
	if name:match("^shoulder") then
		if (BIG[ammo] and dist < 110 and rng.next() < 0.14) or (rifle and n >= 5) then return {act = "sever", name = name} end
		return nil
	end
	if (rifle and n >= 4) or (BIG[ammo] and dist < 140 and rng.next() < 0.15) then return {act = "sever", name = name, f = f} end
	if (rifle and rng.next() < (BIG[ammo] and 0.55 or 0.3)) or (not rifle and n >= 5 and rng.next() < 0.5) then return {act = "break", name = name, f = f} end
end
-- the pellets of one shot, one by one: nil, or {act = "sever"|"break"|"split", name, f}. Rolled once per limb and shot
function C.judgePellet(M, volley, hit, dist, rng)
	if dist > C.MID then return nil end
	local name, f = C.where(M, hit.bone, hit.p)
	volley.count = volley.count or {}
	if M.region[hit.bone] == C.TORSO then
		volley.torso = (volley.torso or 0) + 1
		if volley.torso == 6 and dist < 34 and rng.next() < 0.55 then
			return {act = "split", name = hit.p[3] > M.meta.heads[M.index.Chest][3] + 2 and "chest" or "waist"}
		end
	end
	if not name then return nil end
	local n = (volley.count[name] or 0) + 1
	volley.count[name] = n
	if name:match("^shoulder") then
		if n == 3 and dist < 55 and rng.next() < 0.65 then return {act = "sever", name = name} end
		return nil
	end
	if n == 3 and dist <= C.NEAR then
		if rng.next() < (dist < 45 and 0.8 or 0.45) then return {act = "sever", name = name, f = f} end
		return {act = "break", name = name, f = f}
	end
	if n == 2 and dist > C.NEAR and rng.next() < 0.6 then return {act = "break", name = name, f = f} end
end
-- what a blast does besides taking parts off: tear him in two, break what stays on
function C.blastMore(kind, d, rng)
	local split
	if kind == "grenade" and ((d < 28 and rng.next() < 0.45) or (d >= 28 and d < 45 and rng.next() < 0.15)) then split = rng.next() < 0.6 and "waist" or "chest" end
	if kind == "mine" and d < 22 and rng.next() < 0.5 then split = "waist" end
	local breaks = {}
	if d < 120 then
		local names = kind == "mine" and {"shin.L", "shin.R", "leg.L", "leg.R"} or {"forearm.L", "forearm.R", "arm.L", "arm.R", "shin.L", "shin.R", "leg.L", "leg.R"}
		for _ = 1, 2 do
			if rng.next() < 0.45 then breaks[#breaks + 1] = names[1 + floor(rng.next() * #names) % #names] end
		end
	end
	return split, breaks
end

-- part of the head blown away: everything of the head beyond a plane facing the way the shot left it
function C.headChunk(M, D, hit, rng)
	local bone = M.index.Head
	if D.lost[bone] or D.chunk then return nil end
	D.chunk = true
	local h, t = M.meta.heads[bone], M.meta.tails[bone]
	local mid = {(h[1] + t[1]) / 2, (h[2] + t[2]) / 2, h[3] + (t[3] - h[3]) * 0.55}
	local n = {norm3(hit.ax or hit.a[1], hit.ay or hit.a[2], 0.9)}           -- out and up
	local c = {mid[1] + n[1] * 0.3, mid[2] + n[2] * 0.3, mid[3] + n[3] * 0.3}
	local _, ring = slice(M, D, {}, {[bone] = true}, c, n)
	local verts = {}
	cap(M, verts, bone, c, n, ring, rng)
	D.capList[#D.capList + 1] = {bone = bone, verts = verts}
	joinCaps(D)
	D.version = D.version + 1
	return {c = c, n = n, bone = bone}
end

---------------------------------------------------------------------------------------------- the severed piece
-- the piece leaves the body: mats = the pose at that moment, (vx, vy, vz) = the throw
function C.launch(piece, mats, vx, vy, vz, rng)
	local p, w = {}, {}
	local nj = #piece.pts
	local spin = nj > 6 and 0.25 or 0.7
	for i, j in ipairs(piece.pts) do
		p[i] = {mulp(mats[j.bone], j.p[1], j.p[2], j.p[3])}
		local k = (i - 1) / max(1, nj - 1) - 0.5                   -- the two ends go their own way: it tumbles
		local sx, sy, sz = vx + rng.range(-25, 25) * abs(k) * 2 - vy * k * spin, vy + rng.range(-25, 25) * abs(k) * 2 + vx * k * spin, vz + rng.range(-30, 30) * k
		w[i] = {p[i][1] - sx * C.STEP, p[i][2] - sy * C.STEP, p[i][3] - sz * C.STEP}
	end
	piece.p, piece.was, piece.start = p, w, {}
	for i = 1, nj do piece.start[i] = {p[i][1], p[i][2], p[i][3]} end
	piece.home = {p[1][1], p[1][2]}
	piece.len = {}
	for i, s in ipairs(piece.sticks) do local a, b = p[s[1]], p[s[2]] piece.len[i] = len3(b[1] - a[1], b[2] - a[2], b[3] - a[3]) end
	piece.pose = {}
	for i = 1, #mats do local m = {} for k = 1, 16 do m[k] = mats[i][k] end piece.pose[i] = m end
	piece.time, piece.left, piece.done = 0, 0, false
end
local function pieceStep(P, reach)
	local p, w = P.p, P.was
	for i = 1, #p do
		local a, b = p[i], w[i]
		local vx, vy, vz = (a[1] - b[1]) * 0.997, (a[2] - b[2]) * 0.997, (a[3] - b[3]) * 0.997
		b[1], b[2], b[3] = a[1], a[2], a[3]
		a[1], a[2], a[3] = a[1] + vx, a[2] + vy, a[3] + vz - 550 * C.STEP * C.STEP
	end
	for _ = 1, 4 do
		for i, s in ipairs(P.sticks) do
			local a, b = p[s[1]], p[s[2]]
			local dx, dy, dz = b[1] - a[1], b[2] - a[2], b[3] - a[3]
			local d = len3(dx, dy, dz)
			if d > 1e-6 then
				local k = (d - P.len[i]) / d / 2
				a[1], a[2], a[3] = a[1] + dx * k, a[2] + dy * k, a[3] + dz * k
				b[1], b[2], b[3] = b[1] - dx * k, b[2] - dy * k, b[3] - dz * k
			end
		end
		for i = 1, #p do if p[i][3] < P.pts[i].r then p[i][3] = P.pts[i].r end end
	end
	local fastest = 0
	for i = 1, #p do
		local a, b = p[i], w[i]
		if a[3] <= P.pts[i].r + 0.01 then b[1], b[2] = b[1] + (a[1] - b[1]) * 0.07, b[2] + (a[2] - b[2]) * 0.07 end
		local dx, dy = a[1] - P.home[1], a[2] - P.home[2]
		local d = sqrt(dx * dx + dy * dy)
		if d > reach then                        -- a wall, or as far as it may go: it stops there
			a[1], a[2] = P.home[1] + dx / d * reach, P.home[2] + dy / d * reach
			b[1], b[2] = a[1], a[2]
		end
		fastest = max(fastest, (a[1] - b[1]) ^ 2 + (a[2] - b[2]) ^ 2 + (a[3] - b[3]) ^ 2)
	end
	P.time = P.time + C.STEP
	if P.time > 3 or (P.time > 0.5 and fastest < 0.002) then P.done = true end
end
function C.fly(piece, dt)
	piece.left = piece.left + min(dt, 0.05)
	while piece.left >= C.STEP and not piece.done do
		pieceStep(piece, piece.reach or 90)
		piece.left = piece.left - C.STEP
	end
end
local function frame(ux, uy, uz, sx, sy, sz)      -- three unit axes from a long and a side direction
	ux, uy, uz = norm3(ux, uy, uz)
	local k = sx * ux + sy * uy + sz * uz
	sx, sy, sz = norm3(sx - ux * k, sy - uy * k, sz - uz * k)
	return {ux, uy, uz, sx, sy, sz, uy * sz - uz * sy, uz * sx - ux * sz, ux * sy - uy * sx}
end
-- matrices for drawing the piece, and the middle of it on the floor
function C.pieceMatrices(piece, bones)
	local out, own = {}, {}
	local function place(bone, spec)
		local a, b, s, t = piece.p[spec[1]], piece.p[spec[2]], piece.start[spec[1]], piece.start[spec[2]]
		local r
		if spec[3] then
			local function f(P)
				local a, b, l, rr = P[spec[1]], P[spec[2]], P[spec[3]], P[spec[4]]
				return frame(b[1] - a[1], b[2] - a[2], b[3] - a[3], rr[1] - l[1], rr[2] - l[2], rr[3] - l[3])
			end
			local F, G = f(piece.p), f(piece.start)
			r = {}
			for row = 0, 2 do
				for col = 0, 2 do r[row * 3 + col + 1] = F[row + 1] * G[col + 1] + F[3 + row + 1] * G[3 + col + 1] + F[6 + row + 1] * G[6 + col + 1] end
			end
		else
			r = arc(t[1] - s[1], t[2] - s[2], t[3] - s[3], b[1] - a[1], b[2] - a[2], b[3] - a[3])
		end
		local m = piece.pose[bone]
		local o = {0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1}
		for row = 0, 2 do
			for c = 0, 3 do o[row * 4 + c + 1] = r[row * 3 + 1] * m[c + 1] + r[row * 3 + 2] * m[4 + c + 1] + r[row * 3 + 3] * m[8 + c + 1] end
			o[row * 4 + 4] = o[row * 4 + 4] + a[row + 1] - (r[row * 3 + 1] * s[1] + r[row * 3 + 2] * s[2] + r[row * 3 + 3] * s[3])
		end
		return o
	end
	for bone, spec in pairs(piece.bones) do own[bone] = place(bone, spec) end
	-- a bone that only rides along moves with the one it follows
	for bone, to in pairs(piece.follow) do
		local spec = piece.bones[to]
		if spec then own[bone] = place(bone, spec) end
	end
	local first = own[piece.main]
	for b = 1, bones do
		local m = own[b]
		if not m then m = {} for i = 1, 16 do m[i] = first[i] end end
		out[b] = m
	end
	local x0, x1, y0, y1 = 1e9, -1e9, 1e9, -1e9
	for _, p in ipairs(piece.p) do x0, x1, y0, y1 = min(x0, p[1]), max(x1, p[1]), min(y0, p[2]), max(y1, p[2]) end
	return out, floor((x0 + x1) / 2 + 0.5), floor((y0 + y1) / 2 + 0.5)
end

---------------------------------------------------------------------------------------------- explosions
-- kind = "mine" (on the floor: feet and legs) or "grenade"; d = game pixels from it. Returns the cuts and the number
-- of fragment holes
function C.blast(kind, d, rng)
	local function q() return rng.next() < 0.5 and "L" or "R" end
	local cuts = {}
	if kind == "mine" then
		if d < 30 then cuts = {"leg.L", "leg.R"}
		elseif d < 60 then cuts = {"shin.L", "shin.R"}
		elseif d < 100 then cuts = {(rng.next() < 0.5 and "foot." or "shin.") .. q()} end
		return cuts, d < 200 and floor(rng.range(3, 7) * (1 - d / 260)) + 1 or 0, "legs"
	end
	if d < 40 then
		local a = q()
		cuts = {"leg." .. a, "arm." .. (rng.next() < 0.6 and a or q())}
		if rng.next() < 0.5 then cuts[#cuts + 1] = "shin." .. (a == "L" and "R" or "L") end
		if rng.next() < 0.3 then cuts[#cuts + 1] = "head" end
	elseif d < 85 then
		local pick = rng.next()
		cuts = {(pick < 0.35 and "shin." or pick < 0.6 and "leg." or pick < 0.85 and "forearm." or "arm.") .. q()}
	end
	return cuts, d < 200 and floor(rng.range(5, 11) * (1 - d / 260)) + 1 or 0, "any"
end
-- one fragment: a small ragged hole from the side the blast is on
function C.fragment(M, mats, from, where, rng, skip)
	local names = where == "legs" and {"UpperLeg.L", "LowerLeg.L", "UpperLeg.R", "LowerLeg.R", "Foot.L", "Foot.R"}
		or {"Chest", "Spine", "Hips", "UpperLeg.L", "UpperLeg.R", "UpperArm.L", "UpperArm.R", "Head", "Chest", "Spine", "LowerLeg.L", "LowerLeg.R"}
	local b = M.index[names[1 + floor(rng.next() * #names) % #names]]
	if not M.box[b] then return nil end
	local box = M.box[b]
	local x, y, z = mulp(mats[b], rng.range(box[1], box[4]) * 0.8 + (box[1] + box[4]) * 0.1,
		(box[2] + box[5]) / 2, rng.range(box[3], box[6]))
	local d = {norm3(x - from[1], y - from[2], z - from[3])}
	local hits = C.cast(M, mats, {x - d[1] * 30, y - d[2] * 30, z - d[3] * 30}, d, skip)
	if not hits[1] then return nil end
	return holeFrom(hits[1], rng.range(0.6, 1.3), 1)
end

---------------------------------------------------------------------------------------------- the holes of a body
-- kept short: at most MAXHOLES; the smallest, oldest go first
function C.addHole(holes, h)
	for _, o in ipairs(holes) do           -- on top of one that is there: it grows a little instead
		if o.region == h.region and o.code == h.code and len3(o.x - h.x, o.y - h.y, o.z - h.z) < 0.6 then
			o.r = min(5.5, max(o.r, h.r) + 0.12)
			return
		end
	end
	if #holes >= C.MAXHOLES then
		local worst, size = 1, 1e9
		for i, o in ipairs(holes) do if o.r < size - 0.01 then worst, size = i, o.r end end
		table.remove(holes, worst)
	end
	holes[#holes + 1] = h
end
C.STAIN = 2.3               -- how far the soak reaches, in hole radii
-- the triangles any hole can touch
function C.patch(M, holes, skip)
	local v, out, seen = M.v, {}, {}
	for _, h in ipairs(holes) do
		local reach = h.r * C.STAIN * 1.5 + 1
		local reach2 = reach * reach
		for b, list in pairs(M.bucket) do
			local box = M.box[b]
			if M.region[b] == h.region and h.x > box[1] - reach and h.x < box[4] + reach and h.y > box[2] - reach and h.y < box[5] + reach
				and h.z > box[3] - reach and h.z < box[6] + reach then
				for _, t in ipairs(list) do
					if not seen[t] and not (skip and skip[t]) then
						local p = vert(M, t, 0)
						if (v[p] - h.x) ^ 2 + (v[p + 1] - h.y) ^ 2 + (v[p + 2] - h.z) ^ 2 < reach2 then
							seen[t] = true
							out[#out + 1] = t
						end
					end
				end
			end
		end
	end
	return out
end

-- what the wound pixel shader works out, the same arithmetic (for the offline previews and tests): which of
-- 0 none, 1 soaked, 2 torn flesh, 3 the hole, 4 bone, the point (x, y, z) of the model at rest shows
local function hash(x, y, z)
	local s = math.sin(x * 12.9898 + y * 78.233 + z * 37.719) * 43758.5453
	return s - floor(s)
end
function C.code(holes, x, y, z, region)
	local n = hash(floor(x * 1.6), floor(y * 1.6), floor(z * 1.6))
	local n2 = hash(floor(x * 0.8) + 7, floor(y * 0.8) + 7, floor(z * 0.8) + 7)
	local best = 0
	for i = 1, #holes do
		local h = holes[i]
		if h.region == region then
			local rx, ry, rz = x - h.x, y - h.y, z - h.z
			local along = rx * h.ax + ry * h.ay + rz * h.az
			if abs(along) < max(2.2, h.r * 1.2) then
				local px, py, pz = rx - h.ax * along, ry - h.ay * along, rz - h.az * along
				local d = sqrt(px * px + py * py + pz * pz)
				local rag = d + (n - 0.5) * min(1.2, h.r * 0.5)
				local code = 0
				if h.code == 2 and h.r > 1.5 and rag < h.r * 0.55 and n > 0.86 then code = 4
				elseif rag < h.r then code = 3
				elseif rag < h.r * 1.35 + 0.35 then code = 2
				else
					local drip = sqrt(px * px + py * py + (pz < 0 and pz * 0.55 or pz) ^ 2)
					if drip < h.r * C.STAIN * (0.45 + 0.9 * n2) then code = 1 end
				end
				if code > best then best = code end
			end
		end
	end
	return best
end
-- a stump cap (part 100 flesh, 101 bone at the middle)
function C.capCode(part, x, y, z)
	if part > 100.62 then return 4 end
	return hash(floor(x * 1.6), floor(y * 1.6), floor(z * 1.6)) > 0.5 and 3 or 2
end

-- the colours, off the game's own blood sprites (bs_effects death_1_blood, bs_objects blood_puddle); bone is assumed
C.COLOURS = {soak = {{46, 5, 5}, {66, 9, 9}, {88, 0, 28}}, flesh = {139, 0, 0}, hole = {34, 4, 8}, bone = {196, 170, 150}}

return C
