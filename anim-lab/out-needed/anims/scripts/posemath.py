"""Poses as skin matrices (frames x bones x 4x4) <-> local bone rotations + hip position, and blends of them.
The same maths as ../lua/blend.lua, in numpy, for building composite clips and for checks."""
import json
import numpy as np
from common import *
from goonfix import goon_skel

UPPER = ("Spine Chest Neck Head Clavicle.L UpperArm.L ForeArm.L Hand.L Clavicle.R UpperArm.R ForeArm.R Hand.R Flap.L Flap.R").split()
def skel(rig):
    s = json.loads((ANIMS / "work" / f"skel_{rig}.json").read_text())
    names, parents, heads = list(s["names"]), list(s["parents"]), np.array(s["heads"], float)
    if rig == "goon":
        heads = goon_skel()[0]
        for n in ("Flap.L", "Flap.R"): names.append(n); parents.append(names.index("Chest"))
    return dict(names=names, parents=parents, heads=heads)

def quat(R):
    w = np.sqrt(max(0.0, 1 + R[0, 0] + R[1, 1] + R[2, 2])) / 2
    q = np.array([w, np.copysign(np.sqrt(max(0, 1 + R[0, 0] - R[1, 1] - R[2, 2])) / 2, R[2, 1] - R[1, 2]),
                  np.copysign(np.sqrt(max(0, 1 - R[0, 0] + R[1, 1] - R[2, 2])) / 2, R[0, 2] - R[2, 0]),
                  np.copysign(np.sqrt(max(0, 1 - R[0, 0] - R[1, 1] + R[2, 2])) / 2, R[1, 0] - R[0, 1])])
    return q / np.linalg.norm(q)
def mat(q):
    w, x, y, z = q
    return np.array([[1 - 2 * (y * y + z * z), 2 * (x * y - w * z), 2 * (x * z + w * y)],
                     [2 * (x * y + w * z), 1 - 2 * (x * x + z * z), 2 * (y * z - w * x)],
                     [2 * (x * z - w * y), 2 * (y * z + w * x), 1 - 2 * (x * x + y * y)]])
def mix(a, b, w):
    if np.dot(a, b) < 0: b = -b
    q = a * (1 - w) + b * w
    return q / np.linalg.norm(q)

def apart(pose, s):
    R = [m[:3, :3].astype(float) for m in pose]
    local = [quat(R[i] if p < 0 else R[p].T @ R[i]) for i, p in enumerate(s["parents"])]
    root = pose[0][:3, :3] @ s["heads"][0] + pose[0][:3, 3]
    return local, root
def together(local, root, s):
    nb = len(s["parents"]); out = np.zeros((nb, 4, 4), np.float32); R = [None] * nb; at = [None] * nb
    for i, p in enumerate(s["parents"]):
        h = s["heads"][i]
        if p < 0: R[i], at[i] = mat(local[i]), root
        else:
            R[i] = R[p] @ mat(local[i]); at[i] = at[p] + R[p] @ (h - s["heads"][p])
        out[i] = np.eye(4); out[i, :3, :3] = R[i]; out[i, :3, 3] = at[i] - R[i] @ h
    return out
def compose(base, over, s, bones, weight=1.0, world=False):
    """frames of `base` with the given bones' local rotations taken from `over` (stretched to the same length).
    world: the upper body keeps the direction it has in `over` instead of turning with the hips of `base`."""
    n = len(base); out = []
    for f in range(n):
        o = over[round(f * (len(over) - 1) / max(n - 1, 1))]
        la, ra = apart(base[f], s); lb, _ = apart(o, s)
        if world:
            i = s["names"].index("Spine")
            lb[i] = quat(mat(la[0]).T @ mat(lb[0]) @ mat(lb[i]))
        out.append(together([mix(a, b, weight) if s["names"][i] in bones else a for i, (a, b) in enumerate(zip(la, lb))], ra, s))
    return np.array(out, np.float32)
def load(path, nb): return np.fromfile(path, np.float32).reshape(-1, nb, 4, 4)
