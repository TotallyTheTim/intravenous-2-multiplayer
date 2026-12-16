"""index.html: per weapon the game's art, the old mesh and the new one. python preview.py"""
import base64, io, html, collections
import numpy as np
from PIL import Image
from lib import *
from contact import NAMES, icon, world, held
from guns_spec import GUNS
from gen import grid_of, SKIN_AND_HEAD, lum
from render import *

OLD = REF / "old"; NEW = HERE / "out" / "held"
_, old_ramps = held_lua(OLD / "held.lua"); _, new_ramps = held_lua(NEW / "held.lua")
BG = (100, 102, 110)

def uri(im):
    b = io.BytesIO(); im.save(b, "PNG"); return "data:image/png;base64," + base64.b64encode(b.getvalue()).decode()
def big(im, k, bg=BG):
    out = Image.new("RGB", (im.width * k, im.height * k), bg)
    t = im.resize(out.size, Image.NEAREST); out.paste(t, (0, 0), t); return out

def spec_of(name):
    g = GUNS[name]
    donor = g["donor"] or (None if g["held"] else "muzi")        # a body to show it on
    return (donor or name), (GUNS[donor]["held"] if donor else g["held"])

PW, PH = 28, 46
def scene(name, mesh, ramps, off=(0.2, 0.2)):
    """the mesh in the game's held sprite, in place of the sprite's gun: the hands and head stay on top."""
    src, spec = spec_of(name)
    im = held(src); g = grid_of(src, spec); c0, c1, n = spec
    body = im.copy(); px = body.load()
    for y in range(n):
        for x in range(c0, c1 + 1):
            if px[x, y][3] and tuple(px[x, y][:3]) not in SKIN_AND_HEAD: px[x, y] = (0, 0, 0, 0)
    fmax = float(mesh[0][..., 1].max()) + 10.4
    left = (PW - im.width) // 2
    top = 3
    gun = draw(mesh, ramps, PW, PH, left + g["center"] + off[0], top + (fmax - 10.4) + off[1])
    gun.alpha_composite(body, (left, top))
    return gun
def game_scene(name):
    src, spec = spec_of(name); im = held(src)
    out = Image.new("RGBA", (PW, PH)); out.alpha_composite(im, ((PW - im.width) // 2, 3)); return out

def top_only(mesh, ramps, R=None, off=(0.2, 0.2)):
    return draw(mesh, ramps, 16, 34, 8 + off[0], 34 - 3 - (10.4 - 1.0) + off[1] - 0.0, R=R)
def close(mesh, ramps):
    """three quarters from the gun's right, above, large: the silhouette and its parts."""
    R = rot("x", -52) @ rot("z", 62)
    pos = mesh[0] @ R.T
    lo, hi = pos.reshape(-1, 3).min(0), pos.reshape(-1, 3).max(0)
    zoom = min(230 / (hi[0] - lo[0]), 150 / (hi[1] - lo[1]))
    W, H = int((hi[0] - lo[0]) * zoom) + 8, int((hi[1] - lo[1]) * zoom) + 8
    return draw(mesh, ramps, W, H, 4 - lo[0] * zoom, 4 + hi[1] * zoom, zoom=zoom, R=R, ss=2)
def close_small(mesh, ramps):
    R = rot("x", -52) @ rot("z", 62); pos = mesh[0] @ R.T; lo, hi = pos.reshape(-1, 3).min(0), pos.reshape(-1, 3).max(0)
    zoom = min(100 / (hi[0] - lo[0]), 80 / (hi[1] - lo[1]))
    return draw(mesh, ramps, int((hi[0] - lo[0]) * zoom) + 4, int((hi[1] - lo[1]) * zoom) + 4, 2 - lo[0] * zoom, 2 + hi[1] * zoom, zoom=zoom, R=R, ss=2)
def side(mesh, ramps):
    """the right side, muzzle right like the world sprite: x = forward, up = height."""
    R = np.array([[0, 1, 0], [0, 0, 1], [1, 0, 0]], float)
    pos = mesh[0] @ R.T; lo, hi = pos.reshape(-1, 3).min(0), pos.reshape(-1, 3).max(0)
    W, H = int(hi[0] - lo[0]) + 3, int(hi[1] - lo[1]) + 3
    import render
    keep = render.LIGHT; render.LIGHT = np.array((0.0, 0.83, 0.56))         # as lit when rolled on the floor, not flat on
    out = draw(mesh, ramps, W, H, 1 - lo[0], 1 + hi[1], R=R); render.LIGHT = keep
    return out

def shares(cols):
    n = max(len(cols), 1)
    return (sum(lum(c) < 60 for c in cols) / n, sum(lum(c) > 130 for c in cols) / n)
def measure(name, mesh, ramps):
    """dark and light share: the game's gun pixels against the same window of the render seen from above."""
    src, spec = spec_of(name); g = grid_of(src, spec); c0, c1, n = spec
    game = [c for r in g["rows"] for c in r.values()]
    fmax = float(mesh[0][..., 1].max()) + 10.4
    im = draw(mesh, ramps, 32, n, g["center"] + 8 + 0.2, (fmax - 10.4) + 0.2)
    ours = [p[:3] for p in np.array(im).reshape(-1, 4) if p[3]]
    return shares(game), shares(ours), len(game), len(ours)

def fig(im, cap): return f'<figure><img src="{uri(im)}" alt="{cap}"><figcaption>{cap}</figcaption></figure>'

def main():
    out = []; totals = collections.defaultdict(list)
    for name in NAMES:
        om = load(OLD / f"{name}.bin", len(old_ramps)); nm = load(NEW / f"{name}.bin", len(new_ramps))
        cells = []
        art = [a for a in (icon(name), world(name)) if a is not None]
        if held(name) is not None: cells.append(fig(big(game_scene(name), 6), "game: held"))
        else: cells.append(fig(big(game_scene(name), 6), f"no held sprite; {spec_of(name)[0]} shown"))
        cells.append(fig(big(scene(name, om, old_ramps), 6), "old, in place"))
        cells.append(fig(big(scene(name, nm, new_ramps), 6), "new, in place"))
        cells.append(fig(big(scene(name, om, old_ramps), 1), "old 1x"))
        cells.append(fig(big(scene(name, nm, new_ramps), 1), "new 1x"))
        low = rot("x", -52)
        cells.append(fig(big(top_only(om, old_ramps, low), 5), "old lowered"))
        cells.append(fig(big(top_only(nm, new_ramps, low), 5), "new lowered"))
        refs = []
        if icon(name) is not None: refs.append(fig(big(icon(name).transpose(Image.FLIP_LEFT_RIGHT), 3, (45, 47, 55)), "game: HUD icon (flipped)"))
        if world(name) is not None: refs.append(fig(big(world(name), 7), "game: world"))
        refs.append(fig(big(side(om, old_ramps), 6), "old side, game pixels"))
        refs.append(fig(big(side(nm, new_ramps), 6), "new side, game pixels"))
        shots = [fig(big(close(om, old_ramps), 1), "old 3/4"), fig(big(close(nm, new_ramps), 1), "new 3/4")]
        stat = ""
        if spec_of(name)[0] == name and not GUNS[name]["paint"]:
            g, n_, a, b = measure(name, nm, new_ramps); _, o, _, _ = measure(name, om, old_ramps)
            for k, v in (("game", g), ("new", n_), ("old", o)): totals[k].append(v)
            stat = (f"<small>dark / light pixels from above: game {g[0]:.0%} / {g[1]:.0%}, new {n_[0]:.0%} / {n_[1]:.0%}, "
                    f"old {o[0]:.0%} / {o[1]:.0%}</small>")
        out.append(f'<section><h2>{name}</h2>{stat}<div>{"".join(cells)}</div><div>{"".join(refs)}</div><div>{"".join(shots)}</div></section>')
    from props import PROPS, sprite
    ART = dict(knife=("throwing_knife", 1), mag=("magazine_pistol", 0), grenade=("world_frag", 0), mine=("motion_mine_enabled", 0), medkit=("world_medkit", 0),
               painkillers=("world_painkillers", 0), inhaler=("player_inhaler", 0), phone=("mobile_phone_1", 0), bottle=("bottle", 0))
    def flat(mesh, ramps): return draw(mesh, ramps, 12, 14, 6.2, 7.2 - 10.4)
    out.append("<h1>Held things</h1>")
    sheet = Image.new("RGB", (900, len(PROPS) * 90), BG)
    from PIL import ImageDraw
    for i, name in enumerate(PROPS):
        om = load(OLD / f"p_{name}.bin", len(old_ramps)); nm = load(NEW / f"p_{name}.bin", len(new_ramps))
        cells = []; art = sprite(*ART[name]) if name in ART else None
        ims = [big(art, 6) if art else None, big(flat(om, old_ramps), 6), big(flat(nm, new_ramps), 6), close_small(om, old_ramps), close_small(nm, new_ramps)]
        for j, (im, cap) in enumerate(zip(ims, ("game sprite", "old, from above", "new, from above", "old 3/4", "new 3/4"))):
            if im is None: continue
            cells.append(fig(im, cap)); sheet.paste(im, (j * 180, i * 90), im if im.mode == "RGBA" else None)
        ImageDraw.Draw(sheet).text((2, i * 90), name, fill=(255, 255, 0))
        out.append(f'<section><h2>{name}</h2><div>{"".join(cells)}</div></section>')
    sheet.save(REF / "props.png")
    avg = {k: np.mean(v, axis=0) for k, v in totals.items()}
    summary = ", ".join(f"{k} {v[0]:.0%} dark / {v[1]:.0%} light" for k, v in avg.items())
    page = ('<!doctype html><meta charset="utf-8"><title>Weapon meshes</title><style>'
            'body{background:#2a2c33;color:#e6e6e6;font:14px system-ui;margin:24px}h2{margin:28px 0 4px}'
            'div{display:flex;flex-wrap:wrap;gap:10px;align-items:flex-end;margin:6px 0}figure{margin:0}'
            'img{image-rendering:pixelated;display:block}figcaption,small{color:#9aa;font-size:11px}</style>'
            '<h1>Held weapons: game art, old mesh, new mesh</h1><p>Rendered offline by a copy of the mod\'s shading, not in the running game. '
            '"In place" puts the mesh where the sprite\'s gun is, under its hands and head, muzzle on row 0. Local only: shows game art.</p>'
            '<p><b>To use:</b> copy every file in <code>anim-lab\\weapons\\out\\held</code> (35 meshes and held.lua, together) over <code>anim-lab\\mod\\um_player3d\\files\\data\\held</code>. No code changes.</p>'
            f'<p>Average over the guns with their own held sprite: {summary}.</p>' + "".join(out))
    (HERE / "index.html").write_text(page, encoding="utf-8")
    print(summary)
    # one sheet for a quick look
    rows = []
    for name in NAMES:
        om = load(OLD / f"{name}.bin", len(old_ramps)); nm = load(NEW / f"{name}.bin", len(new_ramps))
        rows.append((name, [game_scene(name), scene(name, om, old_ramps), scene(name, nm, new_ramps)], close(om, old_ramps), close(nm, new_ramps), side(nm, new_ramps), world(name)))
    from PIL import ImageDraw
    for part in range(4):
        sub = rows[part*6:part*6+6]
        sheet = Image.new("RGB", (3*PW*6 + 250*2 + 280, len(sub) * 200), BG); d = ImageDraw.Draw(sheet)
        for i, (name, sc, co, cn, sd, wd) in enumerate(sub):
            y = i * 200
            for j, s in enumerate(sc):
                t = big(s.crop((0, 0, PW, 33)), 6); sheet.paste(t, (j * PW * 6, y))
            sheet.paste(co, (3*PW*6, y), co); sheet.paste(cn, (3*PW*6 + 250, y), cn)
            t = big(sd, 6); sheet.paste(t, (3*PW*6 + 500, y))
            if wd: t = big(wd, 6); sheet.paste(t, (3*PW*6 + 500, y + 110))
            d.text((4, y + 2), name, fill=(255, 255, 0))
        sheet.save(REF / f"cmp{part}.png")

if __name__ == "__main__": main()
