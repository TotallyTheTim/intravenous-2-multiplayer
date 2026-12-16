local C = assert(loadfile(arg[3] .. "/common.lua"))()
local R = C.R
for _, from in ipairs({"front", "behind", "left"}) do
	for _, T in ipairs({0, 0.4, 0.8, 1.2}) do
		local rag, hit = C.body({from = from, T = T, seed = 5, way = "sack"})
		hit()
		local line = {from, "T=" .. T}
		local t, down, gave = 0, nil, nil
		while not rag.done and t < 6 do
			R.update(rag, 1 / 60) t = t + 1 / 60
			if not down and rag.p.pelvis[3] < 14 then down = t end
			if math.floor(t * 60 + .5) % 9 == 0 and t < 1.3 then
				line[#line + 1] = string.format("|%.0f,%.0f,%.0f%s%s", rag.p.chest[1], rag.p.chest[2], rag.p.pelvis[3], rag.bal and "b" .. rag.bal.steps or "", rag.bal and rag.bal.swing and "s" or "")
			end
		end
		line[#line + 1] = string.format(" down=%.2f done=%.2f gave=%s", down or -1, t, rag.gave and string.format("%.2f", rag.gave) or "-")
		print(table.concat(line, " "))
	end
end
