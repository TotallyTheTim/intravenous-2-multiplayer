-- A joiner's session ending (design 5a screen 7), two small windows:
--   "Multiplayer": the host left or the connection is gone for good. The last match, Host for friends with the
--     same settings (session.hostWithSettings with the ended lobby), Find game, Close.
--   "Reconnecting": the connection dropped and session.lua retries (state "reconnecting" until
--     session.reconnectUntil); the host holds the slot meanwhile. Countdown and Cancel (session.cancelReconnect).
-- The data is session.lua's (session.lastEnd = { reason, hostName, lobby, at }). Every newer call is optional:
-- without them nothing here shows. The lobby window (coop/menu_lobby.lua build) routes to these views; in the main
-- menu without the lobby open they open by themselves. In a level a toast says it instead (a window there would
-- take the mouse mid-fight).

local endedUI = {}
COOP.endedUI = endedUI

local menu, menuUI = COOP.menu, COOP.menuUI
local session = COOP.net.session
local T = COOP.T
local C = menuUI.COLORS
local G = COOP.native and COOP.native.G

endedUI.WIDTH = 500

local function inLevel()
	return game.worldObject ~= nil
end

local function hostName()
	local e = session.lastEnd
	local r = session.roster and session.roster[1]

	return tostring(type(e) == "table" and e.hostName or r and r.name or session.joinLabel or T("the host"))
end

local function call(name, ...)
	local fn = session[name]

	if type(fn) == "function" then
		local ok, a = pcall(fn, ...)

		return ok and a
	end
end

-- An ended session this machine hasn't dealt with yet (Close, Host, Find game deal with it).
function endedUI.wants()
	local e = session.lastEnd

	return type(e) == "table" and e ~= endedUI.dismissed and not session.role
end

local function dismiss()
	endedUI.dismissed = session.lastEnd
end

local function mmss(s)
	s = math.max(0, math.floor(s))

	return string.format("%d:%02d", math.floor(s / 60), s % 60)
end

local function reconnectText()
	local left = (tonumber(session.reconnectUntil) or love.timer.getTime()) - love.timer.getTime()

	return T("Connection to %s lost - retrying... %s", hostName(), mmss(left))
end

-- Make host: everyone (the old host too) follows the new one; role stays "client" between attempts.
local function handoverText()
	return T("Changing host to %s...", tostring(session.handoverTo or session.joinLabel or T("the host")))
end

gui.register("CoopEndedFrame", {
	-- The countdown in place; when the retry is over: back to the lobby (or the level), or the "ended" window.
	think = function(self, ...)
		local base = self.baseClass.think
		local r = base and base(self, ...)

		if menu.frame ~= self or not self.coopReconnect then
			return r
		end

		if session.state == "handover" and self.coopHandover then
			local text = handoverText()

			if text ~= self.coopText then
				self.coopText = text
				self.coopReconnect:setText(text)
			end
		elseif session.state == "reconnecting" and not self.coopHandover then
			local text = reconnectText()

			if text ~= self.coopText then
				self.coopText = text
				self.coopReconnect:setText(text)
			end
		elseif session.role then
			if inLevel() then
				menu.close()
			else
				COOP.log.guard("reconnected", COOP.lobbyUI.open)
			end
		elseif endedUI.wants() then
			COOP.log.guard("ended", endedUI.endedView)
		else
			menu.close()
		end

		return r
	end,
}, "Frame")

function endedUI.reconnectView()
	local ui = menuUI.panel("Reconnecting", { width = endedUI.WIDTH, class = "CoopEndedFrame" })

	ui.frame.coopReconnect = ui.label(reconnectText(), 10, C.GOLD, "pixellari18")
	ui.row(30)
	ui.paragraph("Your slot is held for 60 seconds. If the host is still there you go straight back to the level.", C.GREY)

	local b = ui.button("Cancel", 10, ui.W - 20, function()
		call("cancelReconnect")
		dismiss()
		menu.close()
	end)

	b.coopId = "reconnectCancel"
	COOP.lobbyUI.paintRed(b)
	ui.row(40)
	ui.finish()
end

function endedUI.handoverView()
	local ui = menuUI.panel("Multiplayer", { width = endedUI.WIDTH, class = "CoopEndedFrame" })

	ui.frame.coopReconnect, ui.frame.coopHandover = ui.label(handoverText(), 10, C.GOLD, "pixellari18"), true
	ui.row(30)
	ui.paragraph("Everyone follows the new host, the lobby settings come along. If it doesn't work out, you're back in a lobby of your own.", C.GREY)
	ui.button("Leave session", 10, ui.W - 20, function()
		session.leave("left")
		dismiss()
		menu.close()
	end).coopId = "handoverLeave"
	ui.row(40)
	ui.finish()
end

function endedUI.endedView()
	local e = type(session.lastEnd) == "table" and session.lastEnd or {}
	local ui = menuUI.panel("Multiplayer", { width = endedUI.WIDTH, class = "CoopEndedFrame" })
	local st = COOP.net.steam

	if e.reason == "host_left" then
		ui.paragraph(T("%s left - the session ended.", hostName()), C.RED)
	elseif e.reason == "lost" then
		ui.paragraph(T("Lost the connection to %s - the session ended.", hostName()), C.RED)
	else
		ui.paragraph("The session ended.", C.RED)
	end

	local last = COOP.lobbyUI.lastText(type(e.lobby) == "table" and e.lobby or {})

	if last then
		ui.paragraph(last, C.GREY)
	end

	ui.row(4)

	-- The same mode, map and rules, friends only (session.hostWithSettings).
	if session.hostWithSettings and st and st.available then
		ui.button("Host for friends with the same settings", 10, ui.W - 20, function()
			dismiss()
			call("hostWithSettings", type(e.lobby) == "table" and e.lobby or {})
			COOP.lobbyUI.open()
		end).coopId = "endedHost"
		ui.row(40)
	end

	if COOP.findUI and COOP.findUI.open then
		ui.button("Find game", 10, ui.W - 20, function()
			dismiss()
			COOP.findUI.open()
		end).coopId = "endedFind"
		ui.row(40)
	end

	ui.button("Close", 10, ui.W - 20, function()
		dismiss()
		menu.close()
	end).coopId = "endedClose"
	ui.row(40)
	ui.finish()
end

-- In the main menu with no window up: open the right one. Once per retry / per ended session: closing it sticks.
table.insert(COOP.frameFns, function()
	local reconnecting = session.state == "reconnecting"

	if not reconnecting then
		endedUI.retryShown = nil
	end

	if inLevel() then
		if reconnecting and not endedUI.retryToast then
			endedUI.retryToast = true
			COOP.notify(T("Connection to %s lost - retrying for 60 s", hostName()), 6)
		elseif not reconnecting then
			endedUI.retryToast = nil
		end

		return
	end

	local mm = G and G.mainMenu

	if not (mm and mm.active) or (G.loadingScreen and G.loadingScreen.active) or menu.isOpen() then
		return
	end

	if reconnecting and not endedUI.retryShown then
		endedUI.retryShown = true
		COOP.log.guard("reconnect window", endedUI.reconnectView)
	elseif not reconnecting and endedUI.wants() and endedUI.shown ~= session.lastEnd then
		endedUI.shown = session.lastEnd
		COOP.log.guard("ended window", endedUI.endedView)
	end
end)

-- At menu.SCALE (coop/menu.lua), like the lobby.
for _, k in ipairs({ "reconnectView", "handoverView", "endedView" }) do
	endedUI[k] = COOP.menu.scaledFn(endedUI[k])
end

COOP.menu.scaleThink("CoopEndedFrame")
