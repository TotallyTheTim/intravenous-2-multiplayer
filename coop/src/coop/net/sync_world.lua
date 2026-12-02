-- World sync and online rules.
--   int   (reliable, relayed): a local player's interaction (object ID + option index), replayed on that player's
--         copy everywhere else. Every world runs the same interaction on the same object.
--   doors / cams / boxes (unreliable, relayed): each machine streams the doors, security cameras and breaker boxes it
--         owns (coop/net/own.lua), on change plus a full set every few seconds; everyone else shows them. A puppet
--         door's own code (auto-close, NPC pushes, damage) doesn't run. A player pushing or using a door it doesn't
--         own claims it and moves it right away.
-- Online rules on the client: no level finish, no saving, no reset; the host decides and re-sends the
-- world (session authority). Losing the host returns the client to the main menu.

local sw = {
	DOOR_RATE = 0.05, -- viewers show the owner's doors as they come: 20 Hz keeps a swing smooth
	known = setmetatable({}, { __mode = "k" }), -- puppet door -> last state applied from its owner
	-- Owned doors near another player are re-sent this often even unchanged (the stream is unreliable and
	-- change-only, and a viewer's local physics can nudge a puppet door); all owned doors every DOOR_FULL_EVERY.
	DOOR_NEAR_EVERY = 0.3,
	DOOR_NEAR_RANGE = 480,
	nearTimer = 0,
	DOOR_FULL_EVERY = 3,
	-- A door whose open/lock flags (or owner) just changed is re-sent at the near rate this long wherever it is:
	-- that last packet lost left a far door open on one screen, shut on the other until the next full send.
	DOOR_SETTLE = 1,
	doorFlagAt = {},	timer = 0,
	fullTimer = 0,
	doors = nil, -- cached doors of the current world
	doorWorld = nil,
	lastDoor = {},
	CS_JOIN_DIST = 300, -- a joiner farther than this from the host when a cutscene starts is moved to the host
}
COOP.net.world = sw

local session = COOP.net.session
local own = COOP.net.own
local context = COOP.context
local P = COOP.players
local CONTROLLER = inputService.INPUT_TYPES.CONTROLLER
local G = COOP.native and COOP.native.G

local function online()
	return session.ready() and game.worldObject ~= nil
end

local function isClient()
	return session.isClient() and online()
end

local function puppet(obj)
	return online() and own.isPuppet(obj)
end

-- Interactions --------------------------------------------------------------------------------------------

-- An option's key, the same on every machine: option.id is a bit by list position, and a mod that inserts its own
-- option (dualwield's "Dual wield" goes first) shifts every vanilla id, so a Take replayed as Unload on a machine
-- without that mod. A mod's option names itself (coopKey); the rest count only among the options without one.
local function optionKey(obj, option)
	if not option then
		return nil
	end

	if option.coopKey then
		return option.coopKey
	end

	local n = 0

	for _, o in ipairs(type(obj.interactionList) == "table" and obj.interactionList or {}) do
		if not o.coopKey then
			n = n + 1
		end

		if o == option then
			return "v" .. n
		end
	end

	return nil
end

--@iv2 start
local origAttempt = objectSelector.attemptInteract

function objectSelector.attemptInteract(self, p, optIndex, ...)
	local list = self.interactableObjects

	if p == P[1] and p == game.playerActor and not context.inSwap() and online() and #list > 0 then
		local obj = list[self.objectIndex] and list[self.objectIndex]:getInteractObject()
		local id = obj and obj.getID and obj:getID()
--@iv2 end
--@iv3 start
-- IV3: taps run objectSelector:handleInteractBegin -> _performAction directly and holds run attemptInteract ->
-- _performAction (IV2 went through attemptInteract with objectIndex/interactionIndex). _performAction(p, obj,
-- option) is the one place every interaction passes, with the object and option already chosen.
local origAttempt = objectSelector._performAction

function objectSelector._performAction(self, p, obj, option, ...)
	if p == P[1] and p == game.playerActor and not context.inSwap() and online() and obj then
		local id = obj.getID and obj:getID()
--@iv3 end

		-- Player bodies have different IDs on each side; their only option (revive) has its own message.
		-- Dropped guns go by their network tag (coop/net/sync_players.lua): their IDs differ per machine.
		if id and not P.api.isCoopPlayer(obj) then
			--@iv2 start
			local option = obj:getInteractOptions(p).options[optIndex or self.interactionIndex]

			session.send({ t = "int", id = id, wid = obj.coopWid, opt = optIndex or self.interactionIndex,
			--@iv2 end
			--@iv3 start
			local optIndex

			for i, o in ipairs(obj:getInteractOptions(p).options) do
				if o == option then
					optIndex = i
				end
			end

			session.send({ t = "int", id = id, wid = obj.coopWid, opt = optIndex,
			--@iv3 end
				oid = option and option.id, ok = optionKey(obj, option) }, true)
		end

		-- A breaker box is streamed by its owner ("boxes"). A joiner switching off the host's box: the host's replay
		-- could be cut short (the copy was stood up as "stuck" mid-switch) and the host kept streaming "on", so the
		-- light stayed on for everyone else. Whoever flips it owns it from then on.
		if obj and obj.class == "breaker_box" then
			own.claim(obj)
		end
	end

	-- The interaction is already on its way as "int"; door actions it performs aren't sent again as "dact".
	sw.sendingInt = true
	--@iv2 start
	local r = { pcall(origAttempt, self, p, optIndex, ...) }
	--@iv2 end
	--@iv3 start
	local r = { pcall(origAttempt, self, p, obj, option, ...) }
	--@iv3 end
	sw.sendingInt = false

	if not r[1] then
		error(r[2], 0)
	end

	return unpack(r, 2)
end

-- Door key (tap: open/close, unlock, lockpick; hold: bash). The game runs it through one door controller
-- that belongs to this screen: it acts on the door under this screen's cursor. Replayed for the other
-- player (the climb key doubles as the door key) it opened/closed/bashed whatever door the host pointed at,
-- and the joiner's own door actions never reached the host (only the resulting angle did, which the host's
-- door stream then reverted). The controller now ignores the other player, and the door actions it
-- performs for the local player are sent as "dact" and performed by the other side's copy of that player.
for _, name in ipairs({ "attemptInteractDoor", "attemptInteractDoorStop" }) do
	local orig = objectSelector[name]

	objectSelector[name] = function(self, p, ...)
		if context.inSwap() then
			return
		end

		return orig(self, p, ...)
	end
end

-- Peeking through a door: the other side's copy of a player who peeks may stand a bit off the door's peek
-- zone, the game then has no side for it and the peek state crashed (atan2 on nil). The copy takes the
-- side it is closer to; the real player did peek.
for _, class in pairs(G.objects.registeredByID) do
	local orig = type(class) == "table" and rawget(class, "getPeekSide")

	if orig then
		class.getPeekSide = function(door, actorObj, ...)
			local x, y = orig(door, actorObj, ...)

			if x == nil and actorObj ~= P[1] and P.api.isCoopPlayer(actorObj) and door.body then
				local a = door.body:getAngle()
				local dx, dy = actorObj.x - door.x, actorObj.y - door.y
				local side = (math.cos(a + math.pi / 2) * dx + math.sin(a + math.pi / 2) * dy) < 0 and 1 or -1

				return math.cos(a + side * math.pi / 2), math.sin(a + side * math.pi / 2)
			end

			return x, y
		end
	end
end

local DOOR_ACTIONS = { "interactDoor", "unlockDoor", "lockpickDoor", "beginDoorBash" }

local function wrapDoorClass(class)
	for _, name in ipairs(DOOR_ACTIONS) do
		local orig = rawget(class, name)

		if orig then
			class[name] = function(door, actorObj, ...)
				-- Every goon door action into the desync log ("#E npcdoor"), at most once per 2 s per goon and door: a goon
				-- stuck at a door for ages (playtest 3) shows up as the same pair over and over.
				if type(actorObj) == "table" and actorObj.NPC and door.getID and door:getID() and actorObj.getID and online() then
					own.noteDoorAct(door, actorObj) -- the referee's sticky doors: a goon using it, not just passing
					sw.npcDoorLog = sw.npcDoorLog or {}
					local key = actorObj:getID() .. ">" .. door:getID()
					local now = love.timer.getTime()

					if now - (sw.npcDoorLog[key] or 0) > 2 and COOP.net.syncLog and COOP.net.syncLog.event then
						sw.npcDoorLog[key] = now
						COOP.net.syncLog.event(string.format("npcdoor %s %s %s goonMine=%s doorOwner=P%s opened=%s touchers=%d",
							actorObj:getID(), door:getID(), name, tostring(own.isMine(actorObj)), tostring(own.owner[door:getID()]),
							tostring(door.opened), #(door.touchers or {})))
					end
				end

				-- An NPC this machine runs, at a door another machine owns (goon.openDoor / bashDoor): the door's owner
				-- performs it with its puppet of that NPC. Here it still runs (the goon walks on, collision with the door
				-- off); the door itself moves in the owner's stream.
				if not sw.inDact and online() and type(actorObj) == "table" and actorObj.NPC and not P.api.isCoopPlayer(actorObj)
					and door.getID and door:getID() and own.isMine(actorObj) and own.isPuppet(door) then
					session.send({ t = "dact", id = door:getID(), m = name, npc = own.ref(actorObj) }, true)
				end

				-- A puppet NPC at a puppet door: both run elsewhere and the door's owner moves the door in its stream.
				-- Opening it here too swung this copy its own way (~100 degrees off for a second under lag). The goon
				-- still gets "opened" so it walks through.
				if name == "interactDoor" and not sw.inDact and online() and type(actorObj) == "table" and actorObj.NPC
					and not P.api.isCoopPlayer(actorObj) and not own.isMine(actorObj) and own.isPuppet(door) then
					if door.playInteractSound then
						door:playInteractSound()
					end

					return true
				end

				-- sw.inDact: a subclass override calling its base class sends once.
				if sw.inDact or sw.sendingInt or context.inSwap() or actorObj ~= P[1] or actorObj ~= game.playerActor
					or not online() or not (door.getID and door:getID()) then
					return orig(door, actorObj, ...)
				end

				own.claim(door, true) -- acting on it (key, unlock, lockpick, kick): ours from now on, the host confirms
				session.send({ t = "dact", id = door:getID(), m = name }, true)
				sw.inDact = true
				local r = { pcall(orig, door, actorObj, ...) }
				sw.inDact = false

				if not r[1] then
					error(r[2], 0)
				end

				return unpack(r, 2)
			end
		end
	end

	-- A puppet door's own code doesn't move it: NPC puppets touching a door opened it (attemptMakeDoorMove) and the
	-- auto-close (startClosing) shut doors kept open elsewhere, 1-2.5 s open on one screen and shut on the other
	-- (2026-10-08 log). This machine's own player pushing it claims it instead.
	local origMove, origClose = rawget(class, "attemptMakeDoorMove"), rawget(class, "startClosing")

	if origMove then
		class.attemptMakeDoorMove = function(door, ...)
			if puppet(door) then
				if not sw.touchedBy(door, P[1]) then
					return
				end

				own.claim(door)
			end

			return origMove(door, ...)
		end
	end

	if origClose then
		class.startClosing = function(door, ...)
			if puppet(door) then
				return
			end

			return origClose(door, ...)
		end
	end

	-- Damage: the door's owner applies it (its stream carries health and a shot lock). A bullet or blast decides
	-- like every hit (coop/net/hits.lua): the shooter's world, sent to the owner.
	for _, name in ipairs({ "takeDoorDamage", "takeLockDamage" }) do
		local orig = rawget(class, name)

		if orig then
			class[name] = function(door, ...)
				if puppet(door) and not sw.applyingDamage then
					return
				end

				return orig(door, ...)
			end
		end
	end

	-- A door shot or bashed to pieces is removed from its owner's world and stops streaming: viewers kept a whole
	-- door there (and its owner the gap). The owner's break is sent as "dbreak" and played everywhere.
	--   dbreak (reliable, relayed): { id }
	local origBreak = rawget(class, "onBreak")

	if origBreak then
		class.onBreak = function(door, ...)
			if puppet(door) and not sw.applyingDamage and not sw.applyingBreak then
				return
			end

			-- Also a teammate's hit applied here (hits.lua runs it under applyingDamage): ours, so ours to announce.
			if online() and not sw.applyingBreak and own.isMine(door) and door.getID and door:getID() then
				session.send({ t = "dbreak", id = door:getID() }, true)
			end

			return origBreak(door, ...)
		end
	end

	local origBullet = rawget(class, "onHitBullet")

	if origBullet and rawget(class, "takeDoorDamage") then
		class.onHitBullet = function(door, bullet, pos, ...)
			local att = bullet and bullet.getFirer and bullet:getFirer()
			local what = COOP.net.hits.decide(door, nil, att)

			if what == "apply" then
				return origBullet(door, bullet, pos, ...)
			end

			-- The impact effects still play here. The wrapped class's parent, not the door's: on a subclass (keycard,
			-- garage door) door.baseClass is this class, whose onHitBullet is this wrapper (stack overflow, 2026-10-26).
			local base = class.baseClass and class.baseClass.onHitBullet

			if base then
				COOP.log.guard("door hit effects", base, door, bullet, pos, ...)
			end

			if what == "send" and door.getID and door:getID() then
				local lock = false

				if not door.lockBroken and door.lockOffset and pos and door.body then
					local a = door.body:getAngle()
					local lx, ly = door.x + door.lockOffset * math.cos(a), door.y + door.lockOffset * math.sin(a)

					lock = math.sqrt((lx - pos.x) ^ 2 + (ly - pos.y) ^ 2) <= (door.lockDamageDistance or 0)
				end

				session.send({ t = "hit", id = door:getID(), door = "bullet", dmg = bullet:getDamage(), lock = lock }, true)
			end
		end
	end

	local origBlast = rawget(class, "onHitExplosion")

	if origBlast and rawget(class, "takeDoorDamage") then
		class.onHitExplosion = function(door, blast, dmg, ...)
			local att = blast and blast.getThrower and blast:getThrower()
			local what = COOP.net.hits.decide(door, nil, att)

			if what == "apply" then
				return origBlast(door, blast, dmg, ...)
			elseif what == "send" and door.getID and door:getID() then
				session.send({ t = "hit", id = door:getID(), door = "blast", dmg = (dmg or 0) * 2 }, true)
			end
		end
	end
end

for _, class in pairs(G.objects.registeredByID) do
	if type(class) == "table" then
		wrapDoorClass(class)
	end
end

session.on("dact", function(msg)
	local door = game.getObjectByID(msg.id)

	-- An NPC's door action from its owner's machine: only the door's owner performs it.
	if msg.npc then
		local npc = own.deref(msg.npc)

		if npc and not npc.dead and door and door[msg.m] and own.isMine(door) then
			sw.inDact = true
			COOP.log.guard("npc door action " .. tostring(msg.m), door[msg.m], door, npc)
			sw.inDact = false
		end

		return
	end

	local r = P.api.actorFor(msg.n)

	if not r or r.dead or not door or not door[msg.m] then
		return
	end

	local done

	-- Performed only where the door is simulated (its owner): on a puppet door the replay started the door's own swing
	-- toward a target it worked out itself, sometimes the long way round, until the owner's state arrived a round trip
	-- later (a full extra turn at 200 ms, redo_doors under a simulated network). The owner's stream shows the move.
	-- The "tried a locked door" event objectives listen for still fires below.
	-- The actor claims the door before sending, so this is the usual case: its copy here still shows the action, as
	-- animation only (the door's own code would move or unlock a door the owner simulates). Lockpicking is the
	-- owner's streamed state, worn by the copy in sync_players (doorPose); the door is kept for its draw offset.
	if own.isPuppet(door) then
		context.run(r, inputService.INPUT_TYPES.KEYBOARD, function()
			if msg.m == "interactDoor" or msg.m == "unlockDoor" then
				r:goToInteractAnimation()
			elseif msg.m == "beginDoorBash" then
				-- door.beginDoorBash's legs kick and player_bashing_door's torso loop, for that state's length,
				-- without the state (it bashes the door when its timer runs out).
				r:setAnimation(G.avatar.ANIM_KICK_DOOR, 1.6, G.tdas.ANIMATION_TYPES.PLAYONCE, true)
				r:getAvatar():setAnimation(G.playerActor.ANIM_KICK_TORSO, 1, G.tdas.ANIMATION_TYPES.LOOP)
				r.coopKickT = 0.5
			elseif msg.m == "lockpickDoor" then
				r.coopPickDoor = door
			end
		end)

		if msg.m ~= "beginDoorBash" and game.playerActor then
			events:fire(objectSelector.EVENTS.OBJECT_INTERACTED, door, game.playerActor)
		end

		return
	end

	context.run(r, inputService.INPUT_TYPES.KEYBOARD, function()
		local can = ({ interactDoor = door.getCanOpen, unlockDoor = door.getCanUnlockDoor,
			lockpickDoor = door.getCanLockpick, beginDoorBash = door.getCanBash })[msg.m]

		-- interactDoor on a locked door is the "it's locked" try that story objectives wait for: always replayed.
		if not can or can(door, r) or msg.m == "interactDoor" then
			door[msg.m](door, r)
			done = true
		elseif COOP.DEBUG then
			COOP.log.info("dact " .. msg.id .. " " .. msg.m .. ": not possible here")
		end
	end)

	-- Objectives count interactions of this machine's own player only (OBJECT_INTERACTED), like the "int"
	-- replays above: a joiner trying a locked door with the door key moved only its own quest on ("get the key")
	-- and the host could never pick that key up (2026-10-07). Fired as this machine's player, outside the swap.
	if done and game.playerActor and msg.m ~= "beginDoorBash" then
		events:fire(objectSelector.EVENTS.OBJECT_INTERACTED, door, game.playerActor)
	end
end)

session.on("int", function(msg)
	local r = P.api.actorFor(msg.n)
	-- A tagged gun is found by its tag only: the same ID here can be a different gun.
	local obj

	if msg.wid then
		obj = COOP.net.players.findDropped(msg.wid)
	else
		obj = game.getObjectByID(msg.id)
	end

	if not r or r.dead or not obj or not obj.getInteractOptions then
		return
	end

	local done
	-- The player passed the facing check (breaker boxes) on its own screen; its copy here stands a little
	-- differently, and the flip failed on this side.
	local ownAngleCheck = rawget(obj, "isAngleValid")

	if obj.isAngleValid then
		obj.isAngleValid = function()
			return true
		end
	end

	context.run(r, CONTROLLER, function()
		-- The option by its ID (fixed per class), from a list built for the copy now: the cached list is whatever
		-- this screen's player last saw, and its index pointed at another option or none (a box unlocked while this
		-- screen's player was away still listed only "Pick lock", so a replayed flip started a lockpick on the copy).
		local options = obj:getInteractOptions(r, true).options
		local option = options[msg.opt or 1]

		if msg.ok or msg.oid then
			option = nil

			for _, o in ipairs(options) do
				if (msg.ok and optionKey(obj, o) == msg.ok) or (not msg.ok and o.id == msg.oid) then
					option = o
				end
			end
		end

		-- A mod's option this machine doesn't have (the other player has dualwield, this one doesn't): its gun pickup
		-- still takes the gun off this floor, or it stays here as a second copy.
		if not option and msg.ok and msg.ok:sub(1, 1) ~= "v" and obj.class == "dropped_weapon" then
			obj:remove()
			done = true
		end
		local ok = option and (not option.actionCheck or option.actionCheck(obj, r))

		if ok then
			option.interact(obj, r)
			obj:postInteract(r)
			done = true
		end

		if COOP.DEBUG then
			COOP.log.info(string.format("int %s opt=%s -> %s, state %s", msg.id, tostring(msg.opt), option and (ok and "done" or "check failed") or "no option", tostring(r.state and r.state.id)))
		end
	end)

	obj.isAngleValid = ownAngleCheck

	-- Mission objectives (put on the balaclava, eat the pizza) listen for this event and count only the local
	-- player, then start their cutscene. A teammate's replay never fired it, so the host's story stalled when a
	-- joiner did it (softlock). Fired as this machine's own player, outside the swap: whoever does it, the
	-- story moves on everywhere. ponytail: also cancels this player's reload, like its own interaction would.
	-- Not for gun pickups: no objective is one, and the game's receivers index the gun the pickup just took.
	-- Tagged keycards still count (a story can wait on one); tagged guns and knives don't.
	if done and game.playerActor and obj.class ~= "dropped_weapon" and obj.class ~= "throwing_knife" then
		events:fire(objectSelector.EVENTS.OBJECT_INTERACTED, obj, game.playerActor)
	end
end)

-- Security cameras ---------------------------------------------------------------------------------------
-- They sweep on their own timer, so each world's copy drifted out of phase (seen 5 of 6 after 45 s). The
-- host sends their movement state (the fields the game saves for them) every CAM_RATE seconds.
--   cams (unreliable, host -> client): { l = { {id, angle, turn dir, turn time, disrupted, broken}, ... } }
sw.CAM_RATE = 1
sw.camTimer = 0

-- A grenade that breaks a smoke detector calls every security_monitor:onSmokeDetectorTriggered. The game does
-- `interactor:getState():onSecuritySmokeDetector(...)` when interactor is set. A goon can still be the
-- interactor with no state (left / mid hand-off / puppet), which crashed on map8 (9537:94, 2026-10-23).
-- Same pattern on fire alarms. Skip that booth and try the next.
do
	local mon = G.objects.registeredByID.security_monitor

	if mon then
		local function guard(method, notify)
			local orig = mon[method]

			if not orig then
				return
			end

			mon[method] = function(self, src)
				local who = self.interactor

				if not who then
					return false
				end

				local st = who.getState and who:getState()

				if not (st and st[notify]) then
					return false
				end

				st[notify](st, src)

				return true
			end
		end

		guard("onSmokeDetectorTriggered", "onSecuritySmokeDetector")
		guard("onFireAlarmTriggered", "onSecurityFireAlarm")
	end
end

local function securityCameras()
	if sw.camWorld ~= game.worldObject then
		sw.camWorld, sw.cams = game.worldObject, {}

		for _, o in ipairs(game.worldObject.objects or {}) do
			if o.class == "security_camera" and o.getID and o:getID() then
				sw.cams[#sw.cams + 1] = o
			end
		end
	end

	return sw.cams
end

local function sendCameras(dt)
	sw.camTimer = sw.camTimer - dt

	if sw.camTimer > 0 then
		return
	end

	sw.camTimer = sw.CAM_RATE

	local list = {}

	for _, c in ipairs(securityCameras()) do
		if c:isValid() and own.isMine(c) then
			list[#list + 1] = { c:getID(), c.curViewAng, c.turnDir, c.turnTime, c.disrupted and true or false, c.broken and true or false,
				own.genOf(c:getID()) }
		end
	end

	if #list > 0 then
		session.send({ t = "cams", l = list }, false)
	end
end

-- A camera breaks in its owner's world. Broken by a shot or melee decided elsewhere (coop/net/hits.lua), the owner
-- hears it as "cambreak"; a puppet camera never breaks on its own (its owner's stream says when).
--   cambreak (reliable, relayed): { id }
local applyingCam = false

for _, class in pairs(G.objects.registeredByID) do
	local orig = type(class) == "table" and rawget(class, "breakCam")

	if orig then
		class.breakCam = function(cam, by, silent, ...)
			if applyingCam or not online() or not (cam.getID and cam:getID()) then
				return orig(cam, by, silent, ...)
			end

			local what = COOP.net.hits.decide(cam, nil, by)

			if what == "send" and not cam.broken then
				session.send({ t = "cambreak", id = cam:getID() }, true)
			end

			if what == "apply" then
				return orig(cam, by, silent, ...)
			end
		end
	end
end

-- The loadout menu belongs to this screen. Opened from inside a teammate's replay it came up in controller
-- layout (replays run with the controller input type); it is built with this screen's player and input.
do
	local lsm = G.loadoutSelectionMenu
	local origCreate = lsm and lsm.createLoadoutMenu

	if origCreate then
		lsm.createLoadoutMenu = function(...)
			if context.inSwap() then
				COOP.log.info("loadout menu opened during a teammate replay: built for this screen")

				return context.asScreen(origCreate, ...)
			end

			return origCreate(...)
		end
	end
end

-- Lamps: one broken on any machine (shot, melee) breaks on all; a replayed shot can miss elsewhere. The
-- sender's resulting on/off goes along so every copy ends up the same.
--   lamp (reliable, relayed): { id, on = enabled after the break }
local applyingLamp = false

for _, class in pairs(G.objects.registeredByID) do
	local orig = type(class) == "table" and rawget(class, "breakLamp")

	if orig then
		class.breakLamp = function(lamp, ...)
			local was = lamp:getBroken()
			local r = { pcall(orig, lamp, ...) }

			if not r[1] then
				error(r[2], 0)
			end

			if not applyingLamp and not was and lamp:getBroken() and online() and lamp.getID and lamp:getID() then
				session.send({ t = "lamp", id = lamp:getID(), on = lamp:getEnabled() }, true)
			end

			return unpack(r, 2)
		end
	end
end

session.on("lamp", function(msg)
	local lamp = game.getObjectByID(msg.id)

	if lamp and lamp.breakLamp and not lamp:getBroken() then
		applyingLamp = true
		-- Quietly: its NPC alert needs who broke it (nil crashed halfway, the lamp kept its sprite and light); the
		-- host's NPCs already react to the real break.
		COOP.log.guard("lamp broken by teammate", lamp.breakLamp, lamp, nil, true)
		applyingLamp = false

		if msg.on ~= nil and lamp:getEnabled() ~= msg.on then
			COOP.log.guard("lamp light", lamp.setEnabled, lamp, msg.on)
		end
	end
end)

session.on("cambreak", function(msg)
	local c = game.getObjectByID(msg.id)

	if c and c.breakCam and not c.broken and own.isMine(c) then
		applyingCam = true
		COOP.log.guard("camera broken by friend", c.breakCam, c, P.api.actorFor(msg.n)) -- noise as if their player broke it
		applyingCam = false
	end
end)

session.on("cams", function(msg)
	if not online() then
		return
	end

	for _, s in ipairs(msg.l) do
		local c = game.getObjectByID(s[1])

		own.sawState(s[1], msg.n, s[7])

		if c and c.class == "security_camera" and c:isValid() and own.accept(s[1], msg.n, s[7]) then
			COOP.log.guard("camera state", function()
				-- breakCam, not setBroken: it also turns the light off. Setting only the flag made the camera
				-- ignore this side's own hits afterwards (breakCam returns early when broken), so it never broke.
				if s[6] then
					if not c.broken then
						applyingCam = true
						c:breakCam(nil, true)
						applyingCam = false
					end

					-- A copy already flagged broken some other way kept its light on (breakCam returned early);
					-- and moving a dead camera re-aims its light buffer.
					if c.lightBuffer then
						c:disableLight()
						c:disableLightSoft()
					end

					return
				elseif c.broken then
					return -- broken here, its owner hasn't heard yet: leave it dead
				end

				c:loadCamMoveData({ curViewAng = s[2], turnDir = s[3], turnTime = s[4] })

				if (c.disrupted and true or false) ~= s[5] then
					c:setDisrupted(s[5])
				end
			end)
		end
	end
end)

-- Disruptor (EMP gun): a shot disrupts the object under the shooter's cursor (playerActor.aimObj). A copy of a
-- teammate aims with this screen's aim data, so its replayed shot disrupted the wrong thing or nothing: a
-- joiner's EMP never reached the host's lights and cameras. The shooter names the object; replayed shots
-- disrupt nothing.
--   disrupt (reliable, relayed): { id }
do
	local disruptor = G.weapons and G.weapons.registeredByID and G.weapons.registeredByID.disruptor
	local origFire = disruptor and rawget(disruptor, "fire")

	if origFire then
		disruptor.fire = function(w, ...)
			local owner = w.owner
			local copy = online() and owner ~= P[1] and P.api.isCoopPlayer(owner)
			local obj = owner and owner.aimObj

			if copy then
				owner.aimObj = nil
			end

			local r = { pcall(origFire, w, ...) }

			if copy then
				owner.aimObj = obj
			elseif online() and owner == P[1] and obj and obj.DISRUPTABLE and not P.api.isCoopPlayer(obj)
				and obj.getID and obj:getID() then
				session.send({ t = "disrupt", id = obj:getID() }, true)
			end

			if not r[1] then
				error(r[2], 0)
			end

			return unpack(r, 2)
		end
	end
end

session.on("disrupt", function(msg)
	local obj = game.getObjectByID(msg.id)

	-- No weapon argument: a breaker box answers the disruptor with a line for the shooter's screen only.
	if obj and obj.DISRUPTABLE and obj.disrupt then
		COOP.log.guard("disrupted by teammate", obj.disrupt, obj)
	end
end)

-- Breaker boxes: power, lock and broken are one state, decided once where it changes and applied everywhere.
-- Replays decided it on every screen before, and failed there: a replayed flip failed its angle check (the copy
-- stands a bit differently), a teammate's copy lockpicks at its own speed and was stood up as "stuck" when its
-- owner finished first, a replayed shot missed, goons flip boxes back on only in their own world. And only power
-- was streamed: a box unlocked or shot on one screen stayed locked or whole on the other (>75% of playtests).
-- Now teammates' copies and puppet goons never change a box; the world where it changed says so:
--   boxset (reliable, relayed): { id, p = powered, k = locked, b = broken } this machine's player flipped, picked or
--         shot it, or a goon simulated here flipped it. Everyone applies it (its owner too, which then streams it).
--   boxes (unreliable, relayed, every CAM_RATE): { l = { {id, powered, gen, locked, broken}, ... } } each owner's
--         boxes (late joiners, resets, a lost boxset); viewers follow a difference they see twice in a row (a
--         boxset of their own is still on its way for the first one).
local applyingBox = false

local function breakerBoxes()
	if sw.boxWorld ~= game.worldObject then
		sw.boxWorld, sw.boxes, sw.boxMiss = game.worldObject, {}, {}

		for _, o in ipairs(game.worldObject.objects or {}) do
			if o.class == "breaker_box" and o.getID and o:getID() then
				sw.boxes[#sw.boxes + 1] = o
			end
		end
	end

	return sw.boxes
end

local function boxState(b)
	return b.powered and true or false, b.locked and true or false, b.broken and true or false
end

local function sendBox(b)
	if applyingBox or not online() or own.loading() or not (b.getID and b:getID()) then
		return
	end

	local p, k, br = boxState(b)

	session.send({ t = "boxset", id = b:getID(), p = p, k = k, b = br }, true)
end

-- Through the game's own calls: lights, switch sprite, sparks.
local function applyBox(b, p, k, br)
	applyingBox = true
	COOP.log.guard("breaker box state", function()
		if br and not b.broken then
			b:breakTaze()
		elseif not br then
			b.broken = nil -- a reset world
		end

		b:setLocked(k)

		if not b.useless and (b.powered and true or false) ~= p then
			if p then
				b:flipOn()
			else
				b:flipOff()
			end
		end
	end)
	applyingBox = false
end

local boxClass = G.objects.registeredByID.breaker_box

if boxClass then
	for _, name in ipairs({ "flipOn", "flipOff" }) do
		local orig = rawget(boxClass, name)

		boxClass[name] = function(b, by, ...)
			if applyingBox or not online() then
				return orig(b, by, ...)
			end

			-- A teammate's copy (int replay) or a goon run elsewhere: its own world flips it and sends boxset.
			-- flipSwitch still plays the copy's interact animation.
			if type(by) == "table" and not own.simulatesHere(by) then
				return
			end

			local r = { pcall(orig, b, by, ...) }

			if not r[1] then
				error(r[2], 0)
			end

			sendBox(b)

			return unpack(r, 2)
		end
	end

	-- The shooter's world decides (coop/net/hits.lua): a teammate's replayed bullet here only stops at the box.
	local origHit = rawget(boxClass, "onHitBullet")

	boxClass.onHitBullet = function(b, bullet, ...)
		local att = bullet and bullet.getFirer and bullet:getFirer()

		if online() and not applyingBox and not b.broken and COOP.net.hits.decide(b, nil, att) == "drop" then
			return false
		end

		return origHit(b, bullet, ...)
	end

	local origBreak = rawget(boxClass, "breakTaze")

	boxClass.breakTaze = function(b, ...)
		local was = b.broken
		local r = { pcall(origBreak, b, ...) }

		if not r[1] then
			error(r[2], 0)
		end

		if not was and b.broken then
			sendBox(b)
		end

		return unpack(r, 2)
	end
end

-- Lockpicked or lock broken (decomp player_lockpicking.lua:98, player_breaking_lock.lua:24): by this machine's
-- player it goes out; a teammate's copy finishing here (maybe after its owner gave up) leaves the lock as it was.
for _, id in ipairs({ "player_lockpicking", "player_breaking_lock" }) do
	local st = G.npcStates.registeredByID[id]
	local orig = st and rawget(st, "onFinishEnter")

	if orig then
		st.onFinishEnter = function(self, ...)
			local b = self.object -- cleared when the state is left
			local box = online() and b and b.class == "breaker_box"
			local locked = box and b.locked
			local r = { pcall(orig, self, ...) }

			if not r[1] then
				error(r[2], 0)
			end

			if box and self.actor == P[1] then
				sendBox(b)
			elseif box and P.api.isCoopPlayer(self.actor) then
				b.locked = locked
			end

			return unpack(r, 2)
		end
	end
end

session.on("boxset", function(msg)
	local b = online() and game.getObjectByID(msg.id)

	if b and b.class == "breaker_box" then
		applyBox(b, msg.p, msg.k, msg.b)
	end
end)

local function sendBoxes()
	local list = {}

	for _, b in ipairs(breakerBoxes()) do
		if b._isValid ~= false and own.isMine(b) then
			local p, k, br = boxState(b)

			list[#list + 1] = { b:getID(), p, own.genOf(b:getID()), k, br }
		end
	end

	if #list > 0 then
		session.send({ t = "boxes", l = list }, false)
	end
end

session.on("boxes", function(msg)
	if not online() then
		return
	end

	breakerBoxes()

	for _, s in ipairs(msg.l) do
		local b = game.getObjectByID(s[1])

		own.sawState(s[1], msg.n, s[3])

		if not own.accept(s[1], msg.n, s[3]) then
			b = nil
		end

		local p, k, br

		if b and b.class == "breaker_box" then
			p, k, br = boxState(b)
		end

		if p ~= nil and ((p ~= s[2] and not b.useless) or k ~= s[4] or br ~= s[5]) then
			sw.boxMiss[s[1]] = (sw.boxMiss[s[1]] or 0) + 1

			if sw.boxMiss[s[1]] >= 2 then
				sw.boxMiss[s[1]] = nil
				COOP.log.info(string.format("breaker box %s: power %s, locked %s, broken %s as its owner P%s",
					tostring(s[1]), tostring(s[2]), tostring(s[4]), tostring(s[5]), tostring(msg.n)))
				applyBox(b, s[2], s[4], s[5])
			end
		else
			sw.boxMiss[s[1]] = nil
		end
	end
end)

-- Walls (windows) ----------------------------------------------------------------------------------------
-- Windows are wall tiles: breaking glass (shot, melee, vaulting through) swaps the tile's wall type
-- (world.changeWall / changeWalls). Each side sends the tiles its own world changed; the other applies any
-- that differ. Both directions, so a window broken by either player breaks on both screens.
--   wall (reliable): { l = { {tile index, wall type id}, ... } }

local applyingWall = false

local function sendWalls(list)
	if not applyingWall and #list > 0 and online() and not G.loadingScreen:isActive() then
		session.send({ t = "wall", l = list }, true)
	end
end

local origChangeWall, origChangeWalls = G.world.changeWall, G.world.changeWalls

G.world.changeWall = function(self, index, id, ...)
	local r = { origChangeWall(self, index, id, ...) }

	if self == game.worldObject then
		sendWalls({ { index, id } })
	end

	return unpack(r)
end

G.world.changeWalls = function(self, wallObj, id, ...)
	-- Indexes before the real change: breakEverything clears them inside orig, and ipairs(nil) crashed
	-- when a grenade broke a wall (map8, 2026-10-23).
	local indexes = self == game.worldObject and wallObj and wallObj.getIndexes and wallObj:getIndexes()
	local r = { origChangeWalls(self, wallObj, id, ...) }

	if indexes then
		local list = {}

		for _, index in ipairs(indexes) do
			list[#list + 1] = { index, id }
		end

		sendWalls(list)
	end

	return unpack(r)
end

session.on("wall", function(msg)
	local w = game.worldObject

	if not w then
		return
	end

	local grid = w:getFloorTileGrid()

	applyingWall = true

	for _, change in ipairs(msg.l) do
		local index, id = change[1], change[2]

		if grid:getWallID(index) ~= id then
			COOP.log.guard("wall change", function()
				w:changeWall(index, id)

				local x, y = grid:indexToWorld(index)

				w:updatePathfindingGrid(x, y, x, y)
			end)
		end
	end

	applyingWall = false
end)

-- Doors ---------------------------------------------------------------------------------------------------

-- The game's own angle normalization, (-pi, pi] (engine/extramath.lua).
local truncAngle = COOP.native.G.math.truncateRadians
local angleOff = COOP.native.G.math.radianDifferenceSigned

local function doorKind(obj)
	if obj.garageAnimation then
		return "garage"
	elseif obj.class == "door_sliding" then
		return "slide"
	elseif obj.setPivot and obj.jointX then
		return "swing"
	end
end

local function allDoors()
	if sw.doorWorld ~= game.worldObject then
		sw.doorWorld = game.worldObject
		sw.doors, sw.lastDoor, sw.doorFlagAt = {}, {}, {}

		for _, obj in ipairs(game.worldObject.objects or {}) do
			if obj.body and obj.getID and obj:getID() and doorKind(obj) then
				sw.doors[#sw.doors + 1] = obj
			end
		end
	end

	return sw.doors
end

local function doorState(d)
	local s = { k = doorKind(d), lk = d.locked and true or false }

	-- "opened" for every kind: a door a viewer only saw swing kept opened=false, so its door key offered "Open"
	-- on an open door and the action toggled it the wrong way elsewhere.
	s.op = d.opened and true or false
	-- Damage is the owner's: health and a shot lock.
	s.hp = math.floor((d.doorHealth or 0) + 0.5)
	s.lb = d.lockBroken and true or false

	if s.k == "swing" then
		-- 1e-4 rad. At 0.01 a closed door (-pi) arrived 0.09 degrees past closed: opening it from one side then aimed
		-- 90.09 degrees away, which the door's setupOpening (more than 90 + 0.001 rad) turns into a close - the key
		-- did nothing, every time, on both screens (playtest 2026-10-20, door_u_46).
		s.a = math.floor(truncAngle(d.body:getAngle()) * 10000 + 0.5)
	elseif s.k == "slide" then
		s.x, s.y = d.body:getPosition()
		s.x, s.y = math.floor(s.x + 0.5), math.floor(s.y + 0.5)
	end

	return s
end

local function nearRemote(d)
	local r2 = sw.DOOR_NEAR_RANGE ^ 2

	for _, r in ipairs(P.api.remotes()) do
		if (d.x - r.x) ^ 2 + (d.y - r.y) ^ 2 < r2 then
			return true
		end
	end
end

local function sameDoor(a, b)
	return a.a == b.a and a.x == b.x and a.y == b.y and a.op == b.op and a.lk == b.lk and a.hp == b.hp and a.lb == b.lb
end

local function validDoor(d)
	return d and d.body and not d.body:isDestroyed() and d._isValid ~= false
end

-- by: the player whose action opened it elsewhere (garage doors replay the open/close as that player).
local function applyDoor(d, s, by)
	if s.k == "swing" and d.setPivot then
		-- Normalized (-pi, pi], as the door's own code does before every swing (truncateDoorAngles): an angle a full turn
		-- off made the next close swing 270 degrees instead of 90 (playtest 2026-10-14), and a puppet door that the
		-- other player's late copy spun round kept the extra turn (redo_doors at 200 ms).
		-- (A wound door, 450 vs 90, differs by more than 0.01 below and is set back to the normalized angle.)
		local a = truncAngle(s.a / 10000)

		if math.abs(d.body:getAngle() - a) > 0.01 then
			-- Cut short mid-bash, the door stayed in bash mode: its damage sensor (80 to anyone in front) stayed
			-- on for good and doors "insta-killed" people walking into them.
			if d.bashing and d.setBashing then
				d:setBashing(false)
			end

			d.moving = false
			d.angle = a
			d:setPivot(a)
		end

		-- The game closes a door toward -moveAngDir (the direction of its own last swing), never from where the door
		-- is: a copy only set open by the stream kept an old/nil direction and closed the long way round (the 270
		-- degree doors). The open side is the sign of the offset from closed. Not mid-swing: that would reverse it.
		local off = angleOff(a, math.rad(d.closedRotation or 0))

		if not d.moving and math.abs(off) > 0.01 then
			d.moveAngDir = off > 0 and 1 or -1
		end
	elseif s.k == "slide" then
		local x, y = d.body:getPosition()

		if math.abs(x - s.x) > 1 or math.abs(y - s.y) > 1 then
			d.body:setPosition(s.x, s.y)
			d:setPos(s.x, s.y)
		end
	elseif s.k == "garage" and (d.opened and true or false) ~= s.op and d.interact
		and love.timer.getTime() >= (d.coopGarageUntil or 0) then
		-- Once, then time to finish: every packet during the open/close animation (opened flips at its end) played it
		-- again, reversing the door back and forth (one stayed wrong for 27.7 s, playtest 2026-10-14).
		d.coopGarageUntil = love.timer.getTime() + 3
		-- Opened in its owner's world (by a player or an NPC); play the same open/close here.
		by = by or P.api.remotes()[1] or P[1]

		if by then
			context.run(by, CONTROLLER, d.interact, d, by)
		end
	end

	if s.k ~= "garage" then
		d.opened = s.op
		-- Following its owner it isn't on its way anywhere of its own (a stale "closing" swung it back right after).
		d.closing = false
	end

	if (d.locked and true or false) ~= s.lk and d.setLocked then
		d:setLocked(s.lk)
	end

	-- The owner's damage, through the door's own code (it breaks, splinters and drops its lock the same way).
	if s.hp then
		sw.applyingDamage = true

		if s.hp < (d.doorHealth or 0) and d.takeDoorDamage then
			-- Never breaks it here: only the owner's break does ("dbreak"). A door the owner's goon was bashing as it hit
			-- 0 stays standing there (the game breaks no door mid-bash), and this copy broke at once: standing at -33 on
			-- one screen, gone on the other (playtest 2026-10-20, then still apart after a team-wipe reset).
			local wasBashing = d.bashing

			d.bashing = true
			COOP.log.guard("door damage", d.takeDoorDamage, d, d.doorHealth - s.hp)
			d.bashing = wasBashing
		end

		if s.lb and not d.lockBroken and d.breakLock then
			COOP.log.guard("door lock", d.breakLock, d)
		elseif s.lb == false and d.lockBroken then
			-- Whole again where its owner has it whole: a restart left joiners' doors unlocked with a broken lock while
			-- the level starts them locked (playtest 2026-10-14). Same lock health back, then the owner's lock state.
			d.lockBroken = false
			d.lockHealth = math.max(d.lockHealth or 0, 100) -- every door starts at 100 (door.lua init)

			if d.setLocked then
				d:setLocked(s.lk)
			end
		end

		sw.applyingDamage = false
	end
end

local function touchedBy(d, p)
	for _, a in pairs(d.touchers or {}) do
		if a == p then
			return true
		end
	end
end

sw.touchedBy = touchedBy

own.register("door", {
	list = function()
		return game.worldObject and allDoors() or {}
	end,
	match = function(e)
		return doorKind(e) ~= nil and e.body ~= nil
	end,
	reach = true,
	save = doorState,
	load = function(d, s)
		if validDoor(d) then
			applyDoor(d, s)
			sw.known[d] = s
		end
	end,
})

own.register("camera", {
	list = function()
		return game.worldObject and securityCameras() or {}
	end,
	match = function(e)
		return e.class == "security_camera"
	end,
	byBody = true,
})

own.register("box", {
	list = function()
		return game.worldObject and breakerBoxes() or {}
	end,
	match = function(e)
		return e.class == "breaker_box"
	end,
	reach = true,
})

-- full: every owned door; near: also the unchanged ones close to another player.
local function sendDoors(full, near)
	local list = {}
	local t = love.timer.getTime()

	for _, d in ipairs(allDoors()) do
		if validDoor(d) and own.isMine(d) then
			local s = doorState(d)
			local prev = sw.lastDoor[d]

			s.g = own.genOf(d:getID())

			if prev and (prev.op ~= s.op or prev.lk ~= s.lk or prev.lb ~= s.lb or prev.g ~= s.g) then
				sw.doorFlagAt[d] = t
			end

			local settling = t - (sw.doorFlagAt[d] or -math.huge) < sw.DOOR_SETTLE

			-- Also this machine's own last word on it: after a hand-off away, watchPuppetDoors puts a puppet back to
			-- sw.known, which still held whatever another owner sent before this machine took the door, and snapped it
			-- to that old angle first (a door "swinging the wrong way": 90 -> 0 -> 180).
			sw.known[d] = s

			if full or not prev or not sameDoor(prev, s) or prev.g ~= s.g or (near and (settling or nearRemote(d))) then
				sw.lastDoor[d] = s
				s.id = d:getID()
				list[#list + 1] = s
			end
		else
			sw.lastDoor[d] = nil
		end
	end

	if #list > 0 then
		session.send({ t = "doors", l = list }, false)
	end
end

session.on("dbreak", function(msg)
	local d = game.getObjectByID(msg.id)

	if d and d.onBreak and d._isValid ~= false then
		sw.applyingBreak = true
		COOP.log.guard("door broken by its owner", d.onBreak, d)
		sw.applyingBreak = false
	end
end)

session.on("doors", function(msg)
	if not online() then
		return
	end

	for _, s in ipairs(msg.l) do
		local d = game.getObjectByID(s.id)

		own.sawState(s.id, msg.n, s.g)

		if validDoor(d) and own.accept(s.id, msg.n, s.g) then
			applyDoor(d, s, P.api.actorFor(msg.n))
			sw.known[d] = s
		end
	end
end)

-- Puppet doors: this machine's own player pushing one claims it (its push moves it right away). A puppet door's
-- local code still flips flags it doesn't move (closing, opened=false) and the owner's stream only re-sends
-- changes: open on one screen, "closed" on the other for up to 3 s (door_u_9, 2026-10-08). Back to the owner's
-- last state at once.
local function watchPuppetDoors()
	local p = P[1]

	for _, d in ipairs(allDoors()) do
		if validDoor(d) and own.isPuppet(d) then
			if p and not p.dead and touchedBy(d, p) then
				own.claim(d)
			else
				local k = sw.known[d]

				if k and k.k ~= "garage" and ((d.opened and true or false) ~= k.op or (d.locked and true or false) ~= k.lk) then
					applyDoor(d, k)
				end
			end
		end
	end
end

-- Client rules --------------------------------------------------------------------------------------------

local origFinish = G.game.finishLevel

G.game.finishLevel = function(...)
	if isClient() then
		return
	end

	local sp = COOP.net.players
	local me, snap = P[1], sp.ownDownCarry
	local wasDown = me and me.dead and snap and not (G.PVP and G.PVP.match)

	if session.isHost() and session.ready() then
		COOP.log.guard("joiners down at the level end", sp.noteEndCarries)
	end

	-- Everyone leaves the level alive: the next level is built from the primary's data, which must be P1's.
	COOP.players.api.reviveAll()

	-- Up with the gear it went down with, not what bleeding out left (the playthrough's last level loadout is taken
	-- from it further on).
	if wasDown and not me.dead then
		COOP.log.info("down at the level end: back up with the gear from when we went down")
		context.run(me, nil, function()
			me:removeWeapons()
			me:clearAmmo()
			me:loadInterLevelData(snap)
		end)
	end

	return origFinish(...)
end

local origSave = G.game.save

-- A client save runs the game's whole save flow (beginSaving took the input handler and set savingGame;
-- game.save gives them back) but never reaches the disk: saves are the host's.
G.game.save = function(...)
	if not isClient() then
		-- The save itself only holds the host's player: every joiner is kept as a record (into the file through
		-- the save hook, coop/net/sync_players.lua), which a reload or quickload gives back.
		if session.isHost() then
			COOP.log.guard("joiner records", COOP.net.players.takeRecords)
		end

		return origSave(...)
	end

	local channel = G.game.GAME_SAVE_IN_CHANNEL

	G.game.GAME_SAVE_IN_CHANNEL = { push = function() end }

	-- Nor does it move this joiner's reset checkpoint (world:save stores it): only the host's "checkpoint" does
	-- (snapshot.lua), at the moment the host saved. A joiner's own save (a cutscene's save-on-finish ending later
	-- here, the level-start save, the pause menu) stored a later world than the host's, and the next reset then came
	-- out different: "player 2's world differs (3315/... vs 3315/...)" and a full snapshot (playtest 2026-10-26).
	local w = game.worldObject
	local ownSave = w and rawget(w, "save")

	if w then
		w.save = function(self)
			return self.saveData or {}
		end
	end

	local ok, err = pcall(origSave, ...)

	if w then
		w.save = ownSave
	end

	G.game.GAME_SAVE_IN_CHANNEL = channel

	if not ok then
		COOP.log.error("client save flow: " .. tostring(err))
	end
end

local worldClass = G.world

if worldClass and worldClass.beginReset then
	local origReset = worldClass.beginReset

	worldClass.beginReset = function(self, ...)
		if isClient() and not sw.hostReset then
			COOP.log.info("waiting for the host to reset")

			-- A joiner's R / Restart level did nothing, silently.
			if love.timer.getTime() - (sw.resetToastAt or -10) > 5 then
				sw.resetToastAt = love.timer.getTime()
				COOP.notify("Only the host can restart", 3)
			end

			return
		end

		return origReset(self, ...)
	end
end

-- The game's loading coroutine (game.load / loadMap) is still building a world.
local function loadRunning()
	local co = G.loadingScreen and G.loadingScreen.loadingCoroutine

	return co ~= nil and coroutine.status(co) ~= "dead"
end

session.onState(function(state)
	-- Nothing from the old session may play in the next one (a rejoin): cutscene or skip still pending.
	if state == "offline" then
		sw.pendingCs, sw.pendingCsPos, sw.pendingSkip = nil, nil, nil
	end

	-- The host left mid-level: its world is gone, so the client's copy is meaningless.
	if state == "offline" and game.worldObject and G.game.quitToMainMenu and sw.wasClientInLevel then
		sw.wasClientInLevel = false

		-- Kicked / denied / timed out already has its own toast from session ("Kicked by the host").
		-- Reconnecting or following a new host (session.retry) has its own.
		if not (session.REASONS and session.REASONS[session.stateReason]) and not session.retry then
			COOP.notify("The host left the game", 6)
		end

		-- Mid-load, quitting tore the half-built world down under the loading coroutine (envLight nil, then
		-- worldObject/tiles nil when it resumed): leaving or losing the host while its world loaded broke every
		-- later join until a restart. Quit once that load is done.
		if loadRunning() then
			sw.quitAfterLoad = true
		else
			G.game.quitToMainMenu()
		end
	end
end)

table.insert(COOP.frameFns, function()
	if sw.quitAfterLoad and not loadRunning() then
		sw.quitAfterLoad = nil

		-- Already joined someone again: that session's world replaces this one anyway.
		if not session.role and game.worldObject then
			G.game.quitToMainMenu()
		end
	end

	if sw.menuAfterLoad and not loadRunning() then
		sw.menuAfterLoad = nil

		if game.worldObject then
			sw.hostSentMenu = true
			G.game.quitToMainMenu()
		end
	end
end)

-- Back to the main menu: a joiner leaves the session (it used to stay in a world nobody synced); the host takes
-- everyone with it, and they stay connected for whatever it loads next.
do
	local origQuit = G.game.quitToMainMenu

	local function quit(...)
		sw.hostSentMenu, sw.introPick, sw.introAt, sw.pickWait, sw.hostDay = nil, nil, nil, nil, nil

		return origQuit(...)
	end

	G.game.quitToMainMenu = function(...)
		if session.role == "host" then
			session.send({ t = "tomenu" }, true)
		elseif session.role == "client" and not sw.hostSentMenu then
			sw.wasClientInLevel = false -- or the offline handler quits a second time with "The host left"
			session.leave("left")
		end

		-- Quitting under a running load removed the world the loading coroutine then resumed into (crash:
		-- worldObject nil in game.load). Leave now, quit when the load is done.
		if loadRunning() then
			sw.deferQuit = session.role or "none"

			return
		end

		return quit(...)
	end

	table.insert(COOP.frameFns, function()
		local was = sw.deferQuit

		if not was or loadRunning() then
			return
		end

		sw.deferQuit = nil

		-- A joiner that already joined again keeps that session's world (it replaces this one anyway).
		if game.worldObject and (was == "host") == (session.role == "host") and (was == "host" or not session.role) then
			quit()
		end
	end)
end

-- The level-start title card (level_intro_state) clears the screen to grey and draws only the GUI; it goes away,
-- and game logic starts, when its text fades out. Online that fade sometimes never came (a joiner, a PVP rejoin):
-- a grey screen with the HUD on top for the rest of the level. The time-of-day picker uses the same state and
-- waits on the player, so it is left alone.
do
	local origStart, origPick = G.game.startLevelIntroStates, G.game.createEntryTimeSelection

	G.game.startLevelIntroStates = function(...)
		sw.introAt = love.timer.getTime()

		return origStart(...)
	end

	-- Time of day: the pick decides the lighting, which goons are there at all (world.onEntryTimeSelected removes the
	-- ones absent at that time) and their patrol routes. Both sides loaded the level alongside and each got its own
	-- picker: a joiner picking night next to a daytime host kept goons the host doesn't have. The host's pick counts:
	--   daytime (reliable, host -> all): { d }  sent as the host's world applies it (picker or carried over)
	-- A joiner gets no picker; it waits (still in the intro state) and applies the host's pick through the game's own
	-- path. Its carried-over time takes the host's too.
	local PICK_TEXT = "Waiting for the host to choose the time of entry"

	G.game.createEntryTimeSelection = function(...)
		sw.introPick = true

		if isClient() then
			sw.pickWait = love.timer.getTime()
			COOP.log.info("waiting for the host's time of entry")

			return
		end

		return origPick(...)
	end

	local origSelected = G.world.onEntryTimeSelected

	G.world.onEntryTimeSelected = function(self, day, ...)
		if session.role == "host" and session.ready() then
			session.send({ t = "daytime", d = day and true or false }, true)
		elseif session.role == "client" and sw.hostDay ~= nil then
			day = sw.hostDay
		end

		return origSelected(self, day, ...)
	end

	session.on("daytime", function(msg)
		if session.isClient() then
			sw.hostDay, sw.hostDayAt = msg.d, love.timer.getTime()
			COOP.log.info("host picked " .. (msg.d and "day" or "night"))
		end
	end)

	-- A new world is on its way: the last pick, and a wait for one, were about the old one. (A snapshot world is a
	-- save with the host's pick in it: no picker there.)
	session.on("preload", function()
		sw.hostDay, sw.pickWait = nil, nil
	end)

	session.on("snapshot", function()
		sw.pickWait = nil
	end)

	-- Host: its world still asks (or will, once it leaves its loading screen) for the time of day. A world sent to a
	-- joiner now is the level before the pick: loaded from that save it gets no picker and keeps every goon.
	function sw.pickAhead()
		local w, ls = game.worldObject, G.loadingScreen

		if sw.introPick then
			return true
		end

		return w ~= nil and ls ~= nil and ls.finished and ls.loadingBar ~= nil and not ls.wasLoad and not G.game.transferEntryTime
			and (w.entryTimeSelection or (w.mapConfig and w.mapConfig:getEntryTimeSelection())) and true or false
	end

	events:addFunctionReceiver({}, function()
		sw.introPick = nil
	end, G.game.EVENTS.ENTRY_TIME_SELECTED)

	-- One frame after the picker would have opened (handleLevelEnter starts the intro state right after it).
	table.insert(COOP.frameFns, function()
		if sw.pickWait then
			if not session.ready() or not game.worldObject then
				sw.pickWait = nil
			else
				-- The load's coroutine could stay "running" after the screen was gone (a PVP start: the joiner sat on the
				-- grey intro for good, 2026-10-26). A closed loading screen is enough; 3 s after the host's pick at most.
				-- No word from the host in 20 s: pick here rather than hang (the host's snapshot corrects the world).
				local t = love.timer.getTime()
				local ls = G.loadingScreen
				local screenUp = ls and ls.isActive and ls:isActive()
				local day = sw.hostDay

				if day ~= nil and (not loadRunning() or not screenUp or t - (sw.hostDayAt or t) > 3) then
					sw.pickWait = nil
					COOP.log.info("applying the host's time of entry: " .. (day and "day" or "night"))
					COOP.log.guard("host's time of entry", G.game.onEntryTimeSelected, day)
				elseif day == nil and type(sw.pickWait) == "number" and t - sw.pickWait > 20 then
					sw.pickWait = nil
					COOP.log.info("no time of entry from the host in 20 s: day")
					COOP.log.guard("own time of entry", G.game.onEntryTimeSelected, true)
				end
			end
		end

		if sw.pickWait then
			COOP.banner = COOP.banner or PICK_TEXT
		elseif COOP.banner == PICK_TEXT then
			COOP.banner = nil
		end
	end)

	-- The host's world replacing a preload (worlds differed): the preload's intro card stayed up over a world loaded
	-- from a save, which has no intro of its own - a grey screen until the rescue below (playtest 2026-10-26, P3's
	-- log: preload 19:57:06, host's world 19:57:15, "stuck" 19:57:26). It goes as soon as the replacement arrives.
	session.on("snapshot", function()
		if G.game.INTRO_STATE_ACTIVE then
			COOP.log.info("host's world replaces the preload: its intro card removed")
			COOP.log.guard("intro card", G.game.stopLevelIntroStates)
			sw.introAt, sw.introPick, sw.pickWait = nil, nil, nil
		end
	end)

	table.insert(COOP.frameFns, function()
		-- A joiner never gets a picker of its own (it waits above), so its pick flag mustn't hold this rescue off.
		if not (G.game.INTRO_STATE_ACTIVE and sw.introAt and session.role) or (sw.introPick and not isClient()) then
			return
		end

		local ls = G.loadingScreen
		local screenUp = ls and ls.isActive and ls:isActive()

		if love.timer.getTime() - sw.introAt > 6 and game.worldObject and not (loadRunning() and screenUp) then
			sw.introAt = nil
			COOP.log.info("level intro card stuck for 6 s: removed")
			G.game.stopLevelIntroStates()
			G.game.startGameLogic()
		end
	end)
end

session.on("tomenu", function()
	if session.isHost() or not game.worldObject then
		return
	end

	if loadRunning() then
		sw.menuAfterLoad = true
	else
		sw.hostSentMenu = true
		G.game.quitToMainMenu()
	end
end)

-- A joiner's copy is a player in a ready state, so it used to walk into the host's cutscene trigger and
-- start a scene the host player was not standing in. Only this machine's own player can trip one.
-- The same for the level exits: they run inside the copy's update (game.playerActor = the copy), so a copy in one
-- ended the level with the joiner's gear saved as the host's carry-over (playtest 2026-11-04).
local OWN_PLAYER_TRIGGERS = { cutscene_trigger = true, extraction_area = true, level_switch = true, level_return = true }
local EXITS = { extraction_area = true, level_switch = true, level_return = true }

-- Host only (it alone ends levels): with its own player down or dead, an alive teammate at the exit still ends the
-- level (Tim, 2026-11-04); whoever is down carries the gear it went down with. PVP keeps the strict rule.
local function teammateExit(actor)
	local me = P[1]

	if not (session.isHost() and me and me.dead and actor ~= me and actor and not actor.dead
		and P.api.isCoopPlayer(actor)) or (G.PVP and G.PVP.match) then
		return false
	end

	return not COOP.revive.stateOf(actor)
end

for _, class in pairs(G.objects.registeredByID) do
	local id = type(class) == "table" and rawget(class, "class")

	if OWN_PLAYER_TRIGGERS[id] then
		local origMatch = class.matchesFilter

		class.matchesFilter = function(self, actor)
			if actor ~= P[1] and not (EXITS[id] and teammateExit(actor)) then
				return false
			end

			return origMatch(self, actor)
		end
	end

	if EXITS[id] then
		local origTrigger = class.trigger

		-- The level ends as this screen's player, as when it walks in itself (savePlayerPersistentData, finishLevel's
		-- revive), not inside the teammate's swap.
		class.trigger = function(self, actor, ...)
			if actor and actor ~= P[1] and P[1] then
				COOP.log.info(string.format("%s tripped by P%s while we are down: the level ends", id, tostring(actor.coopSlot)))

				return context.run(P[1], context.inSwap() and context.outerType or nil, origTrigger, self, actor, ...)
			end

			return origTrigger(self, actor, ...)
		end
	end
end

-- Backstop for whatever else saves the carry-over from inside a teammate's context (a cutscene action, a mod's
-- trigger): it is this screen's player's gear, never the copy's.
do
	local function asOwn(what, orig)
		return function(...)
			local own = P[1]

			if own and own._isValid ~= false and game.playerActor ~= own then
				COOP.log.info(string.format("%s ran for P%s: saved this screen's player instead", what,
					tostring(game.playerActor and game.playerActor.coopSlot)))

				return context.run(own, nil, orig, ...)
			end

			return orig(...)
		end
	end

	local saveOwn = asOwn("carry-over save", G.game.savePlayerPersistentData)

	-- Down or dead when the level ends (a teammate reached the exit): the gear from when it went down, at full health.
	-- Bleeding out drops the gun, and the body's own data would start the next level at 0 health.
	G.game.savePlayerPersistentData = function(pt, ...)
		local r = { saveOwn(pt, ...) }
		local me, snap = P[1], COOP.net.players.ownDownCarry
		local all = G.game.playerInterLevelData
		local slot = me and me.dead and snap and all and not (G.PVP and G.PVP.match) and all[pt or me:getPlayerType()]

		if slot then
			for k in pairs(slot) do
				slot[k] = nil
			end

			for k, v in pairs(snap) do
				slot[k] = v
			end

			COOP.log.info("carry-over: down at the level end, saved the gear from when we went down")
		end

		return unpack(r)
	end

	local okPt, ptClass = pcall(G.require, "game/playthrough_record")

	if okPt and type(ptClass) == "table" and ptClass.saveFinishLoadout then
		ptClass.saveFinishLoadout = asOwn("last level loadout", ptClass.saveFinishLoadout)
	else
		COOP.log.error("playthrough class not found; last level loadout not guarded")
	end
end

sw.CS_GATE_DIST = 100 -- the host's cutscene waits until every joiner is this close (well under CS_JOIN_DIST)
sw.CS_GATE_WAIT = 30 -- seconds; then it starts anyway and the far joiners take the CS_JOIN_DIST teleport
local HOST_ID = 1 -- session.myId() of the host

-- Host: the first alive joiner that has the world and isn't in walking range of the host (sw.inWalkRange: a route
-- of at most 30 m; Tim, 2026-11-05: was 100 units straight, which let in a joiner behind a wall). A route search per
-- joiner at most every RANGE_EVERY s while the gate holds.
sw.RANGE_EVERY = 0.5
local rangeCache = setmetatable({}, { __mode = "k" }) -- puppet -> { t, ok }

local function farJoiner()
	local h = P[1]

	if not h then
		return nil
	end

	local now = love.timer.getTime()

	for _, p in ipairs(P.api.remotes()) do
		if not p.dead and not COOP.net.players.awaiting[p.coopNet] then
			local c = rangeCache[p]

			if not c or now - c.t > sw.RANGE_EVERY then
				c = { t = now, ok = sw.inWalkRange(p.x, p.y, h.x, h.y) }
				rangeCache[p] = c
			end

			if not c.ok then
				return p
			end
		end
	end
end

-- Cutscenes come from the host only. A client's own trigger would fire in its copy of the world, maybe while
-- its player is dead and the camera follows the host's avatar, and the cutscene would then take over that
-- avatar. Instead the host revives everyone, sends that revive first, then names the cutscene; the client
-- plays it with its own (alive) player. All starts go through cutscene.state:start (triggers and the
-- start_cutscene action alike).
do
	local cstate = cutscene.state
	local origCsStart = cstate.start

	cstate.start = function(self, id, ...)
		if isClient() and not sw.applyingCutscene then
			COOP.log.info("cutscene " .. tostring(id) .. ": local trigger ignored, the host starts cutscenes")

			return
		end

		-- Vent or closet: the game only queues the id. Sending now put the joiners in the scene alone, and
		-- the host got the skip prompt later for a cutscene it was never standing in.
		local st = game.playerActor and game.playerActor:getState()
		local queued = st and st.CUTSCENE_BLOCKER

		if session.isHost() and not queued then
			-- Gate: the scene waits (up to CS_GATE_WAIT) until every alive, loaded joiner is near the host, so
			-- nobody is pulled across the map or into the 600-unit teleport. The trigger is one-shot, so the id
			-- is held here and started from sw.tick once the gate passes. A second scene arriving meanwhile
			-- releases the first at once rather than losing either.
			-- Not for a scene started from inside another (a dialogue choice, start_cutscene: map10 confront_targets ->
			-- kill_targets): everyone is already in it, and run 14 froze that chain 20 s on a teammate behind a wall.
			if online() and not sw.gateOpen and not cstate:getCutscene() then
				if sw.gatedCs and sw.gatedCs.id ~= id then
					sw.releaseGate()
				elseif farJoiner() then
					if not sw.gatedCs then
						local p1 = COOP.players[1]

						sw.gatedCs = { id = id, args = { ... }, n = select("#", ...), at = love.timer.getTime() }
						session.send({ t = "csgate", x = p1.x, y = p1.y }, true)
						COOP.log.info("cutscene " .. tostring(id) .. ": waiting for teammates to come within walking range (" .. sw.WALK_RANGE .. " route)")
					end

					return
				end
			end

			if COOP.net.dialogue then
				COOP.net.dialogue.onCutsceneStarted()
			end

			if online() then
				COOP.players.api.reviveAll()
				COOP.net.players.sendHP() -- same reliable channel, so the revive arrives before the cutscene
				local p1 = COOP.players[1]

				session.send({ t = "cs", id = id, x = p1 and p1.x, y = p1 and p1.y }, true)
				COOP.log.info(string.format("cutscene %s: started, sent to joiners (host at %.0f,%.0f)", tostring(id), p1 and p1.x or 0, p1 and p1.y or 0))
			end
		end

		return origCsStart(self, id, ...)
	end

	-- A held scene belongs to the level it was triggered in: a reset, reload or another map drops it (it used to
	-- start later on, mid-load, with no player: errors every frame and a cutscene nobody triggered).
	for _, ev in ipairs({ game.EVENTS.RESET_STARTED, game.EVENTS.GAME_UNLOADED, game.EVENTS.LEVEL_FINISHED }) do
		events:addFunctionReceiver({}, function()
			if sw.gatedCs then
				COOP.log.info("cutscene " .. tostring(sw.gatedCs.id) .. ": held scene dropped (level reset or load)")
				sw.gatedCs = nil

				if COOP.banner == sw.gateText then
					COOP.banner = nil
				end

				sw.gateText = nil
			end
		end, ev)
	end

	function sw.releaseGate()
		local g = sw.gatedCs

		sw.gatedCs = nil

		if not g then
			return
		end

		if COOP.banner == sw.gateText then
			COOP.banner = nil
		end

		sw.gateText = nil
		sw.gateOpen = true
		COOP.log.guard("gated cutscene " .. tostring(g.id), cstate.start, cstate, g.id, unpack(g.args, 1, g.n))
		sw.gateOpen = false
	end

	-- Host: the banner while the gate holds; the start once everyone is near, or the cap is up, or the far
	-- joiner is gone.
	function sw.tickGate()
		local g = sw.gatedCs

		if not g then
			return
		end

		-- No player or mid-load: hold (a scene started then had no player to put in it).
		if not game.playerActor or not COOP.players[1] or G.loadingScreen:isActive() then
			return
		end

		local far = online() and farJoiner()

		if not far or love.timer.getTime() - g.at > sw.CS_GATE_WAIT then
			if far then
				COOP.log.info("cutscene " .. tostring(g.id) .. ": " .. sw.CS_GATE_WAIT .. " s up, starting without " .. tostring(far.coopNet))
			end

			return sw.releaseGate()
		end

		-- The pacing banner (someone loading) has priority.
		if not sw.bannerText and (COOP.banner == nil or COOP.banner == sw.gateText) then
			sw.gateText = COOP.T("Waiting for %s to reach you", session.playerName(far.coopNet))
			COOP.banner = sw.gateText
		end
	end

	-- Joiner: the game's own move marker on the host's spot, and a word why.
	session.on("csgate", function(msg)
		if not isClient() or type(msg.x) ~= "number" or type(msg.y) ~= "number" then
			return
		end

		COOP.log.guard("cutscene gate marker", function()
			G.movePosIndicator:addPosition(msg.x, msg.y, sw.CS_GATE_WAIT + 5, 48)
		end)
		COOP.notify(COOP.T("Reach %s to start the cutscene", session.playerName(HOST_ID)), 6)
	end)

	-- Level-end scenes: the game starts them from an objective's onFinish only `if not game.playerActor:isDead()`
	-- (finishCutsceneID in map8_side_1/11_side/13_side/18_2-4, and every map-editor cutsceneOnFinish). A host that
	-- was down when the last enemy died never got its ending, and the joiners' own starts are ignored: the level
	-- couldn't end (map18_3, Tim's log 2026-10-31, restarted after a minute). Online, the host starts it anyway; the
	-- start revives everyone first. No gate for these, host down or not: nobody walks in them, and the gate held
	-- "finished" 7-9 s in the same log for players already standing in the exit.
	local G_objective = G.objective
	local origObjFinish = G_objective and G_objective.finish

	if origObjFinish then
		G_objective.finish = function(self, ...)
			local cfg = self.config or {}
			local id = cfg.onFinish and (cfg.finishCutsceneID or cfg.cutsceneOnFinish)
			local wasOpen = sw.gateOpen

			sw.gateOpen = wasOpen or id ~= nil

			local r = { pcall(origObjFinish, self, ...) }

			sw.gateOpen = wasOpen

			if not r[1] then
				error(r[2], 0)
			end

			local pa = game.playerActor

			if id and session.isHost() and online() and type(id) == "string" and id:match("%S") and cutscene:getData(id)
				and not cstate:getCutscene() and pa and pa:isDead() then
				COOP.log.info("cutscene " .. id .. ": objective done while the host is down, starting it anyway")
				sw.gateOpen = true
				COOP.log.guard("level-end cutscene " .. id, cstate.start, cstate, id)
				sw.gateOpen = wasOpen
			end

			return unpack(r, 2)
		end
	end

	-- The joiner runs its own copy of the objectives, but its tasks can't start cutscenes (above). A task that ends
	-- by starting this cutscene (IV1R prologue: empty_weapon -> "pistol") would stay open here while the host's
	-- copy played the scene, and the following finish_cutscene task (which lifts the MOVE blacklist) would wait for
	-- a cutscene that had already ended: joiner stuck. Finish such a task first, as the host's did.
	function sw.catchUpObjectives(id)
		local handler = G.objectiveHandler

		local function walk(task)
			if task.tasks and task.currentTask then
				walk(task.tasks[task.currentTask])
			elseif task.config and task.config.cutsceneFinish == id and not task:isFinished() then
				COOP.log.info("cutscene " .. tostring(id) .. ": finishing the task that starts it (" .. tostring(task.config.id) .. ")")
				task.completed = true
				task.baseTask:doFinishCheck()
			end
		end

		for _, obj in ipairs(handler and handler:getObjectives() or {}) do
			if obj.task then
				walk(obj.task)
			end
		end
	end

	-- Story tasks a joiner finished count on the host. The host's copy only sees the host's own world: P3 picked
	-- up the iv2_prologue_4 pistol and reloaded it on their screen, but the host's replay of that reload never
	-- reached finishReload, and the host had no pistol (softlock, 2026-11-04). Only tasks a player does by
	-- hand; kills and areas already run on the host's world. Includes the hideout weapons locker (Tim's call).
	local STORY_TASKS = { wait_for_event = true, interact_with_object = true, pickup_weapon = true,
		take_objective_item = true, empty_weapon = true, get_close_to_object = true }

	-- Child tasks: sequence (tasks), multiple_sequences (sequences), story_wrapper (task). Both sides build the
	-- same tree from the same objective data, so an index path names the same task on every machine.
	local function subtasks(t)
		return rawget(t, "tasks") or rawget(t, "sequences") or (rawget(t, "task") and { t.task }) or {}
	end

	local function pathTo(t, want, path)
		if t == want then
			return path
		end

		for i, c in ipairs(subtasks(t)) do
			path[#path + 1] = i

			if pathTo(c, want, path) then
				return path
			end

			path[#path] = nil
		end
	end

	events:addFunctionReceiver({}, function(_, task)
		if not isClient() or (G.PVP and G.PVP.match) or not (task and task.config and STORY_TASKS[task.config.id]) then
			return
		end

		local obj = task.objective
		local path = obj and obj.task and pathTo(obj.task, task, {})

		if path then
			session.send({ t = "tdone", o = obj:getID(), path = path, k = task.config.id }, true)
		end
	end, G.objectiveHandler.EVENTS.TASK_FINISHED)

	-- The host can be behind the joiner (still in the cutscene task before it, or the objective not handed out
	-- yet): that tdone waits and is tried every frame until the task starts, up to TDONE_WAIT s, in this level only.
	local TDONE_WAIT = 60
	local tdonePending = {}

	-- A reset can rebuild the objectives in the same world: a held tdone must not finish the restarted run's task.
	events:addFunctionReceiver({}, function()
		tdonePending = {}
	end, game.EVENTS.RESET_STARTED)

	local function storyLabel(msg)
		return string.format("P%s %s (%s %s)", tostring(msg.n), tostring(msg.k), tostring(msg.o),
			table.concat(msg.path, "."))
	end

	-- "done", "wait", or nil when it doesn't match (other objective progress, already finished, stale).
	local function applyTdone(msg)
		local found, task

		for _, obj in ipairs(G.objectiveHandler:getObjectives() or {}) do
			if obj:getID() == msg.o then
				found, task = true, obj.task

				for _, i in ipairs(msg.path) do
					task = task and subtasks(task)[i]
				end

				break
			end
		end

		if not found then
			return not G.objectiveHandler:isObjectiveComplete(msg.o) and "wait" or nil
		end

		if not task or not task.config or task.config.id ~= msg.k or task:isFinished() then
			return nil
		end

		if not task:hasStarted() then
			return "wait"
		end

		task.completed = true
		COOP.log.guard("story task finish", task.baseTask.doFinishCheck, task.baseTask)

		return "done"
	end

	session.on("tdone", function(msg)
		if session.isClient() or (G.PVP and G.PVP.match) or type(msg.path) ~= "table" then
			return
		end

		local r = COOP.log.guard("story tdone", applyTdone, msg)

		if r == "done" then
			COOP.log.info("story: " .. storyLabel(msg) .. " finished")
		elseif r == "wait" then
			msg.world, msg.at = game.worldObject, love.timer.getTime()
			tdonePending[#tdonePending + 1] = msg
			COOP.log.info("story: " .. storyLabel(msg) .. " finished, host's task not started yet: queued")
		end
	end)

	table.insert(COOP.frameFns, function()
		for i = #tdonePending, 1, -1 do
			local msg = tdonePending[i]

			if not online() or session.isClient() or game.worldObject ~= msg.world then
				table.remove(tdonePending, i) -- level load/reset or offline
			else
				local r = COOP.log.guard("story tdone", applyTdone, msg)
				local waited = love.timer.getTime() - msg.at

				if r == "done" then
					COOP.log.info(string.format("story: queued %s applied after %.1f s", storyLabel(msg), waited))
				elseif r == nil then
					COOP.log.info("story: queued " .. storyLabel(msg) .. " no longer matches, dropped")
				elseif waited > TDONE_WAIT then
					COOP.log.info("story: queued " .. storyLabel(msg) .. " expired")
				end

				if r ~= "wait" or waited > TDONE_WAIT then
					table.remove(tdonePending, i)
				end
			end
		end
	end)

	-- A cutscene can arrive while the client is still loading the host's world (no playerActor yet:
	-- cutscene.start crashed on getWeapon). It waits until the client's player exists.
	function sw.startPendingCutscene()
		local id = sw.pendingCs

		if id and not session.isClient() then
			sw.pendingCs = nil -- left the session before it could play

			return
		end

		-- In a vent or closet the game would only queue it and start it again later, which the start wrapper drops
		-- as a local trigger: the joiner never saw the scene. It waits here until the player is out.
		if not id or not game.worldObject or not game.playerActor or G.loadingScreen:isActive()
			or (game.playerActor:getState() or {}).CUTSCENE_BLOCKER then
			return
		end

		-- Cutscene actions move "the player": here that is the client's own player, wherever it is. Started
		-- far away, it walked across the map to the host's scene (the camera seemed stuck to the host). Only a
		-- player that far away joins the host first, on the host's own spot: a spot next to it could be inside
		-- a wall (players stuck in the map, softlock). Players don't collide with each other, so sharing it is fine.
		local at = sw.pendingCsPos
		local p = game.playerActor

		sw.pendingCs, sw.pendingCsPos = nil, nil

		-- In walking range (the gate waited for that) it walks in like the others; only one out of range (the gate's
		-- CS_GATE_WAIT ran out, a respawn far away) is moved.
		if at and not p.dead and (p.x - at.x) ^ 2 + (p.y - at.y) ^ 2 > sw.CS_JOIN_DIST ^ 2
			and not sw.inWalkRange(p.x, p.y, at.x, at.y) then
			COOP.log.info(string.format("cutscene %s: far from the host (%d units), moved to it", tostring(id),
				math.floor(math.sqrt((p.x - at.x) ^ 2 + (p.y - at.y) ^ 2))))
			COOP.log.guard("join host at cutscene", p.setPos, p, at.x, at.y)
			P.api.suspendCollision() -- landed on the host's body
		end

		COOP.log.guard("cutscene objectives", sw.catchUpObjectives, id)
		--@iv3 start

		-- IV3: cutscene.state:start returns at once while game.playerActor is dead (IV2 didn't check), and the
		-- cutscene.start hook that revived us (coop/players.lua) runs only after that: a dead joiner never got the
		-- scene and stayed dead. Revive first, like the host does before it sends "cs".
		if p.dead then
			COOP.log.guard("cutscene revive", P.api.reviveAll)
		end

		--@iv3 end
		sw.applyingCutscene = true
		COOP.log.info(string.format("cutscene %s: start from the host, P%s at %.0f,%.0f", tostring(id), tostring(session.myId()), p.x, p.y))
		COOP.log.guard("cutscene " .. tostring(id), cstate.start, cstate, id)
		sw.applyingCutscene = false
	end

	session.on("cs", function(msg)
		if isClient() then
			sw.pendingCs = msg.id
			sw.pendingCsPos = msg.x and { x = msg.x, y = msg.y } or nil
			sw.startPendingCutscene()
		end
	end)

	-- Skipping runs every unfinished action's skip, without the "is my actor here" check a normal start has
	-- (actor_base.getCanStart). An action whose NPC this machine doesn't have crashed the skip (joiner, hideout
	-- arrival, set_look_angle: "attempt to index field 'actor'", 2026-10-13). Look the actor up again; still
	-- missing, that one action is skipped silently and logged.
	local actorBase = G.cutscenePart and G.cutscenePart.registeredActionsByID.actor_base

	if actorBase and actorBase._skip then
		local origActionSkip = actorBase._skip

		actorBase._skip = function(action, ...)
			if not action.actor and (action.player or action.actorID) then
				COOP.log.guard("cutscene actor lookup", action.setupActor, action)
			end

			if not action.actor and (action.player or action.actorID) then
				COOP.log.info(string.format("cutscene skip: %s has no actor here (%s), skipped", tostring(action.id),
					tostring(action.actorID or "player")))
				action:removeEventHandler()

				return
			end

			return origActionSkip(action, ...)
		end
	else
		COOP.log.error("cutscene actor_base action not found; skip crash guard off")
	end

	-- Walking actions animate their actor every frame (getAvatar():getCurAnim). An actor removed mid-cutscene has
	-- no avatar: a joiner crashed in the iv2_prologue_3 intro right as the teammates spawned (2026-10-13, 0.4.40,
	-- 4 players). Look "the player" up again; still gone, that walk ends instead of crashing.
	local function avatarGone(a)
		return a and (not a.getAvatar or not a:getAvatar())
	end

	for _, id in ipairs({ "walk_action", "multi_walk_action" }) do
		local cls = G.cutscenePart and G.cutscenePart.registeredActionsByID[id]
		local origUpdate = cls and rawget(cls, "update")

		if origUpdate then
			cls.update = function(action, ...)
				if avatarGone(action.actor) and action.player then
					action:setActor(game.playerActor)
				end

				if avatarGone(action.actor) then
					COOP.log.info(string.format("cutscene %s: actor %s has no avatar here, walk ended", id,
						tostring(action.actorID or "player")))
					action.finished = true

					return false
				end

				return origUpdate(action, ...)
			end
		else
			COOP.log.error("cutscene " .. id .. " not found; walk crash guard off")
		end
	end

	-- The host skipping (holding Escape) skips the cutscene for everyone. A joiner that is at a part that
	-- can't be skipped yet (loadout menu) skips as soon as it can (sw.tick).
	--   csskip (reliable, host -> joiners): { id = cutscene config ID }
	local origSkip = G.cutscene.skip

	G.cutscene.skip = function(cs, ...)
		-- A joiner still loading hasn't started this cutscene yet; skipped now, it played the whole intro alone
		-- once in. The host waits for everyone to be in first.
		if session.isHost() and online() and next(COOP.net.players.awaiting) and not cs:getSkipped() then
			COOP.notify("Waiting for others to load in", 2)

			return
		end

		if session.isHost() and online() and not cs:getSkipped() then
			session.send({ t = "csskip", id = cs.configID }, true)
		end

		return origSkip(cs, ...)
	end

	session.on("csskip", function(msg)
		if isClient() then
			sw.pendingSkip, sw.pendingSkipAt = msg.id, love.timer.getTime()
		end
	end)

	function sw.applyPendingSkip()
		local cs = cstate:getCutscene()

		if not sw.pendingSkip then
			return
		end

		-- It may arrive before this copy of the cutscene started; a skip nothing picked up expires. Not while
		-- that cutscene runs here: it waited for the loadout menu (can't be skipped), and a pick slower than the
		-- old 10 s expiry played the rest of the intro alone - dialogue the host had skipped, "The host is
		-- choosing" for good.
		if not cs or cs.configID ~= sw.pendingSkip or cs.finished then
			if love.timer.getTime() - sw.pendingSkipAt > 10 then
				sw.pendingSkip = nil
			end

			return
		end

		if cs:getSkipped() or cs:getSkipping() then
			sw.pendingSkip = nil
		elseif cs:getCanSkip() and (not cs.currentPart or cs.currentPart:getCanSkip()) then
			sw.pendingSkip = nil
			COOP.log.info("host skipped the cutscene: skipping here too")
			COOP.log.guard("host skipped cutscene", cs.skip, cs)
		end
	end
end

-- Cutscene placement and team fire -------------------------------------------------------------------------
-- Every machine plays the host's cutscene on its own player ("the player" in the cutscene data), so every
-- walk and snap used to put all players on one spot. The host is the lead and plays the scene as written. A
-- joiner's copy moves its own player to a spot on an arc behind the lead's end point instead (its puppet on the
-- other screens follows its stream, so the placement has to be the owner's): a walk goes to the offset spot,
-- a snap lands on it. Scripted player shots: every other player copy on a screen fires too, each at a different
-- NPC of the scene, for the look only (cosmetic bullets, see below).
sw.SPOT_MIN = 32 -- two player hitboxes (r = 15 each, player_controller.lua:788) plus a hair: no overlap
sw.SPOT_STEP = 8 -- the search goes outward from SPOT_MIN in these steps
sw.SPOT_MAX = 96 -- nothing valid this close: the teammate stays where it is
sw.ARC_PATH_CLEAR = 20 -- a spot closer than this to the lead's coming walk segments is rejected

local MOVERS = { walk_action = true, multi_walk_action = true, snap_actor = true }

-- Players by network ID, host first: the same order on every machine, so index k is the same person everywhere.
-- 0 = the host (lead).
local function rank(p)
	local ids, mine = { HOST_ID }, P.api.netId(p)

	for _, q in ipairs(P.api.all()) do
		local n = P.api.netId(q)

		if n and n ~= HOST_ID then
			ids[#ids + 1] = n
		end
	end

	table.sort(ids)

	for i, n in ipairs(ids) do
		if n == mine then
			return i - 1
		end
	end

	return 0
end

-- The lead's end points in cutscene order, from the data: where it ends up, from which direction it arrives,
-- and the segments it walks to get there (the next moves' segments are what a teammate's spot must stay off).
local function leadPath(cs)
	local lead = P.api.actorFor(HOST_ID) or P[1]

	if not lead then
		return nil -- no player (mid-load): no plan yet, asked again next frame
	end

	local px, py = lead.x, lead.y
	local moves = {}

	for _, part in ipairs(cs.parts) do
		for _, a in ipairs(part.actions) do
			local c = a.config

			if a.player and MOVERS[a.id] and c then
				local m = { action = a, segs = {} }

				if a.id == "walk_action" and c.coords then
					m.x, m.y = c.coords[3], c.coords[4]
					m.dx, m.dy = m.x - c.coords[1], m.y - c.coords[2]
					m.segs[1] = { px, py, m.x, m.y }
				elseif a.id == "multi_walk_action" and c.steps and #c.steps >= 4 then
					local s = c.steps
					local lx, ly = px, py

					m.x, m.y = s[#s - 1], s[#s]
					m.dx, m.dy = m.x - s[#s - 3], m.y - s[#s - 2]

					for i = 3, #s, 2 do
						m.segs[#m.segs + 1] = { lx, ly, s[i], s[i + 1] }
						lx, ly = s[i], s[i + 1]
					end
				elseif a.id == "snap_actor" and c.pos then
					m.x, m.y = c.pos[1], c.pos[2]
					m.dx, m.dy = m.x - px, m.y - py
					m.segs[1] = { m.x, m.y, m.x, m.y }
				end

				if m.x then
					if m.dx == 0 and m.dy == 0 then
						m.dx = 1 -- a snap onto the spot it stands on: "behind" is arbitrary
					end

					moves[#moves + 1] = m
					px, py = m.x, m.y
				end
			end
		end
	end

	return moves
end

local function distToSegment(x, y, x1, y1, x2, y2)
	local vx, vy = x2 - x1, y2 - y1
	local l2 = vx * vx + vy * vy
	local t = l2 > 0 and math.max(0, math.min(1, ((x - x1) * vx + (y - y1) * vy) / l2)) or 0

	return math.sqrt((x - x1 - vx * t) ^ 2 + (y - y1 - vy * t) ^ 2)
end

assert(distToSegment(0, 10, -5, 0, 5, 0) == 10 and distToSegment(20, 0, -5, 0, 5, 0) == 15, "distToSegment")

-- The point itself when its pathfinding tile is walkable, else the centre of the nearest walkable tile within
-- two tiles (world.getBestPFPoint, the game's own search), else nil.
local function walkable(x, y)
	local w = game.worldObject
	local idx = w:getBestPFPoint(x, y, x, y, 2)

	if not idx then
		return nil
	end

	local grid = w.floorTileGrid

	if idx == grid:worldToIndex(x, y) then
		return x, y
	end

	local tx, ty = grid:indexToWorld(idx)

	return tx - w.tileWidth * 0.5, ty - w.tileHeight * 0.5 -- 1-based grid: indexToWorld is the far corner
end

-- The teammate's spot at the lead's i-th end point: on the lead's shoulder (Tim, 2026-10-31), beside it and a little
-- back from where it will face (the first NPC it turns to or shoots from this move on, else the way it arrived),
-- 60-120 degrees off that facing, 90 first. Hard checks: a walkable pathfinding tile (the point itself or the
-- nearest tile centre), no closer than SPOT_MIN to the lead or a teammate placed before (ranks 1..k in order on
-- every machine, so two never share a spot), off the lead's coming walk segments and off its lines of fire to the
-- coming targets (ARC_PATH_CLEAR), and no wall on the line from the lead's end point (own.clearLine: a spot behind a
-- thin wall has a walkable tile too). Score = distance to the lead + 64 per coming target it has no clear line to +
-- a little per degree off 90; the best one at the smallest radius that has one with every target in sight wins, else
-- the best overall. nil when nothing within SPOT_MAX passes.
sw.SHOULDER = { 90, 75, 105, 60, 120 } -- degrees off the lead's facing, both sides
-- The fallback slide (findSpot): starts SLIDE_START beside the lead, SLIDE_IN (0.2 m) closer to its line and SLIDE_BACK
-- further behind it per step, up to SLIDE_BACK_MAX behind.
sw.SLIDE_START = 40
sw.SLIDE_IN = 0.2 * 30.5
sw.SLIDE_BACK = 8
sw.SLIDE_BACK_MAX = 200

local function spotsAt(moves, i)
	local m = moves[i]

	m.spots = m.spots or {}

	return m.spots
end

-- NPCs the lead turns to or shoots from this move's part on (living, on this screen), in scene order.
local function upcomingTargets(m)
	if m.targets then
		return m.targets
	end

	local cs, list, seen, on = m.action.part.cutscene, {}, {}, false

	for _, part in ipairs(cs.parts) do
		on = on or part == m.action.part

		for _, a in ipairs(on and part.actions or {}) do
			local id = a.player and ((a.id == "face_actor" and not a.facePlayer and a.faceTarget) or (a.id == "fire_weapon" and a.shotTarget))
			local o = id and not seen[id] and game.getObjectByID(id)

			if o and not o.dead then
				seen[id] = true
				list[#list + 1] = o
			end
		end
	end

	m.targets = list

	return list
end

-- A walkable tile isn't room for a body: a spot next to a desk or a wall corner had the centre on the floor and the
-- hitbox (r = 15) in the furniture, so the player landed in it and was shoved out (the flicker, Tim 2026-11-05).
-- Room = no solid fixture (wall, furniture, door; not sensors or actors) under the centre or 8 points on a circle of
-- ROOM_R around it.
sw.ROOM_R = 17

function sw.roomFor(x, y)
	local phys = game.worldObject and game.worldObject.getPhysics and game.worldObject:getPhysics()

	if not phys then
		return true
	end

	-- What a player body collides with, by Box2D's own filter (a ceiling lamp is a static fixture players walk under).
	local me = P[1] and P[1].body and not P[1].body:isDestroyed() and P[1].body:getFixtures()[1]

	if not me then
		return true
	end

	local band = (bit or G.bit).band
	local pCat, pMask = me:getFilterData()
	local r, blocked = sw.ROOM_R, false
	local pts = { { x, y } }

	for n = 0, 7 do
		local a = n * math.pi / 4

		pts[#pts + 1] = { x + math.cos(a) * r, y + math.sin(a) * r }
	end

	phys:queryBoundingBox(x - r, y - r, x + r, y + r, function(f)
		local fCat, fMask = f:getFilterData()

		if f:isSensor() or f:getBody():getType() == "dynamic" or band(fCat, pMask) == 0 or band(pCat, fMask) == 0 then
			return true -- actors (players, NPCs), loose props, and whatever a player passes through
		end

		for _, pt in ipairs(pts) do
			if f:testPoint(pt[1], pt[2]) then
				blocked = true

				return false
			end
		end

		return true
	end)

	return not blocked
end

local function spotOK(moves, i, x, y, targets)
	local m = moves[i]

	if (x - m.x) ^ 2 + (y - m.y) ^ 2 < (sw.SPOT_MIN - 1) ^ 2 then
		return false
	end

	for _, o in ipairs(spotsAt(moves, i)) do
		if (x - o[1]) ^ 2 + (y - o[2]) ^ 2 < (sw.SPOT_MIN - 1) ^ 2 then
			return false
		end
	end

	for n = i + 1, #moves do
		for _, s in ipairs(moves[n].segs) do
			if distToSegment(x, y, s[1], s[2], s[3], s[4]) < sw.ARC_PATH_CLEAR then
				return false
			end
		end
	end

	for _, o in ipairs(targets) do
		if distToSegment(x, y, m.x, m.y, o.x, o.y) < sw.ARC_PATH_CLEAR then
			return false -- in the lead's line of fire
		end
	end

	return own.clearLine({ x = m.x, y = m.y }, { x = x, y = y }) and sw.roomFor(x, y)
end

local function findSpot(moves, i)
	local m = moves[i]
	local targets = upcomingTargets(m)
	local t = targets[1]
	local facing = t and math.atan2(t.y - m.y, t.x - m.x) or math.atan2(m.dy, m.dx)
	local best

	for r = sw.SPOT_MIN, sw.SPOT_MAX, sw.SPOT_STEP do
		for _, off in ipairs(sw.SHOULDER) do
			for side = -1, 1, 2 do
				local ang = facing + side * math.rad(off)
				local x, y = walkable(m.x + math.cos(ang) * r, m.y + math.sin(ang) * r)

				if x and spotOK(moves, i, x, y, targets) then
					local blocked = 0

					for _, o in ipairs(targets) do
						if not own.clearLine({ x = x, y = y }, o) then
							blocked = blocked + 1
						end
					end

					local score = math.sqrt((x - m.x) ^ 2 + (y - m.y) ^ 2) + 64 * blocked + 0.2 * math.abs(off - 90)

					if not best or score < best.score then
						best = { x, y, score = score, blocked = blocked }
					end
				end
			end
		end

		if best and best.blocked == 0 then
			break -- closest radius with every coming target in sight
		end
	end

	if best then
		return best[1], best[2]
	end

	-- No shoulder fits (Tim, 2026-11-05: a hallway, prologue_2 home, had none for P2-P4: the sides are walls). Shoulders
	-- aren't a must: slide in from the shoulder toward the lead's line, SLIDE_IN per step, and SLIDE_BACK further behind
	-- it each step, both sides; past the line it keeps going straight back (a queue down the hallway). The first step
	-- with a valid spot wins, the side with fewer coming targets out of sight on a tie.
	local fx, fy = math.cos(facing), math.sin(facing)

	for n = 1, math.floor(sw.SLIDE_BACK_MAX / sw.SLIDE_BACK) do
		local side, back = math.max(0, sw.SLIDE_START - sw.SLIDE_IN * n), sw.SLIDE_BACK * n
		local pick

		for sgn = -1, 1, 2 do
			local x, y = walkable(m.x - fx * back - fy * side * sgn, m.y - fy * back + fx * side * sgn)

			if x and spotOK(moves, i, x, y, targets) then
				local blocked = 0

				for _, o in ipairs(targets) do
					if not own.clearLine({ x = x, y = y }, o) then
						blocked = blocked + 1
					end
				end

				if not pick or blocked < pick.blocked then
					pick = { x, y, blocked = blocked }
				end
			end

			if side == 0 then
				break -- on the line: one side is the other
			end
		end

		if pick then
			return pick[1], pick[2]
		end
	end
end

local function arcSpot(moves, i, k)
	local spots = spotsAt(moves, i)

	while #spots < k and not spots.full do
		local x, y = findSpot(moves, i)

		if not x then
			spots.full = true
		else
			spots[#spots + 1] = { x, y }
		end
	end

	local s = spots[k]

	if s then
		return s[1], s[2]
	end
end

local plans = setmetatable({}, { __mode = "k" }) -- cutscene object -> leadPath

local function planFor(cs)
	local plan = plans[cs]

	if not plan then
		plan = leadPath(cs)
		plans[cs] = plan
	end

	return plan or {}
end

-- Placement and team fire are for scenes where the lead moves (Tim, 2026-10-31): a scene where nobody walks or
-- snaps leaves everyone where they stand. A scene chained from a moving one (map10 confront_targets -> the
-- choice -> kill_targets, which has no move of its own) belongs to it: the chain lasts while any copy of the
-- moving scene still runs anywhere, plus CHAIN_GRACE (the joiner finishes its copy before the host picks).
sw.CHAIN_GRACE = 5
local chainUntil = 0
local movesOf = setmetatable({}, { __mode = "k" })

function sw.cutsceneMoves(cs)
	if not cs or not cs.parts then
		return false
	end

	local v = movesOf[cs]

	if v == nil then
		v = #planFor(cs) > 0 or love.timer.getTime() < chainUntil
		movesOf[cs] = v
	end

	return v
end

local function tickChain()
	local cs, now = cutscene.state:getCutscene(), love.timer.getTime()

	if (cs and sw.cutsceneMoves(cs)) or (not cs and now < chainUntil and sw.anyCutscene()) then
		chainUntil = now + sw.CHAIN_GRACE
	end
end

-- The teammate walks to its spot along the game's own pathfinding (game.getPath -> mainPathfinder:searchNow,
-- the A* over the floor tile grid that patrol routes use; multithreaded_pathfinding.lua:23), tile centre to tile
-- centre: never a straight line through a wall, never a teleport. No path, or one past the caps below: it stays where
-- it is.
sw.WALK_SPEED = 90 -- units/s; the scene's own walks are 64, a teammate a bit farther out has to keep up
-- Pace (Tim, 2026-11-05): each teammate's walk takes as long as the lead's, plus STAGGER s per rank, so they arrive in
-- step and one after another; its speed follows from its route, between WALK_MIN and WALK_SPEED * WALK_FAST.
sw.WALK_FAST = 1.5
sw.WALK_MIN = 60 -- a touch under the scene's own walks (64)
sw.STAGGER = 0.3
sw.WALK_DOOR_R = 80 -- (Tim: well before it walks into it) a closed door's centre this close to a teammate in a walking scene opens (sw.tickWalkDoors)
-- The teammate walks in like the lead (Tim, run 16): any normal route, through doors, never through a wall. Only a sane
-- cap: no route, or one over WALK_MAX, and it stays put (logged). A spot behind a wall is the spot choice's problem
-- (spotOK's clearLine), not the walk's: run 13's long walk came from a teammate set down on the far side of the wall.
-- Walking range (Tim, 2026-11-05): 30 m of route (weapons.PIXEL_TO_MS = 30.5 units a metre). The host's gate waits for
-- every joiner to be in it; past it a route counts as none (a joiner 100 out on the street side of the wall walked
-- ~7500 around the block) and placeTeammate teleports it to the lead's walk start (A) instead.
sw.WALK_RANGE = 30 * 30.5
sw.PATH_MAX = 2000
sw.WALK_MAX = sw.WALK_RANGE
sw.walkStats = nil -- last walk: { len, startD, maxD } (distances to the lead's end point), for the harness
local walker -- { pts = { {x, y}, ... }, i, ex, ey }

-- fx, fy: where the route starts (default: this screen's own player).
local function pathTo(x, y, fx, fy)
	local p, w = P[1], game.worldObject

	if fx then
		p = { x = fx, y = fy }
	end

	local d = math.sqrt((x - p.x) ^ 2 + (y - p.y) ^ 2)

	if d < 4 then
		return {}
	elseif d > sw.PATH_MAX then
		return nil
	end

	local grid = w:getFloorTileGrid()
	local sx, sy = grid:worldToGrid(p.x, p.y)
	local ex, ey = grid:worldToGrid(x, y)
	local ok, path = pcall(G.game.getPath, sx, sy, ex, ey)

	if not ok or type(path) ~= "table" then
		COOP.log.info(string.format("cutscene: no route (%.0f,%.0f) cell %d,%d tile %s -> (%.0f,%.0f) cell %d,%d tile %s: %s",
			p.x, p.y, sx, sy, tostring(w.pathfindingGrid[grid:worldToIndex(p.x, p.y)]), x, y, ex, ey,
			tostring(w.pathfindingGrid[grid:worldToIndex(x, y)]), tostring(path)))

		return nil
	end

	local pts, len, lx, ly = {}, 0, p.x, p.y

	for i = 1, #path - 1 do -- the last tile is the spot itself, added exactly
		local tx, ty = grid:gridToWorld(grid:convertIndexToCoordinates(path[i]))

		pts[#pts + 1] = { tx - w.tileWidth * 0.5, ty - w.tileHeight * 0.5 }
	end

	pts[#pts + 1] = { x, y }

	for _, pt in ipairs(pts) do
		len = len + math.sqrt((pt[1] - lx) ^ 2 + (pt[2] - ly) ^ 2)
		lx, ly = pt[1], pt[2]
	end

	if len > sw.WALK_MAX then
		COOP.log.info(string.format("cutscene: route to (%.0f,%.0f) is %.0f for %.0f straight, too long", x, y, len, d))

		return nil
	end

	return pts, len
end

-- In walking range: a route of at most WALK_RANGE from (fx, fy) to (x, y), or close (CS_GATE_DIST) with no wall
-- between (a tile the pathfinder can't leave, the nightclub doorway, is still next to the host).
function sw.inWalkRange(fx, fy, x, y)
	if (x - fx) ^ 2 + (y - fy) ^ 2 <= sw.CS_GATE_DIST ^ 2 and own.clearLine({ x = fx, y = fy }, { x = x, y = y }) then
		return true
	end

	return pathTo(x, y, fx, fy) ~= nil
end

-- face(): the point to turn to on arrival, or nil. ex, ey: the lead's end point (for walkStats). pts, len: a route
-- already made (the lead's own walk, below) instead of a pathfinding one.
-- arrive: seconds the walk should take (Tim, 2026-11-05: everyone in step with the lead, close ones slower, far ones
-- faster, slightly staggered): its speed is the route length over that, within WALK_MIN..WALK_SPEED * WALK_FAST.
-- nil: WALK_SPEED.
local function walkTo(x, y, why, face, ex, ey, pts, len, arrive)
	if not pts then
		pts, len = pathTo(x, y)
	end

	if not pts then
		COOP.log.info(string.format("cutscene: no path to (%.0f,%.0f) for %s, staying put", x, y, why))
		walker = nil

		return false
	end

	local speed = sw.WALK_SPEED

	if arrive and arrive > 0 and len and len > 0 then
		speed = math.max(sw.WALK_MIN, math.min(sw.WALK_SPEED * sw.WALK_FAST, len / arrive))
	end

	COOP.log.info(string.format("cutscene: walking to (%.0f,%.0f) for %s, %d path points, %.0f long at %.0f/s", x, y, why,
		#pts, len or 0, speed))
	walker = #pts > 0 and { pts = pts, i = 1, face = face, ex = ex, ey = ey, speed = speed } or nil

	if walker and ex then
		local d0 = math.sqrt((P[1].x - ex) ^ 2 + (P[1].y - ey) ^ 2)

		sw.walkStats = { len = len or 0, startD = d0, maxD = d0 }
	end

	return true
end

local function stopWalk(p, arrived)
	local face = arrived and walker and walker.face
	local ang = walker and walker.lastAng
	-- The NPC the scene last turned or aimed this player at while it walked (Tim, 2026-11-05: paced walks still ran
	-- during the scene's face steps; it arrived facing the first target, not the current one).
	local seen = arrived and walker and walker.lastFace

	if seen and not seen.dead and seen.getPos then
		face = function()
			return seen:getPos()
		end
	end

	walker = nil

	if p then
		COOP.log.guard("cutscene walk end", p.resetAnimation, p)
	end

	-- Arrived, it kept the heading of its last step (run 7: the joiner faced the corridor it came from while the lead
	-- faced the targets). Turned like face_actor with "snap" does it.
	local fx, fy

	if face then
		fx, fy = face()
	end

	if fx and p then
		ang = math.atan2(fy - p.y, fx - p.x)
	elseif not ang and p then
		-- No target and no angle from the scene (or it ended mid-walk): face the way the host's player faces.
		local hs = COOP.net.players.states[HOST_ID]

		ang = hs and tonumber(hs.look)
	end

	if ang and p then
		p:setLookAngle(math.deg(ang))
		p:setTargetViewAngle(ang)
		p:setAngleRotation(math.deg(ang))

		-- The cursor too: once input is back the mouse aim would turn it straight back.
		if p == game.playerActor then
			COOP.log.guard("walk end view", p.setViewTo, p)
		end
	end
end

-- Joiner, every frame: one step along the path while this machine's cutscene runs (the player is in
-- player_dummy then: nothing else moves it, and collision with teammates is off). The scene ending stops it.
local function tickWalker(dt)
	local p = P[1]

	if not walker then
		return
	end

	if not (isClient() and p and not p.dead and cutscene.state:getCutscene()) then
		return stopWalk(p)
	end

	local step = (walker.speed or sw.WALK_SPEED) * math.min(dt, 0.1)
	local t = walker.pts[walker.i]
	local dx, dy = t[1] - p.x, t[2] - p.y
	local d = math.sqrt(dx * dx + dy * dy)

	if d <= step then
		p:setPos(t[1], t[2])
		walker.i = walker.i + 1

		if walker.i > #walker.pts then
			stopWalk(p, true)
		end

		return
	end

	p:setPos(p.x + dx / d * step, p.y + dy / d * step)
	-- Facing the NPC the scene turned it to, if any (Tim, 2026-11-05: paced walks overrode the scene's face steps and
	-- the joiner kept looking down its path), else where it walks.
	local lf, fx, fy, fl = walker.lastFace, nil, nil, 0

	if lf and not lf.dead and lf.getPos then
		fx, fy = lf:getPos()
		fl = math.sqrt((fx - p.x) ^ 2 + (fy - p.y) ^ 2)
	end

	if fl > 1 then
		p:setLookDelta((fx - p.x) / fl, (fy - p.y) / fl)
	else
		p:setLookDelta(dx / d, dy / d)
	end

	if walker.ex and sw.walkStats then
		sw.walkStats.maxD = math.max(sw.walkStats.maxD, math.sqrt((p.x - walker.ex) ^ 2 + (p.y - walker.ey) ^ 2))
	end
	COOP.log.guard("cutscene walk anim", function()
		if p:getAvatar():getCurAnim(G.playerAvatar.SECTIONS.TORSO) ~= p:getWalkAnimation() then
			p:goToWalkAnimation(1.25)
		end
	end)
end

-- Joiner, before a part starts (or is skipped): the lead's movers in it end on this player's own position (a
-- no-op here), and the way to this player's arc spot is the pathfinding walk above. At the scene's first part a
-- teammate not near the lead yet walks next to it the same way (the 600-unit teleport stays the gate's last resort).
local moverNoop = {
	start = function(a)
		a:setupActor()
		a:addRevertableActor() -- still part of the scene: dummy state now, reverted at its end
	end,
	update = function()
		return false
	end,
	skip = function() end,
}

-- Teammate p ahead of move m (Tim, 2026-11-05): A = the lead's walk start, B = its end point. p is in the same room as
-- A or B (no wall on the line to it) and past A in the walk's direction (the projection of A->p on A->B is positive:
-- between A and B, or beyond B). Walking back to A to follow the lead's waypoints only to turn around looked wrong.
function sw.ahead(p, m)
	local s = m.segs[1]

	if not s or m.action.id == "snap_actor" then
		return false
	end

	local ax, ay, bx, by = s[1], s[2], m.x, m.y

	if (bx - ax) ^ 2 + (by - ay) ^ 2 < 1 or (p.x - ax) * (bx - ax) + (p.y - ay) * (by - ay) <= 0 then
		return false
	end

	-- And a route from here to B: a teammate on a tile the pathfinder can't leave (the nightclub doorway) takes the
	-- lead's waypoints from A as before, they are the only way through.
	return (own.clearLine(p, { x = bx, y = by }) or own.clearLine(p, { x = ax, y = ay })) and pathTo(bx, by) ~= nil
end

-- No route to walk in (Tim, 2026-11-05): set down on the lead's walk start A (it stands there right now; players don't
-- collide) and walk the lead's own waypoints from there, the last one (B) replaced by the spot when in sight. Returns
-- the route for walkTo. Respawned joiners far out already land on the host's spot (startPendingCutscene).
local function teleportToA(p, m, x, y, why)
	local ax, ay = m.segs[1][1], m.segs[1][2]

	COOP.log.info(string.format("cutscene: no route for %s, teleported to the lead's walk start (%.0f,%.0f)", why, ax, ay))

	if walker then
		stopWalk(p, false)
	end

	COOP.log.guard("cutscene teleport to A", p.setPos, p, ax, ay)
	P.api.suspendCollision()

	-- From A its own route to the spot.
	local own_, ownLen = pathTo(x, y, ax, ay)

	if own_ then
		return own_, ownLen
	end

	-- Not even from A (the lead itself walks somewhere the pathfinder can't): onto the spot, like a snap. The lead's
	-- waypoints went 1604 through walls (merc_map2 confront_pablo with the lead off its walk start).
	COOP.log.info(string.format("cutscene: no route from A either, set down on its spot (%.0f,%.0f)", x, y))
	COOP.log.guard("cutscene teleport to spot", p.setPos, p, x, y)

	return {}, 0
end

local function placeTeammate(part)
	local cs = part.cutscene

	if not sw.cutsceneMoves(cs) then
		return
	end

	local plan, k, p = planFor(cs), rank(P[1]), P[1]

	if k == 0 then
		return
	end

	local walking = false

	-- No leg 1 any more (Tim, 2026-11-05): a scene whose walk comes in a later part leaves the teammate where it is
	-- until then, and it walks straight to its spot with the lead.
	for i, m in ipairs(plan) do
		local a = m.action

		if a.part == part then
			-- A real no-op on this instance: a multi_walk "to where it stands" kept stepping back to that point
			-- every frame and fought the walk below (run 5: the joiner ended 6 px from the lead).
			a.start, a.update, a.skip = moverNoop.start, moverNoop.update, moverNoop.skip

			local x, y = arcSpot(plan, i, k)

			-- Already standing where a spot would be valid (near the lead's end point, no wall between, off its path and
			-- lines of fire): no walk at all.
			-- "Valid" includes as close as its spot (+ one search step): run 15 let a teammate 94 out stay (SPOT_MAX).
			local near = x and math.sqrt((x - m.x) ^ 2 + (y - m.y) ^ 2) + sw.SPOT_STEP

			if x and (p.x - m.x) ^ 2 + (p.y - m.y) ^ 2 <= near ^ 2 and spotOK(plan, i, p.x, p.y, upcomingTargets(m)) then
				COOP.log.info(string.format("cutscene %s: P%d already on a valid spot (%.0f from the lead's end point), stays",
					tostring(cs.configID), k + 1, math.sqrt((p.x - m.x) ^ 2 + (p.y - m.y) ^ 2)))
				x = nil
				walking = true
			end

			-- The lead's walk, the teammate's too (Tim): pathfind to the lead's walk start, follow the lead's own scripted
			-- waypoints, step to the spot (a clear line from the lead's end point: spotOK). The game's main pathfinder needs
			-- room around a tile and has no route through the 1-tile doorway the lead walks through (run 18). The walk start
			-- out of reach: a direct route to the spot, else stay put. A snap has no walk to follow.
			local follow, followLen

			-- Ahead of the walk start (sw.ahead): straight to the spot when the pathfinder has a route; else it joins the
			-- lead's waypoints at the first one still ahead of it (not back at A): the nightclub's 1-tile doorway has no
			-- pathfinding route, only the lead's own waypoints go through it.
			local ahead = x and a.id ~= "snap_actor" and m.segs[1] and sw.ahead(p, m)
			local from = 1

			if ahead then
				local ax, ay = m.segs[1][1], m.segs[1][2]
				local ux, uy = m.x - ax, m.y - ay
				local mine = (p.x - ax) * ux + (p.y - ay) * uy

				from = #m.segs + 1

				for n, sg in ipairs(m.segs) do
					if (sg[3] - ax) * ux + (sg[4] - ay) * uy > mine then
						from = n

						break
					end
				end
			end

			-- Straight to its spot for everyone with a route there (Tim, 2026-11-05: not to A first). The lead's waypoints
			-- (from A, or the first one ahead) only when the pathfinder has no direct route.
			if x and a.id ~= "snap_actor" and m.segs[1] and not pathTo(x, y) and m.segs[from] then
				local sx, sy = m.segs[from][1], m.segs[from][2]

				if ahead then
					sx, sy = m.segs[from][3], m.segs[from][4] -- the first waypoint still ahead of it
				end

				local first, flen = pathTo(sx, sy)
				-- Behind A (Tim, 2026-11-05): its own route from A to its spot, not the lead's A-B-C waypoints. Those stay
				-- the fallback for when the pathfinder has none from A (the nightclub's 1-tile doorway, run 18).
				local second, slen

				if first and not ahead then
					second, slen = pathTo(x, y, sx, sy)
				end

				if second then
					follow, followLen = first, (flen or 0) + (slen or 0)

					for _, pt in ipairs(second) do
						follow[#follow + 1] = pt
					end
				elseif first then
					follow, followLen = first, flen or 0

					local lx, ly = sx, sy
					local wp = #follow -- from here on the lead's scripted waypoints, not pathfinding

					-- The lead's last waypoint is B itself: the teammate's spot replaces it (Tim: every teammate walked onto B,
					-- stacked there, then stepped to its own spot). Kept only when the spot isn't in sight from the waypoint
					-- before it (the spot around a corner).
					local last = #m.segs
					local pb = m.segs[last]

					if last > from or (last == from and not ahead) then
						if own.clearLine({ x = pb[1], y = pb[2] }, { x = x, y = y }) then
							last = last - 1
						end
					end

					for n, sg in ipairs(m.segs) do
						if n <= last and (n > from or (n == from and not ahead)) then
							follow[#follow + 1] = { sg[3], sg[4] }
							followLen = followLen + math.sqrt((sg[3] - lx) ^ 2 + (sg[4] - ly) ^ 2)
							lx, ly = sg[3], sg[4]
						end
					end

					follow[#follow + 1] = { x, y }
					followLen = followLen + math.sqrt((x - lx) ^ 2 + (y - ly) ^ 2)

					-- The lead's waypoints are a straight walk from wherever it stood (office test: the lead still at the map
					-- spawn, 2385 through walls). Over walking range or through a wall: no route (teleport to A below).
					local bad = followLen > sw.WALK_MAX

					for n = math.max(wp, 1), #follow - 1 do
						bad = bad or not own.clearLine({ x = follow[n][1], y = follow[n][2] }, { x = follow[n + 1][1], y = follow[n + 1][2] })
					end

					if bad then
						COOP.log.info(string.format("cutscene: the lead's waypoints are no route (%.0f long or through a wall)", followLen))
						follow, followLen = nil, nil
					end
				end
			end

			-- A snap is the scene's teleport (iv2_map6 steve_confront -> Sean's part at the bottom of the map): the teammate
			-- lands on its spot too, or on the lead's own spot when none is free (players don't collide). Walked, it had no
			-- route across the map and stayed at the top (Tim, 2026-11-05).
			if a.id == "snap_actor" and (x or not walking) then
				x, y = x or m.x, y or m.y
				sw.lastSpot = { x = x, y = y }
				COOP.log.info(string.format("cutscene %s: snapped P%d to (%.0f,%.0f), %.0f from the lead's (%.0f,%.0f)",
					tostring(cs.configID), k + 1, x, y, math.sqrt((x - m.x) ^ 2 + (y - m.y) ^ 2), m.x, m.y))
				if walker then
					stopWalk(p, false)
				end

				COOP.log.guard("cutscene snap", p.setPos, p, x, y)
				P.api.suspendCollision()
				x, walking = nil, true
			end

			if x then
				sw.lastSpot = { x = x, y = y }

				-- On arrival: the NPC the lead turns to or shoots next (the same as the lead), else the way it arrived.
				local function face()
					local o = upcomingTargets(m)[1]

					if o and not o.dead then
						return o:getPos()
					end

					return m.x + m.dx * 100, m.y + m.dy * 100
				end

				-- Arrive with the lead (its walk at the scene's approachSpeed), teammate k STAGGER s after the one before.
				-- The scripted walk's own length (steps or coords): the first segment of m.segs starts at the lead's position
				-- as this screen had it when planning, a stale puppet position (run: 271 for a 70 walk, everyone at WALK_MIN).
				local c, leadLen = a.config or {}, 0
				local st = c.steps or (c.coords and { c.coords[1], c.coords[2], c.coords[3], c.coords[4] }) or {}

				for n = 3, #st - 1, 2 do
					leadLen = leadLen + math.sqrt((st[n] - st[n - 2]) ^ 2 + (st[n + 1] - st[n - 1]) ^ 2)
				end

				local arrive = leadLen / (a.config and a.config.approachSpeed or 64) + sw.STAGGER * k

				local why = string.format("%s %s P%d, %.0f from the lead's (%.0f,%.0f)", tostring(cs.configID), a.id, k + 1,
					math.sqrt((x - m.x) ^ 2 + (y - m.y) ^ 2), m.x, m.y)

				walking = walkTo(x, y, why .. (follow and ", along the lead's walk" or ""), face, m.x, m.y, follow, followLen, arrive)

				if not walking and m.segs[1] then
					local pts, len = teleportToA(p, m, x, y, why)

					walking = walkTo(x, y, why .. ", from the lead's walk start", face, m.x, m.y, pts, len, arrive)
				end
			elseif not walking then
				COOP.log.info(string.format("cutscene %s: no spot behind (%.0f,%.0f) for P%d, staying put", tostring(cs.configID),
					m.x, m.y, k + 1))
			end
		end
	end

end

if G.cutscenePart and G.cutscenePart.start then
	local origPartStart = G.cutscenePart.start
	local origPartSkip = G.cutscenePart.skip
	local placed = setmetatable({}, { __mode = "k" }) -- part -> placement done (a skip after the start too)

	local function place(part)
		if not placed[part] and isClient() and part.cutscene and part.cutscene.parts and game.playerActor then
			placed[part] = true
			COOP.log.guard("cutscene placement", placeTeammate, part)
		end
	end

	G.cutscenePart.start = function(part, ...)
		place(part)

		return origPartStart(part, ...)
	end

	-- A skip (Escape, or the host's csskip) runs every unstarted action's skip, which snaps or walks it to its
	-- end point without part.start: debrief_level8 skipped through left the joiner on the lead's spot.
	G.cutscenePart.skip = function(part, ...)
		place(part)

		return origPartSkip(part, ...)
	end
end

-- A scene's close_door waits for the team (Tim, 2026-11-05: map10 confront_targets shut keycard_door_u_6 behind the lead
-- with the teammates still walking in through it). Held until every player stands where the scene puts it: the lead on
-- its end point B, each teammate on its own spot (arcSpot by rank, the same on every machine; B when it has none),
-- within DOOR_REACH; DOOR_HOLD_MAX s at most. The scene goes on meanwhile. Same rule on every screen (all know
-- everyone's position), so no machine closes it early. (Was "reached the walk start A": a teammate coming from the
-- far side of the door counted as past A and walked through the closed door.)
sw.DOOR_REACH = 40
sw.DOOR_HOLD_MAX = 15
local heldDoors = {} -- { action, plan, at }

local function teamInPlace(h)
	local m = h.plan[1]

	for _, q in ipairs(P.api.all()) do
		if not q.dead then
			local k = rank(q)
			local x, y = m.x, m.y

			if k > 0 then
				local sx, sy = arcSpot(h.plan, 1, k)

				x, y = sx or x, sy or y
			end

			if (q.x - x) ^ 2 + (q.y - y) ^ 2 > sw.DOOR_REACH ^ 2 then
				return false
			end
		end
	end

	return true
end

do
	local closeDoor = G.cutscenePart and G.cutscenePart.registeredActionsByID.close_door

	if closeDoor and closeDoor.start then
		local origStart = closeDoor.start

		closeDoor.start = function(a, ...)
			local cs = online() and a.part and a.part.cutscene
			local m = cs and cs.parts and sw.cutsceneMoves(cs) and planFor(cs)[1]
			local s = m and m.action.id ~= "snap_actor" and m.segs[1]

			if s then
				local h = { action = a, plan = planFor(cs), at = love.timer.getTime() }

				if not teamInPlace(h) then
					COOP.log.info(string.format("cutscene %s: %s held open until everyone is on their spot",
						tostring(cs.configID), tostring(a.doorID)))
					heldDoors[#heldDoors + 1] = h

					return
				end
			end

			return origStart(a, ...)
		end

		-- skip() calls start(): a skipped scene closes it at once (everyone is set down at the end anyway).
		closeDoor.skip = function(a)
			return origStart(a)
		end
	end
end

-- Host: a closed door a teammate reaches during a scene with a walk opens (Tim, 2026-11-05: the teammate's walk sets
-- its position and went through closed doors; opening it as the joiner played the hand sign and a keycard door refused).
-- The host owns doors: doInteractDoor straight, like the scene's own close_door (no key or lock check), and the door
-- stream carries it to every screen. Every 0.15 s while the scene runs.
local walkDoorsAt = 0
local walkDoorTried = setmetatable({}, { __mode = "k" }) -- door -> last try (a door that won't open isn't hammered)

function sw.tickWalkDoors()
	local cs = cutscene.state:getCutscene()
	local now = love.timer.getTime()

	if not (online() and session.isHost() and cs and sw.cutsceneMoves(cs)) or now - walkDoorsAt < 0.15 then
		return
	end

	walkDoorsAt = now

	local plan = planFor(cs)
	local m = plan[1]

	for _, q in ipairs(P.api.remotes()) do
		-- Only on its way: one standing on its spot next to the door would open it again after the scene closes it.
		local sx, sy

		if m then
			sx, sy = arcSpot(plan, 1, rank(q))
		end

		local arrived = m and (q.x - (sx or m.x)) ^ 2 + (q.y - (sy or m.y)) ^ 2 <= sw.DOOR_REACH ^ 2

		if not q.dead and not arrived then
			for _, d in ipairs(allDoors()) do
				if ((not d.opened and not d.moving) or (d.moving and d.closing)) and d.body and not d.body:isDestroyed() and d.doInteractDoor then
					local dx, dy = d.body:getPosition()

					if (dx - q.x) ^ 2 + (dy - q.y) ^ 2 <= sw.WALK_DOOR_R ^ 2 and now - (walkDoorTried[d] or -10) > 2 then
						walkDoorTried[d] = now
						COOP.log.info(string.format("cutscene: %s opens for %s walking in", tostring(d:getID()), tostring(q.coopNet)))
						COOP.log.guard("cutscene walk door", d.doInteractDoor, d, q)
					end
				end
			end
		end
	end
end

function sw.tickHeldDoors()
	for i = #heldDoors, 1, -1 do
		local h = heldDoors[i]
		local late = love.timer.getTime() - h.at > sw.DOOR_HOLD_MAX

		if late or teamInPlace(h) then
			table.remove(heldDoors, i)
			COOP.log.info(string.format("cutscene: %s closes now (%s)", tostring(h.action.doorID),
				late and "waited " .. sw.DOOR_HOLD_MAX .. " s" or "everyone on their spot"))
			COOP.log.guard("cutscene held door", function()
				local d = game.getObjectByID(h.action.doorID) -- gone after a level load: nothing to close

				if d and d.DOOR and d:shouldClose() then
					d:doInteractDoor(nil, h.action.instant)
				end
			end)
		end
	end
end

-- sw.trace: this screen's own player through its cutscenes since the last scene start: first and last position,
-- largest step between two frames (a teleport is a jump), walls crossed between samples 0.1 s apart.
sw.trace = nil

local function tickTrace(dt)
	local t, p = sw.trace, P[1]

	if not (t and p and cutscene.state:getCutscene()) then
		return
	end

	if t.lx then
		t.maxStep = math.max(t.maxStep, math.sqrt((p.x - t.lx) ^ 2 + (p.y - t.ly) ^ 2))
	end

	t.first = t.first or { p.x, p.y }
	t.lx, t.ly, t.n = p.x, p.y, t.n + 1
	t.t = t.t + dt

	if t.t >= 0.1 then
		t.t = 0

		if t.wx and not own.clearLine({ x = t.wx, y = t.wy }, p) then
			t.walls = t.walls + 1
		end

		t.wx, t.wy = p.x, p.y
	end
end

function sw.tickCutsceneMoves(dt)
	tickChain()
	tickWalker(dt)
	tickTrace(dt)
end

-- Shot plan (Tim, 2026-10-31): every screen shows the same shooter fire at the same NPC, in the scene's order, and
-- each shot lines up with the death it explains. fire_weapon.start fires the actor's real weapon (spread 0) at
-- whatever it faces (fire_weapon.lua:31-60); there is no damage switch, but its skip is the plain kill
-- (takeDamage 999 + doIndividualDeathCheck). So:
--   * the scene's player shots, in order, each with its target (shotTarget, else the NPC the player last turned to),
--     are read once when the scene starts (later parts' actions are gone by the time they fire);
--   * the host assigns each shot to a player (sw.assignShots, below) at its first shot, from where everyone stands
--     then, and sends the plan once: csplan { id, plan = { shooter rank per shot } }. A joiner whose shot comes first
--     waits PLAN_WAIT for it, then plans from its own view (logged);
--   * on every screen the assigned player fires that shot, aimed at that NPC: its own player or its copy here, with a
--     cosmetic bullet (flies, flashes, sounds; stops at an actor without damage, blood or impact sound: onHitBullet
--     below). Nobody else fires. A copy without a gun gets the scene's cutscene_mk23 for the scene (give_cutscene_weapon
--     arms game.playerActor only: on the joiner's screen the host's copy never fired, run 7 clip);
--   * the host makes the kill: its own real shot when the lead is assigned, else the hit that shot stands for
--     (takeDamage 999 with the host's player as attacker: the same route as its real bullet, so a goon owned by a
--     joiner dies there and syncs back). Joiners never fire for real.
sw.cosmeticFire = nil -- the cutscene whose shot is being fired right now (a bullet can hit inside fire())
sw.shotPlans = {} -- cutscene config ID -> { shooter rank per shot } (host: the one it sent; joiner: the one it got)
sw.PLAN_WAIT = 1.0

local function cosmetic(bullet)
	local cs = cutscene.state:getCutscene()

	return cs ~= nil and (sw.cosmeticFire == cs or bullet.coopCosmetic == cs)
end

for _, class in ipairs({ actor, actor.registeredByID and actor.registeredByID.goon }) do
	local orig = type(class) == "table" and rawget(class, "onHitBullet")

	if orig then
		class.onHitBullet = function(self, bullet, ...)
			if type(bullet) == "table" and cosmetic(bullet) then
				return nil -- the bullet goes inactive here, nothing else happens
			end

			return orig(self, bullet, ...)
		end
	end
end

-- Assignment, a pure function. kills = { {...}, ... } in order; shooters = { { rank = n, ... }, ... };
-- clear(shooter, kill) -> a clear line. Each kill goes to the shooter with a clear line that has fired the fewest so
-- far, ties to the lower rank (host 0 first); nobody with a line: the lead (rank 0). Returns { rank per kill }.
-- rnd (host in play, Tim 2026-11-05: "randomised between all players"): a random shooter among those with a clear line
-- instead of the fewest-fired one.
function sw.assignShots(kills, shooters, clear, rnd)
	local count, plan = {}, {}

	for i, k in ipairs(kills) do
		local best, bestN

		if rnd then
			local open = {}

			for _, s in ipairs(shooters) do
				if clear(s, k) then
					open[#open + 1] = s
				end
			end

			best = open[1] and open[rnd(#open)]
			bestN = 0
		end

		for _, s in ipairs(shooters) do
			local n = count[s.rank] or 0

			if not rnd and clear(s, k) and (not best or n < bestN or (n == bestN and s.rank < best.rank)) then
				best, bestN = s, n
			end
		end

		plan[i] = best and best.rank or 0
		count[plan[i]] = (count[plan[i]] or 0) + 1
	end

	return plan
end

do -- self-test (no Lua interpreter on the dev machine: runs at mod load, a failure is a boot error)
	local function run(nk, ranks, blocked)
		local kills, shooters = {}, {}

		for i = 1, nk do
			kills[i] = { i = i }
		end

		for _, r in ipairs(ranks) do
			shooters[#shooters + 1] = { rank = r }
		end

		return table.concat(sw.assignShots(kills, shooters, function(s, k)
			return not (blocked or {})[s.rank .. ":" .. k.i]
		end), ",")
	end

	assert(run(3, { 0, 1 }) == "0,1,0", "2 players, 3 open kills alternate")
	assert(run(3, { 1, 0, 2 }) == "0,1,2", "3 players: one each, host first")
	assert(run(3, { 0, 1 }, { ["1:2"] = true }) == "0,0,1", "a blocked line skips that player")
	assert(run(2, { 0, 1, 2, 3 }, { ["0:1"] = true, ["0:2"] = true }) == "1,2", "4 players, host walled off")
	assert(run(1, { 0, 1 }, { ["0:1"] = true, ["1:1"] = true }) == "0", "nobody in sight: the lead")
	assert(run(4, { 0, 1, 2 }, { ["2:1"] = true, ["2:2"] = true, ["2:3"] = true, ["2:4"] = true }) == "0,1,0,1", "one never in sight")
end

local shotLists = setmetatable({}, { __mode = "k" }) -- cutscene object -> { { action, target }, ... }

-- At the scene's first part, while every action is still there: its player shots in order with their targets.
-- map10 kill_targets: ncguy_u_2, ncguy_u_1, ncguy_u_3.
local function readShots(cs)
	if shotLists[cs] or not cs.parts then
		return
	end

	local list, face = {}, nil

	for _, part in ipairs(cs.parts) do
		for _, a in ipairs(part.actions) do
			if a.player and a.id == "face_actor" and not a.facePlayer then
				face = a.faceTarget
			elseif a.player and a.id == "fire_weapon" then
				list[#list + 1] = { action = a, target = a.shotTarget or face }
				a.coopShot = #list
			end
		end
	end

	shotLists[cs] = list

	if session.isHost() then
		sw.shotPlans[cs.configID] = nil -- a replay of the scene plans afresh (a joiner keeps what the host sends)
	end
end

local function byRank(r)
	for _, p in ipairs(P.api.all()) do
		if rank(p) == r then
			return p
		end
	end
end

local function planHere(cs)
	local kills, shooters = {}, {}

	for i, k in ipairs(shotLists[cs] or {}) do
		kills[i] = { i = i, o = k.target and game.getObjectByID(k.target) }
	end

	for _, p in ipairs(P.api.all()) do
		if not p.dead then
			shooters[#shooters + 1] = { rank = rank(p), p = p }
		end
	end

	local function clear(s, k)
		return k.o ~= nil and own.clearLine(s.p, k.o)
	end

	local plan = sw.assignShots(kills, shooters, clear, session.isHost() and math.random or nil)
	-- Others firing with it (Tim): EXTRA_ALL of the shots everyone with a line, EXTRA_ONE one more of them, else none.
	-- extra[i] = "r,r" (ranks), "" for none; cosmetic like every teammate shot, the kill stays the planned one.
	local extra = {}

	for i, k in ipairs(kills) do
		local open = {}

		for _, sh in ipairs(shooters) do
			if sh.rank ~= plan[i] and clear(sh, k) then
				open[#open + 1] = sh.rank
			end
		end

		local roll, pick = session.isHost() and math.random() or 1, {}

		if #open > 0 and roll < sw.EXTRA_ALL then
			pick = open
		elseif #open > 0 and roll < sw.EXTRA_ALL + sw.EXTRA_ONE then
			pick = { open[math.random(#open)] }
		end

		extra[i] = table.concat(pick, ",")
	end

	return plan, extra
end

sw.EXTRA_ALL = 0.15
sw.EXTRA_ONE = 0.35
sw.EXTRA_SPREAD = 0.1 -- s: extra shooters fire 0..this after the planned one
sw.shotExtra = {} -- cutscene config ID -> { "r,r" per shot }

session.on("csplan", function(msg)
	if isClient() and type(msg.id) == "string" and type(msg.plan) == "table" then
		sw.shotPlans[msg.id] = msg.plan
		sw.shotExtra[msg.id] = type(msg.extra) == "table" and msg.extra or nil
		COOP.log.info("cutscene " .. msg.id .. ": shot plan from the host: " .. table.concat(msg.plan, ","))
	end
end)

local function aimAt(p, o)
	local ox, oy = o:getPos()
	local ang = math.atan2(oy - p.y, ox - p.x)

	-- As face_actor with "snap": look angle (the shot's angle), target angle and the body turn at once.
	p:setLookAngle(math.deg(ang))
	p:setTargetViewAngle(ang)
	p:setAngleRotation(math.deg(ang))
end

-- fn fires; the bullets it makes are marked cosmetic for the rest of their flight (at creation, below).
local function cosmeticFire(cs, fn, ...)
	sw.cosmeticFire = cs

	local r = { pcall(fn, ...) }

	sw.cosmeticFire = nil

	if not r[1] then
		error(r[2], 0)
	end

	return unpack(r, 2)
end

-- Bullets are pooled (weapon._createBullet: bulletBuffer:retrieve()): a flag set on a bullet after it flew stayed on it,
-- and the old tagging (bullets added to game.activeBullets during the call) could catch the wrong one. Every bullet
-- gets its flags as it is made: cosmetic (nil for a real one) and, for the host's real scripted shot, which shot it
-- is (sw.realShot) so its hit is logged.
sw.realShot = nil

do
	local base = weapons.registeredByID and weapons.registeredByID.base_weapon
	local orig = base and base._createBullet

	if orig then
		base._createBullet = function(self, ...)
			local b = orig(self, ...)

			if type(b) == "table" then
				b.coopCosmetic, b.coopReal = sw.cosmeticFire, sw.realShot
			end

			return b
		end
	else
		COOP.log.error("base_weapon._createBullet not found; cosmetic bullets may be mis-flagged")
	end

	local bullet = G.objects.registeredByID.bullet
	local origHit = bullet and bullet.onHitSurface

	if origHit then
		bullet.onHitSurface = function(self, fixture, ...)
			local real = self.coopReal

			if real then
				self.coopReal = nil

				local u = fixture and fixture:getUserData()

				COOP.log.info(string.format("cutscene: real shot %d at %s hit %s (cosmetic flag %s)", real.shot, tostring(real.target),
					u and tostring(u.getID and u:getID() or u.class) or "a wall", tostring(cosmetic(self))))
			end

			return origHit(self, fixture, ...)
		end
	end
end

local tempGuns = {} -- { p, w }: cutscene guns handed to copies, taken back when the scene is over

-- Pose hold: from the first part of a scene where the lead moves until this screen's scene is over, a copy that a
-- scene step turned (facing below, its planned shot) keeps that angle instead of its streamed look; a copy no step
-- turned yet follows its owner as before (it faces where it walks). The gun is not held: the stream carries it.
sw.poseHold = false
local holdLook = {} -- network ID -> radians

function sw.poseLook(n)
	return sw.poseHold and holdLook[n] or nil
end

local function turnCopy(p, ang)
	local n = P.api.netId(p)

	if n then
		holdLook[n] = ang
	end
end

local shotsDone = setmetatable({}, { __mode = "k" }) -- cutscene object -> shots fired so far

local function releasePose()
	sw.poseHold = false
	holdLook = {}
end

local function tickPoseHold()
	if sw.poseHold and not cutscene.state:getCutscene() then
		releasePose()
	end
end

-- p fires one cosmetic shot at o (this screen's own player directly, a copy from a context swap: recoil, HUD and
-- skill gains stay off this screen, coop/camera.lua).
local function cosmeticShot(p, o, cs, quiet)
	if not p or p.dead then
		return
	end

	local function go()
		local w = p:getWeapon()

		if not (w and w.fire) then
			w = weapons:instantiate("cutscene_mk23")
			p:addWeapon(w, false, true)
			tempGuns[#tempGuns + 1] = { p, w }
			w = p:getWeapon() or w
		end

		local mag, spread, real, noise = w.mag, w.spread, w.realSpread, w.noiseRadius

		if o then
			aimAt(p, o)

			if p ~= P[1] then
				local ox, oy = o:getPos()

				turnCopy(p, math.atan2(oy - p.y, ox - p.x)) -- the stream would swing it back to its owner's last look
			end
		end

		w.mag = math.max(mag or 0, 1) -- an empty gun would click instead of flash
		w.spread, w.realSpread = 0, 0

		if quiet then
			w.noiseRadius = 0
		end

		cosmeticFire(cs, w.fire, w)

		w.mag, w.spread, w.realSpread, w.noiseRadius = mag, spread, real, noise
	end

	if p == P[1] then
		COOP.log.guard("cutscene shot", go)
	else
		context.run(p, CONTROLLER, go)
	end
end

events:addFunctionReceiver({}, function()
	for _, t in ipairs(tempGuns) do
		COOP.log.guard("cutscene gun back", function()
			if t[1]:isValid() then
				t[1]:removeWeapon(t[2], false)
			end

			t[2]:remove()
		end)
	end

	tempGuns = {}
end, cutscene.EVENTS.CLEANUP_DONE)

local pendingShots = {} -- joiner: shots waiting for the host's plan
local pendingKills = {} -- host: scripted targets to check after their shot
sw.KILL_GRACE = 0.5

-- The i-th shot of the scene on this screen, by its assigned player.
local function playShot(a, cs, origFireStart)
	local list = shotLists[cs] or {}
	local i = a.coopShot or 0
	local plan = sw.shotPlans[cs.configID]

	if not plan then
		local extra

		plan, extra = planHere(cs)
		sw.shotPlans[cs.configID] = plan
		sw.shotExtra[cs.configID] = extra

		if session.isHost() then
			session.send({ t = "csplan", id = cs.configID, plan = plan, extra = sw.shotExtra[cs.configID] }, true)
			COOP.log.info("cutscene " .. tostring(cs.configID) .. ": shot plan sent: " .. table.concat(plan, ","))
		else
			COOP.log.info("cutscene " .. tostring(cs.configID) .. ": no plan from the host in time, planned here: " .. table.concat(plan, ","))
		end
	end

	shotsDone[cs] = math.max(shotsDone[cs] or 0, i)

	local r = plan[i] or 0
	local id = list[i] and list[i].target
	local o = id and game.getObjectByID(id)
	local shooter = byRank(r) or P[1]

	local held = {}

	for _, p in ipairs(P.api.all()) do
		held[#held + 1] = "P" .. tostring(P.api.netId(p)) .. "=" .. tostring(p.weapon and p.weapon:getID() or "none")
	end

	COOP.log.info(string.format("cutscene %s: shot %d of %d at %s by P%s (holding: %s)", tostring(cs.configID), i, #list,
		tostring(id), tostring(P.api.netId(shooter)), table.concat(held, " ")))

	if session.isHost() and r == 0 then
		if o then
			aimAt(P[1], o)

			local ox, oy = o:getPos()

			COOP.log.info(string.format("cutscene: real shot %d: aim %.1f deg, target at %.1f deg", i, P[1]:getShootAngle(),
				math.deg(math.atan2(oy - P[1].y, ox - P[1].x))))
		end

		sw.realShot = { shot = i, target = id }
		COOP.log.guard("cutscene real shot", origFireStart, a) -- the scene's own shot
		sw.realShot = nil
	else
		a:setupActor()
		a:addRevertableActor() -- what fire_weapon.start does before it fires

		cosmeticShot(shooter, o, cs, a.quiet)
	end

	-- Teammates firing with it (sw.shotExtra), each 0..EXTRA_SPREAD s after, the same delays on every screen.
	local ex = sw.shotExtra[cs.configID]

	for r2 in tostring(ex and ex[i] or ""):gmatch("%d+") do
		local q, n = byRank(tonumber(r2)), tonumber(r2)

		if q then
			sw.later(((i * 7 + n * 13) % 10) / 10 * sw.EXTRA_SPREAD, function()
				if cutscene.state:getCutscene() == cs then
					COOP.log.info(string.format("cutscene %s: shot %d, P%s fires with it", tostring(cs.configID), i, tostring(P.api.netId(q))))
					cosmeticShot(q, o, cs, a.quiet)
				end
			end)
		end
	end

	-- The kill is the script's, whoever fired: a real shot can miss (run 12: ncguy_u_3 lived on both screens). Only an
	-- NPC the scene names as this shot's target (shotTarget: the one fire_weapon.skip kills) and only after KILL_GRACE,
	-- so a bullet on its way lands first and an NPC the scene spares is never touched. A teammate's cosmetic shot
	-- can't kill: its target is killed now (same rule: named target only).
	if session.isHost() and o and a.shotTarget == id then
		pendingKills[#pendingKills + 1] = { o = o, at = love.timer.getTime() + (r == 0 and sw.KILL_GRACE or 0) }
	end
end

local function tickPendingKills()
	local now = love.timer.getTime()

	for n = #pendingKills, 1, -1 do
		local k = pendingKills[n]

		if now >= k.at then
			table.remove(pendingKills, n)

			if k.o:isValid() and not k.o.dead then
				COOP.log.info("cutscene: " .. tostring(k.o:getID()) .. " still stands after its scripted shot, killed as the skip does")
				COOP.log.guard("cutscene kill", function()
					k.o:takeDamage(999, actor.DAMAGE_TYPE.BULLET, P[1], P[1]:getWeapon())
					game.worldObject:doIndividualDeathCheck(k.o)
				end)
			end
		end
	end
end

local function tickPendingShots()
	local now = love.timer.getTime()

	for n = #pendingShots, 1, -1 do
		local s = pendingShots[n]

		if cutscene.state:getCutscene() ~= s.cs then
			table.remove(pendingShots, n)
		elseif sw.shotPlans[s.cs.configID] or now - s.at > sw.PLAN_WAIT then
			table.remove(pendingShots, n)
			COOP.log.guard("cutscene shot", playShot, s.a, s.cs)
		end
	end
end

local origTickMoves = sw.tickCutsceneMoves

function sw.tickCutsceneMoves(dt)
	origTickMoves(dt)
	tickPendingShots()
	tickPendingKills()
	tickPoseHold()
end

if G.cutscenePart and G.cutscenePart.start then
	local origStart = G.cutscenePart.start

	G.cutscenePart.start = function(part, ...)
		local cs = part.cutscene

		if cs and cs.parts and part == cs.parts[1] then
			COOP.log.guard("cutscene shots", readShots, cs)

			if not sw.trace or love.timer.getTime() >= chainUntil then -- a chained scene (kill_targets) keeps the trace
				sw.trace = { n = 0, maxStep = 0, walls = 0, t = 0 }
			end

			if online() and sw.cutsceneMoves(cs) then
				sw.poseHold = true
			end
		end

		return origStart(part, ...)
	end
end

do
	local fireAction = G.cutscenePart and G.cutscenePart.registeredActionsByID.fire_weapon

	if fireAction then
		local origFireStart = fireAction.start

		fireAction.start = function(a, ...)
			local cs = a.part and a.part:getCutscene()

			if not (online() and a.player and game.playerActor and cs and a.coopShot and sw.cutsceneMoves(cs)) then
				return origFireStart(a, ...)
			end

			if isClient() and not sw.shotPlans[cs.configID] then
				a:setupActor()
				a:addRevertableActor()
				pendingShots[#pendingShots + 1] = { a = a, cs = cs, at = love.timer.getTime() }

				return
			end

			return playShot(a, cs, origFireStart)
		end
	else
		COOP.log.error("cutscene fire_weapon action not found; shot plan off")
	end
end

-- Facing (Tim, runs 8-10): a scene's face steps turn game.playerActor only. A teammate copy turns too, at the same
-- step: to the NPC of its next planned shot (the shot plan), else to the NPC the lead turns to; and keeps that angle
-- (pose hold above) instead of its streamed look until the scene ends. Its gun needs nothing here: the stream's "wep"
-- carries the owner's real one, a cutscene-only gun included (sync_players makes it). Same scenes as placement and
-- the shot plan (the lead moves, or the chain of such a scene).
do
	local actions = G.cutscenePart and G.cutscenePart.registeredActionsByID or {}

	local MIRROR = {
		-- A copy turns to its next planned shot's NPC (the shot plan), else to the NPC the lead turns to.
		face_actor = function(a, p)
			if a.facePlayer then
				return
			end

			local cs = a.part:getCutscene()
			local plan, list, r = sw.shotPlans[cs.configID], shotLists[cs] or {}, rank(p)
			local o = a.target

			for i = (shotsDone[cs] or 0) + 1, #list do
				if plan and plan[i] == r then
					o = game.getObjectByID(list[i].target) or o

					break
				end
			end

			if o then
				aimAt(p, o)

				local ox, oy = o:getPos()

				turnCopy(p, math.atan2(oy - p.y, ox - p.x))
			end
		end,
		set_look_angle = function(a, p)
			p:setTargetViewAngle(math.rad(a.lookAng))
			turnCopy(p, math.rad(a.lookAng))
		end,
	}

	for id, mirror in pairs(MIRROR) do
		local class = actions[id]
		local orig = class and class.start

		if orig then
			class.start = function(a, ...)
				local r = { orig(a, ...) }
				local cs = a.part and a.part:getCutscene()
				if a.player and online() and cs and sw.cutsceneMoves(cs) then
					for _, p in ipairs(P.api.others()) do
						if P.api.isCoopPlayer(p) and not p.dead then
							context.run(p, CONTROLLER, mirror, a, p)
						end
					end
				end

				return unpack(r)
			end
		else
			COOP.log.error("cutscene " .. id .. " not found; teammates don't turn with it")
		end
	end
end

-- While this screen's own player walks to its spot, the scene's face/aim steps for "the player" are overridden by the
-- walk's heading every frame: remember the NPC, stopWalk turns to it on arrival.
do
	local acts = G.cutscenePart and G.cutscenePart.registeredActionsByID or {}

	-- A fixed angle the scene gave the player while it was still walking (set_look_angle): the walk's heading overwrote
	-- it, and the joiner arrived looking the wrong way (Tim 2026-11-22).
	local sla = acts.set_look_angle
	local origSla = sla and sla.start

	if origSla and not sla.coopOrig then
		sla.coopOrig = origSla

		sla.start = function(a, ...)
			if walker and (a.player or a.actor == P[1]) and tonumber(a.lookAng) then
				walker.lastFace, walker.lastAng = nil, math.rad(a.lookAng)
			end

			return origSla(a, ...)
		end
	end

	for id, field in pairs({ face_actor = "faceTarget", fire_weapon = "shotTarget" }) do
		local cls = acts[id]
		local orig = cls and cls.start

		if orig then
			cls.start = function(a, ...)
				local o = a.player and ((id == "face_actor" and a.target) or (type(a[field]) == "string" and a[field] ~= ""
					and game.getObjectByID(a[field])))

				if walker and o then
					walker.lastFace, walker.lastAng = o, nil
				end

				if o and online() then
					sw.aimChecks[#sw.aimChecks + 1] = { at = love.timer.getTime() + sw.AIM_CHECK_AFTER, o = o, what = id }
				end

				return orig(a, ...)
			end
		end
	end
end

-- sw.later(s, fn): fn after s seconds (sw.tick). Callers check their scene is still running.
local laterQ = {}

function sw.later(s, fn)
	laterQ[#laterQ + 1] = { at = love.timer.getTime() + s, fn = fn }
end

function sw.tickLater()
	local now = love.timer.getTime()

	for i = #laterQ, 1, -1 do
		local q = laterQ[i]

		if now >= q.at then
			table.remove(laterQ, i)
			COOP.log.guard("cutscene later", q.fn)
		end
	end
end

-- The scene's animation steps for "the player" (Tim, 2026-11-05: only the player itself unholstered or moved its arms,
-- its teammates on that screen stood still): every teammate copy here plays it too, ANIM_SPREAD s at most after it,
-- a fixed delay per teammate and step (the same on every screen). Same scenes as placement (the lead moves).
sw.ANIM_SPREAD = 0.2

do
	local acts = G.cutscenePart and G.cutscenePart.registeredActionsByID or {}
	local tdas = G.tdas
	local stepNo = setmetatable({}, { __mode = "k" }) -- cutscene -> animation steps so far

	local ANIM = {
		play_animation_action = function(a, p)
			local id = tdas and a.animation and tdas.countByName[a.animation]

			if not id then
				return
			end

			local kind = a.looping and tdas.ANIMATION_TYPES.LOOP or tdas.ANIMATION_TYPES.PLAYONCE

			if a.gesture then
				p:playGesture(id, kind)
			else
				p:setAnimation(id, a.playSpeed, kind, true)
			end
		end,
		holster_weapon = function(a, p)
			if p.holsterWeapon then
				p:holsterWeapon()
			end
		end,
	}

	for id, fn in pairs(ANIM) do
		local cls = acts[id]
		local orig = cls and cls.start

		if orig then
			cls.start = function(a, ...)
				local r = { orig(a, ...) }
				local cs = a.part and a.part:getCutscene()

				if a.player and online() and cs and sw.cutsceneMoves(cs) then
					local k = (stepNo[cs] or 0) + 1

					stepNo[cs] = k

					for _, p in ipairs(P.api.others()) do
						if P.api.isCoopPlayer(p) and not p.dead then
							local n = P.api.netId(p) or 0

							local d = ((k * 31 + n * 17) % 20) / 20 * sw.ANIM_SPREAD

							sw.later(d, function()
								if cutscene.state:getCutscene() == cs and not p.dead and p:isValid() then
									COOP.log.info(string.format("cutscene %s: %s %s on P%d's copy, %.2f s after", tostring(cs.configID), id,
										tostring(a.animation or ""), n, d))
									context.run(p, CONTROLLER, fn, a, p)
								end
							end)
						end
					end
				end

				return unpack(r)
			end
		else
			COOP.log.error("cutscene " .. id .. " not found; teammates don't play it")
		end
	end
end

-- Aim log (diagnostic, Tim 2026-11-05: "aiming is fully fucked up", unclear who): AIM_CHECK_AFTER s after each face/aim
-- step for "the player", every player on this screen: its view angle against the angle to the step's NPC.
sw.AIM_CHECK_AFTER = 0.6
sw.aimChecks = {}

function sw.tickAimChecks()
	local now = love.timer.getTime()

	for i = #sw.aimChecks, 1, -1 do
		local c = sw.aimChecks[i]

		if now >= c.at then
			table.remove(sw.aimChecks, i)

			local o = c.o
			local ox, oy

			if o.getPos then
				ox, oy = o:getPos()
			end
			local parts = {}

			for _, q in ipairs(ox and P.api.all() or {}) do
				local want = math.deg(math.atan2(oy - q.y, ox - q.x))
				local off = ((q:getShootAngle() or 0) - want + 180) % 360 - 180

				parts[#parts + 1] = string.format("P%s%s off %.0f%s", tostring(P.api.netId(q)), q == P[1] and "(me)" or "", off,
					walker and q == P[1] and " walking" or "")
			end

			COOP.log.info(string.format("aimcheck %s at %s: %s", c.what, tostring(o.getID and o:getID()), table.concat(parts, ", ")))
		end
	end
end

-- Cutscene pacing. Everyone plays the host's cutscene, each at their own pace (dialogue, loadout menu).
-- Whoever is done first waits - input off, banner - until all are done, so everyone continues together
-- and nobody wanders off while another is still talking. While a cutscene runs anywhere nobody takes
-- damage (checked wherever a hit is applied), so a cutscene can't be lost or be a death trap.
-- Joiners report their own cutscene to the host (csstate); the host sends everyone one combined state:
-- "someone (host or a joiner) is still in the cutscene" / "someone is still loading", so joiners wait for
-- each other too.
local FREEZE = {} -- game DT blocker key: the waiting side's world stands still (NPCs too) until all are ready

sw.joinerCs = {} -- host: network ID -> { on, id } as that joiner last reported

sw.MAX_CS_WAIT = 90 -- seconds; never hold a player longer than this for the other's cutscene

session.on("csstate", function(msg)
	if session.isHost() then
		sw.joinerCs[msg.n] = { on = msg.on and true or false, id = msg.id, lo = msg.lo, dl = msg.dl }
	else
		sw.remoteCs = msg.on and true or false
		sw.remoteLoad = msg.ld and true or false
		sw.status = type(msg.st) == "table" and msg.st or nil
	end
end)

session.onPlayer(function(event, n)
	if event == "left" then
		sw.joinerCs[n] = nil
		sw.loMenu[n] = nil
	end
end)

-- A joiner that just loaded in missed the combined state sent before: send it again.
session.on("loaded", function()
	sw.sentCs = nil
end)

-- Waiting is for the cutscene everyone played. A joiner stuck in something else (a cutscene it started
-- alone, one that never got its host data) must not hold the others: that showed the banner with no cutscene.
local function friendInSameCutscene()
	if session.isClient() then
		return sw.remoteCs and true or false
	end

	for _, c in pairs(sw.joinerCs) do
		if c.on and (c.id == nil or c.id == sw.lastCsId) then
			return true
		end
	end

	return false
end

-- Someone hasn't loaded the world they were sent yet (host: from its own list; joiner: as the host says).
local function friendLoading()
	if session.isClient() then
		return sw.remoteLoad and true or false
	end

	if not session.isHost() then
		return false
	end

	-- One whose world sync ran past its cap (snapshot.SYNC_CAP) is no longer waited for: it catches up.
	for n in pairs(COOP.net.players.awaiting) do
		if not COOP.net.snapshot.syncLate[n] then
			return true
		end
	end

	return false
end

function sw.anyCutscene()
	return online() and (sw.localCs or sw.remoteCs or friendLoading()) and true or false
end

-- No team damage while anyone is in a cutscene, loading or picking a loadout, nor for FF_GRACE seconds after:
-- target practice right after a scene (IV1R prologue) downed a teammate standing in front. Checked where the hit is applied.
sw.FF_GRACE = 5
sw.loMenu = {} -- host: network ID -> that joiner's new-player loadout screen is open
sw.ffOffUntil = 0

local function anyoneBusy()
	if sw.anyCutscene() or G.loadoutSelectionMenu.loadoutMenuOpen or next(sw.loMenu) then
		return true
	end

	for _, c in pairs(sw.joinerCs) do
		if c.on then
			return true
		end
	end

	return false
end

function sw.friendlyFireOff()
	if not online() then
		return false
	end

	-- PVP: the 5s grace after a loadout, and hub maps that never allow team damage, were spawn invulnerability.
	local pvpOn = COOP.native and COOP.native.G and COOP.native.G.PVP

	if pvpOn and pvpOn.match and pvpOn.phase == "live" then
		return false
	end

	-- Hub levels (the safehouse: iv2_hideout, iv1_hideout2) don't track kills and start everyone unarmed in the
	-- game; no team damage there at all, punches included.
	local cfg = game.worldObject and game.worldObject:getMapConfig()

	if cfg and cfg.trackKills == false then
		return true
	end

	if anyoneBusy() then
		sw.ffOffUntil = love.timer.getTime() + sw.FF_GRACE
	end

	return love.timer.getTime() < sw.ffOffUntil
end

-- Why this side waits (for the log): who is still loading, who is in which cutscene.
local function waitReason()
	local parts = {}

	for n in pairs(COOP.net.players.awaiting) do
		parts[#parts + 1] = "P" .. tostring(n) .. " loading"
	end

	for n, c in pairs(sw.joinerCs) do
		if c.on then
			parts[#parts + 1] = "P" .. tostring(n) .. " in cutscene " .. tostring(c.id)
		end
	end

	local syncN = COOP.net.snapshot.syncingOther()

	if syncN then
		parts[#parts + 1] = "P" .. tostring(syncN) .. " syncing"
	end

	-- Joiner: who and why from the host's per-player status ("someone loading (host says)" was the host itself on its
	-- "Press any key" screen, 2026-10-26).
	for _, e in ipairs(session.isClient() and sw.status or {}) do
		if e[2] ~= "ready" and e[1] ~= session.myId() then
			parts[#parts + 1] = "P" .. tostring(e[1]) .. " " .. tostring(e[2]) .. " (host says)"
		end
	end

	if sw.remoteCs and not sw.status then
		parts[#parts + 1] = "someone in a cutscene (host says)"
	end

	if sw.remoteLoad and not sw.status then
		parts[#parts + 1] = "someone loading (host says)"
	end

	return #parts > 0 and table.concat(parts, ", ") or "nothing listed"
end

local function setFrozen(on)
	-- 2026-10-07: a host stayed frozen after a mission-failed reset; the log now says what it waited for, and every
	-- 5 s while it lasts.
	local now = love.timer.getTime()

	if on and sw.frozen and now - (sw.waitLoggedAt or now) >= 5 then
		sw.waitLoggedAt = now
		COOP.log.info(string.format("still waiting for teammates (%.0f s): %s", now - sw.waitSince, waitReason()))
	end

	if on ~= sw.frozen then
		if on then
			sw.waitSince, sw.waitLoggedAt, sw.waitWhy = now, now, waitReason()
			COOP.log.info("waiting for teammates: " .. sw.waitWhy)
		else
			COOP.log.info(string.format("done waiting for teammates after %.1f s (was: %s)", now - (sw.waitSince or now), tostring(sw.waitWhy)))
		end

		sw.frozen = on

		if on then
			G.love.addGameDTBlocker(FREEZE)
		else
			G.love.removeGameDTBlocker(FREEZE)
		end
	end
end

sw.setFrozen = setFrozen

-- What each player is doing, for the waiting banner: the host builds it (its own state + what joiners report) and
-- sends it with csstate. Joiners used to be told only "someone is loading / in a cutscene": a loadout pick read
-- "finish the cutscene", and nobody knew who they waited for.
local STATUS_TEXT = {
	loading = "loading",
	key = "on the loading screen",
	loadout = "picking a loadout",
	dialogue = "in a conversation",
	cutscene = "watching the cutscene",
}
local STATUS_ORDER = { "loading", "key", "loadout", "dialogue", "cutscene" }

local function dialogueOpen()
	local dh = G.dialogueHandler

	return dh and dh.currentDialogue ~= nil and not dh.currentDialogue.finished or false
end

-- The host itself not in the level yet: loading, on "press any key", or resetting. Joiners hold for this too (they
-- loaded faster and walked around a world the host wasn't in yet).
local function hostNotIn()
	local ls = G.loadingScreen

	if ls and (ls:isActive() or (ls.finished and not ls.REMOVED)) then
		return ls:isActive() and not ls.finished and "loading" or "key"
	end

	if not game.worldObject or game.worldObject.isResetting then
		return "loading"
	end
end

local function hostStatus(nowCs)
	local list = {}
	local own = hostNotIn() or (G.loadoutSelectionMenu.loadoutMenuOpen and "loadout") or (dialogueOpen() and "dialogue")
		or (nowCs and "cutscene") or nil

	list[#list + 1] = { 1, own or "ready" }

	for _, n in ipairs(session.peerIds()) do
		local c = sw.joinerCs[n]
		local what = COOP.net.players.awaiting[n] and "loading" or sw.loMenu[n] and "loadout"
			or c and (c.lo and "loadout" or c.dl and "dialogue" or (c.on and (c.id == nil or c.id == sw.lastCsId) and "cutscene"))
			or nil

		list[#list + 1] = { n, what or "ready" }
	end

	return list
end

local function nameFor(n)
	if n == session.myId() then
		return COOP.T("You")
	end

	return session.playerName(n) or ("P" .. tostring(n))
end

-- Headline (the slowest other player and why) and one line per player.
local function waitBanner()
	local list = session.isHost() and sw.hostList or sw.status

	if not list then
		return nil
	end

	local who, why

	for _, want in ipairs(STATUS_ORDER) do
		for _, e in ipairs(list) do
			if e[2] == want and e[1] ~= session.myId() then
				who, why = e[1], want
				break
			end
		end

		if who then
			break
		end
	end

	if not who then
		return nil
	end

	local lines = {}

	for _, e in ipairs(list) do
		local r, g, b = 0.85, 0.85, 0.85

		if e[2] == "ready" then
			r, g, b = 0.45, 0.9, 0.45
		end

		local text = e[2] == "ready" and COOP.T("ready") or COOP.T(STATUS_TEXT[e[2]] or e[2])

		lines[#lines + 1] = { nameFor(e[1]) .. ": " .. text, r, g, b }
	end

	return COOP.T("Waiting for %s: %s", nameFor(who), COOP.T(STATUS_TEXT[why])), lines
end

local function paceCutscenes()
	-- A cutscene the host started that this client hasn't been able to play yet counts as running here.
	local cs = cutscene.state:getCutscene()
	local nowCs = cs ~= nil or sw.pendingCs ~= nil
	local nowId = cs and cs.configID or sw.pendingCs

	if cs then
		sw.lastCsId = cs.configID
	end

	local lo, dl = G.loadoutSelectionMenu.loadoutMenuOpen and true or false, dialogueOpen()

	if session.isClient() then
		if nowCs ~= sw.localCs or nowId ~= sw.localCsId or lo ~= sw.localLo or dl ~= sw.localDl then
			session.send({ t = "csstate", on = nowCs, id = nowId, lo = lo, dl = dl }, true)
		end
	else
		local hostOut = hostNotIn() ~= nil
		local on, ld = nowCs or friendInSameCutscene(), friendLoading() or hostOut
		local list = hostStatus(nowCs)
		local key = tostring(on) .. tostring(ld)

		for _, e in ipairs(list) do
			key = key .. e[1] .. e[2]
		end

		sw.hostList = list

		if key ~= sw.sentCs then
			sw.sentCs = key
			session.send({ t = "csstate", on = on, ld = ld, st = list }, true)
		end
	end

	sw.localCs, sw.localCsId, sw.localLo, sw.localDl = nowCs, nowId, lo, dl

	local p = P[1]
	local text = nil

	-- Never while this machine's own loading screen is still loading: the freeze stops the game clock the world
	-- setup runs on, so a host waiting for its joiners never finished "Initializing world" (and the joiners
	-- waited for the host: stuck until the cap, 2026-10-07, new campaign with 2 joiners). The wait happens once
	-- this side is in the level.
	local ownLoad = G.loadingScreen and G.loadingScreen:isActive()

	local waitWhy

	-- A joiner whose world is being replaced by the host's ("Syncing with host..."): frozen like any other wait,
	-- it walked around for 10-20 s in a world about to be thrown away (playtest 2026-10-26).
	local syncing = isClient() and COOP.net.snapshot and COOP.net.snapshot.syncing
	-- Another player's world being replaced (snapshot.startSync): everyone stands still until it is in, so nothing
	-- happens in a world that player doesn't have yet.
	local syncN = COOP.net.snapshot.syncingOther()

	-- Joiner: the host's player in a cutscene (player_dummy) for over half a second while this one isn't in it (the
	-- scene never reached it, or it finished first): it waits too, instead of walking around (Tim 2026-11-22).
	local hs = isClient() and COOP.net.players.states[HOST_ID]
	local tnow = love.timer.getTime()

	sw.hostDummyAt = hs and hs.st == "player_dummy" and (sw.hostDummyAt or tnow) or nil

	local hostScripted = sw.hostDummyAt ~= nil and tnow - sw.hostDummyAt > 0.5

	if not nowCs and not ownLoad and p and not p.dead and p == game.playerActor then
		if syncing then
			waitWhy = "sync"
		elseif syncN then
			waitWhy = "syncother"
		elseif friendLoading() then
			waitWhy = "load"
		elseif friendInSameCutscene() or hostScripted then
			waitWhy = "cutscene"
		end
	end

	-- Who and why, from the per-player status; the old generic lines if there is none yet.
	local lines

	if waitWhy == "sync" then
		text = "Syncing with host..."
	elseif waitWhy == "syncother" then
		text = COOP.T("Syncing %s...", nameFor(syncN))
	elseif waitWhy then
		text, lines = waitBanner()
		text = text or (waitWhy == "load" and "Waiting for a teammate to load in" or "Waiting for teammates to finish the cutscene")
	end

	-- The host leads (Tim, 2026-10-20): done with a cutscene, it skips the rest for a joiner still in it - every
	-- second, so a joiner whose copy started later (joined during the host's intro dialogue) gets skipped too, which
	-- the host's own skip arrived too early for; it held the host 14 s and the joiner had to hold Escape. Only what
	-- can't be skipped is waited for: the joiner's loadout pick.
	-- "Done" means really done: a level intro's dialogue runs before its cutscene object, so the host counts as out
	-- of the cutscene while still reading it (regress intro_loadout caught the joiner skipped from under it).
	local dh = G.dialogueHandler
	local hostBusy = (dh and dh.currentDialogue ~= nil and not dh.currentDialogue.finished) or G.loadoutSelectionMenu.loadoutMenuOpen

	if waitWhy == "cutscene" and session.isHost() and not hostBusy and love.timer.getTime() - (sw.skipNudgeAt or 0) > 1 then
		sw.skipNudgeAt = love.timer.getTime()
		session.send({ t = "csskip", id = sw.lastCsId }, true)
	end

	-- Cap: whatever goes wrong on the other side, nobody stays frozen for good.
	sw.waitedFor = text and (sw.waitedFor or 0) + love.timer.getDelta() or 0

	if sw.waitedFor > sw.MAX_CS_WAIT then
		if sw.waitedFor - love.timer.getDelta() <= sw.MAX_CS_WAIT then
			COOP.log.info("stopped waiting for the other player after " .. sw.MAX_CS_WAIT .. " s")
			COOP.notify("A teammate is taking long - continuing without waiting", 4)
		end

		text = nil
	end

	if text and not sw.waiting then
		sw.waiting = true
		p:resetMoveState()
		p:setInputState(false)
	elseif not text and sw.waiting then
		sw.waiting = false

		-- Not when a cutscene took over meanwhile: the wait ended because the scene started, and turning input on
		-- here undid the scene's own lock (onCutsceneReseting), so the joiner walked through it (Tim 2026-11-22).
		-- The scene gives input back itself when it ends (verifyScreenClearance).
		if p and not p.dead and not cutscene.state:getCutscene() then
			p:setInputState(true)
		end
	end

	if text then
		COOP.banner, COOP.bannerLines, sw.bannerText = text, lines, text
	elseif sw.bannerText and COOP.banner == sw.bannerText then
		COOP.banner, COOP.bannerLines, sw.bannerText = nil, nil, nil
	end

	setFrozen(text ~= nil)
end

-- The door, camera and breaker box lists are cached per world, but the world exists before its objects are in:
-- a list built during a load stayed empty, and after any host reload no door or camera was synced again for
-- that level (doors open on one screen, closed on the other). Built again once a load is done.
-- sw.known too: a reset in place keeps the same door objects, and watchPuppetDoors put every puppet door back to
-- its owner's last pre-reset state (open, unlocked) in the reset world.
local function dropObjectCaches()
	sw.doorWorld, sw.camWorld, sw.boxWorld = nil, nil, nil
	sw.known = setmetatable({}, { __mode = "k" })
end

for _, event in ipairs({ game.EVENTS.FINISHED_LOAD, game.EVENTS.MAP_LOADED, game.EVENTS.RESET_FINISHED }) do
	events:addFunctionReceiver({}, dropObjectCaches, event)
end

-- A new world (level change, reload, join): the cutscene flags described the old one. Both sides re-report.
-- (Own receiver key: the game ignores a second receiver with the same key for one event.)
events:addFunctionReceiver({}, function()
	sw.localCs, sw.remoteCs, sw.remoteLoad, sw.localCsId = nil, false, false, nil
	sw.joinerCs, sw.sentCs = {}, nil
	sw.status, sw.hostList = nil, nil
	sw.gatedCs, sw.gateText = nil, nil
	sw.shotPlans = {}

	-- The wait can start inside the load (the new player exists, the host still lists us as loading): without
	-- this release that player never got its input back.
	if sw.waiting and P[1] and not P[1].dead and not cutscene.state:getCutscene() then
		P[1]:setInputState(true)
	end

	sw.waiting = false
	setFrozen(false)

	if sw.bannerText and COOP.banner == sw.bannerText then
		COOP.banner, COOP.bannerLines, sw.bannerText = nil, nil, nil
	end
end, game.EVENTS.FINISHED_LOAD)

local origTakeDamageCs = playerActor.takeDamage

function playerActor.takeDamage(self, ...)
	if sw.anyCutscene() and P.api.isCoopPlayer(self) then
		return
	end

	return origTakeDamageCs(self, ...)
end

-- Loadouts picked in a cutscene's loadout menu (or anywhere): the other side's copy of that player gets
-- the same weapons/ammo/armor.
events:addFunctionReceiver(sw, function()
	local p = P[1]

	sw.pickedIn = game.worldObject -- someone picked a loadout in this level (coop/players.lua: new players)

	if sw.newPlayerMenu then
		sw.newPlayerMenu = false
		session.send({ t = "lomenu", on = false }, true)
	end

	if online() and p then
		local carry = {}

		COOP.log.guard("loadout save", p.saveInterLevelData, p, carry)
		session.send({ t = "loadout", data = carry, pick = true }, true)

		-- Joiner: restarting the mission restores this machine's player from its own levelStartData, which the
		-- game took when the level loaded, before the loadout screen. The pick goes in there too, so a restart
		-- gives it back instead of the earlier gear (Tim, 2026-10-13).
		local lsd = session.isClient() and G.game.levelStartData

		if lsd and lsd.mapID == (game.worldObject and game.worldObject:getMapID()) then
			local own = {}

			COOP.log.guard("loadout into level start", p.saveInterLevelData, p, own)
			lsd.playerData = own
		end
	end
end, G.loadoutSelectionMenu.EVENTS.MENU_CLOSED)

-- The host's pick may have happened while the client was still loading (that message found no player
-- there): send the current loadout again once the client is in.
session.on("loaded", function()
	local p = P[1]

	if session.isHost() and p then
		local carry = {}

		COOP.log.guard("loadout save", p.saveInterLevelData, p, carry)
		session.send({ t = "loadout", data = carry }, true)
	end
end)

session.on("loadout", function(msg)
	local r = P.api.actorFor(msg.n)

	if msg.pick then
		sw.pickedIn = game.worldObject

		-- Host: what this joiner picked is its level start loadout. The one taken when the level began was from
		-- before the loadout screen, so restarting the mission handed back the old gear (Tim, 2026-10-13).
		local sp = COOP.net.players

		if session.isHost() and msg.n and msg.data and sp.startCarry then
			sp.startCarry[sp.carryKey(msg.n)] = msg.data
		end
	end

	if r and not r.dead and msg.data then
		context.run(r, CONTROLLER, function()
			r:removeWeapons()
			r:clearAmmo()
			r:loadInterLevelData(msg.data)
		end)
		COOP.log.info("other player's loadout updated")
	end
end)

-- A new player arriving while the others run custom loadouts gets the loadout screen (the host decides:
-- coop/net/snapshot.lua). While it is open that player is hidden from enemies and can't be hurt.
--   lomenu (reliable, relayed): { on }
local function openNewPlayerMenu()
	local sp = COOP.net.players
	local snap = COOP.net.snapshot

	if not sp.menuPending or not isClient() or game.playerActor ~= P[1] or not P[1] or P[1].dead
		or G.loadingScreen:isActive() or snap.loading or snap.hostWaiting or cutscene.state:getCutscene()
		or G.loadoutSelectionMenu.loadoutMenuOpen
		-- The teammates spawn on level time, which the menu stops: opened first, they never appeared.
		or P.api.pendingSpawn then
		return
	end

	sp.menuPending = nil
	sw.newPlayerMenu = true
	session.send({ t = "lomenu", on = true }, true)
	COOP.log.info("new player: loadout screen")
	COOP.log.guard("new player loadout menu", G.loadoutSelectionMenu.createLoadoutMenu, G.loadoutSelectionMenu)
end

session.on("lomenu", function(msg)
	local r = P.api.actorFor(msg.n)

	if r and r ~= P[1] then
		COOP.ai.setHidden(r, msg.on)
		sw.loMenu[msg.n] = msg.on or nil
	end
end)

-- Level end: the host moves on (scoreboard, next level); the client's copy is frozen until the next
-- snapshot arrives, so say so.
events:addFunctionReceiver(sw, function()
	if session.isHost() and session.ready() then
		session.send({ t = "levelend", stats = game.worldObject.attackRecord:save() }, true)
	end
end, game.EVENTS.LEVEL_FINISHED)

-- The client sees the same Results screen as the host (the host's level stats). Its Continue / Play again
-- can't move the shared game on; the host's choice arrives as the next snapshot.
session.on("levelend", function(msg)
	local w = game.worldObject

	-- Everyone leaves the level alive (the host's finishLevel revives only its own player: players own themselves).
	-- A joiner dead at the end stayed dead on every screen and went into the next level from a dead player's data.
	if P[1] and P[1].dead then
		local snap = COOP.net.players.ownDownCarry

		COOP.log.guard("level end revive", COOP.players.api.reviveAll)

		-- Nobody alive here yet (the host's own revive still on its way): up where it lies.
		if P[1].dead then
			COOP.log.guard("level end revive", COOP.players.api.revive, P[1], P[1].x, P[1].y)
		end

		-- With the gear it went down with (the host carries that into the next level: dcarry); the "loadout" this
		-- sends keeps the copies the same until then.
		if snap and not P[1].dead and not (G.PVP and G.PVP.match) then
			local me = P[1]

			COOP.log.info("down at the level end: back up with the gear from when we went down")
			context.run(me, nil, function()
				me:removeWeapons()
				me:clearAmmo()
				me:loadInterLevelData(snap)
			end)
		end

		COOP.net.players.sendHP()
	end

	if msg.stats and w and w:getShowScoreboard() then
		w.attackRecord:load(msg.stats)
		COOP.log.guard("client scoreboard", w.createScoreboard, w)
		sw.clientScoreboard = true
	else
		COOP.banner = "Host finished the level - waiting for the next one"
	end
end)

local origLoadMap = G.game.loadMap

G.game.loadMap = function(...)
	if isClient() and not sw.hostLoadMap then
		-- A toast: as a banner it stayed up for the rest of the level while the joiner kept playing.
		COOP.notify("Only the host can move the team to the next level", 3)

		return
	end

	return origLoadMap(...)
end

local origWorldFinish = G.world.finishLevel

G.world.finishLevel = function(self, ...)
	if isClient() then
		COOP.notify("Only the host can finish the level - get the host to the exit", 3)

		return
	end

	session.send({ t = "exitmsg" }, true)

	return origWorldFinish(self, ...)
end

events:addFunctionReceiver(sw, function()
	if session.isClient() then
		COOP.banner = nil
	end
end, game.EVENTS.FINISHED_LOAD)

-- A client is connected before the host has a level to send; say what it's waiting for. Checked every frame
-- (sw.tick): set once on "ready", it was missed when a world still existed at that moment.
local NO_LEVEL_TEXT = "Connected - waiting for the host to load a level"

-- Host pause (its in-game menu stops its world): tell the client, which shows a banner. A client's own
-- menu only pauses its own copy; the host's world keeps going.
session.on("pause", function(msg)
	if msg.on then
		COOP.banner = "Host paused"
	elseif COOP.banner == "Host paused" then
		COOP.banner = nil -- only its own: unpausing wiped "Everyone is down" and the waiting banners
	end
end)

-- The level ended the moment the host reached the exit, with no word to anyone.
session.on("exitmsg", function(msg)
	COOP.notify(COOP.T("%s reached the exit", session.playerName(msg.n) or COOP.T("The host")), 5)
end)

function sw.tick(dt)
	sw.wasClientInLevel = isClient()
	openNewPlayerMenu()
	sw.startPendingCutscene()
	sw.applyPendingSkip()
	sw.tickHeldDoors()
	sw.tickWalkDoors()
	sw.tickAimChecks()
	sw.tickLater()
	sw.friendlyFireOff() -- keeps the grace timer running from the moment the last busy player is done

	if session.isClient() and session.ready() and not game.worldObject then
		COOP.banner = COOP.banner or NO_LEVEL_TEXT
	elseif COOP.banner == NO_LEVEL_TEXT then
		COOP.banner = nil
	end

	if session.isHost() and session.ready() then
		local paused = G.mainMenu:getIngameMenuCreated() and true or false

		if paused ~= sw.paused then
			sw.paused = paused
			session.send({ t = "pause", on = paused }, true)
		end
	elseif not session.role then
		COOP.banner = nil
	end

	if not online() then
		sw.localCs, sw.remoteCs, sw.remoteLoad = false, false, false
		sw.joinerCs, sw.sentCs = {}, nil
		setFrozen(false)
		sw.releaseGate() -- the session ended under a gated scene: the host still gets its story

		-- The other player left while we waited for them: let go.
		if sw.waiting then
			sw.waiting = false

			if P[1] and not P[1].dead then
				P[1]:setInputState(true)
			end

			if sw.bannerText and COOP.banner == sw.bannerText then
				COOP.banner, COOP.bannerLines, sw.bannerText = nil, nil, nil
			end
		end

		return
	end

	paceCutscenes()
	sw.tickGate()
	sw.tickCutsceneMoves(dt)

	sw.timer = sw.timer - dt
	sw.fullTimer = sw.fullTimer - dt
	sw.nearTimer = sw.nearTimer - dt

	if sw.timer <= 0 then
		sw.timer = sw.DOOR_RATE

		local full, near = sw.fullTimer <= 0, sw.nearTimer <= 0

		if full then
			sw.fullTimer = sw.DOOR_FULL_EVERY
		end

		if near then
			sw.nearTimer = sw.DOOR_NEAR_EVERY
		end

		if not own.loading() then
			watchPuppetDoors()
			sendDoors(full, near)
		end
	end

	sendCameras(dt)

	sw.boxTimer = (sw.boxTimer or 0) - dt

	if sw.boxTimer <= 0 then
		sw.boxTimer = sw.CAM_RATE
		sendBoxes()
	end
end

-- Game over (death or a failed mission: both go through goToGameOverState) and resets, in the log: a host that
-- softlocked after resetting a failed mission (2026-10-07) left nothing to go on.
do
	local origGameOver = G.game.goToGameOverState

	if origGameOver then
		G.game.goToGameOverState = function(text, cameraObject, ...)
			COOP.log.info(string.format("game over: %q, camera on %s", tostring(text),
				tostring(cameraObject and (cameraObject.getID and cameraObject:getID() or cameraObject.class) or "player")))

			-- A failed mission (an NPC with missionFailureOnDeath: Steve's takeDamage, verifyMissionFailure) is everyone's:
			-- a joiner's punch on Steve failed it on that joiner only, the host never got a game over and nobody could
			-- reset (2026-10-28). Sent by the world that simulates the NPC; once per 3 s (gas calls this every frame).
			local now = love.timer.getTime()

			if cameraObject and cameraObject.missionFailureOnDeath and online() and not sw.mfailApplying
				and own.simulatesHere(cameraObject) and now - (sw.mfailSentAt or -10) > 3 then
				sw.mfailSentAt = now
				session.send({ t = "mfail", id = own.ref(cameraObject) }, true)
			end

			return origGameOver(text, cameraObject, ...)
		end
	end

	-- NPCs whose death fails the mission (map10's spared targets): every hit and the death, with who and how. A
	-- checkpoint reload kept ending in game over on ncguy_u_2 and the log couldn't say what killed it (2026-10-23).
	local function who(a)
		return a and tostring(a.getID and a:getID() or a.class) .. (a.coopSlot and (" P" .. a.coopSlot) or "") or "none"
	end

	for _, cls in ipairs({ actor, actor.registeredByID and actor.registeredByID.goon }) do
		local origTake = cls and rawget(cls, "takeDamage")

		if origTake then
			cls.takeDamage = function(self, dmg, dtype, attacker, ...)
				if not self.missionFailureOnDeath or self.dead then
					return origTake(self, dmg, dtype, attacker, ...)
				end

				local before = self.health
				local r = { origTake(self, dmg, dtype, attacker, ...) }

				COOP.log.info(string.format("protected %s hit: %s dmg type %s by %s, hp %s -> %s%s", tostring(self:getID()),
					tostring(dmg), tostring(dtype), who(attacker), tostring(before), tostring(self.health),
					COOP.net.own and COOP.net.own.isPuppet and COOP.net.own.isPuppet(self) and " (puppet)" or ""))

				return unpack(r)
			end
		end
	end

	local origFail = actor.verifyMissionFailure

	if origFail then
		function actor.verifyMissionFailure(self, ...)
			if self.missionFailureOnDeath then
				COOP.log.info(string.format("protected %s died: hp %s, network death %s, puppet %s, cutscene %s", tostring(self:getID()),
					tostring(self.health), tostring(self.coopNetDeath), tostring(COOP.net.own and COOP.net.own.isPuppet and COOP.net.own.isPuppet(self)),
					tostring(cutscene.state:getCutscene() ~= nil)))

			end

			return origFail(self, ...)
		end
	end

	session.on("mfail", function(msg)
		local npc = own.deref(msg.id)

		COOP.log.info("mission failed on P" .. tostring(msg.n) .. ": " .. tostring(npc and npc:getID()))

		if npc then
			sw.mfailApplying = true
			COOP.log.guard("mission failure", G.game.goToGameOverState, nil, npc)
			sw.mfailApplying = false
		end
	end)

	events:addFunctionReceiver({}, function()
		COOP.log.info("reset started (" .. (session.isHost() and "host" or session.isClient() and "joiner" or "offline") .. ")")
	end, game.EVENTS.RESET_STARTED)

	events:addFunctionReceiver({}, function()
		COOP.log.info("reset finished")
	end, game.EVENTS.RESET_FINISHED)
end
