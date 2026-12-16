"""Five versions of Steve's head to choose from, written to out/goon/fit/steve_head/v1.bin .. v5.bin (model.bin format).
All start from the untouched model in out/goon/fit/steve_backup/.   python fit/steve_heads.py"""
import pathlib, sys
import numpy as np
from PIL import Image
sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent))
import morph, muscles as U
from steve_head import finer, smooth

LAB = pathlib.Path(__file__).resolve().parent.parent; FIT = LAB / "out" / "goon" / "fit"; OUT = FIT / "steve_head"
NECK, HEAD = 3, 4
CENTRE = np.array((0.0, 0.1, 47.4))

def read(path): return np.fromfile(path, np.float32).reshape(-1, 17).astype(float)
def share(rows, bone): return ((rows[:, 8:12] == bone) * rows[:, 12:16]).sum(1)

def weld(rows):
    key, which = np.unique(rows[:, :3], axis=0, return_inverse=True)
    first = np.zeros(len(key), int); first[which] = np.arange(len(rows))
    return key, which, first

def finish(rows, key, p, which, crease, own_below=None):
    """positions -> rows, with normals: the model's own turned by what moved; across `crease` degrees an edge stays hard."""
    tri = which.reshape(-1, 3); around = [[] for _ in range(len(key))]
    for t, corners in enumerate(tri):
        for c in corners: around[c].append(t)
    moved = np.linalg.norm(p - key, axis=1) > 1e-4
    hard = np.cos(np.radians(crease))
    def normals(points):
        v = points[tri]; face = np.cross(v[:, 1] - v[:, 0], v[:, 2] - v[:, 0]); unit = face / np.maximum(np.linalg.norm(face, axis=1, keepdims=True), 1e-9)
        n = rows[:, 3:6].reshape(-1, 3, 3).copy()
        for t, corners in enumerate(tri):
            for i, c in enumerate(corners):
                if not moved[c]: continue
                near = np.array(around[c]); m = face[near[unit[near] @ unit[t] > hard]].sum(0); length = np.linalg.norm(m)
                if length > 1e-9: n[t, i] = m / length
        return n.reshape(-1, 3)
    turn = np.zeros((len(key), 3)); count = np.zeros(len(key))
    np.add.at(turn, which, normals(p) - normals(key)); np.add.at(count, which, 1)
    turn = morph.smoothed(turn / count[:, None], tri, 4)
    n = rows[:, 3:6] + turn[which]
    if own_below is not None:                               # flat cuts: the new faces' own normals, so they read as planes
        flat = own_below[which]; n[flat] = normals(p)[flat]
    out = rows.copy(); out[:, :3] = p[which]; out[:, 3:6] = n / np.maximum(np.linalg.norm(n, axis=1, keepdims=True), 1e-9)
    return out

def stitch(before, key, p):
    """where a split triangle meets a whole one, the new midpoint stays on the whole one's straight edge: no cracks."""
    at = {tuple(np.round(v, 4)): i for i, v in enumerate(key)}
    for t in before.reshape(-1, 3, 17):
        if ((t[:, 8:12] == HEAD) * t[:, 12:16]).sum() > 0.6: continue          # split by finer(): the same test
        for u, v in ((0, 1), (1, 2), (2, 0)):
            m = at.get(tuple(np.round((t[u, :3] + t[v, :3]) / 2, 4)))
            if m is not None: p[m] = (p[at[tuple(np.round(t[u, :3], 4))]] + p[at[tuple(np.round(t[v, :3], 4))]]) / 2

def parts(rows):
    key, which, first = weld(rows)
    return key, which, share(rows, HEAD)[first], share(rows, NECK)[first]

def narrower(x, z, head, width, chin, cheek=47.0):
    taper = 1 - (1 - chin) * smooth((cheek - z) / (cheek - 44.3))
    return x * (1 - head * (1 - width * taper))

def slim(rows, width=0.86, chin=1.0):
    key, which, head, neck = parts(rows); p = key.copy()
    p[:, 0] = narrower(key[:, 0], key[:, 2], head, width, chin)
    return finish(rows, key, p, which, 60)

def angular(rows):
    """flat cuts: the sides of the jaw, its underside and a square chin. Where two cuts meet there is a hard edge."""
    before = rows; rows = finer(rows); key, which, head, neck = parts(rows); p = key.copy()
    p[:, 0] = narrower(key[:, 0], key[:, 2], head, 0.89, 1.0)
    weight = np.clip(head * 1.3, 0, 1)
    def cut(n, through, only):
        n = np.array(n, float); n /= np.linalg.norm(n)
        over = np.maximum((p - through) @ n, 0) * only * weight
        p[:] = p - over[:, None] * n
    low = (key[:, 2] < 47.2) & (key[:, 1] < 0.9)            # in front of the ears, under the cheekbones
    for side in (1, -1):
        cut((side * 1.0, -0.1, -0.5), (side * 2.45, -0.5, 46.0), low & (side * key[:, 0] > 0.8) & (key[:, 2] < 46.4))        # jaw side
    cut((0, -0.38, -1.0), (0, -3.3, 44.55), low & (key[:, 2] < 45.8))                                    # underside, rising to the ear
    cut((0, -1.0, -0.1), (0, -3.62, 45.0), low & (key[:, 2] < 45.3))                                      # chin front
    stitch(before, key, p)
    return finish(rows, key, p, which, 38)

def radius_map(path):
    """outer radius of a head in every direction from CENTRE (height x angle)."""
    t = read(path).reshape(-1, 3, 17); mine = (((t[:, :, 8:12] == HEAD) * t[:, :, 12:16]).sum(2).mean(1) > 0.5)
    bary = np.array([(a, b, 8 - a - b) for a in range(9) for b in range(9 - a)]) / 8
    v = np.einsum("sk,tkj->tsj", bary, t[mine, :, :3]).reshape(-1, 3) - CENTRE
    r = np.linalg.norm(v, axis=1); i = np.clip(((np.arcsin(v[:, 2] / r) / np.pi + 0.5) * U.NT).astype(int), 0, U.NT - 1)
    j = ((np.arctan2(v[:, 0], -v[:, 1]) / (2 * np.pi) + 0.5) * U.NA).astype(int) % U.NA
    g = np.zeros((U.NT, U.NA)); np.maximum.at(g, (i, j), r)
    have = (g > 0).astype(float); filled = U.blur(g, 1.5, 2) / np.maximum(U.blur(have, 1.5, 2), 1e-6)
    return U.blur(np.where(g > 0, g, filled), 0.8, 1.0)

def shaped(rows, amount=0.8):
    """his own head, each direction moved toward the study's outline; nose and ears ride along."""
    diff = radius_map(LAB / "out" / "goon" / "bases" / "anatomy" / "goon.bin") - radius_map(FIT / "steve_backup" / "model.bin")
    diff = U.blur(diff, 0.7, 1.2)
    rows = finer(rows); key, which, head, neck = parts(rows)
    v = key - CENTRE; r = np.maximum(np.linalg.norm(v, axis=1), 1e-6)
    y = np.clip((np.arcsin(v[:, 2] / r) / np.pi + 0.5) * U.NT - 0.5, 0, U.NT - 1); x = (np.arctan2(v[:, 0], -v[:, 1]) / (2 * np.pi) + 0.5) * U.NA - 0.5
    y0 = y.astype(int); x0 = np.floor(x).astype(int); fy, fx = y - y0, x - x0; y1 = np.minimum(y0 + 1, U.NT - 1); x0, x1 = x0 % U.NA, (x0 + 1) % U.NA
    move = (diff[y0, x0] * (1 - fx) + diff[y0, x1] * fx) * (1 - fy) + (diff[y1, x0] * (1 - fx) + diff[y1, x1] * fx) * fy
    weight = head * smooth((key[:, 2] - 43.9) / 1.0) * (1 - smooth((key[:, 2] - 46.8) / 1.4))
    p = key + v / r[:, None] * (np.clip(move, -1.1, 0.8) * amount * weight)[:, None]
    p[:, 1] = key[:, 1] + (p[:, 1] - key[:, 1]) * np.where(key[:, 1] < 0, 0.15, 1.0)        # his face stays where it is
    p[:, 0] = narrower(p[:, 0], p[:, 2], head, 0.92, 1.0)
    p = key + morph.smoothed(p - key, which.reshape(-1, 3), 14)
    return finish(rows, key, p, which, 60)

def transplant(rows):
    """the study's head in place of his, coloured from the nearest spot on his own."""
    study = read(LAB / "out" / "goon" / "bases" / "anatomy" / "goon.bin").reshape(-1, 3, 17)
    new = study[(((study[:, :, 8:12] == HEAD) | (study[:, :, 8:12] == NECK)) * study[:, :, 12:16]).sum(2).mean(1) > 0.6].reshape(-1, 17)
    for _ in range(2): new = finer(new)                     # fine enough for his face patch to keep its shape
    old = rows.reshape(-1, 3, 17); mine = (((old[:, :, 8:12] == HEAD) * old[:, :, 12:16]).sum(2).mean(1) > 0.5) & (old[:, :, 2].mean(1) > 44.2)
    bary = np.array([(a, b, 10 - a - b) for a in range(11) for b in range(11 - a)]) / 10
    spots = np.einsum("sk,tkj->tsj", bary, old[mine, :, :3]).reshape(-1, 3); uvs = np.einsum("sk,tkj->tsj", bary, old[mine, :, 6:8]).reshape(-1, 2)
    def frame(v):                                                              # both heads in the same box, chin to crown
        high = v[v[:, 2] > 44.6]; lo, hi = high.min(0), high.max(0); return (v - (lo + hi) / 2) / (hi - lo)
    a, b = frame(new[:, :3].reshape(-1, 3)), frame(spots)
    tri = new.reshape(-1, 3, 17); mid = a.reshape(-1, 3, 3).mean(1)
    for s in range(0, len(mid), 500):
        near = ((mid[s:s + 500, None] - b[None]) ** 2).sum(-1).argmin(1)
        tri[s:s + 500, :, 6:8] = uvs[near][:, None]
    tri[:, :, 1] -= 0.95 * smooth((tri[:, :, 2] - 43.8) / 1.0)               # his face is further forward than the study's
    return np.concatenate([old[~mine].reshape(-1, 17), tri.reshape(-1, 17)])

VERSIONS = [("1  narrower", slim), ("2  tapered chin", lambda r: slim(finer(r), 0.88, 0.80)), ("3  angular jaw", angular),
            ("4  study's outline", shaped), ("5  study's head", transplant)]

# ---------- the face, painted where the features are ----------
EYE_Z, EYE_X = 47.14, 0.82                  # the sockets of this mesh
def opening(x, z, grow=1.0): return grow - ((np.abs(x) / 1.72) ** 4 + (np.abs(z - 47.15) / 1.18) ** 4) ** 0.25
def eye(x, z): return 1 - np.sqrt(((np.abs(x) - EYE_X) / 0.36) ** 2 + ((z - EYE_Z) / 0.17) ** 2)
def brow(x, z):                             # a short bar over each eye, a little higher at the outer end
    u = (np.abs(x) - EYE_X - 0.03) / 0.56
    return 1 - (u ** 4 + ((z - (EYE_Z + 0.50 + 0.10 * u)) / 0.14) ** 4) ** 0.25

def swatch(rows, material):
    """a place in the texture that is solidly this material."""
    tex = np.array(Image.open(LAB / "mod" / "um_player3d" / "files" / "data" / "matid.png").convert("RGB")); h, w, _ = tex.shape
    uv = rows.reshape(-1, 3, 17)[:, :, 6:8]; c = uv.mean(1)
    def at(u): return tex[np.clip(((1 - u[:, 1]) * h).astype(int), 0, h - 1), np.clip((u[:, 0] * w).astype(int), 0, w - 1), 0]
    solid = (at(c) == material) & np.all([at(uv[:, i] * 0.7 + c * 0.3) == material for i in range(3)], axis=0)
    return c[np.nonzero(solid)[0][0]]

def blend(a, b, t):
    """the corner a share t of the way from a to b; the bones of both ends, the four strongest."""
    m = a + (b - a) * t; w = {}
    for end, share_ in ((a, 1 - t), (b, t)):
        for bone, s in zip(end[8:12], end[12:16]): w[bone] = w.get(bone, 0) + s * share_
    top = sorted(w.items(), key=lambda kv: -kv[1])[:4]; top += [(0, 0)] * (4 - len(top))
    m[8:12] = [k for k, _ in top]; m[12:16] = np.array([v for _, v in top]) / sum(v for _, v in top); m[16] = a[16]
    return m

def clip(tri, field):
    """split every triangle the line field = 0 runs through, so a colour can end on it."""
    f = field(tri[:, :, 0], tri[:, :, 2]); inside = f >= 0; mixed = inside.any(1) & ~inside.all(1)
    out = []
    for t, v in zip(tri[mixed], f[mixed]):
        lone = int(np.argmax((v >= 0) != ((v >= 0).sum() == 2)))              # the corner on its own side
        i, j, k = lone, (lone + 1) % 3, (lone + 2) % 3
        def cross(a, b): return blend(t[a], t[b], v[a] / (v[a] - v[b])) if (v[a] >= 0) else blend(t[b], t[a], v[b] / (v[b] - v[a]))
        p, q = cross(i, j), cross(i, k)
        out += [np.stack([t[i], p, q]), np.stack([p, t[j], t[k]]), np.stack([p, t[k], q])]
    return np.concatenate([tri[~mixed], np.array(out).reshape(-1, 3, 17)])

def face(rows):
    skin, hood, dark = (swatch(rows, m) for m in (0, 1, 4))
    def mine(rows_):
        t = rows_.reshape(-1, 3, 17); c = t[:, :, :3].mean(1)
        return (c[:, 1] < -1.4) & (opening(c[:, 0], c[:, 2], 1.45) > 0) & ((((t[:, :, 8:12] == HEAD) * t[:, :, 12:16]).sum(2).mean(1)) > 0.6)
    for _ in range(2): rows = finer(rows, mine(rows))                         # nothing moves, so nothing can crack
    # everything above the neck's band is balaclava (ears too); only the face below is put back on it
    t = rows.reshape(-1, 3, 17)
    head = (((t[:, :, 8:12] == HEAD) * t[:, :, 12:16]).sum(2).mean(1) > 0.6) & (t[:, :, 2].mean(1) > 45.2)
    t[head, :, 6:8] = hood; rows = t.reshape(-1, 17)
    # the old paint's dark band round the neck: under the sharper jaw it read as a line drawn along the chin
    tex = np.array(Image.open(LAB / "mod" / "um_player3d" / "files" / "data" / "matid.png").convert("RGB")); h, w, _ = tex.shape
    t = rows.reshape(-1, 3, 17); z = t[:, :, 2].mean(1); uv = t[:, :, 6:8].mean(1)
    mat = tex[np.clip(((1 - uv[:, 1]) * h).astype(int), 0, h - 1), np.clip((uv[:, 0] * w).astype(int), 0, w - 1), 0]
    band = ((((t[:, :, 8:12] == HEAD) | (t[:, :, 8:12] == NECK)) * t[:, :, 12:16]).sum(2).mean(1) > 0.6) & (z > 42.5) & (z <= 45.6)
    t[band, :, 6:8] = hood; rows = t.reshape(-1, 17)
    print("neck band triangles painted out:", int(band.sum()))
    area = mine(rows); tri = rows.reshape(-1, 3, 17); rest, tri = tri[~area], tri[area]
    for field in (lambda x, z: opening(x, z, 1.30), lambda x, z: opening(x, z, 1.13), opening, eye, brow):
        tri = clip(tri, field)
    x, z = tri[:, :, 0].mean(1), tri[:, :, 2].mean(1)
    for where, uv in ((opening(x, z, 1.30) > 0, hood), (opening(x, z, 1.13) > 0, dark), (opening(x, z) > 0, skin), (eye(x, z) > 0, dark), (brow(x, z) > 0, dark)):
        tri[where, :, 6:8] = uv
    return np.concatenate([rest, tri]).reshape(-1, 17)

def chosen(path):
    """Tim picked version 3: put it, with its face, on a freshly exported model.bin (export_game.py calls this)."""
    face(angular(read(path))).astype(np.float32).tofile(path)

if __name__ == "__main__":
    OUT.mkdir(exist_ok=True); rows = read(FIT / "steve_backup" / "model.bin")
    for i, (name, make) in enumerate(VERSIONS, 1):
        out = make(rows.copy()); out.astype(np.float32).tofile(OUT / f"v{i}.bin")
        print(name, len(out) // 3, "triangles, finite", bool(np.isfinite(out).all()))
