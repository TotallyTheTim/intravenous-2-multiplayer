-- Point-to-point message transport between host and client (two players, so one peer). Messages are Lua
-- tables serialized with the game's bitser. Two backends behind one API:
--   steam: legacy ISteamNetworking P2P through coop/net/steam.lua (friends, relayed, no ports)
--   enet:  UDP to an address (localhost testing, LAN)

local transport = {
	PORT = 27961,
	CHANNELS = 2, -- enet: 0 reliable ordered (events, snapshots), 1 unreliable (state streams)
	-- Loading a level blocks the game loop (and the socket) for seconds; a shorter timeout drops the peer.
	TIMEOUT_MIN_MS = 20000,
	TIMEOUT_MAX_MS = 60000,
	STEAM_TIMEOUT = 20, -- s without any packet from the peer
	STEAM_SYN_EVERY = 1,
	STEAM_ACCEPT_EVERY = 1,
	STEAM_PING_EVERY = 2,
	STEAM_JOIN_GIVE_UP = 30, -- s of _syn without an _ack
}
COOP.net.transport = transport

local enet = COOP.native and COOP.native.enet
local bitser = COOP.native and COOP.native.bitser
local steam = COOP.net.steam

local backend -- the active backend table

-- enet ------------------------------------------------------------------------------------------------------

local E = {}

function E.listen()
	local ok, host = pcall(enet.host_create, "*:" .. transport.PORT, 1, transport.CHANNELS)

	if not ok or not host then
		return false, tostring(host or "port in use")
	end

	E.host = host

	return true
end

function E.connect(address)
	E.host = enet.host_create(nil, 1, transport.CHANNELS)
	E.host:connect(address or ("127.0.0.1:" .. transport.PORT), transport.CHANNELS)

	return true
end

function E.close()
	if E.peer then
		pcall(E.peer.disconnect_now, E.peer)
	end

	if E.host then
		pcall(E.host.flush, E.host)
		pcall(E.host.destroy, E.host)
	end

	E.host, E.peer = nil, nil
end

function E.send(data, reliable)
	E.peer:send(data, reliable and 0 or 1, reliable and "reliable" or "unsequenced")
end

function E.rtt()
	return E.peer and E.peer:round_trip_time() or nil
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
		if event.type == "connect" then
			if E.peer and E.peer ~= event.peer then
				event.peer:disconnect_now() -- two players only
			else
				E.peer = event.peer
				E.peer:timeout(32, transport.TIMEOUT_MIN_MS, transport.TIMEOUT_MAX_MS)
				onConnect()
			end
		elseif event.type == "disconnect" then
			if event.peer == E.peer then
				E.peer = nil
				onDisconnect()
			end
		elseif event.type == "receive" then
			onData(event.data)
		end

		-- A callback may have closed the connection (leave on disconnect).
		if E.host ~= host then
			return
		end

		event = service(host)
	end
end

-- Steam -----------------------------------------------------------------------------------------------------
-- No connect/disconnect events and no session-request callback from Lua, so: the client repeats _syn until
-- the host's _ack; the host accepts sessions from friends currently in IV2; _bye on leave; silence = gone.

local St = {}

local function stSend(t, reliable)
	steam.send(St.peer, bitser.dumps({ t = t, ts = love.timer.getTime() }), reliable)
end

function St.listen()
	St.role, St.peer, St.connected = "host", nil, false
	St.acceptTimer = 0

	return true
end

function St.connect(key)
	St.role, St.peer, St.connected = "client", steam.id(key), false
	St.synTimer, St.synCount, St.joinStart = 0, 0, love.timer.getTime()
	St.peerName = steam.friendName(St.peer)
	COOP.log.info("steam: joining " .. St.peerName .. " (" .. key .. "), me " .. steam.key(steam.me()))

	return true
end

function St.close()
	-- No CloseP2PSessionWithUser here: it discards the queued _bye, and the host then keeps the old
	-- connection and mistakes a rejoin for a duplicate. Steam ends idle sessions by itself.
	if St.peer then
		pcall(stSend, "_bye", true)
	end

	St.peer, St.connected, St.role, St.rttMs = nil, false, nil, nil
end

function St.send(data, reliable)
	steam.send(St.peer, data, reliable)
end

function St.rtt()
	return St.rttMs
end

function St.poll(onData, onConnect, onDisconnect)
	local now, dt = love.timer.getTime(), love.timer.getDelta()

	if St.role == "host" then
		St.acceptTimer = St.acceptTimer - dt

		if St.acceptTimer <= 0 then
			St.acceptTimer = transport.STEAM_ACCEPT_EVERY

			-- Steam reports a friend's join request as a pending session before anyone accepts it. Accept those,
			-- plus friends shown in IV2. Steam's in-game flag alone isn't enough: a joiner's game details can
			-- be hidden. Accepting every friend blindly would open sessions with all of them.
			local inGame, pending = {}, {}

			for _, f in ipairs(steam.friendsInGame()) do
				inGame[f.key] = true
			end

			for _, id in ipairs(steam.allFriends()) do
				if inGame[steam.key(id)] or steam.sessionPending(id) then
					steam.accept(id)
					pending[#pending + 1] = steam.friendName(id)
				end
			end

			local summary = #pending > 0 and table.concat(pending, ", ") or "nobody yet"

			if summary ~= St.acceptList then
				St.acceptList = summary
				COOP.log.info("steam: accepting joins from: " .. summary)
			end
		end
	elseif not St.connected and St.peer then
		St.synTimer = St.synTimer - dt

		if St.synTimer <= 0 then
			St.synTimer = transport.STEAM_SYN_EVERY
			St.synCount = St.synCount + 1

			-- Reliable: Steam drops unreliable packets until a session exists, and this one opens it.
			local sent = steam.send(St.peer, bitser.dumps({ t = "_syn", ts = now }), true)
			local state = steam.sessionState(St.peer)

			COOP.log.info(string.format("steam: join request #%d to %s sent=%s | %s", St.synCount, St.peerName, tostring(sent), state))

			if St.synCount % 3 == 1 then
				COOP.notify(string.format("Connecting to %s... attempt %d (%s)", St.peerName, St.synCount, state:match("error=([^ ]+)") or "?"), 3.5)
			end

			if now - St.joinStart > transport.STEAM_JOIN_GIVE_UP then
				COOP.log.error("steam: no answer from " .. St.peerName .. " after " .. transport.STEAM_JOIN_GIVE_UP .. " s | " .. state)
				St.role = nil
				onDisconnect("no answer from " .. St.peerName .. " - is the host in Multiplayer > Host game with the same mod version?")

				return
			end
		end
	end

	while St.role do
		local data, sender = steam.read()

		if not data then
			break
		end

		local ok, msg = pcall(bitser.loads, data)
		local t = ok and type(msg) == "table" and msg.t

		if not St.peer or sender ~= St.peer or not St.connected then
			COOP.log.info(string.format("steam: packet %s from %s (%s)", tostring(t), steam.friendName(sender), steam.key(sender)))
		end

		if St.role == "host" and not St.peer and t == "_syn" then
			St.peer, St.connected, St.lastHeard, St.connectedAt = sender, true, now, now
			stSend("_ack", true)
			onConnect()
		elseif St.peer and sender == St.peer then
			St.lastHeard = now

			if t == "_syn" and St.role == "host" and now - (St.connectedAt or now) > 3 then
				-- The joiner started over (left and rejoined, or never got our _ack): fresh connection.
				COOP.log.info("steam: " .. steam.friendName(sender) .. " rejoined")
				onDisconnect()
				St.peer, St.connected, St.lastHeard, St.connectedAt = sender, true, now, now
				stSend("_ack", true)
				onConnect()
			elseif t == "_syn" then
				stSend("_ack", true) -- our earlier _ack may have been lost
			elseif t == "_ack" then
				if not St.connected then
					St.connected = true
					onConnect()
				end
			elseif t == "_ping" then
				steam.send(St.peer, bitser.dumps({ t = "_pong", ts = msg.ts }), false)
			elseif t == "_pong" then
				St.rttMs = math.floor((now - msg.ts) * 1000)
			elseif t == "_bye" then
				St.peer, St.connected = St.role == "host" and nil or St.peer, false
				onDisconnect()

				return
			elseif St.connected then
				onData(data)
			elseif St.role == "client" and t and t:sub(1, 1) ~= "_" then
				-- Game data from the host means it took us in, even if its _ack got lost.
				COOP.log.info("steam: host is sending game data, treating as joined")
				St.connected = true
				onConnect()
				onData(data)
			end
		end
	end

	if St.connected then
		St.pingTimer = (St.pingTimer or 0) - dt

		if St.pingTimer <= 0 then
			St.pingTimer = transport.STEAM_PING_EVERY
			stSend("_ping", false)
		end

		if now - (St.lastHeard or now) > transport.STEAM_TIMEOUT then
			St.connected = false

			if St.role == "host" then
				St.peer = nil
			end

			onDisconnect()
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
end

function transport.send(msg, reliable)
	if not backend or not (backend.peer and (backend ~= St or St.connected)) then
		return false
	end

	backend.send(bitser.dumps(msg), reliable)

	return true
end

function transport.rtt()
	return backend and backend.rtt()
end

-- Pump the connection; callbacks get (msg) / () / ().
function transport.poll(onMessage, onConnect, onDisconnect)
	if not backend then
		return
	end

	local current = backend

	backend.poll(function(data)
		if backend ~= current then
			return -- a callback closed the connection
		end

		local ok, msg = pcall(bitser.loads, data)

		if ok and type(msg) == "table" then
			onMessage(msg)
		else
			COOP.log.error("net: bad packet")
		end
	end, onConnect, onDisconnect)
end
