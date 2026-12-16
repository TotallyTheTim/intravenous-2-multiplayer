"""Is render.py what the game draws? The game (renderer.lua's dev-only capture hook) draws the same meshes, bones and
colours with its real shaders; this compares pixel for pixel. The game is the truth.

    python -B studio/lib/parity.py request [outfit ...]   writes out/studio/parity/request/ (no game needed)
    python -B studio/lib/parity.py install                copies it into the game's save folder: run in a REAL terminal
                                                          (%APPDATA% writes from tool shells are virtualised here), with
                                                          this renderer.lua installed; then start the game (agent 6 only)
    python -B studio/lib/parity.py collect                after um_log.txt says "capture: N written": copies the pictures back
    python -B studio/lib/parity.py compare                pixel match, out/studio/parity/{parity.json, diff.png}

compare renders again with the current code from the saved inputs, so a renderer change needs no new game run."""
import json, os, pathlib, shutil, sys
import numpy as np
from PIL import Image, ImageDraw

sys.dont_write_bytecode = True
HERE = pathlib.Path(__file__).resolve().parent
if str(HERE) not in sys.path: sys.path.append(str(HERE))
import scene, render

OUT = scene.LAB / "out" / "studio" / "parity"; REQUEST = OUT / "request"; CAPTURE = OUT / "capture"
SAVE = pathlib.Path(os.environ.get("APPDATA", "")) / "intravenous3_borderline"
PREFIX = "um3d_cap_"
DEFAULT = ["gideon", "merc", "bandit4", "police", "ped1", "chef"]
KEYS = ["top"] + [f"death{k}" for k in range(1, 9)]

def lua(v):
    if isinstance(v, dict): return "{" + ",".join(f"{k}={lua(x)}" for k, x in v.items()) + "}"
    if isinstance(v, (list, tuple)): return "{" + ",".join(lua(x) for x in v) + "}"
    if isinstance(v, str): return json.dumps(v)
    if isinstance(v, bool): return "true" if v else "false"
    return repr(float(v)) if isinstance(v, (float, np.floating)) else str(int(v))

def request(names):
    shutil.rmtree(REQUEST, ignore_errors=True); REQUEST.mkdir(parents=True)
    jobs = []
    for name in names:
        ctx = scene.outfit(name)
        mesh = f"{PREFIX}in_{name}.bin"
        ctx.verts.tofile(REQUEST / mesh)
        for pose in KEYS:
            if pose.startswith("death") and scene.sprite(name, pose) is None: continue
            p = scene.pose(name, pose)
            gone = render.dropped_gear(ctx, pose, [])
            index = f"{PREFIX}in_{name}{'_bare' if gone else ''}.idx"
            ctx.idx[~np.isin(ctx.gear, list(gone))].astype(np.uint32).tofile(REQUEST / index)
            jobs.append(dict(name=f"{name}_{pose}", outfit=name, size=scene.SIZE, mid=float(p["mid"]), down=float(p["down"]),
                             bones=[[float(x) for x in np.float32(b).ravel()] for b in p["bones"]], debug=True, mesh=mesh, index=index,
                             look={k: ctx.look[k] for k in ("ramps", "cuts", "cutsDown", "cavity", "rim")}))
    # and one of each as installed (mesh and outfits.lua in the game's mod folder), for a check of what is shipped
    installed = [dict(name=f"{n}_installed", outfit=n) for n in names]
    text = "return {prefix = " + json.dumps(PREFIX) + ", jobs = {\n" + ",\n".join(lua(j) for j in jobs + installed) + "\n}}\n"
    (REQUEST / "um3d_capture.lua").write_text(text)
    (REQUEST / "jobs.json").write_text(json.dumps(jobs))
    print(f"{len(jobs)} + {len(installed)} jobs in {REQUEST}")

def install():
    assert SAVE.is_dir(), f"no save folder {SAVE}"
    for f in REQUEST.glob("um3d_*"):
        shutil.copy(f, SAVE / f.name)
    (SAVE / (PREFIX + "done.txt")).unlink(missing_ok=True)
    print(f"request is in {SAVE}; start the game with this mod/um_player3d/files/renderer.lua installed")

def collect():
    done = SAVE / (PREFIX + "done.txt")
    assert done.exists(), f"no {done}: the capture has not run (or this shell sees a virtualised %APPDATA%)"
    shutil.rmtree(CAPTURE, ignore_errors=True); CAPTURE.mkdir(parents=True)
    n = 0
    for f in SAVE.glob(PREFIX + "*"):
        if not f.name.startswith(PREFIX + "in_"): shutil.copy(f, CAPTURE / f.name); n += 1
        f.unlink()                                                   # only files this capture made
    print(done.name, (CAPTURE / done.name).read_text().strip(), f"- {n} files in {CAPTURE}")

# ---------------------------------------------------------------- comparing
def ours(job):
    verts = np.fromfile(REQUEST / job["mesh"], np.float32).reshape(-1, 17)
    tris = np.fromfile(REQUEST / job["index"], np.uint32).astype(np.int64).reshape(-1, 3)
    used, inv = np.unique(tris, return_inverse=True)
    bones = np.array(job["bones"]).reshape(-1, 4, 4)
    s = render.samples(verts[used], inv.reshape(-1, 3), bones, job["size"])
    return render.passes(s, job["look"], job["down"], job["mid"], job["size"]), render.shrink(s, job["size"])

def differ(game, mine):
    """(pixels either has, pixels not identical, of those: on in one picture only)."""
    a, b = game[..., 3] > 127, mine[..., 3] > 127
    used = a | b
    bad = used & ((a != b) | (np.abs(game[..., :3].astype(int) - mine[..., :3].astype(int)).max(-1) > 1))
    return int(used.sum()), int(bad.sum()), int((a ^ b).sum())

def buffers(job, small0, small1):
    """how far the per pixel values before shading agree, to find which pass is off."""
    size = job["size"]; path = CAPTURE / f"{PREFIX}{job['name']}.small0"
    if not path.exists(): return {}
    g0 = np.frombuffer(path.read_bytes(), np.float16).reshape(size, size, 4).astype(np.float32)
    g1 = np.frombuffer(path.with_suffix(".small1").read_bytes(), np.float16).reshape(size, size, 4).astype(np.float32)
    on = (g0[..., 3] > 0) | (small0[..., 3] > 0)
    share = lambda x: round(100 * float(x[on].mean()), 2)
    return dict(coverage=share(g0[..., 3] == small0[..., 3]), material=share(g0[..., 0] == small0[..., 0]), part=share(g0[..., 1] == small0[..., 1]),
                height=share(np.abs(g0[..., 2] - small0[..., 2]) <= 0.05), normal=share(np.abs(g1[..., :3] - small1[..., :3]).max(-1) <= 0.01),
                relief=share(np.abs(g1[..., 3] - small1[..., 3]) <= 0.01))

def compare():
    jobs = json.loads((REQUEST / "jobs.json").read_text())
    rows, cells, missing = {}, [], []
    for job in jobs:
        path = CAPTURE / f"{PREFIX}{job['name']}.png"
        if not path.exists(): missing.append(job["name"]); continue
        game = np.array(Image.open(path).convert("RGBA")); mine, (s0, s1) = ours(job)
        used, bad, shape = differ(game, mine)
        rows[job["name"]] = dict(pixels=used, wrong=bad, silhouette=shape, match=round(100 * (1 - bad / max(used, 1)), 2), buffers=buffers(job, s0, s1))
        cells.append((rows[job["name"]]["match"], job["name"], mine, game))
    assert rows, f"no captured pictures in {CAPTURE}"
    total = sum(r["pixels"] for r in rows.values()); wrong = sum(r["wrong"] for r in rows.values())
    report = dict(match=round(100 * (1 - wrong / total), 2), pixels=total, wrong=wrong, silhouette=sum(r["silhouette"] for r in rows.values()),
                  pictures=len(rows), missing=missing,
                  worst=min(r["match"] for r in rows.values()),
                  stages={k: round(float(np.mean([r["buffers"][k] for r in rows.values() if r["buffers"]])), 2)
                          for k in next((r["buffers"] for r in rows.values() if r["buffers"]), {})})
    installed = {}
    for f in CAPTURE.glob(f"{PREFIX}*_installed.png"):
        name = f.stem[len(PREFIX):-len("_installed")]
        game = np.array(Image.open(f).convert("RGBA"))
        used, bad, _ = differ(game, render.render(scene.outfit(name), "top"))
        installed[name] = round(100 * (1 - bad / max(used, 1)), 2)
    report["installed_top"] = installed
    (OUT / "parity.json").write_text(json.dumps(dict(report, each=rows), indent=1))
    # the eight worst: ours | game | differing pixels in magenta
    z = 5; side = scene.SIZE * z
    sheet = Image.new("RGB", (side * 3, side * min(8, len(cells))), (112, 113, 122)); d = ImageDraw.Draw(sheet)
    for i, (match, name, mine, game) in enumerate(sorted(cells, key=lambda c: c[0])[:8]):
        mark = game.copy()
        bad = ((mine[..., 3] > 127) != (game[..., 3] > 127)) | (np.abs(mine[..., :3].astype(int) - game[..., :3]).max(-1) > 1)
        mark[bad] = (255, 0, 255, 255)
        for j, img in enumerate((mine, game, mark)):
            im = Image.fromarray(img, "RGBA").resize((side, side), Image.NEAREST); sheet.paste(im, (j * side, i * side), im)
        d.text((3, i * side + 3), f"{name} {match}%: ours | game | differs", fill=(255, 255, 255))
    sheet.save(OUT / "diff.png")
    print(json.dumps(report, indent=1)); print(OUT / "parity.json", OUT / "diff.png")

if __name__ == "__main__":
    cmd = sys.argv[1] if len(sys.argv) > 1 else ""
    if cmd == "request": request(sys.argv[2:] or DEFAULT)
    elif cmd == "install": install()
    elif cmd == "collect": collect()
    elif cmd == "compare": compare()
    else: print(__doc__)
