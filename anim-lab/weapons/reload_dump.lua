-- The mod's own acts.lua and pose.lua (read only), run offline: bone matrices, gun and prop transform of each reload.
-- arg[1] = mod files folder, arg[2] = output file, arg[3] = list "gun:action:p:prone,..."
local root, out = arg[1], arg[2]
local function read(n) local f = assert(io.open(root .. "/" .. n, "rb")) local d = f:read("*a") f:close() return d end
local function chunk(n, ...) return assert(loadstring(read(n), n))(...) end
local K = chunk("pose.lua")
local acts = chunk("acts.lua", K)
local ffi = require("ffi")
local skel = loadstring(read("data/skel_p.lua"))()
local S = K.skeleton(skel.names, skel.heads)
local base = {}
for _, kind in ipairs({"idle", "walk", "run"}) do
	local d = read("data/base_p_" .. kind .. ".bin")
	local f = ffi.cast("const float*", d)
	local n = #skel.names
	base[kind] = {}
	for i = 0, #d / (n * 64) - 1 do
		local fr = {}
		for b = 0, n - 1 do local m = {} for k = 0, 15 do m[k + 1] = f[(i * n + b) * 16 + k] end fr[b + 1] = m end
		base[kind][i + 1] = fr
	end
end
local o = assert(io.open(out, "w"))
local function nums(t) local s = {} for i = 1, #t do s[i] = string.format("%.6f", t[i]) end return table.concat(s, " ") end
for gun, action, p, prone in arg[3]:gmatch("([%w]+):([%a_]+):([%d%.]+):(%d)") do
	local name = "player_" .. (prone == "1" and "prone_" or "") .. gun .. "_" .. action
	local pose = acts.pose({S = S, base = base, name = name, p = tonumber(p), t = 0, speed = 0, phase = 0})
	local m = K.matrices(S, pose)
	o:write("frame ", gun, " ", action, " ", p, " ", prone, "\n")
	for b = 1, S.n do o:write("bone ", nums(m[b]), "\n") end
	for _, key in ipairs({"gun", "prop"}) do
		local h = pose[key]
		if h then o:write(key, " ", h.name, " ", nums(h.r), " ", nums(h.p), "\n") end
	end
end
o:close()
