"""New pieces, registered in the wardrobe's item table (fit/ is not edited). Lengths in game pixels; the body faces -y."""
import numpy as np
import wardrobe_lib as L, steve_art as A
import build as Q

@L.item("hood_bag", 7.5)
def hood_bag(b, half=4.2, top=43.0, drop=7.0, depth=1.4, tip=0.45, mouth=True, mat=L.HOOD, edge=0.0, **_):
    """a hood hanging down the back: wide at the neck, rounding off to a soft point, its mouth a dark fold at the top."""
    w = b.world()
    def rays(u, v):
        t = (1 - v) / 2                                              # 0 at the neck, 1 at the tip
        return A.behind(u * half * (1 - (1 - tip) * t ** 2), top - t * drop - 0.8 * (1 - u * u) * t)
    t, m = A.patch(w.torso, rays, depth, mat, flap=L.DARK if mouth else None, inset=0.8, n=7); b.add(t, m)
    if edge:                                                        # a light seam round its lower outline
        w.torso.add(t)
        u = np.linspace(-1, 1, 30); k = 1 - np.abs(u) ** 2
        e = A.behind(u * half * (1 - (1 - tip) * k ** 2) * 0.95, top - drop * k + 0.4)
        t, m = A.strap(w.torso, e, edge, 0.3, L.HOOD, pull=1); b.add(t, m)

@L.item("hood_up", 8.5)
def hood_up(b, thick=0.8, wide=2.4, **_):
    """the hood over the head, the face open."""
    opening = lambda p: np.where(p[:, 1] < -0.6, ((np.abs(p[:, 0]) / wide) ** 4 + (np.abs(p[:, 2] - 46.6) / 2.8) ** 4) ** 0.25 - 1, 1.0)
    b.shell(L.HOOD, ("Head", "Neck"), None, (opening, L.above(42.6)), thick)

@L.item("hood_rim", 7.6)
def hood_rim(b, wide=1.2, thick=0.6, reach=3.6, drop=5.0, span=1.0, **_):
    """the edge of a hood lying on the back: a U from the sides of the neck down between the shoulder blades."""
    w = b.world(); u = np.linspace(-1, 1, 30)
    rays = A.behind(u * reach, 42.8 - drop * (1 - np.abs(u) ** (2 * span)))
    t, m = A.strap(w.torso, rays, wide, thick, L.HOOD, pull=3); b.add(t, m)

@L.item("yoke", 7.4)
def yoke(b, z=39.5, thick=0.3, half=5.4, **_):
    """a band of the hood's colour across the shoulders (a jacket's yoke)."""
    b.shell(L.HOOD, ("Chest", "Clavicle.L", "Clavicle.R"), lambda c, t: c[:, 1] > 0.0, (lambda p: half - np.abs(p[:, 0]), L.above(z)), thick)

Q.GEAR.update({"hood_bag": 10, "hood_rim": 10, "hood_up": 10})

@L.item("collar_ring", 8.6)
def collar_ring(b, mat=L.SHIRT, z=42.6, r=2.3, thick=0.75, y=0.35, **_):
    """a standing collar: a ring round the neck."""
    a = np.linspace(-np.pi, np.pi, 25)
    b.tube(mat, [(r * np.sin(q), y - r * 0.95 * np.cos(q), z + 0.35 * np.cos(q) * -1) for q in a], thick, bone="Neck", sides=8)

@L.item("belt", 6.5)
def belt(b, mat=L.DARK, z=29.8, half=0.7, thick=0.3, **_):
    b.shell(mat, ("Hips", "Spine"), lambda c, t: np.ones(len(c), bool), (L.band(z, half, 2),), thick=thick)

@L.item("toque", 8)
def toque(b, height=5.0, radius=3.3, fwd=0.9, band=2.75, **_):
    """the cook's tall round hat, set forward."""
    L.dome(b, L.HAT, 48.6, 46.8, 48.0, 0.3)
    y = 0.2 - fwd; z = 49.6
    b.tube(L.HAT, [(0, y + 0.3 * fwd, z), (0, y, z + height * 0.42), (0, y - 0.15, z + height * 0.62), (0, y - 0.25, z + height * 0.85), (0, y - 0.3, z + height)],
           (band, band + 0.1, radius, radius * 0.93, radius * 0.5), sides=16)

@L.item("squares", 8.7)
def squares(b, mat=L.TOP, x=1.7, z=35.0, size=1.5, both=True, **_):
    """two small raised squares on the front (the cook's jacket showing by the apron)."""
    w = b.world()
    for s in ((-1, 1) if both else (1,)):
        t, m = A.patch(w.torso, A.on_front(s * x, z, size, size), 0.45, mat, n=4); b.add(t, m)

Q.GEAR.update({"toque": 4})
