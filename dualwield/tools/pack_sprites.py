# Packs the akimbo frames into files/textures/dualwield_akimbo.png + .txt (game atlas format) and writes
# files/akimbo_anims.lua (which states exist, frame counts, timing) for main.lua to register.
#
# Source: pixelart-bench/work/sprite-forge-isabellagreco/akimbo_anims/<prefix>/<state>/NN.png (1x, 48x48, Sean's
# head at (20, 30) like reload_akimbo_v2) + akimbo_anims/manifest.json. Rerun after the art changes.
# Gun families (main.lua picks one per gun from the vanilla sprite set it uses): akimbo_anims/families/<family>/
# <prefix>/<state>/NN.png + families/<family>/manifest.json. The top-level set is family "mk23" (unless
# families/mk23 exists); a family state that isn't drawn yet borrows mk23's frames.
# A state may sit on a bigger canvas ("canvas": [w, h] in the manifest, e.g. melee 80x64) with the 48 frame
# centred, so the per-frame offsets stay the same (origin = quad centre + offset).
# A state missing for one prefix borrows another prefix's frames (sean -> player -> plyhair). A state missing
# everywhere falls back to the older frames (reload_akimbo_v2, pose_v9) or, for walk/take/interact/melee, to the
# vanilla single-gun animation (main.lua then doesn't override it).
# Every quad is the full cell, so one origin offset fits all frames (OFFSET).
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
MAX_SIDE = 8192
PREFIXES = ("sean", "player", "plyhair")
OFFSET = (-0.5, 10)  # pivot (23.5, 34) = 3.5 px right of / 4 px below the head row, as in sean_p89_shoot_3
RECOIL_ROWS = 27     # fallback fire: rows above the shoulders (arms + guns) of the firing side move 1 px back

# Game config keys. Manifest/folder names are matched case- and underscore-insensitively, plus these aliases.
STATES = ("reload", "reloadEmpty", "reloadUnloaded", "reloadEmptyChambered", "reloadUnloadedChambered", "aim",
          "idle", "fire_left", "fire_right", "walk", "takeItem", "interact", "melee", "reload_half")
# Not packed: melee_both (the two-gun punch, B), unused since Tim picked the one-arm melee (A).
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


def load_manifest(root):
    p = root / "manifest.json"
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
# Weapon animation events the game knows (weapons.ANIM_EVENTS); anything else in the manifest (release_jolt) is art-only.
GAME_EVENTS = {"MAGOUT", "MAGINSERTING", "MAGIN", "BOLTCLOSE", "BOLTPULL", "BOLTRELEASE", "BOLTLOCK", "MAGTAP",
               "SHELLIN"}


def state_data(info, frames):
    """Lua-side data for one state from its manifest entry: fps, per-frame offsets, events, fire muzzle."""
    d = {"frames": frames}
    w, h = info.get("canvas") or (N, N)
    if info.get("frame_ms"):
        d["fps"] = round(1000 / info["frame_ms"], 3)
    offs = info.get("offsets")
    if offs:
        assert len(offs) == frames, ("offsets vs frames", len(offs), frames)
        d["offsets"] = [list(o) for o in offs]
    if info.get("events"):
        ev = {}
        for name, at in info["events"].items():
            name = EVENT_NAMES.get(name, name.upper())
            if name in GAME_EVENTS:
                for f in (at.values() if isinstance(at, dict) else [at]):
                    ev[int(f)] = name
        d["events"] = ev
    if isinstance(info.get("real_sprites"), list):
        d["real"] = len(info["real_sprites"])  # frames of the game's own animation this one stands for (timing)
    if info.get("muzzle"):
        # canvas (x centre, y top) of the firing muzzle on frame 1 -> game {forward, side} from the pivot,
        # which is the cell centre (24, 24) + that frame's offset.
        mx, my = info["muzzle"][0]
        ox, oy = (offs or [OFFSET])[0]
        d["muzzle"] = {"forward": (h / 2 + oy) - my, "side": mx - (w / 2 + ox)}
    return d


def frames_on_disk(root, prefix, state):
    """The numbered PNGs of one prefix/state folder (any folder name that canon()s to the state)."""
    root = root / prefix
    if not root.is_dir():
        return []
    for d in root.iterdir():
        if d.is_dir() and canon(d.name) == state:
            return sorted((f for f in d.glob("*.png") if f.stem.isdigit()), key=lambda f: int(f.stem))
    return []


def plan(root, base=None):
    """state -> {prefix: [png paths]}, plus per-state data for the Lua side. base = mk23's plan, which fills the
    states this family hasn't drawn (instead of the legacy fallbacks)."""
    man = load_manifest(root)
    if base is not None and not man:
        man = load_manifest(ANIMS)
    found = {s: {p: frames_on_disk(root, p, s) for p in PREFIXES} for s in STATES}
    states, data = {}, {}
    for s in STATES:
        have = {p: f for p, f in found[s].items() if f}
        if have:
            donor = next(have[p] for p in PREFIXES if p in have)
            states[s] = {p: have.get(p, donor) for p in PREFIXES}
            data[s] = dict(state_data(man.get(s, {}), len(donor)), source="art",
                           borrowed=[p for p in PREFIXES if p not in have])
    # Manifest states cut from another state's frames ("range_of" + 1-based "frames_list", or inclusive
    # "sprite_ranges"); events, timing and real_sprites from the state's own entry when it has them.
    for s, info in man.items():
        src = canon(info.get("range_of", ""))
        if s not in states and src in states and data[src]["source"] == "art":
            keep = list(info.get("frames_list") or [i for a, b in info["sprite_ranges"] for i in range(a, b + 1)])
            states[s] = {p: [states[src][p][i - 1] for i in keep] for p in PREFIXES}
            d = dict(data[src], source="range of " + src, frames=len(keep), borrowed=None)
            if d.get("offsets"):
                d["offsets"] = [d["offsets"][i - 1] for i in keep]
            if d.get("events"):
                d["events"] = {keep.index(f) + 1: e for f, e in d["events"].items() if f in keep}
            own = state_data(info, len(keep))
            for k in ("events", "real"):
                if k in own:
                    d[k] = own[k]
            if info.get("frame_ms"):
                d["fps"] = round(1000 / info["frame_ms"], 3)
            data[s] = d
    for s, info in man.items():
        if s in data and info.get("canvas"):
            data[s]["canvas"] = list(info["canvas"])
    if base is not None:
        for s in STATES:
            if s not in states and s in base[0]:
                states[s], data[s] = base[0][s], dict(base[1][s], source="mk23")
        return states, data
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


def families():
    """family -> art root: mk23 first (the fallback), then families/<name> in name order."""
    fam_dir = ANIMS / "families"
    out = {"mk23": fam_dir / "mk23" if (fam_dir / "mk23").is_dir() else ANIMS}
    if fam_dir.is_dir():
        for d in sorted(fam_dir.iterdir()):
            if d.is_dir() and d.name != "mk23":
                out[d.name] = d
    return out


def shelf(sizes, width):
    """Positions for cells of the given sizes, packed left to right in rows; a new row when the height changes."""
    pos, x, y, row_h = [], 0, 0, None
    for w, h in sizes:
        if row_h is not None and (h != row_h or x + w > width):
            x, y, row_h = 0, y + row_h, None
        pos.append((x, y))
        x, row_h = x + w, h
    return pos, y + (row_h or 0)


def build():
    roots = families()
    plans = {"mk23": plan(roots["mk23"])}
    for fam, root in roots.items():
        if fam != "mk23":
            plans[fam] = plan(root, plans["mk23"])
    cells, cell_of, quads = [], {}, []
    for fam, (states, data) in plans.items():
        for s in STATES:
            if s not in states:
                continue
            canvas = tuple(data[s].get("canvas") or (N, N))
            assert canvas[0] >= N and canvas[1] >= N and (canvas[0] - N) % 2 == 0 and (canvas[1] - N) % 2 == 0, canvas
            for p in PREFIXES:
                for i, path in enumerate(states[s][p], 1):
                    im = img(path)
                    assert im.size == canvas, (path, im.size, canvas)
                    h = hashlib.sha1(im.tobytes() + repr(im.size).encode()).hexdigest()
                    if h not in cell_of:
                        cell_of[h] = len(cells)
                        cells.append(im)
                    name = f"{p}_akimbo_{fam}_{s}_{i}" if data[s]["frames"] > 1 else f"{p}_akimbo_{fam}_{s}"
                    quads.append((name, cell_of[h]))
    # Taller cells first so each size fills its own rows; the stable sort keeps the output deterministic.
    order = sorted(range(len(cells)), key=lambda k: (-cells[k].size[1], -cells[k].size[0], k))
    # Roughly square sheet (GPUs cap a texture side; keep it at MAX_SIDE or less), width a multiple of 240 (48 and 80).
    area = sum(im.size[0] * im.size[1] for im in cells)
    width = min(MAX_SIDE, max(COLS * N, -(-int(area ** 0.5) // 240) * 240))
    pos, height = shelf([cells[k].size for k in order], width)
    assert height <= MAX_SIDE, ("atlas too tall", width, height)
    at = {k: pos[j] for j, k in enumerate(order)}
    sheet = Image.new("RGBA", (width, height))
    for k, im in enumerate(cells):
        sheet.paste(im, at[k])
    sheet.save(OUT.with_suffix(".png"))
    OUT.with_suffix(".txt").write_text("".join(f"{n} = {at[k][0]} {at[k][1]} {cells[k].size[0]} {cells[k].size[1]}\n"
                                               for n, k in quads))
    out = {}
    for fam, (_, data) in plans.items():
        for d in data.values():
            if not d.get("borrowed"):
                d.pop("borrowed", None)
        out[fam] = {"states": data}
    LUA.write_text("-- Generated by tools/pack_sprites.py: per gun family, which akimbo states exist and how many frames"
                   " each has.\nreturn " + lua({"offset": list(OFFSET), "families": out}) + "\n", encoding="utf-8")
    print(f"{OUT.with_suffix('.png')} {sheet.size}, {len(cells)} unique cells, {len(quads)} quads")
    for fam, (_, data) in plans.items():
        print(f" family {fam}: {roots[fam]}")
        for s in STATES:
            if s in data:
                print(f"  {s:24} {data[s]['frames']:3} frames  {data[s]['source']}")
            else:
                print(f"  {s:24}   - vanilla")


def selftest():
    assert canon("reload_empty") == "reloadEmpty" and canon("idle_breathe") == "idle"
    assert canon("TakeItem") == "takeItem" and canon("fire_right") == "fire_right" and canon("nope") is None
    assert lua({"a": [1, 2], "b": None}) == "{\n\ta = {1, 2}\n}"
    assert canon("melee_both") is None and canon("reload_half") == "reload_half"
    d = state_data({"events": {"MAGOUT": {"left": 12, "right": 42}, "release_jolt": {"left": 2}},
                    "real_sprites": list(range(18))}, 63)
    assert d["events"] == {12: "MAGOUT", 42: "MAGOUT"} and d["real"] == 18, d
    pos, h = shelf([(80, 64), (80, 64), (48, 48), (48, 48), (48, 48)], 160)
    assert pos == [(0, 0), (80, 0), (0, 64), (48, 64), (96, 64)] and h == 112, (pos, h)
    print("selftest ok")


if __name__ == "__main__":
    selftest() if "--selftest" in sys.argv else build()
