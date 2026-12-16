"""The same work, timed the same way, every time. Installs nothing, never starts the game, writes only under
out/studio/bench/.

    python -B studio/bench.py                  new system: cold start, warm edit, editor, builds (about 5 min)
    python -B studio/bench.py edit|cold|build  one part        --garment NAME (hood_collar)   --repeat N (3)
    python -B studio/bench.py old              the old workflow (wardrobe2 show.py, flaps.py); about 4 min
    python -B studio/bench.py verify           the disk cache: nothing it reads is unkeyed, cached = fresh pictures

Each run prints a table (median, min, max) and saves it as out/studio/bench/<time>_<part>.json with the CPU load."""
import argparse, contextlib, copy, fnmatch, hashlib, io, json, os, pathlib, shutil, statistics, subprocess, sys, time

sys.dont_write_bytecode = True
STUDIO = pathlib.Path(__file__).resolve().parent; LAB = STUDIO.parent
OUT = LAB / "out" / "studio" / "bench"
IDS = "bandit1 bandit2 bandit3 bandit4 police motor bodyg truck merc gideon ped1 ped2 ped3 ped4 chef dj".split()
ME = [sys.executable, "-B", str(pathlib.Path(__file__).resolve())]
ms = lambda since: (time.perf_counter() - since) * 1000


def studio():
    for p in (STUDIO / "lib", STUDIO):
        if str(p) not in sys.path: sys.path.append(str(p))


def child(*args):
    """a fresh process; -> (wall ms, the json on its last line)."""
    t = time.perf_counter()
    r = subprocess.run(ME + list(args), capture_output=True, text=True, errors="replace")
    wall = ms(t)
    if r.returncode: raise SystemExit(f"bench {args} failed:\n{r.stdout[-1500:]}{r.stderr[-1500:]}")
    return wall, json.loads(r.stdout.strip().splitlines()[-1])


def cpu_load():
    r = subprocess.run(["powershell", "-NoProfile", "-Command", "(Get-CimInstance Win32_Processor).LoadPercentage"],
                       capture_output=True, text=True)
    return r.stdout.strip()


# ---------------------------------------------------------------- what a fresh process does
def draw_all(garment_name, use_cache):
    """import, build and draw every view and sprite of a garment: what a first look costs."""
    studio(); t = time.perf_counter()
    import scene, render, garment
    if use_cache:
        import cache; cache.attach()
    spec = garment.load(garment_name); pics = []
    for w in spec["wearers"]:
        ctx = scene.outfit(w); piece = garment.build(spec, ctx.body, wearer=w)
        for p in scene.POSES:
            pics.append(render.render(ctx, p, [piece])); sp = scene.sprite(w, p)
            if sp is not None: pics.append(sp)
    return dict(ms=ms(t), pictures=len(pics), sha=hashlib.sha256(b"".join(a.tobytes() for a in pics)).hexdigest(),
                cache=sys.modules["cache"].stats() if use_cache else None)


# ---------------------------------------------------------------- parts
def bench_cold(a, row):
    studio(); import cache
    for label, flag in (("cold start, no disk cache", "no"), ("cold start, disk cache filled", "yes")):
        if flag == "yes": child("_draw", a.garment, "yes")                      # fill
        got = [child("_draw", a.garment, flag) for _ in range(a.repeat)]
        row(f"{label}: all views of all wearers (process wall)", [w for w, _ in got])
    files = cache.entries()
    row("disk cache size (MB)", [sum(p.stat().st_size for p in files) / 1e6], "MB")


def bench_edit(a, row):
    studio()
    import scene, render, garment
    sys.path.append(str(STUDIO / "editor"))
    spec = garment.load(a.garment); wearers = spec["wearers"]
    pixel = [p for p in scene.POSES if not p.startswith("smooth")]; smooth = [p for p in scene.POSES if p.startswith("smooth")]
    name, slider = next(iter(spec["params"].items()))
    steps = [slider["min"] + (slider["max"] - slider["min"]) * f for f in (0.3, 0.55, 0.8, 0.4, 0.65, 0.9, 0.2)]
    bodies = {w: garment.Body(scene.outfit(w).body, garment.GEAR.get(spec.get("replaces"), 0)) for w in wearers}
    def once(value):
        s = copy.deepcopy(spec); s["params"][name]["value"] = value
        times = dict(build=0.0, pixel=0.0, smooth=0.0)
        for w in wearers:
            ctx = scene.outfit(w)
            t = time.perf_counter(); piece = garment.build(s, bodies[w], wearer=w); times["build"] += ms(t)
            t = time.perf_counter(); [render.render(ctx, p, [piece]) for p in pixel]; times["pixel"] += ms(t)
            t = time.perf_counter(); [render.render(ctx, p, [piece]) for p in smooth]; times["smooth"] += ms(t)
        return times
    once(slider["value"])                                                       # warm
    got = [once(v) for v in steps[:max(a.repeat, 5)]]
    n = len(wearers)
    row(f"warm edit, {n} wearers: build the piece", [g["build"] for g in got])
    row(f"warm edit, {n} wearers: {len(pixel)} game-pixel views each", [g["pixel"] for g in got])
    row(f"warm edit, {n} wearers: {len(smooth)} smooth views each", [g["smooth"] for g in got])
    row(f"warm edit, {n} wearers: everything", [sum(g.values()) for g in got])
    row("warm edit, 1 wearer: pixel views only (build + render)", [(g["build"] + g["pixel"]) / n for g in got])
    try:
        import backend
    except ImportError as e:
        print(f"editor not measured: {e}"); return
    w = wearers[0]
    for kind in ("pixel", "smooth"):
        backend.render(a.garment, w, {}, None, kind)
        row(f"editor compute, 1 wearer, slider move, {kind} (build, render, PNG)",
            [backend.render(a.garment, w, {name: v}, None, kind)["ms"]["total"] for v in steps[:max(a.repeat, 5)]])


def bench_build(a, row):
    """through ship.build (content-hashed cache) into a scratch cache: nothing under mod/ or swarm/ is written."""
    studio()
    import ship, garment
    specs = {a.garment: dict(garment.load(a.garment), name=a.garment)}
    scratch = OUT / "build_cache"; jobs = min(8, os.cpu_count() or 4)
    def run(label, specs_, fresh):
        if fresh: shutil.rmtree(scratch, ignore_errors=True)
        t = time.perf_counter(); _, report = ship.build(specs_, jobs, cache=scratch)
        row(f"{label} ({len(report['built'])} built, {len(report['reused'])} reused, {jobs} jobs)", [ms(t)])
    run("build all 16 outfits, nothing cached", specs, True)
    run("build again, nothing changed", specs, False)
    changed = copy.deepcopy(specs)
    p = next(iter(changed[a.garment]["params"].values())); p["value"] = p["value"] * 0.97 + p["max"] * 0.03
    run("build after one shape change", changed, False)
    wearers = specs[a.garment]["wearers"]
    for cid in wearers[:1]:
        t = time.perf_counter()
        subprocess.run([sys.executable, "-B", "-c", "import sys; sys.path.insert(0, sys.argv[1]); import flaps; flaps.outfit(sys.argv[2])",
                        str(LAB / "swarm" / "cloth"), cid], check=True, capture_output=True)
        row(f"build one outfit, {cid}, fresh process", [ms(t)])
    shutil.rmtree(scratch, ignore_errors=True)


def bench_old(a, row):
    work = OUT / "old"; work.mkdir(parents=True, exist_ok=True)
    got = [child("_old_preview")[0] for _ in range(max(1, a.repeat - 1))]
    row("old edit to preview: wardrobe2/show.py, 3 wearers (process wall)", got)
    row("old build all 16: flaps.py (process wall)", [child("_old_build", *IDS)[0]])
    row("old build one outfit: flaps.py gideon (process wall)", [child("_old_build", "gideon")[0] for _ in range(a.repeat)])


def old_preview():
    w2 = LAB / "swarm" / "wardrobe2"; work = OUT / "old"; sys.path.insert(0, str(w2))
    import harness, hoodfit
    shutil.copy(w2 / "show_cuts.json", work / "show_cuts.json"); harness.HERE = work      # its pictures go here, not there
    sys.argv = ["show.py", str(work / "preview.png")]
    with contextlib.redirect_stdout(io.StringIO()):
        exec(compile((w2 / "show.py").read_text(), "show.py", "exec"), {"__name__": "__main__", "__file__": str(w2 / "show.py")})
    print("{}")


def old_build(ids):
    sys.path.insert(0, str(LAB / "swarm" / "cloth"))
    import flaps, build_outfits as O
    O.OUT = OUT / "old" / "outfits"; O.OUT.mkdir(parents=True, exist_ok=True); sys.argv = ["flaps.py", *ids]
    with contextlib.redirect_stdout(io.StringIO()): O.main()
    print("{}")


def verify_child(garment_name):
    """draws with every file open recorded -> the lab files read that no cache pattern covers."""
    opened = set()
    sys.addaudithook(lambda e, args: opened.add(args[0]) if e == "open" and isinstance(args[0], str)
                     and (args[1] is None or "r" in str(args[1])) else None)
    draw_all(garment_name, False)
    studio(); import cache
    files = opened | {getattr(m, "__file__", None) for m in list(sys.modules.values())}
    keyed = {f for f, _, _ in cache.stamp(cache.CODE + cache.DATA + (cache.MESHES + "/*",))}
    # not inputs of the cached functions: the garment builder, the cache itself, this file
    free = ("studio/cache.py", "studio/bench.py", "studio/lib/garment.py", "studio/garments/*", "out/studio/*")
    missing = []
    for f in filter(None, files):
        try: rel = pathlib.Path(f).resolve().relative_to(LAB).as_posix()
        except (ValueError, OSError): continue
        if rel not in keyed and "__pycache__" not in rel and (LAB / rel).is_file() and not any(fnmatch.fnmatch(rel, p) for p in free):
            missing.append(rel)
    print(json.dumps(sorted(set(missing))))


def bench_verify(a, row):
    studio(); import cache
    missing = child("_verify", a.garment)[1]
    cache.clear()
    fresh = child("_draw", a.garment, "no")[1]; filling = child("_draw", a.garment, "yes")[1]; cached = child("_draw", a.garment, "yes")[1]
    same = fresh["sha"] == filling["sha"] == cached["sha"]
    print(f"lab files read while drawing but not in the cache key: {missing or 'none'}")
    print(f"pictures: {fresh['pictures']}; fresh = filling = cached: {same}; cached run {cached['cache']}")
    if missing or not same or cached["cache"]["misses"]: raise SystemExit("cache verify FAILED")
    print("cache verify ok")


# ---------------------------------------------------------------- the command
def main():
    if len(sys.argv) > 1 and sys.argv[1].startswith("_"):
        mode, rest = sys.argv[1], sys.argv[2:]
        if mode == "_draw": print(json.dumps(draw_all(rest[0], rest[1] == "yes")))
        elif mode == "_verify": verify_child(rest[0])
        elif mode == "_old_preview": old_preview()
        elif mode == "_old_build": old_build(rest)
        return
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("part", nargs="?", default="all", choices=["all", "edit", "cold", "build", "old", "verify"])
    ap.add_argument("--garment", default="hood_collar"); ap.add_argument("--repeat", type=int, default=3)
    a = ap.parse_args()
    OUT.mkdir(parents=True, exist_ok=True)
    rows, load = [], cpu_load()
    def row(name, values, unit="ms"):
        r = dict(name=name, unit=unit, median=statistics.median(values), min=min(values), max=max(values), n=len(values))
        rows.append(r)
        print(f"{name:74s} {r['median']:9.0f} {unit}   ({r['min']:.0f}-{r['max']:.0f}, n={r['n']})", flush=True)
    print(f"CPU load at start: {load} %")
    for part in (("edit", "cold", "build") if a.part == "all" else (a.part,)):
        dict(edit=bench_edit, cold=bench_cold, build=bench_build, old=bench_old, verify=bench_verify)[part](a, row)
    if rows:
        (OUT / f"{time.strftime('%Y%m%d_%H%M%S')}_{a.part}.json").write_text(
            json.dumps(dict(garment=a.garment, cpu_load=load, cpu_load_end=cpu_load(), rows=rows), indent=1), encoding="utf-8")


if __name__ == "__main__":
    main()
