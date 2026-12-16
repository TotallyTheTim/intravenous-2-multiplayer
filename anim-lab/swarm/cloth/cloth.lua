-- Gear that can come loose: plate carrier (straps), hats and headphones (clamped on), apron and tie (cloth that sways),
-- and weighted cloth on a hinge (open shirt and jacket fronts, hoods) that swings and falls open.
-- Visual only. The gear is part of the outfit mesh (its corners say which gear: u + 2 * gear, see build.py), so while
-- nothing is wrong it costs nothing and looks as before. Once something lets go, the body is drawn without that gear and
-- the gear is drawn from a few points of its own: verlet points with stretch limits, pushed off the body, as the bones
-- of a small mesh. What no longer hangs on anything falls and lies as its own object.
--   local Cloth = chunk("cloth.lua", U, log, NB)    Cloth.host({draw3d, makePair, show, release, toSheet, walled})
-- What hits him is read from the wounds module's state (U.wounds[goon]: holes on the body at rest, lost bones) and the
-- renderer's explosions (U.goons.blasts). Nothing of the game or of those modules is changed.
local U, log, NB = ...
local ffi = require("ffi")
local sqrt, abs, max, min, floor = math.sqrt, math.abs, math.max, math.min, math.floor
local C = {}

local STEP = 1 / 60
local GRAVITY = 600          -- px/s^2
local BUDGET = 8             -- rigs stepped with full physics in one frame; the rest only follow their bodies
local OBJECTS = 6            -- fallen things' pictures made again per frame, over all goons
local FLOOR = 0.7            -- how high a lying thing's points stay
C.BUDGET, C.GEARS = BUDGET, 11
local HIDE = 12              -- the renderer's gearHide[]: gear 0 (none) .. 11

---------------------------------------------------------------------------------------------- what the gear is
-- model coordinates: the body faces -y, +x is its left, z up (crown 51).
-- grid: panels of 2 columns (x = -half, +half) and the listed rows (z, top first) on the plane y.
-- hold: what keeps it on: points = {panel, row, column}, seg = where a bullet cuts it, r = how near counts
local function carrierHold(side, s)
	return {
		{name = "shoulder" .. side, points = {{1, 1, s}, {2, 1, s}}, r = 1.5,
			seg = {{(s * 2 - 3) * 3, -3.6, 37.5}, {(s * 2 - 3) * 3, -2, 41.5}, {(s * 2 - 3) * 3, 2, 41.5}, {(s * 2 - 3) * 3, 3.8, 37.5}}},
		{name = "side" .. side, points = {{1, 2, s}, {2, 2, s}}, r = 1.4,
			seg = {{(s * 2 - 3) * 4.6, -3.4, 32.6}, {(s * 2 - 3) * 5.4, 0.2, 32.6}, {(s * 2 - 3) * 4.6, 3.6, 32.6}}},
	}
end
local function holds(...)
	local out = {}
	for _, list in ipairs({...}) do for _, h in ipairs(list) do out[#out + 1] = h end end
	return out
end
local GEAR = {
	[1] = {name = "plate carrier", half = 4.4, rows = {39.6, 31.8}, panels = {-4.2, 4.6}, hold = holds(carrierHold("R", 1), carrierHold("L", 2)),
		least = 0.4, damp = 0.96, peel = 55, slack = 1.2, link = true, lean = 2.2, droop = 5.5},
	[2] = {name = "cap", rigid = true, points = {{3.3, 0.2, 48.2}, {-3.3, 0.2, 48.2}, {0, 3.4, 48.2}, {0, -5.6, 48.8}, {0, 0.2, 51.6}},
		grip = 1.0, head = 1.0, kick = 1.0},
	[3] = {name = "beanie", rigid = true, points = {{3.3, 0.2, 48}, {-3.3, 0.2, 48}, {0, 3.6, 48}, {0, -3.0, 48.6}, {0, 0.4, 51.4}},
		grip = 1.6, head = 0.55, kick = 0.6},
	[4] = {name = "chef hat", rigid = true, points = {{2.8, 0.2, 48.6}, {-2.8, 0.2, 48.6}, {0, 3.0, 49}, {0, -2.6, 49}, {0, 0.4, 54.6}},
		grip = 1.1, head = 1.0, kick = 0.9},
	[5] = {name = "headphones", rigid = true, points = {{4.3, 0.1, 47.3}, {-4.3, 0.1, 47.3}, {0, 1.5, 51.6}, {0, -1.5, 51.6}, {0, 0.1, 52.2}},
		grip = 1.08, head = 0.8, kick = 0.8},
	[8] = {name = "goggles", rigid = true, points = {{3.0, 0.1, 47.6}, {-3.0, 0.1, 47.6}, {0, 3.5, 47.6}, {0, -4.6, 47.4}, {0, -3.4, 48.6}},
		grip = 1.3, head = 0.8, kick = 0.8},
	[6] = {name = "apron", half = 4.2, rows = {39.2, 31.2, 19.0}, panels = {-4.0}, least = 0.35, damp = 0.95, peel = 25, slack = 0.3, sway = 2.2,
		hold = {{name = "neckR", points = {{1, 1, 1}}, r = 1.3, seg = {{-2.8, -3.6, 37.5}, {-2.8, -2.5, 40.5}}},
			{name = "neckL", points = {{1, 1, 2}}, r = 1.3, seg = {{2.8, -3.6, 37.5}, {2.8, -2.5, 40.5}}},
			{name = "waistR", points = {{1, 2, 1}}, r = 1.4, seg = {{-4.6, -3.4, 31.5}, {-5.2, 0.5, 31.5}}},
			{name = "waistL", points = {{1, 2, 2}}, r = 1.4, seg = {{4.6, -3.4, 31.5}, {5.2, 0.5, 31.5}}}}},
	[7] = {name = "tie", half = 0.8, rows = {41.4, 37.0, 33.0}, panels = {-4.0}, least = 0.6, damp = 0.93, peel = 10, slack = 0, sway = 1.8,
		hold = {{name = "knot", points = {{1, 1, 1}, {1, 1, 2}}, r = 0.9, seg = {{0, -3.4, 41.6}, {0, -3.8, 40}}}}},
	-- hinged cloth: how much a corner swings (weight below) and the angle it can reach, radians. flaps.py picks the same corners
	[9] = {name = "shirt front", flap = {wide = 4.9, top = 41.6, pivot = {4.3, -1.0}, max = 2.7, sag = 1.6}},
	[11] = {name = "jacket front", flap = {wide = 4.9, top = 37.5, pivot = {4.6, -0.8}, max = 1.9, sag = 1.2}},
	[10] = {name = "hood", flap = {hood = true, pivot = {0, 1.6, 42.6}, max = 1.3}},
}
C.GEAR = GEAR
-- the body it must stay out of: capsules between bone starts {bone, bone, radius}
local CAPSULES = {{"Hips", "Neck", 3.9}, {"UpperLeg.L", "LowerLeg.L", 2.5}, {"UpperLeg.R", "LowerLeg.R", 2.5}, {"LowerLeg.L", "Foot.L", 1.9},
	{"LowerLeg.R", "Foot.R", 1.9}}

---------------------------------------------------------------------------------------------- small maths
local rn = 12345
local function rnd(a, b) rn = (rn * 16807) % 2147483647 return a + (b - a) * rn / 2147483647 end
local function mulp(m, x, y, z)
	return m[1] * x + m[2] * y + m[3] * z + m[4], m[5] * x + m[6] * y + m[7] * z + m[8], m[9] * x + m[10] * y + m[11] * z + m[12]
end
local function unit(x, y, z)
	local l = sqrt(x * x + y * y + z * z)
	if l < 1e-6 then return 0, 0, 1, 0 end
	return x / l, y / l, z / l, l
end
local function dist(a, b) return sqrt((a[1] - b[1]) ^ 2 + (a[2] - b[2]) ^ 2 + (a[3] - b[3]) ^ 2) end
local function segDist(px, py, pz, a, b)
	local dx, dy, dz = b[1] - a[1], b[2] - a[2], b[3] - a[3]
	local l = dx * dx + dy * dy + dz * dz
	local k = l > 0 and max(0, min(1, ((px - a[1]) * dx + (py - a[2]) * dy + (pz - a[3]) * dz) / l)) or 0
	local x, y, z = a[1] + dx * k, a[2] + dy * k, a[3] + dz * k
	return sqrt((px - x) ^ 2 + (py - y) ^ 2 + (pz - z) ^ 2), x, y, z
end

-- between the frame a living goon's matrices are in (his sprite, turned) and the bodies' frame (x = -world x)
local function toBody(place, x, y, z)
	if not place then return x, y, z end
	local c, s = math.cos(place.rot), math.sin(place.rot)
	local a, b = -x - place.px + place.size / 2, y - place.py + place.size / 2
	return -(place.x + c * a - s * b), place.y + s * a + c * b, z
end
local function fromBody(place, x, y, z, cx, cy)
	if not place then return x - cx, y - cy, z end
	local c, s = math.cos(place.rot), math.sin(place.rot)
	local rx, ry = -x - place.x, y - place.y
	return -(c * rx + s * ry + place.px - place.size / 2), -s * rx + c * ry + place.py - place.size / 2, z
end
C.toBody, C.fromBody = toBody, fromBody

---------------------------------------------------------------------------------------------- the meshes
local models = {}            -- mesh file -> {index, rest, gear = {[id] = part}} or false
local FORMAT = {{"VertexPosition", "float", 3}, {"VertexNormal", "float", 3}, {"VertexTexCoord", "float", 2},
	{"BoneIndex", "float", 4}, {"BoneWeight", "float", 4}, {"PartId", "float", 1}}
local skel                   -- the player's bones: names and where each starts at rest
local function skeleton()
	if not skel then
		local s = loadstring(U.read("data/skel_p.lua"))()
		skel = {index = {}, heads = s.heads}
		for i, n in ipairs(s.names) do skel.index[n] = i end
	end
	return skel
end

-- the grid's points at rest, numbered panel by panel, row by row, column 1 (-x) then 2 (+x)
local function layout(G)
	local nodes = {}
	if G.rigid then
		for i, p in ipairs(G.points) do nodes[i] = {p[1], p[2], p[3]} end
		return nodes
	end
	for _, y in ipairs(G.panels) do
		for _, z in ipairs(G.rows) do
			nodes[#nodes + 1] = {-G.half, y, z}
			nodes[#nodes + 1] = {G.half, y, z}
		end
	end
	return nodes
end
local function number(G, panel, row, col) return (panel - 1) * #G.rows * 2 + (row - 1) * 2 + col end
-- which four points move a corner of the mesh, and how much (bilinear in its cell of the grid)
local function gridWeights(G, panel, x, z)
	local rows = G.rows
	local j = 1
	while j < #rows - 1 and z < rows[j + 1] do j = j + 1 end
	local u = max(-0.35, min(1.35, (x + G.half) / (2 * G.half)))
	local t = max(-0.6, min(1.6, (z - rows[j + 1]) / (rows[j] - rows[j + 1])))
	return {number(G, panel, j, 1), number(G, panel, j, 2), number(G, panel, j + 1, 1), number(G, panel, j + 1, 2)},
		{(1 - u) * t, u * t, (1 - u) * (1 - t), u * (1 - t)}
end

local function ramp(v) return v < 0 and 0 or v > 1 and 1 or v end
-- how much a corner of hinged cloth follows the hinge, 0..1 (flaps.py has the same numbers)
local function weight(F, x, y, z)
	if F.hood then return ramp((y - 0.4) / 3.2) end
	return ramp((F.wide - abs(x)) / 2.0) * ramp((0.2 - y) / 1.6) * ramp((F.top - z) / 5.0)
end
C.weight = weight

local function newMesh(data, count)
	if not love.graphics.newMesh then return nil end
	local m = love.graphics.newMesh(FORMAT, count, "triangles", "static")
	m:setVertices(data)
	return m
end

local function load(file, index)
	local M = models[file]
	if M ~= nil then return M or nil end
	models[file] = false
	local bytes = U.read("data/" .. file)
	local ib = index and U.read("data/" .. index)
	if not (bytes and ib) then return nil end
	local v, idx = ffi.cast("const float*", bytes), ffi.cast("const uint32_t*", ib)
	local nt = floor(#ib / 12)
	local lists = {}
	for t = 0, nt - 1 do
		local g = floor((v[idx[t * 3] * 17 + 6] + 0.5) * 0.5)
		if g > 0 and GEAR[g] then
			local l = lists[g]
			if not l then l = {} lists[g] = l end
			l[#l + 1] = t
		end
	end
	local S = skeleton()
	M = {gear = {}, ids = {}, count = 0, keep = {bytes, ib}}
	for g, list in pairs(lists) do
		local G = GEAR[g]
		if G.flap then
			local F = G.flap
			local n = #list * 3
			local data = love.data.newByteData(n * 68)
			local f = ffi.cast("float*", data:getFFIPointer())
			local bones, at = {}, {}                    -- body bones used, in palette order
			local function slot(b)
				if not at[b] then bones[#bones + 1] = b at[b] = #bones end
				return at[b] - 1
			end
			for _, t in ipairs(list) do
				for k = 0, 2 do
					local q = v + idx[t * 3 + k] * 17
					for j = 0, 3 do if q[12 + j] ~= 0 then slot(q[8 + j] + 1) end end
				end
			end
			local turn = #bones                         -- then: half L, full L, half R, full R
			for i, t in ipairs(list) do
				local cx = (v[idx[t * 3] * 17] + v[idx[t * 3 + 1] * 17] + v[idx[t * 3 + 2] * 17]) / 3
				local side = (cx >= 0 or F.hood) and 0 or 2
				for k = 0, 2 do
					local q, o = v + idx[t * 3 + k] * 17, f + ((i - 1) * 3 + k) * 17
					ffi.copy(o, q, 68)
					o[6] = q[6] - 2 * g
					local own = {}
					for j = 0, 3 do if q[12 + j] ~= 0 then own[#own + 1] = {slot(q[8 + j] + 1), q[12 + j]} end end
					table.sort(own, function(a, b) return a[2] > b[2] end)
					own[4] = nil
					local sum = 0
					for _, a in ipairs(own) do sum = sum + a[2] end
					local l = weight(F, q[0], q[1], q[2])
					local out = {}
					if l <= 0.5 then
						for _, a in ipairs(own) do out[#out + 1] = {a[1], a[2] / sum * (1 - 2 * l)} end
						out[#out + 1] = {turn + side, 2 * l}
					else
						out[1], out[2] = {turn + side, 2 - 2 * l}, {turn + side + 1, 2 * l - 1}
					end
					for j = 1, 4 do
						local a = out[j]
						o[7 + j], o[11 + j] = a and a[1] or 0, a and a[2] or 0
					end
				end
			end
			M.gear[g] = {id = g, G = G, flap = F, data = data, verts = n, mesh = newMesh(data, n), bones = bones, tris = #list}
			M.ids[#M.ids + 1] = g
			M.count = M.count + 1
		else
		local part = {id = g, G = G, rest = layout(G), tris = #list}
		local n = #list * 3
		local data = love.data.newByteData(n * 68)
		local f = ffi.cast("float*", data:getFFIPointer())
		for i, t in ipairs(list) do
			local panel = 1
			if G.panels and #G.panels == 2 then
				local y = (v[idx[t * 3] * 17 + 1] + v[idx[t * 3 + 1] * 17 + 1] + v[idx[t * 3 + 2] * 17 + 1]) / 3
				if y > 0.25 then panel = 2 end
			end
			for k = 0, 2 do
				local q, o = v + idx[t * 3 + k] * 17, f + ((i - 1) * 3 + k) * 17
				ffi.copy(o, q, 68)
				o[6] = q[6] - 2 * g
				local bones, w
				if G.rigid then bones, w = {1, 1, 1, 1}, {1, 0, 0, 0}
				else bones, w = gridWeights(G, panel, q[0], q[2]) end
				for j = 1, 4 do o[7 + j], o[11 + j] = bones[j] - 1, w[j] end
			end
		end
		part.data, part.verts = data, n
		part.mesh = newMesh(data, n)
		-- each point moves with the skin nearest to it (a hat: with the head)
		part.anchor = {}
		for i, p in ipairs(part.rest) do
			local best, at = 1e9, nil
			if G.rigid then
				part.anchor[i] = {{S.index.Head, 1}}
			else
				for _, t in ipairs(list) do
					for k = 0, 2 do
						local q = v + idx[t * 3 + k] * 17
						local d = (q[0] - p[1]) ^ 2 + (q[1] - p[2]) ^ 2 + (q[2] - p[3]) ^ 2
						if d < best then best, at = d, q end
					end
				end
				local a = {}
				for j = 0, 3 do if at[12 + j] > 0 then a[#a + 1] = {at[8 + j] + 1, at[12 + j]} end end
				part.anchor[i] = a
			end
		end
		-- how far each point is outside the body at rest: it is never pushed further out than that
		part.clear = {}
		for i, p in ipairs(part.rest) do
			part.clear[i] = {}
			for c, cap in ipairs(CAPSULES) do
				local d = segDist(p[1], p[2], p[3], S.heads[S.index[cap[1]]], S.heads[S.index[cap[2]]])
				part.clear[i][c] = min(cap[3], d)
			end
		end
		M.gear[g] = part
		M.ids[#M.ids + 1] = g
		M.count = M.count + 1
		end
	end
	table.sort(M.ids)
	models[file] = M
	return M
end
C.load = load

---------------------------------------------------------------------------------------------- state
U.cloth = U.cloth or setmetatable({}, {__mode = "k"})      -- goon -> state; kept across reloads
local S = U.cloth
local function now() return love.timer.getTime() end
local function state(goon)
	local s = S[goon]
	if not s then
		s = {rigs = {}, list = {}, flaps = {}, broken = {}, off = {}, seen = setmetatable({}, {__mode = "k"}), blasted = setmetatable({}, {__mode = "k"}), left = 0}
		S[goon] = s
	end
	return s
end

---------------------------------------------------------------------------------------------- where the body is
-- the skinned place of a rest point, in the bodies' frame
local function skinned(mats, place, anchor, p)
	local x, y, z = 0, 0, 0
	for _, a in ipairs(anchor) do
		local m = mats[a[1]]
		local px, py, pz = mulp(m, p[1], p[2], p[3])
		x, y, z = x + px * a[2], y + py * a[2], z + pz * a[2]
	end
	return toBody(place, x, y, z)
end
local function targets(rig, mats, place)
	for i, p in ipairs(rig.part.rest) do
		local t = rig.target[i]
		if not t then t = {} rig.target[i] = t end
		t[1], t[2], t[3] = skinned(mats, place, rig.part.anchor[i], p)
	end
end
local function capsules(s, mats, place)
	local S2 = skeleton()
	local out = s.caps or {}
	s.caps = out
	local function joint(name)
		local i = S2.index[name]
		local h = S2.heads[i]
		return {toBody(place, mulp(mats[i], h[1], h[2], h[3]))}
	end
	for c, cap in ipairs(CAPSULES) do out[c] = {joint(cap[1]), joint(cap[2])} end
	-- which way the chest faces
	local m = mats[S2.index.Chest]
	local ax, ay, az = toBody(place, 0, 0, 0)
	local bx, by, bz = toBody(place, -m[2], -m[6], -m[10])
	out.fx, out.fy, out.fz = unit(bx - ax, by - ay, bz - az)
	local h = mats[S2.index.Head]
	out.head = {toBody(place, mulp(h, 0, 0.2, 47.6))}
	return out
end

---------------------------------------------------------------------------------------------- rigs
local function link(rig, a, b, least, most)
	local d = dist(rig.part.rest[a], rig.part.rest[b])
	rig.sticks[#rig.sticks + 1] = {a, b, d * least, d * (most or 1)}
end
local function newRig(part, mats, place)
	local G = part.G
	local rig = {part = part, p = {}, was = {}, target = {}, sticks = {}, held = {}, broke = 0, still = 0, time = 0}
	targets(rig, mats, place)
	for i, t in ipairs(rig.target) do
		rig.p[i], rig.was[i] = {t[1], t[2], t[3]}, {t[1], t[2], t[3]}
	end
	if G.rigid then
		for a = 1, #part.rest do for b = a + 1, #part.rest do link(rig, a, b, 1, 1) end end
		return rig
	end
	for h, hold in ipairs(G.hold) do
		for _, q in ipairs(hold.points) do rig.held[number(G, q[1], q[2], q[3])] = h end
	end
	for panel = 1, #G.panels do
		for row = 1, #G.rows do
			link(rig, number(G, panel, row, 1), number(G, panel, row, 2), 0.8)
			if row < #G.rows then
				for col = 1, 2 do link(rig, number(G, panel, row, col), number(G, panel, row + 1, col), G.least) end
				link(rig, number(G, panel, row, 1), number(G, panel, row + 1, 2), G.least)
				link(rig, number(G, panel, row, 2), number(G, panel, row + 1, 1), G.least)
			end
		end
	end
	return rig
end

local function push(rig, i, vx, vy, vz)
	local w = rig.was[i]
	w[1], w[2], w[3] = w[1] - vx * STEP, w[2] - vy * STEP, w[3] - vz * STEP
end

local function drop(s, key)
	local rig = s.rigs[key]
	if rig.dropped then return end
	rig.dropped, rig.time, rig.still = true, 0, 0
	rig.held = {}
	local G = rig.part.G
	if G.link and G.panels and #G.panels == 2 then            -- front and back stay one thing
		for row = 1, #G.rows do
			for col = 1, 2 do link(rig, number(G, 1, row, col), number(G, 2, row, col), 0.3) end
		end
	end
end

-- one step of a rig's points
local function step(s, rig)
	local G, p, was, t = rig.part.G, rig.p, rig.was, rig.target
	local n = #p
	local damp = rig.dropped and 0.99 or G.damp or 0.99
	local caps = s.caps
	local slack = rig.broke > 0 and G.slack or 0
	for i = 1, n do
		local a, w = p[i], was[i]
		local h = rig.held[i]
		if h and not s.broken[rig.part.id .. ":" .. h] and slack <= 0 then
			w[1], w[2], w[3] = a[1], a[2], a[3]
			a[1], a[2], a[3] = t[i][1], t[i][2], t[i][3]
		else
			local vx, vy, vz = (a[1] - w[1]) * damp, (a[2] - w[2]) * damp, (a[3] - w[3]) * damp
			w[1], w[2], w[3] = a[1], a[2], a[3]
			a[1], a[2], a[3] = a[1] + vx, a[2] + vy, a[3] + vz - GRAVITY * STEP * STEP
			-- a strap that let go: what it held peels away from the body
			if h and s.broken[rig.part.id .. ":" .. h] and not rig.dropped and G.peel then
				local side = (G.panels[2] and i > n / 2) and -1 or 1
				a[1], a[2] = a[1] + caps.fx * side * G.peel * STEP * STEP, a[2] + caps.fy * side * G.peel * STEP * STEP
			end
		end
	end
	for _ = 1, G.rigid and 4 or 3 do
		for _, st in ipairs(rig.sticks) do
			local a, b = st[1], st[2]
			local u, v = p[a], p[b]
			local dx, dy, dz = v[1] - u[1], v[2] - u[2], v[3] - u[3]
			local d = sqrt(dx * dx + dy * dy + dz * dz)
			local want = d > st[4] and st[4] or d < st[3] and st[3] or nil
			if want and d > 1e-6 then
				local ha, hb = rig.held[a], rig.held[b]
				local fa = (ha and not s.broken[rig.part.id .. ":" .. ha]) and 0 or 1
				local fb = (hb and not s.broken[rig.part.id .. ":" .. hb]) and 0 or 1
				if fa + fb > 0 then
					local k = (d - want) / d / (fa + fb)
					u[1], u[2], u[3] = u[1] + dx * k * fa, u[2] + dy * k * fa, u[3] + dz * k * fa
					v[1], v[2], v[3] = v[1] - dx * k * fb, v[2] - dy * k * fb, v[3] - dz * k * fb
				end
			end
		end
		for i = 1, n do
			local a = p[i]
			local h = rig.held[i]
			local broken = h and s.broken[rig.part.id .. ":" .. h]
			-- still held but no longer tight (another strap went), or loose cloth that only sways
			if not rig.dropped and not broken and not G.rigid then
				local leash = h and slack or (G.sway and (G.sway + (rig.broke > 0 and 2 or 0)))
				if leash and leash > 0 then
					local dx, dy, dz = a[1] - t[i][1], a[2] - t[i][2], a[3] - t[i][3]
					local d = sqrt(dx * dx + dy * dy + dz * dz)
					if d > leash then
						local k = leash / d
						a[1], a[2], a[3] = t[i][1] + dx * k, t[i][2] + dy * k, t[i][3] + dz * k
					end
				end
			end
			if broken and not rig.dropped and G.lean then
				-- while the other side still holds, this side droops down along the body and does not fold out far
				local other = i % 2 == 1 and i + 1 or i - 1
				local o = rig.held[other]
				if o and not s.broken[rig.part.id .. ":" .. o] then
					local dx, dy = a[1] - t[i][1], a[2] - t[i][2]
					local d = sqrt(dx * dx + dy * dy)
					if d > G.lean then a[1], a[2] = t[i][1] + dx * G.lean / d, t[i][2] + dy * G.lean / d end
					if a[3] < t[i][3] - G.droop then a[3] = t[i][3] - G.droop end
				end
			end
			if caps and not (h and not broken and slack <= 0) then
				for c = 1, #CAPSULES do
					local r = G.rigid and CAPSULES[c][3] * 0.8 or rig.part.clear[i][c]
					local d, x, y, z = segDist(a[1], a[2], a[3], caps[c][1], caps[c][2])
					if d < r and d > 1e-4 then
						local k = r / d
						a[1], a[2], a[3] = x + (a[1] - x) * k, y + (a[2] - y) * k, z + (a[3] - z) * k
					end
				end
			end
			if a[3] < FLOOR then
				a[3] = FLOOR
				local w = was[i]
				w[1], w[2] = w[1] + (a[1] - w[1]) * 0.45, w[2] + (a[2] - w[2]) * 0.45        -- it drags
				if a[3] - w[3] < 0 then w[3] = a[3] + (a[3] - w[3]) * 0.2 end
			end
		end
	end
end

local function speed(rig)
	local fastest = 0
	for i, a in ipairs(rig.p) do
		local w = rig.was[i]
		fastest = max(fastest, (a[1] - w[1]) ^ 2 + (a[2] - w[2]) ^ 2 + (a[3] - w[3]) ^ 2)
	end
	return sqrt(fastest) / STEP
end

-- a matrix per point of the rig, for its mesh: carry the rest mesh to where the points are now
local function frames(rig, place, cx, cy)
	local G, rest = rig.part.G, rig.part.rest
	local at, out = {}, rig.mats or {}
	rig.mats = out
	for i, a in ipairs(rig.p) do at[i] = {fromBody(place, a[1], a[2], a[3], cx, cy)} end
	local function matrix(o, P, A, r)
		for k = 0, 2 do
			o[k * 4 + 1], o[k * 4 + 2], o[k * 4 + 3] = r[k * 3 + 1], r[k * 3 + 2], r[k * 3 + 3]
			o[k * 4 + 4] = P[k + 1] - (r[k * 3 + 1] * A[1] + r[k * 3 + 2] * A[2] + r[k * 3 + 3] * A[3])
		end
		o[13], o[14], o[15], o[16] = 0, 0, 0, 1
	end
	-- an orthonormal turn taking rest directions (a, b) to the current ones
	local function basis(ax, ay, az, bx, by, bz)
		ax, ay, az = unit(ax, ay, az)
		local d = ax * bx + ay * by + az * bz
		bx, by, bz = unit(bx - ax * d, by - ay * d, bz - az * d)
		return {ax, bx, ay * bz - az * by, ay, by, az * bx - ax * bz, az, bz, ax * by - ay * bx}
	end
	local function turnOf(now1, now2, rest1, rest2)
		local P, Q = basis(now1[1], now1[2], now1[3], now2[1], now2[2], now2[3]), basis(rest1[1], rest1[2], rest1[3], rest2[1], rest2[2], rest2[3])
		local r = {}
		for i = 0, 2 do
			for j = 0, 2 do r[i * 3 + j + 1] = P[i * 3 + 1] * Q[j * 3 + 1] + P[i * 3 + 2] * Q[j * 3 + 2] + P[i * 3 + 3] * Q[j * 3 + 3] end
		end
		return r
	end
	local function d(a, b) return {b[1] - a[1], b[2] - a[2], b[3] - a[3]} end
	if G.rigid then
		-- points 1,2 left and right, 3 and 4 behind and in front: one turn, from the first
		local r = turnOf(d(at[2], at[1]), d(at[4], at[3]), d(rest[2], rest[1]), d(rest[4], rest[3]))
		local mean, meanRest = {0, 0, 0}, {0, 0, 0}
		for i = 1, #at do
			for k = 1, 3 do mean[k], meanRest[k] = mean[k] + at[i][k] / #at, meanRest[k] + rest[i][k] / #at end
		end
		out[1] = out[1] or {}
		matrix(out[1], mean, meanRest, r)
	else
		for panel = 1, #G.panels do
			for row = 1, #G.rows do
				for col = 1, 2 do
					local i = number(G, panel, row, col)
					local up, down = row > 1 and number(G, panel, row - 1, col) or i, row < #G.rows and number(G, panel, row + 1, col) or i
					local l, rr = number(G, panel, row, 1), number(G, panel, row, 2)
					out[i] = out[i] or {}
					matrix(out[i], at[i], rest[i], turnOf(d(at[l], at[rr]), d(at[down], at[up]), d(rest[l], rest[rr]), d(rest[down], rest[up])))
				end
			end
		end
	end
	return out
end
C.frames = frames

---------------------------------------------------------------------------------------------- hinged cloth
-- one number per side: how far it has turned open. A damped spring towards where gravity would have it, kicked by what
-- the torso does (starts, stops, the fall and the landing).
local function direction(mats, place, i, x, y, z)
	local m = mats[i]
	local ax, ay, az = toBody(place, 0, 0, 0)
	local bx, by, bz = toBody(place, m[1] * x + m[2] * y + m[3] * z, m[5] * x + m[6] * y + m[7] * z, m[9] * x + m[10] * y + m[11] * z)
	return unit(bx - ax, by - ay, bz - az)
end
local function swing(s, part, mats, place, dt, D)
	local F = part.flap
	local f = s.flaps[part.id]
	if not f then
		f = {part = part, o = {0, 0}, v = {0, 0}, vary = {rnd(0.75, 1.1), rnd(0.75, 1.1)}, still = 1, left = 0, vel = {0, 0, 0}, acc = {0, 0, 0}}
		s.flaps[part.id] = f
	end
	if D and D.split then f.gone, f.still = true, 1 return end               -- cut in two: the halves keep it shut
	local S2 = skeleton()
	local chest = S2.index.Chest
	local x, y, z = toBody(place, mulp(mats[chest], 0, -3, 36))
	local p = f.pos
	f.pos = {x, y, z}
	if not p or (x - p[1]) ^ 2 + (y - p[2]) ^ 2 + (z - p[3]) ^ 2 > 196 then f.vel, f.acc, f.wait = {0, 0, 0}, {0, 0, 0}, 0 return end
	f.wait = (f.wait or 0) + dt
	f.move = f.move or {p[1], p[2], p[3]}
	if f.wait >= STEP * 0.95 then                       -- speed and jolt of the chest, over at least one step
		local vx, vy, vz = (x - f.move[1]) / f.wait, (y - f.move[2]) / f.wait, (z - f.move[3]) / f.wait
		f.acc = {(vx - f.vel[1]), (vy - f.vel[2]), (vz - f.vel[3])}        -- change of speed: a kick
		f.vel, f.move, f.wait = {vx, vy, vz}, {x, y, z}, 0
	end
	local ux, uy, uz = direction(mats, place, chest, 0, 0, 1)
	local fx, fy, fz = direction(mats, place, chest, 0, -1, 0)
	local lx, ly, lz = direction(mats, place, chest, 1, 0, 0)
	local lying = ramp((0.85 - abs(uz)) / 0.55)
	local going = sqrt(f.vel[1] ^ 2 + f.vel[2] ^ 2)
	local a = f.acc
	local jolt = min(140, sqrt(a[1] ^ 2 + a[2] ^ 2 + a[3] ^ 2))
	local n = 0
	f.left = min(f.left + dt, 3 * STEP)
	while f.left >= STEP do f.left, n = f.left - STEP, n + 1 end
	local moving = false
	for side = 1, F.hood and 1 or 2 do
		local sign = side == 1 and 1 or -1
		local target, kick
		if F.hood then
			target = lying * max(0, -fz) * 0.9 + min(0.2, going * 0.0012)            -- face down: it falls over the head
			kick = (a[1] * fx + a[2] * fy + a[3] * fz) * -0.012 + jolt * 0.006
		else
			local low = -(lz * sign)                                                 -- 1: this side is the lower one
			target = lying * max(0.45, min(1, 0.86 + 0.3 * low - 0.3 * max(0, -fz))) * f.vary[side]
			target = max(target, min(0.16, going * 0.0012) * f.vary[side])            -- on the move it flaps a little
			kick = -(a[1] * lx + a[2] * ly + a[3] * lz) * sign * 0.022 + jolt * 0.012 * f.vary[side]
		end
		local o, v = f.o[side], f.v[side]
		if n > 0 then v = v + max(-4, min(4, kick)) end
		f.target = f.target or {0, 0}
		f.target[side] = target
		for _ = 1, n do
			v = v + ((target - o) * 70 - v * 8) * STEP
			o = o + v * STEP
			if o < 0 then o, v = 0, -v * 0.3 elseif o > 1.15 then o, v = 1.15, -v * 0.3 end
		end
		f.o[side], f.v[side] = o, v
		if abs(v) > 0.06 or abs(o - target) > 0.03 then moving = true end
		kick = 0
	end
	f.acc = {0, 0, 0}
	f.still = moving and 0 or f.still + dt
	f.open = max(f.o[1], f.o[2]) > 0.035                  -- shut: it is drawn with the body, at no cost
end
-- the matrices of a hinged piece: the body bones it uses, then its turns
local function mul(a, b, out)
	for r = 0, 2 do
		for c = 1, 4 do
			out[r * 4 + c] = a[r * 4 + 1] * b[c] + a[r * 4 + 2] * b[4 + c] + a[r * 4 + 3] * b[8 + c] + (c == 4 and a[r * 4 + 4] or 0)
		end
	end
	out[13], out[14], out[15], out[16] = 0, 0, 0, 1
	return out
end
local turnM = {1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1}
local function palette(f, bones)
	local part, F = f.part, f.part.flap
	local out = f.mats or {}
	f.mats = out
	for i, b in ipairs(part.bones) do out[i] = bones[b] end
	local base = bones[skeleton().index[F.hood and "Chest" or "Spine"]]
	f.turns = f.turns or {{}, {}, {}, {}}
	local n = #part.bones
	for side = 1, F.hood and 1 or 2 do
		local sign = side == 1 and 1 or -1
		for k = 1, 2 do
			local open = f.o[side] * (k / 2)
			local a = F.max * open
			local c, sn = math.cos(a), math.sin(a * sign)
			local m = turnM
			if F.hood then                                -- about the line across the back of the neck
				local py, pz = F.pivot[2], F.pivot[3]
				sn = math.sin(a)
				m[1], m[2], m[3], m[4] = 1, 0, 0, 0
				m[5], m[6], m[7], m[8] = 0, c, -sn, py - (c * py - sn * pz)
				m[9], m[10], m[11], m[12] = 0, sn, c, pz - (sn * py + c * pz)
			else                                          -- about the side seam, and its weight drags it back
				local px, py = F.pivot[1] * sign, F.pivot[2]
				m[1], m[2], m[3], m[4] = c, -sn, 0, px - (c * px - sn * py)
				m[5], m[6], m[7], m[8] = sn, c, 0, py - (sn * px + c * py) + F.sag * open
				m[9], m[10], m[11], m[12] = 0, 0, 1, 0
			end
			local j = (side - 1) * 2 + k
			out[n + j] = mul(base, m, f.turns[j])
		end
	end
	if F.hood then out[n + 3], out[n + 4] = out[n + 1], out[n + 2] end
	for i = n + 5, #out do out[i] = nil end
	return out
end
C.palette = palette

---------------------------------------------------------------------------------------------- what lets go
local function rigOf(s, part, mats, place)
	local rig = s.rigs[part.id]
	if not rig then
		rig = newRig(part, mats, place)
		s.rigs[part.id] = rig
		s.list[#s.list + 1] = part.id
	end
	return rig
end

-- the hat (or headphones) leaves the head: (vx, vy, vz) in the bodies' frame
function C.knockOff(s, part, mats, place, vx, vy, vz)
	if s.off[part.id] then return false end
	s.off[part.id] = true
	local rig = rigOf(s, part, mats, place)
	rig.dropped, rig.time = true, 0
	if C.walled then                               -- a wall in the way: it does not sail through
		local x, y = -rig.p[1][1], rig.p[1][2]
		local l = sqrt(vx * vx + vy * vy)
		if l > 1 and C.walled(x, y, x - vx / l * 45, y + vy / l * 45) then vx, vy = -vx * 0.2, -vy * 0.2 end
	end
	local spin = rnd(-55, 55)
	for i = 1, #rig.p do
		local q = rig.part.rest[i]
		push(rig, i, vx + rnd(-6, 6) - (q[2] - 0.2) * spin * 0.1, vy + rnd(-6, 6) + q[1] * spin * 0.1, vz - (q[2] - 0.2) * spin * 0.35)
	end
	return true
end

-- one strap or tie is cut. (vx, vy, vz): the shove that goes with it
function C.cut(s, part, h, mats, place, vx, vy, vz)
	local key = part.id .. ":" .. h
	if s.broken[key] then return false end
	s.broken[key] = true
	local rig = rigOf(s, part, mats, place)
	rig.broke, rig.still, rig.time = rig.broke + 1, 0, 0
	for _, q in ipairs(part.G.hold[h].points) do
		push(rig, number(part.G, q[1], q[2], q[3]), vx or 0, vy or 0, vz or 0)
	end
	if rig.broke >= #part.G.hold then
		s.off[part.id] = true
		drop(s, part.id)
	end
	return true
end

-- a hole on the body at rest (as the wounds module keeps them): does it cut a strap or hit a hat
local function struck(s, M, h, mats, place)
	local S2 = skeleton()
	for _, id in ipairs(M.ids) do
		local part = M.gear[id]
		local G = part.G
		if not G.flap and not s.off[id] and not (G.rigid and s.headGone) then
			if G.rigid then
				if h.region == 2 and h.z > 45.2 and rnd(0, 1) < G.head then
					local m = mats[S2.index.Head]
					local ax, ay, az = toBody(place, 0, 0, 0)
					local bx, by, bz = toBody(place, m[1] * h.ax + m[2] * h.ay + m[3] * h.az, m[5] * h.ax + m[6] * h.ay + m[7] * h.az, 0)
					local dx, dy = unit(bx - ax, by - ay, bz - az)
					local v = rnd(45, 85) * G.kick
					C.knockOff(s, part, mats, place, dx * v, dy * v, rnd(60, 110) * G.kick)
				end
			else
				for i, hold in ipairs(G.hold) do
					local reach = hold.r + min(h.r, 3) * 0.6
					for k = 1, #hold.seg - 1 do
						if segDist(h.x, h.y, h.z, hold.seg[k], hold.seg[k + 1]) < reach then
							C.cut(s, part, i, mats, place, rnd(-12, 12), rnd(-12, 12), rnd(-5, 15))
							break
						end
					end
				end
			end
		end
	end
end

local function blasts(s, M, goon, mats, place)
	local list = U.goons and U.goons.blasts
	if not list or not list[1] then return end
	local t = now()
	for _, b in ipairs(list) do
		if not s.blasted[b] and t - b.t < 0.6 then
			s.blasted[b] = true
			local m = mats[skeleton().index.Chest]
			local x, y = toBody(place, mulp(m, 0, 0, 36))
			x = -x
			local d = sqrt((x - b.x) ^ 2 + (y - b.y) ^ 2)
			if d < 160 and not (C.walled and C.walled(b.x, b.y, x, y)) then
				local k = 1 - d / 160
				local ux, uy = -(x - b.x) / max(d, 1), (y - b.y) / max(d, 1)         -- away, in the bodies' frame
				for _, id in ipairs(M.ids) do
					local part = M.gear[id]
					if part.flap then
						local f = s.flaps[id]
						if f then
							for side = 1, 2 do f.v[side] = f.v[side] + k * rnd(4, 9) end
							f.still = 0
						end
					elseif not s.off[id] then
						if part.G.rigid then
							if not s.headGone and k * rnd(0.6, 1.6) > 0.25 * part.G.grip then
								C.knockOff(s, part, mats, place, ux * 170 * k, uy * 170 * k, 90 + 110 * k)
							end
						else
							for i = 1, #part.G.hold do
								if rnd(0, 1) < k * 0.75 then C.cut(s, part, i, mats, place, ux * 60 * k, uy * 60 * k, 40 * k) end
							end
						end
					end
				end
				for _, rig in pairs(s.rigs) do
					for i = 1, #rig.p do push(rig, i, ux * 70 * k, uy * 70 * k, 50 * k) end
					rig.still, rig.time = 0, 0
				end
			end
		end
	end
end

-- a falling head that stops hard shakes the hat off: the change of its speed against the clamp
local RAG = 1 / 120              -- the ragdoll's own step
C.CLAMP = 55                   -- px/s of head speed lost from one frame to the next, times the gear's grip
local function impacts(s, M, body, mats, dt)
	local head = body.rag.p and body.rag.p.head
	local was = body.rag.was and body.rag.was.head
	if not (head and was) then return end
	s.since = (s.since or 0) + dt
	if s.rag == body.rag and s.since < 0.0155 then return end
	s.since = 0
	local vx, vy, vz = (head[1] - was[1]) / RAG, (head[2] - was[2]) / RAG, (head[3] - was[3]) / RAG
	local old = s.headv
	s.headv = {vx, vy, vz}
	if not old or s.rag ~= body.rag then s.rag = body.rag return end
	local jolt = sqrt((vx - old[1]) ^ 2 + (vy - old[2]) ^ 2 + (vz - old[3]) ^ 2)
	s.jolt = max(s.jolt or 0, jolt)
	for _, id in ipairs(M.ids) do
		local part = M.gear[id]
		if part.G.rigid and not s.off[id] and not s.headGone and jolt > C.CLAMP * part.G.grip then
			local ux, uy = unit(old[1], old[2], 0)                    -- it goes on the way the head was going
			local v = rnd(30, 75) * part.G.kick
			C.knockOff(s, part, mats, nil, old[1] * 0.8 + ux * v + rnd(-12, 12), old[2] * 0.8 + uy * v + rnd(-12, 12), abs(old[3]) * 0.25 + rnd(45, 80))
		end
	end
end

---------------------------------------------------------------------------------------------- once per drawn frame
local window, stepped = 0, 0
C.stats = {rigs = 0, steps = 0, skipped = 0}
-- before a goon or a body is drawn (after the wounds have had their say). place + mats = a living one's pose,
-- body = his ragdoll record once he is down
function C.update(goon, rig, place, mats, body)
	local model = rig.model
	if not (model and model.index) then return end
	local M = load(model.file, model.index)
	if not M or M.count == 0 then return end
	local s = state(goon)
	s.M, s.rigModel, s.place = M, model, place
	local t = now()
	local dt = min(0.05, s.t and t - s.t or STEP)
	s.t = t
	local w = U.wounds and U.wounds[goon]
	local D = w and w.D
	-- a head that came off takes its hat along (the piece is drawn with it)
	s.headGone = D and D.lost and D.lost[skeleton().index.Head] or false
	if w then
		for _, h in ipairs(w.holes) do
			if not s.seen[h] then
				s.seen[h] = true
				struck(s, M, h, mats, place)
			end
		end
	end
	blasts(s, M, goon, mats, place)
	local dying = body and not body.rag.done
	if body and not goon.carried then impacts(s, M, body, mats, dt) end
	for _, id in ipairs(M.ids) do
		local part = M.gear[id]
		local r = s.rigs[id]
		if part.flap then swing(s, part, mats, place, dt, D) end
		if D and D.split and r and not r.dropped and not part.G.rigid then s.off[id] = true drop(s, id) end     -- cut in two: it falls
		if not r and dying and part.G.sway then rigOf(s, part, mats, place) end
	end
	if not s.list[1] then return end

	local any = false
	for _, id in ipairs(s.list) do
		if not s.off[id] then any = true end
	end
	if any then capsules(s, mats, place) end
	if t - window > 1 / 90 then window, stepped = t, 0 C.stats.steps, C.stats.skipped = 0, 0 end
	s.left = min(s.left + dt, 3 * STEP)
	local n = 0
	while s.left >= STEP do s.left, n = s.left - STEP, n + 1 end
	for _, id in ipairs(s.list) do
		local r = s.rigs[id]
		if not r.dropped then
			local old = r.target[1] and {r.target[1][1], r.target[1][2], r.target[1][3]}
			targets(r, mats, place)
			local dx, dy, dz = r.target[1][1] - old[1], r.target[1][2] - old[2], r.target[1][3] - old[3]
			local moved = sqrt(dx * dx + dy * dy + dz * dz)
			if moved > 14 or (stepped >= BUDGET) then              -- he was put elsewhere, or no time left: it goes with him
				for i, a in ipairs(r.p) do
					local q = r.was[i]
					a[1], a[2], a[3], q[1], q[2], q[3] = a[1] + dx, a[2] + dy, a[3] + dz, q[1] + dx, q[2] + dy, q[3] + dz
				end
			end
			if moved > 0.05 and moved <= 14 then r.still = 0 end
			if stepped < BUDGET then
				if n > 0 and r.still < 0.6 then
					stepped = stepped + 1
					C.stats.steps = C.stats.steps + n
					for _ = 1, n do step(s, r) end
					r.still = speed(r) < 2.5 and r.still + n * STEP or 0
				end
			else
				C.stats.skipped = C.stats.skipped + 1
			end
			-- what is still tight on him is exactly where he is, also on frames without a step
			if not (r.broke > 0 and (r.part.G.slack or 0) > 0) then
				for i, h in pairs(r.held) do
					if not s.broken[id .. ":" .. h] then
						local a, to = r.p[i], r.target[i]
						a[1], a[2], a[3] = to[1], to[2], to[3]
					end
				end
			end
		end
	end
end

-- is something of his still moving (a settled body must be drawn again)
function C.busy(goon)
	local s = S[goon]
	if not s then return false end
	for _, f in pairs(s.flaps) do
		if f.still < 0.5 then return true end
	end
	for _, id in ipairs(s.list) do
		local r = s.rigs[id]
		if not s.off[id] and r.still < 0.6 then return true end
	end
	return false
end

---------------------------------------------------------------------------------------------- drawing
local hidden = {}
for i = 1, HIDE do hidden[i] = 0 end
local function hide(s, offOnly)
	local shader = U.geometry
	if not (shader and shader:hasUniform("gearHide")) then return end
	for i = 2, HIDE do
		local id = i - 1
		local gone = false
		if s then
			local f = s.flaps[id]
			if offOnly then gone = s.off[id] or false
			else gone = s.rigs[id] ~= nil or (f ~= nil and f.open and not f.gone) or false end
		end
		hidden[i] = gone and 1 or 0
	end
	shader:send("gearHide", unpack(hidden))
end
-- for what else is drawn of him (severed pieces): without the gear he has lost. No argument: show all again
function C.mask(goon) hide(goon and S[goon], true) end

-- the loose pieces as they are now, each with the matrices to draw it with
local function loose(s, bones, place, cx, cy)
	local out = {}
	for _, id in ipairs(s.list) do
		local r = s.rigs[id]
		if not s.off[id] then out[#out + 1] = {r.part.mesh, frames(r, place, cx, cy)} end
	end
	for _, f in pairs(s.flaps) do
		if f.open and not f.gone then out[#out + 1] = {f.part.mesh, palette(f, bones)} end
	end
	return out
end

-- what draw3d takes as extra.wound: the wounds' own drawing (or the whole model) without the loose gear, then the loose
-- gear where it is now. bones = the matrices the body is drawn with; cx, cy = a ragdoll picture's middle
function C.wrap(goon, wound, bones, cx, cy)
	local s = S[goon]
	if not s then return wound end
	local any = s.list[1] ~= nil
	for _, f in pairs(s.flaps) do any = any or (f.open and not f.gone) end
	if not any then return wound end
	local place = s.place
	local parts
	return {
		geometry = function(shader, model)
			hide(s)
			if wound then wound.geometry(shader, model) else love.graphics.draw(model.mesh) end
			hide(nil)
			parts = loose(s, bones, place, cx or 0, cy or 0)
			for _, p in ipairs(parts) do
				shader:send("bones", "row", unpack(p[2]))
				love.graphics.draw(p[1])
			end
			shader:send("bones", "row", unpack(bones))
		end,
		paint = function(B, size, used)
			if not wound then return end
			-- the wounds paint their holes by the rest mesh: draw the loose pieces into that pass too, after its first mesh
			local draw, first = love.graphics.draw, true
			love.graphics.draw = function(what, ...)
				draw(what, ...)
				if first and parts and what.typeOf and what:typeOf("Mesh") then
					first = false
					local mark = love.graphics.getShader()
					if mark then
						for _, p in ipairs(parts) do
							mark:send("bones", "row", unpack(p[2]))
							draw(p[1])
						end
						mark:send("bones", "row", unpack(used))
					end
				end
			end
			local ok, err = pcall(wound.paint, B, size, used)
			love.graphics.draw = draw
			if not ok then error(err) end
		end,
	}
end

---------------------------------------------------------------------------------------------- what has fallen
local H
function C.host(h) H, C.walled = h, h.walled end
local PS, COLS = 64, 8
local sheet, one, quads
local cells, pair, level = 0, nil, nil
local drawnAt, drawn = 0, 0
local identity = {}
for i = 1, NB do identity[i] = {1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1} end
local function canvases()
	if sheet then return end
	sheet = U.clothSheet or love.graphics.newCanvas(PS * COLS, PS * COLS, {format = "rgba8", dpiscale = 1, msaa = 0})
	sheet:setFilter("nearest", "nearest")
	one = love.graphics.newCanvas(PS, PS, {format = "rgba8", dpiscale = 1, msaa = 0})
	one:setFilter("nearest", "nearest")
	U.clothSheet = sheet
	quads = {}
	for i = 1, COLS * COLS do quads[i] = love.graphics.newQuad((i - 1) % COLS * PS, floor((i - 1) / COLS) * PS, PS, PS, PS * COLS, PS * COLS) end
end

-- one fallen thing: its points stepped until it lies still
function C.fall(s, r, dt)
	r.left = min((r.left or 0) + dt, 3 * STEP)
	local moved = false
	while r.left >= STEP and not r.done do
		r.left = r.left - STEP
		step(s, r)
		moved = true
		r.time = r.time + STEP
		r.still = speed(r) < 3 and r.still + STEP or 0
		if r.still > 0.25 or r.time > 4 then r.done = true end
	end
	return moved
end

-- after the goon's own picture has been shown. av = his avatar, anim = his picture animation
function C.objects(av, anim)
	local goon = av.owner
	local s = S[goon]
	if not (H and s) then return end
	local rig
	for _, id in ipairs(s.list) do
		if s.off[id] then rig = true end
	end
	if not rig then return end
	canvases()
	local lv = game.playerActor and game.playerActor:getAvatar()
	if not pair or level ~= lv then
		pair = H.makePair("um_cloth3d_" .. (U.woundGen or 0) .. "_" .. tostring(floor(now() * 1000)), sheet, anim)
		pair.image, level = sheet, lv
	end
	local t = now()
	if t - drawnAt > 1 / 90 then drawnAt, drawn = t, 0 end
	for _, id in ipairs(s.list) do
		local r = s.rigs[id]
		if s.off[id] then
			if not r.av then
				cells = cells % (COLS * COLS) + 1
				r.cell = cells
				r.av = {owner = {carried = false, getRenderHeight = function() return goon:getRenderHeight() - 1 end},
					addShadowSpritebatch = function(_, b) av:addShadowSpritebatch(b) end, removeShadowSpritebatch = function() end}
				r.dirty = true
			end
			if not r.done and C.fall(s, r, love.timer.getDelta()) then r.dirty = true end
			if r.dirty and (drawn < OBJECTS or not r.cx) then
				drawn = drawn + 1
				local x, y = 0, 0
				for _, a in ipairs(r.p) do x, y = x + a[1] / #r.p, y + a[2] / #r.p end
				r.cx, r.cy = floor(x + 0.5), floor(y + 0.5)
				local mats = frames(r, nil, r.cx, r.cy)
				H.draw3d(identity, one, s.rigModel, PS, 4, {down = true, wound = {
					geometry = function(shader)
						hide(nil)
						shader:send("bones", "row", unpack(mats))
						love.graphics.draw(r.part.mesh)
					end,
					paint = function() end,
				}})
				H.toSheet(sheet, PS, COLS, r.cell, one)
				r.dirty = false
			end
			if r.cx then H.show(r.av, pair, quads[r.cell], -r.cx, r.cy, 0, PS / 2, PS / 2, 1, goon:getRenderHeight() - 1) end
		end
	end
end

function C.release(av)
	local s = av.owner and S[av.owner]
	if not (H and s) then return end
	for _, id in ipairs(s.list) do
		local r = s.rigs[id]
		if r.av then H.release(r.av) r.av, r.dirty = nil, true end
	end
end

C.state = function(goon) return S[goon] end
return C
