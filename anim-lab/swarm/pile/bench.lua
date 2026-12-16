local root = ROOT
local function read(n) local f = assert(io.open(root .. n, "rb")) local d = f:read("*a") f:close() return d end
local function chunk(n) return assert(loadstring(read(n), n))() end
local K, R = chunk("mod/um_player3d/files/pose.lua"), chunk("swarm/pile/ragdoll.lua")
assert(loadstring(read("swarm/pile/renderer.lua"), "renderer"))
local meta = chunk("mod/um_player3d/files/data/goon.lua")
local S = K.skeleton(meta.names, meta.heads)
local ffi = require("ffi")
local d = read("mod/um_player3d/files/data/base_g_idle.bin")
local f = ffi.cast("const float*", d)
local idle = {}
for b = 0, #meta.names - 1 do local m = {} for k = 0, 15 do m[k + 1] = f[b * 16 + k] end idle[b + 1] = m end
local pose = K.matrices(S, K.fromMatrices(S, idle))
math.randomseed(1)
local function run(n, gap)
	local rags, frames, worst, total, fr = {}, 0, 0, 0, 0
	while fr < 2000 do
		if fr % gap == 0 and #rags < n then
			for _ = 1, (gap == 1 and n or 1) do rags[#rags + 1] = R.new(meta, pose, {0, 0}, nil, "dead") end
		end
		local t, awake = os.clock(), 0
		for _, r in ipairs(rags) do if not r.done then awake = awake + 1 R.update(r, 1 / 60) end end
		t = os.clock() - t
		total, worst, fr = total + t, math.max(worst, t), fr + 1
		if awake == 0 and #rags >= n then break end
	end
	local top = 0
	for _, r in ipairs(rags) do for _, p in pairs(r.p) do assert(p[3] == p[3]) top = math.max(top, p[3]) end end
	print(string.format("%d bodies, one per %d frames: %d frames, avg %.2f ms, worst %.1f ms, pile top %.1f", n, gap, fr, total / fr * 1000, worst * 1000, top))
	return rags
end
run(30, 1)
run(2, 90)
local rags = run(30, 20)
local high = {} for i, r in ipairs(rags) do high[i] = select(3, R.middle(r)) end
R.impulse(rags[1], rags[1].p.chest[1], rags[1].p.chest[2], 0, 1, 100, 100)
local woke = 0 for _, r in ipairs(rags) do if not r.done then woke = woke + 1 end end
print("shot the bottom one, awake:", woke)
for i = 1, 600 do for _, r in ipairs(rags) do if not r.done then R.update(r, 1 / 60) end end end
R.remove(rags[1])
woke = 0 for i = 2, 30 do if not rags[i].done then woke = woke + 1 end end
print("removed the bottom one, woke:", woke)
