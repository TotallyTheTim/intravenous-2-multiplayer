-- frames of the three scenes, drawn by a small rasteriser with the outfit's real ramps and shade limits
package.path = arg[1] .. "/?.lua;" .. package.path
local ffi = require("ffi")
local H = require("harness")
local C, R = H.C, H.R
local OUT = arg[2]
local sqrt, floor, max, min = math.sqrt, math.floor, math.max, math.min
local light = H.meta.light
local ll = sqrt(light[1] ^ 2 + light[2] ^ 2 + light[3] ^ 2)
local LX, LY, LZ = light[1] / ll, light[2] / ll, light[3] / ll

local function norm(x, y, z) local l = sqrt(x * x + y * y + z * z) return x / l, y / l, z / l end
-- a camera: view direction d; screen right and up
local function camera(dx, dy, dz, upx, upy, upz, cx, cy, cz, zoom, w, h)
	dx, dy, dz = norm(dx, dy, dz)
	local rx, ry, rz = norm(dy * upz - dz * upy, dz * upx - dx * upz, dx * upy - dy * upx)
	local ux, uy, uz = ry * dz - rz * dy, rz * dx - rx * dz, rx * dy - ry * dx
	return {d = {dx, dy, dz}, r = {rx, ry, rz}, u = {ux, uy, uz}, c = {cx, cy, cz}, zoom = zoom, w = w, h = h}
end
local function surface(cam)
	local n = cam.w * cam.h
	local s = {cam = cam, rgb = ffi.new("uint8_t[?]", n * 3), z = ffi.new("float[?]", n), val = ffi.new("float[?]", n), h = ffi.new("float[?]", n), mat = ffi.new("uint8_t[?]", n)}
	for i = 0, n - 1 do
		s.z[i] = 1e9
		s.rgb[i * 3], s.rgb[i * 3 + 1], s.rgb[i * 3 + 2] = 74, 70, 68
	end
	return s
end
local function tri(s, p, col, val, mat)
	local cam = s.cam
	local x, y, z = {}, {}, {}
	for k = 1, 3 do
		local a, b, c = p[k][1] - cam.c[1], p[k][2] - cam.c[2], p[k][3] - cam.c[3]
		x[k] = cam.w / 2 + (a * cam.r[1] + b * cam.r[2] + c * cam.r[3]) * cam.zoom
		y[k] = cam.h / 2 - (a * cam.u[1] + b * cam.u[2] + c * cam.u[3]) * cam.zoom
		z[k] = a * cam.d[1] + b * cam.d[2] + c * cam.d[3]
	end
	local area = (x[2] - x[1]) * (y[3] - y[1]) - (x[3] - x[1]) * (y[2] - y[1])
	if area > -1e-9 and area < 1e-9 then return end
	local x0, x1 = max(0, floor(min(x[1], x[2], x[3]))), min(cam.w - 1, floor(max(x[1], x[2], x[3])) + 1)
	local y0, y1 = max(0, floor(min(y[1], y[2], y[3]))), min(cam.h - 1, floor(max(y[1], y[2], y[3])) + 1)
	for py = y0, y1 do
		for px = x0, x1 do
			local qx, qy = px + 0.5, py + 0.5
			local w1 = ((x[2] - qx) * (y[3] - qy) - (x[3] - qx) * (y[2] - qy)) / area
			local w2 = ((x[3] - qx) * (y[1] - qy) - (x[1] - qx) * (y[3] - qy)) / area
			local w3 = 1 - w1 - w2
			if w1 >= -0.001 and w2 >= -0.001 and w3 >= -0.001 then
				local d = w1 * z[1] + w2 * z[2] + w3 * z[3]
				local i = py * cam.w + px
				if d < s.z[i] then
					s.z[i] = d
					s.rgb[i * 3], s.rgb[i * 3 + 1], s.rgb[i * 3 + 2] = col[1], col[2], col[3]
						s.mat[i], s.val[i], s.h[i] = mat or 0, val or 0, w1 * p[1][3] + w2 * p[2][3] + w3 * p[3][3]
				end
			end
		end
	end
end
-- one mesh as the geometry shader places it (model frame), coloured as the shading shader does
local function mesh(surfaces, o, m, bones, hide, down, offset)
	local rows, idx, count
	if m.whole then rows, idx, count = o.v, o.idx, o.nt
	else rows, idx, count = ffi.cast("const float*", m.data.getFFIPointer()), nil, m.count / 3 end
	local look = o.look
	local P = {{}, {}, {}}
	for t = 0, count - 1 do
		local q0 = rows + (idx and idx[t * 3] or t * 3) * 17
		local gear = floor((q0[6] + 0.5) * 0.5)
		if not (hide[gear + 1] == 1) then
			local nx, ny, nz = 0, 0, 0
			for k = 0, 2 do
				local q = rows + (idx and idx[t * 3 + k] or t * 3 + k) * 17
				local x, y, z = q[0], q[1], q[2]
				local X, Y, Z, a, b, c = 0, 0, 0, 0, 0, 0
				for j = 0, 3 do
					local w = q[12 + j]
					if w ~= 0 then
						local B = bones[q[8 + j] + 1]
						X = X + (B[1] * x + B[2] * y + B[3] * z + B[4]) * w
						Y = Y + (B[5] * x + B[6] * y + B[7] * z + B[8]) * w
						Z = Z + (B[9] * x + B[10] * y + B[11] * z + B[12]) * w
						a = a + (B[1] * q[3] + B[2] * q[4] + B[3] * q[5]) * w
						b = b + (B[5] * q[3] + B[6] * q[4] + B[7] * q[5]) * w
						c = c + (B[9] * q[3] + B[10] * q[4] + B[11] * q[5]) * w
					end
				end
				local p = P[k + 1]
				p[1], p[2], p[3] = X + offset[1], Y + offset[2], Z
				nx, ny, nz = nx + a, ny + b, nz + c
			end
			nx, ny, nz = norm(nx + 1e-9, ny, nz)
			-- the sprite's frame turns the model round: front up
			local mat = floor((q0[6] - 2 * gear) * 16) + 1
			local lam = max(0, min(1, -nx * LX - ny * LY + nz * LZ))
			local val = lam ^ H.meta.power + (q0[7] - 0.5) - (look.rim or 0) * (1 - max(0, min(1, nz))) + 0.1
			for _, s in ipairs(surfaces) do tri(s, P, {0, 0, 0}, val, mat) end
		end
	end
end

local CW, CH, GW = 400, 360, 66
local function frame(n, objects, view)
	local close = surface(camera(view.d[1], view.d[2], view.d[3], 0, 0, 1, view.c[1], view.c[2], view.c[3], view.zoom, CW, CH))
	-- the game's own look: straight down, one pixel per game pixel, the man facing up the screen
	local game = surface(camera(0, 0, -1, 0, -1, 0, view.gc and view.gc[1] or 0, view.gc and view.gc[2] or 0, 0, 1, GW, GW))
	local ground = {{-70, -70, -0.05}, {70, -70, -0.05}, {70, 70, -0.05}}
	local ground2 = {{-70, -70, -0.05}, {70, 70, -0.05}, {-70, 70, -0.05}}
	for _, s in ipairs({close, game}) do tri(s, ground, {74, 70, 68}) tri(s, ground2, {74, 70, 68}) end
	for _, o in ipairs(objects) do
		for _, d in ipairs(o.list) do mesh({close, game}, o.outfit, d.mesh, d.bones, d.hide, o.down, o.offset or {0, 0}) end
	end
	local f = assert(io.open(string.format("%s/%s.rgb", OUT, n), "wb"))
	f:write(ffi.string(close.rgb, CW * CH * 3))
	f:write(ffi.string(game.rgb, GW * GW * 3))
	f:close()
end
local function copy(list) local out = {} for i, d in ipairs(list) do out[i] = {mesh = d.mesh, bones = d.bones, hide = d.hide} end return out end

-- what has fallen off him: advanced as cloth.objects does, listed in the frame of the living man
local function fallen(goon, place)
	local s = C.state(goon)
	local out = {}
	if not s then return out end
	for _, id in ipairs(s.list) do
		if s.off[id] then
			local r = s.rigs[id]
			C.fall(s, r, H.clock.dt)
			local mats = C.frames(r, place, 0, 0)
			local copyM = {}
			for i, m in ipairs(mats) do copyM[i] = {unpack(m)} end
			out[#out + 1] = {mesh = r.part.mesh, bones = copyM, hide = {}}
		end
	end
	return out
end


local M = H.meta
local function resolve(s, look, k)
	local cam = s.cam
	local w, ht = cam.w, cam.h
	local step = max(1, floor(cam.zoom + 0.5))
	local out = ffi.new("uint8_t[?]", w * ht * 3)
	ffi.copy(out, s.rgb, w * ht * 3)
	for py = 0, ht - 1 do
		for px = 0, w - 1 do
			local i = py * w + px
			local m = s.mat[i]
			if m > 0 then
				local h, near = s.h[i], -1000
				for dy = -2, 2 do for dx = -2, 2 do
					local x, y = px + dx * step, py + dy * step
					if x >= 0 and y >= 0 and x < w and y < ht then
						local j = y * w + x
						if s.mat[j] > 0 and s.h[j] > near then near = s.h[j] end
					end
				end end
				local v = s.val[i] - M.ao * max(0, min(1, (near - h - 1.5) / 9)) + M.lift * max(-1, min(1, (h - M.midHeight) / 8))
				local a, b = look.cuts[m], look.cutsDown[m]
				local level = 1
				for c = 1, 4 do
					local from, to = min(a[c], 1.3), min(b[c], 1.3)
					local cut = k == 0 and a[c] or k == 1 and b[c] or from + (to - from) * k
					if v >= cut then level = level + 1 end
				end
				local col = look.ramps[m][level]
				out[i * 3], out[i * 3 + 1], out[i * 3 + 2] = col[1], col[2], col[3]
			end
		end
	end
	return ffi.string(out, w * ht * 3)
end

local goon = H.goon()
goon.outfit = "truck"
local o = H.outfit("truck")
math.randomseed(3)
local rag, body, cx, cy
local FPS, fade = 15, 0
for f = 0, floor(3.0 * FPS) - 1 do
	local t = f / FPS
	local mats
	for _ = 1, 4 do
		H.tick(1 / 60)
		if t >= 0.6 and not rag then
			rag = R.new(H.skel, H.idle(0), {0, 0}, nil, "dead")
			R.die(rag, {dx = 0, dy = 1, m = 6, offset = 1, way = "stumble", zone = "chest"})
			body = {rag = rag}
			H.hole(goon, 1.5, -3.8, 36.5, 1, 0.7, 0, 1, 0)
		end
		if rag then R.update(rag, 1 / 60) mats = R.matrices(rag) fade = min(1, fade + 1 / 60 / 0.6) else mats = H.idle(floor(t * 20)) end
		C.update(goon, o.rig, nil, mats, body)
	end
	local list = copy(H.draw(goon, mats))
	for _, d in ipairs(fallen(goon, nil)) do list[#list + 1] = d end
	local m = mats[H.bone.Chest]
	local x, y = m[3] * 36 + m[4], m[7] * 36 + m[8]
	cx, cy = cx and cx + (x - cx) * 0.25 or x, cy and cy + (y - cy) * 0.25 or y
	local close = surface(camera(0.3, 0.42, -0.86, 0, 0, 1, cx, cy - 2, 8, 6.6, CW, CH))
	local game = surface(camera(0, 0, -1, 0, -1, 0, cx, cy, 0, 1, GW, GW))
	for _, d in ipairs(list) do mesh({close, game}, o, d.mesh, d.bones, d.hide, false, {0, 0}) end
	local out = assert(io.open(string.format("%s/%03d.rgb", OUT, f + 1), "wb"))
	for _, k in ipairs({rag and 1 or 0, fade}) do
		out:write(resolve(close, o.look, k))
		out:write(resolve(game, o.look, k))
	end
	out:close()
end
if rag then R.remove(rag) end
