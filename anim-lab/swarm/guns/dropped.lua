-- Guns on the floor as the 3D guns: the held mesh, lying on its side, rendered once per gun into an atlas of our own.
-- A dropped weapon object is then given that picture as its quad, so the game does everything else itself: place and
-- turn, draw layer, darkness, its shadow, the highlight and the pickup prompt. The game turns the picture as it turns
-- its own sprites, so one picture per gun is enough. Guns without a mesh (and grenades, medkits...) keep their sprite.
local U, log, draw3d, meshes, nb = ...

-- the game's weapon id -> data/held mesh
local MESH = {
	ak47 = "ak47", ak107 = "ak47", ar15 = "ar15", famas = "famas", auto5 = "auto5", m1014 = "m4s90",
	remington_870 = "870", sawn_off_shotgun = "sawedoff", mp5 = "mp5", mp5sd = "mp5", vector = "vector",
	mac10 = "muzi", mini_uzi = "muzi", usp = "mk23", cutscene_mk23 = "mk23", p89 = "p89", sw457s = "sw457",
	revolver = "revolver", r700 = "r700", tranqrifle = "tranq", vp9 = "vp9", mk4 = "mk4unsup",
	flare_gun = "flaregun", tazer = "taser", disruptor = "disruptor", multilauncher = "multilauncher",
}

local CELL, COLS = 64, 8
local SIDE = CELL * COLS
local data = love.image.newImageData(SIDE, SIDE)
local atlas = love.graphics.newImage(data)
atlas:setFilter("nearest", "nearest")
if cache and cache.textureDimensions then cache.textureDimensions[atlas] = {SIDE, SIDE} end
U.droppedGen = (U.droppedGen or 0) + 1        -- quads are kept by name: new names after a reload
local prefix = "um3d_" .. U.droppedGen .. "_"
local made, count = {}, 0
local seen = setmetatable({}, {__mode = "k"})

-- the middle of a mesh: along the barrel and in height
local function middleOf(name)
	local bytes = U.read("data/held/" .. name .. ".bin")
	local y1, y2, z1, z2 = math.huge, -math.huge, math.huge, -math.huge
	for at = 1, #bytes - 67, 68 do
		local _, y, z = love.data.unpack("<fff", bytes, at)
		y1, y2, z1, z2 = math.min(y1, y), math.max(y2, y), math.min(z1, z), math.max(z2, z)
	end
	return (y1 + y2) / 2, (z1 + z2) / 2
end

local pic
local function picture(name)
	if made[name] ~= nil then return made[name] end
	made[name] = false                              -- one try each
	local mesh = meshes[name]
	if not mesh or count >= COLS * COLS then return false end
	local cy, cz = middleOf(name)
	local bones = {}
	for b = 1, nb do bones[b] = {0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1} end       -- the body: to nothing
	-- on its side: barrel to the right, sights up the picture, the flat of the gun to the camera
	bones[nb - 1] = {0, 1, 0, -cy, 0, 0, -1, cz, -1, 0, 0, 0, 0, 0, 0, 1}
	pic = pic or love.graphics.newCanvas(CELL, CELL, {format = "rgba8", dpiscale = 1, msaa = 0})
	local depth = love.graphics.getStackDepth()
	local ok, err = pcall(draw3d, bones, pic, nil, CELL, 0, {held = {mesh}})
	if not ok then
		while love.graphics.getStackDepth() > depth do love.graphics.pop() end
		log("dropped: " .. name .. " not drawn: " .. tostring(err))
		return false
	end
	local one = pic:newImageData()
	local x1, y1, x2, y2 = CELL, CELL, -1, -1
	for y = 0, CELL - 1 do
		for x = 0, CELL - 1 do
			local _, _, _, a = one:getPixel(x, y)
			if a > 0 then x1, y1, x2, y2 = math.min(x1, x), math.min(y1, y), math.max(x2, x), math.max(y2, y) end
		end
	end
	if x2 < 0 then log("dropped: empty picture of " .. name) return false end
	local ox, oy = count % COLS * CELL, math.floor(count / COLS) * CELL
	count = count + 1
	data:paste(one, ox, oy, 0, 0, CELL, CELL)
	atlas:replacePixels(data)
	local quad = prefix .. name
	quadLoader:load(quad, atlas, ox + x1, oy + y1, x2 - x1 + 1, y2 - y1 + 1)
	made[name] = quad
	return quad
end

-- swap the object's picture: its sprite batches belong to the picture's texture, so they are left and made anew
local function setQuad(obj, quad)
	if obj._visible and (obj.increasedVis or 0) > 0 then obj:decreaseVisibility() end
	obj:setQuad(quad)
end

local function restore(obj, s)
	seen[obj] = nil
	obj.scaleX, obj.scaleY = s.sx, s.sy
	setQuad(obj, s.quad)
end

local function dress(obj)
	local wep = obj.weapon
	if not (wep and obj.quad and obj.setQuad) then return end
	local s = seen[obj]
	if not U.enabled or U.dropped3d == false then
		if s then restore(obj, s) end
		return
	end
	if s and obj.quad == s.ours and s.weapon == wep then return end
	local id = wep.id or (wep.getID and wep:getID())
	local name = MESH[id]
	if name == "mk4unsup" and tostring(wep:getWorldSprite()):find("suppressed") then name = "mk4sup" end
	local quad = name and picture(name)
	if not quad then
		if s then restore(obj, s) end
		return
	end
	-- the game's own picture, to go back to
	local own = s and s.weapon == wep and obj.quad == s.ours and s.quad or wep:getWorldSprite()
	seen[obj] = {ours = quad, weapon = wep, quad = own, sx = s and s.sx or obj.scaleX, sy = s and s.sy or obj.scaleY}
	-- our pictures are made at the world's own size
	obj.scaleX, obj.scaleY = (obj.scaleX or 1) < 0 and -1 or 1, (obj.scaleY or 1) < 0 and -1 or 1
	setQuad(obj, quad)
	if obj.queueSpriteUpdate then obj:queueSpriteUpdate() end
end

-- once a frame
return function()
	local objects = game.worldObject and game.worldObject.getObjects and game.worldObject:getObjects()
	if not objects then return end
	for _, obj in ipairs(objects) do
		if obj.class == "dropped_weapon" then dress(obj) end
	end
end
