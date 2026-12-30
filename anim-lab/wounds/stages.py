"""python -B stages.py [scene ...]: films all weapon scenes with today's code and the old copy, five at a time, and one contact strip -> out/gore/film/all.png"""
import sys, subprocess, pathlib, glob
from concurrent.futures import ThreadPoolExecutor
from PIL import Image, ImageDraw
HERE = pathlib.Path(__file__).resolve().parent; O = HERE.parent / "out" / "gore" / "film"
S = sys.argv[1:] or [f"{w}_{p}" for w in ("pistol", "rifle", "heavy", "shotgun") for p in ("head", "chest", "armL", "legL")] + ["grenade_near", "grenade_far", "mine_near"]
def one(j): return " ".join(j), subprocess.run([sys.executable, "-B", str(HERE / "stage.py"), *j], capture_output=True, text=True).stdout.strip()
for s, r in ThreadPoolExecutor(5).map(one, [(s, *o) for s in S for o in ((), ("old",))]): print(s, "|", " ".join(l[:70] for l in r.split("\n") if not l.startswith("WEAR")))
rows = []
for s in S:
    f = sorted(O.glob(f"{s}_new_[0-9]*.rgba"))
    if not f: continue
    lab = (O / f"{s}_new.txt").read_text(encoding="utf8").split("\n"); k = len(f)
    first = lab.index(next(l for l in lab if l != "Unhurt"))
    row = Image.new("RGB", (6 * 262, 276), "white"); d = ImageDraw.Draw(row)
    for q, i in enumerate((first + 1, first + 4, first + 10, first + (k - first) // 3, first + (k - first) // 2, k - 1)):
        b = f[min(i, k - 1)].read_bytes(); n = int((len(b) / 4) ** .5)
        row.paste(Image.frombytes("RGBA", (n, n), b).convert("RGB").crop((16, 0, 144, 128) if n == 160 else (0, 0, n, n)).resize((256, 256), 0), (q * 262, 18)); d.text((q * 262, 2), f"{s} {i} {lab[min(i,k-1)]}", fill="black")
    rows.append(row)
im = Image.new("RGB", (6 * 262, 276 * len(rows)))
for i, r in enumerate(rows): im.paste(r, (0, i * 276))
im.save(O / "all.png")
for i, s in enumerate(S):                                      # and the page's sheets: 16 frames a row
    for tag in ("old", "new"):
        f = sorted(O.glob(f"{s}_{tag}_[0-9]*.rgba")); n = int((f[0].stat().st_size / 4) ** .5)
        c = 40 if n == 288 else 0; m = n - 2 * c; sheet = Image.new("RGB", (16 * m, -(-len(f) // 16) * m))
        for k, p in enumerate(f): sheet.paste(Image.frombytes("RGBA", (n, n), p.read_bytes()).convert("RGB").crop((c // 2, c // 2, c // 2 + m, c // 2 + m)), (k % 16 * m, k // 16 * m))
        (HERE.parent / "out/gore/page").mkdir(exist_ok=True); sheet.quantize(255).save(HERE.parent / f"out/gore/page/{s}_{tag}.png", optimize=True)
for i in range(0, len(rows), 5): im.crop((0, i * 276, im.width, min(im.height, (i + 5) * 276))).save(O / f"all_{i // 5}.png")
