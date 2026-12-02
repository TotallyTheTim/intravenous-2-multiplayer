-- NPC sync. Every NPC is simulated by its owner (coop/net/own.lua: the player most involved with it); on every other
-- machine, the host's included, it is a puppet showing the owner's state.
--   Owner: ~15 Hz "npcs" state for the NPCs it simulates (changed fields per NPC, full set every FULL_EVERY seconds
--          against packet loss, corpses included) + reliable events "nfire" (shot, for visuals), "ndie" (death with
--          attacker and spot), "ntalk" (barks) and "nrem" (NPCs gone from the world: civilians that fled the map) +
--          a reliable "nchk" digest every CHECK_EVERY seconds (its dead, each living NPC's pose, where its NPCs'
--          dropped guns lie) that viewers check their puppets against.
--   Puppet: no AI (goon.finishUpdate = state machine + detection is skipped), movement code idled, no hearing, no
--          local deaths or knockouts; body position/velocity/facing/animation/health/alertness from the owner.
--          Hits on it go to its owner (coop/net/hits.lua).
--   Hand-off: the old owner sends the game's own save of the NPC ("hand"); the new owner reloads its puppet from it
--          (actor.reset: the game's in-place reload) keeping the puppet's fresher position and health.
-- Every state and event carries the sender's gen (g); own.accept takes only the active streamer's.

local sn = {
	RATE = 1 / 15,
	FULL_EVERY = 2,
	FAR = 1200, -- units (~30 m) from every player: an idle NPC there is sent every FAR_EVERY ticks (15 Hz -> ~4 Hz)
	FAR_EVERY = 4,
	CHECK_EVERY = 3,
	DEATH_TRIES = 4, -- then leave it: a puppet that can't die logs once per try, not forever
	SNAP_DIST = 96,
	LERP = 20, -- per second
	-- A puppet aims where its owner's NPC is now, not where the packet says it was: position + velocity * (packet age +
	-- half the round trip), at most LEAD_MAX seconds ahead. Without it moving goons trailed 16-20 units for seconds.
	LEAD_MAX = 0.25,
	NO_GUN_FOR = 0.5,
	CORPSE_SLACK = 24, -- units a corpse may lie off its owner's spot before the stream moves it
	timer = 0,
	fullTimer = 0,
	checkTimer = 0,
	deathTries = {}, -- id -> digests that found this puppet alive while its owner's NPC is dead
	last = {}, -- id -> last state sent (owner)
	present = {}, -- id -> true for every NPC in the world at the last send (removals become "nrem")
	targets = {}, -- id -> latest state from its owner (puppets)
	made = {}, -- zombie id -> earliest time another puppet may be created (ids are reused)
	applying = false,
}
COOP.net.npcs = sn

local session = COOP.net.session
local own = COOP.net.own

-- Animation IDs are counters handed out in load order (tdas.count): a machine with other mods or a DLC numbers them
-- differently, so a puppet played whatever had the owner's number (Tim's DLC playtest 2026-11-22: a joiner saw
-- goons reloading over and over, the same animation 143 IDs apart). They travel by name; a number still works
-- (an older build, an unnamed animation).
local tdas = COOP.native.G.tdas

local function animOut(id)
	return id and tdas and tdas.nameByCount[id] or id
end

local function animIn(v)
	if type(v) == "string" then
		return tdas and tdas.countByName[v] or nil
	end

	return v
end

sn.animOut, sn.animIn = animOut, animIn
local P = COOP.players
local goon = actor.registeredByID and actor.registeredByID.goon

local function online()
	return session.ready() and game.worldObject ~= nil
end

-- This NPC is shown here, simulated elsewhere.
local function puppet(npc)
	return online() and own.isPuppet(npc)
end

sn.puppet = puppet

local function synced(npc)
	return npc.getID and npc:getID() and not npc._zombPlayerCorpse and not P.api.isCoopPlayer(npc)
end

local function npcList()
	local list = {}

	for _, npc in ipairs(game.worldObject and game.worldObject:getNPCs() or {}) do
		if synced(npc) then
			list[#list + 1] = npc
		end
	end

	return list
end

-- Hand-off: the game's own save of a living NPC, and its in-place reload (actor.reset, what world resets use).
local function saveNPC(npc)
	if npc.dead or not npc.save then
		return nil
	end

	return npc:save()
end

local function loadNPC(npc, data)
	if npc.dead or not npc.reset then
		return
	end

	-- The puppet's own position, facing and health are newer than the save (the old owner kept simulating).
	data.x, data.y = npc.x, npc.y
	data.viewAngle, data.targetViewAng = npc.viewAngle, npc.viewAngle
	data.health = npc.health
	sn.targets[npc:getID()] = nil

	-- reset clears the alertness, and a search state (look around) doesn't always set it again: a searching goon
	-- went calm the moment it changed hands (playtest 2026-10-14). The puppet's, from its old owner, goes back on.
	local al = npc.alertnessID

	-- reset() clears alertnessID without taking the NPC off its counter, and the restore below counts it again:
	-- every hand-off left a counter one too high (checkAlertness fixed it and logged, up to 64 lines a second).
	if al then
		COOP.log.guard("hand-off alertness", COOP.native.G.npcAlertnessStates.decrease, COOP.native.G.npcAlertnessStates, npc, al, 1)
	end

	local vx, vy = 0, 0

	if npc.body and not npc.body:isDestroyed() then
		vx, vy = npc.body:getLinearVelocity()
	end

	sn.applying = true
	COOP.log.guard("npc hand-off reload", npc.reset, npc, data)
	sn.applying = false

	if npc.body and not npc.body:isDestroyed() then
		npc.body:setLinearVelocity(vx, vy)
	end

	if al ~= nil and npc.alertnessID ~= al then
		npc.prevAlertnessID, npc.alertnessID = npc.alertnessID, al
		COOP.log.guard("npc hand-off alertness", npc.relayAlertness, npc)
		npc.prevAlertnessID = al
	end

	-- reset clears alertnessID without taking it off the global counters: recount.
	COOP.log.guard("npc hand-off alertness", sn.checkAlertness)
end

own.register("npc", {
	list = npcList,
	match = function(e)
		--@iv2 start
		return (e.NPC or e.enemiesMap) and synced(e)
		--@iv2 end
		--@iv3 start
		return (e.NPC or (e.enemies and e.enemies.has)) and synced(e) -- IV3: enemies set (IV2: enemiesMap)
		--@iv3 end
	end,
	goon = true,
	save = saveNPC,
	load = loadNPC,
})

-- A goon handed over mid blind-fire comes back from its save (loadNPC -> reset) in that state, but the state's shoot
-- point isn't in the save: shootY nil, crash in getShootAngle on the new owner (iv1_10, 0.5.22). Fire where it faces.
do
	local bf = COOP.native.G.npcStates.registeredByID.goon_panic_blindfire

	if bf then
		local function aim(self)
			local a = self.actor

			if self.shootX == nil or self.shootY == nil then
				local x, y = a:getPos()
				local r = a.getViewAngleRad and a:getViewAngleRad() or 0

				self.shootX, self.shootY = x + math.cos(r) * 200, y + math.sin(r) * 200
			end
		end

		for _, name in ipairs({ "update", "getShootAngle", "isTargetWithinSpreadRange" }) do
			local orig = bf[name]

			bf[name] = function(self, ...)
				aim(self)

				return orig(self, ...)
			end
		end
	end
end

local ref, deref = own.ref, own.deref

-- The goon a dropped item's tag belongs to: "npc:<id>" (its gun) or "key:<id>:<kind>" (its keycard / keychain).
local function tagGoon(wid)
	return wid:match("^npc:(.+)$") or wid:match("^key:(.+):[^:]+$")
end


session.on("caught", COOP.ai.onCaught) -- split detection: a player caught by a guard on another machine

local function stateOf(npc)
	local vx, vy = 0, 0
	local x, y = npc.x, npc.y

	-- Where the body is: npc.x of an NPC far from everyone only catches up every few frames (32 units off seen).
	if npc.body and not npc.body:isDestroyed() then
		vx, vy = npc.body:getLinearVelocity()
		x, y = npc.body:getPosition()
	end

	return {
		x = math.floor(x + 0.5),
		y = math.floor(y + 0.5),
		vx = math.floor(vx),
		vy = math.floor(vy),
		va = math.floor(npc.viewAngle or 0),
		-- Per-section animation IDs (1 legs, 2 body) and whether the legs are drawn: sitting is body "sit idle"
		-- with the legs off. (avatar.animationName, sent before, is always nil.)
		a1 = animOut(npc.avatar and npc.avatar.curSectionAnim and npc.avatar.curSectionAnim[1]),
		a2 = animOut(npc.avatar and npc.avatar.curSectionAnim and npc.avatar.curSectionAnim[2]),
		lg = npc.avatar and npc.avatar.sectionStates and npc.avatar.sectionStates[1] or false,
		hp = npc.health,
		unc = npc.unconscious and true or false,
		al = npc.alertnessID,
		-- Who it's fighting (combat only): the host's referee reads it from puppets (own.goonTarget).
		tg = own.goonTarget(npc),
		-- Its squad follower (idle_following): the referee's w_cost keeps squads on one machine (own.goonFollower).
		fw = own.goonFollower(npc),
		-- Its gun's rounds: a puppet's shots and reloads are its own, and the gun it drops keeps them (15 vs 0).
		mg = npc.weapon and npc.weapon.mag,
		-- Still holding a gun at all: a trip or a disarm drops it in the owner's world only.
		wp = npc.weapon ~= nil,
		-- So another machine can create a zombie its map didn't have. Goons are already in the snapshot.
		cl = npc.class == "zombie" and "zombie" or nil,
		-- F8 overlay label: what its AI is doing (coop/ai.lua)
		-- Only while this machine's F8 view is on: it was a quarter of all "npcs" bytes (netcap.py, 2026-10-28).
		-- ponytail: a viewer with F8 on sees "?" over puppets unless their owner has F8 on too.
		ai = COOP.log.visible and COOP.ai.describe and COOP.ai.describe(npc) or nil,
	}
end

-- Zombies spawn after the level snapshot. A machine without an actor of that id had nowhere to put the stream.
-- One puppet per id; the 15 Hz targets move it.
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

	-- Ids come back after a corpse fades (zombie_3 eight times in one Nuketown session). A permanent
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

-- An idle NPC far from every player: nobody sees it move, so most ticks skip it. The game itself doesn't slow
-- far NPCs down (only their visuals, off screen: actor.leaveVisibilityRange); this only spares the network.
local IDLE = COOP.native.G.npcAlertnessStates.STATES.IDLE
local farTick = 0

local function farFromAll(x, y)
	local d2 = sn.FAR * sn.FAR

	for _, p in ipairs({ P[1], unpack(P.api.remotes()) }) do
		if p and (p.x - x) ^ 2 + (p.y - y) ^ 2 < d2 then
			return false
		end
	end

	return true
end

local function sendStates(full)
	local list = {}
	local all = npcList()

	farTick = farTick + 1

	local farSkip = not full and farTick % sn.FAR_EVERY ~= 0

	for _, npc in ipairs(all) do
		local id = npc:getID()

		if own.isMine(npc) then
			local g = own.genOf(id)

			if npc.dead then
				-- The full set also names the dead (and where the body lies: carried, kicked): a viewer that missed an
				-- "ndie" still puts that NPC down instead of keeping it standing.
				if full then
					list[#list + 1] = { id = id, g = g, dead = true, x = math.floor(npc.x + 0.5), y = math.floor(npc.y + 0.5),
						va = math.floor(npc.viewAngle or 0) }
				end
			else
				local s = stateOf(npc)
				local prev = sn.last[id]
				local changed = full or not prev or prev.g ~= g

				if not changed then
					for k, v in pairs(s) do
						if prev[k] ~= v then
							changed = true

							break
						end
					end
				end

				-- sn.last isn't updated on a skip, so the change still goes out on the next tick it's due.
				if changed and farSkip and prev and prev.g == g and s.al == IDLE and farFromAll(s.x, s.y) then
					changed = false
				end

				if changed then
					s.id, s.g = id, g
					list[#list + 1] = s
					sn.last[id] = s
				end
			end
		else
			sn.last[id] = nil
		end
	end

	if #list > 0 then
		session.send({ t = "npcs", l = list }, false)
	end

	-- Civilians that flee leave the map: the owner's world removes them, everyone else's puppets stood there for
	-- good (87 frozen pedestrians in Industrial Front, 2026-10-08). Only within one running world: IDs repeat across
	-- levels, and a reset or load empties the list for a moment.
	local w = game.worldObject

	if sn.presentWorld ~= w or w.isResetting or COOP.net.snapshot.loading then
		sn.presentWorld, sn.present = w, {}

		return
	end

	local present, gone = {}, {}

	for _, npc in ipairs(all) do
		present[npc:getID()] = true
	end

	for id in pairs(sn.present) do
		if not present[id] then
			sn.last[id] = nil

			-- Ours to announce: a removal on a puppet is either already known or a local glitch.
			if own.owner[id] == session.myId() or (own.win[id] and own.win[id].n == session.myId()) then
				gone[#gone + 1] = id
			end
		end
	end

	sn.present = present

	if #gone > 0 then
		session.send({ t = "nrem", l = gone }, true)
	end
end

-- A dead puppet died where its own (frozen) state put it: a goon that sat at a desk when the level started
-- fell back onto its chair, up to 900 units from where the real one died, its gun with it (2026-10-08).
local function placeCorpse(npc, x, y, va, slack)
	-- And its facing: a puppet's corpse lay the way its frozen puppet faced (30-170 degrees off).
	if va and npc.viewAngle and math.abs((va - npc.viewAngle + 180) % 360 - 180) > 5 then
		COOP.log.guard("corpse facing", npc.setViewAngle, npc, va)
	end

	if x and y and ((npc.x - x) ^ 2 + (npc.y - y) ^ 2) > (slack or 4) ^ 2 then
		if npc.body and not npc.body:isDestroyed() then
			npc.body:setPosition(x, y)
		end

		COOP.log.guard("corpse spot", npc.setPos, npc, x, y)
	end
end

-- The owner said it's dead: die here too (a puppet, or the other owner of a hand-off window).
local function dieHere(npc, x, y, va, mg, att)
	sn.targets[npc:getID()] = nil
	sn.applying = true
	npc.coopNetDeath = true
	npc.coopDeathX, npc.coopDeathY, npc.coopDeathVa = x, y, va

	if mg and npc.weapon then
		npc.weapon.mag = mg -- the gun it drops now
	end

	placeCorpse(npc, x, y, va) -- before the death: the gun it drops lands here too
	COOP.log.guard("npc die", npc.die, npc, att)
	sn.applying = false
end

session.on("npcs", function(msg)
	if not online() then
		return
	end

	for _, s in ipairs(msg.l) do
		if s.cl == "zombie" and not s.dead then
			ensureZombie(s)
		end

		own.sawState(s.id, msg.n, s.g)

		local npc = game.getObjectByID(s.id)

		if s.dead and npc and own.acceptTerminal(s.id, msg.n) then
			sn.targets[s.id] = nil

			if not npc.dead and npc.die then
				dieHere(npc, s.x, s.y, s.va)
			elseif npc.dead and own.accept(s.id, msg.n, s.g) then
				-- Also follows a body its owner carried away. Not its pose: re-setting a corpse's animation replayed the
				-- fall every 2 s (corpses "falling in a loop", playtest 2026-10-14). Small pushes (walking over it, a
				-- copy dragging it a step behind) aren't snapped back.
				placeCorpse(npc, s.x, s.y, s.va, sn.CORPSE_SLACK)
			end
		elseif not s.dead and own.accept(s.id, msg.n, s.g) then
			s.at = love.timer.getTime()
			s.a1, s.a2 = animIn(s.a1), animIn(s.a2)
			sn.targets[s.id] = s
		end
	end
end)

local function applyTargets(dt)
	local k = math.min(1, dt * sn.LERP)
	local now = love.timer.getTime()

	for id, s in pairs(sn.targets) do
		local npc = game.getObjectByID(id)

		if npc and own.isMine(npc) then
			sn.targets[id] = nil -- ours now: its own code runs it
		elseif npc and not npc.dead and npc.body and not npc.body:isDestroyed() then
			-- From the body's own position, not npc.x: the game copies the body into x only when the NPC updates (a few
			-- frames apart), so easing from x put the body back where it was frames ago every frame, undoing its
			-- velocity. Puppets trailed 20+ units behind a goon running 66 u/s (redo_lag.py).
			local bx, by = npc.body:getPosition()
			-- Half the round trip to that goon's owner (via the host for another joiner's goon, two legs).
			local half = (session.pingTo(own.owner[id]) or COOP.net.transport.rtt() or 0) / 2000
			local lead = math.min(sn.LEAD_MAX, (now - (s.at or now)) + half)
			local dx, dy = s.x + s.vx * lead - bx, s.y + s.vy * lead - by

			if dx * dx + dy * dy > sn.SNAP_DIST * sn.SNAP_DIST then
				-- Into the desync log: playtest 3 had goons on the host walking off on their own and snapping back to their
				-- owner's spot; how old the owner's state was and how far it was tells stale stream from local movement.
				local sl = COOP.net.syncLog

				if sl and sl.event and now - (npc.coopSnapLogged or 0) > 1 then
					npc.coopSnapLogged = now
					sl.event(string.format("snap %s %d,%d -> %d,%d age=%.2f v=%d,%d state=%s", id, bx, by, s.x, s.y,
						now - (s.at or now), s.vx or 0, s.vy or 0, tostring(npc.state and npc.state.id)))
				end

				bx, by = s.x, s.y
			else
				bx, by = bx + dx * k, by + dy * k
			end

			-- x/y along with the body: a far NPC updates rarely, and everything reading x (drawing, the ownership
			-- referee's scoring, the sync log) saw it up to 87 units off where its body was.
			-- Through setPos (goon.setPos: body, render/actor/aim quadtrees, flashlight): goon.update re-inserts only
			-- when body and x differ, and with x set here they never did. The render entry stayed at the old spot, so
			-- this screen's camera didn't "see" the goon: no body drawn, outline still there (playtest report), and its
			-- flashlight stayed behind until it turned.
			if npc.setPos and (npc.x ~= bx or npc.y ~= by) then
				npc:setPos(bx, by)
			else
				npc.body:setPosition(bx, by)
				npc.x, npc.y = bx, by
			end

			npc.body:setLinearVelocity(s.vx, s.vy)
			npc:setTargetViewAngle(s.va)

			-- Turning toward the target is the AI's job, which puppets skip: idle NPCs kept facing 30-170 degrees off
			-- for minutes (2026-10-08 log). Turned here, the short way round.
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
						-- setAnimation(id, speed, ...): the section comes from the animation itself. This passed the section
					-- as the speed, so every body animation on a puppet played twice as fast.
					COOP.log.guard("npc anim", av.setAnimation, av, a)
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

			-- Only once the owner has reported no gun for NO_GUN_FOR seconds: a hand-off reload briefly has none while it
			-- reloads the weapon, and a puppet that dropped on that kept no gun for good (14.7 s seen, playtest).
			if s.wp == false and npc.weapon and not s.unc then
				npc.coopNoGunSince = npc.coopNoGunSince or now

				if now - npc.coopNoGunSince >= sn.NO_GUN_FOR then
					npc.coopNoGunSince = nil
					sn.applying = true
					COOP.log.guard("npc gun dropped by its owner", npc.dropWeapon, npc)
					sn.applying = false
				end
			else
				npc.coopNoGunSince = nil
			end

			if s.unc ~= (npc.unconscious and true or false) then
				sn.applying = true
				COOP.log.guard("npc unconscious", npc.setUnconscious, npc, s.unc)
				sn.applying = false

				-- setUnconscious is only flags and physics; the downed pose comes from the knockout itself
				-- (choke, melee, kick), which runs in the owner's world only. Without it the goon kept standing here.
				sn.applying = true
				COOP.log.guard("npc knockout pose", function()
					if s.unc then
						npc:handleKnockoutAnimation()

						-- Every knockout drops the goon's gun and its keycard/keychain (_choke); same here, same tags.
						if npc.weapon then
							npc:dropWeapon()
						end

						npc:dropInventory()
					end

					npc.avatar:setSectionState(playerAvatar.SECTIONS.LEGS, not s.unc)
				end)
				sn.applying = false

				-- The body's Carry / Finish off: a knockout puts the goon in its choked state, which makes the body
				-- interactable (INTERACT). A puppet never ran that, so viewers got no option on a knocked-out goon
				-- (2026-10-07). Their choice still reaches the owner as "int" (coop/net/sync_world.lua).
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
		if puppet(self) then
			return
		end

		return origFinish(self, ...)
	end

	-- The global alertness counters (combat state, action music) count each NPC under its alertnessID, and a
	-- state change takes the old state's own ID off them. A puppet's alertnessID comes from its owner while its
	-- state stays local (no AI), so its death took "idle" off and left "combat" counted for good: the action
	-- music never stopped after the last enemy died. Count the puppet under its state's ID first.
	local origSetState = goon.setState

	function goon.setState(self, ...)
		local st = puppet(self) and self.state

		if st and st.getAlertnessStateID then
			local mine = st:getAlertnessStateID()

			if mine ~= self.alertnessID then
				self.prevAlertnessID, self.alertnessID = self.alertnessID, mine
				COOP.log.guard("puppet alertness", self.relayAlertness, self)
				self.prevAlertnessID = mine
			end
		end

		return origSetState(self, ...)
	end

	local origUpdate = goon.update

	function goon.update(self, dt, ...)
		if puppet(self) then
			-- Keep the movement code idle; position comes from the owner.
			self.path = nil
			self.moveDuration = nil
			self.avoidingObjects = true
		end

		return origUpdate(self, dt, ...)
	end

	-- A puppet only changes life state through its owner: a lethal local hit used to run the world's death check
	-- (_die -> makeFallen) and leave the puppet lying there while the real NPC was fine. Knockouts too; health and
	-- unconsciousness come in the owner's stream. goon.die only queues the death; _die runs later from the world's
	-- death check. So the owner's death message marks the NPC (coopNetDeath) and _die lets exactly those through,
	-- with the setUnconscious of its makeFallen: blocked, every viewer's corpse stayed "conscious" (not prone, living
	-- physics filter, other corpse animation, dead-fighter counters short; 19/19 goons, 2026-10-08 log).
	for _, name in ipairs({ "_die", "setUnconscious" }) do
		local orig = goon[name]

		if orig then
			goon[name] = function(self, ...)
				-- Not while the game loads it (a save's corpses lie unconscious) nor for a corpse (prone either way).
				if puppet(self) and not sn.applying and not self.coopNetDeath and not self.loading and not self.dead
					and not COOP.net.snapshot.loading then
					if name == "_die" then
						self.IN_DEATH_QUEUE = nil -- else die() ignores this NPC for good
					end

					return
				end

				return orig(self, ...)
			end
		end
	end

	-- A puppet doesn't react to local physics on its own: a door swung into it or a kick tripped it here only (stuck in
	-- the trip animation over the owner's for 20 s) and the trip dropped its gun here only (a floor gun one screen had).
	-- Its owner's trips and drops arrive in the stream; kicks go to the owner (coop/net/hits.lua).
	for _, name in ipairs({ "goToTripped", "dropWeapon" }) do
		local orig = goon[name]

		if orig then
			goon[name] = function(self, ...)
				if puppet(self) and not sn.applying and not self.coopNetDeath then
					return nil
				end

				return orig(self, ...)
			end
		end
	end

	-- A puppet passes through doors: its owner decides where it walks, and the owner's goon stops colliding with a door
	-- it opens (goon.openDoor). Here this screen's copy of the door, a moment behind, held the puppet up to 40 units
	-- short of its owner's spot for 6 s (under the snap distance, so never corrected; redo_stress at 10% loss).
	local origShouldCollide = goon.shouldCollide

	if origShouldCollide then
		function goon.shouldCollide(self, fixture, ...)
			if puppet(self) then
				local o = fixture and fixture.getUserData and fixture:getUserData()

				if type(o) == "table" and o.DOOR then
					return false
				end
			end

			return origShouldCollide(self, fixture, ...)
		end
	end

	-- What one life of a goon left on it (where the network said it died, its pose, a pending gun drop) goes when the game
	-- reloads it: a mission reset reloads actors in place and kept those fields, and the next death, even one in the
	-- owner's own world, put the corpse on the previous life's death spot (470 units away, playtest 3: 31 resets).
	local origReset = goon.reset

	if origReset then
		function goon.reset(self, ...)
			self.coopNetDeath, self.coopDeathX, self.coopDeathY, self.coopDeathVa = nil, nil, nil, nil
			self.coopPosed, self.coopNoGunSince = nil, nil

			return origReset(self, ...)
		end
	end

	-- The death itself (queued by die) can still put the body on the puppet's own spot: back to the owner's.
	local origRealDie = goon._die

	if origRealDie then
		goon._die = function(self, ...)
			local r = { origRealDie(self, ...) }

			if self.dead and self.coopNetDeath and self.coopDeathX then
				placeCorpse(self, self.coopDeathX, self.coopDeathY, self.coopDeathVa)
			end

			return unpack(r)
		end
	end

	-- Hearing is the owner's: a puppet has no running AI, and its sound reactions could loop (onHearDoorbash and
	-- onHearSound calling each other until a stack overflow crashed a joiner, 2026-10-07, iv2_map8_1). The owner's
	-- NPC hears it and its reaction arrives in the state stream.
	for _, name in ipairs({ "onHearSound", "onHearDoorbash" }) do
		local orig = goon[name]

		if orig then
			goon[name] = function(self, ...)
				if puppet(self) then
					return
				end

				return orig(self, ...)
			end
		end
	end

	local origDie = goon.die

	function goon.die(self, attacker, ...)
		if puppet(self) and not sn.applying then
			return
		end

		if online() and not sn.applying and self.getID and self:getID() then
			session.send({ t = "ndie", id = self:getID(), att = ref(attacker), x = self.x, y = self.y, va = self.viewAngle,
				mg = self.weapon and self.weapon.mag, e = own.epoch }, true)
		end

		return origDie(self, attacker, ...)
	end

	-- The death animation: each machine picked its own (fall direction from nearby obstacles, a random mirror), so
	-- corpses lay differently or looked stuck mid-fall on the other screen (playtest 2026-10-14). The owner sends the
	-- one it played; a puppet plays exactly that one, once.
	--   npose (reliable, relayed): { id, a = animation, sx = mirror, va = facing }
	sn.poses = {}

	local function applyPose(npc, p)
		local av = npc.avatar

		if not (av and p.a) then
			return
		end

		npc.coopPosed = true
		COOP.log.guard("death pose", function()
			av:setSectionState(playerAvatar.SECTIONS.LEGS, false)

			if p.sx then
				av:setRenderScale(p.sx, 1)
			end

			if p.va and npc.setViewAngle then
				npc:setViewAngle(p.va)
			end

			-- p.a: section -> animation, whatever the death changed (the body section, mostly; the legs go off)
			for _, a in pairs(type(p.a) == "table" and p.a or { p.a }) do
				a = animIn(a)

				if a then
					av:setAnimation(a, 1, tdas.ANIMATION_TYPES.PLAYONCE, true)
				end
			end
		end)
	end

	local origDeathAnim = goon.goToDeathAnimation

	if origDeathAnim then
		function goon.goToDeathAnimation(self, ...)
			local id = self.getID and self:getID()
			local pose = id and sn.poses[id]

			if pose and puppet(self) then
				sn.poses[id] = nil
				applyPose(self, pose)

				return
			end

			local av = self.avatar
			local before = av and av.curSectionAnim and { av.curSectionAnim[1], av.curSectionAnim[2] } or {}
			local r = { origDeathAnim(self, ...) }

			if online() and id and own.isMine(self) and av and av.curSectionAnim then
				-- The sections the death animation set (setAnimation picks the section from the animation).
				local a = {}

				for i = 1, 2 do
					if av.curSectionAnim[i] ~= before[i] then
						a[i] = animOut(av.curSectionAnim[i])
					end
				end

				if next(a) then
					session.send({ t = "npose", id = id, a = a, sx = av.rScaleX, va = self.viewAngle }, true)
				end
			end

			return unpack(r)
		end
	end

	session.on("npose", function(msg)
		local npc = online() and own.acceptTerminal(msg.id, msg.n) and game.getObjectByID(msg.id)

		if not npc then
			return
		end

		-- Already dead here (its own death animation ran first): this one replaces it once; else it waits for it.
		if npc.dead and not npc.coopPosed then
			applyPose(npc, msg)
		elseif not npc.dead then
			sn.poses[msg.id] = msg
		end
	end)

	-- A goon's keycard / keychain: the same tag on every machine ("key:<goon>:<kind>"), so a pickup goes by tag (the
	-- object IDs count up per machine: a keycard picked up on one screen stayed on the other, 36 s seen).
	local origDropKey = goon.attemptDropInventoryKey

	if origDropKey then
		local objects = COOP.native.G.objects

		function goon.attemptDropInventoryKey(self, kind, keyId, ...)
			local before = objects.create
			local made

			objects.create = function(class, ...)
				local o = before(class, ...)

				made = made or o

				return o
			end

			local ok, r = pcall(origDropKey, self, kind, keyId, ...)

			objects.create = before

			if not ok then
				error(r, 0)
			end

			if r and made and self.getID and self:getID() then
				made.coopWid = "key:" .. self:getID() .. ":" .. tostring(kind)
			end

			return r
		end
	end

	local origFire = goon.fireWeapon

	function goon.fireWeapon(self, target, ...)
		if online() and not sn.applying and own.isMine(self) and self.getID and self:getID() then
			session.send({ t = "nfire", id = self:getID(), g = own.genOf(self:getID()), va = self.viewAngle, tgt = ref(target) }, true)
		end

		return origFire(self, target, ...)
	end
else
	COOP.log.error("goon class not found; NPC sync off")
end

-- A radio carrier killed or knocked out alerts the other goons with its killer as the sound's source. A death that came
-- from another machine can arrive without a killer (nil attacker reference), and the alert state then crashed reading
-- the source's ID (host crash, playtest 3: alert.lua onHearSound, 'emitter' nil). No killer: the nearest living player
-- stands in; nobody alive, no alert.
do
	local rc = COOP.native.G.radioController

	for _, name in ipairs({ "onRadioCarrierKilled", "onRadioCarrierUnconscious" }) do
		local orig = rc and rc[name]

		if orig then
			rc[name] = function(self, carrier, killer, ...)
				if killer == nil and carrier and carrier.x then
					local best, bd

					for _, p in ipairs(P.api.alive()) do
						local d = (p.x - carrier.x) ^ 2 + (p.y - carrier.y) ^ 2

						if not bd or d < bd then
							best, bd = p, d
						end
					end

					if not best then
						return
					end

					killer = best
				end

				return orig(self, carrier, killer, ...)
			end
		end
	end
end

-- NPC speech (barks, swears, alerts): the owner's lines, not the puppets' own.
local origTalk = actor.attemptTalk

function actor.attemptTalk(self, textID, force, ...)
	if self.PLAYER or P.api.isCoopPlayer(self) then
		return origTalk(self, textID, force, ...)
	end

	if puppet(self) and not sn.applying then
		return false
	end

	local said = origTalk(self, textID, force, ...)

	if said and online() and not sn.applying and self.getID and self:getID() then
		session.send({ t = "ntalk", id = self:getID(), g = own.genOf(self:getID()), txt = textID }, true)
	end

	return said
end

session.on("ntalk", function(msg)
	local npc = online() and own.accept(msg.id, msg.n, msg.g) and game.getObjectByID(msg.id)

	if npc and not npc.dead then
		sn.applying = true
		COOP.log.guard("npc talk", origTalk, npc, msg.txt, true)
		sn.applying = false
	end
end)

session.on("nrem", function(msg)
	if not online() or game.worldObject.isResetting or COOP.net.snapshot.loading then
		return
	end

	for _, id in ipairs(msg.l or {}) do
		if own.acceptTerminal(id, msg.n) then
			local npc = game.getObjectByID(id)

			sn.targets[id] = nil
			sn.made[id] = nil

			if npc and npc.remove and not P.api.isCoopPlayer(npc) then
				COOP.log.guard("npc remove", npc.remove, npc)
			end
		end
	end
end)

-- Deaths and digests carry the sender's world (own.epoch: the host counts its reloads). One from before a reload
-- killed the fresh NPC in the reloaded world: a checkpoint reload after a team wipe looped on game over, each
-- side's old "ncguy_u_2 is dead" killing the other's (missionFailureOnDeath), 2026-10-23.
--   The host also ignores a joiner that hasn't loaded its world yet: that joiner already has the host's new epoch
--   (from "own") while it still plays the old world for a second or two (13:52:19, same loop, 0.5.12).
local function sameWorld(msg)
	if session.isHost() and (COOP.net.players.awaiting[msg.n] or love.timer.getTime() - (own.resetAt or 0) < 2) then
		return false
	end

	return own.epoch ~= nil and msg.e == own.epoch
end

session.on("ndie", function(msg)
	local npc = online() and sameWorld(msg) and own.acceptTerminal(msg.id, msg.n) and game.getObjectByID(msg.id)

	if npc and not npc.dead then
		dieHere(npc, msg.x, msg.y, msg.va, msg.mg, deref(msg.att))
	end
end)

-- Owner: the digest. Small (no positions) and reliable: the 15 Hz stream is unreliable, and a puppet that
-- lost the one packet that mattered (death, stand up) kept the wrong pose until that NPC changed again.
local function sendCheck()
	local dead, alive, mine = {}, {}, {}

	for _, npc in ipairs(npcList()) do
		local id = npc:getID()

		if own.isMine(npc) then
			mine["npc:" .. id] = true

			if npc.dead then
				dead[#dead + 1] = id
			else
				local s = stateOf(npc)

				alive[#alive + 1] = { id = id, g = own.genOf(id), a1 = animOut(s.a1), a2 = animOut(s.a2), lg = s.lg, unc = s.unc }
			end
		end
	end

	-- Where the guns of our NPCs lie: a goon's gun drops on each machine where that machine's goon fell.
	local guns = {}

	for _, o in ipairs(game.worldObject.objects or {}) do
		local goonOf = o.coopWid and tagGoon(o.coopWid)

		if goonOf and mine["npc:" .. goonOf] and o._isValid ~= false then
			guns[#guns + 1] = { w = o.coopWid, x = math.floor(o.x + 0.5), y = math.floor(o.y + 0.5) }
		end
	end

	if #dead + #alive + #guns > 0 then
		session.send({ t = "nchk", d = dead, l = alive, g = guns, e = own.epoch }, true)
	end
end

local function poseText(a1, a2, lg)
	return string.format("%s/%s legs=%s", tostring(a1), tostring(a2), tostring(lg))
end

-- Sitting: body on the sit idle, or the legs not drawn. Only this is compared: walk/turn animation IDs of a
-- moving NPC always differ a little between the digest and the puppet (latency).
local function sits(npc, a2, lg)
	return (a2 ~= nil and a2 == npc.sitIdleAnimation) or lg == false
end

-- The alertness counters (combat state, action music) recounted from the NPCs themselves. Any drift (a counter
-- left up by a path goon.setState doesn't cover, a hand-off reload) is fixed and logged.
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

	if fixed and fixed ~= sn.lastFixed then
		sn.lastFixed = fixed
		COOP.log.info("npc resync: alertness counters " .. fixed)
		na:updateHighestState()
		na:addStateNotifier(na:getHighestState())
	end
end

-- Viewers: compare every puppet of that owner with its digest. The 15 Hz targets then hold the owner's pose again
-- (applyTargets enforces it every frame); a puppet that stays wrong although its target is right shows up again.
session.on("nchk", function(msg)
	if not online() or not sameWorld(msg) then
		return
	end

	for _, id in ipairs(msg.d or {}) do
		local npc = game.getObjectByID(id)

		if npc and not npc.dead and own.acceptTerminal(id, msg.n) and (sn.deathTries[id] or 0) < sn.DEATH_TRIES then
			local tries = (sn.deathTries[id] or 0) + 1

			sn.deathTries[id] = tries
			sn.targets[id] = nil
			sn.fixes = (sn.fixes or 0) + 1
			COOP.log.info(string.format("npc resync: %s is dead for its owner P%s (try %d)", tostring(id), tostring(msg.n), tries))
			sn.applying = true
			npc.coopNetDeath = true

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

	-- Guns are its goons' too: a goon dying in another local state kept its gun in hand on one screen and dropped it on
	-- the other (a gun on the floor on one screen for 147 s, playtest 2026-10-14). The owner's digest lists every gun
	-- its goons dropped: one it doesn't list goes (after two digests in a row), one it lists the goon here still
	-- holds is dropped.
	if msg.g then
		local listed = {}

		for _, gun in ipairs(msg.g) do
			listed[gun.w] = true

			local npcId = tagGoon(gun.w)
			local npc = npcId and not tagged[gun.w] and game.getObjectByID(npcId)

			if npc and gun.w:find("^key:") and (npc.keycard or npc.keychain) then
				sn.applying = true
				COOP.log.guard("npc keys as its owner dropped them", npc.dropInventory, npc)
				sn.applying = false
			elseif npc and npc.weapon and gun.w:find("^npc:") then
				sn.applying = true
				COOP.log.guard("npc gun as its owner dropped it", npc.dropWeapon, npc)
				sn.applying = false
			end
		end

		sn.extraGuns = sn.extraGuns or {}

		for wid, o in pairs(tagged) do
			local npcId = tagGoon(wid)

			if npcId and not listed[wid] and own.owner[npcId] == msg.n then
				sn.extraGuns[wid] = (sn.extraGuns[wid] or 0) + 1

				if sn.extraGuns[wid] >= 2 then
					sn.extraGuns[wid] = nil
					COOP.log.info("npc gun " .. wid .. " isn't on its owner's floor: removed")
					COOP.log.guard("extra npc gun", o.remove, o)
				end
			else
				sn.extraGuns[wid] = nil
			end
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

		h.a1, h.a2 = animIn(h.a1), animIn(h.a2)

		if npc and not npc.dead and av and av.curSectionAnim and own.accept(h.id, msg.n, h.g) then
			local t = sn.targets[h.id]
			local a1, a2 = av.curSectionAnim[1], av.curSectionAnim[2]
			local lg = av.sectionStates and av.sectionStates[1] and true or false

			local wrong = not h.unc and sits(npc, a2, lg) ~= sits(npc, h.a2, h.lg)

			if wrong then
				sn.fixes = (sn.fixes or 0) + 1
				COOP.log.info(string.format("npc resync: %s %s, owner P%s %s (%s vs %s)%s", tostring(h.id),
					sits(npc, a2, lg) and "sits" or "stands", tostring(msg.n), sits(npc, h.a2, h.lg) and "sits" or "stands",
					poseText(a1, a2, lg), poseText(h.a1, h.a2, h.lg), t and "" or ", no owner state"))
			end

			if not t then
				-- Never heard of it (lost, or cleared): hold it where it is in the owner's pose until the stream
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
	local npc = online() and own.accept(msg.id, msg.n, msg.g) and game.getObjectByID(msg.id)

	if npc and not npc.dead and npc.weapon then
		npc.viewAngle = msg.va
		npc.viewAngleRad = math.rad(msg.va)
		sn.applying = true
		COOP.log.guard("npc fire", goon.fireWeapon, npc, deref(msg.tgt)) -- a copy's shot: hits nothing (coop/net/hits.lua)
		sn.applying = false
		sn.fires = (sn.fires or 0) + 1
	end
end)

-- A new world (reset, load, level): the last states are about the old one. A puppet kept applying its pre-reset target
-- (knocked out, asleep, alert, old spot) until the owner's next full set, and an owner only sent what changed since
-- the old world's last send (player report: goons "sleeping on foot" right after a restart).
function sn.forgetWorld()
	sn.targets, sn.last, sn.deathTries, sn.poses = {}, {}, {}, {}
end

for _, event in ipairs({ game.EVENTS.RESET_FINISHED, game.EVENTS.FINISHED_LOAD, game.EVENTS.MAP_LOADED }) do
	events:addFunctionReceiver({}, sn.forgetWorld, event)
end

function sn.tick(dt)
	if not online() then
		sn.targets, sn.last, sn.deathTries, sn.present, sn.made = {}, {}, {}, {}, {}

		return
	end

	-- Carrying or dragging a body: this machine's player takes it over at once, or the owner's stream pulled the carried
	-- body back to where the owner's copy had it. (The interaction option holds goon.carryBody itself: hooking it
	-- caught nothing.)
	local st = P[1] and P[1].state
	local carried = st and st.getBody and st:getBody()

	if carried and own.isPuppet(carried) then
		own.claim(carried)
	end

	if own.loading() then
		return
	end

	applyTargets(dt)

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

-- F8 overlay: each NPC on screen labelled with what its AI is doing ("idle", "combat: fighting Tim",
-- "alert: investigating noise from Bob"), from its owner's world for a puppet.
function sn.drawDebug(g)
	if not game.worldObject then
		return
	end

	for _, npc in ipairs(game.worldObject:getNPCs()) do
		local av = npc.avatar
		local x, y = (npc.x - camera.x) * camera.scaleX, (npc.y - camera.y) * camera.scaleY - 40

		if not npc.dead and av and av.curSectionAnim and x > 0 and y > 0 and x < love.graphics.getWidth() and y < love.graphics.getHeight() then
			local remote = puppet(npc) and sn.targets[npc:getID()]
			local text = tostring(remote and remote.ai or (not puppet(npc) and COOP.ai.describe(npc)) or "?")
			local al = remote and remote.al or npc.alertnessID
			local STATES = npcAlertnessStates.STATES
			local r, gr, b = 0.7, 1, 0.7 -- calm: green; suspicious/searching: yellow; fighting: red

			if al == STATES.COMBAT then
				r, gr, b = 1, 0.4, 0.4
			elseif al == STATES.ALERT or al == STATES.SUSPICION then
				r, gr, b = 1, 0.9, 0.4
			end

			g.setColorRaw(0, 0, 0, 0.6)
			g.rectangle("fill", x - 4, y - 2, g.getFont():getWidth(text) + 8, 18)
			g.setColorRaw(r, gr, b, 1)
			g.print(text, x, y)
		end
	end
end
