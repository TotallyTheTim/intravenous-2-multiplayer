"""Garment spec -> installed game, one command.

    python -B studio/ship.py [garment ...]          build changed outfits, stage, test. Installs nothing.
    python -B studio/ship.py <garment> --install    the same, then back up, install, verify hashes, start the game once
    python -B studio/ship.py --check                which installed or mod/ files are stale or from another builder
    python -B studio/ship.py --rollback             put back what the last --install replaced
    options: --jobs N, --no-launch, --force (accept files this tool did not make), --capture DIR (game capture request)

Run --install and --rollback from a real terminal (the Terminal panel): %APPDATA% writes from tool shells are virtualised.
Garments already shipped stay in; only outfits whose inputs changed are rebuilt (content hashes), in parallel, through
swarm/cloth/flaps.py. Everything this writes is under out/studio/ship/, except what --install copies into mod/ and the game."""
import argparse, concurrent.futures, contextlib, hashlib, io, json, os, pathlib, re, shutil, subprocess, sys, time

sys.dont_write_bytecode = True
HERE = pathlib.Path(__file__).resolve().parent; LAB = HERE.parent
CLOTH = LAB / "swarm" / "cloth"
APPROVED = HERE / "editor" / "approved"
MOD = LAB / "mod" / "um_player3d"
WORK = LAB / "out" / "studio" / "ship"
INSTALLER = LAB.parent / "iv3-modbase" / "install-mod.ps1"
OUTFITS = "files/data/outfits"
IDS = "bandit1 bandit2 bandit3 bandit4 police motor bodyg truck merc gideon ped1 ped2 ped3 ped4 chef dj".split()
HINGE_LIMIT = 0.5          # radians a hinged hood may reach at most (cloth.lua lets it go 1.15 x max): never over the head
HOOD_GEAR = 10
sys.path[:0] = [str(HERE), str(HERE / "lib")]
import look, garment


class Stop(SystemExit):
    def __init__(self, text): super().__init__("ship: " + text)


# ---------------------------------------------------------------- hashes and files
def sha(path):
    path = pathlib.Path(path)
    return hashlib.sha256(path.read_bytes()).hexdigest() if path.is_file() else None

def digest(obj): return hashlib.sha256(json.dumps(obj, sort_keys=True, default=str).encode()).hexdigest()

def read_json(path, default):
    return json.loads(path.read_text(encoding="utf-8")) if path.exists() else default

def write_json(path, obj):
    path.parent.mkdir(parents=True, exist_ok=True)
    tmp = path.with_name(path.name + ".tmp"); tmp.write_text(json.dumps(obj, indent=1), encoding="utf-8"); os.replace(tmp, path)

def tree(root):
    root = pathlib.Path(root)
    return {p.relative_to(root).as_posix(): sha(p) for p in root.rglob("*") if p.is_file()}

def game_mod():
    manifest = pathlib.Path(os.environ["APPDATA"]) / "intravenous3_borderline" / "umbase" / "manifest.txt"
    for line in manifest.read_text(encoding="utf-8-sig").splitlines():
        if line.startswith("iv3dir="): return pathlib.Path(line[7:]) / "mods" / "um_player3d"
    raise Stop(f"no iv3dir in {manifest}")

def game_running():
    out = subprocess.run(["tasklist", "/fi", "imagename eq intravenous3_borderline.exe"], capture_output=True, text=True).stdout
    return "intravenous3_borderline" in out


def unapproved(specs):
    """garments whose shape the user has not approved in the editor as it is now."""
    out = []
    for name, spec in specs.items():
        rec = read_json(APPROVED / f"{name}.json", None)
        now = {k: v["value"] for k, v in spec.get("params", {}).items()}
        if rec is None: out.append(f"{name} (never approved)")
        elif rec.get("params") != now or set(rec.get("wearers", [])) != set(spec.get("wearers", [])):
            out.append(f"{name} (changed since it was approved {rec.get('approved_at', '')})")
    return out

def only_one_run():
    """the stage is shared (the editor runs ship.py too): held until the process ends."""
    import msvcrt
    WORK.mkdir(parents=True, exist_ok=True)
    handle = open(WORK / "lock", "a+b")
    try: handle.seek(0); msvcrt.locking(handle.fileno(), msvcrt.LK_NBLCK, 1)
    except OSError: raise Stop("another ship.py run is going")
    return handle


# ---------------------------------------------------------------- building (in worker processes)
_opened = None

def _record():
    global _opened
    if _opened is not None: return
    _opened = set()
    def hook(event, args):
        if event == "open" and isinstance(args[0], str) and (args[1] is None or "r" in str(args[1])): _opened.add(args[0])
    sys.addaudithook(hook)

def _dependency(path):
    """is this file under the lab one the stock builder's output can depend on?"""
    try: rel = pathlib.Path(path).resolve().relative_to(LAB).as_posix()
    except (ValueError, OSError): return None
    skip = ("studio/", "out/studio/", f"mod/um_player3d/{OUTFITS}/")
    if rel.startswith(skip) or "__pycache__" in rel or rel == "swarm/colour/results.json": return None      # amp is in the key
    return rel if (LAB / rel).is_file() else None

def _work(job):
    """one outfit -> cache/<cid>/<key>.bin/.idx. Returns what it opened, for the dependency list."""
    cid, amp, specs, folder = job
    _record()
    t = time.time()
    sys.path.insert(0, str(CLOTH))
    with contextlib.redirect_stdout(io.StringIO()):
        import flaps
        corners, idx, pieces = flaps.outfit(cid, amp, specs, garment.build)
    folder = pathlib.Path(folder); folder.mkdir(parents=True, exist_ok=True)
    corners.tofile(folder / f"{cid}.bin.tmp"); idx.tofile(folder / f"{cid}.idx.tmp")
    files = list(_opened) + [getattr(m, "__file__", None) for m in list(sys.modules.values())]
    deps = sorted({d for d in (_dependency(f) for f in files if f) if d})
    return cid, deps, dict(seconds=round(time.time() - t, 2), triangles=len(idx) // 3,
                           pieces={p.name: len(p.rows) // 3 for p in pieces})

def static_deps():
    """inputs numpy reads without Python noticing (np.fromfile): the mod's base meshes and clips."""
    return [p.relative_to(LAB).as_posix() for p in sorted((MOD / "files" / "data").glob("*")) if p.is_file()]

def deps_hash(deps):
    import numpy
    return digest([sys.version, numpy.__version__, [(d, sha(LAB / d)) for d in deps]])

def garment_signature(spec):
    """what of a studio garment changes geometry: the spec without colours (amp is in the key apart), its builder and meshes."""
    meshes = []
    def walk(v):
        if isinstance(v, dict): [walk(x) for x in v.values()]
        elif isinstance(v, list): [walk(x) for x in v]
        elif isinstance(v, str) and v.lower().endswith((".obj", ".glb")):
            for base in (LAB, HERE, HERE / "garments"):
                if (base / v).is_file(): meshes.append(sha(base / v)); break
    walk(spec)
    return [{k: v for k, v in spec.items() if k != "colors"}, sha(HERE / "lib" / "garment.py"), meshes]

def plan(specs):
    """{outfit: (amp, specs it wears, key parts)}."""
    table = look.table(list(specs.values()))
    out = {}
    for cid in IDS:
        worn = [s for s in specs.values() if cid in s.get("wearers", [])]
        replaced = [s.get("replaces") for s in worn if s.get("replaces")]
        if len(replaced) != len(set(replaced)): raise Stop(f"{cid}: two garments replace the same item {replaced}")
        out[cid] = (table[cid]["amp"], worn, [table[cid]["amp"], [garment_signature(s) for s in worn]])
    return out

def build(specs, jobs, cache=None):
    """every outfit for these specs, from the cache or built now. Returns {outfit: (bin path, idx path)}, report."""
    cache = cache or WORK / "cache"
    todo = plan(specs)
    for s in specs.values():
        bad = [w for w in s.get("wearers", []) if w not in IDS]
        if bad: raise Stop(f"{s['name']}: unknown outfit {bad}")
    known = read_json(cache / "deps.json", None)
    base = deps_hash(known) if known and all((LAB / d).is_file() for d in known) else None

    def entry(cid, base): return cache / cid / digest([base, cid, todo[cid][2]])[:20]
    def cached(cid):
        if base is None: return None
        folder = entry(cid, base)
        meta = read_json(folder / "meta.json", None)
        if meta and sha(folder / f"{cid}.bin") == meta["bin"] and sha(folder / f"{cid}.idx") == meta["idx"]: return folder
        return None

    have = {cid: cached(cid) for cid in IDS}
    stale = [cid for cid in IDS if not have[cid]]
    report = dict(built={}, reused=[c for c in IDS if have[c]])
    if stale:
        os.environ.setdefault("OMP_NUM_THREADS", "1"); os.environ.setdefault("OPENBLAS_NUM_THREADS", "1")
        work = cache / "_building"
        shutil.rmtree(work, ignore_errors=True)
        args = [(cid, todo[cid][0], todo[cid][1], str(work / cid)) for cid in stale]
        with concurrent.futures.ProcessPoolExecutor(max_workers=min(jobs, len(stale))) as pool:
            done = list(pool.map(_work, args))
        deps = sorted({d for _, ds, _ in done for d in ds} | set(static_deps()) | set((known or []) if base else []))
        new_base = deps_hash(deps)
        write_json(cache / "deps.json", deps)
        if base is not None and new_base != base:                  # the dependency list grew: keep the reused ones
            for cid in report["reused"]:
                target = entry(cid, new_base)
                if not target.exists(): shutil.copytree(have[cid], target)
        base = new_base
        for cid, _, info in done:
            folder = entry(cid, base); folder.mkdir(parents=True, exist_ok=True)
            for ext in ("bin", "idx"): os.replace(work / cid / f"{cid}.{ext}.tmp", folder / f"{cid}.{ext}")
            write_json(folder / "meta.json", dict(bin=sha(folder / f"{cid}.bin"), idx=sha(folder / f"{cid}.idx"), **info))
            report["built"][cid] = info
        shutil.rmtree(work, ignore_errors=True)
    out = {cid: tuple(entry(cid, base) / f"{cid}.{ext}" for ext in ("bin", "idx")) for cid in IDS}
    for folders in (cache / cid for cid in IDS):                   # keep the newest few per outfit
        for old in sorted((p for p in folders.iterdir() if p.is_dir()), key=lambda p: p.stat().st_mtime)[:-4]:
            if old != out[folders.name][0].parent: shutil.rmtree(old, ignore_errors=True)
    return out, report


# ---------------------------------------------------------------- cloth.lua: what the gear does
HINGE_LINE = re.compile(r'(\[10\] = \{name = "hood", flap = \{hood = true, pivot = )\{[^}]*\}(, max = )([-\d.]+)(\}\},)')

def cloth_lua(text, specs, built, original=None):
    """cloth.lua with gear 10 as the specs say. A fixed hood (gear 0) needs nothing: no triangle carries gear 10."""
    hinges = []
    for s in specs.values():
        gear = built.get(s["name"])
        if gear != HOOD_GEAR: continue
        hinge = s.get("gear", {}).get("hinge")
        if not hinge or "max" not in hinge:
            raise Stop(f"{s['name']}: gear 10 swings it over the head face down. Fix it (\"gear\": {{\"id\": 0}}) or give "
                       f"\"hinge\": {{\"max\": <= {HINGE_LIMIT / 1.15:.2f}}}.")
        if not 0 <= hinge["max"] * 1.15 <= HINGE_LIMIT:
            raise Stop(f"{s['name']}: hinge max {hinge['max']} lets it swing {hinge['max'] * 1.15:.2f} rad (limit {HINGE_LIMIT})")
        hinges.append((hinge["max"], hinge.get("pivot", [0, 1.6, 42.6])))
    if len({json.dumps(h) for h in hinges}) > 1: raise Stop("two garments want different gear 10 hinges")
    if not HINGE_LINE.search(text): raise Stop("cloth.lua: the gear 10 line is not where expected; not edited")
    if not hinges:
        return HINGE_LINE.sub(lambda m: original, text) if original else text
    top, pivot = hinges[0]
    values = ", ".join(f"{float(v):g}" for v in pivot)
    return HINGE_LINE.sub(lambda m: f"{m[1]}{{{values}}}{m[2]}{float(top):g}{m[4]}", text)


# ---------------------------------------------------------------- stage and checks
def check_outfit(cid, bin_path, idx_path):
    import numpy as np
    v = np.fromfile(bin_path, np.float32).reshape(-1, 17); i = np.fromfile(idx_path, np.uint32)
    assert len(i) % 3 == 0 and i.max() < len(v), f"{cid}: bad indices"
    assert np.isfinite(v).all() and v[:, 8:12].min() >= 0 and v[:, 8:12].max() < 19, f"{cid}: bad corners"
    return sorted(int(g) for g in np.unique(np.floor((v[i, 6] + 0.5) * 0.5)) if g)

def stale_files(outfits, specs, state):
    """files in mod/ that neither this builder nor an earlier ship made: a superseded builder's output, or a hand edit."""
    known = set(state.get("known", []))
    out = []
    for cid in IDS:
        for built, ext in zip(outfits[cid], ("bin", "idx")):
            now = sha(MOD / OUTFITS / f"{cid}.{ext}")
            if now not in (sha(built), sha(CLOTH / "data" / "outfits" / f"{cid}.{ext}")) and now not in known:
                out.append(f"{cid}.{ext}")
    lua = sha(MOD / OUTFITS / "outfits.lua")
    written = read_json(look.WRITTEN, [])
    if lua not in known and lua not in written and lua not in {hashlib.sha256(look.generate(s)).hexdigest()
                                                             for s in ([], list(specs.values()))}:
        out.append("outfits.lua")
    return out

def make_stage(outfits, specs, state, force):
    stage = WORK / "stage" / "um_player3d"
    shutil.rmtree(stage, ignore_errors=True)
    shutil.copytree(MOD, stage)
    for cid in IDS:
        for built, ext in zip(outfits[cid], ("bin", "idx")): shutil.copyfile(built, stage / OUTFITS / f"{cid}.{ext}")
    look.write(stage / OUTFITS / "outfits.lua", list(specs.values()), force)
    gears = {}
    for s in specs.values():
        gears[s["name"]] = s.get("gear", {}).get("id", "auto")
        if gears[s["name"]] == "auto": gears[s["name"]] = garment.GEAR.get(s.get("replaces"), 0)
    lua = (stage / "files" / "cloth.lua")
    text = lua.read_bytes().decode("utf-8")
    new = cloth_lua(text, specs, gears, state.get("hinge_original"))
    if new != text: lua.write_bytes(new.encode("utf-8"))
    return stage, (HINGE_LINE.search(text).group(0) if new != text else None)

def expected_tests(text, specs):
    """swarm/cloth/tests.lua lists each outfit's gear; take off what a garment replaces and add what it carries."""
    names = {9: "FRONT", 10: "HOOD", 11: "JACKET"}
    start = text.index("local want = {"); end = text.index("\nfor name, ids in pairs(want)", start)
    block = text[start:end]
    for s in specs.values():
        old = garment.GEAR.get(s.get("replaces"), 0)
        new = s.get("gear", {}).get("id", "auto")
        new = old if new == "auto" else int(new)
        if old == new: continue
        if old not in names: raise Stop(f"{s['name']}: tests.lua expects gear {old} on its wearers; adapt expected_tests")
        for w in s.get("wearers", []):
            block, n = re.subn(rf"(\b{w} = \{{)([^}}]*)\}}",
                               lambda m: m[1] + ", ".join(x for x in m[2].split(", ") if x != names[old]) + "}", block)
            if new: raise Stop(f"{s['name']}: gear changes from {old} to {new}; adapt expected_tests")
    return text[:start] + block + text[end:]

def expected_smoke(text, specs):
    """swarm/cloth/smoke.lua expects the gear of a merc."""
    old = 'table.concat(Cloth.M.ids, ",") == "1,2,10"'
    gone = [garment.GEAR.get(s.get("replaces"), 0) for s in specs.values()
            if "merc" in s.get("wearers", []) and s.get("gear", {}).get("id", "auto") == 0]
    if not gone: return text
    if old not in text: raise Stop("smoke.lua no longer has the gear line expected_smoke adapts")
    left = ",".join(str(g) for g in (1, 2, 10) if g not in gone)
    return text.replace(old, f'table.concat(Cloth.M.ids, ",") == "{left}"')

def run_tests(stage, specs):
    """the cloth tests, smoke test and same.py on a sandbox holding the staged files, then studio/tests."""
    box = WORK / "sandbox"
    shutil.rmtree(box, ignore_errors=True)
    here = box / "swarm" / "cloth"; files = box / "mod" / "um_player3d" / "files"
    shutil.copytree(stage / "files", files)
    (here / "data" / "outfits").mkdir(parents=True)
    for p in (stage / OUTFITS).glob("*.[bi][di][nx]"): shutil.copyfile(p, here / "data" / "outfits" / p.name)
    for p in (MOD / OUTFITS).glob("*.[bi][di][nx]"): shutil.copyfile(p, files / "data" / "outfits" / p.name)   # same.py's "installed"
    for name in ("harness.lua", "same.py"): shutil.copyfile(CLOTH / name, here / name)
    (here / "smoke.lua").write_text(expected_smoke((CLOTH / "smoke.lua").read_text(encoding="utf-8"), specs), encoding="utf-8")
    for name in ("cloth.lua", "renderer.lua"): shutil.copyfile(stage / "files" / name, here / name)
    tests = (CLOTH / "tests.lua").read_text(encoding="utf-8")
    (here / "tests.lua").write_text(expected_tests(tests, specs), encoding="utf-8")
    lua = str(LAB / "out" / "anims" / "scripts" / "runlua.py")
    runs = {"cloth tests": [lua, (here / "tests.lua").as_posix(), here.as_posix()],
            "smoke": [lua, (here / "smoke.lua").as_posix(), here.as_posix()],
            "same.py": [str(here / "same.py")],
            "look tests": [str(HERE / "look.py"), "--test"]}
    for p in sorted((HERE / "tests").glob("test_*.py")): runs[p.name] = [str(p)]
    results, failed = {}, []
    for name, cmd in runs.items():
        t = time.time()
        for attempt in (1, 2, 3):
            r = subprocess.run([sys.executable, "-B"] + cmd, capture_output=True, text=True, errors="replace", cwd=HERE)
            out = r.stdout + r.stderr
            bad = r.returncode != 0 or (name == "cloth tests" and not re.search(r"\b0 failed", out)) or \
                  (name == "smoke" and "smoke ok" not in out)
            # one check counts falls that differ from run to run (stock files fail it now and then too): only it is retried
            flaky = bad and [l for l in out.splitlines() if l.startswith("FAIL")] and \
                all("cap is lost in most falls" in l for l in out.splitlines() if l.startswith("FAIL"))
            if not flaky: break
            print(f"  {name}: retrying the known run-to-run check (attempt {attempt} failed)")
        if name == "same.py":                                  # only the replaced items may be missing
            worn = {w for s in specs.values() for w in s.get("wearers", [])}
            lost = [m[1] for m in re.finditer(r"^(\w+)\s+installed \d+ built \d+ missing (\d+)", out, re.M)
                    if int(m[2]) and m[1] not in worn]
            if lost: bad = True; out += f"\nlost triangles on outfits without a garment: {lost}"
        results[name] = dict(ok=not bad, seconds=round(time.time() - t, 2), attempts=attempt)
        (WORK / "logs").mkdir(parents=True, exist_ok=True)
        (WORK / "logs" / f"{name.replace(' ', '_')}.txt").write_text(out, encoding="utf-8")
        if bad: failed.append(name); print(f"FAILED {name}:\n" + "\n".join(out.splitlines()[-25:]))
    return results, failed


# ---------------------------------------------------------------- install, verify, roll back
def owned():
    """the files of mod/um_player3d this tool writes."""
    return [f"{OUTFITS}/{cid}.{ext}" for cid in IDS for ext in ("bin", "idx")] + [f"{OUTFITS}/outfits.lua", "files/cloth.lua"]

def copy(src, dst):
    dst.parent.mkdir(parents=True, exist_ok=True)
    tmp = dst.with_name(dst.name + ".tmp"); shutil.copyfile(src, tmp); os.replace(tmp, dst)

def backup(game, label=""):
    folder = WORK / "backups" / (time.strftime("%Y%m%d_%H%M%S") + label)
    folder.mkdir(parents=True)
    shutil.copytree(MOD, folder / "mod" / "um_player3d")
    if game.exists(): shutil.copytree(game, folder / "game" / "um_player3d")
    write_json(folder / "state.json", read_json(WORK / "state.json", {}))
    assert tree(folder / "mod" / "um_player3d") == tree(MOD), "backup of mod/ is not complete"
    return folder

def install(folder):
    r = subprocess.run(["powershell", "-NoProfile", "-ExecutionPolicy", "Bypass", "-File", str(INSTALLER), str(folder)],
                       capture_output=True, text=True, errors="replace")
    print((r.stdout + r.stderr).strip())
    if r.returncode: raise Stop("the installer failed")

def differences(a, b):
    x, y = tree(a), tree(b)
    return sorted(k for k in x.keys() | y.keys() if x.get(k) != y.get(k))

def game_check(wearers, capture):
    if capture is None:
        capture = WORK / "capture_request"
        shutil.rmtree(capture, ignore_errors=True); capture.mkdir(parents=True)
        jobs = ", ".join(f'{{outfit = "{w}"}}' for w in wearers)
        (capture / "um3d_capture.lua").write_text(f'return {{prefix = "um3d_cap_", jobs = {{{jobs}}}}}\n', encoding="ascii")
        if not wearers: (capture / "um3d_capture.lua").unlink()
    out = WORK / "ingame" / time.strftime("%Y%m%d_%H%M%S")
    r = subprocess.run(["powershell", "-NoProfile", "-ExecutionPolicy", "Bypass", "-File", str(HERE / "tests" / "game_check.ps1"),
                        "-Out", str(out), "-Capture", str(capture)], capture_output=True, text=True, errors="replace")
    text = (r.stdout + r.stderr).strip(); print(text)
    log = (out / "um_log.txt").read_text(encoding="utf-8", errors="replace") if (out / "um_log.txt").exists() else ""
    problems = []
    if r.returncode: problems.append("game check script failed")
    if "SAVES CHANGED" in text: problems.append("savegames changed")
    if "mods: ok" not in log: problems.append("the log never said 'mods: ok'")
    if "selftest written" not in log: problems.append("the renderer self-test did not write its picture")
    if re.search(r"FAILED|um3d: .*(error|sprites shown)", log): problems.append("the log reports a mod error")
    if (capture / "um3d_capture.lua").exists() and not re.search(r"capture: [1-9]\d* written, 0 failed", log):
        problems.append("outfit capture missing or failed (is the capture hook in the installed renderer.lua?)")
    return out, problems

def rollback(game):
    if game_running(): raise Stop("Intravenous 3 is running; close it first. Nothing changed.")
    backups = [p for p in sorted((WORK / "backups").glob("2*")) if not p.name.endswith("_pre_rollback") and not (p / "used").exists()]
    if not backups: raise Stop("no install to roll back")
    last = backups[-1]
    backup(game, "_pre_rollback")
    for rel in owned(): copy(last / "mod" / "um_player3d" / rel, MOD / rel)
    install(last / "game" / "um_player3d")
    bad = differences(last / "game" / "um_player3d", game) + [r for r in owned() if sha(MOD / r) != sha(last / "mod" / "um_player3d" / r)]
    if bad: raise Stop(f"rollback left differences: {bad}")
    write_json(WORK / "state.json", read_json(last / "state.json", {}))
    (last / "used").write_text("rolled back")
    print(f"rolled back to {last}; game and mod/ outfit files verified by hash")


# ---------------------------------------------------------------- the command
def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("garment", nargs="*")
    ap.add_argument("--install", action="store_true"); ap.add_argument("--check", action="store_true")
    ap.add_argument("--rollback", action="store_true"); ap.add_argument("--force", action="store_true")
    ap.add_argument("--no-launch", action="store_true"); ap.add_argument("--jobs", type=int, default=min(8, os.cpu_count() or 4))
    ap.add_argument("--capture", type=pathlib.Path)
    ap.add_argument("--unapproved", action="store_true", help="install a shape the editor has no matching approval for")
    a = ap.parse_args(argv)
    started, times = time.time(), {}
    def mark(name, since): times[name] = round(time.time() - since, 2)
    lock = only_one_run()
    state = read_json(WORK / "state.json", {})
    game = game_mod()
    if a.rollback:
        rollback(game); print(f"seconds: {time.time() - started:.1f}"); return 0

    names = list(dict.fromkeys(state.get("garments", []) + a.garment))
    specs = {}
    for n in names:
        specs[n] = garment.load(n); specs[n]["name"] = n
    print(f"garments: {', '.join(names) or 'none (stock outfits)'}")
    waiting = unapproved(specs)
    if a.install and waiting:
        if not a.unapproved:
            raise Stop(f"not approved in the editor: {', '.join(waiting)}. Approve and save it there, or --unapproved. "
                       f"Nothing was installed.")
        print(f"installing without approval (--unapproved): {', '.join(waiting)}")

    t = time.time()
    outfits, report = build(specs, a.jobs)
    mark("build", t)
    print(f"built {len(report['built'])} outfits, reused {len(report['reused'])} ({times['build']} s, {a.jobs} jobs)")

    stale = stale_files(outfits, specs, state)
    if a.check:
        changed = [r for cid in IDS for built, ext in zip(outfits[cid], ("bin", "idx"))
                   for r in [f"{OUTFITS}/{cid}.{ext}"] if sha(MOD / r) != sha(built)]
        print("mod/ files that differ from a build of the shipped garments:", changed or "none")
        print("mod/ files no known builder made (stale or hand edited):", stale or "none")
        print("game files that differ from mod/:", differences(MOD, game) or "none")
        return 1 if changed or stale or differences(MOD, game) else 0
    if stale and not a.force:
        raise Stop(f"mod/ holds files this builder did not make: {stale}. A superseded builder or a hand edit; "
                   f"look, then --force to replace them.")

    t = time.time()
    for cid in IDS: check_outfit(cid, *outfits[cid])
    stage, hinge_line = make_stage(outfits, specs, state, a.force)
    mark("stage", t)
    changes = differences(stage, game)
    print("files that differ from the installed game:", changes or "none")

    t = time.time()
    results, failed = run_tests(stage, specs)
    mark("tests", t)
    for name, r in results.items(): print(f"  {'ok  ' if r['ok'] else 'FAIL'} {name} ({r['seconds']} s)")
    if failed: raise Stop(f"tests failed: {', '.join(failed)}. Nothing was installed.")

    problems, shots = [], None
    if a.install:
        if game_running(): raise Stop("Intravenous 3 is running; close it first. Nothing was installed.")
        t = time.time()
        if changes:                        # nothing to change = no new backup, so --rollback still means the last real change
            saved = backup(game)
            print(f"backup: {saved}")
            for rel in owned():
                if sha(MOD / rel) != sha(stage / rel): copy(stage / rel, MOD / rel)
            known = set(state.get("known", [])) | {sha(MOD / r) for r in owned()} | {sha(saved / "mod" / "um_player3d" / r) for r in owned()}
            state = dict(state, garments=names, known=sorted(known), files={r: sha(MOD / r) for r in owned()}, backup=saved.name)
            if hinge_line: state.setdefault("hinge_original", hinge_line)
            write_json(WORK / "state.json", state)
            install(MOD)
        else:
            print("the game already has these files; nothing to install")
        wrong = differences(MOD, game) + [r for r in owned() if sha(game / r) != sha(stage / r)]
        if wrong: raise Stop(f"installed files differ from what was built: {wrong}. Use --rollback.")
        mark("install", t)
        print(f"installed and verified: {len(tree(game))} files match by hash")
        if not a.no_launch:
            t = time.time()
            wearers = list(dict.fromkeys(w for s in specs.values() for w in s.get("wearers", []))) or ["gideon"]
            shots, problems = game_check(wearers, a.capture)
            mark("game check", t)
            print(f"game check pictures and log: {shots}")
    else:
        print(f"staged in {stage}; nothing installed (--install to install)")

    mark("total", started)
    write_json(WORK / "last_run.json", dict(garments=names, installed=a.install, seconds=times, build=report, tests=results,
                                            changed=changes, game=str(shots) if shots else None, problems=problems))
    print("seconds:", ", ".join(f"{k} {v}" for k, v in times.items()))
    if problems: print("PROBLEMS: " + "; ".join(problems) + ". --rollback puts the previous install back."); return 1
    print("SHIPPED" if a.install else "OK")
    return 0

if __name__ == "__main__":
    sys.exit(main())
