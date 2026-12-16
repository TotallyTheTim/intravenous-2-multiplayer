local C = assert(loadfile(arg[3] .. "/common.lua"))()
local R = C.R
local n = 0
for _, from in ipairs({"front", "behind", "left", "right"}) do
	for s = 1, 40 do
		local rag, hit = C.body({from = from, seed = 100 + s}) hit()
		local t, was, line = 0, {}, {}
		while not rag.done do
			R.update(rag, 1 / 60) t = t + 1 / 60
			if t > 1.9 and math.floor(t * 60 + 0.5) % 30 == 0 then
				local top, who = 0, ""
				for k, p in pairs(rag.p) do
					if was[k] then
						local v = math.sqrt((p[1] - was[k][1]) ^ 2 + (p[2] - was[k][2]) ^ 2 + (p[3] - was[k][3]) ^ 2)
						if v > top then top, who = v, k end
					end
					was[k] = {p[1], p[2], p[3]}
				end
				line[#line + 1] = string.format("%s %.2f", who, top)
			end
		end
		if t > 3.9 and n < 4 then n = n + 1 print(from, s, t, table.concat(line, " | ")) end
		R.remove(rag)
	end
end
