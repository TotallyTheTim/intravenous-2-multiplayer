-- Test helpers for automated verification. Off unless COOP.DEBUG is set in main.lua.
-- F7: P2 to nearest interactable. F11: move both players next to the nearest living hostile NPC (to test enemy targeting / death).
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

-- F7: put P2 next to the nearest interactable object, facing it (tests P2 interaction).
function debug.teleportToInteractable()
	local p = COOP.players[2]

	if not p or p.dead or not objectSelector.quadtree then
		return
	end

	local r = 1500
	local best, bestDist, bx, by

	for _, o in ipairs(objectSelector.quadtree:query(p.x - r, p.y - r, r * 2, r * 2)) do
		if o:isValid() and o:getCanInteract() then
			local ox, oy = o:getObjectQueryPos(p)
			local d = (ox - p.x) ^ 2 + (oy - p.y) ^ 2

			if not bestDist or d < bestDist then
				best, bestDist, bx, by = o, d, ox, oy
			end
		end
	end

	if not best then
		COOP.log.info("debug: no interactable found")

		return
	end

	p:setPos(p:adjustSpawnPosition(bx - 24, by))
	p:setTargetViewAngle(math.atan2(by - p.y, bx - p.x))
	COOP.log.info(string.format("debug: P2 next to %s at %d,%d", tostring(best.class or best), bx, by))
end

function debug.killPrimary()
	local p = game.playerActor

	if p and not p.dead then
		p:_die({})
	end
end
