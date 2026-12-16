"""installed | new materials | game, a few outfits to a sheet: python -B msheets.py"""
import sys, json, multiprocessing
import numpy as np
from PIL import Image
import harness as H, materials as M
L = H.L
GROUPS = [["bandit1", "bandit2", "bandit3", "bandit4"], ["police", "motor", "bodyg", "truck"], ["merc", "gideon", "chef", "dj"], ["ped1", "ped2", "ped3", "ped4"]]

def block(lab, cid):
    r = json.loads((M.OUT / f"{cid}.json").read_text())
    keep = lab.mesh; lab.mesh = lambda c, ch: lab.installed(c)
    try: _, before = lab.evaluate(cid)
    finally: lab.mesh = keep
    views = M.Views(lab, cid)
    mat = {k: (np.array(v, float) if isinstance(v, list) else v) for k, v in r["material"].items()}
    after = {}
    for k, v in views.v.items():
        rgb, a = views.paint(v, mat)
        after[("top", k) if isinstance(k, tuple) else k] = np.dstack([rgb, a * 255]).astype(np.uint8)
    keys = [("top", ("idle", 0))] + ([2, 4, 6, 8] if 6 in lab.data["refs"][cid] else [1, 2, 3, 4])
    path = H.HERE / f"_m_{cid}.png"
    H.sheet(lab, path, [(cid, before, after, f"{r['installed']:.1f} -> {r['after']['total']:.1f}")], keys, 4)
    return path

if __name__ == "__main__":
    lab = H.Lab()
    for n, g in enumerate(GROUPS, 1):
        ims = [Image.open(block(lab, c)) for c in g]
        out = Image.new("RGB", (sum(i.width for i in ims) + 8 * (len(ims) - 1), max(i.height for i in ims)), (70, 70, 76)); x = 0
        for i in ims: out.paste(i, (x, 0)); x += i.width + 8
        out.save(H.HERE / f"materials_{n}.png"); print(f"materials_{n}.png", out.size)
