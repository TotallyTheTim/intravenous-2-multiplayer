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

-- Connecting has no toast: the Multiplayer panel shows it (loader + Cancel).
-- A normal leave says nothing; a join that never got in says why it couldn't.
-- Reasons the host gives (reject.code) or the wait ends with: session.stateReason is the code, this the text.
session.REASONS = {
	denied = "The host didn't let you in",
	kicked = "Kicked by the host",
	timeout = "The host didn't answer your join request",
}

function session.reasonText(reason)
	return COOP.T(session.REASONS[reason] or tostring(reason))
end

local NOTICES = {
	offline = function(reason, prev)
		if not reason or reason == "left" then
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

local function setState(state, reason)
	local prev = session.state

	if state == "offline" then
		session.wasIn = prev == "ready" -- the Multiplayer panel: "Disconnected" vs "Couldn't connect"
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

local function rosterForWire()
	local list = {}

	for n, e in pairs(session.roster) do
		list[#list + 1] = { n = n, name = e.name, color = e.color, seed = n == 1 and session.colorSeed or nil }
	end

	return list
end

-- Name or colour changed in the Multiplayer panel. The host's roster is what everyone shows, so the host
-- updates it and sends it round; a joiner asks the host ("ident").
--   ident (reliable, joiner -> host): { name, color = "#rrggbb" or nil for auto }
function session.updateIdentity()
	local me = session.myIdentity()

	if session.isHost() and session.roster[1] then
		session.roster[1].name = session.cleanName(me.name, 96)
		session.roster[1].color = me.color
		session.send({ t = "roster", roster = rosterForWire() }, true)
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
	session.roster = { [1] = { n = 1, name = me.name, color = me.color } }
	session.keyToId = {}
	-- trusted: let in once this hosting (code or approval), rejoins skip the approval. kicked: approval even with a code.
	session.pending, session.trusted, session.kicked = {}, {}, {}
	session.newInviteCode()
	setState("listening", (kind == "steam" and "Steam friends can join" or ("port " .. transport.PORT)) .. ", up to " .. session.maxPlayers .. " players")
	if kind == "steam" then
		COOP.net.steam.setHosting(true, "Hosting co-op, up to " .. session.maxPlayers .. " players")

		-- Public: also listed in the server browser (coop/net/lobby.lua); strangers from it need approval.
		if opts and opts.public and COOP.net.lobby then
			COOP.net.lobby.host(session.maxPlayers, { name = me.name })
		end
	end
end

-- target: friend's SteamID key for "steam", "ip:port" for "enet". label: what to show while connecting.
-- secret: from the host's invite code (steam.parseJoin); without it a Steam host has to approve the join.
function session.join(kind, target, label, secret)
	if not transport.available(kind) then
		COOP.log.error("net: " .. kind .. " networking unavailable")

		return
	end

	session.role, session.kind = "client", kind
	session.joinLabel = label or target
	session.joinStartedAt = love.timer.getTime()
	session.roster, session.keyToId, session.myAssignedId = {}, {}, nil
	session.joinSecret = type(secret) == "string" and secret or nil
	session.helloTries, session.helloRestarts = 0, 0
	transport.connect(kind, target)
	setState("connecting", label or target)
end

function session.leave(reason)
	transport.close()
	COOP.net.steam.setHosting(false)

	if COOP.net.lobby then
		COOP.net.lobby.close() -- the listing goes now, not at the lobby's next check
	end

	local wasRole = session.role

	session.role, session.roster, session.keyToId, session.myAssignedId = nil, {}, {}, nil
	session.secret, session.joinSecret, session.pending = nil, nil, {}
	session.held = nil
	setState("offline", reason)

	return wasRole
end

local function joinedCount()
	local c = 0

	for _ in pairs(session.roster) do
		c = c + 1
	end

	return c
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

-- Steam keys are the sender's real SteamID (the transport's, not anything the hello claims).
local function needsApproval(msg, key)
	return session.kind == "steam" and not session.trusted[key] and (session.kicked[key] or not secretOk(msg.sec))
end

local function takePending(key)
	for i, p in ipairs(session.pending) do
		if p.key == key then
			return table.remove(session.pending, i)
		end
	end
end

-- wait (reliable, host -> joiner): you're on the host's approval list.
local function waitForHost(msg, key)
	for _, p in ipairs(session.pending) do
		if p.key == key then
			p.hello = msg -- a repeated hello: keep the newest
			transport.send({ t = "wait", n = 1 }, true, key)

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
	local entry = { key = key, name = name ~= "" and name or COOP.T("A player"), since = love.timer.getTime(), hello = msg }

	session.pending[#session.pending + 1] = entry
	transport.send({ t = "wait", n = 1 }, true, key)
	COOP.log.info("net: " .. entry.name .. " (" .. key .. ") waits for approval")

	for _, fn in ipairs(session.pendingHooks) do
		COOP.log.guard("net pending hook", fn, entry)
	end
end

local admit

-- Host: a connected peer introduces itself.
local function onHello(msg, key)
	if msg.v ~= COOP.VERSION then
		refuse(key, "version mismatch: host %s, you %s", msg.name, COOP.VERSION, tostring(msg.v))

		return
	end

	-- A real hello: a non-friend's session stays open past the transport's stranger timeout (pending or admitted).
	transport.vouch(key)

	if session.keyToId[key] then
		return -- repeated hello
	end

	if needsApproval(msg, key) then
		waitForHost(msg, key)

		return
	end

	admit(msg, key)
end

function admit(msg, key)
	if joinedCount() >= session.maxPlayers then
		refuse(key, "session full (%d players)", msg.name, session.maxPlayers)

		return
	end

	local n = 2

	while session.roster[n] do
		n = n + 1
	end

	local name = session.cleanName(msg.name, 96)

	name = name ~= "" and name or ("Player " .. n)
	local color = type(msg.color) == "string" and msg.color:match("^#%x%x%x%x%x%x$") or nil
	local entry = { n = n, name = name, color = color, key = key, sid = playerKey(msg, name, n) }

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
		max = session.maxPlayers,
		n = 1,
		ff = hs and hs.ff,
		ol = hs and hs.outlines,
		lives = hs and hs.lives,
	}, true, key)
	session.send({ t = "roster", roster = rosterForWire() }, true)
	COOP.notify(COOP.T("%s joined", name), 5)

	if session.state ~= "ready" then
		setState("ready", name .. " joined")
	end

	firePlayer("joined", n, entry)
end

local function applyRoster(list)
	local old = session.roster

	session.roster = {}

	for _, e in ipairs(list or {}) do
		session.roster[e.n] = { n = e.n, name = session.cleanName(e.name, 96), color = e.color }
		session.colorSeed = e.n == 1 and tonumber(e.seed) or session.colorSeed -- the host's entry carries it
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
		applyRoster(msg.roster)

		if msg.ol ~= nil or msg.ff ~= nil or msg.lives ~= nil then
			local r = COOP.rules

			if msg.ff ~= nil then
				r.ff = msg.ff and true or false
			end

			if msg.ol ~= nil then
				r.outlines = msg.ol and true or false
			end

			if msg.lives ~= nil then
				local lives = tonumber(msg.lives)

				r.lives = lives and lives >= 0 and lives or nil
			end
		end

		setState("ready", "joined host as player " .. tostring(msg.id))
	end
end)

session.on("ident", function(msg)
	local e = session.isHost() and msg.n ~= 1 and session.roster[msg.n]

	if e then
		local name = session.cleanName(msg.name, 96)

		e.name = name ~= "" and name or e.name
		e.color = type(msg.color) == "string" and msg.color:match("^#%x%x%x%x%x%x$") or nil
		session.send({ t = "roster", roster = rosterForWire() }, true)
	end
end)

session.on("roster", function(msg)
	if session.isClient() and session.myAssignedId then
		applyRoster(msg.roster)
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

session.on("wait", function()
	if session.isClient() and not session.myAssignedId and session.state ~= "approval" then
		session.approvalAt = love.timer.getTime()
		setState("approval", session.joinLabel)
	end
end)

local function sendHello()
	local me = session.myIdentity()

	session.helloAt = love.timer.getTime()
	local steam = COOP.net.steam

	transport.send({ t = "hello", v = COOP.VERSION, name = me.name, color = me.color,
		sid = steam and steam.available and steam.key(steam.me()) or nil, sec = session.joinSecret }, true)
end

local function onConnect(key)
	if session.isClient() then
		setState("handshake")
		sendHello()
	elseif session.state ~= "ready" then
		setState("handshake", "player connecting")
	end
end

local function onDisconnect(key, reason)
	if session.isClient() then
		session.leave(reason or "host gone")

		return
	end

	local n = session.keyToId[key]

	session.keyToId[key] = nil
	takePending(key) -- gave up waiting

	if n then
		local entry = session.roster[n]

		session.roster[n] = nil
		COOP.notify(COOP.T("%s left the game", entry.name), 5)
		session.send({ t = "roster", roster = rosterForWire() }, true)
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
	admit(entry.hello, key)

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

-- Host: remove player n. Its rejoins wait for approval for the rest of this hosting, even with the code.
function session.kick(n)
	local e = session.isHost() and n ~= 1 and session.roster[n]

	if not e or not e.key then
		return false
	end

	session.trusted[e.key], session.kicked[e.key] = nil, true
	COOP.log.info("net: kicked " .. e.name)
	transport.send({ t = "reject", code = "kicked", reason = session.REASONS.kicked, n = 1 }, true, e.key)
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

function session.tick(dt)
	if session.role then
		transport.poll(onMessage, onConnect, onDisconnect)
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

	if session.isClient() and session.state == "approval" and now - (session.approvalAt or now) > session.APPROVAL_WAIT then
		session.leave("timeout")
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
	if session.isClient() and session.state == "handshake" and not session.myAssignedId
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
end

session.LOST_AFTER = 12
session.HELLO_TRIES = 3 -- hellos (2 s apart) without a welcome before a joiner reconnects from scratch

-- Ping from this screen to player n in ms (nil: unknown or this player).
function session.pingTo(n)
	if not n or n == session.myId() then
		return nil
	end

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
