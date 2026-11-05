# Builds the two-gun icons. For every akimbo pistol's HUD icons (hud_wep_<gun>_*): the gun as drawn (front) plus a
# second copy rotated 180 deg, below-left of it, the two interlocking like an S (Tim's sketch). Nominal layout:
# front +4,-2 and the rotated copy -4,+2 around a common point, i.e. the rotated copy at (-8, +4) from the front
# (top-left to top-left, icon pixels). Per gun that offset is nudged to the nearest one where the two guns neither
# overlap nor touch (a 1 px gap), so they read as two guns.
#
# Writes:
# - files/textures/dualwield_icons.png/.txt: the composites, named dualwield_<game quad name> (loadout attachment
#   icon and the fitted category tile);
# - files/akimbo_icons.lua: per game quad name the rotated copy's offset from the front gun, for the HUD, which
#   draws the copy itself next to the game's own icon (so the front gun stays where the game puts it).
# --sheet out.png also writes an 8x contact sheet: every composite, its overlap / touching pixel counts, on the HUD
# and the loadout tile backgrounds.
#
# The game's UI atlas (bs_ui.png/.txt, inside intravenous2.exe) is extracted to pixelart-bench/reference/game/,
# outside the repo: game assets never go in the repo, only the generated composites.
#
# Modded pistols get no composites: main.lua gives them the P89's (game art only, nothing from other mods).
#
# Usage: python tools/build_icons.py [--selftest] [--sheet out.png] [--previews out.png]
import pathlib, re, sys, zipfile
from PIL import Image, ImageDraw

HERE = pathlib.Path(__file__).resolve().parent
GAME_EXE = pathlib.Path(r"C:\Program Files (x86)\Steam\steamapps\common\Intravenous 2\intravenous2.exe")
REF = HERE.parents[2] / "pixelart-bench" / "reference" / "game" / "textures" / "spritesheets"
OUT = HERE.parent / "files" / "textures" / "dualwield_icons"
LUA = HERE.parent / "files" / "akimbo_icons.lua"
# Icon name stems of the akimbo pistols (usp and its p320 child: mk23 / p320; glock18: glock18c).
GUNS = ("deagle", "glock18c", "glock20", "hs2000", "mk23", "mk4", "p320", "p89", "sf19", "sw457s")
NOMINAL = (-8, 4)          # rotated copy from the front copy (Tim: front +4,-2, rotated -4,+2)
SEARCH = range(-48, 9), range(-6, 25)
COLS_W = 512
HUD_BG, TILE_BG = (18, 18, 20, 255), None  # tile background: the vanilla mod panel sprite's colour


def atlas():
    png, txt = REF / "bs_ui.png", REF / "bs_ui.txt"
    if not (png.exists() and txt.exists()):
        REF.mkdir(parents=True, exist_ok=True)
        with zipfile.ZipFile(GAME_EXE) as z:
            for f in (png, txt):
                f.write_bytes(z.read("textures/spritesheets/" + f.name))
    quads = {}
    for line in txt.read_text(encoding="utf-8").splitlines():
        m = re.match(r"^(\S+)\s*=\s*(\d+) (\d+) (\d+) (\d+)", line)
        if m:
            quads[m.group(1)] = tuple(int(v) for v in m.groups()[1:])
    return Image.open(png).convert("RGBA"), quads


def mask(im):
    a = im.getchannel("A").load()
    return {(x, y) for x in range(im.width) for y in range(im.height) if a[x, y]}


def solid(m, size):
    """The filled silhouette: everything the outside can't reach once the outline's 1 px gaps are closed (the icons
    are hollow outlines; without this the rotated copy nests inside the other gun's frame)."""
    w, h = size
    near = lambda x, y: [(x + a, y + b) for a in (-1, 0, 1) for b in (-1, 0, 1)]
    thick = {q for p in m for q in near(*p)}
    W = range(-2, w + 2)
    H = range(-2, h + 2)
    outside, stack = {(-2, -2)}, [(-2, -2)]
    while stack:
        x, y = stack.pop()
        for q in ((x + 1, y), (x - 1, y), (x, y + 1), (x, y - 1)):
            if q[0] in W and q[1] in H and q not in thick and q not in outside:
                outside.add(q)
                stack.append(q)
    # back off the closing ring: keep the outline itself plus the enclosed area
    return {(x, y) for x in range(w) for y in range(h) if (x, y) not in outside and ((x, y) in m or all(
        q not in outside for q in near(x, y)))}


def rotated(m, size):
    w, h = size
    return {(w - 1 - x, h - 1 - y) for x, y in m}


def clash(front, back, off):
    """(overlapping, touching) pixel counts with the rotated copy at off from the front."""
    dx, dy = off
    b = {(x + dx, y + dy) for x, y in back}
    over = len(front & b)
    touch = sum(1 for x, y in b - front if {(x + 1, y), (x - 1, y), (x, y + 1), (x, y - 1)} & front)
    return over, touch


def best_offset(m, size):
    """The offset nearest NOMINAL with no overlap and no touching (1 px gap); else the least clashing one."""
    front = solid(m, size)
    back = rotated(front, size)
    best = None
    for dx in SEARCH[0]:
        for dy in SEARCH[1]:
            over, touch = clash(front, back, (dx, dy))
            cost = (over * 1000 + touch * 100, (dx - NOMINAL[0]) ** 2 + (dy - NOMINAL[1]) ** 2, -dy, dx)
            if best is None or cost < best[0]:
                best = (cost, (dx, dy), over, touch)
    return best[1], best[2], best[3]


def composite(icon, off):
    """The front icon plus its 180-deg copy at off (pixel-exact transpose); returns the image and the front's position."""
    w, h = icon.size
    dx, dy = off
    fx, fy = max(0, -dx), max(0, -dy)
    out = Image.new("RGBA", (w + abs(dx), h + abs(dy)))
    out.alpha_composite(icon.transpose(Image.Transpose.ROTATE_180), (fx + dx, fy + dy))
    out.alpha_composite(icon, (fx, fy))
    return out, (fx, fy)


def lua_table(offsets):
    rows = "".join(f'\t["{n}"] = {{{dx}, {dy}}},\n' for n, (dx, dy) in sorted(offsets.items()))
    return ("-- Generated by tools/build_icons.py: per HUD icon quad, the 180-deg copy's offset from the icon"
            " (icon pixels, top-left to top-left).\nreturn {\n" + rows + "}\n")


def contact_sheet(sheet, quads, items, path):
    """8x: per icon, the composite on the HUD background and on the loadout tile background, with its counts."""
    x, y, w, h = quads["weapon_mod_panel_idle"] if "weapon_mod_panel_idle" in quads else (0, 0, 1, 1)
    panel = sheet.crop((x, y, x + w, y + h))
    tile = max(set(panel.getdata()), key=list(panel.getdata()).count) if w > 1 else (40, 46, 50, 255)
    cw = max(im.width for _, im, _, _ in items) + 4
    ch = max(im.height for _, im, _, _ in items) + 4
    S, text_h, cols = 8, 14, 6
    rows = -(-len(items) // cols)
    out = Image.new("RGBA", (cols * cw * 2 * S, rows * (ch * S + text_h)), (60, 60, 60, 255))
    d = ImageDraw.Draw(out)
    for k, (name, im, over, touch) in enumerate(items):
        cx, cy = k % cols * cw * 2 * S, k // cols * (ch * S + text_h)
        for j, bg in enumerate((HUD_BG, tile)):
            cell = Image.new("RGBA", (cw, ch), bg)
            cell.alpha_composite(im, (2, 2))
            out.paste(cell.resize((cw * S, ch * S), Image.NEAREST), (cx + j * cw * S, cy))
        d.text((cx + 2, cy + ch * S), f"{name[8:]}  overlap {over}  touch {touch}", fill=(255, 255, 255, 255))
    out.save(path)
    print("contact sheet", path)


# Loadout attachment previews. The attachment tile shows a gun's modIcons[mod] = {active, hover, idle}: the gun in
# muted "body" colours with the attachment in brighter ones. Every vanilla preview uses the same two 2-tone ramps
# per state; they are read off one known vanilla preview, the Desert Eagle's extended magazine (deagle.lua modIcons:
# active deagle_mods_6, idle _17, hover _28), by splitting its pixels into the plain gun's shape (body) and the rest
# (attachment).
REF_PREVIEW = {"active": "deagle_mods_6", "idle": "deagle_mods_17", "hover": "deagle_mods_28"}
REF_GUN = "hud_wep_deagle_idle"
STATES = ("active", "hover", "idle")


def luma(c):
    return 0.299 * c[0] + 0.587 * c[1] + 0.114 * c[2]


def crop(sheet, quads, n):
    x, y, w, h = quads[n]
    return sheet.crop((x, y, x + w, y + h))


def vanilla_palettes(sheet, quads):
    """state -> (body ramp, attachment ramp), each 2 colours dark -> light."""
    gun = mask(crop(sheet, quads, REF_GUN))
    out = {}
    for state, name in REF_PREVIEW.items():
        im = crop(sheet, quads, name)
        px = im.load()
        body, att = {}, {}
        for x in range(im.width):
            for y in range(im.height):
                if px[x, y][3]:
                    d = body if (x, y) in gun else att
                    d[px[x, y][:3]] = d.get(px[x, y][:3], 0) + 1
        ramp = lambda d: sorted(sorted(d, key=lambda c: -d[c])[:2], key=luma)
        out[state] = (ramp(body), ramp(att))
    return out


def recolour(icon, ramp):
    """The icon's colours by brightness rank onto a dark -> light ramp."""
    cols = sorted({p[:3] for p in icon.getdata() if p[3]}, key=luma)
    idx = {c: min(len(ramp) - 1, i * len(ramp) // max(1, len(cols))) for i, c in enumerate(cols)}
    out = Image.new("RGBA", icon.size)
    src, dst = icon.load(), out.load()
    for x in range(icon.width):
        for y in range(icon.height):
            if src[x, y][3]:
                dst[x, y] = tuple(ramp[idx[src[x, y][:3]]]) + (src[x, y][3],)
    return out


def preview(icon, off, pal):
    """The two-gun layout in preview colours: the front gun in the body ramp, the 180-deg copy in the attachment ramp."""
    body, att = pal
    w, h = icon.size
    dx, dy = off
    fx, fy = max(0, -dx), max(0, -dy)
    out = Image.new("RGBA", (w + abs(dx), h + abs(dy)))
    out.alpha_composite(recolour(icon, att).transpose(Image.Transpose.ROTATE_180), (fx + dx, fy + dy))
    out.alpha_composite(recolour(icon, body), (fx, fy))
    return out


def gun_items(sheet, quads, prefix, stems, offsets, report, items, pals=None, previews=None):
    """Composites for every icon state of each gun stem (one offset per gun, from the union of its states, which
    share a silhouette)."""
    # icon states only (the atlas also has e.g. deagle_mods_6 attachment previews)
    state = re.compile(r"_(active|inactive|idle|hover)$")
    names = sorted(n for n in quads if state.search(n) and any(n.startswith(f"{prefix}{g}_") for g in stems))
    missing = [g for g in stems if not any(n.startswith(f"{prefix}{g}_") for n in names)]
    assert not missing, missing
    for g in stems:
        states = [n for n in names if state.sub("", n) == f"{prefix}{g}"]
        crops = {n: sheet.crop((quads[n][0], quads[n][1], quads[n][0] + quads[n][2], quads[n][1] + quads[n][3]))
                 for n in states}
        size = crops[states[0]].size
        assert all(c.size == size for c in crops.values()), g
        m = set().union(*(mask(c) for c in crops.values()))
        off, over, touch = best_offset(m, size)
        report.append(f"  {g:9} {size[0]}x{size[1]}  offset {off}  overlap {over}  touch {touch}")
        for n in states:
            offsets[n] = off
            im, _ = composite(crops[n], off)
            sm = solid(mask(crops[n]), size)
            o, t = clash(sm, rotated(sm, size), off)
            items.append((n, im, o, t))
        if pals is not None:
            # shape from the idle icon (2-tone like the others); named pv_<icon stem>_<state> for main.lua
            shape = crops.get(f"{prefix}{g}_idle") or crops[states[0]]
            for s in STATES:
                pv = preview(shape, off, pals[s])
                items.append((f"pv_{prefix}{g}_{s}", pv, 0, 0))
                if previews is not None:
                    previews.append((f"{prefix}{g}", s, pv))


def write_texture(items, out_stem):
    pos, x, y, row_h = [], 0, 0, 0
    for _, im, _, _ in items:
        if x + im.width > COLS_W:
            x, y, row_h = 0, y + row_h + 1, 0
        pos.append((x, y))
        x, row_h = x + im.width + 1, max(row_h, im.height)
    out = Image.new("RGBA", (COLS_W, y + row_h))
    lines = []
    for (n, im, _, _), (px, py) in zip(items, pos):
        out.paste(im, (px, py))
        lines.append(f"dualwield_{n} = {px} {py} {im.width} {im.height}")
    out.save(out_stem.with_suffix(".png"))
    out_stem.with_suffix(".txt").write_text("\n".join(lines) + "\n")
    print(f"{out_stem.with_suffix('.png')} {out.size}, {len(lines)} icons")


def reference_previews(sheet, quads, stem, skip):
    """Up to 3 of the gun's own vanilla/mod preview sprites, for the contact sheet."""
    base = stem[len("hud_wep_"):] if stem.startswith("hud_wep_") else stem.split("_")[0]
    names = sorted(n for n in quads if n.startswith(base + "_") and n not in skip
                   and (re.search(r"_mods_\d+$", n) or re.search(r"_(active|hover|idle)$", n)))
    return [crop(sheet, quads, n) for n in names[:3]]


def preview_sheet(rows, path, tile_bg):
    """8x: per gun, 3 of its own previews (reference), then our active / hover / idle, on the tile background."""
    S, pad = 8, 3
    cw = max(im.width for _, ims in rows for im in ims) + pad * 2
    ch = max(im.height for _, ims in rows for im in ims) + pad * 2
    cols = max(len(ims) for _, ims in rows)
    out = Image.new("RGBA", (cols * cw * S, len(rows) * (ch * S + 14)), (60, 60, 60, 255))
    d = ImageDraw.Draw(out)
    for r, (label, ims) in enumerate(rows):
        for k, im in enumerate(ims):
            cell = Image.new("RGBA", (cw, ch), tile_bg)
            cell.alpha_composite(im, (pad, pad))
            out.paste(cell.resize((cw * S, ch * S), Image.NEAREST), (k * cw * S, r * (ch * S + 14)))
        d.text((2, r * (ch * S + 14) + ch * S), label, fill=(255, 255, 255, 255))
    out.save(path)
    print("preview sheet", path)


def build(sheet_path=None, preview_path=None):
    sheet, quads = atlas()
    vanilla = vanilla_palettes(sheet, quads)
    print("vanilla preview ramps:", vanilla)
    offsets, report, items, pvs, rows = {}, [], [], [], []
    gun_items(sheet, quads, "hud_wep_", GUNS, offsets, report, items, vanilla, pvs)
    icon_names = {n for n, _, _, _ in items}
    for stem in GUNS:
        mine = [im for g, _, im in pvs if g == f"hud_wep_{stem}"]
        rows.append((f"{stem}: vanilla ramps (3 own previews, then akimbo active / hover / idle)",
                     reference_previews(sheet, quads, f"hud_wep_{stem}", icon_names) + mine))
    write_texture(items, OUT)
    LUA.write_text(lua_table(offsets), encoding="utf-8")
    print(LUA)
    print("\n".join(report))
    if sheet_path:
        contact_sheet(sheet, quads, [i for i in items if not i[0].startswith("pv_")], sheet_path)
    if preview_path:
        x, y, w, h = quads["weapon_mod_panel_idle"] if "weapon_mod_panel_idle" in quads else (0, 0, 1, 1)
        panel = list(sheet.crop((x, y, x + w, y + h)).getdata())
        preview_sheet(rows, preview_path, max(set(panel), key=panel.count) if w > 1 else (40, 46, 50, 255))


def selftest():
    a = Image.new("RGBA", (3, 2))
    a.putpixel((0, 0), (255, 0, 0, 255))  # top-left pixel -> bottom-right on the rotated copy
    im, (fx, fy) = composite(a, (-4, 1))
    assert im.size == (7, 3) and (fx, fy) == (4, 0)
    assert im.getpixel((4, 0))[3] == 255 and im.getpixel((2, 2))[3] == 255 and im.getpixel((0, 1))[3] == 0
    m = {(0, 0), (1, 0)}
    assert clash(m, m, (0, 0)) == (2, 0) and clash(m, m, (2, 0)) == (0, 1) and clash(m, m, (3, 0)) == (0, 0)
    assert rotated({(0, 0)}, (3, 2)) == {(2, 1)}
    ring = {(x, y) for x in range(5) for y in range(5) if x in (0, 4) or y in (0, 4)}
    assert solid(ring, (5, 5)) == {(x, y) for x in range(5) for y in range(5)}
    assert lua_table({"a": (-1, 2)}).endswith('return {\n\t["a"] = {-1, 2},\n}\n')
    print("selftest ok")


if __name__ == "__main__":
    if "--selftest" in sys.argv:
        selftest()
    else:
        arg = lambda k: sys.argv[sys.argv.index(k) + 1] if k in sys.argv else None
        build(arg("--sheet"), arg("--previews"))
