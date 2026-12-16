"""The outfits with hinged cloth made separable too (open shirt fronts, suit jacket fronts, hoods), on the new body.
    python -B swarm/cloth/flaps.py [outfit ...]     writes swarm/cloth/data/outfits/"""
import sys, pathlib
import numpy as np
sys.dont_write_bytecode = True
HERE = pathlib.Path(__file__).resolve().parent; LAB = HERE.parent.parent
sys.path[:0] = [str(HERE), str(LAB / "swarm" / "newbody"), str(LAB / "swarm" / "muscle")]
import build as Q

FLAPS = {"shirt_open": 9, "hood_collar": 10, "suit_jacket": 11}
Q.GEAR.update(FLAPS)
# the same numbers as GEAR[9], GEAR[11] and weight() in cloth.lua
FRONT = {9: (4.9, 41.6), 11: (4.9, 37.5)}
def ramp(v): return np.clip(v, 0, 1)
def weight(g, p):
    wide, top = FRONT[g]
    return ramp((wide - np.abs(p[..., 0])) / 2.0) * ramp((0.2 - p[..., 1]) / 1.6) * ramp((top - p[..., 2]) / 5.0)

_split = Q.split
def split_under(studio, look, options):
    tri, mat, gear = _split(studio, look, options)
    pieces = np.nonzero(gear > 0)[0]
    start = pieces[0] if len(pieces) else len(gear)
    # split() puts body, then under, then pieces: under = the body triangles that are not in the dressed mesh
    rows, _ = studio.mesh(look, options)
    have = set(Q.key(rows.reshape(-1, 3, 17).astype(float)))
    under = np.array([i < start and k not in have for i, k in enumerate(Q.key(tri))], bool)
    gear = gear.copy(); mat = mat.copy()
    for g in FRONT:
        pick = gear == g
        if pick.any():
            moves = weight(g, tri[pick][:, :, :3]).max(1) > 0.02
            gear[np.nonzero(pick)[0][~moves]] = 0
    left = tri[gear > 0][:, :, :3].mean(1)
    keep = np.ones(len(tri), bool)
    for i in np.nonzero(under)[0]:
        keep[i] = len(left) > 0 and np.min(((left - tri[i, :, :3].mean(0)) ** 2).sum(1)) < 3.2 ** 2
    if any(i == "suit_jacket" for i, _ in look["items"]):      # under a jacket there is a shirt, not skin
        c = tri[:, :, :3].mean(1)
        mat[under & (mat == Q.L.SKIN) & (c[:, 2] > 29) & (c[:, 2] < 42)] = Q.L.SHIRT
    return tri[keep], mat[keep], gear[keep]

Q.split = split_under

def outfit(cid, amp=None, garments=(), build=None):
    """(corners, indices, pieces) of one outfit as the .bin/.idx hold them; no garments = exactly what this file writes.
    garments: studio specs; the item each `replaces` is left off and build(spec, body corners, wearer=cid) is appended."""
    import build_outfits as O
    pieces = []
    def add(body):
        for spec in garments:
            # the surface a garment is wrapped on is the editor preview's: the stock outfit without that item's gear
            stock = O.one(cid, amp)[1].reshape(-1, 3, 17)
            p = build(spec, stock[np.floor((stock[:, 0, 6] + 0.5) * 0.5) != Q.GEAR.get(spec.get("replaces"), -1)], wearer=cid)
            r = p.rows
            if r.ndim != 2 or r.shape[1] != 17 or len(r) % 3 or not np.isfinite(r).all() or not 0 <= r[:, 8:12].min() <= r[:, 8:12].max() < 19:
                raise ValueError(f"{spec['name']} on {cid}: piece rows are not (3k, 17) finite corners on bones 0..18")
            if (np.floor((r[:, 6] + 0.5) * 0.5) != p.gear).any(): raise ValueError(f"{spec['name']}: rows do not carry gear {p.gear}")
            pieces.append(p)
        return np.concatenate([body] + [p.rows for p in pieces]).astype(np.float32)
    drop = {s["replaces"] for s in garments if s.get("replaces")}
    _, rows = O.one(cid, amp, drop, add if garments else None)
    uniq, idx = np.unique(rows, axis=0, return_inverse=True)
    return uniq, idx.ravel().astype(np.uint32), pieces

if __name__ == "__main__":
    import build_outfits as O
    O.OUT = HERE / "data" / "outfits"; O.OUT.mkdir(parents=True, exist_ok=True)
    O.main()
