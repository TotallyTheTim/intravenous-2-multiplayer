-- Teammate HUD, drawn in screen space every frame (no game sprites), one per teammate in their colour:
--   pointer: a short line around your own player pointing at the teammate; once the teammate is on screen
--            it becomes a dot on them instead.
--   bar:     the teammate's name and health, stacked above your own HUD panel (bottom left), in the game's
--            health bar colours. Names and colours come from the session roster.

local pointer = {
	-- Sizes in world units (a player is 38 wide), scaled by the camera: the dot stays head-sized at any
	-- resolution and zoom setting (4K zoomed out, 720p zoomed in alike).
	LENGTH = 15,
	WIDTH = 2,
	DISTANCE = 70, -- from your player's centre to the start of the line
	DOT_RADIUS = 6,
	MARGIN = 12, -- screen pixels: teammate this close to the screen edge counts as off screen
	COLOR = { 0.25, 0.9, 1, 0.95 }, -- offline (local co-op): no roster colour
	BAR_W = 78, -- the game's own health bar size (hud_frame.lua), in HUD scale units
	BAR_H = 6,
	BAR_GAP = 4, -- above the HUD panel
	FONT = "pixellari_world_13",
}
COOP.pointer = pointer

local function toScreen(x, y)
	return (x - camera.x) * camera.scaleX, (y - camera.y) * camera.scaleY
end

local function shouldDraw()
	local G = COOP.native and COOP.native.G

	if not game.worldObject or not COOP.players[1] or #COOP.players.api.all() < 2 then
		return false
	end

	if G and (G.cutscene.state:getCutscene() or G.loadingScreen:isActive() or G.mainMenu:getIngameMenuCreated() or G.mainMenu.active) then
		return false
	end

	return true
end

-- Everyone but "me": whoever the camera follows (after your death, the teammate you spectate).
local function mates()
	local list = {}

	for _, p in ipairs(COOP.players.api.all()) do
		if p ~= game.playerActor then
			list[#list + 1] = p
		end
	end

	return list
end

-- The teammate's roster colour ("#rrggbb"), 0-1 floats.
local function colorOf(p, a)
	local n = COOP.players.api.netId(p)
	local hex = n and COOP.net.session.role and COOP.net.session.playerColor(n)
	local r, g, b = tostring(hex):match("^#(%x%x)(%x%x)(%x%x)$")

	if not r then
		return pointer.COLOR[1], pointer.COLOR[2], pointer.COLOR[3], a or pointer.COLOR[4]
	end

	return tonumber(r, 16) / 255, tonumber(g, 16) / 255, tonumber(b, 16) / 255, a or pointer.COLOR[4]
end

local function drawPointer(me, mate)
	local g = love.graphics
	local w, h = g.getDimensions()
	local mx, my = toScreen(mate.x, mate.y)

	local k = camera.scaleX or 1

	g.setColorRaw(colorOf(mate))

	if mx > pointer.MARGIN and mx < w - pointer.MARGIN and my > pointer.MARGIN and my < h - pointer.MARGIN then
		g.circle("fill", mx, my, pointer.DOT_RADIUS * k)

		return
	end

	local px, py = toScreen(me.x, me.y)
	local a = math.atan2(my - py, mx - px)
	local c, s = math.cos(a), math.sin(a)
	local x1, y1 = px + c * pointer.DISTANCE * k, py + s * pointer.DISTANCE * k

	g.setLineWidth(pointer.WIDTH * k)
	g.line(x1, y1, x1 + c * pointer.LENGTH * k, y1 + s * pointer.LENGTH * k)
end

function pointer.draw()
	local me = game.playerActor

	if not shouldDraw() or not me then
		return
	end

	for _, mate in ipairs(mates()) do
		drawPointer(me, mate)
	end
end

-- Names come from the session roster (each player's display name, Steam name as fallback).
local function nameOf(p)
	local n = COOP.players.api.netId(p)

	return n and COOP.net.session.playerName(n) or "Friend"
end

-- Health bar ---------------------------------------------------------------------------------------------------

-- Cut to fit `w` pixels, ending in "..." when cut.
local function fit(font, text, w)
	if font:getWidth(text) <= w then
		return text
	end

	while #text > 0 and font:getWidth(text .. "...") > w do
		text = text:sub(1, -2)
	end

	return text .. "..."
end

local function rgb(r, g, b, a)
	return r / 255, g / 255, b / 255, (a or 255) / 255
end

-- The game's pixel font draws boxes for anything outside Latin (a Cyrillic Steam name showed as boxes), and
-- it has its own box glyphs, so a font fallback never kicks in. Names with non-ASCII characters use the
-- game's Roboto (Cyrillic and more) at the same height instead.
function pointer.barFont(text)
	local G = COOP.native.G
	local pixel = G.fonts.get(pointer.FONT)

	if not text:find("[^%w%s%p]") then -- any non-ASCII byte
		return pixel
	end

	if pointer.wideFont == nil then
		local ok, f = pcall(G.love.graphics.newFont, "fonts/RobotoCondensed-Regular.ttf", math.floor(pixel:getHeight() * 0.85))

		pointer.wideFont = ok and f or false
	end

	return pointer.wideFont or pixel
end

-- Text objects carry their own font: love.graphics.setFont is wrapped by the game with a "last font" cache
-- that a push/pop around our drawing leaves stale (our font was then never really set again, and the
-- game's next text could come out in the wrong font). Drawing a Text never touches that cache.
local textCache = {}

local function textObject(font, str)
	local key = tostring(font) .. "|" .. str
	local t = textCache[key]

	if not t then
		t = love.graphics.newText(font, str)
		textCache[key] = t -- a handful of names per session
	end

	return t
end

local function switcherOpen(me)
	local G = COOP.native.G

	for _, mod in ipairs({ "game/player/player_weapon_selection_fade_out_state", "game/player/player_ammo_selection_state" }) do
		local ok, st = pcall(G.require, mod)

		if ok and st and st.isActive and st:isActive() then
			return true
		end
	end

	return me.weaponSelection ~= nil
end

-- One teammate's box; `below` is the y its bottom edge sits at. Returns the box's top.
local function drawOneBar(mate, frame, below)
	local G = COOP.native.G
	local g = love.graphics
	local sh = G._SH or function(v) return v end
	local font = pointer.barFont(nameOf(mate))
	local pad, edge = sh(4), math.max(2, math.floor(sh(2)))
	local barW, barH = sh(pointer.BAR_W), sh(pointer.BAR_H)
	local name = fit(font, nameOf(mate), barW)
	local text = textObject(font, name)
	local textH = font:getHeight()
	local boxW, boxH = barW + pad * 2 + edge, pad + textH + sh(2) + barH + pad
	local bx, by = frame.x, below - sh(pointer.BAR_GAP) - boxH
	local x, y = bx + edge + pad, by + pad
	local frac = mate.dead and 0 or math.max(0, math.min(1, (mate.health or 0) / math.max(1, mate.maxHealth or 1)))

	-- box like the HUD panel, left edge in the teammate's pointer colour
	g.setColorRaw(rgb(22, 22, 30, 235))
	g.rectangle("fill", bx, by, boxW, boxH)
	g.setColorRaw(rgb(52, 52, 64))
	g.setLineWidth(1)
	g.rectangle("line", bx + 0.5, by + 0.5, boxW - 1, boxH - 1)
	g.setColorRaw(colorOf(mate, 1))
	g.rectangle("fill", bx, by, edge, boxH)

	-- name (shadow + text)
	g.setColorRaw(0, 0, 0, 0.8)
	g.draw(text, math.floor(x + 1), math.floor(y + 1))

	if mate.dead then
		g.setColorRaw(0.6, 0.6, 0.6, 1)
	else
		g.setColorRaw(rgb(209, 198, 173))
	end

	g.draw(text, math.floor(x), math.floor(y))

	-- health bar (hud_health.lua colours)
	local barY = y + textH + sh(2)

	g.setColorRaw(rgb(0, 0, 0, 150))
	g.rectangle("fill", x, barY, barW, barH)
	g.setColorRaw(rgb(204, 32, 32))
	g.rectangle("fill", x, barY, barW * frac, barH)
	g.setColorRaw(rgb(209, 198, 173))
	g.rectangle("line", x - 0.5, barY - 0.5, barW + 1, barH + 1)

	return by
end

function pointer.drawBar()
	if not shouldDraw() or not COOP.net.session.role then
		return
	end

	local me = game.playerActor
	local frame = me and me.hudFrame

	-- Only with this screen's own HUD up, and out of the way of the weapon/ammo switcher.
	if not me or not frame or not frame:isValid() or not frame.isVisible or switcherOpen(me) then
		return
	end

	local below = frame.y

	for _, mate in ipairs(mates()) do
		below = drawOneBar(mate, frame, below)
	end
end
