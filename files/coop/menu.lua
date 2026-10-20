-- "Multiplayer" main-menu button and dialog. Steam invite comes with the Steam transport; until then the
-- dialog offers local-test hosting/joining over localhost.

local menu = {}
COOP.menu = menu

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
	end

	if menu.frame and menu.frame.kill then
		menu.frame:kill()
	end

	menu.frame = nil
end

-- A dialog with one button per action: { label, fn } (fn nil = plain text row).
function menu.dialog(title, actions)
	menu.close()

	local frame = gui.create("Frame")

	frame:setAnimated(false)
	frame:setAlphaTarget(1)
	frame:setSize(320, 40 + 35 * #actions)
	frame:setFont("pixellari24")
	frame:setTitle(T(title))
	frame:addDepth(1000)

	local y = _S(35)

	for _, a in ipairs(actions) do
		local b = gui.create("CoopActionButton", frame)

		b:setPos(_S(5), y)
		b:setSize(frame.rawW - 10, 30)
		b:setFont("pixellari22")
		b:setText(T(a[1]))
		b.coopAction = a[2]
		y = y + b.h + _S(5)
	end

	frame:center()
	frameController:push(frame)
	menu.frame = frame
end

local steam = COOP.net.steam

function menu.openJoinFriend()
	local actions = {}

	for _, f in ipairs(steam.friendsInGame()) do
		actions[#actions + 1] = { T("Join %s", f.name), function()
			session.join("steam", f.key, f.name)
			menu.open() -- back to the panel: "Connecting to ..." and the lobby once in
		end }
	end

	if #actions == 0 then
		actions[1] = { "No friends in Intravenous 2 right now" }
	end

	actions[#actions + 1] = { "Refresh", menu.openJoinFriend }
	menu.dialog("Join friend", actions)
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
	s.maxPlayers = math.max(2, math.min(4, tonumber(s.maxPlayers) or 4))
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

COOP.settings = { name = "", maxPlayers = 4, ff = true, outlines = true, lives = -1 }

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

	-- Lives left travel with the bleed state: send it now, after the frame that applies the new rules.
	menu.resendBleed = true
end

session.on("rules", function(msg)
	if session.role == "client" then
		setRules(msg.ff, msg.ol, tonumber(msg.lives))
		session.maxPlayers = tonumber(msg.max) or session.maxPlayers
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

-- The panel rebuilds itself when its layout changes (state, who's in, level loaded). Names and colours are
-- updated in place: a rebuild would take away the text box or slider you're using.
local function sessionKey()
	local parts = { tostring(session.role), tostring(session.state), tostring(session.maxPlayers),
		tostring(game.worldObject ~= nil), tostring(COOP.banner),
		tostring(COOP.rules.ff), tostring(COOP.rules.outlines), tostring(COOP.rules.lives) }

	for n = 1, 4 do
		parts[#parts + 1] = session.roster[n] and "+" or "-"
	end

	return table.concat(parts, "|")
end

local function rowText(n, e)
	return e.name .. (n == 1 and T("  (host)") or "") .. (n == session.myId() and T("  (you)") or "")
end

local function rowColor(e)
	return rgb(type(e.color) == "string" and e.color:match("^#%x%x%x%x%x%x$") or "#ffffff")
end

gui.register("CoopMenuFrame", {
	think = function(self, ...)
		local base = self.baseClass.think
		local r = base and base(self, ...)

		if menu.frame == self and self.coopKey and self.coopKey ~= sessionKey() then
			COOP.log.guard("menu refresh", menu.open, self.coopView)
		elseif menu.frame == self and self.coopConnect then
			local secs = love.timer.getTime() - (session.joinStartedAt or love.timer.getTime())
			local tries = COOP.net.transport.joinAttempts or 0
			local text = T("Waiting for an answer%-3s  %d s%s", string.rep(".", math.floor(secs * 2) % 4),
				secs, tries > 1 and T(", attempt %d", tries) or "")

			if text ~= self.coopConnectText then
				self.coopConnectText = text
				self.coopConnect:setText(text)
			end
		elseif menu.frame == self then
			for n, row in pairs(self.coopRows or {}) do
				local e = session.roster[n]

				if e and row.text ~= rowText(n, e) then
					row.text = rowText(n, e)
					row.label:setText(row.text)
				end

				if e then
					row.swatch.drawColor = rowColor(e)
				end
			end
		end

		return r
	end,
	-- Closing a sub-window (X, Esc) returns to the Multiplayer window.
	kill = function(self, ...)
		local back = self.coopBack and menu.frame == self

		self.baseClass.kill(self, ...)

		if back then
			menu.frame = nil
			COOP.log.guard("menu back", menu.open)
		end
	end,
}, "Frame")

local W = 480 -- panel width (unscaled)
local GOLD, GREEN, RED, GREY, LINE = "#ffd34d", "#7dff8a", "#ff6b6b", "#9aa3a8", "#3a4448"

-- The name randomizer only knows two names.
menu.RANDOM_NAMES = { "Steve", "Sean" }

local function count()
	local c = 0

	for _ in pairs(session.roster) do
		c = c + 1
	end

	return c
end

-- What the panel says at the top: where you are and what to do next.
local function status()
	local inLevel = game.worldObject ~= nil
	local host = session.roster[1] and session.roster[1].name or session.joinLabel or T("the host")

	if session.role == "host" then
		if count() <= 1 then
			return GOLD, T("Hosting - waiting for friends. Invite them below, or they pick you under Join friend.")
		elseif inLevel then
			return GREEN, T("In game - friends who join now come straight to you.")
		end

		return GREEN, T("Your friends are in! Close this window and load a save or start a level - everyone joins you there.")
	elseif session.role == "client" then
		if inLevel then
			return GREEN, T("In game with %s.", host)
		end

		return GREEN, T("Connected! Waiting for %s to load a level. You can change your name and colour meanwhile.", host)
	elseif session.state == "offline" and session.stateReason and session.stateReason ~= "left" then
		return RED, T("Couldn't connect: %s", T(session.stateReason))
	end

	return GREY, T("Play the campaign together with up to 3 friends. Pick a name and colour, then host a game or join a friend.")
end

function menu.open(view)
	menu.close()

	local s = COOP.settings
	local frame = gui.create("CoopMenuFrame")

	frame:setAnimated(false)
	frame:setAlphaTarget(1)
	frame:setFont("pixellari24")
	frame:setTitle(T("Multiplayer"))
	frame:addDepth(1000)

	local y = 35

	local function label(text, x, hex, font)
		local l = gui.create("Label", frame)

		l:setFont(font or "pixellari22")
		l:setText(T(text))
		l:setPos(_S(x), _S(y + 4))

		if hex then
			l:setTextColor(rgb(hex))
		end

		return l
	end

	-- Wrapped text, one Label per line (Labels don't wrap to a width we choose).
	local function paragraph(text, hex)
		local probe = gui.create("Label", frame)
		local line = ""

		text = T(text)

		probe:setFont("pixellari18")

		local function flush()
			if line ~= "" then
				label(line, 10, hex, "pixellari18")
				y = y + 20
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
		y = y + 8
	end

	-- A plain colour box (Panel draws drawColor as is); inside a button it leaves the clicks to the button.
	local function swatch(parent, x, py, w, h, hex)
		local p = gui.create("Panel", parent)

		p:setPos(_S(x), _S(py))
		p:setSize(w, h)
		p.drawColor = rgb(hex)
		p:setCanClick(false)
		p:setCanHover(false)

		return p
	end

	local function button(text, x, w, fn)
		local b = gui.create("CoopActionButton", frame)

		b:setPos(_S(x), _S(y))
		b:setSize(w, 30)
		b:setFont("pixellari22")
		b:setText(T(text))
		b.coopAction = fn

		return b
	end

	local function row(h)
		y = y + (h or 35)
	end

	local function divider()
		swatch(frame, 10, y + 4, W - 20, 2, LINE)
		y = y + 14
	end

	local function heading(text)
		label(T(text):upper(), 10, GREY, "pixellari18")
		y = y + 26
	end

	local function finish()
		frame:setSize(W, y + 5)
		frame:center()
		frameController:push(frame)
		frame.coopKey = sessionKey()
		menu.frame = frame
	end

	-- Joining: a loader and Cancel until the host answers; the lobby replaces it by itself (the state changes).
	if session.role == "client" and session.state ~= "ready" then
		paragraph(T("Attempting to connect to %s", tostring(session.joinLabel or T("the host"))), GOLD)
		frame.coopConnect = label("", 10, GREY, "pixellari18")
		row(34)
		button("Cancel", 10, W - 20, function()
			session.leave("left")
			menu.open()
		end)
		row()
		finish()

		return
	end

	-- Host settings: a window of its own from the lobby's button; Back, X and Esc return to the lobby.
	if view == "host" and session.role == "host" then
		frame:setTitle(T("Host settings"))
		frame.coopView, frame.coopBack = "host", true

		-- One row of choices; the picked one is underlined in gold.
		local function choices(title, options, current, pick)
			label(title, 10)

			-- Wide enough for the translated text; a row that then runs past the panel starts further left.
			local ws, total = {}, -4
			local probe = gui.create("Label", frame)

			probe:setFont("pixellari22")

			for i, o in ipairs(options) do
				probe:setText(T(o[1]))
				ws[i] = math.max(o[3] or 64, math.ceil((probe:getTextDimensions()) * W / _S(W)) + 16)
				total = total + ws[i] + 4
			end

			probe:kill()

			local x = math.min(130, W - 10 - total)

			for i, o in ipairs(options) do
				local w = ws[i]

				button(o[1], x, w, function()
					pick(o[2])
					menu.rulesChanged()
					menu.open("host")
				end)

				if o[2] == current then
					swatch(frame, x, y + 31, w, 3, GOLD)
				end

				x = x + w + 4
			end

			row(40)
		end

		-- Fewer slots than players already in isn't offered.
		local players = {}

		for n = math.max(2, count()), 4 do
			players[#players + 1] = { tostring(n), n }
		end

		choices("Max players", players, session.maxPlayers, function(v)
			s.maxPlayers = v
			session.maxPlayers = v
		end)
		choices("Friendly fire", { { "On", true }, { "Off", false } }, s.ff, function(v) s.ff = v end)
		choices("Outlines", { { "On", true }, { "Off", false } }, s.outlines, function(v) s.outlines = v end)
		choices("Lives", {
			{ "Infinite", -1, 82 }, { "5", 5, 44 }, { "3", 3, 44 }, { "1", 1, 44 }, { "Dead = dead", 0, 108 },
		}, s.lives, function(v) s.lives = v end)
		paragraph("Lives: how often each player can be revived per level. Joiners get your settings right away.", GREY)
		button("Back", 10, W - 20, function()
			menu.open()
		end)
		row()
		finish()

		return
	end

	local statusHex, statusText = status()

	paragraph(statusText, statusHex)
	divider()

	-- You: name and colour --------------------------------------------------------------------------------
	heading("You")

	local steamName = steam.available and steam.myName() or T("Player")

	label("Name", 10)
	local name = gui.create("CoopTextBox", frame)
	name:setPos(_S(120), _S(y))
	name:setSize(W - 230, 30)
	name:setFont("pixellari22")
	name:setMaxText(24)
	name:setGhostText(steamName)
	name:setText(s.name or "")
	name.coopChanged = function(t)
		s.name = t
		menu.identityChanged()
	end
	button("Random", W - 102, 92, function()
		local names = menu.RANDOM_NAMES
		local pick = names[math.random(#names)]

		-- Pressing it again always changes the name.
		for i, n in ipairs(names) do
			if n == s.name then
				pick = names[i % #names + 1]
			end
		end

		s.name = pick
		name:setText(pick)
		menu.identityChanged()
	end).coopId = "randomName"
	row()

	-- Colour: hex box, preview, Random and Auto, then OKLCH sliders. Auto (nothing saved) = the colour of your
	-- player slot; the sliders then show that colour.
	local myN = session.role and session.myId()
	-- myId is 0 while connecting (no slot yet): slot 1's colour until the host assigns one.
	local autoHex = session.DEFAULT_COLORS[myN] or session.DEFAULT_COLORS[1]
	local shown = s.color or autoHex
	-- Chroma is relative: 0-100% of the most vivid colour the screen can show at this lightness and hue, so
	-- the whole slider does something (absolute chroma ran out of gamut halfway for most hues).
	local L, Crel, H
	local sliders, preview, hexBox = {}, nil, nil

	local function fromHex(hex6)
		local c

		L, c, H = color.toOklch(hex6)

		local max = color.maxChroma(L, H)

		Crel = max > 0 and math.min(1, c / max) or 0
	end

	local function current()
		return color.fromOklch(L, Crel * color.maxChroma(L, H), H)
	end

	fromHex(shown)

	-- Under each slider a strip of where it goes from here.
	local STRIP = 24

	local function updateStrips()
		for _, sl in ipairs(sliders) do
			for i, cell in ipairs(sl.coopStrip) do
				cell.drawColor = rgb(sl.coopAt((i - 0.5) / STRIP))
			end
		end
	end

	local function apply(newHex, from)
		s.color = newHex
		shown = newHex or autoHex
		preview.drawColor = rgb(shown)

		if from ~= "hex" then
			hexBox:setText(newHex or "")
		end

		if from ~= "slider" then
			fromHex(shown)

			for _, sl in ipairs(sliders) do
				sl.coopSilent = true
				sl:setValue(sl.coopGet())
				sl.coopSilent = false
			end
		end

		updateStrips()
		menu.identityChanged()
	end

	label("Colour", 10)
	hexBox = gui.create("CoopTextBox", frame)
	hexBox:setPos(_S(120), _S(y))
	hexBox:setSize(110, 30)
	hexBox:setFont("pixellari22")
	hexBox:setMaxText(7)
	hexBox:setGhostText(T("auto"))
	hexBox:setText(s.color or "")
	hexBox.coopChanged = function(t)
		-- Taken once it's a full #rrggbb, or empty (auto); half-typed, the last good colour stays.
		local h6 = t:match("^%s*#?(%x%x%x%x%x%x)%s*$")

		if h6 then
			apply("#" .. h6:lower(), "hex")
		elseif t:match("^%s*$") then
			apply(nil, "hex")
		end
	end
	preview = swatch(frame, 238, y, 34, 30, shown)
	button("Random", W - 200, 92, function()
		apply(color.random())
	end).coopId = "randomColor"
	button("Auto", W - 102, 92, function()
		apply(nil)
	end)
	row(38)

	local function slider(title, max, get, set, fmt, at)
		label(title, 10, nil, "pixellari18")

		local sl = gui.create("CoopSlider", frame)
		local w = W - 130

		sl:setPos(_S(120), _S(y + 2))
		sl:setSize(w, 22)
		sl:setFont("pixellari18")
		sl:setBaseText("")
		sl:setMinMax(0, max)
		sl.coopFormat = fmt
		sl.coopGet = get
		sl.coopAt = at
		sl.coopStrip = {}

		for i = 1, STRIP do
			local x0 = math.floor((i - 1) * w / STRIP)

			sl.coopStrip[i] = swatch(frame, 120 + x0, y + 26, math.floor(i * w / STRIP) - x0, 5, "#000000")
		end

		sl.coopSilent = true
		sl:setValue(get())
		sl.coopSilent = false
		sl.coopChanged = function(v)
			set(v)
			apply(current(), "slider")
		end
		sliders[#sliders + 1] = sl
		y = y + 38
	end

	slider("Lightness", 100, function() return L * 100 end, function(v) L = v / 100 end,
		function(v) return string.format("%d%%", v + 0.5) end,
		function(t) return color.fromOklch(t, Crel * color.maxChroma(t, H), H) end)
	slider("Chroma", 100, function() return Crel * 100 end, function(v) Crel = v / 100 end,
		function(v) return string.format("%d%%", v + 0.5) end,
		function(t) return color.fromOklch(L, t * color.maxChroma(L, H), H) end)
	slider("Hue", 360, function() return H end, function(v) H = v end,
		function(v) return string.format("%d", v + 0.5) end,
		function(t) return color.fromOklch(L, Crel * color.maxChroma(L, t * 360), t * 360) end)
	updateStrips()
	paragraph("Auto gives you your player slot's colour: cyan, orange, green or pink.", GREY)

	divider()


	if session.role then
		-- Lobby: who's here -----------------------------------------------------------------------------------
		heading(T("Lobby  %d/%d", count(), session.maxPlayers))

		frame.coopRows = {}

		for n = 1, session.maxPlayers do
			local e = session.roster[n]

			label(tostring(n), 14, GREY)

			if e then
				local r = { swatch = swatch(frame, 34, y + 4, 26, 22, "#ffffff"), text = rowText(n, e) }

				r.swatch.drawColor = rowColor(e)
				r.label = label(r.text, 70)
				frame.coopRows[n] = r
			else
				label("open slot", 70, GREY)
			end

			row(30)
		end

		row(10)

		if session.role == "client" then
			-- The host's rules, read-only here ----------------------------------------------------------------
			local r = COOP.rules
			local lives = "Infinite"

			for _, o in ipairs(menu.LIVES) do
				if o[2] == (r.lives or -1) then
					lives = o[1]
				end
			end

			heading("Host rules")
			label(T("Friendly fire %s   Outlines %s   Lives %s", T(r.ff and "on" or "off"), T(r.outlines and "on" or "off"), T(lives)),
				10, GREY, "pixellari18")
			row(30)
		else
			button("Host settings", 10, W - 20, function()
				menu.open("host")
			end)
			row()
		end

		if session.role == "host" and steam.available then
			button("Invite friends (Steam overlay)", 10, W - 20, steam.openFriendsOverlay)
			row()
			-- For friends who can't see you in Steam (Invisible, hidden game details): they paste it under Play.
			button("Copy invite code", 10, W - 20, function()
				G.love.system.setClipboardText(steam.key(steam.me()))
				COOP.notify("Invite code copied - send it to a friend, they pick Join with copied code", 6)
			end)
			row()
		end

		if session.role == "host" and count() > 1 and not game.worldObject then
			button("Done - pick a save or level", 10, W - 20, menu.close)
			row()
		end

		button("Leave session", 10, W - 20, function()
			session.leave("left")
			menu.open()
		end)
		row()
	else
		-- Host / join ---------------------------------------------------------------------------------------------
		heading("Play")

		if steam.available then
			button("Host game", 10, W - 20, function()
				session.host("steam", { maxPlayers = s.maxPlayers })
				menu.open()
			end)
			row()
			button("Join friend", 10, W - 20, menu.openJoinFriend)
			row()
			button("Join with copied code", 10, W - 20, function()
				if not steam.joinCode(G.love.system.getClipboardText()) then
					COOP.notify("No invite code copied - ask the host for theirs (Copy invite code)", 6)
				end
			end)
			row()
			button("Invite friends (Steam overlay)", 10, W - 20, steam.openFriendsOverlay)
			row()
		else
			paragraph("Steam isn't running, so online play is unavailable. Start Steam and restart the game.", RED)
		end

		if COOP.DEBUG then
			button("Host (local test)", 10, (W - 25) / 2, function()
				session.host("enet", { maxPlayers = s.maxPlayers })
				menu.open()
			end)
			button("Join localhost", 15 + (W - 25) / 2, (W - 25) / 2, function()
				session.join("enet", "127.0.0.1:" .. COOP.net.transport.PORT, "localhost")
				menu.open()
			end)
			row()
		end
	end

	finish()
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
	local at = #mainMenu.menuCreators + 1

	for i, c in ipairs(mainMenu.menuCreators) do
		if c[1] == mainMenu.createSavefileButton then
			at = i + 1
		end
	end

	table.insert(mainMenu.menuCreators, at, { createButton })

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
