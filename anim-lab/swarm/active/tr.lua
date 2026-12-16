local C = assert(loadfile(arg[3] .. "/common.lua"))()
local R = C.R
local d = C.DIRS[arg[4]]
local shown = 0
for s = 1, 40 do
	local rag, hit = C.body({from = arg[4], seed = 100 + s}) hit()
	local x0, y0 = (rag.p.pelvis[1] + rag.p.chest[1]) / 2, (rag.p.pelvis[2] + rag.p.chest[2]) / 2
	local line, k = {}, 0
	while not rag.done do
		R.update(rag, 1 / 60) k = k + 1
		if k % 9 == 0 and k < 110 then
			local p = rag.p
			line[#line + 1] = string.format("[c%.0f p%.0f z%.0f %s]", (p.chest[1] - x0) * d[1] + (p.chest[2] - y0) * d[2], (p.pelvis[1] - x0) * d[1] + (p.pelvis[2] - y0) * d[2], p.pelvis[3],
				rag.bal and (rag.bal.steps .. (rag.bal.swing and rag.bal.swing.q or "")) or "-")
		end
	end
	local x, y = (rag.p.pelvis[1] + rag.p.chest[1]) / 2 - x0, (rag.p.pelvis[2] + rag.p.chest[2]) / 2 - y0
	if x * d[1] + y * d[2] <= 6 and shown < 5 then shown = shown + 1 print(s, string.format("T %.2f", rag.T), table.concat(line)) end
	R.remove(rag)
end
