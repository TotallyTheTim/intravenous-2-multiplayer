"""The stamina bar: a scanner showing your airways, lit as far as you have air. python make_lungs_art.py -> files/hud/lungs.png
Cells of 68x74, 8 per row: 24 volumes x (calm, beat, winded, winded beat)"""
import math, random, numpy as np
from PIL import Image, ImageDraw
from pathlib import Path
from multiprocessing import Pool
from PIL import ImageFilter
STEEL = [(38, 40, 38), (64, 66, 62), (98, 100, 94), (146, 148, 138)]; FONT = dict(L="7F40404040")
def new(w, h): return Image.new("RGBA", (w, h), (0, 0, 0, 0))
def text(im, x, y, s, c):
    for ch in s:
        for i in range(5):
            for j in range(7):
                if int(FONT[ch][i * 2:i * 2 + 2], 16) >> j & 1: im.putpixel((x + i, y + j), c)
        x += 6
def outline(im):
    a = im.split()[3].point(lambda v: 255 if v > 60 else 0).filter(ImageFilter.MaxFilter(3)); o = Image.new("RGBA", im.size, (0, 0, 0, 255)); o.putalpha(a)
    return Image.alpha_composite(o, im)
def wear(im, seed, n, dark=(20, 14, 8)):
    r = random.Random(seed); p = im.load()
    for _ in range(n):
        x, y = r.randrange(im.width), r.randrange(im.height)
        for q in range(r.randint(1, 3)):
            if x + q < im.width and p[x + q, y][3] > 200: a = p[x + q, y]; p[x + q, y] = tuple((a[i] * 2 + dark[i]) // 3 for i in range(3)) + (255,)
W, H, K = 58, 60, 5 # art pixels, supersampling
Y, X = np.mgrid[0:H*K, 0:W*K].astype(float); X = (X/(W*K)-.5)*2.06; Y = Y/(H*K)*1.06; A = np.abs(X)
N = np.random.default_rng(4).random((H, W))-.5
S = lambda d, e=.012: np.clip(.5-d/(2*e), 0, 1)                      # signed distance -> soft mask
def ell(cx, cy, rx, ry, a=0):
    c, s = math.cos(a), math.sin(a); x, y = X-cx, Y-cy
    return (np.sqrt(((x*c+y*s)/rx)**2+((y*c-x*s)/ry)**2)-1)*min(rx, ry)
def seg(x1, y1, x2, y2, r1, r2=None):
    r2 = r1 if r2 is None else r2; dx, dy = x2-x1, y2-y1; t = np.clip(((X-x1)*dx+(Y-y1)*dy)/(dx*dx+dy*dy+1e-9), 0, 1)
    return np.hypot(X-x1-t*dx, Y-y1-t*dy)-(r1+(r2-r1)*t)
def put(im, m, v): im += (v-im)*m
def body(v):
    w = .66+.10*v; low = .50+.31*v                                   # chest wall and diaphragm: both move with the air
    dome = np.where(X < 0, low, low+.035)+.20*np.clip((A-.34)/.42, -1, 2)**2*(.55+.45*v)
    t = np.clip((Y-.07)/.40, 0, 1); outer = w*np.sin(t*math.pi/2)**.55
    med = .085+.05*np.clip((Y-.3)/.3, 0, 1)                          # the strip between the lungs
    air = np.maximum.reduce([A-outer, med-A, (Y-dome)*.8])
    return w, low, dome, outer, air
def heart(v, low, beat):
    k = 1+.07*beat                                                   # 1 across is 2 down on screen: measure in the same unit
    def e(cx, cy, rx, ry, a):
        c, q = math.cos(a), math.sin(a); x, y = X-cx, (Y-cy)*1.95; return (np.sqrt(((x*c+y*q)/rx)**2+((y*c-x*q)/ry)**2)-1)*min(rx, ry)*.7
    return e(.20, low-.100-.015*v, (.27-.03*v)*k, (.18+.03*v)*k, .75), e(-.09, low-.105-.01*v, .125*k, (.17+.03*v)*k, 0)
def twigs(seed, sx, v, low):                                         # vessels / airways: list of segments with the distance from the root
    r = random.Random(seed); out = []
    def go(x, y, a, l, w, d, n):
        x2, y2 = x+sx*math.cos(a)*l, y+math.sin(a)*l; out.append((x, y, x2, y2, w, w*.72, d, d+l))
        if n: go(x2, y2, a-r.uniform(.25, .6), l*r.uniform(.68, .86), w*.7, d+l, n-1); go(x2, y2, a+r.uniform(.25, .65), l*r.uniform(.68, .86), w*.7, d+l, n-1)
    m = .36+.10*v
    go(sx*.10, m, -.75, .13, .026, 0, 4); go(sx*.10, m, .15, .14, .026, 0, 4); go(sx*.10, m, .95, .10+.07*v, .028, 0, 4)
    return out
def down(im): return np.asarray(Image.fromarray(im.astype("float32")).resize((W, H), Image.BOX)).copy()
def ramp(im, cols, n=11, grain=.05):
    q = np.round(np.clip(im+N*grain, 0, 1)*n)/n; xs = np.linspace(0, 1, len(cols)); c = np.stack([np.interp(q, xs, [k[i] for k in cols]) for i in range(3)], -1)
    return Image.fromarray(np.dstack([c, np.full(q.shape, 255)]).astype("uint8"), "RGBA")
HOT = [(12, 4, 4), (74, 20, 18), (150, 44, 32), (214, 96, 66), (255, 206, 170)]
def case(scr, winded, seed):                                         # portable scanner around a screen
    im = new(W+10, H+14); d = ImageDraw.Draw(im)
    d.rounded_rectangle([0, 0, W+9, H+13], 3, fill=STEEL[1]+(255,)); d.line([(3, 0), (W+6, 0)], fill=STEEL[3]+(255,)); d.line([(0, 3), (0, H+10)], fill=STEEL[2]+(255,)); d.line([(2, H+13), (W+7, H+13)], fill=STEEL[0]+(255,))
    d.rectangle([4, 4, W+5, H+5], fill=(10, 11, 11, 255)); im.paste(scr, (5, 5)); d.point([(4, 4), (W+5, 4), (4, H+5), (W+5, H+5)], fill=STEEL[0]+(255,))
    for x in range(8, 26, 3): d.line([(x, H+8), (x, H+11)], fill=STEEL[0]+(255,))
    d.rectangle([W-3, H+8, W+3, H+10], fill=(240, 62, 40, 255) if winded else (70, 128, 122, 255)); wear(im, seed, 26, (40, 26, 16)); return im

def airway(v, winded, beat=0):
    w, low, dome, outer, air = body(v); im = np.full(X.shape, .06); lung = S(air); im += .10*lung; put(im, S(np.abs(air)-.007, .009), .42)
    hl, hr = heart(v, low, beat); put(im, S(np.minimum(hl, hr), .02), .20+.10*beat)
    for i in range(9): y = .13+i*.08; t = np.clip(A/np.maximum(outer, .05), 0, 1); im += .045*S(np.abs(Y-(y-.045*np.sin(t*2.6)+.10*t**3))-.016, .008)*S(A-outer)
    glow = np.zeros(X.shape); dead = np.zeros(X.shape); reach = .02+.52*v
    pipes = [(0, 0, 0, .25, .034, .034, 0, 0)]
    m = .36+.10*v; pipes += [(0, .24, s*.10, m, .032, .028, 0, 0) for s in (-1, 1)]
    for s, sd in ((-1, 11), (1, 7)): pipes += twigs(sd, s, v, low)
    for x1, y1, x2, y2, a, b, d0, d1 in pipes:
        q = S(seg(x1, y1, x2, y2, max(a*.8, .009), max(b*.8, .008)), .008)*(1 if d1 == 0 else S(air+.01)); dead = np.maximum(dead, q*.30)
        k = np.clip((reach-d0)/.08, 0, 1)
        if k: glow = np.maximum(glow, q*(.72+.28*k-.5*d0)*k)
    im = np.maximum(im, np.maximum(dead, glow)); f = down(im); b = np.asarray(Image.fromarray((down(glow)*255).astype("uint8")).resize((W//4, H//4), 1).resize((W, H), 2))/255; f = f+.28*b
    f[1::2] *= .90
    return outline(case(ramp(f, HOT if winded else [(4, 10, 14), (18, 58, 68), (52, 126, 134), (138, 206, 200), (236, 255, 246)], 12, .03), winded, 6))
def frame(k): return airway(k % 24 / 23, k >= 48, k // 24 % 2)
if __name__ == "__main__":
    o = new(8*68, 12*74)
    with Pool(8) as p:
        for k, im in enumerate(p.map(frame, range(96))): o.paste(im, (k%8*68, k//8*74))
    o.save(Path(__file__).parent/"files/hud/lungs.png")
