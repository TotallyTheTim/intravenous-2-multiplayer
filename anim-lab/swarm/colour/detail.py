"""The pattern painted onto an outfit: one number per mesh corner, from its place on the REST body, so it moves with the
cloth. Negative = darker. Range about -0.5..0.5 (it is added to the light before the shade limits).
The body faces -y, +x is its left, z is up (crown 51). Every feature is at least a game pixel wide, or it would flicker."""
import numpy as np

def noise(p, seed):
    """smooth value noise, -1..1, one cell per unit of p."""
    i = np.floor(p).astype(np.int64); f = p - i; f = f * f * (3 - 2 * f); out = 0.0
    for c in range(8):
        o = np.array([c & 1, c >> 1 & 1, c >> 2 & 1]); j = i + o
        h = (j[:, 0] * 374761393 + j[:, 1] * 668265263 + j[:, 2] * 1274126177 + seed * 982451653) & 0xffffffff
        h = ((h ^ (h >> 13)) * 1103515245) & 0xffffffff; h ^= h >> 16
        w = np.prod(np.where(o, f, 1 - f), axis=1)
        out = out + w * ((h & 1023) / 511.5 - 1)
    return out

def near(v, at, half):
    """1 on the line v = at, fading to 0 at `half` away from it."""
    return np.clip(1 - np.abs(v - at) / half, 0, 1)

def legs(p, axes):
    x, y, z = p.T; side = np.where(x >= 0, 1.0, -1.0)
    hip, knee, ankle = (np.where((x >= 0)[:, None], axes["L"][k], axes["R"][k]) for k in range(3))
    upper = z >= knee[:, 2]
    a, b = np.where(upper[:, None], knee, ankle), np.where(upper[:, None], hip, knee)
    u = np.clip((z - a[:, 2]) / np.maximum(b[:, 2] - a[:, 2], 1e-3), 0, 1)
    centre = a + (b - a) * u[:, None]
    th = np.arctan2((x - centre[:, 0]) * side, -(y - centre[:, 1]))          # 0 front, +-pi back, +pi/2 outer side
    zk = knee[:, 2]
    # broad light and dark patches, stretched along the leg, and short slanting folds across it
    d = 0.22 * noise(np.stack([x / 1.3, y / 1.3, z / 4.5], 1), 1) + 0.20 * noise(np.stack([x / 2.2, y / 2.2, (z + 0.7 * np.abs(x) + 0.5 * y) / 1.3], 1), 2)
    for off, depth in ((1.3, -0.30), (-1.2, -0.22)):                          # creases above and below the knee
        d += depth * near(z + 0.5 * np.sin(th * 2 + side), zk + off, 0.8)
    d += 0.16 * near(z, zk + 0.1, 0.9)                                        # the knee itself catches light
    d += -0.20 * near(np.abs(th), np.pi / 2, 0.55)                            # side seams
    d += 0.14 * (near(th, 0, 0.6) + near(np.abs(th), np.pi, 0.6))             # pressed ridge front and back
    d += -0.35 * np.clip((1.7 - np.abs(x)) / 1.2, 0, 1) * np.clip((z - zk - 2) / 3, 0, 1)      # inseam and crotch
    d += -0.28 * near(z, ankle[:, 2] + 3.0, 0.9) + 0.14 * near(z, ankle[:, 2] + 4.4, 0.9)      # bunched over the boot
    d += -0.28 * near(z - 0.8 * np.abs(x), hip[:, 2] - 3.6, 0.8) * (np.cos(th) > 0.2)          # front pocket
    d += -0.22 * near(z, hip[:, 2] - 2.2, 0.7) * (np.cos(th) < -0.4) * (np.abs(x) > 1.2)       # back pocket flap
    return d

def top(p, axes):
    x, y, z = p.T; ax = np.abs(x); arm = ax > 7.0
    along = (ax - 7.7) * 0.55 + (40.3 - z) * 0.835                            # 0 shoulder, 8.5 elbow, 16 wrist
    torso = 0.20 * noise(np.stack([x / 2.0, y / 2.0, z / 3.0], 1), 3) + 0.18 * noise(np.stack([x / 1.4, y / 1.8, (z - 0.9 * ax) / 1.4], 1), 4)
    torso += -0.30 * near(ax, 0, 0.7) * (y < 0) + 0.14 * near(ax, 1.4, 0.7) * (y < 0)     # the opening down the front and its edge
    torso += -0.16 * near(ax, 0, 0.7) * (y >= 0)                                          # back seam
    torso += -0.24 * near(y, 0, 0.9) * (ax > 3.5)                                         # side seams
    torso += -0.30 * near(z, 30.6, 0.9) + 0.14 * near(z, 32.0, 0.8)                       # waistband
    torso += -0.18 * near(z - 0.45 * ax, 35.0, 0.8) * (y >= 0)                            # shoulder blade fold
    sleeve = 0.22 * noise(np.stack([along / 1.3, y / 1.8, (z + ax) / 2.5], 1), 5) + 0.12 * noise(np.stack([along / 4.0, y / 1.0, (z - ax) / 1.0], 1), 6)
    sleeve += -0.30 * near(along, 7.6, 0.9) - 0.20 * near(along, 9.8, 0.9) + 0.15 * near(along, 8.7, 0.8)
    sleeve += -0.24 * near(along, 1.0, 0.9)                                               # sleeve seam
    return np.where(arm, sleeve, torso)

def cloth(p, axes):
    """vests, panels, hats and the rest: soft patches and a few folds."""
    x, y, z = p.T
    return 0.20 * noise(p / 1.8, 7) + 0.14 * noise(np.stack([x / 2.5, y / 2.5, (z - 0.6 * x) / 1.1], 1), 8)

def boot(p, axes):
    return 0.20 * noise(p / 1.2, 9) - 0.20 * near(p[:, 2], 3.0, 0.8)

BY_SLOT = {"legs": legs, "top": top, "shirt": top, "boot": boot, "hair": cloth, "hat": cloth, "vest": cloth, "panel": cloth,
           "hood": cloth, "glove": cloth, "cuff": cloth, "accent": cloth}
