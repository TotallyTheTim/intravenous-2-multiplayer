"""The one renderer: mod/um_player3d/files/renderer.lua's passes in numpy.

    render.render(ctx, pose, pieces=(), colors=None)  -> uint8 HxWx4
        ctx     scene.outfit(name)
        pose    a name from scene.POSES ('top', 'death1'..'death8' give the 64x64 game picture; 'smooth_back',
                'smooth_34' give a large smooth view of neck and upper body, for judging shape)
        pieces  built garments: .rows float32 (n,17) corners in the outfit's layout, .replaces (item name, list or
                None) takes that item off the outfit first. Dicts with the same keys do too.
        colors  a garment spec's "colors" (look.py's format); None = each piece's own piece.colors, if it has one

    python -B studio/lib/render.py [outfit] [--out out/studio/render.png]     sheet: ours beside the sprite

Passes as in the game: 1 skinned mesh at 4x with depth (gear/material/relief from the material map) -> 2 one value per
game pixel (material and part vote, mean height, mean normal) -> 3 shading -> 4 border -> 5 tidy. The rgba16f canvases are
rounded to half floats as on the card. Not drawn: wounds, blood, shadows, held things, loose (shot off) gear."""
import functools, json, pathlib, sys, time
import numpy as np

sys.dont_write_bytecode = True
HERE = pathlib.Path(__file__).resolve().parent
if str(HERE) not in sys.path: sys.path.append(str(HERE))
import scene
LOOK = scene.LOOK; meta = scene.meta

SS = 4

# ---------------------------------------------------------------- rasterising (the card's rules: sample centres,
# vertices snapped to 1/256, top-left edges, 24 bit depth, "lequal" so a later triangle wins a tie)
def raster(xy, depth, tris, w, h):
    """xy (v,2) in sample units, depth (v,) in 0..1 (smaller is nearer), tris (t,3).
    -> (sample index y*w+x, triangle, barycentric (k,3), depth24) of the visible samples."""
    empty = (np.zeros(0, np.int64), np.zeros(0, np.int64), np.zeros((0, 3)), np.zeros(0, np.int64))
    p = np.rint(xy * 256).astype(np.int64)
    a, b, c = p[tris[:, 0]], p[tris[:, 1]], p[tris[:, 2]]
    area = (b[:, 0] - a[:, 0]) * (c[:, 1] - a[:, 1]) - (b[:, 1] - a[:, 1]) * (c[:, 0] - a[:, 0])
    lo = np.minimum(np.minimum(a, b), c); hi = np.maximum(np.maximum(a, b), c)
    x0 = np.maximum((lo[:, 0] + 127) >> 8, 0); x1 = np.minimum((hi[:, 0] - 128) >> 8, w - 1)     # samples at i*256+128
    y0 = np.maximum((lo[:, 1] + 127) >> 8, 0); y1 = np.minimum((hi[:, 1] - 128) >> 8, h - 1)
    live = np.nonzero((area != 0) & (x1 >= x0) & (y1 >= y0))[0]
    if not len(live): return empty
    ny = y1[live] - y0[live] + 1
    # edge n (opposite corner n) at sample (x, y): A*x + B*y + C, inside is >= 0 (C holds the top-left rule)
    s = np.where(area > 0, 1, -1)
    A, B, C = (np.empty((3, len(tris)), np.int64) for _ in range(3))
    for n, (va, vb) in enumerate(((b, c), (c, a), (a, b))):
        dx, dy = (vb - va).T
        dx, dy = dx * s, dy * s                        # now clockwise on a y-down screen: left edges go up, the top one right
        A[n] = -dy * 256; B[n] = dx * 256
        C[n] = dx * (128 - va[:, 1]) - dy * (128 - va[:, 0]) - np.where((dy < 0) | ((dy == 0) & (dx > 0)), 0, 1)
    # one row of one triangle at a time: each edge bounds x from the left or the right
    t = np.repeat(live, ny)
    sy = y0[t] + np.arange(len(t)) - np.repeat(np.cumsum(ny) - ny, ny)
    left, right = x0[t], x1[t]
    for n in range(3):
        a_, r = A[n][t], B[n][t] * sy + C[n][t]
        d = np.where(a_ == 0, 1, a_)
        left = np.where(a_ > 0, np.maximum(left, -(r // d)), left)
        right = np.where(a_ < 0, np.minimum(right, r // -d), right)
        right = np.where((a_ == 0) & (r < 0), -1, right)
    wide = np.maximum(right - left + 1, 0)
    if not wide.sum(): return empty
    sx = np.repeat(left - (np.cumsum(wide) - wide), wide) + np.arange(wide.sum())
    t, sy = np.repeat(t, wide), np.repeat(sy, wide)
    def bary_at(t, sx, sy):
        e = np.empty((len(t), 3))
        for n, (va, vb) in enumerate(((b, c), (c, a), (a, b))):
            dx, dy = (vb - va)[:, 0], (vb - va)[:, 1]
            e[:, n] = (dx[t] * (sy * 256 + 128 - va[t, 1]) - dy[t] * (sx * 256 + 128 - va[t, 0])) * s[t]
        return e / np.abs(area[t])[:, None]
    z0, z1, z2 = (depth[tris[:, n]] for n in range(3))
    e0 = A[0][t] * sx + B[0][t] * sy + C[0][t]; e1 = A[1][t] * sx + B[1][t] * sy + C[1][t]
    over = 1.0 / np.maximum(np.abs(area), 1)
    z = z2[t] + e0 * over[t] * (z0 - z2)[t] + e1 * over[t] * (z1 - z2)[t]      # (the rule's -1 is far below a depth step)
    z24 = np.clip(np.rint(z * 16777215), 0, 16777215).astype(np.int64)
    pix = sy * w + sx
    assert len(tris) <= 0x3FFFF and w * h <= 1 << 21
    key = np.sort((pix << 42) | (z24 << 18) | (0x3FFFF - t))
    key = key[np.concatenate([[True], (key[1:] >> 42) != (key[:-1] >> 42)])]
    pix, z24, t = key >> 42, (key >> 18) & 0xFFFFFF, 0x3FFFF - (key & 0x3FFFF)
    return pix, t, bary_at(t, pix % w, pix // w), z24

def half(a): return a.astype(np.float16).astype(np.float32)

# ---------------------------------------------------------------- pass 1: the vertex shader, then per sample values
def skin(verts, bones):
    """verts (v,17), bones (23,4,4) -> positions and normals after renderer.lua's "p.xy = -p.xy"."""
    m = bones[:, :3, :].astype(np.float32)[verts[:, 8:12].astype(np.int64)]
    m = np.einsum("vk,vkij->vij", verts[:, 12:16], m)
    P = np.einsum("vij,vj->vi", m[:, :, :3], verts[:, :3]) + m[:, :, 3]
    N = np.einsum("vij,vj->vi", m[:, :, :3], verts[:, 3:6])
    P[:, :2] *= -1; N[:, :2] *= -1
    return P, N

def samples(verts, tris, bones, size):
    """the 4x buffer's visible samples: (index, depth24, mat, part, height, normal, relief)."""
    n = size * SS
    if not len(tris):
        z = np.zeros(0, np.float32)
        return np.zeros(0, np.int64), np.zeros(0, np.int64), z, z, z, np.zeros((0, 3), np.float32), z
    P, N = skin(verts, bones)
    mid = np.float32(size / 2)
    xy = np.stack([(P[:, 0] + mid) * 4.0, (mid - P[:, 1]) * 4.0], 1).astype(np.float64)
    depth = (-P[:, 2].astype(np.float64) / 128.0 + 1) / 2
    pix, t, bary, z24 = raster(xy, depth, tris, n, n)
    bary = bary.astype(np.float32)
    corners = tris[t]
    mix = lambda a: np.einsum("kc,kc->k", bary, a[corners])
    height = half(mix(P[:, 2]))
    nrm = np.einsum("kc,kci->ki", bary, N[corners])
    nrm /= np.maximum(np.linalg.norm(nrm, axis=1, keepdims=True), 1e-20)
    gear = np.floor((verts[:, 6] + 0.5) * 0.5)
    u = mix(verts[:, 6] - 2 * gear); v = mix(verts[:, 7])
    tex = scene.matid(); th, tw = tex.shape[:2]
    ty = np.clip(np.floor((1.0 - v) * th).astype(np.int64), 0, th - 1); tx = np.clip(np.floor(u * tw).astype(np.int64), 0, tw - 1)
    texel = tex[ty, tx]
    mat = texel[:, 0].astype(np.float32)
    relief = half(texel[:, 1].astype(np.float32) / np.float32(255) - np.float32(0.5))
    part = half(mix(verts[:, 16]))
    return pix, z24, mat, part, height, half(nrm), relief

def merge(base, top):
    """two sample sets into one, as if drawn into one depth buffer, `top` after `base`."""
    if not len(top[0]): return base
    if not len(base[0]): return top
    both = [np.concatenate([a, b]) for a, b in zip(base, top)]
    pix, z24 = both[0], both[1]
    later = np.concatenate([np.ones(len(base[0]), np.int64), np.zeros(len(top[0]), np.int64)])
    order = np.argsort((pix << 26) | (z24 << 1) | later)
    first = order[np.concatenate([[True], np.diff(pix[order]) != 0])]
    return tuple(a[first] for a in both)

# ---------------------------------------------------------------- pass 2: one value per game pixel
def shrink(s, size):
    pix, _, mat, part, height, nrm, relief = s
    y, x = np.divmod(pix, size * SS)
    g = (y // SS) * size + x // SS; n = size * size
    count = np.bincount(g, minlength=n)
    has = count > 0
    total = lambda v: np.bincount(g, v, n)
    vote = lambda v, k: np.bincount(g * k + v, minlength=n * k).reshape(n, k).argmax(1)     # ties: the lowest number
    mats = vote((mat + 0.5).astype(np.int64), 64); parts = vote(np.clip((part + 0.5).astype(np.int64), 0, 63), 64)
    d = np.maximum(count, 1)
    nsum = np.stack([total(nrm[:, i]) for i in range(3)], 1)
    nsum /= np.maximum(np.linalg.norm(nsum, axis=1, keepdims=True), 1e-20)
    small0 = np.stack([np.where(has, mats, 0), np.where(has, parts, -1), np.where(has, total(height) / d, -1000.0), count / 16.0], 1)
    small1 = np.concatenate([np.where(has[:, None], nsum, (0.0, 0.0, 1.0)), np.where(has, total(relief) / d, 1.0)[:, None]], 1)
    return half(small0.astype(np.float32)).reshape(size, size, 4), half(small1.astype(np.float32)).reshape(size, size, 4)

# ---------------------------------------------------------------- passes 3 to 5
CROSS = ((1, 0), (0, 1), (-1, 0), (0, -1))                      # (dx, dy)
def shifts(a, fill, r):
    pad = np.pad(a, r, constant_values=fill); h, w = a.shape
    return lambda dx, dy: pad[r + dy:r + dy + h, r + dx:r + dx + w]

def shade(small0, small1, look, down, mid):
    """-> col (rgb uint8, on), info (mat, on, coverage)."""
    m = np.floor(small0[..., 0] + 0.5).astype(np.int64); part = small0[..., 1]; h = small0[..., 2]; frac = small0[..., 3]
    skin_ = int(meta.get("skin", 0))
    f = np.float32
    on = frac >= np.where(m == skin_, f(meta["skinCover"]), f(meta["cover"])) - f(0.001)
    d = np.array(meta["light"], f); d /= np.linalg.norm(d)
    lam = np.clip(small1[..., :3] @ d, 0, 1)
    at = shifts(h, -1000.0, 2)
    near = np.max([at(dx, dy) for dy in range(-2, 3) for dx in range(-2, 3)], axis=0)
    occ = np.clip((near - h - f(1.5)) / f(9), 0, 1)
    mm = np.clip(m, 0, 15)
    light = (np.power(lam, f(meta["power"])) - f(meta["ao"]) * occ + f(meta["lift"]) * np.clip((h - f(mid)) / f(8), -1, 1)
             + f(look.get("bias", 0.0)) + f(look.get("cavity", 0)) * small1[..., 3]
             - f(look.get("rim", 0)) * (f(1) - np.clip(small1[..., 2], 0, 1)))
    cuts = np.array([(list(c) + [9.0] * 4)[:4] for c in look["cuts"]], f)
    if down:                                                      # renderer.lua cutsAt()
        low = np.array([(list(c) + [9.0] * 4)[:4] for c in look["cutsDown"]], f)
        cuts = low if down >= 1 else np.minimum(cuts, f(1.3)) + (np.minimum(low, f(1.3)) - np.minimum(cuts, f(1.3))) * f(down)
    level = (light[..., None] >= cuts[mm]).sum(-1)
    qs = shifts(part, -1.0, 1); hs = shifts(h, -1000.0, 1)
    crease = np.zeros_like(on)
    for dx, dy in CROSS:
        q = qs(dx, dy)
        crease |= (q >= 0) & (np.floor(q + 0.5) != np.floor(part + 0.5)) & (hs(dx, dy) > h + f(meta["line"]))
    level = np.where(crease, np.maximum(level - int(look.get("drop", meta["drop"])), 0), level)
    ramps = np.array(look["ramps"], np.uint8)
    rgb = np.where(on[..., None], ramps[mm, level], 0).astype(np.uint8)
    return rgb, m, on, frac

def border(rgb, m, on, frac, outline):
    """pass 4 and 5: the sunk edge, the ring outside, the lone border pixels -> rgba."""
    skin_ = int(meta.get("skin", 0))
    held = 16                                                     # materials from here on are guns and the like
    at = shifts(on, False, 1)
    edge = np.zeros_like(on)
    for dx, dy in CROSS: edge |= ~at(dx, dy)
    plain = (m != skin_) & (m < held)
    sunk = on & plain & (frac < np.float32(meta["rimHalf"])) & edge
    out = rgb.copy(); out[sunk] = outline
    inner = shifts(on & plain & ~sunk, False, 1)
    ring = np.zeros_like(on)
    for dx, dy in CROSS: ring |= inner(dx, dy)
    ring &= ~on
    out[ring] = outline
    a = on | ring
    dark = a & (np.abs(out.astype(int) - outline).sum(-1) < 8)
    at = shifts(a, False, 1)
    solid = sum(at(dx, dy).astype(int) for dx, dy in CROSS)
    a = a & ~(dark & (solid <= 1))
    out[~a] = 0
    return np.dstack([out, a.astype(np.uint8) * 255])

def passes(s, look, down, mid, size):
    small0, small1 = shrink(s, size)
    rgb, m, on, frac = shade(small0, small1, look, down, mid)
    outline = np.array(look.get("outline") or meta["outline"], np.uint8)
    return border(rgb, m, on, frac, outline)

# ---------------------------------------------------------------- what is drawn
def _field(piece, name, default=None):
    if isinstance(piece, dict): return piece.get(name, default)
    return getattr(piece, name, default)

def dropped_gear(ctx, pose, pieces):
    gone = set()
    for piece in pieces:
        r = _field(piece, "replaces")
        for item in ([r] if isinstance(r, str) else (r or [])):
            if item not in scene.GEAR:
                raise ValueError(f"{item!r} is part of the body mesh and cannot be taken off an installed outfit; replaceable: {sorted(scene.GEAR)}")
            gone.add(scene.GEAR[item])
    if scene.pose(ctx.name, pose)["bare"]: gone.update(scene.HATS)
    return frozenset(gone)

def piece_mesh(pieces, hidden=()):
    rows = [np.asarray(_field(p, "rows"), np.float32).reshape(-1, 17) for p in pieces]
    rows = np.concatenate(rows) if rows else np.zeros((0, 17), np.float32)
    tris = np.arange(len(rows), dtype=np.int64).reshape(-1, 3)
    if hidden and len(tris):
        g = np.floor((rows[tris[:, 0], 6] + 0.5) * 0.5)
        tris = tris[~np.isin(g, list(hidden))]
    return rows, tris

def look_with(ctx, pieces=(), colors=None):
    """the outfit's colours with the garment's on top (look.py's rules). `colors` (unsaved edits) replaces the pieces' own."""
    given = [colors] if colors is not None else [c for c in (_field(p, "colors") for p in pieces) if c]
    if not given: return ctx.look
    specs = []
    for n, c in enumerate(given):
        keep = {k: v for k, v in c.items() if k in LOOK.SLOTS or k == ctx.name}
        specs.append(dict(name=f"piece{n}", wearers=[ctx.name], colors=keep))
    return _looks(json.dumps(specs, sort_keys=True))[ctx.name]

@functools.lru_cache(256)
def _looks(specs): return LOOK.looks(json.loads(specs))

@functools.lru_cache(256)
def _base(name, pose, gone, size):
    ctx = scene.outfit(name)
    tris = ctx.idx[~np.isin(ctx.gear, list(gone))]
    used, inv = np.unique(tris, return_inverse=True)
    return samples(ctx.verts[used], inv.reshape(-1, 3), scene.pose(name, pose)["bones"], size)

def buffers(ctx, pose, pieces=(), size=scene.SIZE):
    """the visible 4x samples of outfit + pieces (the outfit's own are cached)."""
    pieces = list(pieces or ())
    gone = dropped_gear(ctx, pose, pieces)
    base = _base(ctx.name, pose, gone, size)
    if not pieces: return base
    bare = scene.HATS if scene.pose(ctx.name, pose)["bare"] else ()
    rows, tris = piece_mesh(pieces, bare)
    return merge(base, samples(rows, tris, scene.pose(ctx.name, pose)["bones"], size))

def render(ctx, pose, pieces=(), colors=None, size=scene.SIZE):
    pieces = list(pieces or ())
    if pose.startswith("smooth"): return smooth(ctx, pose, pieces, colors)
    p = scene.pose(ctx.name, pose)
    return passes(buffers(ctx, pose, pieces, size), look_with(ctx, pieces, colors), p["down"], p["mid"], size)

# ---------------------------------------------------------------- smooth views (not the game's picture: shape only)
VIEWS = {"smooth_back": 0.0, "smooth_34": 40.0}                  # turned about the vertical, degrees

def _view(verts, tris, pose, bones, width, height, span, centre, tilt, aa):
    """the visible samples of a smooth view: (index, depth24, slot, normal towards the camera's frame)."""
    if not len(tris): return np.zeros(0, np.int64), np.zeros(0, np.int64), np.zeros(0, np.int64), np.zeros((0, 3))
    P, N = skin(verts, bones)
    P, N = P.astype(float), N.astype(float)
    P[:, :2] *= -1; N[:, :2] *= -1                                 # back to model space: it faces -y
    a, t = np.radians(VIEWS[pose]), np.radians(tilt)
    turn = np.array(((np.cos(a), -np.sin(a), 0), (np.sin(a), np.cos(a), 0), (0, 0, 1)))
    eye = np.array((0.0, np.cos(t), np.sin(t)))                    # towards the camera: behind and above
    up = np.array((0.0, -np.sin(t), np.cos(t)))
    cam = np.stack([(-1.0, 0.0, 0.0), up, eye])
    V = (P - centre) @ turn.T @ cam.T; Nv = N @ turn.T @ cam.T
    w, h = width * aa, height * aa; scale = w / span
    xy = np.stack([w / 2 + V[:, 0] * scale, h / 2 - V[:, 1] * scale], 1)
    pix, ti, bary, z24 = raster(xy, 0.5 - V[:, 2] / 256.0, tris, w, h)
    nrm = np.einsum("kc,kci->ki", bary, Nv[tris[ti]])
    mat = np.floor((verts[tris[ti, 0], 6] % 2) * 16).astype(np.int64)
    return pix, z24, mat, nrm

@functools.lru_cache(32)
def _view_base(name, pose, gone, *frame):
    ctx = scene.outfit(name)
    used, inv = np.unique(ctx.idx[~np.isin(ctx.gear, list(gone))], return_inverse=True)
    return _view(ctx.verts[used], inv.reshape(-1, 3), pose, scene.pose(name, pose)["bones"], *frame)

def smooth(ctx, pose, pieces=(), colors=None, width=420, height=450, span=28.0, centre=(0.0, 0.0, 41.0), tilt=18.0, aa=2):
    """neck and upper body from behind (and above), smooth shaded in the outfit's colours."""
    pieces = list(pieces or ())
    gone = dropped_gear(ctx, pose, pieces)
    look = look_with(ctx, pieces, colors)
    frame = (width, height, span, tuple(centre), tilt, aa)
    pix, _, mat, nrm = _view_base(ctx.name, pose, gone, *frame)
    if pieces:
        base = _view_base(ctx.name, pose, gone, *frame)
        rows, tris = piece_mesh(pieces)
        pix, _, mat, nrm = merge(base, _view(rows, tris, pose, scene.pose(ctx.name, pose)["bones"], *frame))
    nrm = nrm / np.maximum(np.linalg.norm(nrm, axis=1, keepdims=True), 1e-9)
    nrm[nrm[:, 2] < 0] *= -1                                       # both faces of thin cloth are lit
    light = np.array((-0.45, 0.6, 0.66)); light /= np.linalg.norm(light)
    lam = np.clip(nrm @ light, 0, 1)
    colour = np.clip(np.array(look["ramps"], float)[np.clip(mat, 0, 15), 3] * (0.5 + 0.75 * lam)[:, None], 0, 255)
    n = width * height * aa * aa
    y, x = np.divmod(pix, width * aa)
    g = (y // aa) * width + x // aa
    count = np.bincount(g, minlength=width * height)
    rgb = np.stack([np.bincount(g, colour[:, i], width * height) for i in range(3)], 1) / np.maximum(count, 1)[:, None]
    return np.concatenate([rgb, (count * 255.0 / (aa * aa))[:, None]], 1).round().astype(np.uint8).reshape(height, width, 4)

# ---------------------------------------------------------------- a sheet for looking
def sheet(name, path, z=6):
    from PIL import Image, ImageDraw
    ctx = scene.outfit(name)
    keys = [k for k in scene.POSES if not k.startswith("smooth")]
    cell = scene.SIZE * z
    out = Image.new("RGB", (cell * 4, ((len(keys) + 1) // 2) * cell + 520), (112, 113, 122)); d = ImageDraw.Draw(out)
    def put(img, x, y, zoom=z):
        if img is None: return
        im = Image.fromarray(np.asarray(img), "RGBA")
        if zoom > 1: im = im.resize((im.width * zoom, im.height * zoom), Image.NEAREST)
        out.paste(im, (x, y), im)
    for i, k in enumerate(keys):
        x, y = (i % 2) * cell * 2, (i // 2) * cell
        put(render(ctx, k), x, y); put(scene.sprite(name, k), x + cell, y)
        d.text((x + 4, y + 4), f"{name} {k}: ours | game", fill=(255, 255, 255))
    y = ((len(keys) + 1) // 2) * cell
    for i, k in enumerate(VIEWS): put(render(ctx, k), i * 440, y, 1)
    path = pathlib.Path(path); path.parent.mkdir(parents=True, exist_ok=True); out.save(path)
    return path

if __name__ == "__main__":
    args = [a for a in sys.argv[1:] if not a.startswith("--")]
    out = sys.argv[sys.argv.index("--out") + 1] if "--out" in sys.argv else scene.LAB / "out" / "studio" / "render" / "sheet.png"
    name = args[0] if args else "gideon"
    ctx = scene.outfit(name)
    for k in scene.POSES:
        t = time.perf_counter(); render(ctx, k); first = time.perf_counter() - t
        t = time.perf_counter(); render(ctx, k); again = time.perf_counter() - t
        print(f"{k:12s} first {first * 1000:6.0f} ms, again {again * 1000:6.0f} ms")
    print(sheet(name, out))
