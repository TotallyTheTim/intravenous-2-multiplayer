"""Does this batch export give the same bytes as the mod's own idle.bin / walk.bin?"""
from common import *
import numpy as np
w = ANIMS / "work" / "verify"
blender("player", [dict(lib="ual1", action="Walk_Loop", count=16, out=w / "walk.bin"), dict(lib="ual1", action="Idle_Loop", count=10, out=w / "idle.bin")], "verify")
for n in ("walk", "idle"):
    a = np.fromfile(w / f"{n}.bin", np.float32); b = np.fromfile(LAB / "mod" / "um_player3d" / "files" / "data" / f"{n}.bin", np.float32)
    print(n, a.shape, b.shape, "max diff", np.abs(a - b).max() if a.shape == b.shape else "shape differs")
