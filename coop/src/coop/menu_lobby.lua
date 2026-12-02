-- The Multiplayer lobby window (2026-11 redesign, phase 2): one window for the whole party. Left: the modes
-- (Campaign + every PVP mode). Middle: the selected mode's card (maps, health, modifiers or the campaign's start
-- buttons and rules) with one Play button. Right: the slots, join requests, invite code and Steam friends.
-- Footer: you (Edit) and Leave session. The host picks; joiners see the same window read-only, updating live.
--
-- Wired (0.5.68): the main menu's Multiplayer button, menu.open() / menu.open("players") (menu_mp.lua) and the
-- pause menu's Players button open it; "you" (menu_mp.lua) returns here through menu.open(). Russian is in i18n.lua.
--
-- Context: in the main menu it is the lobby; in a level (opened from the pause menu) it is the Players window too:
-- no Play and no mode switching (the host's rule and PVP option changes still go through, for the next match), and
-- it closes with the pause menu.
--
-- Round 2 (Tim's design 5a/5b, 2026-11-14): no bottom bar (Edit on your own row, Leave session top right), wider
-- lobby column (ping over state, Kick / Ban, a click opens the player pop-up), modes grouped Co-op / PVP, Health /
-- Wins / Max players on the game's slider, map source tags, the match-over scoreboard, the in-level NOW PLAYING /
-- NEXT MATCH card. Without the PVP mod (5b) there is no mode column: the chat takes the left column. Every call
-- into session / chat / steam / PVP APIs newer than 0.5.69 is guarded (they may be missing).

local lobbyUI = {}
COOP.lobbyUI = lobbyUI

local menu = COOP.menu
local menuUI = COOP.menuUI
local session = COOP.net.session
local G = COOP.native and COOP.native.G
local mainMenu = G and G.mainMenu
local T = COOP.T
local rgb = menuUI.rgb
local C = menuUI.COLORS
local GOLD, GREEN, RED, GREY, LINE = C.GOLD, C.GREEN, C.RED, C.GREY, C.LINE
local WHITE = "#ffffff"
local DIM = "#6f7a7e"
local HEAD = "#c9d1d3" -- section headings (START, RULES, LOBBY 2/8): GREY was too faint at 1360x768

-- Layout (unscaled units; the screen is 720 high at 16:9, 1280 wide).
lobbyUI.W, lobbyUI.H = 1256, 660
lobbyUI.LEFT_W, lobbyUI.RIGHT_W = 210, 410
lobbyUI.ROW_H = 34 -- units per lobby slot
lobbyUI.POPUP_W = 330 -- the player pop-up
lobbyUI.PAUSE_BARS = 64 -- units the pause menu's top and bottom bars take
--@iv2 start
lobbyUI.MAP_SHORTLIST = 5 -- Random + 4, then "See all maps"
--@iv2 end
lobbyUI.FRIENDS_MAX = 200 -- friend rows built at most
lobbyUI.FRIENDS_EVERY = 3 -- s between Steam friend status checks (a change rebuilds the window)
lobbyUI.COUNTDOWN = 3 -- s from Play to the start
lobbyUI.CHAT_ROW = 18 -- units per lobby chat line
lobbyUI.PING_OK, lobbyUI.PING_BAD = 80, 160 -- ms: green below OK, gold below BAD, red above

-- The game's own UI sounds (game/sounds/ui.lua), at its effects volume.
lobbyUI.SOUNDS = { join = "ui_trust_gain", request = "ui_tip_popup", tick = "wep_select_cycle", go = "wep_select_confirm",
	cancel = "ui_tip_popup_close" }

-- The selected option: a lighter teal with a cyan edge, besides the "> Label <" text (the game's Button draws its
-- own panel from these per-instance fields: game/gui/gui.lua Button.updateSprites).
local function newColor(r, g, b)
	local mk = G and G.color

	if type(mk) ~= "function" then
		return nil
	end

	local ok, c = pcall(mk, r, g, b, 255)

	return ok and c or nil
end

local SEL_FILL, SEL_SIDE = newColor(63, 98, 104), newColor(140, 220, 235)
-- Red buttons (Ban from this lobby, End match now, Cancel reconnecting): the game's close-button red.
local RED_FILL, RED_HOVER, RED_SIDE = newColor(178, 58, 52), newColor(206, 78, 68), newColor(240, 150, 140)
-- The one button a screen is for (Play): brighter teal than a selected option, so it doesn't read like New game or Kick.
local MAIN_FILL, MAIN_HOVER, MAIN_SIDE = newColor(46, 112, 122), newColor(62, 140, 152), newColor(169, 221, 230)

lobbyUI.newColor = newColor

local function paintRed(b)
	if RED_FILL then
		b.fillColor, b.hoverColor, b.backgroundSideColor, b.backgroundSideColorHover = RED_FILL, RED_HOVER, RED_SIDE, RED_SIDE
	end

	return b
end

lobbyUI.paintRed = paintRed

local function steam()
	return COOP.net.steam
end

-- A call into an API that may not exist yet (newer session / chat / steam / PVP functions): nil when it's missing
-- or fails.
local function try(t, name, ...)
	local fn = type(t) == "table" and t[name]

	if type(fn) ~= "function" then
		return nil
	end

	local ok, a, b = pcall(fn, ...)

	if ok then
		return a, b
	end
end

-- session.playerInfo(n) (ping, ver, via, joinedAgo, act, st, steamId), {} without it.
local function infoOf(n)
	local i = try(session, "playerInfo", n)

	return type(i) == "table" and i or {}
end

-- "4 min ago", "2 h ago", "3 days ago".
local function ago(sec)
	sec = math.max(0, tonumber(sec) or 0)

	if sec < 60 then
		return T("just now")
	elseif sec < 3600 then
		return T("%d min ago", math.floor(sec / 60))
	elseif sec < 86400 then
		return T("%d h ago", math.floor(sec / 3600))
	end

	return T("%d days ago", math.floor(sec / 86400))
end

local function sfx(what)
	pcall(function()
		G.sound:play(lobbyUI.SOUNDS[what])
	end)
end

local function pvp()
	local p = G and G.PVP

	return type(p) == "table" and type(p.modeList) == "function" and p or nil
end

local function count()
	local c = 0

	for _ in pairs(session.roster or {}) do
		c = c + 1
	end

	return c
end

local function inLevel()
	return game.worldObject ~= nil
end

local function isHost()
	return session.role == "host"
end

local function statusOf(n)
	if session.statusOf then
		return session.statusOf(n)
	end

	local e = session.roster[n]

	return e and (e.st or "menu")
end

local function pendingList()
	return isHost() and type(session.pending) == "table" and session.pending or {}
end

local function armedKick()
	local secs = menu.KICK_CONFIRM or 4

	return menu.kickArmed and love.timer.getTime() - (menu.kickArmedAt or 0) < secs and menu.kickArmed or nil
end

-- Public listing: session.setPublic once session.lua has it; until then the Steam lobby itself.
local function netLobby()
	local l = COOP.net.lobby

	return l and l.available and l or nil
end

local function isPublic()
	if session.setPublic then
		return session.lobby.public == true
	end

	local l = netLobby()

	return l ~= nil and (l.owned == true or l.creating == true)
end

local function setPublic(on)
	if session.setPublic then
		session.setPublic(on)

		return
	end

	local l = netLobby()

	if not l then
		return
	elseif on then
		local st = steam()

		l.host(session.maxPlayers, { name = st.available and st.myName() or "", ap = session.lobby.open and "0" or "1" })
	else
		l.close()
	end
end

local function setOpen(on)
	session.setLobby({ open = on })

	local l = netLobby()

	if l and l.owned then
		l.update({ ap = on and "0" or "1" })
	end
end

local function myName()
	local s, st = COOP.settings, steam()

	return s.name ~= "" and s.name or (st.available and st.myName() or T("Player"))
end

local function myColor()
	local n = session.role and session.myId() or 0

	return COOP.settings.color or session.autoColor(n ~= 0 and n or 1)
end

local function rowColor(n)
	local hex = session.playerColor(n)

	return rgb(type(hex) == "string" and hex:match("^#%x%x%x%x%x%x$") or WHITE)
end

-- Steam profile pictures (menuUI.avatar): a slot's in its player's colour, friends' without a border.
local function myKey()
	local st = steam()

	return st and st.available and st.key(st.me()) or nil
end

local avatar = menuUI.avatar

-- The name alone: the host tag and your own Edit button say the rest (design 5a).
local function rowName(n, e)
	return tostring(e.name or "?")
end

local STATUS_TEXT = { menu = "in menu", loading = "loading", level = "in level", lost = "reconnecting",
	reconnecting = "reconnecting" }
local ACT_TEXT = { typing = "typing", editing = "editing" }

-- What the player is doing: typing / editing (lobby activity) before in menu / loading / in level / reconnecting.
local function statusText(n)
	local i, e = infoOf(n), session.roster[n] or {}
	local act = i.act or e.act

	if ACT_TEXT[act] then
		return T(ACT_TEXT[act])
	end

	return T(STATUS_TEXT[i.st or statusOf(n)] or "in menu")
end

local function pingOf(n)
	local ms = infoOf(n).ping or (session.pingTo and session.pingTo(n))

	return tonumber(ms)
end

local function isMuted(n)
	return try(COOP.chat, "isMuted", n) == true
end

------------------------------------------------------------------------------------------------------------------
-- What's picked: the lobby (session.lobby), with this machine's PVP options for the host.

local HEALTH = { "Normal", "Double", "Triple" }

local function lobbyState()
	return session.lobby or {}
end

-- Campaigns: game.listedCampaigns (Collateral, Mercenarism, and Intravenous when the IV1 Remaster DLC is owned).
-- The lobby carries the host's pick as cp (its id) and its name as modeLabel; mode stays "campaign".
-- The newest save of a real campaign (Tim 2026-11-22): not a PVP match's autosave or a custom map. The game's own
-- getMostRecentSavedGame only looks at the newest file. Returns the save name and its preview path, like it.
local function campaignSave()
	local ok, name, path = pcall(function()
		for i, f in ipairs(game.getSortedSavefiles()) do
			if i > 60 then
				break
			end

			local pp = game.SAVE_DIRECTORY .. f[2] .. game.SAVE_FILE_FORMAT_PREVIEW
			local a, preview = game.getSavePreview(pp)
			local pv = type(preview) == "table" and preview or type(a) == "table" and a or nil
			local c = pv and pv.campaign and game.campaignsByID[pv.campaign]

			if c and c.listed then
				return (f[2]:gsub(game.savefilePattern, "")), pp
			end
		end
	end)

	if ok then
		return name, path
	end
end

-- Joiners tell the host which campaigns they have (the DLC one may be missing): "Can't start: X doesn't have ...".
-- Joiners older than this send nothing and never block.
--   cpask (host -> joiners, reliable): {}. cplist (joiner -> host, reliable): { l = { campaign id, ... } }
lobbyUI.peerCps = {} -- host: player n -> { [id] = true }

local function sendCampaigns()
	local l = {}

	for id in pairs(game.campaignsByID) do
		l[#l + 1] = id
	end

	session.send({ t = "cplist", l = l }, true)
end

session.on("cpask", function()
	if session.isClient() then
		sendCampaigns()
	end
end)

session.on("cplist", function(msg)
	if not (isHost() and session.roster[msg.n]) then
		return
	end

	local have = {}

	for i, id in ipairs(type(msg.l) == "table" and msg.l or {}) do
		if i > 64 then
			break
		elseif type(id) == "string" then
			have[session.cleanName(id, 64)] = true
		end
	end

	lobbyUI.peerCps[msg.n] = have
end)

session.onState(function(state)
	if state == "offline" then
		lobbyUI.peerCps = {}
	elseif state == "ready" and session.isClient() then
		sendCampaigns()
	end
end)

session.onPlayer(function(event, n)
	if event == "left" then
		lobbyUI.peerCps[n] = nil
	end
end)

-- The modes the left column lists: the campaigns, then PVP's in menu order. A mode the host picked that this
-- machine doesn't know (joiner without PVP, or without the host's DLC campaign) is added from the lobby's label.
local function modeList()
	local p, lb = pvp(), lobbyState()
	-- One co-op entry (Tim 2026-11-22): New game opens the game's own campaign picker with every campaign anyway.
	local list = { { id = "campaign", label = T("Co-op"), sub = T("Co-op - 1-%d", COOP.MAX_PLAYERS),
		description = T("Play the story together. Continue your last save or start a new game; everyone joins you in the level.") } }

	local ok, modes = pcall(function()
		return p and p.modeList() or {}
	end)

	for _, m in ipairs(ok and modes or {}) do
		list[#list + 1] = { id = m.id, label = T(m.label), sub = T("PVP - 2-%d", COOP.MAX_PLAYERS), description = m.description or "", pvp = true }
	end

	local want = lb.mode or "campaign"

	for _, m in ipairs(list) do
		if m.id == want then
			return list, m
		end
	end

	local extra = { id = want, label = T(tostring(lb.modeLabel or want)), sub = T("PVP"), description = "", pvp = true }

	list[#list + 1] = extra

	return list, extra
end

-- Host: lobby.mode, defaulting to the campaign. Joiner: whatever the host sent. Picking leaves the scoreboard.
local function pickMode(m)
	local p = pvp()

	lobbyUI.closeResult()

	if m.id == "campaign" then
		session.setLobby({ mode = "campaign", modeLabel = m.label, cp = false })
	elseif p and p.setOption then
		p.setOption("mode", m.id)
	end
end

local function rulesOf()
	local r = COOP.rules

	return { ff = r.ff, outlines = r.outlines, pointers = r.pointers ~= false, lives = r.lives or -1 }
end

local function livesText(n)
	for _, o in ipairs(menu.LIVES or {}) do
		if o[2] == n then
			return T(o[1])
		end
	end

	return T("Infinite")
end

local function onOff(v)
	return T(v and "on" or "off")
end

-- The map's display name: the host's own label, else what the lobby carries.
local function mapLabel()
	local p, lb = pvp(), lobbyState()

	if isHost() and p and p.opts and p.mapName then
		local ok, name = pcall(p.mapName, p.opts.map)

		return T(ok and name or "Random")
	end

	return p and p.lobbyView and p.lobbyView.mapLabel or T(tostring(lb.mapLabel or "Random"))
end

-- PVP options for the card: the host's own pvp.opts, a joiner's copy of the lobby.
local function pvpOpts()
	local p, lb = pvp(), lobbyState()

	if isHost() and p and p.opts then
		return p.opts
	end

	return { hp = tonumber(lb.hp) or 1, fog = lb.fog == true, ric = lb.ric == true, pol = lb.pol == true, map = lb.map,
		wins = tonumber(lb.wins), teams = tonumber(lb.teams) or 0, tdmg = lb.tdmg ~= false }
end

-- Health 1x-3x in 0.5 steps (pvp.opts.hp; the old 1/2/3 read the same way).
local function healthText(hp)
	return T("%sx", string.format("%g", tonumber(hp) or 1))
end

-- Wins to win the match (pvp.opts.wins, 1-10, default 5); nil = this PVP build has no such option.
local function winsOf(o)
	local p = pvp()

	return tonumber(o.wins) or (p and type(p.winsNeeded) == "function" and 5) or nil
end

-- Why Play can't start right now (nil = it can). PVP has no minimum: a match alone works (round scoring needs 2).
local function blockReason(m)
	for n in pairs(session.roster) do
		if statusOf(n) == "loading" then
			return T("Wait - someone is still loading")
		end
	end

	if not m.pvp then
		local name = m.label .. (m.tag and " (" .. m.tag .. ")" or "")

		for n, have in pairs(lobbyUI.peerCps) do
			if m.cp and session.roster[n] and not have[m.cp] then
				return T("%s doesn't have %s", session.playerName(n), name)
			end
		end

		return nil
	end

	local p = pvp()

	if not (p and p.play) then
		return T("PVP isn't installed")
	end

	local PT = p.S and p.S.T or T
	local ok, missing = pcall(p.missing)

	if ok and type(missing) == "table" and missing[1] then
		return PT(missing[1])
	end

	local map = p.opts and p.opts.map

	if map and map ~= "random" then
		local okC, choices = pcall(p.mapChoices)

		for _, c in ipairs(okC and choices or {}) do
			if c.id == map and not c.shared then
				return T("Not everyone has this map")
			end
		end
	end

	return nil
end

-- Campaign starts: the main menu's own buttons (game/main_menu/gui/*: ContinueGameButton, OpenCampaignsButton,
-- OpenMapLoadButton, OpenSavefilesButton). The window closes first; the game's dialogs ask for difficulty etc.
local function lastSave()
	local ok, file = pcall(function()
		local s = campaignSave()
		local f = s and game.getSaveFileName(s)

		return f and (G.love or love).filesystem.getInfo(f) and f or nil
	end)

	return ok and file or nil
end

-- Under Continue: "save name - level - saved 2 h ago" from the game's own save preview (cached by the game).
local function saveInfo()
	local ok, text = pcall(function()
		local name, previewPath = campaignSave()
		local _, preview = game.getSavePreview(previewPath)
		local parts = { tostring(name) }
		local maps = G.maps
		local data = type(preview) == "table" and preview.levelID and maps and maps:getData(preview.levelID)

		if data then
			parts[#parts + 1] = data:getName()
		end

		local clock = G.os or os

		if clock and type(preview) == "table" and tonumber(preview.saveDate) then
			parts[#parts + 1] = T("saved %s", ago(clock.time() - preview.saveDate))
		end

		return table.concat(parts, " - ")
	end)

	return ok and type(text) == "string" and text or nil
end

local function canLoadMission()
	local ok, yes = pcall(function()
		return not G.SAVESLOT_MODE and (G.DEBUG_MODE or #game.gameData.completedCampaigns > 0)
	end)

	return ok and yes and mainMenu and mainMenu.openMapLoadDialog ~= nil
end

local campaign = {}

function campaign.continue()
	local file = lastSave()

	if file then
		menu.close()
		game.load(file)
	end
end

function campaign.newGame()
	menu.close()
	mainMenu:openCampaignDialog(false)
end

function campaign.loadMission()
	menu.close()
	mainMenu:openMapLoadDialog()
end

function campaign.saves()
	menu.close()
	mainMenu:openSavesMenu()
end

local function play(m)
	if m.pvp then
		pvp().play()
	elseif lastSave() then
		campaign.continue()
	elseif mainMenu then
		campaign.newGame()
	end
end

------------------------------------------------------------------------------------------------------------------
-- Play countdown, in the lobby state: cd true while it runs; when it stops, cdr says why ("go", "player": cdc
-- cancelled it, "settings": the host changed something, "blocked": cdc is why it can't start). Each screen counts
-- COUNTDOWN s from when it heard. Joiners ask the host to cancel: lcx (reliable, joiner -> host): {}.

local countdown = {} -- endsAt (this screen's clock), shown (last whole second), sig (host: settings at the start)

local function settingsSig()
	local lb, r, p = lobbyState(), COOP.rules, pvp()
	local o = p and p.opts or {}

	return table.concat({ tostring(lb.mode), tostring(lb.cp), tostring(o.mode), tostring(o.map), tostring(o.hp), tostring(o.fog),
		tostring(o.ric), tostring(o.pol), tostring(o.wins), tostring(o.rlg), tostring(o.teams), tostring(o.tdmg), tostring(lb.tmap),
		tostring(r.ff), tostring(r.outlines), tostring(r.pointers), tostring(r.lives), tostring(session.maxPlayers) }, "|")
end

function lobbyUI.countingDown()
	return lobbyState().cd == true and countdown.endsAt ~= nil
end

-- Host: why = "player" (name: who), "settings", "blocked" (name: the reason).
local function stopCountdown(why, name)
	session.setLobby({ cd = false, cdr = why, cdc = name or "" })
end

function lobbyUI.startCountdown()
	if isHost() and not inLevel() and lobbyState().cd ~= true then
		countdown.sig = settingsSig()
		session.setLobby({ cd = true, cdr = "", cdc = "" })
	end
end

function lobbyUI.cancelCountdown()
	if isHost() then
		stopCountdown("player", session.playerName(1))
	elseif session.role then
		session.send({ t = "lcx" }, true)
	end
end

session.on("lcx", function(msg)
	if isHost() and lobbyState().cd == true then
		stopCountdown("player", session.playerName(msg.n))
	end
end)

-- Every screen: start the clock, or say why it stopped. A welcome's whole lobby (patch == lobby) says nothing.
session.onLobby(function(lb, patch)
	if patch.cd == true then
		countdown.endsAt, countdown.shown = love.timer.getTime() + lobbyUI.COUNTDOWN, nil
	elseif patch.cd == false then
		countdown.endsAt = nil

		if patch == lb then
			return
		elseif lb.cdr == "go" then
			sfx("go")
		elseif lb.cdr == "player" then
			sfx("cancel")
			COOP.notify(T("%s cancelled", tostring(lb.cdc)), 4)
		elseif lb.cdr == "settings" then
			sfx("cancel")
			COOP.notify(T("Host changed the settings"), 4)
		elseif lb.cdr == "blocked" then
			sfx("cancel")
			COOP.notify(T("Can't start: %s", T(tostring(lb.cdc))), 5)
		end
	end
end)

table.insert(COOP.frameFns, function()
	if not countdown.endsAt then
		return
	elseif not session.role or inLevel() then
		countdown.endsAt = nil

		return
	end

	local left = countdown.endsAt - love.timer.getTime()
	local sec = math.ceil(left)

	if sec >= 1 and sec ~= countdown.shown then
		countdown.shown = sec
		sfx("tick")
	end

	if not isHost() then
		if left < -10 then
			countdown.endsAt = nil -- the host never said: stop showing it
		end

		return
	elseif lobbyState().cd ~= true then
		countdown.endsAt = nil

		return
	elseif settingsSig() ~= countdown.sig then
		stopCountdown("settings")

		return
	elseif left > 0 then
		return
	end

	local _, m = modeList()
	local why = blockReason(m)

	if why then
		stopCountdown("blocked", why)
	else
		stopCountdown("go")
		COOP.log.guard("lobby play", play, m)
	end
end)

------------------------------------------------------------------------------------------------------------------
-- Widgets: absolute positions (unscaled) on a parent (the frame or a scroll list's box).

local function label(parent, x, y, text, hex, font)
	local l = gui.create("Label", parent)

	l:setFont(font or "pixellari22")
	l:setText(text)
	l.coopDy = COOP.menu.centreDy(font or "pixellari22", l.font)
	l:setPos(_S(x), _S(y) + l.coopDy)
	l:setCanClick(false)
	l:setCanHover(false)

	if hex then
		l:setTextColor(rgb(hex))
	end

	return l
end

local function textW(l)
	return _US((l:getTextDimensions()))
end

-- Shortened with the game's own cut (string.cutToWidth, what Button uses) to fit maxW.
local function fit(l, text, maxW)
	if textW(l) > maxW and string.cutToWidth and l.font then
		local ok, cut = pcall(string.cutToWidth, text, l.font, _S(maxW))

		if ok and type(cut) == "string" then
			l:setText(cut)
		end
	end

	return l
end

-- Right-aligned at x + w.
local function labelRight(parent, x, y, w, text, hex, font)
	local l = label(parent, x, y, text, hex, font)

	l:setPos(_S(x + w - textW(l)), _S(y) + l.coopDy)

	return l
end

local function swatch(parent, x, y, w, h, hex)
	local p = gui.create("Panel", parent)

	p:setPos(_S(x), _S(y))
	p:setSize(w, h)
	p.drawColor = rgb(hex)
	p:setCanClick(false)
	p:setCanHover(false)
	-- A step under its siblings: panels at the same depth as text draw in no fixed order (a row highlight hid
	-- the scoreboard's numbers, a title strip the pop-up's title).
	p:addDepth(-1)

	return p
end

local function box(parent, x, y, w, h, hex)
	hex = hex or LINE
	swatch(parent, x, y, w, 2, hex)
	swatch(parent, x, y + h - 2, w, 2, hex)
	swatch(parent, x, y, 2, h, hex)
	swatch(parent, x + w - 2, y, 2, h, hex)
end

-- opts: { selected, disabled, font, h, id }
local function button(parent, x, y, w, text, fn, opts)
	opts = opts or {}

	local b = gui.create("CoopActionButton", parent)

	b:setPos(_S(x), _S(y))
	b:setSize(w, opts.h or 30)
	b:setFont(opts.font or "pixellari22")
	b:setText(opts.selected and ("> " .. text .. " <") or text)
	b.coopAction = fn
	b.coopId = opts.id

	if opts.selected and SEL_FILL then
		b.fillColor, b.blockedColor, b.blockedColorHover, b.backgroundSideColor = SEL_FILL, SEL_FILL, SEL_FILL, SEL_SIDE
	end

	if opts.disabled then
		b:setCanClick(false)
	end

	if opts.red then
		paintRed(b)
	end

	if opts.main and not opts.disabled and MAIN_FILL then
		b.fillColor, b.hoverColor, b.backgroundSideColor, b.backgroundSideColorHover = MAIN_FILL, MAIN_HOVER, MAIN_SIDE, MAIN_SIDE
	end

	return b
end

-- A click area without a look of its own (a lobby row, the pop-up's backdrop): coopFill always, coopHover under
-- the mouse ({ r, g, b, a } 0-255, the game's love takes 255-based colours).
gui.register("CoopLobbyHit", {
	draw = function(self, w, h)
		local c = self.coopHover and self:isMouseOver() and self.coopHover or self.coopFill

		if c then
			love.graphics.setColor(c[1], c[2], c[3], c[4])
			love.graphics.rectangle("fill", 0, 0, w, h)
		end
	end,
	onClick = function(self, x, y, key)
		if key == gui.mouseKeys.LEFT and self.coopAction then
			COOP.log.guard("lobby hit", self.coopAction)
		end
	end,
}, "Panel")

-- A filled circle, brighter under the mouse when it has an action.
gui.register("CoopTeamDot", {
	draw = function(self, w, h)
		local c, k = self.coopColor, self.coopAction and self:isMouseOver() and 1.3 or 1

		love.graphics.setColor(math.min(255, c[1] * k), math.min(255, c[2] * k), math.min(255, c[3] * k), 255)
		love.graphics.circle("fill", w / 2, h / 2, math.min(w, h) / 2)

		local f = self.coopFont

		if f then
			love.graphics.setFont(f)
			love.graphics.setColor(255, 255, 255, 255)
			love.graphics.print(self.coopText, math.floor((w - f:getWidth(self.coopText)) / 2 + 0.5),
				math.floor((h - f:getHeight()) / 2 + 0.5))
		end
	end,
	onClick = function(self, x, y, key)
		if key == gui.mouseKeys.LEFT and self.coopAction then
			COOP.log.guard("team dot", self.coopAction)
		end
	end,
}, "Panel")

-- A 24-unit team dot with its number. fn: clicked (nil: just shows the team).
local function teamDot(parent, x, y, team, hex, fn, id)
	local d = gui.create("CoopTeamDot", parent)
	local r, g, b = hex:match("^#(%x%x)(%x%x)(%x%x)$")

	d:setPos(_S(x), _S(y))
	d:setSize(24, 24)
	d.coopColor = { tonumber(r, 16), tonumber(g, 16), tonumber(b, 16) }
	d.coopAction, d.coopId = fn, id
	d:setCanClick(fn ~= nil)

	-- The font of an 18 label (scaled like the rest of the window); the dot prints the number itself, centred.
	local l = label(parent, 0, 0, "", WHITE, "pixellari18")

	d.coopFont, d.coopText = l.font, tostring(team)
	l:kill()

	return d
end

local function hitArea(parent, x, y, w, h, fn, fill, hover)
	local p = gui.create("CoopLobbyHit", parent)

	p:setPos(_S(x), _S(y))
	p:setSize(w, h)
	p.coopAction, p.coopFill, p.coopHover = fn, fill, hover

	return p
end

-- The game's slider (engine Slider + the game's skin: the options menu's volume / FOV bars) with our value text
-- centred on the bar. Dragging only redraws it; the value is applied once on release (mouse up, arrow key,
-- d-pad), because applying it changes the lobby and rebuilds the window, which would end the drag.
gui.register("CoopLobbySlider", {
	formatText = function(self, v)
		if self.coopFormat then
			if self.value then
				self:setText(self.coopFormat(self.value))
			end

			return
		end

		return self.baseClass.formatText(self, v)
	end,
	onRelease = function(self, ...)
		local base = self.baseClass.onRelease
		local r = base and base(self, ...)

		if self.coopCommit and self.value ~= nil and self.value ~= self.coopCommitted then
			self.coopCommitted = self.value
			COOP.log.guard("lobby slider", self.coopCommit, self.value)
		end

		return r
	end,
}, "Slider") -- not on CoopSlider: its methods call self.baseClass, which from a subclass would be itself

-- lo..hi whole steps; fmt(v) is the text on the bar, commit(v) applies it. Returns the y under it.
local function slider(parent, x, y, w, lo, hi, value, fmt, commit, enabled, id)
	local sl = gui.create("CoopLobbySlider", parent)

	sl:setPos(_S(x), _S(y))
	sl:setSize(w, 30)
	sl:setFont("pixellari20")
	sl.coopFormat = fmt
	sl:setBaseText("SLIDER_VALUE")
	sl.coopSilent = true
	sl:setMinMax(lo, hi)
	sl:setValue(math.max(lo, math.min(hi, math.floor((tonumber(value) or lo) + 0.5))))
	sl.coopSilent = false
	sl.coopCommitted, sl.coopCommit, sl.coopId = sl.value, commit, id

	if not enabled then
		sl:setCanClick(false)
	end

	return y + 38, sl
end

-- A text link ("See all maps"): underlined pixel text in the link colour, white on hover, not a button.
local LINK, LINK_HOVER = "#8cdceb", WHITE

gui.register("CoopLobbyLink", {
	think = function(self, ...)
		local base = self.baseClass.think
		local r = base and base(self, ...)
		local over = self:isMouseOver() and true or false

		if over ~= self.coopOver then
			local hex = over and LINK_HOVER or self.coopColor or LINK

			self.coopOver = over
			self:setTextColor(rgb(hex))

			if self.coopLine then
				self.coopLine.drawColor = rgb(hex)
			end
		end

		return r
	end,
	onClick = function(self, x, y, key)
		if key == gui.mouseKeys.LEFT and self.coopAction then
			COOP.log.guard("lobby link", self.coopAction)
		end
	end,
}, "Label")

local function link(parent, x, y, text, fn, opts)
	opts = opts or {}

	local l = gui.create("CoopLobbyLink", parent)

	l:setFont(opts.font or "pixellari18")
	l:setText(text)

	local dy = COOP.menu.centreDy(opts.font or "pixellari18", l.font)

	l:setPos(_S(x), _S(y) + dy)
	l:setTextColor(rgb(opts.color or LINK))
	l.coopAction, l.coopId, l.coopColor = fn, opts.id, opts.color

	local w, h = l:getTextDimensions()

	if opts.right then -- x is the right edge
		x = x - _US(w)
		l:setPos(_S(x), _S(y) + dy)
	end

	l:setSize(w, h + _S(4)) -- the hover area takes the underline too
	l.coopLine = swatch(parent, x, y + _US(h + dy) + 1, _US(w), 2, opts.color or LINK)

	return l
end

-- The lobby chat's input: Enter sends through chat.lua (the same conversation as in a level) and keeps the keyboard;
-- the game's TextBox lets go of it on Enter (engine/gui/textbox.lua think), so that think is skipped while Enter
-- is down.
gui.register("CoopLobbyChatBox", {
	think = function(self, ...)
		if self:isSelected() and love.keyboard.isDown("return", "kpenter") then
			if not self.coopHeld then
				local s = self:getText()

				self.coopHeld = true
				self:setText("")
				lobbyUI.chatDraft = ""

				if s ~= "" and COOP.chat then
					COOP.log.guard("lobby chat", COOP.chat.say, s)
				end
			end

			return
		end

		self.coopHeld = nil

		return self.baseClass.think(self, ...)
	end,
}, "TextBox")

-- "typing" for the others' lobby rows while the chat box has the keyboard (session.setActivity, throttled there).
-- Checked once a frame on the current window's box, never mid-build: build() deselects the old box before it
-- reselects the new one, and a status read in between flipped "typing" off and on, which rebuilt the window every
-- frame and froze the game (Tim 2026-11-18: clicking the lobby chat).
table.insert(COOP.frameFns, function()
	local f = menu.frame
	local b = f and f:isValid() and f.coopBoxes and f.coopBoxes.chat
	local now = b and b:isValid() and b:isSelected() and true or false

	if now ~= (lobbyUI.typingSent or false) then
		lobbyUI.typingSent = now
		try(session, "setActivity", now and "typing" or nil)
	end
end)

-- Wrapped text, one Label per line; returns the y under it.
local function paragraph(parent, x, y, w, text, hex, font)
	font = font or "pixellari18"

	local probe = gui.create("Label", parent)
	local line = ""

	probe:setFont(font)

	local function flush()
		if line ~= "" then
			label(parent, x, y, line, hex, font)
			y = y + 20
			line = ""
		end
	end

	for word in tostring(text):gmatch("%S+") do
		local try = line == "" and word or (line .. " " .. word)

		probe:setText(try)

		if textW(probe) > w and line ~= "" then
			flush()
			line = word
		else
			line = try
		end
	end

	flush()
	probe:kill()

	return y
end

local function heading(parent, x, y, text)
	label(parent, x, y, T(text):upper(), HEAD, "pixellari18")

	return y + 24
end

-- A scrolling list (the game's ScrollbarPanel, as menuUI's ui.scroll) at x/top, w wide, at most maxH tall.
-- fill(box) adds rows to box and returns their height. The scroll position survives rebuilds under key.
local function scrollList(frame, x, top, w, maxH, key, fill)
	local sp = gui.create("ScrollbarPanel", frame)
	local inner = gui.create("Panel")

	inner.shouldDraw = false
	sp:addItem(inner)

	local h = math.max(1, fill(inner))
	local vis = math.min(h, maxH)

	inner:setSize(w, h)
	sp:setAdjustElementSize(false)
	sp:setAdjustElementPosition(true)
	sp:setSpacing(0)

	local build = sp.buildActiveObjectList

	function sp.buildActiveObjectList(self, ...)
		build(self, ...)
		self.queuedLayoutPerform = true
	end

	sp:buttonSizes(10)
	sp:setPos(_S(x), _S(top))
	sp:setSize(w, vis)
	frame.coopLists = (frame.coopLists or 0) + 1
	sp:addDepth(100 * frame.coopLists)
	sp:scroll(menuUI.scrollAt[key] or 0, true, true)
	frame.coopScroll = frame.coopScroll or {}
	frame.coopScroll[key] = sp

	return sp, vis
end

------------------------------------------------------------------------------------------------------------------
-- Rebuild trigger: the window rebuilds (flicker-free, menu.detach/menu.show) when this changes. Names, colours and
-- pings are updated in place by the frame's think (a rebuild would take the hovered button away).

local friendsSig, friendsAt = "", -100

local function friendsKey()
	local now = love.timer.getTime()
	local st = steam()

	if not (isHost() and st.available) or now - friendsAt < lobbyUI.FRIENDS_EVERY then
		return friendsSig
	end

	friendsAt = now

	local ok, sig = pcall(function()
		local parts = {}

		for _, f in ipairs(st.friendsInGame()) do
			local info = st.friendLobbyInfo and st.friendLobbyInfo(f.id)

			parts[#parts + 1] = f.key .. (f.hosting and "h" or "") .. (type(info) == "table"
				and (tostring(info.mode) .. tostring(info.n) .. tostring(info.max)) or "")
		end

		return table.concat(parts, ",")
	end)

	friendsSig = ok and sig or friendsSig

	return friendsSig
end

local LOBBY_KEYS = { "mode", "modeLabel", "cp", "map", "mapLabel", "hp", "fog", "ric", "pol", "wins", "teams", "tdmg", "tmap", "open", "public", "cd",
	"lastMode", "lastMap", "lastWin", "lastA", "lastB", "resultId" }

local function lobbyKey()
	local lb, r, p = lobbyState(), COOP.rules, pvp()
	local parts = { tostring(session.role), tostring(session.state), tostring(session.maxPlayers), tostring(inLevel()),
		tostring(lobbyUI.view), tostring(isPublic()), tostring(armedKick()), tostring(r.ff), tostring(r.outlines),
		tostring(r.pointers), tostring(r.lives), tostring(COOP.mods and COOP.mods.count and COOP.mods.count()), tostring(COOP.mods and COOP.mods.hostDiff ~= nil),
		tostring(lobbyUI.mapFilter), tostring(lobbyUI.friendFilter), tostring(lobbyUI.popup), tostring(lobbyUI.showingResult()),
		tostring(lobbyUI.endArmed and love.timer.getTime() - lobbyUI.endArmed < 4) }

	for _, k in ipairs(LOBBY_KEYS) do
		parts[#parts + 1] = tostring(lb[k])
	end

	for n = 1, COOP.MAX_PLAYERS do
		parts[#parts + 1] = (session.roster[n] or session.lost and session.lost[n]) and (statusText(n) .. tostring(isMuted(n))) or "-"
	end

	-- In a level (PVP): the round and scores on NOW PLAYING, the queued next match, Back to lobby after this round.
	if p and inLevel() then
		local live = try(p, "liveInfo")

		if type(live) == "table" then
			parts[#parts + 1] = tostring(live.round) .. tostring(live.mapLabel)

			for _, s in ipairs(type(live.scores) == "table" and live.scores or {}) do
				parts[#parts + 1] = tostring(s.n) .. ":" .. tostring(s.wins)
			end
		end

		parts[#parts + 1] = tostring(p.backToLobbyAfterRound) .. tostring(try(p, "nextDiffers"))
	end

	for _, pe in ipairs(pendingList()) do
		parts[#parts + 1] = tostring(pe.key)
	end

	-- PVP: the host's options and the joiners' version/custom-map answers ("pver": shared maps, "Can't start").
	if p then
		local o = p.opts or {}

		parts[#parts + 1] = table.concat({ tostring(o.mode), tostring(o.map), tostring(o.hp), tostring(o.fog), tostring(o.ric),
			tostring(o.pol), tostring(o.wins), tostring(o.rlg), tostring(o.teams), tostring(o.tdmg), tostring(p.match) }, "/")

		for n, v in pairs(p.vers or {}) do
			parts[#parts + 1] = tostring(n) .. "=" .. tostring(v)
		end

		for n, maps in pairs(p.peerMaps or {}) do
			local c = 0

			for _ in pairs(type(maps) == "table" and maps or {}) do
				c = c + 1
			end

			parts[#parts + 1] = tostring(n) .. "#" .. c
		end
	end

	for n, have in pairs(lobbyUI.peerCps) do
		parts[#parts + 1] = tostring(n) .. "cp" .. tostring(have[lobbyState().cp] == true)
	end

	parts[#parts + 1] = friendsKey()

	return table.concat(parts, "|")
end

------------------------------------------------------------------------------------------------------------------
-- The frame: rebuilds itself, updates names/colours/pings/timer in place, closes with the pause menu.

local build

local function pingHex(ms)
	return ms < lobbyUI.PING_OK and GREEN or ms < lobbyUI.PING_BAD and GOLD or RED
end

local function updatePing(row, n)
	local ms = row.ping and pingOf(n)
	local text = ms and T("%d ms", ms) or ""

	if row.ping and text ~= row.ping.text then
		local l = row.ping.label

		row.ping.text = text
		l:setText(text)
		l:setTextColor(rgb(ms and pingHex(ms) or GREY))
		l:setPos(_S(row.ping.right - textW(l)), _S(row.ping.y))
	end
end

local function updateCountdown(cd)
	local left = countdown.endsAt and math.max(1, math.ceil(countdown.endsAt - love.timer.getTime())) or 0
	local text = T("Starting %s in %d...", cd.where, left)

	if text ~= cd.text then
		cd.text = text
		cd.label:setText(text)
	end
end

-- Word wrap into lines no wider than w (the first firstW); a word wider than a line is cut.
local function wrapText(probe, text, firstW, w)
	local out, line, limit = {}, "", firstW

	local function flush()
		if line ~= "" then
			probe:setText(line)

			if textW(probe) > limit then
				fit(probe, line, limit)
				line = probe:getText() or line
			end

			out[#out + 1] = line
			line, limit = "", w
		end
	end

	for word in tostring(text):gmatch("%S+") do
		local try = line == "" and word or (line .. " " .. word)

		probe:setText(try)

		if textW(probe) > limit and line ~= "" then
			flush()
			line = word
		else
			line = try
		end
	end

	flush()

	return out
end

-- The lobby chat's lines (chat.lua's history, newest at the bottom): the name in the player's colour, system lines
-- (joined, left) in gold.
local function updateChat(fc)
	local lines = COOP.chat and COOP.chat.debugLines() or {}
	local sig = #lines .. tostring(lines[#lines])

	if sig == fc.sig then
		return
	end

	fc.sig = sig

	local rows = {}

	for i = #lines, 1, -1 do
		if #rows >= #fc.rows then
			break
		end

		local l = lines[i]
		local name = l.name and (tostring(l.name) .. ": ") or ""

		fc.probe:setText(name)

		local nameW = name ~= "" and textW(fc.probe) or 0
		local parts = wrapText(fc.probe, l.s, fc.w - nameW, fc.w)

		for j = #parts, 1, -1 do
			table.insert(rows, 1, { name = j == 1 and name or "", nameHex = l.bright, text = parts[j], hex = l.name and WHITE or GOLD,
				x = j == 1 and nameW or 0 })
		end
	end

	-- The oldest message's first lines go when it doesn't fit whole.
	while #rows > #fc.rows do
		table.remove(rows, 1)
	end

	for i, slot in ipairs(fc.rows) do
		local r = rows[i - (#fc.rows - #rows)]

		slot.name:setText(r and r.name or "")
		slot.name:setTextColor(rgb(r and r.nameHex or WHITE))
		slot.text:setText(r and r.text or "")
		slot.text:setTextColor(rgb(r and r.hex or WHITE))
		slot.text:setPos(_S(fc.x + (r and r.x or 0)), _S(slot.y))
	end
	fc.probe:setText("") -- it only measures
end

gui.register("CoopLobbyFrame", {
	think = function(self, ...)
		local base = self.baseClass.think
		local r = base and base(self, ...)

		if menu.frame ~= self then
			return r
		end

		if self.coopInLevel ~= inLevel() or (inLevel() and not (mainMenu and mainMenu.ingameMenuCreated)) then
			-- A level loaded under the lobby, or the pause menu closed under the Players window.
			menu.close()
		elseif self.coopKey ~= lobbyKey() and not love.mouse.isDown(1) then
			-- Not while the mouse is held: a rebuild ends a slider drag (Name and colour's sliders apply live).
			COOP.log.guard("lobby refresh", build)
		elseif self.coopConnect then
			local now = love.timer.getTime()
			local text = T("Waiting for an answer%-3s  %d s%s", string.rep(".", math.floor((now - (session.joinStartedAt or now)) * 2) % 4),
				now - (session.joinStartedAt or now), "")

			if session.state == "approval" then
				text = T("%d s left", math.max(0, (session.APPROVAL_WAIT or 120) - (now - (session.approvalAt or now))))
			end

			if text ~= self.coopConnectText then
				self.coopConnectText = text
				self.coopConnect:setText(text)
			end
		else
			for n, row in pairs(self.coopRows or {}) do
				local e = session.roster[n]

				if e then
					local text = rowName(n, e)

					if text ~= row.text then
						row.text = text
						row.label:setText(text)
						fit(row.label, text, row.maxW)
					end

					local c = rowColor(n)

					row.swatch.coopFallback, row.swatch.coopBorder = c, c
					row.swatch.coopKey = session.playerSteamId and session.playerSteamId(n) or nil
					updatePing(row, n)
				end
			end

			if self.coopCountdown then
				updateCountdown(self.coopCountdown)
			end

			if self.coopChat then
				updateChat(self.coopChat)
			end
		end

		return r
	end,
}, "Frame")

-- A frame through menuUI.panel (detach, title, font, depth; finish = size, centre, show in the old one's place).
local function newPanel(title, width)
	local ui = menuUI.panel(title, { class = "CoopLobbyFrame", width = width })

	ui.frame.coopLobby = true
	ui.frame.coopInLevel = inLevel()

	return ui
end

local function finish(ui, h)
	if h then
		ui.y = h - 5
	end

	ui.finish()
	ui.frame.coopKey = lobbyKey()
end

------------------------------------------------------------------------------------------------------------------
-- Small windows: connecting / waiting for approval, and no session.

local function waitingView()
	-- Find game's waiting screen (coop/menu_find.lua) when it's there: it comes back here once let in.
	if COOP.findUI and COOP.findUI.openWaiting then
		COOP.findUI.openWaiting()

		return
	end

	local ui = newPanel("Multiplayer")
	local info = type(session.joinInfo) == "table" and session.joinInfo or nil

	if session.state == "approval" then
		ui.paragraph("Waiting for the host to let you in...", GOLD)
	else
		ui.paragraph(T("Attempting to connect to %s", tostring(session.joinLabel or T("the host"))), GOLD)
	end

	-- What the host's lobby is set to (session.lobbySummary in the host's "wait" answer), when it came.
	if info and (info.modeLabel or info.mapLabel) then
		ui.paragraph(T("Up next: %s on %s", T(tostring(info.modeLabel or "Campaign")), T(tostring(info.mapLabel or "Random"))), GREY)
	end

	ui.frame.coopConnect = ui.label("", 10, GREY, "pixellari18")
	ui.row(34)
	ui.button("Cancel", 10, ui.W - 20, function()
		session.leave("left")
		build()
	end).coopId = "lobbyCancel"
	ui.row()
	finish(ui)
end

local function offlineView()
	local ui = newPanel("Multiplayer")
	local st = steam()

	if session.REASONS and session.REASONS[session.stateReason] then
		ui.paragraph(session.reasonText(session.stateReason), RED)
	elseif session.stateReason and session.stateReason ~= "left" and session.stateReason ~= "cancelled" then
		ui.paragraph(T(session.wasIn and "Disconnected: %s" or "Couldn't connect: %s", T(tostring(session.stateReason))), RED)
	else
		ui.paragraph("You're not in a session.", GREY)
	end

	if st.available then
		ui.button("Host for friends", 10, ui.W - 20, function()
			lobbyUI.open({ host = true })
		end).coopId = "lobbyHost"
		ui.row()
	else
		ui.paragraph("Steam isn't running, so online play is unavailable. Start Steam and restart the game.", RED)
	end

	if COOP.findUI and COOP.findUI.open then
		ui.button("Find game", 10, ui.W - 20, COOP.findUI.open)
		ui.row()
	end

	if COOP.DEBUG and COOP.log.visible then -- F8: local test buttons, as the old window had
		ui.buttonRow({
			{ "Host (local test)", function()
				session.host("enet", { maxPlayers = COOP.settings.maxPlayers })
				build()
			end },
			{ "Join localhost", function()
				session.join("enet", "127.0.0.1:" .. COOP.net.transport.PORT, "localhost")
				build()
			end },
		})
	end

	ui.button("Close", 10, ui.W - 20, menu.close)
	ui.row()
	finish(ui)
end

------------------------------------------------------------------------------------------------------------------
-- The lobby window.

-- "you" (Name and colour) is menu_mp.lua's screen; its Back, X and Esc go to menu.open(), which routes here.
local function openYou()
	menu.open("you")
end

-- A PVP English label (mode, map) in this screen's language: PVP's table first, then co-op's.
local function trPvp(s)
	local p = pvp()
	local PT = p and p.S and p.S.T
	local ok, t = pcall(function()
		return PT and PT(s) or s
	end)

	return ok and t ~= s and t or T(s)
end

lobbyUI.trPvp = trPvp

-- The scoreboard after a PVP match (pvp.lastResult, stored on every machine; the lobby key resultId tells the
-- screens). Matches don't end in the lobby (PVP's own match-end screen has Rematch / Next map / Back to lobby):
-- this shows when the party comes back to the lobby after one. It stays until something is picked (mode, map, Back to setup, Rematch) or the host changes the mode or
-- map, which closes it on the joiners' screens too.
local function lastResult()
	local p = pvp()
	local r = p and p.lastResult

	return type(r) == "table" and type(r.players) == "table" and r or nil
end

local function resultSig()
	local lb = lobbyState()

	return tostring(lb.mode) .. "|" .. tostring(lb.map)
end

function lobbyUI.showingResult()
	local id = lobbyState().resultId

	if id == nil or inLevel() or not lastResult() then
		return false
	elseif lobbyUI.resultFor ~= id then
		lobbyUI.resultFor, lobbyUI.resultSig, lobbyUI.resultClosed = id, resultSig(), false
	elseif resultSig() ~= lobbyUI.resultSig then
		lobbyUI.resultClosed = true
	end

	return not lobbyUI.resultClosed
end

function lobbyUI.closeResult()
	lobbyUI.resultFor, lobbyUI.resultSig, lobbyUI.resultClosed = lobbyState().resultId, resultSig(), true
end

local function statusLine()
	local host = session.roster[1] and session.roster[1].name or session.joinLabel or T("the host")
	local p = pvp()

	if inLevel() then
		-- "Gunfight on PVP Tiles, round 3" from PVP's live match info, when there is a match.
		local live = p and try(p, "liveInfo")
		local what

		if type(live) == "table" and live.modeLabel then
			what = live.mapLabel and T("%s on %s", trPvp(live.modeLabel), trPvp(live.mapLabel)) or trPvp(live.modeLabel)

			if tonumber(live.round) then
				what = T("%s, round %d", what, live.round)
			end
		end

		if isHost() then
			return GREEN, what and T("In game - %s. Friends who join now come straight to you.", what)
				or T("In game - friends who join now come straight to you.")
		end

		return GREEN, what and T("In game with %s - %s.", host, what) or T("In game with %s.", host)
	elseif lobbyUI.showingResult() then
		return GOLD, isHost() and T("Match over - everyone is back in the lobby. Rematch, change the map, or pick another mode.")
			or T("Match over - everyone is back in the lobby. The host picks what's next.")
	elseif isHost() then
		if not p then -- campaign-only (5b): nothing to pick but the rules
			return GOLD, isPublic() and T("Hosting - public game. Press Play when everyone is in. Anyone can find it under Find game.")
				or T("Hosting - friends only. Press Play when everyone is in. Friends can join from Steam or with your code.")
		elseif isPublic() then
			return GOLD, T("Hosting - public game. Pick a mode and a map, then press Play. Anyone can find it under Find game.")
		end

		return GOLD, T("Hosting - friends only. Pick a mode and a map, then press Play. Friends can join from Steam or with your code.")
	end

	return GOLD, T("Connected to %s's lobby. The host picks the mode and map; the match starts when they press Play.", host)
end

-- Top-right: Make public / Friends only, Anyone can join (public only), Leave session. Returns their left edge.
-- Find game is the main menu's Join game (coop/menu.lua).
local function topButtons(frame, W)
	local list = {}

	if isHost() and session.kind == "steam" and netLobby() then
		local pub = isPublic()

		list[#list + 1] = { pub and T("Friends only") or T("Make public"), function()
			setPublic(not pub)
		end, "lobbyPublic" }

		if pub then
			list[#list + 1] = { T("Anyone can join: %s", onOff(session.lobby.open == true)), function()
				setOpen(session.lobby.open ~= true)
			end, "lobbyOpen" }
		end
	end

	list[#list + 1] = { T("Leave session"), function()
		session.leave("left")
		menu.close()
	end, "leave" }

	local x = W - 12
	local probe = gui.create("Label", frame)

	probe:setFont("pixellari22")

	for i = #list, 1, -1 do
		probe:setText(list[i][1])

		local w = math.max(110, math.ceil(textW(probe)) + 28)

		x = x - w
		button(frame, x, 40, w, list[i][1], list[i][2], { id = list[i][3], h = 34 })
		x = x - 6
	end

	probe:kill()

	return x
end

local GROUP = "#6fb8c8" -- the Co-op / PVP group headings in the mode column

-- Left column (PVP mod only): the modes, Co-op then PVP with a divider. Host in the main menu picks; everyone
-- else sees the host's choice, dimmed.
local function modeColumn(frame, x, y, w, canPick)
	local list, sel = modeList()

	-- The host in a level can't switch either: the mode is the one being played.
	local title = canPick and "Mode" or isHost() and "Mode (locked in game)" or "Mode (host picks)"
	local group

	fit(label(frame, x, y, T(title):upper(), HEAD, "pixellari18"), T(title):upper(), w)
	y = y + 24

	for _, m in ipairs(list) do
		local g = m.pvp and "PVP" or "Co-op"

		if g ~= group then
			if group then
				swatch(frame, x, y, w, 2, LINE)
				y = y + 10
			end

			group = g
			label(frame, x, y, T(g):upper(), canPick and GROUP or DIM, "pixellari16")
			y = y + 20
		end

		local on = m == sel
		local h = 50
		local b = button(frame, x, y, w, "", function()
			pickMode(m)
		end, { h = h, disabled = not canPick, id = "mode_" .. m.id })

		if on and SEL_FILL then
			b.fillColor, b.blockedColor, b.blockedColorHover, b.backgroundSideColor = SEL_FILL, SEL_FILL, SEL_FILL, SEL_SIDE
		end

		local text = on and ("> " .. m.label .. " <") or m.label
		local tagW = 0

		if m.tag then
			tagW = textW(labelRight(b, 0, 9, w - 8, m.tag, canPick and GOLD or DIM, "pixellari16")) + 8
		end

		fit(label(b, 12, 5, text, canPick and WHITE or (on and WHITE or GREY), "pixellari22"), text, w - 20 - tagW)

		if m.sub then
			label(b, 12, 29, m.sub, canPick and GREY or DIM, "pixellari16")
		end

		y = y + h + 6
	end

	return sel, y
end

-- One row of choices (lives): { { text, value } }, the current one selected. Each button is as wide as its text
-- ("> Dead = dead <") plus an even share of the room left.
local function choiceRow(frame, x, y, w, options, current, pick, enabled, id)
	local gap, font = 4, #options > 4 and "pixellari18" or "pixellari22"
	local probe = gui.create("Label", frame)
	local ws, total = {}, gap * (#options - 1)

	probe:setFont(font)

	for i, o in ipairs(options) do
		probe:setText(o[2] == current and ("> " .. o[1] .. " <") or o[1])
		ws[i] = math.ceil(textW(probe)) + 12
		total = total + ws[i]
	end

	probe:kill()

	local extra = (w - total) / #options

	for i, o in ipairs(options) do
		local bw = math.max(20, ws[i] + extra)

		button(frame, x, y, bw, o[1], function()
			pick(o[2])
		end, { selected = o[2] == current, disabled = not enabled, font = font, id = id .. tostring(o[2]) })
		x = x + bw + gap
	end

	return y + 36
end

-- Max players: the game's slider, 2-8. Below the players already in it snaps back up.
local function maxPlayersRow(frame, x, y, w, enabled)
	y = heading(frame, x, y, "Max players")

	return (slider(frame, x, y, w, 2, COOP.MAX_PLAYERS, session.maxPlayers, function(v)
		return T("%d players", v)
	end, function(v)
		v = math.max(v, count(), 2)
		COOP.settings.maxPlayers = v
		session.maxPlayers = v
		menu.rulesChanged()
		lobbyUI.refresh()
	end, enabled, "max"))
end

-- Health 1x-3x in 0.5 steps: the slider counts half steps (2-6).
local function healthRow(frame, x, y, w, o, enabled, title)
	local p = pvp()

	y = heading(frame, x, y, title or "Health")

	return (slider(frame, x, y, w, 2, 6, (tonumber(o.hp) or 1) * 2, function(v)
		return healthText(v / 2)
	end, function(v)
		try(p, "setOption", "hp", v / 2)
	end, enabled, "hp"))
end

-- Wins to win the match, 1-10 (PVP builds that have pvp.opts.wins).
local function winsRow(frame, x, y, w, o, enabled, title)
	local p, wins = pvp(), winsOf(o)

	if not wins then
		return y
	end

	y = heading(frame, x, y, title or "Wins")

	return (slider(frame, x, y, w, 1, 10, wins, function(v)
		return T("First to %d", v)
	end, function(v)
		try(p, "setOption", "wins", v)
	end, enabled, "wins"))
end

-- A toggle button: "Fog of War: on".
local function toggle(frame, x, y, w, text, on, set, enabled, id)
	button(frame, x, y, w, T("%s: %s", T(text), onOff(on)), function()
		set(not on)
	end, { disabled = not enabled, id = id })

	return y + 36
end

local function modifiers(frame, x, y, w, o, title)
	local p = pvp()

	y = heading(frame, x, y, title or "Modifiers")
	y = toggle(frame, x, y, w, "Fog of War", o.fog, function(v) p.setOption("fog", v) end, true, "fog")
	y = toggle(frame, x, y, w, "Ricochet party", o.ric, function(v) p.setOption("ric", v) end, true, "ric")

	y = toggle(frame, x, y, w, "Player outlines", o.pol, function(v) p.setOption("pol", v) end, true, "pol")

	-- Teams (PVP builds with pvp.snapTeams): one button cycles off, 2, 3, 4. Team damage only with teams on. Shuffle
	-- only between matches: the team map is live, a match uses it as it is.
	if not p.snapTeams then
		return y
	end

	local tn = p.snapTeams(o.teams)

	button(frame, x, y, w, tn > 0 and T("Teams: %d", tn) or T("Teams: off"), function()
		p.setOption("teams", tn == 0 and 2 or tn < 4 and tn + 1 or 0)
	end, { id = "teams" })
	y = y + 36

	if tn == 0 then
		return y
	end

	y = toggle(frame, x, y, w, "Team damage", o.tdmg ~= false, function(v) p.setOption("tdmg", v) end, true, "tdmg")

	if not p.match then
		button(frame, x, y, w, T("Shuffle teams"), function()
			p.shuffleTeams()
		end, { id = "shuffleTeams" })
		y = y + 36
	end

	return y
end

-- Roguelike's starting weapons (PVP's RL_GUNS): a toggle each, at least one stays on. One allowed: nobody picks.
local function gunsRow(frame, x, y, w, o)
	local p = pvp()
	local guns = p and p.RL_GUNS

	if not (guns and o.mode == "roguelike") then
		return y
	end

	local on = {}

	for id in tostring(o.rlg or "rogue"):gmatch("[^,]+") do
		on[id] = true
	end

	y = heading(frame, x, y, "Starting weapons")

	local per, gap = 3, 4
	local bw = (w - gap * (per - 1)) / per

	for i, g in ipairs(guns) do
		local col, row = (i - 1) % per, math.floor((i - 1) / per)
		local short = g.id == "rogue" and "Pistol" or g.name

		button(frame, x + col * (bw + gap), y + row * 27, bw, T(short), function()
			local list = {}

			for _, h in ipairs(guns) do
				if (h.id == g.id) ~= (on[h.id] == true) then
					list[#list + 1] = h.id
				end
			end

			if #list > 0 then
				try(p, "setOption", "rlg", table.concat(list, ","))
			end
		end, { selected = on[g.id], h = 24, font = "pixellari16", id = "gun_" .. g.id })
	end

	return y + math.ceil(#guns / per) * 27 - 4
end

-- Read-only rows for joiners and in a level: "Map    Police Precinct".
local function infoRows(frame, x, y, rows)
	for _, r in ipairs(rows) do
		label(frame, x, y, T(r[1]), GREY, "pixellari20")
		label(frame, x + 170, y, r[2], WHITE, "pixellari20")
		y = y + 28
	end

	return y
end

local function pvpInfoRows(o, noMax)
	local rows = { { "Map", mapLabel() }, { "Health", healthText(o.hp) } }
	local wins = winsOf(o)

	if wins then
		rows[#rows + 1] = { "Wins", T("First to %d", wins) }
	end

	rows[#rows + 1] = { "Fog of War", onOff(o.fog) }
	rows[#rows + 1] = { "Ricochet party", onOff(o.ric) }
	rows[#rows + 1] = { "Player outlines", onOff(o.pol) }

	if (tonumber(o.teams) or 0) >= 2 then
		rows[#rows + 1] = { "Teams", tostring(o.teams) }
		rows[#rows + 1] = { "Team damage", onOff(o.tdmg ~= false) }
	end

	if not noMax then
		rows[#rows + 1] = { "Max players", tostring(session.maxPlayers) }
	end

	return rows
end

local function campaignInfoRows()
	local r = rulesOf()

	return {
		{ "Lives", livesText(r.lives) },
		{ "Friendly fire", onOff(r.ff) },
		{ "Outlines", onOff(r.outlines) },
		{ "Indicator", onOff(r.pointers) },
		{ "Max players", tostring(session.maxPlayers) },
	}
end

--@iv2 start
-- The map shortlist: Random and the next few, with the selected one always in it.
local function shortlist(choices, selected)
	local out, has = {}, false

	for i = 1, math.min(lobbyUI.MAP_SHORTLIST, #choices) do
		out[i] = choices[i]
		has = has or choices[i].id == selected
	end

	if not has then
		for _, c in ipairs(choices) do
			if c.id == selected then
				out[#out] = c
			end
		end
	end

	return out
end

--@iv2 end
-- pvp.mapChoices' source: "built-in", "by <author>", "workshop", "local".
local SOURCE_TEXT = { ["built-in"] = "built-in", workshop = "workshop", ["local"] = "local" }

local function sourceText(c)
	local s = type(c.source) == "string" and c.source or ""
	local by = s:match("^by (.+)$")

	if by then
		return T("by %s", by)
	end

	return s ~= "" and T(SOURCE_TEXT[s] or s) or nil
end

-- text cut to maxW in font (the game's cut, as fit()).
local function cutTo(parent, text, font, maxW)
	local probe = label(parent, 0, 0, text, nil, font)

	fit(probe, text, maxW)

	local out = probe:getText() or text

	probe:kill()

	return out
end

-- A map row: the name centred, the source tag right-aligned in it (design 5a).
local function mapButton(parent, x, y, w, c, selected)
	local p = pvp()
	local on = c.id == selected
	local b = button(parent, x, y, w, "", function()
		lobbyUI.closeResult()
		p.setOption("map", c.id)
		lobbyUI.view = nil
	end, { selected = on, disabled = not c.shared, font = "pixellari20", id = "map_" .. c.id })
	local tag, tagW = sourceText(c), 0

	if tag then
		local l = label(b, 0, 8, tag, c.shared and GREY or DIM, "pixellari16")

		tagW = textW(l) + 10
		l:setPos(_S(w - tagW), _S(8))
	end

	local text = cutTo(parent, tostring(c.label), "pixellari20", w - 2 * tagW - (on and 44 or 16))

	b:setText(on and ("> " .. text .. " <") or text)

	return b
end

-- "Last: Gunfight on PVP Tiles - Mara won 5-3" (pvp.publishLast's fields), nil before the first match. lb: a lobby
-- table (default: this session's; menu_ended.lua passes the ended session's).
local function lastText(lb)
	lb = lb or lobbyState()

	if type(lb.lastMode) ~= "string" or lb.lastMode == "" then
		return nil
	end

	local what = lb.lastMap ~= "" and lb.lastMap ~= nil and T("%s on %s", trPvp(lb.lastMode), trPvp(tostring(lb.lastMap)))
		or trPvp(lb.lastMode)
	local a, b = tonumber(lb.lastA) or 0, tonumber(lb.lastB) or 0
	local how

	if type(lb.lastWin) == "string" and lb.lastWin ~= "" then
		if lb.lastScore == false then
			how = T("%s won", lb.lastWin)
		else
			how = T(lb.lastDone and "%s won %d-%d" or "%s led %d-%d", lb.lastWin, a, b)
		end
	elseif a > 0 then
		how = T("tied %d-%d", a, b)
	end

	return how and T("Last: %s - %s", what, how) or T("Last: %s", what)
end

lobbyUI.lastText = lastText

-- The full map list (See all maps): replaces the card's content until a map or Back is picked.
--@iv2 start
local function allMaps(frame, x, y, w, bottom, o)
	local p = pvp()
	local half = math.floor((w - 16) / 2)
	local ok, choices = pcall(p.mapChoices)

	y = heading(frame, x, y, "All maps")

	-- Filter as you type: every edit rebuilds the window (lobbyKey), build() gives the new box the keyboard.
--@iv2 end
--@iv3 start
-- The search box and every map in one scroll list, a small title above each kind (pvp.mapChoices' group). listBottom:
-- where the list stops. Filter as you type: every edit rebuilds the window (lobbyKey), build() gives the new box
-- the keyboard. Scroll key "lobbyMaps" keeps the list where it was across rebuilds.
local function mapList(frame, x, y, w, listBottom, o)
	local p = pvp()
	local ok, choices = pcall(p.mapChoices)
--@iv3 end
	local find = gui.create("CoopTextBox", frame)
	local want = (lobbyUI.mapFilter or ""):lower()

	find:setPos(_S(x), _S(y))
	find:setSize(w, 30)
	find:setFont("pixellari20")
	find:setMaxText(40)
	find:setGhostText(T("Search maps..."))
	find:setText(lobbyUI.mapFilter or "")
	find.coopChanged = function(t)
		lobbyUI.mapFilter = t
	end
	frame.coopBoxes.maps = find
	y = y + 38

	--@iv2 start
	scrollList(frame, x, y, w, bottom - 50 - y, "lobbyMaps", function(inner)
		local ry = 0
	--@iv2 end
	--@iv3 start
	scrollList(frame, x, y, w, listBottom - y, "lobbyMaps", function(inner)
		local ry, group = 0, nil
	--@iv3 end

		for _, c in ipairs(ok and choices or {}) do
			if want == "" or tostring(c.label):lower():find(want, 1, true) then
				--@iv3 start
				if c.group and c.group ~= group then
					group = c.group
					label(inner, 4, ry + (ry > 0 and 6 or 0), T(group):upper(), HEAD, "pixellari16")
					ry = ry + (ry > 0 and 28 or 22)
				end

				--@iv3 end
				mapButton(inner, 0, ry, w - 14, c, o.map)
				ry = ry + 34
			end
		end

		if ry == 0 then
			label(inner, 4, 4, T("No map matches"), GREY, "pixellari18")
			ry = 30
		end

		return ry
	end)
--@iv3 start
end

-- The old full-card map view (lobbyUI.view "maps"): only reached by an old saved view now.
local function allMaps(frame, x, y, w, bottom, o)
	local half = math.floor((w - 16) / 2)

	y = heading(frame, x, y, "All maps")
	mapList(frame, x, y, w, bottom - 50, o)
--@iv3 end
	button(frame, x, bottom - 42, half, T("Back"), function()
		lobbyUI.view = nil
	end, { id = "mapsBack" })
end

--@iv2 start
-- The map shortlist with "See all maps" at the foot of the map area (Tim, 2026-11-14).
local function mapColumn(frame, x, y, w, bottom, o, title)
	local p = pvp()
	local ok, choices = pcall(p.mapChoices)

	y = heading(frame, x, y, title or "Map")

	for _, c in ipairs(shortlist(ok and choices or {}, o.map)) do
		mapButton(frame, x, y, w, c, o.map)
		y = y + 36
	end

	if ok and #choices > lobbyUI.MAP_SHORTLIST then
		link(frame, x, bottom - 30, T("See all maps"), function()
			menuUI.scrollAt.lobbyMaps = nil
			lobbyUI.view, lobbyUI.mapFilter = "maps", nil
		end, { id = "allMaps" })
	end
--@iv2 end
--@iv3 start
-- The map column: search on top and every map in one scroll list (Tim, 2026-12-01: no "See all maps" step).
local function mapColumn(frame, x, y, w, bottom, o, title)
	y = heading(frame, x, y, title or "Map")
	mapList(frame, x, y, w, bottom - 8, o)
--@iv3 end
end

-- The match-over scoreboard (design 5a screen 3).
local function resultCard(frame, x, y, w, bottom, r)
	local host, p = isHost(), pvp()
	local mode, map = trPvp(tostring(r.modeLabel or r.mode or "PVP")), r.mapLabel or r.map
	local title = (map and T("%s on %s", mode, trPvp(tostring(map))) or mode):upper()

	label(frame, x, y, T("Match over"):upper(), GREY, "pixellari16")
	y = y + 22
	fit(label(frame, x, y, title, WHITE, "pixellari32"), title, w)
	y = y + 40

	if r.winnerName then
		local won = r.score and T("%s won %s", tostring(r.winnerName), tostring(r.score)) or T("%s won", tostring(r.winnerName))

		label(frame, x, y, won, GREEN, "pixellari20")
		y = y + 32
	end

	-- Columns: rank, colour, player, rounds, kills, deaths, accuracy.
	local cols = { rounds = math.floor(w * 0.42), kills = math.floor(w * 0.57), deaths = math.floor(w * 0.70),
		acc = math.floor(w * 0.84) }

	label(frame, x + 10, y, "#", GREY, "pixellari16")
	label(frame, x + 72, y, T("Player"):upper(), GREY, "pixellari16")
	label(frame, x + cols.rounds, y, T("Rounds"):upper(), GREY, "pixellari16")
	label(frame, x + cols.kills, y, T("Kills"):upper(), GREY, "pixellari16")
	label(frame, x + cols.deaths, y, T("Deaths"):upper(), GREY, "pixellari16")
	label(frame, x + cols.acc, y, T("Accuracy"):upper(), GREY, "pixellari16")
	y = y + 20
	swatch(frame, x, y, w, 2, LINE)
	y = y + 4

	for i, pl in ipairs(r.players) do
		if y > bottom - 150 then
			break -- ponytail: 8 players fit; more would need a scroll list
		end

		if i == 1 then
			swatch(frame, x, y, w, 34, "#1d2b30")
		end

		local c = rowColor(pl.n)
		local name = tostring(pl.name or session.playerName(pl.n) or "?")

		label(frame, x + 10, y + 8, tostring(i), GREY, "pixellari18")
		avatar(frame, x + 38, y + 6, 22, session.playerSteamId and session.playerSteamId(pl.n), c, c, 0)
		fit(label(frame, x + 72, y + 7, name, WHITE, "pixellari20"), name, cols.rounds - 80)
		label(frame, x + cols.rounds, y + 7, tostring(pl.rounds or 0), WHITE, "pixellari20")
		label(frame, x + cols.kills, y + 7, tostring(pl.kills or 0), WHITE, "pixellari20")
		label(frame, x + cols.deaths, y + 7, tostring(pl.deaths or 0), WHITE, "pixellari20")
		label(frame, x + cols.acc, y + 7, tostring(math.floor((tonumber(pl.acc) or 0) + 0.5)) .. "%", WHITE, "pixellari20")
		y = y + 36
	end

	-- Round by round, in the winner's colour.
	if type(r.rounds) == "table" and r.rounds[1] then
		y = heading(frame, x, y + 10, "Rounds")

		local rx = x

		for i, n in ipairs(r.rounds) do
			if rx + 30 > x + w then
				rx, y = x, y + 26
			end

			local box = swatch(frame, rx, y, 30, 22, "#000000")

			box.drawColor, box.alpha = rowColor(n), 255
			local num = label(frame, 0, y + 3, tostring(i), "#10181b", "pixellari16")

			num:setPos(_S(rx + 15 - textW(num) / 2), _S(y + 3))
			rx = rx + 34
		end

		y = y + 34
	end

	paragraph(frame, x, y + 4, w, host and T("Everyone is back in the lobby. Pick a new mode or map on the left, or run it back.")
		or T("Everyone is back in the lobby. The host picks what's next."), GREY, "pixellari18")

	-- Bottom bar: Back to setup (everyone: it only closes the scoreboard here), Random map and Rematch (host).
	local bx = x + w

	swatch(frame, x, bottom, w, 2, LINE)

	if host and p and p.rematch then
		bx = bx - 160
		button(frame, bx, bottom + 10, 160, T("Rematch"), function()
			lobbyUI.closeResult()
			p.rematch()
		end, { h = 44, font = "pixellari24", id = "rematch" })
		bx = bx - 6
	end

	if host and p and p.rematchRandomMap then
		bx = bx - 120
		button(frame, bx, bottom + 14, 120, T("Random map"), function()
			lobbyUI.closeResult()
			p.rematchRandomMap()
		end, { h = 36, id = "rematchRandom" })
		bx = bx - 6
	end

	bx = bx - 130
	button(frame, bx, bottom + 14, 130, T("Back to setup"), function()
		lobbyUI.closeResult()
	end, { h = 36, id = "backToSetup" })

	if host and p and p.rematch then
		paragraph(frame, x, bottom + 12, bx - x - 8, T("Same map, same rules"), GOLD, "pixellari18")
	end
end

-- In a level with a PVP match: NOW PLAYING (mode, map, round, scores) over NEXT MATCH (the host's options, queued
-- for when this match ends; design 5a screen 6).
local function liveCard(frame, x, y, w, bottom, m, live)
	local host, p = isHost(), pvp()
	local half = math.floor((w - 16) / 2)
	local x2 = x + half + 16
	local o = pvpOpts()

	label(frame, x, y, T("Now playing"):upper(), GREY, "pixellari16")
	y = y + 22
	label(frame, x, y, trPvp(tostring(live.modeLabel or m.label)):upper(), WHITE, "pixellari32")
	y = y + 40

	local parts = { trPvp(tostring(live.mapLabel or mapLabel())) }

	if tonumber(live.round) then
		parts[#parts + 1] = T("round %d", live.round)
	end

	local scores = {}

	for _, s in ipairs(type(live.scores) == "table" and live.scores or {}) do
		scores[#scores + 1] = tostring(s.name or session.playerName(s.n) or "?") .. " " .. tostring(s.wins or 0)
	end

	if scores[1] then
		parts[#parts + 1] = table.concat(scores, ", ")
	end

	local line = table.concat(parts, " - ")

	fit(label(frame, x, y, line, WHITE, "pixellari20"), line, w)
	y = y + 34

	local barTop = bottom - 62

	if host then
		mapColumn(frame, x, y, half, barTop, o, "Next match - map")

		local ry = healthRow(frame, x2, y, half, o, true, "Next match - health")

		ry = winsRow(frame, x2, ry + 4, half, o, true, "Next match - wins")
		ry = modifiers(frame, x2, ry + 4, half, o, "Next match - modifiers")
		paragraph(frame, x2, ry + 2, half, T("Changes queue up and apply when this match ends. Players see them under Up next."),
			GREY, "pixellari16")
	else
		y = heading(frame, x, y, "Up next")
		infoRows(frame, x, y, pvpInfoRows(o, true))
	end

	swatch(frame, x, barTop, w, 2, LINE)

	local bx = x + w

	if host and p and p.endMatchNow then
		-- Red, and asks once: the match ends for everyone.
		local armed = lobbyUI.endArmed and love.timer.getTime() - lobbyUI.endArmed < 4

		bx = bx - 140
		button(frame, bx, barTop + 14, 140, armed and T("Sure? End it") or T("End match now"), function()
			if lobbyUI.endArmed and love.timer.getTime() - lobbyUI.endArmed < 4 then
				lobbyUI.endArmed = nil
				p.endMatchNow()
			else
				lobbyUI.endArmed = love.timer.getTime()
			end
		end, { h = 36, red = true, id = "endMatch" })
		bx = bx - 6
	end

	if host and p and p.setBackToLobbyAfterRound then
		local on = p.backToLobbyAfterRound == true
		local text = T("Back to lobby after this round")
		local probe = label(frame, 0, 0, on and ("> " .. text .. " <") or text, nil, "pixellari22")
		local bw = math.ceil(textW(probe)) + 28

		probe:kill()
		bx = bx - bw
		button(frame, bx, barTop + 14, bw, text, function()
			p.setBackToLobbyAfterRound(not on)
		end, { h = 36, selected = on, id = "backAfterRound" })
		bx = bx - 6
	end

	paragraph(frame, x, barTop + 12, bx - x - 8, T("Esc returns to the game"), GOLD, "pixellari18")
end

-- The middle card. Returns nothing; draws into frame within x, y, w, h.
local function card(frame, cx, cy, cw, ch, m)
	local p = pvp()
	local host, live = isHost(), inLevel()
	local x, w = cx + 15, cw - 30
	local half = math.floor((w - 16) / 2)
	local x2 = x + half + 16
	-- The summary/Play bar's top. In a level (campaign) there's no Play and no bar: the options get the room.
	local bottom = live and cy + ch - 8 or cy + ch - 62
	local y = cy + 12
	local o = pvpOpts()

	box(frame, cx, cy, cw, ch)

	if lobbyUI.view == "maps" and host and m.pvp and p then
		label(frame, x, y, m.label:upper(), WHITE, "pixellari32")
		allMaps(frame, x, y + 44, w, live and cy + ch - 8 or bottom, o)

		return
	end

	local liveInfo = live and m.pvp and p and try(p, "liveInfo")

	if type(liveInfo) == "table" then
		liveCard(frame, x, y, w, cy + ch - 8, m, liveInfo)

		return
	end

	local result = not live and lobbyUI.showingResult() and lastResult()

	if result then
		resultCard(frame, x, y, w, bottom, result)

		return
	end

	if not host or live then
		label(frame, x, y, T(live and "Now - updates live" or "Up next - updates live"):upper(), GREY, "pixellari16")
		y = y + 22
	end

	label(frame, x, y, m.label:upper(), WHITE, "pixellari32")
	y = y + 40

	if not live then
		y = paragraph(frame, x, y, w, m.description, nil, "pixellari18") + 8
	end

	local top = y

	if not host then
		infoRows(frame, x, y, m.pvp and pvpInfoRows(o) or campaignInfoRows())
	elseif m.pvp and p then
		-- Left: maps. Right: health, wins, modifiers, max players.
		mapColumn(frame, x, top, half, bottom, o)

		--@iv2 start
		y = healthRow(frame, x2, top, half, o, true)
		y = winsRow(frame, x2, y + 4, half, o, true)
		y = modifiers(frame, x2, y + 4, half, o)
		y = gunsRow(frame, x2, y + 4, half, o)
		maxPlayersRow(frame, x2, y + 4, half, true)
		--@iv2 end
		--@iv3 start
		-- In a scroll list: the Rogue's settings (modifiers, teams, gun picks) ran past the Play bar (Tim, 2026-12-01).
		scrollList(frame, x2, top, half, bottom - 8 - top, "lobbyRules", function(inner)
			local rw = half - 14 -- the scrollbar's room

			local ry = healthRow(inner, 0, 0, rw, o, true)
			ry = winsRow(inner, 0, ry + 4, rw, o, true)
			ry = modifiers(inner, 0, ry + 4, rw, o)
			ry = gunsRow(inner, 0, ry + 4, rw, o)

			return maxPlayersRow(inner, 0, ry + 4, rw, true) + 4
		end)
		--@iv3 end
	else
		-- Campaign. Left: how to start (main menu only; the game's own dialogs ask the rest). Right: the co-op rules.
		local s = COOP.settings

		if not live and mainMenu then
			y = heading(frame, x, top, "Start")

			if lastSave() then
				-- Continue, with what it continues under it.
				local sub = saveInfo()
				local b = button(frame, x, y, half, sub and "" or T("Continue"), campaign.continue,
					{ id = "continue", h = sub and 44 or 30 })

				if sub then
					local l = label(b, 0, 3, T("Continue"), WHITE, "pixellari22")

					l:setPos(_S((half - textW(l)) / 2), _S(3))

					local s2 = label(b, 0, 26, cutTo(frame, sub, "pixellari16", half - 16), GREY, "pixellari16")

					s2:setPos(_S((half - textW(s2)) / 2), _S(26))
				end

				y = y + (sub and 50 or 36)
			end

			local starts = { { "New game", campaign.newGame, "newGame" } }

			if canLoadMission() then
				starts[#starts + 1] = { "Load mission", campaign.loadMission, "loadMission" }
			end

			if mainMenu.openSavesMenu then
				starts[#starts + 1] = { "Savefiles", campaign.saves, "saves" }
			end

			for _, st in ipairs(starts) do
				button(frame, x, y, half, T(st[1]), st[2], { id = st[3] })
				y = y + 36
			end

			paragraph(frame, x, y + 4, half, T("Your friends load in with you."), GREY, "pixellari16")
		end

		local function changed(fn)
			return function(v)
				fn(v)
				menu.rulesChanged()
			end
		end

		local lives = {}

		for _, lo in ipairs(menu.LIVES or {}) do
			lives[#lives + 1] = { T(lo[1]), lo[2] }
		end

		y = heading(frame, x2, top, "Lives")
		y = choiceRow(frame, x2, y, half, lives, s.lives, changed(function(v) s.lives = v end), true, "lives")
		y = heading(frame, x2, y + 4, "Rules")
		y = toggle(frame, x2, y, half, "Friendly fire", s.ff, changed(function(v) s.ff = v end), true, "ff")
		y = toggle(frame, x2, y, half, "Outlines", s.outlines, changed(function(v) s.outlines = v end), true, "outlines")
		y = toggle(frame, x2, y, half, "Indicator", s.pointers ~= false, changed(function(v) s.pointers = v end), true, "pointers")
		maxPlayersRow(frame, x2, y + 4, half, true)
	end

	-- Bottom bar: the summary and Play (host, main menu), Rematch next to Play after a PVP match.
	if live then
		return
	end

	swatch(frame, x, bottom, w, 2, LINE)

	local where = m.pvp and T("%s on %s", m.label, mapLabel()) or m.label
	local summary = T("%s - %d/%d in lobby", where, count(), session.maxPlayers)
	local under, room = nil, w

	-- Counting down: the line ticks in place (the frame's think), Cancel for everyone.
	if lobbyUI.countingDown() then
		local l = label(frame, x, bottom + 14, "", GOLD, "pixellari22")

		frame.coopCountdown = { label = l, where = where }
		button(frame, x + w - 160, bottom + 10, 160, T("Cancel"), lobbyUI.cancelCountdown,
			{ h = 44, font = "pixellari24", id = "cancelPlay" })

		return
	elseif host then
		local why = blockReason(m)
		local rematch = m.pvp and p and p.rematch and (lastResult() or lastText()) and not why

		room = w - 180 - (rematch and 126 or 0)

		if why then
			under = paragraph(frame, x, bottom + 12, room, T("Can't start: %s", why), RED)
		else
			under = paragraph(frame, x, bottom + 12, room, summary, GOLD)
		end

		local b = button(frame, x + w - 160, bottom + 10, 160, T("Play"), lobbyUI.startCountdown,
			{ h = 44, font = "pixellari24", disabled = why ~= nil, id = "play", main = true })

		b.coopReason = why

		if rematch then
			button(frame, x + w - 160 - 6 - 120, bottom + 14, 120, T("Rematch"), function()
				p.rematch()
			end, { h = 36, id = "rematchBar" })
		end
	else
		under = paragraph(frame, x, bottom + 12, w, summary, GOLD)
	end

	-- The last PVP match, under a one-line summary.
	local last = lastText()

	if last and under <= bottom + 32 then
		fit(label(frame, x, bottom + 34, last, GREY, "pixellari16"), last, room)
	end
end

-- Is this Steam key a player in our session (host: keyToId; joiner: the roster copy)?
local function inSession(key)
	if key == nil then
		return false
	elseif session.keyToId and session.keyToId[key] then
		return true
	end

	for _, e in pairs(session.roster or {}) do
		if e.key == key or e.sid == key or e.steamId == key then
			return true
		end
	end

	return false
end

-- Host: the players whose mods differ (coop/mods.lua) or who lack maps in your list (pvp.missingMapsFor).
function lobbyUI.differList()
	local out = {}

	if not isHost() then
		return out
	end

	local p, diff = pvp(), COOP.mods and COOP.mods.diff or {}

	for n = 1, COOP.MAX_PLAYERS do
		if session.roster[n] and n ~= session.myId() then
			local maps = p and try(p, "missingMapsFor", n)

			if diff[n] or type(maps) == "table" and maps[1] then
				out[#out + 1] = n
			end
		end
	end

	return out
end

local function openPopup(n)
	lobbyUI.popup = n
	build()
end

-- Friends: the ones in Intravenous 2 first (hosting ones on top), then the rest by name.
local function friendList(st)
	local ok, list = pcall(function()
		local out, seen = {}, {}

		for _, f in ipairs(st.friendsInGame()) do
			out[#out + 1] = { id = f.id, key = f.key, name = f.name, inGame = true, hosting = f.hosting }
			seen[f.key] = true
		end

		local rest = {}

		for _, id in ipairs(st.allFriends()) do
			if not seen[st.key(id)] then
				rest[#rest + 1] = { id = id, key = st.key(id), name = st.friendName(id) }
			end
		end

		table.sort(rest, function(a, b)
			return a.name:lower() < b.name:lower()
		end)

		for _, f in ipairs(rest) do
			out[#out + 1] = f
		end

		return out
	end)

	return ok and list or {}
end

-- Right column: slots (click one: the player pop-up), join requests, invite code, friends. Fills frame.coopRows
-- for the in-place updates.
local function lobbyColumn(frame, x, y, w, bottom)
	local host, me, ROW = isHost(), session.myId(), lobbyUI.ROW_H
	local pending = pendingList()
	local p = pvp()
	-- Open slots fold into one line past 8 rows (a big lobby, or join requests under the slots): no scrollbar.
	local compact = session.maxPlayers + #pending > 8

	label(frame, x, y, T("Lobby %d/%d", count(), session.maxPlayers):upper(), HEAD, "pixellari18")

	-- Players whose mods or maps differ: the link opens the first one's pop-up.
	local differ = lobbyUI.differList()

	if differ[1] then
		link(frame, x + w, y, T("Mods differ for %d player(s)", #differ), function()
			openPopup(differ[1])
		end, { id = "lobbyMods", color = GOLD, right = true })
	end

	y = y + 24
	frame.coopRows = {}

	local listTop = y
	local _, slotsH = scrollList(frame, x, y, w, 8 * ROW, "lobbySlots", function(inner)
		local ry, iw = 0, w - 14

		for n = 1, session.maxPlayers do
			-- A held slot (session.lost: reconnecting) shows too, without Kick / Ban.
			local lost = not session.roster[n] and session.lost and session.lost[n]
			local e = session.roster[n] or lost

			if e or not compact then
				if e then
					-- A step under the row's buttons: at the same depth the order is not fixed, and the row took the
					-- clicks meant for Kick, Ban and the team button (second row, 2026-11-30).
					hitArea(inner, 0, ry, iw, ROW - 2, function()
						openPopup(n)
					end, nil, { 255, 255, 255, 14 }):addDepth(-1)
				end

				label(inner, 4, ry + 9, tostring(n), GREY, "pixellari18")

				if e then
					local bx = iw

					if n == me then
						bx = iw - 56
						button(inner, bx, ry + 3, 56, T("Edit"), openYou, { h = 28, font = "pixellari18", id = "editYou" })
					elseif host and not lost then
						-- Kick: they can ask again. Ban (asks once more): refused for the rest of this hosting.
						local armed = armedKick() == n
						local banW = armed and 66 or 48

						bx = iw - banW - 4 - 52
						button(inner, bx, ry + 3, 52, T("Kick"), function()
							menu.kickArmed = nil
							session.kick(n)
						end, { h = 28, font = "pixellari18", id = "kick" .. n })
						button(inner, bx + 56, ry + 3, banW, armed and T("Sure?") or T("Ban"), function()
							if armedKick() == n then
								menu.kickArmed = nil
								session.kick(n, true)
							else
								menu.kickArmed, menu.kickArmedAt = n, love.timer.getTime()
							end
						end, { h = 28, font = "pixellari18", red = armed, id = "ban" .. n })
					end

					-- 26 units: the picture inside a 2-unit border in the player's colour; until it loads, a swatch.
					local c = rowColor(n)
					local row = { swatch = avatar(inner, 22, ry + 4, 26, session.playerSteamId and session.playerSteamId(n), c, c, 4),
						text = rowName(n, e), y = listTop + ry }
					local tagRight = bx - 10

					-- Ping over what they're doing, right-aligned (not on your own row). The ping is filled in place.
					if n ~= me then
						local st = labelRight(inner, 0, ry + 17, bx - 8, statusText(n), GREY, "pixellari16")

						row.ping = { label = label(inner, 0, ry + 1, "", GREY, "pixellari16"), right = bx - 8, y = ry + 1 }
						tagRight = bx - 8 - math.max(textW(st), 44) - 10
					end

					if n == 1 then
						local tag = labelRight(inner, 0, ry + 9, tagRight, T("host"), GREY, "pixellari16")

						tagRight = tagRight - textW(tag) - 10
					end

					if isMuted(n) then
						local tag = labelRight(inner, 0, ry + 9, tagRight, T("muted"), DIM, "pixellari16")

						tagRight = tagRight - textW(tag) - 10
					end

					-- PVP teams: a dot in the team's colour with its number, left of the name. The host clicks it to
					-- move the player to the next team (not during a match).
					local team = p and try(p, "teamOf", n)
					local td = team and p.TEAMS and p.TEAMS[team]
					local nameX = 56

					if td then
						teamDot(inner, 56, ry + 5, team, td.hex, host and not p.match and function()
							try(p, "cycleTeam", n)
						end, "team" .. n)
						nameX = 86
					end

					row.maxW = tagRight - nameX
					row.label = fit(label(inner, nameX, ry + 7, row.text, WHITE, "pixellari20"), row.text, row.maxW)
					frame.coopRows[n] = row
				else
					label(inner, 56, ry + 7, T("open slot"), DIM, "pixellari20")
				end

				ry = ry + ROW
			end
		end

		if compact then
			label(inner, 4, ry + 9, T("%d open slots", session.maxPlayers - count()), DIM, "pixellari18")
			ry = ry + ROW
		end

		-- Join requests: Accept / Deny right here (the global request window may answer them too).
		for _, pe in ipairs(pending) do
			local name = tostring(pe.name or T("A player"))

			fit(label(inner, 26, ry + 7, name, GOLD, "pixellari20"), name, iw - 176)
			button(inner, iw - 146, ry + 3, 78, T("Accept"), function()
				if session.approve then
					session.approve(pe.key)
				end
			end, { h = 28, font = "pixellari18", id = "accept" })
			button(inner, iw - 64, ry + 3, 64, T("Deny"), function()
				if session.deny then
					session.deny(pe.key)
				end
			end, { h = 28, font = "pixellari18", id = "deny" })
			ry = ry + ROW
		end

		return ry
	end)

	y = y + slotsH + 8

	local st = steam()

	if not (host and st.available) then
		return
	end

	-- Invite code: copy, and a new one (the old stops working).
	local renew = session.newInviteCode ~= nil
	local half = math.floor((w - 6) / 2)

	button(frame, x, y, renew and half or w, T("Copy invite code"), function()
		G.love.system.setClipboardText(session.inviteCode and session.inviteCode() or st.key(st.me()))
		COOP.notify("Invite code copied - send it to a friend, they paste it under Find game", 6)
	end, { font = "pixellari18", id = "copyCode" })

	if renew then
		button(frame, x + half + 6, y, w - half - 6, T("New code"), function()
			G.love.system.setClipboardText(session.newInviteCode())
			COOP.notify("New invite code copied - the old one no longer works", 6)
		end, { font = "pixellari18", id = "newCode" })
	end

	y = y + 40

	-- Under the friends: Steam's own invite dialog (st.openInviteOverlay; the friends overlay on older builds).
	local overlay = st.openInviteOverlay or st.openFriendsOverlay

	if overlay then
		button(frame, x, bottom - 30, w, T("Invite via Steam overlay"), function()
			try(st, st.openInviteOverlay and "openInviteOverlay" or "openFriendsOverlay")
		end, { font = "pixellari18", id = "inviteOverlay" })
	end

	local listBottom = overlay and bottom - 38 or bottom
	local list = friendList(st)

	y = heading(frame, x, y, "Friends")

	if #list == 0 then
		label(frame, x, y, T("No Steam friends found."), GREY, "pixellari18")

		return
	end

	-- Filter as you type (the map list's way: every edit rebuilds, build() gives the new box the keyboard back).
	local find = gui.create("CoopTextBox", frame)
	local want = (lobbyUI.friendFilter or ""):lower()

	find:setPos(_S(x), _S(y))
	find:setSize(w, 28)
	find:setFont("pixellari18")
	find:setMaxText(32)
	find:setGhostText(T("Search friends..."))
	find:setText(lobbyUI.friendFilter or "")
	find.coopChanged = function(t)
		lobbyUI.friendFilter = t
	end
	frame.coopBoxes.friends = find
	y = y + 34

	if want ~= "" then
		local shown = {}

		for _, f in ipairs(list) do
			if tostring(f.name):lower():find(want, 1, true) then
				shown[#shown + 1] = f
			end
		end

		list = shown
	end

	if #list == 0 then
		label(frame, x, y, T("No friend matches"), GREY, "pixellari18")

		return
	end

	scrollList(frame, x, y, w, math.max(46, listBottom - y), "lobbyFriends", function(inner)
		local ry = 0

		for i, f in ipairs(list) do
			if i > lobbyUI.FRIENDS_MAX then
				break
			end

			local okI, info = pcall(function()
				return st.friendLobbyInfo and st.friendLobbyInfo(f.id)
			end)

			info = okI and type(info) == "table" and info or nil

			local modeName = info and T(tostring(info.modeLabel ~= "" and info.modeLabel or info.mode or "Campaign"))
			local line = info and T(info.inMatch and "In match - %s %d/%d" or "In lobby - %s %d/%d", modeName,
				tonumber(info.n) or 1, tonumber(info.max) or 8) or f.hosting and T("Hosting") or f.inGame and T("In Intravenous 2") or ""
			-- Join only a host: a friend who is a joiner in someone's lobby can't take you in. One already in this
			-- session gets neither button.
			local here = inSession(f.key)
			local join = f.hosting or (info and info.hosting) or false
			local bw = here and 0 or join and 64 or 80

			line = here and T("In your lobby") or line

			avatar(inner, 0, ry + 6, 32, f.key, nil, rgb(LINE), 0)
			fit(label(inner, 40, ry + (line ~= "" and 2 or 10), f.name, WHITE, "pixellari20"), f.name, w - bw - 70)

			if line ~= "" then
				fit(label(inner, 40, ry + 22, line, GREY, "pixellari16"), line, w - bw - 70)
			end

			if not here then
				button(inner, w - 14 - bw, ry + 4, bw, T(join and "Join" or "Invite"), function()
					if join and COOP.findUI and COOP.findUI.joinFriend then
						-- Find game's join: asks first when you'd leave players behind, carries the host's lobby info.
						COOP.findUI.joinFriend({ key = f.key, name = f.name, info = info })
					elseif join then
						session.leave("left")
						session.join("steam", f.key, f.name, nil, "friend")
						build()
					elseif session.inviteFriend then
						session.inviteFriend(f.id)
						COOP.notify(T("Invite sent to %s", f.name), 4)
					end
				end, { font = "pixellari18", id = (join and "join_" or "invite_") .. tostring(f.key) })
			end
			ry = ry + 46
		end

		return ry
	end)
end

-- Left column under the modes (or all of it without the PVP mod, boxed: design 5b): the chat, recent lines updated
-- in place, and the input. Skipped when there's no room for two lines.
local function chatBox(frame, x, y, w, bottom, boxed)
	local pad = boxed and 8 or 0
	local n = math.floor((bottom - y - 24 - 36 - 2 * pad) / lobbyUI.CHAT_ROW)

	if not COOP.chat or n < 2 then
		return
	end

	y = heading(frame, x, y + (boxed and 0 or 4), "Chat")

	if boxed then
		local bg = swatch(frame, x, y, w, bottom - 38 - y, "#0b1214")

		bg.alpha = 255
		bg:addDepth(-1)
		box(frame, x, y, w, bottom - 38 - y)
		-- The newest line sits on the box's floor.
		y = bottom - 38 - pad - n * lobbyUI.CHAT_ROW
	end

	local fc = { rows = {}, x = x + pad, w = w - 2 * pad, probe = label(frame, x, y, "", WHITE, "pixellari16") }

	for i = 1, n do
		fc.rows[i] = { name = label(frame, x + pad, y, "", WHITE, "pixellari16"), text = label(frame, x + pad, y, "", WHITE, "pixellari16"), y = y }
		y = y + lobbyUI.CHAT_ROW
	end

	local input = gui.create("CoopLobbyChatBox", frame)

	input:setPos(_S(x), _S(bottom - 30))
	input:setSize(w, 30)
	input:setFont("pixellari18")
	input:setMaxText(COOP.chat.MAX_BYTES)
	input:setGhostText(T("Chat - Enter sends"))
	input:setText(lobbyUI.chatDraft or "")
	frame.coopBoxes.chat = input
	frame.coopChat = fc
	updateChat(fc)
end

-- The player pop-up (design 5a screen 5): ping, version, how they joined, mods and maps that differ, and what you
-- can do about them. Drawn inside the lobby window over a dimmed backdrop (a click on it closes the pop-up), so it
-- rebuilds with the window and never touches the game's window stack.
local POP_FILL, POP_TITLE, POP_EDGE = { 17, 27, 30, 255 }, "#2b4a50", "#4f8a94"

local function playerPopup(frame, W, H, rightX)
	local n = lobbyUI.popup
	local e = n and (session.roster[n] or session.lost and session.lost[n])

	if not e then
		lobbyUI.popup = nil

		return
	end

	local host, me, p = isHost(), session.myId(), pvp()
	local info = infoOf(n)
	local pw = lobbyUI.POPUP_W
	local bw = math.floor((pw - 26) / 2)

	local function close()
		lobbyUI.popup = nil
		build()
	end

	-- Not dimmed (the design isn't): it only catches the clicks outside the pop-up.
	hitArea(frame, 0, 0, W, H, close):addDepth(4000)

	local pop = hitArea(frame, 0, 0, pw, 10, nil, POP_FILL)

	pop:addDepth(4100)

	local name = rowName(n, e)

	-- Panels a step under the pop-up's text (same depth draws in no fixed order: the title went under its strip).
	local strip = swatch(pop, 2, 2, pw - 4, 30, POP_TITLE)

	strip.alpha = 255
	strip:addDepth(-1)
	fit(label(pop, 10, 6, name, WHITE, "pixellari22"), name, pw - 50)
	button(pop, pw - 28, 5, 24, "x", close, { h = 24, font = "pixellari18", red = true, id = "popupClose" })

	-- "3 ms - v0.5.69 - Steam friend - joined 4 min ago"
	local parts = {}
	local ms = n ~= me and pingOf(n)

	if ms then
		parts[#parts + 1] = T("%d ms", ms)
	end

	if info.ver then
		parts[#parts + 1] = "v" .. tostring(info.ver)
	end

	local via = info.via and COOP.requestUI and COOP.requestUI.VIA and COOP.requestUI.VIA[info.via]

	if via then
		parts[#parts + 1] = T(via)
	end

	if tonumber(info.joinedAgo) then
		parts[#parts + 1] = T("joined %s", ago(info.joinedAgo))
	end

	if n == 1 then
		parts[#parts + 1] = T("host")
	end

	local y = 40

	if parts[1] then
		y = paragraph(pop, 10, y, pw - 20, table.concat(parts, " - "), GREY, "pixellari16") + 4
	end

	-- Mods differ: the maps they lack (greyed in your list while they're here) and the mod list difference.
	local maps = host and p and try(p, "missingMapsFor", n)
	-- A joiner sees the host's side (coop/mods.lua hostDiff) on the host's pop-up.
	local diff = COOP.mods and (host and COOP.mods.diff and COOP.mods.diff[n]
		or not host and n == 1 and COOP.mods.hostDiff)
	local lines = {}

	if type(maps) == "table" and maps[1] then
		lines[#lines + 1] = T("Missing: %s. Those maps are greyed in your list while they are here.", table.concat(maps, ", "))
	end

	if diff then
		lines[#lines + 1] = T("Mods: %d of theirs you don't have, %d of yours they don't.", #(diff.extra or {}), #(diff.missing or {}))
	end

	if lines[1] then
		local top = y
		local bg = swatch(pop, 10, y, pw - 20, 10, "#0b1214")

		bg.alpha = 255
		bg:addDepth(-1)
		label(pop, 18, y + 6, T("Mods differ"), GOLD, "pixellari18")
		y = y + 28

		for _, l in ipairs(lines) do
			y = paragraph(pop, 18, y, pw - 36, l, WHITE, "pixellari16")
		end

		if diff and COOP.mods.open then
			link(pop, 18, y + 2, T("Show the mod list"), function()
				lobbyUI.popup = nil
				COOP.mods.open()
			end, { id = "popupMods", font = "pixellari16" })
			y = y + 22
		end

		y = y + 6
		bg:setSize(pw - 20, y - top)
		y = y + 8
	end

	-- The buttons, two per row.
	local list = {}
	local hint

	if n == me then
		list[#list + 1] = { T("Edit name and colour"), openYou, "popupEdit" }
	else
		if host then
			local can, why = try(session, "canMakeHost", n)

			if inLevel() then
				can, why = false, T("Only in the lobby, not during a level")
			elseif not session.makeHost then
				can = false
			end

			list[#list + 1] = { T("Make host"), function()
				lobbyUI.popup = nil
				try(session, "makeHost", n)
			end, "popupMakeHost", not can }
			hint = not can and why and T(tostring(why)) or nil
		end

		local muted = isMuted(n)

		list[#list + 1] = { muted and T("Unmute") or T("Mute"), function()
			try(COOP.chat, "mute", n, not muted)
			build()
		end, "popupMute", not (COOP.chat and COOP.chat.mute) }
	end

	local st = steam()
	local key = info.steamId or (session.playerSteamId and session.playerSteamId(n))

	list[#list + 1] = { T("Steam profile"), function()
		if not try(st, "openProfile", key) then
			try(st, "openWebPage", "https://steamcommunity.com/profiles/" .. tostring(key))
		end
	end, "popupProfile", not (key and st.available and (st.openProfile or st.openWebPage)) }

	if host and n ~= me and session.roster[n] then
		list[#list + 1] = { T("Kick"), function()
			lobbyUI.popup = nil
			session.kick(n)
		end, "popupKick" }
	end

	for i, b in ipairs(list) do
		local col = (i - 1) % 2

		button(pop, 10 + col * (bw + 6), y, bw, b[1], b[2], { h = 30, font = "pixellari18", id = b[3], disabled = b[4] })

		if col == 1 or i == #list then
			y = y + 36
		end
	end

	if host and n ~= me and session.roster[n] then
		button(pop, 10, y, pw - 20, T("Ban from this lobby"), function()
			lobbyUI.popup = nil
			session.kick(n, true)
		end, { h = 30, font = "pixellari18", red = true, id = "popupBan" })
		y = y + 36
	end

	if hint then
		y = paragraph(pop, 10, y, pw - 20, hint, GREY, "pixellari16")
	end

	local ph = y + 6

	box(pop, 0, 0, pw, ph, POP_EDGE)

	-- Beside its row, left of the lobby column (the design's spot), kept on the window.
	local row = frame.coopRows and frame.coopRows[n]
	local px = math.max(12, rightX - pw - 6)
	local py = math.max(96, math.min(H - ph - 12, (row and row.y or 120) - 6))

	pop:setSize(pw, ph)
	pop:setPos(_S(px), _S(py))
end

-- Pop-ups over the lobby (menuUI.overlay: PVP's "Can't start", the mods list, Name and colour, the rating prompt):
-- { title, w, fill(ui), extra = { you = true } }. Drawn inside the lobby window like the player pop-up, centred over
-- a dimmed backdrop (a click on it closes it), and filled again on every rebuild of the window.
function lobbyUI.showOverlay(o)
	lobbyUI.overlay, lobbyUI.popup = o, nil

	-- A text box behind it (chat, search) lets go of the keyboard: it took Esc and the typing meant for the pop-up.
	for _, b in pairs(lobbyUI.isOpen() and menu.frame.coopBoxes or {}) do
		if b:isValid() and b:isSelected() then
			b:deselect()
		end
	end

	build()
end

function lobbyUI.closeOverlay()
	if lobbyUI.overlay then
		lobbyUI.overlay = nil
		build()
	end
end

local function overlayPopup(frame, W, H)
	local o = lobbyUI.overlay
	local pw = o.w
	local close = lobbyUI.closeOverlay

	hitArea(frame, 0, 0, W, H, close, { 0, 0, 0, 120 }):addDepth(5000)

	local pop = hitArea(frame, 0, 0, pw, 10, nil, POP_FILL)

	pop:addDepth(5100)

	local strip = swatch(pop, 2, 2, pw - 4, 30, POP_TITLE)

	strip.alpha = 255
	strip:addDepth(-1)
	fit(label(pop, 10, 6, T(o.title), WHITE, "pixellari22"), T(o.title), pw - 50)
	button(pop, pw - 28, 5, 24, "x", close, { h = 24, font = "pixellari18", red = true, id = "overlayClose" })

	local ui = menuUI.panel(o.title, { into = pop, width = pw })

	ui.boxes = frame.coopBoxes -- text boxes kept (and still selected) across rebuilds

	local ok, err = pcall(o.fill, ui)

	if not ok then
		COOP.log.info("lobby: overlay " .. tostring(o.title) .. " failed: " .. tostring(err))
	end

	local ph = ui.y + 6

	box(pop, 0, 0, pw, ph, POP_EDGE)
	pop:setSize(pw, ph)
	pop:setPos(_S(math.floor((W - pw) / 2)), _S(math.max(40, math.floor((H - ph) / 2))))
	frame.coopYou = o.extra and o.extra.you or nil -- the others see "editing" (session.myActivity)
end

-- Rating prompt: back in the lobby after a level, once per launch, a thumbs-up button for each of our mods (co-op,
-- PVP when it's loaded) the user hasn't liked on the Workshop yet, and without PVP a link to it. Steam answers async
-- (coop/net/lobby.lua); an unknown answer (no Steam, the test mock) asks nothing. lobbyUI.showRate(rate) shows it
-- by hand: rate = { coop = true, pvp = true, nudge = true }.
lobbyUI.RATE_IDS = { coop = COOP.WORKSHOP_ID, pvp = "3827905708" }
lobbyUI.RATE_W = 400

local RATE_TEXT = { coop = "Give a thumbs up to the Co-op mod", pvp = "Give a thumbs up to the PVP mod" }

local function openWorkshop(id)
	local url = "https://steamcommunity.com/sharedfiles/filedetails/?id=" .. id

	if not try(steam(), "openWebPage", url) then
		pcall(COOP.native.G.love.system.openURL, url)
	end
end

function lobbyUI.showRate(rate)
	local lb = COOP.net.lobby

	menuUI.overlay("Enjoying the mod?", lobbyUI.RATE_W, function(ui)
		for _, k in ipairs({ "coop", "pvp" }) do
			if rate[k] then
				ui.button(RATE_TEXT[k], 10, ui.W - 20, function()
					local id = lobbyUI.RATE_IDS[k]

					-- Gone at once (Steam answers later); refused (not subscribed, offline): the Workshop page instead.
					try(lb, "voteUp", id, function(ok)
						COOP.log.info("rate: thumbs up " .. k .. (ok and " taken" or " refused, opening the page"))

						if not ok then
							openWorkshop(id)
						end
					end)
					sfx("go")
					rate[k] = nil

					if rate.coop or rate.pvp or rate.nudge then
						build()
					else
						lobbyUI.closeOverlay()
					end
				end).coopId = "rate_" .. k
				ui.row(36)
			end
		end

		if rate.nudge then
			ui.button("Check out the PVP mod", 10, ui.W - 20, function()
				openWorkshop(lobbyUI.RATE_IDS.pvp)
			end).coopId = "rateNudge"
			ui.row(36)
		end

		ui.button("Not now", 10, ui.W - 20, lobbyUI.closeOverlay).coopId = "rateNo"
		ui.row(36)
	end)
end

local function askRating()
	local lb = COOP.net.lobby

	if lobbyUI.rateAsked or not (lb and lb.myVote) then
		return
	end

	lobbyUI.rateAsked = true

	local want = pvp() and { "coop", "pvp" } or { "coop" }
	local left, todo = #want, {}

	for _, k in ipairs(want) do
		lb.myVote(lobbyUI.RATE_IDS[k], function(v)
			COOP.log.info("rate: Workshop vote " .. k .. " = " .. tostring(v))
			todo[k] = (v ~= nil and v ~= "up") or nil
			left = left - 1

			if left == 0 and (todo.coop or todo.pvp) and lobbyUI.isOpen() and not lobbyUI.overlay then
				todo.nudge = not pvp()
				lobbyUI.showRate(todo)
			end
		end)
	end
end

lobbyUI.askRating = askRating

local function lobbyView()
	local W = math.min(lobbyUI.W, math.floor(_US(love.graphics.getWidth())) - 20)
	-- In a level: between the pause menu's bars at the top and bottom of the screen.
	local margin = inLevel() and lobbyUI.PAUSE_BARS or menuUI.SCREEN_MARGIN
	local H = math.min(lobbyUI.H, math.floor(_US(love.graphics.getHeight())) - 2 * margin)
	local ui = newPanel("Multiplayer", W)
	local frame = ui.frame
	local host, live = isHost(), inLevel()
	-- ponytail: fixed side columns (the right one gives way on a narrow 4:3 screen); the card takes what's left.
	local leftX, leftW = 12, lobbyUI.LEFT_W
	local rightW = math.min(lobbyUI.RIGHT_W, math.floor(W * 0.33))
	local rightX = W - 12 - rightW
	local midX = leftX + leftW + 12
	local midW = rightX - 12 - midX
	local top = 96
	local bottom = H - 12

	local edge = topButtons(frame, W)
	local hex, text = statusLine()

	paragraph(frame, 12, 42, edge - 24, text, hex, "pixellari18")
	swatch(frame, 12, 86, W - 24, 2, LINE)

	frame.coopBoxes = {}

	local m

	if pvp() then
		local modesEnd

		m, modesEnd = modeColumn(frame, leftX, top, leftW, host and not live)
		chatBox(frame, leftX, modesEnd, leftW, bottom)
	else
		-- Campaign-only build (design 5b): no mode column, the chat takes it.
		local _, sel = modeList()

		m = sel
		chatBox(frame, leftX, top, leftW, bottom, true)
	end

	card(frame, midX, top, midW, bottom - top, m)
	lobbyColumn(frame, rightX, top, rightW, bottom)

	if lobbyUI.popup then
		playerPopup(frame, W, H, rightX)
	end

	if lobbyUI.overlay then
		overlayPopup(frame, W, H)
	end

	finish(ui, H)
end

function build()
	if lobbyUI.view == "maps" and not (isHost() and pvp()) then
		lobbyUI.view = nil
	end

	-- The text boxes die with the old window: the chat keeps its draft, the one being typed in gets the keyboard back.
	local old = menu.frame
	local boxes = old and old.coopLobby and old.coopBoxes or {}
	local typing

	for id, b in pairs(boxes) do
		if b:isValid() and b:isSelected() then
			typing = id
			b:deselect()
		end
	end

	if boxes.chat and boxes.chat:isValid() then
		lobbyUI.chatDraft = boxes.chat:getText()
	end

	local ended = COOP.endedUI

	if session.state == "handover" and ended and ended.handoverView then
		-- Make host: following the new host (coop/menu_ended.lua).
		lobbyUI.popup = nil
		ended.handoverView()
	elseif session.state == "reconnecting" and ended and ended.reconnectView then
		-- Connection lost, retrying (coop/menu_ended.lua): the slot is held for a while.
		lobbyUI.popup = nil
		ended.reconnectView()
	elseif session.role == "client" and session.state ~= "ready" then
		lobbyUI.popup = nil
		waitingView()
	elseif not session.role then
		lobbyUI.popup = nil

		-- The host left / the connection is gone for good: that dialog instead of the bare "not in a session".
		if ended and ended.wants and ended.wants() then
			ended.endedView()
		else
			offlineView()
		end
	else
		lobbyView()
	end

	local again = typing and menu.frame and menu.frame.coopBoxes and menu.frame.coopBoxes[typing]

	if again then
		again:select()
	end
end

------------------------------------------------------------------------------------------------------------------
-- Public.

function lobbyUI.isOpen()
	local f = menu.frame

	return f ~= nil and f.coopLobby == true and f:isValid()
end

-- Opening it without a session hosts a friends-only one (Steam) at once: you're a party of one in the lobby. Not
-- right after a join that failed (denied, kicked, no answer): that shows why, with a Host button (opts.host).
function lobbyUI.open(opts)
	lobbyUI.view = nil

	local st = steam()
	local failed = session.stateReason ~= nil and session.stateReason ~= "left" and session.stateReason ~= "cancelled"

	local ended = COOP.endedUI and COOP.endedUI.wants and COOP.endedUI.wants()

	lobbyUI.popup, lobbyUI.overlay, lobbyUI.friendFilter = nil, nil, nil

	-- Not straight after the host left either: that dialog asks first (Host with the same settings, Find game).
	if not session.role and st.available and not inLevel() and (not (failed or ended) or (type(opts) == "table" and opts.host)) then
		session.host("steam", { maxPlayers = COOP.settings.maxPlayers })
	end

	-- A countdown the last hosting left in the lobby state (left mid-count) isn't running.
	if isHost() and lobbyState().cd == true and not countdown.endsAt then
		session.setLobby({ cd = false, cdr = "" })
	end

	-- The host asks the joiners for their PVP version and custom maps (shared maps, "Can't start" reasons).
	if isHost() and pvp() and session.send then
		session.send({ t = "pask" }, true)
	end

	if isHost() then
		session.send({ t = "cpask" }, true)
	end

	build()
end

-- The chat key with the lobby open: its chat box takes the keyboard (coop/chat.lua asks). False when there's none.
function lobbyUI.focusChat()
	local f = lobbyUI.isOpen() and menu.frame
	local box = f and f.coopBoxes and f.coopBoxes.chat

	if not (box and box:isValid()) then
		return false
	end

	box:select()
	box.coopHeld = true -- the Enter that focused it isn't a send

	return true
end

-- Esc (or the pad's Start) with a pop-up open (an overlay, the player pop-up) closes only that, not the window.
-- Two ways in: the keyboard's Esc goes to the element under the mouse first (gui.handleKeyPress: a text box or
-- button there swallowed it), the pad's goes straight to game.handleEscapeMenu -> attemptCloseViaEscape.
local function escapePopup()
	if not ((lobbyUI.overlay or lobbyUI.popup) and lobbyUI.isOpen()) then
		return false
	end

	for _, b in pairs(menu.frame.coopBoxes or {}) do
		if b:isValid() and b:isSelected() then
			b:deselect()
		end
	end

	pcall(function()
		G.inputService:setPreventPropagation(true)
	end)
	lobbyUI.overlay, lobbyUI.popup = nil, nil
	build()

	return true
end

do
	local g = G and G.game

	if g and g.attemptCloseViaEscape then
		local orig = g.coopCloseViaEscape or g.attemptCloseViaEscape -- the game's own, kept across hot reloads

		g.coopCloseViaEscape = orig
		g.attemptCloseViaEscape = function(...)
			if g.window == menu.frame and escapePopup() then
				return true
			end

			return orig(...)
		end
	end

	local origKey = gui.coopHandleKeyPress or gui.handleKeyPress

	gui.coopHandleKeyPress = origKey
	gui.handleKeyPress = function(key, ...)
		if key == "escape" and escapePopup() then
			return true
		end

		return origKey(key, ...)
	end
end

-- Rebuild if open (another module changed something the key doesn't see).
function lobbyUI.refresh()
	if lobbyUI.isOpen() then
		build()
	end
end

-- Back in the main menu from a level (a match ended, the host quit) while still in a session: the lobby again, so
-- the party sees what's next instead of a bare main menu.
table.insert(COOP.frameFns, function()
	local live = inLevel()

	if live then
		lobbyUI.wasInLevel = true
	elseif lobbyUI.wasInLevel and mainMenu and mainMenu.active and not (G.loadingScreen and G.loadingScreen.active) then
		lobbyUI.wasInLevel = false

		if session.role and not menu.isOpen() then
			COOP.log.guard("lobby after level", lobbyUI.open)
		end

		COOP.log.guard("rate prompt", askRating)
	end
end)

-- In a level the game's objective tracker ("> Finish debriefing", an IngameObjectiveDisplay on the pause menu's top
-- bar, drawn above co-op windows) covers the window's title bar: hidden while the lobby is open there, back when it
-- closes. Found once per opening (a walk of the GUI roots), kept hidden every frame (the pause menu re-shows it).
table.insert(COOP.frameFns, function()
	local open = inLevel() and lobbyUI.isOpen()

	if open and not lobbyUI.hiddenObjectives then
		local found = {}

		local function walk(e, depth)
			for _, c in ipairs(e.children or {}) do
				if c.class == "IngameObjectiveDisplay" or c.class == "IngameObjectiveTaskDisplay" then
					found[#found + 1] = c
				elseif depth < 3 then
					walk(c, depth + 1)
				end
			end
		end

		for _, root in ipairs(gui.globalParents or {}) do
			if root.class == "IngameMenuBlackBar" or root.class == "IngameObjectiveDisplay" then
				if root.class == "IngameObjectiveDisplay" then
					found[#found + 1] = root
				end

				walk(root, 0)
			end
		end

		lobbyUI.hiddenObjectives = found
	end

	for _, e in ipairs(lobbyUI.hiddenObjectives or {}) do
		if e:isValid() then
			pcall(open and e.hide or e.show, e)
		end
	end

	if not open then
		lobbyUI.hiddenObjectives = nil
	end
end)

-- Sounds: someone joined the lobby (not in a level: the toast is enough there), a join request (host, anywhere).
session.onPlayer(function(event, n)
	if event == "joined" and n ~= session.myId() and not inLevel() then
		sfx("join")
	end
end)

session.onPending(function()
	sfx("request")
end)

-- The whole lobby at menu.SCALE (coop/menu.lua): its build and the frame's in-place updates.
build = COOP.menu.scaledFn(build)
COOP.menu.scaleThink("CoopLobbyFrame")
