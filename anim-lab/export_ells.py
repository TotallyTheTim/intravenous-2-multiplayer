"""Export every calibration frame's posed body (ellipsoids) to JSON for the headless Blender renderer.
   python export_ells.py [calib.json] -> out/blender/frames.json (+ reference rect sizes for pixelate.py)"""
import json, sys, pathlib
import numpy as np
import render3d as R, calib
from catalog import OUT

src = pathlib.Path(sys.argv[1]) if len(sys.argv) > 1 else OUT / "calib.json"
d = json.loads(src.read_text()); shape = {**R.SHAPE0, **d["shape"]}
fr = calib.frames(); out = []
for i, (f, pose) in enumerate(zip(fr, d["poses"])):
    ells = R.build(pose, shape, f["weapon"])
    ys, xs = np.nonzero(f["mask"]); box = [int(xs.min()), int(ys.min()), int(xs.max() - xs.min() + 1), int(ys.max() - ys.min() + 1)]
    out.append(dict(id=i, anim=f["anim"], weapon=f["weapon"], ref_box=box, parts=[
        dict(part=e.part, c=[float(v) for v in e.c], m=[[float(v) for v in row] for row in (e.R * e.r)]) for e in ells]))
(OUT / "blender").mkdir(exist_ok=True)
(OUT / "blender" / "frames.json").write_text(json.dumps(dict(canvas=R.CANVAS, colors=R.PARTS, frames=out)))
print(len(out), "frames exported from", src.name)
