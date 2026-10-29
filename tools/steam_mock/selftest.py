"""Self-test for steam_mock.dll: two processes, each its own mock Steam user, check the P2P rules steam.lua relies on.
Run: python tools/steam_mock/selftest.py   (after build.bat)"""
import ctypes, os, subprocess, sys, time
from ctypes import c_void_p, c_uint64, c_uint32, c_int, c_bool, c_char_p, c_uint8, c_int32, c_uint16, Structure, POINTER, byref

DLL = os.path.join(os.path.dirname(os.path.abspath(__file__)), "steam_mock.dll")
HOST, JOINER = 76561190000000001, 76561190000000002


class P2PState(Structure):
    _fields_ = [("active", c_uint8), ("connecting", c_uint8), ("error", c_uint8), ("relay", c_uint8),
                ("bytesQueued", c_int32), ("packetsQueued", c_int32), ("ip", c_uint32), ("port", c_uint16)]


class GameInfo(Structure):
    _fields_ = [("gameID", c_uint64), ("ip", c_uint32), ("port", c_uint16), ("qport", c_uint16), ("lobby", c_uint64)]


def load():
    S = ctypes.CDLL(DLL)
    S.SteamClient.restype = c_void_p
    S.SteamAPI_ISteamUser_GetSteamID.restype = c_uint64
    S.SteamAPI_ISteamFriends_GetFriendByIndex.restype = c_uint64
    S.SteamAPI_ISteamFriends_GetFriendPersonaName.restype = c_char_p
    S.SteamAPI_ISteamFriends_GetFriendPersonaName.argtypes = [c_void_p, c_uint64]
    for name in ("SendP2PPacket", "IsP2PPacketAvailable", "ReadP2PPacket", "AcceptP2PSessionWithUser", "GetP2PSessionState"):
        getattr(S, "SteamAPI_ISteamNetworking_" + name).restype = c_bool
    S.SteamAPI_ISteamNetworking_SendP2PPacket.argtypes = [c_void_p, c_uint64, c_char_p, c_uint32, c_int, c_int]
    S.SteamAPI_ISteamNetworking_ReadP2PPacket.argtypes = [c_void_p, c_void_p, c_uint32, POINTER(c_uint32), POINTER(c_uint64), c_int]
    S.SteamAPI_ISteamNetworking_AcceptP2PSessionWithUser.argtypes = [c_void_p, c_uint64]
    S.SteamAPI_ISteamNetworking_GetP2PSessionState.argtypes = [c_void_p, c_uint64, POINTER(P2PState)]
    S.SteamAPI_ISteamFriends_GetFriendGamePlayed.restype = c_bool
    S.SteamAPI_ISteamFriends_GetFriendGamePlayed.argtypes = [c_void_p, c_uint64, POINTER(GameInfo)]
    S.SteamClient()
    return S


def read_all(S, secs=2.0, ch=0):
    out, end = [], time.time() + secs
    size, got, sender = c_uint32(), c_uint32(), c_uint64()
    while time.time() < end:
        while S.SteamAPI_ISteamNetworking_IsP2PPacketAvailable(None, byref(size), ch):
            buf = ctypes.create_string_buffer(size.value)
            assert S.SteamAPI_ISteamNetworking_ReadP2PPacket(None, buf, size.value, byref(got), byref(sender), ch)
            out.append((sender.value, buf.raw[:got.value]))
        time.sleep(0.02)
    return out


def host():
    S = load()
    assert S.SteamAPI_ISteamUser_GetSteamID(None) == HOST
    time.sleep(1.0)  # the joiner sends first
    st = P2PState()
    assert S.SteamAPI_ISteamNetworking_GetP2PSessionState(None, JOINER, byref(st)) and st.connecting == 1, "stranger shows as connecting"
    assert read_all(S, 0.5) == [], "a stranger's packets wait for accept"
    count = S.SteamAPI_ISteamFriends_GetFriendCount(None, 4)
    ids = [S.SteamAPI_ISteamFriends_GetFriendByIndex(None, i, 4) for i in range(count)]
    assert JOINER in ids, f"joiner in the friends list: {ids}"
    info = GameInfo()
    assert not S.SteamAPI_ISteamFriends_GetFriendGamePlayed(None, JOINER, byref(info)), "invisible joiner shows no game"
    S.SteamAPI_ISteamNetworking_AcceptP2PSessionWithUser(None, JOINER)
    got = read_all(S, 2.0)
    datas = [d for _, d in got]
    assert datas[0] == b"syn", f"first reliable kept: {datas[:2]}"
    assert b"early-unrel" not in datas, "unreliable before the session was dropped"
    assert any(len(d) == 300000 for d in datas), "300 KB reliable arrived whole"
    assert b"late-unrel" in datas, "unreliable after accept arrives"
    assert b"bulk" not in datas and b"after-bulk" in datas, "channel 1 packets stay off channel 0"
    assert [d for _, d in read_all(S, 0.5, ch=1)] == [b"bulk"], "channel 1 has its own queue"
    assert S.SteamAPI_ISteamNetworking_GetP2PSessionState(None, JOINER, byref(st)) and st.active == 1
    assert not S.SteamAPI_ISteamNetworking_SendP2PPacket(None, JOINER, b"x" * 2000, 2000, 1, 0), "big unreliable refused"
    assert S.SteamAPI_ISteamNetworking_SendP2PPacket(None, JOINER, b"ack", 3, 2, 0)
    read_all(S, 2.0)  # stay up while the joiner reads (exiting with unread data resets the socket)
    print("host: PASS", flush=True)


def joiner():
    S = load()
    time.sleep(0.3)
    send = S.SteamAPI_ISteamNetworking_SendP2PPacket
    assert send(None, HOST, b"syn", 3, 2, 0)
    send(None, HOST, b"early-unrel", 11, 1, 0)
    big = b"b" * 300000
    assert send(None, HOST, big, len(big), 2, 0)
    assert send(None, HOST, b"bulk", 4, 2, 1)
    assert send(None, HOST, b"after-bulk", 10, 2, 0)
    time.sleep(1.5)  # host has accepted by now
    assert send(None, HOST, b"late-unrel", 10, 1, 0)
    got = read_all(S, 3.0)
    assert (HOST, b"ack") in got, f"host's answer arrives (sending accepted it): {got}"
    print("joiner: PASS", flush=True)


if __name__ == "__main__":
    if len(sys.argv) > 1:
        (host if sys.argv[1] == "host" else joiner)()
        sys.exit(0)
    env = dict(os.environ)
    procs = []
    for role, sid, name, inv in (("host", HOST, "Host", "0"), ("joiner", JOINER, "Joiner", "1")):
        e = dict(env, COOP_MOCK_STEAM_ID=str(sid), COOP_MOCK_NAME=name, COOP_MOCK_INVISIBLE=inv)
        procs.append(subprocess.Popen([sys.executable, "-I", __file__, role], env=e))
    codes = [p.wait(timeout=30) for p in procs]
    print("RESULT:", "PASS" if codes == [0, 0] else f"FAIL {codes}")
    sys.exit(0 if codes == [0, 0] else 1)
