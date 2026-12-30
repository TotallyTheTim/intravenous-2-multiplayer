-- the offline drawing of preview.lua as a module, with the worn flesh of C.wear (things = {{mats, holes, D, only, caps, v, wear}})
local H = ...
local C, M = H.C, H.M
local ffi, bit = require("ffi"), require("bit")
local look, meta, outline = H.look, H.meta, nil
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
local function raster(B, src, tris, nt, idx, mats, holes, skip, isCap, wear)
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
				P[k] = {(-px + size / 2) * SS - 0.5, (size / 2 + py) * SS - 0.5, pz, -nx, -ny, nz, x, y, z, g(6) % 2, g(16), wear and not isCap and wear[o / 17] or 0}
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
							if wear and pf < 99.5 then
								local wc = C.wearCode(u * a[12] + v * b[12] + w * c[12], rz, M.region[part + 1] or 1)
								if wc > 0 then B.code[at] = wc end
							end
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
		raster(B, t.v or rebound(t.D), t.only, t.only and #t.only or M.nt, M.idx, t.mats, t.holes, not t.only and t.D and t.D.gone, false, t.wear)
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
outline = look.outline or meta.outline
-- the game view: shrink, shade, paint the wounds, border (as renderer.lua and wound_gfx.lua)
local function pixel(B, down, mid)
	local S, n = B.size, B.n
	local px = {}
	for y = 0, S - 1 do for x = 0, S - 1 do
		local mats, parts, codes = {}, {}, {0,0,0,0,0,0,0}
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
			local n5 = cd[6]
			local n6 = cd[7]
			if n6 >= 5 and n6 >= n4 then local s = 0.62 + 0.13 * level c = {min(255, K.jelly[1] * s), min(255, K.jelly[2] * s), min(255, K.jelly[3] * s)} elseif n4 >= 4 then c = K.bone elseif n3 >= 3 and n3 >= n5 then c = K.hole elseif n5 >= 4 then c = K.meat elseif n2 + n3 + n5 >= 4 then c = K.flesh
			elseif n1 + n2 + n3 + n4 + n5 >= 6 then local lu = (c[1] * 0.3 + c[2] * 0.59 + c[3] * 0.11) / 255 c = K.soak[lu < 0.16 and 1 or lu < 0.38 and 2 or 3] end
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
			elseif code == 6 then r, g, b = K.jelly[1] * s, K.jelly[2] * s, K.jelly[3] * s
			elseif code == 5 then r, g, b = K.meat[1] * s, K.meat[2] * s, K.meat[3] * s
			elseif code == 2 then r, g, b = K.flesh[1] * s * 1.1, K.flesh[2] * s, K.flesh[3] * s
			elseif code == 1 then r, g, b = r * 0.2 + K.soak[3][1] * 0.8 * s, g * 0.2 + K.soak[3][2] * s, b * 0.2 + K.soak[3][3] * 0.8 * s end
			img[i*4], img[i*4+1], img[i*4+2], img[i*4+3] = min(255, r), min(255, g), min(255, b), 255
		end
	end
	return img, n
end

local A = {view = view, scene = scene, pixel = pixel, smooth = smooth, rebound = rebound}
function A.dress(model, l) M, look = model, l outline = l.outline or meta.outline end
return A
