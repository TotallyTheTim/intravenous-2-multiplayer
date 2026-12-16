"""The small held things: solid shapes at the old sizes, their tops painted with the game's own sprite of the
thing (seen from above), their sides in the part's tones. Built about their own middle, in gun space (r, f, z)."""
import math
import numpy as np
from lib import atlas, crop

_objects = None
def sprite(name, turn=0):
    """opaque pixels of a game sprite, turned `turn` quarter turns so the thing's front is at the top."""
    global _objects
    _objects = _objects or atlas("bs_objects")
    im = crop("bs_objects", _objects[name]).rotate(90 * turn, expand=True)
    return im.crop(im.getbbox())

def painted(rows, ink):
    """a top view written by hand, for things the game has no sprite of."""
    from PIL import Image
    im = Image.new("RGBA", (len(rows[0]), len(rows)))
    for y, row in enumerate(rows):
        for x, ch in enumerate(row): im.putpixel((x, y), (*ink[ch], 255))
    return im

def make(mats, parts, art=None, box=None):
    """parts: (family, triangles). art is stretched over box = (half width r, f0, f1) as seen from above."""
    from gen import FAMILY, split
    out = []
    px = art.load() if art else None
    for fam, tris in parts:
        for a, b, c, n in tris:
            if art is None or n[2] <= 0.35:
                out.append((mats.get(FAMILY[fam]), a, b, c, n)); continue
            half, f0, f1 = box; W, H = art.size
            polys = [[a, b, c]]
            for x in range(1, W): polys = split(polys, 0, -half + 2 * half * x / W)
            for y in range(1, H): polys = split(polys, 1, f0 + (f1 - f0) * y / H)
            for p in polys:
                m = sum(p) / len(p)
                x = min(max(int((m[0] + half) / (2 * half) * W), 0), W - 1); y = min(max(int((f1 - m[1]) / (f1 - f0) * H), 0), H - 1)
                near = min(((i, j) for i in range(W) for j in range(H) if px[i, j][3] > 128), key=lambda q: (q[0] - x) ** 2 + (q[1] - y) ** 2)
                mat = mats.paint(tuple(px[near][:3]))
                for i in range(1, len(p) - 1): out.append((mat, p[0], p[i], p[i + 1], n))
    return out

def parts():
    from gen import box, tube, plate, bolt
    return box, tube, plate, bolt

def knife(mats):
    box, tube, plate, bolt = parts()
    blade = plate([(0.0, -0.3), (3.6, -0.3), (5.0, 0.0), (3.6, 0.3), (0.0, 0.3)], 0.62)
    return make(mats, [("black", box(-2.6, 0.0, 0.6, -0.55, 0.55)), ("dark_steel", box(-0.1, 0.5, 1.15, -0.4, 0.4)), ("steel", blade)],
                sprite("throwing_knife", 1), (1.15, -2.6, 5.0))
def mag(mats):
    box, *_ = parts()
    return make(mats, [("black", box(-1.0, 1.0, 0.85, -2.4, 2.0)), ("dark_steel", box(-1.15, 1.15, 0.95, 1.9, 2.5))],
                sprite("magazine_pistol"), (0.95, -1.15, 1.15))
def shell(mats):
    box, tube, *_ = parts()
    return make(mats, [("red_dark", tube(-1.4, 1.4, 0.95, 0.95, 0.0)), ("orange", tube(-2.2, -1.4, 1.05, 1.05, 0.0))],
                painted(["dr", "dr", "dr", "by"], dict(d=(101,42,54), r=(141,64,58), b=(115,58,30), y=(211,151,65))), (1.05, -2.2, 1.4))
def grenade(mats):
    box, tube, *_ = parts()
    return make(mats, [("black", tube(-1.6, -0.8, 1.45, 1.45, 0.0)), ("black", tube(-0.8, 0.8, 1.9, 1.9, 0.0)), ("black", tube(0.8, 1.6, 1.45, 1.45, 0.0)),
                       ("steel", box(-0.5, 0.5, 0.55, 1.7, 2.6)), ("steel", box(-1.5, 0.3, 0.3, 2.4, 3.0))],
                sprite("world_frag"), (1.9, -1.6, 1.6))
def mine(mats):
    box, tube, *_ = parts()
    return make(mats, [("black", box(-1.2, 1.2, 2.85, -0.8, 0.6, ch=0.6)), ("dark_steel", box(-1.2, 0.8, 1.6, 0.5, 1.8)), ("red", box(-0.4, 0.4, 0.4, 1.7, 2.3))],
                sprite("motion_mine_enabled"), (2.85, -1.2, 1.2))
def medkit(mats):
    box, *_ = parts()
    return make(mats, [("black", box(-1.8, 1.8, 2.4, -1.4, 1.4, ch=0.6)), ("black", box(1.8, 2.3, 0.9, -0.4, 0.5))],
                sprite("world_medkit"), (2.4, -1.8, 1.8))
def painkillers(mats):
    box, tube, *_ = parts()
    return make(mats, [("orange", tube(-1.6, 0.9, 1.2, 1.2, 0.0)), ("pale", tube(0.9, 2.0, 1.3, 1.3, 0.0))],
                sprite("world_painkillers"), (1.3, -1.6, 2.0))
def inhaler(mats):
    box, *_ = parts()
    return make(mats, [("dark_steel", box(-1.0, 1.0, 0.95, -2.2, 1.6)), ("black", box(0.6, 2.4, 0.9, -2.2, -0.8))],
                sprite("player_inhaler"), (1.0, -1.0, 2.4))
def phone(mats):
    box, *_ = parts()
    return make(mats, [("black", box(-2.0, 2.0, 1.0, -0.6, 0.7))], sprite("mobile_phone_1"), (1.0, -2.0, 2.0))
def bottle(mats):
    box, tube, *_ = parts()
    return make(mats, [("black", tube(-3.0, 1.2, 1.4, 1.4, 0.0)), ("black", tube(1.2, 2.0, 1.0, 1.0, 0.0)), ("black", tube(2.0, 3.5, 0.6, 0.6, 0.0)),
                       ("pale", tube(3.5, 4.0, 0.7, 0.7, 0.0))], sprite("bottle"), (1.4, -3.0, 4.0))
def item(mats):
    box, *_ = parts()
    return make(mats, [("black", box(-1.6, 1.6, 1.6, -0.8, 0.8)), ("steel", box(-0.5, 0.5, 1.7, 0.2, 0.9))],
                painted(["aca", "aba", "aka"], dict(a=(40,44,60), c=(70,84,86), b=(136,163,188), k=(16,0,24))), (1.7, -1.6, 1.6))

PROPS = dict(knife=knife, mag=mag, shell=shell, grenade=grenade, mine=mine, medkit=medkit, painkillers=painkillers, inhaler=inhaler,
             phone=phone, bottle=bottle, item=item)
