-- Shared camera: the primary's own camera call (player_state.handleCamera → camera:setPosition) is
-- shifted to the midpoint of all living players. Mouse aim stays correct because the game derives P1's
-- look direction from world-space mouse coordinates. Cutscene camera moves pass a 4th argument and are
-- left alone. Kept separate so split screen / off-screen arrows can replace it later.

local cam = {
	LEASH_FRACTION = 0.8, -- each player may be this fraction of the half-screen from the midpoint
}
COOP.camera = cam

local function midpoint()
	local list = COOP.players.api.alive()

	if #list < 2 then
		return nil
	end

	local sx, sy = 0, 0

	for _, p in ipairs(list) do
		sx, sy = sx + p.x, sy + p.y
	end

	return sx / #list, sy / #list
end

function cam.leashRadius()
	local hw, hh = camera.halfScrWScaled or 400, camera.halfScrHScaled or 225

	return math.min(hw, hh) * cam.LEASH_FRACTION * 2
end

local origSetPosition = camera.setPosition

function camera.setPosition(self, x, y, snap, scripted, ...)
	-- Online each instance follows its own player; the shared screen is local co-op only.
	if not scripted and not COOP.net.session.role and not COOP.context.inSwap() and game.playerActor and not game.playerActor.dead then
		local mx, my = midpoint()

		if mx then
			x, y = x + (mx - game.playerActor.x), y + (my - game.playerActor.y)
		end
	end

	return origSetPosition(self, x, y, snap, scripted, ...)
end

-- Leash for a non-primary player: drop the part of its movement that points further away from the
-- primary once it is at the edge, so both stay on the shared screen.
function cam.constrain(p)
	local primary = game.playerActor

	if not primary or primary == p or primary.dead or COOP.net.session.role then
		return
	end

	local dx, dy = p.x - primary.x, p.y - primary.y
	local dist = math.sqrt(dx * dx + dy * dy)

	if dist < cam.leashRadius() or dist == 0 then
		return
	end

	local nx, ny = dx / dist, dy / dist
	local mx, my = p.moveDirX or 0, p.moveDirY or 0
	local away = mx * nx + my * ny

	if away > 0 then
		p:setMoveDirection(mx - nx * away, my - ny * away)
	end
end
