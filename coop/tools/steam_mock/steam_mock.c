/* Test stand-in for the Steam flat-API functions coop/net/steam.lua calls (legacy ISteamNetworking P2P,
 * friends, rich presence). Lets two game instances on one PC talk over the "steam" transport without two Steam
 * accounts: the mod loads this instead of steam_api64 when COOP_STEAM_MOCK=<path to this dll> is set. The game's
 * own Steam stays real. Never shipped (tools/, not files/).
 *
 * Identity, from the environment of each game process:
 *   COOP_MOCK_STEAM_ID   SteamID (decimal uint64), default 76561190000000000 + pid
 *   COOP_MOCK_NAME       persona name, default "Mock<pid>"
 *   COOP_MOCK_INVISIBLE  1 = Steam status Invisible: friends don't see this user in a game
 *   COOP_MOCK_STRANGERS  1 = no friends at all (read on every call, so a running game can switch it with
 *                        SetEnvironmentVariableA): joins then go the non-friend way, P2PSessionRequest (1202)
 *   COOP_MOCK_CH1_DELAY_MS  packets received on channel 1+ become readable this much later: the mod's bulk channel
 *                        (world snapshots) then arrives after channel-0 traffic sent behind it, as on real Steam
 *
 * Friends: every other running instance registered in %TEMP%\coop_steam_mock (one file per user: pid, port,
 * invisible, name). Packets: framed over localhost TCP, ordered and lossless (lag/loss is the mod's own netSim).
 * Real Steam rules kept: a stranger's first packets wait until AcceptP2PSessionWithUser (sending to someone
 * accepts them too), and meanwhile GetP2PSessionState shows "connecting"; unreliable packets from a stranger are
 * dropped; unreliable sends over 1200 bytes fail.
 *
 * Build: build.bat (MSVC x64). No threads: every exported call pumps the sockets. */
#define WIN32_LEAN_AND_MEAN
#define _CRT_SECURE_NO_WARNINGS
#include <winsock2.h>
#include <ws2tcpip.h>
#include <windows.h>
#include <stdarg.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#pragma comment(lib, "ws2_32.lib")

#define EXPORT __declspec(dllexport)
#define APP_ID 2608270u
#define UNRELIABLE_MAX 1200u
#define MAX_PEERS 16
#define MAX_FRIENDS 16

typedef struct { uint64_t gameID; uint32_t ip; uint16_t port; uint16_t qport; uint64_t lobby; } FriendGameInfo;
typedef struct { uint8_t active, connecting, error, relay; int32_t bytesQueued, packetsQueued; uint32_t ip; uint16_t port; } P2PState;

typedef struct { uint8_t *p; size_t len, cap; } Buf;

typedef struct {
	SOCKET s;
	uint64_t id; /* 0 until its hello frame arrived */
	Buf rx, tx;
} Peer;

typedef struct Packet {
	uint64_t from;
	int ch;
	DWORD readyAt; /* GetTickCount: channel 1+ held back by COOP_MOCK_CH1_DELAY_MS */
	uint32_t len;
	uint8_t *data;
	struct Packet *next;
} Packet;

static int inited;
static uint64_t myId;
static char myName[64];
static int invisible;
static DWORD ch1Delay;
static SOCKET listener = INVALID_SOCKET;
static char regDir[MAX_PATH], regFile[MAX_PATH];
static Peer peers[MAX_PEERS];
static Packet *qHead, *qTail;
static uint64_t accepted[MAX_PEERS * 2];
static int nAccepted;
static uint64_t friendIds[MAX_FRIENDS];
static char friendNames[MAX_FRIENDS][64];
static int friendInvisible[MAX_FRIENDS], nFriends;
static char nameBuf[64];
static FILE *mockLog;
static uint64_t sessionRequests[16]; /* non-accepted senders waiting for their 1202 in RunCallbacks */
static int nSessionRequests;

static int strangersMode(void) {
	char v[4];
	return GetEnvironmentVariableA("COOP_MOCK_STRANGERS", v, sizeof v) && v[0] == '1';
}

static void mlog(const char *fmt, ...) {
	if (!mockLog) return;
	va_list ap;
	va_start(ap, fmt);
	vfprintf(mockLog, fmt, ap);
	va_end(ap);
	fputc('\n', mockLog);
	fflush(mockLog);
}

static void bufPush(Buf *b, const void *d, size_t n) {
	if (b->len + n > b->cap) {
		size_t c = b->cap ? b->cap : 4096;
		while (c < b->len + n) c *= 2;
		b->p = realloc(b->p, c);
		b->cap = c;
	}
	memcpy(b->p + b->len, d, n);
	b->len += n;
}

static void bufTake(Buf *b, size_t n) {
	memmove(b->p, b->p + n, b->len - n);
	b->len -= n;
}

static int isAccepted(uint64_t id) {
	for (int i = 0; i < nAccepted; i++)
		if (accepted[i] == id) return 1;
	return 0;
}

static void accept_(uint64_t id) {
	if (!isAccepted(id) && nAccepted < (int)(sizeof accepted / sizeof *accepted)) accepted[nAccepted++] = id;
}

static void nonblocking(SOCKET s) {
	u_long on = 1;
	ioctlsocket(s, FIONBIO, &on);
	int nd = 1;
	setsockopt(s, IPPROTO_TCP, TCP_NODELAY, (const char *)&nd, sizeof nd);
}

static Peer *addPeer(SOCKET s, uint64_t id) {
	for (int i = 0; i < MAX_PEERS; i++) {
		if (peers[i].s == INVALID_SOCKET) {
			peers[i].s = s;
			peers[i].id = id;
			peers[i].rx.len = peers[i].tx.len = 0;
			return &peers[i];
		}
	}
	closesocket(s);
	return NULL;
}

static void dropPeer(Peer *p) {
	mlog("peer %llu gone", (unsigned long long)p->id);
	closesocket(p->s);
	p->s = INVALID_SOCKET;
	p->id = 0;
	p->rx.len = p->tx.len = 0;
}

static Peer *findPeer(uint64_t id) {
	for (int i = 0; i < MAX_PEERS; i++)
		if (peers[i].s != INVALID_SOCKET && peers[i].id == id) return &peers[i];
	return NULL;
}

static int pidAlive(DWORD pid) {
	HANDLE h = OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, FALSE, pid);
	DWORD code = 0;
	int alive = h && GetExitCodeProcess(h, &code) && code == STILL_ACTIVE;
	if (h) CloseHandle(h);
	return alive;
}

/* One registry entry: "pid port invisible name". */
static int readEntry(uint64_t id, DWORD *pid, int *port, int *inv, char *name) {
	char path[MAX_PATH];
	snprintf(path, sizeof path, "%s\\%llu.txt", regDir, (unsigned long long)id);
	FILE *f = fopen(path, "r");
	if (!f) return 0;
	unsigned long upid = 0;
	char nm[64] = "";
	int ok = fscanf(f, "%lu %d %d %63[^\n]", &upid, port, inv, nm) >= 3;
	fclose(f);
	if (!ok || !pidAlive((DWORD)upid)) return 0;
	if (pid) *pid = (DWORD)upid;
	if (name) strcpy(name, nm);
	return 1;
}

static void init(void) {
	if (inited) return;
	inited = 1;
	for (int i = 0; i < MAX_PEERS; i++) peers[i].s = INVALID_SOCKET;

	char v[128];
	DWORD pid = GetCurrentProcessId();
	myId = GetEnvironmentVariableA("COOP_MOCK_STEAM_ID", v, sizeof v) ? _strtoui64(v, NULL, 10) : 76561190000000000ULL + pid;
	if (!GetEnvironmentVariableA("COOP_MOCK_NAME", myName, sizeof myName)) snprintf(myName, sizeof myName, "Mock%lu", (unsigned long)pid);
	invisible = GetEnvironmentVariableA("COOP_MOCK_INVISIBLE", v, sizeof v) && v[0] == '1';
	ch1Delay = GetEnvironmentVariableA("COOP_MOCK_CH1_DELAY_MS", v, sizeof v) ? (DWORD)strtoul(v, NULL, 10) : 0;

	char tmp[MAX_PATH];
	GetTempPathA(sizeof tmp, tmp);
	snprintf(regDir, sizeof regDir, "%scoop_steam_mock", tmp);
	CreateDirectoryA(regDir, NULL);
	snprintf(regFile, sizeof regFile, "%s\\%llu.txt", regDir, (unsigned long long)myId);

	char lp[MAX_PATH];
	snprintf(lp, sizeof lp, "%s\\log_%llu.txt", regDir, (unsigned long long)myId);
	mockLog = fopen(lp, "w");

	WSADATA w;
	WSAStartup(MAKEWORD(2, 2), &w);
	listener = socket(AF_INET, SOCK_STREAM, IPPROTO_TCP);
	struct sockaddr_in a = { 0 };
	a.sin_family = AF_INET;
	a.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
	a.sin_port = 0;
	bind(listener, (struct sockaddr *)&a, sizeof a);
	listen(listener, 8);
	int alen = sizeof a;
	getsockname(listener, (struct sockaddr *)&a, &alen);
	nonblocking(listener);

	FILE *f = fopen(regFile, "w");
	if (f) {
		fprintf(f, "%lu %d %d %s\n", (unsigned long)pid, ntohs(a.sin_port), invisible, myName);
		fclose(f);
	}
	mlog("mock up: id=%llu name=%s port=%d invisible=%d", (unsigned long long)myId, myName, ntohs(a.sin_port), invisible);
}

static void enqueue(uint64_t from, int ch, const uint8_t *d, uint32_t n) {
	Packet *p = malloc(sizeof *p);
	p->from = from;
	p->ch = ch;
	p->readyAt = GetTickCount() + (ch > 0 ? ch1Delay : 0);
	p->len = n;
	p->data = malloc(n ? n : 1);
	memcpy(p->data, d, n);
	p->next = NULL;
	if (qTail) qTail->next = p; else qHead = p;
	qTail = p;
}

/* Frames: 'H' u64 id | 'D' u8 reliable u8 channel u32 len bytes. */
static void parse(Peer *p) {
	for (;;) {
		if (p->rx.len < 1) return;
		uint8_t t = p->rx.p[0];
		if (t == 'H') {
			if (p->rx.len < 9) return;
			memcpy(&p->id, p->rx.p + 1, 8);
			mlog("hello from %llu", (unsigned long long)p->id);
			bufTake(&p->rx, 9);
		} else if (t == 'D') {
			if (p->rx.len < 7) return;
			uint32_t n;
			memcpy(&n, p->rx.p + 3, 4);
			if (p->rx.len < 7 + (size_t)n) return;
			int reliable = p->rx.p[1], ch = p->rx.p[2];
			/* Steam: a stranger's unreliable packets are dropped until a session exists; reliable ones wait. */
			if (reliable || isAccepted(p->id)) enqueue(p->id, ch, p->rx.p + 7, n);
			/* Steam: a sender we haven't accepted raises P2PSessionRequest_t (1202). Once per sender until fired. */
			if (!isAccepted(p->id)) {
				int queued = 0;
				for (int i = 0; i < nSessionRequests; i++) queued |= sessionRequests[i] == p->id;
				if (!queued && nSessionRequests < 16) sessionRequests[nSessionRequests++] = p->id;
			}
			bufTake(&p->rx, 7 + (size_t)n);
		} else {
			mlog("bad frame %d from %llu", t, (unsigned long long)p->id);
			dropPeer(p);
			return;
		}
	}
}

static void pump(void) {
	init();
	for (;;) {
		SOCKET s = accept(listener, NULL, NULL);
		if (s == INVALID_SOCKET) break;
		nonblocking(s);
		addPeer(s, 0);
	}
	uint8_t tmp[65536];
	for (int i = 0; i < MAX_PEERS; i++) {
		Peer *p = &peers[i];
		if (p->s == INVALID_SOCKET) continue;
		while (p->tx.len) {
			int n = send(p->s, (const char *)p->tx.p, (int)(p->tx.len > 65536 ? 65536 : p->tx.len), 0);
			if (n <= 0) break;
			bufTake(&p->tx, (size_t)n);
		}
		for (;;) {
			int n = recv(p->s, (char *)tmp, sizeof tmp, 0);
			if (n > 0) { bufPush(&p->rx, tmp, (size_t)n); continue; }
			if (n == 0 || WSAGetLastError() != WSAEWOULDBLOCK) { parse(p); dropPeer(p); }
			break;
		}
		if (p->s != INVALID_SOCKET) parse(p);
	}
}

static Peer *connectTo(uint64_t id) {
	Peer *p = findPeer(id);
	if (p) return p;
	int port = 0, inv = 0;
	if (!readEntry(id, NULL, &port, &inv, NULL) || !port) return NULL;
	SOCKET s = socket(AF_INET, SOCK_STREAM, IPPROTO_TCP);
	struct sockaddr_in a = { 0 };
	a.sin_family = AF_INET;
	a.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
	a.sin_port = htons((u_short)port);
	if (connect(s, (struct sockaddr *)&a, sizeof a) != 0) {
		closesocket(s);
		return NULL;
	}
	nonblocking(s);
	p = addPeer(s, id);
	if (p) {
		uint8_t h[9] = { 'H' };
		memcpy(h + 1, &myId, 8);
		bufPush(&p->tx, h, 9);
		mlog("connected to %llu", (unsigned long long)id);
	}
	return p;
}

static void scanFriends(void) {
	nFriends = 0;
	if (strangersMode()) return;
	char pat[MAX_PATH];
	snprintf(pat, sizeof pat, "%s\\*.txt", regDir);
	WIN32_FIND_DATAA fd;
	HANDLE h = FindFirstFileA(pat, &fd);
	if (h == INVALID_HANDLE_VALUE) return;
	do {
		if (strncmp(fd.cFileName, "log_", 4) == 0) continue;
		uint64_t id = _strtoui64(fd.cFileName, NULL, 10);
		int port, inv;
		char nm[64];
		if (id && id != myId && nFriends < MAX_FRIENDS && readEntry(id, NULL, &port, &inv, nm)) {
			friendIds[nFriends] = id;
			friendInvisible[nFriends] = inv;
			strcpy(friendNames[nFriends], nm);
			nFriends++;
		}
	} while (FindNextFileA(h, &fd));
	FindClose(h);
}

static int dummy;

EXPORT void *SteamClient(void) { init(); return &dummy; }
EXPORT int32_t SteamAPI_GetHSteamUser(void) { return 1; }
EXPORT int32_t SteamAPI_GetHSteamPipe(void) { return 1; }
EXPORT void *SteamAPI_ISteamClient_GetISteamUser(void *c, int32_t u, int32_t p, const char *v) { return &dummy; }
EXPORT void *SteamAPI_ISteamClient_GetISteamFriends(void *c, int32_t u, int32_t p, const char *v) { return &dummy; }
EXPORT void *SteamAPI_ISteamClient_GetISteamNetworking(void *c, int32_t u, int32_t p, const char *v) { return &dummy; }

EXPORT uint64_t SteamAPI_ISteamUser_GetSteamID(void *self) { init(); return myId; }
EXPORT const char *SteamAPI_ISteamFriends_GetPersonaName(void *self) { init(); return myName; }

EXPORT int SteamAPI_ISteamFriends_GetFriendCount(void *self, int flags) { init(); scanFriends(); return nFriends; }

EXPORT uint64_t SteamAPI_ISteamFriends_GetFriendByIndex(void *self, int i, int flags) {
	return i >= 0 && i < nFriends ? friendIds[i] : 0;
}

EXPORT bool SteamAPI_ISteamFriends_GetFriendGamePlayed(void *self, uint64_t id, FriendGameInfo *out) {
	init();
	int port, inv;
	if (!readEntry(id, NULL, &port, &inv, NULL) || inv || strangersMode()) return false; /* Invisible hides the game, as on Steam */
	memset(out, 0, sizeof *out);
	out->gameID = APP_ID;
	return true;
}

EXPORT const char *SteamAPI_ISteamFriends_GetFriendPersonaName(void *self, uint64_t id) {
	init();
	int port, inv;
	if (!readEntry(id, NULL, &port, &inv, nameBuf)) strcpy(nameBuf, "[unknown]");
	return nameBuf;
}

EXPORT void SteamAPI_ISteamFriends_ActivateGameOverlay(void *self, const char *dialog) { mlog("overlay %s", dialog); }
/* A Steam invite: the friend gets GameRichPresenceJoinRequested (337) with this connect string, as when they
 * accept it with the game open. Written to their join file, which their RunCallbacks fires. */
EXPORT bool SteamAPI_ISteamFriends_InviteUserToGame(void *self, uint64_t id, const char *connect) {
	init();
	int port, inv;
	if (!readEntry(id, NULL, &port, &inv, NULL)) return false;
	char path[MAX_PATH];
	snprintf(path, sizeof path, "%s\\join_%llu.txt", regDir, (unsigned long long)id);
	FILE *f = fopen(path, "w");
	if (!f) return false;
	fprintf(f, "%s\n", connect);
	fclose(f);
	mlog("invite to %llu", (unsigned long long)id); /* not the string: it carries the secret */
	return true;
}

/* Rich presence: this user's keys live in <registry>\rp_<steamid>.txt ("key\tvalue" lines), rewritten on every set,
 * so the other copy reads them through GetFriendRichPresence as a friend would. Real Steam's limits: 20 keys, 256 bytes. */
#define RP_MAX 20
static char rpKey[RP_MAX][64], rpVal[RP_MAX][256];
static int nRp;
static char rpBuf[256];

static void rpPath(char *out, uint64_t id) { snprintf(out, MAX_PATH, "%s\\rp_%llu.txt", regDir, (unsigned long long)id); }

static void rpWrite(void) {
	char path[MAX_PATH];
	rpPath(path, myId);
	FILE *f = fopen(path, "w");
	if (!f) return;
	for (int i = 0; i < nRp; i++) fprintf(f, "%s\t%s\n", rpKey[i], rpVal[i]);
	fclose(f);
}

EXPORT bool SteamAPI_ISteamFriends_SetRichPresence(void *self, const char *k, const char *v) {
	init();
	if (!k || strlen(k) >= sizeof rpKey[0] || strlen(v ? v : "") >= sizeof rpVal[0] || strchr(k, '\t') || strchr(k, '\n')) return false;
	int i = 0;
	while (i < nRp && strcmp(rpKey[i], k) != 0) i++;
	if (!v || !*v) { /* an empty value removes the key, as on Steam */
		if (i < nRp) { memmove(rpKey[i], rpKey[i + 1], (nRp - i - 1) * sizeof rpKey[0]); memmove(rpVal[i], rpVal[i + 1], (nRp - i - 1) * sizeof rpVal[0]); nRp--; }
	} else {
		if (i == nRp) { if (nRp >= RP_MAX) return false; strcpy(rpKey[nRp++], k); }
		strcpy(rpVal[i], v);
		for (char *c = rpVal[i]; *c; c++) if (*c == '\n' || *c == '\r') *c = ' ';
	}
	rpWrite();
	mlog("presence %s=%s", k, v ? v : "");
	return true;
}

EXPORT void SteamAPI_ISteamFriends_ClearRichPresence(void *self) {
	init();
	nRp = 0;
	char path[MAX_PATH];
	rpPath(path, myId);
	DeleteFileA(path);
	mlog("presence cleared");
}

/* "" when the friend has no such key (or no presence at all), as on Steam. */
EXPORT const char *SteamAPI_ISteamFriends_GetFriendRichPresence(void *self, uint64_t id, const char *k) {
	init();
	rpBuf[0] = 0;
	if (strangersMode()) return rpBuf; /* not friends: Steam shows nothing */
	char path[MAX_PATH], line[400];
	rpPath(path, id);
	FILE *f = fopen(path, "r");
	if (!f) return rpBuf;
	size_t kl = strlen(k);
	while (fgets(line, sizeof line, f)) {
		if (strncmp(line, k, kl) == 0 && line[kl] == '\t') {
			line[strcspn(line, "\r\n")] = 0;
			snprintf(rpBuf, sizeof rpBuf, "%s", line + kl + 1);
			break;
		}
	}
	fclose(f);
	return rpBuf;
}

EXPORT bool SteamAPI_ISteamNetworking_SendP2PPacket(void *self, uint64_t to, const void *d, uint32_t n, int mode, int ch) {
	pump();
	int reliable = mode == 2 || mode == 3;
	if (!reliable && n > UNRELIABLE_MAX) return false;
	Peer *p = connectTo(to);
	if (!p) return false;
	accept_(to); /* sending to someone accepts their packets, as on Steam */
	uint8_t h[7] = { 'D', (uint8_t)reliable, (uint8_t)ch };
	memcpy(h + 3, &n, 4);
	bufPush(&p->tx, h, 7);
	bufPush(&p->tx, d, n);
	pump();
	return true;
}

/* Channels are separate queues, as on Steam: each in its own order, none waits for another. */
static Packet *nextDeliverable(Packet **prev, int ch) {
	Packet *pr = NULL;
	DWORD now = GetTickCount();
	for (Packet *p = qHead; p; pr = p, p = p->next) {
		if (p->ch != ch) continue;
		if ((int32_t)(now - p->readyAt) < 0) return NULL; /* held back: later ones on this channel wait too */
		if (isAccepted(p->from)) {
			*prev = pr;
			return p;
		}
	}
	return NULL;
}

EXPORT bool SteamAPI_ISteamNetworking_IsP2PPacketAvailable(void *self, uint32_t *size, int ch) {
	pump();
	Packet *prev;
	Packet *p = nextDeliverable(&prev, ch);
	if (!p) return false;
	*size = p->len;
	return true;
}

EXPORT bool SteamAPI_ISteamNetworking_ReadP2PPacket(void *self, void *buf, uint32_t cap, uint32_t *got, uint64_t *from, int ch) {
	pump();
	Packet *prev;
	Packet *p = nextDeliverable(&prev, ch);
	if (!p) return false;
	uint32_t n = p->len < cap ? p->len : cap;
	memcpy(buf, p->data, n);
	*got = n;
	*from = p->from;
	if (prev) prev->next = p->next; else qHead = p->next;
	if (qTail == p) qTail = prev;
	free(p->data);
	free(p);
	return true;
}

EXPORT bool SteamAPI_ISteamNetworking_AcceptP2PSessionWithUser(void *self, uint64_t id) {
	pump();
	if (!isAccepted(id)) mlog("accept %llu", (unsigned long long)id);
	accept_(id);
	return true;
}

EXPORT bool SteamAPI_ISteamNetworking_CloseP2PSessionWithUser(void *self, uint64_t id) {
	pump();
	for (int i = 0; i < nAccepted; i++) {
		if (accepted[i] == id) {
			accepted[i] = accepted[--nAccepted];
			break;
		}
	}
	Packet *pr = NULL, *p = qHead;
	while (p) {
		Packet *nx = p->next;
		if (p->from == id) {
			if (pr) pr->next = nx; else qHead = nx;
			if (qTail == p) qTail = pr;
			free(p->data);
			free(p);
		} else {
			pr = p;
		}
		p = nx;
	}
	Peer *pe = findPeer(id);
	if (pe) dropPeer(pe);
	return true;
}

EXPORT bool SteamAPI_ISteamNetworking_AllowP2PPacketRelay(void *self, bool allow) { return true; }

EXPORT bool SteamAPI_ISteamNetworking_GetP2PSessionState(void *self, uint64_t id, P2PState *st) {
	pump();
	memset(st, 0, sizeof *st);
	Peer *p = findPeer(id);
	int waiting = 0;
	for (Packet *q = qHead; q; q = q->next) {
		if (q->from == id) waiting++;
	}
	if (isAccepted(id) && p) {
		st->active = 1;
		st->packetsQueued = (int32_t)(p->tx.len ? 1 : 0);
		st->bytesQueued = (int32_t)p->tx.len;
		return true;
	}
	if (!isAccepted(id) && (waiting || p)) {
		st->connecting = 1; /* a stranger reaching out: what the host's hostAccept polls for */
		return true;
	}
	return false;
}

/* Callbacks: the mod registers hand-built CCallbackBase objects (vtable as MSVC lays it out: Run(param, ioFailure,
 * call), Run(param), GetCallbackSizeBytes). The mod calls RunCallbacks each frame in mock mode. A test fires
 * GameRichPresenceJoinRequested (337, "Join Game" / invite accepted with the game open) by writing the connect
 * string to <registry>\join_<steamid>.txt. */
typedef struct { void **vtbl; uint8_t flags; int32_t id; } CallbackBase;
static CallbackBase *callbacks[16];
static int nCallbacks;

EXPORT void SteamAPI_RegisterCallback(CallbackBase *cb, int id) {
	init();
	if (nCallbacks < 16) callbacks[nCallbacks++] = cb;
	mlog("callback registered: %d", id);
}

EXPORT void SteamAPI_RunCallbacks(void) {
	init();
	pump();
	for (int r = 0; r < nSessionRequests; r++) {
		uint64_t remote = sessionRequests[r];
		mlog("firing 1202: %llu", (unsigned long long)remote);
		for (int i = 0; i < nCallbacks; i++) {
			if (callbacks[i]->id == 1202) ((void (*)(void *, void *))callbacks[i]->vtbl[1])(callbacks[i], &remote);
		}
	}
	nSessionRequests = 0;

	char path[MAX_PATH];
	snprintf(path, sizeof path, "%s\\join_%llu.txt", regDir, (unsigned long long)myId);
	FILE *f = fopen(path, "r");
	if (!f) return;
	struct { uint64_t friendId; char connect[256]; } param = { 0 };
	fgets(param.connect, sizeof param.connect, f);
	fclose(f);
	DeleteFileA(path);
	param.connect[strcspn(param.connect, "\r\n")] = 0;
	mlog("firing 337: %s", param.connect);
	for (int i = 0; i < nCallbacks; i++) {
		if (callbacks[i]->id == 337) ((void (*)(void *, void *))callbacks[i]->vtbl[1])(callbacks[i], &param);
	}
}

BOOL WINAPI DllMain(HINSTANCE h, DWORD reason, LPVOID r) {
	if (reason == DLL_PROCESS_DETACH && inited) {
		DeleteFileA(regFile);
		if (mockLog) fclose(mockLog);
	}
	return TRUE;
}

/* Avatars: a mirrored 5x5 identicon per SteamID (hue and pattern from the ID), medium 64x64 and small 32x32.
 * The first ask for an ID returns -1 ("still loading", as Steam does for a non-friend before
 * RequestUserInformation) so the mod's retry path runs. Handles: slot + 1 (medium), slot + 1001 (small).
 * COOP_MOCK_NO_AVATAR=1: every user has none (0). */
#define AV_MAX 64
static uint64_t avIds[AV_MAX];
static int nAv;

static int avatarHandle(uint64_t id, int small) {
	char v[8];
	if (GetEnvironmentVariableA("COOP_MOCK_NO_AVATAR", v, sizeof v) && v[0] == '1') return 0;
	if (!id) return 0;
	for (int i = 0; i < nAv; i++) if (avIds[i] == id) return i + (small ? 1001 : 1);
	if (nAv >= AV_MAX) return 0;
	avIds[nAv++] = id;
	return -1;
}

static int avatarFromHandle(int h, uint64_t *id) {
	int small = h > 1000, i = (small ? h - 1001 : h - 1);
	if (h <= 0 || i < 0 || i >= nAv) return 0;
	*id = avIds[i];
	return small ? 32 : 64;
}

EXPORT int SteamAPI_ISteamFriends_GetSmallFriendAvatar(void *self, uint64_t id) { init(); return avatarHandle(id, 1); }
EXPORT int SteamAPI_ISteamFriends_GetMediumFriendAvatar(void *self, uint64_t id) { init(); return avatarHandle(id, 0); }
EXPORT bool SteamAPI_ISteamFriends_RequestUserInformation(void *self, uint64_t id, bool nameOnly) { return false; }

EXPORT bool SteamAPI_ISteamUtils_GetImageSize(void *self, int h, uint32_t *w, uint32_t *hh) {
	uint64_t id;
	int s = avatarFromHandle(h, &id);
	if (!s) return false;
	*w = *hh = (uint32_t)s;
	return true;
}

EXPORT bool SteamAPI_ISteamUtils_GetImageRGBA(void *self, int h, uint8_t *dest, int size) {
	uint64_t id;
	int s = avatarFromHandle(h, &id);
	if (!s || !dest || size < s * s * 4) return false;
	uint64_t x = id * 0x9E3779B97F4A7C15ull;
	x ^= x >> 29;
	float hue = (float)(x % 360) / 60.0f;
	int sector = (int)hue;
	float f = hue - sector;
	uint8_t c[3], hi = 230, lo = 60, up = (uint8_t)(lo + (hi - lo) * f), dn = (uint8_t)(hi - (hi - lo) * f);
	uint8_t tab[6][3] = { { hi, up, lo }, { dn, hi, lo }, { lo, hi, up }, { lo, dn, hi }, { up, lo, hi }, { hi, lo, dn } };
	memcpy(c, tab[sector % 6], 3);
	int cell = s / 8; /* 5x5 pattern centred with a 1.5-cell margin */
	for (int py = 0; py < s; py++) {
		for (int px = 0; px < s; px++) {
			int gx = (px * 2 - 3 * cell) / (2 * cell), gy = (py * 2 - 3 * cell) / (2 * cell);
			int inside = px * 2 >= 3 * cell && py * 2 >= 3 * cell && gx < 5 && gy < 5;
			int mx = gx < 3 ? gx : 4 - gx;
			int on = inside && ((x >> (8 + gy * 3 + mx)) & 1);
			uint8_t *o = dest + (py * s + px) * 4;
			o[0] = on ? c[0] : 240; o[1] = on ? c[1] : 240; o[2] = on ? c[2] : 240; o[3] = 255;
		}
	}
	return true;
}

/* ISteamMatchmaking lobbies + ISteamUtils call results (the server browser). */
#include "lobby_mock.c"
