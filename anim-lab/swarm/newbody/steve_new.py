import sys, pathlib, json, re
sys.dont_write_bytecode = True
NEW = pathlib.Path(__file__).resolve().parent; LAB = NEW.parent.parent; sys.path[:0] = [str(NEW.parent / "muscle"), str(LAB / "fit")]
import lib, numpy as np
from lib import L, S, C, smooth, pixels, font, BG, Image, ImageDraw
import body as B, steve_gear as R
import steve_art as A
DATA = S.G.DATA
def sm(x): x = np.clip(x, 0, 1); return x * x * (3 - 2 * x)
# ---- 1. smooth the fitted surface wherever Steve wears cloth
w = np.load(NEW / "warped2.npz"); v = w["v"].copy(); F = w["f"]; lab = w["lab"]; n = len(v)
x, z = np.abs(v[:, 0]), v[:, 2]
arm = np.isin(lab, [2, 3, 4, 8, 9, 10])
hole = x - np.minimum(4.6 + 0.9 * np.clip(39.5 - z, 0, None), 6.4)
bare = np.maximum(sm(hole / 1.0 + .5) * sm((z - 34.5) / 1.0 + .5), (arm * sm((x - 5) / 1.0))); bare = np.maximum(bare, sm((z - 42) / 1.0))
cloth = (1 - bare)[:, None]
e = np.concatenate([F[:, [0, 1]], F[:, [1, 2]], F[:, [2, 0]]]); a, b = e[:, 0], e[:, 1]
deg = np.maximum(np.bincount(a, minlength=n) + np.bincount(b, minlength=n), 1)
def mean(p): return np.stack([np.bincount(a, p[b, k], n) + np.bincount(b, p[a, k], n) for k in range(3)], 1) / deg[:, None]
for _ in range(350): v += .63 * cloth * (mean(v) - v); v -= .64 * cloth * (mean(v) - v)
np.savez(NEW / "warped3.npz", v=v, f=F, lab=lab)
import subprocess
subprocess.run(["C:/Program Files/Blender Foundation/Blender 5.3/blender.exe", "-b", "--factory-startup", "--disable-autoexec", "-P", str(NEW / "dec.py"), "--",
                str(NEW / "warped3.npz"), str(NEW / "dec3.npz"), "12000"], check=True, capture_output=True)
src = (NEW / "render.py").read_text().split("def dress(rows)")[0].replace('"dec.npz"', '"dec3.npz"')
g = dict(__file__=str(NEW / "render.py")); exec(src, g); body = g["rows"]
# ---- 2. Steve's mitten hands and boot feet (same joints) in place of the fingers and toes
art = A.Art(); old = art.base_rows.reshape(-1, 3, 17).astype(float); oldm = np.asarray(art.base_mat)
def parts(t):
    c = t[:, :, :3].mean(1); top = R.dominant(t)
    armu = (np.abs(c[:, 0]) - 7.7) * .55 + (40.3 - c[:, 2]) * .835
    isarm = np.char.startswith(top, "Hand") | np.char.startswith(top, "ForeArm")
    isleg = np.char.startswith(top, "Foot") | np.char.startswith(top, "LowerLeg")
    return c, isarm, armu, isleg
t = body.reshape(-1, 3, 17); c, isarm, armu, isleg = parts(t)
keep = ~((isarm & (armu > 15.9)) | (isleg & (c[:, 2] < 4.6)) | np.char.startswith(R.dominant(t), "Hand") | np.char.startswith(R.dominant(t), "Foot"))
t = t[keep]
oc, oarm, ou, oleg = parts(old); graft = (oarm & (ou > 15.2)) | (oleg & (oc[:, 2] < 6.0))
# materials of the new triangles: those of the nearest old triangle on the same side
tc = t[:, :, :3].mean(1); tm = np.zeros(len(t), oldm.dtype)
for s in range(0, len(t), 1000):
    q = tc[s:s + 1000]; d2 = (q ** 2).sum(1)[:, None] + (oc ** 2).sum(1)[None] - 2 * q @ oc.T
    d2 += 400 * (np.sign(q[:, 0])[:, None] != np.sign(oc[:, 0])[None]); tm[s:s + 1000] = oldm[d2.argmin(1)]
base = A.steady(t.reshape(-1, 17).astype(float))
art.base_rows = np.concatenate([base, old[graft].reshape(-1, 17)]).astype(art.base_rows.dtype); art.base_mat = np.concatenate([tm, oldm[graft]])
chosen = json.loads((A.OUT / "scores.json").read_text())["chosen"]
nrows, nmat = art.make(chosen); nrows = nrows.reshape(-1, 17).astype(float); nmat = nmat.astype(int)
np.savez(NEW / "steve_new.npz", rows=nrows, mat=nmat)
# ---- old Steve: the installed files
orows = np.fromfile(DATA / "steve.bin", np.float32).reshape(-1, 17).astype(float)
omat = np.floor(orows[::3, 6] * 10).astype(int)
txt = (DATA / "steve.lua").read_text()
def lua(k):
    i = txt.index(f"\t{k} = ") + len(k) + 4; line = txt[i:txt.index("\n", i)].rstrip(",")
    return np.array(json.loads(line.replace("{", "[").replace("}", "]")), float)
ramps, bias, cuts, down = lua("ramps"), lua("bias"), lua("cuts"), lua("cutsDown")
lib.RAMPS = ramps; S.base_data()["goon"]["bias"] = bias
st = art.st; D = st.D
def use(rows, mat):
    t = rows.reshape(-1, 3, 17)
    D.body({}, (art.skel, t[..., :3], t[..., 3:6], t[..., 8:12], t[..., 12:16], mat.astype(float), np.zeros(len(t))))
def posed(mats):
    skin = (mats[D.ubones] * D.uw[..., None, None]).sum(1)
    return np.einsum("cij,cj->ci", skin[:, :3, :], D.upos)[D.corner], np.einsum("cij,cj->ci", skin[:, :3, :3], D.unrm)[D.corner]
# ---- the gun-holding stand: arms aimed by two-bone reach, the pistol in the hands
sk = art.skel
def rot(u, v):
    u = u / np.linalg.norm(u); v = v / np.linalg.norm(v); k = np.cross(u, v); c = u @ v
    K = np.array(((0, -k[2], k[1]), (k[2], 0, -k[0]), (-k[1], k[0], 0))); return np.eye(3) + K + K @ K / (1 + c)
def move(h, t, nh, nt):
    M = np.eye(4); Rm = rot(t - h, nt - nh); M[:3, :3] = Rm; M[:3, 3] = nh - Rm @ h; return M
AIM = np.tile(np.eye(4), (21, 1, 1))
for q, sg in (("L", 1), ("R", -1)):
    i, j, k = (B.B[n + q] for n in ("UpperArm.", "ForeArm.", "Hand."))
    sh, el, wr, tip = sk[i, :3], sk[i, 3:], sk[j, 3:], sk[k, 3:]
    l1, l2 = np.linalg.norm(el - sh), np.linalg.norm(wr - el)
    goal = np.array((sg * 1.3, -11.0, 37.6)); d = np.linalg.norm(goal - sh); u = (goal - sh) / d
    along = (l1 * l1 - l2 * l2 + d * d) / (2 * d); pole = np.array((sg * 1.0, 0, -.45)); pole -= u * (pole @ u); pole /= np.linalg.norm(pole)
    ne = sh + u * along + pole * np.sqrt(max(l1 * l1 - along * along, 0)); nw = goal
    AIM[i] = move(sh, el, sh, ne); AIM[j] = move(el, wr, ne, nw)
    AIM[k] = move(wr, tip, nw, nw + np.array((-sg * .35, -1.0, 0.0)) * 3)
gun = np.fromfile(DATA / "held/mk23.bin", np.float32).reshape(-1, 17).astype(float)
gun[:, :3] += (0, -12.6, 40.2); gun[:, 8:12] = (19, 0, 0, 0); gun[:, 12:16] = (1, 0, 0, 0)
def armed(rows, mat): return np.concatenate([rows, gun]), np.concatenate([mat, np.full(len(gun) // 3, 7)])
def standing_gun(rows, mat):
    use(*armed(rows, mat))
    def draw():
        P, N = posed(AIM); t = D.tri
        t[:, 0:18:6] = (32 - P[..., 0]) * S.G.SS - .5; t[:, 1:18:6] = (32 + P[..., 1]) * S.G.SS - .5; t[:, 2:18:6] = P[..., 2]
        t[:, 3:18:6] = -N[..., 0]; t[:, 4:18:6] = -N[..., 1]; t[:, 5:18:6] = N[..., 2]
        D.e.call("raster", t, len(t), 64, S.G.SS, D.out)
        return dict(D.shade(st.meta["midHeight"]), lying=False)
    d = st.buffers(armed(rows, mat)[1].astype(float), draw); d["under"] = np.zeros_like(d["on"])
    return st.paint(d, ramps, cuts)
def lying(rows, mat, k):
    use(rows, mat); name = st.frames[k]
    d = st.buffers(mat.astype(float), lambda: D.draw(name, st.nudges[name])); d["under"] = np.zeros_like(d["on"])
    return st.paint(d, ramps, down)
poses = A.OUT / "poses.json"
if poses.exists(): st.nudges.update({k: np.array(v) for k, v in json.loads(poses.read_text()).items()})
def lv(d, c):
    level = (d["light"][..., None] >= c[d["m"]]).sum(-1)
    return np.where(d["crease"], np.maximum(level - int(st.meta["drop"]), 0), level)
st.levels = lv
def centred(s):
    h, wd = s.shape[:2]; out = np.zeros((64, 64, 4), np.uint8); out[32 - h // 2:32 - h // 2 + h, 32 - wd // 2:32 - wd // 2 + wd] = s; return out
def sprite_stand():
    up = Image.fromarray(centred(S.sprite("player_mk23_walk", 0)))
    try: legs = Image.fromarray(centred(S.sprite("player_legs_walk", 0))); legs.alpha_composite(up); up = legs
    except Exception as ex: print("no legs sprite", ex)
    a_ = np.array(up); return a_[..., :3], a_[..., 3] > 128
def cell(rgb, on, wd=253, h=232):
    ys, xs = np.nonzero(on); cy, cx = (ys.min() + ys.max() + 1) // 2, (xs.min() + xs.max() + 1) // 2
    big = np.full((192, 192, 3), BG, np.uint8); big[64:128, 64:128] = np.where(on[..., None], rgb, BG).astype(np.uint8)
    cw, ch = wd // 4 + 1, h // 4
    return Image.fromarray(big[64 + cy - ch // 2:64 + cy - ch // 2 + ch, 64 + cx - cw // 2:64 + cx - cw // 2 + cw]).resize((cw * 4, ch * 4), Image.NEAREST).crop((0, 0, wd - 1, h))
# ---- the page
im = Image.new("RGB", (760, 2 * 404 + 24 + 3 * 232), (40, 40, 46)); d_ = ImageDraw.Draw(im)
def yaw(P, ang):
    c_, s_ = np.cos(ang), np.sin(ang); return np.stack([c_ * P[..., 0] - s_ * P[..., 1], s_ * P[..., 0] + c_ * P[..., 1], P[..., 2]], -1)
idle = np.tile(np.eye(4), (21, 1, 1)); nb = int(st.meta["bones"]); idle[:nb] = np.fromfile(DATA / "idle.bin", np.float32).reshape(-1, nb, 4, 4)[0]
both = (("Steve now (installed)", orows, omat), ("Steve on the new body", nrows, nmat))
for r, (title, rows, mat) in enumerate(both):
    y = r * 404
    d_.text((8, y + 4), f"{title}, {len(mat):,} triangles: front / back / 3-4 with pistol", font=font(15), fill=(255, 220, 140))
    use(rows, mat); P, N = posed(idle); rel = np.zeros(len(rows)); sc = 380 * .95 / (P[..., 2].max() - P[..., 2].min())
    im.paste(smooth(P, N, mat, rel, "front", 253, 380, scale=sc), (0, y + 24)); im.paste(smooth(P, N, mat, rel, "back", 253, 380, scale=sc), (253, y + 24))
    gr, gm = armed(rows, mat); use(gr, gm); P, N = posed(AIM)
    im.paste(smooth(yaw(P, .75), yaw(N, .75), gm, np.zeros(len(gr)), "front", 254, 380, scale=sc), (506, y + 24))
y = 808; d_.text((8, y + 4), "game pixels (x4)   left: game sprite   middle: Steve now   right: new body", font=font(15), fill=(255, 220, 140))
y += 24
rows_ = [("standing, pistol", sprite_stand(), [standing_gun(r_, m_) for _, r_, m_ in both])]
for label, k in (("death pose 1", 1), ("death pose 4", 4)):
    ref = D.refs[st.frames[k]]; rows_.append((label, (ref["rgb"].astype(np.uint8), ref["on"]), [lying(r_, m_, k) for _, r_, m_ in both]))
for j, (label, spr, ours) in enumerate(rows_):
    for i, (rgb, on) in enumerate([spr] + ours): im.paste(cell(rgb, on), (i * 253, y + j * 232))
    d_.text((6, y + j * 232 + 4), label, font=font(12), fill=(235, 235, 235))
im.save(NEW / "steve_compare.png"); print(NEW / "steve_compare.png", im.size, len(omat), len(nmat))
