-- per joint: the sharpest fold seen (angle between the two parts, degrees; 180 = straight) and the fastest it opens or
-- closes (degrees a second, over 1/30 s), over dying, sacks, knife, knocked out, thrown, blown up and piled bodies
local C = select(1, ...)
local R = C.R
local J = {{"elbow", {"shL", "elL", "wrL"}, {"shR", "elR", "wrR"}}, {"knee", {"hipL", "knL", "anL"}, {"hipR", "knR", "anR"}},
	{"hip", {"chest", "pelvis", "knL"}, {"chest", "pelvis", "knR"}}, {"waist", {"pelvis", "chest", "neck"}}, {"neck", {"chest", "neck", "head"}},
	{"shoulder", {"neck", "shL", "elL"}, {"neck", "shR", "elR"}}}
local function angle(a, b, c)
	local u, v = {a[1] - b[1], a[2] - b[2], a[3] - b[3]}, {c[1] - b[1], c[2] - b[2], c[3] - b[3]}
	local d = (u[1] * v[1] + u[2] * v[2] + u[3] * v[3]) / math.sqrt((u[1] ^ 2 + u[2] ^ 2 + u[3] ^ 2) * (v[1] ^ 2 + v[2] ^ 2 + v[3] ^ 2))
	return math.deg(math.acos(math.max(-1, math.min(1, d))))
end
return function(module)
	local res = {}
	for _, j in ipairs(J) do res[j[1]] = {fold = 180, speed = 0, fast = {}} end
	local function watch(bodies, hook)
		local was, t, frame = {}, 0, 0
		local function all(first)
			for n, rag in ipairs(bodies) do
				was[n] = was[n] or {}
				for _, j in ipairs(J) do
					for side = 2, #j do
						local a = angle(rag.p[j[side][1]], rag.p[j[side][2]], rag.p[j[side][3]])
						local key, r = j[1] .. side, res[j[1]]
						if not first then
							r.fold = math.min(r.fold, a)
							if frame % 4 == 0 then
								local v = math.abs(a - was[n][key]) * 30
								r.speed = math.max(r.speed, v)
								if v > 1 then r.fast[#r.fast + 1] = v end
							end
						end
						if frame % 4 == 0 then was[n][key] = a end
					end
				end
			end
		end
		all(true)
		repeat
			t = t + 1 / 120
			if hook then hook(t) end
			local awake = false
			for _, rag in ipairs(bodies) do
				if not rag.done then module.update(rag, 1 / 120) awake = true end
			end
			frame = frame + 1
			all()
		until not awake or t > 6
		for _, rag in ipairs(bodies) do module.remove(rag) end
	end
	local function one(o, hook)
		o.module = module
		local rag, hit = C.body(o)
		hit()
		watch({rag}, hook and function(t) hook(rag, t) end)
	end
	for _, from in ipairs({"front", "behind", "left", "right"}) do
		for s = 1, 12 do one({from = from, seed = 100 + s}) end
		for s = 1, 4 do
			one({from = from, seed = 200 + s, zone = "head"})
			one({from = from, seed = 300 + s, knife = true})
			one({from = from, seed = 400 + s, unconscious = true})
			one({from = from, seed = 500 + s, weapon = "remington_870"})
			one({from = from, seed = 600 + s}, function(rag, t) if math.abs(t - 0.2) < 1e-4 then module.blast(rag, 0, -40, 0.8) end end)
		end
	end
	local pile = {}
	for s = 1, 8 do
		local rag, hit = C.body({module = module, seed = 700 + s, from = ({"front", "behind", "left", "right"})[s % 4 + 1]})
		hit()
		pile[s] = rag
	end
	watch(pile)
	for _, r in pairs(res) do
		table.sort(r.fast)
		r.p99 = r.fast[math.max(1, math.floor(#r.fast * 0.99))] or 0
	end
	return res, J
end
