"""Offline check of shadows.lua, without the game running: host.py boots the game's own love.dll (copied to a temp
folder) and runs test/main.lua with the real models and the game's own shadow shaders (read from the user's exe).
usage: python -I run.py [work dir]     writes preview.png beside this folder"""
import io, os, shutil, struct, subprocess, sys, tempfile, zipfile, pathlib

HERE = pathlib.Path(__file__).resolve().parent
GAME = pathlib.Path(r"C:\Program Files (x86)\Steam\steamapps\common\Intravenous 3 Borderline")
work = pathlib.Path(sys.argv[1] if len(sys.argv) > 1 else tempfile.mkdtemp(prefix="um_shadow_"))
(work / "love").mkdir(parents=True, exist_ok=True)
(work / "game").mkdir(exist_ok=True)

data = (GAME / "intravenous3_borderline.exe").read_bytes()
end = data.rfind(b"PK\x05\x06")
size, offset = struct.unpack_from("<II", data, end + 12)
start = end - size - offset                                        # where the program ends and the game's zip starts
for dll in ("love.dll", "lua51.dll", "SDL2.dll", "OpenAL32.dll", "mpg123.dll"):
    shutil.copy(GAME / dll, work / "love" / dll)
z = zipfile.ZipFile(io.BytesIO(data[start:]))
for name in ("game/shaders/shadowmap_occlusionmap_render.lua", "game/shaders/shadowmap_shadow_render.lua"):
    (work / "game" / name.split("/")[-1]).write_bytes(z.read(name))

lab = HERE.parent.parent.parent
r = subprocess.run([sys.executable, "-I", str(HERE / "host.py"), str(work / "love"), str(HERE), str(work / "game"), str(lab / "mod" / "um_player3d" / "files"),
                    str(HERE.parent)], capture_output=True, text=True, timeout=240)
log = HERE.parent / "test_log.txt"
print(log.read_text() if log.exists() else "(no log)")
print(r.stdout[-3000:], r.stderr[-3000:], "exit", r.returncode)
sys.exit(r.returncode)
