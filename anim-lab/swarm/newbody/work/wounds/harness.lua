-- shared by tests.lua and preview.lua: the real mesh, skeleton, ragdoll and wound_core, outside the game
package.path = package.path
local H = {}
local here = arg[1]                               -- .../anim-lab/wounds
local mod = here .. "/../mod/um_player3d/files/"
H.here, H.mod = here, mod
local function read(p) local f = assert(io.open(p, "rb"), p) local d = f:read("*a") f:close() return d end
H.read = read
H.C = assert(loadfile(here .. "/wound_core.lua"))()
H.R = assert(loadfile(os.getenv("WOUND_RAGDOLL") or (mod .. "ragdoll.lua")))()
local skelP = assert(loadstring(read(mod .. "data/skel_p.lua")))()
local goon = assert(loadstring(read(mod .. "data/goon.lua")))()
H.meta = assert(loadstring(read(mod .. "data/meta.lua")))()
local outfits = assert(loadstring(read(mod .. "data/outfits/outfits.lua")))()
H.look = outfits.looks.bandit1
local at, tails = {}, {}
for i, n in ipairs(goon.names) do at[n] = i end
for i, n in ipairs(skelP.names) do          -- as renderer.lua builds outfitMeta
	local h, g = skelP.heads[i], at[n]
	local a, b = goon.heads[g], goon.tails[g]
	tails[i] = {h[1] + b[1] - a[1], h[2] + b[2] - a[2], h[3] + b[3] - a[3]}
end
H.skel = {names = skelP.names, heads = skelP.heads, tails = tails}
H.M = H.C.model(read(mod .. "data/outfits/bandit1.bin"), read(mod .. "data/outfits/bandit1.idx"), H.skel)
H.NB = #skelP.names
function H.identity()
	local m = {}
	for b = 1, H.NB do m[b] = {1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1} end
	return m
end
function H.idle(frame)
	local ffi = require("ffi")
	local bytes = read(mod .. "data/base_p_idle.bin")
	local f = ffi.cast("const float*", bytes)
	local m = {}
	for b = 1, H.NB do
		m[b] = {}
		for i = 1, 16 do m[b][i] = f[((frame or 0) * H.NB + b - 1) * 16 + i - 1] end
	end
	return m
end
-- a body that fell after a push; rag coordinates = model coordinates here
function H.fallen(px, py, seed, style)
	math.randomseed(seed or 3)
	local rag = H.R.new(H.skel, H.idle(), {px, py}, nil, style or "dead")
	for _ = 1, 500 do if rag.done then break end H.R.update(rag, 0.05) end
	return rag
end
-- apply one bullet to a standing pose
function H.shoot(holes, mats, x, y, dx, dy, kind, damage, ammo, pellet, rng, D)
	local hs, first = H.C.shot(H.M, mats, {x = x, y = y, dx = dx, dy = dy}, kind, damage, ammo, pellet, rng, D and D.gone)
	for _, h in ipairs(hs) do H.C.addHole(holes, h) end
	return hs, first
end
-- a track through flesh and bone, as wounds.lua makes it from a shot's holes
function H.wound(I, holes, first, damage, ammo, pellet, dist, mx, my, M)
	if not first then return end
	local R, power, bone = H.C.round(ammo, damage, pellet, dist or 100)
	local out = holes[2]
	local len = out and math.sqrt((out.x - holes[1].x) ^ 2 + (out.y - holes[1].y) ^ 2 + (out.z - holes[1].z) ^ 2) or (first.region == H.C.TORSO and 10 or 6)
	local k = H.C.kick(damage, pellet)
	k = k * (not pellet and 0.6 or (dist or 100) < 45 and 1.3 or 1)
	H.C.wound(M or H.M, I, first, {R = R, power = power, bone = bone, len = len, deep = out ~= nil, mx = (mx or 0) * k, my = (my or 1) * k, t = 1})
end
-- one bullet straight into the front of a standing body at (x, height z), flying +y
function H.at(I, holes, x, z, damage, ammo, pellet, dist, M)
	local C = H.C
	M = M or H.M
	local hits = C.cast(M, H.idle(), {x, -60, z}, {0, 1, 0})
	local pass = C.passages(hits)[1]
	if not pass then return nil end
	local entry, exit = C.sizes(ammo, damage, pellet)
	local function hole(t, r, code) return {x = t.p[1], y = t.p[2], z = t.p[3], ax = t.a[1], ay = t.a[2], az = t.a[3], r = r, code = code, region = t.region, bone = t.bone, tri = t.tri, at = t.w} end
	local hs = {hole(pass.entry, entry, 1)}
	if exit and pass.exit then hs[2] = hole(pass.exit, exit, 2) end
	for _, q in ipairs(hs) do C.addHole(holes, q) end
	H.wound(I, hs, pass.entry, damage, ammo, pellet, dist, 0, 1, M)
	return pass.entry
end
return H
