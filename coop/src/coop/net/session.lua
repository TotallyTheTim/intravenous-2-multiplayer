-- Online session: role (host/client), roster, handshake, message routing, status. Gameplay sync modules
-- register message handlers with session.on(type, fn), lifecycle hooks via session.onState(fn) and
-- per-player join/leave hooks via session.onPlayer(fn).
--
-- Players have network IDs: host 1, joiners 2..maxPlayers (lowest free, assigned by the host). Every message
-- carries its sender's ID (n). Joiners only talk to the host; the host forwards player messages (RELAY) to
-- the other joiners, with n set from the connection it came in on.

local session = {
	role = nil, -- nil | "host" | "client"
	state = "offline", -- offline | listening | connecting | handshake | ready
	handlers = {},
	stateHooks = {},
	playerHooks = {},
	maxPlayers = 4, -- host setting (2..COOP.MAX_PLAYERS)
	roster = {}, -- n -> { n, name, color, key (host only) }
	keyToId = {}, -- host: transport peer key -> n
	myAssignedId = nil, -- joiner: ID the host gave us
	-- Host (Steam): joiners without this session's invite secret wait here for approve/deny: { key, name, since }.
	pending = {},
	pendingHooks = {},
	APPROVAL_WAIT = 120, -- s a joiner waits for the host's answer before giving up
	MAX_PENDING = 8,
	colorSeed = 0, -- hue (degrees) of the first auto colour; the host picks it per session, the roster carries it
	AUTO_S = 0.65, AUTO_V = 1, -- auto colours: fixed saturation and value, readable on the dark HUD
	-- What the host picked for the next match (session.setLobby). The same table for the whole run: joiners fill and
	-- empty it in place, so whoever holds a reference keeps seeing the current state.
	lobby = {},
	lobbyHooks = {},
	ROSTER_EVERY = 0.5, -- s between roster resends for slot status changes (a level load changes it a few times)
	PRESENCE_EVERY = 1, -- s between Steam rich presence checks
	-- state is what the screens and hooks see; phase the connection's real step. They differ only while a joiner
	-- reconnects or follows a handed-over session (session.retry): connecting/handshake/approval then show as
	-- "reconnecting" or "handover".
	phase = "offline",
	-- Host: players whose connection dropped (no clean leave), slot held for RECONNECT_SECS: n -> { n, name, color,
	-- steamId, sid, via, ver, joined, untilT }. Not in the roster (gameplay never sees them); joiners get a copy.
	lost = {},
	RECONNECT_SECS = 60, -- joiner: retry this long after losing the host; host: hold a lost player's slot this long
	RETRY_EVERY = 3, -- s between reconnect attempts
	HANDOVER_SECS = 25, -- s a player tries to reach the new host after Make host (then the fallback)
	ACT_EVERY = 0.3, -- s at least between a joiner's activity reports (typing/editing)
	lastEnd = nil, -- joiner: how its last session ended (session.onEnded)
	endedHooks = {},
}

-- A max-players value from settings, a menu or the wire, as 2..COOP.MAX_PLAYERS (missing: 8, a sane default even
-- when the cap is raised further).
function session.clampMax(v)
	return math.max(2, math.min(COOP.MAX_PLAYERS, math.floor(tonumber(v) or 8)))
end

-- HSV (hue in degrees, s and v 0..1) as "#rrggbb".
function session.hsvHex(h, s, v)
	h = (h % 360) / 60

	local c = v * s
	local x = c * (1 - math.abs(h % 2 - 1))
	local r, g, b = unpack(({ { c, x, 0 }, { x, c, 0 }, { 0, c, x }, { 0, x, c }, { x, 0, c }, { c, 0, x } })[math.floor(h) % 6 + 1])
	local m = v - c

	return string.format("#%02x%02x%02x", math.floor((r + m) * 255 + 0.5), math.floor((g + m) * 255 + 0.5), math.floor((b + m) * 255 + 0.5))
end

-- Auto colour of the i-th of count players: hues spread evenly round the wheel from the seed (2 players 180 degrees
-- apart; 64 are 5.6 degrees apart, close but distinct).
function session.spreadColor(i, count, seed)
	return session.hsvHex((seed or 0) + (i - 1) * 360 / math.max(1, count), session.AUTO_S, session.AUTO_V)
end

-- Auto colour of network ID n in the current roster: i = its place among the IDs in, count = how many are in. Every
-- screen has the same roster and seed, so the same colours; they shift when someone joins or leaves. A colour the
-- player picked (roster colour) overrides it (session.playerColor).
function session.autoColor(n)
	n = tonumber(n) or 0

	local i, count = 1, 0

	for m in pairs(session.roster) do
		count = count + 1

		if m < n then
			i = i + 1
		end
	end

	return session.spreadColor(i, session.roster[n] and count or count + 1, session.colorSeed)
end

COOP.net.session = session

local transport = COOP.net.transport

-- Messages other joiners need too: the host forwards them. Player messages, and everything an entity's owner
-- sends (coop/net/own.lua: a joiner's entities reach the other joiners through the host).
local RELAY = {
	ps = true, act = true, wep = true, climb = true, dact = true, int = true, loadout = true, wall = true, wdrop = true,
	lamp = true, disrupt = true, zsmash = true, vreq = true, vack = true, thr = true, thrx = true, thrp = true, fire = true,
	hp = true, bleed = true, bleedset = true, revstart = true, revend = true, rev = true, hit = true, hand = true,
	took = true, npcs = true, ndie = true, nfire = true, ntalk = true, nrem = true, nchk = true,
	doors = true, cams = true, boxes = true, boxset = true, cambreak = true, caught = true, lomenu = true, dbreak = true, knife = true, npose = true,
	mfail = true,
	ping = true, -- coop/ping.lua
	pdmg = true, -- pvp mod: damage that was actually applied, so every screen's round board matches
	pmine = true, -- pvp mod: a motion mine went off
}

-- Relayed without delivery guarantee (streams that are re-sent anyway).
local UNRELIABLE = { vreq = true, vack = true, ps = true, rev = true, npcs = true, doors = true, cams = true, boxes = true, thrp = true, fire = true }

-- A joiner's ps reaches another joiner at full rate while they are within PS_NEAR units of each other (both
-- positions: the host's copy of everyone's latest ps). Farther apart, i.e. nothing of that teammate on screen (the
-- off-screen pointer and the puppet keep moving on 1 packet in PS_FAR_NTH), so the host's biggest stream (ps = 2/3
-- of its upload at 8 players, 2026-10-31) shrinks when the team spreads out. The host itself hears everyone at full rate.
session.PS_NEAR = 1500
session.PS_FAR_NTH = 3
local psFar = {} -- from * 100 + to -> that pair's ps count while far

local function relayPs(msg, to)
	local sp = COOP.net.players
	local s = sp and sp.states and sp.states[to]

	if not (s and s.x and s.y and msg.x and msg.y) or (msg.x - s.x) ^ 2 + (msg.y - s.y) ^ 2 < session.PS_NEAR ^ 2 then
		return true
	end

	local k = msg.n * 100 + to
	local c = (psFar[k] or 0) + 1

	psFar[k] = c

	return c % session.PS_FAR_NTH == 0
end

-- A display name as valid UTF-8 of at most maxBytes: cut at a character boundary, broken sequences dropped. A name cut
-- by bytes ("da, я подходж" + half a "и") is invalid UTF-8, and LÖVE's text drawing then errors every frame.
function session.cleanName(s, maxBytes)
	if type(s) ~= "string" then
		return ""
	end

	local out, i, n = {}, 1, #s
	local len = 0

	while i <= n do
		local c = s:byte(i)
		local size = c < 0x80 and 1 or (c >= 0xC2 and c <= 0xDF) and 2 or (c >= 0xE0 and c <= 0xEF) and 3
			or (c >= 0xF0 and c <= 0xF4) and 4 or 0
		local ok = size > 0 and i + size - 1 <= n

		for k = 1, size - 1 do
			local cc = ok and s:byte(i + k)

			ok = ok and cc >= 0x80 and cc <= 0xBF
		end

		if ok and c >= 0x20 and c ~= 0x7F then
			if len + size > maxBytes then
				break
			end

			out[#out + 1] = s:sub(i, i + size - 1)
			len = len + size
		end

		i = i + (ok and size or 1)
	end

	return table.concat(out)
end


assert(session.cleanName("da, \209\143 \208\191\208", 96) == "da, \209\143 \208\191", "a half character at the end goes")
assert(session.cleanName("\208\191\208\190", 3) == "\208\191", "the cut never splits a character")
assert(session.cleanName("Tim", 24) == "Tim" and session.cleanName(nil, 24) == "")

-- Several modules may listen to one message type ("loaded": snapshot and loadout); all of them run.
function session.on(msgType, fn)
	local list = session.handlers[msgType] or {}

	list[#list + 1] = fn
	session.handlers[msgType] = list
end

function session.onState(fn)
	session.stateHooks[#session.stateHooks + 1] = fn
end

-- fn(event, n, entry): event "joined" | "left"
function session.onPlayer(fn)
	session.playerHooks[#session.playerHooks + 1] = fn
end

-- Lobby state ----------------------------------------------------------------------------------------------
-- Host-authoritative: mode ("campaign" or a PVP mode id), modeLabel (a campaign's name for the campaign), cp (the
-- campaign's id, game.campaignsByID; coop/menu_lobby.lua), map ("random" or a map id), mapLabel, hp (1..3),
-- fog, ric, pol (booleans), open (public-list joins skip approval), public (read-only here: a Steam lobby lists this
-- session). Labels are the host's English text; screens translate them (COOP.T). Values are strings, numbers or
-- booleans; a patch replaces each value it names and false is a value like any other (there is no delete). Keys
-- this file doesn't know pass through untouched, so other mods can add their own.
--   lobby (reliable, host -> joiners): { s = patch }. The welcome carries the whole table (welcome.lobby).

-- fn(lobby, patch) after any change on this machine (host, joiner, offline).
function session.onLobby(fn)
	session.lobbyHooks[#session.lobbyHooks + 1] = fn
end

local function fireLobby(patch)
	for _, fn in ipairs(session.lobbyHooks) do
		COOP.log.guard("net lobby hook", fn, session.lobby, patch)
	end
end

local LOBBY_TYPES = { string = true, number = true, boolean = true }

-- Plain values under short string keys only; strings as valid UTF-8 of a sane length (they reach other players'
-- screens and Steam). Also what a joiner keeps of the host's messages.
local function cleanLobby(patch)
	local out = {}

	for k, v in pairs(type(patch) == "table" and patch or {}) do
		if type(k) == "string" and #k <= 32 and LOBBY_TYPES[type(v)] and v == v then -- v == v: no NaN
			out[k] = type(v) == "string" and session.cleanName(v, 200) or v
		end
	end

	return out
end

-- Merge a cleaned patch; the changed part (nil if nothing changed). Host: sent on to the joiners.
local function mergeLobby(patch)
	local changed

	for k, v in pairs(patch) do
		if session.lobby[k] ~= v then
			session.lobby[k] = v
			changed = changed or {}
			changed[k] = v
		end
	end

	if changed then
		if session.isHost() then
			session.send({ t = "lobby", s = changed }, true)
		end

		fireLobby(changed)
	end

	return changed
end

-- Host (or offline, so a menu can show its choices before hosting): merge patch into session.lobby. False for a
-- joiner (the host decides) or when nothing changed. `public` is the session's own business and is ignored here.
function session.setLobby(patch)
	if session.isClient() then
		return false
	end

	local p = cleanLobby(patch)

	p.public = nil

	return mergeLobby(p) ~= nil
end

local function clearLobby()
	if next(session.lobby) == nil then
		return
	end

	for k in pairs(session.lobby) do
		session.lobby[k] = nil
	end

	fireLobby({})
end

session.on("lobby", function(msg)
	if session.isClient() and session.myAssignedId then
		mergeLobby(cleanLobby(msg.s))
	end
end)

-- Lobby keys that belong to one moment, not to the host's settings: the public flag, the Play countdown, the last
-- match's result. Never saved (coop/menu.lua) nor carried into another hosting (applyLobby).
function session.volatileKey(k)
	return k == "public" or k == "cd" or k == "cdr" or k == "cdc" or k == "resultId" or type(k) == "string" and k:match("^last") ~= nil
end

-- The PVP mod, if installed (co-op works without it).
local function pvpMod()
	local p = COOP.native and COOP.native.G and COOP.native.G.PVP

	return type(p) == "table" and p or nil
end

session.PVP_KEYS = { "mode", "map", "hp", "wins", "fog", "ric", "pol", "teams", "tdmg" }

-- Host (or offline): take over a lobby table's settings (a saved one, the previous host's after Make host, Host for
-- friends with the same settings). Volatile keys stay out; a PVP mode this machine lacks becomes the campaign.
-- pvpToo: also set them as this machine's PVP options (pvp.setOption: they're what PVP publishes when hosting).
function session.applyLobby(lobby, pvpToo)
	local p = cleanLobby(lobby)

	for k in pairs(p) do
		if session.volatileKey(k) then
			p[k] = nil
		end
	end

	local pvp = pvpMod()

	if p.mode ~= nil and p.mode ~= "campaign" and not (pvp and type(pvp.modes) == "table" and pvp.modes[p.mode]) then
		p.mode, p.modeLabel = "campaign", "Campaign"
	end

	session.setLobby(p)

	if pvpToo and pvp and type(pvp.setOption) == "function" then
		for _, k in ipairs(session.PVP_KEYS) do
			if p[k] ~= nil and not (k == "mode" and p.mode == "campaign") then
				pcall(pvp.setOption, k, p[k])
			end
		end

		session.setLobby(p) -- setOption("mode") may republish PVP's own labels over the carried ones
	end
end

-- Slot status: where each player's game is. Every machine reports its own; the host's roster carries them.
--   pst (reliable, joiner -> host): { st = "menu" | "loading" | "level" }
session.SLOT_STATUS = { menu = true, loading = true, level = true }

function session.myStatus()
	local G = COOP.native and COOP.native.G
	local ls = G and G.loadingScreen
	local snap = COOP.net.snapshot

	-- A joiner is loading from the host's world message until that world is in (snapshot.loading), loading screen
	-- or not.
	if ls and ls.active or session.isClient() and snap and snap.loading then
		return "loading"
	end

	return game.worldObject and "level" or "menu"
end

-- "menu" | "loading" | "level" for player n; nil if n isn't in the session. This player's own is always current.
function session.statusOf(n)
	local e = session.roster[n]

	if not e then
		return nil
	end

	if n == session.myId() then
		return session.myStatus()
	end

	return e.st or "menu"
end

session.on("pst", function(msg)
	local e = session.isHost() and msg.n ~= 1 and session.roster[msg.n]

	if e and session.SLOT_STATUS[msg.st] and e.st ~= msg.st then
		e.st = msg.st
		session.rosterDirty = true
	end
end)

-- Activity (session.myActivity), throttled like pst.
--   pact (reliable, joiner -> host): { a = "typing" | "editing" | "" (nothing) }
session.on("pact", function(msg)
	local e = session.isHost() and msg.n ~= 1 and session.roster[msg.n]
	local act = session.ACTIVITIES and session.ACTIVITIES[msg.a] and msg.a or nil

	if e and e.act ~= act then
		e.act = act
		session.rosterDirty = true
	end
end)

-- Connecting has no toast: the Multiplayer panel shows it (loader + Cancel).
-- A normal leave says nothing; a join that never got in says why it couldn't.
-- Reasons the host gives (reject.code) or the wait ends with: session.stateReason is the code, this the text.
session.REASONS = {
	denied = "The host didn't let you in",
	kicked = "Kicked by the host",
	banned = "You were banned from this lobby",
	timeout = "The host didn't answer your join request",
	host_left = "The host left the session",
	lost = "Connection to the host lost",
	handover_failed = "Couldn't reach the new host",
}

function session.reasonText(reason)
	return COOP.T(session.REASONS[reason] or tostring(reason))
end

local NOTICES = {
	offline = function(reason, prev)
		if not reason or reason == "left" or reason == "cancelled" or reason == "handover" or session.retry then
			return nil
		end

		if session.REASONS[reason] then
			return session.reasonText(reason)
		end

		return COOP.T(prev == "ready" and "Disconnected: %s" or "Can't join: %s", COOP.T(reason))
	end,
	-- Steam's "Join Game" can start a join with no co-op panel open.
	approval = function()
		return COOP.T("Waiting for the host to let you in")
	end,
}

local MASKED = { connecting = true, handshake = true, approval = true, reconnecting = true, handover = true }

local function setState(state, reason)
	local prev = session.state

	if state == "offline" then
		session.wasIn = session.phase == "ready" -- the Multiplayer panel: "Disconnected" vs "Couldn't connect"
	end

	-- "reconnecting" / "handover" are only shown: the connection itself is between attempts (offline).
	session.phase = (state == "reconnecting" or state == "handover") and "offline" or state

	-- Reconnecting / following a new host: the attempts' steps all show as one state.
	local r = session.retry

	if r and MASKED[state] then
		state = r.purpose == "handover" and "handover" or "reconnecting"

		if state == prev then
			return
		end
	elseif state == "ready" and r then
		session.retry, session.reconnectUntil, session.handoverTo = nil, nil, nil

		if r.purpose == "reconnect" then
			session.lastEnd = nil -- back in: nothing ended after all
		end
	end

	session.state = state
	session.stateReason = reason -- shown in the Multiplayer panel (why a join failed, who we're joining)
	COOP.log.info("net: " .. state .. (reason and (" (" .. reason .. ")") or ""))

	local notice = NOTICES[state] and NOTICES[state](reason, prev)

	if notice then
		COOP.notify(notice, 5)
	end

	for _, fn in ipairs(session.stateHooks) do
		COOP.log.guard("net state hook", fn, state)
	end
end

local function firePlayer(event, n, entry)
	for _, fn in ipairs(session.playerHooks) do
		COOP.log.guard("net player hook", fn, event, n, entry)
	end
end

function session.isHost()
	return session.role == "host"
end

function session.isClient()
	return session.role == "client"
end

function session.ready()
	return session.state == "ready"
end

function session.myId()
	if session.role == "client" then
		return session.myAssignedId or 0
	end

	return 1
end

-- The network IDs of the other players in the session, ascending.
function session.peerIds()
	local ids = {}

	for n in pairs(session.roster) do
		if n ~= session.myId() then
			ids[#ids + 1] = n
		end
	end

	table.sort(ids)

	return ids
end

function session.playerName(n)
	local e = session.roster[n]

	return e and e.name or ("Player " .. tostring(n))
end

-- The player's SteamID (decimal string) for their profile picture (steam.avatar); nil on enet or before the roster.
-- Host: the transport key Steam vouches for, not the self-reported hello sid. On the wire: roster "sid".
function session.playerSteamId(n)
	local e = session.roster[n]

	return e and e.steamId
end

function session.playerColor(n)
	local e = session.roster[n]

	return e and e.color or session.autoColor(n)
end

-- This player's identity, from the Multiplayer settings (coop/menu.lua), Steam name as fallback.
function session.myIdentity()
	local s = COOP.settings or {}
	local steam = COOP.net.steam
	local steamName = steam and steam.available and steam.myName() or "Player"
	local name = s.name and s.name:match("^%s*(.-)%s*$") or ""

	return {
		name = session.cleanName(name ~= "" and name or steamName, 96),
		color = s.color, -- nil: auto (session.autoColor)
	}
end

-- joined: the host's love.timer time it came in (each screen turns it into "N min ago" with session.hostTime).
local function rosterForWire()
	local list = {}

	for n, e in pairs(session.roster) do
		list[#list + 1] = { n = n, name = e.name, color = e.color, seed = n == 1 and session.colorSeed or nil, st = e.st, via = e.via,
			sid = e.steamId, act = e.act, ver = e.ver, joined = e.joined }
	end

	return list
end

-- The held slots (session.lost) as the roster message carries them.
local function lostForWire()
	local list = {}

	for n, e in pairs(session.lost) do
		list[#list + 1] = { n = n, name = e.name, color = e.color, sid = e.steamId, via = e.via, ver = e.ver, joined = e.joined }
	end

	return list
end

--   roster (reliable, host -> joiners): { roster = { { n, name, color, seed, st, via, sid, act, ver, joined }, ... },
--   lost = { held slots, same fields }, hnow = the host's clock }
local function rosterMsg()
	return { t = "roster", roster = rosterForWire(), lost = lostForWire(), hnow = love.timer.getTime() }
end

local function sendRoster()
	session.send(rosterMsg(), true)
end

-- The host's clock (love.timer) as this screen estimates it: roster times (joined) are on it.
function session.hostTime()
	return love.timer.getTime() + (session.isClient() and session.hostClock or 0)
end

-- What this player is doing in the lobby, shown next to its name: nil, "typing" (a chat line or the lobby's chat box
-- has the keyboard) or "editing" (the Name and colour screen is open). session.setActivity overrides the guess.
session.ACTIVITIES = { typing = true, editing = true }

function session.setActivity(act)
	session.actSet = session.ACTIVITIES[act] and act or nil
end

function session.myActivity()
	if session.actSet then
		return session.actSet
	end

	-- The lobby's chat box reports through setActivity (menu_lobby.lua), not read here: build() deselects it for a moment.
	local chat, menu = COOP.chat, COOP.menu
	local f = menu and menu.frame

	if chat and chat.open then
		return "typing"
	elseif f and f.coopYou and f:isValid() then
		return "editing"
	end

	return nil
end

-- Everything the lobby's player pop-up shows about player n (also a held slot: st "lost"); nil if unknown.
-- { ping = ms|nil, ver, via = "friend"|"code"|"browser"|nil, joinedAgo = s|nil, act, st = "menu"|"loading"|"level"|"lost",
--   steamId, name }
function session.playerInfo(n)
	n = tonumber(n)

	local e = n and session.roster[n]
	local lost = n and not e and session.lost[n]

	e = e or lost

	if not e then
		return nil
	end

	local me = n == session.myId() and session.role ~= nil
	local joined = tonumber(e.joined)

	return {
		ping = not lost and session.pingTo(n) or nil,
		ver = me and COOP.VERSION or e.ver,
		via = session.VIA[e.via] and e.via or nil,
		joinedAgo = joined and math.max(0, math.floor(session.hostTime() - joined)) or nil,
		act = not lost and (me and session.myActivity() or e.act) or nil,
		st = lost and "lost" or session.statusOf(n),
		steamId = e.steamId,
		name = e.name,
	}
end

-- Name or colour changed in the Multiplayer panel. The host's roster is what everyone shows, so the host
-- updates it and sends it round; a joiner asks the host ("ident").
--   ident (reliable, joiner -> host): { name, color = "#rrggbb" or nil for auto }
function session.updateIdentity()
	local me = session.myIdentity()

	if session.isHost() and session.roster[1] then
		session.roster[1].name = session.cleanName(me.name, 96)
		session.roster[1].color = me.color
		sendRoster()
	elseif session.isClient() and session.myAssignedId then
		session.send({ t = "ident", name = me.name, color = me.color }, true)
	end
end

-- to: a network ID, or nil for everyone (host: every joined player; joiner: the host).
-- bulk: a big one-off transfer on its own channel (transport.send); only the world snapshot uses it.
-- channel: a transport channel of its own (chat).
-- transport.send plus upload bookkeeping: session.tx[type] = bytes sent since the heartbeat last read it (log.lua).
local function tx(msg, reliable, to, bulk, channel)
	local bytes = transport.send(msg, reliable, to, bulk, channel)

	if bytes then
		session.tx = session.tx or {}
		session.tx[msg.t] = (session.tx[msg.t] or 0) + bytes
	end

	return bytes
end

function session.send(msg, reliable, to, bulk, channel)
	msg.n = msg.n or session.myId()

	if session.role == "host" then
		if to then
			local e = session.roster[to]

			return e and e.key and tx(msg, reliable, e.key, bulk, channel) or false
		end

		local sent = false

		for n, e in pairs(session.roster) do
			if e.key then
				sent = tx(msg, reliable, e.key, bulk, channel) or sent
			end
		end

		return sent
	end

	return tx(msg, reliable, nil, bulk, channel)
end

-- kind: "steam" (friends over Steam P2P) or "enet" (address; localhost testing / LAN).
-- opts: { maxPlayers = 2..COOP.MAX_PLAYERS }
function session.host(kind, opts)
	kind = kind or "enet"
	session.retry, session.reconnectUntil, session.handoverTo = nil, nil, nil

	if not transport.available(kind) then
		COOP.log.error("net: " .. kind .. " networking unavailable")

		return
	end

	local ok, err = transport.listen(kind)

	if not ok then
		COOP.log.error("net: cannot host: " .. err)

		return
	end

	local me = session.myIdentity()

	session.role, session.kind = "host", kind
	session.maxPlayers = session.clampMax(opts and opts.maxPlayers or (COOP.settings or {}).maxPlayers)
	session.colorSeed = love.math.random(0, 359) -- love.math is seeded at startup; plain math.random isn't
	session.roster = { [1] = { n = 1, name = me.name, color = me.color, ver = COOP.VERSION, joined = love.timer.getTime(),
		steamId = kind == "steam" and COOP.net.steam.available and COOP.net.steam.key(COOP.net.steam.me()) or nil } }
	session.keyToId, session.lost = {}, {}
	-- trusted: let in once this hosting (code or approval), rejoins skip the approval. kicked: approval even with a code.
	-- banned: refused outright for the rest of this hosting, code or not.
	session.pending, session.trusted, session.kicked, session.banned = {}, {}, {}, {}
	session.roster[1].st = session.myStatus()
	session.rosterDirty, session.presenceKey = nil, nil
	session.newInviteCode()

	-- The lobby choices made before (or in an earlier hosting) stay; a first hosting starts on the campaign.
	if session.ownLobby then
		mergeLobby(session.ownLobby)
		session.ownLobby = nil
	end

	local public = kind == "steam" and opts and opts.public and COOP.net.lobby and COOP.net.lobby.available or false

	mergeLobby({
		mode = session.lobby.mode or "campaign",
		modeLabel = session.lobby.modeLabel or (session.lobby.mode == nil and "Campaign" or nil),
		open = session.lobby.open == true,
		public = public,
	})
	setState("listening", (kind == "steam" and "Steam friends can join" or ("port " .. transport.PORT)) .. ", up to " .. session.maxPlayers .. " players")
	if kind == "steam" then
		COOP.net.steam.setHosting(true, "Hosting co-op, up to " .. session.maxPlayers .. " players")

		-- Public: also listed in the server browser (coop/net/lobby.lua); strangers from it need approval unless
		-- the host opened the lobby (session.lobby.open).
		if public then
			COOP.net.lobby.host(session.maxPlayers, { name = me.name })
		end
	end
end

-- Where a join started, sent in the hello (the host checks it, see verifyVia): "code" (invite code or Steam invite,
-- carries the secret), "browser" (the public list), "friend" (Join friend, Steam's "Join Game").
session.VIA = { code = true, browser = true, friend = true }

-- target: friend's SteamID key for "steam", "ip:port" for "enet". label: what to show while connecting.
-- secret: from the host's invite code (steam.parseJoin); without it a Steam host has to approve the join.
-- via: see session.VIA; missing: "code" with a secret, else "friend" (steam.lua's Steam join path passes none).
local function joinRaw(kind, target, label, secret, via)
	if not transport.available(kind) then
		COOP.log.error("net: " .. kind .. " networking unavailable")

		return
	end

	session.role, session.kind = "client", kind
	session.joinLabel = label or target
	session.joinTarget = target -- Find game: no Join on the host you're already with
	session.joinStartedAt = love.timer.getTime()
	session.roster, session.keyToId, session.myAssignedId = {}, {}, nil
	session.joinSecret = type(secret) == "string" and secret or nil
	session.joinVia = session.VIA[via] and via or (session.joinSecret and "code" or "friend")
	session.joinInfo, session.sentSt, session.presenceKey = nil, nil, nil

	-- This player's own choices (from hosting or the offline menu) wait for its next hosting; the host's fill the
	-- table while joined.
	if next(session.lobby) ~= nil then
		session.ownLobby = cleanLobby(session.lobby)
	end

	clearLobby()
	session.helloTries, session.helloRestarts = 0, 0
	session.hostClock, session.sentAct, session.lost = nil, nil, {}
	transport.connect(kind, target)
	setState("connecting", label or target)
end

-- A join the player (or a script) starts: any reconnect or handover still running gives way to it.
function session.join(kind, target, label, secret, via)
	session.retry, session.reconnectUntil, session.handoverTo = nil, nil, nil

	return joinRaw(kind, target, label, secret, via)
end

-- fn(lastEnd) when a joined session ends for this joiner by itself (host left, connection lost for good, kicked...):
-- the end dialogs. Not for the player's own Leave or Cancel.
function session.onEnded(fn)
	session.endedHooks[#session.endedHooks + 1] = fn
end

local function fireEnded()
	for _, fn in ipairs(session.endedHooks) do
		COOP.log.guard("net ended hook", fn, session.lastEnd)
	end
end

-- Leaves that are this player's own doing (no end dialog).
local OWN_LEAVE = { left = true, cancelled = true, handover = true }

-- session.lastEnd from the session being left: { reason, hostName, lobby = copy, max, at }.
local function endInfo(reason)
	local copy = {}

	for k, v in pairs(session.lobby) do
		copy[k] = v
	end

	return { reason = reason, hostName = session.playerName(1), lobby = copy, max = session.maxPlayers, at = love.timer.getTime() }
end

local function teardown(reason)
	local ended = session.isClient() and session.myAssignedId and not session.retry and not OWN_LEAVE[reason or "left"]
		and not tostring(reason):match("^joining")

	if ended then
		session.lastEnd = endInfo(reason)
	end

	transport.close()
	COOP.net.steam.setHosting(false)

	if COOP.net.lobby then
		COOP.net.lobby.close() -- the listing goes now, not at the lobby's next check
	end

	local wasRole = session.role

	session.role, session.roster, session.keyToId, session.myAssignedId = nil, {}, {}, nil
	session.secret, session.joinSecret, session.pending = nil, nil, {}
	session.held = nil
	session.joinInfo, session.joinVia, session.sentSt, session.rosterDirty, session.presenceKey = nil, nil, nil, nil, nil

	-- A joiner's copy was the host's; a host keeps its own choices for the next hosting, only no longer listed.
	if wasRole == "client" then
		clearLobby()
	elseif session.lobby.public then
		mergeLobby({ public = false })
	end

	session.lost = {}
	setState("offline", reason)

	if ended then
		fireEnded()
	end

	return wasRole
end

-- Leave the session (or stop reconnecting). A clean leave says so ("bye", reliable, before the connection
-- closes): the other side then doesn't hold a slot for this player or try to reconnect.
--   bye (reliable, either way): {}
function session.leave(reason)
	session.retry, session.reconnectUntil, session.handoverTo = nil, nil, nil

	if session.role and session.phase ~= "offline" then
		session.send({ t = "bye" }, true)
	end

	return teardown(reason)
end

local function joinedCount()
	local c = 0

	for _ in pairs(session.roster) do
		c = c + 1
	end

	return c
end

local LIVES_EN = { [-1] = "infinite", [0] = "dead = dead" }

-- The lobby in one table for the waiting screen, rich presence and the public listing, in the host's English (screens
-- translate the labels): { mode, modeLabel, map, mapLabel, n, max, rules, open }. map/mapLabel are nil when nothing
-- was picked (the campaign has no map choice).
function session.lobbySummary()
	local l = session.lobby
	local mode = type(l.mode) == "string" and l.mode ~= "" and l.mode or "campaign"
	local rules

	if mode == "campaign" then
		-- The host's own rules (a joiner's COOP.rules are the host's too).
		local r = COOP.rules or {}
		local lives = r.lives or -1

		rules = string.format("Friendly fire %s, outlines %s, lives %s", r.ff and "on" or "off", r.outlines and "on" or "off",
			LIVES_EN[lives] or tostring(lives))
	elseif type(l.rulesText) == "string" then
		rules = l.rulesText -- the PVP mod's own line
	else
		local parts = { ({ "Normal health", "Double health", "Triple health" })[tonumber(l.hp) or 1] or "Normal health" }

		parts[#parts + 1] = l.fog and "fog of war" or nil
		parts[#parts + 1] = l.ric and "ricochet party" or nil
		parts[#parts + 1] = l.pol and "player outlines" or nil
		rules = table.concat(parts, ", ")
	end

	return {
		mode = mode,
		modeLabel = type(l.modeLabel) == "string" and l.modeLabel or (mode == "campaign" and "Campaign" or mode),
		map = type(l.map) == "string" and l.map or nil,
		mapLabel = type(l.mapLabel) == "string" and l.mapLabel or (type(l.map) == "string" and l.map or nil),
		n = session.role and joinedCount() or 1,
		max = session.maxPlayers,
		rules = rules,
		open = l.open == true,
	}
end

-- reason: an English template and its values; the joiner shows it in its own language (rk/ra), older versions
-- read the English `reason`.
local function refuse(key, fmt, name, ...)
	local reason = fmt:format(...)

	transport.send({ t = "reject", reason = reason, rk = fmt, ra = { ... }, n = 1 }, true, key)
	transport.drop(key)
	COOP.log.info("net: refused a joiner: " .. reason)
	-- The host was never told it turned a friend away.
	COOP.notify(COOP.T("%s couldn't join: %s", session.cleanName(name, 96) ~= "" and session.cleanName(name, 96)
		or COOP.T("A player"), COOP.T(fmt, ...)), 6)
end

-- Host: who a joiner is across rejoins (its Steam ID; its name without Steam), for what the host keeps per
-- player (loadouts). Two copies of one account (local tests) are told apart by their network ID.
local function playerKey(msg, name, n)
	local sid = (type(msg.sid) == "string" and msg.sid ~= "" and msg.sid or "name:" .. name):sub(1, 64)

	for _, e in pairs(session.roster) do
		if e.sid == sid then
			return sid .. "#" .. n
		end
	end

	return sid
end

function session.playerKey(n)
	local e = session.roster[n]

	return e and e.sid
end

-- Invite code ----------------------------------------------------------------------------------------------
-- Steam hosting makes a 40-bit secret; the code (steam.encodeInvite) carries it with the host's SteamID. A hello
-- with the secret joins in one go; anything else (the rich presence "Join Game", the friends list, old SteamID-only
-- codes, a wrong secret) waits in session.pending for the host. enet (localhost tests, LAN) has no gate.

function session.inviteCode()
	local steam = COOP.net.steam

	return session.isHost() and session.secret and steam.encodeInvite(steam.key(steam.me()), session.secret) or nil
end

-- A new secret: codes given out before stop working (players already in, or let in once, stay trusted).
function session.newInviteCode()
	if not (session.isHost() and session.kind == "steam") then
		return nil
	end

	session.secret = COOP.net.steam.newSecret()

	return session.inviteCode()
end

-- A Steam invite to one friend that carries the code, so they skip the approval. steamId: uint64 or key string.
function session.inviteFriend(steamId)
	local steam, code = COOP.net.steam, session.inviteCode()

	if not code or steamId == nil then
		return false
	end

	return steam.inviteFriend(type(steamId) == "string" and steam.id(steamId) or steamId, code)
end

-- fn(entry) when someone new starts waiting for approval (the UI's toast).
function session.onPending(fn)
	session.pendingHooks[#session.pendingHooks + 1] = fn
end

local function secretOk(sec)
	return type(sec) == "string" and session.secret ~= nil and #sec == #session.secret and sec == session.secret
end

-- Host: is this SteamID key one of the host's Steam friends? Asked once per hello, never trusted from the hello.
local function friendOfHost(key)
	local steam = COOP.net.steam
	local ok, list = pcall(steam.allFriends)

	for _, id in ipairs(ok and list or {}) do
		if steam.key(id) == key then
			return true
		end
	end

	return false
end

-- Host: in our public Steam lobby (the browser's way in), now or when the transport let them in.
local function inPublicLobby(key)
	local lobby = COOP.net.lobby

	return transport.lobbyAccepted and transport.lobbyAccepted[key] or lobby ~= nil and lobby.isMember(key) or false
end

-- Host: which way a joiner really came, from what the host can check itself (the hello's via is only a hint
-- between two true answers): the secret -> "code"; a member of our public lobby -> "browser"; a Steam friend ->
-- "friend"; else "unknown". Also whether it is a Steam friend at all (a friend can come from the list too).
local function verifyVia(msg, key)
	if session.kind ~= "steam" then
		return "direct", false
	end

	local friend, member = friendOfHost(key), inPublicLobby(key)

	if secretOk(msg.sec) then
		return "code", friend
	elseif member and (msg.via == "browser" or not friend) then
		return "browser", friend
	elseif friend then
		return "friend", friend
	end

	return member and "browser" or "unknown", friend
end

-- Steam keys are the sender's real SteamID (the transport's, not anything the hello claims). Kicked players always
-- wait for the host; anyone let in once this hosting doesn't; a code doesn't; a friend doesn't while the host has
-- auto-accept on (COOP.settings.autoFriends); a public-list join doesn't while the lobby is open (session.lobby.open).
-- Host: the held slot (session.lost) a joiner comes back to: the same SteamID (Steam: the transport key), else the
-- same player key (hello sid, or its name without Steam).
local function lostSlotFor(key, msg)
	local sid = type(msg.sid) == "string" and msg.sid ~= "" and msg.sid or "name:" .. session.cleanName(msg.name, 96)

	for n, e in pairs(session.lost) do
		if session.kind == "steam" and e.steamId == key or session.kind ~= "steam" and e.sid and e.sid:gsub("#%d+$", "") == sid:sub(1, 64) then
			return n, e
		end
	end
end

local function needsApproval(key, via, friend)
	if session.kind ~= "steam" then
		return false
	elseif session.kicked[key] then
		return true
	elseif session.trusted[key] or via == "code" or lostSlotFor(key, {}) then
		return false
	elseif friend and (COOP.settings or {}).autoFriends ~= false then
		return false
	elseif via == "browser" and session.lobby.open == true then
		return false
	end

	return true
end

local function takePending(key)
	for i, p in ipairs(session.pending) do
		if p.key == key then
			return table.remove(session.pending, i)
		end
	end
end

-- wait (reliable, host -> joiner): you're on the host's approval list. info: session.lobbySummary(), what the
-- joiner would join (its waiting screen).
local function waitForHost(msg, key, via)
	for _, p in ipairs(session.pending) do
		if p.key == key then
			p.hello, p.via = msg, via -- a repeated hello: keep the newest
			transport.send({ t = "wait", n = 1, info = session.lobbySummary() }, true, key)

			return
		end
	end

	if #session.pending >= session.MAX_PENDING then
		refuse(key, "too many players waiting to join", msg.name)

		return
	end

	-- The Steam name can't be made up; the hello's name only without one.
	local steam = COOP.net.steam
	local sname = session.kind == "steam" and steam.available and session.cleanName(steam.friendName(steam.id(key)), 96) or ""
	local name = (sname ~= "" and sname ~= "[unknown]") and sname or session.cleanName(msg.name, 96)
	local entry = { key = key, name = name ~= "" and name or COOP.T("A player"), since = love.timer.getTime(), hello = msg, via = via }

	session.pending[#session.pending + 1] = entry
	transport.send({ t = "wait", n = 1, info = session.lobbySummary() }, true, key)
	COOP.log.info("net: " .. entry.name .. " (" .. key .. ", " .. tostring(via) .. ") waits for approval")

	for _, fn in ipairs(session.pendingHooks) do
		COOP.log.guard("net pending hook", fn, entry)
	end
end

local admit

-- Host: a connected peer introduces itself.
local function onHello(msg, key)
	if session.banned and session.banned[key] then
		transport.send({ t = "reject", code = "banned", reason = session.REASONS.banned, n = 1 }, true, key)
		transport.drop(key)
		COOP.log.info("net: refused a banned joiner (" .. tostring(key) .. ")")

		if session.state == "handshake" and joinedCount() <= 1 then
			setState("listening", "nobody joined") -- as deny's settle(): nobody is connecting any more
		end

		return
	elseif msg.v ~= COOP.VERSION then
		refuse(key, "version mismatch: host %s, you %s", msg.name, COOP.VERSION, tostring(msg.v))

		return
	end

	-- A real hello: a non-friend's session stays open past the transport's stranger timeout (pending or admitted).
	transport.vouch(key)

	if session.keyToId[key] then
		return -- repeated hello
	end

	local via, friend = verifyVia(msg, key)

	if needsApproval(key, via, friend) then
		waitForHost(msg, key, via)

		return
	end

	COOP.log.info("net: " .. key .. " comes in without approval (" .. via .. (friend and ", friend" or "") .. ")")
	admit(msg, key, via)
end

-- via: verifyVia's answer, kept on the roster entry (who came in how; the lobby screens).
function admit(msg, key, via)
	local back, held = lostSlotFor(key, msg)
	local lostCount = 0

	for m in pairs(session.lost) do
		lostCount = lostCount + (m ~= back and 1 or 0)
	end

	-- Held slots count as taken: a lost player can come back into a full session.
	if joinedCount() + lostCount >= session.maxPlayers then
		refuse(key, "session full (%d players)", msg.name, session.maxPlayers)

		return
	end

	local n = back or 2

	while not back and (session.roster[n] or session.lost[n]) do
		n = n + 1
	end

	session.lost[n] = nil

	local name = session.cleanName(msg.name, 96)

	name = name ~= "" and name or ("Player " .. n)
	local color = type(msg.color) == "string" and msg.color:match("^#%x%x%x%x%x%x$") or nil
	local entry = { n = n, name = name, color = color, key = key, sid = playerKey(msg, name, n), via = held and held.via or via, st = "menu",
		steamId = session.kind == "steam" and type(key) == "string" and key:match("^%d+$") or nil,
		ver = type(msg.v) == "string" and msg.v:sub(1, 16) or nil, joined = held and held.joined or love.timer.getTime() }

	session.roster[n], session.keyToId[key] = entry, n
	session.trusted[key] = true
	-- Rules travel with welcome so a joiner never keeps its own local outlines/ff/lives for a frame
	-- (local settings only apply while hosting/offline; drawing uses COOP.rules).
	local hs = COOP.settings

	transport.send({
		t = "welcome",
		v = COOP.VERSION,
		id = n,
		roster = rosterForWire(),
		lost = lostForWire(),
		hnow = love.timer.getTime(),
		max = session.maxPlayers,
		n = 1,
		ff = hs and hs.ff,
		ol = hs and hs.outlines,
		ptr = hs and hs.pointers,
		lives = hs and hs.lives,
		lobby = session.lobby,
	}, true, key)
	sendRoster()
	COOP.notify(COOP.T(held and "%s is back" or "%s joined", name), 5)

	if session.state ~= "ready" then
		setState("ready", name .. " joined")
	end

	firePlayer("joined", n, entry)
end

-- One roster entry from the wire, every field checked (the host's text reaches this screen).
local function wireEntry(e)
	local n = tonumber(e.n)

	return n and {
		n = n, name = session.cleanName(e.name, 96), color = type(e.color) == "string" and e.color:match("^#%x%x%x%x%x%x$") or nil,
		st = session.SLOT_STATUS[e.st] and e.st or nil, via = session.VIA[e.via] and e.via or nil,
		steamId = type(e.sid) == "string" and e.sid:match("^%d+$") and #e.sid <= 20 and e.sid or nil,
		act = session.ACTIVITIES[e.act] and e.act or nil, ver = type(e.ver) == "string" and session.cleanName(e.ver, 16) or nil,
		joined = tonumber(e.joined),
	}
end

local function applyRoster(list, lost, hnow)
	local old = session.roster

	session.roster = {}

	for _, e in ipairs(type(list) == "table" and list or {}) do
		local entry = type(e) == "table" and wireEntry(e)

		if entry then
			session.roster[entry.n] = entry
			session.colorSeed = entry.n == 1 and tonumber(e.seed) or session.colorSeed -- the host's entry carries it
		end
	end

	session.lost = {}

	for _, e in ipairs(type(lost) == "table" and lost or {}) do
		local entry = type(e) == "table" and wireEntry(e)

		if entry and not session.roster[entry.n] then
			session.lost[entry.n] = entry
		end
	end

	if tonumber(hnow) then
		session.hostClock = tonumber(hnow) - love.timer.getTime()
	end

	for n, e in pairs(session.roster) do
		if not old[n] and n ~= session.myId() then
			if session.state == "ready" then
				COOP.notify(COOP.T("%s joined", e.name), 5)
			end

			firePlayer("joined", n, e)
		end
	end

	for n, e in pairs(old) do
		if not session.roster[n] and n ~= session.myId() then
			COOP.notify(COOP.T("%s left the game", e.name), 5)
			firePlayer("left", n, e)
		end
	end
end

session.on("welcome", function(msg)
	if session.isClient() then
		session.myAssignedId = msg.id
		session.maxPlayers = msg.max and session.clampMax(msg.max) or session.maxPlayers -- shown in the lobby
		applyRoster(msg.roster, msg.lost, msg.hnow)

		if msg.ol ~= nil or msg.ff ~= nil or msg.lives ~= nil then
			local r = COOP.rules

			if msg.ff ~= nil then
				r.ff = msg.ff and true or false
			end

			if msg.ol ~= nil then
				r.outlines = msg.ol and true or false
			end

			r.pointers = msg.ptr ~= false

			if msg.lives ~= nil then
				local lives = tonumber(msg.lives)

				r.lives = lives and lives >= 0 and lives or nil
			end
		end

		-- The host's whole lobby, into the same table (an older host sends none: stays empty).
		for k in pairs(session.lobby) do
			session.lobby[k] = nil
		end

		for k, v in pairs(cleanLobby(msg.lobby)) do
			session.lobby[k] = v
		end

		fireLobby(session.lobby)
		session.sentSt, session.sentAct = nil, nil -- report where this game is (pst) and what it does right away

		setState("ready", "joined host as player " .. tostring(msg.id))
	end
end)

session.on("ident", function(msg)
	local e = session.isHost() and msg.n ~= 1 and session.roster[msg.n]

	if e then
		local name = session.cleanName(msg.name, 96)

		e.name = name ~= "" and name or e.name
		e.color = type(msg.color) == "string" and msg.color:match("^#%x%x%x%x%x%x$") or nil
		sendRoster()
	end
end)

session.on("roster", function(msg)
	if session.isClient() and session.myAssignedId then
		applyRoster(msg.roster, msg.lost, msg.hnow)
	end
end)

session.on("reject", function(msg)
	-- Only the host turns anyone away (a joiner's "reject" reached the host's handler and ended its session).
	if not session.isClient() then
		return
	end

	COOP.log.error("net: rejected: " .. tostring(msg.reason))
	local code = type(msg.code) == "string" and session.REASONS[msg.code] and msg.code
	local reason = code or type(msg.rk) == "string" and type(msg.ra) == "table" and COOP.T(msg.rk, unpack(msg.ra)) or tostring(msg.reason)

	-- The reason itself, not "rejected": a second toast used to replace it, so nobody learned they had to update.
	session.leave(reason)
end)

-- What a joiner waiting for approval (or coming from the public list) is about to join: a lobbySummary-shaped table
-- of plain values, or nil while unknown. Cleared on leave.
function session.setJoinInfo(info)
	if type(info) ~= "table" then
		return
	end

	local c = cleanLobby(info)

	c.n, c.max = tonumber(c.n), tonumber(c.max)
	session.joinInfo = c
end

session.on("wait", function(msg)
	if session.isClient() and not session.myAssignedId then
		session.setJoinInfo(msg.info)
	end

	if session.isClient() and not session.myAssignedId and session.phase ~= "approval" then
		session.approvalAt = love.timer.getTime()
		setState("approval", session.joinLabel)
	end
end)

local function sendHello()
	local me = session.myIdentity()

	session.helloAt = love.timer.getTime()
	local steam = COOP.net.steam

	transport.send({ t = "hello", v = COOP.VERSION, name = me.name, color = me.color,
		sid = steam and steam.available and steam.key(steam.me()) or nil, sec = session.joinSecret, via = session.joinVia }, true)
end

local function onConnect(key)
	if session.isClient() then
		setState("handshake")
		sendHello()
	elseif session.state ~= "ready" then
		setState("handshake", "player connecting")
	end
end

-- Reconnect and Make host --------------------------------------------------------------------------------------
-- A joiner that loses the host (no clean "bye") leaves the session as usual (level quit, everything reset), then
-- joins the same host again every RETRY_EVERY s for RECONNECT_SECS: session.retry. The host holds its slot
-- (session.lost) for as long and lets the same player back in without approval; a level running there is rejoined
-- the usual way (the world snapshot, its own player back from the host's record). Make host uses the same retry to
-- follow the session to its new host, with a fallback (back to the old host, or for the old host: hosting again).
--   session.retry = { purpose = "reconnect" | "handover", targets = { { kind, target, label, secret, via, untilT } },
--                     i, nextAt, onFail = fn or nil }

-- Between attempts: no connection, role stays "client" (the screens show the reconnect, not the offline lobby).
local function retryGap()
	transport.close()
	session.myAssignedId, session.roster, session.keyToId, session.held = nil, {}, {}, nil
	session.role = "client"
	session.phase = "offline"
	session.retry.nextAt = math.max(session.retry.nextAt or 0, love.timer.getTime() + 1)
end

-- Out of targets: give up. Reconnect: the session ended ("lost", onEnded). Handover: onFail, or offline.
local function finishRetry()
	local r = session.retry

	session.retry, session.reconnectUntil, session.handoverTo = nil, nil, nil
	transport.close()
	session.role, session.myAssignedId, session.roster, session.keyToId, session.lost = nil, nil, {}, {}, {}

	if r.onFail then
		COOP.log.guard("net handover fallback", r.onFail)

		return
	end

	local reason = r.purpose == "handover" and "handover_failed" or "lost"

	session.lastEnd = session.lastEnd or endInfo(reason)
	session.lastEnd.reason = reason
	setState("offline", reason)
	fireEnded()
end

local function startRetry(purpose, targets, onFail)
	session.retry = { purpose = purpose, targets = targets, i = 1, nextAt = love.timer.getTime() + 1, onFail = onFail }

	local kind = session.kind

	teardown(purpose == "handover" and "handover" or "lost") -- offline hooks: back to the menu, every module reset
	session.role, session.kind = "client", kind
	setState(purpose == "handover" and "handover" or "reconnecting", targets[1].label)
end

-- Joiner: the connection to the host dropped without a "bye".
local function startReconnect()
	local now = love.timer.getTime()

	session.lastEnd = endInfo("lost")
	session.reconnectUntil = now + session.RECONNECT_SECS
	COOP.log.info("net: lost the host, reconnecting for " .. session.RECONNECT_SECS .. " s")
	COOP.notify(COOP.T("Connection to %s lost - reconnecting", session.lastEnd.hostName), 6)
	startRetry("reconnect", { { kind = session.kind, target = session.joinTarget, label = session.joinLabel, secret = session.joinSecret,
		via = session.joinVia, untilT = session.reconnectUntil } })
end

-- Stop reconnecting (the reconnect dialog's Cancel): offline, lastEnd kept for "Host with the same settings".
function session.cancelReconnect()
	if session.retry then
		session.leave("cancelled")

		return true
	end

	return false
end

-- Every frame from tick: the next attempt, or the next target once this one's time is up.
local function tickRetry(now)
	local r = session.retry

	if not r then
		return
	end

	local tg = r.targets[r.i]

	if not tg or now > tg.untilT then
		if session.phase ~= "offline" then
			retryGap()
		end

		r.i = r.i + 1

		if not r.targets[r.i] then
			finishRetry()
		elseif session.retry then
			r.nextAt = now
			session.handoverTo = r.purpose == "handover" and r.targets[r.i].label or nil
		end

		return
	end

	if session.phase == "offline" and now >= r.nextAt then
		r.nextAt = now + session.RETRY_EVERY
		COOP.log.info("net: " .. r.purpose .. " attempt to " .. tostring(tg.label or tg.target))
		joinRaw(tg.kind, tg.target, tg.label, tg.secret, tg.via)
	end
end

-- Make host: only in the lobby (nobody in a level), only over Steam (enet's address and port don't move with the
-- host), only to a player whose SteamID the host knows. Reason: English text for the button's hint (COOP.T it).
function session.canMakeHost(n)
	n = tonumber(n)

	local e = n and session.roster[n]

	if not session.isHost() then
		return false, "Only the host can hand the session over"
	elseif not e or n == 1 then
		return false, "Not in the session"
	elseif session.kind ~= "steam" or not e.steamId then
		return false, "Only in a Steam session"
	end

	for m in pairs(session.roster) do
		if session.statusOf(m) ~= "menu" then
			return false, "Only in the lobby, not during a level"
		end
	end

	return true
end

--   mkhost (reliable, host -> joiners): { to = n, sid = n's SteamID, name, lobby, max, ff, ol, ptr, lives, pub,
--   keys = SteamIDs of everyone, old = the old host's SteamID }. Player n hosts with those settings; everyone else,
--   the old host too, reconnects to it.
local function followTargets(msg, fallbackSid, fallbackName)
	local now = love.timer.getTime()
	local list = { { kind = "steam", target = msg.sid, label = msg.name, via = "friend", untilT = now + session.HANDOVER_SECS } }

	if fallbackSid then
		list[2] = { kind = "steam", target = fallbackSid, label = fallbackName, via = "friend", untilT = now + 2 * session.HANDOVER_SECS }
	end

	return list
end

local function hostHandedOver(msg)
	local s = COOP.settings or {}

	-- The old host's rules are this session's rules now.
	if msg.ff ~= nil then
		s.ff = msg.ff and true or false
	end

	if msg.ol ~= nil then
		s.outlines = msg.ol and true or false
	end

	if msg.ptr ~= nil then
		s.pointers = msg.ptr ~= false
	end

	if tonumber(msg.lives) and COOP.menu and COOP.menu.livesOption then
		s.lives = COOP.menu.livesOption(tonumber(msg.lives))
	end

	teardown("handover")
	session.host("steam", { maxPlayers = msg.max, public = msg.pub == true })

	if not session.isHost() then
		COOP.notify(COOP.T("Couldn't host: %s", "Steam"), 6)

		return
	end

	session.applyLobby(msg.lobby, true)

	for _, k in ipairs(type(msg.keys) == "table" and msg.keys or {}) do
		if type(k) == "string" then
			session.trusted[k] = true -- the old session's players come back without approval
		end
	end

	COOP.notify(COOP.T("You're the host now"), 6)
end

session.on("mkhost", function(msg)
	if not (session.isClient() and session.myAssignedId and msg.n == 1 and type(msg.sid) == "string" and msg.sid:match("^%d+$")) then
		return
	end

	local old = session.roster[1]

	if msg.to == session.myId() then
		hostHandedOver(msg)
	else
		COOP.notify(COOP.T("%s is the host now - following", session.cleanName(msg.name, 96)), 6)
		session.handoverTo = session.cleanName(msg.name, 96)
		startRetry("handover", followTargets({ sid = msg.sid, name = session.handoverTo }, old and old.steamId, old and old.name))
	end
end)

-- Host: hand the session to player n (canMakeHost first). Everyone, this player too, reconnects to n; n keeps the
-- lobby, the rules and max players. If n can't be reached, this player hosts again (the others fall back to it).
function session.makeHost(n)
	local ok, why = session.canMakeHost(n)

	if not ok then
		return false, why
	end

	local e = session.roster[tonumber(n)]
	local hs = COOP.settings or {}
	local keys = {}

	for _, p in pairs(session.roster) do
		keys[#keys + 1] = p.steamId
	end

	local saved = cleanLobby(session.lobby)
	local max = session.maxPlayers

	session.send({ t = "mkhost", to = e.n, sid = e.steamId, name = e.name, lobby = saved, max = max, ff = hs.ff, ol = hs.outlines,
		ptr = hs.pointers, lives = hs.lives, pub = session.lobby.public == true, keys = keys }, true)
	COOP.log.info("net: handing the session to " .. e.name)
	session.handoverTo = e.name

	startRetry("handover", followTargets({ sid = e.steamId, name = e.name }), function()
		-- Nobody hosts at n: this player hosts again with what it had; the others' fallback is this player.
		COOP.notify(COOP.T("Couldn't reach %s - you're the host again", e.name), 6)
		session.hostWithSettings(saved, max)

		for _, k in ipairs(keys) do
			session.trusted[k] = true
		end
	end)

	return true
end

-- Host for friends (Steam, else enet) with a previous lobby's settings (session.lastEnd.lobby): Host for friends
-- with the same settings. max: player slots (nil: the saved setting).
function session.hostWithSettings(lobby, max)
	local kind = transport.available("steam") and "steam" or "enet"

	if session.role then
		session.leave("left")
	end

	session.host(kind, { maxPlayers = max or (COOP.settings or {}).maxPlayers })

	if not session.isHost() then
		return false
	end

	if type(lobby) == "table" then
		session.applyLobby(lobby, true)
	end

	return true
end

-- Either side: the other end leaves on purpose (session.leave sends it before closing).
session.on("bye", function(msg)
	if session.isHost() then
		local e = session.roster[msg.n]

		if e then
			e.bye = true
		end
	elseif session.isClient() and msg.n == 1 and session.myAssignedId then
		session.leave("host_left")
	end
end)

local function onDisconnect(key, reason)
	if session.isClient() then
		if session.retry then
			retryGap() -- this attempt failed; tickRetry tries again
		elseif session.myAssignedId and reason ~= "bye" then
			startReconnect()
		else
			session.leave(session.myAssignedId and "host_left" or reason or "host gone")
		end

		return
	end

	local n = session.keyToId[key]

	session.keyToId[key] = nil
	takePending(key) -- gave up waiting

	if n then
		local entry = session.roster[n]
		local now = love.timer.getTime()

		session.roster[n] = nil

		-- No clean leave (no "bye", not kicked): hold the slot, the player may be reconnecting.
		if not entry.bye and reason ~= "bye" and not session.kicked[key] then
			session.lost[n] = { n = n, name = entry.name, color = entry.color, steamId = entry.steamId, sid = entry.sid, via = entry.via,
				ver = entry.ver, joined = entry.joined, untilT = now + session.RECONNECT_SECS }
			COOP.notify(COOP.T("%s lost connection - slot held for %d s", entry.name, session.RECONNECT_SECS), 5)
		else
			COOP.notify(COOP.T("%s left the game", entry.name), 5)
		end

		sendRoster()
		firePlayer("left", n, entry)
	end

	if joinedCount() <= 1 then
		setState("listening", "everyone left")
	end
end

-- Host: let a waiting joiner in. False if it isn't waiting any more.
function session.approve(key)
	local entry = session.isHost() and takePending(key)

	if not entry or not transport.connected(key) then
		return false
	end

	session.kicked[key], session.trusted[key] = nil, true
	COOP.log.info("net: approved " .. entry.name)
	admit(entry.hello, key, entry.via)

	return true
end

-- Status back to "listening" once nobody is left connecting.
local function settle()
	if session.isHost() and session.state == "handshake" and joinedCount() <= 1 then
		setState("listening", "nobody joined")
	end
end

function session.deny(key)
	local entry = session.isHost() and takePending(key)

	if not entry then
		return false
	end

	transport.send({ t = "reject", code = "denied", reason = session.REASONS.denied, n = 1 }, true, key)
	transport.drop(key)
	COOP.log.info("net: denied " .. entry.name)
	settle()

	return true
end

-- Host: remove player n. Its rejoins wait for approval for the rest of this hosting, even with the code; ban: they
-- are refused for the rest of this hosting.
function session.kick(n, ban)
	local e = session.isHost() and n ~= 1 and session.roster[n]

	if not e or not e.key then
		return false
	end

	local code = ban and "banned" or "kicked"

	session.trusted[e.key], session.kicked[e.key] = nil, true

	if ban then
		session.banned[e.key] = true
	end

	COOP.log.info("net: " .. code .. " " .. e.name)
	transport.send({ t = "reject", code = code, reason = session.REASONS[code], n = 1 }, true, e.key)
	transport.drop(e.key) -- no disconnect event follows a drop: clean up as if it left
	onDisconnect(e.key)

	return true
end

local function dispatch(msg)
	session.counts = session.counts or {} -- per type, read and reset every second by the heartbeat (log.lua)
	local t = tostring(msg.t)
	session.counts[t] = (session.counts[t] or 0) + 1

	for _, fn in ipairs(session.handlers[msg.t] or {}) do
		COOP.log.guard("net " .. tostring(msg.t), fn, msg)
	end
end

local function onMessage(msg, key)
	session.heardAt = love.timer.getTime()

	if session.isHost() then
		if msg.t == "hello" then
			onHello(msg, key)

			return
		end

		local n = session.keyToId[key]

		if not n then
			return -- not in the roster (yet): only hello counts
		end

		msg.n = n -- whatever it claims, it is the player on that connection
		dispatch(msg)

		if RELAY[msg.t] then
			for other, e in pairs(session.roster) do
				if other ~= n and e.key and (msg.t ~= "ps" or relayPs(msg, other)) then
					tx(msg, not UNRELIABLE[msg.t], e.key)
				end
			end
		end

		return
	end

	-- Joiner: the snapshot comes on the bulk channel and can arrive after gameplay messages the host sent behind it.
	-- From the host's "sync" for this player until that snapshot, they wait here and go in right after it, as they
	-- did when everything shared one channel: they describe the host's world, not the one about to be replaced.
	if session.held then
		if msg.t == "snapshot" then
			local held = session.held

			session.held = nil
			dispatch(msg)

			for _, m in ipairs(held) do
				if not session.role then
					break -- a held message ended the session
				end

				dispatch(m)
			end

			return
		elseif msg.t ~= "reject" then -- a kick still lands at once
			session.held[#session.held + 1] = msg

			return
		end
	end

	if msg.t == "sync" and msg.on and msg.who == session.myId() then
		session.held, session.heldAt = {}, love.timer.getTime()
	end

	dispatch(msg)
end

session.HOLD_MAX = 120 -- s; a snapshot that never comes doesn't hold the host's messages back for good

--@iv2 start
function session.tick(dt)
	if session.role then
		transport.poll(onMessage, onConnect, onDisconnect)
--@iv2 end
--@iv3 start
-- Test builds only: simulated lag. Every incoming message waits session.simLagMs (+ up to simJitterMs) before it is
-- handled, in arrival order. Set the same on every game: the round trip grows by twice the value (pingTo adds it).
-- simLossPct: that share of messages is "lost": an unreliable one (ps, fire, ...) is dropped, a reliable one arrives a
-- round trip later (the resend).
session.simLagMs, session.simJitterMs, session.simLossPct = 0, 0, 0
local lagQueue = {}

local function onMessageLagged(msg, key)
	if not (COOP.DEBUG and (session.simLagMs > 0 or session.simLossPct > 0)) then
		return onMessage(msg, key)
	end

	local extra = 0

	if session.simLossPct > 0 and math.random() * 100 < session.simLossPct then
		if UNRELIABLE[msg.t] then
			return
		end

		extra = 2 * math.max(session.simLagMs, 20)
	end

	local due = love.timer.getTime() + (session.simLagMs + extra + math.random() * session.simJitterMs) / 1000
	local last = lagQueue[#lagQueue]

	lagQueue[#lagQueue + 1] = { at = last and math.max(last.at, due) or due, msg = msg, key = key } -- keeps the order
end

function session.tick(dt)
	if session.role then
		transport.poll(onMessageLagged, onConnect, onDisconnect)
	end

	if #lagQueue > 0 then
		local now = love.timer.getTime()

		while lagQueue[1] and (lagQueue[1].at <= now or not session.role) do
			local q = table.remove(lagQueue, 1)

			if session.role then
				onMessage(q.msg, q.key)
			end
		end
--@iv3 end
	end

	local now = love.timer.getTime()

	if session.held and now - session.heldAt > session.HOLD_MAX then
		local held = session.held

		session.held = nil
		COOP.log.error("net: no world from the host after " .. session.HOLD_MAX .. " s - going on with " .. #held .. " held messages")

		for _, m in ipairs(held) do
			dispatch(m)
		end
	end

	if session.isClient() and session.phase == "approval" and now - (session.approvalAt or now) > session.APPROVAL_WAIT then
		if session.retry then
			retryGap()
		else
			session.leave("timeout")
		end
	end

	-- Host: forget joiners that gave up waiting (the joiner leaves after APPROVAL_WAIT; its _bye can get lost).
	if session.isHost() then
		for i = #session.pending, 1, -1 do
			local p = session.pending[i]

			if not transport.connected(p.key) or now - p.since > session.APPROVAL_WAIT + 10 then
				table.remove(session.pending, i)
				transport.drop(p.key)
			end
		end
	end

	-- A hello can get lost on a Steam P2P session that was still opening (a joiner launched from a Steam invite
	-- hung in the handshake). The host ignores repeats, so resend until welcomed.
	if session.isClient() and session.phase == "handshake" and not session.myAssignedId
		and love.timer.getTime() - (session.helloAt or 0) > 2 then
		session.helloTries = (session.helloTries or 0) + 1

		-- Still nothing after HELLO_TRIES (~6 s): the connection itself is bad, not one lost packet. Reconnect from
		-- scratch (twice at most, then the usual give-up).
		if session.helloTries > session.HELLO_TRIES and (session.helloRestarts or 0) < 2 and transport.restartJoin() then
			session.helloRestarts = (session.helloRestarts or 0) + 1
			session.helloTries = 0
			setState("connecting", session.joinLabel)
		else
			COOP.log.info("net: no welcome yet, resending hello")
			sendHello()
		end
	end

	-- A joiner that stops hearing from the host (crash, cable) learned it only at the transport timeout, 60 s later.
	-- Long host loads also go quiet, so only after LOST_AFTER seconds, and it says so.
	if session.isClient() and session.ready() and session.heardAt then
		local quiet = love.timer.getTime() - session.heardAt
		local was = session.lostText

		if quiet > session.LOST_AFTER then
			session.lostText = COOP.T("No word from the host for %d s (loading, or the connection dropped)", math.floor(quiet))
			COOP.banner = session.lostText
		elseif was then
			session.lostText = nil

			if COOP.banner == was then
				COOP.banner = nil
			end
		end

		if was and session.lostText and COOP.banner == was then
			COOP.banner = session.lostText
		end
	end

	-- Joiners only have a link to the host: it shares its ping to each player so a joiner can show
	-- host->them + its own (F8 team boxes).
	if session.isHost() and love.timer.getTime() - (session.pingsAt or 0) > 2 then
		session.pingsAt = love.timer.getTime()

		local list = {}

		for n, e in pairs(session.roster) do
			local ms = e.key and transport.rtt(e.key)

			if ms then
				list[#list + 1] = { n, ms }
			end
		end

		if #list > 0 then
			session.send({ t = "pings", p = list })
		end
	end

	tickRetry(now)

	-- Host: a held slot whose player didn't come back.
	if session.isHost() then
		for n, e in pairs(session.lost) do
			if now > e.untilT then
				session.lost[n] = nil
				session.rosterDirty = true
				COOP.notify(COOP.T("%s left the game", e.name), 5)
			end
		end
	end

	session.tickStatus(now)
end

-- Slot status and rich presence, every frame from tick (cheap until something changes).
function session.tickStatus(now)
	if not session.role then
		return
	end

	local st = session.myStatus()
	local act = session.myActivity()

	if session.isHost() and session.roster[1] then
		if session.roster[1].st ~= st or session.roster[1].act ~= act then
			session.roster[1].st, session.roster[1].act = st, act
			session.rosterDirty = true
		end

		-- One roster for a burst of changes (a load goes menu -> loading -> level within seconds).
		if session.rosterDirty and now - (session.rosterSentAt or 0) >= session.ROSTER_EVERY then
			session.rosterDirty, session.rosterSentAt = nil, now
			sendRoster()
		end
	elseif session.isClient() and session.myAssignedId and session.state == "ready" and session.sentSt ~= st then
		session.sentSt = st
		session.send({ t = "pst", st = st }, true)

		if session.roster[session.myId()] then
			session.roster[session.myId()].st = st
		end
	end

	if session.isClient() and session.myAssignedId and session.state == "ready" and session.sentAct ~= (act or "")
		and now - (session.actSentAt or 0) >= session.ACT_EVERY then
		session.sentAct, session.actSentAt = act or "", now
		session.send({ t = "pact", a = act or "" }, true)
	end

	if session.kind == "steam" and now - (session.presenceAt or 0) >= session.PRESENCE_EVERY then
		session.presenceAt = now
		session.updatePresence()
	end
end

-- Steam rich presence: `status` is what friends read in their Steam list ("In lobby · Gunfight 3/8"); the coop_*
-- keys are for the mod's own friend list (steam.friendLobbyInfo). The host's `connect` line stays as setHosting put it.
function session.presence()
	local s = session.lobbySummary()
	local inMatch = session.statusOf(1) == "level" or session.statusOf(1) == "loading"

	return {
		status = string.format("%s \194\183 %s %d/%d", inMatch and "In match" or "In lobby", s.modeLabel, s.n, s.max),
		coop_mode = s.mode,
		coop_ml = s.modeLabel,
		coop_map = s.map or "",
		coop_mpl = s.mapLabel or "",
		coop_n = s.n,
		coop_max = s.max,
		coop_st = inMatch and "match" or "lobby",
		coop_open = s.open and "1" or "0",
	}
end

-- The public listing follows a lobby change at once (lobby.lua's own sync only every 2 s).
session.onLobby(function()
	local lobby = COOP.net.lobby

	if lobby and lobby.owned and session.isHost() then
		lobby.update(lobby.advert())
	end
end)

function session.updatePresence()
	local steam = COOP.net.steam

	if not (steam.available and steam.setPresence) or not (session.isHost() or session.myAssignedId) then
		return
	end

	local kv = session.presence()
	local parts = {}

	for k, v in pairs(kv) do
		parts[#parts + 1] = k .. "=" .. tostring(v)
	end

	table.sort(parts)

	local key = table.concat(parts, "|")

	if key ~= session.presenceKey then
		session.presenceKey = key
		steam.setPresence(kv)
	end
end

session.LOST_AFTER = 12
session.HELLO_TRIES = 3 -- hellos (2 s apart) without a welcome before a joiner reconnects from scratch

-- Ping from this screen to player n in ms (nil: unknown or this player).
function session.pingTo(n)
	if not n or n == session.myId() then
		return nil
	end

	--@iv3 start
	if COOP.DEBUG and session.simLagMs > 0 then
		local real = session._pingTo(n)

		return real and real + 2 * session.simLagMs
	end

	return session._pingTo(n)
end

function session._pingTo(n)

	--@iv3 end
	if session.isHost() then
		local e = session.roster[n]

		return e and e.key and transport.rtt(e.key)
	end

	local mine = transport.rtt()

	if n == 1 then
		return mine
	end

	local via = session.pings and session.pings[n]

	return mine and via and mine + via
end

session.on("pings", function(msg)
	session.pings = {}

	for _, p in ipairs(type(msg.p) == "table" and msg.p or {}) do
		session.pings[p[1]] = tonumber(p[2])
	end
end)

function session.status()
	if not session.role then
		return "offline"
	end

	local rtt = transport.rtt()

	return string.format("%s#%d %s %d/%d%s", session.role, session.myId(), session.state, joinedCount(), session.maxPlayers,
		rtt and (" rtt=" .. rtt .. "ms") or "")
end
