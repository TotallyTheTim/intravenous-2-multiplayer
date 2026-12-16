"""Write the fitted outfits into the mod: files/data/outfits/<id>.bin and .idx (mesh on the player's 19 bones), matid.png (one
swatch per surface slot) and outfits.lua (colours and shade limits per surface, standing and lying, per character).
Nothing is fitted again: shapes and colours are read from out/wardrobe/fit/results.json.
python fit/wardrobe_install.py"""
import json, pathlib, sys
import numpy as np
from PIL import Image
sys.dont_write_bytecode = True
sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent))
import wardrobe_fit as F, wardrobe_lib as L, wardrobe_chars as W

DATA = F.LAB / "mod" / "um_player3d" / "files" / "data" / "outfits"
CELL = 16

def main():
    results = json.loads((F.OUT / "results.json").read_text())
    studio = F.Studio()
    DATA.mkdir(parents=True, exist_ok=True)
    n = len(L.SLOT)
    swatch = np.zeros((CELL, CELL * n, 3), np.uint8); swatch[..., 0] = np.repeat(np.arange(n), CELL)[None]; swatch[..., 1] = 128
    Image.fromarray(swatch, "RGB").save(DATA / "matid.png")
    def lua(v):
        if isinstance(v, list): return "{" + ",".join(lua(x) for x in v) + "}"
        return repr(round(float(v), 5))
    entries = []
    for cid, r in results["characters"].items():
        rows, mat = studio.mesh(W.look(cid), results["options"])
        assert len(mat) == r["triangles"], f"{cid}: {len(mat)} triangles, the fit had {r['triangles']}"
        rows = rows.reshape(-1, 3, 17).astype(float).copy(); mat = mat.astype(int)
        bones, w = rows[:, :, 8:12], rows[:, :, 12:16]
        rows[:, :, 16] = bones[np.arange(len(rows)), 0, w[:, 0].argmax(-1)][:, None]      # the piece a corner creases against, as fitted
        rows[:, :, 6] = (mat[:, None] + 0.5) / n; rows[:, :, 7] = 0.5
        assert np.isfinite(rows).all() and bones.max() < 19
        # the same corner once, and a list of which corners make each triangle: the card then skins it once
        uniq, idx = np.unique(rows.reshape(-1, 17).astype(np.float32), axis=0, return_inverse=True)
        uniq.tofile(DATA / f"{cid}.bin"); idx.ravel().astype(np.uint32).tofile(DATA / f"{cid}.idx")
        assert (uniq[idx.ravel()] == rows.reshape(-1, 17).astype(np.float32)).all()
        entries.append(f"\t\t{cid} = {{ramps = {lua(np.floor(np.array(r['ramps'])).tolist())},\n\t\t\tcuts = {lua(r['cuts_standing'])},\n\t\t\tcutsDown = {lua(r['cuts'])}}},\n")
        print(f"{cid:8s} {len(mat)} triangles, {len(uniq)} corners")
    names = "{" + ",".join(json.dumps(s) for s in L.SLOT) + "}"
    (DATA / "outfits.lua").write_text(f"return {{\n\tnames = {names},\n\tlooks = {{\n" + "".join(entries) + "\t},\n}\n", encoding="utf-8")

if __name__ == "__main__":
    main()
