"""Write the new Steve into the mod: files/data/steve.bin (mesh), steve_matid.png (one swatch per surface), steve.lua (colours
and shade limits per surface). The old model.bin and matid.png stay; without the steve files the mod draws those.
python fit/steve_install.py"""
import json, pathlib, sys
import numpy as np
from PIL import Image
sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent))
import score as S, steve_colour as C, steve_art as A
import body as B

DATA = pathlib.Path(__file__).resolve().parents[1] / "mod" / "um_player3d" / "files" / "data"
NAMES = ["skin", "hood", "vest", "shirt", "dark", "pants", "boot", "gear", "edge", "cross"]   # "shirt" is the soles now
CELL = 16

def main():
    c = C.Colouring(); st = c.st
    look = json.loads((A.OUT / "colour.json").read_text())
    rows = c.rows.reshape(-1, 3, 17).astype(float).copy(); mat = c.mat.astype(int)
    bones, w = rows[:, :, 8:12], rows[:, :, 12:16]
    rows[:, :, 16] = bones[np.arange(len(rows)), 0, w[:, 0].argmax(-1)][:, None]          # the piece a corner creases against, as fitted
    rows[:, :, 6] = (mat[:, None] + 0.5) / len(NAMES); rows[:, :, 7] = 0.5
    rows.astype(np.float32).tofile(DATA / "steve.bin")
    swatch = np.zeros((CELL, CELL * len(NAMES), 3), np.uint8); swatch[..., 0] = np.repeat(np.arange(len(NAMES)), CELL)[None]; swatch[..., 1] = 128
    Image.fromarray(swatch, "RGB").save(DATA / "steve_matid.png")
    bias = np.array(st.meta["bias"], float); bias = np.concatenate([bias, bias[[B.PANTS] * (len(NAMES) - len(bias))]])
    def lua(v):
        if isinstance(v, str): return json.dumps(v)
        if isinstance(v, (list, tuple)): return "{" + ",".join(lua(x) for x in v) + "}"
        return repr(round(float(v), 5))
    out = dict(names=NAMES, ramps=np.floor(np.array(look["ramps"])).tolist(), bias=bias.tolist(), cuts=look["cuts"], cutsDown=look["cutsDown"])
    (DATA / "steve.lua").write_text("return {\n" + "".join(f"\t{k} = {lua(v)},\n" for k, v in out.items()) + "}\n", encoding="utf-8")
    print(len(rows), "triangles; bones up to", int(bones.max()), "of", int(st.meta["bones"]))

    # read the written files back and draw with them: the pictures must be the ones shown
    back = np.fromfile(DATA / "steve.bin", np.float32).reshape(-1, 3, 17).astype(float)
    tex = np.array(Image.open(DATA / "steve_matid.png")); got = tex[((1 - back[:, 0, 7]) * tex.shape[0]).astype(int), (back[:, 0, 6] * tex.shape[1]).astype(int), 0]
    assert (got == mat).all() and np.isfinite(back).all() and len(look["ramps"]) == len(look["cuts"]) == len(NAMES)
    print("files read back the same")

if __name__ == "__main__":
    main()
