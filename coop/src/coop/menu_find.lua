-- Find game (COOP.findUI.open): one window instead of Join game / Join friend / Public games. An invite code box
-- at the top, Steam friends in Intravenous 2 as cards (Join if they host, Invite if we do), the public list below.
-- And the joiner's waiting window (COOP.findUI.openWaiting): "Joining <name>", the approval countdown, what is
-- being joined (mode, map, players, rules from session.joinInfo) and Cancel. Both are co-op windows (menu.frame,
-- built with COOP.menuUI), so they replace each other and the lobby without flicker.
--
-- Wired (0.5.68): menu.open("join") and menu.openJoinFriend route here; the lobby's waiting
-- view and a session.onState hook (bottom of this file: Steam "Join Game", +coop_join) open the waiting window;
-- session.leave("cancelled") is quiet like "left". Russian is in i18n.lua.

local findUI = {
	WIDTH = 640, -- Find game (unscaled units, like menuUI.W)
	WAIT_WIDTH = 460, -- waiting window
	REFRESH_EVERY = 15, -- s between public list searches while the window is open
	FRIENDS_EVERY = 5, -- s between friend list checks
	CARD_COLS = 3,
	CARD_ROWS = 2, -- friend card rows shown at once; more scroll
	CARD_H = 92,
	CARD_GAP = 8,
	GAME_ROWS = 6, -- public games shown at once; more scroll
}
COOP.findUI = findUI

local T = COOP.T
local G = COOP.native and COOP.native.G
local session = COOP.net.session
local steam = COOP.net.steam

-- Looked up at call time: a hot reload of menu.lua or lobby.lua makes new tables.
local function lobbyNet()
	return COOP.net.lobby
end

local function colors()
	return COOP.menuUI.COLORS
end

local function mmss(s)
	s = math.max(0, math.floor(s))

	return string.format("%d:%02d", math.floor(s / 60), s % 60)
end

local function count()
	local c = 0

	for _ in pairs(session.roster or {}) do
		c = c + 1
	end

	return c
end

-- Other players' text (names, mode and map labels from listings): capped in bytes on a UTF-8 boundary.
local function clip(s, maxBytes)
	return session.cleanName(tostring(s or ""), maxBytes)
end

local function steamOk()
	return steam ~= nil and steam.available == true
end

local function myKey()
	local ok, k = pcall(function()
		return steam.key(steam.me())
	end)

	return ok and k or nil
end

-- Leave this window for the lobby: the new lobby (another file) if it exists, else the Multiplayer window. A
-- lobby that isn't a co-op window (menu.frame) leaves ours up: close it then.
local function toLobby(fn)
	local menu = COOP.menu
	local was = menu.frame

	if fn then
		fn()
	elseif COOP.lobbyUI and COOP.lobbyUI.open then
		COOP.lobbyUI.open()
	elseif menu.open then
		menu.open()
	end

	if was and menu.frame == was then
		menu.close()
	end
end

-- Both windows: closing with X or Esc runs frame.coopBack (Back / Cancel). menu.detach clears coopBack on a
-- window that is only being replaced. coopThink runs while the window is the co-op window.
gui.register("CoopFindFrame", {
	think = function(self, ...)
		local base = self.baseClass.think
		local r = base and base(self, ...)

		if self.coopThink and COOP.menu.frame == self then
			COOP.log.guard("find game think", self.coopThink, self)
		end

		return r
	end,
	kill = function(self, ...)
		local back = COOP.menu.frame == self and self.coopBack

		self.baseClass.kill(self, ...)

		if back then
			COOP.menu.frame = nil
			COOP.log.guard("find game back", back)
		end
	end,
}, "Frame")

function findUI.isOpen()
	local f = findUI.frame

	return f ~= nil and f:isValid() and COOP.menu.frame == f and f.coopFind == true
end

local render

local function setStatus(text, hex)
	findUI.status = text and { text = text, hex = hex or colors().GOLD } or nil
end

-- Joining ----------------------------------------------------------------------------------------------------

-- Start the join and show the waiting window. info: what the listing or the friend's presence said about the
-- game (session.join clears joinInfo, so it goes in after).
local function startJoin(kind, target, label, secret, via, info)
	findUI.confirm = nil
	setStatus(nil)
	session.join(kind, target, label, secret, via)

	if session.role ~= "client" then
		setStatus(T("Can't join: %s", T(kind == "steam" and "Steam unavailable" or "error")), colors().RED)

		if findUI.isOpen() then
			render()
		end

		return
	end

	if type(info) == "table" then
		if session.setJoinInfo then
			session.setJoinInfo(info)
		else
			session.joinInfo = info
		end
	end

	findUI.openWaiting()
end

-- Joining leaves the session we're in. Hosting alone (the lobby every Multiplayer visit makes) or still connecting
-- somewhere: just leave. Others in our lobby, or in someone else's game: ask first, in the window.
local function leaveThen(label, start)
	local others = session.role == "host" and count() - 1 or 0
	local inGame = session.role == "client" and session.state == "ready"

	if others > 0 or inGame then
		findUI.confirm = {
			text = others > 0 and T("Leave your lobby (%d players) and join %s?", count(), label) or T("Leave this game and join %s?", label),
			go = function()
				findUI.confirm = nil
				session.leave("left")
				start()
			end,
		}
		render()

		return
	end

	if session.role then
		session.leave("left")
	end

	start()
end

local function hostName(key)
	local ok, name = pcall(function()
		return steam.friendName(steam.id(key))
	end)

	name = ok and clip(name, 64) or ""

	return (name ~= "" and name ~= "[unknown]") and name or nil
end

-- text: an invite code, a SteamID or a "+coop_join" line; empty = the clipboard. Public for tests.
function findUI.joinCode(text)
	local C = colors()

	if not steamOk() then
		setStatus(T("Can't join: %s", T("Steam unavailable")), C.RED)
		render()

		return false
	end

	if type(text) ~= "string" or text:match("^%s*$") then
		local ok, clipText = pcall(function()
			return G.love.system.getClipboardText()
		end)

		text = ok and clipText or ""
	end

	local key, secret = steam.parseJoin(text)

	if not key then
		setStatus(T("No invite code there - ask the host for theirs (Copy invite code)"), C.RED)
		render()

		return false
	elseif key == myKey() then
		setStatus(T("That's your own invite code"), C.RED)
		render()

		return false
	end

	local name = hostName(key) or T("the game") -- not a friend: Steam won't say the name

	leaveThen(name, function()
		startJoin("steam", key, name, secret, "code")
	end)

	return true
end

-- f: a friend card's entry (findUI.friends). Public for tests.
function findUI.joinFriend(f)
	leaveThen(f.name, function()
		local i = f.info

		startJoin("steam", f.key, f.name, nil, "friend", i and {
			mode = i.mode, modeLabel = i.modeLabel, map = i.map, mapLabel = i.mapLabel, n = i.n, max = i.max, open = i.open,
		})
	end)
end

-- g: a row from lobby.list. Enter the Steam lobby, then connect to its owner like a friend join without a code.
function findUI.joinListing(g)
	local lobby = lobbyNet()

	if g.otherVersion or not (lobby and lobby.available) then
		return
	end

	local name = clip(g.name, 32) ~= "" and clip(g.name, 32) or T("the game")

	leaveThen(name, function()
		setStatus(T("Joining %s...", name))
		render()

		lobby.join(g.id, function(ok, hostKey)
			if not ok then
				setStatus(T("Couldn't join that game: %s", T(hostKey or "?")), colors().RED)

				if findUI.isOpen() then
					findUI.search()
					render()
				end

				return
			end

			startJoin("steam", hostKey, name, nil, "browser", {
				mode = g.mode, modeLabel = g.mode, mapLabel = (g.map ~= nil and g.map ~= "") and g.map or g.level,
				n = g.n, max = g.max, open = g.open,
			})
		end)
	end)
end

function findUI.invite(f)
	if session.inviteFriend and session.inviteFriend(f.id) then
		f.invited = true
		COOP.notify(T("Invite sent to %s", f.name), 4)
	else
		COOP.notify(T("Couldn't send the invite"), 4)
	end
end

-- Data ---------------------------------------------------------------------------------------------------------

-- Friends in Intravenous 2 (hosting first, steam.friendsInGame's order) with what their rich presence says. True
-- when the list changed (the window rebuilds).
function findUI.loadFriends()
	findUI.friendsAt = love.timer.getTime()

	local list, parts = {}, {}

	if steamOk() then
		local ok, friends = pcall(steam.friendsInGame)

		for _, f in ipairs(ok and friends or {}) do
			local okI, info = pcall(function()
				return steam.friendLobbyInfo and steam.friendLobbyInfo(f.id) or nil
			end)

			info = okI and type(info) == "table" and info or nil

			local e = { id = f.id, key = f.key, name = clip(f.name, 64), hosting = f.hosting or (info and info.hosting) or false, info = info }

			list[#list + 1] = e
			parts[#parts + 1] = table.concat({ e.key, e.name, tostring(e.hosting), info and tostring(info.modeLabel) or "",
				info and tostring(info.n) or "", info and tostring(info.max) or "", info and tostring(info.inMatch) or "" }, ",")
		end
	end

	local sig = table.concat(parts, "|")

	-- Keep "Invited" on the cards of friends still in the list.
	for _, old in ipairs(findUI.friends or {}) do
		for _, e in ipairs(list) do
			if e.key == old.key then
				e.invited = old.invited
			end
		end
	end

	findUI.friends = list

	if sig ~= findUI.friendsSig then
		findUI.friendsSig = sig

		return true
	end

	return false
end

-- Public games; the window rebuilds only when the list changed (it holds the code box being typed in).
function findUI.search()
	local lobby = lobbyNet()

	findUI.searchedAt = love.timer.getTime()

	if not (lobby and lobby.available) then
		return
	end

	findUI.searching = true
	lobby.list(function(list, err)
		findUI.searching = false

		local parts = { tostring(err) }

		for _, g in ipairs(list or {}) do
			parts[#parts + 1] = table.concat({ tostring(g.id), tostring(g.name), tostring(g.mode), tostring(g.map), tostring(g.level),
				tostring(g.n), tostring(g.max), tostring(g.open), tostring(g.approval), tostring(g.ver), tostring(g.cc) }, ",")
		end

		local sig = table.concat(parts, "|")

		if sig ~= findUI.gamesSig or findUI.games == nil then
			findUI.games, findUI.err, findUI.gamesSig = list, err, sig

			if findUI.isOpen() then
				render()
			end
		end
	end)
end

function findUI.refresh()
	setStatus(nil)
	findUI.loadFriends()
	findUI.search()
	render()
end

local function friendStatus(f)
	local i = f.info
	local n, max = i and tonumber(i.n), i and tonumber(i.max)

	if i and f.hosting and n and max then
		local mode = clip(i.modeLabel ~= "" and i.modeLabel or i.mode, 24)

		return T(i.inMatch and "In match - %s %d/%d" or "In lobby - %s %d/%d", T(mode), n, max)
	elseif f.hosting then
		return T("Hosting")
	end

	return T("In Intravenous 2")
end

-- Find game window ---------------------------------------------------------------------------------------------

local function back()
	local fn = findUI.back

	findUI.frame, findUI.back, findUI.confirm = nil, nil, nil
	setStatus(nil)
	toLobby(fn)
end

local function tick(frame)
	local now = love.timer.getTime()
	local lobby = lobbyNet()

	if lobby and lobby.available and not findUI.searching and now - (findUI.searchedAt or 0) > findUI.REFRESH_EVERY then
		findUI.search()
	end

	-- The search above can answer at once and rebuild: this frame may already be gone.
	if COOP.menu.frame == frame and now - (findUI.friendsAt or 0) > findUI.FRIENDS_EVERY and findUI.loadFriends() then
		render()
	end
end

-- l's text set to text, cut with the game's own cut (string.cutToWidth, what Button uses) to maxW units.
local function fitW(l, text, maxW)
	l:setText(text)

	if (l:getTextDimensions()) > _S(maxW) and string.cutToWidth and l.font then
		local ok, cut = pcall(string.cutToWidth, text, l.font, _S(maxW))

		if ok and type(cut) == "string" then
			l:setText(cut)
		end
	end
end

local function friendCards(ui, W)
	local C = colors()
	local friends = findUI.friends or {}
	local cols, gap, ch = findUI.CARD_COLS, findUI.CARD_GAP, findUI.CARD_H
	local cw = math.floor((W - 20 - gap * (cols - 1)) / cols)
	local canInvite = session.role == "host" and session.inviteFriend ~= nil

	local function card(x, y, f)
		-- An outline in the divider colour.
		ui.swatch(x, y, cw, 2, C.LINE)
		ui.swatch(x, y + ch - 2, cw, 2, C.LINE)
		ui.swatch(x, y, 2, ch, C.LINE)
		ui.swatch(x + cw - 2, y, 2, ch, C.LINE)

		-- Steam profile picture left of the name (a dim box until it loads).
		COOP.menuUI.avatar(ui.parent, x + 10, y + 8, 36, f.key, nil, COOP.menuUI.rgb(C.LINE), 0)
		ui.y = y + 6

		fitW(ui.label("", x + 54), clip(f.name, 32), cw - 62) -- a name, not a text to translate ("Host")
		ui.y = y + 28
		fitW(ui.label("", x + 54, C.GREY, "pixellari18"), friendStatus(f), cw - 62)
		ui.y = y + ch - 40

		if session.role == "client" and session.joinTarget == f.key then
			ui.y = ui.y + 2
			ui.label("You're in this game", x + 10, C.GOLD, "pixellari18")
		elseif f.hosting then
			ui.button("Join", x + 8, cw - 16, function()
				findUI.joinFriend(f)
			end).coopId = "findJoin:" .. f.key
		elseif canInvite then
			local b

			b = ui.button(f.invited and "Invited" or "Invite", x + 8, cw - 16, function()
				findUI.invite(f)

				if f.invited then
					b:setText(T("Invited"))
				end
			end)
			b.coopId = "findInvite:" .. f.key
		else
			ui.y = ui.y + 2
			ui.label("Host a game to invite", x + 10, C.GREY, "pixellari18")
		end
	end

	ui.scroll(findUI.CARD_ROWS * (ch + gap) - gap, function()
		for i, f in ipairs(friends) do
			card(10 + ((i - 1) % cols) * (cw + gap), math.floor((i - 1) / cols) * (ch + gap), f)
		end

		ui.y = math.ceil(#friends / cols) * (ch + gap) - gap
	end, "findFriends")
end

local function publicGames(ui, W)
	local C = colors()
	local games = findUI.games
	local X = { host = 10, mode = 150, map = 270, players = 410, cc = 458, status = 490 }

	if not games or #games == 0 then
		return
	end

	ui.label("Host", X.host, C.GREY, "pixellari18")
	ui.label("Mode", X.mode, C.GREY, "pixellari18")
	ui.label("Map", X.map, C.GREY, "pixellari18")
	ui.label("Players", X.players, C.GREY, "pixellari18")
	ui.row(26)

	ui.scroll(findUI.GAME_ROWS * 35, function()
		for _, g in ipairs(games) do
			local other = g.otherVersion or (g.ver ~= nil and g.ver ~= "" and g.ver ~= COOP.VERSION)
			local dim = other and C.GREY or nil
			local full = (tonumber(g.n) or 0) >= (tonumber(g.max) or 0)
			local mode = clip(g.mode, 24)
			local map = (g.map ~= nil and g.map ~= "") and g.map or g.level

			ui.label("", X.host, dim):setText(clip(g.name, 16) ~= "" and clip(g.name, 16) or "?")
			ui.label(mode ~= "" and T(mode) or "-", X.mode, dim, "pixellari18")
			ui.label(clip(map ~= "" and map or "-", 22), X.map, dim, "pixellari18")
			ui.label(string.format("%d/%d", tonumber(g.n) or 0, tonumber(g.max) or 0), X.players, other and C.GREY or full and C.RED or nil)
			ui.label(clip(g.cc, 2), X.cc, C.GREY, "pixellari18")

			if other then
				ui.label("v" .. clip(g.ver ~= "" and g.ver or "?", 12), X.status, C.GOLD, "pixellari18")
				ui.label("Join", W - 62, C.GREY, "pixellari18") -- greyed out: the handshake refuses other versions
			elseif full then
				ui.label("Full", X.status, C.RED, "pixellari18")
			else
				if g.open == true or g.approval == false then
					ui.label("Open", X.status, C.GREEN, "pixellari18")
				else
					ui.label("Approval", X.status, C.GOLD, "pixellari18")
				end

				ui.button("Join", W - 80, 70, function()
					findUI.joinListing(g)
				end).coopId = "findListing"
			end

			ui.row()
		end
	end, "findGames")
end

render = function()
	local menuUI = COOP.menuUI
	local C = menuUI.COLORS
	local W = findUI.WIDTH
	local ui = menuUI.panel("Find game", { width = W, class = "CoopFindFrame" })
	local frame = ui.frame

	findUI.frame = frame
	frame.coopFind = true
	frame.coopBack = back
	frame.coopThink = tick

	-- Invite code (typed or pasted; empty = the clipboard), Join with code, Refresh.
	local box = gui.create("CoopTextBox", frame)

	box:setPos(_S(10), _S(ui.y))
	box:setSize(W - 290, 30)
	box:setFont("pixellari22")
	box:setMaxText(64)
	box:setGhostText(T("Paste an invite code..."))
	box:setText(findUI.code or "")
	box.coopChanged = function(t)
		findUI.code = t
	end
	frame.coopCodeBox = box
	ui.button("Join with code", W - 275, 160, function()
		findUI.joinCode(findUI.code)
	end).coopId = "findCode"
	ui.button("Refresh", W - 105, 95, findUI.refresh).coopId = "findRefresh"
	ui.row(40)

	if findUI.confirm then
		ui.paragraph(findUI.confirm.text, C.GOLD)
		ui.buttonRow({
			{ "Leave and join", findUI.confirm.go },
			{ "Cancel", function()
				findUI.confirm = nil
				render()
			end },
		})
		ui.row(4)
	elseif findUI.status then
		ui.paragraph(findUI.status.text, findUI.status.hex)
	end

	-- Friends ----------------------------------------------------------------------------------------------------
	ui.heading("Friends")

	if not steamOk() then
		ui.paragraph("Steam isn't running, so online play is unavailable. Start Steam and restart the game.", C.RED)
	elseif #(findUI.friends or {}) == 0 then
		ui.paragraph("No friends in Intravenous 2 right now", C.GREY)
	else
		friendCards(ui, W)
		ui.row(10)
	end

	-- Public games -----------------------------------------------------------------------------------------------
	local lobby = lobbyNet()
	local note = T("version %s - other versions greyed out", COOP.VERSION)
	local probe = gui.create("Label", frame)

	probe:setFont("pixellari18")
	probe:setText(note)

	local noteW = math.ceil((probe:getTextDimensions()) * W / _S(W))

	probe:kill()
	ui.label(note, W - 10 - noteW, C.GREY, "pixellari18")
	ui.heading("Public games")

	if not (lobby and lobby.available) then
		ui.paragraph("Public games need Steam.", C.GREY)
	elseif findUI.err then
		ui.paragraph(T("Search failed: %s", T(findUI.err)), C.RED)
	elseif not findUI.games then
		ui.paragraph("Searching...", C.GREY)
	elseif #findUI.games == 0 then
		ui.paragraph("No public games right now", C.GREY)
	else
		publicGames(ui, W)
	end

	ui.divider()

	if COOP.DEBUG and COOP.log.visible then -- F8: the localhost test join, as in the Multiplayer window
		ui.buttonRow({ { "Join localhost", function()
			leaveThen("localhost", function()
				startJoin("enet", "127.0.0.1:" .. COOP.net.transport.PORT, "localhost", nil, nil, nil)
			end)
		end } })
	end

	ui.button("Back", 10, W - 20, function()
		local f = findUI.frame

		back()

		if f and COOP.menu.frame == f then
			COOP.menu.close()
		end
	end).coopId = "findBack"
	ui.row()
	ui.finish()
end

-- backFn: where Back (and X / Esc) goes; default the lobby. Public entry point.
function findUI.open(backFn)
	findUI.back = backFn
	findUI.confirm, findUI.games, findUI.err, findUI.gamesSig, findUI.friendsSig = nil, nil, nil, nil, nil
	setStatus(nil)
	COOP.menuUI.scrollAt.findFriends, COOP.menuUI.scrollAt.findGames = nil, nil
	findUI.loadFriends()
	findUI.search()
	render()
end

-- Waiting window -----------------------------------------------------------------------------------------------

local function infoRows()
	local i = session.joinInfo
	local rows = {}

	if type(i) ~= "table" then
		return rows
	end

	local function add(key, value)
		if type(value) == "string" and value ~= "" then
			rows[#rows + 1] = { key, value }
		end
	end

	add("Mode", i.modeLabel ~= "" and i.modeLabel or i.mode)
	add("Map", i.mapLabel ~= "" and i.mapLabel or i.map)

	if tonumber(i.n) and tonumber(i.max) then
		add("Players", string.format("%d/%d", tonumber(i.n), tonumber(i.max)))
	end

	add("Rules", i.rules)

	return rows
end

local function infoKey()
	local parts = {}

	for _, r in ipairs(infoRows()) do
		parts[#parts + 1] = r[1] .. "=" .. r[2]
	end

	return table.concat(parts, "|")
end

-- Words of text in lines no wider than w units.
local function wrap(frame, text, font, w)
	local probe = gui.create("Label", frame)
	local lines, line = {}, ""

	probe:setFont(font)

	for word in text:gmatch("%S+") do
		local try = line == "" and word or (line .. " " .. word)

		probe:setText(try)

		if (probe:getTextDimensions()) > _S(w) and line ~= "" then
			lines[#lines + 1] = line
			line = word
		else
			line = try
		end
	end

	if line ~= "" then
		lines[#lines + 1] = line
	end

	probe:kill()

	return lines
end

function findUI.cancel()
	if session.role == "client" and session.state ~= "ready" then
		session.leave("cancelled")
	end

	toLobby()
end

-- Every frame while shown: the countdown / connecting text in place; leave for the lobby once let in, or back
-- when the join ended (refused, timed out: session.lua's toast says why); rebuild when the host's info arrives.
local function waitThink(frame)
	if frame.coopDone then
		return
	end

	if session.role ~= "client" or session.state == "ready" and session.myAssignedId then
		frame.coopDone = true
		frame.coopBack = nil
		toLobby()

		return
	end

	if infoKey() ~= frame.coopInfoKey then
		findUI.openWaiting()

		return
	end

	local now = love.timer.getTime()
	local text, sub

	if session.state == "approval" then
		text = T("Waiting for the host to let you in... %s", mmss((session.APPROVAL_WAIT or 120) - (now - (session.approvalAt or now))))
		sub = T("They get a pop-up with your name. Steam friends usually get in at once.")
	else
		local secs = now - (session.joinStartedAt or now)
		local tries = COOP.net.transport and COOP.net.transport.joinAttempts or 0

		text = T("Connecting") .. string.rep(".", math.floor(secs * 2) % 4)
		sub = T("%d s", secs) .. (tries > 1 and T(", attempt %d", tries) or "")
	end

	if text ~= frame.coopStatusText then
		frame.coopStatusText = text
		frame.coopStatus:setText(text)
	end

	if sub ~= frame.coopSubText then
		frame.coopSubText = sub
		frame.coopSub:setText(sub)
	end
end

-- Public entry point; also rebuilds itself when session.joinInfo changes. Not joining: goes to the lobby.
function findUI.openWaiting()
	if session.role ~= "client" or session.state == "ready" then
		toLobby()

		return
	end

	local menuUI = COOP.menuUI
	local C = menuUI.COLORS
	local W = findUI.WAIT_WIDTH
	local name = session.joinLabel ~= nil and clip(session.joinLabel, 64) or ""
	local ui = menuUI.panel((name ~= "" and name ~= "[unknown]") and T("Joining %s", name) or "Joining a game",
		{ width = W, class = "CoopFindFrame" })
	local frame = ui.frame

	findUI.frame = frame
	frame.coopWaiting = true
	frame.coopBack = findUI.cancel
	frame.coopStatus = ui.label("", 10, C.GOLD)
	ui.row(26)
	frame.coopSub = ui.label("", 10, C.GREY, "pixellari18")
	ui.row(32)

	local rows = infoRows()

	if #rows > 0 then
		local top = ui.y

		ui.y = ui.y + 8

		for _, r in ipairs(rows) do
			ui.label(r[1], 22, C.GREY, "pixellari18")

			for _, line in ipairs(wrap(frame, T(r[2]), "pixellari18", W - 160)) do
				ui.label(line, 130, nil, "pixellari18")
				ui.row(22)
			end

			ui.row(4)
		end

		ui.y = ui.y + 4

		local h = ui.y - top

		ui.swatch(10, top, W - 20, 2, C.LINE)
		ui.swatch(10, top + h - 2, W - 20, 2, C.LINE)
		ui.swatch(10, top, 2, h, C.LINE)
		ui.swatch(W - 12, top, 2, h, C.LINE)
		ui.row(10)
	end

	ui.button("Cancel", 10, W - 20, findUI.cancel).coopId = "waitCancel"
	ui.row()

	frame.coopInfoKey = infoKey()
	frame.coopThink = waitThink
	ui.finish()
	waitThink(frame)
end

-- A join started outside these windows (Steam "Join Game", +coop_join, an invite) opens the waiting window by
-- itself in the main menu. With a co-op window up, that window follows the state on its own.
do
	session.onState(function(state)
		local f = COOP.findUI

		if f and session.role == "client" and (state == "connecting" or state == "approval") and not game.worldObject
			and not COOP.menu.isOpen() then
			COOP.log.guard("join waiting window", f.openWaiting)
		end
	end)
end

-- At menu.SCALE (coop/menu.lua), like the lobby.
findUI.refresh = COOP.menu.scaledFn(findUI.refresh)
findUI.open = COOP.menu.scaledFn(findUI.open)
findUI.openWaiting = COOP.menu.scaledFn(findUI.openWaiting)
COOP.menu.scaleThink("CoopFindFrame")
