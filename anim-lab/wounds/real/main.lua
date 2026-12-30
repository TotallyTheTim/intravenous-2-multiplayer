local plainLoad = loadstring
function loadstring(s, n) return plainLoad(s, n and n:gsub("^um3d/", "@") or n) end      -- names in the profile
-- see run.py. args: the renderer's files, the mod's files (data), path to write to, scene
local lg = love.graphics
local realTime = love.timer.getTime
local files, mod, outPath, scene
local logFile
local function say(...)
	local t = {} for i = 1, select("#", ...) do t[#t + 1] = tostring(select(i, ...)) end
	logFile:write(table.concat(t, " ") .. "\n") logFile:flush()
end
local clock, DT = 1000, 1 / 60
love.timer.getTime = function() return clock end
love.timer.getDelta = function() return DT end
-- the game's colours run to 255
local raw = lg.setColor
lg.setColorRaw = raw
lg.setColor = function(r, g, b, a) if type(r) == "table" then r, g, b, a = unpack(r) end raw(r / 255, g / 255, b / 255, (a or 255) / 255) end
math.round = function(x) return math.floor(x + 0.5) end

---------------------------------------------------------------------------------------------- the game, as far as it matters
local batches, order = {}, 0
local B = {} B.__index = B
local nothing = function() end
for _, n in ipairs({"setDrawCallback", "setWorldDepthWrite", "increaseVisibility", "markAsActive", "setShouldSortSprites", "setVertexAttributes",
	"setVertexAttribute", "flushVertexData", "getDrawCallback", "getShader", "getWorldDepthWrite", "setShader", "setSpriteHeight"}) do B[n] = nothing end
function B:setWorldSortHeight(h) self.sort = h end
function B:getWorldSortHeight() return self.sort end
function B:allocateSlot() self.n = self.n + 1 return self.n end
function B:deallocateSlot(s) self.at[s] = nil end
function B:setColor(r, g, b, a) self.colour = {r, g, b, a} end
function B:updateSprite(s, ...) self.at[s] = {self.colour, ...} end
B.updateSpriteInstant = B.updateSprite
local function newBatch(name, image, sort)
	if batches[name] then return batches[name], false end
	order = order + 1
	batches[name] = setmetatable({name = name, image = image, n = 0, at = {}, sort = sort or 0, order = order, colour = {255, 255, 255, 255}, worldPass = 2}, B)
	return batches[name], true
end
local bullet = {update = function(self) self.x, self.y = self.x + self.xNormal * self.step, self.y + self.yNormal * self.step end, setShootPos = nothing}
local function avatarFor(owner, anim, sort, id)
	local a = {x = 0, y = 0, rot = 0, alpha = 1, images = {rotOffset = 0}, origOffX = 32, origOffY = 32, spriteBatch = newBatch("game_" .. id, nil, sort),
		shadowSpriteBatch = {depth = 1, getDrawCallback = nothing}, getCycle = function() return clock % 1 end}
	a.spriteBatch.batchID = id
	return {owner = owner, curAnimObjs = {[1] = {a}}, curSectionAnim = {[1] = anim}, anim = a, addShadowSpritebatch = nothing, removeShadowSpritebatch = nothing}
end
local function actorAt(class, x, y, anim)
	local g = {class = class, x = x, y = y, health = 100, facing = 0}
	function g:getPos() return self.x, self.y end
	function g:setPos(nx, ny) self.x, self.y = nx, ny end
	function g:getAngleRotation() return math.deg(self.facing) end
	function g:getRenderHeight() return 100 end
	function g:getAvatar() return self.av end
	function g:onHitBullet(b)
		self.headshot = b.crit or false
		self._attacker, self.lastDamageType = b.firer, 2
		self.health = self.health - b.damage * (b.crit and 4 or 1)
		if self.health <= 0 and not self.immortal then self.dead = true end
	end
	g.av = avatarFor(g, anim, 100, class)
	return g
end
local ply, U, env
local function load()
	U = {read = function(name)
		for _, dir in ipairs({files, mod}) do
			local f = io.open(dir .. "/" .. name, "rb")
			if f then local d = f:read("*a") f:close() return d end
		end
	end}
	ply = actorAt("player", 300, 420, "player_unarmed_idle")
	env = setmetatable({shaders = {}, shadowMapping = {maxHeight = 500, vertexAttributes = {{"h", "float", 4}}},
		playerAvatar = {SECTIONS = {TORSO = 1}, draw = nothing, drawOutline = nothing, drawTorso = nothing, leaveVisibilityRange = nothing, clearAllSprites = nothing, remove = nothing},
		tdas = {getAnimName = function(a) return a end},
		render = {initActorSpritebatch = function(_, name, image) return (newBatch(name, image)) end},
		spriteBatchController = {newSpriteBatch = function(_, name, image) return newBatch("shadow_" .. name, image) end},
		fakeShadows = {addFakeShadowSpriteBatch = nothing}, actor = {DAMAGE_TYPE = {MELEE = 1, BULLET = 2, EXPLOSION = 3}},
		world = {PHYS_CATEGORIES = {WALL = 2, OBJECT = 4}}, objects = {getClassData = function() return bullet end},
		game = {playerActor = ply, addBullet = nothing, createEffect = nothing, dealExplosionDamage = nothing,
			worldObject = {getPhysics = function() return {rayCast = nothing, queryBoundingBox = nothing} end, getObjects = function() return {} end}}}, {__index = _G})
	env._G = env
	local chunk = assert(loadstring(U.read("renderer.lua"), "renderer.lua"))
	setfenv(chunk, env)
	local t = realTime()
	chunk(U, function(s) say("log:", s) end)
	say(string.format("renderer loaded in %.0f ms", (realTime() - t) * 1000))
end

local GUNS = {
	pistol = {id = "p89", ammoType = "9x19MM", damage = 32}, rifle = {id = "ar15", ammoType = "5.56x45MM", damage = 45}, heavy = {id = "scar", ammoType = "7.62x51MM", damage = 70},
	shotgun = {id = "870", ammoType = "12G", damage = 13, pellets = 9},
}
-- one shot at (tx, ty): straight on when `aimed` (the game's aim help), crit = a headshot as the game counts them
local function shoot(goons, from, tx, ty, gun, opt)
	opt = opt or {}
	local w = GUNS[gun]
	for i = 1, w.pellets or 1 do
		local a = math.atan2(ty - from[2], tx - from[1]) + (w.pellets and (math.random() - 0.5) * 0.09 or 0)
		local b = setmetatable({class = "bullet", x = from[1], y = from[2], shootX = from[1], shootY = from[2], xNormal = math.cos(a), yNormal = math.sin(a), step = 0,
			damage = w.damage, weapon = w, firer = ply, crit = opt.crit, getDamage = function() return w.damage end, getDamageType = function() return 2 end}, {__index = bullet})
		b:setShootPos()
		if opt.crit then b.aimTarget = goons[1] end
		env.game.addBullet(b)
		-- the game: stops in the first man its line reaches (a circle), else flies on
		local first, near
		for _, g in ipairs(goons) do
			if not g.dead then
				local dx, dy = g.x - from[1], g.y - from[2]
				local along, off = dx * b.xNormal + dy * b.yNormal, math.abs(dx * b.yNormal - dy * b.xNormal)
				if along > 0 and off < 13 and (not near or along < near) then first, near = g, along end
			end
		end
		b.step = first and near - 8 or 400
		b:update()
		if first then first:onHitBullet(b) end
	end
end
local function frame(goons, onlyDraw)
	clock = clock + DT
	for _, g in ipairs(goons) do
		local a = g.av.anim
		a.x, a.y, a.rot = g.x, g.y, g.facing
		if g.dead and g.av.anim.spriteBatch.batchID ~= "player_dead" then a.spriteBatch = newBatch("game_dead", nil, 40) a.spriteBatch.batchID = "player_dead" end
		env.playerAvatar.draw(g.av, 0, 0)
	end
	local a = ply.av.anim
	a.x, a.y, a.rot = ply.x, ply.y, 0
	env.playerAvatar.draw(ply.av, 0, 0)
end
local function picture(canvas, x, y, w, h, zoom, cx, cy)
	local list = {}
	for _, b in pairs(batches) do if b.image and not b.name:find("^shadow_") then list[#list + 1] = b end end
	table.sort(list, function(p, q) if p.sort ~= q.sort then return p.sort < q.sort end return p.order < q.order end)
	lg.push("all") lg.reset() lg.setCanvas(canvas) lg.setScissor(x, y, w * zoom, h * zoom)
	raw(0.36, 0.35, 0.33) lg.rectangle("fill", x, y, w * zoom, h * zoom)
	raw(0.40, 0.39, 0.37) for i = 0, w / 32 do for j = 0, h / 32 do if (i + j) % 2 == 0 then lg.rectangle("fill", x + i * 32 * zoom, y + j * 32 * zoom, 32 * zoom, 32 * zoom) end end end
	lg.translate(x, y) lg.scale(zoom) lg.translate(-cx, -cy)
	for _, b in ipairs(list) do
		for s = 1, b.n do
			local q = b.at[s]
			if q then raw(q[1][1] / 255, q[1][2] / 255, q[1][3] / 255, q[1][4] / 255) lg.draw(b.image, unpack(q, 2)) end
		end
	end
	lg.pop()
end
local function save(canvas, path)
	local f = assert(io.open(path, "wb")) f:write(canvas:newImageData():encode("png"):getString()) f:close()
end

---------------------------------------------------------------------------------------------- scenes
-- shots = {time, function}; the picture is a row of moments
local function goonAt(x, y, facing, look) local g = actorAt("goon", x, y, "actor_unarmed_idle") g.animVar = look or "bandit1" g.facing = facing or 0 return g end
local FROM = {300, 420}
local SCENES = {
	head = {{"shotgun, headshot", "shotgun", {crit = true}, {0.3}}, {"rifle, headshots", "rifle", {crit = true}, {0.3, 0.5, 0.7}}, {"pistol, headshots", "pistol", {crit = true}, {0.3, 0.6, 0.9}}},
	body = {{"shotgun x2", "shotgun", {}, {0.3, 0.9}}, {"rifle x5", "rifle", {}, {0.3, 0.4, 0.5, 0.6, 0.7}}, {"pistol x4", "pistol", {}, {0.3, 0.6, 0.9, 1.2}}},
	arm = {{"shotgun x2 at an arm", "shotgun", {off = 9}, {0.3, 0.9}}, {"rifle x5 at an arm", "rifle", {off = 9}, {0.3, 0.45, 0.6, 0.75, 0.9}}, {"pistol x4 at an arm", "pistol", {off = 9}, {0.3, 0.6, 0.9, 1.2}}},
	-- lying: two shells into an arm; a grenade beside him, standing
	off = {{"shells into an arm, lying", "shotgun", {lying = "elL"}, {0.1, 1.9, 2.0}}, {"rifle into a leg, lying", "rifle", {lying = "knR"}, {0.1, 0.2, 0.3, 1.6, 1.7, 1.8, 1.9, 2.0, 2.1}}, {"grenade", "grenade", {}, {0.3}}},
}
local MOMENTS = {0.25, 0.35, 0.45, 0.95, 1.1, 1.4, 2.2, 6}
local function film(rows)
	local W, H, Z = 130, 150, 2
	local sheet = lg.newCanvas(W * Z * #MOMENTS, (H * Z + 18) * #rows)
	for r, row in ipairs(rows) do
		local label, gun, opt, times = unpack(row)
		local x, y = 300 + r * 400, 300                -- each on a clean floor
		ply.x, ply.y = x, y + 130
		local g = goonAt(x, y, 0.4, ({"bandit1", "bandit2", "bandit3"})[r])
		local goons, t, shot, m = {g}, 0, 1, 1
		for _ = 1, 370 do
			t = t + DT
			if times[shot] and t >= times[shot] then 
				local body = U.goons.bodies[g]
				if gun == "grenade" then
					local thing = {class = "frag_grenade", getCenter = function() return x + 14, y + 8 end}
					env.game.createEffect("grenade_explosion", x + 14, y + 8)
					g.dead, g.health, g.lastDamageType = true, 0, 3
					env.game.dealExplosionDamage(300, thing)
				elseif opt.lying and body then
					local p = body.rag.p[opt.lying]
					shoot(goons, {-p[1], p[2] + 40}, -p[1], p[2], gun, opt)
				else shoot(goons, {x, y + 130}, x + (opt.off or 0), y, gun, opt) end
				shot = shot + 1 end
			frame(goons)
			if MOMENTS[m] and t >= MOMENTS[m] then
				picture(sheet, (m - 1) * W * Z, (r - 1) * (H * Z + 18) + 18, W, H, Z, math.floor(x - W / 2), math.floor(y - H / 2 - 15))
				m = m + 1
			end
		end
		local s = U.wounds and U.wounds[g]
		say(label, "| dead:", tostring(g.dead), "| parts off:", s and #s.pieces or "-", "| holes:", s and #s.holes or "-", "| broken:", s and #s.D.breaks or "-")
		lg.push("all") lg.reset() lg.setCanvas(sheet) lg.print(label .. "   (" .. table.concat(MOMENTS, "  ") .. " s)", 6, (r - 1) * (H * Z + 18) + 2) lg.pop()
	end
	save(sheet, outPath .. ".png")
end
-- clip_head, clip_mine: every picture of one death at 50 a second, for a GIF (out/gore/real/clip_*/NNN.png)
local function clip(what)
	DT = 1 / 50
	local mine = what == "clip_mine"
	local W, H, Z, x, y = mine and 190 or 150, mine and 240 or 190, 4, 700, 700
	local cx, cy = x + (mine and 15 or 0) - W / 2, y + (mine and 35 or -25) - H / 2
	ply.x, ply.y = x - (mine and 130 or 0), y + (mine and 0 or 130)
	local g = goonAt(x, y, mine and 2.6 or 0.4, mine and "bandit3" or "bandit1")
	local canvas, t0 = lg.newCanvas(W * Z, H * Z), 40
	local mx, my = x - 5, y - 9
	for k = 1, 290 do
		if k == t0 then
			if mine then
				local thing = {class = "motion_sensor_mine", getCenter = function() return mx, my end}
				env.game.createEffect("grenade_explosion", mx, my)
				g.dead, g.health, g.lastDamageType = true, 0, 3
				env.game.dealExplosionDamage(300, thing)
			else shoot({g}, {x, y + 100}, x, y, "shotgun", {crit = true}) end
		end
		frame({g})
		picture(canvas, 0, 0, W, H, Z, cx, cy)
		if mine and k >= t0 and k < t0 + 5 then                       -- a stand-in for the game's own explosion
			local n = k - t0
			lg.push("all") lg.reset() lg.setCanvas(canvas) lg.scale(Z) lg.translate(-cx, -cy)
			raw(1, 0.85 - n * 0.1, 0.5 - n * 0.1, 0.9 - n * 0.2) lg.circle("fill", mx, my, 16 + n * 7) lg.pop()
		end
		save(canvas, string.format("%s/%03d.png", outPath, k))
	end
	local s = U.wounds[g]
	say(what, "dead", tostring(g.dead), "parts off", #s.pieces, "burst", tostring(s.I.skull and s.I.skull.burst ~= nil))
end
-- how often one close shell to the head bursts it, and where its pellets went
local function heads()
	local n, open = 40, 0
	for i = 1, n do
		local x, y = 300 + i % 5 * 90, 300
		ply.x, ply.y = x, y + 130
		local g = goonAt(x, y, i * 0.7, "bandit" .. i % 3 + 1)
		for k = 1, 20 do
			if k == 4 then shoot({g}, {x, y + ({60, 130, 200})[i % 3 + 1]}, x, y, "shotgun", {crit = true}) end
			frame({g})
		end
		local s, at = U.wounds[g], {}
		for _, h in ipairs(s.holes) do at[#at + 1] = h.region or "?" end
		local K = s.I.skull
		if K and K.burst then open = open + 1 end
		say(i, ({60, 130, 200})[i % 3 + 1] .. " px", K and K.burst and "BURST" or "whole", string.format("pressure %.2f", K and K.p or 0), "holes in", table.concat(at, " "))
	end
	say(open .. " of " .. n .. " heads burst")
end
-- the slow frame of a kill: men shot one after another, the worst frame of each and what ran in it
local function hitch(prof)
	local P = prof and require("jit.profile")
	local pixel, worsts, total, all = lg.newCanvas(8, 8), {}, 0, {}
	for i = 1, 16 do
		local x, y = 300 + i % 4 * 90, 300
		ply.x, ply.y = x, y + 90
		local g = goonAt(x, y, i * 0.7, "bandit" .. i % 3 + 1)
		local gun, crit = i % 4 < 3 and "shotgun" or "rifle", i % 2 == 0
		for k = 1, 30 do frame({g}) end
		collectgarbage()
		local worst, at, slow = 0, 0, nil
		for k = 1, 60 do
			local got = {}
			if P then P.start("li1", function(th, n) got[#got + 1] = P.dumpstack(th, "pF|", 40) end) end
			local t = realTime()
			if k == 4 or gun == "rifle" and k == 10 then shoot({g}, {x, y + 90}, x, y, gun, {crit = crit}) end
			frame({g}) pixel:newImageData()
			local ms = (realTime() - t) * 1000
			if P then P.stop() end
			if ms > worst then worst, at, slow = ms, k, got end
		end
		if i > 2 then
			worsts[#worsts + 1], total = worst, total + worst
			for _, s in ipairs(slow) do local seen = {} for l in s:gmatch("[^|]+") do if not seen[l] then seen[l] = true all[l] = (all[l] or 0) + 1 end end all["*"] = (all["*"] or 0) + 1 end
		end
		say(string.format("%d %s%s worst %.1f ms in frame %d", i, gun, crit and " head" or "", worst, at - 4))
	end
	table.sort(worsts)
	say(string.format("worst frame per kill: mean %.1f median %.1f most %.1f ms", total / #worsts, worsts[math.ceil(#worsts / 2)], worsts[#worsts]))
	if P then local l = {} for s, n in pairs(all) do l[#l + 1] = {n, s} end table.sort(l, function(a, b) return a[1] > b[1] end) for i = 1, math.min(45, #l) do say(l[i][1] .. "  " .. l[i][2]) end end
end
-- freshlook: a man in clothes not seen before walks in; the worst frames, his clothes themselves included
local function freshlook()
	for k = 1, 60 do frame({goonAt(300, 300, 0, "bandit1")}) end
	for _, look in ipairs({"bandit2", "bandit3", "bandit1"}) do
		local g, l = goonAt(400, 300, 0, look), {}
		for k = 1, 150 do local t = realTime() frame({g}) l[k] = (realTime() - t) * 1000 end
		say(string.format("%s: first frame %.1f ms", look, l[1])) l[1] = 0
		table.sort(l, function(a, b) return a > b end)
		say(string.format("   after that at most %.1f %.1f %.1f ms", l[1], l[2], l[3]))
	end
end
-- frame times: eight men, then shot to pieces, then lying in it
local function time()
	local pixel = lg.newCanvas(8, 8)
	local goons = {}
	ply.x, ply.y = 300, 420
	for i = 1, 8 do goons[i] = goonAt(180 + (i - 1) % 4 * 80, 240 + math.floor((i - 1) / 4) * 80, i, "bandit1") end
	local function run(what, n, each)
		collectgarbage() collectgarbage()
		local list, sum = {}, 0
		for i = 1, n do
			if each then each(i) end
			local t = realTime()
			frame(goons)
			pixel:newImageData()                      -- wait for the graphics card
			local ms = (realTime() - t) * 1000
			list[i], sum = ms, sum + ms
		end
		table.sort(list)
		local st = lg.getStats()
		say(string.format("%-34s mean %.2f  median %.2f  99%% %.2f  worst %.2f ms | Lua %.1f MB, textures %.0f MB", what, sum / n, list[math.ceil(n / 2)], list[math.ceil(n * 0.99)], list[n],
			collectgarbage("count") / 1024, st.texturememory / 2 ^ 20))
	end
	run("warm up", 60)
	run("8 standing, unhurt", 300)
	for _, g in ipairs(goons) do g.immortal = true end
	run("8 standing, a rifle hit each 0.1 s", 300, function(i) if i % 6 == 0 then local g = goons[i / 6 % 8 + 1] shoot({g}, FROM, g.x, g.y, "rifle") end end)
	run("8 standing, hurt, nothing new", 300)
	for _, g in ipairs(goons) do g.immortal = false g.health = 1 end
	run("all 8 die by shotgun in 0.8 s", 60, function(i) if i % 6 == 0 and goons[i / 6] then local g = goons[i / 6] shoot({g}, FROM, g.x, g.y, "shotgun", {crit = i % 12 == 0}) end end)
	run("the 6 s after", 360)
	run("8 lying still", 300)
end
function love.load(args)
	files, mod, outPath, scene = args[1], args[2], args[3], args[4]
	logFile = assert(io.open(outPath .. ".txt", "w"))
	local ok, err = xpcall(function()
		math.randomseed(4)
		load()
		if scene:match("^clip") then clip(scene) elseif scene == "time" then time() elseif scene == "heads" then heads() elseif scene == "freshlook" then freshlook() elseif scene == "hitch" or scene == "prof" then hitch(scene == "prof") else if scene == "off" then MOMENTS = {0.35, 0.5, 0.8, 1.85, 2.05, 2.2, 3, 6} end film(assert(SCENES[scene], "no scene " .. scene)) end
	end, debug.traceback)
	say(ok and "done" or "FAILED: " .. err)
	love.event.quit(ok and 0 or 1)
end
