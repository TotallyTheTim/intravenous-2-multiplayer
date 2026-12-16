"""The AK reload_empty without the pixel filter: smooth, high resolution, top camera and 3/4 side.
python smooth.py  ->  ak_reload_smooth.gif, ak_reload_smooth.png"""
import time
import numpy as np
from PIL import Image, ImageDraw
import ak                                   # also puts weapons/ on the path
from render import rot
import poses
ak.SS = 2
N, W = 26, 600
BG = np.array((58, 61, 70), float)
TOP = np.eye(3)
SIDE = rot("x", -58) @ rot("z", 62)         # from the character's left, behind and above

def body_world(frame):
    pos, nor = ak.skinned(frame["bones"])
    pos = pos.reshape(-1, 3, 3) * (-1, -1, 1); nor = nor.reshape(-1, 3, 3) * (-1, -1, 1)       # screen: right, up, height
    return pos, nor / (np.linalg.norm(nor, axis=-1)[..., None] + 1e-12)

def gun_world(faces, R, p):
    V = np.array([[f[2], f[3], f[4]] for f in faces])
    v = np.stack([-V[..., 0] * 1.1, -(V[..., 1] - 10.4), V[..., 2]], -1) @ R.T + p
    return v * (-1, -1, 1)

def tone_points():
    pts = []
    for c, b in zip(ak.BODY["cuts"], ak.BODY["bias"]):
        c = [min(x, 1.2) for x in c]
        x = [c[0] - .18, (c[0] + c[1]) / 2, (c[1] + c[2]) / 2, (c[2] + c[3]) / 2, c[3] + .18]
        pts.append((np.maximum.accumulate(x) + np.arange(5) * 1e-3, b))
    return pts

def draw(view, frame, guns, ramps, body, box, size):
    """box = (left, top, zoom) in view units; guns = [(faces, transform name)]"""
    left, top, zoom = box
    buf = ak.Buffers(*size)
    def xyz(v):
        s = v @ view.T
        return np.stack([(s[..., 0] - left) * zoom, (top - s[..., 1]) * zoom], -1), s[..., 2] * zoom
    pos, nor = body
    xy, z = xyz(pos)
    buf.add(xy, z, nor @ view.T, ak.BODY["mat"], np.zeros(len(pos), int))
    for faces, key, offset in guns:
        _, R, p = frame[key]
        ak.add_held(buf, faces, R, p, (-left * zoom, top * zoom), zoom, view)
    nb = ak.NB
    allramps = ak.BODY["ramps"] + ramps
    points = tone_points() + [(np.array((.08, .33, .57, .81, 1.0)), 0.1)] * len(ramps)
    img = np.tile(BG, (*buf.M.shape, 1))
    n = buf.N / (np.linalg.norm(buf.N, axis=-1)[..., None] + 1e-12)
    lam = np.clip(n @ ak.LIGHT, 0, 1) ** 1.19
    for m in np.unique(buf.M[buf.M >= 0]):
        k = buf.M == m
        x, bias = points[m]
        light = lam[k] + bias
        ramp = np.array(allramps[m], float)
        img[k] = np.stack([np.interp(light, x, ramp[:, c]) for c in range(3)], -1)
    return Image.fromarray(img.astype(np.uint8)).resize(size, Image.LANCZOS)

def main():
    t = time.time()
    stamps = {n: time.strftime("%H:%M:%S", time.localtime((poses.MOD / n).stat().st_mtime))
              for n in ("acts.lua", "pose.lua", "motion.lua", "data/steve.bin", "data/held/ak47.bin")}
    frames = poses.dump([("ak47", "reload_empty", round(i / (N - 1), 3), 0) for i in range(N)])
    gun, gramps = ak.voxel_ak()
    mag, pramps = ak.props_faces("mag")
    mag = [(f[0] + len(gramps), *f[1:]) for f in mag]
    ramps = list(gramps) + list(pramps)
    bodies = [body_world(f) for f in frames]
    views = []
    for view in (TOP, SIDE):
        lo, hi = np.full(2, 1e9), np.full(2, -1e9)
        for f, b in zip(frames, bodies):
            for v in [b[0], gun_world(gun, *f["gun"][1:])] + ([gun_world(mag, *f["prop"][1:])] if "prop" in f else []):
                s = (v.reshape(-1, 3) @ view.T)[:, :2]
                lo = np.minimum(lo, s.min(0)); hi = np.maximum(hi, s.max(0))
        ext = hi - lo
        zoom = min((W - 40) / ext[0], 640 / ext[1])
        H = int(ext[1] * zoom) + 56
        box = ((lo[0] + hi[0]) / 2 - W / 2 / zoom, hi[1] + 40 / zoom, zoom)
        views.append((view, box, (W, H)))
    shots = []
    for i, (f, b) in enumerate(zip(frames, bodies)):
        guns = [(gun, "gun", 0)] + ([(mag, "prop", 0)] if "prop" in f else [])
        pair = [draw(v, f, guns, ramps, b, box, size) for v, box, size in views]
        for im, label in zip(pair, ("top (game camera)", "3/4 side")):
            d = ImageDraw.Draw(im)
            d.text((12, 8), label, fill=(255, 220, 90), font=ak.font(22))
            d.text((W - 90, 8), f"{i + 1} / {N}", fill=(220, 225, 235), font=ak.font(22))
        shots.append(pair)
        print("frame", i + 1, "prop" if "prop" in f else "", round(time.time() - t), "s", flush=True)
    stacked = []
    for a, b in shots:
        s = Image.new("RGB", (W, a.height + b.height + 4), (25, 26, 32)); s.paste(a, (0, 0)); s.paste(b, (0, a.height + 4)); stacked.append(s)
    pal = stacked[len(stacked) // 2].quantize(255, method=Image.MEDIANCUT)
    gif = [s.quantize(palette=pal, dither=Image.NONE) for s in stacked]
    gif[0].save(ak.SAMPLE / "ak_reload_smooth.gif", save_all=True, append_images=gif[1:], duration=[100] * (N - 1) + [800], loop=0)
    picks = (0, 3, 8, 13, 19, 24)
    w, k = 400, 400 / W
    hs = [int(views[j][2][1] * k) for j in range(2)]
    sheet = Image.new("RGB", (2 * w + 4, len(picks) * (max(hs) + 4)), (25, 26, 32))
    for r, i in enumerate(picks):
        for j in range(2):
            sheet.paste(shots[i][j].resize((w, hs[j]), Image.LANCZOS), (j * (w + 4), r * (max(hs) + 4)))
    sheet.save(ak.SAMPLE / "ak_reload_smooth.png")
    print("sizes", stacked[0].size, sheet.size, "files", stamps)

if __name__ == "__main__": main()
