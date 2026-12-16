"""Contact sheets of the game's own weapon art (into ref/, local only)."""
import re
from PIL import Image, ImageDraw
from lib import *
NAMES = dict(p89=("p89","p89","p89","p89"), mk23=("mk23","mk23","mk23","mk23"), vp9=("vp9","vp9","vp9","vp9"), sw457=("sw457s","sw457s","sw457","sw457s"),
    mk4sup=("mk4","mk4_suppressed","mk4sup","mk4"), mk4unsup=("mk4","mk4","mk4unsup","mk4"), revolver=("revolver","44magnum_revolver","revolver",None),
    flaregun=("flaregun","flaregun","flaregun",None), taser=("taser","taser","taser",None), disruptor=("disruptor","disruptor","disruptor",None),
    muzi=("muzi","mini_uzi","uzi",None), vector=(None,"vector_10mm",None,"vector"), mp5=("mp5","mp5","mp5","mp5"), ak47=("ak103","ak103","ak","ak103"),
    ar15=("ar15",None,None,"ar15"), m4=("m4","m4","m4","m4"), famas=("famas","famas","famas","famas"), r700=("r700","r700","r700",None),
    tranq=("tranq_rifle","tranq_rifle","tranq",None), multilauncher=("multilauncher","multilauncher","multilauncher",None),
    auto5=("auto5","auto5","auto5","auto5"), m4s90=("m1014","m1014","m4s90","m1014"), sawedoff=("sawnoff","sawnoff","sawedoff",None))
NAMES["870"] = ("r870","remington870","870",None)
ui, obj, act = atlas("bs_ui"), atlas("bs_objects"), {s: atlas(s) for s in SHEETS}
def icon(n):
    a, _, _, m = NAMES[n]
    for key in ((f"hud_wep_{a}_idle" if a else None), (f"{m}_mods_1" if m else None)):
        if key in ui: return crop("bs_ui", ui[key])
def world(n, sup=False):
    w = NAMES[n][1]
    key = f"world_{w}" + ("_suppressed" if sup else "")
    if key in obj: return crop("bs_objects", obj[key])
def held(n, who=("player", "sean", "gideon"), anim="idle"):
    h = NAMES[n][2]
    if not h: return None
    for p in who:
        for s in SHEETS:
            for k in (f"{p}_{h}_{anim}_1", f"{p}_{h}_{anim}_breathe_1"):
                if k in act[s]: return crop(s, act[s][k])
def sheet(order, path, k=5):
    cw = [90 * k, 45 * k, 50 * k]; rh = 40 * k
    out = Image.new("RGBA", (sum(cw), rh * len(order)), (100, 102, 110, 255)); d = ImageDraw.Draw(out)
    for i, n in enumerate(order):
        x = 0
        for j, im in enumerate((icon(n), world(n), held(n))):
            if im is not None:
                im = im.resize((im.width * k, im.height * k), Image.NEAREST); out.alpha_composite(im, (x + 2, i * rh + 2))
            x += cw[j]
        d.text((4, i * rh + 2), n, fill=(255, 255, 0, 255))
    out.save(path)
if __name__ == "__main__":
    ns = list(NAMES)
    for i in range(0, len(ns), 6): sheet(ns[i:i+6], REF / f"sheet{i//6}.png")
