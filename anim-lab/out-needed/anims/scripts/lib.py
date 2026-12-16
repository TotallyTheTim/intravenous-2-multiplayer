"""Every clip of the two packs, retargeted onto the player rig, 12 frames each: the screening set."""
from common import *
jobs = [dict(lib=lib, action=a, count=12, out=ANIMS / "work" / "lib" / f"{lib}__{a}.bin") for lib in PACKS for a in glb_actions(PACKS[lib]) if a != "A_TPose"]
print(blender("player", jobs, "lib"), "clips")
