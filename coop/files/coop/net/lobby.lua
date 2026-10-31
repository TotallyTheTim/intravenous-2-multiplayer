-- Public games over Steam lobbies (ISteamMatchmaking009). A public host keeps a public lobby tagged mod/ver as its
-- listing; the server browser (coop/menu_browser.lua) searches them worldwide. The lobby is only for finding each
-- other: play still runs over our own P2P to the host (transport.lua), which takes lobby members in alongside friends.
-- Lua gets no Steam callbacks, so the async calls (create, search, join) are polled every frame through
-- ISteamUtils009 IsAPICallCompleted/GetAPICallResult; the game's own pump (steam.RunCallbacks) keeps them moving.

local lobby = {
	TAG = "iv2coop", -- lobby data mod=TAG: the only lobbies this app ID has are ours, but be sure
	TIMEOUT = 20, -- seconds before a Steam call counts as lost
	SYNC_EVERY = 2, -- seconds between host listing refreshes (players, level) and stale lobby checks
	LEAVE_GRACE = 10, -- a lobby member with no session for this long leaves the lobby
	MAX_RESULTS = 50,
	available = false,
	data = {}, -- host: what the lobby data says now (only changed keys are sent again)
}
COOP.net.lobby = lobby

local steam = COOP.net.steam
local ffi = COOP.native and COOP.native.ffi
local S, mm, utils

local LOBBY_PUBLIC = 2 -- k_ELobbyTypePublic
local COMPARE_EQUAL = 0 -- k_ELobbyComparisonEqual
local DISTANCE_WORLDWIDE = 3 -- k_ELobbyDistanceFilterWorldwide
local RESULT_OK = 1 -- k_EResultOK
local ENTER_SUCCESS = 1 -- k_EChatRoomEnterResponseSuccess
local CB_LOBBY_ENTER, CB_LOBBY_MATCH_LIST, CB_LOBBY_CREATED = 504, 510, 513

local ENTER_ERRORS = { [2] = "lobby gone", [3] = "not allowed", [4] = "full", [5] = "error", [6] = "banned", [7] = "limited account",
	[9] = "blocked", [10] = "blocked" }

if ffi and steam.available then
	-- Own cdef and pcall: steam.lua's declarations (SteamClient, the HSteam handles) are reused, never redeclared,
	-- and nothing here can take P2P down with it.
	pcall(ffi.cdef, [[
		typedef struct { int32_t result; uint64_t lobby; } coop_LobbyCreated;
		typedef struct { uint32_t count; } coop_LobbyMatchList;
		typedef struct { uint64_t lobby; uint32_t permissions; bool locked; uint32_t response; } coop_LobbyEnter;
		void* SteamAPI_ISteamClient_GetISteamMatchmaking(void*, int32_t, int32_t, const char*);
		void* SteamAPI_ISteamClient_GetISteamUtils(void*, int32_t, const char*);
		uint64_t SteamAPI_ISteamMatchmaking_CreateLobby(void*, int, int);
		uint64_t SteamAPI_ISteamMatchmaking_JoinLobby(void*, uint64_t);
		void SteamAPI_ISteamMatchmaking_LeaveLobby(void*, uint64_t);
		bool SteamAPI_ISteamMatchmaking_SetLobbyData(void*, uint64_t, const char*, const char*);
		bool SteamAPI_ISteamMatchmaking_SetLobbyMemberLimit(void*, uint64_t, int);
		const char* SteamAPI_ISteamMatchmaking_GetLobbyData(void*, uint64_t, const char*);
		uint64_t SteamAPI_ISteamMatchmaking_GetLobbyOwner(void*, uint64_t);
		int SteamAPI_ISteamMatchmaking_GetNumLobbyMembers(void*, uint64_t);
		uint64_t SteamAPI_ISteamMatchmaking_GetLobbyMemberByIndex(void*, uint64_t, int);
		void SteamAPI_ISteamMatchmaking_AddRequestLobbyListStringFilter(void*, const char*, const char*, int);
		void SteamAPI_ISteamMatchmaking_AddRequestLobbyListDistanceFilter(void*, int);
		void SteamAPI_ISteamMatchmaking_AddRequestLobbyListResultCountFilter(void*, int);
		uint64_t SteamAPI_ISteamMatchmaking_RequestLobbyList(void*);
		uint64_t SteamAPI_ISteamMatchmaking_GetLobbyByIndex(void*, int);
		bool SteamAPI_ISteamUtils_IsAPICallCompleted(void*, uint64_t, bool*);
		bool SteamAPI_ISteamUtils_GetAPICallResult(void*, uint64_t, void*, int, int, bool*);
		const char* SteamAPI_ISteamUtils_GetIPCountry(void*);
	]])

	local ok, err = pcall(function()
		S = ffi.load(steam.mock or "steam_api64") -- the same DLL steam.lua loaded (the mock in test runs)

		local client = S.SteamClient()
		local u, p = S.SteamAPI_GetHSteamUser(), S.SteamAPI_GetHSteamPipe()

		mm = S.SteamAPI_ISteamClient_GetISteamMatchmaking(client, u, p, "SteamMatchMaking009")
		utils = S.SteamAPI_ISteamClient_GetISteamUtils(client, p, "SteamUtils009")
		assert(mm ~= nil and utils ~= nil, "matchmaking interfaces unavailable")
		-- Resolve every export now: a mock built without lobbies fails here, not halfway through a join.
		assert(S.SteamAPI_ISteamMatchmaking_GetLobbyByIndex and S.SteamAPI_ISteamUtils_GetAPICallResult)
	end)

	lobby.available = ok

	if not ok then
		lobby.error = tostring(err)
		COOP.log.info("lobby: public games unavailable: " .. lobby.error)
	end
end

local function now()
	return love.timer.getTime()
end

local function str(p)
	return p ~= nil and ffi.string(p) or ""
end

-- Async Steam calls waiting for their result: { h, ctype, cb, fn, t }. fn(result struct) or fn(nil) on failure.
local calls = {}
local failedBuf = ffi and ffi.new("bool[1]")

local function await(handle, ctype, cbId, fn)
	if handle == 0ULL then -- k_uAPICallInvalid: Steam refused the call outright
		fn(nil)

		return
	end

	calls[#calls + 1] = { h = handle, ctype = ctype, cb = cbId, fn = fn, t = now() }
end

local function poll()
	for i = #calls, 1, -1 do
		local c = calls[i]

		if S.SteamAPI_ISteamUtils_IsAPICallCompleted(utils, c.h, failedBuf) then
			table.remove(calls, i)

			local r = ffi.new(c.ctype)
			local got = S.SteamAPI_ISteamUtils_GetAPICallResult(utils, c.h, r, ffi.sizeof(r), c.cb, failedBuf) and not failedBuf[0]

			COOP.log.guard("lobby result " .. c.cb, c.fn, got and r or nil)
		elseif now() - c.t > lobby.TIMEOUT then
			table.remove(calls, i)
			COOP.log.info("lobby: Steam call " .. c.cb .. " timed out")
			COOP.log.guard("lobby timeout " .. c.cb, c.fn, nil)
		end
	end
end

local function setData(k, v)
	v = tostring(v)

	if lobby.data[k] ~= v and S.SteamAPI_ISteamMatchmaking_SetLobbyData(mm, lobby.id, k, v) then
		lobby.data[k] = v

		-- The member limit follows the host's max, so Steam refuses the extra joiner before the session has to
		-- (pcall: a steam_mock built without it). Untested against real Steam (2026-10-30).
		if k == "max" then
			pcall(function()
				S.SteamAPI_ISteamMatchmaking_SetLobbyMemberLimit(mm, lobby.id, tonumber(v) or COOP.MAX_PLAYERS)
			end)
		end
	end
end

-- Where the host is: the map's name in a level, else the menu. Shown as is to strangers.
function lobby.levelName()
	local w = game.worldObject

	if not w then
		return "Menu"
	end

	local ok, name = pcall(w.getMapName, w)

	return ok and type(name) == "string" and name or "?"
end

-- Host: open (or keep) the public listing. data: extra lobby data (name, ap = "1"/"0" approval, ...).
function lobby.host(maxPlayers, data)
	if not lobby.available then
		return false
	end

	if lobby.id and not lobby.owned then -- still in someone else's lobby from an earlier join
		lobby.close()
	end

	lobby.want = lobby.want or {}

	for k, v in pairs(data or {}) do
		lobby.want[k] = tostring(v)
	end

	if lobby.id or lobby.creating then
		lobby.cancel = false -- hosting again before a cancelled create came back: keep that lobby
		lobby.update(data)

		return true
	end

	local max = COOP.net.session.clampMax(maxPlayers)

	lobby.creating, lobby.cancel, lobby.data = true, false, {}
	await(S.SteamAPI_ISteamMatchmaking_CreateLobby(mm, LOBBY_PUBLIC, max), "coop_LobbyCreated", CB_LOBBY_CREATED, function(r)
		lobby.creating = false

		if not r or r.result ~= RESULT_OK then
			COOP.log.error("lobby: create failed (" .. tostring(r and r.result) .. ")")

			return
		end

		lobby.id, lobby.owned, lobby.joinedAt = r.lobby, true, now()

		if lobby.cancel then -- closed while Steam was still creating it
			lobby.close()

			return
		end

		setData("mod", lobby.TAG)
		setData("ver", COOP.VERSION)
		setData("host", steam.key(steam.me()))
		setData("name", steam.myName())
		setData("cc", str(S.SteamAPI_ISteamUtils_GetIPCountry(utils)))
		setData("max", max)
		setData("ap", "1") -- approval on unless the host's data says otherwise

		for k, v in pairs(lobby.want) do
			setData(k, v)
		end

		COOP.log.info("lobby: public game listed (" .. steam.key(lobby.id) .. ")")
	end)

	return true
end

-- Host: change listing data; only keys whose value changed go to Steam.
function lobby.update(kv)
	lobby.want = lobby.want or {}

	for k, v in pairs(kv or {}) do
		lobby.want[k] = tostring(v)

		if lobby.id and lobby.owned then
			setData(k, v)
		end
	end
end

-- Leave our lobby (host: Steam deletes it once the last member is out; members leave in the sync below).
function lobby.close()
	if lobby.creating then
		lobby.cancel = true
	end

	if lobby.id then
		S.SteamAPI_ISteamMatchmaking_LeaveLobby(mm, lobby.id)
		COOP.log.info("lobby: left " .. steam.key(lobby.id) .. (lobby.owned and " (was hosting)" or ""))
	end

	lobby.id, lobby.owned, lobby.want, lobby.data = nil, nil, nil, {}
end

lobby.leave = lobby.close

-- Untrusted lobby data from strangers: valid UTF-8, length-capped, numbers clamped.
local function readGame(id)
	local function get(k, maxBytes)
		return COOP.net.session.cleanName(str(S.SteamAPI_ISteamMatchmaking_GetLobbyData(mm, id, k)), maxBytes or 32)
	end

	local max = COOP.net.session.clampMax(get("max"))
	local n = tonumber(get("n")) or S.SteamAPI_ISteamMatchmaking_GetNumLobbyMembers(mm, id)

	return {
		id = id,
		hostKey = get("host"):match("^%d+$"),
		name = get("name", 32),
		level = get("level", 40),
		n = math.max(1, math.min(max, n)),
		max = max,
		cc = get("cc", 2):upper(),
		approval = get("ap") ~= "0",
		ver = get("ver"),
	}
end

-- Search: cb(list) with games of this mod version, own lobby left out; cb(nil, reason) on failure. A newer search
-- replaces an older one's callback.
function lobby.list(cb)
	if not lobby.available then
		cb(nil, "Steam unavailable")

		return
	end

	local token = {}

	lobby.listToken = token
	S.SteamAPI_ISteamMatchmaking_AddRequestLobbyListStringFilter(mm, "mod", lobby.TAG, COMPARE_EQUAL)
	S.SteamAPI_ISteamMatchmaking_AddRequestLobbyListStringFilter(mm, "ver", COOP.VERSION, COMPARE_EQUAL)
	S.SteamAPI_ISteamMatchmaking_AddRequestLobbyListDistanceFilter(mm, DISTANCE_WORLDWIDE)
	S.SteamAPI_ISteamMatchmaking_AddRequestLobbyListResultCountFilter(mm, lobby.MAX_RESULTS)
	await(S.SteamAPI_ISteamMatchmaking_RequestLobbyList(mm), "coop_LobbyMatchList", CB_LOBBY_MATCH_LIST, function(r)
		if lobby.listToken ~= token then
			return
		end

		if not r then
			cb(nil, "Steam search failed")

			return
		end

		local list, myKey = {}, steam.key(steam.me())

		for i = 0, math.min(r.count, lobby.MAX_RESULTS) - 1 do
			local g = readGame(S.SteamAPI_ISteamMatchmaking_GetLobbyByIndex(mm, i))

			-- Re-checked here too: the version gate must hold even if Steam's filter didn't.
			if g.hostKey and g.hostKey ~= myKey and g.ver == COOP.VERSION then
				list[#list + 1] = g
			end
		end

		table.sort(list, function(a, b)
			if (a.n < a.max) ~= (b.n < b.max) then
				return a.n < a.max
			end

			return a.name:lower() < b.name:lower()
		end)

		cb(list)
	end)
end

-- Enter a listed lobby: cb(true, hostKey) with the lobby owner's SteamID key (connect to that over P2P), or
-- cb(false, reason).
function lobby.join(id, cb)
	if not lobby.available then
		cb(false, "Steam unavailable")

		return
	end

	lobby.close()
	await(S.SteamAPI_ISteamMatchmaking_JoinLobby(mm, id), "coop_LobbyEnter", CB_LOBBY_ENTER, function(r)
		if not r or r.response ~= ENTER_SUCCESS then
			cb(false, r and (ENTER_ERRORS[r.response] or tostring(r.response)) or "no answer from Steam")

			return
		end

		lobby.id, lobby.owned, lobby.joinedAt = r.lobby, false, now()

		-- The owner, not the "host" data: Steam hands a lobby to a member when its owner leaves, so the
		-- data can name someone who is gone.
		local owner = S.SteamAPI_ISteamMatchmaking_GetLobbyOwner(mm, r.lobby)

		if owner == 0ULL or owner == steam.me() then
			lobby.close()
			cb(false, "lobby gone")

			return
		end

		COOP.log.info("lobby: joined " .. steam.key(r.lobby) .. ", host " .. steam.key(owner))
		cb(true, steam.key(owner))
	end)
end

-- SteamIDs (uint64) in our current lobby, us included.
function lobby.members()
	local list = {}

	if lobby.id then
		for i = 0, S.SteamAPI_ISteamMatchmaking_GetNumLobbyMembers(mm, lobby.id) - 1 do
			list[#list + 1] = S.SteamAPI_ISteamMatchmaking_GetLobbyMemberByIndex(mm, lobby.id, i)
		end
	end

	return list
end

-- Host: is this SteamID key in our lobby (so a stranger's P2P session may be accepted)?
function lobby.isMember(key)
	if not (lobby.id and lobby.owned) then
		return false
	end

	for _, id in ipairs(lobby.members()) do
		if steam.key(id) == key then
			return true
		end
	end

	return false
end

-- Keeps the listing honest without session hooks: players and level follow the session, and the lobby goes once
-- its session does (host stopped hosting, member's join ended or failed).
local lastSync = 0

local function sync()
	local session = COOP.net.session
	local t = now()

	if t - lastSync < lobby.SYNC_EVERY then
		return
	end

	lastSync = t

	if lobby.owned then
		if session.role ~= "host" then
			lobby.close()

			return
		end

		local n = 0

		for _ in pairs(session.roster) do
			n = n + 1
		end

		lobby.update({ n = n, max = session.maxPlayers, level = lobby.levelName() })
	elseif lobby.id then
		local owner = S.SteamAPI_ISteamMatchmaking_GetLobbyOwner(mm, lobby.id)

		if owner == steam.me() or (session.role ~= "client" and t - lobby.joinedAt > lobby.LEAVE_GRACE) then
			lobby.close()
		end
	end
end

if lobby.available then
	table.insert(COOP.frameFns, function()
		COOP.log.guard("lobby", function()
			if #calls > 0 then
				poll()
			end

			if lobby.id then
				sync()
			end
		end)
	end)
end
