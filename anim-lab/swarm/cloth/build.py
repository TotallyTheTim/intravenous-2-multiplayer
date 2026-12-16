"""The installed outfits with their gear made separable: files/data/outfits/<id>.bin/.idx, same look, same colours.

Body triangles come first, then what lies under the gear (dressed without it), then the gear, grouped. A gear corner says
which gear it is in its first texture coordinate: u + 2 * gear (the renderer can then hide it; see cloth.lua).
    python -B swarm/cloth/build.py          writes swarm/cloth/data/outfits/  (copy over the mod's data/outfits/*.bin,*.idx)"""
import json, pathlib, sys
import numpy as np
sys.dont_write_bytecode = True
HERE = pathlib.Path(__file__).resolve().parent; LAB = HERE.parent.parent
sys.path[:0] = [str(LAB / "swarm" / "colour"), str(LAB / "fit"), str(LAB)]
import wardrobe_fit as F, wardrobe_lib as L, wardrobe_chars as W
import colour_fit as CF, detail as T, body as B

# the same numbers as GEAR in cloth.lua
GEAR = {"plate_carrier": 1, "cap_brim": 2, "beanie": 3, "hair_ginger": 3, "chef_hat": 4, "headphones": 5, "apron": 6, "tie": 7, "sunglasses": 8}
NSLOT = len(L.SLOT)
_now = [0]

def tagging():
    """while a gear item is put on, what it colours or adds carries the gear's number in the material column (mat + 100 * gear)."""
    shell, add = L.Body.shell, L.Body.add
    L.Body.shell = lambda self, mat, *a, **k: shell(self, mat + 100 * _now[0], *a, **k)
    L.Body.add = lambda self, tris, mats: add(self, tris, np.asarray(mats) % 100 + 100 * _now[0])
    for name, (layer, fn) in list(L.ITEMS.items()):
        def run(b, _fn=fn, _g=GEAR.get(name, 0), **options):
            _now[0] = _g
            try: _fn(b, **options)
            finally: _now[0] = 0
        L.ITEMS[name] = (layer, run)

def key(tris): return [t.tobytes() for t in np.round(tris[:, :, :3], 3) + 0.0]

def split(studio, look, options):
    """(rows (n, 3, 17), material per triangle, gear per triangle): body, under-gear, gear."""
    rows, mat = studio.mesh(look, options)
    full = rows.reshape(-1, 3, 17).astype(float); mat = mat.astype(int)
    gear = mat // 100; mat = mat % 100
    bare = dict(look, items=[(i, c) for i, c in look["items"] if i not in GEAR])
    urows, umat = studio.mesh(bare, options)
    under = urows.reshape(-1, 3, 17).astype(float); umat = umat.astype(int) % 100
    have = set(key(full[gear == 0]))
    new = np.array([k not in have for k in key(under)], bool)
    # only what the gear really covers: near a gear triangle
    centres = full[gear > 0][:, :, :3].mean(1) if (gear > 0).any() else np.zeros((0, 3))
    for i in np.nonzero(new)[0]:
        new[i] = len(centres) > 0 and np.min(((centres - under[i, :, :3].mean(0)) ** 2).sum(1)) < 3.2 ** 2
    order = np.argsort(gear, kind="stable")
    body, pieces = order[gear[order] == 0], order[gear[order] > 0]
    tri = np.concatenate([full[body], under[new], full[pieces]])
    m = np.concatenate([mat[body], umat[new], mat[pieces]])
    g = np.concatenate([gear[body], np.zeros(int(new.sum()), int), gear[pieces]])
    return tri, m, g

def finish(tri, mat, gear, amp, axes):
    """the columns the mod reads, as swarm/colour/colour_fit.py writes them."""
    rows = tri.copy()
    corners = rows.reshape(-1, 17)[:, :3].astype(float); slot = np.repeat(mat, 3)
    base = np.zeros(len(corners))
    for name, fn in T.BY_SLOT.items():
        pick = slot == L.SLOT.index(name)
        if pick.any(): base[pick] = fn(corners[pick], axes)
    detail = np.clip(base * np.array(amp)[slot], -0.5, 0.5)
    bones, w = rows[:, :, 8:12], rows[:, :, 12:16]
    rows[:, :, 16] = bones[np.arange(len(rows)), 0, w[:, 0].argmax(-1)][:, None]
    rows[:, :, 6] = (mat[:, None] + 0.5) / NSLOT + 2 * gear[:, None]
    rows[:, :, 7] = detail.reshape(-1, 3) + 0.5
    assert np.isfinite(rows).all() and bones.max() < 19
    return rows.reshape(-1, 17).astype(np.float32)

def main():
    tagging()
    options = json.loads((F.OUT / "results.json").read_text())["options"]
    colour = json.loads((LAB / "swarm" / "colour" / "results.json").read_text())
    studio = F.Studio(); axes = CF.axes()
    data = HERE / "data" / "outfits"; data.mkdir(parents=True, exist_ok=True)
    installed = LAB / "mod" / "um_player3d" / "files" / "data" / "outfits"
    for cid in W.GOONS + W.CIVILIANS:
        look = studio.character(cid)
        tri, mat, gear = split(studio, look, options)
        rows = finish(tri, mat, gear, colour[cid]["amp"], axes)
        uniq, idx = np.unique(rows, axis=0, return_inverse=True)
        uniq.tofile(data / f"{cid}.bin"); idx.ravel().astype(np.uint32).tofile(data / f"{cid}.idx")
        # nothing of the installed look is lost: every installed triangle is in the new mesh, same colour and pattern
        old = np.fromfile(installed / f"{cid}.bin", np.float32).reshape(-1, 17)[np.fromfile(installed / f"{cid}.idx", np.uint32)]
        plain = rows.copy(); plain[:, 6] %= 2
        def sig(r): return {x.tobytes() for x in np.round(r[:, [0, 1, 2, 6, 7]], 2).reshape(-1, 15) + 0.0}
        missing = len(sig(old) - sig(plain))
        kinds = {int(g): int((gear == g).sum()) for g in np.unique(gear) if g}
        print(f"{cid:8s} {len(tri)} triangles (installed {len(old) // 3}), gear {kinds}, installed triangles missing: {missing}")

if __name__ == "__main__":
    main()
