"""Zombie HUD art: every state is a prerendered frame, so hud.lua only picks a quad. python make_hud_art.py -> files/hud/*.png"""
import math, random
from pathlib import Path
from PIL import Image, ImageDraw, ImageFilter
HERE = Path(__file__).parent; OUT = HERE / "files" / "hud"; OUT.mkdir(exist_ok=True)
R = random.Random(4)
FONT = dict(zip("0123456789", "3E5149453E 00427F4000 4261514946 2141454B31 1814127F10 2745454539 3C4A494930 0171090503 3649494936 064949291E".split()))
FONT.update(A="7E1111117E", I="00417F4100", R="7F09192946", L="7F40404040", G="3E4149497A", H="7F0808087F", T="01017F0101", N="7F0408107F", O="3E4141413E", S="4649494931", E="7F49494941", M="7F020C027F")
INK, PAPER = (34, 24, 18, 255), (206, 192, 150, 255)
BRASS = [(88, 54, 18), (142, 98, 36), (190, 142, 58), (236, 202, 116)]; COPPER = [(84, 40, 22), (142, 78, 44), (192, 118, 70)]
RED = [(74, 10, 10), (124, 20, 18), (168, 36, 28), (206, 74, 56)]; STEEL = [(38, 40, 38), (64, 66, 62), (98, 100, 94), (146, 148, 138)]
def new(w, h): return Image.new("RGBA", (w, h), (0, 0, 0, 0))
def text(im, x, y, s, c, k=1):
    d = ImageDraw.Draw(im)
    for ch in s:
        for i in range(5):
            b = int(FONT[ch][i * 2:i * 2 + 2], 16)
            for j in range(7):
                if b >> j & 1: d.rectangle([x + i * k, y + j * k, x + i * k + k - 1, y + j * k + k - 1], fill=c)
        x += 6 * k
def shade(im, box, ramp, hor=True):
    x0, y0, x1, y1 = box; n = (x1 - x0) if hor else (y1 - y0); d = ImageDraw.Draw(im)
    for i in range(n + 1):
        t = i / max(1, n); v = 1 - (t - .32) / .68 if t > .32 else .25 + .75 * t / .32
        c = ramp[min(len(ramp) - 1, int(max(0, v) * len(ramp)))]
        d.line([(x0 + i, y0), (x0 + i, y1)] if hor else [(x0, y0 + i), (x1, y0 + i)], fill=c)
def outline(im):
    a = im.split()[3].point(lambda v: 255 if v > 60 else 0).filter(ImageFilter.MaxFilter(3)); o = Image.new("RGBA", im.size, (0, 0, 0, 255)); o.putalpha(a)
    return Image.alpha_composite(o, im)
def wear(im, seed, n, dark=(20, 14, 8)):
    r = random.Random(seed); p = im.load()
    for _ in range(n):
        x, y = r.randrange(im.width), r.randrange(im.height)
        for q in range(r.randint(1, 3)):
            if x + q < im.width and p[x + q, y][3] > 200: a = p[x + q, y]; p[x + q, y] = tuple((a[i] * 2 + dark[i]) // 3 for i in range(3)) + (255,)
def splat(im, seed, cx, cy, r, c=(92, 8, 10, 255), n=40):
    g = random.Random(seed); d = ImageDraw.Draw(im); d.ellipse([cx - r * .5, cy - r * .45, cx + r * .5, cy + r * .45], fill=c)
    for _ in range(n):
        a, q = g.random() * 6.28, r * g.random() ** .6; s = max(0, (1 - q / r) * r * .22); x, y = cx + math.cos(a) * q, cy + math.sin(a) * q * .8
        d.ellipse([x - s, y - s, x + s, y + s], fill=c)
def strip(name, frames, cols):
    w, h = frames[0].size; rows = -(-len(frames) // cols); im = new(w * cols, h * rows)
    for i, f in enumerate(frames): im.paste(f, (i % cols * w, i // cols * h))
    im.save(OUT / f"{name}.png"); return frames

# ---- cartridges, from their real measurements in mm: (distance from the base, radius). First list is the case, second the bullet
MW, MH = 118, 126
OLIVE = [(40, 34, 20), (78, 68, 38), (118, 104, 60), (182, 168, 112)]; GREEN = [(24, 54, 26), (44, 92, 44), (84, 142, 76)]; ORANGE = [(120, 44, 8), (180, 78, 14), (222, 116, 30), (250, 176, 84)]
COPPER = [(92, 40, 24), (150, 78, 48), (202, 122, 80), (242, 184, 146)]; BRASS = [(92, 58, 20), (150, 104, 36), (206, 158, 66), (250, 224, 146)]
MM = {
    "9mm": (BRASS, [(0, 5), (1.3, 5), (1.31, 3.9), (2.6, 3.9), (3.2, 4.96), (19.2, 4.83)], COPPER, [(19.2, 4.5), (22, 4.5), (25, 4), (27.4, 2.9), (29, 1.7), (29.7, .8)]),
    "50ae": (BRASS, [(0, 6.5), (1.6, 6.5), (1.61, 5.4), (3, 5.4), (3.8, 6.95), (32.6, 6.85)], COPPER, [(32.6, 6.3), (35, 6.3), (40.9, 3.5)]),
    "556": (BRASS, [(0, 4.8), (1.5, 4.8), (1.51, 3.6), (3.2, 3.6), (4, 4.79), (36.5, 4.5), (39.5, 3.21), (44.7, 3.2)], COPPER, [(44.7, 2.85), (47, 2.8), (52, 1.9), (57.4, .4)]),
    "762x39": (OLIVE, [(0, 5.65), (1.6, 5.65), (1.61, 4.3), (3.4, 4.3), (4.2, 5.6), (30.5, 5), (33, 4.3), (38.7, 4.3)], COPPER, [(38.7, 3.95), (43, 3.9), (50, 2.5), (56, .5)]),
    "545": (OLIVE, [(0, 5), (1.5, 5), (1.51, 3.9), (3.2, 3.9), (4, 5), (30, 4.65), (33, 3.2), (39.8, 3.2)], COPPER, [(39.8, 2.8), (43, 2.8), (50, 1.8), (57, .4)]),
    "9x39": (OLIVE, [(0, 5.65), (1.6, 5.65), (1.61, 4.3), (3.4, 4.3), (4.2, 5.6), (31, 5.2), (33, 5.05), (38.8, 5.05)], COPPER, [(38.8, 4.6), (45, 4.5), (52, 3), (56, 1)]),
    "308": (BRASS, [(0, 6), (1.6, 6), (1.61, 4.6), (3.4, 4.6), (4.2, 5.97), (39.6, 5.7), (43.5, 4.36), (51.2, 4.36)], COPPER, [(51.2, 3.9), (56, 3.9), (65, 2.4), (71.1, .4)]),
    "12ga": (BRASS, [(0, 11.4), (2.2, 11.4), (2.21, 10.3), (17, 10.3)], RED, [(17, 9.9), (55, 9.9), (58, 8.6)]),
    "flare": (BRASS, [(0, 14.4), (2.4, 14.4), (2.41, 13.3), (13, 13.3)], ORANGE, [(13, 12.9), (55, 12.9), (58, 11.4)])}
def radius(pts, x):
    for (a, r), (b, s) in zip(pts, pts[1:]):
        if a <= x <= b: return r + (s - r) * (x - a) / max(1e-6, b - a)
    return pts[-1][1] if x > pts[-1][0] else pts[0][1]
def size(name, s): return round(MM[name][3][-1][0] * s), max(3, round(max(r for _, r in MM[name][1]) * 2 * s))
def cartridge(put, name, s, x0, y0, part="live", slope=0, dim=1.0): # x0 = base, y0 = top of the round
    cr, case, tr, tip = MM[name]; mouth = case[-1][0]; L, h = size(name, s); c = h / 2; shell = name in ("12ga", "flare")
    for i in range(L):
        x = (i + .5) / s; hull = x >= mouth
        if part == "tip" and not hull or part == "spent" and hull and not shell: continue
        r = radius(tip if hull else case, x) * s; ramp = tr if hull else cr
        if name == "556" and x > 53.5: ramp = GREEN
        groove = not hull and case[1][0] < x < case[4][0] - .3 if not shell else False
        for y in range(h):
            v = (y + .5 - c) / max(r, .5)
            if abs(v) > 1 and not (abs(y + .5 - c) <= .5): continue
            k = 3 if -.62 <= v < -.22 else 2 if v < .18 else 1 if v < .62 else 0 # lit from above, dark belly
            if v < -.85 and h > 6: k = 2
            if groove: k = max(0, k - 2)
            if i == 0: k = min(k, 2)
            col = ramp[min(k, len(ramp) - 1)]
            if shell and hull and part != "spent" and (i % 3 == 0 and x < 53) and k in (1, 2): col = ramp[k - 1] # ribbed hull
            if shell and hull and x > 55.5: col = ramp[0] if y % 3 == 1 else ramp[1] # star crimp
            if shell and not hull and abs(x - case[1][0]) < .6 / s: col = ramp[0]
            if part == "spent":
                col = tuple(q * 4 // 5 for q in col)
                if (x > mouth - 2.2 / s if not shell else x > 58 - 2.6 / s) and abs(v) < .8: col = (18, 13, 11) # empty mouth, sooted
                if name == "flare" and hull: col = (16, 12, 10) if abs(v) < .74 else tuple(q * 3 // 5 for q in ramp[1 if v < 0 else 0])
                if name == "flare" and hull and x > 52 and (y + i) % 3 == 0: col = (16, 12, 10) # torn mouth
            elif not hull and x > mouth - 1 / s: col = ramp[max(0, k - 1)] # case mouth
            put(x0 + i, int(y0 + y + round((i - L / 2) * slope)), tuple(int(q * dim) for q in col))
def putter(im, over=True):
    p = im.load()
    def put(x, y, c):
        if 0 <= x < im.width and 0 <= y < im.height: p[x, y] = c + (255,)
    return put
def round_im(name, s, part): L, h = size(name, s); im = new(L + 2, h + 2); cartridge(putter(im), name, s, 1, 1, part); return outline(im)

# ---- magazines, cut open. Rounds are the same size as the one in the chamber; double stacks show the near column over the far one
WALL = dict(black=[(24, 25, 25), (54, 56, 55), (112, 116, 110)], steel=[(48, 50, 48), (92, 95, 90), (160, 163, 154)], bake=[(70, 26, 12), (136, 58, 26), (206, 114, 58)], tan=[(70, 60, 40), (116, 102, 70), (176, 160, 118)])
# kind: cartridge, px per mm, rounds, columns, lean (px/px, bottom to the rear is negative), curve, wall
MAGS = dict(
    pistol=("9mm", .92, 15, 2, -.20, 0, "black"), heavy=("50ae", .86, 7, 1, -.20, 0, "steel"),
    stick=("9mm", .62, 32, 2, 0, 0, "black"), mp5=("9mm", .64, 30, 2, .02, .0022, "steel"),
    stanag=("556", .66, 30, 2, .02, .0011, "steel"), ak=("762x39", .56, 30, 2, .02, .0034, "bake"),
    ak545=("545", .6, 30, 2, .02, .0019, "black"), slim=("9mm", .92, 10, 1, -.20, 0, "steel"),
    box=("9x39", .72, 20, 2, .05, .0004, "black"), dmr=("308", .72, 10, 2, .02, .0004, "tan"),
    saiga=("12ga", .66, 5, 1, .02, .0012, "black"), bolt=("308", .76, 4, 1, 0, 0, "steel"))
def geo(kind):
    if kind in ("tube", "single"):
        name, s = ("12ga", .52) if kind == "tube" else ("flare", .52); L, h = size(name, s); return dict(name=name, s=s, L=L, h=h, mL=18, xB=18 + L + 4, xE=18 + 2 * L + 18, yc=MH - 56 if kind == "tube" else MH - 30)
    name, s, cap, cols, lean, bend, wall = MAGS[kind]; L, h = size(name, s); pitch = (h + (0 if cap > 20 else 1 if cols == 2 else .6)) / cols
    ih = round(cap * pitch + h * (cols - 1) / 2 + 7); iw = L + 3; mL = 18 + max(0, round(-lean * ih - 4)); top = MH - ih - 9 - round(iw * bend * ih)
    return dict(name=name, s=s, cap=cap, cols=cols, lean=lean, bend=bend, wall=wall, L=L, h=h, pitch=pitch, ih=ih, iw=iw, mL=mL, top=top, xB=mL + iw + 4, xE=mL + iw + 4 + L + 11, yc=top + 1 - round(h * .62))
SUB = 6 # in-between frames for one round being pushed in
def mag(kind, n, f=0):
    G = geo(kind); W = WALL[G["wall"]]; im = new(MW, MH); put = putter(im); iw, ih, top, h, L = G["iw"], G["ih"], G["top"], G["h"], G["L"]
    cx = lambda q: G["mL"] + iw / 2 + G["lean"] * q + G["bend"] * q * q; sl = lambda q: -2 * G["bend"] * q
    def row(q, a, b, col): # a..b measured from the inner left wall
        for i in range(a, b): put(int(cx(q) - iw / 2 + i), int(top + q + round((i - iw / 2) * sl(q))), col(i))
    for q2 in range(0, (ih + 1) * 2):
        q = q2 / 2
        row(q, -3, iw + 3, lambda i: (W[2] if i == -3 else W[1] if i < 0 else W[2] if i == iw else W[1] if i == iw + 1 else W[0]) if i < 0 or i >= iw else (10, 11, 10) if i > 1 else (4, 5, 4))
    for q in range(-3, 0): row(q, -3, 3 + q, lambda i: W[2] if i == -3 else W[1]) # feed lip holds the top round at the rear
    for q2 in range(ih * 2, (ih + 6) * 2): row(q2 / 2, -5, iw + 5, lambda i: W[2] if q2 < ih * 2 + 2 else W[0] if q2 > ih * 2 + 8 or i > iw + 2 else W[1]) # floor plate
    if G["wall"] in ("bake", "steel", "tan"):
        for q in range(12, ih - 4, 14): row(q, -3, 0, lambda i: W[0]); row(q, iw, iw + 3, lambda i: W[0]) # pressed ribs
    qf = (n + f) * G["pitch"] + (h - G["pitch"] if n else 0) + 1 # follower
    y = qf + 4; half = max(4, 2 * round((ih - y) / 14)); step = (ih - 2 - y) / half
    for near in (0, 1): # flat wire spring: far half of each coil dark, near half bright
        for j in range(half):
            if j % 2 == near and step > .4:
                for i in range(3, iw - 3):
                    t = (i - 3) / (iw - 7); q = y + (j + (1 - t if near else t)) * step
                    for w in (0, 1): put(int(cx(q) - iw / 2 + i), int(top + q + w + (i - iw / 2) * sl(q)), ((188, 190, 180), (116, 118, 110))[w] if near else ((74, 76, 71), (46, 48, 45))[w])
    for q2 in range(int(qf * 2), int(qf * 2) + 8): row(q2 / 2, 1, iw - 1, lambda i: (150, 152, 142) if q2 < qf * 2 + 1.5 else (92, 94, 88) if q2 < qf * 2 + 5 or i < iw * .4 else (10, 11, 10))
    order = [i for i in range(n)]; side = lambda i: (n - 1 - i) % 2 if G["cols"] == 2 else 0
    for far in (1, 0):
        for i in order:
            if side(i) == far:
                q = 1 + (i + f) * G["pitch"]; qm = q + h / 2; cartridge(put, G["name"], G["s"], int(cx(qm) - iw / 2 + (1 if not far else 2)), int(top + q), "live", sl(qm), .5 if far else 1)
    return outline(im)

# ---- the action, cut open: barrel with the chamber in front of the magazine, and the bolt that rides over it
AH, AC, CW = 56, 30, 180
CUT = [(70, 73, 70), (128, 132, 125), (178, 182, 172), (214, 217, 206)]
def action(kind):
    G = geo(kind); L, h, mL, xB, xE, s, name = (G[k] for k in ("L", "h", "mL", "xB", "xE", "s", "name")); cr, case, tr, tip = MM[name]
    im = new(CW, AH * 3); d = ImageDraw.Draw(im); pistol = kind in ("pistol", "slim", "heavy", "stick", "mp5"); shell = name in ("12ga", "flare"); boltgun = kind == "bolt"
    up = round(h * (.95 if shell or boltgun else 1.25 if not pistol else 1.0)) + 1; dn = round(h * .5) # bolt above and below the bore line
    # row 0: barrel and what is left of the receiver
    rec = new(CW, AH); q = ImageDraw.Draw(rec); wall = max(3, round(h * .42)); cl = case[-1][0]
    for x in range(xB, xE):
        mm = (x - xB + .5) / s; cut = x - xE + 4
        ro = h / 2 + wall if mm < cl + 1 or shell else h / 2 + wall - min(3, (mm - cl) * s * .6)
        ri = max(radius(case, max(mm, case[4][0] if not shell else 3)) if mm < cl else tip[0][1], 1.2) * s + .5
        if shell: ri = h / 2 + (0 if mm < 58 else -1)
        ro = max(ro, ri + 3)
        for y in range(int(AC - ro), math.ceil(AC + ro)):
            v = y + .5 - AC
            if cut > 0 and (y * 2 + 1) % 5 < cut: continue # broken edge: the rest of the barrel is not drawn
            if abs(v) <= ri: c = (9, 10, 10) if v > -ri + 1.2 else (30, 32, 30)
            else:
                e = abs(v) - ri; c = CUT[3] if e < 1 and v > 0 else CUT[0] if abs(v) > ro - 1 else CUT[2] if (x + y) % 4 else CUT[1] # hatched section
            rec.putpixel((x, y), c + (255,))
    mt = G.get("top", G["yc"] + 14) - G["yc"] + AC # magazine mouth in this cell
    if kind not in ("tube", "single"): # feed ramp and front of the magazine well
        x0 = mL + G["iw"] + 4; y0 = int(AC + h / 2)
        for y in range(y0, mt + 9):
            a = x0 + max(0, 4 - (y - y0)) if y < y0 + 4 else x0
            for x in range(a, x0 + 9 - max(0, y - mt - 5)): rec.putpixel((x, y), (CUT[3] if x < a + 1 else CUT[2] if (x + y) % 4 else CUT[1]) + (255,))
    top = AC - up - 3; yb = int(AC + dn + 1)
    for x in range(2, mL - 1 if kind not in ("tube", "single") else mL - 2): # rear of the receiver
        for y, c in ((top - 1, STEEL[3]), (top, STEEL[2]), (top + 1, STEEL[1])): rec.putpixel((x, y), c + (255,))
        for y in range(top + 2, yb): rec.putpixel((x, y), (9, 10, 10, 255))
        for y in range(yb, yb + (4 if kind not in ("tube", "single") else 3)): rec.putpixel((x, y), (CUT[2] if (x + y) % 4 else CUT[1]) + (255,))
    for x in range(xB - 3, min(xE - 6, xB + 18)): # front of the ejection port, sleeve over the chamber
        for y, c in ((top - 1, STEEL[3]), (top, STEEL[2]), (top + 1, STEEL[1])): rec.putpixel((x, y), c + (255,))
        for y in range(top + 2, int(AC - h / 2 - wall) + 1): rec.putpixel((x, y), (STEEL[0] if x > xB else STEEL[1]) + (255,))
    for x in range(mL, xB): rec.putpixel((x, top), STEEL[0] + (255,)) # far edge of the port
    im.paste(outline(rec), (0, 0))
    # row 1: the bolt, closed
    b = new(CW, AH); q = ImageDraw.Draw(b); hd = 0 if pistol else 7 if not shell else 4
    if boltgun:
        shade(b, (0, AC - round(h * .72), xB - 1, AC + round(h * .55)), STEEL, False)
        q.rectangle([xB - 9, AC - round(h * .72) - 1, xB - 5, AC + round(h * .55) + 1], fill=STEEL[3]); q.line([(xB - 4, AC - 6), (xB - 4, AC + 4)], fill=STEEL[0]) # locking lugs
        x = mL + 5; q.line([(x, AC), (x - 2, AC + 9)], fill=STEEL[2], width=4); q.line([(x + 1, AC), (x - 1, AC + 9)], fill=STEEL[3]); q.ellipse([x - 7, AC + 8, x + 2, AC + 17], fill=STEEL[1]); q.ellipse([x - 6, AC + 9, x - 1, AC + 13], fill=STEEL[3])
    else:
        y0, y1 = AC - up, AC + dn; shade(b, (0, y0, xB - 1 - hd, y1), STEEL if not pistol else [(30, 31, 32), (52, 54, 55), (84, 87, 86), (138, 142, 138)], False)
        q.line([(0, y0), (xB - 1 - hd, y0)], fill=STEEL[3])
        if pistol:
            for x in range(5, 5 + 3 * 5, 3): q.line([(x + mL - 14, y0 + 2), (x + mL - 14, y1 - 2)], fill=(20, 21, 22, 255)) # slide serrations
            q.rectangle([xB - 3, AC - h // 2 - 1, xB - 1, y1], fill=STEEL[3])
        else:
            q.rectangle([xB - hd, AC - round(h * .62), xB - 1, AC + dn], fill=STEEL[2]); q.line([(xB - hd, AC - round(h * .62)), (xB - 1, AC - round(h * .62))], fill=STEEL[3]); q.line([(xB - hd, AC - round(h * .62)), (xB - hd, y1)], fill=STEEL[0])
            if not shell:
                for y in range(AC - round(h * .62), AC + dn, 3): q.line([(xB - 3, y), (xB - 1, y)], fill=STEEL[0]) # lugs
                q.rectangle([mL + 3, y0 + 3, xB - hd - 6, y0 + 4], fill=STEEL[0]) # cam track
            else: q.rectangle([mL + 4, y0 + 3, mL + 16, y0 + 5], fill=STEEL[0])
        if kind in ("ak", "ak545", "box"): shade(b, (xB - 10, AC - up - 1, xE - 14, AC - up + 2), STEEL, False) # gas piston
    q.line([(4, AC), (xB - 2, AC)], fill=(16, 17, 16, 255), width=1); q.line([(4, AC - 1), (xB - 1, AC - 1)], fill=(210, 206, 186, 255)) # firing pin in its channel
    q.line([(xB - 5, AC - h // 2 - 1), (xB + 1, AC - h // 2 - 1)], fill=CUT[3]); q.point((xB + 1, AC - h // 2), fill=CUT[3]) # extractor claw
    im.paste(outline(b), (0, AH))
    for x, part in ((0, "live"), (60, "spent"), (120, "tip")): c = round_im(name, s, part); im.paste(c, (x, AH * 2))
    im.save(OUT / f"act_{kind}.png"); return G
def tube(cap, n, f=0): # lying down: shells nose to tail, brass to the rear, the spring pushes from the front
    G = geo("tube"); L, h = G["L"], G["h"]; w = cap * (L + 1) + 18; im = new(w, h + 10); d = ImageDraw.Draw(im); put = putter(im)
    shade(im, (1, 1, w - 7, h + 7), STEEL[:3], False); d.rectangle([1, 4, w - 9, h + 4], fill=(9, 10, 10, 255)); shade(im, (w - 9, 0, w - 2, h + 8), STEEL, False)
    for x in range(w - 8, w - 2, 2): d.line([(x, 2), (x, h + 6)], fill=STEEL[0]) # cap
    for i in range(n): cartridge(put, G["name"], G["s"], 3 + round((i + f) * (L + 1)), 4)
    x0, x1 = 3 + round((n + f) * (L + 1)), w - 10; turns = 5 + (cap - n); d.rectangle([x0, 4, x0 + 3, h + 4], fill=(196, 104, 40, 255)); d.line([(x0, 4), (x0, h + 4)], fill=(232, 150, 84, 255)) # orange follower
    for k in range(max(0, x1 - x0 - 4) * 6):
        x = x0 + 4 + k / 6; f = (x - x0 - 4) / max(1, x1 - x0 - 4) * turns; z = abs((f % 1) * 2 - 1); put(int(x), int(5 + z * (h - 2)), (176, 178, 168) if f % 1 < .5 else (70, 72, 66))
    wear(im, 5, 60); return outline(im)
def long_barrel(cap): # barrel over the tube
    G = geo("tube"); w = cap * (G["L"] + 1) + 22; h = G["h"]; im = new(w, h + 10); d = ImageDraw.Draw(im); shade(im, (0, 1, w - 4, h + 7), STEEL, False)
    for y in range(h + 10):
        for x in range(w - 4, w): im.putpixel((x, y), (0, 0, 0, 0))
    d.rectangle([w - 7, 2, w - 5, h + 6], fill=(9, 10, 10, 255)); return outline(im)
def forend(): # the pump: ribbed wood
    im = new(64, 13); d = ImageDraw.Draw(im); shade(im, (1, 1, 62, 11), [(58, 30, 15), (98, 54, 26), (142, 86, 46), (178, 118, 70)], False)
    for x in range(6, 60, 5): d.line([(x, 2), (x, 10)], fill=(44, 22, 12, 255)); d.line([(x + 1, 2), (x + 1, 6)], fill=(178, 118, 70, 255))
    return outline(im)
def flash():
    im = new(60, 28); d = ImageDraw.Draw(im); c = 14
    for j, r in enumerate((13, 8)):
        x = j * 30 + 1; d.polygon([(x, c - 3), (x + r, c - r + 2), (x + r - 3, c - 3), (x + 2 * r, c), (x + r - 3, c + 3), (x + r, c + r - 2), (x, c + 3)], fill=(240, 150, 50, 255)); d.polygon([(x, c - 2), (x + r + 2, c), (x, c + 2)], fill=(255, 240, 190, 255))
    return im
def drum(n, cap=30): # face on, lid cut away: the rounds lie in a spiral and are wound towards the neck at the top
    im = new(88, 88); d = ImageDraw.Draw(im); c = 43.5
    d.ellipse([1, 1, 86, 86], fill=(24, 25, 25)); d.ellipse([2, 2, 84, 84], fill=(54, 56, 55)); d.arc([2, 2, 85, 85], 170, 300, fill=(132, 136, 128), width=2); d.ellipse([6, 6, 81, 81], fill=(10, 11, 10))
    pos, a, q = [], -math.pi / 2, 32.5
    while len(pos) < cap: pos.append((c + q * math.cos(a), c + q * math.sin(a))); b = 9.6 / q; a += b; q -= 10 * b / 6.283
    for i in range(n): # the outer end feeds the gun, so the tail of the spiral empties first
        x, y = pos[i]; d.ellipse([x - 4.5, y - 4.5, x + 4.5, y + 4.5], fill=BRASS[0]); d.ellipse([x - 3.6, y - 3.8, x + 3.2, y + 3], fill=BRASS[2]); d.arc([x - 3.8, y - 3.8, x + 3.4, y + 3.4], 180, 290, fill=BRASS[3]); d.ellipse([x - 1.4, y - 1.4, x + 1.4, y + 1.4], fill=COPPER[1])
    if n < cap: x, y = pos[n]; d.ellipse([x - 4, y - 4, x + 4, y + 4], fill=(150, 152, 142)); d.ellipse([x - 2, y - 2, x + 2, y + 2], fill=(92, 94, 88)) # follower
    d.ellipse([c - 7, c - 7, c + 7, c + 7], fill=STEEL[1]); d.ellipse([c - 5, c - 6, c + 4, c + 3], fill=STEEL[2]); d.line([(c - 4, c), (c + 4, c)], fill=STEEL[0], width=2) # winding key
    return outline(im)
def write_geo(): # hud.lua needs to know where the pieces sit
    rows = []
    for k in list(MAGS) + ["tube", "single"]:
        G = action(k); low = G["yc"] > 40; ext = 0
        if k in MAGS: frames = strip(f"mag_{k}", [mag(k, n, f / SUB) for n in range(G["cap"] + 1) for f in range(SUB if k == "bolt" and n < G["cap"] else 1)], 8); ext = frames[0].crop((0, MH - 82, MW, MH)).getbbox()[2]
        rows.append(f"\t{k} = {{ cap = {G.get('cap', 0)}, L = {G['L']}, h = {G['h']}, mL = {G['mL']}, top = {G.get('top', 0)}, xB = {G['xB']}, xE = {G['xE']}, yc = {G['yc']}, w = {G['xE'] + 26 if low else max(ext, 0)} }},")
    p = HERE / "files" / "hud.lua"; t = p.read_text(encoding="utf-8"); a, b = "-- geo start, written by make_hud_art.py\n", "-- geo end\n"
    i, j = t.index(a) + len(a), t.index(b); p.write_text(t[:i] + "local GEO = {\n" + "\n".join(rows) + "\n}\n" + t[j:], encoding="utf-8", newline="\n")

# ---- double barrel, broken open and seen from behind: barrels, action and the two shell heads are separate pieces
def dbl_barrels():
    im = new(86, 48); d = ImageDraw.Draw(im)
    for i in (0, 1):
        x = 22 + i * 42; d.ellipse([x - 20, 4, x + 20, 44], fill=STEEL[0]); d.ellipse([x - 19, 4, x + 19, 42], fill=STEEL[2]); d.arc([x - 19, 4, x + 19, 42], 190, 300, fill=STEEL[3], width=2)
    d.rectangle([35, 3, 51, 10], fill=STEEL[2]); d.line([(35, 3), (51, 3)], fill=STEEL[3]); d.rectangle([40, 4, 46, 7], fill=(20, 21, 20, 255)) # rib
    d.polygon([(37, 12), (49, 12), (52, 44), (34, 44)], fill=STEEL[1]); d.line([(43, 12), (43, 44)], fill=(16, 17, 16, 255)); d.arc([36, 10, 50, 22], 180, 360, fill=STEEL[3]) # extractor
    d.rectangle([20, 42, 66, 46], fill=STEEL[1]); d.line([(20, 42), (66, 42)], fill=STEEL[3])
    for i in (0, 1):
        x = 22 + i * 42; d.ellipse([x - 16, 8, x + 16, 40], fill=(12, 13, 12, 255)); d.ellipse([x - 10 + (3 if i == 0 else -3), 13, x + 10 + (3 if i == 0 else -3), 33], fill=(34, 36, 32, 255)); d.ellipse([x - 7 + (4 if i == 0 else -4), 15, x + 7 + (4 if i == 0 else -4), 29], fill=(74, 78, 66, 255)) # down the bore
    wear(im, 11, 150); return outline(im)
def dbl_action():
    im = new(86, 62); d = ImageDraw.Draw(im); W = [(54, 24, 14), (92, 42, 22), (128, 64, 34)]
    for x in range(20, 67): # stock, wood on both sides of the steel tang
        t = (x - 20) / 46; c = W[2] if .06 < t < .2 or .74 < t < .8 else W[0] if t > .9 or t < .03 else W[1]; d.line([(x, 24), (28 + (x - 20) * .66, 61)], fill=c + (255,), width=2)
    d.polygon([(34, 20), (52, 20), (47, 61), (39, 61)], fill=STEEL[1]); d.line([(35, 20), (40, 61)], fill=STEEL[3])
    for i in (0, 1): # rounded fences
        x = 21 + i * 44; d.ellipse([x - 18, 4, x + 18, 36], fill=STEEL[0]); d.ellipse([x - 17, 4, x + 16, 33], fill=STEEL[1]); d.ellipse([x - 13, 6, x + 8, 22], fill=STEEL[2]); d.arc([x - 14, 6, x + 12, 30], 190, 280, fill=STEEL[3], width=2)
        for a in range(4): d.arc([x - 10 + a * 3, 12 + a * 2, x + 4 + a * 3, 26 + a], 30, 200, fill=STEEL[0]) # engraving
    d.rectangle([22, 2, 64, 8], fill=STEEL[2]); d.line([(22, 2), (64, 2)], fill=STEEL[3]); d.rectangle([39, 0, 47, 8], fill=(18, 19, 18, 255))
    d.ellipse([35, 14, 51, 32], fill=(44, 46, 44, 255)); d.ellipse([36, 14, 50, 30], fill=STEEL[2]); d.line([(43, 17), (43, 27)], fill=STEEL[0]); d.polygon([(40, 30), (46, 30), (50, 46), (46, 48)], fill=STEEL[2]); d.line([(40, 30), (46, 47)], fill=STEEL[3]) # top lever
    wear(im, 12, 260); return outline(im)
def dbl_shell(spent):
    im = new(34, 34); d = ImageDraw.Draw(im); d.ellipse([1, 1, 32, 32], fill=BRASS[0]); d.ellipse([2, 2, 31, 30], fill=BRASS[2]); d.arc([2, 2, 31, 30], 180, 290, fill=BRASS[3], width=2); d.ellipse([5, 5, 28, 27], fill=BRASS[1] if spent else (176, 130, 50, 255)); d.ellipse([6, 7, 28, 28], fill=BRASS[2])
    for a in range(0, 360, 24): # stamped lettering
        if a % 120: x, y = 16.5 + 10 * math.cos(math.radians(a)), 16.5 + 10 * math.sin(math.radians(a)); d.rectangle([x, y, x + 1, y + 1], fill=BRASS[0])
    d.ellipse([11, 11, 22, 22], fill=BRASS[0]); d.ellipse([12, 12, 21, 21], fill=(112, 84, 44, 255) if spent else (196, 44, 32, 255))
    if spent: d.ellipse([14, 14, 19, 19], fill=(24, 18, 14, 255)); d.point((18, 18), fill=BRASS[3])
    else: d.ellipse([14, 13, 17, 16], fill=(240, 130, 96, 255))
    if spent: wear(im, 14, 110)
    return outline(im)

# ---- blood bag
STEPS = 40
def bag(f):
    h = f / STEPS; im = new(76, 134); d = ImageDraw.Draw(im); x, y = 14, 18
    d.arc([x + 14, y - 14, x + 34, y + 6], 180, 360, fill=(150, 150, 140, 255), width=2)
    d.rounded_rectangle([x, y - 2, x + 48, y + 76], 7, fill=(176, 170, 150, 255)); d.rounded_rectangle([x + 3, y + 3, x + 45, y + 72], 5, fill=(66, 58, 52, 255))
    top = y + 71 - int(round(66 * h))
    if f:
        shade(im, (x + 4, top, x + 44, y + 71), RED[:3]); d = ImageDraw.Draw(im)
        for i in range(41): d.point((x + 4 + i, top + int(1.4 * math.sin(i * .4)) - 1), fill=(214, 70, 56, 255))
        for q in ((4, 71), (44, 71)): d.point((x + q[0], y + q[1]), fill=(176, 170, 150, 255))
    for i in range(5): d.line([(x + 4, y + 12 + i * 13), (x + 9, y + 12 + i * 13)], fill=(214, 206, 180, 255))
    d.line([(x + 8, y + 6), (x + 8, y + 24)], fill=(230, 230, 214, 255)); d.rectangle([x + 12, y + 36, x + 37, y + 54], fill=PAPER)
    d.rectangle([x + 20, y + 76, x + 27, y + 84], fill=(150, 144, 124, 255)); d.line([(x + 23, y + 84), (x + 23, y + 104), (x + 44, y + 112)], fill=(120, 14, 16, 255) if f > 1 else (70, 60, 52, 255), width=3)
    wear(im, 1, 260)
    ImageDraw.Draw(im).rectangle([x + 12, y + 36, x + 37, y + 54], fill=PAPER) # the number always stays readable
    return outline(im)

# ---- air gauge, worn on the chest of the suit. Sits in the bottom right corner of the screen
def suit(f):
    v = f / STEPS; w, h = 150, 116; im = new(w, h); d = ImageDraw.Draw(im); Y = [(74, 66, 26), (112, 100, 36), (146, 130, 46), (176, 158, 62)]
    edge = lambda x: int(40 - 26 * math.sin(min(1, x / 118) * 1.5) + max(0, x - 118) * .5)
    p = im.load()
    for x in range(8, w):
        for y in range(edge(x - 8) + (0 if x > 14 else (14 - x) * 3), h): # rubberised cloth with folds
            q = math.sin(x * .07 + y * .035) + .6 * math.sin(x * .031 - y * .09 + 2) - (y - 40) / 90; p[x, y] = Y[max(0, min(3, int(1.7 + q)))] + (255,)
    for x in range(16, w - 2, 5): d.line([(x, edge(x - 8) + 5), (x + 2, edge(x - 6) + 5)], fill=(48, 42, 18, 255)) # stitches
    d.polygon([(118, 0), (138, 0), (150, 26), (150, 116), (128, 116), (128, 40)], fill=(36, 36, 32, 255)); d.line([(119, 0), (129, 40), (129, 116)], fill=(78, 78, 70, 255)); d.rectangle([124, 48, 149, 62], fill=STEEL[2]); d.rectangle([129, 52, 149, 58], fill=(22, 22, 20, 255)) # harness and buckle
    for k in range(14): # breathing hose, from the gauge down
        a = k / 13; x, y = 36 - 22 * math.sin(a * 1.5), 74 + a * 44; d.ellipse([x - 11, y - 4, x + 11, y + 5], fill=(24, 25, 23, 255)); d.arc([x - 11, y - 4, x + 11, y + 4], 190, 300, fill=(92, 94, 86, 255))
    cx, cy, r = 76, 66, 30
    for a in range(0, 360, 60): # clamp ring bolted through the cloth
        u, z = cx + 38 * math.cos(math.radians(a + 30)), cy + 38 * math.sin(math.radians(a + 30)); d.ellipse([u - 5, z - 5, u + 5, z + 5], fill=(30, 30, 28, 255)); d.ellipse([u - 2, z - 3, u + 2, z + 1], fill=STEEL[3])
    d.ellipse([cx - 39, cy - 39, cx + 39, cy + 39], fill=(24, 25, 23, 255)); d.arc([cx - 38, cy - 38, cx + 38, cy + 38], 180, 290, fill=(84, 86, 78, 255), width=2)
    d.ellipse([cx - 34, cy - 34, cx + 34, cy + 34], fill=(98, 72, 34, 255)); d.ellipse([cx - 33, cy - 34, cx + 32, cy + 31], fill=(166, 126, 62, 255)); d.ellipse([cx - r, cy - r, cx + r, cy + r], fill=(206, 200, 164, 255))
    d.rectangle([cx - 4, cy + 34, cx + 4, cy + 42], fill=(142, 104, 48, 255))
    d.arc([cx - r + 3, cy - r + 3, cx + r - 3, cy + r - 3], 150, 222, fill=(176, 40, 28, 255), width=4); d.arc([cx - r + 3, cy - r + 3, cx + r - 3, cy + r - 3], 222, 270, fill=(206, 154, 40, 255), width=4); d.arc([cx - r + 3, cy - r + 3, cx + r - 3, cy + r - 3], 270, 390, fill=(96, 118, 58, 255), width=4)
    pt = lambda a, q: (cx + q * math.cos(math.radians(a)), cy + q * math.sin(math.radians(a)))
    for i in range(13): d.line([pt(150 + 20 * i, r - 3), pt(150 + 20 * i, r - (11 if i % 3 == 0 else 8))], fill=INK)
    text(im, cx - 9, cy + 12, "AIR", INK)
    a = 150 + 240 * v; d.line([pt(a + 180, 7), pt(a, r - 6)], fill=(28, 18, 14, 255), width=3); d.line([(cx, cy), pt(a, r - 7)], fill=(190, 34, 22, 255)); d.ellipse([cx - 4, cy - 4, cx + 4, cy + 4], fill=(30, 28, 24, 255)); d.point((cx - 1, cy - 2), fill=(150, 146, 130, 255))
    d.arc([cx - r + 7, cy - r + 6, cx + r - 7, cy + r - 6], 195, 255, fill=(244, 242, 224, 255), width=1); d.line([pt(330, 28), pt(345, 17), pt(20, 20), pt(28, 29)], fill=(240, 238, 218, 255))
    wear(im, 4, 700, (30, 26, 10)); splat(im, 3, 118, 98, 12); splat(im, 8, 40, 46, 6)
    return outline(im)

if __name__ == "__main__":
    write_geo(); flash().save(OUT / "flash.png"); forend().save(OUT / "forend.png"); strip("dbl_shell", [dbl_shell(0), dbl_shell(1)], 2); dbl_barrels().save(OUT / "dbl_barrels.png"); dbl_action().save(OUT / "dbl_action.png")
    for cap in range(3, 9): strip(f"tube{cap}", [tube(cap, n, f / SUB) for n in range(cap + 1) for f in range(SUB if n < cap else 1)], 1); long_barrel(cap).save(OUT / f"barrel{cap}.png")
    strip("drum", [drum(i) for i in range(31)], 8); strip("bag", [bag(i) for i in range(STEPS + 1)], 8); strip("air", [suit(i) for i in range(STEPS + 1)], 8)
    im = new(60, 7)
    for i in range(10): text(im, i * 6, 0, str(i), (255, 255, 255, 255))
    im.save(OUT / "digits.png")
    t = new(48, 27); d = ImageDraw.Draw(t); d.polygon([(1, 1), (42, 1), (46, 6), (42, 11), (46, 17), (43, 25), (1, 25)], fill=PAPER); wear(t, 6, 60, (120, 96, 60)); outline(t).save(OUT / "ticket.png")
    t = new(94, 39); d = ImageDraw.Draw(t) # embossed label tape next to a slot, hud.lua fills the slots
    for i, word in enumerate(("LIGHT", "NOISE", "ARMOR")):
        y = i * 13; d.rectangle([0, y, 34, y + 10], fill=(26, 30, 27, 255)); d.line([(0, y), (34, y)], fill=(62, 68, 60, 255)); text(t, 3, y + 2, word, (222, 220, 204, 255))
        d.rectangle([36, y + 1, 93, y + 9], fill=(70, 70, 62, 255)); d.rectangle([37, y + 2, 92, y + 8], fill=(16, 17, 14, 255))
    t.save(OUT / "meters.png")
    print(sum(p.stat().st_size for p in OUT.glob("*.png")) // 1024, "KB")
