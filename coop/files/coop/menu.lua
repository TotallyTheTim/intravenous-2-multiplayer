-- Co-op menu basics: the "Multiplayer" main-menu button, settings and host rules, the colour maths, and the
-- widgets and panel builder (COOP.menuUI) the windows are made of. The windows are coop/menu_lobby.lua,
-- coop/menu_find.lua, coop/menu_request.lua and coop/menu_mp.lua.

local menu = {}
COOP.menu = menu

local G = COOP.native and COOP.native.G
local mainMenu = G and G.mainMenu
local session = COOP.net.session
local T = COOP.T

-- The multiplayer windows' text at 75% (Tim 2026-11-22: "quite large, make it 25% smaller to fit more on screen"): their
-- builds and per-frame updates look every font up as the pixellari size nearest to 75% of the asked one (the fonts exist
-- per size). Only the text: scaling the UI scale too shrank positions but not sizes (the gui scales those later).
menu.SCALE = 0.75

local FONT_SIZES = { 12, 14, 15, 16, 18, 19, 20, 22, 24, 26, 28, 30, 32, 34, 36, 40, 48, 72 }
local smallerFont = {}

local function smaller(name)
	if type(name) ~= "string" then
		return name
	end

	local hit = smallerFont[name]

	if hit == nil then
		local n = tonumber(name:match("^pixellari(%d+)$"))

		hit = name

		if n then
			local want, best = n * menu.SCALE, nil

			for _, s in ipairs(FONT_SIZES) do
				if not best or math.abs(s - want) < math.abs(best - want) then
					best = s
				end
			end

			hit = "pixellari" .. best
		end

		smallerFont[name] = hit
	end

	return hit
end

function menu.scaled(fn, ...)
	local sc, fonts = G and G.scaling, G and G.fonts

	if menu.inScaled or not (sc and sc._uiScale and fonts and fonts.get) then
		return fn(...)
	end

	local get = fonts.get

	menu.inScaled, menu.fullFont = true, get
	fonts.get = function(name, ...)
		return get(smaller(name), ...)
	end

	local r = { pcall(fn, ...) }

	fonts.get, menu.inScaled, menu.fullFont = get, nil, nil

	if not r[1] then
		error(r[2], 0)
	end

	return unpack(r, 2)
end

-- Screen pixels to move a label down so its smaller text sits centred where the full-size text did: the lobby's
-- layout (rows, button heights) is still in the full-size units, and labels hang from their top edge.
function menu.centreDy(name, font)
	local full = menu.fullFont and type(name) == "string" and smaller(name) ~= name and menu.fullFont(name)
	local ok, dy = pcall(function()
		return (full:getHeight() - font:getHeight()) / 2
	end)

	return full and ok and math.floor(dy) or 0
end

function menu.scaledFn(fn)
	return function(...)
		return menu.scaled(fn, ...)
	end
end

-- A registered window class's per-frame update with the same fonts (it relabels things in place).
function menu.scaleThink(class)
	local e = gui.elements and gui.elements[class]

	if e and e.think and not e.coopScaled then
		e.think, e.coopScaled = COOP.menu.scaledFn(e.think), true
	end
end

gui.register("CoopMultiplayerButton", {
	onClick = function(self, x, y, key)
		if key == gui.mouseKeys.LEFT then
			COOP.log.guard("multiplayer", COOP.lobbyUI.open)
		end
	end,
	-- With a subtitle under it (coop/menu_mp.lua: "In lobby - Gunfight 2/8") the title moves up to make room.
	updateTextPosition = function(self, ...)
		local base = self.baseClass.updateTextPosition

		if base then
			base(self, ...)
		end

		-- Two centred lines, evenly spaced: the title in the button's font, the subtitle label under it.
		local l = self.coopSubLabel

		if self.coopSub and self.textY and self.fontObject and l and l:isValid() then
			local th = self.fontObject:getHeight()
			local lw, lh = l:getTextDimensions()
			local gap = math.max(0, (self.h - th - lh) / 3)

			self.textY = math.floor(gap + 0.5)
			l:setPos(math.floor((self.w - lw) / 2), math.floor(2 * gap + th - 2 + 0.5))
		end
	end,
}, "MainMenuButton")

-- Host game / Join game: half-width main-menu buttons (same look as the game's) sharing the Multiplayer slot.
gui.register("CoopMainMenuHalfButton", {
	onClick = function(self, x, y, key)
		if key == gui.mouseKeys.LEFT and self.coopAction then
			COOP.log.guard("multiplayer", self.coopAction)
		end
	end,
}, "MainMenuButton")

-- The main menu entry itself (positionButtons places it): an invisible box holding either the Multiplayer button
-- (in a session) or Host game + Join game (coop/menu_mp.lua swaps them). The pad's A on it clicks the visible one.
gui.register("CoopMultiplayerSlot", {
	onJoyClick = function(self, ...)
		local b = self.coopMP and self.coopMP.isVisible and self.coopMP or self.coopHost

		if b and b:isValid() then
			b:onJoyClick(...)
		end
	end,
}, "Panel")

gui.register("CoopActionButton", {
	onClick = function(self, x, y, key)
		if key == gui.mouseKeys.LEFT and self.coopAction then
			COOP.log.guard("menu action", self.coopAction)
		end
	end,
}, "Button")

function menu.isOpen()
	-- isValid only: on a shown element isVisible is a boolean field, not the method (crashed the banner draw).
	return menu.frame ~= nil and menu.frame:isValid()
end

function menu.close()
	local old = menu.detach()

	if old and old.kill then
		old:kill()
	end
end

-- A rebuild (every lobby change, every option clicked) without the flicker: the old window stays up until the new
-- one takes its place. detach() lets go of the open window without closing it; show(frame, old) puts the new one
-- in the old one's slot of the game's window stack, at full opacity (setAlphaTarget(1) starts a window fully
-- transparent and fades it in) and without the open sound. Killing first emptied the stack for a frame in a level:
-- HUD back on, blur fading out, then off and in again.
function menu.detach()
	local old = menu.frame

	if old then
		old.coopBack = nil -- replaced, not closed by the player

		-- The panels rebuild themselves on every lobby change: keep the lists where the player scrolled them.
		for key, sp in pairs(old.coopScroll or {}) do
			COOP.menuUI.scrollAt[key] = sp:getScroll()
		end
	end

	menu.frame = nil

	return old
end

function menu.show(frame, old)
	local stack = frameController.allFrames
	local live = old and old.isValid and old:isValid()

	if live and stack and stack[#stack] == old and old.wasPushed then
		stack[#stack] = frame
		old.wasPushed = false -- its kill would pop the stack (gui.lua: a pushed frame pops on kill)
		old:kill()
		frame:setWasPushed(true)
		frame:show()
		game.setCurrentWindow(frame)
		frame.alpha = frame.alphaTarget or 1
	else
		if live then
			old:kill()
		end

		frameController:push(frame)
	end

	menu.frame = frame
end

-- Settings: name, colour, max players. Saved as key=value lines in the save folder (%APPDATA%\intravenous2),
-- parsed with patterns, never run as code: the file is shared with whatever else writes there.
menu.SETTINGS_FILE = "coop_settings.txt"

local function loadSettings()
	local s = {}
	local ok, text = pcall(G.love.filesystem.read, menu.SETTINGS_FILE)

	if ok and type(text) == "string" then
		for k, v in text:gmatch("([%w_]+)=([^\r\n]*)") do
			s[k] = v
		end
	end

	s.name = COOP.net.session.cleanName(s.name, 96) -- the box allows 24 characters, up to 4 bytes each
	s.color = s.color and s.color:match("^#%x%x%x%x%x%x$") or nil
	s.maxPlayers = COOP.net.session.clampMax(s.maxPlayers)
	s.ff = s.ff ~= "0"
	s.outlines = s.outlines ~= "0"
	s.pointers = s.pointers ~= "0"
	s.autoFriends = s.autoFriends ~= "0" -- Steam friends join without approval (session.lua needsApproval)
	s.lives = menu.livesOption(tonumber(s.lives))
	COOP.settings = s
end

function menu.saveSettings()
	local s = COOP.settings
	local text = string.format("name=%s\ncolor=%s\nmaxPlayers=%d\nff=%d\noutlines=%d\npointers=%d\nlives=%d\nautoFriends=%d\n", (s.name or ""):gsub("[\r\n=]", ""),
		s.color or "", s.maxPlayers, s.ff and 1 or 0, s.outlines and 1 or 0, s.pointers ~= false and 1 or 0, s.lives,
		s.autoFriends ~= false and 1 or 0)

	COOP.log.guard("save settings", G.love.filesystem.write, menu.SETTINGS_FILE, text)
end

COOP.settings = { name = "", maxPlayers = COOP.net.session.clampMax(nil), ff = true, outlines = true, pointers = true, lives = -1, autoFriends = true }

-- The host's lobby choices (mode, map, and whatever the PVP mod adds: health, wins, modifiers) next to the settings
-- above, so Play works right after a restart: coop_lobby.txt, one key=<type><value> per line (s text, n number,
-- b 1/0). Saved on change while hosting or offline; volatile keys (session.volatileKey) never. The PVP mod keeps its
-- own copy (pvp_options.txt) and publishes it when hosting: both are written from the same changes.
menu.LOBBY_FILE = "coop_lobby.txt"
menu.LOBBY_SAVE_EVERY = 1 -- s at least between writes (a dragged slider changes the lobby every frame)

local function loadLobby()
	local ok, text = pcall(G.love.filesystem.read, menu.LOBBY_FILE)
	local t = {}

	for k, ty, v in tostring(ok and text or ""):gmatch("([%w_]+)=([snb])([^\r\n]*)") do
		if ty == "s" then
			t[k] = v
		elseif ty == "n" then
			t[k] = tonumber(v)
		else
			t[k] = v == "1"
		end
	end

	-- Also as the PVP mod's options: its own pvp_options.txt is read while mods load, when the save folder isn't
	-- readable yet, so after a restart it started from its defaults.
	if next(t) ~= nil and not session.role then
		session.applyLobby(t, true)
	end
end

function menu.saveLobby()
	local lines = {}

	for k, v in pairs(session.lobby) do
		if not session.volatileKey(k) then
			if type(v) == "string" then
				lines[#lines + 1] = k .. "=s" .. (v:gsub("[\r\n]", " "))
			elseif type(v) == "number" then
				lines[#lines + 1] = k .. "=n" .. string.format("%.14g", v)
			elseif type(v) == "boolean" then
				lines[#lines + 1] = k .. "=b" .. (v and "1" or "0")
			end
		end
	end

	table.sort(lines)
	COOP.log.guard("save lobby", G.love.filesystem.write, menu.LOBBY_FILE, table.concat(lines, "\n") .. "\n")
end

-- A joiner's lobby is the host's (never saved); an empty one is a joiner's that was just cleared.
session.onLobby(function(lobby)
	if session.role ~= "client" and not session.retry and next(session.lobby) ~= nil then
		menu.lobbyDirty = true
	end
end)

table.insert(COOP.frameFns, function()
	local now = love.timer.getTime()

	if menu.lobbyDirty and now - (menu.lobbySavedAt or -10) >= menu.LOBBY_SAVE_EVERY then
		menu.lobbyDirty, menu.lobbySavedAt = false, now
		menu.saveLobby()
	end
end)

-- Host rules: friendly fire, player outlines, lives per player (coop/revive.lua). Hosting or offline, they are this
-- player's settings; a joiner plays by the host's and can't change them.
--   rules (reliable, host -> joiners): { ff, ol, ptr, lives (-1 = infinite), max (player slots) }
menu.LIVES = { { "Infinite", -1 }, { "5", 5 }, { "3", 3 }, { "1", 1 }, { "Dead = dead", 0 } }

function menu.livesOption(n)
	for _, o in ipairs(menu.LIVES) do
		if o[2] == n then
			return n
		end
	end

	return -1
end

COOP.rules = { ff = true, outlines = true, pointers = true, lives = nil } -- lives: nil = infinite

local function setRules(ff, ol, lives, ptr)
	local r = COOP.rules

	r.ff, r.outlines, r.lives = ff and true or false, ol and true or false, lives and lives >= 0 and lives or nil
	r.pointers = ptr ~= false
end

local function sendRules()
	local s = COOP.settings

	if session.role == "host" then
		session.send({ t = "rules", ff = s.ff, ol = s.outlines, ptr = s.pointers, lives = s.lives, max = session.maxPlayers }, true)
	end
end

function menu.rulesChanged()
	menu.saveSettings()
	sendRules()
	if COOP.gear then
		COOP.gear.send()
	end

	-- Lives left travel with the bleed state: send it now, after the frame that applies the new rules.
	menu.resendBleed = true
end

session.on("rules", function(msg)
	if session.role == "client" then
		setRules(msg.ff, msg.ol, tonumber(msg.lives), msg.ptr)
		session.maxPlayers = msg.max and session.clampMax(msg.max) or session.maxPlayers
		COOP.log.info(string.format("host rules: friendly fire %s, outlines %s, indicator %s, lives %s", msg.ff and "on" or "off",
			msg.ol and "on" or "off", msg.ptr ~= false and "on" or "off", tonumber(msg.lives) == -1 and "infinite" or tostring(msg.lives)))
	end
end)

session.onPlayer(function(event)
	if event == "joined" then
		sendRules()
	end
end)

-- Not a joiner (hosting, offline, or back from a session): the rules are this player's own settings.
table.insert(COOP.frameFns, function()
	if session.role ~= "client" then
		local s = COOP.settings

		setRules(s.ff, s.outlines, s.lives, s.pointers)

		if menu.resendBleed then
			menu.resendBleed = false
			COOP.log.guard("rules: bleed state", COOP.revive.sendBleed, true)
		end
	end
end)

-- The save folder isn't readable yet while mods load (read returns nothing): load on the first frame.
local function loadOnce()
	for i, fn in ipairs(COOP.frameFns) do
		if fn == loadOnce then
			table.remove(COOP.frameFns, i)
			break
		end
	end

	COOP.log.guard("load settings", loadSettings)
	COOP.log.guard("load lobby", loadLobby)
end

table.insert(COOP.frameFns, loadOnce)

local function rgb(hex)
	local r, g, b = hex:match("^#(%x%x)(%x%x)(%x%x)$")

	return { r = tonumber(r, 16), g = tonumber(g, 16), b = tonumber(b, 16), a = 255 }
end

-- OKLCH <-> sRGB (Björn Ottosson's OKLab). Lightness 0-1, chroma 0-~0.37, hue in degrees. Colours a screen
-- can't show get their chroma lowered until they fit, so every slider position is a real colour.
local color = {}
menu.color = color

local function toLinear(c)
	return c <= 0.04045 and c / 12.92 or ((c + 0.055) / 1.055) ^ 2.4
end

local function toGamma(c)
	return c <= 0.0031308 and 12.92 * c or 1.055 * c ^ (1 / 2.4) - 0.055
end

local function cbrt(x)
	return x < 0 and -((-x) ^ (1 / 3)) or x ^ (1 / 3)
end

local function oklchToLinear(L, C, H)
	local a, b = C * math.cos(math.rad(H)), C * math.sin(math.rad(H))
	local l = (L + 0.3963377774 * a + 0.2158037573 * b) ^ 3
	local m = (L - 0.1055613458 * a - 0.0638541728 * b) ^ 3
	local s = (L - 0.0894841775 * a - 1.2914855480 * b) ^ 3

	return 4.0767416621 * l - 3.3077115913 * m + 0.2309699292 * s,
		-1.2684380046 * l + 2.6097574011 * m - 0.3413193965 * s,
		-0.0041960863 * l - 0.7034186147 * m + 1.7076147010 * s
end

local function inGamut(r, g, b)
	local e = 1e-4

	return r >= -e and r <= 1 + e and g >= -e and g <= 1 + e and b >= -e and b <= 1 + e
end

function color.fromOklch(L, C, H)
	local r, g, b = oklchToLinear(L, C, H)

	if not inGamut(r, g, b) then
		local lo, hi = 0, C

		for _ = 1, 20 do
			local mid = (lo + hi) / 2

			if inGamut(oklchToLinear(L, mid, H)) then
				lo = mid
			else
				hi = mid
			end
		end

		r, g, b = oklchToLinear(L, lo, H)
	end

	local function byte(c)
		return math.floor(math.max(0, math.min(1, toGamma(math.max(0, c)))) * 255 + 0.5)
	end

	return string.format("#%02x%02x%02x", byte(r), byte(g), byte(b))
end

function color.toOklch(hex)
	local c = rgb(hex)
	local r, g, b = toLinear(c.r / 255), toLinear(c.g / 255), toLinear(c.b / 255)
	local l = cbrt(0.4122214708 * r + 0.5363325363 * g + 0.0514459929 * b)
	local m = cbrt(0.2119034982 * r + 0.6806995451 * g + 0.1073969566 * b)
	local s = cbrt(0.0883024619 * r + 0.2817188376 * g + 0.6299787005 * b)
	local L = 0.2104542553 * l + 0.7936177850 * m - 0.0040720468 * s
	local A = 1.9779984951 * l - 2.4285922050 * m + 0.4505937099 * s
	local B = 0.0259040371 * l + 0.7827717662 * m - 0.8086757660 * s

	return L, math.sqrt(A * A + B * B), (math.deg(math.atan2(B, A)) + 360) % 360
end

-- The most vivid chroma a screen can show at this lightness and hue: the Chroma slider's 100%.
function color.maxChroma(L, H)
	local lo, hi = 0, 0.4

	for _ = 1, 16 do
		local mid = (lo + hi) / 2

		if inGamut(oklchToLinear(L, mid, H)) then
			lo = mid
		else
			hi = mid
		end
	end

	return lo
end

-- Random: a new hue at a fixed lightness and chroma, so every pick is equally bright and vivid.
color.RANDOM_L, color.RANDOM_C = 0.78, 0.15

function color.random()
	return color.fromOklch(color.RANDOM_L, color.RANDOM_C, math.random() * 360)
end

-- A text box that reports every edit (typing, deleting, pasting).
gui.register("CoopTextBox", {
	onWrite = function(self, ...)
		local r = self.baseClass.onWrite(self, ...)

		if self.coopChanged then
			COOP.log.guard("text changed", self.coopChanged, self:getText())
		end

		return r
	end,
	onDelete = function(self, ...)
		local r = self.baseClass.onDelete(self, ...)

		if self.coopChanged then
			COOP.log.guard("text changed", self.coopChanged, self:getText())
		end

		return r
	end,
}, "TextBox")

-- A slider that reports value changes made by the player (not the ones the panel sets itself).
gui.register("CoopSlider", {
	onSetValue = function(self, ...)
		local base = self.baseClass.onSetValue
		local r = base and base(self, ...)

		if self.coopChanged and not self.coopSilent then
			COOP.log.guard("slider changed", self.coopChanged, self:getValue())
		end

		return r
	end,
	-- The value written on the bar ("72%", "210").
	getDrawText = function(self, ...)
		if self.coopFormat then
			return self.coopFormat(self:getValue())
		end

		local base = self.baseClass.getDrawText

		return base and base(self, ...)
	end,
}, "Slider")

-- Name/colour edits reach the others at most every IDENTITY_RATE seconds (a dragged slider changes every
-- frame); saving to disk waits the same way.
menu.IDENTITY_RATE = 0.25

function menu.identityChanged()
	menu.identityDirty = true
end

local function flushIdentity()
	local now = love.timer.getTime()

	if menu.identityDirty and now - (menu.identitySentAt or 0) >= menu.IDENTITY_RATE then
		menu.identityDirty, menu.identitySentAt = false, now
		menu.saveSettings()
		session.updateIdentity()
	end
end

table.insert(COOP.frameFns, flushIdentity)

-- Panel builder for the co-op windows (coop/menu_mp.lua, the server browser, other mods): a frame filled top to
-- bottom in unscaled coordinates, ui.y being the top of the next row. ui.finish() sizes, centres and shows it as
-- the co-op window (menu.frame; menu.close() removes it).
local menuUI = {}
COOP.menuUI = menuUI
menuUI.W = 480 -- panel width (unscaled)
menuUI.COLORS = { GOLD = "#ffd34d", GREEN = "#7dff8a", RED = "#ff6b6b", GREY = "#9aa3a8", LINE = "#3a4448" }
menuUI.rgb = rgb
menuUI.scrollAt = {} -- ui.scroll key -> last scroll position

-- A Steam profile picture (steam.avatar, looked up per draw: it arrives or changes in place, no rebuild), inside a
-- 2-unit border in coopBorder (a player's colour) when set. Until it has loaded (or without Steam, or with enet) it
-- draws the old look: coopFallback as a plain swatch, inset by coopInset units (nil: nothing).
gui.register("CoopAvatar", {
	draw = function(self, w, h)
		local st = COOP.net.steam
		local img = self.coopKey and st and st.avatar and st.avatar(self.coopKey)
		local g = love.graphics

		if not img then
			if self.coopFallback then
				local i = math.floor(_S(self.coopInset or 0) + 0.5)
				local c = self.coopFallback

				g.setColor(c.r, c.g, c.b, self.alpha)
				g.rectangle("fill", i, i, w - 2 * i, h - 2 * i)
			end

			return
		end

		local b = 0

		if self.coopBorder then
			local c = self.coopBorder

			b = math.max(1, math.floor(_S(2) + 0.5))
			g.setColor(c.r, c.g, c.b, 255)
			g.rectangle("fill", 0, 0, w, h)
		end

		local iw, ih = img:getDimensions()

		g.setColor(255, 255, 255, 255)
		g.draw(img, b, b, 0, (w - 2 * b) / iw, (h - 2 * b) / ih)
	end,
}, "Panel")

-- key: a SteamID (decimal string or uint64) or nil. border: a colour table (rgb) or nil. fallback: a colour table
-- for the swatch shown without a picture, inset units in.
function menuUI.avatar(parent, x, y, size, key, border, fallback, inset)
	local p = gui.create("CoopAvatar", parent)

	p:setPos(_S(x), _S(y))
	p:setSize(size, size)
	p:setCanClick(false)
	p:setCanHover(false)
	p.coopKey, p.coopBorder, p.coopFallback, p.coopInset = key, border, fallback, inset

	return p
end
menuUI.SCREEN_MARGIN = 20 -- units kept free above and below a window that would be taller than the screen
menuUI.MIN_LIST = 70 -- a list shortened to fit the screen keeps at least two rows

-- opts: { width, class (a Frame subclass) }.
-- A small window over the Multiplayer window when that's open (drawn inside it, so the lobby stays behind; fill
-- runs again on every lobby rebuild), else on its own. fill(ui) adds rows with the panel calls below; buttons that
-- go back call menu.open(), which closes the pop-up too.
function menuUI.overlay(title, width, fill, extra)
	local lobbyUI = COOP.lobbyUI

	if lobbyUI and lobbyUI.isOpen() and lobbyUI.showOverlay then
		lobbyUI.showOverlay({ title = title, w = width or menuUI.W, fill = fill, extra = extra })

		return
	end

	local ui = menuUI.panel(title, { width = width, class = "CoopMenuFrame" })

	ui.frame.coopBack = true
	fill(ui)
	ui.finish()
end

function menuUI.panel(title, opts)
	opts = opts or {}

	-- opts.into: fill that element instead (a pop-up inside the lobby window, coop/menu_lobby.lua), no window.
	local into = opts.into
	local old = not into and menu.detach()

	local W = opts.width or menuUI.W
	local frame = into or gui.create(opts.class or "Frame")
	local ui = { frame = frame, y = into and 40 or 35, W = W, into = into ~= nil }
	local lists = {} -- ui.scroll lists: { sp, top, h, key }

	-- The d-pad scrolls the list under the mouse, else the first one with something to scroll (with two lists, the
	-- lobby and its join requests, the last one built took it even when it fit).
	local function dpad(dir)
		local target

		for _, l in ipairs(lists) do
			local e = gui.elementHovered

			while e and e ~= l.sp do
				e = e.parent
			end

			if e then
				target = l.sp
				break
			elseif not target and l.sp.canvas.rawH > l.sp.h then
				target = l.sp
			end
		end

		if target then
			target:scroll(dir * target.jump)
		end

		return target ~= nil
	end

	if not into then
		frame:setAnimated(false)
		frame:setAlphaTarget(1)
		frame:setFont("pixellari24")
		frame:setTitle(T(title))
		frame:addDepth(1000)
	end

	function ui.label(text, x, hex, font)
		local l = gui.create("Label", ui.parent or frame)

		l:setFont(font or "pixellari22")
		l:setText(T(text))
		l:setPos(_S(x), _S(ui.y + 4))

		if hex then
			l:setTextColor(rgb(hex))
		end

		return l
	end

	-- Wrapped text, one Label per line (Labels don't wrap to a width we choose).
	function ui.paragraph(text, hex)
		local probe = gui.create("Label", frame)
		local line = ""

		text = T(text)

		probe:setFont("pixellari18")

		local function flush()
			if line ~= "" then
				ui.label(line, 10, hex, "pixellari18")
				ui.y = ui.y + 20
				line = ""
			end
		end

		for word in text:gmatch("%S+") do
			local try = line == "" and word or (line .. " " .. word)

			probe:setText(try)

			if (probe:getTextDimensions()) > _S(W - 20) and line ~= "" then
				flush()
				line = word
			else
				line = try
			end
		end

		flush()
		probe:kill()
		ui.y = ui.y + 8
	end

	-- A plain colour box (Panel draws drawColor as is); inside a button it leaves the clicks to the button.
	function ui.swatch(x, py, w, h, hex, parent)
		local p = gui.create("Panel", parent or ui.parent or frame)

		p:setPos(_S(x), _S(py))
		p:setSize(w, h)
		p.drawColor = rgb(hex)
		p:setCanClick(false)
		p:setCanHover(false)

		return p
	end

	function ui.button(text, x, w, fn)
		local b = gui.create("CoopActionButton", ui.parent or frame)

		b:setPos(_S(x), _S(ui.y))
		b:setSize(w, 30)
		b:setFont("pixellari22")
		b:setText(T(text))
		b.coopAction = fn

		return b
	end

	-- Buttons side by side across the panel: { { text, fn }, ... }, then the next row.
	function ui.buttonRow(list)
		local gap = 5
		local w = (W - 20 - gap * (#list - 1)) / #list

		for i, b in ipairs(list) do
			ui.button(b[1], 10 + (i - 1) * (w + gap), w, b[2])
		end

		ui.row()
	end

	function ui.row(h)
		ui.y = ui.y + (h or 35)
	end

	function ui.divider()
		ui.swatch(10, ui.y + 4, W - 20, 2, menuUI.COLORS.LINE)
		ui.y = ui.y + 14
	end

	function ui.heading(text)
		ui.label(T(text):upper(), 10, menuUI.COLORS.GREY, "pixellari18")
		ui.y = ui.y + 26
	end

	-- A scrolling list, the game's own ScrollbarPanel (the options menus' look: mouse wheel, drag-able grip, arrow
	-- buttons, clipping; Up/Down keys over it, d-pad up/down from a gamepad). fill() adds the rows with the calls
	-- above, ui.y counting from the list's top; the list is at most maxH tall and only shows the grip when it needs
	-- it. key: where the scroll position is kept across the panel's rebuilds (frame.coopScroll[key] for tests).
	function ui.scroll(maxH, fill, key)
		local top = ui.y
		local sp = gui.create("ScrollbarPanel", frame)
		local box = gui.create("Panel")

		box.shouldDraw = false
		sp:addItem(box)
		ui.parent, ui.y = box, 0
		fill()
		ui.parent = nil

		local h = math.min(ui.y, maxH)

		box:setSize(W, ui.y)
		sp:setAdjustElementSize(false)
		sp:setAdjustElementPosition(true) -- without it the panel never measures its items: canvas 0 tall, no scrolling
		sp:setSpacing(0) -- one box item; the default 3 spacing made a list that fits overflow by 3
		-- A resize runs the layout before the item list is built (canvas stays 0 tall) and clears the queued one:
		-- lay out again right after every list build.
		local build = sp.buildActiveObjectList

		function sp.buildActiveObjectList(self, ...)
			build(self, ...)
			self.queuedLayoutPerform = true
		end
		sp:buttonSizes(10) -- the grip fits in the 10 units right of the panel's right-aligned buttons
		sp:setPos(0, _S(top))
		sp:setSize(W, h)
		-- The game clips a panel's rows only while they draw right after it in depth order: another list's rows at
		-- the same depths interleave and draw unclipped. Each list gets its own depth band.
		sp:addDepth(100 * (#lists + 1))
		sp:scroll(menuUI.scrollAt[key] or 0, true, true)
		ui.y = top + h

		frame.coopScroll = frame.coopScroll or {}
		frame.coopScroll[key] = sp
		lists[#lists + 1] = { sp = sp, top = top, h = h, key = key }

		if #lists == 1 and not into then
			frame:wrapKeyPressMethod({
				dpup = function()
					return dpad(-1)
				end,
				dpdown = function()
					return dpad(1)
				end,
			})
		end

		return sp
	end

	function ui.finish()
		if into then
			return
		end

		-- Taller than the screen (720 units high at 16:9, whatever the resolution; a host lobby full of join
		-- requests): the lists give up rows, tallest first, down to MIN_LIST, and what's under a list moves up.
		local over = ui.y + 5 + menuUI.SCREEN_MARGIN * 2 - _US(love.graphics.getHeight())
		local byHeight = { unpack(lists) }

		table.sort(byHeight, function(a, b)
			return a.h > b.h
		end)

		for _, l in ipairs(byHeight) do
			local cut = math.min(over, l.h - menuUI.MIN_LIST)

			if cut > 0 then
				local bottom = _S(l.top + l.h) - 1

				for _, ch in ipairs(frame.children) do
					if ch ~= l.sp and (ch.localY or 0) >= bottom then
						ch:setPos(ch.localX, ch.localY - _S(cut))
					end
				end

				for _, o in ipairs(lists) do
					if o.top > l.top then
						o.top = o.top - cut
					end
				end

				l.h, over, ui.y = l.h - cut, over - cut, ui.y - cut
				l.sp:setSize(W, l.h)
				l.sp:scroll(menuUI.scrollAt[l.key] or 0, true, true)
			end
		end

		frame:setSize(W, ui.y + 5)
		frame:center()
		menu.show(frame, old)
	end

	return ui
end

-- Outside a session: Host game + Join game; in one: the Multiplayer button (coop/menu_mp.lua keeps it current).
function menu.setSplit(slot, split)
	slot.coopSplit = split

	for e, on in pairs({ [slot.coopHost] = split, [slot.coopJoin] = split, [slot.coopMP] = not split }) do
		if not slot.isVisible then
			e.wasVisible = on -- the menu is hidden behind a dialog: what its show() brings back (gui.show)
		elseif on then
			e:show()
		else
			e:hide()
		end
	end
end

menu.SPLIT_GAP = 8 -- units between Host game and Join game: room for the right one's red pip (MainMenuButton)

local function createButton(self, cfg, parent)
	local slot = gui.create("CoopMultiplayerSlot", parent)

	slot.shouldDraw = false
	slot:setSize(self.buttonWidth, self.buttonHeight)

	local b = gui.create("CoopMultiplayerButton", slot)

	b:setSize(self.buttonWidth, self.buttonHeight)
	b:setFont("pixellari22")
	b:setText(T("Multiplayer"))

	local half = math.floor((self.buttonWidth - menu.SPLIT_GAP) / 2)
	local halves = {}

	for i, h in ipairs({ { "Host game", function() COOP.lobbyUI.open() end }, { "Join game", function() COOP.findUI.open(function() end) end } }) do
		local hb = gui.create("CoopMainMenuHalfButton", slot)

		hb:setSize(half, self.buttonHeight)
		hb:setPos(i == 1 and 0 or _S(self.buttonWidth - half), 0)
		hb:setFont("pixellari22")
		hb:setText(T(h[1]))
		hb.coopAction = h[2] -- Join game's Back just closes (with no back function it would open the lobby: hosting)
		halves[i] = hb
	end

	slot.coopMP, slot.coopHost, slot.coopJoin = b, halves[1], halves[2]
	slot:addDepth(50)
	menu.setSplit(slot, session.role == nil)

	table.insert(self.menuElements, { slot, cfg[2] })
end

if mainMenu and mainMenu.menuCreators then
	-- A hot reload (coop/hot.lua) runs this file again: drop the previous run's button first.
	for i = #mainMenu.menuCreators, 1, -1 do
		if mainMenu.menuCreators[i].coop then
			table.remove(mainMenu.menuCreators, i)
		end
	end

	local at = #mainMenu.menuCreators + 1

	for i, c in ipairs(mainMenu.menuCreators) do
		if c[1] == mainMenu.createSavefileButton then
			at = i + 1
		end
	end

	table.insert(mainMenu.menuCreators, at, { createButton, coop = true })

	-- Seen twice in testing: the main menu drawn over a running level, cause unknown and not reproducible
	-- on demand. Leave a trace if it happens again.
	local origCreate = mainMenu.create

	mainMenu.create = function(self, ...)
		if game.worldObject and game.playerActor and G.debug then
			COOP.log.error("main menu built during a level: " .. (G.debug.traceback():gsub("\n%s*", " / ")):sub(1, 600))
		end

		return origCreate(self, ...)
	end

	-- Root cause of the menu-over-level reports: the startup splash builds the main menu when it ends
	-- (splash_extension.lua). A level loaded before that (quick join, test automation) then got the menu
	-- drawn over it. With a level running, the splash just goes away.
	local splash = G.splash

	if splash and splash.releaseSplashTextures then
		local origRelease = splash.releaseSplashTextures

		splash.releaseSplashTextures = function(self, ...)
			if game.worldObject then
				for k in pairs(self.images or {}) do
					self.images[k] = nil
				end

				self:hide()

				return
			end

			return origRelease(self, ...)
		end
	end

	-- Mods may load after the first main menu was built.
	if mainMenu.active and not game.worldObject then
		COOP.log.guard("menu rebuild", mainMenu.create, mainMenu)
	end
else
	COOP.log.error("main menu not found; no Multiplayer button")
end
