"""Synthesises every zombie sound into files/sounds/*.ogg (mono, so the game can place them). Every family has its own seed: changing one leaves the others alone. Needs numpy, scipy, ffmpeg."""
import pathlib, subprocess, tempfile, zlib
import numpy as np
from scipy.io import wavfile
from scipy.signal import butter, lfilter, sosfilt

SR = 44100
OUT = pathlib.Path(__file__).parent / "files" / "sounds"
R = np.random.default_rng(11)
u = R.uniform
deck, turn = None, [0, 1, 0]  # per family: one shuffled row per parameter; turn = variant, variants, next row

def pick(lo, hi):
    """like u, but the variants of one family share the range out between them, so no two come out alike"""
    if deck is None: return u(lo, hi)
    i, n, k = turn; turn[2] += 1
    return lo + (hi - lo) * (deck[k][i] + u(.25, .75)) / n


def smooth(n, hz):  # slow random curve, about -1..1
    k = max(2, int(n / SR * hz) + 2)
    return np.interp(np.linspace(0, k - 1, n), np.arange(k), R.uniform(-1, 1, k))
def curve(n, pts): return np.interp(np.linspace(0, 1, n), [p[0] for p in pts], [p[1] for p in pts])
def band(x, lo, hi): return sosfilt(butter(2, [lo, hi], "band", fs=SR, output="sos"), x)
def low(x, hz): return sosfilt(butter(3, hz, "low", fs=SR, output="sos"), x)
def norm(x, peak=.9): return x / (np.abs(x).max() + 1e-9) * peak
def loudness(x):
    """LUFS of the loudest 0.4 s (BS.1770 K-weighting), silence-padded, so a short hit and a long moan compare"""
    y = lfilter([1.530841, -2.650980, 1.169079], [1, -1.663655, .712595], x)  # 44.1 kHz only
    c = np.cumsum(np.pad(lfilter([1, -2, 1], [1, -1.989170, .989199], y) ** 2, int(.4 * SR)))
    w = int(.4 * SR)
    return -.691 + 10 * np.log10((c[w:] - c[:-w]).max() / w + 1e-12)
def master(x, target, ceil=.86):
    """rumble out, then to the target loudness; peaks are rounded off above 60 % of the ceiling"""
    x = norm(sosfilt(butter(2, 45, "high", fs=SR, output="sos"), x), 1); g, knee = 1.0, .6 * ceil
    for _ in range(25):
        a = np.abs(x * g); y = np.sign(x) * np.where(a > knee, knee + (ceil - knee) * np.tanh((a - knee) / (ceil - knee)), a)
        g *= 10 ** ((target - loudness(y)) / 20)
    a, b = int(.001 * SR), int(.008 * SR); y[:a] *= np.linspace(0, 1, a); y[-b:] *= np.linspace(1, 0, b)
    return y
def write(make, prefix, seed, out=OUT):
    global deck
    out.mkdir(parents=True, exist_ok=True)
    for name, (f, count, target) in make.items():
        R.bit_generator.state = np.random.default_rng([seed, zlib.crc32(name.encode())]).bit_generator.state  # in place: u stays bound
        deck = [R.permutation(count) for _ in range(12)]
        for i in range(count):
            turn[:] = i, count, 0
            x = master(f(), target)
            assert np.isfinite(x).all() and np.abs(x).max() <= .87 and abs(loudness(x) - target) < .5, (name, i, loudness(x))
            with tempfile.TemporaryDirectory() as d:
                w = pathlib.Path(d) / "a.wav"; wavfile.write(w, SR, (x * 32767).astype(np.int16))
                subprocess.run(["ffmpeg", "-y", "-v", "error", "-i", str(w), "-ac", "1", "-c:a", "libvorbis", "-q:a", "5", str(out / f"{prefix}{name}{i + 1}.ogg")], check=True)
        print(prefix + name, count, f"{len(x) / SR:.2f}s {loudness(x):.1f} LUFS")

def formants(x, tracks):
    """tracks: [(hz curve, bandwidth, gain)], resonators moved every 6 ms, state carried over"""
    out, B = np.zeros(len(x)), 264
    for hz, bw, g in tracks:
        zi = np.zeros(2)
        for i in range(0, len(x), B):
            r = np.exp(-np.pi * bw / SR); w = 2 * np.pi * hz[min(i, len(x) - 1)] / SR
            y, zi = lfilter([(1 - r * r) * g], [1, -2 * r * np.cos(w), r * r], x[i:i + B], zi=zi)
            out[i:i + B] += y
    return out

def throat(dur, f0, env, mouth, rough=.6, breath=.5, wet=.3, drive=3.0, size=None):
    """a dead throat: uneven vocal folds, sub-harmonics, air leaking, fluid in the way. mouth: 0 = 'oh' .. 1 = 'aah'"""
    n = int(dur * SR)
    f = curve(n, f0) * (1 + .05 * smooth(n, 9) + .09 * rough * smooth(n, 38))
    ph = np.cumsum(f) / SR
    pulse = np.clip(1 - (ph % 1) * 1.7, 0, 1) ** 1.6
    skip = np.repeat(R.uniform(1 - .85 * rough, 1, int(ph[-1]) + 2), 1)[ph.astype(int)]  # folds miss beats: fry
    sub = 1 - .45 * rough * (np.sin(np.pi * ph) > .2)
    air = R.normal(0, 1, n)
    src = (pulse - .35) * skip * sub + breath * air * (.25 + .75 * pulse)
    m = np.clip(curve(n, mouth) + .15 * smooth(n, 5), 0, 1.2)
    size = size or u(.84, .98)  # longer throat than the guards'
    v = formants(src, [((330 + 420 * m) * size, 90, 1), ((800 + 520 * m) * size, 120, .8),
                       ((2150 + 250 * m) * size, 190, .45), ((3200 + 150 * m) * size, 260, .25)])
    v = norm(v, 1)
    if wet:  # bubbles
        b = np.zeros(n)
        for _ in range(int(dur * 45 * wet)):
            s, l = int(u(0, n * .92)), int(u(.008, .035) * SR); t = np.arange(l) / SR; hz = u(240, 900)
            e = min(l, n - s); b[s:s + e] += (np.sin(2 * np.pi * (hz * t + hz * 9 * t * t)) * np.exp(-t * 110))[:e] * u(.2, 1)
        v += b * .35 * wet
    v = np.tanh(v * drive * curve(n, env)) * (curve(n, env) ** .4)
    return band(v, 75, 6800)

def thump(dur, hz, decay, click=.3):
    t = np.arange(int(dur * SR)) / SR
    return np.sin(2 * np.pi * (hz * t + hz * .06 * (1 - np.exp(-t * 30)))) * np.exp(-t * decay) + click * low(R.normal(0, 1, len(t)), 1500) * np.exp(-t * 60)
def grains(dur, count, lo, hi, dec):  # tearing, crunching
    n = int(dur * SR); o = np.zeros(n)
    for _ in range(count):
        s, l = int(n * u(0, 1) ** 1.6 * .85), int(u(.004, .03) * SR); e = min(l, n - s)
        o[s:s + e] += (R.normal(0, 1, l) * np.exp(-np.arange(l) / SR * u(120, 400)))[:e] * u(.3, 1)
    return band(o, lo, hi) * np.exp(-np.arange(n) / SR * dec)
def mix(*parts):
    o = np.zeros(max(int(at * SR) + len(x) for at, x in parts))
    for at, x in parts: s = int(at * SR); o[s:s + len(x)] += x
    return o

def idle():
    d, f = pick(1.1, 2.3), pick(48, 82)
    return throat(d, [(0, f * 1.1), (.4, f * pick(.9, 1.5)), (1, f * .7)], [(0, 0), (pick(.12, .4), .6), (.65, .8), (1, 0)], [(0, .1), (.5, pick(.1, 1)), (1, 0)], pick(.5, 1), .8, .4, 2, pick(.78, 1.08))
def notice():  # breath in, then the scream that calls the others
    f, d = pick(112, 175), pick(.95, 1.25)
    inh = throat(.32, [(0, 60), (1, 95)], [(0, 0), (.8, .5), (1, 0)], [(0, .2), (1, .7)], 1, 2.5, .2, 1.6) * .5
    return mix((0, inh), (.3, throat(d, [(0, f * .7), (.18, f * pick(1.6, 2.1)), (.6, f * pick(1.2, 1.9)), (1, f * .55)], [(0, 0), (.08, 1), (.7, .9), (1, 0)], [(0, .3), (.2, 1.1), (1, pick(.1, .9))], pick(.6, 1), .6, .25, 5, pick(.78, 1.05))))
def shriek():
    f, d = pick(250, 360), pick(.8, 1.1)
    return throat(d, [(0, f * .6), (.12, f * pick(1.2, 1.7)), (.5, f * pick(1.35, 1.95)), (1, f * .7)], [(0, 0), (.05, 1), (.75, .9), (1, 0)], [(0, .5), (.15, 1.2), (1, pick(.3, 1.1))], pick(.5, 1), .8, .1, 6, pick(.82, 1.12))
def attack():  # rises during the wind-up, so the ear knows when it comes. Always .58 s and loud to the end: the lunge starts as it stops
    f = pick(68, 122)
    x = throat(.58, [(0, f * .7), (.7, f * pick(1.4, 2)), (1, f * 1.9)], [(0, .2), (.8, 1), (.94, 1), (1, 0)], [(0, .1), (.8, pick(.7, 1.2)), (1, 1)], pick(.6, 1), .9, pick(.1, .6), 5, pick(.78, 1.08))
    return x + band(x, 1300, 4200) * 1.3  # its own place above the moans
def hurt():
    f, d = pick(75, 145), pick(.28, .42)
    return throat(d, [(0, f * pick(1.2, 1.9)), (1, f * .7)], [(0, .9), (.3, .8), (1, 0)], [(0, pick(.4, 1.2)), (1, .2)], pick(.6, 1), 1, .5, 4, pick(.78, 1.08))
def die():
    f, d = pick(68, 112), pick(1.2, 1.7)
    return throat(d, [(0, f * pick(1.2, 1.8)), (.3, f), (1, f * .4)], [(0, 1), (.4, pick(.4, .8)), (1, 0)], [(0, pick(.4, 1.1)), (1, 0)], 1, 1.2, pick(.6, 1.6), 3, pick(.78, 1.08))
def bite(): return mix((0, thump(.12, 90, 40, .6) * .8), (.0, norm(grains(.34, 46, 900, 5200, 7))), (.03, throat(.35, [(0, 95), (1, 60)], [(0, .6), (1, 0)], [(0, .2), (1, .5)], 1, .8, 1.4, 4) * .6))
def gore(): return mix((0, thump(.2, pick(72, 100), 34, 1) * .55), (0, norm(grains(.16, 34, 1500, 6500, 16)) * .9), (.02, norm(grains(.5, 90, 300, 2200, pick(3, 7)))))
def shuffle():
    d = u(.24, .5); n = int(d * SR)
    return band(R.normal(0, 1, n), u(260, 420), u(1500, 2600)) * curve(n, [(0, 0), (.25, 1), (.6, u(.3, .8)), (1, 0)]) * (1 + .6 * smooth(n, 70))
def slam():  # body on concrete: weight, then the smack and what it stirs up
    n = int(.22 * SR); smack = band(R.normal(0, 1, n), 250, pick(1400, 3600)) * np.exp(-np.arange(n) / SR * pick(22, 45))
    return mix((0, thump(.5, pick(62, 88), pick(12, 20), .9) * .8), (pick(.006, .05), thump(.3, pick(115, 210), 26, .5) * .6), (0, norm(smack) * .75), (.05, norm(grains(.4, 24, 500, 3000, 9)) * .22))
def heart(): return low(np.tanh(2.2 * mix((0, thump(.26, 62, 17, .1)), (.17, thump(.24, 54, 19, .06) * .7)) + .35) - np.tanh(.35), 300)  # bent on purpose: the overtones are what small speakers can play
def far():  # a horde somewhere else on the map
    d = 5.0; n = int(d * SR); o = np.zeros(n)
    global deck
    deck = None  # its voices are any voices
    for k in range(7):
        x = notice() if u() < .3 else idle(); s = int(u(0, max(1, n - len(x)))) if k else 0; e = min(len(x), n - s); o[s:s + e] += x[:e] * u(.4, 1)
    for ms, g in ((97, .5), (173, .4), (311, .3), (487, .2)):
        k = int(ms * SR / 1000); o[k:] += o[:-k] * g
    return low(o, 780) * curve(n, [(0, 0), (.2, 1), (.7, .9), (1, 0)])

# loudness of the file (LUFS, loudest 0.4 s). Heard = this + 20 log10(min(1, 0.8 * the volume in main.lua)).
# Order in play: wind-up, scream, hits, death, hurt, moans, far horde, pulse, feet.
MAKE = {"idle": (idle, 8, -18), "notice": (notice, 5, -13), "shriek": (shriek, 4, -13), "attack": (attack, 6, -11.8), "hurt": (hurt, 6, -15), "die": (die, 4, -14),
        "bite": (bite, 4, -15), "gore": (gore, 4, -15.5), "shuffle": (shuffle, 8, -20), "slam": (slam, 4, -14.5), "heart": (heart, 1, -17.5), "far": (far, 4, -18)}

if __name__ == "__main__": write(MAKE, "", 11)
