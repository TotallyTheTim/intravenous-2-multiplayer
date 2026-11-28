"""Buddy-team grouping + line-of-fire logic (files/tactics.lua's pure part) in the game's LuaJIT. python tactics_check.py"""
import ctypes, pathlib, sys
GAME = r"C:\Program Files (x86)\Steam\steamapps\common\Intravenous 2"
SRC = (pathlib.Path(__file__).parent / "files" / "tactics.lua").read_text(encoding="utf-8")
TEST = r"""
local T = assert(loadstring(SRC, "@tactics.lua"))()
local function g(spec, see)
  local list = {}
  for i, s in ipairs(spec) do list[i] = { id = s[1], x = s[2], y = s[3], squad = s[4], prev = s[5] } end
  local out = T.group(list, see or function() return true end)
  local sizes = {}
  for _, grp in ipairs(out) do local ids = {} for _, e in ipairs(grp) do ids[#ids + 1] = e.id end table.sort(ids) sizes[#sizes + 1] = table.concat(ids) end
  table.sort(sizes)
  return table.concat(sizes, " ")
end
local function eq(a, b, msg) if a ~= b then error(msg .. ": got '" .. a .. "' want '" .. b .. "'", 2) end end
eq(g({ { "a", 0, 0 }, { "b", 100, 0 } }), "ab", "two near goons pair")
eq(g({ { "a", 0, 0 }, { "b", 100, 0 }, { "c", 200, 0 } }), "abc", "three near goons make a 3")
eq(g({ { "a", 0, 0 }, { "b", 100, 0 }, { "c", 200, 0 }, { "d", 300, 0 } }), "ab cd", "four in a row make two pairs")
eq(g({ { "a", 0, 0 }, { "b", 400, 0 } }), "a b", "too far apart: alone")
eq(g({ { "a", 0, 0 }, { "b", 100, 0 } }, function() return false end), "a b", "no line of sight: alone")
eq(g({ { "a", 0, 0, 1 }, { "b", 100, 0, 1 } }, function() return false end), "ab", "squadmates pair without sight")
eq(g({ { "a", 0, 0, nil, "k" }, { "b", 50, 0, nil, "k" }, { "c", 100, 0, nil, "k" }, { "d", 150, 0 } }), "ab cd", "a lone goon splits a 3 into 2+2")
eq(g({ { "a", 0, 0, nil, "k" }, { "b", 500, 0, nil, "k" } }), "a b", "old pair drifted apart breaks")
eq(g({ { "a", 0, 0, 1 }, { "b", 120, 0, 2 }, { "c", 0, 90, 1 }, { "d", 120, 90, 2 } }), "ac bd", "squadmates group first")
-- line of fire: shooter at 0,0 facing +x, target 300 px
assert(T.inLine(0, 0, 0, 300, 150, 5), "buddy in the line blocks")
assert(not T.inLine(0, 0, 0, 300, 150, 40), "buddy 40 px off the line doesn't")
assert(not T.inLine(0, 0, 0, 300, -50, 0), "buddy behind doesn't")
assert(not T.inLine(0, 0, 0, 300, 400, 0), "buddy past the target doesn't")
-- reload cover cost: AK (reload 1.7, rangeMin 1000), MP5 (1.7, 500), pistol (1.25, 200)
assert(not T.reloadCover(100, 1.7, 1000), "close in: reload on the spot")
assert(T.reloadCover(350, 1.7, 1000), "medium range rifle: cover")
assert(T.reloadCover(350, 1.25, 200), "medium range pistol: cover")
assert(not T.reloadCover(950, 1.7, 1000), "far with a rifle: reload in the open")
assert(T.reloadCover(550, 1.7, 1000) and not T.reloadCover(950, 1.7, 500), "rifle range stretches medium; SMG far = open")
assert(not T.reloadCover(180, 0.6, 500), "short reload just outside close range: stay")
print("tactics_check: all passed")
"""
lj = ctypes.CDLL(GAME + r"\lua51.dll")
lj.luaL_newstate.restype = ctypes.c_void_p
lj.luaL_openlibs.argtypes = [ctypes.c_void_p]
lj.luaL_loadbuffer.argtypes = [ctypes.c_void_p, ctypes.c_char_p, ctypes.c_size_t, ctypes.c_char_p]
lj.lua_pcall.argtypes = [ctypes.c_void_p, ctypes.c_int, ctypes.c_int, ctypes.c_int]
lj.lua_tolstring.restype = ctypes.c_char_p
lj.lua_tolstring.argtypes = [ctypes.c_void_p, ctypes.c_int, ctypes.c_void_p]
import json
src = ("local SRC = " + json.dumps(SRC) + "\n" + TEST).encode()
L = lj.luaL_newstate(); lj.luaL_openlibs(L)
if lj.luaL_loadbuffer(L, src, len(src), b"@check") or lj.lua_pcall(L, 0, 0, 0):
    print("FAIL", lj.lua_tolstring(L, -1, None).decode()); sys.exit(1)
