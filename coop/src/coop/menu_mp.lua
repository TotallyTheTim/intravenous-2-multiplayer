-- The co-op menu bits outside the lobby (coop/menu_lobby.lua) and Find game (coop/menu_find.lua): menu.open routes
-- to them; the Name and colour screen ("you", the lobby's Edit); the pause menu's Players button and the host-only
-- pause buttons hidden for joiners; the joiner's blocked main-menu buttons. Built with COOP.menuUI (coop/menu.lua).

local menu = COOP.menu
local ui_ = COOP.menuUI
local G = COOP.native and COOP.native.G
local mainMenu = G and G.mainMenu
local session = COOP.net.session
local steam = COOP.net.steam
local T = COOP.T
local rgb, color = ui_.rgb, menu.color
local W = ui_.W
local GOLD, GREY = ui_.COLORS.GOLD, ui_.COLORS.GREY

-- The name randomizer only knows two names.
menu.RANDOM_NAMES = { "Steve", "Sean" }

-- Kept for other mods and harness scripts: Join friend is part of Find game now.
function menu.openJoinFriend()
	return COOP.findUI.open()
end

local function count()
	local c = 0

	for _ in pairs(session.roster) do
		c = c + 1
	end

	return c
end

-- Join requests waiting for the host's answer (session.lua fills session.pending; nothing for joiners).
local function pendingList()
	return session.role == "host" and type(session.pending) == "table" and session.pending or {}
end

-- Kicking takes two clicks (the lobby's X, then Kick?) within KICK_CONFIRM seconds.
menu.KICK_CONFIRM = 4

-- Max-players values the host can pick: every one from lo (players already in, at least 2) to hi when they fit one
-- row of buttons (8), else lo, the steps in between and hi (still at most 8).
menu.MAX_STEPS = { 4, 8, 16, 24, 32, 48 }

function menu.maxChoices(lo, hi)
	lo = math.max(2, lo)

	local list = { lo }

	for _, n in ipairs(hi - lo < 8 and {} or menu.MAX_STEPS) do
		if n > lo and n < hi then
			list[#list + 1] = n
		end
	end

	for n = lo + 1, hi - lo < 8 and hi or lo do
		list[#list + 1] = n
	end

	if hi > lo and list[#list] ~= hi then
		list[#list + 1] = hi
	end

	return list
end

-- Sub-windows (Name and colour, the mods list): closing with X or Esc returns to the lobby.
gui.register("CoopMenuFrame", {
	kill = function(self, ...)
		local back = self.coopBack and menu.frame == self

		self.baseClass.kill(self, ...)

		if back then
			menu.frame = nil
			COOP.log.guard("menu back", menu.open)
		end
	end,
}, "Frame")

-- Your colour as others see it: the saved one, or Auto = your place in the lobby's even hue spread
-- (session.autoColor). myId is 0 while connecting (no slot yet): slot 1's colour until the host assigns one.
local function autoColor()
	local myN = session.role and session.myId()

	return session.autoColor(myN ~= 0 and myN or 1)
end

-- Name and colour: hex box, preview, Random and Auto, then OKLCH sliders. Auto (nothing saved) = the colour
-- of your player slot; the sliders then show that colour.
local fillYou

local function openYou()
	ui_.overlay("Name and colour", W, fillYou, { you = true })

	-- On its own window (no lobby open): the others see "editing" from it (session.myActivity).
	if menu.frame and not menu.frame.coopLobby then
		menu.frame.coopYou = true
	end
end

function fillYou(ui)
	local s = COOP.settings
	local frame = ui.frame
	local label, paragraph, button, row = ui.label, ui.paragraph, ui.button, ui.row

	local steamName = steam.available and steam.myName() or T("Player")

	label("Name", 10)
	local name = gui.create("CoopTextBox", frame)
	name:setPos(_S(120), _S(ui.y))
	name:setSize(W - 230, 30)
	name:setFont("pixellari22")
	name:setMaxText(24)
	name:setGhostText(steamName)
	name:setText(s.name or "")
	name.coopChanged = function(t)
		s.name = t
		menu.identityChanged()
	end

	if ui.boxes then
		ui.boxes.youName = name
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

	local autoHex = autoColor()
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
	hexBox:setPos(_S(120), _S(ui.y))
	hexBox:setSize(110, 30)
	hexBox:setFont("pixellari22")
	hexBox:setMaxText(7)
	hexBox:setGhostText(T("auto"))
	hexBox:setText(s.color or "")

	if ui.boxes then
		ui.boxes.youHex = hexBox
	end
	hexBox.coopChanged = function(t)
		-- Taken once it's a full #rrggbb, or empty (auto); half-typed, the last good colour stays.
		local h6 = t:match("^%s*#?(%x%x%x%x%x%x)%s*$")

		if h6 then
			apply("#" .. h6:lower(), "hex")
		elseif t:match("^%s*$") then
			apply(nil, "hex")
		end
	end
	preview = ui.swatch(238, ui.y, 34, 30, shown)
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

		sl:setPos(_S(120), _S(ui.y + 2))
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

			sl.coopStrip[i] = ui.swatch(120 + x0, ui.y + 26, math.floor(i * w / STRIP) - x0, 5, "#000000")
		end

		sl.coopSilent = true
		sl:setValue(get())
		sl.coopSilent = false
		sl.coopChanged = function(v)
			set(v)
			apply(current(), "slider")
		end
		sliders[#sliders + 1] = sl
		ui.y = ui.y + 38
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
	button("Back", 10, W - 20, function()
		menu.open()
	end)
	row()
end

-- view: nil / "players" (the lobby, also the pause menu's Players window), "you" (Name and colour), "join" (Find
-- game). Anything else, or "join" while in a session, is the lobby.
function menu.open(view)
	if view == "you" then
		return openYou()
	elseif view == "players" and not session.role then
		return menu.close() -- the session ended under the pause menu's Players window
	elseif view == "join" and not session.role then
		return COOP.findUI.open()
	end

	return COOP.lobbyUI.open()
end

-- In a session (any role) the main menu's own buttons that would start a level of this game alone (Continue, Start
-- new game, New game+, Load map, Savefiles, Map editor) are greyed and only say so: a joiner plays what the host
-- loads, and the host starts through the lobby's Play (which calls the same dialogs itself, not these buttons).
-- Per button (the instance's onClick over its class's), set and undone every frame the state differs, so a main menu
-- the game rebuilds meanwhile gets it too and leaving the session gives them back.
menu.JOINER_BLOCKED = { ContinueGameButton = true, OpenCampaignsButton = true, OpenMapLoadButton = true,
	OpenSavefilesButton = true, OpenMapEditorButton = true }
menu.DIM_TEXT = "#5c6569"

local function blockedClick(self, x, y, key)
	if key == gui.mouseKeys.LEFT then
		COOP.notify(T("Leave the session to play solo"), 3)
	end
end

local function setBlocked(b, on)
	b.coopBlocked = on or nil

	-- Dimmed text (game/gui/gui.lua Button.getTextColor reads these). Not setCanClick(false): the game's blocked text
	-- colour is nearly its normal one, main-menu buttons draw no blocked panel, and it would stop the hover tip.
	if on then
		local dim = rgb(menu.DIM_TEXT)

		b.onClick = blockedClick
		b.textColor, b.hoverTextColor = dim, dim
		b:setHoverText({ { font = "pixellari22", text = T("Leave the session to play solo") } })
	else
		b.onClick, b.textColor, b.hoverTextColor = nil, nil, nil
		b:setHoverText(nil)
	end

	if b.killDescBox then
		b:killDescBox() -- a tip already showing would keep the old text
	end
end

-- The Multiplayer button's second line while in a session: "In lobby - Gunfight 2/8" (where the host is, the mode,
-- players/slots); nil outside one.
local function sessionLine()
	if not session.role then
		return nil
	end

	local where = "In lobby"

	if session.state == "reconnecting" then
		where = "Reconnecting"
	elseif session.state == "handover" then
		where = "Changing host"
	elseif session.role == "client" and session.state ~= "ready" then
		where = "Joining"
	elseif session.statusOf(1) == "level" or session.statusOf(1) == "loading" then
		where = "In match"
	end

	local s = session.lobbySummary()

	return T("%s - %s %d/%d", T(where), T(s.modeLabel), s.n, s.max)
end

menu.SUB_EXTRA = 16 -- units the Multiplayer button grows by for its second line

local function setSubtitle(b, el, sub)
	local had = b.coopSub ~= nil

	b.coopSub = sub

	if sub then
		local l = b.coopSubLabel

		if not (l and l:isValid()) then
			l = gui.create("Label", b)
			l:setFont("pixellari16")
			l:setCanClick(false)
			l:setCanHover(false)
			l:setTextColor(rgb(GOLD))
			b.coopSubLabel = l
		end

		l:setText(sub)
	elseif b.coopSubLabel then
		b.coopSubLabel:kill()
		b.coopSubLabel = nil
	end

	-- Taller with the line, back to the game's size without; the buttons below move down (positionButtons).
	if had ~= (sub ~= nil) then
		b:setSize(mainMenu.buttonWidth, mainMenu.buttonHeight + (sub and menu.SUB_EXTRA or 0))
		el[1]:setSize(mainMenu.buttonWidth, mainMenu.buttonHeight + (sub and menu.SUB_EXTRA or 0)) -- its slot (coop/menu.lua)
		el.coopBase = el.coopBase or el[2] or 0
		el[2] = el.coopBase + (sub and menu.SUB_EXTRA or 0)

		-- positionButtons stacks every menuElements entry at x=100, and the game's Wishlist banner (IV2SteamStore,
		-- bottom right) is one of them (added after the first layout, for gamepad navigation): keep everything
		-- that isn't a button where the game put it. The version label under the buttons moves with them.
		local keep = {}

		for _, e in ipairs(mainMenu.menuElements) do
			local x = e[1]

			if type(x) == "table" and x.class == "IV2SteamStore" and x.getPos then
				keep[#keep + 1] = { x, x:getPos() }
			end
		end

		COOP.log.guard("main menu layout", mainMenu.positionButtons, mainMenu)

		for _, k in ipairs(keep) do
			k[1]:setPos(k[2], k[3])
		end

		local dy = _S(sub and menu.SUB_EXTRA or -menu.SUB_EXTRA)

		for _, ch in ipairs(mainMenu.buttonFrame and mainMenu.buttonFrame.children or {}) do
			if ch.class == "Label" and ch.getPos then
				local lx, ly = ch:getPos()

				ch:setPos(lx, ly + dy)
			end
		end
	end

	b:updateTextPosition() -- places the title and the subtitle (coop/menu.lua CoopMultiplayerButton)
end

table.insert(COOP.frameFns, function()
	if not (mainMenu and mainMenu.active and mainMenu.menuElements) then
		return
	end

	local want = session.role ~= nil
	local sub = sessionLine()

	for _, el in ipairs(mainMenu.menuElements) do
		local b = el[1]

		if type(b) == "table" and menu.JOINER_BLOCKED[b.class] and (b.coopBlocked or false) ~= want and b.isValid and b:isValid() then
			COOP.log.guard("main menu block", setBlocked, b, want)
		elseif type(b) == "table" and b.class == "CoopMultiplayerSlot" and b.isValid and b:isValid() then
			if b.coopSplit ~= not want then
				COOP.log.guard("main menu split", menu.setSplit, b, not want)
			end

			if b.coopMP.coopSub ~= sub then
				COOP.log.guard("main menu subtitle", setSubtitle, b.coopMP, el, sub)
			end
		end
	end
end)

-- Pause menu (the bar of icon buttons at the bottom). Joiners lose what only the host's game can do: reset to
-- last save, restart, load and save would leave the session's world or never reach the disk. R still says
-- "Only the host can restart" (coop/net/sync_world.lua). The host gets a Players button: kicks and join requests.
menu.HOST_ONLY_PAUSE = { "createResetToLastSaveButton", "createRestartLevelButton", "createIngameSavesMenuButton",
	"createIngameSaveGameButton" }

-- The pause bar's buttons are icons and none fits, so this one shows the head count ("2/4"), gold while someone
-- waits to be let in.
local function playersBadge()
	return string.format("%d/%d", count(), session.maxPlayers), #pendingList() > 0 and GOLD or "#ffffff"
end

gui.register("CoopIngamePlayersButton", {
	onClick = function(self, x, y, key)
		if key == gui.mouseKeys.LEFT then
			COOP.log.guard("players window", menu.open, "players")
		end
	end,
	-- The pause bar's frame without an icon on it (IconButtonFadeIn would draw a missing sprite).
	updateSprites = function(self)
		self.frameSprite = self:allocateSprite(self.frameSprite, self:isMouseOver() and "ingame_button_frame_hover" or "ingame_button_frame",
			0, 0, 0, self.rawW, self.rawH, 0, 0, -0.5)
	end,
	think = function(self, ...)
		self.baseClass.think(self, ...)

		local text, hex = playersBadge()
		local l = self.coopLabel

		if l and (text ~= self.coopText or hex ~= self.coopHex) then
			self.coopText, self.coopHex = text, hex
			l:setText(text)
			l:setTextColor(rgb(hex))

			local w, h = l:getTextDimensions()

			l:setPos(math.floor((self.w - w) / 2), math.floor((self.h - h) / 2))
		end
	end,
}, "IngameMenuButton")

if mainMenu and mainMenu.ingameMenuCreators then
	local creators = mainMenu.ingameMenuCreators
	local hostOnly = {}

	for _, name in ipairs(menu.HOST_ONLY_PAUSE) do
		if mainMenu[name] then
			hostOnly[mainMenu[name]] = true
		end
	end

	for i, fn in ipairs(creators) do
		if hostOnly[fn] then
			creators[i] = function(...)
				if session.role == "client" then
					return nil
				end

				return fn(...)
			end
		end
	end

	-- The game builds the bar without a guard: a failure here must not take the pause menu with it.
	local function createPlayersButton(self, parent)
		if not session.role then
			return nil
		end

		local ok, b = pcall(function()
			local b = gui.create("CoopIngamePlayersButton", parent)

			b:setSize(self.ingameButtons.w, self.ingameButtons.h)
			b:setHoverText({ { font = "pixellari22", text = T(session.role == "host" and "Players and join requests" or "Players") } })

			local l = gui.create("Label", b)

			l:setFont("pixellari22")
			l:setCanClick(false)
			l:setCanHover(false)
			b.coopLabel = l

			return b
		end)

		if not ok then
			COOP.log.error("pause menu Players button: " .. tostring(b))
		end

		return ok and b or nil
	end

	-- A hot reload (test builds) runs this file again: drop the button an earlier run of this file put in.
	local dbg = COOP.native and COOP.native.G and COOP.native.G.debug
	local here = dbg and dbg.getinfo(1, "S").source

	for i = #creators, 1, -1 do
		if here and type(creators[i]) == "function" and dbg.getinfo(creators[i], "S").source == here then
			table.remove(creators, i)
		end
	end

	-- Next to Quit, the last button.
	local at = #creators + 1

	for i, fn in ipairs(creators) do
		if fn == mainMenu.createIngameQuitToMainMenuButton then
			at = i
		end
	end

	table.insert(creators, at, createPlayersButton)
else
	COOP.log.error("pause menu not found; no Players button")
end
