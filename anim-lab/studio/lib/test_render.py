"""python -B studio/lib/test_render.py"""
import pathlib, sys
import numpy as np

sys.dont_write_bytecode = True
HERE = pathlib.Path(__file__).resolve().parent
if str(HERE) not in sys.path: sys.path.append(str(HERE))
import scene, render

def large_raster():
    """every sample of a canvas well over 2^19 samples, the depth test included, down to the last row."""
    w, h = 960, 1040
    xy = np.array(((0, 0), (w, 0), (w, h), (0, h), (0, h - 9), (w, h - 9), (w, h)), float)
    depth = np.array((0.6,) * 4 + (0.4,) * 3)
    pix, t, bary, _ = render.raster(xy, depth, np.array(((0, 1, 2), (0, 2, 3), (4, 5, 6))), w, h)
    assert np.array_equal(pix, np.arange(w * h)), "a full canvas must give every sample once, in order"
    y, x = np.divmod(pix, w)
    near = t == 2
    assert near[y >= h - 9].any() and not near[y < h - 9].any() and near[w * h - 2], "the nearer triangle in the bottom rows"
    at = (bary[:, :, None] * xy[np.array(((0, 1, 2), (0, 2, 3), (4, 5, 6)))[t]]).sum(1)
    assert np.abs(at - np.stack([x + 0.5, y + 0.5], 1)).max() < 0.01, "barycentrics point back at the sample"

def large_smooth_view():
    """a 480x520 smooth view (998400 samples) is the small one scaled up, in the lower half too."""
    ctx = scene.outfit("gideon")
    small = render.smooth(ctx, "smooth_back", width=240, height=260)[..., 3].astype(float)
    big = render.smooth(ctx, "smooth_back", width=480, height=520)[..., 3].astype(float)
    assert big.shape == (520, 480)
    down = big.reshape(260, 2, 240, 2).mean((1, 3))
    off = np.abs(down - small)
    assert (small[130:] > 0).mean() > 0.2 and off[130:].mean() < 3 and off[:130].mean() < 3, (off[:130].mean(), off[130:].mean())

if __name__ == "__main__":
    for test in (large_raster, large_smooth_view):
        test(); print("ok", test.__name__)
