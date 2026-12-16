"""The goon as the in-game renderer draws it, offline: same passes as mod/um_player3d/files/renderer.lua in numpy, on any
forced pose (T pose, idle frame, or a ragdoll run by the game's own Lua). Also fits the goon's shade thresholds so each
material has the same mix of shades as the game's bandit1 sprites.
    python goon_preview.py            preview sheet + numbers
    python goon_preview.py fit        refit goon.lua's cuts first
    python goon_preview.py check      preview on poses the fit never saw"""
import ctypes, json, math, pathlib, sys, collections
import numpy as np
from PIL import Image

HERE = pathlib.Path(__file__).resolve().parent; FILES = HERE / "mod" / "um_player3d" / "files"; DATA = FILES / "data"; OUT = HERE / "out" / "goon"
GAME = pathlib.Path("C:/Program Files (x86)/Steam/steamapps/common/Intravenous 3 Borderline")
SS = 4

# ---------- Lua (the game's own DLL): read the data tables and run the ragdoll ----------
def lua(code):
    L_ = ctypes.CDLL(str(GAME / "lua51.dll"))
    L_.luaL_newstate.restype = ctypes.c_void_p; L_.lua_tolstring.restype = ctypes.c_char_p
    for f in ("luaL_openlibs", "luaL_loadstring", "lua_pcall", "lua_tolstring", "lua_close"):
        getattr(L_, f).argtypes = {"luaL_openlibs": [ctypes.c_void_p], "luaL_loadstring": [ctypes.c_void_p, ctypes.c_char_p],
                                   "lua_pcall": [ctypes.c_void_p] + [ctypes.c_int] * 3, "lua_tolstring": [ctypes.c_void_p, ctypes.c_int, ctypes.c_void_p],
                                   "lua_close": [ctypes.c_void_p]}[f]
    s = L_.luaL_newstate(); L_.luaL_openlibs(s)
    json_ = """local function J(v) if type(v) == "table" then
        if #v > 0 then local t = {} for i = 1, #v do t[i] = J(v[i]) end return "[" .. table.concat(t, ",") .. "]" end
        local t = {} for k, x in pairs(v) do t[#t + 1] = string.format("%q:", k) .. J(x) end return "{" .. table.concat(t, ",") .. "}"
      elseif type(v) == "string" then return string.format("%q", v) end return tostring(v) end\n"""
    src = (json_ + code).encode()
    bad = L_.luaL_loadstring(s, src) or L_.lua_pcall(s, 0, 1, 0)
    text = L_.lua_tolstring(s, -1, None).decode(); L_.lua_close(s)
    if bad: raise SystemExit("lua: " + text)
    return json.loads(text)

def table(name): return lua("return J((function() " + (DATA / name).read_text(encoding="utf-8") + " end)())")

# ---------- poses: a 4x4 per bone ----------
def identity(n): return np.tile(np.eye(4), (n, 1, 1))
def idle(k, n): return np.fromfile(DATA / "goon_idle.bin", np.float32).reshape(-1, n, 4, 4)[k - 1].astype(float)
def ragdoll(push, seed=1, style="dead", mid=40.0):
    """(bones, canvas size, mid height) of a body that has come to rest after a shot from the side given by push."""
    src = (FILES / "ragdoll.lua").read_text(encoding="utf-8")
    meta = (DATA / "goon.lua").read_text(encoding="utf-8")
    r = lua(f"""local n = {seed}                                                -- the same fall every run
        math.random = function() n = (n * 9301 + 49297) % 233280 return n / 233280 end
        local R = (function(...) {src}
        end)()
        local meta = (function() {meta} end)()
        local id = {{}} for b = 1, #meta.names do id[b] = {{1,0,0,0, 0,1,0,0, 0,0,1,0, 0,0,0,1}} end
        local rag = R.new(meta, id, {{{push[0]}, {push[1]}}}, nil, "{style}")
        local _, _, z0 = R.middle(rag)
        for i = 1, 400 do if rag.done then break end R.update(rag, 0.05) end
        local m = R.matrices(rag)
        local x, y, z = R.middle(rag)
        for b = 1, #m do m[b][4], m[b][8] = m[b][4] - x, m[b][8] - y end
        return J({{m = m, z = z / z0}})""")
    return np.array(r["m"], float).reshape(-1, 4, 4), 120, max(2.0, mid * r["z"])

# ---------- the game's own death frames as forced poses: joints read off each sprite, in its pixels ----------
JOINTS = "head neck chest pelvis shL elL wrL shR elR wrR hipL knL anL hipR knR anR".split()
DEATHS = {   # face down unless noted; L is the character's left
    1: "11,46 11,41 10,36 10,27  5,37 2,32 7,30  16,37 17,32 10,30  7,25 5,16 10,6  13,25 13,14 14,5",        # on their back
    3: "10,49 10,44 10,37 10,26  15,40 17.5,32 18.5,25  5,40 3,32 1.5,25  13,24 15,14 17,6  7.5,24 5,14 4,6",
    4: "10,4 10,8 9.5,13 9.5,22  4.5,11 2,16 3,21  14.5,11 17,17 15,22  6.5,23 2.5,27 4,33  12,23 12.5,31 10,37",
    6: "13.5,4 13.5,9 13.5,14 13.5,23  7.5,12 4.5,18 2.5,25  19.5,12 22.5,18 23.5,25  10.5,24 8.5,31 9.5,39  16.5,24 19,31 20,41",
    8: "12,6 12,10 12,15 12,25  7.5,12 2,11 7,8  17,12 22,8 18,3  9,26 5,32 8,39  15,26 15,34 13,41",
}
SIZES = {1: (20, 51), 3: (21, 54), 4: (19, 42), 6: (26, 46), 8: (24, 48)}
HEIGHT = dict(head=3.5, neck=3.0, chest=3.5, pelvis=3.0, shL=3.0, shR=3.0, hipL=2.5, hipR=2.5)                  # off the floor; limbs 1.5

def matched(k, mid=40.0):
    """(bones, canvas size, mid height) of the model lying like death frame k, placed as the sprite is in a 64 px picture."""
    w, h = SIZES[k]
    pts = [tuple(map(float, v.split(","))) for v in DEATHS[k].split()]
    at = ",".join(f"{n} = {{{w / 2 - x}, {y - h / 2}, {HEIGHT.get(n, 1.5)}}}" for n, (x, y) in zip(JOINTS, pts))
    src = (FILES / "ragdoll.lua").read_text(encoding="utf-8"); meta = (DATA / "goon.lua").read_text(encoding="utf-8")
    r = lua(f"""local R = (function(...) {src}
        end)()
        local meta = (function() {meta} end)()
        local id = {{}} for b = 1, #meta.names do id[b] = {{1,0,0,0, 0,1,0,0, 0,0,1,0, 0,0,0,1}} end
        local rag = R.new(meta, id, {{0, 0}}, nil, "dead")
        local _, _, z0 = R.middle(rag)
        rag.p = {{{at}}}
        local _, _, z = R.middle(rag)
        return J({{m = R.matrices(rag), z = z / z0}})""")
    return np.array(r["m"], float).reshape(-1, 4, 4), 64, max(2.0, mid * r["z"])

# ---------- the passes ----------
def mesh(name): return np.fromfile(DATA / name, np.float32).reshape(-1, 3, 17).astype(float)

def raster(tris, bones, size, tex):
    matid = tex[..., 0]; relief = tex[..., 1].astype(float) / 255 - 0.5
    n = size * SS; depth = np.full((n, n), -1e9); mat = np.zeros((n, n), int); part = np.zeros((n, n), int); height = np.zeros((n, n)); nrm = np.zeros((n, n, 3)); cav = np.zeros((n, n))
    pos = np.concatenate([tris[..., :3], np.ones((*tris.shape[:2], 1))], -1)
    skin = (bones[tris[..., 8:12].astype(int)] * tris[..., 12:16][..., None, None]).sum(2)
    P = np.einsum("tcij,tcj->tci", skin, pos)[..., :3]; N = np.einsum("tcij,tcj->tci", skin[..., :3, :3], tris[..., 3:6])
    P[..., :2] *= -1; N[..., :2] *= -1
    th, tw = matid.shape
    for t in range(len(tris)):
        q = np.column_stack([(P[t, :, 0] + size / 2) * SS - 0.5, (size / 2 - P[t, :, 1]) * SS - 0.5])
        x0, y0 = np.maximum(np.ceil(q.min(0)).astype(int), 0); x1, y1 = np.minimum(np.floor(q.max(0)).astype(int), n - 1)
        if x1 < x0 or y1 < y0: continue
        den = (q[1, 1] - q[2, 1]) * (q[0, 0] - q[2, 0]) + (q[2, 0] - q[1, 0]) * (q[0, 1] - q[2, 1])
        if abs(den) < 1e-9: continue
        gx, gy = np.meshgrid(np.arange(x0, x1 + 1), np.arange(y0, y1 + 1))
        a = ((q[1, 1] - q[2, 1]) * (gx - q[2, 0]) + (q[2, 0] - q[1, 0]) * (gy - q[2, 1])) / den
        b = ((q[2, 1] - q[0, 1]) * (gx - q[2, 0]) + (q[0, 0] - q[2, 0]) * (gy - q[2, 1])) / den
        L = np.stack([a, b, 1 - a - b], -1); inside = L.min(-1) >= -1e-5
        L, yy, xx = L[inside], gy[inside], gx[inside]
        z = L @ P[t, :, 2]; win = z > depth[yy, xx]; L, yy, xx, z = L[win], yy[win], xx[win], z[win]
        uv = L @ tris[t, :, 6:8]
        depth[yy, xx] = z; height[yy, xx] = z; nrm[yy, xx] = L @ N[t]; part[yy, xx] = int(tris[t, 0, 16])
        ty, tx = np.clip(((1 - uv[:, 1]) * th).astype(int), 0, th - 1), np.clip((uv[:, 0] * tw).astype(int), 0, tw - 1)
        mat[yy, xx] = matid[ty, tx]; cav[yy, xx] = relief[ty, tx]
    return depth > -1e8, mat, part, height, nrm / (np.linalg.norm(nrm, axis=-1, keepdims=True) + 1e-9), cav

def shrink(cov, mat, part, height, nrm, cav, size):
    blk = lambda a: a.reshape(size, SS, size, SS, *a.shape[2:]).swapaxes(1, 2).reshape(size, size, SS * SS, *a.shape[2:])
    C, M, Q, Z, N = blk(cov), blk(mat), blk(part), blk(height), blk(nrm)
    V = blk(cav); c = (V * C).sum(-1) / np.maximum(C.sum(-1), 1)
    m = np.zeros((size, size), int); q = np.full((size, size), -1); h = np.full((size, size), -1000.0); frac = C.sum(-1) / 16; n = np.zeros((size, size, 3))
    for y, x in zip(*np.nonzero(frac)):
        k = C[y, x]; m[y, x] = np.bincount(M[y, x][k]).argmax(); q[y, x] = np.bincount(Q[y, x][k]).argmax(); h[y, x] = Z[y, x][k].mean()
        v = N[y, x][k].sum(0); n[y, x] = v / (np.linalg.norm(v) + 1e-9)
    return m, q, h, frac, n, c

def around(a, fill, r=1):
    """a shifted by every offset within r (a list of arrays)."""
    pad = np.pad(a, r, constant_values=fill); S = a.shape[0]
    return {(dx, dy): pad[r + dy:r + dy + S, r + dx:r + dx + S] for dy in range(-r, r + 1) for dx in range(-r, r + 1)}
CROSS = ((1, 0), (0, 1), (-1, 0), (0, -1))

def lit(pose, size, midHeight, goon, meta, matid, tris):
    """per game pixel: material, on, light value, crease, coverage."""
    m, q, h, frac, n, cav = shrink(*raster(tris, pose, size, matid), size)
    on = frac >= np.where(m == meta["skin"], meta["skinCover"], meta["cover"]) - 0.001
    d = np.array(meta["light"]); d = d / np.linalg.norm(d)
    lam = np.clip(n @ d, 0, 1)
    near = np.max(list(around(h, -1000.0, 2).values()), axis=0)
    light = lam ** meta["power"] - meta["ao"] * np.clip((near - h - 1.5) / 9, 0, 1) + meta["lift"] * np.clip((h - midHeight) / 8, -1, 1) + np.array(goon["bias"])[m] + goon["cavity"] * cav
    hs, qs = around(h, -1000.0), around(q, -1)
    crease = np.zeros_like(on)
    for d_ in CROSS: crease |= (qs[d_] >= 0) & (qs[d_] != q) & (hs[d_] > h + meta["line"])
    return m, on, light, crease, frac

def paint(m, on, light, crease, frac, goon, meta, state="cuts"):
    cuts = np.array(goon[state])[m]; level = (light[..., None] >= cuts).sum(-1)
    level = np.where(crease, np.maximum(level - int(goon["drop"]), 0), level)
    ramps = np.array(goon["ramps"], float); outline = np.array(goon["outline"], float)
    rgb = np.where(on[..., None], ramps[m, level], 0.0); a = on.copy()
    ons = around(on, False); edge = np.zeros_like(on)
    for d in CROSS: edge |= ~ons[d]
    bare = m == meta["skin"]
    sunk = on & ~bare & (frac < meta["rimHalf"]) & edge
    rgb[sunk] = outline
    ring = np.zeros_like(on); inner = around(on & ~sunk & ~bare, False)
    for d in CROSS: ring |= inner[d]
    ring &= ~on; rgb[ring] = outline; a |= ring
    dark = a & (np.abs(rgb - outline).sum(-1) < 8)                                       # tidy: lone border pixels go
    solid = sum(v.astype(int) for k, v in around(a, False).items() if k in CROSS)
    a &= ~(dark & (solid <= 1)); rgb[~a] = 0
    mats = np.where(on, m, -1)
    return np.dstack([rgb, a * 255]).astype(np.uint8), mats

class Goon:
    def __init__(self):
        self.goon, self.meta = table("goon.lua"), table("meta.lua")
        for k, v in (("cuts", [self.meta["cuts"]] * len(self.meta["names"])), ("cutsDown", [self.meta["cuts"]] * len(self.meta["names"])), ("outline", self.meta["outline"]), ("drop", self.meta["drop"]), ("cavity", 0.0)): self.goon.setdefault(k, v)
        self.matid = np.array(Image.open(DATA / "goon_matid.png").convert("RGB"))
        self.body, self.gun = mesh("goon.bin"), mesh("goon_gun.bin"); self.n = len(self.goon["names"])
    def lit(self, kind, arg=0, seed=1):
        if kind == "rag": pose, size, mid = ragdoll(arg, seed, mid=self.meta["midHeight"])
        elif kind == "death": pose, size, mid = matched(arg, self.meta["midHeight"])
        else: pose, size, mid = (identity(self.n) if kind == "t" else idle(arg, self.n)), 64, self.meta["midHeight"]
        tris = np.concatenate([self.body, self.gun]) if kind == "idle" else self.body
        return lit(pose, size, mid, self.goon, self.meta, self.matid, tris)

# the forced poses: the same mix as the sprites they are measured against (mostly bodies on the floor)
POSES = [("death", k, 1) for k in (1, 3, 4, 6, 8)] * 2 + [("rag", (math.cos(i * 0.8), math.sin(i * 0.8)), i + 1) for i in range(6)] + [("idle", k, 1) for k in (1, 4, 7, 10)]
HELD_OUT = [("rag", (math.cos(i * 0.8 + 0.4), math.sin(i * 0.8 + 0.4)), i + 40) for i in range(12)] + [("idle", k, 1) for k in (2, 5, 8, 11)]
STATES = {"cuts": lambda kind: kind in ("idle", "t"), "cutsDown": lambda kind: kind in ("rag", "death")}      # standing, lying

# ---------- the game's sprites ----------
REF = [("bandit1_death_1", -1), ("bandit1_death_3", -1), ("bandit1_death_4", -1), ("bandit1_death_6", -1), ("bandit1_death_8", -1),
       ("bandit1_p89_idle_breathe", 0), ("bandit1_p89_idle_breathe", 6), ("bandit1_unarmed_run", 0), ("bandit1_unarmed_run", 3), ("bandit1_climb", 0), ("bandit1_climb", 1)]
CLASS = {"shirt": [(54, 54, 40), (89, 99, 67), (121, 141, 75)], "pants": [(71, 46, 46), (58, 36, 37), (115, 65, 60)],
         "boot": [(51, 47, 58), (78, 74, 78), (117, 113, 97)], "skin": [(97, 44, 68), (155, 71, 79), (180, 118, 89), (196, 158, 115), (217, 184, 136)]}
DARK = [(30, 25, 33), (0, 0, 0), (25, 20, 28), (16, 0, 24), (34, 34, 34), (40, 30, 36)]
MATS = ("skin", "shirt", "pants", "boot")

def sprites(state=None):
    cat = json.load(open(HERE / "out" / "catalog.json")); atlas = {a: Image.open(HERE / "raw" / f"textures__spritesheets__{a}.png").convert("RGBA") for a in cat}
    for name, i in REF:
        if state and ("death" in name) != (state == "cutsDown"): continue
        for a, d in cat.items():
            if name in d:
                x, y, w, h = d[name][sorted(d[name], key=int)[i]]; yield np.array(atlas[a].crop((x, y, x + w, y + h))); break

def spread(mats, dark):
    """give each outline pixel the material next to it, so lines count towards the piece they edge."""
    mats = np.pad(mats, 2, constant_values=-1); dark = np.pad(dark, 2)
    for _ in range(2):
        new = mats.copy()
        for d in CROSS:
            s = np.roll(mats, d, (1, 0)); new = np.where(dark & (new < 0), s, new)
        mats = new
    return mats[2:-2, 2:-2]

def classify(img):
    rgb = img[..., :3].astype(int); on = img[..., 3] > 200
    near = lambda c: on & (np.abs(rgb - np.array(c)).sum(-1) <= 4)
    mats = np.full(on.shape, -1)
    for i, k in enumerate(MATS):
        for c in CLASS[k]: mats[near(c)] = i
    dark = np.zeros_like(on)
    for c in DARK: dark |= near(c)
    return rgb, spread(mats, dark)

def numbers(pairs):
    """pairs of (rgb, material 0..3 or -1). Per material: mean colour, share of dark and of light pixels, and of each colour."""
    px = [[] for _ in MATS]
    for rgb, mats in pairs:
        for i in range(len(MATS)): px[i] += rgb[mats == i].tolist()
    out = {}
    for k, v in list(zip(MATS, px)) + [("all", sum(px, []))]:
        v = np.array(v or [(np.nan,) * 3], float); luma = v @ [0.3, 0.59, 0.11]
        out[k] = {"n": len(v), "mean": v.mean(0), "dark": (luma < 40).mean(), "light": (luma > 100).mean(),
                  "share": collections.Counter(tuple(int(c) for c in p) for p in v if not np.isnan(p[0]))}
    return out

def show(label, stats):
    print(label)
    for k, s in stats.items(): print(f"  {k:6s} mean {s['mean'].round().astype(int).tolist()!s:16s} dark {s['dark']:5.1%}  light {s['light']:5.1%}")

# ---------- fit ----------
CAVITY = 0.5            # how strongly muscle grooves darken and ridges light up
def fit(G):
    """ramps = the sprite's own colours per material; cuts = the light quantiles that give each colour its sprite share."""
    names = G.meta["names"]; goon = G.goon
    goon["outline"] = [12, 9, 14]; goon["drop"] = 2; goon["cavity"] = CAVITY
    whole = numbers(map(classify, sprites()))
    for k in MATS:                                                                  # one ramp per material: its five commonest colours
        cols = colours(whole[k], k)
        top = sorted(sorted(cols, key=cols.get, reverse=True)[:5], key=lambda c: np.dot(c, [0.3, 0.59, 0.11]))
        goon["ramps"][names.index(k)] = [list(c) for c in top + [top[-1]] * (5 - len(top))]
    goon["ramps"][names.index("dark")] = [[20, 16, 22], [25, 20, 28], [30, 25, 33], [40, 30, 36], [51, 47, 58]]     # belt, eyes
    goon["ramps"][names.index("gun")] = [[30, 25, 33], [40, 44, 60], [70, 84, 86], [136, 163, 188], [181, 231, 203]]
    for state, wanted in STATES.items():
        ref = numbers(map(classify, sprites(state))); poses = [p for p in POSES if wanted(p[0])]; frames = [G.lit(*p) for p in poses]
        want = {}
        for k in MATS:
            j = names.index(k); cols = colours(ref[k] if ref[k]["share"] else whole[k], k)     # a view may not show boots at all
            share = np.zeros(5)
            for c, v in cols.items(): share[int(np.argmin([sum((a - b) ** 2 for a, b in zip(r, c)) for r in goon["ramps"][j]]))] += v
            want[j] = share / share.sum()
        # the outline comes from the silhouette whatever the cuts are: painting everything at the lightest shade shows where
        flat = dict(goon); flat[state] = [[-1e9] * 4] * len(names); flat["drop"] = 0
        pixels = collections.defaultdict(list)                                   # per material: light, on a fold line, outline
        for f in frames:
            img, mats = paint(*f, flat, G.meta, state)
            line = (np.abs(img[..., :3].astype(int) - goon["outline"]).sum(-1) < 8) & (img[..., 3] > 0)
            full = spread(mats, line)
            m, on, light, crease, _ = f
            for j in want:
                k = full == j
                pixels[j] += zip(light[k], crease[k], line[k] | ~on[k])
        for j, share in want.items():
            light, fold, edge = (np.array(v) for v in zip(*pixels[j]))
            plain, folded = np.sort(light[~edge & ~fold.astype(bool)])[::-1], light[~edge & fold.astype(bool)]
            cuts = [1e9] * 4; drop = goon["drop"]
            for level in (4, 3, 2, 1):                                           # top down: a fold pixel needs the cut `drop` higher
                need = share[level:].sum() * len(light) - ((folded >= cuts[level + drop - 1]).sum() if level + drop <= 4 else 0)
                n = int(round(min(max(need, 0), len(plain))))
                cut = plain[n - 1] if n else 1e9
                cuts[level - 1] = float(min(cut, cuts[level]) if level < 4 else cut)
            goon[state][j] = cuts
    for k in MATS:                                  # a piece the standing sprites never show (trousers, boots) is shaded as lying
        if not numbers(map(classify, sprites("cuts")))[k]["share"]: goon["cuts"][names.index(k)] = goon["cutsDown"][names.index(k)]
    write(goon)

def colours(stats, k):
    """how many pixels of each of the sprite's colours this material has; every dark one counts as the outline colour."""
    cols = collections.Counter()
    for c, v in stats["share"].items():
        to = min(CLASS[k] + DARK, key=lambda r: sum((a - b) ** 2 for a, b in zip(r, c)))
        cols[(30, 25, 33) if to in DARK else to] += v
    return cols

def write(goon):
    def L(v):
        if isinstance(v, list): return "{" + ",".join(L(x) for x in v) + "}"
        return json.dumps(v) if isinstance(v, str) else repr(round(float(v), 5))
    keys = ("ramps", "bias", "cuts", "cutsDown", "outline", "drop", "cavity", "idleFrames", "headX", "headY", "names", "heads", "tails")
    (DATA / "goon.lua").write_text("return { " + ", ".join(f"{k} = {L(goon[k])}" for k in keys) + " }\n", encoding="utf-8")

# ---------- preview ----------
def preview(G, path, poses=POSES):
    names = G.meta["names"]; rows = []
    def row(images, scale=5):
        cropped = []
        for im in images:
            im = Image.fromarray(im, "RGBA"); im = im.crop(im.getbbox()); cropped.append(im.resize((im.width * scale, im.height * scale), Image.NEAREST))
        r = Image.new("RGB", (sum(c.width + 20 for c in cropped), max(c.height for c in cropped) + 20), (72, 70, 74)); x = 10
        for c in cropped: r.paste(c, (x, 10), c); x += c.width + 20
        return r
    for state, wanted in STATES.items():
        ref = list(sprites(state)); shots = [paint(*G.lit(*p), G.goon, G.meta, state) for p in poses if wanted(p[0])]
        ours = []
        for img, mats in shots:
            line = (np.abs(img[..., :3].astype(int) - G.goon["outline"]).sum(-1) < 8) & (img[..., 3] > 0)
            full = spread(mats, line); remap = np.full(full.shape, -1)
            for i, k in enumerate(MATS): remap[full == names.index(k)] = i
            ours.append((img[..., :3].astype(int), remap))
        label = "lying" if state == "cutsDown" else "standing"
        show(label + " - sprites", numbers(map(classify, ref))); show(label + " - model", numbers(ours))
        rows += [row(ref[:5]), row([s[0] for s in shots][:6])]
    sheet = Image.new("RGB", (max(r.width for r in rows), sum(r.height + 8 for r in rows)), (20, 20, 20)); y = 0
    for i, r in enumerate(rows): sheet.paste(r, (0, y)); y += r.height + (2 if i % 2 == 0 else 14)
    sheet.save(path); print("wrote", path)

def compare(G, path, scale=8):
    """each death frame, the model in the same pose, and how alike their light and shade are where both have the body."""
    ref = list(sprites("cutsDown")); cells = []; scores = []
    for sprite, k in zip(ref, DEATHS):
        img, _ = paint(*G.lit("death", k), G.goon, G.meta, "cutsDown")
        h, w = sprite.shape[:2]; y0, x0 = 32 - h // 2, 32 - w // 2
        full = np.zeros((64, 64, 4), np.uint8); full[y0:y0 + h, x0:x0 + w] = sprite
        a, b = full[..., 3] > 200, img[..., 3] > 0; both = a & b
        luma = lambda v: v[..., :3].astype(float) @ [0.3, 0.59, 0.11]
        scores.append(((both.sum() / (a | b).sum()), np.corrcoef(luma(full)[both], luma(img)[both])[0, 1]))
        for im in (full, img): cells.append(Image.fromarray(im[4:60, 14:50], "RGBA").resize((36 * scale, 56 * scale), Image.NEAREST))
    sheet = Image.new("RGB", (len(cells) // 2 * (cells[0].width * 2 + 24), cells[0].height), (72, 70, 74))
    for i, c in enumerate(cells): sheet.paste(c, (i // 2 * (c.width * 2 + 24) + (i % 2) * c.width, 0), c)
    sheet.save(path)
    print("same outline %.0f%%, light and shade alike %.2f" % (100 * np.mean([s[0] for s in scores]), np.mean([s[1] for s in scores])))

if __name__ == "__main__":
    G = Goon()
    if "fit" in sys.argv: fit(G)
    preview(G, OUT / "shading.png", HELD_OUT if "check" in sys.argv else POSES)
    compare(G, OUT / "matched.png")
