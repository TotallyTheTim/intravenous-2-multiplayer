"""Who wears what, in which colours. The item lists and sprite-checked ramps come from out/wardrobe/wardrobe_data.py and the
user's verdicts from out/wardrobe/notes.json (both only read): a "skip for now" item is not put on."""
import sys, pathlib
sys.dont_write_bytecode = True
LAB = pathlib.Path(__file__).resolve().parent.parent
sys.path[:0] = [str(LAB / "fit"), str(LAB / "out" / "wardrobe")]
import wardrobe_data as D, notes_io
import wardrobe_lib as L

GOONS = ["bandit1", "bandit2", "bandit3", "bandit4", "police", "motor", "bodyg", "truck", "merc", "gideon"]
CIVILIANS = ["ped1", "ped2", "ped3", "ped4", "chef", "dj"]
KNOCKED = {"bandit2": (2, 6, 7), "truck": (2, 7), "merc": (1, 2, 7), "dj": (2,), "ped1": (1, 2, 3), "chef": (2,)}    # deaths without the hat
WALK_LEGS = {"bandit1": "bandit1_legs_walk", "bandit2": "bandit1_legs_walk"}                                          # others: bandit3's
# what the items do not say: hair under a hat (seen when it is off), skin tone
BODY = {"merc": dict(hair="hair_crop", colour="1e1921 2b252f 352e3f"), "dj": dict(hair="hair_short", colour="1e1921 3a2425 553333"),
        "ped1": dict(hair="hair_short", colour="1e1921 3a2425 553333")}
SKIN_RAMP = "612c44 9b474f b47659 c49e73 d9b888"
SHOES = ("boots", "dress_shoes", "sneakers", "kitchen_shoes")

PRIMARY = {**{i: "hat" for i in ("balaclava", "beanie", "chef_hat", "cap_brim", "hair_ginger")},
           **{i: "hair" for i in ("hair_short", "hair_crop", "hair_ring", "beard", "moustache")},
           **{i: "top" for i in ("shirt_open", "tshirt", "uniform_shirt", "tank_top", "biker_jacket", "track_jacket", "suit_jacket", "casual_jacket", "field_shirt", "hospital_gown")},
           **{i: "legs" for i in ("trousers", "jeans", "combat_trousers", "suit_trousers", "track_bottoms", "shorts")},
           **{i: "boot" for i in SHOES}, **{i: "shirt" for i in ("dress_shirt", "apron", "socks")},
           **{i: "trim" for i in ("headphones", "sunglasses", "earpiece", "badge", "glasses_round")},
           "plate_carrier": "vest", "hood_collar": "hood", "gloves": "glove", "sleeve_cuffs": "cuff", "tie": "accent", "bandage": "shirt"}
# colourways with more than one cloth: the ramp of the catalogue split over the slots
SPLIT = {
    ("biker_jacket", "black, red panels"): dict(top="1e1921 2a252d 352f38", panel="3c0d12 5c161d 881f1f"),
    ("track_jacket", "maroon, lilac stripes"): dict(top="1e1921 490b37 8f0036", panel="514666 8d7dad"),
    ("track_bottoms", "maroon, lilac stripes"): dict(legs="1e1921 490b37 8f0036", panel="514666 8d7dad"),
    ("uniform_shirt", "navy"): dict(top="1e1921 2b2f41 363b52", panel="2b2f41 363b52", dark="1e1921"),
    ("badge", "silver + orange"): dict(trim="9e9eb7 dedeeb", accent="ca5f22"),
    ("dress_shirt", "white"): dict(shirt="61617c 9d9db2 b2b2c5", dark="1e1921 222034"),
    ("hair_ginger", "ginger / straw"): dict(hat="5c222f 97442f ad722c", accent="ad722c b3ac5c"),
    ("tshirt", "green, two tone"): dict(top="0f4944 629860"),
}

def skipped():
    entries = notes_io.load(LAB / "out" / "wardrobe" / "notes.json")
    return {k[5:] for k, v in entries.items() if k.startswith("item:") and v.get("verdict") == "skip" and k[5:] not in L.OPTIONAL}

def look(cid):
    """dict(items=[(item, colourway)], ramps={slot: [hex]}, knocked=(deaths,), name=plain name)."""
    row = next(c for c in D.CHARS if c[0] == cid)
    skip = skipped()
    items = [(i, c) for i, c in row[4] if i not in skip]
    ramps = {"skin": SKIN_RAMP, "dark": "1e1921"}
    for key in items:
        if key in SPLIT: ramps.update(SPLIT[key]); continue
        ramps[PRIMARY[key[0]]] = " ".join(D.COL[key][0])
    if cid in BODY:
        items.append((BODY[cid]["hair"], "under the hat")); ramps["hair"] = BODY[cid]["colour"]
    feet = next((ramps["boot"].split() for i, _ in items if i in SHOES), None)
    if feet: ramps["sole"] = " ".join(feet[:2])                                       # the shoe's own dark shades: no grey heels
    return dict(id=cid, name=row[3], items=items, ramps={k: v.split() for k, v in ramps.items()}, knocked=KNOCKED.get(cid, ()))
