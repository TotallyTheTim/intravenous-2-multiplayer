"""Offline IK and ragdoll bench for um_player3d. One command, no game:

    python anim-lab\\bench\\run.py [name filter]

Runs the mod's own Lua (bench.lua, knock.lua) in LuaJIT, prints pass/fail, and draws anim-lab\\bench\\out\\index.html:
side and top-down previews of every situation, and clip-against-IK strips for walking."""
import ctypes, html, json, math, os, subprocess, sys
from pathlib import Path
from PIL import Image, ImageDraw

HERE = Path(__file__).resolve().parent
MOD = HERE.parent / "mod" / "um_player3d" / "files"
OUT = HERE / "out"
LUA = HERE.parent / "out" / "anims" / "scripts" / "runlua.py"


def lua(script):
    r = subprocess.run([sys.executable, str(LUA), str(HERE / script), MOD.as_posix(), OUT.as_posix()], capture_output=True, text=True)
    print(r.stdout, end="")
    if r.returncode:
        print(r.stderr)
        raise SystemExit(r.returncode)
    return r.stdout


BONES = [("Hips", "Chest"), ("Chest", "Neck"), ("Neck", "Head")]
for s in "LR":
    BONES += [("Chest", "UpperArm." + s), ("UpperArm." + s, "ForeArm." + s), ("ForeArm." + s, "Hand." + s),
              ("Hips", "UpperLeg." + s), ("UpperLeg." + s, "LowerLeg." + s), ("LowerLeg." + s, "Foot." + s)]
COL = {"L": (70, 130, 220), "R": (220, 90, 70), "": (60, 60, 60)}


def world(f, p):
    """model point -> world (x right, y down, z up); x = the character's left, -y = forward"""
    c, s = math.cos(f["rot"]), math.sin(f["rot"])
    return (f["x"] - c * p[0] - s * p[1], f["y"] - s * p[0] + c * p[1], p[2])


def draw(fr, view, origin, size=(150, 150), scale=2.2):
    """view: side (the path's forward against height, seen from his right) or top (the screen as in the game)"""
    im = Image.new("RGB", size, (236, 234, 228))
    d = ImageDraw.Draw(im)
    cx, cy = size[0] / 2, size[1] / 2
    ox, oy = origin
    if view == "side":
        # across = forward (screen up in the world), up = z
        pt = lambda w: (cx + (oy - w[1]) * scale, size[1] - 22 - w[2] * scale)
        d.line([(0, size[1] - 22), (size[0], size[1] - 22)], fill=(150, 145, 135))
        for k in range(-8, 9):
            x = cx + (oy - round(oy / 10 - k) * 10) * scale
            d.line([(x, size[1] - 22), (x, size[1] - 18)], fill=(150, 145, 135))
    else:
        pt = lambda w: (cx + (w[0] - ox) * scale, cy + (w[1] - oy) * scale)
        for k in range(-8, 9):
            x = cx + (round(ox / 10 + k) * 10 - ox) * scale
            y = cy + (round(oy / 10 + k) * 10 - oy) * scale
            d.line([(x, 0), (x, size[1])], fill=(222, 219, 212))
            d.line([(0, y), (size[0], y)], fill=(222, 219, 212))
    if "wall" in fr:
        dist, h = fr["wall"]
        wy = fr["y"] - dist
        if view == "side":
            a, b = pt((0, wy + 3, 0)), pt((0, wy - 3, h))
            d.rectangle([a[0], b[1], b[0], a[1]], fill=(170, 160, 140))
        else:
            d.rectangle([0, pt((0, wy - 3, 0))[1], size[0], pt((0, wy + 3, 0))[1]], fill=(190, 180, 160))
    j = {n: world(fr, p) for n, p in fr["j"].items()}
    order = sorted(BONES, key=lambda b: (j[b[0]][2] + j[b[1]][2]) if view == "top" else (j[b[0]][0] + j[b[1]][0]) * -1)
    for a, b in order:
        side = b[-1] if b[-2] == "." else ""
        d.line([pt(j[a]), pt(j[b])], fill=COL[side], width=3)
    hx, hy = pt(j["Head"])
    d.ellipse([hx - 6, hy - 6, hx + 6, hy + 6], outline=(60, 60, 60), width=2)
    for i, q in enumerate("LR"):
        if fr["down"][i]:
            x, y = pt(j["Foot." + q])
            d.rectangle([x - 3, y - 3, x + 3, y + 3], fill=COL[q])
    if "target" in fr:
        x, y = pt(world(fr, fr["target"]))
        d.line([(x - 4, y - 4), (x + 4, y + 4)], fill=(20, 140, 60), width=2)
        d.line([(x - 4, y + 4), (x + 4, y - 4)], fill=(20, 140, 60), width=2)
    return im


def frames_of(sc_frames, view, follow=True):
    """pictures for a gif: the camera follows him, so planted feet drift past with the ground"""
    return [draw(f, view, (f["x"], f["y"])) for f in sc_frames]


def strip(frames, view, n=8, first=0.0, last=1.0, fixed=True, tall=0):
    """frames of one stretch side by side with the camera held still, so planted feet stay put"""
    a, b = int((len(frames) - 1) * first), int((len(frames) - 1) * last)
    pick = [frames[a + round((b - a) * k / (n - 1))] for k in range(n)]
    ox = sum(f["x"] for f in pick) / n
    oy = sum(f["y"] for f in pick) / n
    span = max(math.hypot(f["x"] - ox, f["y"] - oy) for f in pick)
    size = (int(110 + span * 4.4), 150 + tall)
    ims = [draw(f, view, (ox, oy) if fixed else (f["x"], f["y"]), size if fixed else (130, 150 + tall)) for f in pick]
    w = sum(i.width for i in ims) + 2 * (n - 1)
    out = Image.new("RGB", (w, ims[0].height), (120, 116, 108))
    x = 0
    for i in ims:
        out.paste(i, (x, 0))
        x += i.width + 2
    return out


def gif(path, frames):
    a, b = frames_of(frames, "side"), frames_of(frames, "top")
    both = []
    for s, t in zip(a, b):
        c = Image.new("RGB", (302, 150), (120, 116, 108))
        c.paste(s, (0, 0))
        c.paste(t, (152, 0))
        both.append(c)
    both[0].save(path, save_all=True, append_images=both[1:], duration=33, loop=0)


def slug(name):
    return "".join(c if c.isalnum() else "_" for c in name)


def main():
    (OUT / "img").mkdir(parents=True, exist_ok=True)
    text = lua("bench.lua")
    knock = lua("knock.lua") if (HERE / "knock.lua").exists() else ""
    want = sys.argv[1] if len(sys.argv) > 1 else ""
    data = json.loads((OUT / "results.json").read_text())
    page = ["<!doctype html><meta charset=utf-8><title>um_player3d IK bench</title>",
            "<style>body{font:14px system-ui;background:#f6f5f2;color:#222;margin:20px}img{display:block;max-width:100%;margin:2px 0}"
            "table{border-collapse:collapse}td,th{border:1px solid #ccc;padding:2px 8px;text-align:right}td:first-child{text-align:left}"
            ".f{background:#ffd9d2}.p{background:#dcefd6}section{margin:18px 0}.g{display:flex;flex-wrap:wrap;gap:14px}</style>",
            "<h1>IK bench</h1><p>Run <code>python anim-lab\\bench\\run.py</code>. Blue = his left, red = his right, squares = a planted foot, "
            "green cross = the thing reached for. Strips keep the camera still (planted feet must not move between pictures); "
            "side = seen from his right, forward to the right; top = as on screen. Gifs follow him (left side view, right top view).</p>",
            "<table><tr><th>situation</th><th>foot slide px/frame</th><th>clip slide</th><th>elbow/knee flips</th><th>back knee</th>"
            "<th>sharpest joint</th><th>lowest</th><th>in wall</th><th>hand miss</th><th>largest jump</th></tr>"]
    for s in data:
        m = s["m"]
        page.append("<tr class=%s><td><a href='#%s'>%s</a></td>" % ("f" if s["fails"] else "p", slug(s["name"]), s["name"]) +
                    "".join("<td>%s</td>" % v for v in ("%.2f" % m["slide"], "%.2f" % s["clip"]["slide"] if "clip" in s else "",
                                                          int(m["flip"]), int(m["backknee"]), "%.0f&deg;" % m["fold"], "%.1f" % m["floor"],
                                                          "%.1f" % m["ledge"], "%.1f" % m["miss"], "%.1f" % m["pop"])) + "</tr>")
    page.append("</table>")
    if knock:
        page.append((OUT / "knock.html").read_text())
    group = None
    for s in data:
        if s["group"] != group:
            group = s["group"]
            page.append("<h2>%s</h2>" % group)
        name = slug(s["name"])
        page.append("<section id='%s'><h3>%s %s</h3>" % (name, s["name"], "<span class=f>" + html.escape(s["fails"]) + "</span>" if s["fails"] else ""))
        if want in s["name"]:
            fr = s["frames"]
            moving = "clip" in s
            span = (0.3, 0.62) if moving else (0.05, 0.95)
            for view in ("side", "top"):
                strip(fr, view, 8, *span, tall=90 if s["wall"] > 30 else 0).save(OUT / "img" / ("%s_%s.png" % (name, view)))
                if moving:
                    strip(s["clip"]["frames"], view, 8, *span).save(OUT / "img" / ("%s_clip_%s.png" % (name, view)))
            gif(OUT / "img" / (name + ".gif"), fr)
            if moving:
                gif(OUT / "img" / (name + "_clip.gif"), s["clip"]["frames"])
        if "clip" in s:
            page.append("<p>Now (IK): slid %.0f px in all</p><img src='img/%s_side.png'><img src='img/%s_top.png'>" % (m_slid(s), name, name))
            page.append("<p>Before (the clip's own legs): slid %.0f px in all</p><img src='img/%s_clip_side.png'><img src='img/%s_clip_top.png'>"
                        % (s["clip"]["slid"], name, name))
            page.append("<div class=g><figure><img src='img/%s.gif'><figcaption>IK</figcaption></figure><figure><img src='img/%s_clip.gif'>"
                        "<figcaption>clip</figcaption></figure></div></section>" % (name, name))
        else:
            page.append("<img src='img/%s_side.png'><img src='img/%s_top.png'><img src='img/%s.gif'></section>" % (name, name, name))
    (OUT / "index.html").write_text("\n".join(page), encoding="utf-8")
    print("page:", OUT / "index.html")
    bad = sum(1 for s in data if s["fails"])
    raise SystemExit(1 if bad or "FAIL" in knock else 0)


def m_slid(s):
    return s["m"]["slid"]


if __name__ == "__main__":
    main()
