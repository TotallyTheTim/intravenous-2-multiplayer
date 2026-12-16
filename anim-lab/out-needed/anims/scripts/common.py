import json, pathlib, subprocess, sys, re
HERE = pathlib.Path(__file__).resolve().parent; ANIMS = HERE.parent; LAB = ANIMS.parents[1]; OUT = ANIMS.parent
BLENDER = "C:/Program Files/Blender Foundation/Blender 5.3/blender.exe"
RIGS = {"player": OUT / "operator" / "operator.blend", "goon": OUT / "goon" / "operator.blend"}
PACKS = {"ual1": OUT / "packs" / "ual1" / "UAL1_Standard.glb", "ual2": OUT / "packs" / "ual2" / "UAL2_Standard.glb"}
def glb_actions(path):
    b = open(path, "rb").read(); n = int.from_bytes(b[12:16], "little"); j = json.loads(b[20:20 + n])
    return [a["name"] for a in j["animations"]]
def blender(rig, jobs, tag):
    f = ANIMS / "work" / f"jobs_{tag}.json"; f.parent.mkdir(exist_ok=True)
    for j in jobs: j["pack"] = str(PACKS[j["lib"]]); j["out"] = str(j["out"])
    f.write_text(json.dumps(jobs))
    r = subprocess.run([BLENDER, "-b", str(RIGS[rig]), "-P", str(HERE / "export_jobs.py"), "--", str(f)], capture_output=True, text=True)
    done = r.stdout.count("\nJOB ")
    if "Traceback" in r.stdout + r.stderr or done != len(jobs): raise SystemExit(f"{done}/{len(jobs)}\n" + (r.stdout + r.stderr)[-3000:])
    return done
