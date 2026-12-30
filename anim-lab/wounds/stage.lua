-- The test stage: a man on his feet, shots into him, what is left of him afterwards, as the game would draw it. Runs the
-- shipped code of the folder it is given, so the same scene can be filmed with an older copy.
-- arg: 1 = wounds folder, 2 = output folder, 3 = scene, 4 = code folder (wound_core.lua, wounds.lua ...), 5 = name
local here, out, only, code, tag = arg[1], arg[2], arg[3], arg[4] .. "/", arg[5]
local ffi = require("ffi")
local H = assert(loadfile(here .. "/harness.lua"))()
local C = assert(loadfile(code .. "wound_core.lua"))()
H.C = C
H.M = C.model(H.read(H.mod .. "data/outfits/bandit1.bin"), H.read(H.mod .. "data/outfits/bandit1.idx"), H.skel)
local new = C.wear ~= nil
if not new then C.wearCode = function() return 0 end C.COLOURS.meat = C.COLOURS.flesh end
local R = assert(loadfile(code .. "ragdoll.lua"))()
local Knock = assert(loadfile(code .. "knock.lua"))()
local Draw = assert(loadfile(here .. "/draw.lua"))(H)
local Flinch = new and assert(loadfile(code .. "flinch.lua"))()
local Blood = new and assert(loadfile(code .. "blood.lua"))()
local Bits = new and io.open(code .. "bits.lua") and assert(loadfile(code .. "bits.lua"))()
local Gel = new and io.open(code .. "gel.lua") and assert(loadfile(code .. "gel.lua"))()
local outfits = assert(loadstring(H.read(H.mod .. "data/outfits/outfits.lua")))()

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
U.momentum = Knock.momentum
local volley = {}
U.impulse = function(goon, x, y, nx, ny, m)
	local rag = rags[goon]
	if not rag then return false end
	if not volley.t or clock - volley.t > 0.05 then volley = {t = clock, sum = 0} end
	volley.sum = volley.sum + m
	R.impulse(rag, -x, y, -nx, ny, m, volley.sum)
	return true
end
local realTime = os.time
os.time = function() return 1 end
local errors = 0
local W = assert(loadfile(code .. "wounds.lua"))(U, function(t) errors = errors + 1 print("LOG " .. t) end, C, R, function(name, ...) return assert(loadfile(code .. name))(...) end)
W.install()
W.host({draw3d = function() end, makePair = function() return {} end, show = function() end, release = function() end, toSheet = function() end})
local floorPix = {}
if new then W.worn = true W.stamp = function(x, y, shade, col) floorPix[y * 4096 + x] = col or Blood.colour(shade) end end

local Stage = {}
function Stage.new(o)
	local S = {frames = 0, size = o.size or 128, cx = o.cx or 0, cy = o.cy or 0, log = {}}
	local M = C.model(H.read(H.mod .. "data/outfits/" .. o.outfit .. ".bin"), H.read(H.mod .. "data/outfits/" .. o.outfit .. ".idx"), H.skel)
	Draw.dress(M, outfits.looks[o.outfit])
	local index = M.index
	local goon = {health = o.health or 100, gibs = {1}, getPos = function() return 500, 500 end, createBlood = function() end, getRenderHeight = function() return 10 end}
	S.goon, S.M = goon, M
	local shot = {n = 0}
	goon.onHitBullet = function(self, b) shot.n, shot.b, shot.total, shot.hurt = shot.n + 1, b, (shot.total or 0) + U.momentum(b.weapon.id), (shot.hurt or 0) + b.weapon.damage end
	local rig = {model = {file = "outfits/" .. o.outfit .. ".bin", index = "outfits/" .. o.outfit .. ".idx"}, meta = H.skel}
	local place = {x = 500, y = 500, rot = 0, px = 48, py = 48, size = 96}
	local av = {owner = goon, addShadowSpritebatch = function() end}
	W.watch(goon)
	local fl = Flinch and Flinch.new()
	local idles = #H.read(H.mod .. "data/base_p_idle.bin") / (H.NB * 64)
	local time, last = 0, H.idle()
	local kill
	function S.die(seed, way) kill = {seed = seed or 1, way = way} end
	local buf, wear, at, soft = nil, nil, -1, nil
	local function worn()
		if not new then return nil end
		local st = U.wounds[goon]
		if at == st.version and soft ~= st.soft then           -- only the head swings
			local t0 = os.clock()
			for _ = 1, 20 do C.wearHead(M, st.I, buf, wear) end
			io.write(string.format("HEAD %.2f ms\n", (os.clock() - t0) * 50))
		end
		soft = st.soft
		if at ~= st.version then
			at = st.version
			buf, wear = buf or ffi.new("float[?]", M.nv * 17), wear or ffi.new("float[?]", M.nv)
			ffi.copy(buf, M.v, M.nv * 68)
			if st.D.breaks[1] then C.rebind(st.D, buf, M.nv) end
			local t0 = os.clock()
			S.wornAny = C.wear(M, st.I, buf, wear)
			io.write(string.format("WEAR %.1f ms\n", (os.clock() - t0) * 1000))
		end
		return buf, wear
	end
	function S.fall()
		local rag = R.new(H.skel, last, {0, 0}, nil, "dead")
		R.reframe(rag, {1, 0, 0, 0, 1, 0, 0, 0, 1}, {-500, 500, 0})
		S.body = {rag = rag, gx = 500, gy = 500, cx = -500, cy = 500}
		rags[goon] = rag
		goon.health, goon.dead = 0, true
		return rag
	end
	-- kind = "frag_grenade" | "motion_sensor_mine", at (x, y) from where he stands
	function S.blast(kind, x, y, seed)
		math.randomseed(seed or 1)
		local d = math.sqrt(x * x + y * y)
		W.blast({class = kind, getCenter = function() return 500 + x, 500 + y end})
		goon.lastDamageType = 3
		R.blast(S.fall(), -(500 + x), 500 + y, 1 - d / 260)
	end
	function S.tick()
		clock, time = clock + 1 / 60, time + 1 / 60
		local mats
		if S.body then
			R.update(S.body.rag, 1 / 60)
			S.body.cx, S.body.cy = R.middle(S.body.rag)
			W.update(goon, rig, nil, nil, S.body)
			mats = R.matrices(S.body.rag)
		else
			mats = H.idle(math.floor(time * 12) % idles)
			if fl then
				if shot.n > 0 then
					local b = shot.b
					local side = -(b.x - 500)
					local part = b.um3dPart or math.abs(side) > 7 and (side > 0 and "armL" or "armR") or "torso"
				part = part == "chest" and "torso" or part
					Flinch.hit(fl, part, -b.xNormal, b.yNormal, side, 0, shot.total)
				end
				Flinch.apply(fl, mats, H.skel, index, 1 / 60)
			end
			last = mats
			W.update(goon, rig, place, mats, nil)
			if shot.n > 0 then
				if S.auto then
					goon.health = goon.health - shot.hurt
					if goon.health <= 0 or shot.b.um3dPart == "head" then kill = {seed = S.auto} end
				end
				-- (as the renderer: the rounds of the last moment push together)
				S.push = (clock - (S.pushed or -1) < 0.15 and S.push or 0) + shot.total
				S.pushed = clock
			end
			if kill and shot.n > 0 then
				math.randomseed(kill.seed)
				local b = shot.b
				local part = b.um3dPart
				local rag = S.fall()
				R.die(rag, {dx = -b.xNormal, dy = b.yNormal, m = S.push, offset = -(b.x - 500), headshot = part == "head", way = kill.way,
					zone = part and (part:match("^arm") and "shoulder" or part:match("^leg") and "legs" or part)})
			end
			shot.hurt = 0
			shot.n, shot.total = 0, 0
		end
		W.pieces(av, {})
		if new then W.bleed(goon, mats, 1 / 60) W.flow(1 / 60) end
	end
	-- a round from (x0, y0) to (x1, y1), world; a standing man is hit through the game's own call
	function S.shot(x0, y0, x1, y1, gun, part)
		local b = setmetatable({class = "bullet", x = x0, y = y0, shootX = x0, shootY = y0, tx = x1, ty = y1, xNormal = x1 - x0, yNormal = y1 - y0,
			weapon = gun, um3dPart = part, getDamage = function() return gun.damage end, getDamageType = function() return 2 end}, {__index = class})
		local l = math.sqrt(b.xNormal ^ 2 + b.yNormal ^ 2)
		b.xNormal, b.yNormal = b.xNormal / l, b.yNormal / l
		if not S.body then b.target = goon end
		if part == "head" then b.aimTarget, goon.headshot = goon, true end      -- the game's own word for it
		b:setShootPos()
		b:update()
	end
	function S.at(a, b, f)
		local p, q = S.body.rag.p[a], S.body.rag.p[b or a]
		return -(p[1] + (q[1] - p[1]) * (f or 0)), p[2] + (q[2] - p[2]) * (f or 0)
	end
	function S.frame(label)
		S.frames = S.frames + 1
		local st = U.wounds[goon]
		local cx, cy = S.cx + (S.body and -500 or 0), S.cy + (S.body and 500 or 0)
		local function centred(m, x, y)
			local list = {}
			for b = 1, #m do local q = {} for i = 1, 16 do q[i] = m[b][i] end q[4], q[8] = q[4] - x, q[8] - y list[b] = q end
			return list
		end
		local body = centred(S.body and R.matrices(S.body.rag) or last, cx, cy)
		for i = #body + 1, 23 do body[i] = body[1] end
		local v, w = worn()
		local parts = {}
		for _, P in ipairs(st.pieces) do
			local pm = C.pieceMatrices(P, H.NB)
			for _, b in ipairs(st.D.breaks) do pm[b.slot] = pm[b.bone] end
			parts[#parts + 1] = {mats = centred(pm, cx, cy), only = P.tris, caps = P.cap, holes = P.holes, v = v, wear = w}
		end
		local size = S.size
		local img = ffi.new("uint8_t[?]", size * size * 4)
		for y = 0, size - 1 do for x = 0, size - 1 do
			local wx, wy = 500 - S.cx + x - size / 2, 500 + S.cy + y - size / 2
			local c = floorPix[wy * 4096 + wx]
			local o_ = (y * size + x) * 4
			local tile = (wx % 32 == 0 or wy % 32 == 0) and -9 or ((math.floor(wx / 32) + math.floor(wy / 32)) % 2 == 0 and 3 or 0)
			img[o_], img[o_ + 1], img[o_ + 2], img[o_ + 3] = c and c[1] or 92 + tile, c and c[2] or 90 + tile, c and c[3] or 92 + tile, 255
		end end
		local function over(pic) for i = 0, size * size - 1 do if pic[i * 4 + 3] ~= 0 then for k = 0, 2 do img[i * 4 + k] = pic[i * 4 + k] end end end end
		if parts[1] then over((Draw.pixel(Draw.scene(size, 4, parts), true, 6))) end
		over((Draw.pixel(Draw.scene(size, 4, {{mats = body, holes = st.holes, D = st.D, v = v, wear = w}}), S.body ~= nil, S.body and 8 or H.meta.midHeight)))
		if new then for _, p in ipairs(W.blood.d) do                    -- drops in the air
			Blood.drop(p, function(x, y)
				x, y = x - 500 + S.cx + size / 2, y - 500 - S.cy + size / 2
				if x >= 0 and y >= 0 and x < size and y < size then local c, i = Blood.COLOURS[4], (y * size + x) * 4 img[i], img[i + 1], img[i + 2] = c[1], c[2], c[3] end
			end)
		end end
		local function each(list, draw) for _, p in ipairs(list) do
			draw(p, function(x, y, c)
				x, y = x - 500 + S.cx + size / 2, y - 500 - S.cy + size / 2
				if x >= 0 and y >= 0 and x < size and y < size then local i = (y * size + x) * 4 img[i], img[i + 1], img[i + 2] = c[1], c[2], c[3] end
			end)
		end end
		if Bits then each(W.bits.d, Bits.draw) end
		if Gel then each(W.threads.h, Gel.strip) each(W.threads.t, Gel.draw) end
		local f = assert(io.open(string.format("%s/%s_%03d.rgba", out, tag, S.frames), "wb")) f:write(ffi.string(img, size * size * 4)) f:close()
		if o.close and S.frames % o.close == 0 then
			local all = {{mats = Draw.view(body, -0.35), holes = st.holes, D = st.D, v = v, wear = w}}
			for _, t in ipairs(parts) do all[#all + 1] = {mats = Draw.view(t.mats, -0.35), only = t.only, caps = t.caps, holes = t.holes, v = v, wear = w} end
			local pic, n = Draw.smooth(Draw.scene(size, 6, all))
			f = assert(io.open(string.format("%s/%s_c%03d.rgba", out, tag, S.frames), "wb")) f:write(ffi.string(pic, n * n * 4)) f:close()
		end
		io.write("LABEL ", tag, " ", S.frames, " ", label, "\n")
	end
	function S.run(n, label, every) for i = 1, n do S.tick() if i % (every or 3) == 0 then S.frame(label) end end end
	function S.state()
		local st, low = U.wounds[goon], {}
		for id, g in pairs(st.I.sec) do local s = C.sections(M)[id] low[#low + 1] = string.format("%s%.2f %.2f/%.1f", s.cut, s.f, g.rest, g.bone) end
		table.sort(low)
		return #st.pieces, #st.D.breaks, table.concat(low, "  ")
	end
	return S
end

local scenes = {}
function scenes.arm()
	local S = Stage.new({outfit = "bandit2", size = 160, cx = 0, cy = 37, close = tonumber(os.getenv("CLOSE") or 1000)})
	local gun = {id = "remington_870", ammoType = "12G", damage = 13}
	local rng = C.rng(5)
	local function blast(x, y, ux, uy, dist, n, spread)
		for _ = 1, n do
			local a, b = rng.normal(spread), rng.normal(spread)
			local px, py = x - uy * a + ux * b * 0.6, y + ux * a + uy * b * 0.6
			S.shot(px - ux * dist, py - uy * dist, px + ux * 2, py + uy * 2, gun)
		end
	end
	S.run(24, "whole")
	blast(500 - 10.4, 500, 0, 1, 85, 6, 1.6)
	S.run(66, "1: six of the nine pellets land. He stands")
	print("STATE 1", S.state())
	S.die(4, "spin")
	blast(500 - 10.4, 500, 0, 1, 60, 9, 1.4)
	S.run(300, "2: the whole shell. It kills, the arm is off")
	print("STATE 2", S.state())
end
-- <weapon>_<part>: rounds into one part of him until he falls, and some more into the same part as he lies
local GUNS = {
	pistol = {gun = {id = "glock18", ammoType = "9x19MM", damage = 31}, gap = 15, stand = 4, more = 5, spread = 0.7},
	rifle = {gun = {id = "ar15", ammoType = "5.56x45MM", damage = 45}, gap = 6, stand = 3, more = 4, spread = 0.9},
	heavy = {gun = {id = "hk417", ammoType = "7.62x51MM", damage = 60}, gap = 12, stand = 2, more = 2, spread = 0.9},
	shotgun = {gun = {id = "remington_870", ammoType = "12G", damage = 13}, gap = 54, stand = 2, more = 0, spread = 1.4, pellets = 10},
}
local AIM = {head = {0, "neck", "head", 0.7}, chest = {1.5, "pelvis", "chest", 0.85}, armL = {10.4, "shL", "elL", 0.62}, legL = {4, "hipL", "knL", 0.6}}
for w, G in pairs(GUNS) do for part, A in pairs(AIM) do scenes[w .. "_" .. part] = function()
	local S = Stage.new({outfit = "bandit2", size = 160, cx = 0, cy = 30, close = tonumber(os.getenv("CLOSE") or 1000)})
	local rng = C.rng(11)
	S.auto = 4
	local label = "Unhurt"
	S.run(18, label)
	local fired, more = 0, 0
	while fired < G.stand and not S.body or more < G.more do
		local n = G.pellets or 1
		if S.body then more = more + 1 if more == 1 then S.run(75, label) end else fired = fired + 1 end
		if w == "shotgun" and fired == 1 and part ~= "head" then n = 6 end
		label = S.body and "Down, and still shot at" or "Hit " .. fired
		for _ = 1, n do
			local a = rng.normal(G.spread)
			if S.body then
				local x, y = S.at(A[2], A[3], A[4])
				local mx, my = S.at("pelvis", "chest", 0.5)
				local ux, uy = part == "chest" and 0.5 or mx - x, part == "chest" and 0.86 or my - y
				local l = math.sqrt(ux * ux + uy * uy) ux, uy = ux / l, uy / l
				x, y = x - uy * a, y + ux * a
				S.shot(x - ux * 60, y - uy * 60, x + ux * 2, y + uy * 2, G.gun, part)
			else
				local x = 500 - A[1] + a
				S.shot(x, 440, x, 500, G.gun, part)
			end
		end
		S.run(S.body and w == "rifle" and 6 or G.gap, label)
	end
	S.run(part == "head" and 300 or 150, label)
	print("STATE", S.state())
end end end
for name, q in pairs({grenade_near = {"frag_grenade", -14, -22}, grenade_far = {"frag_grenade", -40, -60}, mine_near = {"motion_sensor_mine", -5, -9}}) do scenes[name] = function()
	local S = Stage.new({outfit = "bandit2", size = 288, cx = -60, cy = 62, close = 1000})
	S.run(18, "Unhurt")
	S.blast(q[1], q[2], q[3], 3)
	S.run(240, name:match("^mine") and "The mine goes off" or "The grenade goes off")
	print("STATE", S.state())
end end
assert(scenes[only], "no such scene")()
print("errors", errors)
