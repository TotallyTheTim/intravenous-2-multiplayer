"""Puts the wound hooks into a renderer.lua and copies the three modules beside it.
  python -B apply_hooks.py <files folder of um_player3d>      (renderer.lua there is changed; keep your own backup)
  python -B apply_hooks.py --check <renderer.lua>             (only says whether every anchor is found once)"""
import sys, pathlib, shutil
HERE = pathlib.Path(__file__).resolve().parent
T = "\t"
def edit(src, old, new, what):
    n = src.count(old)
    if n != 1: raise SystemExit(f"anchor '{what}' found {n} times, expected 1: {old!r}")
    return src.replace(old, new)
MARK = 'gameChunk("wounds.lua"'      # a renderer that has this is hooked already: only the modules are renewed
def apply(s):
    if MARK in s: return s
    s = edit(s, "under = indexFile and 0 or 1}", "under = indexFile and 0 or 1, file = meshFile, index = indexFile}", "loadModel keeps the file names")
    s = edit(s, "\tlg.draw(model.mesh)\n\tif extra and extra.held", "\tif extra and extra.wound then extra.wound.geometry(geometry, model) else lg.draw(model.mesh) end\n\tif extra and extra.held", "draw3d geometry")
    s = edit(s, 'lg.rectangle("fill", 0, 0, size, size)\n\n\tlg.setCanvas(work)', 'lg.rectangle("fill", 0, 0, size, size)\n\tif extra and extra.wound then extra.wound.paint(B, size, bones) end\n\n\tlg.setCanvas(work)', "draw3d paint")
    s = edit(s, "U.rigFor = rigFor\n", "U.rigFor = rigFor\n"
        "local function gameChunk(name, ...) return setfenv(assert(loadstring(assert(U.read(name), \"missing \" .. name), \"um3d/\" .. name)), getfenv(1))(...) end\n"
        "local wounds\n"
        "do local ok, w = pcall(function() local w = gameChunk(\"wounds.lua\", U, log, gameChunk(\"wound_core.lua\"), Ragdoll, gameChunk) w.install() return w end)\n"
        "if ok then wounds = w else log(\"no wounds: \" .. tostring(w)) end end\n", "load the module")
    s = edit(s, "local function releaseGoon(avatar)\n", "local function releaseGoon(avatar)\n\tif wounds then wounds.release(avatar) end\n", "release pieces")
    s = edit(s, "pair == G.dead and corpseImage or goonImage,", "pair.image or (pair == G.dead and corpseImage or goonImage),", "shadow picture of a pair")
    s = edit(s, "-- the pool of blood the game makes", "if wounds then wounds.host({draw3d = draw3d, makePair = makePair, show = show, release = releaseGoon, toSheet = toSheet}) end\n\n-- the pool of blood the game makes", "host functions")
    s = edit(s, "local hide = carried and occluder(cx, cy)\n", "local hide = carried and occluder(cx, cy)\n\tlocal wound = wounds and body.goon and wounds.draw(body.goon)\n", "drawBody wound")
    s = edit(s, "{down = not carried, occluder = hide and {hide, operator}}", "{down = not carried, occluder = hide and {hide, operator}, wound = wound}", "drawBody extra")
    s = edit(s, 'try("watching for shots", watchShots, goon)\n', 'try("watching for shots", watchShots, goon)\n\tif wounds then try("watching for wounds", wounds.watch, goon) end\n', "watch")
    s = edit(s, "\t\tif goon.carried then\n\t\t\tif not body.from then", "\t\tif wounds then body.goon = goon try(\"wounds on a body\", wounds.update, goon, body.rig, nil, nil, body) end\n\t\tif goon.carried then\n\t\t\tif not body.from then", "body update")
    s = edit(s, "draw3d(m, gone, rig.model, GS, nil, {held = held})", "if wounds then try(\"wounds\", wounds.update, goon, rig, place, m, nil) end\n\t\tdraw3d(m, gone, rig.model, GS, nil, {held = held, wound = wounds and wounds.draw(goon)})", "living goon")
    s = edit(s, "if G.slots[self] then                           -- our picture is up", "if wounds then try(\"severed pieces\", wounds.pieces, self, pictureAnim(self)) end\n\tif G.slots[self] then                           -- our picture is up", "pieces")
    # the old bullets-over-bodies branch would push a corpse a second time. The function itself must keep running: it
    # also drops finished bullets from the list restOfShot reads
    s = edit(s, "if not e.done[goon] and not goon.carried", "if not wounds and not e.done[goon] and not goon.carried", "old pushes on downed bodies off")
    return s
if sys.argv[1] == "--check":
    out = apply(pathlib.Path(sys.argv[2]).read_text(encoding="utf-8"))
    if len(sys.argv) > 3: pathlib.Path(sys.argv[3]).write_text(out, encoding="utf-8", newline="\n")
    print("ok: hooks already in place, or every anchor found once")
else:
    d = pathlib.Path(sys.argv[1]); p = d / "renderer.lua"
    p.write_text(apply(p.read_text(encoding="utf-8")), encoding="utf-8", newline="\n")
    for n in ("wounds.lua", "wound_core.lua", "wound_gfx.lua"): shutil.copy(HERE / n, d / n)
    print("hooks in place in", p, "- modules copied")
