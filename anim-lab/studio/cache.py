"""Caching for the studio's drawing side: a disk cache for what is slow the first time a process draws an outfit (the
outfit's own samples per pose, the lined-up game sprites), and a staleness check for what a long-running process holds.

    import cache; cache.attach()     once at start; wraps scene.sprite, render._base, render._view_base
    cache.refresh()                  long-running processes, before drawing: "fresh", "reloaded" (data changed, memory
                                     caches dropped) or "restart" (code changed: this process draws with the old code)
    python -B studio/cache.py [--clear]

An entry's key holds (path, size, mtime) of every input: the code, the outfit's mesh, poses, sprites, the mod's lua and
data. Touching a file only costs a recompute. `python -B studio/bench.py verify` checks that nothing read while drawing is
missing from these lists and that cached pictures equal fresh ones.

Outfit BUILDS are not cached here: ship.py already keys them on content hashes (out/studio/ship/cache)."""
import functools, glob, hashlib, os, pathlib, pickle, sys
import numpy as np

sys.dont_write_bytecode = True
STUDIO = pathlib.Path(__file__).resolve().parent; LAB = STUDIO.parent
for _p in (STUDIO / "lib", STUDIO):
    if str(_p) not in sys.path: sys.path.append(str(_p))
DIR = LAB / "out" / "studio" / "cache"
LIMIT = 600e6                                            # bytes on disk; the oldest entries go first
FORMAT = 1

# relative to the lab. A change in CODE needs a new process; a change in DATA only new entries.
CODE = ("*.py", "fit/*.py", "studio/look.py", "studio/lib/scene.py", "studio/lib/render.py")
DATA = ("swarm/poses/fitted.json", "out/*.json", "out/wardrobe/*.py", "out/wardrobe/*.json", "out/wardrobe/fit/*.json",
        "out/steve/*.json", "raw/textures__spritesheets__*.png", "mod/um_player3d/files/*.lua", "mod/um_player3d/files/data/*",
        "mod/um_player3d/files/data/outfits/matid.png", "mod/um_player3d/files/data/outfits/outfits.lua",
        "swarm/colour/results.json", "studio/garments/*.json")
MESHES = "swarm/cloth/data/outfits"                      # scene.py's; keyed per outfit
NOT_KEYED = ("studio/garments/", "mod/um_player3d/files/data/outfits/outfits.lua", "swarm/colour/results.json")
# ^ colours only: nothing cached here depends on them, but refresh() must still see them change

_state = None                                            # dict(code=..., data=..., wrapped=...)


def stamp(patterns, skip=()):
    """[(relative path, size, mtime_ns)] of the files these patterns name."""
    out = []
    for pattern in patterns:
        for f in sorted(glob.glob(pattern, root_dir=LAB)):
            rel = f.replace(os.sep, "/")
            if rel.startswith(skip) if skip else False: continue
            try: s = os.stat(LAB / f)
            except OSError: continue
            if not os.path.isdir(LAB / f): out.append((rel, s.st_size, s.st_mtime_ns))
    return out


def _digest(obj): return hashlib.sha256(repr(obj).encode()).hexdigest()[:24]


def _data_key(): return _digest(stamp(DATA, NOT_KEYED))


def _narrow(v):
    """int64 arrays as int32 on disk where they fit."""
    if isinstance(v, tuple): return ("t", [_narrow(x) for x in v])
    if isinstance(v, np.ndarray):
        small = v.dtype == np.int64 and (not v.size or (v.min() >= -2 ** 31 and v.max() < 2 ** 31))
        return ("a", v.astype(np.int32) if small else v, v.dtype.str, v.flags.writeable)
    return ("v", v)


def _widen(v):
    if v[0] == "t": return tuple(_widen(x) for x in v[1])
    if v[0] == "a":
        a = v[1].astype(v[2], copy=False)
        if not v[3]: a.setflags(write=False)
        return a
    return v[1]


def _on_disk(name, fn, memory):
    """fn(outfit name, ...) -> the same from memory, then disk, then fn."""
    def get(*args):
        plain = tuple(sorted(a) if isinstance(a, frozenset) else a for a in args)
        mesh = stamp((f"{MESHES}/{args[0]}.bin", f"{MESHES}/{args[0]}.idx"))
        key = _digest((FORMAT, np.__version__, sys.version_info[:2], _state["code_key"], _state["data_key"], mesh, plain))
        path = DIR / name / f"{key}.pkl"
        try:
            value = _widen(pickle.loads(path.read_bytes())); _state["hits"] += 1
            return value
        except (OSError, EOFError, pickle.UnpicklingError, ValueError, KeyError, IndexError, TypeError): pass
        value = fn(*args); _state["misses"] += 1
        # only kept if the inputs are still what the key says
        if _digest(stamp(CODE)) == _state["code_key"] and _data_key() == _state["data_key"]:
            path.parent.mkdir(parents=True, exist_ok=True)
            tmp = path.with_suffix(f".{os.getpid()}.tmp")
            try: tmp.write_bytes(pickle.dumps(_narrow(value), protocol=5)); os.replace(tmp, path)
            except OSError: tmp.unlink(missing_ok=True)
        return value
    return functools.lru_cache(memory)(get)              # keeps .cache_clear() for those who call it


def attach():
    """wrap the slow functions; safe to call twice."""
    global _state
    if _state: return
    import scene, render
    _state = dict(code_key=_digest(stamp(CODE)), data_key=_data_key(), seen=_digest(stamp(DATA)), hits=0, misses=0,
                  meshes=_digest(stamp((MESHES + "/*",))), scene=scene, render=render)
    for module, attr, memory in ((scene, "sprite", None), (render, "_base", 256), (render, "_view_base", 32)):
        setattr(module, attr, _on_disk(attr, getattr(module, attr).__wrapped__, memory))
    prune()


def forget():
    """drop everything held in memory that was read from files."""
    scene, render = _state["scene"], _state["render"]
    for name in ("matid", "outfit", "fitted", "standing_bones", "pose", "sprite", "_player_death"):
        getattr(scene, name).cache_clear()
    for name in ("_base", "_view_base", "_looks"): getattr(render, name).cache_clear()
    fit = sys.modules.get("wardrobe_fit")
    if fit: fit._sheets.clear(); fit.ANIM.clear(); fit.ANIM.update(fit.animations())


def refresh():
    """call before drawing in a process that stays up."""
    attach()
    if _digest(stamp(CODE)) != _state["code_key"]: return "restart"
    seen, meshes = _digest(stamp(DATA)), _digest(stamp((MESHES + "/*",)))
    if seen == _state["seen"] and meshes == _state["meshes"]: return "fresh"
    forget()
    _state.update(seen=seen, meshes=meshes, data_key=_data_key())
    return "reloaded"


def stats(): return dict(hits=_state["hits"], misses=_state["misses"]) if _state else {}


def entries(): return [p for p in DIR.glob("*/*.pkl")]


def prune():
    files = sorted(entries(), key=lambda p: p.stat().st_mtime, reverse=True)
    total = 0
    for p in files:
        total += p.stat().st_size
        if total > LIMIT: p.unlink(missing_ok=True)


def clear():
    for p in [*entries(), *DIR.glob("*/*.tmp")]: p.unlink(missing_ok=True)


if __name__ == "__main__":
    if "--clear" in sys.argv: clear()
    files = entries()
    print(f"{DIR}: {len(files)} entries, {sum(p.stat().st_size for p in files) / 1e6:.1f} MB")
