"""Game frames above, candidate clips (same number of frames) below: work/cmp_<key>.png.  python compare.py [key ...]"""
import sys, os, hashlib, json
import numpy as np
from PIL import Image, ImageDraw
from common import *
from render import render_clip
from cands import C
os.chdir(LAB)
sys.path.insert(0, str(LAB))
from catalog import load, RAW
cat = load(); _img = {}
def sprite(name):
    for s in cat:
        if name in cat[s]:
            if s not in _img: _img[s] = Image.open(RAW / f"textures__spritesheets__{s}.png").convert("RGBA")
            fr = cat[s][name]; return [_img[s].crop((x, y, x + w, y + h)) for x, y, w, h in (fr[i] for i in sorted(fr))]
    raise KeyError(name)

def tag(spec): return hashlib.md5(json.dumps(spec, sort_keys=True, default=str).encode()).hexdigest()[:10]
def label(s):
    if "parts" in s: return " + ".join(label(p) for p in s["parts"])
    return s["action"] + ("".join(f" {k}={v}" for k, v in s.items() if k in ("t0", "t1", "mirror", "square", "gun")))
def build(spec, count, rig="player"):
    """the candidate as a clip file of `count` frames; parts are exported one by one and joined."""
    flat = spec["parts"] if "parts" in spec else [spec]
    jobs, files = [], []
    for p in flat:
        j = dict(p, count=p.get("count", count)); f = ANIMS / "work" / "cand" / f"{rig}_{tag(dict(j, rig=rig))}.bin"; files.append(f)
        if not f.exists(): jobs.append(dict(j, out=f))
    if jobs: blender(rig, jobs, "cand_" + rig)
    if len(files) == 1: return files[0]
    out = ANIMS / "work" / "cand" / f"{rig}_{tag([str(f) for f in files])}.bin"
    out.write_bytes(b"".join(f.read_bytes() for f in files)); return out

def crop_game(f):
    c = Image.new("RGBA", (80, 80)); c.alpha_composite(f, ((80 - f.width) // 2, (80 - f.height) // 2)); return c
def pick(n, k=10): return list(range(n)) if n <= k else [round(i * (n - 1) / (k - 1)) for i in range(k)]
def cell(a, Z): return a.resize((80 * Z, 80 * Z), Image.NEAREST)
def strip(key, Z=3):
    name, specs = C[key]; game = sprite(name); n = len(game); idx = pick(n)
    rows = [("GAME " + name + f"  ({n} frames)", [crop_game(game[i]) for i in idx])]
    for s in specs:
        frames = render_clip("player", build(s, n))
        ids = [round(i * (len(frames) - 1) / max(n - 1, 1)) for i in idx]
        rows.append((label(s), [Image.fromarray(frames[i]).crop((24, 24, 104, 104)) for i in ids]))
    im = Image.new("RGBA", (80 * Z * len(idx), len(rows) * (80 * Z) ), (90, 92, 100, 255)); d = ImageDraw.Draw(im)
    for r, (lab, fr) in enumerate(rows):
        for k, a in enumerate(fr): im.alpha_composite(cell(a, Z), (k * 80 * Z, r * 80 * Z))
        d.text((3, r * 80 * Z + 2), lab, fill=(255, 255, 0) if r == 0 else (255, 255, 255)); d.line((0, r * 80 * Z, im.width, r * 80 * Z), fill=(30, 30, 40))
    im.convert("RGB").save(ANIMS / "work" / f"cmp_{key}.png")

if __name__ == "__main__":
    keys = sys.argv[1:] or list(C)
    # export everything missing in one Blender run first
    jobs = {}
    for k in keys:
        n = len(sprite(C[k][0]))
        for s in C[k][1]:
            for p in (s["parts"] if "parts" in s else [s]):
                j = dict(p, count=p.get("count", n)); f = ANIMS / "work" / "cand" / f"player_{tag(dict(j, rig='player'))}.bin"
                if not f.exists(): jobs[str(f)] = dict(j, out=f)
    if jobs: print(blender("player", list(jobs.values()), "cand_all"), "exported")
    for k in keys: strip(k)
    # a few comparisons per page, for looking at them
    ims = [Image.open(ANIMS / "work" / f"cmp_{k}.png") for k in keys]
    page, h, p = [], 0, 0
    def flush():
        global page, h, p
        if not page: return
        s = Image.new("RGB", (max(i.width for i in page), sum(i.height + 14 for i in page)), (200, 60, 60)); y = 0
        for i in page: s.paste(i, (0, y)); y += i.height + 14
        s.save(ANIMS / "work" / f"page_{p:02d}.png"); p += 1; page, h = [], 0
    for i in ims:
        if h + i.height > 1900: flush()
        page.append(i); h += i.height + 14
    flush(); print(p, "pages")
