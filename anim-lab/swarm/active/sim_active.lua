-- bone matrices per frame (30 fps) for render_active.py. args: mod files, code folder, this folder, output folder
local C = assert(loadfile(arg[3] .. "/common.lua"))()
local R, out = C.R, arg[4]
local HIT, N = 6, 6 + 84
-- {name, title, side view (y or x), opts}
local CASES = {
	{"f_long", "shot from the front", "y", {from = "front", T = 0.8, seed = 5, way = "sack"}},
	{"b_long", "shot from behind", "y", {from = "behind", T = 0.8, seed = 9, way = "sack"}},
	{"s_long", "shot from his side (front view)", "x", {from = "left", T = 0.8, seed = 5, way = "sack"}},
	{"r1", "shot, random length", "y", {from = "front", seed = 21}},
	{"r2", "behind, random length", "y", {from = "behind", seed = 36}},
	{"knife", "thrown knife", "y", {from = "front", knife = true, seed = 7}},
	{"head", "head shot", "y", {from = "front", zone = "head", seed = 5}},
	{"out", "knocked unconscious", "y", {from = "behind", unconscious = true, seed = 8}},
}
local function frame(rag)
	local line = {}
	for _, m in ipairs(R.matrices(rag)) do for k = 1, 16 do line[#line + 1] = string.format("%.4f", m[k]) end end
	return table.concat(line, " ")
end
local list = {}
for _, c in ipairs(CASES) do
	local name, o = c[1], c[4]
	local rag, hit = C.body(o)
	local frames, T = {}, 0
	for k = 0, N do
		if k == HIT then hit() T = rag.T or 0 end
		if k > HIT then R.update(rag, 1 / 30) end
		local s = (k > HIT) and rag.strong or (T > 0 and 1 or 0)
		frames[#frames + 1] = string.format("%.3f %d %s", s, rag.bal and 1 or 0, frame(rag))
	end
	local f = assert(io.open(out .. "/frames_" .. name .. ".txt", "w"))
	f:write(table.concat(frames, "\n"))
	f:close()
	list[#list + 1] = table.concat({name, c[2], c[3], string.format("%.2f", T), tostring(HIT)}, "|")
	R.remove(rag)
end
local f = assert(io.open(out .. "/cases.txt", "w")) f:write(table.concat(list, "\n")) f:close()
