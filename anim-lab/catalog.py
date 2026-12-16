"""Phase 1b: parse the sprite atlases into catalog.json and render contact sheets (all local, git-ignored out/)."""
import json, re, sys, pathlib
from PIL import Image
RAW = pathlib.Path("raw"); OUT = pathlib.Path("out"); OUT.mkdir(exist_ok=True)
SHEETS = ["bs_actor_animations", "bs_actor_animations_iv3", "bs_actor_animations_iv2goons", "bs_actor_animations_iv3_prologue"]
LINE = re.compile(r"^(\S+) = (\d+) (\d+) (\d+) (\d+)\s*$")

def load():
    cat = {}
    for s in SHEETS:
        for line in (RAW / f"textures__spritesheets__{s}.txt").read_text().splitlines():
            m = LINE.match(line)
            if not m: continue
            x, y, w, h = map(int, m.groups()[1:])
            for name in m.group(1).split("|"):  # "a|b = rect": frames a and b share one picture
                mm = re.match(r"^(.*)_(\d+)$", name)
                if not mm: continue
                anim, idx = mm.group(1), int(mm.group(2))
                cat.setdefault(s, {}).setdefault(anim, {})[idx] = [x, y, w, h]
    return cat

def sheet(cat, s, anim, scale=4, path=None):
    im = Image.open(RAW / f"textures__spritesheets__{s}.png").convert("RGBA")
    fr = cat[s][anim]; idx = sorted(fr)
    cw = max(fr[i][2] for i in idx) * scale + 8; ch = max(fr[i][3] for i in idx) * scale + 8
    cols = min(len(idx), 10); rows = (len(idx) + cols - 1) // cols
    out = Image.new("RGBA", (cols * cw, rows * ch), (40, 40, 48, 255))
    for k, i in enumerate(idx):
        x, y, w, h = fr[i]
        f = im.crop((x, y, x + w, y + h)).resize((w * scale, h * scale), Image.NEAREST)
        out.alpha_composite(f, ((k % cols) * cw + 4, (k // cols) * ch + 4))
    out.save(path or OUT / f"{s}__{anim}.png")

if __name__ == "__main__":
    cat = load()
    (OUT / "catalog.json").write_text(json.dumps({s: {a: {str(i): r for i, r in sorted(f.items())} for a, f in d.items()} for s, d in cat.items()}))
    print({s: len(d) for s, d in cat.items()}, "animations per sheet")
    for a in sys.argv[1:]:
        for s in SHEETS:
            if a in cat.get(s, {}): sheet(cat, s, a); print("sheet", s, a)
