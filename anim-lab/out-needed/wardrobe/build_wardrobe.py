"""Builds wardrobe.html, wardrobe.json and img/ from the extracted sprites.  Run:  python out/wardrobe/build_wardrobe.py
Portraits and painted art are read from the installed game (read only) if it is there.
notes.json (verdicts and notes from the page) is read and never written. --notes FILE reads another file instead."""
import os, sys, io, re, json, struct, zipfile, pathlib, colorsys, collections, html

HERE = pathlib.Path(__file__).resolve().parent
LAB = HERE.parents[1]
sys.path.insert(0, str(LAB)); sys.path.insert(1, str(HERE))
START = os.getcwd()
os.chdir(LAB)   # catalog.py uses paths relative to the lab folder
sys.dont_write_bytecode = True
import catalog
from PIL import Image, ImageDraw
import wardrobe_data as D
import notes_io

NOTES_FILE = pathlib.Path(START, sys.argv[sys.argv.index("--notes") + 1]) if "--notes" in sys.argv else HERE / "notes.json"
try:    # before anything is written: a damaged file stops the build instead of being ignored
    REVIEWS = notes_io.load(NOTES_FILE)
except ValueError as e:
    sys.exit(f"{NOTES_FILE} is damaged, nothing was built: {e}")

RAW = LAB / "raw"
IMG = HERE / "img"; IMG.mkdir(exist_ok=True)
EXE = pathlib.Path(r"C:\Program Files (x86)\Steam\steamapps\common\Intravenous 3 Borderline\intravenous3_borderline.exe")

catalog.RAW = RAW
cat = catalog.load()
ANIM = {a: (s, f) for s, d in cat.items() for a, f in d.items()}
SHEET = {s: Image.open(RAW / f"textures__spritesheets__{s}.png").convert("RGBA") for s in cat}

ART = {}
if EXE.exists():
    data = EXE.read_bytes(); e = data.rfind(b"PK\x05\x06"); size, off = struct.unpack_from("<II", data, e + 12)
    z = zipfile.ZipFile(io.BytesIO(data[e - size - off:]))
    for s in ("bs_portraits", "bs_main_menu"):
        im = Image.open(io.BytesIO(z.read(f"textures/spritesheets/{s}.png"))).convert("RGBA")
        for line in z.read(f"textures/spritesheets/{s}.txt").decode().splitlines():
            m = catalog.LINE.match(line)
            if m:
                x, y, w, h = map(int, m.groups()[1:]); ART[m.group(1)] = im.crop((x, y, x + w, y + h))

SKIN = [(217,184,136), (196,158,115), (180,118,89), (155,71,79), (97,44,68)]
def hx(c): return "#%02x%02x%02x" % tuple(c[:3])
def rgb(h): return tuple(int(h[i:i+2], 16) for i in (0, 2, 4))
def lum(c): return .21*c[0] + .71*c[1] + .08*c[2]
def big(im, k): return im.resize((im.width*k, im.height*k), Image.NEAREST)
def slug(s): return re.sub(r"[^a-z0-9]+", "-", s.lower()).strip("-")

def frame(anim, pick=None):
    if anim not in ANIM: return None
    s, f = ANIM[anim]
    if pick is None:
        pick = max(f) if ("death" in anim) else min(f)
    x, y, w, h = f[pick]
    return SHEET[s].crop((x, y, x + w, y + h))

def region_box(im, region):
    w, h = im.size
    return {"full": (0, 0, w, h), "head": (0, 0, w, 9), "torso": (0, 7, w, 24), "legs": (0, 23, w, 34),
            "feet": (0, h - 10, w, h), "ihead": (max(0, w//2 - 7), 0, min(w, w//2 + 7), min(h, 16)),
            "front": (0, 0, w, h), "torso_b": (0, h - 26, w, h - 6), "legs_b": (0, 4, w, h - 24),
            "bedhead": (0, 0, w, 20), "chest": (w//2 - 9, h - 22, w//2 + 9, h - 8),
            "arm": (0, h - 26, 17, h - 8), "tips": (0, 0, w, 14)}[region]

def save(im, name):
    im.save(IMG / name); return "img/" + name

# ------------------------------------------------------------ all pixels of a character (to verify ramps)
def pixels(prefix):
    out = collections.Counter()
    for a, (s, f) in ANIM.items():
        if a == prefix or a.startswith(prefix + "_"):
            for x, y, w, h in f.values():
                out.update(p[:3] for p in SHEET[s].crop((x, y, x+w, y+h)).get_flattened_data() if p[3] > 200)
    return out

# ------------------------------------------------------------ colourways and items
problems = []
wearers = collections.defaultdict(list)
for cid, group, gname, plain, items, body, note in D.CHARS:
    for key in items:
        assert key in D.COL, (cid, key)
        wearers[key].append(cid)

colourways = {}
for key, (ramp, anim, region) in D.COL.items():
    item, cname = key
    assert item in D.ITEMS, item
    name = slug(f"item-{item}-{cname}")
    ent = {"colourway": cname, "wearers": wearers.get(key, []), "source": anim}
    if anim.startswith("portrait_"):
        im = ART.get(anim)
        ent["ramp"] = []; ent["image"] = save(big(im, 3), name + ".png") if im else None
        ent["colour_note"] = "Painted portrait only: many blended shades, no sprite ramp."
    else:
        im = frame(anim)
        assert im is not None, anim
        box = region_box(im, region)
        if not ramp:   # skin-independent automatic ramp (Steve's hair)
            c = collections.Counter(p[:3] for p in im.crop((im.width//2-4, 0, im.width//2+4, im.height)).get_flattened_data()
                                    if p[3] > 200 and max(p[:3]) > 12 and p[:3] not in SKIN)
            ramp = ["%02x%02x%02x" % k for k, v in c.most_common(5)]
        owner = "gideon" if anim == "gideon_hospital_bed" else anim.split("_")[0]
        if anim.startswith("civ_"): owner = "civ"
        have = pixels(owner)
        bad = [h for h in ramp if rgb(h) not in have]
        if bad: problems.append((key, anim, bad))
        ramp = sorted((h for h in ramp if rgb(h) in have), key=lambda h: lum(rgb(h)))
        ent["ramp"] = ["#" + h for h in ramp]
        ctx = big(im, 5); d = ImageDraw.Draw(ctx)
        if region not in ("full", "front"):
            d.rectangle([box[0]*5, box[1]*5, box[2]*5 - 1, box[3]*5 - 1], outline=(255, 230, 0, 255))
        crop = big(im.crop(box), 9)
        pad = 12
        out = Image.new("RGBA", (ctx.width + pad + crop.width, max(ctx.height, crop.height)), (0, 0, 0, 0))
        out.alpha_composite(ctx, (0, 0)); out.alpha_composite(crop, (ctx.width + pad, 0))
        ent["image"] = save(out, name + ".png")
    colourways.setdefault(item, []).append(ent)

unused = [k for k in D.COL if not wearers.get(k)]
items = {}
for iid, (catg, name, conf, alts, note) in D.ITEMS.items():
    cw = colourways.get(iid, [])
    items[iid] = {"category": catg, "guess_A": name, "confidence": conf,
                  "alternatives": [{"guess": g, "confidence": p} for g, p in alts], "note": note,
                  "wearers": sorted({w for c in cw for w in c["wearers"]}), "colourways": cw}

# ------------------------------------------------------------ characters
chars = []
for cid, group, gname, plain, its, body, note in D.CHARS:
    p = D.PREFIX.get(cid, cid)
    names = [s.format(p=p) for s in D.SHOTS] + D.EXTRA_SHOTS.get(cid, [])
    if cid.startswith("civ_"): names = [cid]
    if cid == "steve_masked": names = [n for n in names]
    shots, seen = [], set()
    for a in names:
        if a in ANIM and a not in seen:
            seen.add(a)
            im = frame(a)
            shots.append({"animation": a, "image": save(big(im, 6), slug(f"char-{cid}-{a}") + ".png")})
    for pt in D.PORTRAITS.get(cid, []):
        if pt in ART: shots.append({"animation": pt, "image": save(big(ART[pt], 2), slug(f"char-{cid}-{pt}") + ".png")})
    assert shots, cid
    chars.append({"id": cid, "group": group, "in_game_name": gname, "plain_name": plain, "body": body,
                  "items": [{"item": i, "colourway": c} for i, c in its], "note": note, "pictures": shots})

art = []
for title, sheet, key, note in D.ART:
    if key in ART:
        im = ART[key]
        k = 2 if im.width < 100 else 1
        art.append({"title": title, "sheet": sheet, "name": key, "note": note, "image": save(big(im, k), slug("art-" + key) + ".png")})

# ------------------------------------------------------------ skin tones: the game's hue-shift shader, redone here
TONES = [("Default", None), ("Black", (32, 90, 25)), ("Dark", (32, 38, 50)), ("Yellow", (45, 100, 100)), ("Pale", (66, 30, 100))]
def shade(c, tone):
    if tone is None: return c
    r, g, b = (v/255 for v in c)
    h, s, v = colorsys.rgb_to_hsv(r, g, b)
    boost = max(1.0, 1.0 + .21*r + .71*g + .08*b)
    s, v = s*boost*tone[1]/100, v*boost*tone[2]/100
    th = tone[0]/360
    out = []
    for off in (1.0, 2/3, 1/3):
        p = abs(((th + off) % 1.0)*6 - 3)
        t = min(max(p - 1, 0), 1)
        out.append(round(min(max(v*(1 + (t - 1)*s), 0), 1)*255))
    return tuple(out)

def recolour(im, tone):
    out = im.copy(); px = out.load()
    for y in range(out.height):
        for x in range(out.width):
            p = px[x, y]
            if p[:3] in SKIN: px[x, y] = shade(p[:3], tone) + (p[3],)
    return out

sample = frame("bandit1_death_4")
skins = []
for i, (name, tone) in enumerate(TONES, 1):
    skins.append({"id": i, "name": name, "hsv_multiplier": tone, "ramp": [hx(shade(c, tone)) for c in SKIN][::-1],
                  "image": save(big(recolour(sample, tone), 6), slug("skin-" + name) + ".png"),
                  "who": "Every sprite that uses the standard skin pixels (all except Baldie)." if tone is None else
                         ("Placed on a few goons in the prologue maps (bandit3, bandit4 x2, truck)." if name == "Black" else
                          "Selectable per goon in the map editor; not placed in the four shipped prologue maps.")})
bald = pixels("baldie")
skins.append({"id": None, "name": "Baldie's warm tan (fixed in his sprite)", "hsv_multiplier": None,
              "ramp": [hx(c) for c in sorted([(92,50,43), (147,83,48), (175,117,74), (191,159,99)], key=lum) if c in bald],
              "image": save(big(frame("baldie_death", min(ANIM["baldie_death"][1])), 6), "skin-baldie.png"), "who": "Baldie only."})

hair = []
for item in ("hair_short", "hair_crop", "hair_ring", "beard", "moustache"):
    for c in items[item]["colourways"]:
        hair.append({"style": items[item]["guess_A"], "item": item, "colour": c["colourway"], "ramp": c["ramp"],
                     "image": c["image"], "who": c["wearers"], "confidence": items[item]["confidence"]})

# ------------------------------------------------------------ build check: one body shape?
def mask(a): return [p[3] > 200 for p in frame(a).get_flattened_data()]
same_build = []
for p in ["bandit2", "bandit3", "bandit4", "police", "motor", "bodyg", "truck", "merc", "gideon", "player", "sean", "ped2", "chef"]:
    a, b = frame("bandit1_death_3"), frame(p + "_death_3")
    if b is None: continue
    W, H = max(a.width, b.width), max(a.height, b.height)
    def m(im):
        c = Image.new("L", (W, H), 0); c.paste(im.getchannel("A").point(lambda v: 255 if v > 200 else 0), (0, 0)); return [v > 0 for v in c.get_flattened_data()]
    x, y = m(a), m(b)
    same_build.append((p, round(100*sum(i and j for i, j in zip(x, y))/sum(i or j for i, j in zip(x, y)))))

registered = ["bandit1","bandit2","bandit3","bandit4","police","motor","bodyg","truck","merc","ped1","ped2","ped3","ped4","chef","dj"]
summary = {
    "character_types": len(registered) + 1 + 5 + 3,   # + background civilian, baldie/carpenter/dave/pablo/brother, steve/sean/gideon
    "catalogued_looks": len(chars),
    "player_sprite_variants": sum(c["group"] == "player" for c in chars),
    "art_only_looks": len(art),
    "items": len(items),
    "colourways": sum(len(v["colourways"]) for v in items.values()),
}

NOTES = [
 "In game, a goon's visual has no display name of its own: the map editor lists the ids shown here (bandit1, motor, ...). The plain names are mine.",
 "Walking legs are a separate two-blob layer borrowed from another character: bandit1/2 use bandit1's brown legs; police, biker, bodyguard, trucker, mercenary, Gideon, civilians use bandit3's maroon legs; Sean uses the player's teal ones. So their walking legs do not match their lying-down trousers.",
 "No sprite layers exist for armour, plates, helmets or night-vision goggles; only ground items and HUD icons.",
 "plyhair is not a hair overlay: it is a full unmasked torso for Steve.",
 "Props seen but not counted as clothing: the cook's knife, the newspaper (civ_sit_3-5), Steve's phone (plyhair), weapons.",
 "Death poses are shared templates recoloured, so footwear and trouser shapes are identical between most goons; a few later death poses (6-8) reuse another character's shoe colour.",
]

# ------------------------------------------------------------ verdicts and notes
used_keys = set()
def review(kind, ident, target):
    key = f"{kind}:{ident}"
    notes_io.check_entry(key, "", "")
    used_keys.add(key)
    e = REVIEWS.get(key, {})
    target["review_key"] = key
    target["verdict"] = e.get("verdict", "")
    target["note_from_user"] = e.get("note", "")
    target["confirmed"] = target["verdict"] == "sure"
    target["optional"] = kind == "item" and ident in D.OPTIONAL
    target["skipped"] = target["verdict"] == "skip" and not target["optional"]

for iid, it in items.items(): review("item", iid, it)
for c in chars: review("look", c["id"], c)
for a in art: review("art", slug(a["name"]).replace("-", "_"), a)
for c in chars:
    for x in c["items"]:
        x["skipped"] = items[x["item"]]["skipped"]
        x["confirmed"] = items[x["item"]]["confirmed"]
hair = [x for x in hair if not items[x["item"]]["skipped"]]

reviewed = list(items.values()) + chars + art
review_summary = {
    "counts": {label: sum(t["verdict"] == v for t in reviewed) for v, label in notes_io.VERDICTS.items()},
    "body_items": [i for i, t in items.items() if not t["skipped"]],
    "body_looks": [c["id"] for c in chars if not c["skipped"]],
    "skipped_items": [i for i, t in items.items() if t["skipped"]],
    "skipped_looks": [c["id"] for c in chars if c["skipped"]] + [a["name"] for a in art if a["skipped"]],
    "redo": [t["review_key"] for t in reviewed if t["verdict"] == "wrong"],
    "notes_without_entry": {k: v for k, v in REVIEWS.items() if k not in used_keys},
}

doc = {"review": review_summary, "summary": summary, "characters": chars, "items": items,
       "body": {"skin_tones": skins, "skin_source": "game/actors/goon.lua registerSkinColor + game/shaders/actor_hueshift.lua",
                "hair": hair, "build": {"note": "One shared body. Outline overlap with bandit1 in death pose 3, percent (hats and hair change it slightly).", "overlap": dict(same_build)}},
       "art_only": art, "registered_without_sprites": [{"id": a, "note": b} for a, b in D.NO_SPRITES], "notes": NOTES}
(HERE / "wardrobe.json").write_text(json.dumps(doc, indent=1), encoding="utf-8")

# ------------------------------------------------------------ html
E = html.escape
def sw(ramp):
    return "".join(f'<span class="sw"><i style="background:{h}"></i><code>{h}</code></span>' for h in ramp)
def img(src, alt=""):
    return f'<img src="{E(src)}" alt="{E(alt)}" title="{E(alt)}">' if src else ""
cname = {c["id"]: c["plain_name"] for c in chars}
def who(ids): return ", ".join(f'<a href="#c-{i}">{E(cname[i])}</a>' for i in ids)
def box(t):
    options = "".join(f'<option value="{v}">{E("none" if not v else label)}</option>' for v, label in notes_io.VERDICTS.items())
    return (f'<div class="review" data-key="{t["review_key"]}"><label>Verdict <select>{options}</select></label>'
            f'<textarea rows="1" maxlength="{notes_io.MAX_NOTE}" placeholder="Note, e.g. what this really is"></textarea>'
            '<span class="badge">confirmed</span></div>')
def card(t, attrs, body):
    return f'<div class="card" data-verdict="{t["verdict"] or "none"}" {attrs}>{body}{box(t)}</div>'
def skipped_section(what, cards):
    if not cards: return ""
    return (f'<details class="skipped"><summary>Skipped for now: {len(cards)} {what} (left out of the body)</summary>'
            + "".join(cards) + "</details>")
def tag(x):
    it = items[x["item"]]
    cls = "tag skip" if x["skipped"] else "tag"
    sure = "skipped" if x["skipped"] else "confirmed" if x["confirmed"] else f'{it["confidence"]}%'
    return f'<a class="{cls}" href="#i-{x["item"]}">{E(it["guess_A"])} <span class="muted">({E(x["colourway"])}, {sure})</span></a>'

h = ['<!doctype html><meta charset="utf-8"><title>Intravenous 3 wardrobe</title><style>',
 'body{background:#2b2b31;color:#e6e6e6;font:14px/1.45 system-ui,Segoe UI,sans-serif;margin:0 24px 60px}',
 'a{color:#8fc1ff;text-decoration:none}h1{margin:18px 0 4px}h2{border-bottom:2px solid #555;padding-bottom:4px;margin-top:40px}',
 'nav{position:sticky;top:0;background:#2b2b31;padding:8px 0;border-bottom:1px solid #444;z-index:2}nav a{margin-right:18px}',
 '.card{background:#3a3a42;border-radius:8px;padding:12px 16px;margin:12px 0}.pics{display:flex;flex-wrap:wrap;gap:10px;align-items:flex-end;background:#73737c;border-radius:6px;padding:10px}',
 'img{image-rendering:pixelated;max-width:100%}.tag{display:inline-block;background:#4a4a55;border-radius:4px;padding:2px 8px;margin:3px 4px 0 0}',
 '.sw{display:inline-block;margin:2px 8px 2px 0}.sw i{display:inline-block;width:22px;height:22px;border:1px solid #888;vertical-align:middle;margin-right:4px}',
 '.cw{display:flex;gap:14px;align-items:center;flex-wrap:wrap;margin-top:8px;border-top:1px solid #4c4c55;padding-top:8px}.cw .p{background:#73737c;padding:6px;border-radius:6px;flex:0 0 auto}.cw .p img{max-width:none;display:block}',
 '.conf{color:#ffd86b}.muted{color:#b5b5bd}h3{margin:0 0 4px}code{font-size:12px}',
 '[hidden]{display:none!important}.card{border-left:6px solid transparent}.card[data-verdict=sure]{border-color:#4cc26a}.card[data-verdict=probably]{border-color:#a9c94f}',
 '.card[data-verdict=wrong]{border-color:#e5534b}.card[data-verdict=skip]{border-color:#888}',
 '.review{display:flex;gap:10px;align-items:flex-start;flex-wrap:wrap;margin-top:10px;border-top:1px dashed #66666f;padding-top:8px}.review textarea{flex:1;min-width:240px;resize:vertical}',
 '.review textarea,.review select,#copy-box{background:#25252a;color:#eee;border:1px solid #666;border-radius:4px;padding:4px;font:inherit}',
 '.badge{display:none;background:#2f7d45;border-radius:4px;padding:2px 8px}.card[data-verdict=sure] .badge{display:inline}.tag.skip{opacity:.5;text-decoration:line-through}',
 '.filters{margin-top:6px}.filters button{background:#44444d;color:#eee;border:1px solid #666;border-radius:4px;padding:3px 10px;margin-right:6px;cursor:pointer}.filters button.on{background:#3b6ea8}',
 '#save-status.good{color:#8fe0a0}#save-status.bad{color:#fff;background:#a3352e;border-radius:4px;padding:2px 8px;display:inline-block}',
 'details.skipped{margin:14px 0}details.skipped>summary{cursor:pointer;color:#b5b5bd}#copy-box{width:100%;height:120px}</style>',
 '<h1>Intravenous 3: characters, clothing and bodies</h1>',
 f'<p class="muted">{summary["character_types"]} character types, {summary["catalogued_looks"]} looks ({summary["player_sprite_variants"]} player sprite variants), '
 f'{summary["items"]} items in {summary["colourways"]} colourways. Local game art: do not share or commit.</p>',
 '<nav><a href="#chars">A. Characters</a><a href="#items">B. Clothing items</a><a href="#body">C. Body</a><a href="#other">Art and gaps</a>',
 '<div class="filters">Show: ' + "".join(f'<button type="button" data-filter="{f}">{t} <b></b></button>' for f, t in
     [("all", "all"), ("none", "only unreviewed"), ("sure", "sure"), ("probably", "probably"), ("wrong", "wrong, redo"), ("skip", "skip for now")])
     + '<span class="muted" id="note-count"></span></div>',
 '<div><span id="save-status"></span> <span id="offline-tools" hidden><button type="button" id="copy-notes">Copy notes</button> '
 '<button type="button" id="download-notes">Download notes.json</button></span></div><textarea id="copy-box" hidden></textarea></nav>',
 '<noscript><p>Verdicts and notes need JavaScript; nothing is saved without it.</p></noscript>',
 '<ul class="extra">' + "".join(f"<li>{E(n)}</li>" for n in NOTES) + "</ul>",
 '<h2 id="chars">A. Characters</h2>']
for grp, title in [("player", "Player characters"), ("goon", "Goons"), ("civilian", "Civilians"), ("story", "Story characters"), ("background civilian", "Background civilians (seated / standing, torso only)")]:
    h.append(f"<h2>{title}</h2>")
    later = []
    for c in [c for c in chars if c["group"] == grp]:
        b = c["body"]
        out = card(c, f'id="c-{c["id"]}"', f'<h3>{E(c["plain_name"])}</h3><div class="muted">In game: <code>{E(c["in_game_name"])}</code></div><div class="pics">'
                   + "".join(img(s["image"], s["animation"]) for s in c["pictures"]) + "</div><div>"
                   + "".join(tag(x) for x in c["items"])
                   + f'</div><div class="muted">Skin: {E(b["skin"])}. Hair: {E(b["hair"])}. Facial hair: {E(b["facial_hair"])}. Build: {E(b["build"])}.</div>'
                   + (f'<div class="muted">{E(c["note"])}</div>' if c["note"] else ""))
        (later if c["skipped"] else h).append(out)
    h.append(skipped_section("looks", later))
h.append('<h2 id="items">B. Clothing items</h2><p class="muted">Each crop: the sprite with the sampled area outlined, then that area enlarged.</p>')
for catg, title in [("head", "Headwear and face"), ("hair", "Hair and facial hair"), ("torso", "Upper body"), ("hands", "Hands"), ("legs", "Legs"), ("feet", "Feet")]:
    h.append(f"<h2>{title}</h2>")
    later = []
    for iid, it in items.items():
        if it["category"] != catg: continue
        alts = "".join(f' &middot; {"BC"[n]}: {E(a["guess"])} <span class="conf">{a["confidence"]}%</span>' for n, a in enumerate(it["alternatives"][:2]))
        out = (f'<h3>{E(it["guess_A"])} <code class="muted">{iid}</code></h3><div>A: {E(it["guess_A"])} <span class="conf">{it["confidence"]}%</span>{alts}</div>'
               + (f'<div class="muted">{E(it["note"])}</div>' if it["note"] else ""))
        for cw in it["colourways"]:
            out += f'<div class="cw"><span class="p">{img(cw["image"], cw["source"])}</span><div><b>{E(cw["colourway"])}</b><br>{sw(cw["ramp"]) or E(cw.get("colour_note", ""))}<br>Worn by: {who(cw["wearers"])}</div></div>'
        (later if it["skipped"] else h).append(card(it, f'id="i-{iid}"', out))
    h.append(skipped_section("items", later))
h.append('<div class="extra"><h2 id="body">C. Body</h2><h3>Skin tones</h3><p class="muted">The game has one skin ramp of five shades and recolours it in a shader. The other four ramps below are computed with the same maths (not compared against the running game).</p>')
for s in skins:
    h.append(f'<div class="card cw"><span class="p">{img(s["image"], s["name"])}</span><div><b>{E(s["name"])}</b><br>{sw(s["ramp"])}<br>{E(s["who"])}</div></div>')
h.append("<h3>Hair and facial hair</h3>")
for x in hair:
    h.append(f'<div class="card cw"><span class="p">{img(x["image"])}</span><div><b>{E(x["style"])}</b>: {E(x["colour"])} <span class="conf">{x["confidence"]}%</span><br>{sw(x["ramp"]) or "painted portrait, no sprite ramp"}<br>{who(x["who"])}</div></div>')
h.append('<div class="card">Bald: ' + who([c["id"] for c in chars if c["body"]["hair"].startswith("bald")]) + "</div>")
h.append('<h3>Build</h3><div class="card">All goons, civilians and player characters share one body outline (Baldie is drawn a bit larger). Outline overlap with bandit1, same death pose: '
         + ", ".join(f"{a} {b}%" for a, b in same_build) + "</div>")
h.append('</div><h2 id="other">Painted art (no sprite)</h2>')
later = []
for a in art:
    out = card(a, "", f'<div class="cw"><span class="p">{img(a["image"], a["name"])}</span><div><b>{E(a["title"])}</b><br>{E(a["note"])}</div></div>')
    (later if a["skipped"] else h).append(out)
h.append(skipped_section("art looks", later))
h.append('<div class="extra"><h2>Defined by the game but not drawable</h2><ul>' + "".join(f"<li><code>{E(a)}</code>: {E(b)}</li>" for a, b in D.NO_SPRITES) + "</ul></div>")
if review_summary["notes_without_entry"]:
    h.append("<h2>Notes whose entry no longer exists (kept in notes.json)</h2><ul>" + "".join(
        f'<li><code>{E(k)}</code>: {E(notes_io.VERDICTS[v.get("verdict", "")])}. {E(v.get("note", ""))}</li>'
        for k, v in review_summary["notes_without_entry"].items()) + "</ul>")
snapshot = json.dumps(REVIEWS).replace("<", "\\u003c")
h.append(f'<script type="application/json" id="notes-snapshot">{snapshot}</script>')
h.append("<script>" + (HERE / "notes_page.js").read_text(encoding="utf-8") + "</script>")
(HERE / "wardrobe.html").write_text("".join(h), encoding="utf-8")

print(summary)
print("review:", review_summary["counts"])
print("ramp values not found in wearer's frames:", problems)
print("colourways without wearer:", unused)
print("build overlap:", same_build)
