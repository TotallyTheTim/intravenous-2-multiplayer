"""The last step of fit/refine.json as game files, in out/goon/fit/export/ (copy them into the mod's data/ to install).
    python fit/export.py"""
import json, pathlib, shutil, sys
import numpy as np
from PIL import Image
sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent))
import score as S, body as B, morph as M
import goon_preview as G

OUT = S.LAB / "out" / "goon" / "fit" / "export"; OUT.mkdir(parents=True, exist_ok=True)
CELL, LEVELS = 8, 33
NB = len(B.NAMES)

def uv(mat, relief):
    """the swatch for a material and a groove depth: the texture is materials across, groove depths down."""
    mat, relief = np.broadcast_arrays(mat, relief)
    level = np.clip(np.round((np.clip(relief, -0.5, 0.5) + 0.5) * (LEVELS - 1)), 0, LEVELS - 1)
    return np.stack([(mat * CELL + CELL / 2) / (8 * CELL), 1 - (level * CELL + CELL / 2) / (LEVELS * CELL)], -1)

def swatches():
    r = np.repeat(np.repeat(np.tile(np.arange(8), (LEVELS, 1)), CELL, 0), CELL, 1)
    g = np.repeat(np.repeat(np.tile(np.round(np.arange(LEVELS) / (LEVELS - 1) * 255)[:, None], (1, 8)), CELL, 0), CELL, 1)
    Image.fromarray(np.dstack([r, g, r]).astype(np.uint8), "RGB").save(OUT / "goon_matid.png")

def posed(m, p): return m[:3, :3] @ p + m[:3, 3]

def clip(old, heads0, heads1):
    """the idle's matrices for moved joints: same turns, each joint carried along from its parent."""
    out = np.zeros((len(old), NB, 4, 4))
    for f, frame in enumerate(old):
        new = out[f]
        for name in B.NAMES[:19]:
            i = B.B[name]; m = frame[i]; R = m[:3, :3]
            if name not in M.PARENT: at = heads1[i] + (posed(m, heads0[i]) - heads0[i])
            else:
                j = B.B[M.PARENT[name]]; Rp = frame[j][:3, :3]
                slack = posed(m, heads0[i]) - (posed(frame[j], heads0[j]) + Rp @ (heads0[i] - heads0[j]))      # a lifted shoulder stays lifted
                at = posed(new[j], heads1[j]) + Rp @ (heads1[i] - heads1[j]) + slack
            new[i] = np.eye(4); new[i, :3, :3] = R; new[i, :3, 3] = at - R @ heads1[i]
        for n in ("Flap.L", "Flap.R"): new[B.B[n]] = new[B.B["Chest"]]
    return out

def main():
    step = json.loads((S.LAB / "out" / "goon" / "fit" / "refine.json").read_text())[-1]; p = step["params"]
    raw, mesh = M.morph(p); base = M.base(); goon = dict(base["goon"])
    sk, v, n, top, w4, tri = mesh["skel"], mesh["v"], mesh["n"], mesh["top"], mesh["w4"], mesh["tri"]
    rows = np.zeros((len(tri), 3, 17), np.float32)
    rows[..., :3] = v[tri]; rows[..., 3:6] = n[tri]; rows[..., 6:8] = uv(mesh["mat"], mesh["relief"])[:, None]
    rows[..., 8:12] = top[tri]; rows[..., 12:16] = w4[tri]; rows[..., 16] = top[tri][:, :1, 0]
    rows.tofile(OUT / "goon.bin"); swatches()
    heads0, heads1 = base["skel"][:, :3], sk[:, :3]
    old = np.fromfile(M.BASE_DIR / "goon_idle.bin", np.float32).reshape(-1, 19, 4, 4).astype(float)
    old = np.concatenate([old, np.tile(old[:, B.B["Chest"]][:, None], (1, NB - 19, 1, 1))], 1)
    idle = clip(old, heads0, heads1); idle.astype(np.float32).tofile(OUT / "goon_idle.bin")
    gun = np.fromfile(M.BASE_DIR / "goon_gun.bin", np.float32).reshape(-1, 17)
    hand = B.B["Hand.R"]; gun[:, :3] += heads1[hand] - heads0[hand]
    gun[:, 6:8] = uv(np.where(gun[:, 7] > 0.2, B.GUN, B.DARK), 0.0); gun.tofile(OUT / "goon_gun.bin")
    head = v[top[:, 0] == B.B["Head"]].mean(0); at = posed(idle[0, B.B["Head"]], head)
    cuts = step["cuts"]
    goon.update(cuts=cuts[0], cutsDown=cuts[1], names=list(B.NAMES), heads=heads1.tolist(), tails=sk[:, 3:].tolist(),
                headX=float(32 - at[0]), headY=float(32 + at[1]), cavity=G.CAVITY, roll=float(p["flap_roll"]), shrug=float(p["shrug"]))
    def lua(x):
        if isinstance(x, list): return "{" + ",".join(lua(i) for i in x) + "}"
        return json.dumps(x) if isinstance(x, str) else repr(round(float(x), 5))
    (OUT / "goon.lua").write_text("return { " + ", ".join(f"{k} = {lua(x)}" for k, x in goon.items()) + " }\n", encoding="utf-8")
    shutil.copy(S.G.DATA / "meta.lua", OUT)
    print("exported", len(tri), "triangles,", NB, "bones")

if __name__ == "__main__":
    main()
