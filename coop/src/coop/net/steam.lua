-- Steam access through ffi on the steam_api64.dll the game already initialised (old SDK: SteamClient017,
-- SteamUser019, SteamFriends015, SteamNetworking005 - the versions the game exe itself uses).
-- Lua can't receive Steam callbacks, so everything here is polling: legacy ISteamNetworking P2P packets
-- (relayed by Steam, no port forwarding) and the friends list for "who can I join".

local steam = {
	--@iv2 start
	APP_ID = 2608270,
	--@iv2 end
	--@iv3 start
	APP_ID = 4890770, -- IV3 Borderline (IV2: 2608270)
	--@iv3 end
	SEND_UNRELIABLE = 1, -- k_EP2PSendUnreliableNoDelay
	SEND_RELIABLE = 2, -- k_EP2PSendReliable (up to 1 MB per message)
	UNRELIABLE_MAX = 1100, -- unreliable P2P packets are capped near 1200 bytes; bigger ones go reliable
	-- P2P channels are separate queues: a 256 KB world copy on channel 0 held every hit, door and ownership
	-- message behind it for ~20 s (playtest 2026-10-26). 0: all gameplay, in order; 1: big one-off transfers;
	-- 2 unused (enet's unreliable channel); 3: text chat (transport.CHAT_CHANNEL).
	CHANNELS = 4,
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
	-- Separate: a missing export (older Steam, the test mock) mustn't take the declarations above down with it.
	pcall(ffi.cdef, "const char* SteamAPI_ISteamFriends_GetFriendRichPresence(void*, uint64_t, const char*);")
	pcall(ffi.cdef, "bool SteamAPI_ISteamFriends_InviteUserToGame(void*, uint64_t, const char*);")
	pcall(ffi.cdef, "uint8_t SystemFunction036(void*, uint32_t);") -- RtlGenRandom (advapi32): invite secrets
	-- The mode argument only exists in newer SDKs; an older DLL never reads it (x64: an extra register argument).
	pcall(ffi.cdef, "void SteamAPI_ISteamFriends_ActivateGameOverlayToWebPage(void*, const char*, int);")
	pcall(ffi.cdef, "void* SteamAPI_ISteamClient_GetISteamUtils(void*, int32_t, const char*);")
	pcall(ffi.cdef, "bool SteamAPI_ISteamUtils_IsOverlayEnabled(void*);")
	pcall(ffi.cdef, [[
		int SteamAPI_ISteamFriends_GetSmallFriendAvatar(void*, uint64_t);
		int SteamAPI_ISteamFriends_GetMediumFriendAvatar(void*, uint64_t);
		bool SteamAPI_ISteamFriends_RequestUserInformation(void*, uint64_t, bool);
		bool SteamAPI_ISteamUtils_GetImageSize(void*, int, uint32_t*, uint32_t*);
		bool SteamAPI_ISteamUtils_GetImageRGBA(void*, int, uint8_t*, int);
	]])
	pcall(ffi.cdef, "const char* GetCommandLineA();")
	pcall(ffi.cdef, "uint32_t GetEnvironmentVariableA(const char*, char*, uint32_t);")

	-- Test runs: COOP_STEAM_MOCK=<path to tools/steam_mock/steam_mock.dll> swaps in a local stand-in (two copies on
	-- one PC, no second Steam account). Players never have it set; the game's own Steam is untouched either way.
	local mock

	pcall(function()
		local buf = ffi.new("char[512]")
		local n = ffi.C.GetEnvironmentVariableA("COOP_STEAM_MOCK", buf, 512)

		mock = n > 0 and n < 512 and ffi.string(buf, n) or nil
	end)

	local ok, err = pcall(function()
		S = ffi.load(mock or "steam_api64")
		steam.mock = mock

		local client = S.SteamClient()
		local u, p = S.SteamAPI_GetHSteamUser(), S.SteamAPI_GetHSteamPipe()

		--@iv2 start
		user = S.SteamAPI_ISteamClient_GetISteamUser(client, u, p, "SteamUser019")
		friends = S.SteamAPI_ISteamClient_GetISteamFriends(client, u, p, "SteamFriends015")
		net = S.SteamAPI_ISteamClient_GetISteamNetworking(client, u, p, "SteamNetworking005")
		--@iv2 end
		--@iv3 start
		user = S.SteamAPI_ISteamClient_GetISteamUser(client, u, p, "SteamUser023")
		friends = S.SteamAPI_ISteamClient_GetISteamFriends(client, u, p, "SteamFriends018")
		net = S.SteamAPI_ISteamClient_GetISteamNetworking(client, u, p, "SteamNetworking006")
		--@iv3 end
		assert(user ~= nil and friends ~= nil and net ~= nil, "Steam interfaces unavailable")
		S.SteamAPI_ISteamNetworking_AllowP2PPacketRelay(net, true)
	end)

	steam.available = ok

	if ok and mock then
		COOP.log.info("steam: MOCK " .. mock .. " as " .. tostring(S.SteamAPI_ISteamUser_GetSteamID(user)))
	end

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
			-- Hosting: their rich presence carries the "connect" line setHosting puts there. Picking a friend who
			-- wasn't hosting meant a 30 s wait for nothing.
			local okRp, rp = pcall(function()
				local c = S.SteamAPI_ISteamFriends_GetFriendRichPresence(friends, id, "connect")

				return c ~= nil and ffi.string(c) or ""
			end)

			list[#list + 1] = { id = id, key = steam.key(id), name = steam.friendName(id), hosting = okRp and rp ~= "" }
		end
	end

	table.sort(list, function(a, b)
		if a.hosting ~= b.hosting then
			return a.hosting
		end

		return a.name:lower() < b.name:lower()
	end)

	return list
end

-- Rich presence "connect" gives friends a "Join Game" button in Steam. A friend whose game isn't running gets
-- it launched with this string on the command line (picked up below). Every friend can read it, so it carries
-- only the SteamID: joins through it wait for the host's approval. The secret goes out per friend (inviteFriend).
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

-- More rich presence keys at once ({ key = value }; values as text). Steam keeps at most 20 keys of 256 bytes each.
function steam.setPresence(kv)
	if not steam.available then
		return
	end

	for k, v in pairs(kv) do
		S.SteamAPI_ISteamFriends_SetRichPresence(friends, k, tostring(v))
	end
end

-- A friend's co-op lobby as their rich presence describes it (session.presence on their side), or nil when they
-- publish none (not in a session, an older version, or Steam can't tell). Their text: cleaned and capped here.
function steam.friendLobbyInfo(id)
	if not steam.available then
		return nil
	end

	local function get(k, maxBytes)
		local ok, v = pcall(function()
			local c = S.SteamAPI_ISteamFriends_GetFriendRichPresence(friends, id, k)

			return c ~= nil and ffi.string(c) or ""
		end)

		return ok and COOP.net.session.cleanName(v, maxBytes or 40) or ""
	end

	local mode = get("coop_mode")

	if mode == "" then
		return nil
	end

	return {
		mode = mode,
		modeLabel = get("coop_ml"),
		map = get("coop_map"),
		mapLabel = get("coop_mpl"),
		n = tonumber(get("coop_n")),
		max = tonumber(get("coop_max")),
		inMatch = get("coop_st") == "match",
		open = get("coop_open") == "1",
		status = get("status", 120),
		hosting = get("connect", 120) ~= "",
	}
end

-- Invite codes: the host's SteamID and a per-session secret mixed into one code like "7KQ3-M0ZB-T1XA-9C4R"
-- (Crockford base32: no I/L/O/U, case and dashes ignored). Bytes: [ID][secret 5][check]. The ID bytes are offset
-- by the secret so the whole code reads as random. A normal user's ID (upper half 0x01100001) fits in 4 bytes:
-- 16 characters with 1 check byte; any other ID (the test mock's) takes 8 bytes + 2 check bytes, 24 characters.
-- The check only catches typos; the secret is what lets a joiner in without the host's approval.
local B32 = "0123456789ABCDEFGHJKMNPQRSTVWXYZ"
local B32_VAL = { I = 1, L = 1, O = 0 }

for i = 1, 32 do
	B32_VAL[B32:sub(i, i)] = i - 1
end

-- SteamIDs stay decimal strings here (uint64 cdata isn't needed and the check runs without the game).
local function decToBytes(dec)
	local b = { 0, 0, 0, 0, 0, 0, 0, 0 }

	for d in dec:gmatch("%d") do
		local carry = d:byte() - 48

		for i = 8, 1, -1 do
			local v = b[i] * 10 + carry

			b[i], carry = v % 256, math.floor(v / 256)
		end

		if carry > 0 then
			return nil
		end
	end

	return b
end

local function bytesToDec(b)
	local digits = { 0 } -- least significant first

	for _, x in ipairs(b) do
		local carry = x

		for j = 1, #digits do
			local v = digits[j] * 256 + carry

			digits[j], carry = v % 10, math.floor(v / 10)
		end

		while carry > 0 do
			digits[#digits + 1], carry = carry % 10, math.floor(carry / 10)
		end
	end

	return (table.concat(digits):reverse():gsub("^0+(%d)", "%1"))
end

local function checkBytes(plain, n)
	local h = 0

	for _, x in ipairs(plain) do
		h = (h * 131 + x) % 65521
	end

	return n == 1 and { h % 256 } or { math.floor(h / 256), h % 256 }
end

-- key: the host's SteamID (decimal string); secret: 10 hex characters. Nil if either is malformed.
function steam.encodeInvite(key, secret)
	local id = decToBytes(tostring(key))
	local sec = { tostring(secret):match("^" .. ("(%x%x)"):rep(5) .. "$") }

	if not id or #sec ~= 5 then
		return nil
	end

	for i = 1, 5 do
		sec[i] = tonumber(sec[i], 16)
	end

	if id[1] == 0x01 and id[2] == 0x10 and id[3] == 0x00 and id[4] == 0x01 then
		id = { id[5], id[6], id[7], id[8] }
	end

	local plain, out = {}, {}

	for i, x in ipairs(id) do
		plain[i], out[i] = x, (x + sec[(i - 1) % 5 + 1]) % 256
	end

	for i = 1, 5 do
		plain[#plain + 1], out[#out + 1] = sec[i], sec[i]
	end

	for _, x in ipairs(checkBytes(plain, #id == 4 and 1 or 2)) do
		out[#out + 1] = x
	end

	local s, acc, bits = {}, 0, 0

	for _, x in ipairs(out) do
		acc, bits = acc * 256 + x, bits + 8

		while bits >= 5 do
			bits = bits - 5
			local v = math.floor(acc / 2 ^ bits)

			s[#s + 1] = B32:sub(v + 1, v + 1)
			acc = acc - v * 2 ^ bits
		end
	end

	return (table.concat(s):gsub("(....)", "%1-"):sub(1, -2))
end

-- One code (dashes/spaces allowed) -> host key, secret (10 hex); nil if it isn't one or the check fails.
function steam.decodeInvite(text)
	local t = tostring(text or ""):upper():gsub("[%s%-]", "")

	if #t ~= 16 and #t ~= 24 then
		return nil
	end

	local b, acc, bits = {}, 0, 0

	for c in t:gmatch(".") do
		local v = B32_VAL[c]

		if not v then
			return nil
		end

		acc, bits = acc * 32 + v, bits + 5

		if bits >= 8 then
			bits = bits - 8
			local x = math.floor(acc / 2 ^ bits)

			b[#b + 1] = x
			acc = acc - x * 2 ^ bits
		end
	end

	local idLen = #b == 10 and 4 or 8
	local plain, sec = {}, {}

	for i = 1, 5 do
		sec[i] = b[idLen + i]
	end

	for i = 1, idLen do
		plain[i] = (b[i] - sec[(i - 1) % 5 + 1]) % 256
	end

	local id = idLen == 4 and { 0x01, 0x10, 0x00, 0x01, unpack(plain) } or { unpack(plain) }

	for i = 1, 5 do
		plain[#plain + 1] = sec[i]
	end

	for i, x in ipairs(checkBytes(plain, idLen == 4 and 1 or 2)) do
		if b[idLen + 5 + i] ~= x then
			return nil
		end
	end

	return bytesToDec(id), string.format("%02x%02x%02x%02x%02x", unpack(sec))
end

-- Any join text -> host key, secret: a code anywhere in it, else a bare SteamID (old codes, "+coop_join <id>",
-- the rich presence line), which has no secret (nil) and so needs the host's approval.
function steam.parseJoin(text)
	text = tostring(text or "")

	for token in text:gmatch("[%w%-]+") do
		local key, secret = steam.decodeInvite(token)

		if key then
			return key, secret
		end
	end

	local key, secret = steam.decodeInvite(text) -- typed with spaces between the groups

	if key then
		return key, secret
	end

	return text:match("(765%d%d%d%d%d%d%d%d%d%d%d%d%d%d)"), nil
end

-- 5 random bytes as 10 hex characters: RtlGenRandom, or (if that won't load) the RNG mixed with the
-- microsecond timer so two hosts started in the same second still differ.
function steam.newSecret()
	local b = {}
	local ok = ffi and pcall(function()
		local buf = ffi.new("uint8_t[5]")

		assert(ffi.load("advapi32").SystemFunction036(buf, 5) ~= 0)

		for i = 1, 5 do
			b[i] = buf[i - 1]
		end
	end)

	if not ok then
		local t = math.floor(love.timer.getTime() * 1e6)

		for i = 1, 5 do
			b[i] = (love.math.random(0, 255) + math.floor(t / 256 ^ (i - 1))) % 256
		end
	end

	return string.format("%02x%02x%02x%02x%02x", unpack(b))
end

assert(steam.decodeInvite(steam.encodeInvite("76561198000000001", "00ff10a0b7")) == "76561198000000001", "invite code round trip")
assert(select(2, steam.decodeInvite(steam.encodeInvite("76561190000000002", "0123456789"))) == "0123456789", "long code round trip")
assert(steam.decodeInvite("0000-0000-0000-0001") == nil, "a code with a bad check byte is refused")

-- Joining from Steam ("Join Game" in the friends list, or accepting an invite): with the game closed Steam
-- launches it with the "connect" string on the command line; with it open Steam sends that string in
-- GameRichPresenceJoinRequested (337, below). Only the host's ID (and secret, from an invite) is stored here;
-- the join runs from the frame hook. A pasted code works the same way.
local function wantJoin(key, secret, from)
	if key then
		-- Never log the secret: logs get posted in bug reports.
		COOP.log.info("steam: join requested (" .. from .. ") " .. key .. (secret and " with invite code" or ", host must approve"))
		steam.pendingJoin, steam.pendingSecret = key, secret
	end
end

local function wantJoinConnect(connect, from)
	local token = tostring(connect or ""):match("%+coop_join%s+([%w%-]+)")

	if token then
		local key, secret = steam.parseJoin(token)

		wantJoin(key, secret, from)
	end
end

-- A pasted join code: an invite code, or the host's SteamID alone or inside a "+coop_join <id>" string. False if there is none.
function steam.joinCode(text)
	local key, secret = steam.parseJoin(text)

	wantJoin(key, secret, "code")

	return key ~= nil
end

-- Steam invite to one friend, carrying the invite code (with the secret): only that friend sees it, unlike the
-- rich presence line. They join in one go through 337 or the launch command line, like a pasted code.
function steam.inviteFriend(id, code)
	if not steam.available or type(code) ~= "string" then
		return false
	end

	local ok, sent = pcall(function()
		return S.SteamAPI_ISteamFriends_InviteUserToGame(friends, id, "+coop_join " .. code)
	end)

	return ok and sent == true
end

-- 337 with the game open. 0.4.14 removed the 0.4.5 version over LuaJIT aborts (games closing at startup and in
-- the menu while a host kept contacting them). The same hand-built callback, registered from the main menu,
-- took 5900+ Steam -> Lua calls through the game's pump without trouble, JIT on or off (2026-10-20,
-- iv2-harness/cbtest.py). So: registered once the main menu is up, and the body only stores the string.
local JOIN_REQUESTED = 337
local SESSION_REQUEST = 1202 -- P2PSessionRequest_t: someone (friend or not) opens a P2P session with us
local keep = {} -- the callback objects, their vtables and the ffi callbacks must never be collected

-- Non-friends' session requests, for the host's transport (hostAccept). Capped: strangers can't grow it.
steam.sessionRequests = {}

function steam.takeSessionRequests()
	local list = steam.sessionRequests

	steam.sessionRequests = {}

	return list
end

local function registerCallback(id, size, onRun, label)
	pcall(ffi.cdef, [[
		typedef struct { void** vtbl; uint8_t flags; int32_t id; } coop_CCallbackBase;
		void SteamAPI_RegisterCallback(coop_CCallbackBase*, int);
	]])

	local ok, err = pcall(function()
		-- MSVC orders the overloaded Run(param, ioFailure, call) before Run(param).
		local runResult = ffi.cast("void (*)(void*, void*, bool, uint64_t)", function() end)
		local run = ffi.cast("void (*)(void*, void*)", function(_, param) onRun(param) end)
		local sizeFn = ffi.cast("int (*)(void*)", function() return size end)
		local vtbl = ffi.new("void*[3]", runResult, run, sizeFn)
		local cb = ffi.new("coop_CCallbackBase")

		cb.vtbl, cb.id = vtbl, id
		keep[#keep + 1] = { runResult, run, sizeFn, vtbl, cb }
		S.SteamAPI_RegisterCallback(cb, id)
	end)

	COOP.log.info("steam: " .. label .. " callback " .. (ok and "registered" or ("failed: " .. tostring(err))))
end

local function registerCallbacks()
	-- GameRichPresenceJoinRequested_t: uint64 friend, char connect[256]
	registerCallback(JOIN_REQUESTED, 8 + 256, function(param)
		steam.callbackConnect = ffi.string(ffi.cast("const char*", param) + 8)
	end, "join")

	-- P2PSessionRequest_t: uint64 remote. Only stored; the host's transport decides whether to accept.
	registerCallback(SESSION_REQUEST, 8, function(param)
		if #steam.sessionRequests < 16 then
			steam.sessionRequests[#steam.sessionRequests + 1] = ffi.cast("uint64_t*", param)[0]
		end
	end, "session request")
end

if ffi and steam.available then
	local ok, line = pcall(function() return ffi.string(ffi.C.GetCommandLineA()) end)

	if ok then
		wantJoinConnect(line, "launch")
	end

	local t0, registered

	-- The mock has no game pump behind it: its callbacks run from here, outside compiled code.
	local mockPump = steam.mock and function()
		S.SteamAPI_RunCallbacks()
	end

	if mockPump then
		pcall(ffi.cdef, "void SteamAPI_RunCallbacks();")
		COOP.native.G.jit.off(mockPump)
	end

	table.insert(COOP.frameFns, function()
		local G = COOP.native.G
		local session = COOP.net.session
		t0 = t0 or G.love.timer.getTime()

		if not registered and G.mainMenu and G.mainMenu.active then
			registered = true
			registerCallbacks()
		end

		if mockPump and registered then
			mockPump()
		end

		if steam.callbackConnect then
			local connect = steam.callbackConnect
			steam.callbackConnect = nil
			wantJoinConnect(connect, "Steam, game open")
		end

		-- After launch, wait for the main menu to settle. Already in a session: leave it, join next frame.
		if steam.pendingJoin and G.love.timer.getTime() - t0 > 4 then
			if session.role then
				session.leave("joining a friend from Steam")
			else
				local key = steam.pendingJoin
				local secret = steam.pendingSecret
				steam.pendingJoin, steam.pendingSecret = nil, nil
				session.join("steam", key, steam.friendName(steam.id(key)), secret)
			end
		end
	end)
end

function steam.openFriendsOverlay()
	S.SteamAPI_ISteamFriends_ActivateGameOverlay(friends, "Friends")
end

-- Separate cdefs: an export the DLL lacks (the test mock) fails only its own call, inside the pcalls below.
if ffi then
	pcall(ffi.cdef, "void SteamAPI_ISteamFriends_ActivateGameOverlayToUser(void*, const char*, uint64_t);")
	pcall(ffi.cdef, "void SteamAPI_ISteamFriends_ActivateGameOverlayInviteDialog(void*, uint64_t);")
end

-- A player's Steam profile (key: SteamID as a decimal string or uint64): the overlay's profile page, else the
-- profile on steamcommunity.com in the overlay, else (real Steam only, not the mock) the system browser. False when
-- nothing could open it.
function steam.openProfile(key)
	if not steam.available or key == nil or key == "" then
		return false
	end

	key = type(key) == "string" and key or steam.key(key)

	if not key:match("^%d+$") then
		return false
	end

	local ok = pcall(function()
		S.SteamAPI_ISteamFriends_ActivateGameOverlayToUser(friends, "steamid", steam.id(key))
	end)
	local url = "https://steamcommunity.com/profiles/" .. key

	if not ok then
		ok = steam.openWebPage(url)
	end

	if not ok and not steam.mock then
		ok = pcall(COOP.native.G.love.system.openURL, url)
	end

	COOP.log.info("steam: profile " .. key .. (ok and " opened" or " couldn't be opened"))

	return ok and true or false
end

-- Steam's invite dialog. It needs a Steam lobby: with our public listing up (coop/net/lobby.lua) that one, else the
-- friends overlay (pick a friend there, or use the per-friend Invite buttons, which carry the invite code).
function steam.openInviteOverlay()
	if not steam.available then
		return false
	end

	local lobby = COOP.net.lobby
	local id = lobby and lobby.owned and lobby.id
	local ok = id and pcall(function()
		S.SteamAPI_ISteamFriends_ActivateGameOverlayInviteDialog(friends, id)
	end)

	if not ok then
		ok = pcall(steam.openFriendsOverlay)
	end

	return ok and true or false
end

-- A web page in the Steam overlay. False when it can't show (overlay off, no Steam, the test mock): the caller
-- falls back to the system browser.
function steam.openWebPage(url)
	return steam.available and pcall(function()
		--@iv2 start
		local utils = S.SteamAPI_ISteamClient_GetISteamUtils(S.SteamClient(), S.SteamAPI_GetHSteamPipe(), "SteamUtils009")
		--@iv2 end
		--@iv3 start
		local utils = S.SteamAPI_ISteamClient_GetISteamUtils(S.SteamClient(), S.SteamAPI_GetHSteamPipe(), "SteamUtils011")
		--@iv3 end

		assert(utils ~= nil and S.SteamAPI_ISteamUtils_IsOverlayEnabled(utils), "overlay off")
		S.SteamAPI_ISteamFriends_ActivateGameOverlayToWebPage(friends, url, 0)
	end) or false
end

-- Profile pictures. steam.avatar(key or id) -> a LÖVE Image (medium 64x64, small 32x32 if that's all there is), or
-- nil while Steam is still fetching it, when the user has none, or without Steam. Cheap enough to call every frame
-- from a draw: a cache hit is a table lookup. Handles: 0 = none, -1 = loading (a non-friend first needs
-- RequestUserInformation; Steam then downloads it, AvatarImageLoaded we can't receive, so: polling).
steam.AVATAR_RETRY = 0.5 -- s between asks while loading
steam.AVATAR_RECHECK = 10 -- s between handle checks once shown (a changed picture gets a new handle)
steam.AVATAR_MAX = 300 -- cached users (friends lists can be long); past it the cache starts over

local avatars, nAvatars, utils = {}, 0, nil

local function avatarImage(h)
	--@iv2 start
	utils = utils or S.SteamAPI_ISteamClient_GetISteamUtils(S.SteamClient(), S.SteamAPI_GetHSteamPipe(), "SteamUtils009")
	--@iv2 end
	--@iv3 start
	utils = utils or S.SteamAPI_ISteamClient_GetISteamUtils(S.SteamClient(), S.SteamAPI_GetHSteamPipe(), "SteamUtils011")
	--@iv3 end
	assert(utils ~= nil, "no ISteamUtils")

	local w, hh = ffi.new("uint32_t[1]"), ffi.new("uint32_t[1]")

	if not S.SteamAPI_ISteamUtils_GetImageSize(utils, h, w, hh) or w[0] == 0 or w[0] > 256 or hh[0] == 0 or hh[0] > 256 then
		return nil
	end

	local size = w[0] * hh[0] * 4
	local buf = ffi.new("uint8_t[?]", size)

	if not S.SteamAPI_ISteamUtils_GetImageRGBA(utils, h, buf, size) then
		return nil
	end

	local L = COOP.native.G.love
	local img = L.graphics.newImage(L.image.newImageData(w[0], hh[0], "rgba8", ffi.string(buf, size)), { mipmaps = true })

	-- Photos shrunk to ~26-40 px: linear + mipmaps; nearest only when blown up (the game's pixel look).
	img:setFilter("linear", "nearest")
	img:setMipmapFilter("linear")

	return img
end

function steam.avatar(key)
	if not steam.available or key == nil or key == "" then
		return nil
	end

	key = type(key) == "string" and key or steam.key(key)

	local e = avatars[key]
	local now = love.timer.getTime()

	if e and now < e.at then
		return e.img
	end

	if not e then
		if nAvatars >= steam.AVATAR_MAX then
			avatars, nAvatars = {}, 0
		end

		e = { handle = 0 }
		avatars[key], nAvatars = e, nAvatars + 1
	end

	local ok, err = pcall(function()
		local id = steam.id(key)
		local h = S.SteamAPI_ISteamFriends_GetMediumFriendAvatar(friends, id)

		if h == 0 then
			h = S.SteamAPI_ISteamFriends_GetSmallFriendAvatar(friends, id)
		end

		if h == -1 then
			if not e.asked then
				e.asked = true
				S.SteamAPI_ISteamFriends_RequestUserInformation(friends, id, false)
			end

			e.at = now + steam.AVATAR_RETRY

			return
		end

		e.at = now + steam.AVATAR_RECHECK

		if h ~= e.handle then
			e.img = h > 0 and avatarImage(h) or nil
			e.handle = e.img and h or 0 -- a failed read is tried again at the next check
		end
	end)

	if not ok then
		-- A missing export (old Steam) or a bad image: no picture, don't try again soon.
		e.at, e.img = now + 60, nil

		if not steam.avatarError then
			steam.avatarError = tostring(err)
			COOP.log.info("steam: avatars unavailable: " .. steam.avatarError)
		end
	end

	return e.img
end

function steam.send(id, data, reliable, channel)
	local mode = (reliable or #data > steam.UNRELIABLE_MAX) and steam.SEND_RELIABLE or steam.SEND_UNRELIABLE

	return S.SteamAPI_ISteamNetworking_SendP2PPacket(net, id, data, #data, mode, channel or 0)
end

local sizeBuf, gotBuf, senderBuf = ffi.new("uint32_t[1]"), ffi.new("uint32_t[1]"), ffi.new("uint64_t[1]")
local readBuf, readBufSize = nil, 0

-- Next waiting packet: data, sender id, channel; nil when none. Channel 0 first: gameplay never waits for a
-- big transfer, and each channel keeps its own order.
function steam.read()
	local ch

	for c = 0, steam.CHANNELS - 1 do
		if S.SteamAPI_ISteamNetworking_IsP2PPacketAvailable(net, sizeBuf, c) then
			ch = c
			break
		end
	end

	if not ch then
		return nil
	end

	local size = sizeBuf[0]

	if size > readBufSize then
		readBufSize = size
		readBuf = ffi.new("uint8_t[?]", size)
	end

	if not S.SteamAPI_ISteamNetworking_ReadP2PPacket(net, readBuf, size, gotBuf, senderBuf, ch) then
		return nil
	end

	return ffi.string(readBuf, gotBuf[0]), senderBuf[0], ch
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
