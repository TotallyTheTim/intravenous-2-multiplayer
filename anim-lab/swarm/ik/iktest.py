"""IK test bench for um_player3d, offline:   python anim-lab\\swarm\\ik\\iktest.py [name filter] [--quick]
Runs every IK case (vaults, doors, items, takedowns, bodies, gun holds, reloads, walking) through the mod's own Lua,
once with swarm\\base (before) and once with swarm\\ik on top (after), prints pass/fail and writes out\\*.gif
(600 px wide: side view left, top view right; before above, after below) and out\\index.html.
--quick skips the pictures."""
import json, math, subprocess, sys
from pathlib import Path
from PIL import Image, ImageDraw

HERE = Path(__file__).resolve().parent
LAB = HERE.parent.parent
OUT = HERE / "out"
RUNLUA = LAB / "out" / "anims" / "scripts" / "runlua.py"
MOD = LAB / "mod" / "um_player3d" / "files"
ROOTS = {"before": [LAB / "swarm" / "base", MOD], "after": [HERE, LAB / "swarm" / "base", MOD]}


def lua(which):
    out = OUT / which
    out.mkdir(parents=True, exist_ok=True)
    r = subprocess.run([sys.executable, str(RUNLUA), str(HERE / "iktest.lua"), out.as_posix()] + [p.as_posix() for p in ROOTS[which]],
                       capture_output=True, text=True, timeout=300)
    if r.returncode:
        print(r.stdout, r.stderr)
        raise SystemExit(r.returncode)
    return r.stdout, {s["name"]: s for s in json.loads((out / "results.json").read_text())}


BONES = [("Hips", "Chest"), ("Chest", "Neck"), ("Neck", "Head")]
for q in "LR":
    BONES += [("Chest", "UpperArm." + q), ("UpperArm." + q, "ForeArm." + q), ("ForeArm." + q, "Hand." + q),
              ("Hips", "UpperLeg." + q), ("UpperLeg." + q, "LowerLeg." + q), ("LowerLeg." + q, "Foot." + q)]
COL = {"L": (70, 130, 220), "R": (220, 90, 70), "": (60, 60, 60)}


def along(f):
    """how far the actor has come the way he faces"""
    return f["x"] * math.sin(f["rot"]) - f["y"] * math.cos(f["rot"])


def draw(f, view, centre, scale, size, wall):
    """side = seen from his right, forward to the right; top = forward up"""
    im = Image.new("RGB", size, (236, 234, 228))
    d = ImageDraw.Draw(im)
    w, h = size
    gone = along(f)

    def rel(p):
        """model point -> (forward, right, up)"""
        return (gone - p[1], -p[0], p[2])
    if view == "side":
        pt = lambda r: (w / 2 + (r[0] - centre) * scale, h - 18 - r[2] * scale)
    else:
        pt = lambda r: (w / 2 + r[1] * scale, h / 2 - (r[0] - centre) * scale)
    if wall:
        at, height, thick = wall
        if view == "side":
            a, b = pt((at - thick / 2, 0, 0)), pt((at + thick / 2, 0, height))
            d.rectangle([a[0], b[1], b[0], a[1]], fill=(186, 174, 150))
        else:
            d.rectangle([0, pt((at + thick / 2, 0, 0))[1], w, pt((at - thick / 2, 0, 0))[1]], fill=(200, 190, 168))
    if view == "side":
        d.line([(0, h - 18), (w, h - 18)], fill=(150, 145, 135), width=2)
    j = {n: rel(p) for n, p in f["j"].items()}
    key = (lambda b: j[b[0]][2] + j[b[1]][2]) if view == "top" else (lambda b: j[b[0]][1] + j[b[1]][1])
    for a, b in sorted(BONES, key=key):
        side = b[-1] if b[-2] == "." else ""
        d.line([pt(j[a]), pt(j[b])], fill=COL[side], width=max(3, int(scale)))
    hx, hy = pt(j["Head"])
    r = 3.6 * scale
    d.ellipse([hx - r, hy - r, hx + r, hy + r], outline=(60, 60, 60), width=2)
    for q in "LR":
        x, y = pt(j["Hand." + q])
        d.ellipse([x - 4, y - 4, x + 4, y + 4], fill=COL[q])
    if "target" in f:
        x, y = pt(rel(f["target"]))
        d.line([(x - 6, y - 6), (x + 6, y + 6)], fill=(20, 140, 60), width=3)
        d.line([(x - 6, y + 6), (x + 6, y - 6)], fill=(20, 140, 60), width=3)
    return im


def gif(path, rows):
    """rows = [(label, frames)]; a fixed camera, 600 px wide, half speed"""
    frames = rows[-1][1]
    walls = [(along(f) + f["wall"][0], f["wall"][1], f["wall"][2]) for f in frames if "wall" in f]
    wall = walls[0] if walls else None
    lo, hi = min(map(along, frames)), max(map(along, frames))
    centre = (lo + hi) / 2
    span = hi - lo + 46
    tall = max([p[2] for _, fr in rows for f in fr for p in f["j"].values()] + [wall[1] if wall else 0]) + 8
    scale = min(5.0, 298 / span)
    ph = int(max(tall * scale + 24, span * scale if wall else 190))
    out = []
    for i in range(len(frames)):
        im = Image.new("RGB", (600, len(rows) * (ph + 18)), (120, 116, 108))
        d = ImageDraw.Draw(im)
        for r, (label, fr) in enumerate(rows):
            f = fr[min(i, len(fr) - 1)]
            y = r * (ph + 18)
            d.text((6, y + 3), label + "    side, forward = right   |   top, forward = up", fill=(255, 255, 255))
            im.paste(draw(f, "side", centre, scale, (299, ph), wall), (0, y + 18))
            im.paste(draw(f, "top", centre, scale, (299, ph), wall), (301, y + 18))
        out.append(im)
    out[0].save(path, save_all=True, append_images=out[1:], duration=66, loop=0)


def slug(name):
    return "".join(c if c.isalnum() else "_" for c in name)


def main():
    args = [a for a in sys.argv[1:] if a != "--quick"]
    want = args[0] if args else ""
    _, before = lua("before")
    text, after = lua("after")
    print("\n".join(l for l in text.splitlines() if not (l.startswith("PASS") and " all " in l)))
    nb = sum(1 for s in before.values() if s["fails"])
    na = sum(1 for s in after.values() if s["fails"])
    print("failed before: %d, after: %d, of %d" % (nb, na, len(after)))
    if "--quick" not in sys.argv:
        page = ["<!doctype html><meta charset=utf-8><meta name=viewport content='width=device-width'><title>IK test</title>",
                "<style>body{font:14px system-ui;margin:8px;max-width:600px}img{width:100%}.f{color:#b00}.p{color:#070}</style>",
                "<h1>IK test: %d failed before, %d after, of %d</h1>" % (nb, na, len(after))]
        for s in sorted(after.values(), key=lambda s: s["group"] != "vault"):
            name, b = s["name"], before.get(s["name"])
            if not (want in name if want else s["group"] not in ("reload all", "reload", "legs player", "legs goon")):
                continue
            gif(OUT / (slug(name) + ".gif"), [("BEFORE", b["frames"]), ("AFTER", s["frames"])])
            page.append("<h3>%s</h3><p class=%s>before: %s</p><p class=%s>after: %s</p><img loading=lazy src='%s.gif'>" % (
                name, "f" if b["fails"] else "p", b["fails"] or "pass", "f" if s["fails"] else "p", s["fails"] or "pass", slug(name)))
        (OUT / "index.html").write_text("\n".join(page), encoding="utf-8")
        print("pictures:", OUT / "index.html")
    raise SystemExit(1 if na else 0)


if __name__ == "__main__":
    main()
