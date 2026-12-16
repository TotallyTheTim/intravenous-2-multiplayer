local C = assert(loadfile(arg[3] .. "/common.lua"))()
local R = arg[4] == "base" and assert(loadstring(assert(io.open(arg[3] .. "/base/ragdoll.lua", "rb")):read("*a"), "base"))() or C.R
C.R = R
local worst = {}
for _, from in ipairs({"front", "behind", "left", "right"}) do
	for s = 1, 40 do
		local rag, hit = C.body({from = from, seed = 100 + s}) hit()
		local before = {} for n, p in pairs(rag.p) do before[n] = {p[1], p[2], p[3]} end
		local top, leg, t = {0}, {0}, 0
		while not rag.done do
			R.update(rag, 1 / 120) t = t + 1 / 120
			local h = rag.p.pelvis
			for n, p in pairs(rag.p) do
				local v = math.sqrt((p[1] - before[n][1]) ^ 2 + (p[2] - before[n][2]) ^ 2 + (p[3] - before[n][3]) ^ 2) * 120
				if v > top[1] then top = {v, n, t, rag.bal and "bal" or "", rag.way} end
				if n == "anL" or n == "anR" then
					local q = math.sqrt((p[1] - before[n][1] - h[1] + before.pelvis[1]) ^ 2 + (p[2] - before[n][2] - h[2] + before.pelvis[2]) ^ 2) * 120
					if q > leg[1] then leg = {q, n, t, rag.bal and "bal" or ""} end
				end
			end
			for n, p in pairs(rag.p) do before[n] = {p[1], p[2], p[3]} end
		end
		worst[#worst + 1] = {top = top, leg = leg, id = from .. s, T = rag.T}
		R.remove(rag)
	end
end
for _, k in ipairs({"top", "leg"}) do
	table.sort(worst, function(a, b) return a[k][1] > b[k][1] end)
	for i = 1, 5 do local w = worst[i] print(k, w.id, string.format("T=%.2f v=%.0f %s t=%.3f %s", w.T or 0, w[k][1], w[k][2], w[k][3], w[k][4])) end
	print(k, "median", worst[80][k][1])
end
