-- World sync and online rules.
--   int   (reliable, both ways): a local player's interaction (object ID + option index), replayed on that
--         player's actor on the other side. Both worlds run the same interaction on the same object; the
--         host's world wins any race (an object already gone there is ignored).
--   doors (unreliable, host -> client): every door's state, on change plus a full set every few seconds:
--         swing doors by angle, sliding doors by position, garage/elevator doors by opened flag. Players
--         push doors physically on the host (the client's player is P2 there), so the client only ever
--         shows the host's doors.
-- Online rules on the client: no level finish, no saving, no reset; the host decides and re-sends the
-- world. Losing the host returns the client to the main menu.

local sw = {
	DOOR_RATE = 0.1,
	LOCAL_DOOR_RANGE = 96, -- client reports doors this close to its player
	LOCAL_GRACE = 1, -- seconds the client keeps its own door change over the host's older state
	known = setmetatable({}, { __mode = "k" }), -- client: door -> last state agreed with the host
	localUntil = setmetatable({}, { __mode = "k" }),
	-- The host's doors are the ones enemies see and shoot through. A joiner's own door state that the host
	-- keeps disagreeing with (its copy of that player doesn't hold the door there, an NPC pushes it) loses after
	-- HOST_WINS_AFTER seconds, and that door then follows the host only for HOST_LOCK seconds.
	HOST_WINS_AFTER = 0.6,
	HOST_LOCK = 2,
	disagree = setmetatable({}, { __mode = "k" }),
	hostLock = setmetatable({}, { __mode = "k" }),
	lastReport = setmetatable({}, { __mode = "k" }), -- host: door -> network ID of the joiner that last reported it (log)
	-- Doors near a joiner are re-sent this often even unchanged (the stream is unreliable and change-only, and a
	-- joiner's local physics can move a door the host's copy never touched); all doors every DOOR_FULL_EVERY.
	DOOR_NEAR_EVERY = 0.3,
	DOOR_NEAR_RANGE = 480,
	nearTimer = 0,
	DOOR_FULL_EVERY = 3,
	timer = 0,
	fullTimer = 0,
	doors = nil, -- cached swing doors of the current world
	doorWorld = nil,
	lastDoor = {},
	CS_JOIN_DIST = 600, -- a joiner farther than this from the host when a cutscene starts is moved to the host
}
COOP.net.world = sw

local session = COOP.net.session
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
			session.send({ t = "int", id = id, wid = obj.coopWid, opt = optIndex or self.interactionIndex }, true)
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
				-- sw.inDact: a subclass override calling its base class sends once.
				if sw.inDact or sw.sendingInt or context.inSwap() or actorObj ~= P[1] or actorObj ~= game.playerActor
					or not online() or not (door.getID and door:getID()) then
					return orig(door, actorObj, ...)
				end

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
end

for _, class in pairs(G.objects.registeredByID) do
	if type(class) == "table" then
		wrapDoorClass(class)
	end
end

session.on("dact", function(msg)
	local r = P.api.actorFor(msg.n)
	local door = game.getObjectByID(msg.id)

	if not r or r.dead or not door or not door[msg.m] then
		return
	end

	local done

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
		local option = obj:getInteractOptions(r).options[msg.opt or 1]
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
	if done and game.playerActor and not msg.wid and not tostring(msg.id):find("^dropped_weapon") then
		events:fire(objectSelector.EVENTS.OBJECT_INTERACTED, obj, game.playerActor)
	end
end)

-- Security cameras ---------------------------------------------------------------------------------------
-- They sweep on their own timer, so each world's copy drifted out of phase (seen 5 of 6 after 45 s). The
-- host sends their movement state (the fields the game saves for them) every CAM_RATE seconds.
--   cams (unreliable, host -> client): { l = { {id, angle, turn dir, turn time, disrupted, broken}, ... } }
sw.CAM_RATE = 1
sw.camTimer = 0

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
		if c:isValid() then
			list[#list + 1] = { c:getID(), c.curViewAng, c.turnDir, c.turnTime, c.disrupted and true or false, c.broken and true or false }
		end
	end

	if #list > 0 then
		session.send({ t = "cams", l = list }, false)
	end
end

-- A camera the client breaks (its shot, its melee) is reported: the host's replay of that shot may miss.
local applyingCam = false

for _, class in pairs(G.objects.registeredByID) do
	local orig = type(class) == "table" and rawget(class, "breakCam")

	if orig then
		class.breakCam = function(cam, by, silent, ...)
			if isClient() and not applyingCam and not cam.broken and cam.getID and cam:getID() then
				session.send({ t = "cambreak", id = cam:getID() }, true)
			end

			return orig(cam, by, silent, ...)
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
		COOP.log.guard("lamp broken by teammate", lamp.breakLamp, lamp)
		applyingLamp = false

		if msg.on ~= nil and lamp:getEnabled() ~= msg.on then
			COOP.log.guard("lamp light", lamp.setEnabled, lamp, msg.on)
		end
	end
end)

session.on("cambreak", function(msg)
	local c = session.isHost() and game.getObjectByID(msg.id)

	if c and c.breakCam and not c.broken then
		COOP.log.guard("camera broken by friend", c.breakCam, c, P.api.actorFor(msg.n)) -- noise as if their player broke it
	end
end)

session.on("cams", function(msg)
	if not isClient() then
		return
	end

	for _, s in ipairs(msg.l) do
		local c = game.getObjectByID(s[1])

		if c and c.class == "security_camera" and c:isValid() then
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
					return -- broken here, the host hasn't heard yet: leave it dead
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

-- Breaker boxes: power on/off is the host's. A replayed flip could fail its angle check on the other side
-- (the copy stands a bit differently) and goons flip boxes back on only on the host, so the client's power
-- drifted. The host sends every box's state; the client follows a difference it sees twice in a row (a flip of
-- its own is still on its way to the host for the first one).
--   boxes (unreliable, host -> client, every CAM_RATE): { l = { {id, powered}, ... } }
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

local function sendBoxes()
	local list = {}

	for _, b in ipairs(breakerBoxes()) do
		if b._isValid ~= false then
			list[#list + 1] = { b:getID(), b.powered and true or false }
		end
	end

	if #list > 0 then
		session.send({ t = "boxes", l = list }, false)
	end
end

session.on("boxes", function(msg)
	if not isClient() then
		return
	end

	breakerBoxes()

	for _, s in ipairs(msg.l) do
		local b = game.getObjectByID(s[1])

		if b and b.class == "breaker_box" and not b.useless and not b.broken and (b.powered and true or false) ~= s[2] then
			sw.boxMiss[s[1]] = (sw.boxMiss[s[1]] or 0) + 1

			if sw.boxMiss[s[1]] >= 2 then
				sw.boxMiss[s[1]] = nil
				COOP.log.info("breaker box " .. tostring(s[1]) .. ": power " .. (s[2] and "on" or "off") .. " as on the host")
				COOP.log.guard("breaker box power", s[2] and b.flipOn or b.flipOff, b)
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
	local r = { origChangeWalls(self, wallObj, id, ...) }

	if self == game.worldObject and wallObj and wallObj.getIndexes then
		local list = {}

		for _, index in ipairs(wallObj:getIndexes()) do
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
		sw.doors, sw.lastDoor = {}, {}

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

	-- "opened" for every kind: a door the client only saw swing (NPC or host opened it) kept opened=false,
	-- so its door key offered "Open" on an open door and the action toggled it the wrong way on the host.
	s.op = d.opened and true or false

	if s.k == "swing" then
		s.a = math.floor(d.body:getAngle() * 100 + 0.5)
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

-- full: every door; near: also the unchanged doors close to a joiner.
local function sendDoors(full, near)
	local list = {}

	for _, d in ipairs(allDoors()) do
		if d._isValid ~= false and d.body and not d.body:isDestroyed() then
			local s = doorState(d)
			local prev = sw.lastDoor[d]

			if full or not prev or prev.a ~= s.a or prev.x ~= s.x or prev.y ~= s.y or prev.op ~= s.op or prev.lk ~= s.lk
				or (near and nearRemote(d)) then
				sw.lastDoor[d] = s
				s.id = d:getID()
				list[#list + 1] = s
			end
		end
	end

	if #list > 0 then
		session.send({ t = "doors", l = list }, false)
	end
end

local function applyDoor(d, s)
	if s.k == "swing" and d.setPivot then
		local a = s.a / 100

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
	elseif s.k == "slide" then
		local x, y = d.body:getPosition()

		if math.abs(x - s.x) > 1 or math.abs(y - s.y) > 1 then
			d.body:setPosition(s.x, s.y)
			d:setPos(s.x, s.y)
		end
	elseif s.k == "garage" and (d.opened and true or false) ~= s.op and d.interact and P.api.remotes()[1] then
		-- Opened on the other side (by a player or an NPC); play the same open/close here.
		local by = P.api.remotes()[1]

		context.run(by, CONTROLLER, d.interact, d, by)
	end

	if s.k ~= "garage" then
		d.opened = s.op
	end

	if (d.locked and true or false) ~= s.lk and d.setLocked then
		d:setLocked(s.lk)
	end
end

local function validDoor(d)
	return d and d.body and not d.body:isDestroyed() and d._isValid ~= false
end

-- More than the lag of a door still swinging: about 20 degrees, or 12 units for a sliding door.
local function doorsDiffer(a, b)
	local da = math.abs((a.a or 0) - (b.a or 0)) % 628 -- hundredths of a radian, either way round

	return a.op ~= b.op or a.lk ~= b.lk or math.min(da, 628 - da) > 35
		or math.abs((a.x or 0) - (b.x or 0)) > 12 or math.abs((a.y or 0) - (b.y or 0)) > 12
end

session.on("doors", function(msg)
	if not isClient() then
		return
	end

	local now = love.timer.getTime()

	for _, s in ipairs(msg.l) do
		local d = game.getObjectByID(s.id)

		-- A door this client just changed keeps its local state until the host has caught up - unless the host
		-- keeps a different one: then the host's wins (doorsDiffer).
		if validDoor(d) and (sw.localUntil[d] or 0) < now then
			applyDoor(d, s)
			sw.known[d] = s
			sw.disagree[d] = nil
		elseif validDoor(d) and doorsDiffer(doorState(d), s) then
			sw.disagree[d] = sw.disagree[d] or now

			if now - sw.disagree[d] > sw.HOST_WINS_AFTER then
				sw.localUntil[d], sw.disagree[d] = nil, nil
				sw.hostLock[d] = now + sw.HOST_LOCK
				applyDoor(d, s)
				sw.known[d] = s
				COOP.log.info("door " .. tostring(s.id) .. ": the host's state differs from ours, following the host")
			end
		elseif validDoor(d) then
			sw.disagree[d] = nil
		end
	end
end)

-- Doors the client's own player changes (pushes open, unlocks by lockpicking, opens) would otherwise be
-- reverted by the host's stream, because the host's copy of that player doesn't touch them the same way.
-- The client reports changes to doors near its player; the host applies them and broadcasts as usual.
local function sendLocalDoorChanges()
	local p = P[1]

	if not p or p.dead then
		return
	end

	local now, r2, list = love.timer.getTime(), sw.LOCAL_DOOR_RANGE ^ 2, {}

	for _, d in ipairs(allDoors()) do
		if validDoor(d) and (d.x - p.x) ^ 2 + (d.y - p.y) ^ 2 < r2 and (sw.hostLock[d] or 0) < now then
			local s, k = doorState(d), sw.known[d]

			if not k then
				sw.known[d] = s -- first sight: nothing changed yet
			elseif k.a ~= s.a or k.x ~= s.x or k.y ~= s.y or k.op ~= s.op or k.lk ~= s.lk then
				sw.known[d] = s
				sw.localUntil[d] = now + sw.LOCAL_GRACE
				s.id = d:getID()
				list[#list + 1] = s
			end
		end
	end

	if #list > 0 then
		session.send({ t = "cdoors", l = list }, true)
	end
end

session.on("cdoors", function(msg)
	if not session.isHost() then
		return
	end

	for _, s in ipairs(msg.l) do
		local d = game.getObjectByID(s.id)

		if validDoor(d) then
			applyDoor(d, s)
			sw.lastReport[d] = msg.n
		end
	end
end)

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

	local ok, err = pcall(origSave, ...)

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

			return
		end

		return origReset(self, ...)
	end
end

session.onState(function(state)
	-- Nothing from the old session may play in the next one (a rejoin): cutscene or skip still pending.
	if state == "offline" then
		sw.pendingCs, sw.pendingCsPos, sw.pendingSkip = nil, nil, nil
	end

	-- The host left mid-level: its world is gone, so the client's copy is meaningless.
	if state == "offline" and game.worldObject and G.game.quitToMainMenu and sw.wasClientInLevel then
		sw.wasClientInLevel = false
		COOP.notify("The host left the game", 6)
		G.game.quitToMainMenu()
	end
end)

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

		if session.isHost() and COOP.net.dialogue then
			COOP.net.dialogue.onCutsceneStarted()
		end

		if session.isHost() and online() then
			COOP.players.api.reviveAll()
			COOP.net.players.sendHP() -- same reliable channel, so the revive arrives before the cutscene
			local p1 = COOP.players[1]

			session.send({ t = "cs", id = id, x = p1 and p1.x, y = p1 and p1.y }, true)


		end

		return origCsStart(self, id, ...)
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
-- damage (the host decides damage), so a cutscene can't be lost or be a death trap.
-- Joiners report their own cutscene to the host (csstate); the host sends everyone one combined state:
-- "someone (host or a joiner) is still in the cutscene" / "someone is still loading", so joiners wait for
-- each other too.
local WAIT_TEXT = "Waiting for teammates to finish the cutscene"
local LOAD_TEXT = "Waiting for a teammate to load in"
local FREEZE = {} -- game DT blocker key: the waiting side's world stands still (NPCs too) until all are ready

sw.joinerCs = {} -- host: network ID -> { on, id } as that joiner last reported

sw.MAX_CS_WAIT = 90 -- seconds; never hold a player longer than this for the other's cutscene

session.on("csstate", function(msg)
	if session.isHost() then
		sw.joinerCs[msg.n] = { on = msg.on and true or false, id = msg.id }
	else
		sw.remoteCs = msg.on and true or false
		sw.remoteLoad = msg.ld and true or false
	end
end)

session.onPlayer(function(event, n)
	if event == "left" then
		sw.joinerCs[n] = nil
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

	return session.isHost() and next(COOP.net.players.awaiting) ~= nil
end

function sw.anyCutscene()
	return online() and (sw.localCs or sw.remoteCs or friendLoading()) and true or false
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

	if sw.remoteCs then
		parts[#parts + 1] = "someone in a cutscene (host says)"
	end

	if sw.remoteLoad then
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

local function paceCutscenes()
	-- A cutscene the host started that this client hasn't been able to play yet counts as running here.
	local cs = cutscene.state:getCutscene()
	local nowCs = cs ~= nil or sw.pendingCs ~= nil
	local nowId = cs and cs.configID or sw.pendingCs

	if cs then
		sw.lastCsId = cs.configID
	end

	if session.isClient() then
		if nowCs ~= sw.localCs or nowId ~= sw.localCsId then
			session.send({ t = "csstate", on = nowCs, id = nowId }, true)
		end
	else
		local on, ld = nowCs or friendInSameCutscene(), friendLoading()
		local key = tostring(on) .. tostring(ld)

		if key ~= sw.sentCs then
			sw.sentCs = key
			session.send({ t = "csstate", on = on, ld = ld }, true)
		end
	end

	sw.localCs, sw.localCsId = nowCs, nowId

	local p = P[1]
	local text = nil

	-- Never while this machine's own loading screen is still loading: the freeze stops the game clock the world
	-- setup runs on, so a host waiting for its joiners never finished "Initializing world" (and the joiners
	-- waited for the host: stuck until the cap, 2026-10-07, new campaign with 2 joiners). The wait happens once
	-- this side is in the level.
	local ownLoad = G.loadingScreen and G.loadingScreen:isActive()

	if not nowCs and not ownLoad and p and not p.dead and p == game.playerActor then
		if friendLoading() then
			text = LOAD_TEXT
		elseif friendInSameCutscene() then
			text = WAIT_TEXT
		end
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
		COOP.banner = text
	elseif COOP.banner == WAIT_TEXT or COOP.banner == LOAD_TEXT then
		COOP.banner = nil
	end

	setFrozen(text ~= nil)
end

-- The door, camera and breaker box lists are cached per world, but the world exists before its objects are in:
-- a list built during a load stayed empty, and after any host reload no door or camera was synced again for
-- that level (doors open on one screen, closed on the other). Built again once a load is done.
local function dropObjectCaches()
	sw.doorWorld, sw.camWorld, sw.boxWorld = nil, nil, nil
end

for _, event in ipairs({ game.EVENTS.FINISHED_LOAD, game.EVENTS.MAP_LOADED, game.EVENTS.RESET_FINISHED }) do
	events:addFunctionReceiver({}, dropObjectCaches, event)
end

-- A new world (level change, reload, join): the cutscene flags described the old one. Both sides re-report.
-- (Own receiver key: the game ignores a second receiver with the same key for one event.)
events:addFunctionReceiver({}, function()
	sw.localCs, sw.remoteCs, sw.remoteLoad, sw.localCsId = nil, false, false, nil
	sw.joinerCs, sw.sentCs = {}, nil

	-- The wait can start inside the load (the new player exists, the host still lists us as loading): without
	-- this release that player never got its input back.
	if sw.waiting and P[1] and not P[1].dead then
		P[1]:setInputState(true)
	end

	sw.waiting = false
	setFrozen(false)

	if COOP.banner == WAIT_TEXT or COOP.banner == LOAD_TEXT then
		COOP.banner = nil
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
--   lomenu (reliable, joiner -> host): { on }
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
	local r = session.isHost() and P.api.actorFor(msg.n)

	if r and r ~= P[1] then
		COOP.ai.setHidden(r, msg.on)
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
		COOP.banner = "Waiting for the host to continue"

		return
	end

	return origLoadMap(...)
end

local origWorldFinish = G.world.finishLevel

G.world.finishLevel = function(self, ...)
	if isClient() then
		COOP.banner = "Waiting for the host to continue"

		return
	end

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
	COOP.banner = msg.on and "Host paused" or nil
end)

function sw.tick(dt)
	sw.wasClientInLevel = isClient()
	openNewPlayerMenu()
	sw.startPendingCutscene()
	sw.applyPendingSkip()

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

			if COOP.banner == WAIT_TEXT or COOP.banner == LOAD_TEXT then
				COOP.banner = nil
			end
		end

		return
	end

	paceCutscenes()

	sw.timer = sw.timer - dt

	if session.isClient() then
		if sw.timer <= 0 then
			sw.timer = sw.DOOR_RATE
			sendLocalDoorChanges()
		end

		return
	end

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

		sendDoors(full, near)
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

			return origGameOver(text, cameraObject, ...)
		end
	end

	events:addFunctionReceiver({}, function()
		COOP.log.info("reset started (" .. (session.isHost() and "host" or session.isClient() and "joiner" or "offline") .. ")")
	end, game.EVENTS.RESET_STARTED)

	events:addFunctionReceiver({}, function()
		COOP.log.info("reset finished")
	end, game.EVENTS.RESET_FINISHED)
end
