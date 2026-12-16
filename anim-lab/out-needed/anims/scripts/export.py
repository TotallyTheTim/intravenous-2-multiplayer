"""Every clip rated close -> ../clips/<rig>/<id>.bin, and the candidates the transition work needs -> ../clips_unsure/.
Player: 19 bones (same files as idle.bin / walk.bin). Goon: 21 bones (same as goon_idle.bin). python export.py"""
import shutil, pathlib
import numpy as np
from common import *
from goonfix import convert
from posemath import *

def u1(a, **k): return dict(lib="ual1", action=a, **k)
def u2(a, **k): return dict(lib="ual2", action=a, **k)
GUNCLASS = {"pistol": "mk23", "p89": "p89", "revolver": "revolver", "smg": "mp5", "long": "m4", "shotgun": "870", "rifle": "r700"}
BREATHE = {"pistol": 10, "p89": 10, "revolver": 10, "smg": 13, "long": 12, "shotgun": 14, "rifle": 13}

# id: (job, frames)
JOBS = {"idle_unarmed": (u1("Idle_Loop", square=True), 10), "walk_unarmed": (u1("Walk_Loop"), 16),
        "interact": (u1("Interact", square="ends"), 10), "take_item": (u1("Interact", square="ends"), 10)}
for k, g in GUNCLASS.items():
    JOBS[f"idle_{k}"] = (u1("Idle_Loop", gun=g), BREATHE[k]); JOBS[f"walk_{k}"] = (u1("Walk_Loop", gun=g), 14)
PLAYER_ONLY = {"gesture_no": (u2("Idle_No_Loop", square=True), 10)}
PARTS = {"_interact8": (u1("Interact", square="ends"), 8), "_interact10": (u1("Interact", square="ends"), 10), "_yes": (u2("Yes", square=True), 10)}
UNSURE = {"run_sprint": (u1("Sprint_Loop"), 14), "run_jog": (u1("Jog_Fwd_Loop"), 14),
          "vault_climbup": (u2("ClimbUp_1m"), 19), "vault_climbup_mirror": (u2("ClimbUp_1m", mirror=True), 19),
          "walk_unarmed_mirror": (u1("Walk_Loop", mirror=True), 16), "reload_pistol": (u1("Pistol_Reload"), 18)}
ARM_L = ("Clavicle.L", "UpperArm.L", "ForeArm.L", "Hand.L")

def run(rig, table, folder):
    folder.mkdir(parents=True, exist_ok=True)
    blender(rig, [dict(j, count=n, out=folder / f"{k}.bin") for k, (j, n) in table.items()], "export_" + rig)

def main():
    clips, unsure, parts = ANIMS / "clips", ANIMS / "clips_unsure", ANIMS / "work" / "parts"
    for d in (clips, unsure): shutil.rmtree(d, ignore_errors=True)
    run("player", {**JOBS, **PLAYER_ONLY}, clips / "player"); run("player", PARTS, parts / "player"); run("player", UNSURE, unsure / "player")
    raw = ANIMS / "work" / "goon_raw"
    run("goon", JOBS, raw); run("goon", PARTS, parts / "goon_raw"); run("goon", {k: UNSURE[k] for k in ("run_sprint", "walk_unarmed_mirror")}, raw / "unsure")
    for src, dst in ((raw, clips / "goon"), (parts / "goon_raw", parts / "goon"), (raw / "unsure", unsure / "goon")):
        dst.mkdir(parents=True, exist_ok=True)
        for f in src.glob("*.bin"):
            convert(load(f, 19)).tofile(dst / f.name)
            g = pathlib.Path(str(f) + ".gun.json")
            if g.exists(): shutil.copy(g, dst / g.name)
    # composites: one-handed overlays on a held gun, the head shake / nod on the idle, the calm pistol walk
    for rig, nb in (("player", 19), ("goon", 21)):
        s = skel(rig); out = clips / rig
        for k in GUNCLASS:
            base = load(out / f"idle_{k}.bin", nb)
            base8 = base[[round(i * (len(base) - 1) / 7) for i in range(8)]]
            compose(base8, load(parts / rig / "_interact8.bin", nb), s, ARM_L).tofile(out / f"interact_{k}.bin")
            shutil.copy(out / f"idle_{k}.bin.gun.json", out / f"interact_{k}.bin.gun.json")
    s = skel("player")
    compose(load(clips / "player" / "idle_unarmed.bin", 19), load(parts / "player" / "_yes.bin", 19), s, ("Neck", "Head")).tofile(clips / "player" / "gesture_yes.bin")
    s = skel("goon")
    calm = load(LAB / "mod/um_player3d/files/data/goon_idle.bin", 21)
    walk = load(clips / "goon" / "walk_unarmed.bin", 21)
    calm_long = calm[[round(i * (len(calm) - 1) / (len(walk) - 1)) for i in range(len(walk))]]
    compose(walk, calm_long, s, UPPER, world=True).tofile(clips / "goon" / "walk_pistol_calm.bin")
    shutil.copy(LAB / "mod/um_player3d/files/data/goon_idle.bin", clips / "goon" / "idle_pistol_calm.bin")
    for d in (clips, unsure):
        for f in sorted(d.rglob("*.bin")): print(f.relative_to(ANIMS), f.stat().st_size)
if __name__ == "__main__":
    import pathlib
    main()
