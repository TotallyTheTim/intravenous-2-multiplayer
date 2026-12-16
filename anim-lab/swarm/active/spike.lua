local C = assert(loadfile(arg[3] .. "/common.lua"))()
local R = C.R
local function angle(a, b, c)
	local u, v = {a[1] - b[1], a[2] - b[2], a[3] - b[3]}, {c[1] - b[1], c[2] - b[2], c[3] - b[3]}
	local d = (u[1] * v[1] + u[2] * v[2] + u[3] * v[3]) / math.sqrt((u[1] ^ 2 + u[2] ^ 2 + u[3] ^ 2) * (v[1] ^ 2 + v[2] ^ 2 + v[3] ^ 2))
	return math.deg(math.acos(math.max(-1, math.min(1, d))))
end
for _, o in ipairs({{}, {zone = "head"}, {knife = true}, {unconscious = true}, {weapon = "remington_870"}}) do
	local top = {0}
	for _, from in ipairs({"front", "behind", "left", "right"}) do
		for s = 1, 8 do
			local q = {from = from, seed = 100 + s} for k, v in pairs(o) do q[k] = v end
			local rag, hit = C.body(q) hit()
			local was, t, n = nil, 0, 0
			while not rag.done do
				R.update(rag, 1 / 120) t = t + 1 / 120
				local a = angle(rag.p.shL, rag.p.elL, rag.p.wrL)
				if was and math.abs(a - was) * 120 > top[1] then
					local w, el, sh = rag.p.wrL, rag.p.elL, rag.p.shL
					top = {math.abs(a - was) * 120, t, was, a, from, s, rag.bal and "bal" or "", w[3], el[3], sh[3]}
				end
				was = a
			end
			R.remove(rag)
		end
	end
	print((next(o) or "shot"), unpack(top))
end
