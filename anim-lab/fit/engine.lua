-- The fast half of the fitter, run in the game's own LuaJIT: pose matrices from the ragdoll, and a rasteriser that does the
-- same supersample + shrink as goon_preview.py. Buffers belong to Python and arrive as addresses.
local ffi, R = require("ffi"), RAGDOLL
local floor, ceil, sqrt, abs, max, min = math.floor, math.ceil, math.sqrt, math.abs, math.max, math.min
local function doubles(addr) return ffi.cast("double*", addr) end

local NAMES = {"Hips","Spine","Chest","Neck","Head","Clavicle.L","UpperArm.L","ForeArm.L","Hand.L","Clavicle.R","UpperArm.R",
	"ForeArm.R","Hand.R","UpperLeg.L","LowerLeg.L","Foot.L","UpperLeg.R","LowerLeg.R","Foot.R","Flap.L","Flap.R"}
local JOINTS = {"head","neck","chest","pelvis","shL","elL","wrL","shR","elR","wrR","hipL","knL","anL","hipR","knR","anR"}
local rag

-- heads/tails: bones x 6 doubles; roll: how far the shirt flaps slide. Writes the rest position of each joint (16 x 3).
function skeleton(skelAddr, restAddr, roll, shrug)
	local s, out, meta, id = doubles(skelAddr), doubles(restAddr), {names = NAMES, heads = {}, tails = {}, roll = roll, shrug = shrug}, {}
	for i = 0, #NAMES - 1 do
		meta.heads[i + 1] = {s[i * 6], s[i * 6 + 1], s[i * 6 + 2]}
		meta.tails[i + 1] = {s[i * 6 + 3], s[i * 6 + 4], s[i * 6 + 5]}
		id[i + 1] = {1,0,0,0, 0,1,0,0, 0,0,1,0, 0,0,0,1}
	end
	rag = R.new(meta, id, {0, 0}, nil, "dead")
	for j, n in ipairs(JOINTS) do for k = 1, 3 do out[(j - 1) * 3 + k - 1] = rag.start[n][k] end end
end

function matrices(pointsAddr, outAddr)
	local p, out, pts = doubles(pointsAddr), doubles(outAddr), {}
	for j, n in ipairs(JOINTS) do pts[n] = {p[(j - 1) * 3], p[(j - 1) * 3 + 1], p[(j - 1) * 3 + 2]} end
	rag.p = pts
	local m = R.matrices(rag)
	for b = 1, #NAMES do for k = 1, 16 do out[(b - 1) * 16 + k - 1] = m[b][k] end end
end

local cap, depth, mat, part, nx, ny, nz, cav = 0
local function room(n)
	if n * n <= cap then return end
	cap = n * n
	depth, mat, part = ffi.new("double[?]", cap), ffi.new("int[?]", cap), ffi.new("int[?]", cap)
	nx, ny, nz, cav = ffi.new("double[?]", cap), ffi.new("double[?]", cap), ffi.new("double[?]", cap), ffi.new("double[?]", cap)
end

-- tris: ntri x 21 doubles = 3 x (x, y in samples, z, normal) + material, part, relief.
-- out: size*size x 8 = coverage, material, part, height, normal, relief of each game pixel
function raster(triAddr, ntri, size, ss, outAddr)
	local n = size * ss
	room(n)
	local T, out = doubles(triAddr), doubles(outAddr)
	for i = 0, n * n - 1 do depth[i] = -1e9 end
	for t = 0, ntri - 1 do
		local v = T + t * 21
		local x0, y0, z0, x1, y1, z1, x2, y2, z2 = v[0], v[1], v[2], v[6], v[7], v[8], v[12], v[13], v[14]
		local den = (y1 - y2) * (x0 - x2) + (x2 - x1) * (y0 - y2)
		if abs(den) >= 1e-9 then
			local left, right = max(ceil(min(x0, x1, x2)), 0), min(floor(max(x0, x1, x2)), n - 1)
			local top, bottom = max(ceil(min(y0, y1, y2)), 0), min(floor(max(y0, y1, y2)), n - 1)
			for y = top, bottom do
				for x = left, right do
					local a = ((y1 - y2) * (x - x2) + (x2 - x1) * (y - y2)) / den
					local b = ((y2 - y0) * (x - x2) + (x0 - x2) * (y - y2)) / den
					local c = 1 - a - b
					if a >= -1e-5 and b >= -1e-5 and c >= -1e-5 then
						local z, i = a * z0 + b * z1 + c * z2, y * n + x
						if z > depth[i] then
							depth[i], mat[i], part[i], cav[i] = z, v[18], v[19], v[20]
							local X, Y, Z = a * v[3] + b * v[9] + c * v[15], a * v[4] + b * v[10] + c * v[16], a * v[5] + b * v[11] + c * v[17]
							local l = sqrt(X * X + Y * Y + Z * Z) + 1e-9
							nx[i], ny[i], nz[i] = X / l, Y / l, Z / l
						end
					end
				end
			end
		end
	end
	local mats, parts = ffi.new("int[16]"), ffi.new("int[32]")
	for gy = 0, size - 1 do
		for gx = 0, size - 1 do
			local count, h, X, Y, Z, C = 0, 0, 0, 0, 0, 0
			ffi.fill(mats, ffi.sizeof(mats)); ffi.fill(parts, ffi.sizeof(parts))
			for sy = gy * ss, gy * ss + ss - 1 do
				for sx = gx * ss, gx * ss + ss - 1 do
					local i = sy * n + sx
					if depth[i] > -1e8 then
						count, h, C = count + 1, h + depth[i], C + cav[i]
						X, Y, Z = X + nx[i], Y + ny[i], Z + nz[i]
						mats[mat[i]] = mats[mat[i]] + 1; parts[part[i]] = parts[part[i]] + 1
					end
				end
			end
			local o = out + (gy * size + gx) * 8
			if count == 0 then
				o[0], o[1], o[2], o[3], o[4], o[5], o[6], o[7] = 0, 0, -1, -1000, 0, 0, 0, 0
			else
				local m, q = 0, 0
				for k = 1, 15 do if mats[k] > mats[m] then m = k end end
				for k = 1, 31 do if parts[k] > parts[q] then q = k end end
				local l = sqrt(X * X + Y * Y + Z * Z) + 1e-9
				o[0], o[1], o[2], o[3], o[4], o[5], o[6], o[7] = count / (ss * ss), m, q, h / count, X / l, Y / l, Z / l, C / count
			end
		end
	end
end
