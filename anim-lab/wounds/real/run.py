"""The mod's real renderer (shaders, goons, bodies, blood) without the game running: host.py boots a temp copy of the
game's love.dll and main.lua drives playerAvatar.draw with stand-ins for the game.
usage: python run.py <scene|time> [old]      pictures and log go to out/gore/real/"""
import pathlib, shutil, subprocess, sys, tempfile
HERE = pathlib.Path(__file__).resolve().parent
LAB = HERE.parent.parent
GAME = pathlib.Path(r"C:\Program Files (x86)\Steam\steamapps\common\Intravenous 3 Borderline")
dlls = pathlib.Path(tempfile.gettempdir()) / "um_wound_love"
dlls.mkdir(exist_ok=True)
for d in ("love.dll", "lua51.dll", "SDL2.dll", "OpenAL32.dll", "mpg123.dll"):
    if not (dlls / d).exists(): shutil.copy(GAME / d, dlls / d)
scene, old = sys.argv[1], "old" in sys.argv[2:]
out = LAB / "out" / "gore" / "real"
out.mkdir(parents=True, exist_ok=True)
mod = LAB / "mod" / "um_player3d" / "files"
files = LAB / "out" / "gore" / "backup" if old else mod
name = scene + ("_old" if old else "")
r = subprocess.run([sys.executable, "-I", str(HERE / "host.py"), str(dlls), str(HERE), str(files), str(mod), str(out / name), scene],
                   capture_output=True, text=True, timeout=110)
log = out / (name + ".txt")
print(log.read_text(errors="replace")[-6000:] if log.exists() else "(no log)")
print(r.stdout[-1500:], r.stderr[-1500:], "exit", r.returncode)
