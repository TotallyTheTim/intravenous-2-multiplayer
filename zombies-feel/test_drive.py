"""Drives the zombie feel test in the real game (needs the PC: the game grabs input).
start [map] | lua '<code>' | shot name | stop | deploy"""
import os, pathlib, shutil, subprocess, sys, time
HERE = pathlib.Path(__file__).resolve().parent
GAME = pathlib.Path(r"C:\Program Files (x86)\Steam\steamapps\common\Intravenous 2")
SAVE = pathlib.Path(os.environ["APPDATA"]) / "intravenous2"
H = HERE.parent / "iv2-harness"
UM = str(pathlib.Path.home() / ".claude/plugins/cache/universal-modder/universal-modder/0.2.0/bin/um")
PIDF = HERE / "test.pid"

def lua(code, wait=6):
    out = SAVE / "zf_out.txt"
    for _ in range(50):  # the game may still have it open
        try: out.unlink(missing_ok=True); break
        except PermissionError: time.sleep(0.02)
    tmp = SAVE / "zf_cmd.tmp"
    tmp.write_text(code, encoding="utf8"); tmp.replace(SAVE / "zf_cmd.lua")
    t = time.time()
    while time.time() - t < wait:
        if out.exists():
            time.sleep(0.03); return out.read_text(encoding="utf8", errors="replace")
        time.sleep(0.03)
    return "TIMEOUT"

def pids():
    return set(subprocess.run(["powershell", "-NoProfile", "-Command", "(Get-Process intravenous2 -EA SilentlyContinue).Id"],
                              capture_output=True, text=True).stdout.split())
QUIET = not os.environ.get("ZF_FOCUS")  # default: stay in the background, muted, so the PC stays usable
def focus(pid):
    if not QUIET: subprocess.run(["powershell", "-NoProfile", "-File", str(H / "focus.ps1"), "-ProcId", pid])
def deploy():
    d = GAME / "mods" / "zombies_feel"
    shutil.copytree(HERE / "files", d / "files", dirs_exist_ok=True); shutil.copy(HERE / "metadata", d / "metadata")
    if os.environ.get("ZF_MAIN"): shutil.copy(os.environ["ZF_MAIN"], d / "files" / "main.lua")  # another build, to compare

def start(m):
    before = pids()  # check first: another session's pair must never load this mod
    if before: sys.exit(f"a game is already running: {before}")
    deploy(); (SAVE / "zf_dev.txt").write_text("1"); (SAVE / "zf_log.txt").unlink(missing_ok=True)
    subprocess.Popen([str(GAME / "intravenous2.exe")], cwd=GAME, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, creationflags=8)
    pid = None
    for _ in range(60):
        time.sleep(1); n = pids() - before
        if n: pid = n.pop(); break
    PIDF.write_text(pid or ""); print("pid", pid, flush=True); time.sleep(4); focus(pid)
    for _ in range(40):
        r = lua("return game._zf and game._zf.VERSION", 3)
        if r.startswith("true"): break
        focus(pid)
    print("mod", r, flush=True)
    if QUIET: lua("love.audio.setVolume(0) love.audio.setVolume=function() end return 1")
    time.sleep(3)
    load(m)

def load(m):
    print(lua(f'loadingScreen.finished=false _ZGO=nil game._zfTick=nil game.loadMap("{m}") return 1', 60))
    for k in range(80):
        r = lua('if loadingScreen.finished and not _ZGO then _ZGO=true loadingScreen:attemptGoToGame() end '
                'if dialogueHandler and dialogueHandler.isActive and dialogueHandler:isActive() then love.keypressed("space","space",false) love.keyreleased("space","space") return "talk" end '
                'local l=loadoutSelectionMenu if l and l.loadoutMenuOpen and l.loadoutFrame then l.loadoutFrame:kill() return "loadout" end '
                'return tostring(game.worldObject~=nil).." "..tostring(game.levelTime)', 20)
        print(r, end=" ", flush=True)
        p = r.split()
        if k > 4 and len(p) == 2 and p[1] not in ("nil",) and p[1].replace(".", "").isdigit() and float(p[1]) > 1: break
        time.sleep(0.7)
    print()

if __name__ == "__main__":
    c = sys.argv[1]
    if c == "start": start(sys.argv[2] if len(sys.argv) > 2 else "iv2_map3")
    elif c == "deploy": deploy()
    elif c == "restart": load(sys.argv[2] if len(sys.argv) > 2 else "iv2_map3")
    elif c == "hot":  # swap the code in the running level; new sounds or boot.lua need a fresh start
        shutil.copy(HERE / "files" / "main.lua", SAVE / "zf_main.lua"); print(lua("return game._zf.reload()"))
    elif c == "lua": print(lua(sys.argv[2]))
    elif c == "shot": subprocess.run(["bash", str(H / "mp.sh"), "shot", PIDF.read_text(), sys.argv[2]])
    elif c == "stop":
        subprocess.run(["bash", UM, "win", "kill", PIDF.read_text()]); (SAVE / "zf_dev.txt").unlink(missing_ok=True)
        shutil.rmtree(GAME / "mods" / "zombies_feel", ignore_errors=True)  # other sessions test in this game folder
