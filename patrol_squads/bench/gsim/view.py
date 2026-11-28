"""Static map background from the in-game geometry dump (squad_geo_<map>.json), drawn with the game's own sprite
sheets read from intravenous2.exe at runtime. Cached per map in bench/out/bg_<map>.png (local only, game art)."""
import io, json, math, pathlib, sys
from PIL import Image, ImageDraw
from lj import game_file

HERE = pathlib.Path(__file__).parent
MAPS = HERE.parent / "maps"
OUT = HERE.parent / "out"
_sheets = {}


def sheet(path):
    if path not in _sheets:
        try:
            _sheets[path] = Image.open(io.BytesIO(game_file(path))).convert("RGBA")
        except KeyError:
            _sheets[path] = None
    return _sheets[path]


_cache = {}


def sprite(img, qx, qy, qw, qh, r, sx, sy, tint):
    key = (id(img), qx, qy, qw, qh, round(r, 3), sx, sy, tint)
    s = _cache.get(key)
    if s is None:
        s = img.crop((qx, qy, qx + qw, qy + qh))
        if tint != (255, 255, 255, 255):
            s = Image.composite(Image.new("RGBA", s.size, tint[:3] + (255,)), s, s) if False else _tint(s, tint)
        _cache[key] = s
    return s


def _tint(s, t):
    r, g, b, a = s.split()
    f = lambda c, k: c.point(lambda v: v * k // 255)
    return Image.merge("RGBA", (f(r, t[0]), f(g, t[1]), f(b, t[2]), f(a, t[3])))


def draw(canvas, img, qx, qy, qw, qh, x, y, r, sx, sy, ox, oy, tint=(255, 255, 255, 255)):
    """love.graphics.draw(quad, x, y, r, sx, sy, ox, oy) onto a PIL canvas."""
    if img is None or qw <= 0 or qh <= 0 or sx == 0 or sy == 0:
        return
    s = sprite(img, qx, qy, qw, qh, 0, 1, 1, tint)
    w, h = max(1, round(qw * abs(sx))), max(1, round(qh * abs(sy)))
    if (w, h) != s.size:
        s = s.resize((w, h), Image.NEAREST)
    if sx < 0:
        s = s.transpose(Image.FLIP_LEFT_RIGHT)
    if sy < 0:
        s = s.transpose(Image.FLIP_TOP_BOTTOM)
    # origin (ox, oy) in quad space -> after flip/scale
    px = (qw - ox if sx < 0 else ox) * abs(sx)
    py = (qh - oy if sy < 0 else oy) * abs(sy)
    if abs(r) > 1e-4:
        c, n = math.cos(r), math.sin(r)
        # inverse affine for PIL: output pixel (u,v) relative to (x,y) -> source
        corners = [(-px, -py), (w - px, -py), (-px, h - py), (w - px, h - py)]
        rc = [(cx * c - cy * n, cx * n + cy * c) for cx, cy in corners]
        x0, y0 = math.floor(min(p[0] for p in rc)), math.floor(min(p[1] for p in rc))
        x1, y1 = math.ceil(max(p[0] for p in rc)), math.ceil(max(p[1] for p in rc))
        W, H = x1 - x0, y1 - y0
        # source = R^-1 * (dst + (x0,y0)) + (px,py)
        a, b_, d, e = c, n, -n, c
        s = s.transform((W, H), Image.AFFINE, (a, b_, a * x0 + b_ * y0 + px, d, e, d * x0 + e * y0 + py), Image.NEAREST)
        canvas.alpha_composite(s, (round(x + x0), round(y + y0))) if _inside(canvas, x + x0, y + y0, W, H) else _paste(canvas, s, x + x0, y + y0)
    else:
        _paste(canvas, s, x - px, y - py)


def _inside(c, x, y, w, h):
    return x >= 0 and y >= 0 and x + w <= c.width and y + h <= c.height


def _paste(c, s, x, y):
    x, y = round(x), round(y)
    if x >= c.width or y >= c.height or x + s.width <= 0 or y + s.height <= 0:
        return
    l, t = max(0, -x), max(0, -y)
    s = s.crop((l, t, min(s.width, c.width - x), min(s.height, c.height - y)))
    c.alpha_composite(s, (x + l, y + t))


GOON_CAT, GOON_MASK = 2052, 16837
SKIP_BATCH = ("bs_ui", "shadow_w", "player_shadows", "actor_animations")


def background(mp, force=False, skip_classes=()):
    """skip_classes: object classes left out (doors: drawn live where their bodies are)."""
    OUT.mkdir(exist_ok=True)
    f = OUT / (f"bg_{mp}.png" if not skip_classes else f"bg_{mp}_no_{'_'.join(skip_classes)}.png")
    if f.exists() and not force:
        return Image.open(f).convert("RGBA")
    d = json.loads((MAPS / f"squad_geo_{mp}.json").read_text(encoding="utf-8", errors="replace"))
    W, H = (d.get("gw") or 0) * 16, (d.get("gh") or 0) * 16
    c = Image.new("RGBA", (W, H), (12, 12, 14, 255))
    tiles = d.get("tiles", [])
    for kind in ("f", "w"):
        for t in tiles:
            if t[0] == kind and t[6] >= 0:
                draw(c, sheet(t[10]), t[6], t[7], t[8], t[9], t[1], t[2], t[3], 1, 1, t[4], t[5])
    for b in sorted(d.get("batches", []), key=lambda b: b.get("depth") or 0):
        if any(k in b["id"] or k in (b.get("image") or "") for k in SKIP_BATCH) or not b.get("image"):
            continue
        img = sheet(b["image"])
        for s in b["slots"]:
            _, qx, qy, qw, qh, x, y, r, sx, sy, ox, oy, cr, cg, cb, ca = s
            k = 255 if max(cr, cg, cb, ca) <= 1 else 1  # LOVE 11 colours are 0..1; some callers still pass 0..255
            if qx >= 0 and ca > 0:
                draw(c, img, qx, qy, qw, qh, x, y, r, sx, sy, ox, oy, tuple(min(255, int(v * k)) for v in (cr, cg, cb, ca)))
    for p in sorted(d.get("props", []), key=lambda p: p[1]):
        img, _, qx, qy, qw, qh, x, y, r, sx, sy, ox, oy, cr, cg, cb, ca, cls = p
        if "shadow" in img or img == "?" or cls in skip_classes:
            continue
        k = 255 if max(cr, cg, cb, ca) <= 1 else 1
        draw(c, sheet(img), qx, qy, qw, qh, x, y, r, sx, sy, ox, oy, tuple(min(255, int(v * k)) for v in (cr, cg, cb, ca)))
    c.save(f)
    return c


def hitboxes(mp, img=None, scale=1):
    """Overlay the Box2D fixtures (static = red, doors = yellow, actors = green)."""
    d = json.loads((MAPS / f"squad_geo_{mp}.json").read_text(encoding="utf-8", errors="replace"))
    img = img or background(mp).copy()
    dr = ImageDraw.Draw(img)
    for b in d["bodies"]:
        # only what blocks a goon: Box2D filter (category & mask both ways)
        fx = [f for f in b["fx"] if not f.get("sensor") and (f["cat"] & GOON_MASK) and (f["mask"] & GOON_CAT)]
        if not fx:
            continue
        col = (60, 255, 60, 255) if b["type"] == "dynamic" else (255, 60, 60, 255)
        if b.get("cls") and "door" in b["cls"]:
            col = (255, 220, 0, 255)
        for f in fx:
            if f["t"] == "circle":
                dr.ellipse([(f["x"] - f["rad"]) * scale, (f["y"] - f["rad"]) * scale, (f["x"] + f["rad"]) * scale, (f["y"] + f["rad"]) * scale], outline=col)
            elif f.get("pts"):
                p = f["pts"]
                dr.polygon([(p[i] * scale, p[i + 1] * scale) for i in range(0, len(p), 2)], outline=col)
    return img


if __name__ == "__main__":
    mp = sys.argv[1]
    bg = background(mp, "--force" in sys.argv)
    hitboxes(mp, bg.copy()).save(OUT / f"hit_{mp}.png")
    print(bg.size, OUT / f"bg_{mp}.png")
