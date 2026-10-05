-- "Multiplayer" main-menu button and dialog. Steam invite comes with the Steam transport; until then the
-- dialog offers local-test hosting/joining over localhost.

local menu = {}
COOP.menu = menu

local G = COOP.native and COOP.native.G
local mainMenu = G and G.mainMenu
local session = COOP.net.session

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
	frame:setTitle(title)
	frame:addDepth(1000)

	local y = _S(35)

	for _, a in ipairs(actions) do
		local b = gui.create("CoopActionButton", frame)

		b:setPos(_S(5), y)
		b:setSize(frame.rawW - 10, 30)
		b:setFont("pixellari22")
		b:setText(a[1])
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
		actions[#actions + 1] = { "Join " .. f.name, function()
			session.join("steam", f.key, f.name)
			menu.close()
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

	s.name = s.name and s.name:sub(1, 24) or ""
	s.color = s.color and s.color:match("^#%x%x%x%x%x%x$") or nil
	s.maxPlayers = math.max(2, math.min(4, tonumber(s.maxPlayers) or 4))
	COOP.settings = s
end

function menu.saveSettings()
	local s = COOP.settings
	local text = string.format("name=%s\ncolor=%s\nmaxPlayers=%d\n", (s.name or ""):gsub("[\r\n=]", ""), s.color or "", s.maxPlayers)

	COOP.log.guard("save settings", G.love.filesystem.write, menu.SETTINGS_FILE, text)
end

COOP.settings = { name = "", maxPlayers = 4 }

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

-- The panel rebuilds itself when its layout changes (someone joins or leaves, hosting starts, the status
-- line). Names and colours are updated in place: a rebuild would take the text box you're typing in away.
local function sessionKey()
	local parts = { tostring(session.role), tostring(session.state), tostring(session.maxPlayers), tostring(COOP.banner) }

	for n = 1, 4 do
		parts[#parts + 1] = session.roster[n] and "+" or "-"
	end

	return table.concat(parts, "|")
end

local function rowText(n, e)
	return e.name .. (n == 1 and "  (host)" or "") .. (n == session.myId() and "  (you)" or "")
end

local function rowColor(e)
	return rgb(type(e.color) == "string" and e.color:match("^#%x%x%x%x%x%x$") or "#ffffff")
end

gui.register("CoopMenuFrame", {
	think = function(self, ...)
		local base = self.baseClass.think
		local r = base and base(self, ...)

		if menu.frame == self and self.coopKey and self.coopKey ~= sessionKey() then
			COOP.log.guard("menu refresh", menu.open)
		elseif menu.frame == self then
			for n, r in pairs(self.coopRows or {}) do
				local e = session.roster[n]

				if e and r.text ~= rowText(n, e) then
					r.text = rowText(n, e)
					r.label:setText(r.text)
				end

				if e then
					r.swatch.drawColor = rowColor(e)
				end
			end
		end

		return r
	end,
}, "Frame")

local W = 440 -- panel width (unscaled)

function menu.open()
	menu.close()

	local s = COOP.settings
	local frame = gui.create("CoopMenuFrame")

	frame:setAnimated(false)
	frame:setAlphaTarget(1)
	frame:setFont("pixellari24")
	frame:setTitle("Multiplayer")
	frame:addDepth(1000)

	local y = 35

	local function label(text, x, w, color)
		local l = gui.create("Label", frame)

		l:setFont("pixellari22")
		l:setText(text)
		l:setPos(_S(x), _S(y + 4))

		if color then
			l:setTextColor(color)
		end

		return l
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

	local function button(text, x, w, fn, hex)
		local b = gui.create("CoopActionButton", frame)

		b:setPos(_S(x), _S(y))
		b:setSize(w, 30)
		b:setFont("pixellari22")
		b:setText(text)
		b.coopAction = fn

		if hex then
			swatch(b, 4, 4, w - 8, 22, hex)
		end

		return b
	end

	local function row(h)
		y = y + (h or 35)
	end

	-- You: name and colour --------------------------------------------------------------------------------
	local steamName = steam.available and steam.myName() or "Player"

	label("Name", 10)
	local name = gui.create("CoopTextBox", frame)
	name:setPos(_S(110), _S(y))
	name:setSize(W - 120, 30)
	name:setFont("pixellari22")
	name:setMaxText(24)
	name:setGhostText(steamName)
	name:setText(s.name or "")
	name.coopChanged = function(text)
		s.name = text
		menu.saveSettings()
		session.updateIdentity()
	end
	row()

	label("Colour", 10)

	-- Empty = automatic: the colour of whatever player slot you get (cyan, orange, green, pink).
	local AUTO = { r = 0, g = 0, b = 0, a = 0 }
	local preview = swatch(frame, W - 45, y, 35, 30, s.color or "#000000")

	if not s.color then
		preview.drawColor = AUTO
	end

	local hexBox = gui.create("CoopTextBox", frame)
	hexBox:setPos(_S(110), _S(y))
	hexBox:setSize(W - 165, 30)
	hexBox:setFont("pixellari22")
	hexBox:setMaxText(7)
	hexBox:setGhostText("auto (#rrggbb)")
	hexBox:setText(s.color or "")
	hexBox.coopChanged = function(text)
		-- Saved once it's a full #rrggbb or empty; half-typed, the last good colour stays.
		local hex = text:match("^%s*#?(%x%x%x%x%x%x)%s*$")

		if hex then
			s.color = "#" .. hex:lower()
			preview.drawColor = rgb(s.color)
			menu.saveSettings()
			session.updateIdentity()
		elseif text:match("^%s*$") then
			s.color = nil
			preview.drawColor = AUTO
			menu.saveSettings()
			session.updateIdentity()
		end
	end
	row(45)

	if session.role then
		-- Lobby: who's here ----------------------------------------------------------------------------------
		local count = 0

		for _ in pairs(session.roster) do
			count = count + 1
		end

		-- What the banner would say (it's hidden while the panel is open: it covered it).
		if COOP.banner then
			label((COOP.banner:gsub("^Connected %- w", "W")), 10, nil, rgb("#ffd34d"))
			row()
		end

		label(string.format("%s - %d/%d players", session.role == "host" and "Hosting" or "Joined", count, session.maxPlayers), 10)
		row()

		frame.coopRows = {}

		for n = 1, 4 do
			local e = session.roster[n]

			if e then
				local r = { swatch = swatch(frame, 10, y + 4, 30, 22, "#ffffff"), text = rowText(n, e) }

				r.swatch.drawColor = rowColor(e)
				r.label = label(r.text, 50)
				frame.coopRows[n] = r
				row()
			end
		end

		row(10)

		if steam.available and session.role == "host" then
			button("Invite friends (Steam overlay)", 10, W - 20, steam.openFriendsOverlay)
			row()
		end

		button("Leave session", 10, W - 20, function()
			session.leave("left")
			menu.open()
		end)
		row()
	else
		-- Host / join -------------------------------------------------------------------------------------------
		label("Max players", 10)

		for n = 2, 4 do
			button(n == s.maxPlayers and ("> " .. n .. " <") or tostring(n), 170 + (n - 2) * 85, 80, function()
				s.maxPlayers = n
				menu.saveSettings()
				menu.open()
			end)
		end

		row(45)

		if steam.available then
			button("Host game", 10, W - 20, function()
				session.host("steam", { maxPlayers = s.maxPlayers })
				COOP.notify("Hosting - load a level; friends join from Multiplayer > Join friend", 6)
				menu.open()
			end)
			row()
			button("Join friend", 10, W - 20, menu.openJoinFriend)
			row()
			button("Invite friends (Steam overlay)", 10, W - 20, steam.openFriendsOverlay)
			row()
		else
			label("Steam networking unavailable", 10)
			row()
		end

		if COOP.DEBUG then
			button("Host (local test)", 10, (W - 25) / 2, function()
				session.host("enet", { maxPlayers = s.maxPlayers })
				menu.open()
			end)
			button("Join localhost", 15 + (W - 25) / 2, (W - 25) / 2, function()
				session.join("enet", "127.0.0.1:" .. COOP.net.transport.PORT)
				menu.open()
			end)
			row()
		end
	end

	frame:setSize(W, y + 5)
	frame:center()
	frameController:push(frame)
	frame.coopKey = sessionKey()
	menu.frame = frame
end

local function createButton(self, cfg, parent)
	local b = gui.create("CoopMultiplayerButton", parent)

	b:setSize(self.buttonWidth, self.buttonHeight)
	b:setFont("pixellari22")
	b:setText("Multiplayer")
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
