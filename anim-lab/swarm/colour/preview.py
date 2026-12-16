"""game | before | after at phone width.   python swarm/colour/preview.py   writes swarm/colour/before_after.png"""
import json, pathlib, sys
import numpy as np
from PIL import Image, ImageDraw, ImageFont
sys.dont_write_bytecode = True
HERE = pathlib.Path(__file__).resolve().parent; sys.path.insert(0, str(HERE))
import colour_fit as C, wardrobe_fit as F

BG = np.array((112, 113, 122)); W = 200

def cut(rgb, on):
    """the figure cut out at its own middle, 40 wide, 56 high, 5x."""
    ys, xs = np.nonzero(on); cy, cx = (ys.min() + ys.max()) // 2, (xs.min() + xs.max()) // 2
    full = np.where(on[..., None], rgb, BG).astype(np.uint8)
    big = np.full((64 * 3, 64 * 3, 3), BG, np.uint8); big[64:128, 64:128] = full
    return Image.fromarray(big[64 + cy - 28:64 + cy + 28, 64 + cx - 20:64 + cx + 20]).resize((W, 280), Image.NEAREST)

def main():
    old = json.loads((C.LAB / "out" / "wardrobe" / "fit" / "results.json").read_text())
    studio = F.Studio(); font = ImageFont.truetype("arial.ttf", 17)
    rows, done = [], {}
    for cid, kind, k in (("bandit1", "corpse", 3), ("bandit4", "corpse", 1), ("bandit2", "corpse", 5), ("bandit1", "standing", 0)):
        if cid not in done: done[cid] = C.fit_one(studio, cid, old["options"], old["characters"][cid])
        o, r, (ds0, ds, up) = done[cid]; c = old["characters"][cid]
        if kind == "corpse":
            ref = o.look["refs"][k]; game = cut(ref["rgb"], ref["on"])
            before = cut(*o.st.paint(ds0[k], np.array(c["ramps"], float), np.array(c["cuts"], float)))
            after = cut(*o.st.paint(ds[k], np.array(r["ramps"], float), np.array(r["cuts"], float)))
            title = f"{cid} corpse" + (" (frame not used in fitting)" if k in o.look["held"] else "")
        else:
            sp = o.look["walk"][0]; game = cut(sp[..., :3], sp[..., 3] > 200)
            _, flat = o.draw(np.zeros(C.NSLOT), 0.0, standing=True)
            before = cut(*o.st.paint(flat[0], np.array(c["ramps"], float), np.array(c["cuts_standing"], float)))
            after = cut(*o.st.paint(up[0], np.array(r["ramps"], float), np.array(r["cuts_standing"], float)))
            title = f"{cid} standing"
        rows.append((title, game, before, after))
    out = Image.new("RGB", (3 * W + 4, len(rows) * 304 + 26), (40, 40, 46)); d = ImageDraw.Draw(out)
    for i, name in enumerate(("game", "before", "after")): d.text((i * (W + 2) + 76, 4), name, font=font, fill=(255, 255, 255))
    for j, (title, *pics) in enumerate(rows):
        y = 26 + j * 304
        d.text((6, y + 3), title, font=font, fill=(255, 220, 140))
        for i, p in enumerate(pics): out.paste(p, (i * (W + 2), y + 24))
    out.save(HERE / "before_after.png")

if __name__ == "__main__":
    main()
