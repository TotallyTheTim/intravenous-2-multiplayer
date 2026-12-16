"""Fit the death poses to the game's sprites: a jointed skeleton with human limits (bone lengths fixed, so shoulders keep
their width and stay attached), optimised against the sprites of several goons at once. Offline only, reads mod\\ and raw\\.

    python swarm/poses/fit_poses.py [death numbers ...]     writes swarm/poses/{fitted.json, scores.json, *.png}

fitted.json: per death frame the joint parameters, the 19 bone matrices (model space, row major) and the joint places."""
import sys, re, json, pathlib, pickle, time, multiprocessing
sys.dont_write_bytecode = True
HERE = pathlib.Path(__file__).resolve().parent; LAB = HERE.parent.parent
sys.path[:0] = [str(LAB / "fit"), str(LAB)]
import numpy as np
from PIL import Image, ImageDraw, ImageFont
import score as S, goon_preview as G

MOD = LAB / "mod" / "um_player3d" / "files" / "data"
NAMES = ["Hips", "Spine", "Chest", "Neck", "Head", "Clavicle.L", "UpperArm.L", "ForeArm.L", "Hand.L", "Clavicle.R", "UpperArm.R",
         "ForeArm.R", "Hand.R", "UpperLeg.L", "LowerLeg.L", "Foot.L", "UpperLeg.R", "LowerLeg.R", "Foot.R"]
PARENT = [-1, 0, 1, 2, 3, 2, 5, 6, 7, 2, 9, 10, 11, 0, 13, 14, 0, 16, 17]
# which outfit surfaces count as which part: 0 skin, 1 upper clothes, 2 trousers, 3 shoes, 4 head (hair/hat)
PART = {"skin": 0, "top": 1, "shirt": 1, "vest": 1, "panel": 1, "hood": 1, "cuff": 1, "legs": 2, "boot": 3, "sole": 3, "hair": 4, "hat": 4}
SEARCH = ["bandit1", "motor", "truck", "ped1", "ped2", "ped3", "chef", "bodyg"]
FACING = {"chef": 2.0, "bodyg": 2.0, "bandit1": 1.5}        # front and back differ clearly in colour
# seen by eye on the sprites and held: how far the chest and hips face the sky (+1 up, 0 on the side, -1 down)
HOLD = {7: 0.0}
# lying chest down, the back tipped toward one side of the picture (- = left): how far, for chest and hips
LEAN = {8: -0.35}
ORIENT = {"face up": 0, "face down": 180, "on one side": 90, "on the other side": -90}

# ------------------------------------------------------------------------------------------------ the skeleton
def heads():
    t = (MOD / "skel_p.lua").read_text()
    h = re.findall(r"\{(-?[\d.]+), (-?[\d.]+), (-?[\d.]+)\}", t)
    return np.array(h[:19], float)

H = heads()
def unit(v): return v / np.linalg.norm(v)
def rx(a): c, s = np.cos(a), np.sin(a); return np.array([[1, 0, 0], [0, c, -s], [0, s, c]])
def ry(a): c, s = np.cos(a), np.sin(a); return np.array([[c, 0, s], [0, 1, 0], [-s, 0, c]])
def rz(a): c, s = np.cos(a), np.sin(a); return np.array([[c, -s, 0], [s, c, 0], [0, 0, 1]])
def about(u, a):
    x, y, z = u; c, s = np.cos(a), np.sin(a); k = np.array([[0, -z, y], [z, 0, -x], [-y, x, 0]])
    return np.eye(3) + s * k + (1 - c) * k @ k
def arc(a, b):
    v = np.cross(a, b); c = float(a @ b)
    if c < -0.999: return about(unit(np.cross(a, [0.0, 0.0, 1.0] if abs(a[2]) < 0.9 else [1.0, 0, 0])), np.pi)
    k = np.array([[0, -v[2], v[1]], [v[2], 0, -v[0]], [-v[1], v[0], 0]])
    return np.eye(3) + k + k @ k / (1 + c)
def square(v, to): return unit(v - to * (v @ to))

# (name, low, high, start): degrees, the first two in game pixels
PARAMS = [("x", -14, 14, 0), ("y", -14, 14, 0), ("yaw", -240, 240, 0), ("roll", -220, 220, 0),
          ("spine_flex", -20, 30, 0), ("spine_side", -28, 28, 0), ("spine_twist", -25, 25, 0),
          ("neck_flex", -40, 50, 0), ("neck_side", -35, 35, 0), ("neck_turn", -75, 75, 0)]
for q in "LR":
    PARAMS += [(f"clav_up{q}", -8, 22, 0), (f"clav_fwd{q}", -15, 18, 0), (f"sh_raise{q}", 8, 172, 35), (f"sh_around{q}", -55, 120, 10),
               (f"sh_twist{q}", -90, 90, 0), (f"elbow{q}", 0, 148, 25)]
for q in "LR":
    PARAMS += [(f"hip_flex{q}", -25, 100, 0), (f"hip_out{q}", -18, 55, 8), (f"hip_twist{q}", -45, 45, 0), (f"knee{q}", 0, 140, 10),
               (f"ankle{q}", -20, 55, 25)]
KEY = [p[0] for p in PARAMS]
LOW = np.array([p[1] for p in PARAMS], float); HIGH = np.array([p[2] for p in PARAMS], float); START = np.array([p[3] for p in PARAMS], float)
SPAN = HIGH - LOW

def fk(theta):
    """(19 world turns, 19 joint places, extras) for one parameter vector, lowest joint resting on the floor."""
    p = dict(zip(KEY, np.clip(theta, LOW, HIGH))); d = {k: np.radians(v) for k, v in p.items()}
    local = [np.eye(3)] * 19
    # lying: the body's up axis along the ground toward the bottom of the picture, front to the sky at roll 0
    local[0] = rz(d["yaw"]) @ rx(-np.pi / 2) @ rz(d["roll"])
    half = rz(d["spine_twist"] / 2) @ ry(d["spine_side"] / 2) @ rx(d["spine_flex"] / 2)
    local[1] = local[2] = half
    neck = rz(d["neck_turn"] / 2) @ ry(d["neck_side"] / 2) @ rx(d["neck_flex"] / 2)
    local[3] = local[4] = neck
    for q, s, c, ua, fa in (("L", 1, 5, 6, 7), ("R", -1, 9, 10, 11)):
        local[c] = ry(-s * d["clav_up" + q]) @ rz(-s * d["clav_fwd" + q])
        e, a = d["sh_raise" + q], d["sh_around" + q]
        to = np.array([s * np.sin(e) * np.cos(a), -np.sin(e) * np.sin(a), -np.cos(e)])
        u0 = unit(H[fa] - H[ua]); f0 = unit(H[fa + 1] - H[fa]); b0 = square(np.array([0.0, -1, 0]), u0)
        local[ua] = about(to, s * d["sh_twist" + q]) @ arc(u0, to)
        t = d["elbow" + q]
        local[fa] = arc(f0, np.cos(t) * u0 + np.sin(t) * b0)
    for q, s, ul, ll, ft in (("L", 1, 13, 14, 15), ("R", -1, 16, 17, 18)):
        f, o = d["hip_flex" + q], d["hip_out" + q]
        to = np.array([s * np.sin(o), -np.sin(f) * np.cos(o), -np.cos(f) * np.cos(o)])
        u0 = unit(H[ll] - H[ul]); f0 = unit(H[ft] - H[ll]); b0 = square(np.array([0.0, 1, 0]), u0)
        local[ul] = about(to, s * d["hip_twist" + q]) @ arc(u0, to)
        t = d["knee" + q]
        local[ll] = arc(f0, np.cos(t) * u0 + np.sin(t) * b0)
        local[ft] = rx(d["ankle" + q])
    R = [None] * 19; P = np.zeros((19, 3))
    P[0] = (p["x"], p["y"], 0)
    for b in range(19):
        a = PARENT[b]
        if a < 0: R[b] = local[b]; continue
        R[b] = R[a] @ local[b]; P[b] = P[a] + R[a] @ (H[b] - H[a])
    # root x, y = the pelvis; the joints the sprites show
    head = P[4] + R[4] @ np.array([0, 0, 4.0]); neck_at = P[3]
    hands = [P[8], P[12]]
    joints = np.array([head, neck_at, P[2], P[0], P[6], P[7], P[8], P[10], P[11], P[12], P[13], P[14], P[15], P[16], P[17], P[18]])
    radius = np.array([3.5, 2.5, 3.5, 3, 2.8, 1.5, 1.2, 2.8, 1.5, 1.2, 2.5, 1.6, 1.4, 2.5, 1.6, 1.4])
    lift = np.min(joints[:, 2] - radius)
    P[:, 2] -= lift; joints[:, 2] -= lift
    return np.array(R), P, joints, radius

def matrices(R, P):
    m = np.tile(np.eye(4), (21, 1, 1))
    m[:19, :3, :3] = R; m[:19, :3, 3] = P - np.einsum("bij,bj->bi", R, H)
    m[19] = m[20] = m[2]
    return m

def price(theta, joints, radius):
    """what keeps a pose human and lying: out of range, floating limbs, needless twisting."""
    out = np.clip(LOW - theta, 0, None) / SPAN + np.clip(theta - HIGH, 0, None) / SPAN
    high = np.clip(joints[:, 2] - radius - 1.0, 0, None)
    p = dict(zip(KEY, np.clip(theta, LOW, HIGH)))
    ease = sum((p[k] / 90) ** 2 for k in KEY if "twist" in k or "clav" in k or k.startswith(("spine", "neck")))
    # elbows and hands do not pass through the trunk
    a, b = joints[3], joints[1]; ab = b - a
    through = 0.0
    for i in (5, 6, 8, 9):
        t = np.clip((joints[i] - a) @ ab / (ab @ ab), 0, 1); through += max(0.0, 3.2 - np.linalg.norm(joints[i] - a - t * ab))
    return 2.0 * float(out.sum()) + 0.0012 * float((high ** 2).mean() + 0.25 * high.max() ** 2) + 0.003 * ease + 0.004 * through

# ------------------------------------------------------------------------------------------------ drawing
D = None; DATA = None
def init(path):
    global D, DATA
    D = S.Drawer(); D.params = {}; S.base_data()["goon"]["bias"] = np.zeros(16); DATA = pickle.loads(pathlib.Path(path).read_bytes())

def render(o, mats, mid, ss):
    pos = np.einsum("vbij->vij", mats[o["bones"]][:, :, :3, :] * o["w"][:, :, None, None]) if False else None
    skin = np.einsum("vk,vkij->vij", o["w"], mats[o["bones"], :3, :])
    P = np.einsum("vij,vj->vi", skin[:, :, :3], o["pos"]) + skin[:, :, 3]
    N = np.einsum("vij,vj->vi", skin[:, :, :3], o["nrm"])
    V = np.empty((len(P), 6))
    V[:, 0] = (32 - P[:, 0]) * ss - 0.5; V[:, 1] = (32 + P[:, 1]) * ss - 0.5; V[:, 2] = P[:, 2]
    V[:, 3] = -N[:, 0]; V[:, 4] = -N[:, 1]; V[:, 5] = N[:, 2]
    n = len(o["idx"]); t = np.empty((n, 21))
    t[:, :18] = V[o["idx"]].reshape(n, 18); t[:, 18] = o["mat"]; t[:, 19] = o["part"]; t[:, 20] = o["relief"]
    D.e.call("raster", t, n, 64, ss, D.out)
    return D.shade(mid)

def ours_parts(d, lut):
    """(on with the drawn outline round it, part per pixel: -2 nothing / outline, -1 unnamed surface)."""
    on = d["on"]; cloth = on & (d["m"] != 0)
    a, b, c, e = S.shifted(cloth)
    return on | a | b | c | e, np.where(on, lut[np.clip(d["m"], 0, 15)], -2)

def compare(ref, on, part):
    keep = ~ref["ignore"]
    both = ref["on"] & on & keep; union = (ref["on"] | on) & keep
    iou = both.sum() / max(union.sum(), 1)
    good = []; weight = []
    for c in range(5):
        want = (ref["part"] == c) & keep
        n = want.sum()
        if n < 3: continue
        got = (part[want] == c).sum() + 0.4 * (part[want] == -1).sum()
        good.append(got / n); weight.append(np.sqrt(n))
    return float(iou), float(np.average(good, weights=weight)) if good else 1.0

def colour_match(ref, rgb, a):
    keep = ~ref["ignore"]; used = (ref["on"] | a) & keep; both = ref["on"] & a & keep
    off = np.sqrt(((rgb - ref["rgb"]) ** 2) @ S.LUMA)
    return float(np.where(both, np.clip(1 - off / 90, 0, 1), 0).sum() / max(used.sum(), 1))

def colour_overlap(ref, rgb, a):
    """how right the colours are where both pictures have a pixel: what tells front from back."""
    both = ref["on"] & a & ~ref["ignore"]
    off = np.sqrt(((rgb[both] - ref["rgb"][both]) ** 2) @ S.LUMA)
    return float(np.clip(1 - off / 70, 0, 1).mean()) if len(off) else 0.0

def loss(theta, k, centre=None, ss=2, ids=None):
    R, P, joints, radius = fk(theta)
    mats = matrices(R, P); total = 0.0
    ids = ids or (SEARCH if k <= 4 else ["bandit1", "gideon", "merc"])
    ids = [c for c in ids if k in DATA["refs"].get(c, {})]
    for cid in ids:
        ref = DATA["refs"][cid][k]; o = DATA["outfits"][cid]["bare" if ref["knocked"] else "full"]
        d = render(o, mats, 6.0, ss)
        iou, part = compare(ref, *ours_parts(d, DATA["outfits"][cid]["lut"]))
        rgb, a = picture(o, DATA["outfits"][cid]["look"], d)
        total += FACING.get(cid, 1.0) * ((1 - iou) + 0.8 * (1 - part) + 2.0 * (1 - colour_match(ref, rgb, a)) + 2.0 * (1 - colour_overlap(ref, rgb, a)))
    held = 0.0
    if centre is not None:                                  # this run stays in its own way of lying
        held = max(0.0, abs((theta[KEY.index("roll")] - centre + 180) % 360 - 180) - 40) / 30
    if k in HOLD:
        held += 1.5 * sum(max(0.0, abs(float((R[b] @ np.array([0.0, -1, 0]))[2]) - HOLD[k]) - 0.2) for b in (0, 2))
    if k in LEAN:
        for b in (0, 2):
            front = R[b] @ np.array([0.0, -1, 0])
            held += 1.5 * (max(0.0, abs(float(front[0]) - LEAN[k]) - 0.12) + max(0.0, float(front[2]) + 0.75))
    return total / sum(FACING.get(c, 1.0) for c in ids) + price(theta, joints, radius) + held

def cma(fn, start, sigma, iters, seed, pop=20):
    """separable CMA-ES in units of each parameter's range."""
    rng = np.random.default_rng(seed); n = len(start)
    mean = (start - LOW) / SPAN; sd = np.full(n, sigma); mu = pop // 2
    w = np.log(mu + 0.5) - np.log(np.arange(1, mu + 1)); w /= w.sum(); me = 1 / (w ** 2).sum()
    cs = (me + 2) / (n + me + 5); ds = 1 + cs; cc = 4 / (n + 4); c1 = 2 / ((n + 1.3) ** 2 + me) * (n + 2) / 3
    cmu = min(1 - c1, 2 * (me - 2 + 1 / me) / ((n + 2) ** 2 + me) * (n + 2) / 3)
    C = np.ones(n); ps = np.zeros(n); pc = np.zeros(n); step = 1.0
    best = (fn(start), start.copy())
    for _ in range(iters):
        z = rng.standard_normal((pop, n)); y = z * np.sqrt(C) * sd; X = mean + step * y
        f = np.array([fn(LOW + x * SPAN) for x in X]); o = np.argsort(f)[:mu]
        if f[o[0]] < best[0]: best = (float(f[o[0]]), LOW + X[o[0]] * SPAN)
        yw = w @ y[o]; mean = mean + step * yw
        ps = (1 - cs) * ps + np.sqrt(cs * (2 - cs) * me) * yw / (np.sqrt(C) * sd)
        pc = (1 - cc) * pc + np.sqrt(cc * (2 - cc) * me) * yw
        C = (1 - c1 - cmu) * C + c1 * (pc / sd) ** 2 + cmu * (w @ (y[o] / sd) ** 2)
        step *= np.exp(cs / ds * (np.linalg.norm(ps) / np.sqrt(n) - 1))
        step = min(step, 3.0)
    return best[0], np.clip(best[1], LOW, HIGH)

SWAP = [0, 1, 2, 3, 7, 8, 9, 4, 5, 6, 13, 14, 15, 10, 11, 12]
def from_points(k, roll, swap):
    """start: the joints laid on the hand-read sprite points (top view only)."""
    target = DATA["points"][k][SWAP if swap else slice(None)]
    def fn(theta):
        R, P, joints, radius = fk(theta)
        at = np.stack([32 - joints[:, 0], 32 + joints[:, 1]], 1)
        return float(((at - target) ** 2).sum(1).mean()) / 100 + price(theta, joints, radius)
    s = START.copy(); s[KEY.index("roll")] = roll
    pts = DATA["points"][k]
    if pts[0, 1] < pts[3, 1]: s[KEY.index("yaw")] = 180        # the head at the top of the picture
    return cma(fn, s, 0.15, 220, k * 10 + swap, pop=20)[1]

def job(args):
    k, name, swap = args
    theta = from_points(k, ORIENT[name], swap)
    return k, name, loss(theta, k, ORIENT[name]), theta

def refine(args):
    k, name, theta, seed, sigma, iters = args
    f, theta = cma(lambda t: loss(t, k, ORIENT.get(name)), theta, sigma, iters, seed)
    return k, name, f, theta

# ------------------------------------------------------------------------------------------------ preparing the sprites
def prepare(ks):
    import wardrobe_fit as F, wardrobe_chars as W, wardrobe_lib as L
    studio = F.Studio()
    txt = (MOD / "outfits" / "outfits.lua").read_text()
    lua = lambda s: json.loads(s.replace("{", "[").replace("}", "]"))
    looks = {m[1]: dict(ramps=np.array(lua(m[2]), float), down=np.array(lua(m[4]), float), rim=float(m[5])) for m in re.finditer(
        r"(\w+) = \{ramps = (\{.*?\}),\s*cuts = (\{.*?\}),\s*cutsDown = (\{.*?\}),\s*cavity = [\d.]+, rim = ([\d.]+)", txt, re.S)}
    outfits, refs, before = {}, {}, {}
    ids = W.GOONS + W.CIVILIANS
    for cid in ids:
        look = studio.character(cid)
        v = np.fromfile(MOD / "outfits" / f"{cid}.bin", np.float32).reshape(-1, 17).astype(float)
        idx = np.fromfile(MOD / "outfits" / f"{cid}.idx", np.uint32).astype(int).reshape(-1, 3)
        u = v[:, 6]; gear = np.floor((u + 0.5) * 0.5).astype(int); mat = np.floor((u - 2 * gear) * 16).astype(int)
        lut = np.array([PART.get(n, -1) for n in L.SLOT] + [-1] * (16 - len(L.SLOT)))[:16]
        o = dict(lut=lut, look=looks[cid])
        for tag, keep in (("full", np.ones(len(idx), bool)), ("bare", ~np.isin(gear[idx[:, 0]], (2, 3, 4)))):
            t = idx[keep]; used, inv = np.unique(t, return_inverse=True); t2 = inv.reshape(-1, 3); w = v[used]
            bones = w[:, 8:12].astype(int)
            o[tag] = dict(pos=w[:, :3], nrm=w[:, 3:6], bones=bones, w=w[:, 12:16], idx=t2, mat=mat[used][t2[:, 0]].astype(float),
                          part=bones[np.arange(len(w)), w[:, 12:16].argmax(1)][t2[:, 0]].astype(float), relief=(w[:, 7] - 0.5)[t2].mean(1))
        outfits[cid] = o
        # sprite pixels named by colour: only colours that one part alone has
        owners = {}
        for slot, hexes in look["ramps"].items():
            c = PART.get(slot)
            for h in hexes: owners.setdefault(tuple(bytes.fromhex(h)), set()).add(c)
        cols = np.array(list(owners), float); cls = np.array([next(iter(s)) if len(s) == 1 and None not in s else -1 for s in owners.values()])
        refs[cid] = {}
        for k in ks:
            if k not in look["refs"]: continue
            r = look["refs"][k]; full = F.place(F.frame(f"{cid}_death_{k}"), *r["shift"])
            rgb = full[..., :3].astype(float)
            own = np.unique(np.concatenate([looks[cid]["ramps"].reshape(-1, 3), cols]), axis=0)
            red = (full[..., 3] > 200) & (rgb[..., 0] > 40) & (rgb[..., 0] > 1.8 * rgb[..., 1]) & (rgb[..., 0] > 1.5 * rgb[..., 2])
            blood = red & ((((rgb[..., None, :] - own) ** 2) @ S.LUMA).min(-1) > 12 ** 2)     # red that is none of his own colours
            d2 = ((rgb[..., None, :] - cols) ** 2) @ S.LUMA; near = d2.argmin(-1)
            part = np.where(r["on"] & ~blood & (d2.min(-1) < 100), cls[near], -1)
            refs[cid][k] = dict(on=r["on"], rgb=rgb, part=part, knocked=k in look["knocked"],
                                ignore=r["ignore"] | blood | ((full[..., 3] > 200) & ~r["on"]), blood=blood, show=full)
    points, poses = {}, {}
    for k in ks:
        name = studio.st.frames[k]; ref = studio.D.refs[name]
        pts = ref["points"] + studio.st.nudges[name][:, :2]
        points[k] = np.stack([32 - pts[:, 0], 32 + pts[:, 1]], 1)
    # "before": the pose the offline tools use now (hand-read points through the ragdoll's bone solver)
    for cid in ids:
        v = outfits[cid]
        for k in refs[cid]:
            name = studio.st.frames[k]; nudge = studio.st.nudges[name]
            p = studio.D.points(name, nudge)
            studio.D.body({}, (studio.g.skel, *corners(v["full"])))
            studio.D.e.call("matrices", p, studio.D.mats)
            mats = studio.D.mats.copy()
            mid = max(2.0, studio.D.meta["midHeight"] * p[:, 2].mean() / studio.D.rest[:, 2].mean())
            before[cid, k] = (mats, mid)
    return dict(outfits=outfits, refs=refs, points=points, ids=ids), before

def corners(o):
    t = o["idx"]; n = len(t)
    return (o["pos"][t], o["nrm"][t], o["bones"][t], o["w"][t], o["mat"], np.zeros(n))

# ------------------------------------------------------------------------------------------------ scoring and pictures
def picture(o, look, d):
    """as the game paints a body on the floor."""
    m, on = d["m"], d["on"]; meta = D.meta
    light = d["light"] - look["rim"] * (1 - np.clip(D.out[..., 6], 0, 1))
    mm = np.clip(m, 0, 15)
    level = (light[..., None] >= look["down"][mm]).sum(-1)
    level = np.where(d["crease"], np.maximum(level - int(meta["drop"]), 0), level)
    rgb = np.where(on[..., None], look["ramps"][mm, level], 0.0); a = on.copy()
    outline = np.array(meta["outline"], float)
    ons = S.shifted(on); edge = ~(ons[0] & ons[1] & ons[2] & ons[3]); bare = m == 0
    sunk = on & ~bare & (d["frac"] < meta["rimHalf"]) & edge; rgb[sunk] = outline
    inner = S.shifted(on & ~sunk & ~bare); ring = (inner[0] | inner[1] | inner[2] | inner[3]) & ~on
    rgb[ring] = outline; a |= ring
    dark = a & (np.abs(rgb - outline).sum(-1) < 8); solid = sum(v.astype(int) for v in S.shifted(a))
    a &= ~(dark & (solid <= 1)); rgb[~a] = 0
    return rgb, a

def evaluate(cid, k, mats, mid):
    ref = DATA["refs"][cid][k]; o = DATA["outfits"][cid]
    d = render(o["bare" if ref["knocked"] else "full"], mats, mid, 4)
    iou, part = compare(ref, *ours_parts(d, o["lut"]))
    rgb, a = picture(o, o["look"], d)
    colour = colour_match(ref, rgb, a)
    return dict(shape=100 * iou, parts=100 * part, colour=100 * colour), np.dstack([rgb, a * 255]).astype(np.uint8)

BG = (112, 113, 122)
def cell(img, centre, z, w=34, h=62):
    im = Image.new("RGBA", (192, 192), BG + (255,)); t = Image.new("RGBA", (64, 64), BG + (255,))
    t.alpha_composite(Image.fromarray(img, "RGBA")); im.paste(t, (64, 64))
    cx, cy = centre
    return im.crop((64 + cx - w // 2, 64 + cy - h // 2, 64 + cx + w // 2, 64 + cy + h // 2)).resize((w * z, h * z), Image.NEAREST).convert("RGB")

def sheet(path, ks, ids, pictures, z):
    """per goon a row, per death: before | after | game."""
    cw = 28 if len(ks) > 2 else 34
    w, h = cw * z, 62 * z; left, gap = 52, 8
    im = Image.new("RGB", (left + len(ks) * (3 * w + gap), 36 + len(ids) * (h + 4)), (30, 30, 34)); d = ImageDraw.Draw(im)
    f = ImageFont.truetype("arial.ttf", 13)
    for i, k in enumerate(ks):
        x = left + i * (3 * w + gap)
        d.text((x + 4, 3), f"death {k}", font=f, fill=(255, 255, 255))
        for n, t in enumerate(("before", "after", "game")): d.text((x + n * w + 4, 19), t, font=f, fill=(200, 200, 205))
    for j, cid in enumerate(ids):
        y = 36 + j * (h + 4); d.text((3, y + 4), cid, font=f, fill=(255, 220, 140))
        for i, k in enumerate(ks):
            if (cid, k) not in pictures: continue
            before, after, game, ref = pictures[cid, k]
            ys, xs = np.nonzero(ref)
            c = ((xs.min() + xs.max()) // 2, (ys.min() + ys.max()) // 2)
            for n, img in enumerate((before, after, game)): im.paste(cell(img, c, z, cw), (left + i * (3 * w + gap) + n * w, y))
    im.save(path); print(path.name, im.size)

def main():
    start = time.time()
    ks = [int(a) for a in sys.argv[1:]] or list(range(1, 9))
    data, before = prepare(ks)
    cache = HERE / "cache.pkl"; cache.write_bytes(pickle.dumps(data))
    print(f"prepared {time.time() - start:.0f} s", flush=True)
    with multiprocessing.Pool(14, init, (str(cache),)) as pool:
        starts = pool.map(job, [(k, n, swap) for k in ks for n in ORIENT for swap in (0, 1)], chunksize=1)
        print(f"starting poses {time.time() - start:.0f} s", flush=True)
        last = json.loads((HERE / "fitted.json").read_text()) if (HERE / "fitted.json").exists() else {}
        old = {k: np.array([last[f"death{k}"]["params"][n] for n in KEY]) for k in ks if f"death{k}" in last}
        runs = []
        for k in ks:
            for i, n in enumerate(ORIENT):
                got = min((s for s in starts if s[:2] == (k, n)), key=lambda s: s[2])
                runs.append((k, n, got[3], 100 + k + 10 * i, 0.11, 130))
            if k in old: runs.append((k, "last fit", old[k], 600 + k, 0.05, 100))
        runs.sort(key=lambda r: r[0] > 4)
        first = pool.map(refine, runs, chunksize=1)
        print(f"first round {time.time() - start:.0f} s", flush=True)
        for k in ks: print(f"death {k} by way of lying (lower is better):", {r[1]: round(r[2], 3) for r in first if r[0] == k}, flush=True)
        ranked = {k: sorted((r for r in first if r[0] == k), key=lambda r: r[2]) for k in ks}
        more = [(k, "free", ranked[k][i][3], 500 + k + 20 * j, sg, 160) for k in ks for j, (i, sg) in enumerate(((0, 0.04), (0, 0.10), (1, 0.08)))]
        more.sort(key=lambda r: r[0] > 4)
        again = pool.map(refine, more, chunksize=1)
        best = {k: min([ranked[k][0]] + [r for r in again if r[0] == k], key=lambda r: r[2]) for k in ks}
        print(f"second round {time.time() - start:.0f} s", flush=True)
    init(str(cache))
    load = lambda n: json.loads((HERE / n).read_text()) if (HERE / n).exists() else {}
    fitted, scores = load("fitted.json"), load("scores.json")      # a run of some deaths keeps the others
    pictures = pickle.loads((HERE / "pictures.pkl").read_bytes()) if (HERE / "pictures.pkl").exists() else {}
    for k in ks:
        theta = best[k][3]; R, P, joints, radius = fk(theta); mats = matrices(R, P)
        fitted[f"death{k}"] = dict(params={n: round(float(v), 1) for n, v in zip(KEY, theta)},
                                   matrices=np.round(mats[:19], 5).reshape(19, 16).tolist(), joints=np.round(joints, 2).tolist())
        rows = {}
        for cid in data["ids"]:
            if k not in data["refs"][cid]: continue
            a, ia = evaluate(cid, k, *before[cid, k])
            b, ib = evaluate(cid, k, mats, max(2.0, D.meta["midHeight"] * joints[:, 2].mean() / 27.0))
            rows[cid] = dict(before=a, after=b)
            if k in old:
                Ro, Po, jo, _ = fk(old[k])
                rows[cid]["previous"] = evaluate(cid, k, matrices(Ro, Po), max(2.0, D.meta["midHeight"] * jo[:, 2].mean() / 27.0))[0]
            pictures[cid, k] = (ia, ib, data["refs"][cid][k]["show"], data["refs"][cid][k]["on"])
        mean = {t: {m: round(float(np.mean([r[t][m] for r in rows.values()])), 1) for m in ("shape", "parts", "colour")} for t in ("before", "previous", "after") if all(t in r for r in rows.values())}
        scores[f"death{k}"] = dict(mean=mean, goons=len(rows), each=rows)
        chest = float((R[2] @ np.array([0.0, -1, 0]))[2])
        fitted[f"death{k}"]["chest_up"] = round(chest, 2)
        print(f"death {k}: chest {'up' if chest > 0.5 else 'down' if chest < -0.5 else 'sideways'} ({chest:+.2f}) {mean}", flush=True)
    (HERE / "fitted.json").write_text(json.dumps(fitted))
    (HERE / "scores.json").write_text(json.dumps(scores, indent=1))
    (HERE / "pictures.pkl").write_bytes(pickle.dumps(pictures))
    show = ["bandit1", "police", "motor", "truck", "ped1", "ped2", "chef"]
    done = sorted({k for _, k in pictures}); low = [k for k in done if k <= 4]; high = [k for k in done if k > 4]
    if low:
        sheet(HERE / "before_after_1_2.png", low[:2], show, pictures, 3)
        if low[2:]: sheet(HERE / "before_after_3_4.png", low[2:], show, pictures, 3)
    if high: sheet(HERE / "before_after_5_8.png", high, ["bandit1", "merc", "gideon"], pictures, 2)
    cache.unlink()
    print(f"{time.time() - start:.0f} s")

if __name__ == "__main__":
    main()
