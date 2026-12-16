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
	if rec.key ~= c.name then
		rec.from, rec.since = rec.pose, c.t
		local b = rec.key and acts.parse(rec.key)
		rec.fade = (c.name:find("fire") and 0.05) or ((a.prone == true) ~= (b and b.prone == true) and 0.3) or 0.16
		rec.key = c.name
	end
	local pose = acts.pose({S = c.S, base = c.base, name = c.name, p = c.p, t = c.t, phase = rec.phase, speed = speed, target = c.target,
		ledge = c.ledge})
	if rec.from then
		local k = (c.t - rec.since) / rec.fade
		if k < 1 then pose = K.mix(c.S, rec.from, pose, k * k * (3 - 2 * k)) else rec.from = nil end
	end
	rec.pose = K.copy(pose)          -- before the legs: the next crossfade starts from the clip's own
	if g then
		local was = rec.planted or 0
		rec.planted = min(1, was + dt / 0.18)
		if dt == 0 then rec.planted = 1 end
		pose = gait.apply(c.S, pose, g, rec.planted, dt)
	else
		rec.planted = 0
	end
	return pose
end

return M
