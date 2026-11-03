# Packs the akimbo frames into files/textures/dualwield_akimbo.png + .txt (game atlas format) and writes
# files/akimbo_anims.lua (which states exist, frame counts, timing) for main.lua to register.
#
# Source: pixelart-bench/work/sprite-forge-isabellagreco/akimbo_anims/<prefix>/<state>/NN.png (1x, 48x48, Sean's
# head at (20, 30) like reload_akimbo_v2) + akimbo_anims/manifest.json. Rerun after the art changes.
# A state missing for one prefix borrows another prefix's frames (sean -> player -> plyhair). A state missing
# everywhere falls back to the older frames (reload_akimbo_v2, pose_v9) or, for walk/take/interact/melee, to the
# vanilla single-gun animation (main.lua then doesn't override it).
# Every quad is the full 48x48 cell, so one origin offset fits all frames (OFFSET).
#
# Usage: python tools/pack_sprites.py [--selftest]
import hashlib, json, pathlib, re, sys
from PIL import Image

HERE = pathlib.Path(__file__).resolve().parent
ART = HERE.parents[2] / "pixelart-bench" / "work" / "sprite-forge-isabellagreco"
ANIMS = ART / "akimbo_anims"
OUT = HERE.parent / "files" / "textures" / "dualwield_akimbo"
LUA = HERE.parent / "files" / "akimbo_anims.lua"
N, COLS = 48, 16
PREFIXES = ("sean", "player", "plyhair")
OFFSET = (-0.5, 10)  # pivot (23.5, 34) = 3.5 px right of / 4 px below the head row, as in sean_p89_shoot_3
RECOIL_ROWS = 27     # fallback fire: rows above the shoulders (arms + guns) of the firing side move 1 px back

# Game config keys. Manifest/folder names are matched case- and underscore-insensitively, plus these aliases.
STATES = ("reload", "reloadEmpty", "reloadUnloaded", "reloadEmptyChambered", "reloadUnloadedChambered", "aim",
          "idle", "fire_left", "fire_right", "walk", "takeItem", "interact", "melee")
ALIASES = {"idlebreathe": "idle", "breathe": "idle", "take": "takeItem", "fireleft": "fire_left",
           "fireright": "fire_right", "firel": "fire_left", "firer": "fire_right", "shoot": "fire_left"}
LEGACY_RELOAD = [ART / "reload_akimbo_v2" / f"{i:02d}.png" for i in range(1, 54)]
LEGACY_POSE = ART / "single" / "pose_v9.png"


def canon(name):
    k = re.sub(r"[_\-\s]", "", name).lower()
    for s in STATES:
        if re.sub(r"_", "", s).lower() == k:
            return s
    return ALIASES.get(k)


def load_manifest():
    p = ANIMS / "manifest.json"
    if not p.exists():
        return {}
    m = json.loads(p.read_text(encoding="utf-8"))
    m = m.get("states", m)
    out = {}
    for k, v in m.items():
        s = canon(k)
        if s and isinstance(v, dict):
            out[s] = v
        elif s and isinstance(v, (int, float)):
            out[s] = {"frames": int(v)}
    return out


EVENT_NAMES = {"mag_out": "MAGOUT", "mag_inserting": "MAGINSERTING", "mag_seated": "MAGIN", "mag_in": "MAGIN",
               "slide_close": "BOLTCLOSE", "bolt_close": "BOLTCLOSE"}


def state_data(info, frames):
    """Lua-side data for one state from its manifest entry: fps, per-frame offsets, events, fire muzzle."""
    d = {"frames": frames}
    if info.get("frame_ms"):
        d["fps"] = round(1000 / info["frame_ms"], 3)
    offs = info.get("offsets")
    if offs:
        assert len(offs) == frames, ("offsets vs frames", len(offs), frames)
        d["offsets"] = [list(o) for o in offs]
    if info.get("events"):
        ev = {}
        for name, at in info["events"].items():
            for f in (at.values() if isinstance(at, dict) else [at]):
                ev[int(f)] = EVENT_NAMES.get(name, name.upper())
        d["events"] = ev
    if info.get("muzzle"):
        # canvas (x centre, y top) of the firing muzzle on frame 1 -> game {forward, side} from the pivot,
        # which is the cell centre (24, 24) + that frame's offset.
        mx, my = info["muzzle"][0]
        ox, oy = (offs or [OFFSET])[0]
        d["muzzle"] = {"forward": (N / 2 + oy) - my, "side": mx - (N / 2 + ox)}
    return d


def frames_on_disk(prefix, state):
    """The numbered PNGs of one prefix/state folder (any folder name that canon()s to the state)."""
    root = ANIMS / prefix
    if not root.is_dir():
        return []
    for d in root.iterdir():
        if d.is_dir() and canon(d.name) == state:
            return sorted((f for f in d.glob("*.png") if f.stem.isdigit()), key=lambda f: int(f.stem))
    return []


def plan():
    """state -> {prefix: [png paths]}, plus per-state data for the Lua side."""
    man = load_manifest()
    found = {s: {p: frames_on_disk(p, s) for p in PREFIXES} for s in STATES}
    states, data = {}, {}
    for s in STATES:
        have = {p: f for p, f in found[s].items() if f}
        if have:
            donor = next(have[p] for p in PREFIXES if p in have)
            states[s] = {p: have.get(p, donor) for p in PREFIXES}
            data[s] = dict(state_data(man.get(s, {}), len(donor)), source="art",
                           borrowed=[p for p in PREFIXES if p not in have])
    # Manifest states cut from another state's frames ("range_of" + 1-based inclusive "sprite_ranges").
    for s, info in man.items():
        src = canon(info.get("range_of", ""))
        if s not in states and src in states and data[src]["source"] == "art":
            keep = [i for a, b in info["sprite_ranges"] for i in range(a, b + 1)]
            states[s] = {p: [states[src][p][i - 1] for i in keep] for p in PREFIXES}
            d = dict(data[src], source="range of " + src, frames=len(keep), borrowed=None)
            if d.get("offsets"):
                d["offsets"] = [d["offsets"][i - 1] for i in keep]
            if d.get("events"):
                d["events"] = {keep.index(f) + 1: e for f, e in d["events"].items() if f in keep}
            if info.get("frame_ms"):
                d["fps"] = round(1000 / info["frame_ms"], 3)
            data[s] = d
    # Fallbacks, in dependency order.
    def legacy(s, paths, **extra):
        if s not in states:
            states[s] = {p: paths for p in PREFIXES}
            data[s] = {"frames": len(paths), "source": "legacy", **extra}
    base_reload = next((s for s in ("reload", "reloadEmpty") if s in states), None)
    for s in ("reload", "reloadEmpty", "reloadUnloaded", "reloadEmptyChambered"):
        if s not in states and base_reload:
            states[s], data[s] = states[base_reload], dict(data[base_reload], source="copy of " + base_reload)
        legacy(s, LEGACY_RELOAD, fps=12.5)
    legacy("aim", [LEGACY_POSE])
    if "idle" not in states:
        states["idle"], data["idle"] = states["aim"], dict(data["aim"], source="copy of aim")
    for s in ("fire_left", "fire_right"):
        other = "fire_right" if s == "fire_left" else "fire_left"
        if s not in states and data.get(other, {}).get("source") == "art":
            states[s], data[s] = states[other], dict(data[other], source="copy of " + other)
        if s not in states:
            legacy(s, [recoil(LEGACY_POSE, s == "fire_left"), LEGACY_POSE, LEGACY_POSE])
    return states, data


def recoil(path, left):
    """The pose with one gun + forearm pushed 1 px toward the body (sprite up = forward, left gun at x < 24)."""
    im = Image.open(path).convert("RGBA")
    x0, x1 = (0, N // 2) if left else (N // 2, N)
    arm = im.crop((x0, 0, x1, RECOIL_ROWS))
    out = im.copy()
    out.paste((0, 0, 0, 0), (x0, 0, x1, RECOIL_ROWS))
    out.alpha_composite(arm, (x0, 1))
    return out


def img(src):
    return src if isinstance(src, Image.Image) else Image.open(src).convert("RGBA")


def lua(v, ind=""):
    if v is None:
        return "nil"
    if isinstance(v, bool):
        return "true" if v else "false"
    if isinstance(v, (int, float)):
        return repr(v)
    if isinstance(v, str):
        return json.dumps(v)
    if isinstance(v, list):
        return "{" + ", ".join(lua(x) for x in v) + "}"
    items = [f"{ind}\t{k if re.match(r'^[A-Za-z_]\w*$', str(k)) else '[' + lua(k) + ']'} = {lua(x, ind + chr(9))}"
             for k, x in v.items() if x is not None]
    return "{\n" + ",\n".join(items) + "\n" + ind + "}"


def build():
    states, data = plan()
    cells, rect_of, lines = [], {}, []
    for s in STATES:
        if s not in states:
            continue
        for p in PREFIXES:
            for i, path in enumerate(states[s][p], 1):
                im = img(path)
                assert im.size == (N, N), (path, im.size)
                h = hashlib.sha1(im.tobytes()).hexdigest()
                if h not in rect_of:
                    k = len(cells)
                    rect_of[h] = (k % COLS * N, k // COLS * N)
                    cells.append(im)
                x, y = rect_of[h]
                name = f"{p}_akimbo_{s}_{i}" if data[s]["frames"] > 1 else f"{p}_akimbo_{s}"
                lines.append(f"{name} = {x} {y} {N} {N}")
    rows = (len(cells) + COLS - 1) // COLS
    sheet = Image.new("RGBA", (COLS * N, rows * N))
    for k, im in enumerate(cells):
        sheet.paste(im, (k % COLS * N, k // COLS * N))
    sheet.save(OUT.with_suffix(".png"))
    OUT.with_suffix(".txt").write_text("\n".join(lines) + "\n")
    for d in data.values():
        d.pop("borrowed", None) if not d.get("borrowed") else None
    LUA.write_text("-- Generated by tools/pack_sprites.py: which akimbo states exist and how many frames each has.\n"
                   "return " + lua({"offset": list(OFFSET), "states": data}) + "\n", encoding="utf-8")
    print(f"{OUT.with_suffix('.png')} {sheet.size}, {len(cells)} unique cells, {len(lines)} quads")
    for s in STATES:
        if s in data:
            print(f"  {s:24} {data[s]['frames']:3} frames  {data[s]['source']}")
        else:
            print(f"  {s:24}   - vanilla")


def selftest():
    assert canon("reload_empty") == "reloadEmpty" and canon("idle_breathe") == "idle"
    assert canon("TakeItem") == "takeItem" and canon("fire_right") == "fire_right" and canon("nope") is None
    assert lua({"a": [1, 2], "b": None}) == "{\n\ta = {1, 2}\n}"
    print("selftest ok")


if __name__ == "__main__":
    selftest() if "--selftest" in sys.argv else build()
