-- Screen layout for everything the mods draw over the game: fixed zones that keep clear of the game's own HUD
-- (objective tracker top left, notices top centre, pickups mid right, HUD frame bottom left) and of each other.
-- Zones are in the game's 1280x720 reference units, scaled with the game's own _S like the vanilla menus.
-- Nothing draws in place: during the frame an element adds { height, order, draw } to a zone (layout.add), and
-- flush() at the end of the frame (coop/log.lua) stacks each zone's items by order, stops at what doesn't fit and
-- calls draw(x, y, w). The PVP mod adds its items before the co-op wrap flushes, so one stack holds both mods' lines
-- in a fixed order whichever mod drew first.
-- The style helpers (panel, label) take their colours from game.UI_COLORS, so a colour mod restyles these too.
-- Only G (the real game env: fonts, _S, game.hudHidden) ties this file to the co-op mod; other mods reach it as
-- HUDLAYOUT on the game env.

local layout = {
	GAP = 3, -- between stacked items, reference units
	PANEL_ALPHA = 200 / 255, -- the game's notice panels (generic_text_indicator, hud_key_prompt)
	PAD_X = 6, -- label padding per text scale unit
	PAD_Y = 3,
	STRIPE = { 91 / 255, 176 / 255, 188 / 255 }, -- the pickup notifier's top stripe (hud_event_notifier)
}
COOP.layout = layout

local G = COOP.native and COOP.native.G

-- Which game's look to match: IV3 (Borderline) has the HUD scaling module (scaling.hudLeft), IV2 doesn't. The same
-- files ship in both ports; only the theme differs.
layout.THEME = G and type(rawget(G, "scaling")) == "table" and G.scaling.hudLeft ~= nil and "iv3" or "iv2"

-- anchor: t/b then l/c/r; x/y: margin from that edge. grow: "down" (default) or "up". hud: only while the game's HUD
-- is up (not hidden, no cutscene, no weapon wheel). below/above: clamp to the space another zone used this frame.
-- frame: the rect comes from the HUD frame (its x, w in HUD units, bottom just above it or above the charge displays).
layout.ZONES = {
	topcentre = { anchor = "tc", y = 11, w = 240, h = 40 }, -- PVP flag timer
	topright = { anchor = "tr", x = 8, y = 8, w = 460, h = 270 }, -- kill feed, then toasts
	centre = { anchor = "tc", y = 201, w = 533, h = 332 }, -- banner, own status, PVP countdown / winner / board
	card = { anchor = "tr", x = 8, y = 8, w = 300, bottom = 53, below = "topright", fit = true }, -- PVP loadout / damage card
	mates = { frame = true, w = 106, y = 300, miniY = 50, grow = "up", hud = true }, -- teammate boxes, join requests; the frame sprite's body is 106 of its 112 px
	-- mini (set by coop/pointer.lua with more than 4 players): the top moves up to miniY so 64 one-line bars fit
	chat = { anchor = "tl", x = 11, y = 227, w = 383, h = 193, grow = "up", above = "mates", fit = true,
		tallY = 80 }, -- tall (set by coop/chat.lua while open): the top moves up to tallY, over the objective tracker
	bottomright = { anchor = "br", x = 8, y = 11, w = 400, h = 40, grow = "up", hud = true }, -- lives
}

-- Stack order within a zone (lower first; items of one order keep their add order).
layout.ORDER = { "topcentre", "topright", "centre", "card", "mates", "chat", "bottomright" }

local function S(v)
	local f = G and G._S

	return f and f(v) or v
end

local function SH(v)
	local f = G and G._SH

	return f and f(v) or v
end

-- Whole-number text scale for the screen: 1 at 720p, 2 at 1080p, 4 at 4K (pixel font stays sharp).
function layout.k()
	local _, h = love.graphics.getDimensions()

	return math.max(1, math.floor(h / 540 + 0.25))
end

-- The smaller scale for lists and notices: 1 at 1080p, 2 at 4K.
function layout.small()
	return math.max(1, math.floor(layout.k() / 2))
end

-- The zone's rect in screen pixels, or nil when it has none right now (frame zone without a HUD frame).
local function rect(z, W, H)
	if z.frame then
		local me = G.game.playerActor
		local frame = me and me.hudFrame

		if not (frame and frame:isValid() and frame.isVisible) then
			return nil
		end

		-- Above the frame, or above the charge displays of the other weapons when the game shows them there.
		local bottom = frame.y

		for _, el in ipairs(frame.chargeElements or {}) do
			if el.isVisible then
				-- frame-relative (negative, above it) or already a screen position (IV3's charge displays): the
				-- teammate boxes ran over IV3's weapon counter when this added frame.y to a screen y
				bottom = math.min(bottom, el.y < 0 and frame.y + el.y or el.y)
			end
		end

		local y = math.floor(S(z.mini and z.miniY or z.y))
		local w = math.ceil(SH(z.w))
		local wep = frame.weaponHUD

		-- IV3's frame is wider than IV2's 106-unit body: line the boxes up with its weapon panel's right edge.
		if layout.THEME == "iv3" and wep and wep.w then
			w = math.ceil(wep.x + wep.w - frame.x)
		end

		return frame.x, y, w, bottom - SH(4) - y
	end

	local w = math.floor(S(z.w))
	local h = z.h and math.floor(S(z.h))
	local v, hz = z.anchor:sub(1, 1), z.anchor:sub(2, 2)
	local x = hz == "l" and S(z.x) or hz == "r" and W - S(z.x) - w or (W - w) / 2
	local y = v == "t" and S(z.y) or H - S(z.y) - h

	if z.tall then
		y, h = S(z.tallY), h + math.floor(S(z.y - z.tallY))
	end

	if z.bottom then
		h = H - S(z.bottom) - y
	end

	return math.floor(x), math.floor(y), w, h
end

function layout.rect(name)
	local W, H = love.graphics.getDimensions()

	return rect(layout.ZONES[name], W, H)
end

-- The game's HUD is up: not hidden (dialogue, cutscene), in a level, no menu or loading screen, no weapon/ammo wheel.
function layout.hudUp()
	local game = G.game

	if game.hudHidden or not game.worldObject then
		return false
	end

	if G.cutscene.state:getCutscene() or G.loadingScreen:isActive() or G.mainMenu:getIngameMenuCreated() or G.mainMenu.active then
		return false
	end

	for _, mod in ipairs({ "game/player/player_weapon_selection_fade_out_state", "game/player/player_ammo_selection_state" }) do
		local ok, st = pcall(G.require, mod)

		if ok and st and st.isActive and st:isActive() then
			return false
		end
	end

	local me = game.playerActor

	return not (me and me.weaponSelection)
end

local items = {}

-- h: pixels the item needs. draw(x, y, w, h): top left of its slot, the zone's width and the slot height; align
-- within it yourself.
function layout.add(zone, h, order, draw)
	local list = items[zone]

	if not list then
		list = {}
		items[zone] = list
	end

	list[#list + 1] = { h = h, order = order or 50, draw = draw, n = #list + 1 }
end

layout.onError = nil -- set by the host mod: fn(where, err)

-- only: a set of zone names to draw now (the rest stay queued). The teammate boxes draw early, on the HUD's gui
-- layer (coop/log.lua's CoopHudLayer); everything else at the frame's end. used carries over between the two calls
-- of a frame (chat sits above mates) and resets after the full one.
layout.used = {}

function layout.flush(only)
	local g = love.graphics
	local W, H = g.getDimensions()
	local used = layout.used -- zone -> top/bottom of what it drew, for below/above
	local hud = nil
	local gap = math.max(1, math.floor(S(layout.GAP)))

	for _, name in ipairs(layout.ORDER) do
		local z, list = layout.ZONES[name], items[name]

		if only and not only[name] then
			list = nil
		else
			items[name] = nil
		end

		if list and #list > 0 then
			local x, y, w, h = rect(z, W, H)

			if x and z.hud then
				if hud == nil then
					hud = layout.hudUp()
				end

				if not hud then
					x = nil
				end
			end

			if x and z.below and used[z.below] then
				local top = used[z.below].bottom + gap

				h, y = h - (top - y), top
			end

			if x and z.above and used[z.above] then
				h = used[z.above].top - gap - y
			end

			if x and h > 0 then
				table.sort(list, function(a, b)
					return a.order < b.order or (a.order == b.order and a.n < b.n)
				end)

				local up = z.grow == "up"
				local cy = up and y + h or y
				local top, bottom

				for _, it in ipairs(list) do
					local room = up and cy - y or y + h - cy
					local ih = math.ceil(it.h)

					-- fit zones (the PVP card) hand a too-tall item the room that's left; it shrinks to it.
					if z.fit then
						ih = math.min(ih, room)
					end

					local iy = up and cy - ih or cy

					if ih <= 0 or ih > room then
						break
					end

					local depth = g.getStackDepth()

					g.push("all")
					g.origin()
					g.setCanvas()
					g.setShader()
					g.setScissor()
					g.setStencilTest()
					g.setBlendMode("alpha")

					local ok, err = pcall(it.draw, x, iy, w, ih)

					while g.getStackDepth() > depth do
						g.pop()
					end

					if ok then
						top = math.min(top or iy, iy)
						bottom = math.max(bottom or iy + ih, iy + ih)
						cy = up and iy - gap or iy + ih + gap
					elseif layout.onError then
						layout.onError(name, err)
					end
				end

				if top then
					used[name] = { top = top, bottom = bottom }
				end
			end
		end
	end

	if not only then
		layout.used = {}
	end
end

-- Palette, from the game's own UI colours (0-1 floats). Names: panel, text, shadow, accent, red, gold, dim, white,
-- green, important, hud (the HUD frame's body, a sprite colour); any game.UI_COLORS key works too.
local NAMES = {
	panel = "GENERIC_PANEL_COLOR", text = "GENERIC_TEXT_COLOR", shadow = "GENERIC_TEXT_SHADOW", accent = "LIGHT_BLUE_TEXT",
	red = "GENERIC_RED", gold = "LOADOUT_DAMAGE_COLOR", dim = "GREY", white = "WHITE", green = "GENERIC_GREEN_COLOR",
	important = "IMPORTANT_1", hud = false,
}
local FALLBACK = {
	panel = { 27, 43, 51 }, text = { 190, 193, 184 }, shadow = { 20, 21, 21 }, accent = { 204, 230, 255 }, red = { 255, 76, 73 },
	gold = { 208, 179, 89 }, dim = { 150, 150, 150 }, white = { 255, 255, 255 }, green = { 137, 181, 85 }, important = { 247, 226, 190 },
	hud = { 18, 20, 24 }, hudInner = { 18, 20, 24 }, hudEdge = { 18, 20, 24 },
}

-- IV3's HUD frame: near-black body, lighter inner panels, 1 px edges (sampled from hud_frame at 1360x768).
if layout.THEME == "iv3" then
	FALLBACK.hud, FALLBACK.hudInner, FALLBACK.hudEdge = { 5, 6, 7 }, { 26, 27, 38 }, { 41, 43, 53 }
end

NAMES.hudInner, NAMES.hudEdge = false, false

function layout.color(name)
	local key = NAMES[name]
	local ok, r, g, b = false

	if key ~= false then -- false: no game colour for it, always the fallback
		ok, r, g, b = pcall(function()
			local c = G.game.UI_COLORS[key or name]

			return c:unpack()
		end)
	end

	if not ok then
		local f = FALLBACK[name] or FALLBACK.white

		r, g, b = f[1], f[2], f[3]
	end

	return r / 255, g / 255, b / 255
end

-- A colour argument: a palette name, or { r, g, b } floats.
local function rgbOf(c)
	if type(c) == "table" then
		return c[1], c[2], c[3]
	end

	return layout.color(c or "text")
end

-- Text objects in the game's pixel font (the host mod sets layout.wide for names outside Latin), cached per string;
-- the cache is dropped when it grows, so texts with changing numbers can't pile up.
local cache, count, baseFont = {}, 0, nil

layout.wide = nil

function layout.textOf(str)
	local t = cache[str]

	if t then
		return t
	end

	if count > 300 then
		cache, count = {}, 0
	end

	if not baseFont then
		pcall(function()
			baseFont = G.fonts.get("pixellari22")
		end)

		baseFont = baseFont or love.graphics.newFont(18)
	end

	local font = layout.wide and layout.wide(baseFont, str) or baseFont

	t = love.graphics.newText(font, str)
	cache[str], count = t, count + 1

	return t
end

-- Scale k shrunk so the text fits w pixels.
local function fitK(t, k, w)
	local tw = t:getWidth()

	if w and tw * k > w then
		return math.max(0.5, w / tw)
	end

	return k
end

-- Shadowed text, top left at x, y, scale k. Returns width, height.
function layout.text(str, x, y, k, color, a)
	local g = love.graphics
	local t = layout.textOf(str)
	local sr, sg, sb = layout.color("shadow")
	local r, gg, b = rgbOf(color)

	a = a or 1
	x, y = math.floor(x), math.floor(y)
	g.setColorRaw(sr, sg, sb, 0.9 * a)
	g.draw(t, x + k, y + k, 0, k, k)
	g.setColorRaw(r, gg, b, a)
	g.draw(t, x, y, 0, k, k)

	return t:getWidth() * k, t:getHeight() * k
end

-- style: nil (plain), "ticks" (white marks in the corners: the game's GenericHUDText and ammo pickup edge sprites)
-- or "stripe" (a 2-unit line along the top: the game's pickup notifier).
function layout.panel(x, y, w, h, a, style)
	local g = love.graphics
	local r, gg, b = layout.color("panel")

	a = a or 1
	x, y, w, h = math.floor(x), math.floor(y), math.ceil(w), math.ceil(h)
	g.setColorRaw(r, gg, b, layout.PANEL_ALPHA * a)
	g.rectangle("fill", x, y, w, h)

	if style == "ticks" then
		local l, t = math.max(1, math.floor(S(6))), math.max(1, math.floor(S(2)))

		g.setColorRaw(1, 1, 1, a)
		g.rectangle("fill", x, y, l, t)
		g.rectangle("fill", x, y, t, l)
		g.rectangle("fill", x + w - l, y, l, t)
		g.rectangle("fill", x + w - t, y, t, l)
		g.rectangle("fill", x, y + h - t, l, t)
		g.rectangle("fill", x, y + h - l, t, l)
		g.rectangle("fill", x + w - l, y + h - t, l, t)
		g.rectangle("fill", x + w - t, y + h - l, t, l)
	elseif style == "stripe" then
		local s = layout.STRIPE

		g.setColorRaw(s[1], s[2], s[3], a)
		g.rectangle("fill", x, y, w, math.max(1, math.floor(S(2))))
	end
end

-- Height a label(str, k) takes in a slot w wide: what to add() for.
function layout.labelHeight(str, k, w)
	local t = layout.textOf(str)

	k = fitK(t, k, w and w - layout.PAD_X * 2 * k)

	return t:getHeight() * k + layout.PAD_Y * 2 * k
end

-- One line on a fitted panel, the look of every notice: align "left" | "centre" | "right" within x..x+w, shrunk to
-- fit; style as layout.panel. Returns the height.
function layout.label(str, x, y, w, k, color, align, a, style)
	local t = layout.textOf(str)

	k = fitK(t, k, w - layout.PAD_X * 2 * k)

	local px, py = layout.PAD_X * k, layout.PAD_Y * k
	local pw, ph = t:getWidth() * k + px * 2, t:getHeight() * k + py * 2
	local bx = align == "right" and x + w - pw or align == "centre" and x + (w - pw) / 2 or x

	layout.panel(bx, y, pw, ph, a, style)
	layout.text(str, bx + px, y + py, k, color, a)

	return ph
end

if G then
	G.HUDLAYOUT = layout
end

return layout
