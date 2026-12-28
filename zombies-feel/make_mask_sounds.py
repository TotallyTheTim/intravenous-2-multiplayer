"""Gas mask sounds (files/sounds/mask_*.ogg) and the two mask textures (files/mask/*.png). Needs numpy, scipy, pillow, ffmpeg."""
import pathlib
import numpy as np
from PIL import Image
from scipy.ndimage import gaussian_filter
from make_sounds import R, SR, band, curve, grains, low, mix, norm, smooth, throat, thump, u, write

OUT = pathlib.Path(__file__).parent / "files"

def air(d, lo, hi, pts):
    n = int(d * SR)
    return band(R.normal(0, 1, n), lo, hi) * np.maximum(curve(n, pts), 0) ** 1.5 * (1 + .25 * smooth(n, 14))
def valve(hz): return thump(.05, hz, 90, .5) * .35  # rubber flap
def cup(x, k=.55):  # the hollow of the face piece: short resonances, no highs
    y = x.copy()
    for hz, g in ((310, 1.1), (740, .7), (1350, .3)): y += band(x, hz * .82, hz * 1.2) * g * k * 2
    return low(y, 2600)
def breath(t_in, gap, t_out, rasp):  # in: thin, through the filter. out: low, warm, into the rubber
    i = air(t_in, 700, 2400, [(0, 0), (.3, .8), (.75, 1), (1, 0)]) * .55
    if rasp: i += throat(t_in, [(0, 150), (1, 230)], [(0, 0), (.6, .5), (1, 0)], [(0, .2), (1, .7)], 1, 3, .1, 1.4) * .16 * rasp
    o = air(t_out, 160, 1100, [(0, 0), (.12, 1), (.45, .7), (1, 0)])
    if rasp: o += throat(t_out, [(0, 120), (1, 70)], [(0, 0), (.15, .5), (1, 0)], [(0, .5), (1, .1)], 1, 2.5, .5, 1.5) * .14 * rasp
    return cup(mix((0, valve(240)), (.02, i), (t_in + gap, valve(170)), (t_in + gap + .02, norm(o, 1.1))))
def calm(): return breath(u(.95, 1.15), .2, u(1.25, 1.5), 0)
def rasp(): return breath(u(.52, .6), .06, u(.6, .72), 1)
def cough():
    parts, at = [], 0
    for k in range(int(u(2, 4))):
        d = u(.2, .3)
        parts += [(at, thump(.09, u(110, 150), 45, 1.2) * .9), (at + .01, throat(d, [(0, u(170, 210)), (1, 85)], [(0, 1), (.25, .6), (1, 0)], [(0, .9), (1, .3)], 1, 3, .5, 4))]
        at += d + u(.05, .14)
    parts.append((at + .05, throat(.5, [(0, 150), (1, 240)], [(0, 0), (.6, .35), (1, 0)], [(0, .3), (1, .8)], 1, 3.5, .1, 1.5) * .5))
    return cup(mix(*parts), .4)
def on():  # rubber pulled over the head, then the first valve hiss
    return cup(mix((0, norm(grains(.3, 26, 300, 1800, 5)) * .6), (.26, thump(.12, 95, 40, .8) * .6), (.36, air(.35, 900, 2400, [(0, 0), (.1, 1), (1, 0)]) * .8)))
def swap():  # old can off, new one screwed in
    turn = lambda: norm(grains(.16, 18, 700, 4200, 3)) * .4
    return mix((0, turn()), (.2, thump(.08, 210, 60, 1.2) * .5), (.4, turn()), (.6, turn()), (.79, thump(.12, 150, 45, 1.5) * .8), (.86, air(.3, 900, 3500, [(0, 0), (.1, 1), (1, 0)]) * .4))

MAKE = {"breath": (calm, 5, -17), "rasp": (rasp, 4, -16.5), "cough": (cough, 4, -15.5), "on": (on, 1, -18.5), "swap": (swap, 1, -19)}  # LUFS, see make_sounds.py

def fbm(n, octs):  # tileable
    f = np.fft.fftfreq(n) * n; r = np.hypot(*np.meshgrid(f, f)); r[0, 0] = 1
    s = np.fft.ifft2(np.fft.fft2(R.normal(0, 1, (n, n))) * np.where((r >= octs[0]) & (r <= octs[1]), r ** -octs[2], 0)).real
    s = (s - s.mean()) / s.std()
    return np.clip(.5 + s * .2, 0, 1)

def textures():
    d = OUT / "mask"; d.mkdir(exist_ok=True); n = 512
    R.bit_generator.state = {"bit_generator": "PCG64", "state": {"state": 165018081199847531032964443625420037973, "inc": 18438579778062455872196599375400725907}, "has_uint32": 0, "uinteger": 0}  # the same dirt every time
    smog = fbm(n, (1, 60, 1.7))
    dirt = np.zeros((n, n))  # what sticks to the glass: specks, dried drops, a few wiped streaks
    yy, xx = np.mgrid[0:n, 0:n]
    wrap = lambda a: (a + n / 2) % n - n / 2
    for _ in range(420):
        r, dx, dy = u(.5, 1.0) ** 3 * 3.4 + .5, wrap(xx - u(0, n)), wrap(yy - u(0, n))
        dirt = np.maximum(dirt, np.clip(r + .5 - np.hypot(dx, dy), 0, 1) * u(.35, 1))
    for _ in range(26):  # rings left by drops
        r, dx, dy = u(4, 13), wrap(xx - u(0, n)), wrap(yy - u(0, n))
        dirt = np.maximum(dirt, np.exp(-(np.hypot(dx, dy) - r) ** 2 / 2.2) * u(.25, .6))
    for _ in range(34):  # scratches
        a, l, dx, dy = u(-.5, .5) + .5, u(20, 90), wrap(xx - u(0, n)), wrap(yy - u(0, n))
        p, q = dx * np.cos(a) + dy * np.sin(a), -dx * np.sin(a) + dy * np.cos(a)
        dirt = np.maximum(dirt, np.exp(-q ** 2 / .5) * np.clip(1 - np.abs(p) / l, 0, 1) * u(.2, .5))
    dirt = np.clip(dirt * .75 + np.clip(fbm(n, (2, 90, 1.2)) - .5, 0, 1) * 1.3, 0, 1)
    grain = np.clip(.5 + gaussian_filter(R.normal(0, 1, (n, n)), .55, mode="wrap") * .42, 0, 1)
    Image.fromarray((np.dstack([smog, dirt, grain]) * 255).astype(np.uint8)).save(d / "grime.png", optimize=True)
    # filter can from above, 18 x 18 pixel art: steel rim, olive body, red band, hole pattern
    s = 18; im = np.zeros((s, s, 4), np.uint8)
    for y in range(s):
        for x in range(s):
            dx, dy = x - 8.5, y - 8.5; r = np.hypot(dx, dy); lit = -(dx + dy) / 12
            if r > 8.6: continue
            c = (22, 24, 20) if r > 7.7 else (150, 156, 140) if r > 6.4 else (176, 62, 38) if r > 5.3 else (92, 104, 62)
            if r < 4.8 and x % 2 == 0 and y % 2 == 0: c = (18, 20, 14)
            im[y, x] = [*(int(np.clip(v * (1 + .38 * lit), 0, 255)) for v in c), 255]
    Image.fromarray(im).save(d / "filter.png")

if __name__ == "__main__":
    write(MAKE, "mask_", 23)
    textures()
