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
	--@iv2 start

	npc.singleEnemy = #npc.enemies == 1
	--@iv2 end
	--@iv3 start
	-- IV3: no singleEnemy field; goon:getEnemies() derives it from the enemies set.
	--@iv3 end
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
		--@iv2 start
		if npc.enemiesMap then
		--@iv2 end
		--@iv3 start
		if npc.enemies and npc.enemies.has then -- IV3: enemies is an indexedSet (IV2: enemiesMap)
		--@iv3 end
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
			--@iv2 start
			npc.singleEnemy = #npc.enemies == 1
			--@iv2 end
		end
	end)
end

function ai.onPlayerRemoved(p)
	eachNPC(function(npc)
		npc:removeEvaluatedEnemy(p)
		--@iv2 start
		npc.singleEnemy = #npc.enemies == 1
		--@iv2 end
	end)
end

-- Debug: how many NPCs currently list p as an enemy.
function ai.countTargeting(p)
	local n = 0

	eachNPC(function(npc)
		--@iv2 start
		if npc.enemiesMap[p:getID()] then
		--@iv2 end
		--@iv3 start
		if npc.enemies:has(p) then
		--@iv3 end
			n = n + 1
		end
	end)

	return n
end

-- A new player choosing a loadout mid-level (coop/net/sync_world.lua) is hidden: enemies can't see or hurt it,
-- teammates still see it. Set on every machine: each runs the enemies it owns.
function ai.setHidden(p, on)
	p.coopHidden = on or nil

	if on then
		ai.onPlayerRemoved(p)
	else
		ai.onPlayerAdded(p)
	end
end

-- Escorts (follower_idle) lock onto game.playerActor, this screen's player. Follow the closest living player
-- instead. Only the escort's owner runs its AI (coop/net/own.lua); everyone else shows it.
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
		if self.actor and COOP.net.own.isMine(self.actor) then
			COOP.log.guard("escort target", retarget, self)
		end

		return orig(self, ...)
	end
end

hookFollow("follower_idle")
hookFollow("follower_neutral")

-- An alerted leader orders its follower around through the follower's alert_following state. On a machine that
-- doesn't own the follower (or right after a hand-off reloaded it) the follower can be in another state without
-- getWatchBack, and the game crashed in alert.lua (seen 2026-10-29, follower handed off 2.5 s before).
do
	local st = npcStates and npcStates.getData and npcStates:getData("goon_alert")
	local orig = st and rawget(st, "advanceFollowerInstructions")

	if orig then
		st.advanceFollowerInstructions = function(self, follower, ...)
			local fs = follower and follower.getState and follower:getState()

			if not (fs and fs.getWatchBack and fs.getWatchDistance) then
				return
			end

			return orig(self, follower, ...)
		end
	else
		COOP.log.error("goon_alert.advanceFollowerInstructions not found; follower crash guard off")
	end
end

local origTakeDamage = playerActor.takeDamage

function playerActor.takeDamage(self, ...)
	if self.coopHidden then
		return
	end

	return origTakeDamage(self, ...)
end

-- Split detection (prototype; host toggle later). Vanilla guards in combat skip detection: whoever they see, they
-- shoot. With two players, one caught player put the area in combat and the other was shot on sight without ever
-- being noticed. Here a player is "caught" once a guard has really spotted them (its own idle/alert detection,
-- startle, the player hurting a guard); from then on every guard treats them as vanilla does. A guard in combat that
-- sees a player who isn't caught builds detection first (faster than a calm guard) and only then reacts, which
-- catches that player too. Everyone is forgotten once no guard is alerted or fighting any more.
-- Per guard: only its owner's world runs its AI (coop/net/own.lua). Who is caught is shared: a catch anywhere is
-- sent to everyone ("caught"); each machine forgets everyone once no guard it shows is alerted or fighting (the
-- owners' streams carry every guard's alertness).
--   caught (reliable, relayed): { p = network ID }
ai.SPLIT_DETECTION = true
ai.SPLIT_RATE = 1.25 -- detection per second up close (full in 0.8 s); falls off with distance
ai.SPLIT_RANGE = 900 -- world units where the rate bottoms out at SPLIT_MIN_RATE
ai.SPLIT_MIN_RATE = 0.35
ai.SPLIT_INSTANT = 90 -- this close it's instant, as the game's own insta-detect range
ai.caught = {} -- player actor -> true

local STATES = npcAlertnessStates.STATES

function ai.isCaught(p)
	return ai.caught[p] or false
end

local function catch(p, by, how, remote)
	if not ai.caught[p] then
		ai.caught[p] = true

		if not remote and COOP.net.session.ready() and COOP.players.api.netId(p) then
			COOP.net.session.send({ t = "caught", p = COOP.players.api.netId(p) }, true)
		end

		local st = by and by.state

		COOP.log.info(string.format("split detection: P%s caught (by %s, %s, state %s, alertness %s)", tostring(p.coopSlot),
			tostring(by and by:getID()), how, tostring(st and st.id), tostring(by and by.alertnessID)))

		-- A guard in combat should only catch through detection or damage: anything else is a path still to cover.
		if how == "sighted" and by and by.alertnessID == STATES.COMBAT and (ai.SPLIT_DETECTION or ai.TRACE_CATCH) and not remote then
			COOP.log.info("split detection: combat catch outside detection: " .. (COOP.native.G.debug.traceback("", 2):gsub("\n%s*", " | ")))
		end
	end
end

-- Registered by coop/net/sync_npcs.lua: this module loads before the session exists.
function ai.onCaught(msg)
	local p = COOP.players.api.actorFor(msg.p)

	if p then
		catch(p, nil, "teammate's guard (P" .. tostring(msg.n) .. ")", true)
	end
end

function ai.forgetAll(why)
	if next(ai.caught) then
		ai.caught = {}
		COOP.log.info("split detection: everyone forgotten (" .. why .. ")")
	end
end

-- Detection per second for a guard in combat looking at a player who isn't caught.
function ai.splitRate(dist)
	local f = math.max(0, math.min(1, dist / ai.SPLIT_RANGE))

	return ai.SPLIT_RATE + (ai.SPLIT_MIN_RATE - ai.SPLIT_RATE) * f
end

assert(ai.splitRate(0) == ai.SPLIT_RATE and ai.splitRate(ai.SPLIT_RANGE * 2) == ai.SPLIT_MIN_RATE)

local function splitActive(npc)
	return ai.SPLIT_DETECTION and #COOP.players.api.all() > 1 and COOP.net.own.isMine(npc)
end

-- The game's own alertness counters (combat music etc.): updated by relayAlertness on every state change.
local function anyoneAlerted()
	local count = npcAlertnessStates:getStateMap()

	return (count[STATES.COMBAT] or 0) > 0 or (count[STATES.ALERT] or 0) > 0
end

if goon then
	-- Whatever path makes a guard see a player (detection success, startle, subduing noticed) ends here.
	local origSetEnemyInSight = goon.setEnemyInSight

	function goon.setEnemyInSight(self, on, target, ...)
		if on and target and COOP.players.api.isCoopPlayer(target) then
			catch(target, self, "sighted")
		end

		return origSetEnemyInSight(self, on, target, ...)
	end

	-- Combat's other way to spot someone: its "best enemy" (last seen, else last heard actor) is checked for sight
	-- every frame and reacted to at once. Hearing an uncaught player (footsteps, a shot) made them the best enemy and
	-- skipped detection. In combat an uncaught player isn't handed out: the other remembered actor if that one is
	-- fair game, else none (the guard still goes to where the noise was).
	local origBestEnemy = goon.getBestEnemy

	local function fair(e)
		return e and (not COOP.players.api.isCoopPlayer(e) or ai.caught[e]) and e or nil
	end

	function goon.getBestEnemy(self, ...)
		local e = origBestEnemy(self, ...)

		if e and splitActive(self) and self.alertnessID == STATES.COMBAT and not fair(e) then
			return fair(self.lastVisionEnemy) or fair(self.lastHearActor)
		end

		return e
	end

	-- Hurting a guard gives the player away.
	local origTakeDamage = goon.takeDamage

	function goon.takeDamage(self, dmg, kind, attacker, ...)
		local p = attacker and (COOP.players.api.isCoopPlayer(attacker) and attacker
			or type(attacker) == "table" and COOP.players.api.isCoopPlayer(attacker.owner) and attacker.owner)

		if p then
			catch(p, self, "hurt") -- only reached where the hit is applied: the guard's owner (coop/net/hits.lua)
		end

		return origTakeDamage(self, dmg, kind, attacker, ...)
	end

	-- The last guard calming down: everyone is forgotten (the next fight starts fresh).
	function goon.relayAlertness(self, ...)
		local r = actor.relayAlertness(self, ...)

		if next(ai.caught) and self.alertnessID ~= STATES.COMBAT and self.alertnessID ~= STATES.ALERT
			and not anyoneAlerted() then
			ai.forgetAll("all guards calm")
		end

		return r
	end
end

-- Each vision check, combat picks the closest enemy in view and reacts to it (checkVisionEnemies: goon_combat
-- inherits goon_idle's, other states base_state's). In combat a player who isn't caught doesn't count as seen:
-- they build detection instead (instant this close) and only once caught compete for "closest", so a hidden
-- player standing nearer never shields a caught one. Outside combat the game's own version runs unchanged.
local function hookVision(id)
	local st = npcStates and npcStates.getData and npcStates:getData(id)
	local orig = st and rawget(st, "checkVisionEnemies")

	if not orig then
		COOP.log.error(id .. ".checkVisionEnemies not found; split detection misses those states")

		return
	end

	st.checkVisionEnemies = function(self, ...)
		local npc = self.actor

		if not (npc and splitActive(npc) and npc.alertnessID == STATES.COMBAT) then
			return orig(self, ...)
		end

		--@iv2 start
		if id == "goon_idle" and not npc:advanceSightCheckDelay() then
		--@iv2 end
		--@iv3 start
		-- IV3: every state's vision check waits for the sight-check delay (IV2: only goon_idle).
		if not npc:advanceSightCheckDelay() then
		--@iv3 end
			return false
		end

		local x, y = npc:getPos()

		-- distance at which e is seen, math.huge when not: the state's own measure (light, range, walls)
		local function seenAt(e)
			if self._checkVisionEnemy then
				return self:_checkVisionEnemy(e)
			end

			if not e:isDead() and self:_checkVision(e) then
				local ex, ey = e:getPos()

				return math.sqrt((ex - x) ^ 2 + (ey - y) ^ 2)
			end

			return math.huge
		end

		local best, bestD = nil, math.huge
		local heard = npc.lastHearActor

		for _, e in ipairs(npc:getEnemies()) do
			local d = seenAt(e)

			-- Vanilla's other look: the actor it heard, checked in plain line of sight every frame (combat's
			-- insta-sight). Kept for an uncaught player, but as detection, not instant.
			if d == math.huge and e == heard and COOP.players.api.isCoopPlayer(e) and not ai.caught[e]
				and not e:isDead() and self:_checkVision(e) then
				local ex, ey = e:getPos()

				d = math.sqrt((ex - x) ^ 2 + (ey - y) ^ 2)
			end

			if d < math.huge and COOP.players.api.isCoopPlayer(e) and not ai.caught[e] then
				if d <= ai.SPLIT_INSTANT or npc:increaseDetection(e, ai.splitRate(d) * npc:getSightDelta()) >= 1 then
					catch(e, npc, "detected")
				else
					d = math.huge -- seen, not recognised yet
				end
			end

			if d < bestD then
				best, bestD = e, d
			end
		end

		if best then
			npc:setVisionEnemy(best)
			npc:onRaycastHitTarget(best)
		--@iv2 start
		end

		return true
		--@iv2 end
		--@iv3 start

			-- IV3 callers bail when the vision check changed the state (alert.lua, alert_following.lua,
			-- alert_perimeter_defense.lua), so return what IV3's own check returns.
			return self ~= npc:getState()
		end
		--@iv3 end
	end
end

hookVision("base_state")
--@iv2 start
hookVision("goon_idle")
--@iv2 end
--@iv3 start
-- IV3: goon_idle has no own checkVisionEnemies any more (one version in base_state, actors/states/state.lua).
--@iv3 end

events:addFunctionReceiver(ai, function()
	ai.forgetAll("new map")
end, game.EVENTS.MAP_LOADED)

events:addFunctionReceiver(ai, function()
	ai.forgetAll("reset")
end, game.EVENTS.RESET_STARTED)

-- F8 overlay label for an NPC (its owner's side; everyone else gets it in the NPC state stream): its AI state and who it's
-- after, e.g. "combat cover: fighting Tim, noticing Bob 50%". Detection rounds to 25% steps so the label
-- doesn't change (and get re-sent) every frame.
local function who(a)
	if not a or not COOP.players.api.isCoopPlayer(a) then
		return a and a.getID and a:getID() or nil
	end

	local n = COOP.players.api.netId(a)

	return n and COOP.net.session.role and COOP.net.session.playerName(n) or ("P" .. tostring(a.coopSlot or "?"))
end

function ai.describe(npc)
	local st = npc.state
	local name = st and st.id and st.id:gsub("^goon_", ""):gsub("_", " ") or "?"
	local parts = {}
	local al = npc.alertnessID

	if al == STATES.COMBAT then
		local target = npc:getBestEnemy() -- what it's really after (an uncaught player isn't, see getBestEnemy)

		if target then
			parts[#parts + 1] = (npc.enemyInSight and "fighting " or "looking for ") .. tostring(who(target))
		end
	elseif al == STATES.ALERT then
		local heard = npc.lastHearActor

		parts[#parts + 1] = heard and COOP.players.api.isCoopPlayer(heard) and ("investigating noise from " .. who(heard))
			or "searching"
	elseif al == STATES.SUSPICION then
		parts[#parts + 1] = "suspicious"
	end

	if npc.getDetection then
		for _, p in ipairs(COOP.players.api.all()) do
			local d = math.floor(npc:getDetection(p) * 4) * 25

			if d > 0 and not (al == STATES.COMBAT and ai.caught[p]) then
				parts[#parts + 1] = string.format("noticing %s %d%%", who(p), d)
			end
		end
	end

	return #parts > 0 and (name .. ": " .. table.concat(parts, ", ")) or name
end
