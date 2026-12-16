"""How much bigger than the 3D shape does each body part come out in pixels?  python hand_size.py [frames.npz]"""
import json, sys
import numpy as np
import draw, skin, opt_light as O

data = dict(np.load(sys.argv[1] if len(sys.argv) > 1 else "out/operator/walk.npz")); n = int(data["meta|frames"])
p = json.load(open("skin.json"))[sys.argv[2] if len(sys.argv) > 2 else "p_shaded"]; skin.d = data
def measure():
    skin.STATIC.clear(); tot = {}
    for i in range(n):
        name = f"f{i:02d}"; b = skin.buffers(name, np.zeros(8)); o, label = draw.render(b, p, skin.KEEP)
        on = b["frac"] >= p["cover"]; arm = (b["m"] == O.NAMES.index("skin")) & (b["q"] >= 0)
        rim = (o[..., 3] > 0) & ~on
        for k, v in (("true area of the 3D arms", b["frac"][arm].sum()), ("arm pixels filled", (arm & on).sum()),
                     ("arm pixels with outline", ((label == O.NAMES.index("skin")) & (o[..., 3] > 0)).sum())):
            tot[k] = tot.get(k, 0) + float(v) / n
    return tot
if __name__ == "__main__":
    print("cover threshold", round(p["cover"], 2))
    for k, v in measure().items(): print(f"  {k:26s} {v:6.1f} px")
