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

		if option and (not option.actionCheck or option.actionCheck(obj, r)) then
			option.interact(obj, r)
			obj:postInteract(r)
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

session.on("doors", function(msg)
	if not isClient() then
		return
	end

	for _, s in ipairs(msg.l) do
		local d = game.getObjectByID(s.id)

		if d and d.body and not d.body:isDestroyed() then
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
				-- An NPC or the host opened it on the host; play the same open/close here.
				context.run(P[2], CONTROLLER, d.interact, d, P[2])
			end

			if (d.locked and true or false) ~= s.lk and d.setLocked then
				d:setLocked(s.lk)
			end
		end
	end
end)

-- Client rules --------------------------------------------------------------------------------------------

local origFinish = G.game.finishLevel

G.game.finishLevel = function(...)
	if isClient() then
		return
	end

	return origFinish(...)
end

local origSave = G.game.save

G.game.save = function(...)
	if isClient() then
		COOP.log.info("saving is up to the host")

		return
	end

	return origSave(...)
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
		COOP.log.info("host left the game")
		G.game.quitToMainMenu()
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
	elseif not isClient() then
		COOP.banner = nil
	end

	if not online() or not session.isHost() then
		return
	end

	sw.timer = sw.timer - dt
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
