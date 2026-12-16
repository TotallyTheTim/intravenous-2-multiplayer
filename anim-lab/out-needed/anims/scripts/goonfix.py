"""Clips retargeted on the goon rig (19 bones, out/goon/operator.blend) moved onto the joints the mod's goon mesh has now
(data/goon.lua, 21 bones): same turns, each joint carried along from its parent; the shirt flaps follow the chest.
The same conversion as fit/export.py's clip(), written again so that nothing of fit/ is run."""
import json, re
import numpy as np
from common import *

def goon_skel():
    src = (LAB / "mod" / "um_player3d" / "files" / "data" / "goon.lua").read_text()
    def table(k):
        t = re.search(k + r" = \{((?:\{[^{}]*\},?)+)\}", src).group(1)
        return np.array([[float(x) for x in r.split(",")] for r in re.findall(r"\{([^{}]*)\}", t)])
    return table("heads"), table("tails")

def convert(old):
    s = json.loads((ANIMS / "work" / "skel_goon.json").read_text())
    heads0 = np.array(s["heads"]); par = s["parents"]; heads1, _ = goon_skel(); nb = len(heads1); chest = s["names"].index("Chest")
    out = np.zeros((len(old), nb, 4, 4))
    posed = lambda m, p: m[:3, :3] @ p + m[:3, 3]
    for f, frame in enumerate(old.astype(float)):
        new = out[f]
        for i, j in enumerate(par):                       # parents come before children in the bone order
            m = frame[i]; R = m[:3, :3]
            if j < 0: at = heads1[i] + (posed(m, heads0[i]) - heads0[i])
            else:
                Rp = frame[j][:3, :3]
                slack = posed(m, heads0[i]) - (posed(frame[j], heads0[j]) + Rp @ (heads0[i] - heads0[j]))
                at = posed(new[j], heads1[j]) + Rp @ (heads1[i] - heads1[j]) + slack
            new[i] = np.eye(4); new[i, :3, :3] = R; new[i, :3, 3] = at - R @ heads1[i]
        for i in range(len(par), nb): new[i] = new[chest]
    return out.astype(np.float32)
