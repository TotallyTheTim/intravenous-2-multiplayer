"""Posing, drawing and scoring a body against the game's bandit1 frames.

Scored per pixel: every pixel that either picture uses earns up to 1 for having the game's colour there, 0 if only one of
the two has it at all. The score is the average, so shape, placement, clothing and shading all count, pixel by pixel.
TRAIN frames are what the search sees; TEST frames are never used to change the body."""
import ctypes, json, pathlib, sys
import numpy as np

HERE = pathlib.Path(__file__).resolve().parent; LAB = HERE.parent; sys.path[:0] = [str(HERE), str(LAB)]
import goon_preview as G
import body as B
from PIL import Image

JOINTS = G.JOINTS
MATS = (B.SKIN, B.SHIRT, B.PANTS, B.BOOT)
WEIGHT = dict(pixel=1.0)
# ---------- the frames: sprite, joints in its pixels, lying or standing, weight ----------
def deaths(k): return dict(sprite=(f"bandit1_death_{k}", -1), at=G.DEATHS[k], lying=True)
FRAMES = {
    **{f"death{k}": deaths(k) for k in (1, 3, 4, 6, 8)},
    "idle":  dict(sprite=("bandit1_unarmed_idle", 0), lying=False,
                  at="12,5 12,5.5 12,5.5 12,5.5  6,5.5 2.8,6 2.5,4  18,5.5 21.2,6 21.5,4  9.5,5.5 9.5,5.5 9.5,5  14.5,5.5 14.5,5.5 14.5,5"),
    "death2": dict(sprite=("bandit1_death_2", -1), lying=True,
                   at="18,48 18,43 18,37 18,27  11.5,39 5.5,34.5 2.5,30.5  24.5,39 29,32 33.5,28.5  15,26 12.5,18 13,11  21.5,26 22,16 21,7"),
    "death5": dict(sprite=("bandit1_death_5", -1), lying=True,
                   at="22.5,47 22.5,42 22.5,36 22.5,26  15.5,38 8,35.5 2,32  30,38 37,36.5 42,39.5  19.5,25 16.5,17 18,10  25.5,25 27,15 25.5,7"),
    "run":   dict(sprite=("bandit1_unarmed_run", 3), lying=False,
                  at="12.5,13 12.5,13.5 12.5,13.5 12.5,13.5  6,11 4.5,6.5 8.5,2.5  19,16 22,19 23,21.5  10,13 9.5,12 9.5,11  15,14 15.5,15 15.5,16"),
}
TRAIN = ["death1", "death2", "death3", "death4", "death6", "death8", "idle"]
TEST = ["death5", "run"]

# ---------- the sprite side ----------
_atlas = {}
def sprite(name, i):
    cat = json.load(open(LAB / "out" / "catalog.json"))
    for a, d in cat.items():
        if name in d:
            x, y, w, h = d[name][sorted(d[name], key=int)[i]]
            if a not in _atlas: _atlas[a] = Image.open(LAB / "raw" / f"textures__spritesheets__{a}.png").convert("RGBA")
            return np.array(_atlas[a].crop((x, y, x + w, y + h)))

def shifted(a, fill=False):
    """the four neighbours of each pixel."""
    p = np.pad(a, 1, constant_values=fill)
    return p[1:-1, 2:], p[2:, 1:-1], p[1:-1, :-2], p[:-2, 1:-1]
def boundary(on): a, b, c, d = shifted(on); return on & ~(a & b & c & d)
LUMA = np.array([0.3, 0.59, 0.11])

def reference(name):
    f = FRAMES[name]; s = sprite(*f["sprite"]); h, w = s.shape[:2]
    full = np.zeros((64, 64, 4), np.uint8); y0, x0 = 32 - h // 2, 32 - w // 2; full[y0:y0 + h, x0:x0 + w] = s
    rgb, cls = G.classify(full); on = full[..., 3] > 200
    r, g, b = (rgb[..., i] for i in range(3))
    blood = on & (r > 55) & (g < 40) & (b < 50) & (r > 2 * g)
    if blood.any():                                                     # loose drops are not the body
        keep = on & ~blood
        for _ in range(2): a, c, d, e = shifted(keep); keep = keep | (blood & (a | c | d | e))
        on = on & keep
    mats = np.full(on.shape, -1)
    for i, m in enumerate(MATS): mats[cls == i] = m
    pts = np.array([[w / 2 - x, y - h / 2] for x, y in (map(float, v.split(",")) for v in f["at"].split())])
    return dict(on=on, ignore=blood, mats=mats, rgb=rgb.astype(float), edge=boundary(on), points=pts, lying=f["lying"])

# ---------- the Lua half ----------
class Engine:
    def __init__(self):
        L = ctypes.CDLL(str(G.GAME / "lua51.dll")); v = ctypes.c_void_p
        L.luaL_newstate.restype = v; L.lua_tolstring.restype = ctypes.c_char_p
        for f, a in (("luaL_openlibs", [v]), ("luaL_loadstring", [v, ctypes.c_char_p]), ("lua_pcall", [v, ctypes.c_int, ctypes.c_int, ctypes.c_int]),
                     ("lua_tolstring", [v, ctypes.c_int, v]), ("lua_getfield", [v, ctypes.c_int, ctypes.c_char_p]), ("lua_pushnumber", [v, ctypes.c_double])):
            getattr(L, f).argtypes = a
        self.L = L; self.s = L.luaL_newstate(); L.luaL_openlibs(self.s)
        rag = (G.FILES / "ragdoll.lua").read_text(encoding="utf-8")
        self.run("RAGDOLL = (function(...) " + rag + "\nend)()")
        self.run((HERE / "engine.lua").read_text(encoding="utf-8"))
    def check(self, bad):
        if bad: raise RuntimeError(self.L.lua_tolstring(self.s, -1, None).decode())
    def run(self, src): self.check(self.L.luaL_loadstring(self.s, src.encode()) or self.L.lua_pcall(self.s, 0, 0, 0))
    def call(self, fn, *args):
        self.L.lua_getfield(self.s, -10002, fn.encode())
        for a in args: self.L.lua_pushnumber(self.s, a.ctypes.data if isinstance(a, np.ndarray) else a)
        self.check(self.L.lua_pcall(self.s, len(args), 0, 0))

# ---------- one body, one pose, one picture ----------
BASE = None
def base_data():
    global BASE
    if BASE is None:
        goon, meta = G.table("goon.lua"), G.table("meta.lua")
        skel = [h + t for h, t in zip(goon["heads"], goon["tails"])]
        skel += [skel[B.B["Chest"]]] * (len(B.NAMES) - len(skel))              # the two shirt flaps start as the chest
        BASE = dict(goon=goon, meta=meta, skel=np.array(skel, float))
    return BASE

class Drawer:
    def __init__(self):
        self.e = Engine(); d = base_data(); self.meta = d["meta"]; self.ramps = np.array(d["goon"]["ramps"], float)
        self.refs = {n: reference(n) for n in FRAMES}
        self.out = np.zeros((64, 64, 8)); self.rest = np.zeros((16, 3)); self.mats = np.zeros((len(B.NAMES), 4, 4))
        light = np.array(self.meta["light"], float); self.light = light / np.linalg.norm(light)

    def body(self, params=None, raw=None):
        """set the body to draw: from params, or raw = (skeleton, pos, nrm, bones, weights, mat, relief)."""
        sk, pos, nrm, bones, w, mat, relief = raw if raw is not None else B.build(base_data()["skel"], params)
        self.params = params or {}
        self.pos = np.concatenate([pos, np.ones((*pos.shape[:2], 1))], -1); self.nrm = nrm; self.bones = bones.astype(int); self.w = w
        self.tri = np.zeros((len(pos), 21)); self.tri[:, 18] = mat; self.tri[:, 20] = relief
        self.tri[:, 19] = self.bones[np.arange(len(pos))[:, None], np.arange(3)[None], self.w.argmax(-1)][:, 0]
        # corners that share a place and weights are posed once
        key = np.concatenate([self.pos[..., :3], self.nrm, self.bones, self.w], -1).reshape(-1, 14)
        u, inv = np.unique(key, axis=0, return_inverse=True)
        self.upos = np.concatenate([u[:, :3], np.ones((len(u), 1))], 1); self.unrm = u[:, 3:6]; self.ubones = u[:, 6:10].astype(int); self.uw = u[:, 10:]
        self.corner = inv.reshape(-1, 3)
        self.skel = np.ascontiguousarray(sk); self.e.call("skeleton", self.skel, self.rest, float(self.params.get("flap_roll", 0.0)), float(self.params.get("shrug", 1.0)))

    def points(self, name, nudge):
        r = self.refs[name]; p = np.zeros((16, 3)); p[:, :2] = r["points"] + nudge[:, :2]
        if r["lying"]: p[:, 2] = [G.HEIGHT.get(j, 1.5) for j in JOINTS]
        else:                                            # standing: heights from the rest skeleton, the arms hanging
            z = self.rest[:, 2].copy()
            for q in ("L", "R"):
                sh, el, wr = (JOINTS.index(n + q) for n in ("sh", "el", "wr"))
                upper, fore = np.linalg.norm(self.rest[el] - self.rest[sh]), np.linalg.norm(self.rest[wr] - self.rest[el])
                z[el] = z[sh] - upper * 0.93; z[wr] = z[el] - fore * 0.9
            p[:, 2] = z
        p[:, 2] = np.maximum(p[:, 2] + nudge[:, 2], 1.0)
        return p

    def draw(self, name, nudge, size=64):
        """the same passes as the game: returns rgb, on, material per pixel."""
        pts = self.points(name, nudge)
        self.e.call("matrices", pts, self.mats)
        skin = (self.mats[self.ubones] * self.uw[..., None, None]).sum(1)
        P = np.einsum("cij,cj->ci", skin[:, :3, :], self.upos)[self.corner]; N = np.einsum("cij,cj->ci", skin[:, :3, :3], self.unrm)[self.corner]
        t = self.tri
        t[:, 0:18:6] = (size / 2 - P[..., 0]) * G.SS - 0.5
        t[:, 1:18:6] = (size / 2 + P[..., 1]) * G.SS - 0.5
        t[:, 2:18:6] = P[..., 2]
        t[:, 3:18:6] = -N[..., 0]; t[:, 4:18:6] = -N[..., 1]; t[:, 5:18:6] = N[..., 2]
        self.e.call("raster", t, len(t), size, G.SS, self.out)
        z = pts[:, 2]; standing = self.rest[:, 2].mean()
        mid = max(2.0, self.meta["midHeight"] * z.mean() / standing)
        return dict(self.shade(mid), lying=self.refs[name]["lying"])

    def shade(self, mid):
        o = self.out; meta = self.meta; frac = o[..., 0]; m = o[..., 1].astype(int); q = o[..., 2].astype(int); h = o[..., 3]
        p = self.params
        bias = np.array(base_data()["goon"]["bias"], float)
        for mat, key in ((B.SKIN, "bias_skin"), (B.SHIRT, "bias_shirt"), (B.PANTS, "bias_pants"), (B.BOOT, "bias_boot")): bias[mat] += p.get(key, 0.0)
        bias = np.concatenate([bias, bias[[B.PANTS] * max(0, 10 - len(bias))]])               # extra materials shade as cloth
        on = frac >= np.where(m == meta["skin"], meta["skinCover"], meta["cover"]) - 0.001
        lam = np.clip(o[..., 4:7] @ self.light, 0, 1)
        pad = np.pad(h, 2, constant_values=-1000.0)
        rows = np.maximum.reduce([pad[i:i + 64, 2:-2] for i in range(5)]); pad2 = np.pad(rows, ((0, 0), (2, 2)), constant_values=-1000.0)
        near = np.maximum.reduce([pad2[:, i:i + 64] for i in range(5)])
        light = lam ** meta["power"] - meta["ao"] * np.clip((near - h - 1.5) / 9, 0, 1) + meta["lift"] * np.clip((h - mid) / 8, -1, 1) + bias[m] + G.CAVITY * o[..., 7]
        crease = np.zeros_like(on)
        for hs, qs in zip(shifted(h, -1000.0), shifted(q, -1)): crease |= (qs >= 0) & (qs != q) & (hs > h + meta["line"])
        return dict(m=m, on=on, light=light, crease=crease, frac=frac)

    def paint(self, d, cuts, drop=2):
        m, on = d["m"], d["on"]; cuts = cuts[int(d["lying"])]                  # [standing, lying], as in the game
        level = (d["light"][..., None] >= cuts[m]).sum(-1)
        level = np.where(d["crease"], np.maximum(level - drop, 0), level)
        outline = np.array((12.0, 9.0, 14.0))
        rgb = np.where(on[..., None], self.ramps[m, level], 0.0); a = on.copy()
        ons = shifted(on); edge = ~(ons[0] & ons[1] & ons[2] & ons[3])
        bare = m == self.meta["skin"]
        sunk = on & ~bare & (d["frac"] < self.meta["rimHalf"]) & edge
        rgb[sunk] = outline
        inner = shifted(on & ~sunk & ~bare)
        ring = (inner[0] | inner[1] | inner[2] | inner[3]) & ~on
        rgb[ring] = outline; a |= ring
        dark = a & (np.abs(rgb - outline).sum(-1) < 8)
        solid = sum(v.astype(int) for v in shifted(a))
        a &= ~(dark & (solid <= 1)); rgb[~a] = 0
        mats = np.where(on, m, -1)
        line = dark & a                                                   # outline pixels count for the piece they edge
        for _ in range(2):
            new = mats
            for s in shifted(mats, -1): new = np.where(line & (new < 0), s, new)
            mats = new
        return rgb, a, mats

    def measure(self, name, rgb, a, mats):
        r = self.refs[name]; keep = ~r["ignore"]
        used = (r["on"] | a) & keep; both = r["on"] & a & keep
        off = np.sqrt(((rgb - r["rgb"]) ** 2) @ LUMA)                          # colour distance as the eye weighs it
        return dict(pixel=float(np.where(both, np.clip(1 - off / 90, 0, 1), 0.0).sum() / used.sum()),
                    exact=float((both & (off < 12)).sum() / used.sum()), shape=float(both.sum() / used.sum()))

    def score(self, name, nudge, cuts):
        return self.measure(name, *self.paint(self.draw(name, nudge), cuts))

def total(s): return sum(WEIGHT[k] * s[k] for k in WEIGHT)
def pose_cost(nudge):
    """poses may be corrected, not reinvented: a price on moving joints away from where they were read."""
    xy, z = nudge[:, :2], nudge[:, 2]
    return 0.004 * float((xy ** 2).sum(1).mean()) + 0.0004 * float((z ** 2).mean()) + 0.0015 * float(max(0, np.abs(xy).max() - 2.0))

def fit_cuts(drawer, frames, nudges):
    """light thresholds that give every material the sprite's own mix of shades, standing and lying apart."""
    n = len(drawer.ramps); cuts = np.tile(np.array(drawer.meta["cuts"], float), (2, n, 1))
    lights = [{m: [] for m in MATS} for _ in range(2)]; shares = [{m: np.zeros(5) for m in MATS} for _ in range(2)]
    for f in frames:
        d = drawer.draw(f, nudges[f]); r = drawer.refs[f]; k = int(r["lying"])
        inner = r["on"] & ~r["edge"]
        sp = sprite(*FRAMES[f]["sprite"]); h, w = sp.shape[:2]
        full = np.zeros((64, 64, 3)); full[32 - h // 2:32 - h // 2 + h, 32 - w // 2:32 - w // 2 + w] = sp[..., :3]
        for m in MATS:
            lights[k][m] += d["light"][d["on"] & (d["m"] == m)].tolist()
            px = full[inner & (r["mats"] == m)]
            if len(px): shares[k][m] += np.bincount(((px[:, None] - drawer.ramps[m][None]) ** 2).sum(-1).argmin(1), minlength=5)
    for k in (0, 1):
        for m in MATS:                                  # a piece the standing sprites never show is shaded as lying
            have = shares[k][m] if shares[k][m].sum() else shares[1 - k][m]
            light = lights[k][m] or lights[1 - k][m]
            if light and have.sum(): cuts[k, m] = np.quantile(np.array(light), np.clip(np.cumsum(have / have.sum())[:4], 0, 1))
    return cuts
