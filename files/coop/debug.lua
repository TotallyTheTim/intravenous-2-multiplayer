-- Test helpers for automated verification. Off unless COOP.DEBUG is set in main.lua.
-- F11: move both players next to the nearest living hostile NPC (to test enemy targeting / death).
-- F8: kill P1 (tests the death handover to P2).

local debug = {
	TELEPORT_DISTANCE = 90,
}
COOP.debug = debug

local function nearestEnemy(p)
	local best, bestDist

	for _, npc in ipairs(game.worldObject:getNPCs()) do
		if npc.ENEMY and not npc:isDead() and not npc.unconscious and npc.passesEnemyFilter and npc:passesEnemyFilter(p) then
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
	local list = COOP.players.api.alive()

	if not list[1] then
		return
	end

	local npc = nearestEnemy(list[1])

	if not npc then
		COOP.log.info("debug: no enemy found")

		return
	end

	-- Living players on the enemy's line of sight: the highest slot closest, the others further back.
	local a = npc.viewAngleRad or 0
	local fx, fy = math.cos(a), math.sin(a)

	for i, p in ipairs(list) do
		local d = debug.TELEPORT_DISTANCE * (#list - i + 1)

		p:setPos(p:adjustSpawnPosition(npc.x + fx * d, npc.y + fy * d))
	end

	COOP.log.info(string.format("debug: teleported near %s at %d,%d", tostring(npc.class), npc.x, npc.y))
end

function debug.killPrimary()
	local p = game.playerActor

	if p and not p.dead then
		p:_die({})
	end
end
