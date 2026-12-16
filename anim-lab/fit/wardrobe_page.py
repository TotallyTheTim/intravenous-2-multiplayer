"""out/wardrobe/fit/index.html: the game's sprites beside ours, close-ups, items and scores.
    python fit/wardrobe_page.py    (after wardrobe_fit.py)"""
import json, sys, pathlib, html
import numpy as np
sys.dont_write_bytecode = True
sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent))
import score as S, wardrobe_fit as F, wardrobe_lib as L, wardrobe_chars as W, wardrobe_data as D
from PIL import Image

OUT = F.OUT; IMG = OUT / "img"
BACK = (115, 115, 124)
LIGHT = np.array([-0.35, 0.45, 0.82]); LIGHT /= np.linalg.norm(LIGHT)

def save(im, name): IMG.mkdir(parents=True, exist_ok=True); im.save(IMG / name); return "img/" + name

def cell(rgba, zoom=6, crop=(6, 0, 58, 64)):
    """a 64 px picture on grey, cropped and enlarged."""
    t = Image.new("RGBA", (64, 64), BACK + (255,)); im = Image.fromarray(rgba, "RGBA"); t.alpha_composite(im)
    t = t.crop(crop); return t.resize((t.width * zoom, t.height * zoom), Image.NEAREST)

def rgba(rgb, a): return np.dstack([rgb, a * 255]).astype(np.uint8)

def view(studio, rows, mat, ramps, yaw, pitch=0.0, W_=300, H_=520, zoom=9.6, centre=26.5):
    """the model itself, not the game's picture of it: flat view, lit, in the character's colours."""
    t_ = rows.reshape(-1, 3, 17); p = t_[..., :3] - np.array((0, 0, centre)); n = t_[..., 3:6]
    co, si = np.cos(np.radians(yaw)), np.sin(np.radians(yaw)); cp, sp = np.cos(np.radians(pitch)), np.sin(np.radians(pitch))
    def rot(v):
        x = co * v[..., 0] - si * v[..., 1]; depth = -(si * v[..., 0] + co * v[..., 1]); z = v[..., 2]
        return x, cp * z - sp * depth, cp * depth + sp * z
    X, Y, Z = rot(p); NX, NY, NZ = rot(n); t = np.zeros((len(p), 21)); side = max(W_, H_) * 2
    t[:, 0:18:6] = (W_ / 2 + X * zoom) * 2; t[:, 1:18:6] = (H_ / 2 - Y * zoom) * 2; t[:, 2:18:6] = Z
    t[:, 3:18:6] = NX; t[:, 4:18:6] = NY; t[:, 5:18:6] = NZ; t[:, 18] = mat
    buf = np.zeros((side, side, 8)); studio.D.e.call("raster", t, len(t), side, 1, buf); buf = buf[:H_ * 2, :W_ * 2]
    lam = np.clip(buf[..., 4:7] @ LIGHT, 0, 1); m = buf[..., 1].astype(int); on = buf[..., 0] > 0
    level = np.clip((lam * 5.2 - 0.6).astype(int), 0, 4)
    out = np.zeros((H_ * 2, W_ * 2, 3)) + BACK; out[on] = ramps[m[on], level[on]]
    return Image.fromarray(out.astype(np.uint8)).resize((W_, H_), Image.LANCZOS)

def legs(cid):
    name = F.W.WALK_LEGS.get(cid, "bandit3_legs_walk")
    return {i: F.place(F.frame(name, i)) for i in range(0, len(F.ANIM[name][1]), 4)}

def pictures(studio, look, options, r):
    cid = look["id"]; ramps = np.array(r["ramps"]); cuts = np.array(r["cuts"]); up_cuts = np.array(r["cuts_standing"])
    ds, up = studio.draw_all(look, options, standing=True)
    out = dict(deaths=[], standing=[], views=[])
    for k in look["deaths"]:
        game = F.place(F.frame(f"{cid}_death_{k}"), *look["refs"][k]["shift"])
        ours = rgba(*studio.paint(ds[k], ramps, cuts))
        out["deaths"].append((k, save(cell(game), f"{cid}-d{k}-game.png"), save(cell(ours), f"{cid}-d{k}-ours.png")))
    walk_legs = legs(cid)
    for (clip, f), d, torso, step in zip(studio.STANDING, up, look["walk"], (0, 0, 4, 8, 12)):
        under = walk_legs.get(step, walk_legs[0]); game = Image.alpha_composite(Image.fromarray(under), Image.fromarray(torso))
        ours = rgba(*studio.paint(d, ramps, up_cuts))
        out["standing"].append((f"{clip} {f}", save(cell(np.array(game), crop=(8, 12, 56, 52)), f"{cid}-{clip}{f}-game.png"),
                                save(cell(ours, crop=(8, 12, 56, 52)), f"{cid}-{clip}{f}-ours.png")))
    rows, mat = studio.mesh(look, options)
    for label, yaw in (("front", 0), ("three quarters", 35), ("side", 90), ("back", 180)):
        out["views"].append((label, save(view(studio, rows, mat, ramps, yaw), f"{cid}-v{yaw}.png")))
    for label, yaw in (("head, front", 20), ("head, back", 160)):
        out["views"].append((label, save(view(studio, rows, mat, ramps, yaw, 15, 300, 300, 30.0, 44.5), f"{cid}-h{yaw}.png")))
    return out

def extras(studio, look, options, r):
    """the optional pieces and the skin tones, shown on one goon."""
    ramps = np.array(r["ramps"]); out = []
    def shot(name, items, rp, label, yaw=20):
        rows, mat = L.dress(studio.base, items, options.get("body", {}).get("build", 0.0))
        out.append((label, save(view(studio, rows, mat, rp, yaw, 10, 260, 280, 26.0, 44.0), name + ".png")))
    base = [(i, options.get(i, {})) for i, _ in look["items"] if i not in L.HEADGEAR]
    hair = ramps.copy(); cols = [(30, 25, 33), (58, 36, 37), (85, 51, 51)]; hair[L.HAIR] = [cols[min(i, 2)] for i in range(5)]
    shot("opt-beard", base + [("beard", {})], hair, "beard")
    shot("opt-moustache", base + [("moustache", {})], hair, "moustache")
    shot("opt-both", base + [("hair_short", {}), ("beard", {}), ("moustache", {})], hair, "hair, beard, moustache")
    goggles = ramps.copy(); goggles[L.TRIM] = [(55, 61, 84), (75, 81, 115), (75, 81, 115), (75, 81, 115), (75, 81, 115)]
    shot("opt-nvg", base + [("sunglasses", {}), ("hair_short", {})], goggles, "night-vision goggles")
    skin = [tuple(int(h[i:i + 2], 16) for i in (0, 2, 4)) for h in W.SKIN_RAMP.split()]
    import colorsys
    for name, tone in (("default", None), ("black", (32, 90, 25)), ("dark", (32, 38, 50)), ("yellow", (45, 100, 100)), ("pale", (66, 30, 100))):
        rp = ramps.copy()
        for i, c in enumerate(skin):
            if tone:                                                       # the game's hue-shift shader, redone
                rr, g, b = (v / 255 for v in c); _, s, v = colorsys.rgb_to_hsv(rr, g, b)
                boost = max(1.0, 1.0 + .21 * rr + .71 * g + .08 * b); s, v = s * boost * tone[1] / 100, v * boost * tone[2] / 100
                c = tuple(min(max(v * (1 + (min(max(abs(((tone[0] / 360 + off) % 1) * 6 - 3) - 1, 0), 1) - 1) * s), 0), 1) * 255 for off in (1.0, 2 / 3, 1 / 3))
            rp[L.SKIN, i] = c
        shot("skin-" + name, base, rp, "skin: " + name)
    return out

# ---------- what still looks wrong: written after looking at the pictures ----------
def notes():
    f = OUT / "wrong.json"
    return json.loads(f.read_text(encoding="utf-8")) if f.exists() else {}

def main():
    studio = F.Studio(); results = json.loads((OUT / "results.json").read_text()); options = results["options"]; wrong = notes()
    E = html.escape
    def img(src, title=""): return f'<img src="{src}" title="{E(title)}">'
    h = ['<!doctype html><meta charset="utf-8"><title>Wardrobe on the goons</title><style>',
         'body{background:#2b2b31;color:#e6e6e6;font:14px/1.45 system-ui,Segoe UI,sans-serif;margin:0 24px 60px}a{color:#8fc1ff}',
         'h2{border-bottom:2px solid #555;margin-top:44px}img{image-rendering:pixelated;display:block}.row{display:flex;flex-wrap:wrap;gap:10px;align-items:flex-end;margin:8px 0}',
         'figure{margin:0;background:#3a3a42;padding:6px;border-radius:6px}figcaption{font-size:12px;color:#c9c9d0;margin-top:4px}',
         'table{border-collapse:collapse}td,th{border:1px solid #55555f;padding:3px 10px;text-align:left}.sw{display:inline-block;width:16px;height:16px;border:1px solid #888;vertical-align:middle;margin-right:2px}',
         '.held figcaption{color:#ffd86b}.pair{display:flex;gap:2px}</style>',
         '<h1>One body, one wardrobe: the goons</h1><p>Each pair is <b>game</b> (left) and <b>ours</b> (right). Yellow captions are death frames that were never used for fitting. '
         '"Match" is the per-pixel colour score used for Steve: 100 would be the same picture. "Wrong shade" is how much of each surface has a different share of dark and light than the sprites.</p>']
    ids = list(results["characters"])
    h.append('<p>' + " &middot; ".join(f'<a href="#{c}">{c}</a>' for c in ids) + ' &middot; <a href="#extra">optional pieces and skin</a></p>')
    h.append('<table><tr><th>who</th><th>match, fitted frames</th><th>match, held-back frames</th><th>wrong shade lying</th><th>wrong shade standing</th></tr>')
    for c in ids:
        r = results["characters"][c]; a, b = r["rounds"][0], r["rounds"][-1]
        h.append(f'<tr><td><a href="#{c}">{c}</a></td><td>{a["fitted"]:.1f} &rarr; <b>{b["fitted"]:.1f}</b></td><td>{a["held"]:.1f} &rarr; <b>{b["held"]:.1f}</b></td>'
                 f'<td>{a["wrong_shade"]:.0%} &rarr; <b>{b["wrong_shade"]:.0%}</b></td><td>{r["standing_wrong_shade"][0]:.0%} &rarr; <b>{r["standing_wrong_shade"][1]:.0%}</b></td></tr>')
    h.append('</table><p>Before = the first build of every item with the mod\'s own shade limits.</p>')
    if wrong.get("all"): h.append("<h3>What still looks wrong everywhere</h3><ul>" + "".join(f"<li>{E(x)}</li>" for x in wrong["all"]) + "</ul>")
    first = None
    for c in ids:
        look = studio.character(c); r = results["characters"][c]; p = pictures(studio, look, options, r); first = first or (look, r)
        h.append(f'<h2 id="{c}">{c}: {E(look["name"])}</h2>')
        if wrong.get(c): h.append("<p><b>Still wrong:</b></p><ul>" + "".join(f"<li>{E(x)}</li>" for x in wrong[c]) + "</ul>")
        h.append('<div class="row">' + "".join(f'<figure class="{"held" if k in look["held"] else ""}"><div class="pair">{img(g)}{img(o)}</div><figcaption>death {k}{" (held back)" if k in look["held"] else ""}</figcaption></figure>' for k, g, o in p["deaths"]) + '</div>')
        h.append('<div class="row">' + "".join(f'<figure><div class="pair">{img(g)}{img(o)}</div><figcaption>{n}</figcaption></figure>' for n, g, o in p["standing"]) + '</div>')
        h.append('<div class="row">' + "".join(f'<figure>{img(s)}<figcaption>{n}</figcaption></figure>' for n, s in p["views"]) + '</div>')
        rows = []
        for item, cname in look["items"]:
            name = D.ITEMS[item][1]; shape = options.get(item)
            slots = [s for s in r["surfaces"] if s in W.SPLIT.get((item, cname), {W.PRIMARY[item]: 0})]
            sw = " ".join("".join(f'<span class="sw" style="background:#{col}" title="#{col} {share:.0%}"></span>' for col, share in r["surfaces"][s]["shades"].items()) + f' {r["surfaces"][s]["wrong_shade"]:.0%} off' for s in slots)
            rows.append(f'<tr><td>{E(name)} <code>{item}</code></td><td>{E(cname)}</td><td>{sw}</td><td>{E(json.dumps(shape)) if shape else "first build"}</td></tr>')
        other = [s for s in ("skin", "sole") if s in r["surfaces"]]
        rows += [f'<tr><td>{s}</td><td></td><td>' + "".join(f'<span class="sw" style="background:#{col}"></span>' for col in r["surfaces"][s]["shades"]) + f' {r["surfaces"][s]["wrong_shade"]:.0%} off</td><td></td></tr>' for s in other]
        h.append('<table><tr><th>item</th><th>colourway</th><th>shades, and share off</th><th>shape chosen</th></tr>' + "".join(rows) + '</table>')
        h.append('<p>Match by round (fitted / held back): ' + " &rarr; ".join(f'{x["round"][2:]} {x["fitted"]:.1f} / {x["held"]:.1f}' for x in r["rounds"]) + '</p>')
        print(c, flush=True)
    look, r = first
    h.append('<h2 id="extra">Optional pieces and skin tones</h2><p>In the library, on no goon by default. Skin tones use the game\'s shader maths.</p><div class="row">'
             + "".join(f'<figure>{img(s)}<figcaption>{n}</figcaption></figure>' for n, s in extras(studio, look, options, r)) + '</div>')
    (OUT / "index.html").write_text("".join(h), encoding="utf-8")
    print(OUT / "index.html")

if __name__ == "__main__":
    main()
