-- Test helpers for automated verification. Off unless COOP.DEBUG is set in main.lua.
-- F11: move both players next to the nearest living hostile NPC (to test enemy targeting / death).
-- F8: kill P1 (tests the death handover to P2).

local debug = {
	TELEPORT_DISTANCE = 140,
}
COOP.debug = debug

local function nearestEnemy(p)
	local best, bestDist

	for _, npc in ipairs(game.worldObject:getNPCs()) do
		if npc.ENEMY and not npc:isDead() and npc.passesEnemyFilter and npc:passesEnemyFilter(p) then
			local dx, dy = npc.x - p.x, npc.y - p.y
			local d = dx * dx + dy * dy

			if not bestDist or d < bestDist then
				best, bestDist = npc, d
			end
		end
	end

	return best
end

function debug.teleportToEnemy()
	local p1, p2 = COOP.players[1], COOP.players[2]

	if not p1 then
		return
	end

	local npc = nearestEnemy(p1)

	if not npc then
		COOP.log.info("debug: no enemy found")

		return
	end

	-- Approach from the side we're on, so we tend to land in the same open space.
	local dx, dy = p1.x - npc.x, p1.y - npc.y
	local len = math.max(1, math.sqrt(dx * dx + dy * dy))
	local nx, ny = dx / len, dy / len
	local x, y = npc.x + nx * debug.TELEPORT_DISTANCE, npc.y + ny * debug.TELEPORT_DISTANCE

	p1:setPos(p1:adjustSpawnPosition(x, y))

	if p2 then
		p2:setPos(p2:adjustSpawnPosition(x - ny * 32, y + nx * 32))
	end

	COOP.log.info(string.format("debug: teleported near %s at %d,%d", tostring(npc.class), npc.x, npc.y))
end

function debug.killPrimary()
	local p = game.playerActor

	if p and not p.dead then
		p:_die({})
	end
end
