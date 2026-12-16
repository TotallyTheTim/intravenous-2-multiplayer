"""Runs a Lua file in LuaJIT (the lua51.dll that comes with OBS; nothing is installed). python runlua.py file.lua [args]"""
import ctypes, sys
L51 = r"C:\Program Files\obs-studio\bin\64bit\lua51.dll"
lua = ctypes.CDLL(L51)
lua.luaL_newstate.restype = ctypes.c_void_p
lua.luaL_openlibs.argtypes = [ctypes.c_void_p]
lua.luaL_loadbuffer.argtypes = [ctypes.c_void_p, ctypes.c_char_p, ctypes.c_size_t, ctypes.c_char_p]
lua.lua_pcall.argtypes = [ctypes.c_void_p, ctypes.c_int, ctypes.c_int, ctypes.c_int]
lua.lua_tolstring.argtypes = [ctypes.c_void_p, ctypes.c_int, ctypes.c_void_p]; lua.lua_tolstring.restype = ctypes.c_char_p
def run(path, *args):
    L = lua.luaL_newstate(); lua.luaL_openlibs(L)
    src = ("arg = {" + ",".join("[[%s]]" % a for a in args) + "}\nio.stdout:setvbuf('no')\n").encode() + b"dofile([[" + path.encode("mbcs") + b"]])"
    if lua.luaL_loadbuffer(L, src, len(src), b"run") or lua.lua_pcall(L, 0, 0, 0):
        raise SystemExit("lua: " + lua.lua_tolstring(L, -1, None).decode("mbcs", "replace"))
if __name__ == "__main__":
    run(sys.argv[1], *sys.argv[2:])
