-- One actor, one frame: the pose of the animation, crossfaded from the last one, with the legs on the ground. The
-- game side (renderer.lua) and the offline bench (anim-lab\bench) both come through here.
local K, acts, gait = ...
local min, sqrt, pi, abs, atan2 = math.min, math.sqrt, math.pi, math.abs, math.atan2
local M = {}

-- rec = the actor's table. c = {S, base, name, p, t, dt, origin = {x, y} (the world under the model's origin),
-- rot, target (model coords), ledge = {d, h}, speed (only for previews, without origin)}
function M.frame(rec, c)
	local a = acts.parse(c.name)
	local dt = c.dt or 0
	local upright = c.origin and gait.standing(a)
	-- not drawn for a while (out of view): the feet start over where he is now
	if rec.drawnAt and c.t - rec.drawnAt > 0.15 then rec.gait, rec.planted = nil, nil end
	rec.drawnAt = c.t
	local g
	if upright then
		g = gait.step(rec, c.S, c.base, c.origin, c.rot, dt)
	else
		rec.gait = nil
	end
	local speed = g and g.speed or c.speed or 0
	if g and not g.still then
		-- the arms follow the feet's frame of the clip, eased so that a new first step does not jerk them
		local d = (g.clipPhase - (rec.phase or g.clipPhase) + 0.5) % 1 - 0.5
		rec.phase = (g.clipPhase - d + math.max(-dt * 5, math.min(dt * 5, d))) % 1
	else
		rec.phase = rec.phase or c.phase or 0
	end
	-- crawling has no gait to drive it: the cycle runs on the ground he covers (and slowly while he turns)
	local crawl = (a.prone and a.action == "walk") or a.action == "crawl" or a.action:find("^crawl_floor") or a.action:find("_vent_crawl$")
	if crawl then
		local o, was, dist = c.origin, rec.at, (c.speed or 24) * dt
		if o then dist = was and min(sqrt((o[1] - was[1]) ^ 2 + (o[2] - was[2]) ^ 2), 200 * dt) or 0 end
		rec.phase = ((rec.phase or 0) + math.max(dist / 24, dt * 0.8)) % 1
	end
	rec.at = c.origin and {c.origin[1], c.origin[2]} or nil
	-- the gun he had, for getting down and up (those animations name no weapon)
	if a.action == "crawl_idle" or a.action == "crawl_floor" then rec.gun = nil end          -- holstered
	if a.weapon then
		local g = acts.guns[a.weapon]
		rec.gun = g and g[1] ~= "none" and g[1] ~= "item" and g[1] ~= "knife" and a.weapon or nil
	end
	if rec.key ~= c.name then
		rec.from, rec.since = rec.pose, c.t
		local b = rec.key and acts.parse(rec.key)
		rec.fade = (c.name:find("fire") and 0.05) or ((a.prone == true) ~= (b and b.prone == true) and 0.3) or 0.16
		rec.key = c.name
	end
	local pose = acts.pose({S = c.S, base = c.base, name = c.name, p = c.p, t = c.t, phase = rec.phase, speed = speed, target = c.target,
		ledge = c.ledge, held = rec.gun})
	if rec.from then
		local k = (c.t - rec.since) / rec.fade
		if k < 1 then pose = K.mix(c.S, rec.from, pose, k * k * (3 - 2 * k)) else rec.from = nil end
	end
	rec.pose = K.copy(pose)          -- before the legs: the next crossfade starts from the clip's own
	if g then
		local was = rec.planted or 1          -- just appeared: on his feet at once
		rec.planted = min(1, was + dt / 0.18)
		if dt == 0 then rec.planted = 1 end
		pose = gait.apply(c.S, pose, g, rec.planted, dt)
	else
		rec.planted = 0
	end
	return pose
end

return M
