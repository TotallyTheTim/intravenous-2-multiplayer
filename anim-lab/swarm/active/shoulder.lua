-- shoulders over many falls: how far each shoulder point strays from chest and neck (px), how deep the arm goes into the
-- trunk (px inside a 3.6 px core from hips to neck, elbow and the middles of the upper arm and forearm), how far behind the
-- back the elbow gets (px), and the twist the drawn upper arm carries against the collarbone (deg)
local C = select(1, ...) or assert(loadfile(arg[3] .. "/common.lua"))()
local R = C.R
local sqrt, max, min = math.sqrt, math.max, math.min
local function sub(a, b) return {a[1] - b[1], a[2] - b[2], a[3] - b[3]} end
local function dot(a, b) return a[1] * b[1] + a[2] * b[2] + a[3] * b[3] end
local function len(a) return sqrt(dot(a, a)) end
local function measure(module, settled)
	local res = {drift = 0, inside = 0, deep = 0, n = 0, behind = 0, twist = 0, restIn = 0, restN = 0}
	for _, from in ipairs({"front", "behind", "left", "right"}) do
		for s = 1, 20 do
			for _, o in ipairs({{}, {knife = true}, {zone = "head"}, {unconscious = true}, {weapon = "remington_870"}}) do
				if s <= 6 or not next(o) then
					local q = {from = from, seed = 100 + s, module = module} for k, v in pairs(o) do q[k] = v end
					local rag, hit = C.body(q) hit()
					local d0 = {}
					for _, n in ipairs({"shL", "shR"}) do d0[n] = {len(sub(rag.p[n], rag.p.chest)), len(sub(rag.p[n], rag.p.neck))} end
					local t = 0
					repeat
						module.update(rag, 1 / 60) t = t + 1 / 60
						local p = rag.p
						local up = sub(p.neck, p.pelvis)
						local side = sub(p.shL, p.shR)
						local fwd = {side[2] * up[3] - side[3] * up[2], side[3] * up[1] - side[1] * up[3], side[1] * up[2] - side[2] * up[1]}
						local fl = len(fwd)
						local worst = 0
						for _, S in ipairs({"L", "R"}) do
							local sh, el, wr = p["sh" .. S], p["el" .. S], p["wr" .. S]
							res.drift = max(res.drift, math.abs(len(sub(sh, p.chest)) - d0["sh" .. S][1]), math.abs(len(sub(sh, p.neck)) - d0["sh" .. S][2]))
							for _, pt in ipairs({el, {(sh[1] + el[1]) / 2, (sh[2] + el[2]) / 2, (sh[3] + el[3]) / 2}, {(el[1] + wr[1]) / 2, (el[2] + wr[2]) / 2, (el[3] + wr[3]) / 2}}) do
								local k = max(0, min(1, dot(sub(pt, p.pelvis), up) / dot(up, up)))
								local d = len(sub(pt, {p.pelvis[1] + up[1] * k, p.pelvis[2] + up[2] * k, p.pelvis[3] + up[3] * k}))
								worst = max(worst, 3.6 - d)
							end
							if fl > 1e-6 then res.behind = max(res.behind, -dot(sub(el, p.chest), fwd) / fl) end
						end
						res.deep, res.n = res.deep + (worst > 1 and 1 or 0), res.n + 1
						res.inside = max(res.inside, worst)
						if rag.done then res.restN = res.restN + 1 if worst > 1 then res.restIn = res.restIn + 1 end end
					until rag.done or t > 6
					module.remove(rag)
				end
			end
		end
	end
	return res
end
if select(1, ...) then return measure end
local base = assert(loadstring(assert(io.open(arg[3] .. "/base/ragdoll.lua", "rb")):read("*a"), "base"))()
for name, m in pairs({before = base, now = R}) do
	local r = measure(m)
	print(string.format("%-7s drift %.2f px   arm in trunk: deepest %.2f px, %.1f%% of frames > 1 px, at rest %d/%d   elbow behind back %.1f px", name, r.drift, r.inside, 100 * r.deep / r.n, r.restIn, r.restN, r.behind))
end
