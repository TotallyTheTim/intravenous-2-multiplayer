local out = "C:/Users/TimHuijkman/GitHubProjects/Private projects/IV2-3 modding/anim-lab/out/ingame/film/"
local function film(tag, from, keep)
	local t, f, n = 0, 0, 0
	return function(p)
		if t == 0 then p:setPos(3093, 3100) end
		t = t + love.timer.getDelta() f = f + 1
		local pl = UM3D.place
		if t > from and f % 3 == 0 and n < keep and pl then
			n = n + 1
			local data = UM3D.screen:newImageData():encode("png"):getString()
			local h = io.open(out .. tag .. string.format("_%02d_%d_%d_%d_%d_%d.png", n, math.floor(pl.x * 100), math.floor(pl.y * 100), math.floor(pl.px * 100), math.floor(pl.py * 100), math.floor(pl.rot * 10000)), "wb")
			h:write(data) h:close()
		end
	end
end
LEG.run({
 {"settle", 0.8, {}, look = {0,-200}},
 {"walk", 1.6, {"w"}, look = {0,-200}, each = film("walk", 0.5, 30)},
 {"stop", 0.8, {}, look = {0,-200}},
 {"sprint", 1.1, {"w","lshift"}, look = {0,-200}, each = film("sprint", 0.3, 24)},
 {"stop", 0.8, {}, look = {0,-200}},
 {"strafe", 1.2, {"a"}, look = {0,-200}, each = film("strafe", 0.3, 30)},
}, "legs_film.csv")
return tostring(UM3D.screen) .. " " .. tostring(UM3D.place and UM3D.place.x)
