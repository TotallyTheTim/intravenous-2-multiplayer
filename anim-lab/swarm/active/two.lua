local C = assert(loadfile(arg[3] .. "/common.lua"))()
local R = arg[4] == "base" and assert(loadstring(assert(io.open(arg[3] .. "/base/ragdoll.lua", "rb")):read("*a"), "base"))() or C.R
local worst, high = 0, 0
for s = 1, 60 do
	math.randomseed(s)
	local rags = {R.new(C.meta, C.pose, {0, 0}, nil, "dead")}
	for fr = 1, 800 do
		if fr == 90 then rags[2] = R.new(C.meta, C.pose, {0, 0}, nil, "dead") end
		local awake = false
		for _, r in ipairs(rags) do if not r.done then awake = true R.update(r, 1 / 60) end end
		if not awake and fr > 90 then break end
	end
	local top = 0
	for _, r in ipairs(rags) do for _, p in pairs(r.p) do top = math.max(top, p[3]) end end
	worst = math.max(worst, top)
	if top > 20 then high = high + 1 end
	for _, r in ipairs(rags) do R.remove(r) end
end
print("highest point at rest", worst, "piles over 20 px", high, "of 60")
