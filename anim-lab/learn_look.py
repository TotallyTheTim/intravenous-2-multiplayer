"""Diagnose how the game shades Steve: does (body part, surface angle) predict a pixel's colour? Leave-one-animation-out."""
import json, sys, collections
import numpy as np
import render3d as R, calib
from catalog import OUT
from pixelate import game_palette

def frame_features(pose, shape, weapon):
    """Per canvas pixel: covered, part id, normal (downsampled from the 3x supersampled render)."""
    _, pid, nrm = R.render(R.build(pose, shape, weapon), ss=3)
    S = R.CANVAS; cov = (pid >= 0)
    c = cov.reshape(S, 3, S, 3).mean(axis=(1, 3)) >= 0.5
    n = nrm.reshape(S, 3, S, 3, 3).sum(axis=(1, 3)); n /= np.linalg.norm(n, axis=-1, keepdims=True) + 1e-9
    p = np.zeros((S, S), int)
    for y in range(S):
        for x in range(S):
            blk = pid[y * 3:y * 3 + 3, x * 3:x * 3 + 3].ravel(); blk = blk[blk >= 0]
            p[y, x] = np.bincount(blk).argmax() if len(blk) else -1
    return c, p, n

def bins(part, n):
    az = ((np.degrees(np.arctan2(n[..., 1], n[..., 0])) + 360) % 360 // 45).astype(int)
    el = np.digitize(n[..., 2], [0.5, 0.8])
    return part * 100 + az * 3 + el

if __name__ == "__main__":
    src = OUT / (sys.argv[1] if len(sys.argv) > 1 else "calib.json")
    d = json.loads(src.read_text()); shape = {**R.SHAPE0, **d["shape"]}; fr = calib.frames(); pal = game_palette(40)
    feats = []; anims = []
    for f, pose in zip(fr, d["poses"]):
        c, p, n = frame_features(pose, shape, f["weapon"]); rgb = f["rgba"][..., :3].astype(float)
        idx = np.argmin(((rgb[..., None, :] - pal[None, None]) ** 2).sum(-1), axis=-1)
        both = c & f["mask"]; feats.append((bins(p, n)[both], idx[both], both.sum(), f["mask"].sum())); anims.append(f["anim"])
    exact = tot = close = 0; purity_n = purity_d = 0
    for a in sorted(set(anims)):
        lut = collections.defaultdict(collections.Counter)
        for (b, ci, _, _), an in zip(feats, anims):
            if an == a: continue
            for bb, cc in zip(b, ci): lut[bb][cc] += 1
        for (b, ci, _, _), an in zip(feats, anims):
            if an != a: continue
            for bb, cc in zip(b, ci):
                tot += 1
                if bb in lut:
                    pred = lut[bb].most_common(1)[0][0]; exact += pred == cc
                    close += np.abs(pal[pred] - pal[cc]).sum() < 60
    lutall = collections.defaultdict(collections.Counter)
    for b, ci, _, _ in feats:
        for bb, cc in zip(b, ci): lutall[bb][cc] += 1
    for c in lutall.values(): purity_n += c.most_common(1)[0][1]; purity_d += sum(c.values())
    dark = np.mean([ (np.array(f["rgba"][..., :3]).sum(-1) < 90)[f["mask"]].mean() for f in fr])
    print(f"pixels in both masks: {tot}; held-out exact palette agreement {exact / tot:.1%}, within tolerance {close / tot:.1%}")
    print(f"in-sample purity of best colour per (part, angle) bin: {purity_n / purity_d:.1%}  bins: {len(lutall)}")
    print(f"near-black (outline / inner line) share of reference pixels: {dark:.1%}")
    print("coverage of reference silhouette by model:", f"{np.mean([f[2] / f[3] for f in feats]):.1%}")
