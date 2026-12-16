"""Builds every held gun mesh from guns_spec.py, painted from the game's own art (ref/, run extract_ref.py first).
python gen.py  ->  out/held/<name>.bin, out/held/held.lua, out/held/p_<name>.bin
Mesh format and frame are those of make_guns.py: 17 floats a corner; x = -r*1.1, y = -(f - 10.4), z."""
import math, pathlib, shutil
import numpy as np
from lib import *
from contact import NAMES, world, held
from guns_spec import GUNS

OUT = HERE / "out" / "held"
OUTLINE = (16, 0, 24)
PART = 40.0                      # one part id for a whole gun: no crease lines inside it
SKIN_AND_HEAD = {(97,44,68),(155,71,79),(180,118,89),(196,158,115),(30,25,33),(0,0,0),(44,66,103),(30,50,60),(38,113,109),(89,171,144)}
def lum(c): return 0.299 * c[0] + 0.587 * c[1] + 0.114 * c[2]

# side faces: five tones per family, darkest first, all taken from the game's gun sprites
FAMILY = {
    "steel":      [(16,0,24),(40,44,60),(70,84,86),(70,84,86),(136,163,188)],
    "dark_steel": [(16,0,24),(16,0,24),(40,44,60),(70,84,86),(70,84,86)],
    "black":      [(16,0,24),(16,0,24),(40,44,60),(40,44,60),(70,84,86)],
    "pale":       [(40,44,60),(70,84,86),(136,163,188),(181,231,203),(181,231,203)],
    "grey":       [(16,0,24),(30,32,40),(30,32,40),(61,63,75),(61,63,75)],
    "wood":       [(73,25,25),(84,37,34),(115,58,30),(167,107,46),(179,166,113)],
    "akmag":      [(16,0,24),(73,25,25),(101,42,54),(139,88,84),(136,110,106)],
    "red":        [(101,42,54),(101,42,54),(141,64,58),(197,136,86),(226,231,181)],
    "red_dark":   [(16,0,24),(73,25,25),(101,42,54),(141,64,58),(197,136,86)],
    "orange":     [(115,58,30),(141,64,58),(197,136,86),(197,136,86),(226,231,181)],
    "yellow":     [(115,58,30),(115,58,30),(211,151,65),(248,246,68),(248,246,68)],
    "blue":       [(40,32,105),(40,32,105),(81,98,206),(143,181,237),(143,181,237)],
    "olive":      [(58,40,19),(85,61,33),(114,84,48),(134,103,66),(134,103,66)],
}
# painted (top) colour -> the tone a steep face of it takes
DARK = sorted({c for r in FAMILY.values() for c in r})
def darker(c):
    t = np.array(c) * 0.6
    return min(DARK, key=lambda d: float(np.sum((np.array(d) - t) ** 2)))

# the colours tops are painted with: those of the guns (and tips) in the game's held sprites
PALETTE = [(16,0,24),(30,32,40),(40,44,60),(61,63,75),(70,84,86),(103,101,109),(107,135,161),(136,163,188),(147,190,206),(175,233,223),(181,231,203),(255,255,255),
           (73,25,25),(84,37,34),(101,42,54),(115,58,30),(141,64,58),(167,107,46),(134,103,66),(85,61,33),(139,88,84),(136,110,106),(189,164,153),(197,136,86),(179,166,113),
           (226,231,181),(211,151,65),(248,246,68),(81,98,206),(40,32,105),(143,181,237),
           (20,28,34),(38,44,41),(103,108,68),(115,134,34),(163,179,47),(167,168,126),(35,28,48),(57,47,74),(229,28,82),(149,17,52),(84,55,169),(220,207,255)]
class Materials:
    def __init__(self): self.ramps = []
    def get(self, ramp):
        ramp = tuple(tuple(int(v) for v in c) for c in ramp)
        if ramp not in self.ramps: self.ramps.append(ramp)
        return self.ramps.index(ramp)
    def paint(self, c):
        c = min(PALETTE, key=lambda d: sum((int(a) - b) ** 2 for a, b in zip(c, d)))      # keeps the material count small
        return self.get([darker(c), c, c, c, c])

# ------------------------------------------------------------------ the game's paint
INK = dict(k=(16,0,24), a=(40,44,60), c=(70,84,86), b=(136,163,188), d=(181,231,203), w=(134,103,66), n=(85,61,33))
def hand_grid(rows):
    center = max(len(r) for r in rows) / 2
    out = [{x: INK[ch] for x, ch in enumerate(r.center(int(center * 2))) if ch in INK} for r in rows]
    return dict(rows=out, center=center, half=[max(center - min(r), max(r) + 1 - center) for r in out])

def grid_of(name, spec):
    """the held sprite's gun pixels: rows of {column: colour}, the axis column and each row's half width."""
    if spec is None: return None
    c0, c1, n = spec; im = held(name); px = im.load(); rows = []
    for y in range(n):
        row = {}
        for x in range(c0, c1 + 1):
            c = px[x, y]
            if c[3] > 128 and tuple(c[:3]) not in SKIN_AND_HEAD: row[x] = tuple(c[:3])
        rows.append(row)
    mids = [(min(r) + max(r) + 1) / 2 for r in rows[:6] if r]
    center = float(np.median(mids))
    half = [max(center - min(r), max(r) + 1 - center) if r else 0 for r in rows]
    return dict(rows=rows, center=center, half=half)

# ------------------------------------------------------------------ solids, in gun space (r, f, z)
def oriented(tris):
    mid = np.mean([p for t in tris for p in t], axis=0); out = []
    for a, b, c in tris:
        n = np.cross(b - a, c - a); L = np.linalg.norm(n)
        if L < 1e-9: continue
        n /= L
        if n @ ((a + b + c) / 3 - mid) < 0: n = -n
        out.append((a, b, c, n))
    return out
def extrude(ring0, ring1):
    n = len(ring0); out = []
    for i in range(n):
        j = (i + 1) % n; out += [(ring0[i], ring1[i], ring1[j]), (ring0[i], ring1[j], ring0[j])]
    for i in range(1, n - 1): out += [(ring0[0], ring0[i], ring0[i + 1]), (ring1[0], ring1[i + 1], ring1[i])]
    return oriented(out)
def area(p): return sum(a[0] * b[1] - b[0] * a[1] for a, b in zip(p, p[1:] + p[:1])) / 2
def ears(p):
    p = list(p); idx = list(range(len(p))); ccw = area(p) > 0; out = []
    def turn(a, b, c): v = (b[0]-a[0])*(c[1]-a[1]) - (b[1]-a[1])*(c[0]-a[0]); return v if ccw else -v
    guard = 0
    while len(idx) > 3 and guard < 200:
        guard += 1
        for k in range(len(idx)):
            i, j, l = idx[k - 1], idx[k], idx[(k + 1) % len(idx)]
            if turn(p[i], p[j], p[l]) <= 1e-9: continue
            if any(m not in (i, j, l) and turn(p[i], p[j], p[m]) >= 0 and turn(p[j], p[l], p[m]) >= 0 and turn(p[l], p[i], p[m]) >= 0 for m in idx): continue
            out.append((i, j, l)); idx.pop(k); break
    out.append(tuple(idx[:3])); return out
def plate(pts, half, r=0.0):
    """pts: side outline [(f, z)]."""
    n = len(pts); ccw = area(pts) > 0; out = []
    V = lambda s, i: np.array((r + s * half, pts[i][0], pts[i][1]), float)
    for i in range(n):
        j = (i + 1) % n; df, dz = pts[j][0] - pts[i][0], pts[j][1] - pts[i][1]
        nf, nz = (dz, -df) if ccw else (-dz, df); L = math.hypot(nf, nz)
        if L < 1e-9: continue
        nn = np.array((0, nf / L, nz / L))
        out += [(V(-1, i), V(1, i), V(1, j), nn), (V(-1, i), V(1, j), V(-1, j), nn)]
    for i, j, k in ears(pts):
        for s in (-1, 1): out.append((V(s, i), V(s, j), V(s, k), np.array((s, 0.0, 0.0))))
    return out
def box(f0, f1, half, z0, z1, r=0.0, ch=0.45):
    c = min(ch, half * 0.6, (z1 - z0) * 0.35)
    sec = [(r-half+c, z0), (r+half-c, z0), (r+half, z0+c), (r+half, z1-c), (r+half-c, z1), (r-half+c, z1), (r-half, z1-c), (r-half, z0+c)]
    return extrude([np.array((x, f0, z), float) for x, z in sec], [np.array((x, f1, z), float) for x, z in sec])
def tube(f0, f1, rx, rz, z, r=0.0, n=8):
    sec = [(r + rx / math.cos(math.pi / n) * math.cos(2*math.pi*(i + .5)/n), z + rz * math.sin(2*math.pi*(i + .5)/n)) for i in range(n)]
    return extrude([np.array((x, f0, zz), float) for x, zz in sec], [np.array((x, f1, zz), float) for x, zz in sec])
def bolt(f, z, r0, r1, rad=0.55):
    sec = [(f + rad*math.cos(a), z + rad*math.sin(a)) for a in (i * math.pi / 3 for i in range(6))]
    return extrude([np.array((r0, a, b), float) for a, b in sec], [np.array((r1, a, b), float) for a, b in sec])

def solids(g):
    """[(family, clamp, [(a, b, c, normal)])] of a gun."""
    s = (g["fmax"] - 9.6) / g["grip"]
    F = lambda u: g["fmax"] - u * s
    Z = lambda v: g["tipz"] + (g["axis"] - v) * s
    out = []
    for p in g["parts"] + g["ahead"]:
        if p["kind"] == "bolt":
            out.append((p["mat"], False, bolt(p["f"], p["z"], *p["r"]))); continue
        half = p["w"] / 2 / 1.1; r = p.get("r", 0.0)
        if p.get("gunf"):
            f0, f1 = p["u"]; out.append((p["mat"], True, tube(f1, f0, half, half, g["tipz"], r))); continue
        if p["kind"] == "pl":
            out.append((p["mat"], True, plate([(F(u), Z(v)) for u, v in p["pts"]], half, r))); continue
        f0, f1 = F(p["u"][1]), F(p["u"][0]); z0, z1 = Z(p["v"][1]), Z(p["v"][0])
        if p["kind"] == "cy": out.append((p["mat"], True, tube(f0, f1, half, max((z1 - z0) / 2, 0.55), (z0 + z1) / 2, r)))
        else: out.append((p["mat"], True, box(f0, f1, half, z0, z1, r)))
    return out

# ------------------------------------------------------------------ cutting faces along the sprite's pixels
def clip(poly, axis, at, keep_less):
    out = []
    for i, a in enumerate(poly):
        b = poly[(i + 1) % len(poly)]
        ia = a[axis] <= at + 1e-7 if keep_less else a[axis] >= at - 1e-7
        ib = b[axis] <= at + 1e-7 if keep_less else b[axis] >= at - 1e-7
        if ia: out.append(a)
        if ia != ib and abs(b[axis] - a[axis]) > 1e-9: out.append(a + (b - a) * ((at - a[axis]) / (b[axis] - a[axis])))
    return out
def split(polys, axis, at):
    out = []
    for p in polys:
        lo = min(v[axis] for v in p); hi = max(v[axis] for v in p)
        if lo < at - 1e-6 < hi - 2e-6: out += [q for q in (clip(p, axis, at, True), clip(p, axis, at, False)) if len(q) >= 3]
        else: out.append(p)
    return out

def build(name, mats):
    g = GUNS[name]
    grid = hand_grid(g["paint"]) if g.get("paint") else grid_of(g["donor"] or name, GUNS[g["donor"]]["held"] if g["donor"] else g["held"])
    parts = solids(g)
    fmin = min(v[1] for _, _, t in parts for tri in t for v in tri[:3]); fmax = max(v[1] for _, _, t in parts for tri in t for v in tri[:3])

    def paint(f, rpx, half, fam):
        k = int(math.floor(fmax - f))
        if grid and 0 <= k < len(grid["rows"]) and grid["rows"][k]:
            row = grid["rows"][k]; x = int(math.floor(rpx + grid["center"]))
            return row[min(row, key=lambda c: abs(c - x))]
        ramp = FAMILY[fam]                         # hidden in the game's view: the part's own colour
        if half > 1.0 and abs(rpx) > half - 1.0: return ramp[1]                 # dark sides and a light stripe, as the sprites
        return ramp[4] if half >= 1.4 and -1.0 < rpx <= 0.0 else ramp[3]
    def limit(f):
        """the game's half width of the row at f (both rows on a boundary), in gun units; None where the sprite hides the gun."""
        if not grid or g["donor"]: return None
        hs = [grid["half"][k] for k in {int(math.floor(fmax - f - 1e-4)), int(math.floor(fmax - f + 1e-4))} if 0 <= k < len(grid["half"]) and grid["half"][k]]
        return max(hs) / 1.1 if hs else None

    faces = []
    for fam, clamp, tris in parts:
        half_px = max(abs(v[0]) for t in tris for v in t[:3]) * 1.1
        for a, b, c, n in tris:
            polys = [[a, b, c]]
            painted = n[2] > 0.35 and (a[2] + b[2] + c[2]) / 3 > g["tipz"] - 2.6
            lo, hi = min(a[1], b[1], c[1]), max(a[1], b[1], c[1])
            off = grid["center"] % 1 if grid else 0.0
            cols = [(k + 0.5 - off) / 1.1 for k in range(-6, 6)]                 # the middles of the pixel columns
            def look(k):                                                        # what a row of pixels shows
                f = fmax - k - 0.5
                return tuple(paint(f, x * 1.1, half_px, fam) for x in cols) if painted else (), limit(f) if clamp else None
            for k in range(int(math.floor(fmax - hi)), int(math.ceil(fmax - lo)) + 1):
                if look(k - 1) != look(k): polys = split(polys, 1, fmax - k)
            if painted:
                done = []
                for p in polys:                                                 # columns, per run of rows
                    f = sum(v[1] for v in p) / len(p); rows = range(int(math.floor(fmax - max(v[1] for v in p) + 1e-4)), int(math.floor(fmax - min(v[1] for v in p) - 1e-4)) + 1)
                    cut = [p]
                    for k in range(-5, 6):
                        x = (k - off) / 1.1
                        if any(paint(fmax - j - 0.5, x * 1.1 - 0.5, half_px, fam) != paint(fmax - j - 0.5, x * 1.1 + 0.5, half_px, fam) for j in rows):
                            cut = split(cut, 0, x)
                    done += cut
                polys = done
            for p in polys:
                m = sum(p) / len(p)
                if painted: mat = mats.paint(paint(m[1], m[0] * 1.1, half_px, fam))
                else: mat = mats.get(FAMILY[fam])
                if clamp:
                    q = []
                    for v in p:
                        L = limit(v[1]); v = v.copy()
                        if L is not None: v[0] = max(-L, min(L, v[0]))
                        q.append(v)
                    p = q
                for i in range(1, len(p) - 1): faces.append((mat, p[0], p[i], p[i + 1], n))
    return faces

def mesh(faces, count, bone=21, origin=10.4):
    data = []
    for mat, a, b, c, n in faces:
        if np.linalg.norm(np.cross(b - a, c - a)) < 1e-5: continue
        nn = np.array((-n[0] / 1.1, -n[1], n[2])); nn /= np.linalg.norm(nn)
        u = (mat + 0.5) / count
        for p in (a, b, c): data.append([-p[0] * 1.1, -(p[1] - origin), p[2], *nn, u, 0.5, bone, 0, 0, 0, 1, 0, 0, 0, PART])
    return np.array(data, "<f4")

def main():
    import props
    OUT.mkdir(parents=True, exist_ok=True)
    mats = Materials()
    built = {n: build(n, mats) for n in NAMES}
    small = {n: fn(mats) for n, fn in props.PROPS.items()}
    n = len(mats.ramps)
    for name, faces in built.items(): (OUT / f"{name}.bin").write_bytes(mesh(faces, n).tobytes())
    for name, faces in small.items(): (OUT / f"p_{name}.bin").write_bytes(mesh(faces, n, 22, 0.0).tobytes())
    names = ",".join('"m%02d"' % i for i in range(n))
    ramps = ",".join("{" + ",".join("{%d,%d,%d}" % c for c in r) + "}" for r in mats.ramps)
    guns = ",".join('"%s"' % k for k in NAMES); pr = ",".join('"%s"' % k for k in small)
    (OUT / "held.lua").write_text("return {names = {%s}, ramps = {%s}, guns = {%s}, props = {%s}}\n" % (names, ramps, guns, pr))
    tris = [len(f) for f in built.values()]
    print("guns", len(built), "props", len(small), "materials", n, "triangles", min(tris), "-", max(tris))

if __name__ == "__main__": main()
