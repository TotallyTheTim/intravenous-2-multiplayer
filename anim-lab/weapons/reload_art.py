"""The game's own reload frames of each weapon."""
from PIL import Image, ImageDraw
from lib import *
from contact import NAMES
acts = {s: atlas(s) for s in SHEETS}
ACTION = ("reload_fast", "reload", "reload_full_reload")
def frames(name):
    h = NAMES[name][2]
    if not h: return None, []
    for action in ACTION:
        for who in ("player", "sean", "gideon"):
            out = []
            for i in range(1, 80):
                for s in SHEETS:
                    k = f"{who}_{h}_{action}_{i}"
                    if k in acts[s]: out.append(crop(s, acts[s][k])); break
                else: break
            if out: return action, out
    return None, []
if __name__ == "__main__":
    ns = [n for n in NAMES if frames(n)[1]]
    for part in range(0, len(ns), 6):
        group = ns[part:part + 6]; k = 4; n = 12
        sheet = Image.new("RGB", (n * 36 * k, len(group) * 50 * k), (110, 112, 120)); d = ImageDraw.Draw(sheet)
        for r, name in enumerate(group):
            a, fr = frames(name)
            for j in range(n):
                i = round(j * (len(fr) - 1) / (n - 1)); im = fr[i]
                t = im.resize((im.width * k, im.height * k), Image.NEAREST)
                sheet.paste(t, (j * 36 * k + (36 * k - t.width) // 2, r * 50 * k + 12), t)
                d.text((j * 36 * k + 4, r * 50 * k + 2), f"{name} {i+1}/{len(fr)}", fill=(255, 255, 0))
        sheet.save(REF / f"reload_art{part//6}.png")
