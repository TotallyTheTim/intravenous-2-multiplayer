-- shared by test_active.lua and sim_active.lua: the mod's skeleton and idle pose, a ragdoll.lua of choice
local root, code = arg[1], arg[2]
local function read(n, dir) local f = assert(io.open((dir or root) .. "/" .. n, "rb")) local d = f:read("*a") f:close() return d end
local function chunk(n, dir) return assert(loadstring(read(n, dir), n))() end
local C = {}
C.K, C.R, C.N = chunk("pose.lua"), chunk("ragdoll.lua", code), chunk("knock.lua", code)
local ffi = require("ffi")
local goon, skelP = chunk("data/goon.lua"), chunk("data/skel_p.lua")
local S = C.K.skeleton(skelP.names, skelP.heads)
local at = {} for i, n in ipairs(goon.names) do at[n] = i end
local meta = {names = skelP.names, heads = skelP.heads, tails = {}}
for i, n in ipairs(skelP.names) do
	local h, g = skelP.heads[i], at[n]
	local a, b = goon.heads[g], goon.tails[g]
	meta.tails[i] = {h[1] + b[1] - a[1], h[2] + b[2] - a[2], h[3] + b[3] - a[3]}
end
local idle = {}
do
	local d = read("data/base_p_idle.bin")
	local f = ffi.cast("const float*", d)
	for b = 0, #skelP.names - 1 do local m = {} for k = 0, 15 do m[k + 1] = f[b * 16 + k] end idle[b + 1] = m end
end
C.meta, C.pose = meta, C.K.matrices(S, C.K.fromMatrices(S, idle))
C.index = {} for i, n in ipairs(meta.names) do C.index[n] = i end
-- the man faces -y. from: "front" = the shot travels +y, "behind" = -y, "left"/"right" = it comes from that side
C.DIRS = {front = {0, 1}, behind = {0, -1}, left = {-1, 0}, right = {1, 0}}
-- o = {from, T (strength seconds; nil = as rolled), zone, way, weapon, unconscious, lame, seed}
function C.body(o)
	math.randomseed(o.seed or 1)
	local R = o.module or C.R
	local rag = R.new(C.meta, C.pose, {0, 0}, o.around, o.unconscious and "out" or "dead")
	rag.um3dLame = o.lame
	local info = function() end
	local function hit()
		if o.unconscious then
			local d = C.DIRS[o.from or "front"]
			for _, n in ipairs({"chest", "neck", "head", "shL", "shR"}) do
				local w = rag.was[n] w[1], w[2] = w[1] - d[1] * 14 / 120, w[2] - d[2] * 14 / 120
			end
			return
		end
		local d = C.DIRS[o.from or "front"]
		local w = o.weapon or "vp9"
		local m = o.knife and 3 or C.N.momentum(w) * C.N.WEAPONS[w][2]
		R.die(rag, {dx = d[1], dy = d[2], m = m, offset = o.offset or 0, zone = o.zone or "chest", way = o.way or (o.knife and "sack" or nil), knife = o.knife})
		if o.T and rag.T then rag.T = o.T end          -- a length forced by the test
	end
	return rag, hit
end
return C
