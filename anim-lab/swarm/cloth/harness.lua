-- shared by tests.lua and film.lua: the real cloth.lua, ragdoll.lua, outfit meshes and skeleton, outside the game
local ffi = require("ffi")
local H = {}
local here = arg[1]                                   -- .../anim-lab/swarm/cloth
local mod = here .. "/../../mod/um_player3d/files/"
H.here, H.mod = here, mod
local function read(p) local f = io.open(p, "rb") if not f then return nil end local d = f:read("*a") f:close() return d end
H.read = read
local function lua(p) return assert(loadstring(assert(read(p), p), p))() end

local clock = {t = 100, dt = 1 / 60}
H.clock = clock
local drawn = {}                                      -- what the last geometry() drew
H.drawn = drawn
local shader = {bones = nil, hide = {}}
function shader:hasUniform() return true end
function shader:send(name, ...)
	if name == "gearHide" then
		self.hide = {...}
	elseif name == "bones" then
		local list = {...}
		table.remove(list, 1)
		local copy = {}
		for i, m in ipairs(list) do copy[i] = {unpack(m)} end
		self.bones = copy
	end
end
H.shader = shader
love = {
	timer = {getTime = function() return clock.t end, getDelta = function() return clock.dt end},
	data = {newByteData = function(n)
		local d = ffi.new("uint8_t[?]", n)
		return {buf = d, size = n, getFFIPointer = function() return d end}
	end},
	graphics = {
		newMesh = function(_, n) return {count = n, setVertices = function(self, d) self.data = d end} end,
		draw = function(mesh) drawn[#drawn + 1] = {mesh = mesh, bones = shader.bones, hide = shader.hide} end,
		newCanvas = function() return {setFilter = function() end} end,
		newQuad = function() return {} end,
	},
}
local U = {geometry = shader, wounds = {}, goons = {blasts = {}}}
H.U = U
function U.read(name)
	if name:match("^data/outfits/.*%.[bi]") then return read(here .. "/" .. name) end
	return read(mod .. name)
end
H.NB = 23
H.C = assert(loadfile(here .. "/cloth.lua"))(U, print, H.NB)
H.R = assert(loadfile(mod .. "ragdoll.lua"))()
H.skelP = lua(mod .. "data/skel_p.lua")
H.meta = lua(mod .. "data/meta.lua")
H.outfits = lua(mod .. "data/outfits/outfits.lua")
local goonMeta = lua(mod .. "data/goon.lua")
local at, tails = {}, {}
for i, n in ipairs(goonMeta.names) do at[n] = i end
for i, n in ipairs(H.skelP.names) do          -- as renderer.lua builds outfitMeta
	local h, g = H.skelP.heads[i], at[n]
	local a, b = goonMeta.heads[g], goonMeta.tails[g]
	tails[i] = {h[1] + b[1] - a[1], h[2] + b[2] - a[2], h[3] + b[3] - a[3]}
end
H.skel = {names = H.skelP.names, heads = H.skelP.heads, tails = tails}
H.bone = {}
for i, n in ipairs(H.skelP.names) do H.bone[n] = i end

local idleBytes = read(mod .. "data/base_p_idle.bin")
local walkBytes = read(mod .. "data/base_p_walk.bin")
local function clip(bytes, frame)
	local f = ffi.cast("const float*", bytes)
	local n = #H.skelP.names
	local frames = #bytes / (n * 64)
	local m = {}
	for b = 1, n do
		m[b] = {}
		for i = 1, 16 do m[b][i] = f[((frame % frames) * n + b - 1) * 16 + i - 1] end
	end
	for b = n + 1, H.NB do m[b] = {1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1} end
	return m
end
function H.idle(frame) return clip(idleBytes, frame or 0) end
function H.walk(frame) return clip(walkBytes, frame or 0) end

local outfit = {}
function H.outfit(name)
	local o = outfit[name]
	if o then return o end
	local file, index = "outfits/" .. name .. ".bin", "outfits/" .. name .. ".idx"
	local bytes, ib = read(here .. "/data/" .. file), read(here .. "/data/" .. index)
	o = {name = name, bytes = bytes, ib = ib, v = ffi.cast("const float*", bytes), idx = ffi.cast("const uint32_t*", ib), nt = #ib / 12, nv = #bytes / 68,
		look = H.outfits.looks[name]}
	o.rig = {model = {mesh = {whole = o}, file = file, index = index}}
	outfit[name] = o
	return o
end

local goons = 0
function H.goon(x, y)
	goons = goons + 1
	local goon = {x = x or 0, y = y or 0, id = goons, getRenderHeight = function() return 10 end}
	U.wounds[goon] = {holes = {}, D = {lost = {}, split = false, version = 0}}
	return goon
end
-- a bullet's entry hole on the body at rest, as the wounds module keeps them
function H.hole(goon, x, y, z, region, r, ax, ay, az)
	local holes = U.wounds[goon].holes
	holes[#holes + 1] = {x = x, y = y, z = z, r = r or 0.7, region = region or 1, code = 1, ax = ax or 0, ay = ay or 1, az = az or 0}
end
function H.tick(dt)
	clock.dt = dt
	clock.t = clock.t + dt
end
-- what draw3d would draw for him now: a list of {mesh, bones, hide}
function H.draw(goon, bones, cx, cy)
	for i = #drawn, 1, -1 do drawn[i] = nil end
	local wrapped = H.C.wrap(goon, nil, bones, cx, cy)
	shader.bones, shader.hide = bones, {}
	if wrapped then wrapped.geometry(shader, H.outfit(goon.outfit).rig.model)
	else drawn[1] = {mesh = {whole = H.outfit(goon.outfit)}, bones = bones, hide = {}} end
	return drawn
end
return H
