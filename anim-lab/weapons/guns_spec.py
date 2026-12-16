"""Every gun, traced from the game's own art.

Parts are drawn in the pixels of the gun's HUD icon (side view, muzzle left): u = column, v = row.
gen.py maps them to gun space: u=0 is the muzzle (kept where the old mesh had it), the icon column `grip`
lands under the right hand, the icon row `axis` is the barrel line. Widths `w` are in GAME pixels
(the game's own top view of that gun).

  bx(mat, u0, u1, v0, v1, w)   chamfered box        cy(mat, u0, u1, v0, v1, w)   eight-sided tube
  pl(mat, w, [(u, v), ...])    side outline given a thickness

Held = the part of the gun visible in the game's held sprite: (first column, last column, rows from the muzzle).
"""
def bx(mat, u0, u1, v0, v1, w, **kw): return dict(kind="bx", mat=mat, u=(u0, u1), v=(v0, v1), w=w, **kw)
def cy(mat, u0, u1, v0, v1, w, **kw): return dict(kind="cy", mat=mat, u=(u0, u1), v=(v0, v1), w=w, **kw)
def pl(mat, w, pts, **kw): return dict(kind="pl", mat=mat, pts=pts, w=w, **kw)
def line(mat, w, pts, t=1.0, **kw):          # a thin bent strip (trigger guard, wire stock): one plate per segment
    out = []
    for (a, b), (c, d) in zip(pts, pts[1:]):
        if abs(c - a) >= abs(d - b): out.append(pl(mat, w, [(a, b), (c, d), (c, d + t), (a, b + t)], **kw))
        else: out.append(pl(mat, w, [(a, b), (a + t, b), (c + t, d), (c, d)], **kw))
    return out

def gun(fmax, tipz, grip, axis, held, parts, donor=None, ahead=(), paint=None):
    flat = []
    for p in parts: flat += p if isinstance(p, list) else [p]
    return dict(fmax=fmax, tipz=tipz, grip=grip, axis=axis, held=held, parts=flat, donor=donor, ahead=list(ahead), paint=paint)

GUNS = {}

# ---------------------------------------------------------------- pistols (old muzzle positions kept)
GUNS["p89"] = gun(19.0, 0.13, 24.5, 4.0, (10, 13, 10), [
    bx("steel", 0, 30, 2, 6, 4), bx("black", 11, 30, 5.6, 7.2, 3),                 # slide, the dark rail under it
    pl("steel", 3.4, [(0, 6.5), (12, 7), (31, 7), (30, 10), (12, 10.5), (6, 8.8), (0, 8.8)]),   # frame and dust cover
    line("black", 1.3, [(13, 10), (14, 14), (17, 15), (21, 14.6)], t=1.2),           # trigger guard
    pl("dark_steel", 0.9, [(17, 9.5), (18.4, 9.5), (17.2, 12.6), (16, 12.4)]),       # trigger
    pl("black", 3.2, [(21, 9), (30, 9), (27, 13), (29, 18), (30, 21), (27.5, 23), (25, 24.4), (22, 24), (22, 17), (21, 14)]),   # grip
    bx("black", 22, 26, 22.5, 24.6, 3.4),                                           # magazine base
    bx("black", 23, 27, 0.6, 2.2, 3), bx("steel", 2, 4, 0.3, 2.2, 1.4),              # rear and front sight
    bx("black", 28, 30, 1.6, 4, 2.2),                                               # hammer
])
GUNS["mk23"] = gun(18.4, 0.0, 28.0, 4.6, (10, 13, 17), [
    bx("steel", 2, 33, 2, 6, 4), bx("dark_steel", 3, 34, 6, 9.5, 3.6),
    line("black", 1.3, [(14, 9.5), (14.5, 13.2), (19, 14), (23, 13)], t=1.1),
    pl("black", 1.0, [(19.4, 9.5), (20.8, 9.5), (19.6, 12.4), (18.4, 12.2)]),
    pl("black", 3.3, [(23, 9), (31, 9), (31, 15), (33, 19), (34.4, 23), (30, 24.4), (25, 24.4), (25, 17), (23, 13)]),
    bx("black", 27, 30, 0.4, 2.2, 3), bx("black", 3, 5, 0.3, 2.2, 1.4), bx("black", 33, 35, 3, 5, 2),
    cy("black", 0, 2.2, 2.6, 6, 2.2),
], ahead=[cy("dark_steel", 25.4, 18.4, 0, 0, 4, gunf=True)])          # the suppressor of the held sprite, in gun units
GUNS["vp9"] = gun(22.0, 0.0, 37.0, 3.5, (10, 13, 17), [
    cy("dark_steel", 0, 18.5, 1.2, 6, 4), cy("black", 18.5, 21, 1.4, 5.8, 3.4),      # integral suppressor
    bx("steel", 21, 43, 1.2, 6, 3.8), bx("black", 43, 46, 2, 5.6, 3),
    line("black", 1.2, [(28, 6), (27.6, 10.4), (34, 10.4)], t=1.0),
    pl("black", 3.2, [(33, 5.5), (41, 5.5), (40, 9), (38, 11.5), (41, 13), (41, 18), (39, 19.3), (34.4, 19.3), (34.4, 11), (33, 8)]),
    bx("black", 39, 41, 0, 1.5, 2.6), bx("steel", 24.5, 26, 0, 1.5, 1.3),
])
GUNS["sw457"] = gun(18.2, 0.13, 23.0, 4.0, (10, 13, 9), [
    bx("steel", 0, 25.5, 2, 6.4, 4),                                               # thick square slide
    bx("dark_steel", 1, 27, 6.4, 9, 3.6), pl("dark_steel", 2.6, [(24, 6.4), (29, 8.5), (28, 9.6), (24, 9)]),
    line("black", 1.3, [(11, 9), (11.6, 14), (15, 15), (19, 14)], t=1.1),
    pl("black", 0.9, [(16.5, 9), (17.8, 9), (16.6, 12), (15.6, 11.8)]),
    pl("black", 3.3, [(19, 8.8), (26, 8.8), (26, 14), (27.6, 18), (26, 20), (26, 24.2), (20.4, 24.2), (20.4, 15), (19, 12)]),
    bx("black", 22, 24.4, 0.2, 2.2, 3), bx("black", 1.4, 3, 1, 2.2, 1.4),
])
def _mk4(fmax, axis_v, held, extra=()):
    return gun(fmax, 0.13 if fmax < 23 else -0.02, 33.0, axis_v, held, [
        cy("steel", 0, 16, 2, 6.2, 3), bx("steel", 16, 36, 2, 6, 3.2), bx("black", 36, 39, 2.6, 5.6, 2.4),
        bx("dark_steel", 16.5, 36, 6, 9, 3),
        line("black", 1.2, [(21, 9), (21.4, 13.4), (26, 13.8), (29, 12.6)], t=1.0),
        pl("black", 0.8, [(25.4, 9), (26.6, 9), (25.2, 12.2), (24, 12)]),
        pl("black", 3.0, [(28.6, 9), (36.2, 8), (35, 14), (38.4, 19), (38.4, 22), (33.4, 22.8), (30, 15)]),
        bx("black", 32, 34, 0.2, 2.2, 2.4), bx("steel", 2, 4, 0.2, 2.2, 1.3),
    ], ahead=extra)
GUNS["mk4sup"] = _mk4(21.9, 4.0, (11, 13, 17), extra=[cy("black", 25.0, 19.8, 0, 0, 3.0, gunf=True)])
GUNS["mk4unsup"] = _mk4(21.9, 4.0, (11, 13, 10))
GUNS["revolver"] = gun(23.2, 0.14, 38.0, 6.6, (9, 13, 12), [
    bx("steel", 0, 20, 3.5, 7.6, 3), bx("dark_steel", 1, 20, 7.6, 10.2, 2.6),        # barrel and underlug
    bx("steel", 6, 20, 1.6, 3.5, 1.6), bx("black", 1.5, 4, 0.2, 3.5, 1.2),           # rib, front sight
    cy("steel", 21, 31.4, 4.2, 13.6, 5),                                             # the drum
    bx("dark_steel", 19, 35, 2.6, 5, 3), bx("dark_steel", 19, 22, 4, 14, 3), bx("dark_steel", 30, 36, 4, 14, 3),
    bx("black", 32, 34.2, 0.4, 3, 2.4), pl("black", 1.6, [(34, 3), (37.5, 4.5), (37, 7), (34, 7)]),     # sight, hammer
    line("black", 1.4, [(23.4, 13.6), (23.6, 18), (28, 18.6), (33, 16.4)], t=1.1),
    pl("black", 0.9, [(28.5, 13.6), (29.8, 13.6), (28.2, 17), (27, 16.8)]),
    pl("black", 3.4, [(33, 9), (36.5, 7.5), (40, 12), (43.4, 17), (45, 21.5), (44, 25), (41.6, 26), (37.6, 26), (37, 20), (35, 15), (32, 13.6)]),
])
GUNS["flaregun"] = gun(16.0, -0.23, 25.0, 4.2, (10, 12, 9), [
    cy("red", 0, 15, 0.8, 7.4, 3), cy("orange", 0, 2.2, 0.5, 7.7, 3.3),              # fat break-open barrel, muzzle ring
    bx("red", 4.5, 20, 6.4, 10, 2.6), bx("red", 15, 22, 2, 8.4, 3.2),
    pl("black", 1.6, [(20, 1.8), (23, 3), (22.4, 5), (20, 5)]),
    line("black", 1.2, [(10.5, 10), (10.6, 15), (16, 15.4), (19, 13)], t=1.0),
    pl("black", 0.8, [(15, 10), (16.4, 10), (15, 13), (14, 12.8)]),
    pl("red_dark", 3.2, [(20, 6.4), (25, 7.6), (29, 11), (31, 14), (31, 19), (28, 20), (25, 19), (24, 13), (20, 11)]),
])
GUNS["taser"] = gun(17.5, 0.34, 30.0, 6.0, (10, 13, 14), [
    bx("black", 0, 8, 3, 10, 4), bx("yellow", 0, 1.6, 4, 8, 2),                      # the orange cartridge face
    bx("steel", 6, 34, 1, 9, 4), bx("dark_steel", 24, 35, 0, 2.4, 3.4), bx("black", 9, 19, 7, 13, 3.6),
    line("black", 1.3, [(19, 10), (20, 14), (25, 14)], t=1.1),
    pl("black", 3.3, [(26, 7), (33.5, 7), (33.5, 12), (36, 17), (29.5, 18), (27.4, 12)]),
])
GUNS["disruptor"] = gun(17.5, 0.34, 25.0, 5.0, (10, 13, 11), [
    bx("black", 0, 5, 2, 9, 4), bx("blue", 0, 1.6, 3, 7, 2),                         # blue emitter
    pl("steel", 4, [(2, 1), (26, 1), (30, 4), (30, 9), (22, 10.5), (2, 10.5)]),
    bx("black", 3, 11, 8, 13, 3.6), bx("dark_steel", 12, 22, 0, 1.6, 2.4),
    line("black", 1.2, [(12, 10.5), (13, 14.4), (20, 14.4)], t=1.0),
    pl("black", 3.3, [(22, 8), (29, 8), (30, 19), (24, 19), (22, 12)]),
])
# ---------------------------------------------------------------- submachine guns
GUNS["muzi"] = gun(21.0, 0.13, 28.0, 7.6, (10, 14, 15), [
    cy("black", 0, 10, 6, 9.4, 3), cy("steel", 9, 19, 5, 11, 4),
    bx("steel", 18, 41, 3.4, 11, 4.4), bx("black", 20, 39, 10.6, 12.4, 3.4),
    bx("black", 11.5, 15, 0.8, 5.4, 2), bx("black", 33.5, 38, 0.8, 3.6, 3.4), bx("dark_steel", 20.4, 23.4, 0, 3.6, 2.4),
    line("black", 1.2, [(20, 11), (20.4, 15), (25, 15)], t=1.0),
    pl("black", 3.0, [(25, 11), (31, 11), (31, 21), (24.6, 21)]), pl("dark_steel", 2.6, [(25.4, 20), (30, 20), (30, 25), (25.4, 25)]),
    line("black", 1.6, [(40, 8), (43, 8), (44.6, 11), (48, 11)], t=1.6), bx("black", 46.5, 48.5, 10.6, 18, 3.2),     # stock pushed in: the icon's full length would go through him      # wire stock
])
GUNS["vector"] = gun(21.5, 0.12, 36.0, 9.4, None, [
    cy("black", 0, 7, 8, 11.2, 2.6), bx("black", 6, 28, 5, 13, 3.6), bx("dark_steel", 8, 46, 4, 6, 2.6),
    pl("olive", 3.8, [(22, 7), (45, 7), (48, 11), (44, 15), (36, 14), (31, 19), (24, 17), (22, 12)]),     # the sloped recoil housing
    pl("black", 2.6, [(22, 13), (27.5, 11), (33, 23), (31, 26), (28, 26)]),           # magazine
    pl("black", 3.0, [(34.5, 13), (39.5, 12), (42.5, 20), (38, 20.6)]),               # grip
    line("black", 1.3, [(30, 17), (33, 19), (37, 19.4)], t=1.0),
    bx("black", 7.4, 9.4, 0.4, 4.2, 2.2), bx("black", 37.6, 39.8, 0.4, 4.2, 2.6),
    pl("black", 3.0, [(46, 5.4), (50, 7), (54, 9), (58, 9), (58, 18), (54.6, 18), (52, 13), (46, 11)]),
], paint=[          # no held sprite in the game: hand-painted from above in the tones of its world and HUD art
    "bc", "da", "ca", "ak",                                                 # muzzle
    "kbda", "cbck", "kdca", "kkkk", "abda",                                 # front sight, rail notches
    "wcbdan", "wabcan", "nkddkn", "wcbcan", "nabdkn",                       # the brown housing shows past the rail
    "kbca", "kkkk", "abda", "kcbk", "acak",
])
GUNS["mp5"] = gun(20.5, 0.13, 36.0, 7.5, (10, 14, 16), [
    cy("dark_steel", 0, 10, 6, 9.4, 2.6), bx("black", 6, 8.4, 0.4, 9, 1.6),           # barrel, front sight tower
    cy("steel", 8, 36, 3.8, 6.6, 3), bx("black", 14.4, 16.4, 2, 4.6, 2.4),            # cocking tube and handle
    bx("black", 9.4, 22, 6, 11, 4.6),                                                 # handguard
    bx("steel", 21.5, 45, 5, 10, 4), bx("black", 24, 41, 10, 15, 3.2),
    bx("black", 35, 39, 0.4, 5.4, 3),
    pl("black", 2.8, [(22, 11), (28, 11), (28, 15), (24.6, 25), (19, 24), (21.4, 17)]),     # curved magazine
    line("black", 1.1, [(29, 15), (30, 18.4), (34, 19), (36, 17)], t=1.0),
    pl("black", 3.2, [(36, 11), (41.4, 11), (44.4, 21), (40, 23), (37, 16)]),
    line("black", 1.8, [(44, 6), (54, 7)], t=2.2), line("black", 1.6, [(44, 9), (55, 11)], t=1.4),
    pl("black", 3.2, [(51, 6), (58, 6), (58, 18), (54, 18), (54, 12), (51, 10)]),
])
# ---------------------------------------------------------------- rifles
GUNS["ak47"] = gun(27.5, 0.03, 59.0, 5.4, (10, 14, 22), [
    cy("black", 0, 9, 4, 7, 2.2), cy("steel", 8, 27, 3.8, 7.4, 2.8),                  # muzzle and barrel
    bx("black", 9, 11.4, 0.4, 5, 1.8), cy("dark_steel", 16, 27, 2, 4.6, 2.4),         # front sight, gas tube
    bx("wood", 26, 41, 2.6, 9.4, 4.6),                                                # wooden handguard
    bx("steel", 40, 64, 2, 9, 3.8), bx("black", 39, 42.4, 0.4, 3, 2.6), bx("black", 50, 60, 1.6, 3, 2.4),
    pl("akmag", 3.0, [(40.6, 8.6), (48.6, 8.6), (46.4, 15), (42.4, 22), (40, 24.4), (36, 21.4), (40, 15)]),   # curved magazine
    line("black", 1.1, [(48, 12.6), (52, 13.4), (58, 12)], t=1.0),
    pl("black", 2.8, [(57.6, 9), (62, 9), (64.6, 17), (60.4, 18.4), (58.6, 13)]),
    pl("wood", 3.8, [(63.6, 4.6), (72, 7), (83, 7), (83, 17), (78.6, 17), (68, 11), (63.6, 9)]),  # wooden stock
])
def _ar(fmax, held, carry, donor=None):
    parts = [
        cy("black", 0, 9, 5.8, 9, 2.2), cy("steel", 8, 14, 6, 9, 2.8),
        pl("black", 1.8, [(8, 8), (8, 0.4), (10, 0.4), (13, 8)]),                     # front sight triangle
        cy("dark_steel", 12, 30, 4.6, 10.4, 4.2),                                     # ribbed handguard
        bx("steel", 29.5, 58, 4.6, 10.4, 3.8),
        pl("black", 2.8, [(35, 10), (42.4, 10), (40.4, 18), (40, 25), (31, 24), (33.6, 17)]),        # magazine
        line("black", 1.1, [(42, 13.6), (43, 16.4), (49, 16.4)], t=1.0),
        pl("black", 2.8, [(48, 10), (54.4, 10), (57.4, 22), (50.4, 23), (50.4, 15)]),
        cy("black", 57, 66, 6.4, 9.6, 2.6),                                           # buffer tube
        pl("black", 3.6, [(61, 7), (77, 7), (77, 19), (74.6, 19), (69.6, 13), (65.6, 12), (61, 10)]),
    ]
    if carry:
        parts += [bx("black", 36, 54, 1.4, 3, 2.2), bx("black", 36, 39, 2.4, 5, 2.2), bx("black", 50, 54.5, 2.4, 5, 2.8)]
    else:
        parts += [bx("dark_steel", 14, 29, 3.4, 4.8, 2.4), bx("dark_steel", 34, 47, 3.4, 4.8, 2.4), bx("black", 47.4, 53, 1, 5, 3)]
    return gun(fmax, -0.01, 52.0, 7.6, held, parts, donor=donor)
GUNS["ar15"] = _ar(26.6, None, False, donor="m4")
GUNS["m4"] = _ar(26.6, (10, 14, 20), True)
GUNS["famas"] = gun(26.0, 0.0, 50.0, 10.4, (10, 14, 17), [
    cy("black", 0, 13, 9, 12.4, 2.4),
    bx("steel", 12, 47, 8, 15.4, 3.8),
    bx("pale", 13, 47, 1, 4.4, 2.4), bx("black", 12, 15.4, 4, 9, 2.4), bx("black", 42, 47, 4, 9, 2.6),      # the long carry handle
    bx("black", 28, 30.6, 4, 8.4, 1.6),
    pl("steel", 3.8, [(46, 9), (62, 8), (64, 5), (71, 5), (71, 19), (66, 18), (55, 16), (46, 16)]),          # bullpup stock
    pl("black", 2.6, [(27, 15), (36, 15), (38, 20), (41.4, 24.6), (33.6, 25), (29.4, 21)]),
    line("black", 1.3, [(38, 15.6), (40, 22), (45, 26), (47, 28.6)], t=1.2),
    pl("black", 3.0, [(49, 15.6), (55.4, 15.6), (52, 24), (50, 29), (46.4, 27), (49, 22)]),
])
GUNS["r700"] = gun(29.8, -0.01, 62.0, 3.6, (8, 15, 20), [
    cy("steel", 0, 30, 2, 5.4, 2.8),                                                  # long plain barrel
    bx("dark_steel", 24, 58, 3.6, 7.8, 3), cy("steel", 26, 57, 1.6, 4.6, 2.6),
    bx("black", 1.2, 3.4, 0.2, 2.4, 1.2), bx("black", 38, 41.4, 0.2, 2.4, 2.4),
    line("black", 1.2, [(52, 7.6), (53, 10.4), (58, 10.4)], t=1.0),
    pl("grey", 3.0, [(56, 4), (65, 7), (71, 5.4), (85, 5.4), (85, 15), (82.6, 15), (81, 10.4), (70, 9.6), (67, 14), (64, 14), (63, 11), (56, 8)]),
], ahead=[dict(kind="bolt", mat="pale", f=11.3, z=0.2, r=(0.3, 3.9))])
GUNS["tranq"] = gun(28.0, 0.02, 62.0, 3.0, (9, 15, 20), [
    cy("steel", 0, 30, 1.6, 4.6, 2.8),
    bx("wood", 28, 60, 3.6, 8.6, 3), cy("steel", 29, 59, 1.4, 4.4, 2.8),
    bx("black", 37.6, 40.4, 0.2, 2.4, 2), bx("black", 1.2, 2.6, 0.8, 2.4, 1.2),
    line("black", 1.2, [(51, 8.6), (52, 11.4), (57, 11.4)], t=1.0),
    pl("wood", 3.2, [(57, 3.6), (65, 7), (71, 5.4), (84, 5.4), (84, 15), (81.6, 15), (80, 10.4), (69, 9.6), (66, 14), (63, 14), (62, 11), (57, 8.6)]),
], ahead=[dict(kind="bolt", mat="pale", f=13.2, z=0.2, r=(0.3, 3.9))])
GUNS["multilauncher"] = gun(29.0, 0.27, 62.0, 3.6, (10, 14, 24), [
    cy("dark_steel", 0, 30, 1.6, 5.6, 3), cy("black", 20.6, 23, 1.4, 5.8, 3.2),
    bx("wood", 29, 51, 4.6, 9, 5), bx("steel", 28, 58, 1.6, 6, 3), bx("black", 38, 41.4, 0.2, 2.4, 2),
    line("black", 1.2, [(52, 9), (53, 12), (58, 12)], t=1.0),
    pl("grey", 3.6, [(57, 5), (70, 6), (85, 5), (85, 16), (80, 16), (76, 12), (70, 11), (67, 15), (64, 14.6), (62, 11), (57, 9)]),
])
# ---------------------------------------------------------------- shotguns
GUNS["auto5"] = gun(28.5, 0.71, 53.0, 2.6, (10, 14, 24), [
    cy("steel", 0, 49, 1, 4.2, 2.6), cy("black", 10, 32, 3.8, 7, 3), bx("wood", 14, 33, 3.6, 7.6, 5),
    bx("steel", 31, 50, 2.6, 8, 3.4), bx("black", 1.4, 3.4, 0.2, 1.4, 1.2),
    line("black", 1.2, [(40, 8), (41, 10.4), (46, 10.4)], t=1.0),
    pl("wood", 3.2, [(49, 4.4), (58, 8), (62, 6), (75, 5.4), (75, 15), (71.4, 15), (66, 11), (60, 11), (57, 14), (55, 14), (54, 10), (49, 8)]),
])
GUNS["m4s90"] = gun(30.0, 0.82, 60.0, 4.2, (10, 14, 24), [
    cy("steel", 0, 41, 3, 5.6, 2.8), cy("dark_steel", 1, 21, 5.4, 9, 2.6),
    bx("black", 20, 40, 6, 10.6, 4), bx("steel", 40, 60, 3, 10, 3.6), bx("black", 41, 52, 1.6, 3.2, 2.6),
    bx("black", 2.4, 4, 0.4, 3, 1.2), bx("black", 53.6, 57, 0.4, 3, 2.6),
    line("black", 1.2, [(50, 10), (51, 12.4), (57, 12.4)], t=1.0),
    pl("black", 2.8, [(56.4, 9.6), (63, 11), (66.4, 19), (61, 20), (59, 14)]),
    line("black", 1.8, [(59, 5.4), (66, 9), (72, 6.4)], t=1.8),
    pl("black", 3.2, [(71, 5.4), (83, 6), (87, 7), (86, 19), (82, 19), (82, 13), (75, 12), (71, 10)]),
])
GUNS["sawedoff"] = gun(22.0, 0.29, 47.0, 3.0, (10, 15, 17), [
    cy("steel", 0, 32, 1, 5.4, 2.8, r=-1.25), cy("steel", 0, 32, 1, 5.4, 2.8, r=1.25),      # two barrels side by side
    bx("wood", 4, 25, 5, 9.6, 5), bx("steel", 30, 42, 1.6, 9, 5),
    pl("black", 1.4, [(30, 1.8), (32, 0.2), (34, 0.4), (33.6, 2)]),
    line("black", 1.2, [(32.4, 9), (33, 13), (38, 13.6)], t=1.0),
    pl("wood", 3.4, [(40, 4), (44, 6), (50, 10), (54, 13.4), (52, 15), (48, 14.6), (44, 11), (38, 9.6)]),
])
GUNS["870"] = gun(28.9, 0.84, 60.0, 3.4, (10, 14, 23), [
    cy("steel", 0, 55, 1.8, 5, 2.8), cy("dark_steel", 3, 40, 5, 7.8, 2.6),
    bx("wood", 14, 35, 4.8, 10, 5),                                                   # the pump
    bx("steel", 37, 57, 2.4, 9, 3.6), bx("black", 1.4, 3.4, 0.4, 2, 1.2), bx("black", 50, 54, 0.6, 2.6, 2.4),
    line("black", 1.2, [(50, 9), (51, 11.4), (56, 11.4)], t=1.0),
    pl("wood", 3.2, [(56, 4), (64, 7), (70, 8), (78, 8), (85, 7), (85, 18), (79, 16.4), (70, 12), (66, 14), (62, 10), (56, 9)]),
])
