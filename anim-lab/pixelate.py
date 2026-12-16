"""Smooth Blender render -> game-style pixel art, cropped to the original frame rect.
   python pixelate.py [ids...]   writes out/blender/pix/frame_<id>.png and out/blender/compare.png (ref | pixelated | smooth)"""
import json, sys, pathlib
import numpy as np
from PIL import Image
import calib
from catalog import RAW, OUT

D = OUT / "blender"; (D / "pix").mkdir(exist_ok=True)
PAL_N = 24

def game_palette(n=PAL_N):
    """The most used colours of Steve's own frames (player_* only), as the target palette."""
    im = np.array(Image.open(RAW / "textures__spritesheets__bs_actor_animations.png").convert("RGBA"))
    from catalog import load
    cat = load()["bs_actor_animations"]; px = []
    for a, fr in cat.items():
        if not a.startswith("player_unarmed") and not a.startswith("player_crawl") and not a.startswith("player_death"): continue
        for x, y, w, h in {tuple(r) for r in fr.values()}:
            c = im[y:y + h, x:x + w].reshape(-1, 4); px.append(c[c[:, 3] > 0][:, :3])
    px = np.concatenate(px); q = (px // 8) * 8 + 4
    cols, cnt = np.unique(q, axis=0, return_counts=True)
    return cols[np.argsort(-cnt)][:n].astype(float)

def pixelate(png, box, pal, thr=0.5, outline=True):
    big = np.array(Image.open(png).convert("RGBA")).astype(float)
    S = calib.R.CANVAS; k = big.shape[0] // S
    a = big[..., 3] / 255; rgb = big[..., :3] * a[..., None]
    f = lambda x: x.reshape(S, k, S, k, *x.shape[2:]).mean(axis=(1, 3))
    A = f(a); C = f(rgb) / np.maximum(A[..., None], 1e-6)
    x, y, w, h = box
    A, C = A[y:y + h, x:x + w], C[y:y + h, x:x + w]
    m = A >= thr
    idx = np.argmin(((C[..., None, :] - pal[None, None]) ** 2).sum(-1), axis=-1)
    out = np.zeros((h, w, 4), np.uint8); out[..., :3] = pal[idx]; out[..., 3] = np.where(m, 255, 0)
    if outline:  # darken the silhouette edge pixels (the originals carry a dark rim)
        pad = np.pad(m, 1); edge = m & ~(pad[:-2, 1:-1] & pad[2:, 1:-1] & pad[1:-1, :-2] & pad[1:-1, 2:])
        dark = pal[np.argmin(pal.sum(1))]; out[edge, :3] = dark
    return out

if __name__ == "__main__":
    ids = [int(a) for a in sys.argv[1:]]
    data = json.loads((D / "frames.json").read_text()); fr = calib.frames(); pal = game_palette()
    ids = ids or [f["id"] for f in data["frames"] if (D / "png" / f"frame_{f['id']:03d}.png").exists()]
    cells = []
    for i in ids:
        f = data["frames"][i]; out = pixelate(D / "png" / f"frame_{i:03d}.png", f["ref_box"], pal)
        Image.fromarray(out, "RGBA").save(D / "pix" / f"frame_{i:03d}.png")
        x, y, w, h = f["ref_box"]; ref = fr[i]["rgba"][y:y + h, x:x + w]
        cells.append((ref, out, Image.open(D / "png" / f"frame_{i:03d}.png").convert("RGBA").resize((calib.R.CANVAS * 2,) * 2).crop((x * 2, y * 2, (x + w) * 2, (y + h) * 2))))
    sc = 8; W = sum(max(c[0].shape[1], 1) * sc * 3 + 30 for c in cells[:1]) if cells else 1
    rows = []
    for ref, out, sm in cells:
        h, w = ref.shape[:2]; row = Image.new("RGBA", (w * sc * 3 + 30, h * sc + 6), (40, 40, 48, 255))
        for j, im in enumerate((Image.fromarray(ref, "RGBA"), Image.fromarray(out, "RGBA"), sm.resize((w, h)))):
            row.alpha_composite(im.resize((w * sc, h * sc), Image.NEAREST), (j * (w * sc + 10), 3))
        rows.append(row)
    H = sum(r.height for r in rows); Wd = max(r.width for r in rows); sheet = Image.new("RGBA", (Wd, H), (40, 40, 48, 255)); y = 0
    for r in rows: sheet.alpha_composite(r, (0, y)); y += r.height
    sheet.save(D / "compare.png"); print("pixelated", len(cells), "frames ->", D / "compare.png")
