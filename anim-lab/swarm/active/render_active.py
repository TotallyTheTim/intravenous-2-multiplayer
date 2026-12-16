"""Draws sim_active.lua's frames (bandit1 mesh, outfit ramps) as a 600 px GIF: side view and top view per case.
python -B render_active.py <mod files folder> <frames folder> <out.gif>"""
import sys, re
from multiprocessing import Pool
from pathlib import Path
import numpy as np
from PIL import Image, ImageDraw, ImageFont

DATA, FR, OUT = Path(sys.argv[1]) / "data", Path(sys.argv[2]), Path(sys.argv[3]) if len(sys.argv) > 3 else None
PPM = 53.5 / 1.8
V = np.fromfile(DATA / "outfits/bandit1.bin", "<f4").reshape(-1, 17).astype(float)
I = np.fromfile(DATA / "outfits/bandit1.idx", "<u4").reshape(-1, 3).astype(int)
MAT = np.array(Image.open(DATA / "outfits/matid.png").convert("RGBA"))
src = (DATA / "outfits/outfits.lua").read_text()
i = src.index("ramps = {", src.index("bandit1 ="))
RAMPS = np.array([float(x) for x in re.findall(r"[\d.]+", src[i:src.index("cuts =", i)])]).reshape(-1, 5, 3)
pos, nrm = np.c_[V[:, :3], np.ones(len(V))], V[:, 3:6]
u = np.clip((V[:, 6] * MAT.shape[1]).astype(int), 0, MAT.shape[1] - 1)
v = np.clip((V[:, 7] * MAT.shape[0]).astype(int), 0, MAT.shape[0] - 1)
mat = MAT[v, u, 0][I[:, 0]].astype(int)
bi, bw = V[:, 8:12].astype(int), V[:, 12:16]
BG, MINOR, INK, DARK, FLOOR = (214, 209, 198), (188, 183, 172), (24, 24, 28), (38, 36, 34), (120, 112, 100)

def load(name):
    rows = [np.array(l.split(), float) for l in (FR / f"frames_{name}.txt").read_text().splitlines()]
    return [(r[0], int(r[1]), r[2:].reshape(-1, 4, 4)) for r in rows]

def blend(bones):
    b = np.tile(np.eye(4), (max(int(bi.max()) + 1, len(bones)), 1, 1)); b[:len(bones)] = bones
    return np.einsum("vk,vkij->vij", bw, b[bi])

def tris(bones, view):
    m = blend(bones)
    p = np.einsum("vij,vj->vi", m, pos)[:, :3]
    n = np.einsum("vij,vj->vi", m[:, :3, :3], nrm)
    if view == "top":
        q, d, toward, light = p[:, [0, 1]], p[:, 2], n[:, 2], (-0.35, 0.35, 0.87)
    elif view == "y":          # from his left: he faces the left of the picture
        q, d, toward, light = p[:, [1, 2]], p[:, 0], n[:, 0], (0.75, -0.3, 0.6)
    else:                      # from the front
        q, d, toward, light = p[:, [0, 2]], -p[:, 1], -n[:, 1], (-0.3, -0.75, 0.6)
    light = np.array(light) / np.linalg.norm(light)
    shade = (n / np.maximum(np.linalg.norm(n, axis=1, keepdims=True), 1e-9)) @ light
    level = np.digitize(shade[I].mean(1), [0.05, 0.4, 0.65, 0.92])
    col = RAMPS[np.clip(mat, 0, len(RAMPS) - 1), level].astype(int)
    order = np.argsort(d[I].mean(1))
    return q[I], order[toward[I].mean(1)[order] > -0.1], col

def paint(im, tri, ox, oy, scale, ss=2):
    q, order, col = tri
    big = Image.new("RGBA", (im.width * ss, im.height * ss), (0, 0, 0, 0))
    d = ImageDraw.Draw(big)
    pts = (q * [scale, -scale] + [ox, oy]) * ss
    for t in order:
        d.polygon([tuple(x) for x in pts[t]], fill=(*col[t], 255))
    im.alpha_composite(big.resize(im.size, Image.BOX))

def font(px, bold=True):
    return ImageFont.truetype("C:/Windows/Fonts/" + ("arialbd.ttf" if bold else "arial.ttf"), px)

SW, TW, CH, S = 360, 240, 124, 1.75
def cell(rows, k, view, w, ox, oy):
    im = Image.new("RGBA", (w, CH), BG)
    d = ImageDraw.Draw(im)
    g = PPM * S / 2
    for j in range(-12, 13):
        if view == "top":
            d.line([(0, oy + j * g), (w, oy + j * g)], fill=MINOR)
        d.line([(ox + j * g, 0), (ox + j * g, CH if view == "top" else oy)], fill=MINOR)
    if view != "top":
        d.rectangle([0, oy, w, CH], fill=FLOOR)
    paint(im, tris(rows[k][2], view), ox, oy, S)
    return im.convert("RGB")

def row(case):
    name, title, side, T, hit = case
    rows = load(name)
    out = []
    for k in FRAMES:
        a = cell(rows, k, side, SW, SW / 2, CH - 8)
        b = cell(rows, k, "top", TW, TW / 2, CH / 2)
        im = Image.new("RGB", (600, CH + 22), DARK)
        im.paste(a, (0, 22)); im.paste(b, (SW, 22))
        d = ImageDraw.Draw(im)
        d.line([(SW, 22), (SW, CH + 22)], fill=DARK, width=2)
        label = title if T == "-" else f"{title} · {float(T):.2f} s" if float(T) > 0 else f"{title} · 0 s"
        d.text((6, 11), label, font=font(15), fill=(255, 214, 90), anchor="lm")
        if True:
            s, holding = rows[k][0], rows[k][1]
            d.rectangle([SW + 8, 6, SW + 108, 16], outline=(150, 146, 138))
            if s > 0.005:
                d.rectangle([SW + 9, 7, SW + 9 + int(98 * s), 15], fill=(226, 80, 60))
            d.text((SW + 116, 11), "balancing" if holding and k > int(hit) else "", font=font(12, False), fill=(214, 209, 198), anchor="lm")
        out.append(im)
    return out

FRAMES = list(range(0, 91))
def main():
    cases = [l.split("|") for l in (FR / "cases.txt").read_text().splitlines()]
    with Pool() as pool:
        rows = pool.map(row, cases)
    frames = []
    for i in range(len(FRAMES)):
        im = Image.new("RGB", (600, 24 + len(rows) * (CH + 22)), DARK)
        d = ImageDraw.Draw(im)
        d.text((8, 12), "side view", font=font(13, False), fill=(200, 196, 188), anchor="lm")
        d.text((SW + 8, 12), "top view", font=font(13, False), fill=(200, 196, 188), anchor="lm")
        d.text((592, 12), f"{max(0, FRAMES[i] - 6) / 30:.1f} s", font=font(13, False), fill=(200, 196, 188), anchor="rm")
        for j, r in enumerate(rows):
            im.paste(r[i], (0, 24 + j * (CH + 22)))
        frames.append(im)
    dur = ([30, 30, 40] * 40)[:len(frames)]
    dur[0], dur[-1] = 800, 2000
    ref = Image.new("RGB", (600, frames[0].height * 2))
    ref.paste(frames[8], (0, 0)); ref.paste(frames[-1], (0, frames[0].height))
    pal = ref.quantize(128, method=Image.Quantize.MEDIANCUT, dither=Image.Dither.NONE)
    q = [f.quantize(palette=pal, dither=Image.Dither.NONE) for f in frames]
    q[0].save(OUT, save_all=True, append_images=q[1:], duration=dur, loop=0, optimize=True)
    pick = [6, 12, 18, 24, 30, 42, 78]
    strip = Image.new("RGB", (600 * len(pick), frames[0].height), DARK)
    for j, k in enumerate(pick):
        strip.paste(frames[k], (600 * j, 0))
    strip.save(OUT.with_name(OUT.stem + "_strip.png"))
    print(OUT, OUT.stat().st_size)

if __name__ == "__main__":
    main()
