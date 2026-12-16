"""adds the "v2" group to preview.lua (once), renders it, composes previews/1*.gif"""
import pathlib, subprocess, sys
sys.dont_write_bytecode = True
HERE = pathlib.Path(__file__).resolve().parent
p = HERE / "preview.lua"; s = p.read_text(encoding="utf-8")
def sub(a, b):
    global s
    assert s.count(a) == 1, a; s = s.replace(a, b)
if 'want("v2")' not in s:
    sub("raster(B, M.v, t.only,", "raster(B, rebound(t.D), t.only,")
    sub("-- things = {{mats, holes, D, only, caps}}", '''local function rebound(D)
	if not (D and D.breaks and D.breaks[1]) then return M.v end
	local f = ffi.new("float[?]", M.nv * 17)
	ffi.copy(f, M.v, M.nv * 68)
	C.rebind(D, f, M.nv)
	return f
end
-- things = {{mats, holes, D, only, caps}}''')
    sub('local f = io.open(out .. "/index_"', r'''if want("v2") then
	local outfits = assert(loadstring(H.read(H.mod .. "data/outfits/outfits.lua")))()
	local function dress(name)
		M = C.model(H.read(H.mod .. "data/outfits/" .. name .. ".bin"), H.read(H.mod .. "data/outfits/" .. name .. ".idx"), H.skel)
		mi, look = M.v, outfits.looks[name]
		outline = look.outline or meta.outline
	end
	local function bent(rag, D, dt)
		local mats = R.matrices(rag)
		for _, b in ipairs(D.breaks) do mats[b.slot] = mats[b.bone] end
		for i = H.NB + 1, H.NB + 4 do mats[i] = mats[i] or {1,0,0,0, 0,1,0,0, 0,0,1,0, 0,0,0,1} end
		for _, b in ipairs(D.breaks) do C.bend(b, mats, dt) end
		return mats
	end
	-- acts = {{sever name, f, vx, vy, vz} or {"break", name, f, vx, vy}}
	local function show(name, outfit, holes, acts, push)
		dress(outfit)
		math.randomseed(8)
		local D, rng = C.damage(), C.rng(5)
		local rag = R.new(H.skel, idle, push or {0, 1}, nil, "dead")
		local pieces = {}
		for f = 1, 18 do
			if f == 3 then
				local mats = bent(rag, D, 0)
				for _, a in ipairs(acts) do
					if a[1] == "break" then
						local brk = C.breakBone(M, D, a[2], a[3], {H.NB + 1, H.NB + 2, H.NB + 3, H.NB + 4}, rng)
						C.shake(brk, a[4], a[5], 60)
					else
						local P = C.sever(M, D, a[1], rng, a[2])
						assert(P, a[1])
						C.launch(P, mats, a[3], a[4], a[5], rng)
						P.reach, P.holes = 50, holes
						pieces[#pieces + 1] = P
					end
				end
			end
			local mats = bent(rag, D, 0.1)
			local things = {}
			for _, P in ipairs(pieces) do
				local m = C.pieceMatrices(P, H.NB)
				things[#things + 1] = {mats = m, only = P.tris, caps = P.cap, holes = P.holes}
			end
			save(string.format("%s_%02d", name, f), pixel(scene(128, 4, {{mats = mats, holes = f >= 3 and holes or {}, D = D}, unpack(things)}), f > 6, max(6, meta.midHeight * (1 - f / 10))))
			for _, P in ipairs(pieces) do C.fly(P, 0.05) C.fly(P, 0.05) end
			R.update(rag, 0.05) R.update(rag, 0.05)
		end
		local mats = bent(rag, D, 0.1)
		local things = {{mats = view(mats, -0.45), holes = holes, D = D}}
		for _, P in ipairs(pieces) do things[#things + 1] = {mats = view(C.pieceMatrices(P, H.NB), -0.45), only = P.tris, caps = P.cap, holes = P.holes} end
		save(name .. "_close", smooth(scene(128, 5, things)))
	end
	local function holesAt(outfit, list, ammo, dmg, pellet)
		dress(outfit)
		local holes, rng = {}, C.rng(9)
		for _, s in ipairs(list) do
			local hs = C.shot(M, idle, {x = s[1], y = 0, dx = 0, dy = 1}, s[2] or "body", dmg, ammo, pellet, rng)
			for _, h in ipairs(hs) do C.addHole(holes, h) end
		end
		return holes
	end
	show("any", "police", {}, {{"forearm.L", 0.6, 120, 40, 110}, {"shin.R", 0.25, -100, 50, 120}, {"arm.R", 0.65, -90, -60, 100}, {"leg.L", 0.75, 80, -90, 100}})
	show("shoulder", "merc", holesAt("merc", {{3}, {4}, {5}, {4.5}, {2.5}}, "12G", 13, true), {{"shoulder.L", nil, 110, 70, 110}})
	show("waist", "motor", {}, {{"waist", nil, 40, 110, 130}, {"forearm.R", 0.4, -120, 0, 130}})
	show("chest", "bodyg", holesAt("bodyg", {{-2}, {-1}, {0}, {1}, {2}, {0.5}, {-0.5}}, "12G", 13, true), {{"chest", nil, -60, 100, 120}})
	show("broken", "chef", holesAt("chef", {{-2.5, "body"}, {1}}, "5.56x45MM", 45), {{"break", "forearm.L", 0.45, 80, 60}, {"break", "shin.R", 0.5, -70, 40}, {"break", "arm.R", 0.5, -60, -50}})
end
local f = io.open(out .. "/index_"''')
    p.write_text(s, encoding="utf-8", newline="\n")
subprocess.run([sys.executable, "-B", str(HERE / "run.py"), "preview", "v2"], check=True)
from PIL import Image, ImageDraw, ImageFont
RAW = HERE.parent / "out" / "wounds"; OUT = HERE / "previews"
sizes = dict(l.split() for l in (RAW / "index_v2.txt").read_text().splitlines())
def load(n): return Image.frombytes("RGBA", (int(sizes[n]),) * 2, (RAW / f"{n}.rgba").read_bytes())
FONT = ImageFont.truetype("C:/Windows/Fonts/arialbd.ttf", 22); BG = (96, 88, 84)
def fit(im, box, w, h, smooth):
    im = im.crop(box); k = min(w / im.width, h / im.height)
    im = im.resize((int(im.width * k), int(im.height * k)), Image.LANCZOS if smooth else Image.NEAREST)
    c = Image.new("RGB", (w, h), BG); c.paste(im, ((w - im.width) // 2, (h - im.height) // 2), im); return c
def union(ims):
    b = [i.getbbox() for i in ims]
    return (min(x[0] for x in b) - 2, min(x[1] for x in b) - 2, max(x[2] for x in b) + 2, max(x[3] for x in b) + 2)
for name, title, out in (("any", "Limbs cut anywhere along them", "10_cut_anywhere"), ("shoulder", "Buckshot: shoulder off with the arm", "11_shoulder"),
                         ("waist", "Blast: torn apart at the waist", "12_split_waist"), ("chest", "Point-blank buckshot: split at the chest", "13_split_chest"),
                         ("broken", "Broken bones: hang on, fold wrong", "14_broken")):
    frames = [load(f"{name}_{i:02d}") for i in range(1, 19)]
    box = union(frames); close = load(name + "_close")
    seq = []
    for i, f in enumerate(frames):
        s = Image.new("RGB", (600, 34 + 420 + 28 + 420 + 28), (28, 26, 28)); d = ImageDraw.Draw(s)
        d.text((10, 6), title, font=FONT, fill=(240, 230, 220))
        s.paste(fit(f, box, 600, 420, False), (0, 34)); d.text((8, 456), "game pixels", font=FONT, fill=(190, 180, 175))
        s.paste(fit(close, close.getbbox(), 600, 420, True), (0, 482)); d.text((8, 904), "close, at rest", font=FONT, fill=(190, 180, 175))
        seq.append(s)
    seq[0].save(OUT / (out + ".gif"), save_all=True, append_images=seq[1:], duration=[500, 400] + [110] * 15 + [2000], loop=0)
    seq[-1].save(OUT / (out + "_end.png"))
print(sorted(x.name for x in OUT.glob("1*")))
