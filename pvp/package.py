# Builds dist/IV2-PVP-<version>.zip: the mod folder exactly as it installs into <Intravenous 2>/mods/pvp.
# Compiles every .lua with the game's own LuaJIT first: PVP's load-time asserts and syntax errors crash the game at
# startup, so a broken build must not get this far.
import ctypes, pathlib, re, shutil, sys

root = pathlib.Path(__file__).parent
GAME_LUA = r"C:\Program Files (x86)\Steam\steamapps\common\Intravenous 2\lua51.dll"
sys.path.insert(0, str(root.parent)); import strip; strip.sync()  # files/ is generated from src/ (one source for IV2 + IV3)


def compile_check():
    try:
        lua = ctypes.CDLL(GAME_LUA)
    except OSError:
        print(f"warning: {GAME_LUA} not found, skipping the compile check")
        return
    lua.luaL_newstate.restype = ctypes.c_void_p
    lua.luaL_loadbuffer.argtypes = [ctypes.c_void_p, ctypes.c_char_p, ctypes.c_size_t, ctypes.c_char_p]
    lua.lua_tolstring.restype = ctypes.c_char_p
    lua.lua_tolstring.argtypes = [ctypes.c_void_p, ctypes.c_int, ctypes.c_void_p]
    for f in sorted((root / "files").rglob("*.lua")):
        state = lua.luaL_newstate()
        src = f.read_bytes()
        if lua.luaL_loadbuffer(state, src, len(src), str(f.name).encode()) != 0:
            sys.exit(f"compile error: {lua.lua_tolstring(state, -1, None).decode()}")


compile_check()
version = re.search(r'^local VERSION = "([^"]+)"', (root / "files" / "main.lua").read_text(encoding="utf-8"), re.M).group(1)

dist = root / "dist"
if dist.exists():
    shutil.rmtree(dist)  # build output only
out = dist / "pvp"
shutil.copytree(root / "files", out / "files")
shutil.copy(root / "metadata", out / "metadata")

zip_path = shutil.make_archive(str(dist / f"IV2-PVP-{version}"), "zip", dist, "pvp")
print(zip_path)
