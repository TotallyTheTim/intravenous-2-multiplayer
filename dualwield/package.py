# Builds the public release: dist/dualwield/ (the mod folder as it installs into <Intravenous 2>/mods/dualwield, with
# INSTALL.txt) and dist/IV2-DualWield-<version>.zip. Ships no art from other mods (refuses if any appears).
# Compiles every .lua with the game's own LuaJIT first, and refuses to build if the mod registration is missing.
# Only dist/dualwield/ is cleared: the other zips in dist/ (local test builds) are left alone.
import ctypes, pathlib, re, shutil, sys

root = pathlib.Path(__file__).parent
GAME_LUA = r"C:\Program Files (x86)\Steam\steamapps\common\Intravenous 2\lua51.dll"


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
main = (root / "files" / "main.lua").read_text(encoding="utf-8")
body = (root / "files" / "dualwield.lua").read_text(encoding="utf-8")
if "registerWeaponMod" not in body:
    sys.exit("files/dualwield.lua has no registerWeaponMod: the mod registration is missing, refusing to build")
version = re.search(r'^local VERSION = "([^"]+)"', main, re.M).group(1)

dist = root / "dist"
out = dist / "dualwield"
if out.exists():
    shutil.rmtree(out)  # build output only
shutil.copytree(root / "files", out / "files")
shutil.copy(root / "metadata", out / "metadata")
if any((out / "files").rglob("dualwield_icons_modded.*")):
    sys.exit("modded-gun icons (other authors' art) are in the build: refusing")
(out / "INSTALL.txt").write_text(
    f"Akimbo | Dual Wield Pistols {version}\n\n"
    "Install: put the 'dualwield' folder in <Intravenous 2>/mods/ (so you get mods/dualwield/metadata), then start the game.\n"
    "Pick a pistol in the loadout and buy the Dual Wield attachment.\n", encoding="utf-8")

zip_path = shutil.make_archive(str(dist / f"IV2-DualWield-{version}"), "zip", dist, "dualwield")
print(zip_path)
