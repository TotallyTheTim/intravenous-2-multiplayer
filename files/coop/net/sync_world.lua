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
	CS_JOIN_DIST = 600, -- a joiner farther than this from the host when a cutscene starts is moved to the host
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

local origAttempt = objectSelector.attemptInteract

function objectSelector.attemptInteract(self, p, optIndex, ...)
	local list = self.interactableObjects

	if p == P[1] and p == game.playerActor and not context.inSwap() and online() and #list > 0 then
		local obj = list[self.objectIndex] and list[self.objectIndex]:getInteractObject()
		local id = obj and obj.getID and obj:getID()

		-- Player bodies have different IDs on each side; their only option (revive) has its own message.
		-- Dropped guns go by their network tag (coop/net/sync_players.lua): their IDs differ per machine.
		if id and not P.api.isCoopPlayer(obj) then
			local option = obj:getInteractOptions(p).options[optIndex or self.interactionIndex]

			session.send({ t = "int", id = id, wid = obj.coopWid, opt = optIndex or self.interactionIndex,
				oid = option and option.id }, true)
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
	local r = { pcall(origAttempt, self, p, optIndex, ...) }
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
	if own.isPuppet(door) then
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

		if msg.oid then
			option = nil

			for _, o in ipairs(options) do
				if o.id == msg.oid then
					option = o
				end
			end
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

				return context.run(context.screenPlayer(), context.outerType, origCreate, ...)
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

	-- Everyone leaves the level alive: the next level is built from the primary's data, which must be P1's.
	COOP.players.api.reviveAll()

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
		if not (session.REASONS and session.REASONS[session.stateReason]) then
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
for _, class in pairs(G.objects.registeredByID) do
	if type(class) == "table" and rawget(class, "class") == "cutscene_trigger" then
		local origMatch = class.matchesFilter

		class.matchesFilter = function(self, actor)
			if actor ~= P[1] then
				return false
			end

			return origMatch(self, actor)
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
			if COOP.net.dialogue then
				COOP.net.dialogue.onCutsceneStarted()
			end

			if online() then
				COOP.players.api.reviveAll()
				COOP.net.players.sendHP() -- same reliable channel, so the revive arrives before the cutscene
				local p1 = COOP.players[1]

				session.send({ t = "cs", id = id, x = p1 and p1.x, y = p1 and p1.y }, true)
			end
		end

		return origCsStart(self, id, ...)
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

	-- A cutscene can arrive while the client is still loading the host's world (no playerActor yet:
	-- cutscene.start crashed on getWeapon). It waits until the client's player exists.
	function sw.startPendingCutscene()
		local id = sw.pendingCs

		if id and not session.isClient() then
			sw.pendingCs = nil -- left the session before it could play

			return
		end

		if not id or not game.worldObject or not game.playerActor or G.loadingScreen:isActive() then
			return
		end

		-- Cutscene actions move "the player": here that is the client's own player, wherever it is. Started
		-- far away, it walked across the map to the host's scene (the camera seemed stuck to the host). Only a
		-- player that far away joins the host first, on the host's own spot: a spot next to it could be inside
		-- a wall (players stuck in the map, softlock). Players don't collide with each other, so sharing it is fine.
		local at = sw.pendingCsPos
		local p = game.playerActor

		sw.pendingCs, sw.pendingCsPos = nil, nil

		if at and not p.dead and (p.x - at.x) ^ 2 + (p.y - at.y) ^ 2 > sw.CS_JOIN_DIST ^ 2 then
			COOP.log.info(string.format("cutscene %s: far from the host (%d units), moved to it", tostring(id),
				math.floor(math.sqrt((p.x - at.x) ^ 2 + (p.y - at.y) ^ 2))))
			COOP.log.guard("join host at cutscene", p.setPos, p, at.x, at.y)
		end

		COOP.log.guard("cutscene objectives", sw.catchUpObjectives, id)
		sw.applyingCutscene = true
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

	if not nowCs and not ownLoad and p and not p.dead and p == game.playerActor then
		if syncing then
			waitWhy = "sync"
		elseif syncN then
			waitWhy = "syncother"
		elseif friendLoading() then
			waitWhy = "load"
		elseif friendInSameCutscene() then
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

		if p and not p.dead then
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

	-- The wait can start inside the load (the new player exists, the host still lists us as loading): without
	-- this release that player never got its input back.
	if sw.waiting and P[1] and not P[1].dead then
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
