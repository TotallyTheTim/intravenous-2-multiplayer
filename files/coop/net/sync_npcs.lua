-- NPC sync. The host's NPCs are the real ones; the client's are puppets.
--   Host: ~15 Hz "npcs" state (changed fields per NPC, full set every FULL_EVERY seconds against packet
--         loss) + reliable events "nfire" (shot, for visuals), "ndie" (death with attacker and spot) and "nrem"
--         (NPCs gone from the world: civilians that fled the map) + a reliable "nchk" digest every CHECK_EVERY
--         seconds (who is dead, each living NPC's pose, where every tagged dropped gun lies) that the client
--         checks its puppets against: fixes and logs a puppet standing/sitting wrong or alive when dead.
--   Client: no AI (goon.finishUpdate = state machine + detection is skipped), movement code idled, body
--         position/velocity/facing/animation/health applied from the host. Local deaths are blocked;
--         local bullet hits still play their effects, but health is overwritten by the host.
-- Actors are matched by ID: the join snapshot gives both sides the same IDs. Players are mapped
-- explicitly because each side's own player is its slot 1 ("h" = host player, "c" = client player).

local sn = {
	RATE = 1 / 15,
	FULL_EVERY = 2,
	CHECK_EVERY = 3,
	DEATH_TRIES = 4, -- then leave it: a puppet that can't die logs once per try, not forever
	SNAP_DIST = 96,
	LERP = 15, -- per second
	timer = 0,
	fullTimer = 0,
	checkTimer = 0,
	deathTries = {}, -- client: id -> digests that found this puppet alive while the host's NPC is dead
	last = {}, -- host: id -> last sent state
	present = {}, -- host: id -> true for every NPC in the world at the last send (removals become "nrem")
	targets = {}, -- client: id -> latest state
	made = {}, -- client: zombie id -> earliest time another puppet may be created (host reuses ids)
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

-- Actor <-> wire reference: players by network ID ("p<n>"), everything else by object ID.
local function ref(a)
	if not a then
		return nil
	end

	local n = P.api.isCoopPlayer(a) and P.api.netId(a)

	if n then
		return "p" .. n
	end

	return a.getID and a:getID() or nil
end

local function deref(r)
	local n = type(r) == "string" and r:match("^p(%d+)$")

	if n then
		return P.api.actorFor(tonumber(n))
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
		-- Per-section animation IDs (1 legs, 2 body) and whether the legs are drawn: sitting is body "sit idle"
		-- with the legs off. (avatar.animationName, sent before, is always nil.)
		a1 = npc.avatar and npc.avatar.curSectionAnim and npc.avatar.curSectionAnim[1],
		a2 = npc.avatar and npc.avatar.curSectionAnim and npc.avatar.curSectionAnim[2],
		lg = npc.avatar and npc.avatar.sectionStates and npc.avatar.sectionStates[1] or false,
		hp = npc.health,
		unc = npc.unconscious and true or false,
		al = npc.alertnessID,
		-- Its gun's rounds: a puppet's shots and reloads are its own, and the gun it drops keeps them (15 vs 0).
		mg = npc.weapon and npc.weapon.mag,
		-- So a joiner can create a zombie the map didn't have. Goons are already in the snapshot.
		cl = npc.class == "zombie" and "zombie" or nil,
	}
end

-- Host zombies spawn after the level snapshot. The joiner has no actor with that id, so the state stream
-- had nowhere to land. One puppet per id; the 15 Hz targets move it.
local function ensureZombie(s)
	if game.getObjectByID(s.id) then
		return
	end

	if not (actor.registeredByID and actor.registeredByID.zombie) then
		return
	end

	local now = love.timer.getTime()

	if sn.made[s.id] and now < sn.made[s.id] then
		return
	end

	-- Host ids come back after a corpse fades (zombie_3 eight times in one Nuketown session). A permanent
	-- "already made" flag left every later life invisible. Retry until this id is actually registered.
	sn.made[s.id] = now + 0.5

	local z
	local ok, err = pcall(function()
		z = actor.new("zombie")
		z._waveSpawned = true
		z:setStartPos(s.x, s.y)
		z:setupHealth(s.hp or 38, s.hp or 38)
		z:makeActive()
		z:onPlacedIntoMap()

		if z.setID then
			z:setID(s.id)
		end

		local st = z.getStateObject and z:getStateObject("zombie_combat")

		if st then
			z:setState(st)
		end
	end)

	if ok and game.getObjectByID(s.id) then
		sn.made[s.id] = nil
	else
		if z and z.remove and (not z.getID or z:getID() ~= s.id) then
			pcall(z.remove, z)
		end

		if not ok then
			COOP.log.info("zombie puppet " .. tostring(s.id) .. ": " .. tostring(err))
		end
	end
end

local function sendStates(full)
	local list = {}

	for _, npc in ipairs(game.worldObject:getNPCs()) do
		local id = npc.getID and npc:getID()

		if npc._zombPlayerCorpse then
			id = nil -- player body from a zombie respawn; each screen fades its own
		end

		if id and npc.dead then
			-- The full set also names the dead: a client that missed an "ndie" (loading, packet order) still
			-- puts that NPC down instead of keeping it standing.
			if full then
				list[#list + 1] = { id = id, dead = true, x = math.floor(npc.x + 0.5), y = math.floor(npc.y + 0.5),
					va = math.floor(npc.viewAngle or 0) }
			end
		elseif id then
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

	-- Civilians that flee leave the map: the host's world removes them, a joiner's puppets stood there for good
	-- (87 frozen pedestrians on joiners in Industrial Front, 2026-10-08).
	-- Only within one running world: IDs repeat across levels, and a reset or load empties the list for a moment.
	local w = game.worldObject

	if sn.presentWorld ~= w or w.isResetting or COOP.net.snapshot.loading then
		sn.presentWorld, sn.present = w, {}

		return
	end

	local present, gone = {}, {}

	for _, npc in ipairs(w:getNPCs()) do
		local id = npc.getID and npc:getID()

		if id and not npc._zombPlayerCorpse then
			present[id] = true
		end
	end

	for id in pairs(sn.present) do
		if not present[id] then
			gone[#gone + 1] = id
			sn.last[id] = nil
		end
	end

	sn.present = present

	if #gone > 0 then
		session.send({ t = "nrem", l = gone }, true)
	end
end

-- A dead puppet died where its own (frozen) state put it: a goon that sat at a desk when the level started
-- fell back onto its chair, up to 900 units from where the host's goon died, its gun with it (2026-10-08).
local function placeCorpse(npc, x, y, va)
	-- And its facing: a puppet's corpse lay the way its frozen puppet faced (30-170 degrees off the host's).
	if va and npc.viewAngle and math.abs((va - npc.viewAngle + 180) % 360 - 180) > 5 then
		COOP.log.guard("corpse facing", npc.setViewAngle, npc, va)
	end

	if x and y and ((npc.x - x) ^ 2 + (npc.y - y) ^ 2) > 16 then
		if npc.body and not npc.body:isDestroyed() then
			npc.body:setPosition(x, y)
		end

		COOP.log.guard("corpse spot", npc.setPos, npc, x, y)
	end
end

session.on("npcs", function(msg)
	if not puppets() then
		return
	end

	for _, s in ipairs(msg.l) do
		if s.dead then
			sn.targets[s.id] = nil

			local npc = game.getObjectByID(s.id)

			if npc and not npc.dead and npc.die then
				sn.applying = true
				npc.coopHostDeath = true
				npc.coopDeathX, npc.coopDeathY, npc.coopDeathVa = s.x, s.y, s.va
				COOP.log.guard("npc die (resync)", npc.die, npc, nil)
				sn.applying = false
			elseif npc and npc.dead then
				placeCorpse(npc, s.x, s.y, s.va) -- also follows a body the host's players carried away
			end
		else
			sn.targets[s.id] = s

			if s.cl == "zombie" then
				ensureZombie(s)
			end
		end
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

			-- Turning toward the target is the AI's job, which puppets skip: idle NPCs kept facing 30-170 degrees off
			-- the host's for minutes (2026-10-08 log). Turned here, the short way round.
			if npc.viewAngle and npc.setViewAngle then
				local d = (s.va - npc.viewAngle + 180) % 360 - 180

				if math.abs(d) > 0.5 then
					npc:setViewAngle(npc.viewAngle + d * k)
				end
			end

			-- Every frame: the puppet's own idle/walk code would otherwise put its animation back.
			local av = npc.avatar

			if av and av.curSectionAnim and not s.unc then
				-- Not ipairs: with no legs animation (nil a1) the body's sit/stand was never applied.
				for i = 1, 2 do
					local a = i == 1 and s.a1 or s.a2

					if a and av.curSectionAnim[i] ~= a then
						COOP.log.guard("npc anim", av.setAnimation, av, a, i)
					end
				end

				if s.lg ~= nil and av.sectionStates and (av.sectionStates[1] and true or false) ~= s.lg then
					COOP.log.guard("npc legs", av.setSectionState, av, 1, s.lg)
				end
			end

			npc.health = s.hp

			if s.mg and npc.weapon then
				npc.weapon.mag = s.mg
			end

			if s.unc ~= (npc.unconscious and true or false) then
				sn.applying = true
				COOP.log.guard("npc unconscious", npc.setUnconscious, npc, s.unc)
				sn.applying = false

				-- setUnconscious is only flags and physics; the downed pose comes from the knockout itself
				-- (choke, melee, kick), which runs on the host only. Without it the goon kept standing here.
				COOP.log.guard("npc knockout pose", function()
					if s.unc then
						npc:handleKnockoutAnimation()

						-- On the host every knockout drops the goon's gun (_choke); same here, same network tag.
						if npc.weapon then
							npc:dropWeapon()
						end
					end

					npc.avatar:setSectionState(playerAvatar.SECTIONS.LEGS, not s.unc)
				end)

				-- The body's Carry / Finish off: the host's knockout puts the goon in its choked state, which makes
				-- the body interactable (INTERACT). A puppet never ran that, so joiners got no option on a knocked-out
				-- goon (2026-10-07). Their choice still reaches the host as "int" (coop/net/sync_world.lua).
				COOP.log.guard("npc body interaction", npc.updateBodyInteractionState, npc, s.unc and true or false)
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

	-- The global alertness counters (combat state, action music) count each NPC under its alertnessID, and a
	-- state change takes the old state's own ID off them. A puppet's alertnessID comes from the host while its
	-- state stays local (no AI), so its death took "idle" off and left "combat" counted for good: the action
	-- music never stopped on joiners after the last enemy died. Count the puppet under its state's ID first.
	local origSetState = goon.setState

	function goon.setState(self, ...)
		local st = puppets() and self.state

		if st and st.getAlertnessStateID then
			local own = st:getAlertnessStateID()

			if own ~= self.alertnessID then
				self.prevAlertnessID, self.alertnessID = self.alertnessID, own
				COOP.log.guard("puppet alertness", self.relayAlertness, self)
				self.prevAlertnessID = own
			end
		end

		return origSetState(self, ...)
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

	-- A puppet only changes life state through the host: a lethal local hit used to run the world's death
	-- check (_die -> makeFallen) and leave the puppet lying there while the host's NPC was fine. Local
	-- damage and knockouts are ignored too; health and unconsciousness come in the host's state stream.
	-- goon.die only queues the death; _die runs later from the world's death check. So the host's death
	-- message marks the NPC (coopHostDeath) and _die lets exactly those through, with the setUnconscious of its
	-- makeFallen: blocked, every joiner corpse stayed "conscious" (not prone, living physics filter, other
	-- corpse animation, dead-fighter counters short; 19/19 goons, 2026-10-08 log).
	for _, name in ipairs({ "_die", "takeDamage", "setUnconscious" }) do
		local orig = goon[name]

		if orig then
			goon[name] = function(self, ...)
				if puppets() and not sn.applying and not (name ~= "takeDamage" and self.coopHostDeath) then
					if name == "_die" then
						self.IN_DEATH_QUEUE = nil -- else die() ignores this NPC for good
					end

					return
				end

				return orig(self, ...)
			end
		end
	end

	-- The death itself (queued by die) can still put the body on the puppet's own spot: back to the host's.
	local origRealDie = goon._die

	if origRealDie then
		goon._die = function(self, ...)
			local r = { origRealDie(self, ...) }

			if puppets() and self.dead and self.coopDeathX then
				placeCorpse(self, self.coopDeathX, self.coopDeathY, self.coopDeathVa)
			end

			return unpack(r)
		end
	end

	-- Hearing is the host's: a puppet has no running AI, and its sound reactions could loop (onHearDoorbash and
	-- onHearSound calling each other until a stack overflow crashed a joiner, 2026-10-07, iv2_map8_1). The host's
	-- NPC hears it and its reaction arrives in the state stream.
	for _, name in ipairs({ "onHearSound", "onHearDoorbash" }) do
		local orig = goon[name]

		if orig then
			goon[name] = function(self, ...)
				if puppets() then
					return
				end

				return orig(self, ...)
			end
		end
	end

	local origDie = goon.die

	function goon.die(self, attacker, ...)
		if puppets() and not sn.applying then
			return
		end

		if session.isHost() and session.ready() then
			session.send({ t = "ndie", id = self:getID(), att = ref(attacker), x = self.x, y = self.y, va = self.viewAngle,
				mg = self.weapon and self.weapon.mag }, true)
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

session.on("nrem", function(msg)
	if not puppets() or game.worldObject.isResetting or COOP.net.snapshot.loading then
		return
	end

	for _, id in ipairs(msg.l or {}) do
		local npc = game.getObjectByID(id)

		sn.targets[id] = nil
		sn.made[id] = nil

		if npc and npc.remove and not P.api.isCoopPlayer(npc) then
			COOP.log.guard("npc remove", npc.remove, npc)
		end
	end
end)

session.on("ndie", function(msg)
	local npc = puppets() and game.getObjectByID(msg.id)

	if npc and not npc.dead then
		sn.targets[msg.id] = nil
		sn.applying = true
		npc.coopHostDeath = true
		npc.coopDeathX, npc.coopDeathY, npc.coopDeathVa = msg.x, msg.y, msg.va
		if msg.mg and npc.weapon then
			npc.weapon.mag = msg.mg -- the gun it drops now
		end

		placeCorpse(npc, msg.x, msg.y, msg.va) -- before the death: the gun it drops lands here too
		COOP.log.guard("npc die", npc.die, npc, deref(msg.att))
		sn.applying = false
	end
end)

-- Host: the digest. Small (no positions) and reliable: the 15 Hz stream is unreliable, and a puppet that
-- lost the one packet that mattered (death, stand up) kept the wrong pose until that NPC changed again.
local function sendCheck()
	local dead, alive = {}, {}

	for _, npc in ipairs(game.worldObject:getNPCs()) do
		local id = npc.getID and npc:getID()

		if id and npc.dead then
			dead[#dead + 1] = id
		elseif id then
			local s = stateOf(npc)

			alive[#alive + 1] = { id = id, a1 = s.a1, a2 = s.a2, lg = s.lg, unc = s.unc }
		end
	end

	-- Every tagged dropped gun's spot: a goon's gun drops on each machine where that machine's goon fell.
	local guns = {}

	for _, o in ipairs(game.worldObject.objects or {}) do
		if o.class == "dropped_weapon" and o.coopWid and o._isValid ~= false then
			guns[#guns + 1] = { w = o.coopWid, x = math.floor(o.x + 0.5), y = math.floor(o.y + 0.5) }
		end
	end

	session.send({ t = "nchk", d = dead, l = alive, g = guns }, true)
end

local function poseText(a1, a2, lg)
	return string.format("%s/%s legs=%s", tostring(a1), tostring(a2), tostring(lg))
end

-- Sitting: body on the sit idle, or the legs not drawn. Only this is compared: walk/turn animation IDs of a
-- moving NPC always differ a little between the digest and the puppet (latency).
local function sits(npc, a2, lg)
	return (a2 ~= nil and a2 == npc.sitIdleAnimation) or lg == false
end

-- Client: the alertness counters (combat state, action music) recounted from the puppets themselves. Any drift
-- (a counter left up by a path goon.setState doesn't cover) is fixed and logged.
function sn.checkAlertness()
	local count, lists = {}, {}
	local counted = {}

	-- Players count too (their states have an alertness ID, "idle").
	for _, list in ipairs({ game.worldObject:getNPCs(), P.api.all() }) do
		for _, a in ipairs(list) do
			counted[#counted + 1] = a
		end
	end

	for _, npc in ipairs(counted) do
		local id = npc.alertnessID

		if id ~= nil then
			count[id] = (count[id] or 0) + 1
			lists[id] = lists[id] or {}
			lists[id][#lists[id] + 1] = npc
		end
	end

	local na, fixed = npcAlertnessStates, nil

	-- Levels without enemies (the prologue) never set the counters up: nothing to recount.
	if type(na.npcStateCounter) ~= "table" or type(na.npcsByStateID) ~= "table" then
		return
	end

	for _, id in ipairs(na.STATE_LIST) do
		if (na.npcStateCounter[id] or 0) ~= (count[id] or 0) then
			fixed = (fixed and fixed .. ", " or "") .. string.format("%s: %d -> %d", tostring(id), na.npcStateCounter[id] or 0, count[id] or 0)
			na.npcStateCounter[id] = count[id] or 0

			local list = na.npcsByStateID[id]

			for i = #list, 1, -1 do
				list[i] = nil
			end

			for i, npc in ipairs(lists[id] or {}) do
				list[i] = npc
			end
		end
	end

	if fixed then
		COOP.log.info("npc resync: alertness counters " .. fixed)
		na:updateHighestState()
		na:addStateNotifier(na:getHighestState())
	end
end

-- Client: compare every puppet with the digest. The 15 Hz targets then hold the host's pose again (applyTargets
-- enforces it every frame); a puppet that stays wrong although its target is right shows up in the log again.
session.on("nchk", function(msg)
	if not puppets() then
		return
	end

	for _, id in ipairs(msg.d or {}) do
		local npc = game.getObjectByID(id)

		if npc and not npc.dead and (sn.deathTries[id] or 0) < sn.DEATH_TRIES then
			local tries = (sn.deathTries[id] or 0) + 1

			sn.deathTries[id] = tries
			sn.targets[id] = nil
			sn.fixes = (sn.fixes or 0) + 1
			COOP.log.info(string.format("npc resync: %s is dead on the host (try %d)", tostring(id), tries))
			sn.applying = true
			npc.coopHostDeath = true

			if tries == 1 then
				COOP.log.guard("npc die (check)", npc.die, npc, nil)
			else
				-- die() only queues; a puppet already marked queued (or skipped by the world's death check) never
				-- got there. Straight to the death itself.
				npc.IN_DEATH_QUEUE = nil
				COOP.log.guard("npc _die (check)", npc._die, npc, {})
			end

			sn.applying = false
		end
	end

	sn.checkAlertness()

	local tagged = {}

	for _, o in ipairs(msg.g and game.worldObject.objects or {}) do
		if o.coopWid and o._isValid ~= false then
			tagged[o.coopWid] = o
		end
	end

	for _, gun in ipairs(msg.g or {}) do
		local o = tagged[gun.w]

		if o and o.x and ((o.x - gun.x) ^ 2 + (o.y - gun.y) ^ 2) > 16 then
			if o.body and not o.body:isDestroyed() then
				o.body:setPosition(gun.x, gun.y)
			end

			if o.setPos then
				COOP.log.guard("gun spot", o.setPos, o, gun.x, gun.y)
			else
				o.x, o.y = gun.x, gun.y
			end
		end
	end

	for _, h in ipairs(msg.l or {}) do
		local npc = game.getObjectByID(h.id)
		local av = npc and npc.avatar

		if npc and not npc.dead and av and av.curSectionAnim then
			local t = sn.targets[h.id]
			local a1, a2 = av.curSectionAnim[1], av.curSectionAnim[2]
			local lg = av.sectionStates and av.sectionStates[1] and true or false

			local wrong = not h.unc and sits(npc, a2, lg) ~= sits(npc, h.a2, h.lg)

			if wrong then
				sn.fixes = (sn.fixes or 0) + 1
				COOP.log.info(string.format("npc resync: %s %s, host %s (%s vs %s)%s", tostring(h.id),
					sits(npc, a2, lg) and "sits" or "stands", sits(npc, h.a2, h.lg) and "sits" or "stands",
					poseText(a1, a2, lg), poseText(h.a1, h.a2, h.lg), t and "" or ", no host state"))
			end

			if not t then
				-- Never heard of it (lost, or cleared): hold it where it is in the host's pose until the stream
				-- catches up.
				t = { x = npc.x, y = npc.y, vx = 0, vy = 0, va = npc.viewAngle or 0, hp = npc.health,
					unc = h.unc, al = npc.alertnessID }
				sn.targets[h.id] = t
			end

			-- Only a wrong or missing target takes the digest's pose: otherwise the 15 Hz stream is newer.
			if wrong or not t.a2 then
				t.a1, t.a2, t.lg, t.unc = h.a1, h.a2, h.lg, h.unc
			end
		end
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
		sn.targets, sn.last, sn.deathTries, sn.present, sn.made = {}, {}, {}, {}, {}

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

	sn.checkTimer = sn.checkTimer - dt

	if sn.checkTimer <= 0 then
		sn.checkTimer = sn.CHECK_EVERY
		sendCheck()
	end
end

-- F8 overlay: each goon on screen labelled sit/stand with its animations; on a joiner also what the host
-- says, red where they differ.
local function sitText(npc, a2, lg)
	return (a2 and a2 == npc.sitIdleAnimation or lg == false) and "sit" or "stand"
end

function sn.drawDebug(g)
	if not game.worldObject then
		return
	end

	for _, npc in ipairs(game.worldObject:getNPCs()) do
		local av = npc.avatar
		local x, y = (npc.x - camera.x) * camera.scaleX, (npc.y - camera.y) * camera.scaleY - 40

		if not npc.dead and av and av.curSectionAnim and x > 0 and y > 0 and x < love.graphics.getWidth() and y < love.graphics.getHeight() then
			local a1, a2, lg = av.curSectionAnim[1], av.curSectionAnim[2], av.sectionStates and av.sectionStates[1] or false
			local text = string.format("%s %s/%s", sitText(npc, a2, lg), tostring(a1), tostring(a2))
			local host = puppets() and sn.targets[npc:getID()]
			local differs = false

			if host then
				text = text .. string.format(" | host %s %s/%s", sitText(npc, host.a2, host.lg), tostring(host.a1), tostring(host.a2))
				differs = host.a1 ~= a1 or host.a2 ~= a2 or host.lg ~= lg
			end

			g.setColorRaw(0, 0, 0, 0.6)
			g.rectangle("fill", x - 4, y - 2, g.getFont():getWidth(text) + 8, 18)
			g.setColorRaw(differs and 1 or 0.7, differs and 0.4 or 1, differs and 0.4 or 0.7, 1)
			g.print(text, x, y)
		end
	end
end
