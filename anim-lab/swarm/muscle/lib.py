"""The unclothed body (plain briefs) posed and drawn: a smooth close view and the game's pixel view. Offline only."""
import sys, json, pathlib
import numpy as np
from PIL import Image, ImageDraw, ImageFont
sys.dont_write_bytecode = True
HERE = pathlib.Path(__file__).resolve().parent; LAB = HERE.parent.parent
sys.path[:0] = [str(LAB / "fit"), str(LAB / "swarm" / "colour"), str(LAB / "out" / "wardrobe")]
import wardrobe_fit as F, wardrobe_lib as L, steve_colour as C, score as S

RES = json.loads((LAB / "swarm" / "colour" / "results.json").read_text())["bandit1"]
RAMPS = np.array(RES["ramps"], float)
RAMPS[L.DARK] = RAMPS[L.DARK]
BG = (112, 113, 122)

@L.item("briefs", 3)
def briefs(b, **_):
    leg = lambda p: p[:, 2] - (23.6 + 0.75 * np.clip(np.abs(p[:, 0]) - 1.0, 0, None))
    b.shell(L.PANEL, ("Hips", "Spine", "UpperLeg.L", "UpperLeg.R"), None, (leg, L.below(29.0)), 0.12)
RAMPS[L.PANEL] = np.array([(30, 25, 33), (38, 33, 44), (51, 47, 58), (66, 62, 72), (78, 74, 78)], float)

def studio():
    return F.Studio()

def mesh(st):
    rows, mat = L.dress(st.base, [("briefs", {})])
    return rows.reshape(-1, 17).astype(float), mat.astype(int)

POSES = [("standing", None), ("down 1", 1), ("down 3", 3), ("down 5", 5)]

def posed(st, rows, mat, pose, relief):
    """game-pixel buffers and the posed corners (P, N) in model space."""
    st.use(rows, mat); D = st.D
    D.tri[:, 20] = relief.reshape(-1, 3).mean(1) / S.G.CAVITY          # the mod adds the pattern in full (cavity = 1)
    if pose is None:
        d = st.standing("idle", 0)
        n = int(st.st.meta["bones"]); m = np.tile(np.eye(4), (21, 1, 1))
        m[:n] = np.fromfile(S.G.DATA / "idle.bin", np.float32).reshape(-1, n, 4, 4)[0]
    else:
        d = st.lying(pose); m = D.mats
    skin = (m[D.ubones] * D.uw[..., None, None]).sum(1)
    P = np.einsum("cij,cj->ci", skin[:, :3, :], D.upos)[D.corner]; N = np.einsum("cij,cj->ci", skin[:, :3, :3], D.unrm)[D.corner]
    d["light"] = d["light"] - RES["rim"] * (1 - np.clip(D.out[..., 6], 0, 1))
    return d, P, N

def game(st, d, lying, ramps=None):
    cuts = np.array(RES["cuts" if lying else "cuts_standing"], float).copy()
    cuts[L.PANEL] = cuts[L.LEGS]
    return st.st.paint(d, RAMPS if ramps is None else ramps, cuts)

def raster(tri_xy, depth, attrs, w, h):
    """z-buffer: per pixel the nearest triangle's interpolated attrs (n, 3, k); larger depth is nearer."""
    zb = np.full((h, w), -1e18); out = np.zeros((h, w, attrs.shape[-1])); on = np.zeros((h, w), bool)
    lo = np.floor(tri_xy.min(1)).astype(int); hi = np.ceil(tri_xy.max(1)).astype(int)
    for t in range(len(tri_xy)):
        x0, y0 = max(lo[t, 0], 0), max(lo[t, 1], 0); x1, y1 = min(hi[t, 0] + 1, w), min(hi[t, 1] + 1, h)
        if x1 <= x0 or y1 <= y0: continue
        (ax, ay), (bx, by), (cx, cy) = tri_xy[t]
        det = (bx - ax) * (cy - ay) - (cx - ax) * (by - ay)
        if abs(det) < 1e-9: continue
        xs, ys = np.meshgrid(np.arange(x0, x1) + 0.5 - ax, np.arange(y0, y1) + 0.5 - ay)
        u = (xs * (cy - ay) - ys * (cx - ax)) / det; v = (ys * (bx - ax) - xs * (by - ay)) / det
        inside = (u >= -1e-6) & (v >= -1e-6) & (u + v <= 1 + 1e-6)
        bary = np.stack([1 - u - v, u, v], -1)
        z = bary @ depth[t]
        take = inside & (z > zb[y0:y1, x0:x1])
        if take.any():
            zb[y0:y1, x0:x1][take] = z[take]; out[y0:y1, x0:x1][take] = bary[take] @ attrs[t]; on[y0:y1, x0:x1][take] = True
    return out, on

def smooth(P, N, mat, relief, view, w, h, scale=None, light=(-0.45, 0.55, 0.7)):
    """a close view with per-pixel light in soft bands of the skin's own colours. view: front, back, top."""
    if view == "front": X, Y, Z = P[..., 0], -P[..., 2], -P[..., 1]; n = np.stack([N[..., 0], N[..., 2], -N[..., 1]], -1)
    elif view == "back": X, Y, Z = -P[..., 0], -P[..., 2], P[..., 1]; n = np.stack([-N[..., 0], N[..., 2], N[..., 1]], -1)
    else: X, Y, Z = -P[..., 0], P[..., 1], P[..., 2]; n = np.stack([-N[..., 0], -N[..., 1], N[..., 2]], -1)
    ss = 2
    cx, cy = (X.min() + X.max()) / 2, (Y.min() + Y.max()) / 2
    s = scale or min(w * 0.94 / (X.max() - X.min()), h * 0.95 / (Y.max() - Y.min()))
    xy = np.stack([(X - cx) * s + w / 2, (Y - cy) * s + h / 2], -1) * ss
    m3 = np.repeat(mat[:, None], 3, 1).astype(float)
    attrs = np.concatenate([n, relief.reshape(-1, 3, 1), m3[..., None]], -1)
    out, on = raster(xy, Z, attrs, w * ss, h * ss)
    nn = out[..., :3] / np.maximum(np.linalg.norm(out[..., :3], axis=-1, keepdims=True), 1e-9)
    l = np.array(light, float); l /= np.linalg.norm(l)
    lit = np.clip(nn @ l, 0, 1) * 0.95 + 0.12 + out[..., 3] - 0.22 * (1 - np.clip(nn[..., 2], 0, 1))
    m = np.rint(out[..., 4]).astype(int)
    stops = np.array([0.0, 0.25, 0.5, 0.75, 1.0])
    rgb = np.zeros((*m.shape, 3))
    for slot in np.unique(m[on]):
        pick = on & (m == slot)
        for c in range(3): rgb[..., c][pick] = np.interp(lit[pick], stops, RAMPS[slot][:, c])
    rgb[~on] = BG
    return Image.fromarray(rgb.astype(np.uint8)).resize((w, h), Image.BOX)

def pixels(rgb, on, scale):
    """the game picture cut to the figure, each game pixel `scale` wide."""
    ys, xs = np.nonzero(on); cy, cx = (ys.min() + ys.max() + 1) // 2, (xs.min() + xs.max() + 1) // 2
    big = np.full((192, 192, 3), BG, np.uint8); big[64:128, 64:128] = np.where(on[..., None], rgb, BG).astype(np.uint8)
    return lambda w, h: Image.fromarray(big[64 + cy - h // 2:64 + cy - h // 2 + h, 64 + cx - w // 2:64 + cx - w // 2 + w]).resize((w * scale, h * scale), Image.NEAREST)

def font(px): return ImageFont.truetype("C:/Windows/Fonts/arialbd.ttf", px)

def open_shoulders(st, keep=0.93, drop=0.5):
    """a limit on the fitted death poses: the shoulders stay at least `keep` of their rest width apart and no more than
    `drop` pixels below the chest; the elbow and wrist move along. Returns a function that undoes it."""
    D = st.st.D; plain = type(D).points.__get__(D); J = S.JOINTS
    def points(name, nudge):
        p = plain(name, nudge).copy()
        a, b, chest = J.index("shL"), J.index("shR"), J.index("chest")
        mid = (p[a] + p[b]) / 2; half = (p[a] - p[b]) / 2; flat = np.linalg.norm(half)
        want = keep * np.linalg.norm(D.rest[a] - D.rest[b]) / 2
        for i, sign, q in ((a, 1, "L"), (b, -1, "R")):
            new = mid + sign * half * max(1.0, want / flat); new[2] = max(p[i, 2], p[chest, 2] - drop)
            move = new - p[i]
            for j, share in ((i, 1.0), (J.index("el" + q), 1.0), (J.index("wr" + q), 0.6)): p[j] += move * share
        return p
    D.points = points
    return lambda: D.__dict__.pop("points", None)
