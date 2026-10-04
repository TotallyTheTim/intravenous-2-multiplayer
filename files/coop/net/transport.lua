-- Point-to-point message transport between host and client (two players, so one peer).
-- Backend now: enet (UDP, localhost/LAN). Later: Steam P2P (steam_api64.dll exports the legacy
-- ISteamNetworking SendP2PPacket/ReadP2PPacket; reachable through COOP.native.ffi) behind the same API.
-- Messages are Lua tables, serialized with the game's bitser.

local transport = {
	PORT = 27961,
	CHANNELS = 2, -- 0: reliable ordered (events, snapshots), 1: unreliable (state streams)
	-- Loading a level blocks the game loop (and the socket) for seconds; enet's default would drop the peer.
	TIMEOUT_MIN_MS = 20000,
	TIMEOUT_MAX_MS = 60000,
}
COOP.net.transport = transport

local enet = COOP.native and COOP.native.enet
local bitser = COOP.native and COOP.native.bitser

function transport.available()
	return enet ~= nil
end

function transport.listen(port)
	transport.close()

	local ok, host = pcall(enet.host_create, "*:" .. (port or transport.PORT), 1, transport.CHANNELS)

	if not ok or not host then
		return false, tostring(host or "port in use")
	end

	transport.enetHost = host

	return true
end

function transport.connect(address)
	transport.close()
	transport.enetHost = enet.host_create(nil, 1, transport.CHANNELS)
	transport.enetHost:connect(address or ("127.0.0.1:" .. transport.PORT), transport.CHANNELS)

	return true
end

function transport.close()
	if transport.peer then
		pcall(transport.peer.disconnect_now, transport.peer)
	end

	if transport.enetHost then
		pcall(transport.enetHost.flush, transport.enetHost)
		pcall(transport.enetHost.destroy, transport.enetHost)
	end

	transport.enetHost, transport.peer = nil, nil
end

function transport.connected()
	return transport.peer ~= nil
end

function transport.send(msg, reliable)
	if not transport.peer then
		return false
	end

	transport.peer:send(bitser.dumps(msg), reliable and 0 or 1, reliable and "reliable" or "unsequenced")

	return true
end

function transport.rtt()
	return transport.peer and transport.peer:round_trip_time() or nil
end

-- Pump the socket; callbacks get (msg) / () / ().
function transport.poll(onMessage, onConnect, onDisconnect)
	local host = transport.enetHost

	if not host then
		return
	end

	local event = host:service(0)

	while event do
		if event.type == "connect" then
			if transport.peer and transport.peer ~= event.peer then
				event.peer:disconnect_now() -- two players only
			else
				transport.peer = event.peer
				transport.peer:timeout(32, transport.TIMEOUT_MIN_MS, transport.TIMEOUT_MAX_MS)
				onConnect()
			end
		elseif event.type == "disconnect" then
			if event.peer == transport.peer then
				transport.peer = nil
				onDisconnect()
			end
		elseif event.type == "receive" then
			local ok, msg = pcall(bitser.loads, event.data)

			if ok and type(msg) == "table" then
				onMessage(msg)
			else
				COOP.log.error("net: bad packet")
			end
		end

		-- A callback may have closed the connection (leave on disconnect).
		if transport.enetHost ~= host then
			return
		end

		event = host:service(0)
	end
end
