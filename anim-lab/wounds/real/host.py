"""love.exe's main() from Python: loads lua51.dll and love.dll (copies in a temp folder) and boots a LOVE project. No game exe, no Steam.
usage: python -I host.py <dll dir> <project dir> [args for the project]"""
import ctypes, os, sys
os.environ["SDL_WINDOW_NO_ACTIVATION_WHEN_SHOWN"] = "1"      # never take the keyboard from whatever is in front
dlls, args = sys.argv[1], sys.argv[2:]
os.add_dll_directory(dlls)
lua = ctypes.CDLL(os.path.join(dlls, "lua51.dll"), winmode=0x00000008)
for d in ("SDL2.dll", "OpenAL32.dll", "mpg123.dll", "love.dll"):       # Lua's own loader does not look beside love.dll
    ctypes.CDLL(os.path.join(dlls, d), winmode=0x00000008)
lua.luaL_newstate.restype = ctypes.c_void_p
for f in (lua.luaL_openlibs, lua.luaL_loadstring, lua.lua_pcall, lua.lua_tolstring, lua.lua_tointeger): f.argtypes = None
L = ctypes.c_void_p(lua.luaL_newstate())
lua.luaL_openlibs(L)
q = lambda s: "[==[" + s + "]==]"
script = """
package.preload.love = assert(package.loadlib(%s, "luaopen_love"))
arg = {[-2] = "love", [-1] = "love", [0] = "love", %s}
require("love") love._exe = true
local co = coroutine.create(require("love.boot"))
local ok, result
while coroutine.status(co) ~= "dead" do ok, result = coroutine.resume(co) if not ok then error(result) end end
return tonumber(result) or 0
""" % (q(os.path.join(dlls, "love.dll")), ", ".join(q(a) for a in args))
status = lua.luaL_loadstring(L, script.encode()) or lua.lua_pcall(L, 0, 1, 0)
if status:
    lua.lua_tolstring.restype = ctypes.c_char_p
    print(lua.lua_tolstring(L, -1, None)); sys.exit(1)
sys.stdout.flush()
os._exit(int(lua.lua_tointeger(L, -1)))
