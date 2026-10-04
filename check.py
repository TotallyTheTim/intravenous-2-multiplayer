# Syntax-checks the mod with the game's own LuaJIT (lua51.dll) - no extra tooling needed.
import ctypes, pathlib, sys
GAME = r"C:\Program Files (x86)\Steam\steamapps\common\Intravenous 2"
lj = ctypes.CDLL(GAME + r"\lua51.dll")
lj.luaL_newstate.restype = ctypes.c_void_p
lj.luaL_loadbuffer.argtypes = [ctypes.c_void_p, ctypes.c_char_p, ctypes.c_size_t, ctypes.c_char_p]
lj.lua_tolstring.restype = ctypes.c_char_p
lj.lua_tolstring.argtypes = [ctypes.c_void_p, ctypes.c_int, ctypes.c_void_p]
L = lj.luaL_newstate()
bad = 0
for f in sorted(pathlib.Path("files").rglob("*.lua")):
    src = f.read_bytes()
    if lj.luaL_loadbuffer(L, src, len(src), ("@" + str(f)).encode()) != 0:
        bad += 1
        print("FAIL", lj.lua_tolstring(L, -1, None).decode())
    else:
        print("ok  ", f)
    lj.lua_settop.argtypes = [ctypes.c_void_p, ctypes.c_int]
    lj.lua_settop(L, 0)
sys.exit(bad)
