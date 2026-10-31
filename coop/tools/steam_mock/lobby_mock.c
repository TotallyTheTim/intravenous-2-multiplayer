/* Lobby half of the Steam mock: the ISteamMatchmaking009 / ISteamUtils009 calls coop/net/lobby.lua makes (public
 * server browser). Not built on its own: steam_mock.c ends with #include "lobby_mock.c", so this shares its
 * registry folder (%TEMP%\coop_steam_mock), identity and log.
 *
 * A lobby is lobby_<id>.txt, written only by its owner: "owner <ownerId> <pid> <max> <type>" then "key\tvalue"
 * lines. A member other than the owner is lmem_<lobbyId>_<memberId>.txt holding its pid. A dead pid counts as
 * gone (no cleanup on crash needed). When the owner leaves the lobby goes with it (real Steam hands it to a member
 * instead; lobby.lua handles both).
 * Async calls complete at once: the result waits in a table until GetAPICallResult takes it. */

#define LOBBY_MAX_DATA 32
#define LOBBY_MAX_RESULTS 64
#define LOBBY_MAX_MEMBERS 16

typedef struct { char k[64]; char v[256]; } LobbyKV;

typedef struct {
	uint64_t id; /* 0: not owning a lobby */
	int max, type, n;
	LobbyKV kv[LOBBY_MAX_DATA];
} OwnedLobby;

typedef struct { uint64_t handle; int cb; int size; uint8_t data[32]; } CallResult;

static OwnedLobby owned;
static uint64_t joinedLobby;
static CallResult results[16];
static uint64_t nextCall = 1, lobbyCounter;
static LobbyKV filters[8];
static int nFilters, resultCap = LOBBY_MAX_RESULTS;
static uint64_t found[LOBBY_MAX_RESULTS];
static int nFound;
static uint64_t members[LOBBY_MAX_MEMBERS];
static char lobbyBuf[256], countryBuf[8];

static uint64_t pushResult(int cb, const void *d, int size) {
	for (int i = 0; i < 16; i++) {
		if (!results[i].handle) {
			results[i].handle = nextCall++;
			results[i].cb = cb;
			results[i].size = size;
			memcpy(results[i].data, d, size);
			return results[i].handle;
		}
	}
	return 0;
}

static void lobbyPath(char *out, uint64_t id) { snprintf(out, MAX_PATH, "%s\\lobby_%llu.txt", regDir, (unsigned long long)id); }

static void memberPath(char *out, uint64_t lobby, uint64_t member) {
	snprintf(out, MAX_PATH, "%s\\lmem_%llu_%llu.txt", regDir, (unsigned long long)lobby, (unsigned long long)member);
}

static void writeOwned(void) {
	char path[MAX_PATH];
	lobbyPath(path, owned.id);
	FILE *f = fopen(path, "w");
	if (!f) return;
	fprintf(f, "owner %llu %lu %d %d\n", (unsigned long long)myId, (unsigned long)GetCurrentProcessId(), owned.max, owned.type);
	for (int i = 0; i < owned.n; i++) fprintf(f, "%s\t%s\n", owned.kv[i].k, owned.kv[i].v);
	fclose(f);
}

/* Reads a lobby file: owner (0 if gone), and the value of key into lobbyBuf if key is given. */
static uint64_t readLobby(uint64_t id, const char *key, int *max, int *type) {
	char path[MAX_PATH], line[400];
	lobbyPath(path, id);
	lobbyBuf[0] = 0;
	FILE *f = fopen(path, "r");
	if (!f) return 0;
	unsigned long long owner = 0;
	unsigned long pid = 0;
	int mx = 0, ty = 0;
	if (!fgets(line, sizeof line, f) || sscanf(line, "owner %llu %lu %d %d", &owner, &pid, &mx, &ty) != 4 || !pidAlive((DWORD)pid)) {
		fclose(f);
		return 0;
	}
	while (key && fgets(line, sizeof line, f)) {
		char *tab = strchr(line, '\t');
		if (!tab) continue;
		*tab = 0;
		if (strcmp(line, key) == 0) {
			strncpy(lobbyBuf, tab + 1, sizeof lobbyBuf - 1);
			lobbyBuf[sizeof lobbyBuf - 1] = 0;
			lobbyBuf[strcspn(lobbyBuf, "\r\n")] = 0;
			break;
		}
	}
	fclose(f);
	if (max) *max = mx;
	if (type) *type = ty;
	return owner;
}

/* Owner first, then live members; fills members[]. */
static int scanMembers(uint64_t lobby) {
	uint64_t owner = readLobby(lobby, NULL, NULL, NULL);
	if (!owner) return 0;
	int n = 0;
	members[n++] = owner;
	char pat[MAX_PATH];
	snprintf(pat, sizeof pat, "%s\\lmem_%llu_*.txt", regDir, (unsigned long long)lobby);
	WIN32_FIND_DATAA fd;
	HANDLE h = FindFirstFileA(pat, &fd);
	if (h == INVALID_HANDLE_VALUE) return n;
	do {
		const char *us = strrchr(fd.cFileName, '_');
		uint64_t m = us ? _strtoui64(us + 1, NULL, 10) : 0;
		char path[MAX_PATH];
		memberPath(path, lobby, m);
		FILE *f = fopen(path, "r");
		unsigned long pid = 0;
		if (f) {
			if (fscanf(f, "%lu", &pid) != 1) pid = 0;
			fclose(f);
		}
		if (m && m != owner && pid && pidAlive((DWORD)pid) && n < LOBBY_MAX_MEMBERS) members[n++] = m;
	} while (FindNextFileA(h, &fd));
	FindClose(h);
	return n;
}

EXPORT void *SteamAPI_ISteamClient_GetISteamMatchmaking(void *c, int32_t u, int32_t p, const char *v) { init(); return &dummy; }
EXPORT void *SteamAPI_ISteamClient_GetISteamUtils(void *c, int32_t p, const char *v) { init(); return &dummy; }

EXPORT uint64_t SteamAPI_ISteamMatchmaking_CreateLobby(void *self, int type, int max) {
	init();
	struct { int32_t result; uint64_t lobby; } r = { 1, 0 };
	memset(&owned, 0, sizeof owned);
	owned.id = 0x0186000000000000ULL | ((myId & 0xFFFFFFULL) << 16) | (++lobbyCounter & 0xFFFF);
	owned.max = max;
	owned.type = type;
	writeOwned();
	r.lobby = owned.id;
	mlog("lobby created %llu type=%d max=%d", (unsigned long long)owned.id, type, max);
	return pushResult(513, &r, sizeof r);
}

EXPORT bool SteamAPI_ISteamMatchmaking_SetLobbyMemberLimit(void *self, uint64_t id, int max) {
	if (!owned.id || id != owned.id) return false;
	owned.max = max;
	writeOwned();
	mlog("lobby member limit %d", max);
	return true;
}

EXPORT bool SteamAPI_ISteamMatchmaking_SetLobbyData(void *self, uint64_t id, const char *k, const char *v) {
	if (!owned.id || id != owned.id || strchr(k, '\t') || strchr(v, '\n')) return false;
	int i = 0;
	while (i < owned.n && strcmp(owned.kv[i].k, k) != 0) i++;
	if (i == owned.n) {
		if (owned.n == LOBBY_MAX_DATA) return false;
		owned.n++;
	}
	strncpy(owned.kv[i].k, k, sizeof owned.kv[i].k - 1);
	strncpy(owned.kv[i].v, v, sizeof owned.kv[i].v - 1);
	writeOwned();
	return true;
}

EXPORT const char *SteamAPI_ISteamMatchmaking_GetLobbyData(void *self, uint64_t id, const char *k) {
	init();
	readLobby(id, k, NULL, NULL);
	return lobbyBuf;
}

EXPORT uint64_t SteamAPI_ISteamMatchmaking_GetLobbyOwner(void *self, uint64_t id) { init(); return readLobby(id, NULL, NULL, NULL); }
EXPORT int SteamAPI_ISteamMatchmaking_GetNumLobbyMembers(void *self, uint64_t id) { init(); return scanMembers(id); }

EXPORT uint64_t SteamAPI_ISteamMatchmaking_GetLobbyMemberByIndex(void *self, uint64_t id, int i) {
	int n = scanMembers(id);
	return i >= 0 && i < n ? members[i] : 0;
}

EXPORT uint64_t SteamAPI_ISteamMatchmaking_JoinLobby(void *self, uint64_t id) {
	init();
	struct { uint64_t lobby; uint32_t permissions; bool locked; uint32_t response; } r = { id, 0, false, 2 };
	int max = 0;
	if (readLobby(id, NULL, &max, NULL)) {
		if (scanMembers(id) >= max) {
			r.response = 4; /* full */
		} else {
			char path[MAX_PATH];
			memberPath(path, id, myId);
			FILE *f = fopen(path, "w");
			if (f) {
				fprintf(f, "%lu\n", (unsigned long)GetCurrentProcessId());
				fclose(f);
				joinedLobby = id;
				r.response = 1;
			}
		}
	}
	mlog("join lobby %llu -> %u", (unsigned long long)id, r.response);
	return pushResult(504, &r, sizeof r);
}

EXPORT void SteamAPI_ISteamMatchmaking_LeaveLobby(void *self, uint64_t id) {
	char path[MAX_PATH];
	if (owned.id && id == owned.id) {
		lobbyPath(path, id);
		DeleteFileA(path);
		owned.id = 0;
	}
	memberPath(path, id, myId);
	DeleteFileA(path);
	if (joinedLobby == id) joinedLobby = 0;
	mlog("left lobby %llu", (unsigned long long)id);
}

EXPORT void SteamAPI_ISteamMatchmaking_AddRequestLobbyListStringFilter(void *self, const char *k, const char *v, int cmp) {
	if (nFilters < 8 && cmp == 0) { /* only k_ELobbyComparisonEqual is mocked */
		strncpy(filters[nFilters].k, k, sizeof filters[0].k - 1);
		strncpy(filters[nFilters].v, v, sizeof filters[0].v - 1);
		nFilters++;
	}
}

EXPORT void SteamAPI_ISteamMatchmaking_AddRequestLobbyListDistanceFilter(void *self, int d) {}

EXPORT void SteamAPI_ISteamMatchmaking_AddRequestLobbyListResultCountFilter(void *self, int n) {
	resultCap = n > 0 && n < LOBBY_MAX_RESULTS ? n : LOBBY_MAX_RESULTS;
}

/* Public lobbies (type 2) with a live owner whose data matches every filter. Filters reset, as on Steam. */
EXPORT uint64_t SteamAPI_ISteamMatchmaking_RequestLobbyList(void *self) {
	init();
	nFound = 0;
	char pat[MAX_PATH];
	snprintf(pat, sizeof pat, "%s\\lobby_*.txt", regDir);
	WIN32_FIND_DATAA fd;
	HANDLE h = FindFirstFileA(pat, &fd);
	if (h != INVALID_HANDLE_VALUE) {
		do {
			uint64_t id = _strtoui64(fd.cFileName + 6, NULL, 10);
			int type = 0, ok;
			if (!id || !readLobby(id, NULL, NULL, &type) || type != 2) continue;
			ok = 1;
			for (int i = 0; i < nFilters && ok; i++) {
				readLobby(id, filters[i].k, NULL, NULL);
				ok = strcmp(lobbyBuf, filters[i].v) == 0;
			}
			if (ok && nFound < resultCap) found[nFound++] = id;
		} while (FindNextFileA(h, &fd));
		FindClose(h);
	}
	nFilters = 0;
	resultCap = LOBBY_MAX_RESULTS;
	uint32_t count = (uint32_t)nFound;
	mlog("lobby list: %u", count);
	return pushResult(510, &count, sizeof count);
}

EXPORT uint64_t SteamAPI_ISteamMatchmaking_GetLobbyByIndex(void *self, int i) { return i >= 0 && i < nFound ? found[i] : 0; }

EXPORT bool SteamAPI_ISteamUtils_IsAPICallCompleted(void *self, uint64_t h, bool *failed) {
	for (int i = 0; i < 16; i++) {
		if (results[i].handle == h) {
			if (failed) *failed = false;
			return true;
		}
	}
	if (failed) *failed = true;
	return false;
}

EXPORT bool SteamAPI_ISteamUtils_GetAPICallResult(void *self, uint64_t h, void *out, int size, int cb, bool *failed) {
	for (int i = 0; i < 16; i++) {
		if (results[i].handle == h) {
			bool ok = results[i].cb == cb && size >= results[i].size;
			if (ok) memcpy(out, results[i].data, results[i].size);
			if (failed) *failed = !ok;
			results[i].handle = 0;
			return ok;
		}
	}
	if (failed) *failed = true;
	return false;
}

/* COOP_MOCK_COUNTRY overrides the default "NL" (two letters, like Steam). */
EXPORT const char *SteamAPI_ISteamUtils_GetIPCountry(void *self) {
	if (!GetEnvironmentVariableA("COOP_MOCK_COUNTRY", countryBuf, sizeof countryBuf)) strcpy(countryBuf, "NL");
	return countryBuf;
}
