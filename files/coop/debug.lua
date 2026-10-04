-- Test helpers for automated verification. Off unless COOP.DEBUG is set in main.lua.
-- F7: P2 to nearest interactable. F11: move both players next to the nearest living hostile NPC (to test enemy targeting / death).
-- F6: kill P1 (tests the death handover to P2).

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

-- Automated scenario tests (mp_scenarios.py drives these through the agent bridge) -----------------------

-- A key press through the game's real input pipeline, as if typed.
function debug.press(key)
	local G = COOP.native.G

	G.love.keypressed(key, key, false)
	G.love.keyreleased(key, key)
end

local function pstate(p)
	if not p then
		return "-"
	end

	return string.format("%s/%s/%s/hp%s/%s", p.dead and "dead" or "alive", tostring(p.state and p.state.id),
		p.inputEnabled and "in" or "noin", tostring(p.health and math.floor(p.health)), tostring(p.maxHealth and math.floor(p.maxHealth)))
end

-- One line of facts for assertions: PROBE key=value ...
function debug.probe(tag)
	local G = COOP.native.G
	local s = COOP.net.session
	local cs = G.cutscene and G.cutscene.state and G.cutscene.state.cutscene
	local p = game.playerActor
	local fields = {
		"tag=" .. tostring(tag),
		"role=" .. tostring(s.role) .. ":" .. tostring(s.state),
		"inlevel=" .. tostring(game.worldObject ~= nil),
		"cs=" .. tostring(cs and cs.configID or "none"),
		"dlg=" .. tostring(G.dialogueHandler and G.dialogueHandler:isActive() or false),
		"primary=" .. tostring(p and (p.coopSlot or "?")),
		"P1=" .. pstate(COOP.players[1]),
		"P2=" .. pstate(COOP.players[2]),
		"over=" .. tostring(G.game.gameOver),
		"resetting=" .. tostring(game.worldObject and game.worldObject.isResetting or false),
		"saving=" .. tostring(G.game.savingGame),
		"finished=" .. tostring(game.worldObject and game.worldObject:getLevelFinished() or false),
		"banner=" .. tostring(COOP.banner and COOP.banner:gsub("%s", "_") or "none"),
		"errs=" .. COOP.log.errors,
	}

	local line = "PROBE " .. table.concat(fields, " ")

	if COOP.agent and COOP.agent.pid then
		pcall(G.love.filesystem.write, "probe_" .. COOP.agent.pid .. ".txt", line)
	end
end

-- One step through a cutscene as a player would: answer the dialogue with 1, or confirm the loadout menu.
function debug.advanceCutscene()
	local G = COOP.native.G
	local lsm = G.loadoutSelectionMenu

	if lsm and lsm.loadoutFrame and lsm.loadoutFrame.kill then
		lsm.loadoutFrame:kill()
	elseif G.dialogueHandler and G.dialogueHandler:isActive() then
		-- 1 picks the answer, space continues the text (what a player mashes through dialogue).
		debug.press("1")
		debug.press("space")
	end
end
