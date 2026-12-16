"""The weapons and held things as meshes for the mod: data/held/<name>.bin (17 floats a corner, as the body meshes).
Shapes and lengths follow the game's sprites; built from gunart.py's prisms. python make_guns.py"""
import sys, math, numpy as np
raise SystemExit("disabled: mod data/held now comes from anim-lab/weapons/out/held; running this would overwrite it")
from common import *
sys.path.insert(0, str(LAB))
from gunart import *                      # prism helpers and the seven guns already drawn
import gunart

OUTDIR = LAB / "mod" / "um_player3d" / "files" / "data" / "held"
MATS = ["steel", "blued", "polymer", "wood", "glass", "red", "white", "green", "orange"]

def pistol(length, fat=1.0, can=0.0, slide="steel", body="polymer", tip=None):
    end = 10.6 + length
    g = (grip(8.6, -2.0, body) + B(body, 7.5, end - 1.2, 1.5 * fat, -2.4, -0.4) + B(slide, 8.5, end, 1.9 * fat, -0.6, 1.2, ch=0.9)
         + C("blued", end, end + 0.8, 0.9, 0.2) + B("blued", 13.0, 15.0, 0.8, 1.0, 1.45, r=0.7, ch=0.1) + B("steel", end - 1.4, end - 0.6, 0.5, 1.1, 1.9))
    if can: g += C("polymer", end + 0.8, end + 0.8 + can, 1.8, 0.1) + C("blued", end + 0.8 + can, end + 1.4 + can, 1.5, 0.1)
    if tip: g += B(tip, end - 0.6, end + 1.4, 1.2 * fat, -0.6, 1.4)
    return g
def stock(mat="polymer", f0=1.0, f1=9.0): return B(mat, f0, f0 + 1.2, 2.2, -2.6, 0.4) + prism(mat, f0 + 1.0, f1, block(2.0, -2.6, 0.3, ch=1.0), block(1.4, -1.6, 0.6, ch=0.8))
def mag(f, depth=5.5, rake=1.4, mat="blued", w=0.9): return plate(mat, w, [(f, -1.0), (f + 2.2, -1.0), (f + 2.2 + rake, -depth), (f + rake, -depth - 0.3)])

def vp9(): return pistol(9.0, can=0.0) + C("polymer", 20.4, 22.0, 1.3, 0.1)
def mk4sup(): return pistol(7.5, can=5.5, slide="blued")
def mk4unsup(): return pistol(10.5, fat=0.85, slide="blued")
def sw457(): return pistol(6.8, fat=1.1)
def disruptor(): return pistol(5.5, fat=1.2, slide="blued", tip="glass")
def taser(): return pistol(5.5, fat=1.25, slide="blued", tip="orange")
def flaregun(): return grip(8.6, -1.4, "wood", drop=4.6) + B("red", 8.4, 12.6, 1.4, -1.6, 0.8) + C("red", 12.6, 15.4, 1.5, -0.1) + C("orange", 15.4, 16.0, 1.6, -0.1)
def uzi(): return (B("polymer", 6.0, 9.0, 1.6, -1.4, 0.6) + B("blued", 8.5, 18.0, 2.2, -1.4, 1.4, ch=0.8) + C("steel", 18.0, 21.0, 0.9, 0.2)
                   + B("steel", 12.0, 13.2, 0.6, 1.4, 2.2) + mag(8.8, 8.0, 0.2) + grip(8.2, -1.4))
def vector(): return (stock("polymer", 1.5, 8.0) + B("polymer", 8.0, 18.0, 2.0, -2.8, 1.4, ch=1.0) + B("blued", 9.0, 17.0, 0.7, 1.4, 2.0)
                      + C("steel", 18.0, 21.5, 1.0, 0.2) + mag(12.5, 8.0, 0.8, w=1.0) + grip(8.0, -2.0))
def ak47(): return (stock("wood", 1.0, 8.4) + B("blued", 8.4, 16.0, 1.7, -1.4, 1.0, ch=0.7) + B("wood", 16.0, 21.0, 1.9, -1.6, 0.8, ch=1.0)
                    + C("steel", 21.0, 27.5, 0.85, 0.1) + C("blued", 17.0, 23.0, 0.7, 1.4) + B("blued", 25.6, 26.4, 0.5, 0.6, 2.2) + mag(12.0, 7.6, 3.2) + grip(8.2, -1.2))
def ar15(): return gunart.m4()
def famas(): return (B("polymer", 1.0, 11.0, 2.2, -3.0, 1.0, ch=1.2) + B("polymer", 9.0, 19.0, 2.0, -1.6, 1.2, ch=0.9) + B("steel", 8.0, 18.0, 0.7, 1.6, 2.8)
                     + C("steel", 19.0, 25.0, 0.9, 0.1) + C("blued", 25.0, 26.0, 1.2, 0.1) + mag(4.0, 6.5, 0.6) + grip(9.0, -1.4))
def auto5(): return (stock("wood", 1.0, 8.8) + B("steel", 8.8, 15.6, 2.0, -1.6, 1.2, ch=0.9) + C("wood", 15.6, 21.0, 2.2, -0.8) + C("steel", 15.6, 28.5, 1.1, 0.8)
                     + C("blued", 21.0, 26.0, 0.9, -1.0) + B("steel", 27.6, 28.2, 0.45, 1.8, 2.4) + grip(8.6, -1.2, "wood", drop=3.6))
def m4s90(): return (stock("polymer", 1.0, 8.8) + B("blued", 8.8, 17.0, 2.0, -1.6, 1.2, ch=0.9) + B("polymer", 17.0, 23.0, 2.1, -2.0, 0.6, ch=1.0)
                     + C("steel", 17.0, 30.0, 1.0, 0.9) + C("blued", 23.0, 27.0, 0.9, -1.0) + grip(8.6, -1.4))
def sawedoff(): return (grip(8.4, -1.0, "wood", drop=4.4, w=1.3) + B("steel", 9.0, 13.0, 2.0, -1.6, 1.0) + B("wood", 13.0, 17.0, 2.2, -2.0, -0.2)
                        + C("steel", 13.0, 22.0, 1.3, 0.4, r=-1.3) + C("steel", 13.0, 22.0, 1.3, 0.4, r=1.3))
def tranq(): return (stock("wood", 1.6, 9.0) + B("blued", 9.0, 15.0, 1.5, -1.0, 1.0) + C("steel", 15.0, 28.0, 1.0, 0.1) + C("polymer", 9.0, 18.0, 1.2, 2.6)
                     + B("red", 12.0, 14.0, 1.0, 0.8, 1.6, r=1.6) + grip(8.6, -1.6, "wood", drop=3.4))
def multilauncher(): return (stock("polymer", 1.0, 9.0) + B("blued", 9.0, 13.0, 1.8, -1.4, 1.2) + C("blued", 13.0, 18.0, 3.2, -0.6) + C("steel", 18.0, 29.0, 1.6, 0.4)
                             + B("wood", 19.0, 22.0, 1.8, -2.2, -0.6) + grip(8.4, -1.4))
def muzi(): return uzi()

# small things: built about their own middle (f, r, z)
def knife(): return B("polymer", -2.6, 0.0, 0.6, -0.6, 0.6) + B("steel", 0.0, 0.5, 1.2, -0.4, 0.4) + prism("steel", 0.5, 5.0, block(0.8, -0.3, 0.3), block(0.15, -0.15, 0.15))
def pmag(): return B("blued", -1.0, 1.0, 0.8, -2.4, 2.0) + B("steel", -1.0, 1.0, 0.9, 2.0, 2.5)
def shell(): return C("red", -1.6, 1.4, 1.0) + C("steel", -2.2, -1.6, 1.05)
def grenade(): return C("green", -1.6, 1.6, 2.0) + B("steel", -0.6, 0.6, 0.6, 1.8, 3.0)
def mine(): return C("green", -0.8, 0.8, 3.0) + B("polymer", -0.8, 0.8, 1.6, 0.6, 1.8) + B("red", -0.4, 0.4, 0.4, 1.8, 2.3)
def medkit(): return B("white", -1.8, 1.8, 2.4, -1.4, 1.4) + B("red", -0.5, 0.5, 1.6, 1.4, 1.7, ch=0.1) + B("red", -1.4, 1.4, 0.6, 1.4, 1.7, ch=0.1)
def painkillers(): return C("orange", -1.6, 0.8, 1.2) + C("white", 0.8, 2.0, 1.3)
def inhaler(): return B("blued", -1.0, 1.0, 1.0, -2.2, 1.6) + B("white", 0.6, 2.4, 0.9, -2.2, -0.8)
def phone(): return B("polymer", -2.0, 2.0, 1.0, -0.6, 0.6) + B("glass", -1.4, 1.4, 0.6, 0.6, 0.8, ch=0.1)
def bottle(): return C("green", -3.0, 1.4, 1.5) + C("green", 1.4, 3.4, 0.6) + C("white", 3.4, 4.0, 0.7)
def item(): return B("steel", -1.6, 1.6, 1.6, -0.8, 0.8)

GUNS = dict(p89=gunart.p89, mk23=gunart.mk23, vp9=vp9, sw457=sw457, mk4sup=mk4sup, mk4unsup=mk4unsup, revolver=gunart.revolver, flaregun=flaregun, taser=taser,
            disruptor=disruptor, muzi=muzi, vector=vector, mp5=gunart.mp5, ak47=ak47, ar15=ar15, m4=gunart.m4, famas=famas, r700=gunart.r700, tranq=tranq,
            multilauncher=multilauncher, auto5=auto5, m4s90=m4s90, sawedoff=sawedoff)
GUNS["870"] = gunart.s870
PROPS = dict(knife=knife, mag=pmag, shell=shell, grenade=grenade, mine=mine, medkit=medkit, painkillers=painkillers, inhaler=inhaler, phone=phone, bottle=bottle, item=item)
GRIP = 10.4       # this far along the gun is the point the right hand holds

def mesh(tris, bone, origin):
    out = []
    # parts for the shader's creases: tris of one material run together
    for mat, a, b, c in tris:
        pts = [np.array((-p[0] * 1.1, -(p[1] - origin), p[2]), float) for p in (a, b, c)]
        n = np.cross(pts[1] - pts[0], pts[2] - pts[0]); L = np.linalg.norm(n)
        if L < 1e-9: continue
        out.append((mat, pts, n / L))
    # turn every normal away from the middle of its part (runs of one material that share corners)
    groups, seen = [], []
    for t in out:
        keys = {tuple(np.round(p, 2)) for p in t[1]}
        if seen and (keys & seen[-1]) and groups[-1][0][0] == t[0]: groups[-1].append(t); seen[-1] |= keys
        else: groups.append([t]); seen.append(set(keys))
    data = []
    for gi, g in enumerate(groups):
        mid = np.mean([p for t in g for p in t[1]], axis=0)
        for mat, pts, n in g:
            if n @ (np.mean(pts, axis=0) - mid) < 0: n = -n
            u = (MATS.index(mat) + 0.5) / len(MATS)
            for p in pts: data.append([*p, *n, u, 0.5, bone, 0, 0, 0, 1, 0, 0, 0, 40 + (MATS.index(mat))])
    return np.array(data, "<f4")

if __name__ == "__main__":
    OUTDIR.mkdir(parents=True, exist_ok=True)
    for name, fn in GUNS.items():
        (OUTDIR / f"{name}.bin").write_bytes(mesh(fn(), 21, GRIP).tobytes())
    for name, fn in PROPS.items():
        (OUTDIR / f"p_{name}.bin").write_bytes(mesh(fn(), 22, 0.0).tobytes())
    ramps = []
    for m in MATS:
        r = gunart.RAMPS.get(m) or {"red": [(30,10,18),(70,18,30),(120,30,40),(170,46,50),(214,80,70),(240,150,130)], "white": [(40,44,60),(90,96,110),(140,150,156),(190,198,196),(224,230,222),(255,255,255)],
              "green": [(10,20,16),(24,44,32),(42,70,46),(66,100,60),(98,136,78),(150,180,110)], "orange": [(50,22,10),(110,46,14),(170,80,20),(220,128,30),(250,180,60),(255,230,140)]}[m]
        ramps.append("{" + ",".join("{%d,%d,%d}" % tuple(c) for c in r[:5] if True) + "}")
    (OUTDIR / "held.lua").write_text("return {names = {%s}, ramps = {%s}, guns = {%s}, props = {%s}}\n" % (
        ",".join('"%s"' % m for m in MATS), ",".join(ramps), ",".join('"%s"' % n for n in GUNS), ",".join('"%s"' % n for n in PROPS)))
    print("guns", len(GUNS), "props", len(PROPS))
