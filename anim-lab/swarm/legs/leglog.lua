-- logs, for every pose of every actor, where the drawn ankles are in the world
local out = "C:/Users/TimHuijkman/GitHubProjects/Private projects/IV2-3 modding/anim-lab/out/ingame/"
local env = getfenv(UM3D.reload)
local function chunk(n) local c = assert(loadstring(UM3D.read(n), n)) setfenv(c, env) return c() end
local K = chunk("pose.lua")
local M = UM3D.motion
LEG = LEG or {}
LEG.rows, LEG.on, LEG.frame = {}, false, LEG.frame or 0
M.orig = M.orig or M.frame          -- a reload brings a new mover
local ids, nid = {}, 0
M.frame = function(rec, c)
	local pose = M.orig(rec, c)
	if LEG.on and c.origin and #LEG.rows < 60000 then
		if not ids[rec] then nid = nid + 1 ids[rec] = nid end
		local S = c.S
		local at = K.fk(S, pose)
		local o, rot = c.origin, c.rot
		local co, s = math.cos(rot), math.sin(rot)
		local function w(p) return o[1] - co * p[1] - s * p[2], o[2] - s * p[1] + co * p[2] end
		local g = rec.gait
		local lx, ly = w(at[S.i["Foot.L"]])
		local rx, ry = w(at[S.i["Foot.R"]])
		local sole = {}
		for _, q in ipairs({"L", "R"}) do
			local bone = S.i["Foot." .. q]
			for _, v in ipairs({{0, 1.5, -2.31}, {0, -4.5, -2.31}}) do
				local d = K.turn(pose.r[bone], v)
				local ft = at[bone]
				local x, y = w({ft[1] + d[1], ft[2] + d[2]})
				sole[#sole + 1] = string.format("%.3f,%.3f,%.3f", x, y, ft[3] + d[3])
			end
		end
		local who = game.playerActor and (UM3D.playerRec == rec) and "p" or "?"
		LEG.rows[#LEG.rows + 1] = string.format("%s,%d,%d,%.4f,%.5f,%.3f,%.3f,%.4f,%s,%.2f,%d,%.2f,%.3f,%.3f,%.3f,%d,%.3f,%.3f,%.3f,%d,%.2f,%.2f",
			LEG.tag or "-", LEG.frame, ids[rec], c.t, c.dt or 0, o[1], o[2], rot, c.name, g and g.speed or -1, g and (g.still and 1 or 0) or -1, g and g.run or -1,
			lx, ly, at[S.i["Foot.L"]][3], g and g.feet.L.down and 1 or 0, rx, ry, at[S.i["Foot.R"]][3], g and g.feet.R.down and 1 or 0,
			g and g.drop or 0, rec.planted or 0) .. "," .. table.concat(sole, ",")
	end
	return pose
end
if not LEG.hook then
	LEG.hook = true
	local pump = love.event.pump
	love.event.pump = function(...)
		LEG.frame = LEG.frame + 1
		if LEG.tick then pcall(LEG.tick) end
		return pump(...)
	end
	local mp, mx, my = love.mouse.getPosition, love.mouse.getX, love.mouse.getY
	love.mouse.getPosition = function() if LEG.mouse then return LEG.mouse[1], LEG.mouse[2] end return mp() end
	love.mouse.getX = function() if LEG.mouse then return LEG.mouse[1] end return mx() end
	love.mouse.getY = function() if LEG.mouse then return LEG.mouse[2] end return my() end
end
-- seq = list of {tag, seconds, keys, look = {dx, dy}}
function LEG.run(seq, file)
	LEG.rows = {}
	local i, t = 0, 0
	LEG.on = true
	LEG.tick = function()
		local p = game.playerActor
		t = t - love.timer.getDelta()
		if t <= 0 then
			i = i + 1
			for k in pairs(FAKE) do LIFT(k) end
			local s = seq[i]
			if not s then
				LEG.on, LEG.tick, LEG.mouse = false, nil, nil
				local f = io.open(out .. file, "w") f:write(table.concat(LEG.rows, "\n")) f:close()
				return
			end
			t, LEG.tag, LEG.cur = s[2], s[1], s
			for _, k in ipairs(s[3]) do PRESS(k) end
		end
		local s = LEG.cur
		p.invisible = true
		if s.look then
			local x, y = p:getPos()
			LEG.mouse = {(x - camera.x) * camera.scaleX + s.look[1], (y - camera.y) * camera.scaleY + s.look[2]}
		end
		if s.each then s.each(p) end
	end
end
return "logger on"
