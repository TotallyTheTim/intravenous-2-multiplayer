local C = assert(loadfile(arg[3] .. "/common.lua"))()
local R = C.R
for _, from in ipairs({"front", "behind", "left", "right"}) do
	local d, ax, al, ac, n = C.DIRS[from], 0, 0, 0, 0
	local by = {0, 0, 0, 0}
	for s = 1, 40 do
		local rag, hit = C.body({from = from, seed = 100 + s}) hit()
		local x0, y0 = (rag.p.pelvis[1] + rag.p.chest[1]) / 2, (rag.p.pelvis[2] + rag.p.chest[2]) / 2
		while not rag.done do R.update(rag, 1 / 60) end
		local x, y = (rag.p.pelvis[1] + rag.p.chest[1]) / 2 - x0, (rag.p.pelvis[2] + rag.p.chest[2]) / 2 - y0
		local a, c = x * d[1] + y * d[2], -x * d[2] + y * d[1]
		al, ac = al + a, ac + c
		local hx = (rag.p.head[1] - rag.p.pelvis[1]) * d[1] + (rag.p.head[2] - rag.p.pelvis[2]) * d[2]
		local bucket = rag.T < 0.15 and 1 or rag.T < 0.5 and 2 or rag.T < 0.85 and 3 or 4
		if a <= 6 then by[bucket] = by[bucket] + 1 end
		R.remove(rag)
	end
	print(from, "along", al / 40, "across", ac / 40, "bad by T bucket", table.concat(by, " "))
end
