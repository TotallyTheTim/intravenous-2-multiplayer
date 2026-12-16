import sys, json, pathlib
sys.dont_write_bytecode = True
NEW = pathlib.Path(__file__).resolve().parent; LAB = NEW.parent.parent; sys.path[:0] = [str(NEW.parent / "muscle")]
import numpy as np, lib
from lib import smooth, pixels, font, BG, Image, ImageDraw
import wardrobe_fit as F, wardrobe_lib as L
COL = json.loads((LAB / "swarm" / "colour" / "results.json").read_text())
OLD = LAB / "out" / "ingame" / "modbackup_20261213_131322" / "files" / "data" / "outfits"; NOW = NEW / "work" / "mod" / "um_player3d" / "files" / "data" / "outfits"
def load(d, c):
    rows = np.fromfile(d / f"{c}.bin", np.float32).reshape(-1, 17)[np.fromfile(d / f"{c}.idx", np.uint32)].astype(float)
    mat = np.floor((rows[::3, 6] % 2) * len(L.SLOT)).astype(int)
    return rows, mat, rows[:, 7] - .5
st = lib.studio(); D = st.st.D
def view(rows, mat, relief, pose):
    st.use(rows, mat); D.tri[:, 20] = relief.reshape(-1, 3).mean(1)
    if pose is None:
        d = st.standing("idle", 0); n = int(st.st.meta["bones"]); m = np.tile(np.eye(4), (21, 1, 1)); m[:n] = np.fromfile(lib.S.G.DATA / "idle.bin", np.float32).reshape(-1, n, 4, 4)[0]
    else: d = st.lying(pose); m = D.mats
    skin = (m[D.ubones] * D.uw[..., None, None]).sum(1)
    return d, np.einsum("cij,cj->ci", skin[:, :3, :], D.upos)[D.corner], np.einsum("cij,cj->ci", skin[:, :3, :3], D.unrm)[D.corner]
def game(c, d, lying):
    r = COL[c]; d["light"] = d["light"] - r["rim"] * (1 - np.clip(D.out[..., 6], 0, 1))
    return st.st.paint(d, np.array(r["ramps"], float), np.array(r["cuts" if lying else "cuts_standing"], float))
def yaw(P, a):
    c, s = np.cos(a), np.sin(a); return np.stack([c * P[..., 0] - s * P[..., 1], s * P[..., 0] + c * P[..., 1], P[..., 2]], -1)
def figure(rows, mat, relief, P, N, which, w, h):
    rel = relief * .6
    s = h * .93 / 52.5
    if which == "front": return smooth(P, N, mat, rel, "front", w, h, scale=s)
    if which == "back": return smooth(P, N, mat, rel, "back", w, h, scale=s)
    return smooth(yaw(P, np.pi / 2), yaw(N, np.pi / 2), mat, rel, "front", w, h, scale=s)
SHOW = sys.argv[1:] or ["bandit1", "police", "chef", "merc", "ped3"]
RH = 270
def section(tri, z, keep):
    """the outline where a mesh crosses height z: list of segments in (x, y)."""
    t = tri[keep(tri)]; segs = []
    d = t[:, :, 2] - z; t = t[(d.min(1) < 0) & (d.max(1) > 0)]
    for v in t:
        cut = []
        for i, j in ((0, 1), (1, 2), (2, 0)):
            a, b = v[i], v[j]
            if (a[2] - z) * (b[2] - z) < 0: cut.append(a[:2] + (b[:2] - a[:2]) * (z - a[2]) / (b[2] - a[2]))
        if len(cut) == 2: segs.append(cut)
    return segs
body = np.load(NEW / "body.npz")["M"].reshape(-1, 3, 17)
H0 = 24 + len(SHOW) * RH; HS = 24 + 340 + 24 + 200; HG = 24 + len(SHOW) * 190
im = Image.new("RGB", (760, H0 + HS + HG), (40, 40, 46)); d_ = ImageDraw.Draw(im)
d_.text((8, 4), "installed before: front  |  new body, loose clothes: front / back / side", font=font(15), fill=(255, 220, 140))
pix = []
for j, c in enumerate(SHOW):
    r = COL[c]; lib.RAMPS = np.array(r["ramps"], float); y = 24 + j * RH
    pics = []
    for i, src in enumerate((OLD, NOW)):
        rows, mat, rel = load(src, c)
        d, P, N = view(rows, mat, rel, None)
        if i == 0: im.paste(figure(rows, mat, rel, P, N, "front", 190, RH), (0, y))
        else:
            for k, w in enumerate(("front", "back", "side")): im.paste(figure(rows, mat, rel, P, N, w, 190, RH), (190 * (k + 1), y))
        pics.append([game(c, d, False)] + [game(c, view(rows, mat, rel, k)[0], True) for k in (3, 5)])
    pix.append(pics); d_.line([(189, y), (189, y + RH)], fill=(255, 220, 140), width=2); d_.text((4, y + 4), c, font=font(12), fill=(255, 255, 255))
# ---- see-through and cross-sections of the first outfit
y = H0; c = SHOW[1]; lib.RAMPS = np.array(COL[c]["ramps"], float)
d_.text((8, y + 4), f"how the cloth sits ({c}): see-through, then slices (skin filled, cloth white line)", font=font(15), fill=(255, 220, 140))
rows, mat, rel = load(NOW, c); d, P, N = view(rows, mat, rel, None)
dressed = figure(rows, mat, rel, P, N, "front", 250, 340)
br = body.reshape(-1, 17); bm = np.zeros(len(body), int)
d, P2, N2 = view(br, bm, np.zeros(len(br)), None)
# same framing: the dressed figure's extent drives both
s = 340 * .93 / 52.5
def framed(P_, N_, mat_, ref):
    mid = ((ref[..., 0].max() + ref[..., 0].min()) / 2, (ref[..., 2].max() + ref[..., 2].min()) / 2)
    X = (P_[..., 0] - mid[0]) * s + 125; Y = 170 - (P_[..., 2] - mid[1]) * s
    img = Image.new("RGB", (500, 680), BG); dd = ImageDraw.Draw(img)
    order = np.argsort(-P_[..., 1].mean(1)); light = np.array((-.45, -.7, .55)); light /= np.linalg.norm(light)
    for t in order:
        lit = np.clip(N_[t].mean(0) @ light, 0, 1); col = lib.RAMPS[mat_[t]]
        rgb = col[min(int(lit * 4.99), 4)]
        dd.polygon([(X[t, k] * 2, Y[t, k] * 2) for k in range(3)], fill=tuple(int(v) for v in rgb))
    return img.resize((250, 340), Image.LANCZOS)
nude = framed(P2, N2, bm, P); wear = framed(P, N, mat, P)
on = np.abs(np.array(wear, float) - BG).sum(-1) > 6
ghost = np.array(nude, float); ghost[on] = .62 * ghost[on] + .38 * np.array(wear, float)[on]
edge = on & ~(np.roll(on, 1, 0) & np.roll(on, -1, 0) & np.roll(on, 1, 1) & np.roll(on, -1, 1)); ghost[edge] = (255, 255, 255)
im.paste(Image.fromarray(ghost.astype(np.uint8)), (0, y + 24))
tri = rows.reshape(-1, 3, 17)[:, :, :3]; skin_tri = body[:, :, :3]
def box(x0, y0, z, half, centre, label, bones):
    W_, H_ = 250, 170; img = Image.new("RGB", (W_ * 2, H_ * 2), BG); dd = ImageDraw.Draw(img); k = W_ * 2 / (2 * half)
    near_ = lambda t: np.isin(R.dominant(dict_[len(t)]), bones)
    def px(p): return ((p[0] - centre) * k + W_, (p[1] - .3) * k + H_)
    segs = section(skin_tri, z, near_)
    if segs:
        pts = np.array(segs).reshape(-1, 2); m = pts.mean(0)
        ring = pts[np.argsort(np.arctan2(pts[:, 1] - m[1], pts[:, 0] - m[0]))]
        dd.polygon([px(p_) for p_ in ring], fill=(196, 150, 115))
        for a, b in segs: dd.line([px(a), px(b)], fill=(120, 60, 60), width=3)
    for a, b in section(tri, z, near_): dd.line([px(a), px(b)], fill=(255, 255, 255), width=3)
    dd.text((8, 8), label, font=font(24), fill=(255, 255, 255))
    im.paste(img.resize((W_, H_), Image.LANCZOS), (x0, y0))
import steve_gear as R
dict_ = {len(tri): rows.reshape(-1, 3, 17), len(skin_tri): body}
T_ = ("Hips", "Spine", "Chest", "Clavicle.L", "Clavicle.R")
box(255, y + 24, 37.5, 11, 0, "chest", T_); box(508, y + 24, 31.5, 11, 0, "waist", T_)
box(255, y + 24 + 170, 21.0, 7, 4.2, "left thigh", ("UpperLeg.L",)); box(508, y + 24 + 170, 9.0, 7, 6.3, "left shin", ("LowerLeg.L",))
# ---- game pixels
y = H0 + HS - 200 - 24
y = H0 + 24 + 340
d_.text((8, y + 4), "game pixels (x3): standing, lying, lying  -  installed before | new", font=font(15), fill=(255, 220, 140))
im = im.crop((0, 0, 760, y + 24 + len(SHOW) * 190)) if y + 24 + len(SHOW) * 190 <= im.height else im
for j, pics in enumerate(pix):
    yy = y + 24 + j * 190
    for i, set_ in enumerate(pics):
        for k, pic in enumerate(set_): im.paste(pixels(*pic, 3)(42, 62), (i * 384 + k * 126, yy))
    d_ = ImageDraw.Draw(im); d_.line([(380, yy), (380, yy + 188)], fill=(255, 220, 140), width=2)
im.save(NEW / "outfits_compare.png"); print(NEW / "outfits_compare.png", im.size)
