-- Join requests (COOP.requestUI): a small window on top of whatever the host looks at, listing session.pending
-- with Accept / Deny per player, Auto-accept friends and Accept all. It opens by itself when a new request comes
-- in, closes by itself when none are left, and COOP.requestUI.open() opens it by hand.
--
-- Not on the game's window stack: frameController.push hides the window below it, and a window killed while not on
-- top pops whatever is on top (gui.lua: a pushed frame pops on kill), which would take this one with it whenever
-- the lobby below rebuilds. So it is a free frame drawn above the others (depth), next to the lobby, the Find game
-- window or the pause menu, and it never touches menu.frame.
--
-- In a level the game holds the mouse and a window would freeze the player mid-fight: there it only shows while the
-- pause menu or another window is up (the mouse is free then). Otherwise a request gives a toast ("open the pause
-- menu to answer") and the window opens as soon as the pause menu does.
--
-- Wired (0.5.68): loaded after coop/menu; menu_mp.lua's old onPending toast is gone (this file toasts when the
-- window can't show). Russian is in i18n.lua.

local requestUI = {
	WIDTH = 460,
	DEPTH = 5000, -- above the co-op windows (menuUI.panel uses 1000)
	TOAST_SECONDS = 8,
}
COOP.requestUI = requestUI

local T = COOP.T
local G = COOP.native and COOP.native.G
local session = COOP.net.session

-- How each request came in (session.lua's verified via), as the host reads it.
requestUI.VIA = {
	friend = "Steam friend",
	code = "Invite code",
	browser = "Public games",
	direct = "Direct connection",
	unknown = "Not a Steam friend",
}

local function pendingList()
	return session.role == "host" and type(session.pending) == "table" and session.pending or {}
end

local function mmss(s)
	s = math.max(0, math.floor(s))

	return string.format("%d:%02d", math.floor(s / 60), s % 60)
end

local function rowsKey()
	local parts = {}

	for _, p in ipairs(pendingList()) do
		parts[#parts + 1] = tostring(p.key) .. "/" .. tostring(p.name) .. "/" .. tostring(p.via)
	end

	return table.concat(parts, "|")
end

-- "Steam friend - 1:52 left"
function requestUI.subText(p, now)
	local left = (session.APPROVAL_WAIT or 120) - (now - (tonumber(p.since) or now))

	return T(requestUI.VIA[p.via] or "Steam") .. " - " .. T("%s left", mmss(left))
end

-- The mouse is free and clicks reach a window: the main menu (not loading), or in a level only with the pause menu
-- or another window up.
function requestUI.canShow()
	local ls = G and G.loadingScreen

	if ls and ls.active then
		return false
	end

	if not game.worldObject then
		return true
	end

	local mainMenu = G and G.mainMenu

	return mainMenu ~= nil and mainMenu.ingameMenuCreated == true
		or frameController ~= nil and frameController.allFrames ~= nil and #frameController.allFrames > 0
end

local function autoText()
	return T("Auto-accept friends: %s", T((COOP.settings or {}).autoFriends ~= false and "on" or "off"))
end

function requestUI.acceptAll()
	local keys = {}

	for _, p in ipairs(pendingList()) do
		keys[#keys + 1] = p.key
	end

	for _, k in ipairs(keys) do
		if session.approve then
			session.approve(k)
		end
	end
end

-- Turning it on also lets in the friends already waiting: that is what the host just said yes to.
function requestUI.toggleAutoFriends()
	local s = COOP.settings

	if not s then
		return
	end

	s.autoFriends = s.autoFriends == false

	if COOP.menu and COOP.menu.saveSettings then
		COOP.menu.saveSettings()
	end

	if s.autoFriends then
		local keys = {}

		for _, p in ipairs(pendingList()) do
			if p.via == "friend" then
				keys[#keys + 1] = p.key
			end
		end

		for _, k in ipairs(keys) do
			if session.approve then
				session.approve(k)
			end
		end
	end
end

gui.register("CoopRequestFrame", {
	-- The time left on each row, in place.
	think = function(self, ...)
		local base = self.baseClass.think
		local r = base and base(self, ...)

		if requestUI.frame == self then
			local now = love.timer.getTime()

			for _, row in ipairs(self.coopRows or {}) do
				local text = requestUI.subText(row.p, now)

				if text ~= row.text then
					row.text = text
					row.sub:setText(text)
				end
			end
		end

		return r
	end,
	-- Closed by the player (X): stays closed until a new request comes in or open() is called.
	kill = function(self, ...)
		local dismissed = requestUI.frame == self and not self.coopReplaced

		self.baseClass.kill(self, ...)

		if dismissed then
			requestUI.frame, requestUI.want = nil, false
		end
	end,
}, "Frame")

local function close()
	local f = requestUI.frame

	requestUI.frame = nil

	if f and f:isValid() then
		f.coopReplaced = true
		f:kill()
	end
end

-- Built with the co-op panel helpers. menuUI.panel takes over menu.frame's slot (menu.detach): hand it an empty
-- slot and put the co-op window back, so the lobby below stays the co-op window.
local function build()
	local menu, menuUI = COOP.menu, COOP.menuUI
	local C = menuUI.COLORS
	local W = requestUI.WIDTH
	local keep = menu.frame

	menu.frame = nil

	local ok, ui = pcall(menuUI.panel, "Join requests", { width = W, class = "CoopRequestFrame" })

	menu.frame = keep

	if not ok then
		error(ui, 0)
	end

	local frame = ui.frame
	local now = love.timer.getTime()

	frame:addDepth(requestUI.DEPTH)
	frame.coopRows = {}

	for _, p in ipairs(pendingList()) do
		local y = ui.y
		local key = p.key
		local name = session.cleanName(tostring(p.name or ""), 48)

		ui.swatch(10, y + 9, 14, 14, C.GREY) -- no colour before a slot is picked
		ui.label(name ~= "" and name or T("A player"), 32)
		ui.y = y + 24

		local row = { p = p, sub = ui.label("", 32, C.GREY, "pixellari18") }

		row.text = requestUI.subText(p, now)
		row.sub:setText(row.text)
		frame.coopRows[#frame.coopRows + 1] = row
		ui.y = y + 8
		ui.button("Accept", W - 190, 88, function()
			if session.approve then
				session.approve(key)
			end
		end).coopId = "reqAccept"
		ui.button("Deny", W - 98, 88, function()
			if session.deny then
				session.deny(key)
			end
		end).coopId = "reqDeny"
		ui.y = y + 50
	end

	ui.divider()

	local half = (W - 25) / 2
	local autoBtn

	autoBtn = ui.button(autoText(), 10, half, function()
		requestUI.toggleAutoFriends()
		autoBtn:setText(autoText())
	end)
	autoBtn.coopId = "reqAuto"
	ui.button("Accept all", 15 + half, half, requestUI.acceptAll).coopId = "reqAll"
	ui.row()

	frame:setSize(W, ui.y + 5)
	frame:center()
	frame:show()
	frame.coopKey = rowsKey()

	-- A rebuild shows at full opacity (setAlphaTarget fades a new window in from nothing: a blink per change).
	if requestUI.isOpen() then
		frame.alpha = frame.alphaTarget or 1
	end

	close() -- the old one, after the new one is up: no blank frame in between
	requestUI.frame = frame
end

function requestUI.isOpen()
	local f = requestUI.frame

	return f ~= nil and f:isValid()
end

-- Every frame: open, rebuild (the set of requests changed) or close.
function requestUI.update()
	if #pendingList() == 0 then
		requestUI.want = false
		close()
	elseif not requestUI.want or not requestUI.canShow() then
		close() -- keeps `want`: back when it can show again (the pause menu opens)
	elseif not requestUI.isOpen() or requestUI.frame.coopKey ~= rowsKey() then
		build()
	end
end

-- A new request (session.onPending).
function requestUI.onNew(p)
	requestUI.want = true

	if not requestUI.canShow() then
		local name = session.cleanName(tostring(p and p.name or ""), 48)

		COOP.notify(T("%s wants to join - open the pause menu to answer", name ~= "" and name or T("A player")), requestUI.TOAST_SECONDS)
	end
end

-- By hand (a lobby or pause menu button). Public.
function requestUI.open()
	if #pendingList() == 0 then
		COOP.notify("No one is waiting to join", 3)

		return
	end

	requestUI.want = true

	if not requestUI.canShow() then
		COOP.notify("Open the pause menu to answer join requests", 4)
	end
end

function requestUI.close()
	requestUI.want = false
	close()
end

table.insert(COOP.frameFns, function()
	COOP.log.guard("join requests", requestUI.update)
end)

-- Calls through COOP.requestUI: always the newest file's. (A hot reload empties the hook lists before modules
-- run again, so no "once" flag: one kept the hook from coming back.)
if session.onPending then
	session.onPending(function(p)
		if COOP.requestUI then
			COOP.requestUI.onNew(p)
		end
	end)
end

-- At menu.SCALE (coop/menu.lua), like the lobby.
build = COOP.menu.scaledFn(build)
COOP.menu.scaleThink("CoopRequestFrame")
