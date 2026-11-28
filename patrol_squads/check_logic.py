"""Runs the mod's pure logic (seeded RNG, route centring + smoothing) in the game's own LuaJIT on a mocked map.
Run: python check_logic.py   (exit 1 on failure). The functions are taken from files/main.lua as they are."""
import ctypes
import pathlib
import re
import sys

GAME = r"C:\Program Files (x86)\Steam\steamapps\common\Intravenous 2"
SRC = (pathlib.Path(__file__).parent / "files" / "main.lua").read_text(encoding="utf-8")

TEST = r"""
local BODY, LAT, NEED, TURN_DEG, TILE = 24, 14, 18, 100, 16
local OBSTRUCTED = 2
local walkablePx
@@seeded@@ @@dist@@ @@sign@@
-- floor: corridor y tiles 5..7 (3 tiles = 48 px) for x 1..40, plus an open hall x 20..30, y 2..10
local function floor(cx, cy)
	return (cy >= 5 and cy <= 7 and cx >= 1 and cx <= 40) or (cx >= 20 and cx <= 30 and cy >= 2 and cy <= 10)
end
walkablePx = function(npc, x, y) return floor(math.ceil(x / 16), math.ceil(y / 16)) end
@@clearBody@@ @@openBetween@@ @@sideStep@@ @@tileCentre@@ @@heading@@ @@span@@ @@buildLine@@
local W = 64
local npc = { grid = { convertIndexToCoordinates = function(_, i) return i % W, math.floor(i / W) end,
                       gridToWorld = function(_, cx, cy) return cx * 16, cy * 16 end } }
-- a path hugging the corridor's top wall (tile row 5), through the hall
local nodes = {}
for cx = 2, 38 do nodes[#nodes + 1] = 5 * W + cx end
local line = buildLine(npc, nodes)
local function at(cx) for k, n in ipairs(nodes) do if n % W == cx then return line.pts[k] end end end
assert(math.abs(at(10)[2] - 88) <= 2, "3-tile corridor: line should run down the middle (y 88)")
assert(math.abs(at(25)[2] - 72) <= 4, "open hall, no wall within NEED: line should stay put")
for k, p in ipairs(line.pts) do assert(clearBody(npc, p[1], p[2]), "line point " .. k .. " is inside a wall") end
local r1, r2 = seeded("map|goon_3"), seeded("map|goon_3")
for _ = 1, 50 do local a, b = r1(1, 3), r2(1, 3); assert(a == b and a >= 1 and a <= 3, "seeded RNG") end
-- sideways step never crosses a wall: from the corridor's middle (y 88), 40 px up would be past the top wall
local sx, sy = sideStep(npc, 160, 88, 1, 0, -40)
assert(sy >= 72 and clearBody(npc, sx, sy), "sideStep went through a wall")
print("OK")
"""


def grab(name):
    return re.search(r"\nlocal function " + name + r"\(.*?\nend\n", SRC, re.S).group(0)


chunk = re.sub(r"@@(\w+)@@", lambda m: grab(m.group(1)), TEST).encode()
lj = ctypes.CDLL(GAME + r"\lua51.dll")
lj.luaL_newstate.restype = ctypes.c_void_p
lj.luaL_openlibs.argtypes = [ctypes.c_void_p]
lj.luaL_loadbuffer.argtypes = [ctypes.c_void_p, ctypes.c_char_p, ctypes.c_size_t, ctypes.c_char_p]
lj.lua_pcall.argtypes = [ctypes.c_void_p, ctypes.c_int, ctypes.c_int, ctypes.c_int]
lj.lua_tolstring.restype = ctypes.c_char_p
lj.lua_tolstring.argtypes = [ctypes.c_void_p, ctypes.c_int, ctypes.c_void_p]
L = lj.luaL_newstate()
lj.luaL_openlibs(L)
if lj.luaL_loadbuffer(L, chunk, len(chunk), b"@check") or lj.lua_pcall(L, 0, 0, 0):
    print("FAIL", lj.lua_tolstring(L, -1, None).decode())
    sys.exit(1)
