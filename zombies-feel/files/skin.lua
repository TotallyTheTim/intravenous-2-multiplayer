-- Two pieces of the game's own HUD in the look of the gear HUD: the inhaler (slow motion charges) and the hint popups.
-- Only the drawing is replaced: position, fades, timing and text stay the game's. Art: make_skin_art.py
local M = {}
local G, g, floor, min, max, ceil = nil, nil, math.floor, math.min, math.max, math.ceil
local IW, IH, WY, WH = 36, 42, 18, 20 -- inhaler frame, and where the window with the liquid sits in it
local NW, NH, BLEED = 640, 160, 3 -- the sheet hints are cut from, and how far it sticks out around the game's panel
local img, quad = {}, nil

local function unit() return max(1, floor(g.getHeight() / 432)) end

local function part(im, qx, qy, w, h, x, y, u)
	quad:setViewport(qx, qy, w, h, im:getDimensions())
	g.draw(im, quad, x, y, 0, u, u)
end

local function snap(x, y) -- whole screen pixels, in the element's own coordinates
	local sx, sy = g.transformPoint(x, y)
	return x + floor(sx + 0.5) - sx, y + floor(sy + 0.5) - sy
end

function M.level(charges, full) -- pixels of liquid: never looks empty with a charge left, never full with one gone
	if charges <= 0 then return 0 end
	if charges >= full then return WH end
	return max(2, min(WH - 2, floor(charges / full * WH + 0.5)))
end

-- sprites the game made before we took over would stay on screen
local function dropSprites(s, had)
	if had and not s._zfBare then s:hideSprites() end
	s._zfBare = true
end

function M.inhalerUpdate(s) -- hud.lua only lets the parent's alpha through during this call, so keep it for draw
	dropSprites(s, s.inhalerSprite)
	s._zfAlpha = s.chargeAlpha * s.parent:getMouseAlpha()
end

function M.inhalerDraw(s)
	local a = s._zfAlpha or 0
	if a <= 0 then return end
	local u = unit()
	local x, y = snap(0, s.h - IH * u)
	g.setColor(255, 255, 255, 255 * a)
	part(img.inhaler, 0, 0, IW, IH, x, y, u)
	local n = M.level(s.charges or 0, s.maxInhaler or 1)
	if n > 0 then
		local top = WY + WH - n
		part(img.inhaler, IW, top, IW, n, x, y + top * u, u)
	end
end

function M.hintUpdate(s) dropSprites(s, s.textPanel) end

function M.hintDraw(s)
	local a = 255 * s.alpha * s.mouseAlpha
	if a <= 0 or not s.text then return end
	local S, u = G._S, unit()
	local x, y = snap(-BLEED * u, -BLEED * u)
	-- every corner of the panel shows that corner of the sheet, so any size gets four torn edges
	local w, h = min(NW, ceil(s.w / u) + BLEED * 2), min(NH, ceil(s.h / u) + BLEED * 2)
	local l, t = floor(w / 2), floor(h / 2)
	local r, b = w - l, h - t
	local im = img.note
	g.setColor(255, 255, 255, a)
	part(im, 0, 0, l, t, x, y, u)
	part(im, NW - r, 0, r, t, x + l * u, y, u)
	part(im, 0, NH - b, l, b, x, y + t * u, u)
	part(im, NW - r, NH - b, r, b, x + l * u, y + t * u, u)

	g.setColor(120, 96, 60, a) -- perforation between the picture and the text
	local px = x + floor((S(s.iconSize + s.iconSpacing * 0.5) - x) / u) * u
	for i = BLEED + 2, h - BLEED - 3, 4 do g.rectangle("fill", px, y + i * u, u, 2 * u) end

	local q = G.quadLoader:getQuadStructure(s.icon)
	if q then -- the game's cyan picture, multiplied down to ink
		g.setColor(120, 60, 44, a)
		g.draw(q.texture, q.quad, S(s.iconSize * 0.5 - s.iconW * 0.5), S(s.rawH * 0.5 - s.iconH * 0.5), 0, S(s.iconW) / q.w, S(s.iconH) / q.h)
	end
	g.setColor(34, 24, 18, a)
	g.draw(s.text, s.textX, s.textY)
end

function M.init(ctx)
	G = ctx.G
	g = G.love.graphics
	for _, n in ipairs({ "inhaler", "note" }) do
		img[n] = g.newImage(ctx.path("skin/" .. n .. ".png"))
		img[n]:setFilter("nearest", "nearest")
	end
	quad = g.newQuad(0, 0, 1, 1, 1, 1)
	-- the class calls whatever module is newest, so running init again never wraps twice
	for class, f in pairs({ HUDSlomoCharge = { "inhalerUpdate", "inhalerDraw" }, TipDisplay = { "hintUpdate", "hintDraw" } }) do
		local c = G.gui.getClassTable(class)
		c._zfSkin = M
		c.updateSprites = function(s) c._zfSkin[f[1]](s) end
		c.draw = function(s) c._zfSkin[f[2]](s) end
	end
end

return M
