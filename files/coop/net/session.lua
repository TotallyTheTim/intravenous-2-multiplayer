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

-- Several modules may listen to one message type ("loaded": snapshot and loadout); all of them run.
function session.on(msgType, fn)
	local list = session.handlers[msgType] or {}

	list[#list + 1] = fn
	session.handlers[msgType] = list
end

function session.onState(fn)
	session.stateHooks[#session.stateHooks + 1] = fn
end

local NOTICES = {
	connecting = function(reason)
		return "Connecting to " .. tostring(reason) .. "..."
	end,
	ready = function(reason)
		return session.isHost() and "Your friend joined" or nil
	end,
	offline = function(reason)
		return reason and reason ~= "left" and ("Disconnected: " .. reason) or nil
	end,
	listening = function(reason)
		return reason == "client left" and "Your friend left the game" or nil
	end,
}

local function setState(state, reason)
	session.state = state
	COOP.log.info("net: " .. state .. (reason and (" (" .. reason .. ")") or ""))

	local notice = NOTICES[state] and NOTICES[state](reason)

	if notice then
		COOP.notify(notice, 5)
	end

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

-- Network player IDs: host 1, joiners 2.. . Every message carries its sender's ID (n) so receivers can
-- tell whose player it is about (and the host can relay it on to other joiners, keeping n).
-- (4-player rework phase 1: a joiner is always 2; phase 2 assigns IDs from the roster.)
function session.myId()
	return session.role == "client" and 2 or 1
end

-- The network IDs of the other players in the session.
function session.peerIds()
	if session.role == "host" then
		return { 2 }
	elseif session.role == "client" then
		return { 1 }
	end

	return {}
end

function session.send(msg, reliable)
	msg.n = msg.n or session.myId()

	return transport.send(msg, reliable)
end

-- kind: "steam" (friends over Steam P2P) or "enet" (address; localhost testing / LAN).
function session.host(kind)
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

	session.role, session.kind = "host", kind
	setState("listening", kind == "steam" and "Steam friends can join" or ("port " .. transport.PORT))
end

-- target: friend's SteamID key for "steam", "ip:port" for "enet". label: what to show while connecting.
function session.join(kind, target, label)
	if not transport.available(kind) then
		COOP.log.error("net: " .. kind .. " networking unavailable")

		return
	end

	session.role, session.kind = "client", kind
	transport.connect(kind, target)
	setState("connecting", label or target)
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

local function onDisconnect(reason)
	if session.isClient() then
		session.leave(reason or "host gone")
	else
		setState("listening", "client left")
	end
end

local function onMessage(msg)
	for _, fn in ipairs(session.handlers[msg.t] or {}) do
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
