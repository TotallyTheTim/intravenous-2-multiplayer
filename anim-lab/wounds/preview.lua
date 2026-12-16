-- renders wounded bodies with the real wound_core and a copy of the shader arithmetic. Writes raw RGB + a list
local H = assert(loadfile(arg[1] .. "/harness.lua"))()
local C, M, R = H.C, H.M, H.R
local ffi, bit = require("ffi"), require("bit")
local out = arg[2]
local look, meta = H.look, H.meta
local mi = M.v
local floor, max, min, sqrt, abs = math.floor, math.max, math.min, math.sqrt, math.abs
-- tilt: turns the view so the front of a standing body shows (close-ups)
local function view(mats, tilt, yaw)
	local c, s = math.cos(tilt), math.sin(tilt)
	local cy, sy = math.cos(yaw or 0), math.sin(yaw or 0)
	local out_ = {}
	for b = 1, #mats do
		local m, o = mats[b], {0,0,0,0, 0,0,0,0, 0,0,0,0, 0,0,0,1}
		for col = 0, 3 do
			local x, y, z = m[col + 1], m[4 + col + 1], m[8 + col + 1]
			if col == 3 then z = z - 28 end
			x, y = cy * x - sy * y, sy * x + cy * y
			o[col + 1] = x
			o[4 + col + 1] = c * y - s * z
			o[8 + col + 1] = s * y + c * z
		end
		out_[b] = o
	end
	return out_
end
-- one mesh into the sample buffers. get(t, k) = float offset source and index
local function raster(B, src, tris, nt, idx, mats, holes, skip, isCap)
	local n, size, SS = B.n, B.size, B.ss
	for i = 0, nt - 1 do
		local t = tris and tris[i + 1] or i
		if not (skip and skip[t]) then
			local P = {}
			for k = 0, 2 do
				local o
				if isCap then o = (t * 3 + k) * 17 else o = C.vert(M, t, k) end
				local x, y, z = src[isCap and o + 1 or o], src[isCap and o + 2 or o + 1], src[isCap and o + 3 or o + 2]
				local g = isCap and function(j) return src[o + j + 1] end or function(j) return src[o + j] end
				local px, py, pz, nx, ny, nz = 0, 0, 0, 0, 0, 0
				for j = 0, 3 do
					local w = g(12 + j)
					if w > 0 then
						local m = mats[g(8 + j) + 1]
						px = px + w * (m[1] * x + m[2] * y + m[3] * z + m[4]); py = py + w * (m[5] * x + m[6] * y + m[7] * z + m[8]); pz = pz + w * (m[9] * x + m[10] * y + m[11] * z + m[12])
						local a, b2, c2 = g(3), g(4), g(5)
						nx = nx + w * (m[1] * a + m[2] * b2 + m[3] * c2); ny = ny + w * (m[5] * a + m[6] * b2 + m[7] * c2); nz = nz + w * (m[9] * a + m[10] * b2 + m[11] * c2)
					end
				end
				P[k] = {(-px + size / 2) * SS - 0.5, (size / 2 + py) * SS - 0.5, pz, -nx, -ny, nz, x, y, z, g(6), g(16)}
			end
			local a, b, c = P[0], P[1], P[2]
			local den = (b[2] - c[2]) * (a[1] - c[1]) + (c[1] - b[1]) * (a[2] - c[2])
			if abs(den) > 1e-9 then
				local x0, x1 = max(0, math.ceil(min(a[1], b[1], c[1]))), min(n - 1, floor(max(a[1], b[1], c[1])))
				local y0, y1 = max(0, math.ceil(min(a[2], b[2], c[2]))), min(n - 1, floor(max(a[2], b[2], c[2])))
				for gy = y0, y1 do for gx = x0, x1 do
					local u = ((b[2] - c[2]) * (gx - c[1]) + (c[1] - b[1]) * (gy - c[2])) / den
					local v = ((c[2] - a[2]) * (gx - c[1]) + (a[1] - c[1]) * (gy - c[2])) / den
					local w = 1 - u - v
					if u >= -1e-5 and v >= -1e-5 and w >= -1e-5 then
						local at = gy * n + gx
						local z = u * a[3] + v * b[3] + w * c[3]
						if z >= B.z[at] - 1e-4 then
							B.z[at] = z
							local nx, ny, nz = u * a[4] + v * b[4] + w * c[4], u * a[5] + v * b[5] + w * c[5], u * a[6] + v * b[6] + w * c[6]
							local l = sqrt(nx * nx + ny * ny + nz * nz) + 1e-9
							B.nx[at], B.ny[at], B.nz[at] = nx / l, ny / l, nz / l
							B.mat[at] = floor(a[10] * 16)
							local part = floor(a[11] + 0.5)
							B.part[at] = part
							local rx, ry, rz = u * a[7] + v * b[7] + w * c[7], u * a[8] + v * b[8] + w * c[8], u * a[9] + v * b[9] + w * c[9]
							local pf = u * a[11] + v * b[11] + w * c[11]
							if pf > 99.5 then B.code[at] = C.capCode(pf, rx, ry, rz)
							elseif holes and holes[1] then B.code[at] = C.code(holes, rx, ry, rz, M.region[part + 1] or 1)
							else B.code[at] = 0 end
						end
					end
				end end
			end
		end
	end
end
local function buffers(size, ss)
	local n = size * ss
	local B = {size = size, ss = ss, n = n}
	B.z = ffi.new("float[?]", n * n) B.nx = ffi.new("float[?]", n * n) B.ny = ffi.new("float[?]", n * n) B.nz = ffi.new("float[?]", n * n)
	B.mat = ffi.new("int[?]", n * n) B.part = ffi.new("int[?]", n * n) B.code = ffi.new("int[?]", n * n)
	for i = 0, n * n - 1 do B.z[i] = -1e9 end
	return B
end
local function rebound(D)
	if not (D and D.breaks and D.breaks[1]) then return M.v end
	local f = ffi.new("float[?]", M.nv * 17)
	ffi.copy(f, M.v, M.nv * 68)
	C.rebind(D, f, M.nv)
	return f
end
-- things = {{mats, holes, D, only, caps}}
local function scene(size, ss, things)
	local B = buffers(size, ss)
	for _, t in ipairs(things) do
		raster(B, rebound(t.D), t.only, t.only and #t.only or M.nt, M.idx, t.mats, t.holes, not t.only and t.D and t.D.gone, false)
		local caps = t.caps or t.D and t.D.caps
		if caps and caps[1] then
			local f = ffi.new("float[?]", #caps + 1)
			for i = 1, #caps do f[i] = caps[i] end
			raster(B, f, nil, #caps / 51, nil, t.mats, t.holes, nil, true)
		end
	end
	return B
end
local K = C.COLOURS
local L = {meta.light[1], meta.light[2], meta.light[3]}
do local l = sqrt(L[1]^2 + L[2]^2 + L[3]^2) for i = 1, 3 do L[i] = L[i] / l end end
local outline = look.outline or meta.outline
-- the game view: shrink, shade, paint the wounds, border (as renderer.lua and wound_gfx.lua)
local function pixel(B, down, mid)
	local S, n = B.size, B.n
	local px = {}
	for y = 0, S - 1 do for x = 0, S - 1 do
		local mats, parts, codes = {}, {}, {0,0,0,0,0}
		local h, count, nx, ny, nz = 0, 0, 0, 0, 0
		for j = 0, 3 do for i = 0, 3 do
			local at = (y * 4 + j) * n + x * 4 + i
			if B.z[at] > -1e8 then
				count = count + 1
				mats[B.mat[at]] = (mats[B.mat[at]] or 0) + 1
				parts[B.part[at]] = (parts[B.part[at]] or 0) + 1
				h = h + B.z[at] nx, ny, nz = nx + B.nx[at], ny + B.ny[at], nz + B.nz[at]
				codes[B.code[at] + 1] = codes[B.code[at] + 1] + 1
			end
		end end
		if count > 0 then
			local m, mc, q, qc = 0, 0, 0, 0
			for k, c in pairs(mats) do if c > mc or c == mc and k < m then m, mc = k, c end end
			for k, c in pairs(parts) do if c > qc or c == qc and k < q then q, qc = k, c end end
			local l = sqrt(nx*nx + ny*ny + nz*nz) + 1e-9
			px[y * S + x] = {m = m + 1, q = q, h = h / count, nx = nx / l, ny = ny / l, nz = nz / l, cover = count / 16, codes = codes}
		end
	end end
	local function on(x, y) local p = x >= 0 and y >= 0 and x < S and y < S and px[y * S + x] if p and p.cover >= (p.m == 1 and meta.skinCover or meta.cover) - 0.001 then return p end end
	local col = {}
	local cuts = down and look.cutsDown or look.cuts
	for y = 0, S - 1 do for x = 0, S - 1 do
		local p = on(x, y)
		if p then
			local near = -1000
			for dy = -2, 2 do for dx = -2, 2 do local b = px[(y+dy) * S + x + dx] if b then near = max(near, b.h) end end end
			local lam = max(0, min(1, p.nx * L[1] + p.ny * L[2] + p.nz * L[3]))
			local light = lam ^ meta.power - meta.ao * max(0, min(1, (near - p.h - 1.5) / 9)) + meta.lift * max(-1, min(1, (p.h - mid) / 8)) + 0.1
			local m = p.m
			if not look.ramps[m] then m = 1 end
			local level = 0
			for i = 1, 4 do if light >= (cuts[m] or cuts[1])[i] then level = level + 1 end end
			for _, d in ipairs({{1,0},{0,1},{-1,0},{0,-1}}) do
				local b = px[(y+d[2]) * S + x + d[1]]
				if b and b.q ~= p.q and b.h > p.h + meta.line then level = max(level - floor(look.drop or meta.drop), 0) break end
			end
			local c = look.ramps[m][level + 1]
			local cd = p.codes
			local n1, n2, n3, n4 = cd[2], cd[3], cd[4], cd[5]
			if n3 >= 3 then c = K.hole elseif n4 >= 3 then c = K.bone elseif n2 + n3 >= 4 then c = K.flesh
			elseif n1 + n2 + n3 + n4 >= 6 then local lu = (c[1] * 0.3 + c[2] * 0.59 + c[3] * 0.11) / 255 c = K.soak[lu < 0.16 and 1 or lu < 0.38 and 2 or 3] end
			col[y * S + x] = {c[1], c[2], c[3], m = p.m, cover = p.cover}
		end
	end end
	local img = ffi.new("uint8_t[?]", S * S * 4)
	for y = 0, S - 1 do for x = 0, S - 1 do
		local c = col[y * S + x]
		local set
		if c then
			local edge = not (col[y*S+x+1] and col[y*S+x-1] and col[(y+1)*S+x] and col[(y-1)*S+x])
			set = (c.m ~= 1 and c.cover < meta.rimHalf and edge) and outline or c
		else
			for _, d in ipairs({{1,0},{0,1},{-1,0},{0,-1}}) do
				local b = x + d[1] >= 0 and x + d[1] < S and col[(y+d[2]) * S + x + d[1]]
				if b and b.m ~= 1 then set = outline break end
			end
		end
		if set then local o = (y * S + x) * 4 img[o], img[o+1], img[o+2], img[o+3] = set[1], set[2], set[3], 255 end
	end end
	return img, S
end
-- the smooth close-up: full shading per sample, blended ramps
local function smooth(B)
	local n = B.n
	local img = ffi.new("uint8_t[?]", n * n * 4)
	for i = 0, n * n - 1 do
		if B.z[i] > -1e8 then
			local m = B.mat[i] + 1
			local ramp = look.ramps[m] or look.ramps[1]
			local light = max(0, min(1, B.nx[i] * 0.15 + B.ny[i] * -0.35 + B.nz[i] * 0.92))
			local f = 0.6 + light * 2.9
			local a = max(0, min(3, floor(f)))
			local k = f - a
			local c, d = ramp[a + 1], ramp[a + 2]
			local r, g, b = c[1] + (d[1] - c[1]) * k, c[2] + (d[2] - c[2]) * k, c[3] + (d[3] - c[3]) * k
			local code = B.code[i]
			local s = 0.55 + 0.6 * light
			if code == 3 then r, g, b = K.hole[1], K.hole[2], K.hole[3]
			elseif code == 4 then r, g, b = K.bone[1] * s, K.bone[2] * s, K.bone[3] * s
			elseif code == 2 then r, g, b = K.flesh[1] * s * 1.1, K.flesh[2] * s, K.flesh[3] * s
			elseif code == 1 then r, g, b = r * 0.2 + K.soak[3][1] * 0.8 * s, g * 0.2 + K.soak[3][2] * s, b * 0.2 + K.soak[3][3] * 0.8 * s end
			img[i*4], img[i*4+1], img[i*4+2], img[i*4+3] = min(255, r), min(255, g), min(255, b), 255
		end
	end
	return img, n
end
local index = {}
local function save(name, img, w)
	local f = assert(io.open(out .. "/" .. name .. ".rgba", "wb"))
	f:write(ffi.string(img, w * w * 4)) f:close()
	index[#index + 1] = name .. " " .. w
end
local idle = H.idle()
-- front (close) view: the model faces -y, the camera tips to look at its front
local function close(name, holes, D, mats, yaw, tilt)
	save(name, smooth(scene(64, 8, {{mats = view(mats or idle, tilt or -1.25, yaw), holes = holes, D = D}})))
end
local function centred(mats, x, y)
	local o = {}
	for b = 1, #mats do local m = {} for i = 1, 16 do m[i] = mats[b][i] end m[4], m[8] = m[4] - x, m[8] - y o[b] = m end
	return o
end
local function game(name, holes, D, mats, down, mid, extra)
	local things = {{mats = mats, holes = holes, D = D}}
	for _, e in ipairs(extra or {}) do things[#things + 1] = e end
	save(name, pixel(scene(96, 4, things), down, mid or meta.midHeight))
end
local function fall(holes, D, name, push, seed)
	local rag = H.fallen(push[1], push[2], seed or 3)
	local mats = R.matrices(rag)
	local x, y = R.middle(rag)
	game(name, holes, D, centred(mats, x, y), true, 6)
	return centred(mats, x, y)
end
local only = arg[3]
local function want(g) return not only or only == g end
-- aimed, unaimed, and each weapon class; the shooter stands in front (bullet goes +y)
local CASES = {{"head", "head", "9x19MM", 32, false, {0.3}}, {"heart", "heart", "9x19MM", 32, false, {1.2}}, {"unaimed", "body", "9x19MM", 32, false, {-4, 2.5, 0.5}},
	{"w22", "body", "22LR", 27, false, {1.5}}, {"w9", "body", "9x19MM", 32, false, {1.5}}, {"w45", "body", "45ACP", 39, false, {1.5}},
	{"w556", "body", "5.56x45MM", 45, false, {1.5}}, {"w762", "body", "7.62x51MM", 60, false, {1.5}}, {"w50", "body", "50AE", 86, false, {1.5}},
	{"buck", "body", "12G", 13, true, {-5, -3.5, -2, -0.5, 0, 1, 2.5, 3.5, 5}}}
for ci, c in ipairs(CASES) do
	if want("shots") then
		local holes, rng = {}, C.rng(40 + ci)
		for _, x in ipairs(c[6]) do H.shoot(holes, idle, x, 0, 0, 1, c[2], c[4], c[3], c[5], rng) end
		close(c[1] .. "_front", holes)
		close(c[1] .. "_back", holes, nil, nil, math.pi)
		fall(holes, nil, c[1] .. "_game_back", {0, 1})          -- shot from the front: falls on his back, entries up
		fall(holes, nil, c[1] .. "_game_face", {0, -1}, 5)      -- on his face: exits up
		if c[1] == "head" or c[1] == "heart" or c[1] == "unaimed" then game(c[1] .. "_game_standing", holes, nil, idle) end
	end
end
-- animations: a piece leaving the body
local function anim(name, holes, D, pieces, push, frames)
	math.randomseed(6)
	local rag = R.new(H.skel, idle, push, nil, "dead")
	for f = 1, frames do
		local mats = R.matrices(rag)
		local extra = {}
		for _, P in ipairs(pieces) do
			local m, cx, cy = C.pieceMatrices(P, H.NB)
			extra[#extra + 1] = {mats = m, only = P.tris, caps = P.cap, holes = {}}
		end
		game(string.format("%s_%02d", name, f), holes, D, mats, f > 5, max(6, meta.midHeight * (1 - f / 10)), extra)
		for _, P in ipairs(pieces) do C.fly(P, 0.05) C.fly(P, 0.05) end
		R.update(rag, 0.05) R.update(rag, 0.05)
	end
	local mats = R.matrices(rag)
	local things = {{mats = view(mats, -0.5), holes = holes, D = D}}
	for _, P in ipairs(pieces) do
		local m = C.pieceMatrices(P, H.NB)
		things[#things + 1] = {mats = view(m, -0.5), only = P.tris, caps = P.cap, holes = {}}
	end
	save(name .. "_close", smooth(scene(96, 6, things)))
end
if want("arm") then
	local D, holes, rng, v = C.damage(), {}, C.rng(11), C.volley()
	local a, b = C.joint(M, idle, "UpperArm.L"), C.joint(M, idle, "ForeArm.L")
	local pieces = {}
	for i = 1, 10 do
		local hs, first = H.shoot(holes, idle, (a[1] + b[1]) / 2 + rng.range(-1.2, 1.2), 0, 0, 1, "body", 13, "12G", true, rng)
		local act = first and C.pellet(v, first, 40)
		if act and act.kind == "sever" then
			local P = C.sever(M, D, C.cutAt(M, act.bone), C.rng(2))
			if P then C.launch(P, idle, 75, 50, 100, C.rng(4)) P.reach = 30 pieces[#pieces + 1] = P end
		end
	end
	for _, x in ipairs({-2, 0, 1.5}) do H.shoot(holes, idle, x, 0, 0, 1, "body", 13, "12G", true, rng, D) end
	anim("arm", holes, D, pieces, {0, 1}, 14)
end
local function boom(name, kind, d, seed)
	local D, holes, rng = C.damage(), {}, C.rng(seed)
	local n, where = C.blast(kind, d, rng)
	local I = C.integrity()
	C.blastWounds(M, I, kind, d, 0, -1, 0, 1, rng, 1)
	local pieces, cuts = {}, {}
	for i, a in ipairs(C.judge(M, I, D)) do
		local P = a.act == "tear" and C.sever(M, D, a.name, rng, a.f)
		if P then
			cuts[#cuts + 1] = a.name
			local side = a.name:sub(-1) == "L" and 1 or -1
			C.launch(P, idle, side * (35 + i * 18), -20 + i * 25, 90 + i * 20, rng) P.reach = 30
			pieces[#pieces + 1] = P
		end
	end
	for _ = 1, n + 4 do local h = C.fragment(M, idle, {0, -d, kind == "mine" and 2 or 14}, where, rng, D.gone) if h then C.addHole(holes, h) end end
	io.write(name, ": ", table.concat(cuts, ", "), " + ", n, " fragment holes\n")
	anim(name, holes, D, pieces, {0, 1}, 14)
end
if want("mine") then boom("mine", "mine", 40, 3) end
if want("grenade") then
	boom("grenade", "grenade", 24, 1)
end
if want("burst") then
	local rag = H.fallen(0, 1, 3)
	local holes, rng, frame = {}, C.rng(21), 0
	local x0, y0 = R.middle(rag)
	local home = {rag.p.pelvis[1], rag.p.pelvis[2]}
	for i = 1, 16 do
		local x = rag.p.chest[1] + rng.range(-5, 5)
		local hs, first = C.strike(M, R.matrices(rag), {x, y0 - 120, x + rng.range(-5, 5), y0 + 120}, 45, "5.56x45MM", false, rng)
		if first then
			for _, h in ipairs(hs) do C.addHole(holes, h) end
			C.impulse(rag, first.w, 0, 1, C.kick(45), home, 18)
		end
		for _ = 1, 6 do R.update(rag, 1 / 60) end
		game(string.format("burst_%02d", i), holes, nil, centred(R.matrices(rag), x0, y0), true, 6)
	end
end
if want("outfits") then
	local outfits = assert(loadstring(H.read(H.mod .. "data/outfits/outfits.lua")))()
	for i, name in ipairs({"police", "motor", "merc", "chef", "ped1", "bodyg"}) do
		M = C.model(H.read(H.mod .. "data/outfits/" .. name .. ".bin"), H.read(H.mod .. "data/outfits/" .. name .. ".idx"), H.skel)
		mi, look = M.v, outfits.looks[name]
		outline = look.outline or meta.outline
		local D, holes, rng = C.damage(), {}, C.rng(60 + i)
		H.shoot = H.shoot
		for _, s in ipairs({{-3, "body"}, {2, "heart"}, {0.5, "head"}}) do
			local hs = C.shot(M, idle, {x = s[1], y = 0, dx = 0, dy = 1}, s[2], 45, "5.56x45MM", false, rng)
			for _, h in ipairs(hs) do C.addHole(holes, h) end
		end
		C.sever(M, D, i % 2 == 0 and "shin.L" or "forearm.R", rng)
		close("o_" .. name .. "_front", holes, D)
		fall(holes, D, "o_" .. name .. "_game", {0, 1})
	end
end
if want("v2") then
	local outfits = assert(loadstring(H.read(H.mod .. "data/outfits/outfits.lua")))()
	local function dress(name)
		M = C.model(H.read(H.mod .. "data/outfits/" .. name .. ".bin"), H.read(H.mod .. "data/outfits/" .. name .. ".idx"), H.skel)
		mi, look = M.v, outfits.looks[name]
		outline = look.outline or meta.outline
	end
	local function bent(rag, D, dt)
		local mats = R.matrices(rag)
		for _, b in ipairs(D.breaks) do mats[b.slot] = mats[b.bone] end
		for i = H.NB + 1, H.NB + 4 do mats[i] = mats[i] or {1,0,0,0, 0,1,0,0, 0,0,1,0, 0,0,0,1} end
		for _, b in ipairs(D.breaks) do C.bend(b, mats, dt) end
		return mats
	end
	-- acts = {{sever name, f, vx, vy, vz} or {"break", name, f, vx, vy}}
	local function show(name, outfit, holes, acts, push)
		dress(outfit)
		math.randomseed(8)
		local D, rng = C.damage(), C.rng(5)
		local rag = R.new(H.skel, idle, push or {0, 1}, nil, "dead")
		local pieces = {}
		for f = 1, 18 do
			if f == 3 then
				local mats = bent(rag, D, 0)
				for _, a in ipairs(acts) do
					if a[1] == "break" then
						local brk = C.breakBone(M, D, a[2], a[3], {H.NB + 1, H.NB + 2, H.NB + 3, H.NB + 4}, rng)
						C.shake(brk, a[4], a[5], 60)
					else
						local P = C.sever(M, D, a[1], rng, a[2])
						assert(P, a[1])
						C.launch(P, mats, a[3], a[4], a[5], rng)
						P.reach, P.holes = 50, holes
						pieces[#pieces + 1] = P
					end
				end
			end
			local mats = bent(rag, D, 0.1)
			local things = {}
			for _, P in ipairs(pieces) do
				local m = C.pieceMatrices(P, H.NB)
				things[#things + 1] = {mats = m, only = P.tris, caps = P.cap, holes = P.holes}
			end
			save(string.format("%s_%02d", name, f), pixel(scene(128, 4, {{mats = mats, holes = f >= 3 and holes or {}, D = D}, unpack(things)}), f > 6, max(6, meta.midHeight * (1 - f / 10))))
			for _, P in ipairs(pieces) do C.fly(P, 0.05) C.fly(P, 0.05) end
			R.update(rag, 0.05) R.update(rag, 0.05)
		end
		local mats = bent(rag, D, 0.1)
		local things = {{mats = view(mats, -0.45), holes = holes, D = D}}
		for _, P in ipairs(pieces) do things[#things + 1] = {mats = view(C.pieceMatrices(P, H.NB), -0.45), only = P.tris, caps = P.cap, holes = P.holes} end
		save(name .. "_close", smooth(scene(128, 5, things)))
	end
	local function holesAt(outfit, list, ammo, dmg, pellet)
		dress(outfit)
		local holes, rng = {}, C.rng(9)
		for _, s in ipairs(list) do
			local hs = C.shot(M, idle, {x = s[1], y = 0, dx = 0, dy = 1}, s[2] or "body", dmg, ammo, pellet, rng)
			for _, h in ipairs(hs) do C.addHole(holes, h) end
		end
		return holes
	end
	show("any", "police", {}, {{"forearm.L", 0.6, 120, 40, 110}, {"shin.R", 0.25, -100, 50, 120}, {"arm.R", 0.65, -90, -60, 100}, {"leg.L", 0.75, 80, -90, 100}})
	show("shoulder", "merc", holesAt("merc", {{3}, {4}, {5}, {4.5}, {2.5}}, "12G", 13, true), {{"shoulder.L", nil, 110, 70, 110}})
	show("waist", "motor", {}, {{"waist", nil, 40, 110, 130}, {"shin.L", 0.4, -120, 0, 130}})
	show("chest", "bodyg", holesAt("bodyg", {{-2}, {-1}, {0}, {1}, {2}, {0.5}, {-0.5}}, "12G", 13, true), {{"chest", nil, -60, 100, 120}})
	show("broken", "chef", holesAt("chef", {{-2.5, "body"}, {1}}, "5.56x45MM", 45), {{"break", "forearm.L", 0.45, 80, 60}, {"break", "shin.R", 0.5, -70, 40}, {"break", "arm.R", 0.5, -60, -50}})
end
if want("holes") then
	-- the game side as it runs: wounds.lua hooked into stand-ins, one shot per case
	local clock = 100
	local obj = setmetatable({}, {__index = function() return function() return true end end})
	love = {timer = {getTime = function() return clock end, getDelta = function() return 1 / 60 end},
		data = {newByteData = function(n) local b = ffi.new("uint8_t[?]", n) return {getFFIPointer = function() return b end} end},
		graphics = setmetatable({newCanvas = function() return obj end, newQuad = function() return obj end, newShader = function() return obj end},
			{__index = function() return function() return obj end end})}
	actor = {DAMAGE_TYPE = {MELEE = 1, BULLET = 2, EXPLOSION = 3}}
	local class = {setShootPos = function() end, update = function(self)
		self.x, self.y = self.tx, self.ty
		if self.target then self.target:onHitBullet(self) end          -- the game calls the hit from inside the step
	end}
	objects = {getClassData = function() return class end}
	world = {PHYS_CATEGORIES = {WALL = 2}}
	_G.game = {playerActor = {aiming = false}, worldObject = {getPhysics = function() return {rayCast = function() end} end}}
	local I23 = H.identity() for i = #I23 + 1, 23 do I23[i] = I23[1] end
	local U = {enabled = true, identity = I23, read = function(p) local f = io.open(H.mod .. p, "rb") if f then local d = f:read("*a") f:close() return d end end}
	local function chunk(name, ...) return assert(loadfile(H.here .. "/" .. name))(...) end
	local W = chunk("wounds.lua", U, print, C, R, chunk)
	W.install()
	local rig = {model = {file = "outfits/bandit1.bin", index = "outfits/bandit1.idx"}, meta = H.skel}
	local place = {x = 500, y = 500, rot = 0, px = 48, py = 48, size = 96}
	local CASES = {{"p9", "9x19MM", 32, 120}, {"crit", "9x19MM", 32, 120, crit = true}, {"p45", "45ACP", 39, 120}, {"de", "50AE", 86, 120},
		{"r556", "5.56x45MM", 45, 150}, {"ak", "7.62x39MM", 48, 150}, {"snip", "7.62x51MM", 120, 250},
		{"sg1", "12G", 13, 30, n = 10}, {"sg4", "12G", 13, 120, n = 10}, {"sg10", "12G", 13, 300, n = 10}, {"corpse", "9x19MM", 32, 120, corpse = true}}
	for ci, c in ipairs(CASES) do
		clock = clock + 10
		local goon = {health = 100, gibs = {1}, getPos = function() return 500, 500 end, createBlood = function() end, getRenderHeight = function() return 10 end,
			onHitBullet = function(self) if c.crit then self.headshot, self.health, self.dead = true, 0, true end end}
		W.watch(goon)
		W.update(goon, rig, place, idle, nil)
		local rag, body
		local function lay()
			rag = H.fallen(0, 1, 3)
			for _, p in pairs(rag.p) do p[1], p[2] = p[1] - 500, p[2] + 500 end
			body = {rag = rag, gx = 500, gy = 500, cx = -500, cy = 500}
		end
		if c.corpse then
			goon.health, goon.dead = 0, true
			lay() W.update(goon, rig, nil, nil, body) clock = clock + 2
		end
		local rng, gun = C.rng(30 + ci), {ammoType = c[2], damage = c[3]}
		for i = 1, c.n or 1 do
			local dx = c.n and rng.range(-1, 1) * c[4] * 0.035 or 0.8
			local x, ty = 500 + dx, 498
			if c.corpse then x, ty = -rag.p.chest[1] + 1, rag.p.chest[2] + 90 end
			local b = setmetatable({class = "bullet", x = x, y = 500 - c[4], shootX = x, shootY = 500 - c[4], tx = x, ty = ty, xNormal = 0, yNormal = 1,
				weapon = gun, getDamage = function() return c[3] end, getDamageType = function() return 2 end}, {__index = class})
			if c.corpse then b.y, b.shootY = rag.p.chest[2] - 90, rag.p.chest[2] - 90 end
			if not c.corpse then b.target = goon end
			if c.crit then b.aimTarget = goon end
			b:setShootPos()
			b:update()
		end
		-- the frames after: a dead man goes down and what just flew is looked at again (where doubles would show)
		if goon.dead and not body then W.update(goon, rig, place, idle, nil) clock = clock + 0.02 lay() end
		for _ = 1, 3 do W.update(goon, rig, not body and place or nil, not body and idle or nil, body) clock = clock + 0.016 end
		local s = U.wounds[goon]
		local nin, nout, big = 0, 0, 0
		for _, h in ipairs(s.holes) do
			if h.r >= 3 and c.n then big = big + 1 elseif h.code == 1 then nin = nin + 1 else nout = nout + 1 end
		end
		print(string.format("COUNT %s %d %d %d", c[1], nin, nout, big))
		close("h_" .. c[1] .. "_front", s.holes, s.D)
		close("h_" .. c[1] .. "_back", s.holes, s.D, nil, math.pi)
		fall(s.holes, s.D, "h_" .. c[1] .. "_game", {0, 1})
	end
end
-- the tearing scenes: the game side (wounds.lua) runs against stand-ins for love and the game, and what it keeps is drawn
-- as the game would: the severed parts and their strands under the body
if only and only:match("^tear") then
	local clock = 100
	local obj = setmetatable({}, {__index = function() return function() return true end end})
	love = {timer = {getTime = function() return clock end, getDelta = function() return 1 / 60 end},
		data = {newByteData = function(n) local b = ffi.new("uint8_t[?]", n) return {getFFIPointer = function() return b end} end},
		graphics = setmetatable({newCanvas = function() return obj end, newQuad = function() return obj end, newShader = function() return obj end},
			{__index = function() return function() return obj end end})}
	actor = {DAMAGE_TYPE = {MELEE = 1, BULLET = 2, EXPLOSION = 3}}
	local class = {setShootPos = function() end, update = function(self)
		self.x, self.y = self.tx, self.ty
		if self.target then self.target:onHitBullet(self) end
	end}
	objects = {getClassData = function() return class end}
	world = {PHYS_CATEGORIES = {WALL = 2}}
	_G.game = {playerActor = {aiming = false, getAvatar = function() return obj end, getRenderHeight = function() return 12 end},
		worldObject = {getPhysics = function() return {rayCast = function() end} end}}
	local I23 = H.identity() for i = #I23 + 1, 23 do I23[i] = I23[1] end
	local rags = {}
	local U = {enabled = true, identity = I23, read = function(path) local f = io.open(H.mod .. path, "rb") if f then local d = f:read("*a") f:close() return d end end}
	U.momentum = function() return 9 end
	U.impulse = function(goon, x, y, nx, ny, m) if rags[goon] then R.impulse(rags[goon], -x, y, -nx, ny, m) end return true end
	local logged = 0
	local realTime = os.time
	os.time = function() return 1 end               -- the same scene every run
	local W = assert(loadfile(H.here .. "/wounds.lua"))(U, function(t) logged = logged + 1 print("LOG " .. t) end, C, R,
		function(name, ...) return assert(loadfile(H.here .. "/" .. name))(...) end)
	W.install()
	W.host({draw3d = function() end, makePair = function() return {} end, show = function() end, release = function() end, toSheet = function() end})
	local ID3 = {1, 0, 0, 0, 1, 0, 0, 0, 1}

	local function scene_(outfit, o)
		local outfits = assert(loadstring(H.read(H.mod .. "data/outfits/outfits.lua")))()
		M = C.model(H.read(H.mod .. "data/outfits/" .. outfit .. ".bin"), H.read(H.mod .. "data/outfits/" .. outfit .. ".idx"), H.skel)
		mi, look = M.v, outfits.looks[outfit]
		outline = look.outline or meta.outline
		local S = {frames = 0, sim = 0}
		local goon = {health = 100, gibs = {1}, getPos = function() return 500, 500 end, createBlood = function() end, getRenderHeight = function() return 10 end}
		goon.onHitBullet = function(self) self.health, self.dead = 0, true end
		local rig = {model = {file = "outfits/" .. outfit .. ".bin", index = "outfits/" .. outfit .. ".idx"}, meta = H.skel}
		local place = {x = 500, y = 500, rot = 0, px = 48, py = 48, size = 96}
		local av = {owner = goon, addShadowSpritebatch = function() end}
		W.watch(goon)
		S.goon = goon
		function S.lay(push, seed)                 -- he goes down
			-- a fall where he ends up straight enough to see (legs not over the chest, arms beside him)
			local function flat(rag)
				local p = rag.p
				local ax, ay = p.pelvis[1] - p.neck[1], p.pelvis[2] - p.neck[2]
				local al = math.sqrt(ax * ax + ay * ay)
				for _, n in ipairs({"anL", "anR", "knL", "knR"}) do
					local x, y = p[n][1] - p.pelvis[1], p[n][2] - p.pelvis[2]
					if (x * ax + y * ay) / al / math.sqrt(x * x + y * y) < 0.75 then return false end
				end
				for _, n in ipairs({"elL", "elR", "wrL", "wrR"}) do
					if math.abs((p[n][1] - p.neck[1]) * ay - (p[n][2] - p.neck[2]) * ax) / al < 9 then return false end
				end
				return al > 14
			end
			for k = seed or 1, 400 do
				math.randomseed(k)
				local rag = R.new(H.skel, H.idle(), push or {0, 1}, nil, "dead")
				for _ = 1, 400 do if rag.done then break end R.update(rag, 0.05) end
				local ok = flat(rag)
				R.remove(rag)
				if ok then seed = k break end
			end
			print("fall seed", seed)
			math.randomseed(seed or 3)
			local rag = R.new(H.skel, H.idle(), push or {0, 1}, nil, "dead")
			R.reframe(rag, ID3, {-500, 500, 0})
			S.body = {rag = rag, gx = 500, gy = 500, cx = -500, cy = 500}
			rags[goon] = rag
			goon.health, goon.dead = 0, true
		end
		function S.tick()
			clock = clock + 1 / 60
			if S.body then
				R.update(S.body.rag, 1 / 60)
				local x, y = R.middle(S.body.rag)
				S.body.cx, S.body.cy = x, y
				W.update(goon, rig, nil, nil, S.body)
			else
				W.update(goon, rig, place, H.idle(), nil)
			end
			W.pieces(av, {})
			S.sim = S.sim + 1
		end
		function S.shot(x0, y0, x1, y1, gun, target)
			local b = setmetatable({class = "bullet", x = x0, y = y0, shootX = x0, shootY = y0, tx = x1, ty = y1,
				xNormal = (x1 - x0), yNormal = (y1 - y0), weapon = gun, getDamage = function() return gun.damage end, getDamageType = function() return 2 end}, {__index = class})
			local l = math.sqrt(b.xNormal ^ 2 + b.yNormal ^ 2)
			b.xNormal, b.yNormal = b.xNormal / l, b.yNormal / l
			if target then b.target = goon end
			b:setShootPos()
			b:update()
		end
		-- a point of the lying body, world coordinates
		function S.at(a, b, f)
			local p, q = S.body.rag.p[a], S.body.rag.p[b or a]
			f = f or 0
			return -(p[1] + (q[1] - p[1]) * f), p[2] + (q[2] - p[2]) * f
		end
		function S.state()
			local st = U.wounds[goon]
			local hung, off = 0, 0
			for _, P in ipairs(st.pieces) do if P.tie and P.tie.alive > 0 then hung = hung + 1 else off = off + 1 end end
			return hung, off, st
		end
		function S.frame(label)
			S.frames = S.frames + 1
			local st = U.wounds[goon]
			local cx, cy = (S.body and -500 or 0) + o.cx, (S.body and 500 or 0) + (S.body and o.cy or 0)          -- the view stays put, ragdoll coordinates
			local body = S.body and centred(R.matrices(S.body.rag), cx, cy) or centred(H.idle(), 0, 0)
			for i = #body + 1, 23 do body[i] = body[1] end
			local parts, ident, over = {}, {}, {}
			for i = 1, 23 do ident[i] = {1, 0, 0, -cx, 0, 1, 0, -cy, 0, 0, 1, 0, 0, 0, 0, 1} end
			for _, P in ipairs(st.pieces) do
				local m = C.pieceMatrices(P, H.NB)
				local list = P.tie and P.tie.alive > 0 and over or parts          -- in the game what hangs is drawn over him
				list[#list + 1] = {mats = centred(m, cx, cy), only = P.tris, caps = P.cap, holes = P.holes}
				if P.verts and P.verts[1] then list[#list + 1] = {mats = ident, only = {}, caps = P.verts, holes = {}} end
			end
			local down = S.body ~= nil
			local mid = down and 8 or meta.midHeight
			local img, size = pixel(scene(o.size, 4, {{mats = body, holes = st.holes, D = st.D}}), down, mid)
			if parts[1] then
				local under = pixel(scene(o.size, 4, parts), true, 6)
				for i = 0, size * size - 1 do
					if img[i * 4 + 3] == 0 then for k = 0, 3 do img[i * 4 + k] = under[i * 4 + k] end end
				end
			end
			if over[1] then
				local top = pixel(scene(o.size, 4, over), true, 6)
				for i = 0, size * size - 1 do
					if top[i * 4 + 3] ~= 0 then for k = 0, 3 do img[i * 4 + k] = top[i * 4 + k] end end
				end
			end
			save(string.format("%s_%03d", o.name, S.frames), img, size)
			local all = {{mats = view(body, -0.45), holes = st.holes, D = st.D}}
			for _, list in ipairs({parts, over}) do for _, t in ipairs(list) do all[#all + 1] = {mats = view(t.mats, -0.45), only = t.only, caps = t.caps, holes = t.holes} end end
			save(string.format("%s_c%03d", o.name, S.frames), smooth(scene(o.size, 6, all)))
			io.write("LABEL ", o.name, " ", S.frames, " ", label, "\n")
		end
		function S.run(n, label, every) for i = 1, n do S.tick() if i % (every or 4) == 0 then S.frame(label) end end end
		return S
	end

	if only == "tear_rifle" then
		local view = {name = "rifle", size = 104, cx = 0, cy = 16}
		local S = scene_("bandit1", view)
		S.lay({0, 1})
		for _ = 1, 200 do S.tick() end
		S.frame("dead on the floor")
		local gun = {ammoType = "5.56x45MM", damage = 45}
		local xs = {-6, -4.7, -3.4, -2, -0.7, 0.7, 2, 3.4, 4.7, 6}
		local n, torn = 0, false
		-- the line is laid across him as he lies; the rounds come from his feet's side
		local function across(dx, f)
			local p, q = S.body.rag.p.pelvis, S.body.rag.p.neck
			local ux, uy = -(q[1] - p[1]), q[2] - p[2]
			local l = math.sqrt(ux * ux + uy * uy)
			ux, uy = ux / l, uy / l
			local x, y = S.at("chest", "neck", f or 0.15)
			x, y = x - uy * dx, y + ux * dx
			S.shot(x + ux * 4.5, y + uy * 4.5, x + ux * 14, y + uy * 14, gun)
		end
		for i = 1, 24 do
			local dx = xs[(i - 1) % #xs + 1] * (i > #xs and 0.85 or 1)
			across(dx)
			n = i
			S.run(6, "rifle round " .. i .. " across the chest", 3)
			local hung, off, st = S.state()
			local low = {}
			for id, g in pairs(st.I.sec) do local o_ = C.sections(M)[id] if o_.kind == "torso" then low[#low + 1] = string.format("z%.1f %.2f/%.1f", o_.f, g.rest, g.bone) end end
			table.sort(low)
			print("RIFLE round", i, "split", tostring(st.D.split), table.concat(low, " "))
			if st.D.split then torn = true break end
		end
		S.run(40, torn and "torn across: hanging by what is left" or "did not split")
		local upper
		for _, q in ipairs(select(3, S.state()).pieces) do if q.name == "split" then upper = q end end
		S.run(20, "it lies where it was, the strings slack", 4)
		if upper and upper.tie then
			-- then the legs are dragged off: the strings draw taut and part
			local p, q = S.body.rag.p.pelvis, S.body.rag.p.neck
			local ux, uy = p[1] - q[1], p[2] - q[2]
			local l = math.sqrt(ux * ux + uy * uy)
			for i = 1, 60 do
				R.reframe(S.body.rag, ID3, {ux / l * 0.6, uy / l * 0.6, 0})
				view.cx, view.cy = view.cx - ux / l * 0.3, view.cy + uy / l * 0.3         -- the view goes half the way
				S.tick()
				if i % 3 == 0 then
					local n = upper.tie.alive
					S.frame(n > 0 and "the legs dragged away: slack strings draw taut and part" or "the last string has parted")
				end
				print("RIFLE drag", i, "strands left", upper.tie.alive)
			end
		end
		local hung = upper and upper.tie and upper.tie.alive or 0
		S.run(32, hung > 0 and "still hanging by a strand" or "shot through: the halves are apart")

	elseif only == "tear_arm" then
		local view = {name = "arm", size = 100, cx = 0, cy = 14}
		local S = scene_("bandit2", view)
		S.frame("standing")
		local gun = {ammoType = "12G", damage = 13}
		local rng = C.rng(tonumber(arg[4] or 4))
		local function blast(aimx, aimy, dist, ux, uy, target)
			for i = 1, 9 do
				local dx = rng.normal(1.0)
				local x, y = aimx + dx * -uy + ux * rng.normal(0.8), aimy + dx * ux + uy * rng.normal(0.8)
				S.shot(x - ux * dist, y - uy * dist, x + ux * 2, y + uy * 2, gun, target)
			end
		end
		-- the man's left arm is at model +x, which is world -x
		blast(500 - 10.2, 500, 34, 0, 1, true)
		S.tick()
		S.lay({0.2, 1}, 5)
		S.run(84, "close shotgun to the arm")
		local hung, off, st = S.state()
		print("ARM after first: hung", hung, "off", off, "breaks", #st.D.breaks)
		for _, q in ipairs(st.pieces) do if q.tie then print("ARM piece", q.name, "strands", q.tie.alive, "loose", tostring(q.tie.loose)) end end
		for _, P in ipairs(st.pieces) do
			if P.tie and P.tie.alive > 0 then
				-- he is dragged a little by the legs: the arm trails on its shreds
				local p, q = S.body.rag.p.pelvis, S.body.rag.p.neck
				local dx, dy = p[1] - q[1], p[2] - q[2]
				local dl = math.sqrt(dx * dx + dy * dy)
				for i = 1, 40 do
					R.reframe(S.body.rag, ID3, {dx / dl * 0.5, dy / dl * 0.5, 0})
					view.cx, view.cy = view.cx - dx / dl * 0.25, view.cy + dy / dl * 0.25
					S.tick()
					if i % 3 == 0 then S.frame(P.tie.alive > 0 and "dragged by the legs: the arm trails on what holds it" or "dragged: the arm has parted") end
				end
				if P.tie.alive == 0 then print("ARM parted by the drag") end
				-- from the outside of the arm, into the flesh between it and the shoulder
				local x, y = -(P.tie.at[1] + P.p[1][1]) / 2, (P.tie.at[2] + P.p[1][2]) / 2
				local cx_, cy_ = S.at("chest")
				local ux, uy = cx_ - x, cy_ - y
				local l = math.max(1, math.sqrt(ux * ux + uy * uy))
				blast(x, y, 30, ux / l, uy / l)
				S.run(48, "a second charge into what holds it")
				break
			end
		end
		S.run(16, "at rest")
		for _, q in ipairs(select(3, S.state()).pieces) do print("ARM end piece", q.name, q.tie and q.tie.alive) end
	elseif only == "tear_neck" then
		local view = {name = "neck", size = 100, cx = 0, cy = 16}
		local S = scene_(arg[5] or "police", view)
		S.lay({0, 1})
		for _ = 1, 200 do S.tick() end
		S.frame("dead on the floor")
		local gun = {ammoType = "12G", damage = 13}
		local rng = C.rng(tonumber(arg[4] or 2))
		local function blast(aimx, aimy, n, spread)
			-- from the side of him, square to the way he lies
			local p, q = S.body.rag.p.chest, S.body.rag.p.head
			local ux, uy = -(q[1] - p[1]), q[2] - p[2]
			local l = math.sqrt(ux * ux + uy * uy)
			local dx, dy = -uy / l, ux / l
			for _ = 1, n do
				local x, y = aimx + rng.normal(spread), aimy + rng.normal(spread * 0.8)
				S.shot(x - dx * 30, y - dy * 30, x + dx * 3, y + dy * 3, gun)
			end
		end
		S.run(8, "close shotgun, aimed at the neck")
		local x, y = S.at("neck", "head", 0.35)
		blast(x, y, tonumber(arg[6] or 8), 0.8)
		S.run(84, "the neck gives way")
		local hung, off, st = S.state()
		print("NECK after first: hung", hung, "off", off)
		for _, q in ipairs(st.pieces) do if q.tie then print("NECK piece", q.name, "strands", q.tie.alive, "loose", tostring(q.tie.loose)) end end
		for _, P in ipairs(st.pieces) do
			if P.tie and P.tie.alive > 0 then
				local p, q = S.body.rag.p.pelvis, S.body.rag.p.neck
				local ux, uy = p[1] - q[1], p[2] - q[2]
				local l = math.sqrt(ux * ux + uy * uy)
				for i = 1, 40 do
					R.reframe(S.body.rag, ID3, {ux / l * 0.5, uy / l * 0.5, 0})
					view.cx, view.cy = view.cx - ux / l * 0.25, view.cy + uy / l * 0.25
					S.tick()
					if i % 3 == 0 then S.frame(P.tie.alive > 0 and "dragged by the legs: it trails on what holds it" or "dragged: it has parted") end
				end
				local x, y = -P.tie.at[1], P.tie.at[2]
				blast(x, y, 4, 0.5)
				S.run(48, "a second charge")
				break
			end
		end
		S.run(16, "at rest")
		for _, q in ipairs(select(3, S.state()).pieces) do print("NECK end piece", q.name, q.tie and q.tie.alive) end
	end
	print("logged errors", logged)
end
local f = io.open(out .. "/index_" .. (only or "all") .. ".txt", "w") f:write(table.concat(index, "\n")) f:close()
