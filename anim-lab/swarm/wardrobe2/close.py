"""A smooth, large view of one outfit's mesh (not the pixel look): python -B close.py cid out.png"""
import sys, json, numpy as np
from PIL import Image, ImageDraw
import harness as H, fast as F, hoodfit as HF, items2
L, P = H.L, H.P

def raster(V, N, col, size):
    z = np.full((size, size), -1e18); im = np.zeros((size, size, 3)) + (112, 113, 122)
    light = np.array((-0.25, -0.35, 0.9)); light /= np.linalg.norm(light)
    for (a, b, c), n, k in zip(V, N, col):
        den = (b[1] - c[1]) * (a[0] - c[0]) + (c[0] - b[0]) * (a[1] - c[1])
        if abs(den) < 1e-9: continue
        x0, x1 = int(max(np.floor(min(a[0], b[0], c[0])), 0)), int(min(np.ceil(max(a[0], b[0], c[0])), size - 1))
        y0, y1 = int(max(np.floor(min(a[1], b[1], c[1])), 0)), int(min(np.ceil(max(a[1], b[1], c[1])), size - 1))
        if x1 < x0 or y1 < y0: continue
        x, y = np.meshgrid(np.arange(x0, x1 + 1), np.arange(y0, y1 + 1))
        u = ((b[1] - c[1]) * (x - c[0]) + (c[0] - b[0]) * (y - c[1])) / den; v = ((c[1] - a[1]) * (x - c[0]) + (a[0] - c[0]) * (y - c[1])) / den; w = 1 - u - v
        d = u * a[2] + v * b[2] + w * c[2]; view = z[y0:y1 + 1, x0:x1 + 1]
        put = (u >= -1e-6) & (v >= -1e-6) & (w >= -1e-6) & (d > view)
        if not put.any(): continue
        nn = u[..., None] * n[0] + v[..., None] * n[1] + w[..., None] * n[2]; nn /= np.maximum(np.linalg.norm(nn, axis=2, keepdims=True), 1e-9)
        shade = 0.45 + 0.75 * np.clip(nn @ light, 0, 1)
        view[put] = d[put]; im[y0:y1 + 1, x0:x1 + 1][put] = np.clip(k * shade[put][:, None], 0, 255)
    return Image.fromarray(im.astype(np.uint8))

COLOURS = {L.SKIN: (190, 140, 110), L.HOOD: (190, 150, 90), L.ACCENT: (120, 130, 175), L.DARK: (45, 40, 52), L.VEST: (105, 95, 80), L.TOP: (90, 70, 120),
           L.LEGS: (80, 70, 70), L.HAT: (90, 120, 80), L.GLOVE: (100, 80, 60), L.BOOT: (60, 55, 65), L.CUFF: (190, 190, 210)}

def view(o, yaw, pitch, zoom=34, size=520, centre=(0, 0.8, 41.0)):
    m = o["full"]; R = P.rx(np.radians(pitch)) @ P.rz(np.radians(yaw))      # camera looks along +y after the turn, z up
    q = (m["pos"] - centre) @ R.T; n = m["nrm"] @ R.T
    V = np.stack([size / 2 + q[:, 0] * zoom, size / 2 - q[:, 2] * zoom, -q[:, 1]], 1)
    Nn = np.stack([n[:, 0], -n[:, 2], -n[:, 1]], 1)
    col = np.array([COLOURS.get(int(k), (120, 110, 130)) for k in m["mat"]], float)
    col *= 1 + 0.55 * np.where(np.isin(m["mat"], (L.HOOD,)), m["relief"], 0.0)[:, None]      # the hood's painted shading
    return raster(V[m["idx"]], Nn[m["idx"]], col, size)

if __name__ == "__main__":
    lab = H.Lab(); cid = sys.argv[1]
    shape = {}
    o = F.Piece(lab, cid).with_piece(shape)
    shots = [("back", 180, 0), ("back three-quarter", 140, 22), ("side", 90, 5), ("front three-quarter", 35, 20), ("from above", 0, 90)]
    ims = []
    for name, yaw, pitch in shots:
        im = view(o, yaw, pitch); ImageDraw.Draw(im).text((8, 6), name, fill=(255, 255, 255)); ims.append(im)
    out = Image.new("RGB", (520 * 3, 520 * 2), (30, 30, 34))
    for i, im in enumerate(ims): out.paste(im, ((i % 3) * 520, (i // 3) * 520))
    out.save(sys.argv[2]); print(sys.argv[2])
