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
	maxPlayers = 4, -- host setting (2-4)
	roster = {}, -- n -> { n, name, color, key (host only) }
	keyToId = {}, -- host: transport peer key -> n
	myAssignedId = nil, -- joiner: ID the host gave us
	DEFAULT_COLORS = { "#40e6ff", "#ff9a3c", "#5cff4a", "#ff4fd8" }, -- by network ID
}
COOP.net.session = session

local transport = COOP.net.transport

-- Messages other joiners need too: the host forwards them. Player messages, and everything an entity's owner
-- sends (coop/net/own.lua: a joiner's entities reach the other joiners through the host).
local RELAY = {
	ps = true, act = true, wep = true, climb = true, dact = true, int = true, loadout = true, wall = true, wdrop = true,
	lamp = true, disrupt = true, zsmash = true,
	hp = true, bleed = true, bleedset = true, revstart = true, revend = true, rev = true, hit = true, hand = true,
	took = true, npcs = true, ndie = true, nfire = true, ntalk = true, nrem = true, nchk = true,
	doors = true, cams = true, boxes = true, cambreak = true, caught = true, lomenu = true, dbreak = true, knife = true, npose = true,
}

-- Relayed without delivery guarantee (streams that are re-sent anyway).
local UNRELIABLE = { ps = true, rev = true, npcs = true, doors = true, cams = true, boxes = true }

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
local NOTICES = {
	offline = function(reason)
		return reason and reason ~= "left" and COOP.T("Disconnected: %s", COOP.T(reason)) or nil
	end,
}

local function setState(state, reason)
	session.state = state
	session.stateReason = reason -- shown in the Multiplayer panel (why a join failed, who we're joining)
	COOP.log.info("net: " .. state .. (reason and (" (" .. reason .. ")") or ""))

	local notice = NOTICES[state] and NOTICES[state](reason)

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

	return e and e.color or session.DEFAULT_COLORS[n] or "#ffffff"
end

-- This player's identity, from the Multiplayer settings (coop/menu.lua), Steam name as fallback.
function session.myIdentity()
	local s = COOP.settings or {}
	local steam = COOP.net.steam
	local steamName = steam and steam.available and steam.myName() or "Player"
	local name = s.name and s.name:match("^%s*(.-)%s*$") or ""

	return {
		name = session.cleanName(name ~= "" and name or steamName, 96),
		color = s.color, -- nil: the default colour for whatever ID we get
	}
end

local function rosterForWire()
	local list = {}

	for n, e in pairs(session.roster) do
		list[#list + 1] = { n = n, name = e.name, color = e.color }
	end

	return list
end

-- Name or colour changed in the Multiplayer panel. The host's roster is what everyone shows, so the host
-- updates it and sends it round; a joiner asks the host ("ident").
--   ident (reliable, joiner -> host): { name, color = "#rrggbb" or nil for the slot's default }
function session.updateIdentity()
	local me = session.myIdentity()

	if session.isHost() and session.roster[1] then
		session.roster[1].name = session.cleanName(me.name, 96)
		session.roster[1].color = me.color or session.DEFAULT_COLORS[1]
		session.send({ t = "roster", roster = rosterForWire() }, true)
	elseif session.isClient() and session.myAssignedId then
		session.send({ t = "ident", name = me.name, color = me.color }, true)
	end
end

-- to: a network ID, or nil for everyone (host: every joined player; joiner: the host).
function session.send(msg, reliable, to)
	msg.n = msg.n or session.myId()

	if session.role == "host" then
		if to then
			local e = session.roster[to]

			return e and e.key and transport.send(msg, reliable, e.key) or false
		end

		local sent = false

		for n, e in pairs(session.roster) do
			if e.key then
				sent = transport.send(msg, reliable, e.key) or sent
			end
		end

		return sent
	end

	return transport.send(msg, reliable)
end

-- kind: "steam" (friends over Steam P2P) or "enet" (address; localhost testing / LAN).
-- opts: { maxPlayers = 2..4 }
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
	session.maxPlayers = math.max(2, math.min(4, tonumber(opts and opts.maxPlayers or (COOP.settings or {}).maxPlayers) or 4))
	session.roster = { [1] = { n = 1, name = me.name, color = me.color or session.DEFAULT_COLORS[1] } }
	session.keyToId = {}
	setState("listening", (kind == "steam" and "Steam friends can join" or ("port " .. transport.PORT)) .. ", up to " .. session.maxPlayers .. " players")
	if kind == "steam" then
		COOP.net.steam.setHosting(true, "Hosting co-op, up to " .. session.maxPlayers .. " players")
	end
end

-- target: friend's SteamID key for "steam", "ip:port" for "enet". label: what to show while connecting.
function session.join(kind, target, label)
	if not transport.available(kind) then
		COOP.log.error("net: " .. kind .. " networking unavailable")

		return
	end

	session.role, session.kind = "client", kind
	session.joinLabel = label or target
	session.joinStartedAt = love.timer.getTime()
	session.roster, session.keyToId, session.myAssignedId = {}, {}, nil
	transport.connect(kind, target)
	setState("connecting", label or target)
end

function session.leave(reason)
	transport.close()
	COOP.net.steam.setHosting(false)

	local wasRole = session.role

	session.role, session.roster, session.keyToId, session.myAssignedId = nil, {}, {}, nil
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
local function refuse(key, fmt, ...)
	local reason = fmt:format(...)

	transport.send({ t = "reject", reason = reason, rk = fmt, ra = { ... }, n = 1 }, true, key)
	transport.drop(key)
	COOP.log.info("net: refused a joiner: " .. reason)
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

-- Host: a connected peer introduces itself.
local function onHello(msg, key)
	if msg.v ~= COOP.VERSION then
		refuse(key, "version mismatch: host %s, you %s", COOP.VERSION, tostring(msg.v))

		return
	end

	if session.keyToId[key] then
		return -- repeated hello
	end

	if joinedCount() >= session.maxPlayers then
		refuse(key, "session full (%d players)", session.maxPlayers)

		return
	end

	local n = 2

	while session.roster[n] do
		n = n + 1
	end

	local name = session.cleanName(msg.name, 96)

	name = name ~= "" and name or ("Player " .. n)
	local color = type(msg.color) == "string" and msg.color:match("^#%x%x%x%x%x%x$") or session.DEFAULT_COLORS[n]
	local entry = { n = n, name = name, color = color, key = key, sid = playerKey(msg, name, n) }

	session.roster[n], session.keyToId[key] = entry, n
	transport.send({ t = "welcome", v = COOP.VERSION, id = n, roster = rosterForWire(), max = session.maxPlayers, n = 1 }, true, key)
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
		session.maxPlayers = tonumber(msg.max) or session.maxPlayers -- shown in the lobby
		applyRoster(msg.roster)
		setState("ready", "joined host as player " .. tostring(msg.id))
	end
end)

session.on("ident", function(msg)
	local e = session.isHost() and msg.n ~= 1 and session.roster[msg.n]

	if e then
		local name = session.cleanName(msg.name, 96)

		e.name = name ~= "" and name or e.name
		e.color = type(msg.color) == "string" and msg.color:match("^#%x%x%x%x%x%x$") or session.DEFAULT_COLORS[msg.n]
		session.send({ t = "roster", roster = rosterForWire() }, true)
	end
end)

session.on("roster", function(msg)
	if session.isClient() and session.myAssignedId then
		applyRoster(msg.roster)
	end
end)

session.on("reject", function(msg)
	COOP.log.error("net: rejected: " .. tostring(msg.reason))
	local reason = type(msg.rk) == "string" and type(msg.ra) == "table" and COOP.T(msg.rk, unpack(msg.ra)) or tostring(msg.reason)

	COOP.notify(COOP.T("Can't join: %s", reason), 6)
	session.leave("rejected")
end)

local function sendHello()
	local me = session.myIdentity()

	session.helloAt = love.timer.getTime()
	local steam = COOP.net.steam

	transport.send({ t = "hello", v = COOP.VERSION, name = me.name, color = me.color,
		sid = steam and steam.available and steam.key(steam.me()) or nil }, true)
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

local function dispatch(msg)
	session.counts = session.counts or {} -- per type, read and reset every second by the heartbeat (log.lua)
	local t = tostring(msg.t)
	session.counts[t] = (session.counts[t] or 0) + 1

	for _, fn in ipairs(session.handlers[msg.t] or {}) do
		COOP.log.guard("net " .. tostring(msg.t), fn, msg)
	end
end

local function onMessage(msg, key)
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
				if other ~= n and e.key then
					transport.send(msg, not UNRELIABLE[msg.t], e.key)
				end
			end
		end

		return
	end

	dispatch(msg)
end

function session.tick(dt)
	if session.role then
		transport.poll(onMessage, onConnect, onDisconnect)
	end

	-- A hello can get lost on a Steam P2P session that was still opening (a joiner launched from a Steam invite
	-- hung in the handshake). The host ignores repeats, so resend until welcomed.
	if session.isClient() and session.state == "handshake" and not session.myAssignedId
		and love.timer.getTime() - (session.helloAt or 0) > 2 then
		COOP.log.info("net: no welcome yet, resending hello")
		sendHello()
	end
end

function session.status()
	if not session.role then
		return "offline"
	end

	local rtt = transport.rtt()

	return string.format("%s#%d %s %d/%d%s", session.role, session.myId(), session.state, joinedCount(), session.maxPlayers,
		rtt and (" rtt=" .. rtt .. "ms") or "")
end
