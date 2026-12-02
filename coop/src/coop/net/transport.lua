-- Message transport between host and joiners (star: joiners only talk to the host). Messages are Lua tables
-- serialized with the game's bitser. Every peer has a key: "host" on a joiner; on the host the joiner's enet
-- peer or Steam ID. Two backends behind one API:
--   steam: legacy ISteamNetworking P2P through coop/net/steam.lua (friends, relayed, no ports)
--   enet:  UDP to an address (localhost testing, LAN)

local transport = {
	PORT = 27961,
	-- enet slots: every joiner plus room for ones being refused or waiting for approval (session.MAX_PENDING); the
	-- session enforces its own max players. enet's own ceiling is 4095.
	MAX_PEERS = COOP.MAX_PLAYERS + 8,
	lobbyAccepted = {}, -- host: SteamID keys let in through public lobby membership (transport hostAccept)
	-- enet: 0 reliable ordered (all gameplay events), 1 unreliable (state streams), 2 reliable bulk (world copies).
	-- Bulk has its own channel so a big transfer never holds gameplay back; gameplay itself stays on one channel
	-- because handlers rely on the order across message types. Steam: bulk is P2P channel 1 (steam.lua).
	-- 3 (enet and Steam): text chat (coop/chat.lua), so it never queues behind gameplay or a world copy.
	CHANNELS = 4,
	BULK_CHANNEL = 2,
	CHAT_CHANNEL = 3,
	-- Loading a level blocks the game loop (and the socket) for seconds, once 26 s for a joiner (dropped at a
	-- 20 s minimum). A dead peer is now noticed after up to a minute; leaving sends its own message anyway.
	TIMEOUT_MIN_MS = 60000,
	TIMEOUT_MAX_MS = 60000,
	STEAM_TIMEOUT = 60, -- s without any packet from a peer
	STEAM_SYN_EVERY = 1,
	STEAM_ACCEPT_EVERY = 1,
	STEAM_PING_EVERY = 2,
	STEAM_JOIN_GIVE_UP = 30, -- s of _syn without an _ack
	STRANGER_HELLO_SECS = 8, -- s a non-friend's session may stay open without a valid hello
	STRANGER_BAN_SECS = 60, -- s a non-friend that never said hello is ignored
	MAX_STRANGERS = 4, -- non-friend sessions waiting for their hello at once
}
COOP.net.transport = transport

local enet = COOP.native and COOP.native.enet
local bitser = COOP.native and COOP.native.bitser
local steam = COOP.net.steam

local backend -- the active backend table

-- enet ------------------------------------------------------------------------------------------------------

local E = { peers = {} } -- key -> enet peer

local function eKey(peer)
	return "enet:" .. tostring(peer:index())
end

function E.listen()
	local ok, host = pcall(enet.host_create, "*:" .. transport.PORT, transport.MAX_PEERS, transport.CHANNELS)

	if not ok or not host then
		return false, tostring(host or "port in use")
	end

	E.host, E.role, E.peers = host, "host", {}

	return true
end

function E.connect(address)
	E.host, E.role, E.peers = enet.host_create(nil, 1, transport.CHANNELS), "client", {}
	E.host:connect(address or ("127.0.0.1:" .. transport.PORT), transport.CHANNELS)

	return true
end

function E.close()
	-- Out first: disconnect_now throws away what is still queued (session.leave's "bye": a clean leave, not a lost
	-- connection the other side would hold a slot for).
	if E.host then
		pcall(E.host.flush, E.host)
	end

	for _, peer in pairs(E.peers) do
		pcall(peer.disconnect_now, peer)
	end

	if E.host then
		pcall(E.host.flush, E.host)
		pcall(E.host.destroy, E.host)
	end

	E.host, E.peers, E.role = nil, {}, nil
end

function E.drop(key)
	local peer = E.peers[key]

	if peer then
		E.peers[key] = nil
		pcall(peer.disconnect_later, peer)
	end
end

function E.send(data, reliable, key, bulk, channel)
	local peer = E.peers[key]

	if peer then
		if channel then
			peer:send(data, channel, reliable and "reliable" or "unsequenced")
		elseif bulk then
			peer:send(data, transport.BULK_CHANNEL, "reliable")
		else
			peer:send(data, reliable and 0 or 1, reliable and "reliable" or "unsequenced")
		end
	end
end

function E.rtt(key)
	local peer = E.peers[key]

	return peer and peer:round_trip_time() or nil
end

-- service() raises on socket errors, e.g. Windows' ICMP "connection reset" from a peer that restarted.
-- Harmless: skip this frame's pump.
local function service(host)
	local ok, event = pcall(host.service, host, 0)

	return ok and event or nil
end

function E.poll(onData, onConnect, onDisconnect)
	local host = E.host
	local event = host and service(host)

	while event do
		local key = E.role == "client" and "host" or eKey(event.peer)

		if event.type == "connect" then
			E.peers[key] = event.peer
			event.peer:timeout(32, transport.TIMEOUT_MIN_MS, transport.TIMEOUT_MAX_MS)
			onConnect(key)
		elseif event.type == "disconnect" then
			if E.peers[key] then
				E.peers[key] = nil
				onDisconnect(key)
			end
		elseif event.type == "receive" and not transport.cut() then
			onData(event.data, key)
		end

		-- A callback may have closed the connection (leave on disconnect).
		if E.host ~= host then
			return
		end

		event = service(host)
	end
end

-- Steam -----------------------------------------------------------------------------------------------------
-- No connect/disconnect events and no session-request callback from Lua, so: a joiner repeats _syn until
-- the host's _ack; the host accepts sessions from friends currently in IV2; _bye on leave; silence = gone.
-- Host: St.peers[steam key] = { id, lastHeard, connectedAt }. Joiner: St.peers.host = the host.

local St = { peers = {} }

-- Diagnostics (0.4.4): for TRACE_SECS after hosting, joining or a new peer, log every handshake/control
-- packet both ways plus the Steam session state every 3 s. Game data is only counted.
transport.TRACE_SECS = 120
transport.traceUntil = 0
local TRACED = { hello = true, welcome = true, roster = true, reject = true, ident = true, wait = true }

function transport.tracing()
	return COOP.NET_LOG and love.timer.getTime() < (transport.traceUntil or 0)
end

local function packetType(data)
	local ok, msg = pcall(bitser.loads, data)

	return ok and type(msg) == "table" and tostring(msg.t) or "?"
end

if steam and steam.available and bitser then
	local origSend, origRead = steam.send, steam.read

	steam.send = function(id, data, reliable, channel)
		local ok = origSend(id, data, reliable, channel)

		if transport.tracing() then
			local t = packetType(data)

			if t:sub(1, 1) == "_" or TRACED[t] then
				COOP.log.info(string.format("TRACE out %s -> %s %s ch%d %dB ok=%s", t, steam.friendName(id), reliable and "rel" or "unrel", channel or 0, #data, tostring(ok)))
			else
				transport.traceOut = (transport.traceOut or 0) + 1
			end
		end

		return ok
	end

	steam.read = function()
		local data, sender, channel = origRead()

		if data and transport.tracing() then
			local t = packetType(data)

			if t:sub(1, 1) == "_" or TRACED[t] then
				COOP.log.info(string.format("TRACE in  %s <- %s %dB", t, steam.friendName(sender), #data))
			else
				transport.traceIn = (transport.traceIn or 0) + 1
			end
		end

		return data, sender, channel
	end

	local origAccept = steam.accept

	steam.accept = function(id)
		local ok = origAccept(id)

		if transport.tracing() then
			local k = steam.key(id) .. tostring(ok)

			if St.lastAccept ~= k then
				St.lastAccept = k
				COOP.log.info("TRACE accept " .. steam.friendName(id) .. " -> " .. tostring(ok) .. " | " .. steam.sessionState(id))
			end
		end

		return ok
	end
end

local function stSend(peer, t, reliable)
	if transport.cut() then
		return
	end

	steam.send(peer.id, bitser.dumps({ t = t, ts = love.timer.getTime() }), reliable)
end

function St.listen()
	St.role, St.peers = "host", {}
	St.timedOut, St.goneAt = {}, {} -- joiners dropped for silence this hosting (key -> when), _gone replies
	St.acceptTimer = 0
	St.strangers, St.strangerBan = {}, {}
	transport.traceUntil = love.timer.getTime() + transport.TRACE_SECS

	return true
end

function St.connect(key)
	local id = steam.id(key)

	St.role, St.peers = "client", {}
	St.target = { id = id, name = steam.friendName(id) }
	St.synTimer, St.synCount, St.joinStart = 0, 0, love.timer.getTime()
	transport.traceUntil = love.timer.getTime() + transport.TRACE_SECS
	transport.joinAttempts = 0
	COOP.log.info("steam: joining " .. St.target.name .. " (" .. key .. "), me " .. steam.key(steam.me()))

	return true
end

-- Joiner: the session opened but the host never hears us (a hello sent OK every 2 s, nothing back: a Steam route that
-- went bad, playtest 2026-11-04). Throw that P2P session away and join again from the first _syn; the host takes
-- a _syn from a known joiner as a rejoin (fresh connection).
function St.restartJoin()
	if St.role ~= "client" or not St.target then
		return false
	end

	pcall(steam.close, St.target.id)
	St.peers = {}
	St.synTimer, St.synCount, St.joinStart = 0, 0, love.timer.getTime()
	transport.traceUntil = love.timer.getTime() + transport.TRACE_SECS
	COOP.log.info("steam: no reply to hello, reconnecting to " .. St.target.name)

	return true
end

function St.close()
	-- No CloseP2PSessionWithUser here: it discards the queued _bye, and the host then keeps the old
	-- connection and mistakes a rejoin for a duplicate. Steam ends idle sessions by itself.
	for _, peer in pairs(St.peers) do
		pcall(stSend, peer, "_bye", true)
	end

	St.peers, St.target, St.role = {}, nil, nil
	St.strangers, St.strangerBan = {}, {}
end

function St.drop(key)
	local peer = St.peers[key]

	if St.strangers then
		St.strangers[key] = nil
	end

	if peer then
		pcall(stSend, peer, "_bye", true)
		St.peers[key] = nil
	end
end

function St.send(data, reliable, key, bulk, channel)
	local peer = St.peers[key]

	if peer then
		steam.send(peer.id, data, reliable or bulk, channel or (bulk and 1 or 0))
	end
end

function St.rtt(key)
	local peer = St.peers[key]

	return peer and peer.rttMs
end

-- Non-friends accepted like friends, without the stranger limits. The one place for more sources:
-- the public lobby goes here (return COOP.net.lobby and COOP.net.lobby.isMember(key)).
local function trustedStranger(key)
	return COOP.net.lobby ~= nil and COOP.net.lobby.isMember(key)
end

local function strangerCount()
	local c = 0

	for _ in pairs(St.strangers) do
		c = c + 1
	end

	return c
end

-- Host: strangers whose hello never came: close their session (a connected one leaves through onDisconnect).
local function expireStrangers(now, onDisconnect)
	for key, s in pairs(St.strangers) do
		if now > s.deadline then
			St.strangers[key], St.strangerBan[key] = nil, now + transport.STRANGER_BAN_SECS
			COOP.log.info("steam: no hello from non-friend " .. key .. ", closing")
			steam.close(s.id)

			if St.peers[key] then
				St.peers[key] = nil
				onDisconnect(key)
			end
		end
	end
end

local function hostAccept(dt)
	St.acceptTimer = St.acceptTimer - dt

	if St.acceptTimer > 0 then
		return
	end

	St.acceptTimer = transport.STEAM_ACCEPT_EVERY

	-- Steam reports a friend's join request as a pending session before anyone accepts it. Accept those,
	-- plus friends shown in IV2. Steam's in-game flag alone isn't enough: a joiner's game details can
	-- be hidden. Accepting every friend blindly would open sessions with all of them.
	local inGame, pending = {}, {}

	for _, f in ipairs(steam.friendsInGame()) do
		inGame[f.key] = true
	end

	local friendKeys = {}

	for _, id in ipairs(steam.allFriends()) do
		friendKeys[steam.key(id)] = true

		if inGame[steam.key(id)] or steam.sessionPending(id) then
			steam.accept(id)
			pending[#pending + 1] = steam.friendName(id)
		end
	end

	-- Non-friends (P2PSessionRequest, steam.lua): someone with the invite code. Accepted as strangers: at most
	-- MAX_STRANGERS at once, closed unless a valid hello arrives within STRANGER_HELLO_SECS (transport.vouch),
	-- and one that timed out is ignored for STRANGER_BAN_SECS.
	local now = love.timer.getTime()

	for _, id in ipairs(steam.takeSessionRequests and steam.takeSessionRequests() or {}) do
		local key = steam.key(id)

		if friendKeys[key] or St.peers[key] or St.strangers[key] or (St.strangerBan[key] or 0) > now then
			-- the friend path above, an open connection, or a stranger already on the clock
		elseif trustedStranger(key) then
			steam.accept(id)

			if not transport.lobbyAccepted[key] then
				transport.lobbyAccepted[key] = true -- which way they came in (logs, browse_test.py)
				COOP.log.info("steam: lobby member " .. key .. " accepted")
			end
		elseif strangerCount() < transport.MAX_STRANGERS then
			St.strangers[key] = { id = id, deadline = now + transport.STRANGER_HELLO_SECS }
			steam.accept(id)
			COOP.log.info("steam: session request from non-friend " .. key .. ", waiting for its hello")
		end
	end

	local summary = #pending > 0 and table.concat(pending, ", ") or "nobody yet"

	if summary ~= St.acceptList then
		St.acceptList = summary
		COOP.log.info("steam: accepting joins from: " .. summary)
	end
end

-- Joiner: repeat _syn until the host answers. False when giving up.
local function clientSyn(dt, now, onDisconnect)
	local target = St.target

	St.synTimer = St.synTimer - dt

	if St.synTimer > 0 then
		return true
	end

	St.synTimer = transport.STEAM_SYN_EVERY
	St.synCount = St.synCount + 1

	-- Reliable: Steam drops unreliable packets until a session exists, and this one opens it.
	local sent = not transport.cut() and steam.send(target.id, bitser.dumps({ t = "_syn", ts = now }), true)
	local state = steam.sessionState(target.id)

	COOP.log.info(string.format("steam: join request #%d to %s sent=%s | %s", St.synCount, target.name, tostring(sent), state))

	transport.joinAttempts = St.synCount -- the Multiplayer panel's connecting view shows it

	if now - St.joinStart > transport.STEAM_JOIN_GIVE_UP then
		COOP.log.error("steam: no answer from " .. target.name .. " after " .. transport.STEAM_JOIN_GIVE_UP .. " s | " .. state)
		St.role = nil
		onDisconnect("host", COOP.T("no answer from %s - is the host in Multiplayer > Host game with the same mod version?", target.name))

		return false
	end

	return true
end

function St.poll(onData, onConnect, onDisconnect)
	local now, dt = love.timer.getTime(), love.timer.getDelta()

	if St.role == "host" then
		hostAccept(dt)
		expireStrangers(now, onDisconnect)
	elseif St.role == "client" and not St.peers.host then
		if not clientSyn(dt, now, onDisconnect) then
			return
		end
	end

	while St.role do
		local data, sender = steam.read()

		-- Simulated outage (transport.cut): everything that comes in is thrown away, so the peer goes silent.
		while data and transport.cut() do
			data, sender = steam.read()
		end

		if not data then
			break
		end

		local ok, msg = pcall(bitser.loads, data)
		local t = ok and type(msg) == "table" and msg.t
		local key = St.role == "client" and "host" or steam.key(sender)

		if St.role == "client" and sender ~= St.target.id then
			key = nil -- only the host talks to a joiner
		end

		local peer = key and St.peers[key]

		-- Host: a joiner it timed out is still talking (it froze, then woke up: it still thinks it's connected). Tell it
		-- once a second (_gone) so it reconnects now instead of after its own STEAM_TIMEOUT.
		local gone = St.role == "host" and not peer and key and St.timedOut and St.timedOut[key] and t ~= "_syn"

		if gone and now - (St.goneAt[key] or 0) >= 1 then
			St.goneAt[key] = now
			pcall(steam.send, sender, bitser.dumps({ t = "_gone", ts = now }), true)
		elseif not peer and not gone then
			COOP.log.info(string.format("steam: packet %s from %s (%s)", tostring(t), steam.friendName(sender), steam.key(sender)))
		end

		if St.role == "host" and t == "_syn" then
			if peer and now - (peer.connectedAt or now) > 3 then
				-- That joiner started over (left and rejoined, or never got our _ack): fresh connection.
				COOP.log.info("steam: " .. steam.friendName(sender) .. " rejoined")
				St.peers[key] = nil
				onDisconnect(key)
				peer = nil
			end

			if not peer then
				peer = { id = sender, lastHeard = now, connectedAt = now }
				St.peers[key] = peer
				transport.traceUntil = now + transport.TRACE_SECS
				stSend(peer, "_ack", true)
				onConnect(key)
			else
				stSend(peer, "_ack", true) -- our earlier _ack may have been lost
			end
		elseif St.role == "client" and key == "host" and not peer and t and (t == "_ack" or t:sub(1, 1) ~= "_") then
			-- _ack, or game data from the host (it took us in even if its _ack got lost).
			peer = { id = sender, lastHeard = now, connectedAt = now }
			St.peers.host = peer
			onConnect("host")

			if t ~= "_ack" then
				onData(data, "host")
			end
		elseif peer then
			peer.lastHeard = now

			if t == "_ping" then
				steam.send(peer.id, bitser.dumps({ t = "_pong", ts = msg.ts }), false)
			elseif t == "_pong" then
				peer.rttMs = math.floor((now - msg.ts) * 1000)
			elseif t == "_bye" or t == "_gone" then
				St.peers[key] = nil
				onDisconnect(key, t == "_bye" and "bye" or "timeout")

				if not St.role then
					return
				end
			elseif t and t:sub(1, 1) ~= "_" then
				onData(data, key)
			end
		end
	end

	if transport.tracing() then
		St.traceTimer = (St.traceTimer or 0) - dt

		if St.traceTimer <= 0 then
			St.traceTimer = 3
			local ids = {}

			if St.target then
				ids[#ids + 1] = St.target.id
			end

			for _, peer in pairs(St.peers) do
				if peer.id ~= (St.target and St.target.id) then
					ids[#ids + 1] = peer.id
				end
			end

			for _, id in ipairs(ids) do
				COOP.log.info(string.format("TRACE state %s %s | peers=%d | other in/out %d/%d", steam.friendName(id),
					steam.sessionState(id), (function() local c = 0 for _ in pairs(St.peers) do c = c + 1 end return c end)(),
					transport.traceIn or 0, transport.traceOut or 0))
			end

			transport.traceIn, transport.traceOut = 0, 0
		end
	end

	for key, peer in pairs(St.peers) do
		peer.pingTimer = (peer.pingTimer or 0) - dt

		if peer.pingTimer <= 0 then
			peer.pingTimer = transport.STEAM_PING_EVERY
			stSend(peer, "_ping", false)
		end

		if now - (peer.lastHeard or now) > transport.STEAM_TIMEOUT then
			St.peers[key] = nil

			if St.role == "host" then
				St.timedOut[key] = now
			end

			onDisconnect(key, "timeout")
		end
	end
end

-- API -------------------------------------------------------------------------------------------------------

local BACKENDS = { enet = E, steam = St }

function transport.available(kind)
	if kind == "steam" then
		return steam and steam.available and bitser ~= nil
	end

	return enet ~= nil and bitser ~= nil
end

function transport.listen(kind)
	transport.close()
	backend = BACKENDS[kind]

	return backend.listen()
end

function transport.connect(kind, target)
	transport.close()
	backend = BACKENDS[kind]

	return backend.connect(target)
end

function transport.close()
	if backend then
		backend.close()
	end

	backend = nil
	transport.simQueue, transport.simLastReliable = {}, {} -- nothing held back reaches the next session
end

-- Joiner: start the connection over (backends that support it: Steam).
function transport.restartJoin()
	return backend and backend.restartJoin and backend.restartJoin() or false
end

-- Disconnect one peer (host: session full).
function transport.drop(key)
	if backend then
		backend.drop(key)
	end
end

-- Host: a peer's hello was valid (right version): a non-friend's session stops being on the clock.
function transport.vouch(key)
	if backend == St and St.strangers then
		St.strangers[key] = nil
	end
end

-- Host: is this peer still connected (a joiner waiting for approval may have given up)?
function transport.connected(key)
	return backend ~= nil and backend.peers[key] ~= nil
end

-- to: a peer key, or nil for every peer.
-- Simulated bad network, test builds only (two copies on one PC have ~10 ms): every outgoing packet waits
-- COOP.netSim.delay seconds plus up to .jitter more, and unreliable ones are dropped with chance .loss. Reliable packets
-- keep their order per peer (as the real reliable channels do). Set it the same on every copy: a round trip then gains
-- about 2 x delay. Off (nil) by default; the agent bridge sets it: COOP.netSim = { delay = 0.08, jitter = 0.03, loss = 0.02 }
-- .bulkDelay: extra seconds for bulk transfers (snapshots), so gameplay sent after one overtakes it.
transport.simQueue = {}
transport.simLastReliable = {}

-- Test builds: COOP.netSim.cut = true is a dead link on this copy (nothing in or out; Steam then times out after
-- STEAM_TIMEOUT, enet keeps its own keepalive and never does). The reconnect tests use it.
function transport.cut()
	return COOP.DEBUG and COOP.netSim and COOP.netSim.cut == true or false
end

local function sim()
	local s = COOP.DEBUG and COOP.netSim

	return s and ((s.delay or 0) > 0 or (s.jitter or 0) > 0 or (s.loss or 0) > 0 or (s.bulkDelay or 0) > 0) and s or nil
end

local function rawSend(data, reliable, to, bulk, channel)
	if to then
		backend.send(data, reliable, to, bulk, channel)
	else
		for key in pairs(backend.peers) do
			backend.send(data, reliable, key, bulk, channel)
		end
	end
end

local function simSend(s, data, reliable, to, bulk, channel)
	local now = love.timer.getTime()

	for key in pairs(to and { [to] = true } or backend.peers) do
		if reliable or bulk or math.random() >= (s.loss or 0) then
			local at = now + (s.delay or 0) + math.random() * (s.jitter or 0)

			-- Each reliable channel keeps its own order; bulk also waits .bulkDelay more (a slow big transfer).
			if bulk then
				at = math.max(at + (s.bulkDelay or 0), transport.simLastReliable[key .. "/bulk"] or 0)
				transport.simLastReliable[key .. "/bulk"] = at
			elseif reliable then
				at = math.max(at, transport.simLastReliable[key] or 0)
				transport.simLastReliable[key] = at
			end

			transport.simQueue[#transport.simQueue + 1] = { at = at, data = data, reliable = reliable, to = key, bulk = bulk, channel = channel }
		end
	end
end

local function simFlush()
	local q, now, keep = transport.simQueue, love.timer.getTime(), {}

	if #q == 0 then
		return
	end

	for _, p in ipairs(q) do
		if p.at <= now then
			if backend and backend.peers[p.to] ~= nil then
				backend.send(p.data, p.reliable, p.to, p.bulk, p.channel)
			end
		else
			keep[#keep + 1] = p
		end
	end

	transport.simQueue = keep
end

-- bulk: a big one-off transfer (a world copy), reliable on its own channel. It may arrive after gameplay
-- messages sent behind it. channel: a channel of its own instead (transport.CHAT_CHANNEL).
function transport.send(msg, reliable, to, bulk, channel)
	if not backend or next(backend.peers) == nil or transport.cut() then
		return false
	end

	local data = bitser.dumps(msg)
	local s = sim()

	if s then
		simSend(s, data, reliable, to, bulk, channel)
	else
		rawSend(data, reliable, to, bulk, channel)
	end

	return #data -- bytes on the wire (truthy): session.lua adds them up per type for the heartbeat
end

function transport.rtt(key)
	local r = backend and backend.rtt(key or next(backend.peers))
	local s = r and sim()

	-- The real pings aren't delayed: add what the simulation adds (both copies set the same).
	return s and math.floor(r + 2000 * ((s.delay or 0) + (s.jitter or 0) / 2)) or r
end

-- Pump the connection; callbacks get (msg, key) / (key) / (key, reason).
function transport.poll(onMessage, onConnect, onDisconnect)
	if not backend then
		return
	end

	local current = backend

	simFlush()

	backend.poll(function(data, key)
		if backend ~= current then
			return -- a callback closed the connection
		end

		local ok, msg = pcall(bitser.loads, data)

		if ok and type(msg) == "table" then
			onMessage(msg, key)
		else
			COOP.log.error("net: bad packet")
		end
	end, onConnect, onDisconnect)
end
