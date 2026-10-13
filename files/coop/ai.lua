-- Enemies build their target list from other NPCs plus game.playerActor only (goon.filterEnemies).
-- Add the co-op players to it.

local ai = {}
COOP.ai = ai

local goon = actor.registeredByID and actor.registeredByID.goon

local function addCoopEnemies(npc)
	for _, p in ipairs(COOP.players.api.alive()) do
		if p ~= game.playerActor and not p.coopHidden and npc:passesEnemyFilter(p) then
			npc:addEnemy(p)
		end
	end

	npc.singleEnemy = #npc.enemies == 1
end

if goon and goon.filterEnemies then
	local origFilter = goon.filterEnemies

	function goon.filterEnemies(self, ...)
		origFilter(self, ...)
		COOP.log.guard("filterEnemies", addCoopEnemies, self)
	end
else
	COOP.log.error("goon class not found; enemies will ignore P2")
end

-- A goon in combat that hears an actor which isn't its enemy takes it for a fellow goon and compares hunches
-- (goon_combat.canProcessNoise: source:getBestHunch()). A downed co-op player is such an actor - its fall
-- sound, glass it shot - and players have no hunches: crash (2026-10-05, v0.4.0-pre6). "No hunch" is the
-- oldest possible one, so the goon learns nothing from it.
if not playerActor.getBestHunch then
	function playerActor.getBestHunch()
		return math.huge
	end
end

local function eachNPC(fn)
	local world = game.worldObject

	if not world then
		return
	end

	for _, npc in ipairs(world:getNPCs()) do
		if npc.enemiesMap then
			COOP.log.guard("npc", fn, npc)
		end
	end
end

function ai.onPlayerAdded(p)
	if p.coopHidden then
		return
	end

	eachNPC(function(npc)
		if npc:passesEnemyFilter(p) then
			npc:addEnemy(p)
			npc.singleEnemy = #npc.enemies == 1
		end
	end)
end

function ai.onPlayerRemoved(p)
	eachNPC(function(npc)
		npc:removeEvaluatedEnemy(p)
		npc.singleEnemy = #npc.enemies == 1
	end)
end

-- Debug: how many NPCs currently list p as an enemy.
function ai.countTargeting(p)
	local n = 0

	eachNPC(function(npc)
		if npc.enemiesMap[p:getID()] then
			n = n + 1
		end
	end)

	return n
end

-- A new player choosing a loadout mid-level (coop/net/sync_world.lua) is hidden: enemies can't see or hurt it,
-- teammates still see it. Set on the host, which runs the enemies and decides damage.
function ai.setHidden(p, on)
	p.coopHidden = on or nil

	if on then
		ai.onPlayerRemoved(p)
	else
		ai.onPlayerAdded(p)
	end
end

-- Escorts (follower_idle) lock onto game.playerActor, the host. Follow the closest living player instead.
-- The host runs the AI; joiners only show the host's NPC.
local STICK = 64 -- world units; don't swap for someone barely closer

local function closestPlayer(npc, current)
	local best, bestD, curD

	for _, p in ipairs(COOP.players.api.alive()) do
		if not p.coopHidden and not (p.getInvisible and p:getInvisible()) then
			local d = math.sqrt((p.x - npc.x) ^ 2 + (p.y - npc.y) ^ 2)

			if p == current then
				curD = d
			end

			if not bestD or d < bestD then
				best, bestD = p, d
			end
		end
	end

	-- ponytail: stay until someone is STICK units closer, so two players side by side don't swap the
	-- escort every frame. Drop the margin if it should be the strict nearest.
	if current and curD and best and best ~= current and curD <= bestD + STICK then
		return current
	end

	return best
end

local function retarget(state)
	local npc = state.actor
	local p = npc and closestPlayer(npc, state.target)

	if p then
		state:setTarget(p)
	end
end

local function hookFollow(id)
	local st = npcStates and npcStates.getData and npcStates:getData(id)

	if not st or not st.update then
		COOP.log.error(id .. " not found; escorts will follow only the host")

		return
	end

	local orig = st.update

	st.update = function(self, ...)
		if COOP.net.session.isHost() then
			COOP.log.guard("escort target", retarget, self)
		end

		return orig(self, ...)
	end
end

hookFollow("follower_idle")
hookFollow("follower_neutral")

local origTakeDamage = playerActor.takeDamage

function playerActor.takeDamage(self, ...)
	if self.coopHidden then
		return
	end

	return origTakeDamage(self, ...)
end
