"""Everything the renderer draws with that is not the garment itself: outfits, poses, game sprites.

    ctx = scene.outfit("gideon")        cached; the stock outfit (swarm/cloth/data/outfits), colours from look.looks([])
    ctx.body                            wardrobe_lib.Body of the outfit without hood_collar (for shrink-wrapping)
    ctx.surface("cap_brim")             the same, without another replaceable item
    scene.POSES                         'top', 'death1'..'death8', 'smooth_back', 'smooth_34'
    scene.sprite("gideon", "death4")    uint8 64x64x4 game reference, lined up with render.render, or None
    scene.pose("gideon", "death4")      dict(bones (23,4,4), mid, down, bare)"""
import functools, json, pathlib, sys
import numpy as np
from PIL import Image

sys.dont_write_bytecode = True
HERE = pathlib.Path(__file__).resolve().parent; STUDIO = HERE.parent; LAB = STUDIO.parent
for _p in (LAB, LAB / "fit", STUDIO):
    if str(_p) not in sys.path: sys.path.append(str(_p))
import goon_preview as G                                        # the game's lua51.dll and the data folder
import look as LOOK

DATA = G.DATA; OUTFITS = DATA / "outfits"                       # the mod's: matid.png (and outfits.lua)
# meshes: the stock builder output, not the installed copies (ship.py writes garments into those)
MESHES = LAB / "swarm" / "cloth" / "data" / "outfits"
NB = 23                                                         # renderer.lua: bones the geometry shader takes
SIZE = 64                                                       # the model's origin is the middle of the picture
SLOTS = LOOK.SLOTS
POSES = ["top"] + [f"death{k}" for k in range(1, 9)] + ["smooth_back", "smooth_34"]
# item -> gear number in the mesh (swarm/cloth/build.py and flaps.py): these can be taken off an installed outfit
GEAR = {"plate_carrier": 1, "cap_brim": 2, "beanie": 3, "hair_ginger": 3, "chef_hat": 4, "headphones": 5, "apron": 6, "tie": 7,
        "sunglasses": 8, "shirt_open": 9, "hood_collar": 10, "suit_jacket": 11}
HATS = (2, 3, 4)                                                # gear that is off in the sprites of a "knocked" death

meta = G.table("meta.lua")                                      # light, power, ao, lift, cover, outline ...

@functools.lru_cache(None)
def matid():
    return np.array(Image.open(OUTFITS / "matid.png").convert("RGB"))

class Outfit:
    def __init__(self, name):
        if not (MESHES / f"{name}.bin").exists(): raise ValueError(f"no outfit {name!r} in {MESHES}")
        self.name = name
        self.verts = np.fromfile(MESHES / f"{name}.bin", np.float32).reshape(-1, 17)
        self.idx = np.fromfile(MESHES / f"{name}.idx", np.uint32).astype(np.int64).reshape(-1, 3)
        u = self.verts[:, 6]
        self.vgear = np.floor((u + 0.5) * 0.5).astype(int)
        self.gear = self.vgear[self.idx[:, 0]]                                   # per triangle
        self.mat = np.floor((u - 2 * self.vgear) * 16).astype(int)[self.idx[:, 0]]
        self.look = LOOK.looks([])[name]

    @property
    def amp(self):
        """pattern strength per slot, for baking a piece's column 7."""
        return LOOK.table([])[self.name]["amp"]

    @functools.cached_property
    def body(self): return self.surface("hood_collar")

    def surface(self, replaces=None):
        """the outfit as a wardrobe_lib.Body (tri (n,3,17), column 16 = material slot), without the item `replaces`."""
        import wardrobe_lib as L
        keep = self.gear != GEAR.get(replaces, -1)
        tri = self.verts[self.idx[keep]].astype(float)
        body = L.Body.__new__(L.Body)
        tri[:, :, 16] = self.mat[keep][:, None]
        body.tri = tri
        return body

    @functools.cached_property
    def knocked(self):
        """death numbers whose sprite has lost the hat."""
        import wardrobe_chars as W
        return tuple(W.look(self.name).get("knocked", ()))

@functools.lru_cache(None)
def outfit(name): return Outfit(name)

# ---------------------------------------------------------------- poses
@functools.lru_cache(None)
def fitted():
    return json.loads((LAB / "swarm" / "poses" / "fitted.json").read_text())

@functools.lru_cache(None)
def standing_bones():
    """the game's own standing pose (pose.lua + acts.lua on the idle clip, actor_unarmed_idle), run in the game's LuaJIT."""
    src = lambda n: (G.FILES / n).read_text(encoding="utf-8")
    path = (DATA / "base_p_idle.bin").as_posix()
    r = G.lua(f"""local K = (function(...) {src("pose.lua")}
        end)()
        local acts = (function(...) {src("acts.lua")}
        end)(K)
        local skel = (function() {src("data/skel_p.lua")} end)()
        local S = K.skeleton(skel.names, skel.heads)
        local ffi = require("ffi")
        local f = assert(io.open([[{path}]], "rb")) local bytes = f:read("*a") f:close()
        local floats = ffi.cast("const float*", bytes)
        local count = #skel.names
        local idle = {{}}
        for frame = 0, #bytes / (count * 64) - 1 do
            idle[frame + 1] = {{}}
            for b = 0, count - 1 do
                local m = {{}} for i = 0, 15 do m[i + 1] = floats[(frame * count + b) * 16 + i] end
                idle[frame + 1][b + 1] = m
            end
        end
        local P = acts.pose({{S = S, base = {{idle = idle, walk = idle, run = idle}}, name = "actor_unarmed_idle", p = 0, t = 0, phase = 0, speed = 0, turn = 0}})
        local m = K.matrices(S, P)
        return J(m)""")
    return pad_bones(np.array(r, float).reshape(-1, 4, 4))

def pad_bones(m):
    out = np.tile(np.eye(4), (NB, 1, 1)); n = min(len(m), NB); out[:n] = m[:n]
    return out

@functools.lru_cache(None)
def pose(name, pose_name):
    """what draw3d needs: bones, midHeight, down (cuts of bodies on the floor), bare (the hat is off)."""
    if pose_name.startswith("death"):
        f = fitted()[pose_name]; joints = np.array(f["joints"])
        return dict(bones=pad_bones(np.array(f["matrices"]).reshape(19, 4, 4)), down=1.0,
                    mid=max(2.0, meta["midHeight"] * joints[:, 2].mean() / 27.0), bare=int(pose_name[5:]) in outfit(name).knocked)
    if pose_name in ("top", "smooth_back", "smooth_34"):
        return dict(bones=standing_bones(), down=0.0, mid=meta["midHeight"], bare=False)
    raise ValueError(f"unknown pose {pose_name!r}, one of {POSES}")

# ---------------------------------------------------------------- the game's sprites
def _centred(sp):
    import wardrobe_fit as F
    return F.place(sp)

@functools.lru_cache(None)
def _player_death(k):
    """Steve's death frame as score.reference() reads it: what the fitted poses and the goon sprites are lined up with."""
    import score as S
    full = _centred(S.sprite(f"player_death_{k}", -1))
    rgb, _ = G.classify(full); on = full[..., 3] > 200
    r, g, b = (rgb[..., i] for i in range(3))
    blood = on & (r > 55) & (g < 40) & (b < 50) & (r > 2 * g)
    if blood.any():
        keep = on & ~blood
        for _ in range(2):
            a, c, d, e = S.shifted(keep); keep = keep | (blood & (a | c | d | e))
        on = on & keep
    return on

def _shifted_picture(img, dy, dx):
    out = np.zeros_like(img)
    h, w = img.shape[:2]
    out[max(dy, 0):h + min(dy, 0), max(dx, 0):w + min(dx, 0)] = img[max(-dy, 0):h + min(-dy, 0), max(-dx, 0):w + min(-dx, 0)]
    return out

@functools.lru_cache(None)
def sprite(name, pose_name):
    """the game's picture of this outfit in this pose, 64x64x4, lined up with render.render's; None if there is none."""
    if pose_name.startswith("smooth"): return None
    import wardrobe_fit as F
    if pose_name == "top":
        anim = f"{name}_unarmed_idle"
        if anim not in F.ANIM: return None
        full = _centred(F.frame(anim, 0))
        import render
        ours = render.render(outfit(name), "top")[..., 3] > 0
        on = full[..., 3] > 200
        def fit(s): m = np.roll(on, s, (0, 1)); return (m & ours).sum() / max((m | ours).sum(), 1)
        dy, dx = max(((dy, dx) for dy in range(-9, 10) for dx in range(-9, 10)), key=fit)
        out = _shifted_picture(full, dy, dx)
    else:
        anim = f"{name}_{pose_name[:5]}_{pose_name[5:]}"
        if anim not in F.ANIM: return None
        sp = F.frame(anim)
        out = F.place(sp, *F.align(sp, _player_death(int(pose_name[5:]))))
    out.setflags(write=False)
    return out
