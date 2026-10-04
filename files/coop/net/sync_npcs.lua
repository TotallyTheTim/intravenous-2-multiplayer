-- NPC sync. The host's NPCs are the real ones; the client's are puppets.
--   Host: ~15 Hz "npcs" state (changed fields per NPC, full set every FULL_EVERY seconds against packet
--         loss) + reliable events "nfire" (shot, for visuals) and "ndie" (death with attacker).
--   Client: no AI (goon.finishUpdate = state machine + detection is skipped), movement code idled, body
--         position/velocity/facing/animation/health applied from the host. Local deaths are blocked;
--         local bullet hits still play their effects, but health is overwritten by the host.
-- Actors are matched by ID: the join snapshot gives both sides the same IDs. Players are mapped
-- explicitly because each side's own player is its slot 1 ("h" = host player, "c" = client player).

local sn = {
	RATE = 1 / 15,
	FULL_EVERY = 2,
	SNAP_DIST = 96,
	LERP = 15, -- per second
	timer = 0,
	fullTimer = 0,
	last = {}, -- host: id -> last sent state
	targets = {}, -- client: id -> latest state
	applying = false,
}
COOP.net.npcs = sn

local session = COOP.net.session
local P = COOP.players
local goon = actor.registeredByID and actor.registeredByID.goon

local function puppets()
	return session.isClient() and session.ready() and game.worldObject ~= nil
end

sn.puppets = puppets

-- Actor <-> wire reference.
local function ref(a)
	if not a then
		return nil
	end

	local hostSide = session.isHost()

	if a == P[1] then
		return hostSide and "h" or "c"
	elseif a == P[2] then
		return hostSide and "c" or "h"
	end

	return a.getID and a:getID() or nil
end

local function deref(r)
	if r == "h" then
		return session.isHost() and P[1] or P[2]
	elseif r == "c" then
		return session.isHost() and P[2] or P[1]
	end

	return r and game.getObjectByID(r) or nil
end

local function stateOf(npc)
	local vx, vy = 0, 0

	if npc.body and not npc.body:isDestroyed() then
		vx, vy = npc.body:getLinearVelocity()
	end

	return {
		x = math.floor(npc.x + 0.5),
		y = math.floor(npc.y + 0.5),
		vx = math.floor(vx),
		vy = math.floor(vy),
		va = math.floor(npc.viewAngle or 0),
		an = npc.avatar and npc.avatar.animationName,
		hp = npc.health,
		unc = npc.unconscious and true or false,
		al = npc.alertnessID,
	}
end

local function sendStates(full)
	local list = {}

	for _, npc in ipairs(game.worldObject:getNPCs()) do
		local id = npc.getID and npc:getID()

		if id and not npc.dead then
			local s = stateOf(npc)
			local prev = sn.last[id]
			local changed = full or not prev

			if not changed then
				for k, v in pairs(s) do
					if prev[k] ~= v then
						changed = true

						break
					end
				end
			end

			if changed then
				s.id = id
				list[#list + 1] = s
				sn.last[id] = s
			end
		end
	end

	if #list > 0 then
		session.send({ t = "npcs", l = list }, false)
	end
end

session.on("npcs", function(msg)
	if not puppets() then
		return
	end

	for _, s in ipairs(msg.l) do
		sn.targets[s.id] = s
	end
end)

local function applyTargets(dt)
	local k = math.min(1, dt * sn.LERP)

	for id, s in pairs(sn.targets) do
		local npc = game.getObjectByID(id)

		if npc and not npc.dead and npc.body and not npc.body:isDestroyed() then
			local dx, dy = s.x - npc.x, s.y - npc.y

			if dx * dx + dy * dy > sn.SNAP_DIST * sn.SNAP_DIST then
				npc.body:setPosition(s.x, s.y)
			else
				npc.body:setPosition(npc.x + dx * k, npc.y + dy * k)
			end

			npc.body:setLinearVelocity(s.vx, s.vy)
			npc:setTargetViewAngle(s.va)

			if s.an and npc.avatar and npc.avatar.animationName ~= s.an then
				COOP.log.guard("npc anim", npc.setAnimation, npc, s.an)
			end

			npc.health = s.hp

			if s.unc ~= (npc.unconscious and true or false) then
				COOP.log.guard("npc unconscious", npc.setUnconscious, npc, s.unc)
			end

			-- Alertness feeds the global counters behind combat state and music (npcAlertnessStates).
			if s.al ~= npc.alertnessID then
				npc.prevAlertnessID = npc.alertnessID
				npc.alertnessID = s.al
				COOP.log.guard("npc alertness", npc.relayAlertness, npc)
				npc.prevAlertnessID = s.al
			end
		end
	end
end

if goon then
	local origFinish = goon.finishUpdate

	function goon.finishUpdate(self, ...)
		if puppets() then
			return
		end

		return origFinish(self, ...)
	end

	local origUpdate = goon.update

	function goon.update(self, dt, ...)
		if puppets() then
			-- Keep the movement code idle; position comes from the host.
			self.path = nil
			self.moveDuration = nil
			self.avoidingObjects = true
		end

		return origUpdate(self, dt, ...)
	end

	local origDie = goon.die

	function goon.die(self, attacker, ...)
		if puppets() and not sn.applying then
			return
		end

		if session.isHost() and session.ready() then
			session.send({ t = "ndie", id = self:getID(), att = ref(attacker) }, true)
		end

		return origDie(self, attacker, ...)
	end

	local origFire = goon.fireWeapon

	function goon.fireWeapon(self, target, ...)
		if session.isHost() and session.ready() then
			session.send({ t = "nfire", id = self:getID(), va = self.viewAngle, tgt = ref(target) }, true)
		end

		return origFire(self, target, ...)
	end
else
	COOP.log.error("goon class not found; NPC sync off")
end

-- NPC speech (barks, swears, alerts): the host's lines, not the puppets' own.
local origTalk = actor.attemptTalk

function actor.attemptTalk(self, textID, force, ...)
	if self.PLAYER then
		return origTalk(self, textID, force, ...)
	end

	if puppets() and not sn.applying then
		return false
	end

	local said = origTalk(self, textID, force, ...)

	if said and session.isHost() and session.ready() and self.getID then
		session.send({ t = "ntalk", id = self:getID(), txt = textID }, true)
	end

	return said
end

session.on("ntalk", function(msg)
	local npc = puppets() and game.getObjectByID(msg.id)

	if npc and not npc.dead then
		sn.applying = true
		COOP.log.guard("npc talk", origTalk, npc, msg.txt, true)
		sn.applying = false
	end
end)

session.on("ndie", function(msg)
	local npc = puppets() and game.getObjectByID(msg.id)

	if npc and not npc.dead then
		sn.targets[msg.id] = nil
		sn.applying = true
		COOP.log.guard("npc die", npc.die, npc, deref(msg.att))
		sn.applying = false
	end
end)

session.on("nfire", function(msg)
	local npc = puppets() and game.getObjectByID(msg.id)

	if npc and not npc.dead and npc.weapon then
		npc.viewAngle = msg.va
		npc.viewAngleRad = math.rad(msg.va)
		COOP.log.guard("npc fire", goon.fireWeapon, npc, deref(msg.tgt))
		sn.fires = (sn.fires or 0) + 1
	end
end)

function sn.tick(dt)
	if not session.ready() or not game.worldObject then
		sn.targets, sn.last = {}, {}

		return
	end

	if session.isClient() then
		applyTargets(dt)

		return
	end

	sn.timer = sn.timer - dt
	sn.fullTimer = sn.fullTimer - dt

	if sn.timer <= 0 then
		sn.timer = sn.RATE

		local full = sn.fullTimer <= 0

		if full then
			sn.fullTimer = sn.FULL_EVERY
		end

		sendStates(full)
	end
end
