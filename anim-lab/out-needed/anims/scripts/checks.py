"""Broken-pose checks on every exported clip -> ../checks.json. Units are game pixels, degrees."""
import json
import numpy as np
from common import *
from render import model, load_clip, DATA
from posemath import skel

def measure(rig, path):
    c = load_clip(path, rig); m = model(rig); s = skel(rig); names = s["names"]; B = names.index; H = s["heads"]
    par = s["parents"]; low, joint = [], 0.0
    pos = np.c_[m.pos, np.ones(len(m.pos))].astype(float)
    for f in c:
        v = sum(np.einsum("nij,nj->ni", f[m.bi[:, k]][:, :3, :], pos) * m.bw[:, k:k + 1] for k in range(4))
        low.append(float(v[:, 2].min()))
    rest = float(m.pos[:, 2].min())
    at = lambda f, n: f[B(n)][:3, :3] @ H[B(n)] + f[B(n)][:3, 3]
    for f in c:                                               # does every bone still hang on its parent?
        for i, p in enumerate(par):
            if p < 0 or names[i].startswith(("Flap", "Clavicle", "UpperArm")): continue      # shoulders may lift (shrug)
            a = f[i][:3, :3] @ H[i] + f[i][:3, 3]; b = f[p][:3, :3] @ H[i] + f[p][:3, 3]
            joint = max(joint, float(np.linalg.norm(a - b)))
    hips = np.array([at(f, "Hips") for f in c])
    face = [float(np.degrees(np.arctan2(*(lambda d: (d[0], -d[1]))(f[B("Chest")][:3, :3] @ np.array([0, -1.0, 0]))))) for f in c]
    inside = 0.0                                              # how deep hands and elbows go into the trunk
    for f in c:
        a, b = at(f, "Hips"), at(f, "Neck")
        for n in ("Hand.L", "Hand.R", "ForeArm.L", "ForeArm.R"):
            p = at(f, n); t = np.clip(np.dot(p - a, b - a) / np.dot(b - a, b - a), 0, 1)
            inside = max(inside, 4.0 - float(np.linalg.norm(p - (a + t * (b - a)))))
    return dict(frames=len(c), floor=round(rest - min(low), 2), drift=round(float(np.linalg.norm((hips - hips[0])[:, :2], axis=1).max()), 2),
                off_centre=round(float(np.linalg.norm(hips[:, :2].mean(0))), 2), facing=round(max(face, key=abs), 1),
                torn=round(joint, 2), in_trunk=round(max(inside, 0), 2))

def flags(r):
    out = []
    if r["floor"] > 1.5: out.append(f"goes {r['floor']} px under the floor")
    if r["drift"] > 6: out.append(f"hips travel {r['drift']} px from the first frame")
    if abs(r["facing"]) > 50: out.append(f"chest turns {r['facing']} deg off straight ahead")
    if r["torn"] > 1.0: out.append(f"a joint comes apart by {r['torn']} px")
    if r["in_trunk"] > 0.5: out.append(f"an arm is {r['in_trunk']} px inside the trunk")
    return out

if __name__ == "__main__":
    out = {}
    for d in ("clips", "clips_unsure"):
        for rig in ("player", "goon"):
            for f in sorted((ANIMS / d / rig).glob("*.bin")):
                r = measure(rig, f); r["flags"] = flags(r); out[f"{d}/{rig}/{f.stem}"] = r
                print(f"{d}/{rig}/{f.stem:22s}", {k: v for k, v in r.items() if k != "flags"}, "; ".join(r["flags"]))
    ref = {n: measure("player", DATA / f"{n}.bin") for n in ("idle", "walk")}
    ref["goon_idle"] = measure("goon", DATA / "goon_idle.bin")
    print("mod's own:", ref)
    (ANIMS / "checks.json").write_text(json.dumps(dict(clips=out, mod=ref), indent=1))
