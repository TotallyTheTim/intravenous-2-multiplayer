-- the patched renderer.lua run for real against stand-ins for love and the game (no drawing is checked, only that
-- its hooks run, in order, without errors): python -B run.py smoke
local ffi = require("ffi")
local here = arg[1]
local mod = here .. "/../../mod/um_player3d/files/"
local function read(p) local f = io.open(p, "rb") if not f then return nil end local d = f:read("*a") f:close() return d end
local logs, clock, meshDraws, sends = {}, 100, 0, {}

-- anything asked of it gives another of it
local function any(extra)
	local o = extra or {}
	return setmetatable(o, {__index = function(t, k) local v = any() rawset(t, k, v) return v end, __call = function() return any() end})
end
local function quiet() return any() end
local function fileData(bytes)
	local buf = ffi.new("uint8_t[?]", #bytes + 1)
	ffi.copy(buf, bytes, #bytes)
	return {getSize = function() return #bytes end, getPointer = function() return buf end, getFFIPointer = function() return buf end, release = function() end}
end
local shader = setmetatable({hasUniform = function() return true end, send = function(_, name, ...) if name == "gearHide" then sends[#sends + 1] = {...} end end}, {__index = function() return function() end end})
local canvas = setmetatable({}, {__index = function() return function() return any() end end})
local mesh = setmetatable({getVertexFormat = function() return {} end}, {__index = function() return function() end end})
love = {
	timer = {getTime = function() return clock end, getDelta = function() return 1 / 60 end},
	data = {newByteData = function(n) if type(n) == "number" then local b = ffi.new("uint8_t[?]", n) return {getFFIPointer = function() return b end} end return fileData(n) end},
	filesystem = {newFileData = function(bytes) return fileData(bytes) end, getSaveDirectory = function() return here .. "/out/none" end},
	image = {newImageData = function() return any() end},
	graphics = setmetatable({newShader = function() return shader end, newCanvas = function() return canvas end, newMesh = function() return mesh end,
		newImage = function() return canvas end, newQuad = function() return {} end, draw = function() meshDraws = meshDraws + 1 end,
		getStackDepth = function() return 0 end}, {__index = function() return function() return canvas end end}),
}
actor = {DAMAGE_TYPE = {MELEE = 1, BULLET = 2, EXPLOSION = 3}}
world = {PHYS_CATEGORIES = {WALL = 2, OBJECT = 4}}
local playerActor = {class = "player", getPos = function() return 0, 0 end, aiming = false}
local batch = any({batchID = "x", depth = 1})
local physics = {queryBoundingBox = function() end, rayCast = function() end}
game = {playerActor = playerActor, worldObject = {getPhysics = function() return physics end}}
local avatarAnim = {x = 40, y = 50, rot = 0.3, images = {rotOffset = 0}, getCycle = function() return 0 end, spriteBatch = batch, shadowSpriteBatch = batch, alpha = 1}
playerAvatar = {SECTIONS = {TORSO = 1}, draw = function() end, drawOutline = function() end, drawTorso = function() end,
	leaveVisibilityRange = function() end, clearAllSprites = function() end, remove = function() end}
playerActor.getAvatar = function() return "level" end
tdas = {getAnimName = function() return "actor_unarmed_idle" end}
spriteBatchController = {newSpriteBatch = function() return any(), true end}
render = {initActorSpritebatch = function() return any() end}
fakeShadows, camera, gibGenerator = any(), nil, nil
local bulletClass = {update = function() end, setShootPos = function() end}
objects = {getClassData = function() return bulletClass end}

local U = {enabled = true}
function U.read(name)
	if name == "renderer.lua" or name == "cloth.lua" then return read(here .. "/" .. name) end
	if name == "shadows.lua" then return nil end
	if name:match("^data/outfits/.*%.[bi][di][nx]$") then return read(here .. "/" .. name) end
	return read(mod .. name)
end
local chunk = assert(loadstring(U.read("renderer.lua"), "renderer"))
local ok, err = pcall(chunk, U, function(s) logs[#logs + 1] = s end)
local fails = 0
local function check(what, good, extra) if not good then fails = fails + 1 end print((good and "PASS  " or "FAIL  ") .. what .. (extra and ("  (" .. extra .. ")") or "")) end
check("renderer loads", ok, tostring(err))
local function errors()
	local bad = {}
	for _, l in ipairs(logs) do
		if l:find("loose gear") or l:find("fallen gear") or l:find("goon draw") or l:find("severed") or l:find("attempt ") then bad[#bad + 1] = l end
	end
	return bad
end
for _, l in ipairs(logs) do print("      log: " .. l) end

local goon = {class = "goon", animVar = "merc", health = 100, x = 40, y = 50, getPos = function(self) return self.x, self.y end, setPos = function(self, x, y) self.x, self.y = x, y end,
	getAngleRotation = function() return 20 end, getRenderHeight = function() return 10 end}
local av = {owner = goon, curAnimObjs = {[1] = {avatarAnim}}, curSectionAnim = {[1] = 1}, curActiveAnims = {}, curAnims = {}, animations = {},
	addShadowSpritebatch = function() end, removeShadowSpritebatch = function() end}
local function frames(n)
	for _ = 1, n do
		clock = clock + 1 / 60
		playerAvatar.draw(av, 0, 0)
	end
end
logs = {}
frames(5)
check("a goon is drawn", #errors() == 0, table.concat(errors(), " | "))
local Cloth = U.cloth[goon]
check("his gear was found", Cloth and table.concat(Cloth.M.ids, ",") == "1,2,10")
local W = U.wounds and U.wounds[goon]
check("the wounds module watches him too", W ~= nil)
local function hole(x, y, z, region)
	W.holes[#W.holes + 1] = {x = x, y = y, z = z, r = 0.7, region = region, code = 1, ax = 0, ay = 1, az = 0, bone = 1, tri = 0}
	W.version = W.version + 1
end
logs = {}
hole(-3, -3.6, 39.5, 1) hole(0.5, -2.8, 48, 2)
frames(60)
check("strap and cap shot: drawn without errors", #errors() == 0 and Cloth.broken["1:1"] and Cloth.off[2], table.concat(errors(), " | "))
local hid = false
for _, s in ipairs(sends) do if s[2] == 1 and s[3] == 1 then hid = true end end
check("the body was drawn with both hidden", hid)
logs = {}
goon.dead, goon.health = true, 0
frames(400)
check("he dies and lies, gear and all", #errors() == 0, table.concat(errors(), " | "))
check("the body settled (not redrawn for ever)", U.goons.bodies[goon] and U.goons.bodies[goon].drawn == true)
hole(3, -3.6, 39.5, 1)
U.goons.bodies[goon].drawn = false
frames(300)
check("the other strap on the corpse", #errors() == 0 and Cloth.broken["1:3"] and U.goons.bodies[goon].drawn, table.concat(errors(), " | "))
playerAvatar.remove(av)
check("goon removed", #errors() == 0, table.concat(errors(), " | "))
-- an open shirt: shot, he drops, the fronts fall open and are drawn on their own
logs, sends = {}, {}
local g2 = {class = "goon", animVar = "bandit1", health = 100, x = 140, y = 50, getPos = goon.getPos, setPos = goon.setPos,
	getAngleRotation = goon.getAngleRotation, getRenderHeight = goon.getRenderHeight}
av.owner, goon = g2, g2
frames(5)
W = U.wounds[g2]
hole(1.5, -3.8, 36.5, 1)
g2.dead, g2.health = true, 0
frames(400)
local f = U.cloth[g2] and U.cloth[g2].flaps[9]
check("open shirt: falls open, drawn without errors", #errors() == 0 and f and f.open, table.concat(errors(), " | ") .. (f and string.format(" %.2f %.2f", f.o[1], f.o[2]) or " no flaps"))
local shut = false
for _, s in ipairs(sends) do if s[10] == 1 then shut = true end end
check("the body was drawn without the fronts", shut)
check("and settled", U.goons.bodies[g2] and U.goons.bodies[g2].drawn == true)
playerAvatar.remove(av)
print(fails == 0 and "smoke ok" or (fails .. " failed"))
