"""LuaJIT state (the game's own lua51.dll) with the game's bytecode chunks available to require().

Chunks are read at runtime from Tim's install (intravenous2.exe is a zip); nothing from the game is stored in the repo.
"""
import ctypes, zipfile

GAME = r"C:\Program Files (x86)\Steam\steamapps\common\Intravenous 2"
GLOBALS = -10002
_zip = None


def game_file(name):
    global _zip
    if _zip is None:
        _zip = zipfile.ZipFile(GAME + r"\intravenous2.exe")
    return _zip.read(name)


class Lua:
    def __init__(self):
        lj = self.lj = ctypes.CDLL(GAME + r"\lua51.dll")
        lj.luaL_newstate.restype = ctypes.c_void_p
        for f, a in {"luaL_openlibs": [ctypes.c_void_p],
                     "luaL_loadbuffer": [ctypes.c_void_p, ctypes.c_char_p, ctypes.c_size_t, ctypes.c_char_p],
                     "lua_pcall": [ctypes.c_void_p, ctypes.c_int, ctypes.c_int, ctypes.c_int],
                     "lua_tolstring": [ctypes.c_void_p, ctypes.c_int, ctypes.POINTER(ctypes.c_size_t)],
                     "lua_getfield": [ctypes.c_void_p, ctypes.c_int, ctypes.c_char_p],
                     "lua_setfield": [ctypes.c_void_p, ctypes.c_int, ctypes.c_char_p],
                     "lua_pushlstring": [ctypes.c_void_p, ctypes.c_char_p, ctypes.c_size_t],
                     "lua_settop": [ctypes.c_void_p, ctypes.c_int],
                     "lua_gettop": [ctypes.c_void_p]}.items():
            getattr(lj, f).argtypes = a
        lj.lua_tolstring.restype = ctypes.c_void_p
        self.L = lj.luaL_newstate()
        lj.luaL_openlibs(self.L)

    def _str(self, idx):
        n = ctypes.c_size_t()
        p = self.lj.lua_tolstring(self.L, idx, ctypes.byref(n))
        return ctypes.string_at(p, n.value) if p else None

    def set_global(self, name, data: bytes):
        self.lj.lua_pushlstring(self.L, data, len(data))
        self.lj.lua_setfield(self.L, GLOBALS, name.encode())

    def run(self, src, name="chunk"):
        """Run Lua source; returns the first result as bytes (or None)."""
        b = src.encode() if isinstance(src, str) else src
        top = self.lj.lua_gettop(self.L)
        if self.lj.luaL_loadbuffer(self.L, b, len(b), ("@" + name).encode()) or self.lj.lua_pcall(self.L, 0, 1, 0):
            err = self._str(-1)
            self.lj.lua_settop(self.L, top)
            raise RuntimeError("lua: " + (err or b"?").decode(errors="replace"))
        r = self._str(-1)
        self.lj.lua_settop(self.L, top)
        return r

    def call(self, fn, arg=b""):
        """Call global function fn(arg: string) -> string. Cheap per-frame bridge."""
        self.set_global("__ARG", arg if isinstance(arg, bytes) else arg.encode())
        return self.run(f"return {fn}(__ARG)", fn)
