"""The adjustable body: nothing but lofted rings around the game's skeleton. Every number that can be tuned is in PARAMS,
in the stage that introduces it; left and right are always mirrored. Units are game pixels; the body faces -y, left = +x."""
import numpy as np

NAMES = ["Hips", "Spine", "Chest", "Neck", "Head", "Clavicle.L", "UpperArm.L", "ForeArm.L", "Hand.L", "Clavicle.R", "UpperArm.R",
         "ForeArm.R", "Hand.R", "UpperLeg.L", "LowerLeg.L", "Foot.L", "UpperLeg.R", "LowerLeg.R", "Foot.R", "Flap.L", "Flap.R"]
B = {n: i for i, n in enumerate(NAMES)}
SKIN, SHIRT, DARK, PANTS, BOOT, GUN = 0, 3, 4, 5, 6, 7

PARAMS = {}                                                                          # name: (start, low, high, step, stage)
def P(stage, name, start, low, high, step): PARAMS[name] = (start, low, high, step, stage)
# 1: plain tubes
P(1, "torso_w", 6.0, 3.5, 10, .5); P(1, "torso_d", 3.2, 1.8, 6, .4); P(1, "head", 3.3, 2.4, 4.6, .25); P(1, "neck", 1.8, 1, 3, .25)
P(1, "upperarm", 1.9, 1, 3.6, .25); P(1, "forearm", 1.5, .8, 3, .2); P(1, "hand", 1.3, .7, 2.4, .2)
P(1, "thigh", 2.4, 1.4, 4, .25); P(1, "shin", 1.8, 1, 3, .2); P(1, "foot", 1.4, .8, 2.6, .2)
# 2: tapers along each tube
for n in ("hip_w", "waist_w", "chest_w", "top_w"): P(2, n, 1.0, .55, 1.45, .06)
for n in ("hip_d", "waist_d", "chest_d", "top_d"): P(2, n, 1.0, .55, 1.6, .08)
P(2, "torso_back", 0.0, -1.5, 1.5, .3); P(2, "upperarm_end", .9, .6, 1.3, .06); P(2, "forearm_end", .75, .5, 1.2, .06)
P(2, "thigh_end", .75, .5, 1.2, .06); P(2, "foot_long", 1.0, .8, 1.7, .08); P(2, "foot_point", 0.3, 0, 1, .12); P(2, "shin_end", .75, .45, 1.2, .06); P(2, "head_long", 1.1, .8, 1.45, .06); P(2, "head_wide", 1.0, .8, 1.2, .05)
# 3: added masses (start at nothing: they stay only if the score wants them)
P(3, "delt", 0.0, 0, 4, .4); P(3, "trap", 0.0, 0, 3.2, .35); P(3, "pec", 0.0, 0, 3, .35); P(3, "upperback", 0.0, 0, 3.5, .4)
P(3, "glute", 0.0, 0, 3.5, .35); P(3, "calf", 0.0, 0, 2.6, .25); P(3, "bicep", 0.0, 0, 1.5, .2); P(3, "forearm_bulge", 0.0, 0, 1.5, .2)
# the open shirt: how wide it gapes at the neck and belly, the two flaps at its sides, and how far they fall when on his back
P(3, "open_top", 2.0, 0, 5, .4); P(3, "open_belly", 1.5, 0, 5, .4); P(3, "flap", 2.0, 0, 5, .4); P(3, "flap_roll", 1.5, 0, 6, .5); P(3, "flap_back", 1.0, -2, 3.5, .5)
# 4: proportions (these move the bones)
P(4, "sk_shoulder", 1.0, .75, 1.35, .04); P(4, "sk_arm", 1.0, .8, 1.25, .035); P(4, "sk_leg", 1.0, .8, 1.15, .03); P(4, "sk_hip", 1.0, .7, 1.4, .05)
P(4, "sk_torso", 1.0, .85, 1.15, .025); P(4, "head_up", 0.0, -3, 2.5, .4); P(4, "head_fwd", 0.0, -2, 2, .35)
# 5: where the clothes end
P(5, "sleeve", .55, .1, 1.0, .07); P(5, "belt", 0.0, -3, 4, .6)
P(5, "boot_top", .6, .2, 1.0, .08)
# 6: light: a push per piece and drawn grooves
P(6, "bias_skin", 0.0, -.5, .5, .07); P(6, "bias_shirt", 0.0, -.5, .5, .07); P(6, "bias_pants", 0.0, -.5, .5, .07); P(6, "bias_boot", 0.0, -.5, .5, .07)
P(6, "groove_spine", 0.0, -.5, .2, .08); P(6, "groove_front", 0.0, -.5, .2, .08); P(6, "groove_pec", 0.0, -.5, .2, .08)
P(6, "groove_blade", 0.0, -.5, .2, .08); P(6, "ridge_shoulder", 0.0, -.2, .5, .08); P(6, "seam_dark", 0.0, -.5, .2, .08)

def defaults(): return {k: v[0] for k, v in PARAMS.items()}

def skeleton(base, p):
    """(19, 6) heads and tails of the rest skeleton with the proportions applied."""
    heads, tails = base[:, :3].copy(), base[:, 3:].copy()
    hip_z = base[B["UpperLeg.L"], 2]; ankle_z = base[B["Foot.L"], 2]
    new_hip_z = ankle_z + (hip_z - ankle_z) * p["sk_leg"]
    chest_top = base[B["Neck"], 2]
    def torso_z(z): return new_hip_z + (z - hip_z) * p["sk_torso"]
    out = {}
    for n, i in B.items():
        h, t = heads[i].copy(), tails[i].copy(); side = 1 if n.endswith(".L") else -1
        if n in ("Hips", "Spine", "Chest"): h[2], t[2] = torso_z(h[2]), torso_z(t[2])
        elif n in ("Neck", "Head"):
            lift = torso_z(chest_top) - chest_top
            h[2] += lift; t[2] += lift
            if n == "Head": h += (0, -p["head_fwd"], p["head_up"]); t += (0, -p["head_fwd"], p["head_up"])
            else: t += (0, -p["head_fwd"], p["head_up"])
        out[n] = [h, t]
    for q, side in (("L", 1), ("R", -1)):
        neck = out["Neck"][0]
        sh = base[B["UpperArm." + q], :3].copy(); sh[0] *= p["sk_shoulder"]; sh[2] = torso_z(sh[2])
        out["Clavicle." + q] = [neck.copy(), sh.copy()]
        at = sh
        for n in ("UpperArm.", "ForeArm.", "Hand."):
            d = (base[B[n + q], 3:] - base[B[n + q], :3]) * (p["sk_arm"] if n != "Hand." else 1.0)
            out[n + q] = [at.copy(), at + d]; at = at + d
        hip = base[B["UpperLeg." + q], :3].copy(); hip[0] *= p["sk_hip"]; hip[2] = new_hip_z
        at = hip
        for n in ("UpperLeg.", "LowerLeg."):
            d = (base[B[n + q], 3:] - base[B[n + q], :3]) * p["sk_leg"]
            out[n + q] = [at.copy(), at + d]; at = at + d
        d = base[B["Foot." + q], 3:] - base[B["Foot." + q], :3]
        out["Foot." + q] = [at.copy(), at + d]
    for q in ("L", "R"): out["Flap." + q] = [out["Chest"][0].copy(), out["Chest"][1].copy()]
    return np.array([np.concatenate(out[n]) for n in NAMES])

# ---------- rings ----------
def loft(centres, side, rx, ry, weights, sides=12):
    """a tube through the centres, elliptical in cross-section (rx along `side`), closed at both ends.
    weights: per ring {bone: weight}. Returns (rings+2, sides, 3) points and the weights per ring."""
    c = np.asarray(centres, float); k = len(c)
    d = np.gradient(c, axis=0); d /= np.linalg.norm(d, axis=1, keepdims=True) + 1e-9
    u = np.asarray(side, float) - d * (d @ np.asarray(side, float))[:, None]; u /= np.linalg.norm(u, axis=1, keepdims=True) + 1e-9
    v = np.cross(d, u)
    a = np.arange(sides) * 2 * np.pi / sides
    pts = c[:, None] + u[:, None] * (np.cos(a)[None, :, None] * np.asarray(rx)[:, None, None]) + v[:, None] * (np.sin(a)[None, :, None] * np.asarray(ry)[:, None, None])
    cap0 = c[0] - d[0] * 0.45 * min(rx[0], ry[0]); cap1 = c[-1] + d[-1] * 0.45 * min(rx[-1], ry[-1])
    pts = np.concatenate([np.tile(cap0, (1, sides, 1)), pts, np.tile(cap1, (1, sides, 1))])
    return pts, [weights[0]] + list(weights) + [weights[-1]]

def blob(centre, radii, weights, rings=7, sides=12):
    """an ellipsoid as a loft along z."""
    t = np.linspace(-0.94, 0.94, rings); s = np.sqrt(1 - t * t)
    c = np.asarray(centre, float) + np.outer(t * radii[2], (0, 0, 1))
    return loft(c, (1, 0, 0), s * radii[0], s * radii[1], [weights] * rings, sides)

def mesh(pts, weights, paint):
    """triangles of a loft: positions (t,3,3), normals, bones (t,3,4), weights (t,3,4), material and relief (t,)."""
    k, s, _ = pts.shape
    along = np.gradient(pts, axis=0); around = np.roll(pts, -1, 1) - np.roll(pts, 1, 1)
    n = np.cross(around, along); n /= np.linalg.norm(n, axis=-1, keepdims=True) + 1e-9
    mid = pts.mean(1, keepdims=True)
    if np.sum(n[1:-1] * (pts - mid)[1:-1]) < 0: n = -n
    n[0] = (pts[0] - mid[1]) / (np.linalg.norm(pts[0] - mid[1], axis=-1, keepdims=True) + 1e-9)
    n[-1] = (pts[-1] - mid[-2]) / (np.linalg.norm(pts[-1] - mid[-2], axis=-1, keepdims=True) + 1e-9)
    bones = np.zeros((k, 4)); w = np.zeros((k, 4))
    for i, ws in enumerate(weights):
        for j, (b, x) in enumerate(list(ws.items())[:4]): bones[i, j], w[i, j] = b, x
    i0, i1 = np.meshgrid(np.arange(k - 1), np.arange(s), indexing="ij"); i0, i1 = i0.ravel(), i1.ravel(); j1 = (i1 + 1) % s
    ri = np.concatenate([np.stack([i0, i0, i0 + 1], 1), np.stack([i0, i0 + 1, i0 + 1], 1)])
    si = np.concatenate([np.stack([i1, j1, j1], 1), np.stack([i1, j1, i1], 1)])
    pos = pts[ri, si]; nrm = n[ri, si]
    centre = pos.mean(1); ring = ri.mean(1) - 0.5                               # position along the tube, for paint
    mat, relief = paint(centre, np.clip(ring / (k - 3), 0, 1), nrm.mean(1))
    return pos, nrm, bones[ri], w[ri], mat, relief

def plain(m, relief=0.0):
    return lambda c, t, n: (np.full(len(c), m), np.full(len(c), relief))

def line(value, width=0.55): return np.exp(-(value / width) ** 2)

def build(base, p):
    """(skeleton (19,6), pos, nrm, bones, weights, mat, relief) of the whole body."""
    sk = skeleton(base, p); H = lambda n: sk[B[n], :3]; T = lambda n: sk[B[n], 3:]
    parts = []
    def add(shape, paint): parts.append(mesh(*shape, paint))
    # torso: crotch to the base of the neck
    hips, spine, chest, neck = H("Hips"), H("Spine"), H("Chest"), H("Neck")
    top = neck[2] + 0.3
    z = np.array([hips[2] - 2.2, hips[2], (hips[2] + spine[2]) / 2 + 0.6, spine[2] + 1.0, chest[2], (chest[2] + top) / 2 + 0.3, top - 0.9, top])
    wk = np.array([p["hip_w"] * .8, p["hip_w"], p["waist_w"], p["waist_w"] * 0.5 + p["chest_w"] * 0.5, p["chest_w"], p["top_w"], p["top_w"] * .75, p["top_w"] * .4])
    dk = np.array([p["hip_d"] * .8, p["hip_d"], p["waist_d"], p["waist_d"] * 0.5 + p["chest_d"] * 0.5, p["chest_d"], p["top_d"], p["top_d"] * .8, p["top_d"] * .55])
    belt = hips[2] + 1.6 + p["belt"]
    zz = np.sort(np.unique(np.concatenate([np.linspace(z[0], top, 15), [belt - 0.45, belt + 0.45]])))
    rx = np.interp(zz, z, wk * p["torso_w"]); ry = np.interp(zz, z, dk * p["torso_d"])
    cy = p["torso_back"] * np.interp(zz, [z[0], spine[2], chest[2], top], [0, -0.3, 1, 0.5])
    def torso_w(h):
        stops = [(hips[2], "Hips"), (spine[2] + 1.0, "Spine"), (chest[2] + 1.0, "Chest")]
        if h <= stops[0][0]: return {B["Hips"]: 1.0}
        for (a, na), (b, nb) in zip(stops, stops[1:]):
            if h <= b: f = (h - a) / (b - a); return {B[na]: 1 - f, B[nb]: f}
        return {B["Chest"]: 1.0}
    def torso_paint(c, t, n):
        x, y, h = c[:, 0], c[:, 1], c[:, 2]; front = n[:, 1] < -0.2; back = n[:, 1] > 0.2
        mat = np.where(h < belt - 0.45, PANTS, np.where(h < belt + 0.45, DARK, SHIRT))
        gape = np.interp(h, [belt, top - 1.0], [p["open_belly"], p["open_top"]])
        mat = np.where(front & (mat == SHIRT) & (np.abs(x) < gape), SKIN, mat)
        above = h > belt + 0.45
        relief = (p["groove_spine"] * line(x) * back + p["groove_front"] * line(x) * front) * above
        relief = relief + p["groove_pec"] * line(h - (chest[2] + 1.0)) * front + p["groove_blade"] * line(np.abs(x) - 2.6, 0.7) * back * (h > chest[2])
        relief = relief + p["seam_dark"] * line(h - (belt + 0.9), 0.5)
        return mat, relief
    add(loft(np.column_stack([np.zeros_like(zz), cy, zz]), (1, 0, 0), rx, ry, [torso_w(h) for h in zz], 20), torso_paint)
    # neck and head
    nh, hh, ht = H("Neck"), H("Head"), T("Head")
    add(loft([nh + (0, 0, -1.0), nh, hh + (0, 0, 0.6), hh + (0, 0, 2.0)], (1, 0, 0), [p["neck"] * 1.15] + [p["neck"]] * 3, [p["neck"] * 1.15] + [p["neck"]] * 3,
             [{B["Chest"]: .6, B["Neck"]: .4}, {B["Neck"]: 1}, {B["Neck"]: .5, B["Head"]: .5}, {B["Head"]: 1}]), plain(SKIN))
    hc = hh + (ht - hh) * 0.55
    add(blob(hc, (p["head"] * p["head_wide"], p["head"] * p["head_long"], p["head"] * 1.08), {B["Head"]: 1}, 9, 16), plain(SKIN))
    if p["flap"] > .3:
        z = np.linspace(belt + 0.3, top - 1.8, 7)
        half = np.interp(z, zz, rx); back = np.interp(z, zz, cy) + p["flap_back"]
        wide = p["flap"] * np.array([.55, .8, 1, 1, .95, .75, .45])
        for q, s in (("L", 1), ("R", -1)):
            flap = B["Flap." + q]
            w = [{flap: .5, B["Spine"]: .5} if h < spine[2] + 1.5 else {flap: 1} for h in z]
            add(loft(np.column_stack([s * (half + wide * 0.5), back, z]), (1, 0, 0), wide * 0.75, np.full(7, 0.5), w), plain(SHIRT))
    for q, s in (("L", 1), ("R", -1)):
        sh, el, wr, tip = H("UpperArm." + q), H("ForeArm." + q), H("Hand." + q), T("Hand." + q)
        clav, up, fore, hand = B["Clavicle." + q], B["UpperArm." + q], B["ForeArm." + q], B["Hand." + q]
        # upper arm, with the sleeve ending on a ring of its own
        t = np.sort(np.unique(np.concatenate([np.linspace(0, 1, 8), [p["sleeve"]]])))
        r = p["upperarm"] * np.interp(t, [0, 1], [1, p["upperarm_end"]]) + p["bicep"] * line(t - 0.55, 0.25)
        w = [{up: .5, clav: .5} if x < .08 else {up: .5, fore: .5} if x > .95 else {up: 1} for x in t]
        sleeve = lambda c, tt, n, a=sh, b=el: (np.where(((c - a) @ (b - a)) / ((b - a) @ (b - a)) < p["sleeve"], SHIRT, SKIN),
                                               p["ridge_shoulder"] * line(((c - a) @ (b - a)) / ((b - a) @ (b - a)) - 0.15, 0.15))
        add(loft(sh + np.outer(t, el - sh), (0, 1, 0), r, r, w), sleeve)
        t = np.linspace(0, 1, 8)
        r = p["forearm"] * np.interp(t, [0, 1], [1, p["forearm_end"]]) + p["forearm_bulge"] * line(t - 0.3, 0.22)
        w = [{fore: .5, up: .5} if x < .05 else {fore: .5, hand: .5} if x > .95 else {fore: 1} for x in t]
        add(loft(el + np.outer(t, wr - el), (0, 1, 0), r, r, w), plain(SKIN))
        d = (tip - wr) / np.linalg.norm(tip - wr); t = np.array([0, 0.8, 1.8, 2.8, 3.4])
        add(loft(wr + np.outer(t * p["hand"] / 1.3, d), (0, 1, 0), np.array([.8, 1, 1.05, .9, .5]) * p["hand"], np.array([.6, .65, .6, .5, .35]) * p["hand"], [{hand: 1}] * 5), plain(SKIN))
        # added masses
        if p["delt"] > .2:
            add(blob(sh + (el - sh) * 0.14, (p["delt"], p["delt"] * .95, p["delt"] * 1.1), {up: .65, clav: .35}),
                lambda c, t, n: (np.full(len(c), SHIRT if p["sleeve"] > .2 else SKIN), p["ridge_shoulder"] * np.clip(n[:, 2], 0, 1)))
        if p["trap"] > .2:
            a, b = neck + (s * p["neck"] * .5, 0.3, 0.4), sh + (-s * 0.6, 0, 0.2); t = np.linspace(0, 1, 5)
            add(loft(a + np.outer(t, b - a), (0, 1, 0), p["trap"] * np.array([.8, 1, .95, .8, .6]), p["trap"] * np.array([.8, 1, .95, .8, .6]),
                     [{B["Chest"]: 1}, {B["Chest"]: .6, clav: .4}, {clav: 1}, {clav: 1}, {clav: .5, up: .5}]), plain(SHIRT))
        if p["pec"] > .2: add(blob((s * p["torso_w"] * p["chest_w"] * .45, -p["torso_d"] * p["chest_d"] * .55, chest[2] + 2.4), (p["pec"] * 1.25, p["pec"] * .75, p["pec"]), {B["Chest"]: 1}), plain(SHIRT))
        if p["upperback"] > .2: add(blob((s * p["torso_w"] * p["chest_w"] * .45, p["torso_d"] * p["chest_d"] * .45 + p["torso_back"], chest[2] + 2.2), (p["upperback"] * 1.2, p["upperback"] * .8, p["upperback"] * 1.2), {B["Chest"]: 1}), plain(SHIRT))
        hip, knee, ankle, toe = H("UpperLeg." + q), H("LowerLeg." + q), H("Foot." + q), T("Foot." + q)
        leg, shin, foot = B["UpperLeg." + q], B["LowerLeg." + q], B["Foot." + q]
        t = np.linspace(0, 1, 9)
        r = p["thigh"] * np.interp(t, [0, 1], [1, p["thigh_end"]])
        w = [{leg: .6, B["Hips"]: .4} if x < .08 else {leg: .5, shin: .5} if x > .95 else {leg: 1} for x in t]
        add(loft(hip + np.outer(t, knee - hip), (1, 0, 0), r, r, w), plain(PANTS))
        t = np.sort(np.unique(np.concatenate([np.linspace(0, 1, 8), [p["boot_top"]]])))
        r = p["shin"] * np.interp(t, [0, 1], [1, p["shin_end"]]) + p["calf"] * line(t - 0.3, 0.22)
        w = [{shin: .5, leg: .5} if x < .05 else {shin: .5, foot: .5} if x > .95 else {shin: 1} for x in t]
        add(loft(knee + np.outer(t, ankle - knee), (1, 0, 0), r, r, w),
            lambda c, tt, n, a=knee, b=ankle: (np.where(((c - a) @ (b - a)) / ((b - a) @ (b - a)) < p["boot_top"], PANTS, BOOT), np.zeros(len(c))))
        # a fallen man's feet point on past the shins
        way = (toe - ankle) / np.linalg.norm(toe - ankle) * (1 - p["foot_point"]) + (ankle - knee) / np.linalg.norm(ankle - knee) * p["foot_point"]
        d = way / np.linalg.norm(way) * np.linalg.norm(toe - ankle) * p["foot_long"]; t = np.array([-.18, .1, .45, .75, 1.0])
        add(loft(ankle + np.outer(t, d), (1, 0, 0), np.array([.8, 1, 1, .95, .6]) * p["foot"], np.array([.9, 1.05, .85, .65, .45]) * p["foot"], [{foot: 1}] * 5), plain(BOOT))
        if p["glute"] > .2: add(blob((s * p["torso_w"] * p["hip_w"] * .4, p["torso_d"] * p["hip_d"] * .5, hips[2] - .3), (p["glute"],) * 3, {B["Hips"]: .7, leg: .3}), plain(PANTS))
    return (sk, *[np.concatenate([part[i] for part in parts]) for i in range(6)])
