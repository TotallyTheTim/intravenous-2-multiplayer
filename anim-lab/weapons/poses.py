"""The reload pose of every gun, from the mod's own Lua run in LuaJIT (out/anims/scripts/runlua.py)."""
import sys, subprocess
import numpy as np
from lib import HERE, REF
from contact import NAMES
MOD = HERE.parent / "mod" / "um_player3d" / "files"
RUNLUA = HERE.parent / "out" / "anims" / "scripts" / "runlua.py"
# the action the game plays for each gun's reload, at a moment when the gun is fully tipped and the left hand is away
def action(n):
    if n in ("870", "auto5", "m4s90"): return "reload_loop", 0.88
    if n in ("revolver", "r700", "vp9"): return "reload_insert", 0.85 if n != "vp9" else 0.2
    return "reload", 0.45

def dump(jobs):
    out = REF / "reload" / "poses.txt"; out.parent.mkdir(parents=True, exist_ok=True)
    spec = ",".join(f"{g}:{a}:{p}:{pr}" for g, a, p, pr in jobs)
    r = subprocess.run([sys.executable, str(RUNLUA), str(HERE / "reload_dump.lua"), MOD.as_posix(), out.as_posix(), spec], capture_output=True, text=True)
    if r.returncode: raise SystemExit(r.stdout + r.stderr)
    frames = []
    for line in out.read_text().splitlines():
        w = line.split()
        if w[0] == "frame": frames.append(dict(name=w[1], action=w[2], p=float(w[3]), prone=w[4] == "1", bones=[]))
        elif w[0] == "bone": frames[-1]["bones"].append(np.array(w[1:], float).reshape(4, 4))
        else: frames[-1][w[0]] = (w[1], np.array(w[2:11], float).reshape(3, 3), np.array(w[11:14], float))
    return frames


