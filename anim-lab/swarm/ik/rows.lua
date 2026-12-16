local function read(p) for _, r in ipairs({".", "../base", "../../mod/um_player3d/files"}) do local f = io.open(r .. "/" .. p, "rb") if f then local d = f:read("*a") f:close() return d end end error(p) end
local K = assert(loadstring(read("pose.lua")))()
local acts = assert(loadstring(read("acts.lua")))(K)
local s = loadstring(read("data/skel_p.lua"))() local S = K.skeleton(s.names, s.heads)
local ffi = require("ffi")
local function clip(n) local d = read("data/base_p_" .. n .. ".bin") local f = ffi.cast("const float*", d) local out = {}
	for i = 0, #d / (S.n * 64) - 1 do local fr = {} for b = 0, S.n - 1 do local m = {} for k = 0, 15 do m[k + 1] = f[(i * S.n + b) * 16 + k] end fr[b + 1] = m end out[#out + 1] = fr end return out end
local base = {idle = clip("idle"), walk = clip("walk"), run = clip("run"), vault = clip("vault"), vault_m = clip("vault_m")}
local J = {"Hips","Chest","Neck","Head","UpperArm.L","ForeArm.L","Hand.L","UpperArm.R","ForeArm.R","Hand.R","UpperLeg.L","LowerLeg.L","Foot.L","UpperLeg.R","LowerLeg.R","Foot.R"}
local rows = {}
for _, row in ipairs({{"PACK ClimbUp_1m as is", 0, true}, {"OURS, left hand", 0}, {"OURS mirrored, right hand", 0.6}}) do
	local V, keep = acts.VAULT, {}
	for k, x in pairs(V) do keep[k] = x end
	if row[3] then V.lift, V.roll, V.on, V.full = 0, 0, 2, 3 end
	local frames = {}
	for n = 0, 40 do
		local u = math.max(0, math.min(1, (n - 5) / 30))
		local d = 20 - 46 * u * u
		local P = acts.pose({S = S, base = base, name = "player_climb_over_wall", p = u, t = 1, phase = row[2], ledge = {d = d, h = 23, t = 16}})
		local at = K.fk(S, P)
		local j = {}
		for _, nm in ipairs(J) do local p = at[S.i[nm]] j[#j + 1] = string.format('"%s":[%.2f,%.2f,%.2f]', nm, p[1], p[2], p[3]) end
		frames[#frames + 1] = string.format('{"x":0,"y":%.2f,"rot":0,"wall":[%.2f,23,16],"j":{%s}}', -(20 - d), d, table.concat(j, ","))
	end
	for k, x in pairs(keep) do V[k] = x end
	rows[#rows + 1] = '["' .. row[1] .. '",[' .. table.concat(frames, ",") .. ']]'
end
print("[" .. table.concat(rows, ",") .. "]")
