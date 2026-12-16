"""outfits.lua and the per-outfit colour table, generated: swarm/colour/results.json (read only) + the colour overrides in
studio/garments/*.json. Nothing is edited by hand, and rerunning colour_fit.py cannot lose an override.

    python -B studio/look.py                     what the garments change, compared with the fitted results
    python -B studio/look.py --test              no overrides = byte for byte the colour_fit output; override rules
    python -B studio/look.py --out PATH [--only hoodie,cap] [--force]    write outfits.lua

In a garment spec (all optional):
    "wearers": ["gideon", "merc"],
    "colors": {
        "hood":   {"ramp": ["1e1921", "372f32"], "cuts": [0.2], "cutsDown": [0.3], "amp": 1.0},    every wearer
        "gideon": {"hood": {"ramp": [...]}, "rim": 0.11}                                          one wearer, on top
    }
ramp: 1-5 colours, dark to light ("rrggbb" or [r,g,b]); cuts: up to 4 shade limits, standing; cutsDown: lying (left out
with cuts given = same as cuts); amp: strength of the painted pattern, baked into the .bin by the builder; rim: per outfit.
A slot's colours apply to everything of that slot on the outfit, not only to this garment.

From Python: looks(specs) = what the game gets per outfit, table(specs) = results.json with overrides (for the builder),
generate(specs) = the bytes of outfits.lua, write(path, specs). specs: None = all of studio/garments, [] = none, or a list
of garment names and/or spec dicts (unsaved edits)."""
import copy, hashlib, json, math, os, pathlib, sys

HERE = pathlib.Path(__file__).resolve().parent; LAB = HERE.parent
RESULTS = LAB / "swarm" / "colour" / "results.json"
FITTED = LAB / "swarm" / "colour" / "data" / "outfits" / "outfits.lua"      # colour_fit's own file, for the test
GARMENTS = HERE / "garments"
WRITTEN = LAB / "out" / "studio" / "look" / "written.json"                  # what write() has produced, to spot hand edits
SLOTS = "skin hair hat top dark legs boot sole panel shirt vest glove cuff accent trim hood".split()

def specs_of(specs=None):
    """[(garment name, spec)]."""
    if specs is None: specs = sorted(p.stem for p in GARMENTS.glob("*.json"))
    out = []
    for s in specs:
        if isinstance(s, str): out.append((s, json.loads((GARMENTS / f"{s}.json").read_text(encoding="utf-8"))))
        else: out.append((s.get("name", "unsaved"), s))
    return out

def _colour(c):
    if isinstance(c, str): c = list(bytes.fromhex(c.lstrip("#")))
    if len(c) != 3 or not all(0 <= v <= 255 for v in c): raise ValueError(f"not a colour: {c}")
    return [float(math.floor(v)) for v in c]

def _five(values, what, most, pad=None):
    if not isinstance(values, list) or not 1 <= len(values) <= most: raise ValueError(f"{what}: 1 to {most} values, got {values}")
    return values + [values[-1] if pad is None else pad] * (most - len(values))

def overrides(specs, outfits):
    """{(outfit, slot or None, field): value}; two garments that disagree are an error, not a silent winner."""
    got = {}
    for name, spec in specs_of(specs):
        colors = spec.get("colors") or {}
        if not colors: continue
        wearers = spec.get("wearers") or []
        bad = [w for w in wearers if w not in outfits] + [k for k in colors if k not in SLOTS and k not in wearers]
        if bad or not wearers: raise ValueError(f"{name}: unknown outfit or slot {bad}, wearers {wearers}")
        for wearer in wearers:
            merged = {(slot, f): v for slot, entry in colors.items() if slot in SLOTS for f, v in entry.items()}
            for key, entry in colors.get(wearer, {}).items():
                if key == "rim": merged[None, "rim"] = entry
                elif key in SLOTS: merged.update({(key, f): v for f, v in entry.items()})
                else: raise ValueError(f"{name}: colors.{wearer}.{key} is not a slot or 'rim'")
            # "cuts" alone means standing and lying
            for slot, f in list(merged):
                if f == "cuts" and (slot, "cutsDown") not in merged: merged[slot, "cutsDown"] = merged[slot, "cuts"]
            for (slot, f), v in merged.items():
                if f == "ramp": v = [_colour(c) for c in _five(v, f"{name} {slot} ramp", 5)]
                elif f in ("cuts", "cutsDown"): v = [float(x) for x in _five(v, f"{name} {slot} {f}", 4, 9.0)]
                elif f in ("amp", "rim"): v = float(v)
                else: raise ValueError(f"{name}: unknown colour field {slot}.{f} (ramp, cuts, cutsDown, amp)")
                key = (wearer, slot, f)
                if key in got and got[key][0] != v: raise ValueError(f"{got[key][1]} and {name} disagree on {wearer} {slot} {f}")
                got[key] = (v, name)
    return {k: v for k, (v, _) in got.items()}

def table(specs=None):
    """results.json's content with the overrides applied (its names: cuts = lying, cuts_standing = standing)."""
    out = copy.deepcopy(json.loads(RESULTS.read_text(encoding="utf-8")))
    for (outfit, slot, field), v in overrides(specs, out).items():
        r = out[outfit]
        if field == "rim": r["rim"] = v; continue
        r[{"ramp": "ramps", "cuts": "cuts_standing", "cutsDown": "cuts", "amp": "amp"}[field]][SLOTS.index(slot)] = v
    return out

def looks(specs=None):
    """{outfit: ramps [16][5][3], cuts [16][4] standing, cutsDown [16][4] lying, cavity, rim}, as the game reads them."""
    return {k: dict(ramps=[[[float(math.floor(v)) for v in c] for c in ramp] for ramp in r["ramps"]],
                    cuts=r["cuts_standing"], cutsDown=r["cuts"], cavity=1, rim=r["rim"]) for k, r in table(specs).items()}

def _lua(v):
    if isinstance(v, list): return "{" + ",".join(_lua(x) for x in v) + "}"
    return repr(round(float(v), 5))

def generate(specs=None):
    """the same text swarm/colour/colour_fit.py install() writes, with its Windows line ends."""
    names = "{" + ",".join(json.dumps(s) for s in SLOTS) + "}"
    entries = [f"\t\t{k} = {{ramps = {_lua(r['ramps'])},\n\t\t\tcuts = {_lua(r['cuts'])},\n\t\t\tcutsDown = {_lua(r['cutsDown'])},\n"
               f"\t\t\tcavity = 1, rim = {r['rim']}}},\n" for k, r in looks(specs).items()]
    text = f"return {{\n\tnames = {names},\n\tlooks = {{\n" + "".join(entries) + "\t},\n}\n"
    return text.replace("\n", "\r\n").encode("utf-8")

def write(path, specs=None, force=False):
    """writes outfits.lua. Refuses to replace a file that neither this nor colour_fit produced (a hand edit) unless forced."""
    path = pathlib.Path(path); data = generate(specs)
    known = json.loads(WRITTEN.read_text()) if WRITTEN.exists() else []
    if path.exists() and not force:
        old = path.read_bytes()
        if old != data and old != generate([]) and hashlib.sha256(old).hexdigest() not in known:
            raise RuntimeError(f"{path} holds changes that are in no garment spec; move them into one, or --force")
    path.parent.mkdir(parents=True, exist_ok=True)
    tmp = path.with_name(path.name + ".tmp"); tmp.write_bytes(data); os.replace(tmp, path)
    h = hashlib.sha256(data).hexdigest()
    if h not in known:
        WRITTEN.parent.mkdir(parents=True, exist_ok=True); WRITTEN.write_text(json.dumps(known + [h]))
    return data

def changes(specs=None):
    base, new = table([]), table(specs)
    return [f"{k} {SLOTS[i] + ' ' if i is not None else ''}{f}" for k in base for f in ("ramps", "cuts_standing", "cuts", "amp", "rim")
            for i in ([None] if f == "rim" else range(16)) if (base[k][f] != new[k][f] if i is None else base[k][f][i] != new[k][f][i])]

def test():
    assert generate([]) == FITTED.read_bytes(), "no overrides must give colour_fit's file byte for byte"
    spec = dict(name="t", wearers=["gideon", "merc"], colors={"hood": {"ramp": ["000000", "#ffffff"], "cuts": [0.5], "amp": 1},
                                                              "gideon": {"hood": {"cutsDown": [0.25]}, "rim": 0.11}})
    a, b = table([]), table([spec]); h = SLOTS.index("hood")
    assert b["gideon"]["ramps"][h] == [[0.0] * 3] + [[255.0] * 3] * 4
    assert b["gideon"]["cuts_standing"][h] == [0.5, 9.0, 9.0, 9.0] and b["gideon"]["cuts"][h] == [0.25, 9.0, 9.0, 9.0]
    assert b["merc"]["cuts"][h] == [0.5, 9.0, 9.0, 9.0] and b["gideon"]["rim"] == 0.11 and b["merc"]["amp"][h] == 1.0
    assert all(a[k] == b[k] for k in a if k not in ("gideon", "merc")), "other outfits untouched"
    assert b["gideon"]["ramps"][:h] == a["gideon"]["ramps"][:h]
    for bad in ([spec, dict(spec, name="u", colors={"hood": {"amp": 0}})], [dict(spec, colors={"hod": {}})],
                [dict(spec, colors={"hood": {"cut": [1]}})]):
        try: table(bad)
        except ValueError: continue
        raise AssertionError(f"accepted {bad}")
    print("look: all tests passed")

if __name__ == "__main__":
    args = sys.argv[1:]
    only = [n for n in args[args.index("--only") + 1].split(",") if n] if "--only" in args else None
    if "--test" in args: test()
    elif "--out" in args:
        out = args[args.index("--out") + 1]; write(out, only, "--force" in args); print("wrote", out)
    else:
        got = changes(only)
        print(f"{len(got)} value(s) differ from the fitted results" + "".join("\n  " + c for c in got))
        installed = LAB / "mod" / "um_player3d" / "files" / "data" / "outfits" / "outfits.lua"
        print("installed outfits.lua", "matches" if installed.read_bytes() == generate(only) else "differs")
