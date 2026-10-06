-- Steam access through ffi on the steam_api64.dll the game already initialised (old SDK: SteamClient017,
-- SteamUser019, SteamFriends015, SteamNetworking005 - the versions the game exe itself uses).
-- Lua can't receive Steam callbacks, so everything here is polling: legacy ISteamNetworking P2P packets
-- (relayed by Steam, no port forwarding) and the friends list for "who can I join".

local steam = {
	APP_ID = 2608270,
	SEND_UNRELIABLE = 1, -- k_EP2PSendUnreliableNoDelay
	SEND_RELIABLE = 2, -- k_EP2PSendReliable (up to 1 MB per message)
	UNRELIABLE_MAX = 1100, -- unreliable P2P packets are capped near 1200 bytes; bigger ones go reliable
	FRIEND_FLAGS = 4, -- k_EFriendFlagImmediate
	available = false,
}
COOP.net.steam = steam

local ffi = COOP.native and COOP.native.ffi
local S, user, friends, net

if ffi then
	pcall(ffi.cdef, [[
		typedef struct { uint64_t gameID; uint32_t ip; uint16_t port; uint16_t qport; uint64_t lobby; } coop_FriendGameInfo;
		void* SteamClient();
		int32_t SteamAPI_GetHSteamUser();
		int32_t SteamAPI_GetHSteamPipe();
		void* SteamAPI_ISteamClient_GetISteamUser(void*, int32_t, int32_t, const char*);
		void* SteamAPI_ISteamClient_GetISteamFriends(void*, int32_t, int32_t, const char*);
		void* SteamAPI_ISteamClient_GetISteamNetworking(void*, int32_t, int32_t, const char*);
		uint64_t SteamAPI_ISteamUser_GetSteamID(void*);
		const char* SteamAPI_ISteamFriends_GetPersonaName(void*);
		int SteamAPI_ISteamFriends_GetFriendCount(void*, int);
		uint64_t SteamAPI_ISteamFriends_GetFriendByIndex(void*, int, int);
		bool SteamAPI_ISteamFriends_GetFriendGamePlayed(void*, uint64_t, coop_FriendGameInfo*);
		const char* SteamAPI_ISteamFriends_GetFriendPersonaName(void*, uint64_t);
		void SteamAPI_ISteamFriends_ActivateGameOverlay(void*, const char*);
		bool SteamAPI_ISteamNetworking_SendP2PPacket(void*, uint64_t, const void*, uint32_t, int, int);
		bool SteamAPI_ISteamNetworking_IsP2PPacketAvailable(void*, uint32_t*, int);
		bool SteamAPI_ISteamNetworking_ReadP2PPacket(void*, void*, uint32_t, uint32_t*, uint64_t*, int);
		bool SteamAPI_ISteamNetworking_AcceptP2PSessionWithUser(void*, uint64_t);
		bool SteamAPI_ISteamNetworking_CloseP2PSessionWithUser(void*, uint64_t);
		bool SteamAPI_ISteamNetworking_AllowP2PPacketRelay(void*, bool);
		typedef struct { uint8_t active, connecting, error, relay; int32_t bytesQueued, packetsQueued; uint32_t ip; uint16_t port; } coop_P2PState;
		bool SteamAPI_ISteamNetworking_GetP2PSessionState(void*, uint64_t, coop_P2PState*);
		bool SteamAPI_ISteamFriends_SetRichPresence(void*, const char*, const char*);
		void SteamAPI_ISteamFriends_ClearRichPresence(void*);
	]])
	pcall(ffi.cdef, "const char* GetCommandLineA();")

	local ok, err = pcall(function()
		S = ffi.load("steam_api64")

		local client = S.SteamClient()
		local u, p = S.SteamAPI_GetHSteamUser(), S.SteamAPI_GetHSteamPipe()

		user = S.SteamAPI_ISteamClient_GetISteamUser(client, u, p, "SteamUser019")
		friends = S.SteamAPI_ISteamClient_GetISteamFriends(client, u, p, "SteamFriends015")
		net = S.SteamAPI_ISteamClient_GetISteamNetworking(client, u, p, "SteamNetworking005")
		assert(user ~= nil and friends ~= nil and net ~= nil, "Steam interfaces unavailable")
		S.SteamAPI_ISteamNetworking_AllowP2PPacketRelay(net, true)
	end)

	steam.available = ok

	if not ok then
		steam.error = tostring(err)
	end
end

-- SteamIDs are uint64 cdata; string keys ("7656...") for tables, messages and UI.
function steam.key(id)
	return (tostring(id):gsub("ULL$", ""))
end

function steam.id(key)
	local n = 0ULL

	for d in tostring(key):gmatch("%d") do
		n = n * 10 + (d:byte() - 48)
	end

	return n
end

function steam.me()
	return S.SteamAPI_ISteamUser_GetSteamID(user)
end

function steam.myName()
	return ffi.string(S.SteamAPI_ISteamFriends_GetPersonaName(friends))
end

function steam.friendName(id)
	return ffi.string(S.SteamAPI_ISteamFriends_GetFriendPersonaName(friends, id))
end

function steam.allFriends()
	local list = {}

	for i = 0, S.SteamAPI_ISteamFriends_GetFriendCount(friends, steam.FRIEND_FLAGS) - 1 do
		list[#list + 1] = S.SteamAPI_ISteamFriends_GetFriendByIndex(friends, i, steam.FRIEND_FLAGS)
	end

	return list
end

-- True while a P2P session with this user is being set up or open (an incoming join shows up here).
function steam.sessionPending(id)
	local st = ffi.new("coop_P2PState")

	return S.SteamAPI_ISteamNetworking_GetP2PSessionState(net, id, st) and (st.connecting ~= 0 or st.active ~= 0)
end

-- Friends whose Steam status says they are in Intravenous 2 right now.
function steam.friendsInGame()
	local list, info = {}, ffi.new("coop_FriendGameInfo")

	for i = 0, S.SteamAPI_ISteamFriends_GetFriendCount(friends, steam.FRIEND_FLAGS) - 1 do
		local id = S.SteamAPI_ISteamFriends_GetFriendByIndex(friends, i, steam.FRIEND_FLAGS)

		if S.SteamAPI_ISteamFriends_GetFriendGamePlayed(friends, id, info) and tonumber(bit.band(info.gameID, 0xFFFFFF)) == steam.APP_ID then
			list[#list + 1] = { id = id, key = steam.key(id), name = steam.friendName(id) }
		end
	end

	table.sort(list, function(a, b)
		return a.name:lower() < b.name:lower()
	end)

	return list
end

-- Rich presence "connect" gives friends a "Join Game" button in Steam. A friend whose game isn't running gets
-- it launched with this string on the command line (picked up below); a running game isn't handled yet.
function steam.setHosting(on, status)
	if not steam.available then
		return
	end

	if on then
		S.SteamAPI_ISteamFriends_SetRichPresence(friends, "connect", "+coop_join " .. steam.key(steam.me()))
		S.SteamAPI_ISteamFriends_SetRichPresence(friends, "status", status or "Hosting co-op")
	else
		S.SteamAPI_ISteamFriends_ClearRichPresence(friends)
	end
end

-- Joining from Steam ("Join Game" in the friends list, or accepting an invite). Game closed: Steam launches it
-- with the "connect" string on the command line. Game running: Steam sends GameRichPresenceJoinRequested_t
-- (337) instead, caught by a hand-built CCallbackBase that the game's own SteamAPI_RunCallbacks dispatches.
-- Either way only the friend's ID is stored here; the join runs from the frame hook.
local GAME_JOIN_REQUESTED = 337
local keep = {} -- the callback object, its vtable and the ffi callbacks must never be collected

local function wantJoin(connect, from)
	local key = tostring(connect or ""):match("%+coop_join%s+(%d+)")

	if key then
		COOP.log.info("steam: join requested (" .. from .. ") " .. key)
		steam.pendingJoin = key
	end
end

if ffi and steam.available then
	local ok, line = pcall(function() return ffi.string(ffi.C.GetCommandLineA()) end)

	if ok then
		wantJoin(line, "launch")
	end

	pcall(ffi.cdef, [[
		typedef struct { void** vtbl; uint8_t flags; int32_t id; } coop_CCallbackBase;
		void SteamAPI_RegisterCallback(coop_CCallbackBase*, int);
	]])

	-- A Steam callback (id, struct size) -> fn(param pointer), via a hand-built CCallbackBase.
	local function onCallback(name, id, size, fn)
		local ok, err = pcall(function()
			-- MSVC puts overloaded virtuals in reverse order: Run(param, ioFailure, call), Run(param), size.
			local runResult = ffi.cast("void (*)(void*, void*, bool, uint64_t)", function() end)
			local run = ffi.cast("void (*)(void*, void*)", function(_, param)
				-- Steam's thread is the game's main thread here; keep it tiny and never throw back into C.
				pcall(fn, param)
			end)
			local sizeFn = ffi.cast("int (*)(void*)", function() return size end)
			local vtbl = ffi.new("void*[3]", runResult, run, sizeFn)
			local cb = ffi.new("coop_CCallbackBase")

			cb.vtbl, cb.id = vtbl, id
			keep[#keep + 1] = { runResult, run, sizeFn, vtbl, cb }
			S.SteamAPI_RegisterCallback(cb, id)
		end)

		COOP.log.info("steam: " .. name .. " callback " .. (ok and "registered" or ("failed: " .. tostring(err))))
	end

	onCallback("invite", GAME_JOIN_REQUESTED, 8 + 256, function(param)
		wantJoin(ffi.string(ffi.cast("const char*", param) + 8), "invite")
	end)

	-- P2PSessionRequest_t (1202): someone opens a P2P session with us. The host's transport accepts it from
	-- friends; polling "friends shown in IV2" missed anyone whose game details are private (joins timed out).
	steam.sessionRequests = {}

	onCallback("session request", 1202, 8, function(param)
		local id = ffi.cast("uint64_t*", param)[0]

		steam.sessionRequests[steam.key(id)] = id
		COOP.log.info("steam: session request from " .. steam.friendName(id) .. " (" .. steam.key(id) .. ")")
	end)

	local t0

	table.insert(COOP.frameFns, function()
		local G = COOP.native.G
		local session = COOP.net.session
		t0 = t0 or G.love.timer.getTime()

		-- After launch, wait for the main menu to settle. Already in a session: leave it, join next frame.
		if steam.pendingJoin and G.love.timer.getTime() - t0 > 4 then
			if session.role then
				session.leave("joining a friend from Steam")
			else
				local key = steam.pendingJoin
				steam.pendingJoin = nil
				session.join("steam", key, steam.friendName(steam.id(key)))
			end
		end
	end)
end

function steam.openFriendsOverlay()
	S.SteamAPI_ISteamFriends_ActivateGameOverlay(friends, "Friends")
end

function steam.send(id, data, reliable)
	local mode = (reliable or #data > steam.UNRELIABLE_MAX) and steam.SEND_RELIABLE or steam.SEND_UNRELIABLE

	return S.SteamAPI_ISteamNetworking_SendP2PPacket(net, id, data, #data, mode, 0)
end

local sizeBuf, gotBuf, senderBuf = ffi.new("uint32_t[1]"), ffi.new("uint32_t[1]"), ffi.new("uint64_t[1]")
local readBuf, readBufSize = nil, 0

-- Next waiting packet: data, sender id; nil when none.
function steam.read()
	if not S.SteamAPI_ISteamNetworking_IsP2PPacketAvailable(net, sizeBuf, 0) then
		return nil
	end

	local size = sizeBuf[0]

	if size > readBufSize then
		readBufSize = size
		readBuf = ffi.new("uint8_t[?]", size)
	end

	if not S.SteamAPI_ISteamNetworking_ReadP2PPacket(net, readBuf, size, gotBuf, senderBuf, 0) then
		return nil
	end

	return ffi.string(readBuf, gotBuf[0]), senderBuf[0]
end

local P2P_ERRORS = { [0] = "none", "host not running the game", "no rights to app", "host not logged in", "timeout" }

-- Human-readable Steam P2P session status with a user, for logs.
function steam.sessionState(id)
	local st = ffi.new("coop_P2PState")

	if not S.SteamAPI_ISteamNetworking_GetP2PSessionState(net, id, st) then
		return "no session"
	end

	return string.format("active=%d connecting=%d relay=%d error=%s queued=%d", st.active, st.connecting, st.relay, P2P_ERRORS[st.error] or tostring(st.error), st.packetsQueued)
end

function steam.accept(id)
	return S.SteamAPI_ISteamNetworking_AcceptP2PSessionWithUser(net, id)
end

function steam.close(id)
	return S.SteamAPI_ISteamNetworking_CloseP2PSessionWithUser(net, id)
end
