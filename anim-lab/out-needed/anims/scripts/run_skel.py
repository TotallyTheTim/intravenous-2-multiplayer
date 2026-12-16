import json, subprocess
from common import *
names = "Hips Spine Chest Neck Head Clavicle.L UpperArm.L ForeArm.L Hand.L Clavicle.R UpperArm.R ForeArm.R Hand.R UpperLeg.L LowerLeg.L Foot.L UpperLeg.R LowerLeg.R Foot.R Flap.L Flap.R".split()
for rig in ("player", "goon"):
    r = subprocess.run([str(BLENDER), "-b", str(RIGS[rig]), "-P", str(HERE / "skel.py"), "--", str(ANIMS / "work" / f"skel_{rig}.json"), json.dumps(names)], capture_output=True, text=True)
    print(rig, [l for l in r.stdout.splitlines() if l.startswith("JOB")], r.stderr[-300:])
    d = json.loads((ANIMS / "work" / f"skel_{rig}.json").read_text())
    print(d["parents"]); print([[round(v, 2) for v in h] for h in d["heads"]])
