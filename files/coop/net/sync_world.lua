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
	DOOR_FULL_EVERY = 3,
	timer = 0,
	fullTimer = 0,
	doors = nil, -- cached swing doors of the current world
	doorWorld = nil,
	lastDoor = {},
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

		if id then
			session.send({ t = "int", id = id, opt = optIndex or self.interactionIndex }, true)
		end
	end

	return origAttempt(self, p, optIndex, ...)
end

session.on("int", function(msg)
	local r = P[2]
	local obj = game.getObjectByID(msg.id)

	if not r or r.dead or not obj or not obj.getInteractOptions then
		return
	end

	context.run(r, CONTROLLER, function()
		local option = obj:getInteractOptions(r).options[msg.opt or 1]
		local ok = option and (not option.actionCheck or option.actionCheck(obj, r))

		if ok then
			option.interact(obj, r)
			obj:postInteract(r)
		end

		if COOP.DEBUG then
			COOP.log.info(string.format("int %s opt=%s -> %s, state %s", msg.id, tostring(msg.opt), option and (ok and "done" or "check failed") or "no option", tostring(r.state and r.state.id)))
		end
	end)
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

	if s.k == "swing" then
		s.a = math.floor(d.body:getAngle() * 100 + 0.5)
	elseif s.k == "slide" then
		s.x, s.y = d.body:getPosition()
		s.x, s.y = math.floor(s.x + 0.5), math.floor(s.y + 0.5)
	else
		s.op = d.opened and true or false
	end

	return s
end

local function sendDoors(full)
	local list = {}

	for _, d in ipairs(allDoors()) do
		if d._isValid ~= false and d.body and not d.body:isDestroyed() then
			local s = doorState(d)
			local prev = sw.lastDoor[d]

			if full or not prev or prev.a ~= s.a or prev.x ~= s.x or prev.y ~= s.y or prev.op ~= s.op or prev.lk ~= s.lk then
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
	elseif s.k == "garage" and (d.opened and true or false) ~= s.op and d.interact and P[2] then
		-- Opened on the other side (by its player or an NPC); play the same open/close here.
		context.run(P[2], CONTROLLER, d.interact, d, P[2])
	end

	if (d.locked and true or false) ~= s.lk and d.setLocked then
		d:setLocked(s.lk)
	end
end

local function validDoor(d)
	return d and d.body and not d.body:isDestroyed() and d._isValid ~= false
end

session.on("doors", function(msg)
	if not isClient() then
		return
	end

	local now = love.timer.getTime()

	for _, s in ipairs(msg.l) do
		local d = game.getObjectByID(s.id)

		-- A door this client just changed keeps its local state until the host has caught up.
		if validDoor(d) and (sw.localUntil[d] or 0) < now then
			applyDoor(d, s)
			sw.known[d] = s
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
		if validDoor(d) and (d.x - p.x) ^ 2 + (d.y - p.y) ^ 2 < r2 then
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
		if isClient() then
			COOP.log.info("waiting for the host to reset")

			return
		end

		return origReset(self, ...)
	end
end

session.onState(function(state)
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

		if session.isHost() and online() then
			COOP.players.api.reviveAll()
			COOP.net.players.sendHP() -- same reliable channel, so the revive arrives before the cutscene
			session.send({ t = "cs", id = id }, true)
		end

		return origCsStart(self, id, ...)
	end

	session.on("cs", function(msg)
		if isClient() then
			sw.applyingCutscene = true
			COOP.log.guard("cutscene " .. tostring(msg.id), cstate.start, cstate, msg.id)
			sw.applyingCutscene = false
		end
	end)
end

-- Cutscene pacing. Both sides play the host's cutscene, each at its own pace (dialogue, loadout menu).
-- Whoever is done first waits - input off, banner - until the other is done too, so both continue
-- together and nobody wanders off while the other is still talking. While a cutscene runs on either
-- side nobody takes damage (the host decides damage), so a cutscene can't be lost or be a death trap.
local WAIT_TEXT = "Waiting for your friend to finish the cutscene"

session.on("csstate", function(msg)
	sw.remoteCs = msg.on and true or false
end)

function sw.anyCutscene()
	return online() and (sw.localCs or sw.remoteCs) and true or false
end

local function paceCutscenes()
	local nowCs = cutscene.state:getCutscene() ~= nil

	if nowCs ~= sw.localCs then
		sw.localCs = nowCs
		session.send({ t = "csstate", on = nowCs }, true)
	end

	local p = P[1]
	local wait = not nowCs and sw.remoteCs and p and not p.dead and p == game.playerActor

	if wait and not sw.waiting then
		sw.waiting = true
		p:resetMoveState()
		p:setInputState(false)
		COOP.banner = WAIT_TEXT
	elseif not wait and sw.waiting then
		sw.waiting = false

		if p and not p.dead then
			p:setInputState(true)
		end

		if COOP.banner == WAIT_TEXT then
			COOP.banner = nil
		end
	end
end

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

	if online() and p then
		local carry = {}

		COOP.log.guard("loadout save", p.saveInterLevelData, p, carry)
		session.send({ t = "loadout", data = carry }, true)
	end
end, G.loadoutSelectionMenu.EVENTS.MENU_CLOSED)

session.on("loadout", function(msg)
	local r = P[2]

	if r and not r.dead and msg.data then
		context.run(r, CONTROLLER, function()
			r:removeWeapons()
			r:clearAmmo()
			r:loadInterLevelData(msg.data)
		end)
		COOP.log.info("other player's loadout updated")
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
	if isClient() then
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

-- A client is connected before the host has a level to send; say what it's waiting for.
session.onState(function(state)
	if session.isClient() and state == "ready" and not game.worldObject then
		COOP.banner = "Connected - waiting for the host to load a level"
	end
end)

-- Host pause (its in-game menu stops its world): tell the client, which shows a banner. A client's own
-- menu only pauses its own copy; the host's world keeps going.
session.on("pause", function(msg)
	COOP.banner = msg.on and "Host paused" or nil
end)

function sw.tick(dt)
	sw.wasClientInLevel = isClient()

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
		sw.localCs, sw.remoteCs = false, false

		-- The other player left while we waited for them: let go.
		if sw.waiting then
			sw.waiting = false

			if P[1] and not P[1].dead then
				P[1]:setInputState(true)
			end

			if COOP.banner == WAIT_TEXT then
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

	if sw.timer <= 0 then
		sw.timer = sw.DOOR_RATE

		local full = sw.fullTimer <= 0

		if full then
			sw.fullTimer = sw.DOOR_FULL_EVERY
		end

		sendDoors(full)
	end
end
