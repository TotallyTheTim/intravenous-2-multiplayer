"""Phase 3 (v2): software renderer + full 3D rigged 'Steve' for top-down views. numpy only.
Units are sprite pixels. x = right, y = forward (up in the sprite), z = up (towards the camera). Orthographic, looking
down -z. Body parts are oriented ellipsoids; the height field is the max over all of them (exact, no triangles).

Two kinds of parameters:
  SHAPE  = body proportions, shared by every frame (calibrated across many animations)
  POSE   = joint angles and body orientation, one set per frame
"""
import numpy as np

CANVAS = 64   # sprite px (big enough for a lying body, ~54 px)
SS = 3        # supersampling for final renders (fitting uses 2)

SHAPE0 = dict(W=22.0, D=11.0, Ls=10.0, Lc=11.0, Hw=7.2, neck=6.6, hr=3.7, lu=7.4, lf=7.0, ar=2.6, tl=11.5, sl=11.0, lr=3.0,
              ar2=2.1, tr=3.6, sr=2.5, hdr=2.2, bw=2.4, bl=4.0, dr=3.2)
# design prior: measured from the muscular front-view reference; bounds are a narrow band around it, not a free fit
def _band(v, f): return (v * (1 - f), v * (1 + f))
SHAPE_BOUNDS = {k: _band(v, 0.14 if k in ("W", "D", "Ls", "Lc", "Hw", "neck", "lu", "lf", "tl", "sl") else 0.25) for k, v in SHAPE0.items()}

POSE0 = dict(x=0.0, y=0.0, yaw=0.0, pitch=0.0, roll=0.0, twist=0.0, bend=0.0, hyaw=0.0, hpitch=0.0,
             aswL=5.0, aoutL=10.0, abendL=10.0, aswR=5.0, aoutR=10.0, abendR=10.0,
             lswL=0.0, loutL=5.0, lkneeL=5.0, lswR=0.0, loutR=5.0, lkneeR=5.0, wyaw=0.0, wpitch=0.0, arollL=0.0, arollR=0.0, sc=1.0, sw=1.0, croll=0.0)
POSE_BOUNDS = dict(x=(-12, 12), y=(-12, 12), yaw=(-180, 180), pitch=(-100, 100), roll=(-70, 70), twist=(-50, 50),
                   bend=(-25, 70), hyaw=(-60, 60), hpitch=(-45, 60),
                   aswL=(-100, 170), aoutL=(0, 110), abendL=(0, 175), aswR=(-100, 170), aoutR=(0, 110), abendR=(0, 175),
                   lswL=(-70, 90), loutL=(0, 50), lkneeL=(0, 130), lswR=(-70, 90), loutR=(0, 50), lkneeR=(0, 130),
                   wyaw=(-90, 90), wpitch=(-60, 60), arollL=(-110, 110), arollR=(-110, 110), sc=(0.85, 1.15), sw=(0.8, 1.25), croll=(-30, 30))

PARTS = {"torso": (46, 70, 96), "chest": (40, 110, 120), "head": (38, 140, 140), "neck": (214, 140, 100),
         "arm": (214, 140, 100), "hand": (226, 160, 110), "leg": (36, 56, 84), "boot": (110, 72, 44), "weapon": (70, 70, 78)}
PART_NAMES = list(PARTS)
LIGHT = np.array([-0.35, 0.45, 0.82]); LIGHT = LIGHT / np.linalg.norm(LIGHT)

def Rx(a):
    c, s = np.cos(np.radians(a)), np.sin(np.radians(a)); return np.array([[1, 0, 0], [0, c, -s], [0, s, c]])
def Ry(a):
    c, s = np.cos(np.radians(a)), np.sin(np.radians(a)); return np.array([[c, 0, s], [0, 1, 0], [-s, 0, c]])
def Rz(a):
    c, s = np.cos(np.radians(a)), np.sin(np.radians(a)); return np.array([[c, -s, 0], [s, c, 0], [0, 0, 1]])

class Ell:
    """Oriented ellipsoid: centre c, rotation R (columns = local axes), radii r."""
    __slots__ = ("c", "A", "hx", "hy", "part", "R", "r")
    def __init__(self, c, R, r, part):
        r = np.asarray(r, float); self.c = np.asarray(c, float); self.R = np.asarray(R, float); self.r = r
        self.A = R @ np.diag(1 / r ** 2) @ R.T
        self.hx = float(np.sqrt(((R[0] * r) ** 2).sum())); self.hy = float(np.sqrt(((R[1] * r) ** 2).sum()))
        self.part = part

def sph(c, r, part): return Ell(c, np.eye(3), (r, r, r), part)

def chain(a, b, ra, rb, part):
    a, b = np.asarray(a, float), np.asarray(b, float)
    n = max(3, int(np.linalg.norm(b - a) / 1.2) + 2)
    return [sph(a + (b - a) * t, ra + (rb - ra) * t, part) for t in np.linspace(0, 1, n)]

WEAPONS = {"none": 0, "pistol": 11, "smg": 18, "rifle": 30, "shotgun": 28, "knife": 8}

def build(pose, shape=None, weapon="none"):
    s = {**SHAPE0, **(shape or {})}; p = {**POSE0, **pose}
    s = {k: v * p["sc"] for k, v in s.items()}; s["W"] *= p["sw"]; s["Hw"] *= p["sw"] ** 0.5   # per-frame overall scale / shoulder width
    Rr = Rz(p["yaw"]) @ Rx(-p["pitch"]) @ Ry(p["roll"])           # pelvis orientation
    Rc = Rr @ Rz(p["twist"]) @ Rx(-p["bend"]) @ Ry(p["croll"])      # chest orientation
    pel = np.array([p["x"], p["y"], 0.0])
    chest = pel + Rr @ np.array([0, 0, s["Ls"]]) + (Rc - Rr) @ np.array([0, 0, 0])
    top = chest + Rc @ np.array([0, 0, s["Lc"] / 2])
    E = []
    # torso: pelvis, belly, chest ellipsoids along the spine
    E.append(Ell(pel + Rr @ [0, 0, 1.0], Rr, (s["Hw"] * 0.85, s["D"] * 0.5, 4.5), "torso"))                       # pelvis / hips
    E.append(Ell((pel + chest) / 2 + Rr @ [0, 0, 1.0], Rr @ Rz(p["twist"] * 0.5), (s["Hw"] * 0.72, s["D"] * 0.46, 5.0), "torso"))  # narrow waist
    E.append(Ell(chest, Rc, (s["W"] * 0.34, s["D"] * 0.5, s["Lc"] * 0.5), "chest"))                              # V-taper chest
    Rh = Rc @ Rz(p["hyaw"]) @ Rx(-p["hpitch"])
    head = top + Rh @ np.array([0, 0.5, s["neck"] - s["Lc"] * 0.15])
    E.append(sph(top + Rc @ [0, 0, 1.0], 2.0, "neck"))
    E.append(Ell(head, Rh, (s["hr"], s["hr"] * 1.05, s["hr"] * 0.95), "head"))
    hands = {}
    for side, k in ((-1, "L"), (1, "R")):
        sh = chest + Rc @ np.array([side * (s["W"] * 0.5 - s["dr"] - 0.3), 0, s["Lc"] * 0.5 - 2.0])
        g = -side * p["aout" + k]
        d1 = Rc @ Ry(g) @ Rx(p["asw" + k]) @ np.array([0, 0, -1.0])
        d2 = Rc @ Ry(g) @ Rx(p["asw" + k]) @ Rz(side * p["aroll" + k]) @ Rx(p["abend" + k]) @ np.array([0, 0, -1.0])   # elbow hinge can roll about the upper-arm axis
        el = sh + s["lu"] * d1; hd = el + s["lf"] * d2
        E.append(sph(sh, s["dr"], "chest"))
        E += chain(sh, el, s["ar"] * 1.1, s["ar"], "arm") + chain(el, hd, s["ar2"], s["ar2"] * 0.85, "arm")
        E.append(sph(hd, s["hdr"], "hand")); hands[k] = hd
        hip = pel + Rr @ np.array([side * s["Hw"] * 0.4, 0, -1.0])
        ge = -side * p["lout" + k]
        t1 = Rr @ Ry(ge) @ Rx(p["lsw" + k]) @ np.array([0, 0, -1.0])
        t2 = Rr @ Ry(ge) @ Rx(p["lsw" + k] - p["lknee" + k]) @ np.array([0, 0, -1.0])
        kn = hip + s["tl"] * t1; ft = kn + s["sl"] * t2
        E += chain(hip, kn, s["tr"], s["tr"] * 0.8, "leg") + chain(kn, ft, s["sr"], s["sr"] * 0.8, "leg")
        E.append(Ell(ft + Rr @ [0, s["bl"] * 0.6, 0], Rr, (s["bw"], s["bl"], 2.0), "boot"))
    L = WEAPONS.get(weapon, 0)
    if L:
        Rw = Rc @ Rz(p["wyaw"]) @ Rx(-p["wpitch"]); fwd = Rw @ np.array([0, 1.0, 0])
        a = hands["R"] - fwd * L * 0.25; b = hands["R"] + fwd * L * 0.75
        E += chain(a, b, 1.5, 1.2, "weapon")
    return E

def render(ells, size=CANVAS, ss=SS):
    """depth, part index and normals on the supersampled canvas; origin at the centre."""
    n = size * ss
    ys, xs = np.mgrid[0:n, 0:n]
    X = (xs + 0.5) / ss - size / 2; Y = size / 2 - (ys + 0.5) / ss
    depth = np.full((n, n), -1e9); pid = np.full((n, n), -1, np.int8); nrm = np.zeros((n, n, 3), np.float32)
    for e in ells:
        x0 = int(max(0, (e.c[0] - e.hx + size / 2) * ss - 1)); x1 = int(min(n, (e.c[0] + e.hx + size / 2) * ss + 2))
        y0 = int(max(0, (size / 2 - e.c[1] - e.hy) * ss - 1)); y1 = int(min(n, (size / 2 - e.c[1] + e.hy) * ss + 2))
        if x0 >= x1 or y0 >= y1: continue
        dx = X[y0:y1, x0:x1] - e.c[0]; dy = Y[y0:y1, x0:x1] - e.c[1]; A = e.A
        b = A[2, 0] * dx + A[2, 1] * dy
        cc = A[0, 0] * dx * dx + 2 * A[0, 1] * dx * dy + A[1, 1] * dy * dy - 1
        disc = b * b - A[2, 2] * cc
        ok = disc > 0
        dz = (-b + np.sqrt(np.clip(disc, 0, None))) / A[2, 2]
        z = e.c[2] + dz
        sub = depth[y0:y1, x0:x1]; win = ok & (z > sub)
        if not win.any(): continue
        sub[win] = z[win]; pid[y0:y1, x0:x1][win] = PART_NAMES.index(e.part)
        g = np.stack([A[0, 0] * dx + A[0, 1] * dy + A[0, 2] * dz, A[1, 0] * dx + A[1, 1] * dy + A[1, 2] * dz,
                      A[2, 0] * dx + A[2, 1] * dy + A[2, 2] * dz], -1)
        g /= np.linalg.norm(g, axis=-1, keepdims=True) + 1e-9
        nrm[y0:y1, x0:x1][win] = g[win]
    return depth, pid, nrm

def mask_of(pid, size=CANVAS, ss=SS, thr=0.5):
    cov = (pid >= 0).reshape(size, ss, size, ss).mean(axis=(1, 3))
    return cov >= thr

def shade(pid, nrm, size=CANVAS, ss=SS):
    col = np.zeros(pid.shape + (3,))
    for i, nme in enumerate(PART_NAMES): col[pid == i] = PARTS[nme]
    lam = np.clip((nrm * LIGHT).sum(-1), 0, 1)[..., None]
    col = col * (0.55 + 0.6 * lam) * (pid >= 0)[..., None]
    a = (pid >= 0).astype(float)
    f = lambda arr: arr.reshape(size, ss, size, ss, *arr.shape[2:]).mean(axis=(1, 3))
    cov = f(a); rgb = f(col) / np.maximum(cov[..., None], 1e-6)
    return np.dstack([np.clip(rgb, 0, 255), cov * 255]).astype(np.uint8)
