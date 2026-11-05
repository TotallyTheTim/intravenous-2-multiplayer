-- The Multiplayer window, in steps: Host game / Join game first, then the host's lobby (players, join requests,
-- invites, host settings, Start) or the joiner's (join friend / code / browse, waiting to be let in, lobby).
-- Name and colour have a screen of their own. Also the pause menu's Players window for the host, and the
-- host-only pause buttons hidden for joiners. Built with COOP.menuUI (coop/menu.lua).

local menu = COOP.menu
local ui_ = COOP.menuUI
local G = COOP.native and COOP.native.G
local mainMenu = G and G.mainMenu
local session = COOP.net.session
local steam = COOP.net.steam
local T = COOP.T
local rgb, color = ui_.rgb, menu.color
local W = ui_.W
local GOLD, GREEN, RED, GREY = ui_.COLORS.GOLD, ui_.COLORS.GREEN, ui_.COLORS.RED, ui_.COLORS.GREY

-- The name randomizer only knows two names.
menu.RANDOM_NAMES = { "Steve", "Sean" }

-- Rows of the friend lists (Join friend, Invite friend) shown at once; more scroll.
menu.LIST_ROWS = 10

function menu.openJoinFriend()
	local ui = ui_.panel("Join friend")
	local friends, anyHosting = steam.friendsInGame(), false

	for _, f in ipairs(friends) do
		anyHosting = anyHosting or f.hosting
	end

	if #friends == 0 then
		ui.paragraph("No friends in Intravenous 2 right now", GREY)
	else
		ui.scroll(menu.LIST_ROWS * 35, function()
			for _, f in ipairs(friends) do
				-- Only when Steam told us about at least one host: otherwise everyone would read "not hosting".
				local label = not anyHosting and T("Join %s", f.name) or f.hosting and T("Join %s (hosting)", f.name)
					or T("Join %s (not hosting)", f.name)

				ui.button(label, 10, W - 20, function()
					session.join("steam", f.key, f.name)
					menu.open() -- back to the panel: "Connecting to ..." and the lobby once in
				end)
				ui.row()
			end
		end, "joinFriend")
	end

	ui.divider()
	ui.buttonRow({ { "Refresh", menu.openJoinFriend }, { "Back", function() menu.open("join") end } })
	ui.finish()
end

-- Steam friends to invite: { id, name, inGame }, the ones in Intravenous 2 first, then everyone by name.
function menu.friendList()
	local list, seen, rest = {}, {}, {}

	for _, f in ipairs(steam.friendsInGame()) do
		list[#list + 1] = { id = f.id, name = f.name, inGame = true }
		seen[f.key] = true
	end

	for _, id in ipairs(steam.allFriends()) do
		if not seen[steam.key(id)] then
			rest[#rest + 1] = { id = id, name = steam.friendName(id) }
		end
	end

	table.sort(rest, function(a, b)
		return a.name:lower() < b.name:lower()
	end)

	for _, f in ipairs(rest) do
		list[#list + 1] = f
	end

	return list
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

-- Kicking takes two clicks: X arms it ("Kick?"), a second click within KICK_CONFIRM seconds kicks. A stray click
-- on a small button shouldn't throw a friend out.
menu.KICK_CONFIRM = 4
-- Lobby rows shown at once; more scroll (menuUI ui.scroll). A host allowing more players gets a row per player
-- who is in and one "N open slots" line instead of a row per open slot.
menu.LOBBY_ROWS = 8
menu.PENDING_ROWS = 3 -- join requests shown at once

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

local function armedKick()
	return menu.kickArmed and love.timer.getTime() - menu.kickArmedAt < menu.KICK_CONFIRM and menu.kickArmed or nil
end

-- The panel rebuilds itself when its layout changes (state, who's in, level loaded). Names and colours are
-- updated in place: a rebuild would take away the text box or slider you're using.
local function sessionKey()
	local parts = { tostring(session.role), tostring(session.state), tostring(session.maxPlayers),
		tostring(game.worldObject ~= nil), tostring(COOP.banner),
		tostring(COOP.rules.ff), tostring(COOP.rules.outlines), tostring(COOP.rules.lives) }

	for n = 1, COOP.MAX_PLAYERS do
		parts[#parts + 1] = session.roster[n] and "+" or "-"
	end

	for _, p in ipairs(pendingList()) do
		parts[#parts + 1] = tostring(p.key)
	end

	parts[#parts + 1] = tostring(armedKick())
	parts[#parts + 1] = tostring(COOP.mods and COOP.mods.count())

	return table.concat(parts, "|")
end

local function rowText(n, e)
	return e.name .. (n == 1 and T("  (host)") or "") .. (n == session.myId() and T("  (you)") or "")
end

local function rowColor(n)
	local hex = session.playerColor(n)

	return rgb(type(hex) == "string" and hex:match("^#%x%x%x%x%x%x$") or "#ffffff")
end

gui.register("CoopMenuFrame", {
	think = function(self, ...)
		local base = self.baseClass.think
		local r = base and base(self, ...)

		if menu.frame == self and self.coopKey and self.coopKey ~= sessionKey() then
			COOP.log.guard("menu refresh", menu.open, self.coopView)
		elseif menu.frame == self and self.coopConnect then
			local now = love.timer.getTime()
			local secs = now - (session.joinStartedAt or now)
			local tries = COOP.net.transport.joinAttempts or 0
			local text = T("Waiting for an answer%-3s  %d s%s", string.rep(".", math.floor(secs * 2) % 4),
				secs, tries > 1 and T(", attempt %d", tries) or "")

			-- Waiting for the host's Accept: how long until the request gives up (session.APPROVAL_WAIT).
			if session.state == "approval" then
				text = T("%d s left", math.max(0, (session.APPROVAL_WAIT or 120) - (now - (session.approvalAt or now))))
			end

			if text ~= self.coopConnectText then
				self.coopConnectText = text
				self.coopConnect:setText(text)
			end
		elseif menu.frame == self and self.coopView == "players" and not (mainMenu and mainMenu.ingameMenuCreated) then
			-- The pause menu closed under the Players window: it goes with it.
			menu.close()
		elseif menu.frame == self then
			for n, row in pairs(self.coopRows or {}) do
				local e = session.roster[n]

				if e and row.text ~= rowText(n, e) then
					row.text = rowText(n, e)
					row.label:setText(row.text)
				end

				if e then
					row.swatch.drawColor = rowColor(n)
				end

				if e and row.ping then
					local ms = session.pingTo(n)
					local t = ms and T("%d ms", ms) or ""

					if t ~= row.pingText then
						row.pingText = t
						row.ping:setText(t)
					end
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

		return GREEN, T("Your friends are in! Press Start and load a save or start a level - everyone joins you there.")
	elseif session.role == "client" then
		if inLevel then
			return GREEN, T("In game with %s.", host)
		end

		return GREEN, T("Connected! Waiting for %s to load a level.", host)
	elseif session.state == "offline" and session.REASONS and session.REASONS[session.stateReason] then
		-- Denied, kicked, no answer: the host's reason in words, not "Disconnected: kicked".
		return RED, session.reasonText(session.stateReason)
	elseif session.state == "offline" and session.stateReason and session.stateReason ~= "left" then
		return RED, T(session.wasIn and "Disconnected: %s" or "Couldn't connect: %s", T(session.stateReason))
	end

	return GREY, T("Play the campaign together with up to %d friends. Host a game, or join a friend's.", COOP.MAX_PLAYERS - 1)
end

-- Your colour as others see it: the saved one, or Auto = your place in the lobby's even hue spread
-- (session.autoColor). myId is 0 while connecting (no slot yet): slot 1's colour until the host assigns one.
local function autoColor()
	local myN = session.role and session.myId()

	return session.autoColor(myN ~= 0 and myN or 1)
end

-- Which screen a view name means right now: a step that no longer fits the session state falls back to the
-- screen for that state (a join that went through leaves "join" for the waiting screen by itself).
local function resolve(view)
	if view == "join" and session.role then
		return nil
	elseif (view == "host" or view == "invite") and session.role ~= "host" then
		return nil
	elseif view == "invite" and not session.inviteFriend then
		return nil
	end

	return view
end

function menu.open(view)
	view = resolve(view)

	-- The pause menu's Players window is the host's (it lost the session meanwhile: nothing to show).
	if view == "players" and session.role ~= "host" then
		menu.close()

		return
	end

	local s = COOP.settings
	local ui = ui_.panel("Multiplayer", { class = "CoopMenuFrame" })
	local frame = ui.frame
	local label, paragraph, button, row, divider, heading = ui.label, ui.paragraph, ui.button, ui.row, ui.divider, ui.heading

	frame.coopView = view

	local function finish()
		ui.finish()
		frame.coopKey = sessionKey()
	end

	-- Your swatch and name on one line, Edit opens the Name and colour screen.
	local function youRow()
		ui.swatch(10, ui.y + 4, 26, 22, s.color or autoColor())

		local name = s.name ~= "" and s.name or (steam.available and steam.myName() or T("Player"))

		label(name, 46)
		button("Edit", W - 102, 92, function()
			menu.open("you")
		end).coopId = "editYou"
		row()
	end

	-- Who's here, and for the host: ping, kick (X, then Kick?) and the join requests to accept or deny. The
	-- lobby and the pause menu's Players window share it.
	local function lobby()
		local host, armed = session.role == "host", armedKick()

		heading(T("Lobby  %d/%d", count(), session.maxPlayers))

		frame.coopRows = {}

		local compact = session.maxPlayers > menu.LOBBY_ROWS

		ui.scroll(menu.LOBBY_ROWS * 34, function()
			for n = 1, session.maxPlayers do
				local e = session.roster[n]

				if e or not compact then
					label(tostring(n), 14, GREY)

					if e then
						local r = { swatch = ui.swatch(34, ui.y + 4, 26, 22, "#ffffff"), text = rowText(n, e) }

						r.swatch.drawColor = rowColor(n)
						r.label = label(r.text, 70)
						frame.coopRows[n] = r

						if host and n ~= session.myId() then
							if armed == n then
								button("Kick?", W - 90, 80, function()
									menu.kickArmed = nil

									if session.kick then
										session.kick(n)
									end
								end).coopId = "kickConfirm" .. n
								ui.swatch(W - 90, ui.y + 31, 80, 3, RED)
							else
								r.ping = label("", W - 120, GREY, "pixellari18")
								button("X", W - 40, 30, function()
									menu.kickArmed, menu.kickArmedAt = n, love.timer.getTime()
								end).coopId = "kick" .. n
							end
						end
					else
						label("open slot", 70, GREY)
					end

					row(host and 34 or 30)
				end
			end
		end, "lobby")

		if compact then
			label(T("%d open slots", session.maxPlayers - count()), 14, GREY)
			row(30)
		end

		-- Joiners whose mods differ from the host's (coop/mods.lua): a notice and the list behind a button.
		local differ = host and COOP.mods and COOP.mods.count() or 0

		if differ > 0 then
			label(T("Mods differ for %d player(s)", differ), 14, GOLD)
			button("Show mods", W - 150, 140, function()
				COOP.mods.open(view)
			end).coopId = "showMods"
			row()
		end

		row(10)

		local pending = pendingList()

		if #pending > 0 then
			heading("Waiting to join")

			-- Up to session.MAX_PENDING (8): under a full lobby that ran off a 720p-high screen.
			ui.scroll(menu.PENDING_ROWS * 35, function()
				for _, p in ipairs(pending) do
					label(tostring(p.name or T("A player")), 14, GOLD)
					button("Accept", W - 190, 88, function()
						if session.approve then
							session.approve(p.key)
						end
					end).coopId = "accept"
					button("Deny", W - 98, 88, function()
						if session.deny then
							session.deny(p.key)
						end
					end).coopId = "deny"
					row()
				end
			end, "pending")

			row(6)
		end
	end

	-- Copy invite code, and New code once session.lua hands out codes of its own (the old one stops working).
	-- For friends who can't see you in Steam (Invisible, hidden game details): they paste it under Join game.
	local function inviteCodeRow()
		local renew = session.newInviteCode ~= nil

		button("Copy invite code", 10, renew and W - 130 or W - 20, function()
			G.love.system.setClipboardText(session.inviteCode and session.inviteCode() or steam.key(steam.me()))
			COOP.notify("Invite code copied - send it to a friend, they pick Join with copied code", 6)
		end)

		if renew then
			button("New code", W - 115, 105, function()
				G.love.system.setClipboardText(session.newInviteCode())
				COOP.notify("New invite code copied - the old one no longer works", 6)
			end)
		end

		row()
	end

	-- Joining: a loader and Cancel until the host answers; the lobby replaces it by itself (the state changes).
	-- Connected but not let in yet ("approval"): the host has to accept the request first.
	if session.role == "client" and session.state ~= "ready" then
		if session.state == "approval" then
			paragraph("Waiting for the host to let you in...", GOLD)
		else
			paragraph(T("Attempting to connect to %s", tostring(session.joinLabel or T("the host"))), GOLD)
		end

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

	-- Name and colour: hex box, preview, Random and Auto, then OKLCH sliders. Auto (nothing saved) = the colour
	-- of your player slot; the sliders then show that colour.
	if view == "you" then
		frame:setTitle(T("Name and colour"))
		frame.coopBack = true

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
		finish()

		return
	end

	-- Host settings: a window of its own from the lobby's button; Back, X and Esc return to the lobby.
	if view == "host" then
		frame:setTitle(T("Host settings"))
		frame.coopBack = true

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
					ui.swatch(x, ui.y + 31, w, 3, GOLD)
				end

				x = x + w + 4
			end

			row(40)
		end

		-- Fewer slots than players already in isn't offered. Past 8 choices (one row) a spread of steps up to the cap.
		local players = {}

		for _, n in ipairs(menu.maxChoices(count(), COOP.MAX_PLAYERS)) do
			players[#players + 1] = { tostring(n), n, 40 }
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

	-- The pause menu's Players window (host, in a level): the lobby with kicks and join requests, nothing else.
	if view == "players" then
		frame:setTitle(T("Players"))
		lobby()

		if steam.available then
			inviteCodeRow()
		end

		button("Close", 10, W - 20, menu.close)
		row()
		finish()

		return
	end

	-- Invite friend: a list of Steam friends, the ones playing Intravenous 2 first. The invite carries the code;
	-- whoever comes in still waits for the host's Accept.
	if view == "invite" then
		frame:setTitle(T("Invite friend"))
		frame.coopBack = true

		local ok, list = pcall(menu.friendList)

		list = ok and list or {}

		if #list == 0 then
			paragraph("No Steam friends found.", GREY)
		else
			-- The whole friend list (it was 8 a page): a few hundred buttons are still cheap.
			ui.scroll(menu.LIST_ROWS * 35, function()
				for _, f in ipairs(list) do
					button(f.name .. (f.inGame and T("  (playing)") or ""), 10, W - 20, function()
						session.inviteFriend(f.id)
						COOP.notify(T("Invite sent to %s", f.name), 4)
					end)
					row()
				end
			end, "invite")
			ui.divider()
		end

		button("Back", 10, W - 20, function()
			menu.open()
		end)
		row()
		finish()

		return
	end

	-- Join game: the ways in; picking one leads to the waiting screen by itself.
	if view == "join" then
		frame:setTitle(T("Join game"))
		frame.coopBack = true

		button("Join friend", 10, W - 20, menu.openJoinFriend)
		row()
		button("Join with copied code", 10, W - 20, function()
			if not steam.joinCode(G.love.system.getClipboardText()) then
				COOP.notify("No invite code copied - ask the host for theirs (Copy invite code)", 6)
			end
		end)
		row()

		-- The public game list is its own window (coop/menu_browser.lua); Back there returns here.
		if COOP.browser and COOP.browser.open then
			button("Browse games", 10, W - 20, function()
				COOP.browser.open(function()
					menu.open("join")
				end)
			end)
			row()
		end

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

	if session.role == "host" then
		-- Host lobby -----------------------------------------------------------------------------------------
		lobby()

		if steam.available then
			-- The in-game friend list sends an invite that carries the code; the overlay is the fallback until
			-- session.lua offers that.
			if session.inviteFriend then
				button("Invite friend", 10, W - 20, function()
					ui_.scrollAt.invite = nil -- from the top
					menu.open("invite")
				end)
			else
				button("Invite friends (Steam overlay)", 10, W - 20, steam.openFriendsOverlay)
			end

			row()
			inviteCodeRow()
		end

		divider()

		-- Host settings and other mods' host buttons (PVP) share one row.
		local settingsRow = { { "Host settings", function() menu.open("host") end } }

		for _, b in ipairs(menu.hostButtons) do
			settingsRow[#settingsRow + 1] = b
		end

		ui.buttonRow(settingsRow)
		youRow()

		if not game.worldObject then
			button("Start", 10, W - 175, menu.close).coopId = "start"
			button("Leave session", W - 160, 150, function()
				session.leave("left")
				menu.open()
			end)
			row()
		else
			button("Leave session", 10, W - 20, function()
				session.leave("left")
				menu.open()
			end)
			row()
		end
	elseif session.role == "client" then
		-- Joiner lobby: who's here and the host's rules, read-only ---------------------------------------------
		lobby()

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
		youRow()
		button("Leave session", 10, W - 20, function()
			session.leave("left")
			menu.open()
		end)
		row()
	else
		-- First step: you, then host or join ------------------------------------------------------------------
		youRow()
		divider()

		if steam.available then
			-- Visibility is picked here, before hosting: friends only, or also listed in the server browser.
			local function host(public)
				session.host("steam", { maxPlayers = s.maxPlayers, public = public })
				menu.open()
			end

			if COOP.net.lobby and COOP.net.lobby.available then
				ui.buttonRow({
					{ "Host for friends", function() host(false) end },
					{ "Host public game", function() host(true) end },
				})
			else
				button("Host game", 10, W - 20, function() host(false) end)
				row()
			end
			button("Join game", 10, W - 20, function()
				menu.open("join")
			end)
			row()
		else
			paragraph("Steam isn't running, so online play is unavailable. Start Steam and restart the game.", RED)
		end

		if COOP.DEBUG and COOP.log.visible then -- F8: test buttons only with the overlay up
			ui.buttonRow({
				{ "Host (local test)", function()
					session.host("enet", { maxPlayers = s.maxPlayers })
					menu.open()
				end },
				{ "Join localhost", function()
					session.join("enet", "127.0.0.1:" .. COOP.net.transport.PORT, "localhost")
					menu.open()
				end },
			})
		end

		button("Back", 10, W - 20, menu.close)
		row()
	end

	finish()
end

-- A join request while the host isn't looking at the lobby: say where to answer it.
if session.onPending then
	session.onPending(function(p)
		local name = tostring(p and p.name or T("A player"))

		COOP.notify(game.worldObject and T("%s wants to join - open the pause menu", name) or T("%s wants to join - open Multiplayer", name), 6)
	end)
end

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
		if session.role ~= "host" then
			return nil
		end

		local ok, b = pcall(function()
			local b = gui.create("CoopIngamePlayersButton", parent)

			b:setSize(self.ingameButtons.w, self.ingameButtons.h)
			b:setHoverText({ { font = "terminal24", text = T("Players and join requests") } })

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
