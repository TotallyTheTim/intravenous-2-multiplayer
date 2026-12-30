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
C.rest = function() end                    -- called often while a model is prepared: wounds.lua lets the frame go on there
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
	M.bucket, M.box, M.flat = {}, {}, {}
	local v, idx = M.v, M.idx
	local nb = #meta.names
	for t = 0, M.nt - 1 do
		if t % 256 == 0 then C.rest() end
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
-- the triangles of one bone as a flat list, corner and two edges: a shell tests thousands of them in one frame
local function flat(M, b)
	local list = M.bucket[b]
	local f, v = ffi.new("double[?]", #list * 9), M.v
	for i = 1, #list do
		local p0, p1, p2 = vert(M, list[i], 0), vert(M, list[i], 1), vert(M, list[i], 2)
		for a = 0, 2 do
			local at = (i - 1) * 9 + a
			f[at], f[at + 3], f[at + 6] = v[p0 + a], v[p1 + a] - v[p0 + a], v[p2 + a] - v[p0 + a]
		end
	end
	M.flat[b] = f
	return f
end
-- every place the line o + t d crosses the skinned body, nearest first. skip = triangles that are gone
function C.cast(M, mats, o, d, skip)
	local hits = {}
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
				local f = M.flat[b] or flat(M, b)
				for i = 0, #list - 1 do
					local n = i * 9
					local e1x, e1y, e1z, e2x, e2y, e2z = f[n + 3], f[n + 4], f[n + 5], f[n + 6], f[n + 7], f[n + 8]
					local px, py, pz = dy * e2z - dz * e2y, dz * e2x - dx * e2z, dx * e2y - dy * e2x
					local det = e1x * px + e1y * py + e1z * pz
					if det > 1e-9 or det < -1e-9 then
						local k = 1 / det
						local tx, ty, tz = ox - f[n], oy - f[n + 1], oz - f[n + 2]
						local u = (tx * px + ty * py + tz * pz) * k
						if u >= -1e-4 and u <= 1.0001 then
							local qx, qy, qz = ty * e1z - tz * e1y, tz * e1x - tx * e1z, tx * e1y - ty * e1x
							local w = (dx * qx + dy * qy + dz * qz) * k
							if w >= -1e-4 and u + w <= 1.0001 then
								local tri = list[i + 1]
								if not (skip and skip[tri]) then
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
	local out, done = {}, {}                             -- done: per part, an upper arm lies against the chest
	for i = 1, #hits do
		local a = hits[i]
		if a.t > (done[a.region] or -1e9) + 0.3 then
			local last = a
			for j = i + 1, #hits do
				local b = hits[j]
				if b.t - a.t > THICK[a.region] then break end
				if b.region == a.region then last = b end
			end
			out[#out + 1] = {entry = a, exit = last ~= a and last.t - a.t > 0.8 and last or nil}
			done[a.region] = last.t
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
-- radii in game pixels of the hole where it goes in and where it comes out (nil: it stays inside). A goon is about
-- 16 pixels wide: a pistol makes a dot, a rifle clearly more and tears a much bigger way out
local SIZE = {["22LR"] = {0.55}, ["4.6x30MM"] = {0.6, 0.8}, ["5.7x28MM"] = {0.6, 0.8}, ["9x19MM"] = {0.68, 0.9}, ["9x19MMSS"] = {0.68, 0.9},
	["40SW"] = {0.72, 1}, ["10MMAUTO"] = {0.72, 1}, ["45ACP"] = {0.8, 1.1}, ["44MAGNUM"] = {0.95, 1.45}, ["50AE"] = {1, 1.6},
	["5.45x39MM"] = {1.15, 2.4}, ["5.56x45MM"] = {1.15, 2.5}, ["7.62x39MM"] = {1.35, 2.9}, ["9x39MM"] = {1.4, 2.6}, ["7.62x51MM"] = {1.6, 3.4},
	pl_rslug = {2, 3}}
function C.sizes(ammo, damage, pellet)
	if pellet then return 0.7, nil end                  -- a pellet: a small hole, stays in
	local s = SIZE[ammo] or SIZE["9x19MM"]
	if ammo == "7.62x51MM" and damage >= 80 then return 1.85, 4 end        -- the sniper rifle
	return s[1], s[2]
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
-- a part of him as something to aim at: {at, region}
local PARTS = {head = {"Head", nil, 0, C.HEAD}, chest = {"Chest", "Neck", 0.3, C.TORSO}, belly = {"Spine", "Chest", 0.4, C.TORSO},
	armL = {"UpperArm.L", "ForeArm.L", 0.7, C.ARM_L}, armR = {"UpperArm.R", "ForeArm.R", 0.7, C.ARM_R},
	legL = {"UpperLeg.L", "LowerLeg.L", 0.6, C.LEG_L}, legR = {"UpperLeg.R", "LowerLeg.R", 0.6, C.LEG_R},
	shinL = {"LowerLeg.L", "Foot.L", 0.4, C.LEG_L}, shinR = {"LowerLeg.R", "Foot.R", 0.4, C.LEG_R}}
function C.part(M, mats, name)
	local q = PARTS[name]
	if not q then return nil end
	if not q[2] then return {at = C.anchor(M, mats, "head"), region = q[4]} end
	local a, b = C.joint(M, mats, q[1]), C.joint(M, mats, q[2])
	return {at = {a[1] + (b[1] - a[1]) * q[3], a[2] + (b[2] - a[2]) * q[3], a[3] + (b[3] - a[3]) * q[3]}, region = q[4]}
end
function C.lying(M, mats)
	local a, b = C.joint(M, mats, "Hips"), C.joint(M, mats, "Neck")
	return a[3] < 14 and abs(b[3] - a[3]) < 8
end

local function holeFrom(hit, r, code)
	return {x = hit.p[1], y = hit.p[2], z = hit.p[3], ax = hit.a[1], ay = hit.a[2], az = hit.a[3], r = r, code = code,
		region = hit.region, bone = hit.bone, tri = hit.tri, at = hit.w}
end
-- hits -> holes. ONE bullet makes one way in and at most one way out: the first piece of the body of the wanted kind
-- (else the first at all)
-- A rifle round that comes out again goes on into what is behind: the third result, {holes, first, damage left} for each
local function punch(hits, ammo, damage, pellet, window, want)
	local entry, exit = C.sizes(ammo, damage, pellet)
	local pick, at
	local list = C.passages(hits)
	for i, s in ipairs(list) do
		if not window or window(s.entry) then
			if not want or s.entry.region == want then pick, at = s, i break end
			if not pick then pick, at = s, i end
		end
	end
	if not pick then return {}, nil end
	local holes = {holeFrom(pick.entry, entry, 1)}
	if exit and pick.exit and damage > COST[pick.entry.region] then holes[2] = holeFrom(pick.exit, exit, 2) end
	local more, left, last = {}, damage, pick
	-- (a limb never stops one: where the mesh is open, at a sleeve or armhole, no way out is found.
	-- ponytail: through both armholes it goes from arm to arm and leaves the chest whole)
	while (RIFLE[ammo] or ammo == "pl_rslug") and (last.exit or last.entry.region ~= C.TORSO) do
		left, at = left - COST[last.entry.region], at + 1
		last = list[at]
		if left < 12 or not last or window and not window(last.entry) then break end
		if last.entry.region ~= C.HEAD or want == C.HEAD then         -- (only the game says when a head is hit)
			local _in, out = C.sizes(ammo, left, pellet)
			local on = {holeFrom(last.entry, _in, 1)}
			if last.exit and left > COST[last.entry.region] then on[2] = holeFrom(last.exit, out, 2) end
			more[#more + 1] = {holes = on, first = last.entry, damage = left}
		end
	end
	return holes, pick.entry, more
end

-- What a round at a standing man is let through to when the game does not say it is a headshot: its line over the floor is
-- the bullet's own, so an arm in the way is hit; the game's rounds have no height, so that is chosen here: mostly the
-- chest, now and then (low) a leg, the one nearest to the line
C.LOW = 0.14
function C.reach(M, mats, line, careful, low)
	if low then
		local best, near
		for _, name in ipairs({"legL", "legR", "shinL", "shinR"}) do
			local q = C.part(M, mats, name)
			local d = abs((line.x - q.at[1]) * line.dy - (line.y - q.at[2]) * line.dx) + (name:match("^shin") and 1.5 or 0)
			if not best or d < near then best, near = q, d end
		end
		if near < 5 then return {at = best.at, free = true, dev = {1.5, 3}} end
	end
	return {at = C.anchor(M, mats, careful and "heart" or "body"), free = true, dev = careful and {1.6, 4} or {3, 7}}
end
-- A shot at a body on its feet (or on the way down). line = {x, y, dx, dy}: the bullet's own line over the floor, in
-- model space. kind = "head" | "heart" | "body". The height is chosen here; sideways is where the line really is,
-- unless at that height it would pass the body by: then it is moved in just far enough. kind may also be a C.part
function C.shot(M, mats, line, kind, damage, ammo, pellet, rng, skip, window)
	local dx, dy = line.dx, line.dy
	local l = sqrt(dx * dx + dy * dy)
	if l < 1e-6 then return {} end
	dx, dy = dx / l, dy / l
	local part = type(kind) == "table" and kind
	local a = part and part.at or C.anchor(M, mats, kind)
	local dev = part and (part.dev or C.DEVIATION.head) or C.DEVIATION[kind]
	local free = part and part.free
	local z = a[3] + max(-dev[2], min(dev[2], rng.normal(dev[1])))
	if pellet and line.spread then z = a[3] + rng.normal(line.spread) end          -- shot spreads up and down too
	-- how far to the side of the aimed spot the line passes
	local nx, ny = -dy, dx
	local off = (line.x - a[1]) * nx + (line.y - a[2]) * ny
	if kind == "head" then off = max(-1.8, min(1.8, off)) elseif kind == "heart" then off = max(-4, min(4, off)) end
	local d = {dx, dy, rng.normal(0.015)}
	for try = 0, 4 do
		local side = off * (1 - try / 4)
		local o = {a[1] + nx * side - dx * 60, a[2] + ny * side - dy * 60, z - d[3] * 60}
		local want
		if not free then want = part and part.region or kind == "head" and C.HEAD or C.TORSO end
		local holes, first, more = punch(C.cast(M, mats, o, d, skip), ammo, damage, pellet, window, want)
		-- a headshot goes into the head, not into a shoulder or a raised arm on the way
		if free then
			if first and first.region ~= C.HEAD then return holes, first, more end
			if first then z = z - 4 end                         -- over the shoulders: lower
		elseif first and (try == 4 or not part and kind ~= "head" or first.region == (part and part.region or C.HEAD)) then return holes, first, more end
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
		local holes, first, more = punch(C.cast(M, mats, o, d, skip), ammo, damage, pellet)
		if first then return holes, first, more end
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
-- ponytail: fixed per-hit speed, no momentum add-up; a sustained burst pushes a body home over time.
-- If a corpse must not creep while machine-gun fire holds on it, fold hits into a decaying budget.
function C.impulse(rag, at, dx, dy, speed, home, drift)
	local l = sqrt(dx * dx + dy * dy)
	if l < 1e-6 or speed <= 0 then return end
	dx, dy = dx / l, dy / l
	local side = 1
	if home and rag.p.pelvis then
		local gone = sqrt((rag.p.pelvis[1] - home[1]) ^ 2 + (rag.p.pelvis[2] - home[2]) ^ 2)
		if gone > (drift or 20) then side = 0.15 end
	end
	-- while the body is still falling or moving, the ragdoll has the move: a bullet only nudges the part it hit
	local still, npts = 0, 0
	for name, p in pairs(rag.p) do
		local w = rag.was[name]
		still = still + (p[1] - w[1]) ^ 2 + (p[2] - w[2]) ^ 2 + (p[3] - w[3]) ^ 2
		npts = npts + 1
	end
	local moving = sqrt(still / npts) / C.STEP
	if moving > 40 then speed = speed * 0.25 end
	for name, p in pairs(rag.p) do
		local near = exp(-((p[1] - at[1]) ^ 2 + (p[2] - at[2]) ^ 2 + (p[3] - at[3]) ^ 2) / 60)
		local v = speed * (0.08 + 0.72 * near) * side
		local up = speed * 0.55 * near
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
	if dist > C.NEAR then return end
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
		at.kind, at.r = "crater", dist < 45 and 4.6 or 3.2
	elseif reg == C.HEAD then
		if volley.neck == bone then volley.done[reg] = nil return end
		at.kind = "head"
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
function C.damage() return {gone = {}, caps = {}, capList = {}, lost = {}, out = {}, cuts = {}, breaks = {}, version = 0, split = false} end

local function addVert(list, M, p, n, bone, part, u, vv)          -- u, vv: the texture spot (its material); skin without
	local t = {p[1], p[2], p[3], n[1], n[2], n[3], u or M.u, vv or M.vv, bone - 1, 0, 0, 0, 1, 0, 0, 0, part}
	for i = 1, 17 do list[#list + 1] = t[i] end
end
-- the torn end where something came off: c = a point on the cut, n = the way out of the part it is on. The rim follows
-- the jagged edge of the cut (ring), with teeth and a few loose tongues of flesh
local function cap(M, out, bone, c, n, ring, rng, widest)
	local e1x, e1y, e1z = norm3(-n[2], n[1], 0)
	if abs(n[1]) + abs(n[2]) < 1e-3 then e1x, e1y, e1z = 1, 0, 0 end
	local e2x, e2y, e2z = n[2] * e1z - n[3] * e1y, n[3] * e1x - n[1] * e1z, n[1] * e1y - n[2] * e1x
	local S = 14
	local rad, high, many, sum, count = {}, {}, {}, 0, 0
	for _, p in ipairs(ring) do
		local x, y, z = p[1] - c[1], p[2] - c[2], p[3] - c[3]
		local u, w = x * e1x + y * e1y + z * e1z, x * e2x + y * e2y + z * e2z
		local s = floor((math.atan2(w, u) / (2 * pi) + 0.5) * S) % S
		local r = sqrt(u * u + w * w)
		rad[s] = max(rad[s] or 0, r)
		high[s] = (high[s] or 0) + x * n[1] + y * n[2] + z * n[3]
		many[s] = (many[s] or 0) + 1
		sum, count = sum + r, count + 1
	end
	local mean = count > 0 and min(widest or 3.6, sum / count) or 1.6
	local pts, dirs, deep = {}, {}, 0
	for s = 0, S - 1 do
		local a = ((s + 0.5) / S - 0.5) * 2 * pi
		local r = min(rad[s] or mean, mean * 1.45) * rng.range(0.85, 1.12)
		local h = many[s] and max(-2.5, min(2.5, high[s] / many[s])) or 0
		deep = deep + h / S
		local jag = h + (s % 2 == 0 and rng.range(0.3, 1.5) or rng.range(-0.7, 0.2))
		local dx, dy, dz = e1x * math.cos(a) + e2x * math.sin(a), e1y * math.cos(a) + e2y * math.sin(a), e1z * math.cos(a) + e2z * math.sin(a)
		dirs[s] = {dx, dy, dz}
		pts[s] = {c[1] + dx * r + n[1] * jag, c[2] + dy * r + n[2] * jag, c[3] + dz * r + n[3] * jag}
	end
	local mid = {c[1] + n[1] * (deep + 0.9), c[2] + n[2] * (deep + 0.9), c[3] + n[3] * (deep + 0.9)}     -- the bone's end sticks out a little
	for s = 0, S - 1 do
		addVert(out, M, mid, n, bone, 101)
		addVert(out, M, pts[s], n, bone, 100)
		addVert(out, M, pts[(s + 1) % S], n, bone, 100)
	end
	local torso = widest and widest > 5
	for i = 1, torso and 6 or 4 do             -- tongues hanging off the edge: some of them shreds of what he wore
		local s = floor(rng.next() * S) % S
		local a, b, d = pts[s], pts[(s + 1) % S], dirs[s]
		local cloth = i % 2 == 0 and ring[1]
		local u, vv
		if cloth then
			local best = 1e9
			for _, p in ipairs(ring) do
				local far = (p[1] - a[1]) ^ 2 + (p[2] - a[2]) ^ 2 + (p[3] - a[3]) ^ 2
				if far < best then best, u, vv = far, p[4], p[5] end
			end
		end
		local l, lean = rng.range(torso and 0.7 or 1.1, torso and 1.9 or 2.6), rng.range(-0.1, 0.5)
		if not cloth then l = l * 0.6 end
		local part = cloth and 103 or 100
		local mx, my, mz = a[1] + (b[1] - a[1]) * 0.75, a[2] + (b[2] - a[2]) * 0.75, a[3] + (b[3] - a[3]) * 0.75
		addVert(out, M, a, d, bone, part, u, vv)
		addVert(out, M, {mx, my, mz}, d, bone, part, u, vv)
		addVert(out, M, {(a[1] + mx) / 2 + n[1] * l + d[1] * lean, (a[2] + my) / 2 + n[2] * l + d[2] * lean, (a[3] + mz) / 2 + n[3] * l + d[3] * lean}, d, bone, part, u, vv)
	end
end

local function noise(x, y, z)
	local s = math.sin(x * 12.9898 + y * 78.233 + z * 37.719) * 43758.5453
	return s - floor(s)
end
-- how far the torn edge strays from the cut plane at (x, y, z): teeth round the plane, and on a torso the heights of
-- the holes it tore along (tear.profile = {{x, height}, ...} sorted by x)
local function ragged(tear, n, x, y, z)
	local a, b, c = x * (1 - abs(n[1])), y * (1 - abs(n[2])), z * (1 - abs(n[3]))
	local off = (noise(floor(a * 0.9) + tear.seed, floor(b * 0.9), floor(c * 0.9)) - 0.5) * tear.amp
		+ math.sin((a + b * 1.7 + c * 1.3) * 2.3 + tear.seed) * tear.amp * 0.3
	local P = tear.profile
	if P and P[1] then
		local h = P[1][2]
		if x >= P[#P][1] then h = P[#P][2]
		else
			for i = 2, #P do
				local q, r = P[i - 1], P[i]
				if x >= q[1] and x < r[1] then h = q[2] + (r[2] - q[2]) * (x - q[1]) / max(1e-6, r[1] - q[1]) break end
			end
		end
		off = off + h
	end
	return off
end

-- take the triangles of `bones` beyond the plane (c, n) off the body. near = bones whose vertices form the cut's rim.
-- Returns the triangles taken (those of earlier cuts are not taken twice) and the rim points
local function slice(M, D, whole, plane, c, n, keep, tear)
	local v, taken, ring = M.v, {}, {}
	local function side(t)
		local x, y, z = 0, 0, 0
		for k = 0, 2 do
			local p = vert(M, t, k)
			x, y, z = x + v[p], y + v[p + 1], z + v[p + 2]
		end
		x, y, z = x / 3, y / 3, z / 3
		local s = (x - c[1]) * n[1] + (y - c[2]) * n[2] + (z - c[3]) * n[3]
		if tear and abs(s) < 6 then s = s - ragged(tear, n, x, y, z) end
		return s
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
					ring[#ring + 1] = {v[p], v[p + 1], v[p + 2], v[p + 6], v[p + 7]}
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
	-- the torso torn across: "split" at the height f, or at the two usual places
	if name == "waist" or name == "chest" or name == "split" then
		local z = name == "split" and f or (name == "waist" and along(M, "Spine", "Chest", 0.55) or along(M, "Chest", "Neck", 0.25))[3]
		local low = z < h[I.Chest][3]
		return {c = {0, h[I.Chest][2], z}, n = {0, 0, 1}, stays = low and "Spine" or "Chest",
			plane = {"Chest", "Spine", "Hips", "Flap.L", "Flap.R", "Clavicle.L", "Clavicle.R"},
			whole = {"Neck", "Head", "UpperArm.L", "ForeArm.L", "Hand.L", "UpperArm.R", "ForeArm.R", "Hand.R"}, widest = 9, torso = true}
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
	add("chest", "Chest", along(M, "Chest", "Neck", max(0.1, min(0.8, (pl.c[3] - h[I.Chest][3]) / (h[I.Neck][3] - h[I.Chest][3]) + 0.35))))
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
-- usual place; for "split" the height). tear = {profile} of a torn torso. Returns the severed piece (nil if already gone)
-- the end of a snapped bone: a splintered spike out of the flesh at c, along (x, y, z), bound to `bone`
local function spike(M, out, bone, c, x, y, z, len, rng)
	x, y, z = norm3(x, y, z)
	local ax, ay, az = norm3(-y, x, 0.01)
	local bx, by, bz = y * az - z * ay, z * ax - x * az, x * ay - y * ax
	local pts = {}
	for i = 0, 3 do
		local a = i * pi / 2 + rng.range(-0.3, 0.3)
		local u, w = math.cos(a) * 0.85, math.sin(a) * 0.85
		pts[i] = {c[1] + ax * u + bx * w - x * 0.5, c[2] + ay * u + by * w - y * 0.5, c[3] + az * u + bz * w - z * 0.5}
	end
	for i = 0, 3 do                       -- two teeth, one shorter
		local l = i % 2 == 0 and len or len * 0.7
		local s = i < 2 and 0.35 or -0.35
		local n = {ax * (i < 2 and 1 or -1), ay * (i < 2 and 1 or -1), az * (i < 2 and 1 or -1) + 0.3}
		addVert(out, M, pts[i], n, bone, 101) addVert(out, M, pts[(i + 1) % 4], n, bone, 101)
		addVert(out, M, {c[1] + x * l + ax * s, c[2] + y * l + ay * s, c[3] + z * l + az * s}, n, bone, 101)
	end
end
function C.sever(M, D, name, rng, f, tear)
	local pl = plan(M, name, f)
	if not pl then return nil end
	local I = M.index
	local first = pl.chain and I[pl.chain[1]]
	if pl.torso then if D.split then return nil end elseif D.lost[first] then return nil end
	local whole, lost = {}, {}
	for _, n in ipairs(pl.whole) do
		local b = I[n]
		if b then whole[b] = true lost[#lost + 1] = b end
	end
	if pl.chain and not whole[first] then lost[#lost + 1] = first end
	local plane = {}
	for _, n in ipairs(pl.plane) do if I[n] and not D.lost[I[n]] then plane[I[n]] = true end end
	tear = {amp = pl.torso and 1.8 or 1.1, seed = floor(rng.next() * 97), profile = tear and tear.profile}
	local tris, ring = slice(M, D, whole, plane, pl.c, pl.n, pl.keep, tear)
	if not tris[1] then return nil end
	if pl.torso then D.split = true end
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
	local limb = not pl.torso and name ~= "head"
	if limb then spike(M, verts, stays, pl.c, pl.n[1], pl.n[2], pl.n[3], rng.range(2.2, 3.4), rng) end
	D.capList[#D.capList + 1] = {bone = stays, verts = verts}
	joinCaps(D)
	cap(M, own, pl.torso and I.Chest or I[pl.chain[1]], pl.c, {-pl.n[1], -pl.n[2], -pl.n[3]}, ring, rng, pl.widest)
	if limb then spike(M, own, I[pl.chain[1]], pl.c, -pl.n[1], -pl.n[2], -pl.n[3], rng.range(1.4, 2.6), rng) end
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
	-- compound: the near end comes out through the skin, off to one side of the fold
	local verts, side = {}, brk.side * 0.7
	spike(M, verts, bone, pl.c, pl.n[1] - pl.n[2] * side, pl.n[2] + pl.n[1] * side - 0.5, pl.n[3], rng.range(3, 4.2), rng)
	D.capList[#D.capList + 1] = {bone = bone, verts = verts}
	joinCaps(D)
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

---------------------------------------------------------------------------------------------- what still works
local LAME = {legL = {"knL", "anL"}, legR = {"knR", "anR"}, armL = {"elL", "wrL"}, armR = {"elR", "wrR"}, head = {"neck", "head"}}
-- the ragdoll's points (ragdoll.lua's names) that can no longer bear weight or act, because what they are on is off or
-- broken; also legL / legR / armL / armR / head / split = true. Empty for a whole body
function C.lame(M, D)
	local I, out = M.index, {}
	local function mark(key)
		out[key] = true
		for _, j in ipairs(LAME[key]) do out[j] = true end
	end
	for _, q in ipairs({"L", "R"}) do
		if D.lost[I["UpperLeg." .. q]] or D.lost[I["LowerLeg." .. q]] then mark("leg" .. q) end
		if D.lost[I["UpperArm." .. q]] or D.lost[I["ForeArm." .. q]] then mark("arm" .. q) end
	end
	if D.lost[I.Neck] then mark("head") end
	for _, b in ipairs(D.breaks) do
		local q = b.limb:sub(-1)
		mark((b.limb:match("arm") and "arm" or "leg") .. q)
	end
	if D.split then                       -- torn in two: nothing of him stands
		out.split = true
		for _, key in ipairs({"legL", "legR", "armL", "armR", "head"}) do mark(key) end
		for _, j in ipairs({"pelvis", "chest", "hipL", "hipR", "shL", "shR"}) do out[j] = true end
	end
	return out
end

---------------------------------------------------------------------------------------------- flesh and bone
-- The body is cut into cross-sections in the model at rest: slices of the torso, two of the neck, a few along every
-- limb. Each is a small grid of tissue (1 = whole) and one bone. Whatever goes through a section takes tissue out of
-- the cells near its track and, if it passes the bone, strength out of the bone. What is left decides what happens;
-- no dice. Grids are made when a section is first touched.
local function specs(M)
	if M.sections then return M.sections end
	local h, I = M.meta.heads, M.index
	local list = {}
	local function add(o) o.id = #list + 1 list[o.id] = o C.rest() end
	-- the body's outline round the point c, in the plane (e1, e2), from the vertices of `bones` near that plane
	local function measure(o, bones, thick, most)
		local x0, x1, y0, y1 = 1e9, -1e9, 1e9, -1e9
		local c, n, e1, e2 = o.c, o.n, o.e1, o.e2
		for _, name in ipairs(bones) do
			for _, t in ipairs(M.bucket[I[name] or 0] or {}) do
				for k = 0, 2 do
					local p = vert(M, t, k)
					local x, y, z = M.v[p] - c[1], M.v[p + 1] - c[2], M.v[p + 2] - c[3]
					if abs(x * n[1] + y * n[2] + z * n[3]) < thick then
						local u, w = x * e1[1] + y * e1[2] + z * e1[3], x * e2[1] + y * e2[2] + z * e2[3]
						if abs(u) < most and abs(w) < most then x0, x1, y0, y1 = min(x0, u), max(x1, u), min(y0, w), max(y1, w) end
					end
				end
			end
		end
		if x1 < x0 then x0, x1, y0, y1 = -2, 2, -2, 2 end
		o.u0, o.v0, o.a, o.b = (x0 + x1) / 2, (y0 + y1) / 2, max(1, (x1 - x0) / 2), max(1, (y1 - y0) / 2)
	end
	-- torso: every 1.4 px from the belly to just under the neck
	local z, top = h[I.Hips][3] + 2.5, h[I.Neck][3] - 1.6
	while z <= top + 0.01 do
		local o = {kind = "torso", chain = "torso", cut = "split", f = z, c = {0, h[I.Chest][2], z}, n = {0, 0, 1}, e1 = {1, 0, 0}, e2 = {0, 1, 0},
			region = C.TORSO, nu = 18, nv = 9, rank = 0, hard = 1}
		measure(o, {"Chest", "Spine", "Hips", "Clavicle.L", "Clavicle.R", "Flap.L", "Flap.R"}, 0.9, 8.5)
		o.bone = {o.c[1] + o.u0, o.c[2] + o.v0 + o.b * 0.55, z}          -- the spine, toward the back
		o.boneR = 1.1
		add(o)
		z = z + 1.4
	end
	local function limb(cut, chain, a, b, f, rank, region, tough)
		if not (I[a] and I[b]) then return end
		local p, q = h[I[a]], h[I[b]]
		local n = {norm3(q[1] - p[1], q[2] - p[2], q[3] - p[3])}
		local e1 = {norm3(0, n[3], -n[2])}
		local e2 = {n[2] * e1[3] - n[3] * e1[2], n[3] * e1[1] - n[1] * e1[3], n[1] * e1[2] - n[2] * e1[1]}
		local o = {kind = "limb", chain = chain, cut = cut, f = f, c = {p[1] + (q[1] - p[1]) * f, p[2] + (q[2] - p[2]) * f, p[3] + (q[3] - p[3]) * f},
			n = n, e1 = e1, e2 = e2, region = region, nu = 8, nv = 8, rank = rank + f, boneR = 0.55, hard = tough}
		local mine = {a}
		if cut == "head" or cut:match("^foot") or cut:match("^shoulder") then mine = {a, b} end
		measure(o, mine, 0.9, cut:match("^leg") and 4.5 or 3.6)
		o.bone = {o.c[1] + e1[1] * o.u0 + e2[1] * o.v0, o.c[2] + e1[2] * o.u0 + e2[2] * o.v0, o.c[3] + e1[3] * o.u0 + e2[3] * o.v0}
		add(o)
	end
	limb("head", "head", "Neck", "Head", 0.35, 0, C.HEAD, 1)
	limb("head", "head", "Neck", "Head", 0.75, 0, C.HEAD, 1)
	for _, q in ipairs({"L", "R"}) do
		local arm, leg = q == "L" and C.ARM_L or C.ARM_R, q == "L" and C.LEG_L or C.LEG_R
		local A, L = "arm." .. q, "leg." .. q
		limb("shoulder." .. q, A, "Clavicle." .. q, "UpperArm." .. q, 0.85, 0, arm, 1.3)
		for _, f in ipairs({0.3, 0.55, 0.8}) do limb(A, A, "UpperArm." .. q, "ForeArm." .. q, f, 1, arm, 1) end
		for _, f in ipairs({0.25, 0.5, 0.75}) do limb("forearm." .. q, A, "ForeArm." .. q, "Hand." .. q, f, 2, arm, 0.8) end
		for _, f in ipairs({0.25, 0.5, 0.75}) do limb(L, L, "UpperLeg." .. q, "LowerLeg." .. q, f, 1, leg, 1.4) end
		for _, f in ipairs({0.25, 0.55}) do limb("shin." .. q, L, "LowerLeg." .. q, "Foot." .. q, f, 2, leg, 1) end
		limb("foot." .. q, L, "LowerLeg." .. q, "Foot." .. q, 0.82, 3, leg, 0.7)
	end
	M.sections = list
	return list
end
C.sections = specs

function C.integrity() return {sec = {}, dirty = {}, any = false} end
local function grid(I, o)
	local g = I.sec[o.id]
	if g then return g end
	local size = o.nu * o.nv
	local cells, u, v, count = ffi.new("float[?]", size), ffi.new("float[?]", size), ffi.new("float[?]", size), 0
	for i = 0, o.nu - 1 do
		for j = 0, o.nv - 1 do
			local x, y = (i + 0.5) / o.nu * 2 - 1, (j + 0.5) / o.nv * 2 - 1
			if x * x + y * y <= 1.02 then
				cells[count], u[count], v[count] = 1, o.u0 + x * o.a, o.v0 + y * o.b
				count = count + 1
			end
		end
	end
	g = {cells = cells, u = u, v = v, n = count, rest = 1, bone = 1, mx = 0, my = 0, t = -1e9, line = {}}
	I.sec[o.id] = g
	return g
end
local function left(g)
	local s = 0
	for i = 0, g.n - 1 do s = s + g.cells[i] end
	g.rest = s / g.n
	return g.rest
end

-- what a round does inside: the width of the channel it destroys (not the size of the hole seen on the skin), how much
-- of the tissue in that channel goes, and what it does to a bone it passes through. Pellets: by range
local WOUND = {["22LR"] = {0.5, 0.25, 0.2}, ["4.6x30MM"] = {0.75, 0.4, 0.4}, ["5.7x28MM"] = {0.8, 0.4, 0.4}, ["9x19MM"] = {0.85, 0.4, 0.5},
	["9x19MMSS"] = {0.85, 0.4, 0.5}, ["40SW"] = {0.95, 0.44, 0.55}, ["10MMAUTO"] = {0.95, 0.45, 0.6}, ["45ACP"] = {1.05, 0.46, 0.6},
	["44MAGNUM"] = {1.35, 0.55, 0.9}, ["50AE"] = {1.45, 0.62, 1}, ["5.45x39MM"] = {1.65, 0.66, 1.1}, ["5.56x45MM"] = {1.7, 0.68, 1.1},
	["7.62x39MM"] = {1.85, 0.7, 1.2}, ["9x39MM"] = {1.8, 0.7, 1.2}, ["7.62x51MM"] = {2.2, 0.8, 1.5}, pl_rslug = {2.6, 0.9, 1.8}}
-- two whole shells on one limb take it off up to about 100 px; further away it takes three or four (tests.lua: "shells")
local SHOT = {{45, 1.45, 0.88, 0.55}, {70, 1.3, 0.75, 0.5}, {110, 1.25, 0.72, 0.5}, {1e9, 1.1, 0.6, 0.42}}
function C.round(ammo, damage, pellet, dist, shrapnel)
	if shrapnel then return 0.6, 0.35, 0.2 end
	if pellet then
		for _, s in ipairs(SHOT) do if (dist or 0) < s[1] then return s[2], s[3], s[4] end end
	end
	local w = WOUND[ammo] or WOUND["9x19MM"]
	if ammo == "7.62x51MM" and damage >= 80 then return 2.7, 0.92, 2 end          -- the sniper rifle
	return w[1], w[2], w[3] * 1.35
end

-- the way of a round as one section sees it: square to the section (a hole in the chest is a hole through it, whatever
-- the slant it came in at: the game knows no heights)
local function through(s, ax, ay, az)
	local n = s.n
	local k = ax * n[1] + ay * n[2] + az * n[3]
	ax, ay, az = ax - n[1] * k, ay - n[2] * k, az - n[3] * k
	local l = len3(ax, ay, az)
	if l < 0.25 then return s.e2[1], s.e2[2], s.e2[3] end
	return ax / l, ay / l, az / l
end
local function near3(px, py, pz, ax, ay, az, len, qx, qy, qz, n)
	local t = (qx - px) * ax + (qy - py) * ay + (qz - pz) * az
	t = t < -1 and -1 or t > len and len or t
	local dx, dy, dz = qx - px - ax * t, qy - py - ay * t, qz - pz - az * t
	local along = dx * n[1] + dy * n[2] + dz * n[3]
	-- a track a little above or below a cross-section still weakens it
	return sqrt(max(0, dx * dx + dy * dy + dz * dz - along * along * (n[3] == 1 and 0.82 or 0.65)))
end
-- one track through the body. hit = {p, a (at rest), region}; o = {R, power, bone, len, mx, my (the push, body frame), t}
function C.wound(M, I, hit, o)
	local px, py, pz = hit.p[1], hit.p[2], hit.p[3]
	local R, len = o.R, o.len or 9
	-- in a thin part there is less for it to tear up
	local power = o.power * min(1, 0.45 + len / 14)
	for _, s in ipairs(specs(M)) do
		if s.region == hit.region or (hit.region == C.TORSO and s.cut:match("^shoulder")) then
			local reach = max(s.a, s.b) + R * 1.7 + 0.5
			local ax, ay, az = through(s, hit.a[1], hit.a[2], hit.a[3])
			-- a round that goes through (o.deep) goes through the whole of the section
			local len = o.deep and max(len, 2 * max(s.a, s.b)) or len
			local px, py, pz = px - ax * (o.deep and s.kind == "torso" and 2 or 0), py - ay * (o.deep and s.kind == "torso" and 2 or 0), pz - az * (o.deep and s.kind == "torso" and 2 or 0)
			if near3(px, py, pz, ax, ay, az, len, s.c[1], s.c[2], s.c[3], s.n) < reach then
				local g = grid(I, s)
				local e1, e2, c, n, took = s.e1, s.e2, s.c, s.n, 0
				for i = 0, g.n - 1 do
					local u, v = g.u[i], g.v[i]
					local d = near3(px, py, pz, ax, ay, az, len, c[1] + e1[1] * u + e2[1] * v, c[2] + e1[2] * u + e2[2] * v, c[3] + e1[3] * u + e2[3] * v, n)
					local w = R + 0.5 - d
					if w > 0 and g.cells[i] > 0 then
						local gone = g.cells[i] * power * min(1, w)
						g.cells[i] = g.cells[i] - gone
						took = took + gone
					end
				end
				local b = s.bone
				local graze = s.boneR + R * 0.55 - near3(px, py, pz, ax, ay, az, len, b[1], b[2], b[3], n)
				local whole = g.bone > 0
				if graze > 0 then g.bone = g.bone - o.bone * min(1, graze / 0.8) took = took + 0.01 end
				if whole and g.bone <= 0 then I.cracks = I.cracks or {} I.cracks[#I.cracks + 1] = {torso = s.kind == "torso"} end
				if took > 0.005 then
					left(g)
					if o.t - g.t > 0.3 then g.mx, g.my = 0, 0 end
					g.mx, g.my, g.t = g.mx + (o.mx or 0), g.my + (o.my or 0), o.t
					if s.kind == "torso" and #g.line < 24 and abs(pz - c[3]) < 3.5 then g.line[#g.line + 1] = {px, max(-2, min(2, pz - c[3]))} end
					I.dirty[s.id], I.any = true, true
				end
			end
		end
	end
end

---------------------------------------------------------------------------------------------- flesh that is worn away
-- What the sections have lost is what is seen: the body's surface sinks to where tissue is still left, on the side it is
-- gone, down to the bone. Nothing is placed by hand: the same cells that decide what comes off shape the wound.
---------------------------------------------------------------------------------------------- the skull
-- A head is a shell of bone round jelly. A round opens the shell where it goes in and more where it comes out, and drives
-- up the pressure inside: past 1 the shell bursts and the head splits along the shot.
-- I.skull = {p = pressure, open = {{x, y, z (the way out of the middle), r (radians)}}, burst, seed}
local MID, HR = {0, 0.3, 48}, {3.4, 4.1, 4}
function C.onSkull(hit) return hit.region == C.HEAD and hit.p[3] > 44.4 end
-- bone = what the round does to bone (C.round)
function C.skull(I, hit, bone, pellet, rng)
	local K = I.skull
	if not K then K = {p = 0, open = {}, seed = floor(rng.next() * 97)} I.skull = K end
	if K.burst then return end
	local press = bone * (pellet and 0.7 or bone > 1 and 0.5 or 0.22)       -- a pistol cracks it, it takes a magazine to burst it
	K.p = K.p + press
	local x, y, z = norm3((hit.p[1] - MID[1]) / HR[1], (hit.p[2] - MID[2]) / HR[2], (hit.p[3] - MID[3]) / HR[3])
	if #K.open < 14 then
		K.open[#K.open + 1] = {x, y, z, 0.3 + press * 0.5}
		if not pellet then                                -- out the other side: wider, and up
			local ax, ay, az = norm3(hit.a[1], hit.a[2], 0.45)
			K.open[#K.open + 1] = {ax, ay, az, 0.4 + press * 1.5}
		end
	end
end
-- C.gel (gel.lua) gives it its movement and the shape it opens to
local function skullWear(K, x, y, z)
	local G = C.gel
	local ux, uy, uz = norm3((x - MID[1]) / HR[1], (y - MID[2]) / HR[2], (z - MID[3]) / HR[3])
	local w
	if K.burst then w, x, y, z = G.open(K, x, y, z)
	else
		local deep = 0
		for _, o in ipairs(K.open) do
			local e = math.acos(max(-1, min(1, ux * o[1] + uy * o[2] + uz * o[3]))) / o[4]
			e = e * (1 + 0.35 * (noise(floor(x), floor(y), floor(z) + K.seed) - 0.5))
			if e < 1 then deep = max(deep, min(1, 1.25 * (1 - e))) end
		end
		w = deep < 0.03 and 0 or deep * 0.92
		-- the shell is in pieces, held together by the skin: red lines between the plates
		if w < 0.2 and z > 45.5 then
			local _, edge = G.plate(K, ux, uy, uz)
			if edge < 0.16 * min(1, K.p) then w = 0.25 end
		end
		if deep >= 0.03 then
			local k = 1 - 0.42 * deep
			x, y, z = MID[1] + (x - MID[1]) * k, MID[2] + (y - MID[2]) * k, MID[3] + (z - MID[3]) * k
		end
	end
	if K.gel then x, y, z = G.shape(K, x, y, z) end
	return w, x, y, z
end
C.WEAR = {limb = 2.3, torso = 1.5, sink = 0.92, sinkTorso = 0.36, rough = 0.35}     -- reach along the bone (px), how far in
local RAYS = 20
-- how deep a section is open, by direction round its middle: 0 whole .. 1 nothing left between skin and bone
local function openings(s, g)
	if g.seen == g.rest and g.open then return g.open end
	local open, at = {}, s.rays
	if not at then
		at = {}
		for a = 0, RAYS - 1 do
			local t = (a / RAYS) * 2 * pi
			for step = 0, 4 do
				local r = 0.92 - step * 0.17
				local u, v = s.u0 + math.cos(t) * r * s.a, s.v0 + math.sin(t) * r * s.b
				local best, near = 0, 1e9
				for i = 0, g.n - 1 do
					local d = (g.u[i] - u) ^ 2 + (g.v[i] - v) ^ 2
					if d < near then near, best = d, i end
				end
				at[a * 5 + step] = best
			end
		end
		s.rays = at
	end
	for a = 0, RAYS - 1 do
		local gone, all = 0, 0
		for step = 0, 4 do
			local k = 1 - step * 0.12
			gone, all = gone + (1 - g.cells[at[a * 5 + step]]) * k, all + k
		end
		open[a] = gone / all
	end
	g.open, g.seen = open, g.rest
	return open
end
-- the head alone, every frame while it swings: the rest of him keeps what C.wear gave
function C.wearHead(M, I, v, w)
	local list = M.headVerts
	if not list then
		list = {}
		for i = 0, M.nv - 1 do
			local p = i * 17
			local b, bw = M.v[p + 8], M.v[p + 12]
			for j = 1, 3 do if M.v[p + 12 + j] > bw then b, bw = M.v[p + 8 + j], M.v[p + 12 + j] end end
			if b + 1 == M.index.Head then list[#list + 1] = i end
		end
		M.headVerts = list
	end
	for n = 1, #list do
		local i = list[n]
		local p = i * 17
		w[i], v[p], v[p + 1], v[p + 2] = skullWear(I.skull, M.v[p], M.v[p + 1], M.v[p + 2])
	end
end
-- the vertices a section's wear reaches, worked out once per model: {n, i = vertex, d = {place round it, how much, u, w}}
local function reached(M, s, reach)
	if s.near then return s.near end
	if not M.partOf then
		local part = ffi.new("uint8_t[?]", M.nv)
		for i = 0, M.nv - 1 do
			local p = i * 17
			local b, bw = M.v[p + 8], M.v[p + 12]
			for j = 1, 3 do if M.v[p + 12 + j] > bw then b, bw = M.v[p + 8 + j], M.v[p + 12 + j] end end
			part[i] = (M.region[b + 1] or 1) + (b + 1 == M.index.Head and 16 or 0)
		end
		M.partOf = part
		C.rest()
	end
	local list, d, n = {}, {}, 0
	local c, m, e1, e2, v, part = s.c, s.n, s.e1, s.e2, M.v, M.partOf
	for i = 0, M.nv - 1 do
		if part[i] % 16 == s.region then
			local p = i * 17
			local dx, dy, dz = v[p] - c[1], v[p + 1] - c[2], v[p + 2] - c[3]
			local a = dx * m[1] + dy * m[2] + dz * m[3]
			if a < reach and a > -reach then
				local u, t = dx * e1[1] + dy * e1[2] + dz * e1[3] - s.u0, dx * e2[1] + dy * e2[2] + dz * e2[3] - s.v0
				if u * u + t * t < 110 then
					local e = a / reach
					n = n + 1
					list[n] = i
					d[n * 4 - 3], d[n * 4 - 2], d[n * 4 - 1], d[n * 4] = (math.atan2(t / s.b, u / s.a) / (2 * pi)) % 1 * RAYS, 1 - e * e, u, t
				end
			end
		end
	end
	s.near = {n = n, i = ffi.new("int32_t[?]", n + 1, list), d = ffi.new("double[?]", n * 4 + 1, d)}
	return s.near
end
-- all of it at once, so that the first hit does not pay for it
function C.warm(M)
	for b in pairs(M.bucket) do flat(M, b) C.rest() end
	for _, s in ipairs(specs(M)) do reached(M, s, s.kind == "torso" and C.WEAR.torso or C.WEAR.limb) C.rest() end
end
local deepest, whose = nil, nil          -- per vertex: the deepest opening so far and the section it is of
-- v = the mesh's vertices (17 floats each, a copy that may be changed), w = one float a vertex: how open the body is there
function C.wear(M, I, v, w)
	ffi.fill(w, M.nv * 4)
	local worn = {}
	for id, g in pairs(I.sec) do if g.rest < 0.985 then worn[#worn + 1] = id end end
	if not (worn[1] or I.skull) then return false end
	local T = C.WEAR
	if I.skull then C.wearHead(M, I, v, w) end
	if not deepest or deepest.nv < M.nv then
		deepest, whose = {nv = M.nv, v = ffi.new("double[?]", M.nv)}, ffi.new("uint8_t[?]", M.nv)
	end
	local top = deepest.v
	ffi.fill(top, M.nv * 8)
	for _, id in ipairs(worn) do
		local s = specs(M)[id]
		local near, table_ = reached(M, s, s.kind == "torso" and T.torso or T.limb), openings(s, I.sec[id])
		local open = ffi.new("double[?]", RAYS + 1)
		for a = 0, RAYS do open[a] = table_[a % RAYS] end
		local at, f = near.i, near.d
		for n = 0, near.n - 1 do
			local q = f[n * 4]
			local q0 = floor(q)
			local d = (open[q0] + (open[q0 + 1] - open[q0]) * (q - q0)) * f[n * 4 + 1]
			if d > top[at[n]] then top[at[n]] = d whose[at[n]] = id end
		end
	end
	for _, id in ipairs(worn) do
		local s = specs(M)[id]
		local near, torso, part = s.near, s.kind == "torso", M.partOf
		local at, f = near.i, near.d
		local e1x, e1y, e1z, e2x, e2y, e2z = s.e1[1], s.e1[2], s.e1[3], s.e2[1], s.e2[2], s.e2[3]
		for n = 0, near.n - 1 do
			local i = at[n]
			if whose[i] == id and top[i] > 0.03 and not (I.skull and part[i] > 15) then
				local p = i * 17
				local x, y, z, fu, fw = v[p], v[p + 1], v[p + 2], f[n * 4 + 2], f[n * 4 + 3]
				local rough = noise(floor(x * 1.5), floor(y * 1.5), floor(z * 1.5)) - 0.5
				local d = max(0, min(1, top[i] * (1 + rough * T.rough * 2)))
				w[i] = d
				local r = sqrt(fu * fu + fw * fw)
				-- the first graze only stains; from there it sinks, a limb down to its bone
				local k = max(0, d - 0.1) / 0.9 * (torso and T.sinkTorso or T.sink)
				local keep = torso and 0 or min(r, s.boneR * 2)          -- (a game pixel and a bit: thinner is not seen)
				local pull = min(k * r, max(0, r - keep)) / max(1e-6, r)
				v[p] = x - (e1x * fu + e2x * fw) * pull
				v[p + 1] = y - (e1y * fu + e2y * fw) * pull
				v[p + 2] = z - (e1z * fu + e2z * fw) * pull
				top[i] = 0
			end
		end
	end
	return true
end
-- what shows at an opening of depth w: 0 nothing, 1 soaked, 2 torn flesh, 5 raw meat, 3 the dark inside, 4 bone.
-- (x, y, z) at rest: on a chest the ribs run across it. The pixel shader in wound_gfx.lua has the same steps
function C.wearCode(w, z, region)
	if w < 0.07 then return 0 end
	-- the skull: skin, bone, jelly, and dark where it has run out
	if region == C.HEAD and z > 44.6 then return w < 0.15 and 1 or w < 0.32 and 2 or w < 0.6 and 4 or w < 0.93 and 6 or 3 end
	-- the torso mostly bleeds through what he wears; ribs only at the bottom of the worst of it
	if region == C.TORSO then return w < 0.45 and 1 or w < 0.82 and 2 or w < 0.95 and 5 or z % 2.6 < 1.1 and z > 26 and 4 or 3 end
	return w < 0.2 and 1 or w < 0.42 and 2 or w < 0.62 and 5 or 4
end

-- where flesh is still left in a section: the places the strands go. n strands, spread apart, the outer flesh first
local function flesh(s, g, n)
	local pick, order = {}, {}
	for i = 0, g.n - 1 do
		local x, y = (g.u[i] - s.u0) / s.a, (g.v[i] - s.v0) / s.b
		order[#order + 1] = {i = i, w = g.cells[i] * (0.4 + x * x + y * y)}        -- skin and outer flesh hold longest
	end
	table.sort(order, function(a, b) return a.w > b.w or (a.w == b.w and a.i < b.i) end)
	local apart = min(s.a, s.b) * 0.8
	for pass = 1, 2 do
		for _, o in ipairs(order) do
			if #pick >= n then break end
			if g.cells[o.i] > 0.05 then
				local u, v = g.u[o.i], g.v[o.i]
				local ok = true
				for _, q in ipairs(pick) do if (q.u - u) ^ 2 + (q.v - v) ^ 2 < (pass == 1 and apart * apart or 0.3) then ok = false break end end
				if ok then
					pick[#pick + 1] = {u = u, v = v, w = g.cells[o.i],
						p = {s.c[1] + s.e1[1] * u + s.e2[1] * v, s.c[2] + s.e1[2] * u + s.e2[2] * v, s.c[3] + s.e1[3] * u + s.e2[3] * v}}
				end
			end
		end
	end
	return pick
end
-- off: a section that gives way comes straight off. On: it may stay joined by slack strings (C.strands), still rough
C.STRANDS = false
C.TEAR = {torso = 0.24, spine = 0.33, limb = 0.42, bare = 0.1}
local BREAKS = {arm = true, forearm = true, leg = true, shin = true}
local MASS = {head = 0.8, shoulder = 1.5, arm = 1.3, forearm = 0.8, leg = 2.6, shin = 1.6, foot = 0.8, split = 5}
-- what the touched sections come to: {act = "tear"|"break", name, f, rest, strands, mx, my, hold, mass, profile}
function C.judge(M, I, D)
	if not I.any then return {} end
	local list, T = specs(M), C.TEAR
	local tear, brk, torso = {}, {}, nil
	local ids = {}
	for id in pairs(I.dirty) do ids[#ids + 1] = id end
	table.sort(ids)
	for _, id in ipairs(ids) do
		local s, g = list[id], I.sec[id]
		if s.kind == "torso" then
			if not D.split and (g.rest <= T.torso or (g.bone <= 0 and g.rest <= T.spine)) and (not torso or g.rest < I.sec[torso.id].rest) then torso = s end
		else
			local name = s.cut == "head" and (I.skull and I.skull.p >= 1 and "" or "Neck") or s.cut:match("^shoulder") and ("UpperArm." .. s.cut:sub(-1)) or CUTS[s.cut].bone
			if M.index[name] and not D.lost[M.index[name]] then
				if (g.bone <= 0 and g.rest <= T.limb) or g.rest <= T.bare or (g.rest <= 0.3 and g.bone <= 0.6) then
					if not tear[s.chain] or s.rank < tear[s.chain].rank then tear[s.chain] = s end
				elseif g.bone <= 0 and BREAKS[s.cut:match("^%a+")] then
					if not brk[s.chain] or s.rank < brk[s.chain].rank then brk[s.chain] = s end
				end
			end
		end
	end
	I.dirty, I.any = {}, false
	local acts = {}
	local function act(kind, s)
		local g = I.sec[s.id]
		local o = {act = kind, name = s.cut, f = s.f, rest = g.rest, mx = g.mx, my = g.my, chain = s.chain}
		if kind == "tear" then
			local big = s.kind == "torso"
			o.strands = g.rest > 0.04 and flesh(s, g, max(1, min(big and 7 or 4, floor(g.rest * (big and 14 or 9) + 1.5)))) or {}
			o.hold = big and 150 + g.rest * 700 or 45 + g.rest * 500        -- the push (px/s) the flesh that is left can take
			o.mass = MASS[s.cut:match("^%a+")] or 1
			if big then
				table.sort(g.line, function(a, b) return a[1] < b[1] end)
				o.profile = g.line
			end
		end
		acts[#acts + 1] = o
	end
	local chains = {}
	for chain in pairs(tear) do chains[#chains + 1] = chain end
	for chain in pairs(brk) do if not tear[chain] then chains[#chains + 1] = chain end end
	table.sort(chains)
	for _, chain in ipairs(chains) do
		if tear[chain] then act("tear", tear[chain]) else act("break", brk[chain]) end
	end
	if torso then act("tear", torso) end        -- last: limbs already off stay off the upper half
	return acts
end

-- a grenade or mine on the same flesh and bone. kind, d as C.blast; (lx, ly) = toward the blast in the model at rest
-- (character's left, back); (mx, my) = the way away from it in the body's frame
function C.blastWounds(M, I, kind, d, lx, ly, mx, my, rng, t)
	local mine = kind == "mine"
	local l = sqrt(lx * lx + ly * ly)
	if l < 1e-6 then lx, ly, l = 0, -1, 1 end
	lx, ly = lx / l, ly / l
	local lucky = {}                       -- how much of him was in the way of it, limb by limb
	for _, s in ipairs(specs(M)) do
		local k = lucky[s.chain]
		if not k then
			k = mine and rng.range(0.8, 1.2) or s.chain == "torso" and rng.range(0.4, 1.15) or rng.range(0.35, 1.3)
			lucky[s.chain] = k
		end
		local side = s.c[1] * lx + s.c[2] * ly          -- toward the blast or in the body's shadow
		local r = max(0, d - side * 0.5)
		local dose = (mine and 2.9 * math.exp(-(s.c[3] / 30) ^ 2) or 2.5) / (1 + (r / (mine and 40 or 44)) ^ 3)
		local hurt = dose * k / (s.kind == "torso" and 2.5 or s.hard)
		if hurt > 0.12 then
			local g = grid(I, s)
			hurt = min(1, hurt)
			local seed = floor(rng.next() * 97)          -- in patches: it flays one spot and leaves the next
			for i = 0, g.n - 1 do
				local u, v = g.u[i] - s.u0, g.v[i] - s.v0
				local patch = 0.25 + 1.5 * noise(floor(u / 1.6) + seed, floor(v / 1.6), s.id)
				local face = (s.e1[1] * lx + s.e1[2] * ly) * u / s.a + (s.e2[1] * lx + s.e2[2] * ly) * v / s.b
				g.cells[i] = g.cells[i] * max(0, 1 - hurt * patch * (0.95 + 0.35 * face))
			end
			g.bone = g.bone - max(0, hurt - 0.25) * 1.8
			left(g)
			local push = (mine and 140 or 190) * min(1, dose)
			g.mx, g.my, g.t = mx * push, my * push, t
			if s.kind == "torso" and #g.line < 2 then g.line[#g.line + 1] = {0, rng.range(-1, 1)} end
			I.dirty[s.id], I.any = true, true
		end
	end
end

---------------------------------------------------------------------------------------------- flesh strands
-- a torn part that did not come free: joined to the stump by what was left there, shreds of flesh, skin and clothing.
-- Each is a slack string: it pulls only once it is drawn out past its length, never pushes, gives a little, and
-- parts when drawn too far, when it has carried the weight too long or when shot through.
-- piece.tie = {bone = the stump's, c = the cut at rest, at = the cut as posed, strands}
-- where the stump end of the strings is now: m = the posed matrix of the stump's bone
function C.hold(piece, m)
	local tie = piece.tie
	tie.at = {mulp(m, tie.c[1], tie.c[2], tie.c[3])}
	for _, s in ipairs(tie.strands) do s.A = {mulp(m, s.a[1], s.a[2], s.a[3])} end
end
local function heading(piece)
	local a, b = piece.p[1], piece.p[2]
	return math.atan2(b[2] - a[2], b[1] - a[1])
end
-- the surface of the part nearest a point at rest: what it looked like there
local function looked(M, tris, p)
	local best, u, vv = 1e9, M.u, M.vv
	for i = 1, #tris, 2 do
		local o = vert(M, tris[i], 0)
		local d = (M.v[o] - p[1]) ^ 2 + (M.v[o + 1] - p[2]) ^ 2 + (M.v[o + 2] - p[3]) ^ 2
		if d < best then best, u, vv = d, M.v[o + 6], M.v[o + 7] end
	end
	return u, vv
end
-- mats = the pose at the tear. True: the blow alone parts them
function C.strands(M, piece, act, mats, rng)
	local stump = piece.stump
	local ripped = sqrt(act.mx ^ 2 + act.my ^ 2) > act.hold
	local torso = act.name == "split"
	local m = mats[stump.bone]
	local c = {mulp(m, stump.c[1], stump.c[2], stump.c[3])}
	local list = {}
	for i, q in ipairs(act.strands) do
		local w = q.w
		local L = torso and rng.range(3.5, 8) or rng.range(2.5, 6)
		local s = {a = {q.p[1] - stump.n[1] * 0.4, q.p[2] - stump.n[2] * 0.4, q.p[3] - stump.n[3] * 0.4},
			b = {q.p[1] + stump.n[1] * 0.4, q.p[2] + stump.n[2] * 0.4, q.p[3] + stump.n[3] * 0.4},
			w = 0.3 + 0.28 * w, L = L, brk = L + (ripped and rng.range(1, 4) or rng.range(3, 5) + 4 * w + (torso and 4 or 0)),
			hp = 0.35 + 1.6 * w, bend = rng.range(0.5, 1) * (i % 2 == 0 and 1 or -1), wave = rng.range(-0.6, 0.6), alive = true}
		-- every other one is skin from under the clothes, the rest what was on that spot
		if i % 3 == 2 then s.u, s.vv = M.u, M.vv else s.u, s.vv = looked(M, piece.tris, q.p) end
		local x, y, z = mulp(m, s.b[1], s.b[2], s.b[3])
		s.o = {x - c[1], y - c[2], z - c[3]}
		list[#list + 1] = s
	end
	if list[1] and act.rest > 0.25 then list[1].w = list[1].w * 1.5 end       -- one broader shred
	piece.tie = {bone = stump.bone, c = stump.c, strands = list, alive = #list, mass = act.mass, loose = ripped, turn = heading(piece)}
	C.hold(piece, m)
	return ripped
end
local function snap(tie, s) if s.alive then s.alive = false tie.alive = tie.alive - 1 end end
function C.cutStrands(piece) local tie = piece.tie if tie then for _, s in ipairs(tie.strands) do snap(tie, s) end end end
-- a track (at rest: point, width, power, direction) through the flesh that holds the part on
function C.hitStrands(piece, p, R, power, a)
	local tie, n = piece.tie, 0
	if not (tie and tie.alive > 0) then return 0 end
	-- as in a section: the track goes through, square to the way the part hangs
	local ax, ay, az = 0, 0, 0
	if a and piece.stump then
		local m = piece.stump.n
		local k = a[1] * m[1] + a[2] * m[2] + a[3] * m[3]
		ax, ay, az = norm3(a[1] - m[1] * k, a[2] - m[2] * k, a[3] - m[3] * k)
	end
	for _, s in ipairs(tie.strands) do
		local x, y, z = s.a[1] - p[1], s.a[2] - p[2], s.a[3] - p[3]
		local t = max(-2, min(10, x * ax + y * ay + z * az))
		x, y, z = x - ax * t, y - ay * t, z - az * t
		local m = piece.stump and piece.stump.n or {0, 0, 1}
		local along = x * m[1] + y * m[2] + z * m[3]
		local d = sqrt(max(0, x * x + y * y + z * z - along * along * 0.75))
		if s.alive and d < R + 2.2 then
			s.hp = s.hp - power * (1.3 - d / (R + 3))
			n = n + 1
			if s.hp <= 0 then snap(tie, s) end
		end
	end
	return n
end
-- the strings on the first point of the part, inside one constraint pass. Only a taut one does anything, and only
-- inward. stretch[i] = how far past its length each is
local function tether(P, tie)
	local p, w = P.p[1], P.was[1]
	local turn = heading(P) - tie.turn
	local cs, sn = math.cos(turn), math.sin(turn)
	for _, s in ipairs(tie.strands) do
		if s.alive then
			local o, A = s.o, s.A
			local dx, dy, dz = p[1] + o[1] * cs - o[2] * sn - A[1], p[2] + o[1] * sn + o[2] * cs - A[2], p[3] + o[3] - A[3]
			local d = len3(dx, dy, dz)
			s.far = d
			if d > s.L and not tie.loose then
				local k = (0.035 + 0.05 * s.w) * (d - s.L) / d / max(1, tie.mass)     -- a heavy part is not towed by a few shreds
				p[1], p[2], p[3] = p[1] - dx * k, p[2] - dy * k, p[3] - dz * k
				w[1], w[2], w[3] = w[1] + (p[1] - w[1]) * 0.02, w[2] + (p[2] - w[2]) * 0.02, w[3] + (p[3] - w[3]) * 0.02     -- it gives, it does not bounce
			end
		end
	end
end
local function strain(tie, carried, towed)
	local taut = 0
	for _, s in ipairs(tie.strands) do if s.alive and s.far and s.far > s.L then taut = taut + 1 end end
	for _, s in ipairs(tie.strands) do
		if s.alive and s.far then
			-- hanging by it: the weight works on what is taut; drawn out: more so
			local over = max(0, s.far - s.L)
			local load = tie.mass * (over * 0.14 + (carried and over > 0.01 and 0.4 or 0))
			-- a heavy part towed over the floor by its shreds wears them through
			local worn = over > 0 and max(0, tie.mass - 1) * towed * 0.07 or 0
			s.hp = s.hp - (load * C.STEP + worn) / max(1, taut)
			if s.far > s.brk or s.hp <= 0 then snap(tie, s) end
		end
	end
end

-- the strings as triangles (17 floats a vertex) in the body's frame, bound to bone `slot` (which the caller moves).
-- A = the matrix of the stump's bone, B = the matrix of the part's end. A slack one lies in loose curves. Part 103
-- keeps the material it is drawn with (clothing or skin), 102 is raw flesh: the ends and one edge
function C.strandVerts(M, piece, A, B, slot, out)
	out = out or {}
	for i = #out, 1, -1 do out[i] = nil end
	local tie = piece.tie
	if not tie then return out end
	local up = {0, 0, 1}
	local function quad(p, q, wp, wq, side0, side1, part, u, vv)     -- a strip from p to q, between two edges of its width
		local dx, dy = q[1] - p[1], q[2] - p[2]
		local l = sqrt(dx * dx + dy * dy)
		local nx, ny = 1, 0
		if l > 1e-3 then nx, ny = -dy / l, dx / l end
		local a, b = {p[1] + nx * wp * side0, p[2] + ny * wp * side0, p[3]}, {p[1] + nx * wp * side1, p[2] + ny * wp * side1, p[3]}
		local c, d = {q[1] + nx * wq * side0, q[2] + ny * wq * side0, q[3]}, {q[1] + nx * wq * side1, q[2] + ny * wq * side1, q[3]}
		for _, v in ipairs({a, b, c, b, d, c}) do addVert(out, M, v, up, slot, part, u, vv) end
	end
	local AT = {0, 0.16, 0.38, 0.62, 0.84, 1}
	local FAT = {1.15, 0.85, 0.6, 0.9, 0.75, 1.1}            -- a shred, not a ribbon
	local function string_(s, pts, w)
		for k = 1, #pts - 1 do
			local p, q, wp, wq = pts[k], pts[k + 1], w * FAT[k], w * FAT[k + 1]
			if k == 1 or k == #pts - 1 then
				quad(p, q, wp, wq, -1, 1, 102)
			else
				quad(p, q, wp, wq, -1, 0.45, 103, s.u, s.vv)
				quad(p, q, wp, wq, 0.45, 1, 102)
			end
		end
	end
	for _, s in ipairs(tie.strands) do
		local b = {mulp(B, s.b[1], s.b[2], s.b[3])}
		if s.alive and A then
			local a = {mulp(A, s.a[1], s.a[2], s.a[3])}
			local dx, dy, dz = b[1] - a[1], b[2] - a[2], b[3] - a[3]
			local l = len3(dx, dy, dz)
			local flat = sqrt(dx * dx + dy * dy)
			local nx, ny = 1, 0
			if flat > 1e-3 then nx, ny = -dy / flat, dx / flat end
			local slack = sqrt(max(0, s.L * s.L - l * l))                   -- what length is spare goes into the curve
			local amp = min(2.6, slack * 0.42)
			local thin = max(0.55, min(1, (s.L + 1) / (l + 1)))             -- drawn out, it gets thinner
			local pts = {}
			for k, t in ipairs(AT) do
				local off = math.sin(pi * t) * amp * s.bend + math.sin(2 * pi * t) * amp * s.wave
				pts[k] = {a[1] + dx * t + nx * off, a[2] + dy * t + ny * off, max(0.7, a[3] + dz * t - math.sin(pi * t) * slack * 0.5)}
			end
			string_(s, pts, s.w * thin)
		else
			-- parted: a ragged end left on the part, lying where it fell
			local c = {mulp(B, tie.c[1], tie.c[2], tie.c[3])}
			local dx, dy, dz = b[1] - c[1], b[2] - c[2], b[3] - c[3]
			local mid = {b[1] + dx * 0.5 + s.wave, b[2] + dy * 0.5 - s.wave, max(0.6, b[3] + dz * 0.5 - 0.8)}
			local tip = {mid[1] + dx * 0.4 + s.bend * 0.8, mid[2] + dy * 0.4 - s.bend * 0.5, max(0.6, mid[3] - 0.5)}
			quad(b, mid, s.w, s.w * 0.7, -1, 1, 103, s.u, s.vv)
			quad(mid, tip, s.w * 0.7, 0.12, -1, 1, 102)
		end
	end
	return out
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
	local _, ring = slice(M, D, {}, {[bone] = true}, c, n, nil, {amp = 0.8, seed = floor(rng.next() * 97)})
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
local function pieceStep(P, reach, carried)
	local p, w = P.p, P.was
	local tie = P.tie
	if tie and tie.alive == 0 and not tie.freed then       -- parted: from here on it flies (and is stopped) on its own
		tie.freed = true
		P.home = {p[1][1], p[1][2]}
		P.reach, P.time = min(P.reach or 30, 40), 0
	end
	if tie and not (tie.at and tie.alive > 0) then tie = nil end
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
		if tie then tether(P, tie) end
	end
	local fastest = 0
	for i = 1, #p do
		local a, b = p[i], w[i]
		if a[3] <= P.pts[i].r + 0.01 then b[1], b[2] = b[1] + (a[1] - b[1]) * 0.07, b[2] + (a[2] - b[2]) * 0.07 end
		local dx, dy = a[1] - P.home[1], a[2] - P.home[2]
		local d = sqrt(dx * dx + dy * dy)
		if not tie and d > reach then            -- a wall, or as far as it may go: it stops there
			a[1], a[2] = P.home[1] + dx / d * reach, P.home[2] + dy / d * reach
			b[1], b[2] = a[1], a[2]
		end
		fastest = max(fastest, (a[1] - b[1]) ^ 2 + (a[2] - b[2]) ^ 2 + (a[3] - b[3]) ^ 2)
	end
	P.time = P.time + C.STEP
	if tie then
		local far = sqrt((p[1][1] - w[1][1]) ^ 2 + (p[1][2] - w[1][2]) ^ 2)
		strain(tie, carried, far > 0.02 and p[1][3] <= P.pts[1].r + 1 and far or 0)
		if carried then P.time = min(P.time, 1) end
	end
	if not (carried and tie) and (P.time > 3 or (P.time > 0.5 and fastest < 0.002)) then P.done = true end
end
function C.fly(piece, dt, carried)
	piece.left = piece.left + min(dt, 0.05)
	while piece.left >= C.STEP and not piece.done do
		pieceStep(piece, piece.reach or 90, carried)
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

---------------------------------------------------------------------------------------------- a piece is hit too
-- the piece's own triangles as a small model (made once)
local function part(M, piece)
	if piece.model then return piece.model end
	local bucket, box = {}, {}
	for _, t in ipairs(piece.tris) do
		local b = M.bone[t]
		local list = bucket[b]
		if not list then list = {} bucket[b] = list box[b] = M.box[b] end
		list[#list + 1] = t
	end
	piece.model = setmetatable({bucket = bucket, box = box}, {__index = M})
	return piece.model
end
-- a bullet over a piece lying or hanging there. seg as C.strike; returns holes and the hit
function C.strikePiece(M, piece, mats, seg, damage, ammo, pellet)
	local dx, dy = seg[3] - seg[1], seg[4] - seg[2]
	local l = sqrt(dx * dx + dy * dy)
	if l < 1e-6 then return {} end
	dx, dy = dx / l, dy / l
	local best, bd
	for _, st in ipairs(piece.sticks) do
		local a, b = piece.p[st[1]], piece.p[st[2]]
		local d, _, t = closest(seg[1], seg[2], seg[3], seg[4], a[1], a[2], b[1], b[2])
		if d < 3.5 and (not bd or d < bd) then
			bd, best = d, {a[1] + (b[1] - a[1]) * t, a[2] + (b[2] - a[2]) * t, a[3] + (b[3] - a[3]) * t}
		end
	end
	if not best then return {} end
	local d = {norm3(dx, dy, -SLANT)}
	return punch(C.cast(part(M, piece), mats, {best[1] - d[1] * 30, best[2] - d[2] * 30, best[3] - d[3] * 30}, d), ammo, damage, pellet)
end
-- push a piece: (vx, vy, vz) px/s, most near the point `at`
function C.push(piece, at, vx, vy, vz)
	for i, p in ipairs(piece.p) do
		local near = at and exp(-((p[1] - at[1]) ^ 2 + (p[2] - at[2]) ^ 2) / 40) or 1
		local k = (0.25 + near) * C.STEP / (piece.tie and max(1, piece.tie.mass) or 1)
		local w = piece.was[i]
		w[1], w[2], w[3] = w[1] - vx * k, w[2] - vy * k, w[3] - vz * k
	end
	-- a hard enough jolt parts the flesh it hangs by
	local tie = piece.tie
	if tie then
		local jolt = max(0, len3(vx, vy, vz) / max(1, tie.mass) - 90) / 280
		for _, st in ipairs(tie.strands) do
			st.hp = st.hp - jolt
			if st.alive and st.hp <= 0 then st.alive = false tie.alive = tie.alive - 1 end
		end
	end
	piece.done, piece.time = false, min(piece.time, 0.4)
end

---------------------------------------------------------------------------------------------- explosions
-- kind = "mine" (on the floor) or "grenade"; d = game pixels from it. The number of fragment holes and where they go;
-- what the blast itself does to flesh and bone is C.blastWounds
function C.blast(kind, d, rng)
	if kind == "mine" then return d < 200 and floor(rng.range(3, 7) * (1 - d / 260)) + 1 or 0, "legs" end
	return d < 200 and floor(rng.range(5, 11) * (1 - d / 260)) + 1 or 0, "any"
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
			o.r = max(o.r, h.r)          -- the same place again: it does not grow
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
-- what the wound pixel shader works out, the same arithmetic (for the offline previews and tests): which of
-- 0 none, 1 soaked, 2 torn flesh, 3 the hole, 4 bone, the point (x, y, z) of the model at rest shows
local function hash(x, y, z)
	local s = math.sin(x * 12.9898 + y * 78.233 + z * 37.719) * 43758.5453
	return s - floor(s)
end
function C.code(holes, x, y, z, region)
	local n = hash(floor(x * 1.6), floor(y * 1.6), floor(z * 1.6))
		local best = 0
	for i = 1, #holes do
		local h = holes[i]
		if h.region == region then
			local rx, ry, rz = x - h.x, y - h.y, z - h.z
			local along = rx * h.ax + ry * h.ay + rz * h.az
			if abs(along) < max(2.2, h.r * 1.2) then
				local px, py, pz = rx - h.ax * along, ry - h.ay * along, rz - h.az * along
				local d = sqrt(px * px + py * py + pz * pz)
				local rag = d + (n - 0.5) * min(1.4, h.r * 0.45)
				local out = h.code == 2
				local code = 0
				if out and h.r > 2 and rag < h.r * 0.55 and n > 0.86 then code = 4
				elseif rag < h.r then code = 3
				elseif rag < h.r + (out and h.r * 0.3 or 0.2) then code = 2
				else          -- one solid run of blood under the hole, no specks
					local drip = sqrt(px * px + py * py + (pz < 0 and pz * 0.5 or pz * 1.5) ^ 2)
					if drip < h.r * (out and 1.6 or 1.2) + 0.25 then code = 1 end
				end
				if code > best then best = code end
			end
		end
	end
	return best
end
-- a stump cap (part 100 flesh, 101 bone at the middle)
function C.capCode(part, x, y, z)
	if part > 102.5 then return 0 end                  -- a shred that keeps its own colour
	if part > 101.5 then return 2 end                  -- raw flesh on a strand
	if part > 100.62 then return 4 end
	return hash(floor(x * 1.6), floor(y * 1.6), floor(z * 1.6)) > 0.5 and 3 or 2
end

-- the colours, off the game's own blood sprites (bs_effects death_1_blood, bs_objects blood_puddle); bone is assumed
C.COLOURS = {soak = {{46, 5, 5}, {66, 9, 9}, {88, 0, 28}}, flesh = {139, 0, 0}, meat = {178, 34, 28}, hole = {34, 4, 8}, bone = {196, 170, 150}, jelly = {206, 116, 116}}

return C
