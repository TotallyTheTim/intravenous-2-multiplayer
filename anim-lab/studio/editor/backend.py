"""The editor's one warm compute object: garment specs, cached pieces, pictures, save and approve.
Everything that draws or builds is studio/lib (agents 4 and 5) and studio/look.py (agent 1)."""
import sys, io, re, json, time, base64, hashlib, pathlib, threading
import numpy as np
from PIL import Image

sys.dont_write_bytecode = True
HERE = pathlib.Path(__file__).resolve().parent; STUDIO = HERE.parent; LAB = STUDIO.parent
sys.path[:0] = [str(STUDIO / "lib"), str(STUDIO)]
import look as looks
import cache
import garment, render as renderer, scene

GARMENTS = STUDIO / "garments"
STATE, APPROVED = HERE / "state", HERE / "approved"
CROP = {"top": (44, 34)}; DEATH = (44, 56)
NAME = re.compile(r"^[A-Za-z0-9_\-]{1,40}$")
lock = threading.RLock()                 # the pipeline keeps module globals: one computation at a time
_pieces = {}                             # (wearer, spec without colours, pattern strengths) -> piece
_bodies = {}                             # (wearer, replaced item) -> garment.Body
warm = {}                                # wearer -> seconds, or an error string
CLAY = dict(skin="be8c6e", hair="5a4a40", hat="648264", top="6c5c84", dark="46424f", legs="645a5a", boot="504a50", sole="3a363a",
            panel="7a7480", shirt="8a8490", vest="7d7362", glove="74604c", cuff="bebed2", accent="7886b4", trim="96909c", hood="c4a068")

def check(name):
    if not NAME.match(name or ""): raise ValueError("bad garment name")
    return name

_garment_code = pathlib.Path(garment.__file__).stat().st_mtime_ns   # cache.py does not watch this one

def refresh():
    """before drawing: drop what was read from files that changed since. True when code changed and only a restart helps."""
    state = cache.refresh()
    if state == "reloaded": _pieces.clear(); _bodies.clear()
    return state == "restart" or pathlib.Path(garment.__file__).stat().st_mtime_ns != _garment_code

def spec_path(name): return GARMENTS / f"{check(name)}.json"

def garments(): return sorted(p.stem for p in GARMENTS.glob("*.json"))

def load(name): return garment.load(check(name))

def effective(spec):
    """per wearer, per colour slot: what the game would get (studio/look.py)."""
    colors = spec.get("colors") or {}
    slots = [s for s in looks.SLOTS if s in colors or any(s in colors.get(w, {}) for w in spec["wearers"])] or ["hood"]
    got = looks.looks([spec]); table = looks.table([spec]); out = {}
    for w in spec["wearers"]:
        out[w] = {}
        for s in slots:
            i = looks.SLOTS.index(s)
            out[w][s] = dict(ramp=["%02x%02x%02x" % tuple(int(v) for v in c) for c in got[w]["ramps"][i]],
                             cuts=got[w]["cuts"][i], cutsDown=got[w]["cutsDown"][i], amp=table[w]["amp"][i])
    return out

def approval(name):
    p = APPROVED / f"{check(name)}.json"
    return json.loads(p.read_text(encoding="utf-8")) if p.exists() else None

def revision(name): return hashlib.sha256(spec_path(name).read_bytes()).hexdigest()[:16]

def describe(name):
    with lock: refresh()
    spec = load(name)
    return dict(name=name, rev=revision(name), photo=spec.get("template") == "hood", wearers=spec["wearers"], params=spec["params"], colors=spec.get("colors") or {},
                effective=effective(spec), approved=approval(name), saves_to=f"studio/garments/{name}.json")

def merged(name, params, colors):
    """the spec with the editor's unsaved values."""
    spec = load(name)
    for k, v in (params or {}).items():
        if k in spec["params"]:
            was = spec["params"][k]["value"]
            spec["params"][k]["value"] = int(v) if isinstance(was, int) and float(v).is_integer() else float(v)
    if colors is not None: spec["colors"] = colors
    return spec

def ctx_of(wearer):
    ctx = scene.outfit(wearer)
    return ctx

def piece_of(spec, wearer):
    ctx = ctx_of(wearer)
    shape = {k: v for k, v in spec.items() if k != "colors"}
    amps = looks.table([spec])[wearer]["amp"]
    key = (wearer, json.dumps(shape, sort_keys=True), json.dumps(amps))
    cached = key in _pieces
    if not cached:
        if len(_pieces) > 120: _pieces.pop(next(iter(_pieces)))
        item = spec.get("replaces")
        if (wearer, item) not in _bodies: _bodies[wearer, item] = garment.Body(ctx.body, garment.GEAR.get(item, 0))
        _pieces[key] = garment.build(json.loads(json.dumps(spec)), _bodies[wearer, item], wearer=wearer)
    return ctx, _pieces[key], cached

def png(a):
    b = io.BytesIO(); Image.fromarray(np.asarray(a), "RGBA").save(b, "PNG", compress_level=1)
    return "data:image/png;base64," + base64.b64encode(b.getvalue()).decode()

def window(sprite, pose):
    """the same crop for our picture and the sprite, centred on the sprite."""
    w, h = CROP.get(pose, DEATH)
    ys, xs = np.nonzero(sprite[..., 3] > 0)
    cx, cy = ((xs.min() + xs.max() + 1) // 2, (ys.min() + ys.max() + 1) // 2) if len(xs) else (sprite.shape[1] // 2, sprite.shape[0] // 2)
    def cut(a):
        big = np.zeros((a.shape[0] + 2 * h, a.shape[1] + 2 * w, 4), np.uint8); big[h:h + a.shape[0], w:w + a.shape[1]] = a
        return big[cy + h - h // 2:cy + h + h // 2, cx + w - w // 2:cx + w + w // 2]
    return cut

def render(name, wearer, params, colors, kind, clay=True):
    t0 = time.perf_counter()
    with lock:
        t1 = time.perf_counter()
        restart = refresh()
        spec = merged(name, params, colors)
        if wearer not in spec["wearers"]: raise ValueError(f"{wearer} does not wear {name}")
        ctx, piece, cached = piece_of(spec, wearer)
        t2 = time.perf_counter()
        poses = [p for p in scene.POSES if p.startswith("smooth") == (kind == "smooth")]
        dressed = garment.Piece(**piece.__dict__)
        dressed.colors = spec.get("colors")
        tint = None
        if kind == "smooth" and clay:
            dressed.colors = None
            tint = {s: dict(ramp=[c]) for s, c in CLAY.items()}
        pics = {p: renderer.render(ctx, p, [dressed], tint) for p in poses}
        t3 = time.perf_counter()
        views = {}
        for p, a in pics.items():
            if kind == "smooth": views[p] = dict(mine=png(a)); continue
            sp = scene.sprite(wearer, p)
            if sp is None: views[p] = dict(mine=png(window(a, p)(a)), game=None); continue
            cut = window(sp, p)
            views[p] = dict(mine=png(cut(a)), game=png(cut(sp)))
        t4 = time.perf_counter()
    ms = lambda a, b: round((b - a) * 1000)
    return dict(wearer=wearer, kind=kind, rev=revision(name), restart=restart, views=views, triangles=int(len(piece.rows) // 3), cached=cached,
                ms=dict(wait=ms(t0, t1), build=ms(t1, t2), render=ms(t2, t3), encode=ms(t3, t4), total=ms(t0, t4)))

def pretty(v, depth=0):
    """json the way the specs are written: whatever fits on a line stays on one."""
    one = json.dumps(v)
    if not isinstance(v, (dict, list)) or len(one) + depth <= 150: return one
    pad = " " * (depth + 1)
    if isinstance(v, dict): inner = [f"{pad}{json.dumps(k)}: {pretty(x, depth + 1)}" for k, x in v.items()]
    else: inner = [pad + pretty(x, depth + 1) for x in v]
    a, b = "{}" if isinstance(v, dict) else "[]"
    return a + "\n" + ",\n".join(inner) + "\n" + " " * depth + b

def save(name, params, colors, rev=None):
    """only the values and the colours change; everything else in the spec stays. The file before is kept in state/history."""
    with lock:
        if rev and rev != revision(name): raise ValueError(f"studio/garments/{name}.json changed on disk since this page read it; reload the page, then save")
        spec = merged(check(name), params, colors)
        looks.table([spec])                                  # raises on a colour entry the builder would refuse
        path = spec_path(name)
        if "name" not in json.loads(path.read_text(encoding="utf-8")): spec.pop("name", None)
        (STATE / "history").mkdir(parents=True, exist_ok=True)
        (STATE / "history" / f"{name}_{time.strftime('%Y%m%d_%H%M%S')}.json").write_bytes(path.read_bytes())
        tmp = path.with_name(path.name + ".tmp"); tmp.write_text(pretty(spec) + "\n", encoding="utf-8"); tmp.replace(path)
    return describe(name)

def approve(name, params):
    """records the shape the user approved (the parameters in the editor at that moment)."""
    with lock:
        spec = merged(check(name), params, None)
        values = {k: v["value"] for k, v in spec["params"].items()}
        APPROVED.mkdir(parents=True, exist_ok=True)
        rec = dict(garment=name, params=values, approved_at=time.strftime("%Y-%m-%d %H:%M:%S"), wearers=spec["wearers"],
                   sha256=hashlib.sha256(json.dumps(values, sort_keys=True).encode()).hexdigest())
        (APPROVED / f"{name}.json").write_text(json.dumps(rec, indent=1), encoding="utf-8")
        with open(APPROVED / f"{name}.log.jsonl", "a", encoding="utf-8") as f: f.write(json.dumps(rec) + "\n")
    return rec

def forget():
    """after an install: the outfits on disk are new."""
    with lock:
        _pieces.clear(); _bodies.clear()
        for f in (scene.outfit, scene.sprite, scene.pose, renderer._base, renderer._view_base): f.cache_clear()

def preload():
    """draws every view once, so the first change the user makes is already warm."""
    for name in garments():
        for w in load(name)["wearers"]:
            t = time.perf_counter()
            try:
                render(name, w, None, None, "pixel"); render(name, w, None, None, "smooth")
                warm[w] = round(time.perf_counter() - t, 2)
            except Exception as e:
                warm[w] = f"error: {e!r}"
