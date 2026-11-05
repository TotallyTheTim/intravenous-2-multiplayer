-- Co-op menu basics: the "Multiplayer" main-menu button, settings and host rules, the colour maths, and the
-- widgets and panel builder (COOP.menuUI) the windows are made of. The Multiplayer window itself is
-- coop/menu_mp.lua.

local menu = {}
COOP.menu = menu
-- Other mods (PVP) add lobby buttons only the host sees: { text, function }.
menu.hostButtons = {}

local G = COOP.native and COOP.native.G
local mainMenu = G and G.mainMenu
local session = COOP.net.session
local T = COOP.T

gui.register("CoopMultiplayerButton", {
	onClick = function(self, x, y, key)
		if key == gui.mouseKeys.LEFT then
			menu.open()
		end
	end,
}, "MainMenuButton")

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
	if menu.frame then
		menu.frame.coopBack = nil -- replaced, not closed by the player

		-- The panels rebuild themselves on every lobby change: keep the lists where the player scrolled them.
		for key, sp in pairs(menu.frame.coopScroll or {}) do
			COOP.menuUI.scrollAt[key] = sp:getScroll()
		end
	end

	if menu.frame and menu.frame.kill then
		menu.frame:kill()
	end

	menu.frame = nil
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
	s.lives = menu.livesOption(tonumber(s.lives))
	COOP.settings = s
end

function menu.saveSettings()
	local s = COOP.settings
	local text = string.format("name=%s\ncolor=%s\nmaxPlayers=%d\nff=%d\noutlines=%d\nlives=%d\n", (s.name or ""):gsub("[\r\n=]", ""),
		s.color or "", s.maxPlayers, s.ff and 1 or 0, s.outlines and 1 or 0, s.lives)

	COOP.log.guard("save settings", G.love.filesystem.write, menu.SETTINGS_FILE, text)
end

COOP.settings = { name = "", maxPlayers = COOP.net.session.clampMax(nil), ff = true, outlines = true, lives = -1 }

-- Host rules: friendly fire, player outlines, lives per player (coop/revive.lua). Hosting or offline, they are this
-- player's settings; a joiner plays by the host's and can't change them.
--   rules (reliable, host -> joiners): { ff, ol, lives (-1 = infinite), max (player slots) }
menu.LIVES = { { "Infinite", -1 }, { "5", 5 }, { "3", 3 }, { "1", 1 }, { "Dead = dead", 0 } }

function menu.livesOption(n)
	for _, o in ipairs(menu.LIVES) do
		if o[2] == n then
			return n
		end
	end

	return -1
end

COOP.rules = { ff = true, outlines = true, lives = nil } -- lives: nil = infinite

local function setRules(ff, ol, lives)
	local r = COOP.rules

	r.ff, r.outlines, r.lives = ff and true or false, ol and true or false, lives and lives >= 0 and lives or nil
end

local function sendRules()
	local s = COOP.settings

	if session.role == "host" then
		session.send({ t = "rules", ff = s.ff, ol = s.outlines, lives = s.lives, max = session.maxPlayers }, true)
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
		setRules(msg.ff, msg.ol, tonumber(msg.lives))
		session.maxPlayers = msg.max and session.clampMax(msg.max) or session.maxPlayers
		COOP.log.info(string.format("host rules: friendly fire %s, outlines %s, lives %s", msg.ff and "on" or "off",
			msg.ol and "on" or "off", tonumber(msg.lives) == -1 and "infinite" or tostring(msg.lives)))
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

		setRules(s.ff, s.outlines, s.lives)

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
menuUI.SCREEN_MARGIN = 20 -- units kept free above and below a window that would be taller than the screen
menuUI.MIN_LIST = 70 -- a list shortened to fit the screen keeps at least two rows

-- opts: { width, class (a Frame subclass) }.
function menuUI.panel(title, opts)
	opts = opts or {}
	menu.close()

	local W = opts.width or menuUI.W
	local frame = gui.create(opts.class or "Frame")
	local ui = { frame = frame, y = 35, W = W }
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

	frame:setAnimated(false)
	frame:setAlphaTarget(1)
	frame:setFont("pixellari24")
	frame:setTitle(T(title))
	frame:addDepth(1000)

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

		if #lists == 1 then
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
		frameController:push(frame)
		menu.frame = frame
	end

	return ui
end

local function createButton(self, cfg, parent)
	local b = gui.create("CoopMultiplayerButton", parent)

	b:setSize(self.buttonWidth, self.buttonHeight)
	b:setFont("pixellari22")
	b:setText(T("Multiplayer"))
	b:addDepth(50)
	table.insert(self.menuElements, { b, cfg[2] })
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
