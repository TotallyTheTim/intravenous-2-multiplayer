"""Fast re-scoring of one piece: the dressed outfit without it is built once; each try only builds the piece and appends it."""
import numpy as np
import harness as H, items2
L, P, S = H.L, H.P, H.S

class Piece:
    def __init__(self, lab, cid, item="hood_collar", fn=None, gear=10):
        self.lab, self.cid, self.fn, self.gear = lab, cid, fn or items2.hoodie, gear
        base = lab.char(cid)
        look = dict(base, items=[(i, c) for i, c in base["items"] if i != item])
        rows, mat = lab.studio.mesh(look, lab.options)
        self.surface = rows.reshape(-1, 3, 17).astype(float).copy(); self.surface[:, :, 16] = (mat.astype(int) % 100)[:, None]
        self.outfit = lab.outfit(cid, dict(drop=[item]))

    def with_piece(self, params):
        b = L.Body.__new__(L.Body); b.tri = self.surface.copy(); n = len(b.tri)
        self.fn(b, **params)
        new = b.tri[n:]; mat = new[:, 0, 16].astype(int) % 100; gear = np.full(len(new), self.gear)
        v = H.Q.finish(new, mat, gear, self.lab.colour[self.cid]["amp"], self.lab.axes).astype(float)
        idx = np.arange(len(v)).reshape(-1, 3); bones = v[:, 8:12].astype(int)
        add = dict(pos=v[:, :3], nrm=v[:, 3:6], bones=bones, w=v[:, 12:16], idx=idx, mat=mat.astype(float),
                   part=bones[np.arange(len(v)), v[:, 12:16].argmax(1)][idx[:, 0]].astype(float), relief=(v[:, 7] - 0.5)[idx].mean(1))
        o = dict(lut=self.outfit["lut"])
        for tag in ("full", "bare"):
            a = self.outfit[tag]; m = len(a["pos"])
            o[tag] = {k: np.concatenate([a[k], add[k] + m if k == "idx" else add[k]]) for k in a}
        return o

def views(lab, cid, o, look, keys):
    """per key: (our rgb, our alpha, sprite rgb, sprite on, ignore, material)."""
    out = {}
    up = dict(look, down=look["cuts"])
    sprites = dict(lab.sprite_top(cid))
    for k in keys:
        mats, mid = lab.pose[k]
        if isinstance(k, tuple):
            d = P.render(o["full"], mats, mid, 4); rgb, a = P.picture(o["full"], up, d); sp = sprites[k]
            sh = lab.shift[cid, k]; sp = np.roll(sp, sh, (0, 1))
            out[k] = (rgb, a, sp[..., :3].astype(float), sp[..., 3] > 200, np.zeros(a.shape, bool), d["m"])
        else:
            ref = lab.data["refs"][cid][k]
            d = P.render(o["bare" if ref["knocked"] else "full"], mats, mid, 4); rgb, a = P.picture(o["full"], look, d)
            out[k] = (rgb, a, ref["rgb"], ref["on"], ref["ignore"], d["m"])
    return out

def score_view(v):
    rgb, a, srgb, on, ig, _ = v; keep = ~ig; both = on & a & keep; used = (on | a) & keep
    off = np.sqrt(((rgb - srgb) ** 2) @ S.LUMA)
    return (100 * float(np.where(both, np.clip(1 - off / 90, 0, 1), 0).sum() / used.sum()),
            100 * float(np.clip(1 - off[both] / 70, 0, 1).mean()), 100 * float(both.sum() / used.sum()))

def grow(m, n=1):
    for _ in range(n):
        m = m | np.roll(m, 1, 0) | np.roll(m, -1, 0) | np.roll(m, 1, 1) | np.roll(m, -1, 1)
    return m

def near_colour(rgb, on, cols, tol=9):
    return on & (np.sqrt((((rgb[..., None, :] - cols) ** 2) @ S.LUMA)).min(-1) < tol)

def arc(v, cols, region):
    """how well the light pixels of the piece sit where the sprite has them (1 px of slack), 0..1; None if the sprite has none."""
    rgb, a, srgb, on, ig, _ = v
    want = near_colour(srgb, on, cols) & region & ~ig; got = near_colour(rgb, a, cols) & region & ~ig
    if want.sum() < 4: return None
    p = (got & grow(want)).sum() / max(got.sum(), 1); r = (want & grow(got)).sum() / want.sum()
    exact = (got & want).sum() / max((got | want).sum(), 1)
    return float(0.6 * 2 * p * r / max(p + r, 1e-9) + 0.4 * exact)

def region_colour(v, region):
    rgb, a, srgb, on, ig, _ = v; use = region & (on | a) & ~ig
    off = np.sqrt(((rgb - srgb) ** 2) @ S.LUMA)
    return 100 * float(np.where(on & a & use, np.clip(1 - off / 60, 0, 1), 0).sum() / max(use.sum(), 1))
