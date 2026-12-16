"""Top-down GIF of an exported animation with the operator's skin-pass shading (p_anim in skin.json).
   python anim_gif.py <frames.npz> <name>  -> out/operator/<name>.gif (whole body | upper body as the game layers it) + <name>_frames.png"""
import json, sys
import numpy as np
from PIL import Image
import draw, skin
from catalog import OUT

npz, name = sys.argv[1], sys.argv[2]
data = dict(np.load(npz)); n = int(data["meta|frames"]); ms = int(round(float(data["meta|seconds"]) * 1000 / n / 10)) * 10
p = json.load(open("skin.json"))["p_anim"]; p["legparts"] = data["meta|legparts"].tolist(); p["headparts"] = data["meta|headparts"].tolist()
def frames(legs):
    skin.d = data if legs else {k: v for k, v in data.items()}
    if legs: skin.d = {k: (np.zeros_like(v) if k.endswith("|leg") else v) for k, v in data.items()}
    skin.STATIC.clear()
    return [draw.render(skin.buffers(f"f{i:02d}", np.zeros(8)), p, skin.KEEP)[0] for i in range(n)]
full, upper = frames(True), frames(False)
ys, xs = np.nonzero(np.any([f[..., 3] > 0 for f in full + upper], axis=0)); y0, y1, x0, x1 = ys.min() - 2, ys.max() + 3, xs.min() - 2, xs.max() + 3
w, h, Z = x1 - x0, y1 - y0, 10
def canvas(a, b):
    im = Image.new("RGBA", (w * 2 + 6, h), (58, 60, 70, 255))
    im.alpha_composite(Image.fromarray(a[y0:y1, x0:x1], "RGBA"), (0, 0)); im.alpha_composite(Image.fromarray(b[y0:y1, x0:x1], "RGBA"), (w + 6, 0))
    return im.resize((im.width * Z, h * Z), Image.NEAREST).convert("RGB")
ims = [canvas(a, b) for a, b in zip(full, upper)]
ims[0].save(OUT / "operator" / f"{name}.gif", save_all=True, append_images=ims[1:], duration=ms, loop=0, disposal=1)
cols = 7; tile = [canvas(a, b) for a, b in zip(full, upper)]; tw, th = tile[0].width // 2, tile[0].height // 2
sheet = Image.new("RGB", (tw * cols, th * ((n + cols - 1) // cols)), (58, 60, 70))
for i, t in enumerate(tile): sheet.paste(t.resize((tw, th), Image.NEAREST), (i % cols * tw, i // cols * th))
sheet.save(OUT / "operator" / f"{name}_frames.png")
print("GIF", n, "frames at", ms, "ms,", ims[0].size)
