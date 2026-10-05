-- Teammate HUD, drawn in screen space every frame (no game sprites):
--   pointer: a short line around your own player pointing at the teammate; once the teammate is on screen
--            it becomes a dot on them instead.
--   bar:     the teammate's name and health, just above your own HUD panel (bottom left), in the game's
--            health bar colours. Names come from each side's Steam name ("name" message on connect).

local pointer = {
	-- Sizes in world units (a player is 38 wide), scaled by the camera: the dot stays head-sized at any
	-- resolution and zoom setting (4K zoomed out, 720p zoomed in alike).
	LENGTH = 15,
	WIDTH = 2,
	DISTANCE = 70, -- from your player's centre to the start of the line
	DOT_RADIUS = 6,
	MARGIN = 12, -- screen pixels: teammate this close to the screen edge counts as off screen
	COLOR = { 0.25, 0.9, 1, 0.95 },
	BAR_W = 78, -- the game's own health bar size (hud_frame.lua), in HUD scale units
	BAR_H = 6,
	BAR_GAP = 4, -- above the HUD panel
	FONT = "pixellari_world_13",
	mateName = nil,
}
COOP.pointer = pointer

local function toScreen(x, y)
	return (x - camera.x) * camera.scaleX, (y - camera.y) * camera.scaleY
end

local function shouldDraw()
	local G = COOP.native and COOP.native.G

	if not game.worldObject or not COOP.players[1] or not COOP.players[2] then
		return false
	end

	if G and (G.cutscene.state:getCutscene() or G.loadingScreen:isActive() or G.mainMenu:getIngameMenuCreated() or G.mainMenu.active) then
		return false
	end

	return true
end

function pointer.draw()
	if not shouldDraw() then
		return
	end

	-- "Me" is whoever the camera follows (after your death that is the teammate: nothing to point at).
	local me = game.playerActor
	local mate = me == COOP.players[1] and COOP.players[2] or COOP.players[1]

	if not me or not mate or me == mate then
		return
	end

	local g = love.graphics
	local w, h = g.getDimensions()
	local mx, my = toScreen(mate.x, mate.y)

	local k = camera.scaleX or 1

	g.setColorRaw(unpack(pointer.COLOR))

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

-- Names -------------------------------------------------------------------------------------------------------

local session = COOP.net.session

local function myName()
	local steam = COOP.net.steam

	return steam and steam.available and steam.myName() or "Friend"
end

session.onState(function(state)
	if state == "ready" then
		session.send({ t = "name", name = myName() }, true)
	else
		pointer.mateName = nil
	end
end)

session.on("name", function(msg)
	pointer.mateName = tostring(msg.name or "Friend")
end)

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
		textCache = { [key] = t } -- one name at a time; drop the rest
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

function pointer.drawBar()
	if not shouldDraw() or not COOP.net.session.role then
		return
	end

	local me = game.playerActor
	local mate = me == COOP.players[1] and COOP.players[2] or COOP.players[1]
	local frame = me and me.hudFrame

	-- Only with this screen's own HUD up, and out of the way of the weapon/ammo switcher.
	if not me or not mate or me == mate or not frame or not frame:isValid() or not frame.isVisible or switcherOpen(me) then
		return
	end

	local G = COOP.native.G
	local g = love.graphics
	local sh = G._SH or function(v) return v end
	local font = pointer.barFont(pointer.mateName or "Friend")
	local pad, edge = sh(4), math.max(2, math.floor(sh(2)))
	local barW, barH = sh(pointer.BAR_W), sh(pointer.BAR_H)
	local name = fit(font, pointer.mateName or "Friend", barW)
	local text = textObject(font, name)
	local textH = font:getHeight()
	local boxW, boxH = barW + pad * 2 + edge, pad + textH + sh(2) + barH + pad
	local bx, by = frame.x, frame.y - sh(pointer.BAR_GAP) - boxH
	local x, y = bx + edge + pad, by + pad
	local frac = mate.dead and 0 or math.max(0, math.min(1, (mate.health or 0) / math.max(1, mate.maxHealth or 1)))

	-- box like the HUD panel, left edge in the teammate's pointer colour
	g.setColorRaw(rgb(22, 22, 30, 235))
	g.rectangle("fill", bx, by, boxW, boxH)
	g.setColorRaw(rgb(52, 52, 64))
	g.setLineWidth(1)
	g.rectangle("line", bx + 0.5, by + 0.5, boxW - 1, boxH - 1)
	g.setColorRaw(unpack(pointer.COLOR))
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
end
