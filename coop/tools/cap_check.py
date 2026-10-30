# Offline check of the player-cap helpers with the game's LuaJIT: pulls the functions out of the mod source and runs
# them for every cap from 2 to 64 (auto colours distinct and evenly spread, max-player choices, ps rate).
# Run from coop/: python tools/cap_check.py
import ctypes, pathlib, re, sys

GAME = r"C:\Program Files (x86)\Steam\steamapps\common\Intravenous 2"
FILES = pathlib.Path(__file__).resolve().parent.parent / "files" / "coop"


def fn(path, name):
    src = (FILES / path).read_text(encoding="utf-8").replace("\r\n", "\n")
    m = re.search(r"^function " + re.escape(name) + r"\(.*?^end\n", src, re.S | re.M)
    if not m:
        sys.exit(f"{name} not found in {path}")
    return m.group(0)


def field(path, name):
    """The rest of the `<name> = ...` line, comment and trailing comma dropped."""
    src = (FILES / path).read_text(encoding="utf-8")
    m = re.search(r"^\s*" + re.escape(name) + r" = (.*?),?\s*(--.*)?$", src, re.M)
    if not m:
        sys.exit(f"{name} not found in {path}")
    return m.group(1)


chunk = "\n".join([
    "COOP = { MAX_PLAYERS = 64, PS_RATE = 12 }",
    "love = { math = { random = function(a, b) return math.random(a, b) end } }",
    "session = { roster = {}, colorSeed = 0, AUTO_S = " + field("net/session.lua", "AUTO_S") + " }",
    "menu = { MAX_STEPS = " + field("menu_mp.lua", "menu.MAX_STEPS") + " }",
    "sp = { PS_RATE = 12, PS_FULL_UPTO = " + field("net/sync_players.lua", "PS_FULL_UPTO") + ", PS_MIN = "
    + field("net/sync_players.lua", "PS_MIN") + " }",
    fn("net/session.lua", "session.clampMax"),
    fn("net/session.lua", "session.hsvHex"),
    fn("net/session.lua", "session.spreadColor"),
    fn("net/session.lua", "session.autoColor"),
    fn("menu_mp.lua", "menu.maxChoices"),
    fn("net/sync_players.lua", "sp.psRate"),
    r'''
local function hue(hex)
	local r, g, b = tonumber(hex:sub(2, 3), 16) / 255, tonumber(hex:sub(4, 5), 16) / 255, tonumber(hex:sub(6, 7), 16) / 255
	local mx, mn = math.max(r, g, b), math.min(r, g, b)
	local d = mx - mn
	local h = mx == r and ((g - b) / d) % 6 or mx == g and (b - r) / d + 2 or (r - g) / d + 4
	return h * 60
end

assert(session.clampMax(nil) == 8 and session.clampMax("3") == 3 and session.clampMax(1) == 2 and session.clampMax(999) == 64)

for _, cap in ipairs({ 2, 4, 8, 16, 64 }) do
	COOP.MAX_PLAYERS = cap
	session.colorSeed = 37
	session.roster = {}

	for n = 1, cap do
		session.roster[n * 3] = {} -- sparse IDs: the place in the roster counts, not the ID
	end

	local seen, hues = {}, {}

	for n = 1, cap do
		local hex = session.autoColor(n * 3)

		assert(hex:match("^#%x%x%x%x%x%x$"), hex)
		assert(not seen[hex], "duplicate colour " .. hex .. " at cap " .. cap)
		seen[hex] = true
		hues[#hues + 1] = hue(hex)
	end

	local step = 360 / cap

	for i = 2, #hues do
		local d = (hues[i] - hues[i - 1]) % 360
		assert(math.abs(d - step) < 2, string.format("cap %d: hue step %.1f, want %.1f", cap, d, step))
	end

	assert(math.abs(hues[1] - 37) < 2)

	-- Choices: one row (<= 8), starts at the players in, ends at the cap, ascending.
	for lo = 2, cap do
		local list = menu.maxChoices(lo, cap)

		assert(#list >= 1 and #list <= 8 and list[1] == lo and list[#list] == cap, "choices " .. lo .. ".." .. cap)

		for i = 2, #list do
			assert(list[i] > list[i - 1])
		end
	end
end

-- 2 players: 180 degrees apart.
session.roster = { [1] = {}, [2] = {} }
session.colorSeed = 0
assert(math.abs((hue(session.autoColor(2)) - hue(session.autoColor(1))) % 360 - 180) < 2)

assert(sp.psRate(2) == 12 and sp.psRate(4) == 12 and sp.psRate(8) == 6 and sp.psRate(64) == 4)
COOP.PS_RATE = 60
assert(sp.psRate(8) == 30 and sp.psRate(64) == 4)
COOP.PS_RATE = 2
assert(sp.psRate(64) == 2)
''',
])

lj = ctypes.CDLL(GAME + r"\lua51.dll")
lj.luaL_newstate.restype = ctypes.c_void_p
lj.luaL_openlibs.argtypes = [ctypes.c_void_p]
lj.luaL_loadbuffer.argtypes = [ctypes.c_void_p, ctypes.c_char_p, ctypes.c_size_t, ctypes.c_char_p]
lj.lua_pcall.argtypes = [ctypes.c_void_p, ctypes.c_int, ctypes.c_int, ctypes.c_int]
lj.lua_tolstring.restype = ctypes.c_char_p
lj.lua_tolstring.argtypes = [ctypes.c_void_p, ctypes.c_int, ctypes.c_void_p]
L = lj.luaL_newstate()
lj.luaL_openlibs(L)
src = chunk.encode()
if lj.luaL_loadbuffer(L, src, len(src), b"=cap_check") != 0 or lj.lua_pcall(L, 0, 0, 0) != 0:
    print("FAIL", lj.lua_tolstring(L, -1, None).decode())
    sys.exit(1)
print("cap check ok (caps 2-64: colours, max choices, ps rate)")
