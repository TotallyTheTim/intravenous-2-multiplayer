-- Online session: role (host/client), handshake, message routing, status. Gameplay sync modules register
-- message handlers with session.on(type, fn) and lifecycle hooks via session.onState(fn).

local session = {
	role = nil, -- nil | "host" | "client"
	state = "offline", -- offline | listening | connecting | handshake | ready
	handlers = {},
	stateHooks = {},
}
COOP.net.session = session

local transport = COOP.net.transport

function session.on(msgType, fn)
	session.handlers[msgType] = fn
end

function session.onState(fn)
	session.stateHooks[#session.stateHooks + 1] = fn
end

local function setState(state, reason)
	session.state = state
	COOP.log.info("net: " .. state .. (reason and (" (" .. reason .. ")") or ""))

	for _, fn in ipairs(session.stateHooks) do
		COOP.log.guard("net state hook", fn, state)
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

function session.send(msg, reliable)
	return transport.send(msg, reliable)
end

function session.host()
	if not transport.available() then
		COOP.log.error("net: networking unavailable (boot failed)")

		return
	end

	local ok, err = transport.listen()

	if not ok then
		COOP.log.error("net: cannot host: " .. err)

		return
	end

	session.role = "host"
	setState("listening", "port " .. transport.PORT)
end

function session.join(address)
	if not transport.available() then
		COOP.log.error("net: networking unavailable (boot failed)")

		return
	end

	session.role = "client"
	transport.connect(address)
	setState("connecting", address or "localhost")
end

function session.leave(reason)
	transport.close()

	local wasRole = session.role

	session.role = nil
	setState("offline", reason)

	return wasRole
end

session.on("hello", function(msg)
	if not session.isHost() then
		return
	end

	if msg.v ~= COOP.VERSION then
		session.send({ t = "reject", reason = "version mismatch: host " .. COOP.VERSION .. ", you " .. tostring(msg.v) }, true)

		return
	end

	session.send({ t = "welcome", v = COOP.VERSION }, true)
	setState("ready", "client joined")
end)

session.on("welcome", function(msg)
	setState("ready", "joined host")
end)

session.on("reject", function(msg)
	COOP.log.error("net: rejected: " .. tostring(msg.reason))
	session.leave("rejected")
end)

local function onConnect()
	if session.isClient() then
		setState("handshake")
		session.send({ t = "hello", v = COOP.VERSION }, true)
	else
		setState("handshake", "client connecting")
	end
end

local function onDisconnect()
	if session.isClient() then
		session.leave("host gone")
	else
		setState("listening", "client left")
	end
end

local function onMessage(msg)
	local fn = session.handlers[msg.t]

	if fn then
		COOP.log.guard("net " .. tostring(msg.t), fn, msg)
	end
end

function session.tick(dt)
	if session.role then
		transport.poll(onMessage, onConnect, onDisconnect)
	end
end

function session.status()
	if not session.role then
		return "offline"
	end

	local rtt = transport.rtt()

	return string.format("%s %s%s", session.role, session.state, rtt and (" rtt=" .. rtt .. "ms") or "")
end
