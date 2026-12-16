"""Steve's head a little narrower with a harder jaw line, after the anatomy study. Reads the untouched model.bin kept in
out/goon/fit/steve_backup/ and writes out/goon/fit/steve_head/model.bin (same colours and weights; the head's triangles split finer).
    python fit/steve_head.py"""
import pathlib, sys
import numpy as np
sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent))
import morph

LAB = pathlib.Path(__file__).resolve().parent.parent; FIT = LAB / "out" / "goon" / "fit"
NECK, HEAD = 3, 4
NARROW = 0.87                  # the whole head's width
CHIN = 0.89                    # and on top of that, at the chin (fading out at the cheekbones)
CHEEK_Z = 47.0
JAW = ((-3.7, 44.55), (0.3, 46.0))          # the jaw line seen from the side: chin point -> corner under the ear (y, z)

def smooth(x): x = np.clip(x, 0, 1); return x * x * (3 - 2 * x)

def finer(rows, mine=None):
    """head triangles split in four, so that an edge has somewhere to be. Midpoints take the average of everything."""
    tri = rows.reshape(-1, 3, 17)
    if mine is None: mine = ((tri[:, :, 8:12] == HEAD) * tri[:, :, 12:16]).sum((1, 2)) > 0.6
    def mid(a, b):
        m = (a + b) / 2
        for i in range(len(m)):                                 # weights: the four strongest of both ends together
            w = {}
            for end in (a[i], b[i]):
                for bone, share in zip(end[8:12], end[12:16]): w[bone] = w.get(bone, 0) + share / 2
            top = sorted(w.items(), key=lambda kv: -kv[1])[:4]; top += [(0, 0)] * (4 - len(top))
            m[i, 8:12] = [k for k, _ in top]; m[i, 12:16] = np.array([v for _, v in top]) / sum(v for _, v in top); m[i, 16] = a[i, 16]
        return m
    a, b, c = (tri[mine, i] for i in range(3)); ab, bc, ca = mid(a, b), mid(b, c), mid(c, a)
    split = np.concatenate([np.stack(q, 1) for q in ((a, ab, ca), (ab, b, bc), (ca, bc, c), (ab, bc, ca))])
    return np.concatenate([tri[~mine], split]).reshape(-1, 17)

def main():
    rows = np.fromfile(FIT / "steve_backup" / "model.bin", np.float32).reshape(-1, 17).astype(float)
    rows = finer(rows)
    key, which = np.unique(rows[:, :3], axis=0, return_inverse=True)
    first = np.zeros(len(key), int); first[which] = np.arange(len(rows))
    head = np.zeros(len(key)); neck = np.zeros(len(key))
    for k in range(4):
        b, w = rows[first, 8 + k].astype(int), rows[first, 12 + k]
        head += np.where(b == HEAD, w, 0); neck += np.where(b == NECK, w, 0)
    p = key.copy(); x, y, z = key.T
    # narrower, and tapering to the chin
    taper = 1 - (1 - CHIN) * smooth((CHEEK_Z - z) / (CHEEK_Z - 44.3))
    p[:, 0] = x * (1 - head * (1 - NARROW * taper))
    # the jaw: above the line stands proud, just under it is cut back toward the neck
    (y0, z0), (y1, z1) = JAW
    line = z0 + (z1 - z0) * np.clip((y - y0) / (y1 - y0), 0, 1)
    ahead = smooth((y1 + 0.6 - y) / 1.2) * np.clip(head + neck, 0, 1)            # only in front of the ear
    above = np.exp(-((z - line - 0.35) / 0.45) ** 2) * ahead * head
    under = smooth((line - z) / 0.5) * smooth((z - (line - 2.0)) / 1.5) * ahead
    p[:, 0] *= 1 + 0.07 * above
    p[:, 0] *= 1 - 0.17 * under
    p[:, 1] += 0.7 * under * smooth((-0.2 - y) / 1.5)                           # back from the front of the chin
    p = key + morph.smoothed(p - key, which.reshape(-1, 3), 6)               # no single point sticks out or dents
    out = rows.copy(); out[:, :3] = p[which]
    # normals: the model's own, turned by as much as the movement turns the surface; a real crease stays hard
    tri = which.reshape(-1, 3)
    around = [[] for _ in range(len(key))]
    for t, corners in enumerate(tri):
        for c in corners: around[c].append(t)
    def normals(points):
        v = points[tri]; face = np.cross(v[:, 1] - v[:, 0], v[:, 2] - v[:, 0]); unit = face / np.maximum(np.linalg.norm(face, axis=1, keepdims=True), 1e-9)
        n = np.zeros((len(tri), 3, 3))
        for t, corners in enumerate(tri):
            for i, c in enumerate(corners):
                near = np.array(around[c]); m = face[near[unit[near] @ unit[t] > HARD]].sum(0); n[t, i] = m / max(np.linalg.norm(m), 1e-9)
        return n
    HARD = np.cos(np.radians(55))
    turned = rows[:, 3:6] + (normals(p) - normals(key)).reshape(-1, 3)
    out[:, 3:6] = turned / np.maximum(np.linalg.norm(turned, axis=1, keepdims=True), 1e-9)
    changed = np.abs(p - key).sum(1) > 1e-4
    (FIT / "steve_head").mkdir(exist_ok=True); out.astype(np.float32).tofile(FIT / "steve_head" / "model.bin")
    print("moved", int(changed.sum()), "of", len(key), "points, furthest", round(float(np.linalg.norm(p - key, axis=1).max()), 2))

if __name__ == "__main__":
    main()
