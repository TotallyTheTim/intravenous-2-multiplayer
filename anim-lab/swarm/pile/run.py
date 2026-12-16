import ctypes as c, os, sys
root = os.path.abspath(os.path.join(os.path.dirname(__file__), '..', '..')).replace('\\', '/') + '/'
L = c.CDLL(r'C:\Program Files\obs-studio\bin\64bit\lua51.dll')
L.luaL_newstate.restype = c.c_void_p
for fn, a in (('luaL_openlibs', []), ('luaL_loadstring', [c.c_char_p]), ('lua_pcall', [c.c_int] * 3), ('lua_tolstring', [c.c_int, c.c_void_p])):
    getattr(L, fn).argtypes = [c.c_void_p] + a
L.lua_tolstring.restype = c.c_char_p
s = L.luaL_newstate(); L.luaL_openlibs(s)
code = "io.stdout:setvbuf('no') local ROOT = %r\n" % root + open(root + 'swarm/pile/bench.lua').read()
if L.luaL_loadstring(s, code.encode()) or L.lua_pcall(s, 0, 0, 0): print(L.lua_tolstring(s, -1, None).decode()); sys.exit(1)
