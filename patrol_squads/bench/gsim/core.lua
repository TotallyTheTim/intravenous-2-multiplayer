-- Goon sim core: runs the game's OWN goon / state / task / pathfinder code (bytecode loaded from intravenous2.exe by
-- sim.py) on top of a tiny engine stand-in. Physics (Box2D) lives in Python: each frame Python pushes body positions
-- and velocities in, the game code runs, and the forces it applied go back out. Contacts come back the same way.
-- Frame order mirrors main_state.lua: goon:update (runNPCLogic) -> state:update/tasks (finishNPCLogic)
-- -> pathComputeQueue:update -> Box2D step (Python) -> contact callbacks.

-- ---------------------------------------------------------------- engine stand-in (set before the game modules load)
MAIN_THREAD = true
frameTime = 1 / 60
game = { WORLD_TILE_WIDTH = 16, WORLD_TILE_HEIGHT = 16, WORLD_TILE_WIDTH_HALF = 8, WORLD_TILE_HEIGHT_HALF = 8,
	timescale = 1, enableModule = function() end }
world = {
	PATHFIND_TILE_STATE = { CLIMBABLE = 5, OBSTRUCTED = 2, GARAGE_DOOR = 4, WINDOW = 6, OBSTRUCTED_LOW = 7, DOOR = 3, WALKABLE = 1, FREE = 0 },
	PHYS_CATEGORIES = { OBJECT = 256, WALL = 1, PHYSICS_IMPACTABLE = 16384, PLAYER = 2, LIGHTBLOCKER = 4096, BULLET_HITABLE = 2048,
		UNCONSCIOUS_ACTOR = 1024, LIGHTSWITCH = 512, NPC = 4, GRENADE = 128, INVISIBLEWALL = 64, INTERACTABLE = 32, BULLET = 16,
		DEBRIS = 8, MELEE_HITABLE = 8192 },
	npcUpdateDelay = 1 / 30,
}
world.BITMASK_SOLID = 1 + 256 + 2 + 4
-- anything else on these two tables: a stub (only what the sim exercises needs to be real)
for name, t in pairs({ game = game, world = world }) do
	setmetatable(t, { __index = function(tt, k) local s = STUB(name .. "." .. tostring(k)) rawset(tt, k, s) return s end })
end
world.BITMASK_WORLD = 1 + 256
love = setmetatable({ system = { getProcessorCount = function() return SIM_CPUS or 8 end } }, { __index = function(t, k) local s = STUB("love." .. k) rawset(t, k, s) return s end })

for _, m in ipairs(MODULES) do
	require(m)
	if m == "game/objects/objects" then
		-- the game loads every object class before the AI states; we load only a few, so class ids are handed out on
		-- first use and counting a class twice is allowed
		local count = objects.countClass
		objects.getClassID = function(c)
			if not objects.classIDMap[c] then objects.classCounter = objects.classCounter + 1 objects.classIDMap[c] = objects.classCounter end
			return objects.classIDMap[c]
		end
		objects.countClass = function(c) if not objects.classIDMap[c.class] then return count(c) end end
		-- classes we don't load but whose data other modules touch at load time
		local getData = objects.getClassData
		objects.getClassData = function(c) return getData(c) or STUB("class:" .. tostring(c)) end
	end
end
game.MAX_PATHFINDER_THREADS = math.max(1, math.min((SIM_CPUS or 8) - 1, 16))
-- engine services the game code calls for side effects only (sound, events, lights, achievements...)
local NOOP = setmetatable({}, { __index = function(t) return function() return nil end end, __call = function() return nil end })
for _, n in ipairs({ "sound", "events", "shadowMapping", "achievements", "noise", "dialogueHandler", "spriteBatchController",
	"camera", "playerAvatar", "tdas", "cache", "quadLoader", "priorityRenderer", "render", "music", "hud", "interactionController" }) do
	if IS_STUB(rawget(_G, n)) or rawget(_G, n) == nil then rawset(_G, n, NOOP) end
end
game.addDynamicObject, game.removeDynamicObject = function() end, function() end
-- from here on an unknown global is nil, like in the game (game code tests globals such as `coverPoint` for nil)
SIM_MISSING = {}
setmetatable(_G, { __index = function(_, k) SIM_MISSING[k] = true return nil end })

-- -------------------------------------------------------------------------------------------- grid (floor tile grid)
local PF = world.PATHFIND_TILE_STATE
local Grid = {}
Grid.__index = Grid

local function newGrid(W, H, walls, pf)
	-- W = _gridWidth (gridWidth + 1), H = gridHeight; tiles indexed y * W + x like engine/tilegrid
	local g = setmetatable({ _gridWidth = W, gridWidth = W - 1, gridHeight = H, tileWidth = 16, tileHeight = 16, walls = walls, pf = pf }, Grid)
	local T1, T0W = { id = 1, wallID = 0 }, { id = 1, wallID = 1 }
	local V = { id = 0, wallID = 0 }
	g.tiles = setmetatable({}, { __index = function(_, i) if SIM.void and SIM.void[i] then return V end return walls[i] and T0W or T1 end })
	return g
end
function Grid:getSize() return self.gridWidth, self.gridHeight end
function Grid:getTileIndex(x, y) return y * self._gridWidth + x end
Grid.gridToIndex = Grid.getTileIndex
function Grid:convertIndexToCoordinates(i) local x = i % self._gridWidth return x, math.ceil((i - x) / self._gridWidth) end
Grid.indexToGrid = Grid.convertIndexToCoordinates
function Grid:gridToWorld(x, y) return x * 16, y * 16 end
function Grid:indexToWorld(i) local x, y = self:convertIndexToCoordinates(i) return x * 16, y * 16 end
function Grid:worldToGrid(x, y) return math.min(self.gridWidth, math.max(1, math.ceil(x / 16))), math.min(self.gridHeight, math.max(1, math.ceil(y / 16))) end
function Grid:worldToIndex(x, y) local gx, gy = self:worldToGrid(x, y) return gy * self._gridWidth + gx end
function Grid:outOfBounds(x, y) return x < 1 or x > self.gridWidth or y < 1 or y > self.gridHeight end
function Grid:hasWall(i) return self.walls[i] == true end
function Grid:getTileID(i) return 1 end
function Grid:getTileSize() return 16, 16 end

-- -------------------------------------------------------------------------------------------------- pathfinder threads
-- Each "thread" is a real pathfinderThread pair (main side + worker side) joined by in-memory channels. The worker
-- runs when the main side's result is polled, so a path requested this frame arrives at the next poll that is at
-- least PATH_LATENCY frames later (the game's worker threads usually finish within a frame).
PATH_LATENCY = PATH_LATENCY or 0
local FRAME = 0
local function channel()
	local q = {}
	-- love channels copy what is pushed (the game reuses one request table for every path request)
	local function copy(v) if type(v) ~= "table" then return v end local c = {} for k, x in pairs(v) do c[k] = copy(x) end return c end
	return { push = function(_, v) q[#q + 1] = { v = copy(v), f = FRAME } end,
		supply = function(self, v) self:push(v) end,
		pop = function() local e = q[1] if e and FRAME - e.f >= PATH_LATENCY then table.remove(q, 1) return e.v end end,
		demand = function() local e = table.remove(q, 1) return e and e.v end,
		peek = function() return q[1] end, clear = function() for i = #q, 1, -1 do q[i] = nil end end, count = function() return #q end }
end

function game.initPathfinderThreads()
	game.pathfinderThreads, game.availablePathfinders = {}, {}
	for i = 1, game.MAX_PATHFINDER_THREADS do
		local main, worker = pathfinderThread.new(), pathfinderThread.new()
		local cin, cout = channel(), channel()
		main.threaded = true
		main:setChannels(cin, cout)
		worker:setChannels(cin, cout)
		worker:initGrid(SIM.grid)
		main.worker = worker
		local check = main.checkForPath
		main.checkForPath = function(self)
			-- run the worker: take the request, search, post the result (stamped with the request's frame)
			while cin:peek() do
				local f = cin:peek().f
				local saved = FRAME
				FRAME = f
				worker:update()
				if worker.searchInProgress then worker:update() end
				FRAME = saved
			end
			return check(self)
		end
		main.cancelPath = function(self)
			cin:clear() cout:clear()
			if worker.searchInProgress then worker:abortSearch() end
			self:_finishPathCancel()
			return true
		end
		game.pathfinderThreads[i] = main
		game.availablePathfinders[i] = main
	end
end

-- ---------------------------------------------------------------------------------------------------- bodies / goons
local goonClass = actor.registeredByID.goon
-- push goons are in goon_combat: the sim state is the real combat state with its AI (update) switched off
local COMBAT = npcStates.registeredByID.goon_combat
local SimState = setmetatable({ id = "goon_combat" }, COMBAT.mtindex or { __index = COMBAT })
SimState.mtindex = { __index = SimState }
-- AI off (vision, cover search and shooting are not simulated): only tasks (path, door) run. A goon in a house-clearing
-- push runs combat.update, which tactics.lua replaces with the drill (pushUpdate).
SimState.update = function(self, dt)
	if (self.actor._hcPush or self.actor._pt) and SIM.tactics then return COMBAT.update(self, dt) end -- (patrol.lua squads too)
	self:updateTasks(dt)
end
SimState.checkVisionEnemies = function() end
SimState.handleItems = function() end
SimState.finalizeVisibility = function(_, v) return v end
SimState.getStressDrop = function() return 0 end
SimState.onSightPosChanged = function() end
SimState.handleAvatarAnimation = function() end
SimState.onFinishedWalking = function() end -- push goons (tactics.lua): arriving hands the goon to nothing
-- which way a side-step goes depends on the contact's fixture order (Box2D proxy ids: creation / reactivation order),
-- which a replay can't reproduce. Calibration replays the game's side: SIM.sideOracle[id] = { {t, dx, dy} } where
-- (dx, dy) is where that goon went right after; the direction is kept (perpendicular to the contact), only its sign.
local baseAvoid = SimState.avoidContact
SimState.avoidContact = function(self, mover, flip, contact)
	baseAvoid(self, mover, flip, contact)
	local O = SIM.sideOracle and SIM.sideOracle[mover.id]
	if O and mover.moveDirX then
		local t = SIM.time or 0
		for _, e in ipairs(O) do
			if e[1] >= t - 0.05 and e[1] <= t + 0.15 then
				if mover.moveDirX * e[2] + mover.moveDirY * e[3] < 0 then mover.moveDirX, mover.moveDirY = -mover.moveDirX, -mover.moveDirY end
				break
			end
		end
	end
end
-- who sidesteps on a bump when both have a path is math.random in the game. Calibration replays the game's pick:
-- SIM.oracle[id] = { times (s) at which that goon started a sidestep in the recording }.
local baseDetermine = SimState.determineMovingActor
SimState.determineMovingActor = function(self, other)
	local O = SIM.oracle
	if O then
		local function soon(g) local t = SIM.time or 0 for _, f in ipairs(O[g.id] or {}) do if f >= t - 0.05 and f <= t + 0.15 then return true end end end
		-- only the coin flip (both have a path) is replayed; it always returns `true` (normal negated) in the game
		if self.actor:getPath() and other:getPath() then
			if soon(self.actor) and not soon(other) then return self.actor, true end
			if soon(other) and not soon(self.actor) then return other, true end
		end
	end
	return baseDetermine(self, other)
end

SIM = { goons = {}, byId = {}, forces = {}, log = {}, State = SimState, staticPF = {} } -- staticPF: tiles doors never change

function noop() end
local function fixtureOf(o) return { getUserData = function() return o end, getFilterData = function() return 0 end } end

local NOOPS = { "processAOE", "advanceLightCooldown", "updateTalkText", "updateMelee", "advanceTalkCooldown",
	"updatePOIVisitTimes", "attemptTalk", "setUpdated", "updateBodyTree", "regenGasDamage", "_setVisionRange",
	"updateLightSourceCoords", "unreserveDestinationCoordinates", "clearPathLook", "changeFrustration",
	"goToInteractAnimation", "updateDoorOpenHistory" }

function SIM.addGoon(id, x, y, angle, speed)
	local g = setmetatable({}, goonClass.mtindex or { __index = goonClass })
	for _, n in ipairs(NOOPS) do g[n] = noop end
	g.id, g.class, g.classCounter, g._isValid = id, "goon", "goon", true
	g.x, g.y, g.width, g.height = x, y, 0, 0
	g.grid, g.physics, g.pfGrid = SIM.grid, nil, SIM.pfGrid
	g.MASS, g.damp, g.dampDouble = goonClass.MASS, 30, 60
	g.vx, g.vy, g.moveTime, g.moveX, g.moveY = 0, 0, 0, 0, 0
	g._bx, g._by = x, y
	g.body = {
		getPosition = function() return g._bx, g._by end,
		getLinearVelocity = function() return g.vx, g.vy end,
		applyForce = function(_, fx, fy) local f = SIM.forces[g] or { 0, 0 } f[1], f[2] = f[1] + fx, f[2] + fy SIM.forces[g] = f end,
	}
	g.fixture = fixtureOf(g)
	g.quadtree, g.renderTree, g.aimableQuadTree = { insert = noop }, { insert = noop }, { insert = noop }
	g.avatar = { update = noop }
	g.viewAngle, g.viewAngleRad, g.targetViewAng = angle or 0, math.rad(angle or 0), nil
	g.turnSpeed = goonClass.TURN_SPEED
	g.lookNormalX, g.lookNormalY = math.cos(math.rad(angle or 0)), math.sin(math.rad(angle or 0))
	g.moveNX, g.moveNY, g.moveToViewDotProduct = 0, 0, 1
	g.accelerationConfig = goonClass.accelerationConfig
	g.acceleration, g.topSpeedMult = 1, 1
	g.moveSpeed = speed or goonClass.RUN_SPEED or 80
	g.desiredSpeed, g.slowdown = g.moveSpeed, 0
	g.pathDirection, g.pathUseDelay, g.canUsePath, g.pathBlockTime = 1, 0, true, 0
	g.doorScanTime, g.dt = 0, 1 / 60
	g.collisionResolve, g.collisionResolveMap, g.pendingActorCollisions, g.rangedCollisionsResolve = {}, {}, {}, {}
	g.disabledCollisionsMap, g.curAvoidObjects, g.avoidingObjects = {}, {}, false
	g.stateTime, g.sightTime, g.hearTime, g.bulletFearTime, g.noiseTime, g.lowConfidenceTimeout = 0, 99, 99, 99, 0, 0
	g.noiseReactCooldown, g.playerTouchDuration, g.sightCheckReset = 0, 0, false
	g.gasDamageDelay, g.convoDelay, g.poiVisitUpdateTime = 1, 0, 0
	g.flybyFearCooldown, g.reducedRangeTimeout, g.visionRangeIncreaseTimes, g.nearbyHits = 0, 0, 0, 0
	g.stress, g.fear, g.frustration = 0, 0, 0
	g.weapon = SIM.fakeWeapon
	g.enemiesMap, g.enemies = {}, {}
	g.getEnemyInSight = function() return SIM.playerSeen and SIM.playerSeen(g) or false end
	g.runGenericRaycast = function() return { fixture = nil } end
	g.health, g.maxHealth, g.dead, g.unconscious = 100, 100, false, false
	g.getVisibility = function() return SIM.visibility or 1 end
	g.destPos = require("game/actors/dest_pos_handler").new()
	g.getDestPosObj = function(self) return self.destPos end
	g.runGenericRaycastNoObject = function(self, x1, y1, x2, y2) return SIM.raycast(x1, y1, x2, y2) end
	g.getDistanceTowardsCenter = function(self, o) local ox, oy = o:getCenter() return math.magnitude(ox - self.x, oy - self.y) end
	local s = setmetatable({ actor = g }, SimState.mtindex)
	s:initTaskContainers()
	g.state = s
	g.getState = function(self) return self.state end
	-- other AI states (look-around after a walk, cover, ...) are not simulated: switching to one is a no-op
	local other = setmetatable({}, { __index = function() return noop end })
	g.getStateObject = function() return other end
	g.setState = function(self, st) SIM.stateAsked = SIM.stateAsked or {} SIM.stateAsked[self.id] = st end
	SIM.goons[#SIM.goons + 1] = g
	SIM.byId[id] = g
	return g
end

SIM.actorTree = { query = function(_, qx, qy, qw, qh)
	local o = {} for _, g in ipairs(SIM.goons) do if g.x >= qx and g.x <= qx + qw and g.y >= qy and g.y <= qy + qh then o[#o + 1] = g end end return o end }
-- raycast against walls only for now (doors come with the door model): Python fills SIM.raycast
local NOHIT = { reset = noop }
SIM.raycast = function() return NOHIT end

-- --------------------------------------------------------------------------------------------------------- bridge
local function split(s, sep) local o = {} for p in s:gmatch("[^" .. sep .. "]+") do o[#o + 1] = p end return o end

function SIM.init(W, H, wallsStr, pfStr)
	local walls, pf = {}, {}
	for i in wallsStr:gmatch("%d+") do walls[tonumber(i)] = true end
	-- pf: one char per tile, index 0..
	for i = 1, #pfStr do pf[i - 1] = pfStr:byte(i) - 48 end
	SIM.pfGrid = pf
	SIM.grid = newGrid(W, H, walls, pf)
	for i, v in pairs(pf) do if v == 2 or v == 5 or v == 6 or v == 7 or walls[i] then SIM.staticPF[i] = true end end
	local valid = {}
	game.worldObject = setmetatable({
		validAdjustedPoints = valid,
		getPathfindingGrid = function() return pf end,
		getFloorTileGrid = function() return SIM.grid end,
		getPhysics = function() return nil end,
		getValidPFPos = function(_, i) return valid[i] end,
		storeValidPFPos = function(_, i, j) valid[i] = j end,
		isPhysicsUpdate = function() return false end,
		-- outside the Box2D step these run at once in the game (contacts are delivered after the step here)
		resolvePhysicsMethod = function(_, o, f, a) return f(o, a) end,
		addToPostPhysicsResolve = function(_, o, f, a) return f(o, a) end,
		getActorQuadTree = function() return SIM.actorTree end,
	}, { __index = function(t, k) local s = STUB("worldObject." .. k) rawset(t, k, s) return s end })
	game.initPathfinderThreads()
	game.initMainPathfinder() -- the game's synchronous pathfinder (game.getPath), set up at level load
	pathComputeQueue:init()
	return "ok " .. game.MAX_PATHFINDER_THREADS
end

-- in: "id x y vx vy" lines; runs one frame of game logic; out: "id fx fy" lines + "D a b" disabled pairs + "M ..." moves
function SIM.frame(arg)
	local dt = SIM.dt or 1 / 60
	FRAME = FRAME + 1
	frameTime = dt
	SIM.time = (SIM.time or 0) + dt
	game.levelTime = SIM.time
	local sched
	for line in arg:gmatch("[^\n]+") do
		local p = split(line, " ")
		if p[1] == "S" then
			sched = sched or {}
			sched[p[2]] = { tonumber(p[3]), tonumber(p[4]), tonumber(p[5]) }
		else
			local g = SIM.byId[p[1]]
			if g then g.vx, g.vy = tonumber(p[4]), tonumber(p[5]) g._bx, g._by = tonumber(p[2]), tonumber(p[3]) end
		end
	end
	-- who runs logic this frame, with which dt: replayed from the game (calibration) or world.runNPCLogic's rule
	local upd, fin, rr = SIM.schedule(dt, sched)
	-- runNPCLogic: in-view goons update; round-robin goons re-apply their last force (moveIndividual) every frame,
	-- and the ones whose turn it is also update (so that frame gets both forces, like the game)
	for _, g in ipairs(SIM.goons) do
		if rr[g] then g:moveIndividual(dt) end
	end
	for _, g in ipairs(SIM.goons) do
		if upd[g] then
			local ok, e = xpcall(g.update, debug.traceback, g, upd[g])
			if not ok then SIM.log[#SIM.log + 1] = "update " .. g.id .. ": " .. tostring(e) end
		end
	end
	for _, g in ipairs(SIM.goons) do
		if fin[g] then
			local ok, e = xpcall(g.finishUpdate, debug.traceback, g, fin[g])
			if not ok then SIM.log[#SIM.log + 1] = "tasks " .. g.id .. ": " .. tostring(e) end
			if SIM.onThink then SIM.onThink(g, fin[g]) end
		end
	end
	if SIM.releasePaths then SIM.releasePaths() end
	local doorOut = SIM.doorStep(dt)
	local ok, e = pcall(pathComputeQueue.update, pathComputeQueue)
	if not ok then SIM.log[#SIM.log + 1] = "pcq: " .. tostring(e) end
	local out = {}
	for _, g in ipairs(SIM.goons) do
		local f = SIM.forces[g]
		out[#out + 1] = string.format("%s %.6f %.6f %.3f %d", g.id, f and f[1] or 0, f and f[2] or 0, g.viewAngle or 0, g.path and #g.path or 0)
		SIM.forces[g] = nil
		for fx, v in pairs(g.disabledCollisionsMap) do
			local o = fx.getUserData and fx:getUserData()
			if v and o and o.id then out[#out + 1] = "D " .. g.id .. " " .. o.id end
		end
	end
	for _, l in ipairs(doorOut) do out[#out + 1] = l end
	for _, l in ipairs(SIM.log) do out[#out + 1] = "L " .. l:gsub("\n", " ") end
	SIM.log = {}
	return table.concat(out, "\n")
end

-- contacts after the Box2D step: "B a b nx ny" (begin), "E a b" (end); "W" = a wall, "O:<class>" = an object
local WALL = { WALL = true, SKIP_NPC_COLL = false }
local function objOf(id)
	if id == "W" then return WALL end
	return SIM.byId[id] or SIM.doorById[id]
end

function SIM.contacts(arg)
	for line in arg:gmatch("[^\n]+") do
		local p = split(line, " ")
		local a, b = objOf(p[2]), objOf(p[3])
		if a and b then
			local nx, ny = tonumber(p[4] or 0), tonumber(p[5] or 0)
			local contact = { getNormal = function() return nx, ny end }
			for _, pair in ipairs({ { a, b }, { b, a } }) do
				local me, other = pair[1], pair[2]
				if (me.NPC or me.DOOR) and me.onCollide then
					local fx = other.fixture or fixtureOf(other)
					if p[1] == "B" then
						if me:shouldCollide(fx) then
							local ok, e = pcall(me.onCollide, me, fx, contact)
							if not ok then SIM.log[#SIM.log + 1] = "collide " .. me.id .. ": " .. tostring(e) end
						end
					else
						pcall(me.finishCollide, me, fx, contact)
					end
				end
			end
		end
	end
	return ""
end

-- commands from Python: "goto id x y" etc.
function SIM.cmd(arg)
	local p = split(arg, " ")
	local g = SIM.byId[p[2]]
	if p[1] == "goto" and g then
		g.state:initPathSearchTask(tonumber(p[3]), tonumber(p[4]))
	elseif p[1] == "speed" and g then
		g.moveSpeed = tonumber(p[3])
	elseif p[1] == "face" and g then
		g:setTargetViewAngle(tonumber(p[3]))
	end
	return ""
end

-- ------------------------------------------------------------------------------------------------------------ doors
-- The game's door class (swing, auto-close, open/close logic, bump-close) on a body stand-in; Python mirrors the
-- leaf as a static Box2D box moved every frame (the game teleports it too: setPivot -> setAngle/setPosition).
local doorClass = objects.registeredByID.door
SIM.doors, SIM.doorById = {}, {}

local function ids(str) local o = {} for n in (str or ""):gmatch("%d+") do o[#o + 1] = tonumber(n) end return o end

function SIM.addDoor(id, x, y, jx, jy, w, h, closedDeg, openDeg, opened, angle, cur, cw, ccw)
	local d = setmetatable({}, doorClass.mtindex)
	for _, n in ipairs({ "queueSpriteUpdate", "fireInteractUpdateEvent", "markInUse", "markUnused", "disableInteraction",
		"enableInteraction", "playInteractSound", "_playDoorOpenSound", "makeMemorizable", "makeUnmemorizable", "resetLockpicker",
		"processQueuedSound", "emitBashNoise", "setupShaderHeight", "insertIntoRenderQuadTree" }) do d[n] = noop end
	d.id, d.class, d.classCounter, d._isValid, d._visible = id, "door", objects.getClassID("door"), true, false
	d.width, d.height, d.halfOffset = w, h, w * 0.5
	d.initX, d.initY, d.jointX, d.jointY = x, y, jx, jy
	d.touchers, d.opened, d.moving, d.locked, d.bashes, d.doorHealth, d.pivotang = {}, opened, false, false, 0, 250, 0
	d.targetRotation, d.bashDuration, d.lockHealth = 0, 0, 100
	d:setClosedRotation(closedDeg)
	d:setOpenRotation(openDeg)
	d.angle, d.angleDeg = angle, math.deg(angle)
	d.evaluateGridIndexes = SIM.DOOR_EVAL_OPEN and (opened and true or false) or true
	d.isPlayerTouching = function() return false end
	d.getPassesHeightTest = function() return true end
	d.getVirtualHeight = function() return 300 end
	d.getID = function(self) return self.id end
	d.setPos = function(self, px, py) self.x, self.y = px, py end
	local b = { a = angle, x = x, y = y }
	b.getAngle = function() return b.a end
	b.setAngle = function(_, a) b.a = a d._moved = true end
	b.getPosition = function() return b.x, b.y end
	b.setPosition = function(_, px, py) b.x, b.y = px, py d._moved = true end
	b.getType = function() return "static" end
	b.setActive = noop -- door bashing (body off, sensor on) is not simulated
	d.body = b
	d.bashSBody = setmetatable({}, { __index = function() return noop end }) -- the bash sensor: not simulated
	d.fixture = fixtureOf(d)
	d.actorTree = { executeLimited = function(_, qx, qy, qw, qh, obj, fn)
		for _, g in ipairs(SIM.goons) do
			if g.x >= qx and g.x <= qx + qw and g.y >= qy and g.y <= qy + qh then if fn(obj, g) == false then return end end
		end
	end }
	d.pfGridUpdateIndexes, d.pfGridUpdateIndexesCW, d.pfGridUpdateIndexesCCW = ids(cur), ids(cw), ids(ccw)
	d.pfGridUpdateIndexesActive = d.pfGridUpdateIndexes
	-- world._changePathfindingGridState for this door's active tile list: tiles under a wall or another obstacle keep
	-- their value; a tile whose centre box (+-4 px) touches the settled leaf's bounding box becomes DOOR (3); the rest
	-- WALKABLE (door settled) or FREE (door moving / just closed: the leaf doesn't count, evaluateGridIndexes off).
	d.updatePathfindingGrid = function(self)
		local ev = self.evaluateGridIndexes
		local a = self.body.a
		local x1, y1 = self.jointX, self.jointY
		local x2, y2 = x1 + math.cos(a) * self.width, y1 + math.sin(a) * self.width
		local hx, hy = math.abs(math.sin(a)) * self.height * 0.5 + 0.3, math.abs(math.cos(a)) * self.height * 0.5 + 0.3
		local ax0, ax1, ay0, ay1 = math.min(x1, x2) - hx, math.max(x1, x2) + hx, math.min(y1, y2) - hy, math.max(y1, y2) + hy
		for _, i in ipairs(self.pfGridUpdateIndexesActive or self.pfGridUpdateIndexes) do
			if not SIM.staticPF[i] then
				local v = ev and PF.WALKABLE or PF.FREE
				if ev and self.opened then -- closed doors in the exported grids never show DOOR (3)
					local gx, gy = SIM.grid:convertIndexToCoordinates(i)
					local cx, cy = gx * 16 - 8, gy * 16 - 8
					if cx + 4 >= ax0 and cx - 4 <= ax1 and cy + 4 >= ay0 and cy - 4 <= ay1 then v = PF.DOOR end
				end
				SIM.pfGrid[i] = v
			end
		end
	end
	d.x, d.y = x, y
	d:setPivot(angle)
	d.x, d.y = b.x, b.y
	d._moved = true
	SIM.doors[#SIM.doors + 1] = d
	SIM.doorById[id] = d
	return d
end

-- scanForDoorInPath: a world raycast; only door leaves are tested (a wall between a goon and its next path tile
-- doesn't happen on a valid path)
local HIT = { reset = function(self) self.fixture, self.fraction = nil, 1 end, fraction = 1 }
local function segHit(x1, y1, x2, y2, x3, y3, x4, y4)
	local d = (x2 - x1) * (y4 - y3) - (y2 - y1) * (x4 - x3)
	if d == 0 then return nil end
	local t = ((x3 - x1) * (y4 - y3) - (y3 - y1) * (x4 - x3)) / d
	local u = ((x3 - x1) * (y2 - y1) - (y3 - y1) * (x2 - x1)) / d
	if t >= 0 and t <= 1 and u >= 0 and u <= 1 then return t end
end
SIM.raycast = function(x1, y1, x2, y2)
	HIT.fixture, HIT.fraction = nil, 1
	for _, d in ipairs(SIM.doors) do
		local a = d.body.a
		if SIM.DOORLINE and math.abs(d.jointX - x1) < 400 and math.abs(d.jointY - y1) < 400 then
			local ex, ey = d.jointX + math.cos(a) * d.width, d.jointY + math.sin(a) * d.width
			local t = segHit(x1, y1, x2, y2, d.jointX, d.jointY, ex, ey)
			if t and t < HIT.fraction then HIT.fraction, HIT.fixture = t, d.fixture end
		elseif math.abs(d.jointX - x1) < 400 and math.abs(d.jointY - y1) < 400 then
			-- the leaf's box (width x height), as Box2D's ray test sees the fixture: a goon passing the hinge by a
			-- pixel still hits it (the bare centre line missed: game_trace_b6, door_u_158)
			local c, s_ = math.cos(a), math.sin(a)
			local nx, ny = -s_ * d.height * 0.5, c * d.height * 0.5
			local ex, ey = d.jointX + c * d.width, d.jointY + s_ * d.width
			local P = { { d.jointX + nx, d.jointY + ny }, { ex + nx, ey + ny }, { ex - nx, ey - ny }, { d.jointX - nx, d.jointY - ny } }
			for k = 1, 4 do
				local p1, p2 = P[k], P[k % 4 + 1]
				local t = segHit(x1, y1, x2, y2, p1[1], p1[2], p2[1], p2[2])
				if t and t < HIT.fraction then HIT.fraction, HIT.fixture = t, d.fixture end
			end
		end
	end
	return HIT
end

-- dynamic objects step (after the AI, before the path queue, like main_state). Returns moved leaves for Python.
function SIM.doorStep(dt)
	local out = {}
	for _, d in ipairs(SIM.doors) do
		if d.moving or d.interactorNPC then
			local ok, e = xpcall(d.update, debug.traceback, d, dt)
			if not ok then SIM.log[#SIM.log + 1] = "door " .. d.id .. ": " .. tostring(e) end
		end
		if d._moved then
			d._moved = false
			out[#out + 1] = string.format("R %s %.4f %.4f %.6f %d", d.id, d.body.x, d.body.y, d.body.a, d.opened and 1 or 0)
		end
	end
	return out
end

-- ------------------------------------------------------------------------------------------- update schedule
-- world.runNPCLogic / finishNPCLogic: goons in view (SIM.inView) update every frame with the frame dt; the rest are
-- round-robin: every npcUpdateDelay (1/30 s) half of them update with dt = max(1/30, frame dt), the other half on
-- the next frame; in between their last force is re-applied (moveIndividual).
SIM.rr, SIM.npcUpdateTime, SIM.rng = {}, 0, { 1, 1 }
SIM.inView = function(g) return SIM.allInView ~= false end
function SIM.schedule(dt, replay)
	local upd, fin, isRR = {}, {}, {}
	if replay then
		for _, g in ipairs(SIM.goons) do local r = replay[g.id]
			if r then if r[1] > 0 then upd[g] = r[1] end if r[2] > 0 then fin[g] = r[2] end if r[3] == 1 then isRR[g] = true end end end
		return upd, fin, isRR
	end
	local rr = {}
	for _, g in ipairs(SIM.goons) do if SIM.inView(g) then upd[g], fin[g] = dt, dt else rr[#rr + 1] = g isRR[g] = true end end
	SIM.npcUpdateTime = SIM.npcUpdateTime - dt
	if SIM.npcUpdateTime <= 0 and #rr > 0 then
		local n, r = #rr, SIM.rng
		local a, b
		if r[2] <= 1 then a, b = n, math.max(1, math.ceil(n / 2)) else a, b = math.max(r[2] - 1, 1), 1 end
		r[1], r[2] = a, b
		local step = math.max(world.npcUpdateDelay, dt)
		for i = math.min(n, a), math.min(n, b), -1 do upd[rr[i]], fin[rr[i]] = step, step end
		if b <= 1 then SIM.npcUpdateTime = world.npcUpdateDelay end
	end
	return upd, fin, isRR
end

function SIM.setDoor(id, opened, angle)
	local d = SIM.doorById[id]
	if not d then return end
	d.opened, d.moving, d.closing = opened, false, false
	d:setPivot(angle)
	-- (the game: a closed door's tiles are FREE, an open one's WALKABLE/DOOR - door.lua's settle; true for all doors gave
	-- the sim WALKABLE closed doorways, so no diagonal paths through them, which the game has: game_house_start_b6 F lines)
	d.evaluateGridIndexes = opened and true or false
	d:setupBestPFGridListMatch()
	d:updatePathfindingGrid()
end

-- calibration: a found path is handed over at the time the game's goon got its path (worker-thread timing varies
-- 0-20 ms in the game). SIM.pathOracle[id] = { times }; unused times are consumed in order.
do
	local GP = stateTasks.registeredByID.get_path
	local base = GP.onPathFound
	SIM.pendingPaths = {}
	GP.onPathFound = function(self, path, ...)
		local O = SIM.pathOracle and SIM.pathOracle[self.actor.id]
		if O then
			local t = SIM.time or 0
			while O[1] and O[1] < t - 0.03 do table.remove(O, 1) end
			if O[1] and O[1] > t + 1e-4 and O[1] < t + 0.1 then
				SIM.pendingPaths[#SIM.pendingPaths + 1] = { at = table.remove(O, 1), task = self, path = path, args = { ... } }
				return
			end
			if O[1] and O[1] <= t + 1e-4 then table.remove(O, 1) end
		end
		return base(self, path, ...)
	end
	SIM.releasePaths = function()
		local t, keep = SIM.time or 0, {}
		for _, p in ipairs(SIM.pendingPaths) do
			if p.at <= t + 1e-4 then base(p.task, p.path, unpack(p.args)) else keep[#keep + 1] = p end
		end
		SIM.pendingPaths = keep
	end
end

-- ------------------------------------------------------------------------------------------- the mod (tactics.lua)
-- weapons are not simulated: a goon holds a stand-in SMG that never reloads
SIM.fakeWeapon = setmetatable({ category = "SMG", getID = function() return "sim_smg" end, isReloading = function() return false end,
	getMag = function() return 30 end, getMagSize = function() return 30 end, getAlmostFullMagSize = function() return 25 end },
	{ __index = function() return noop end })
-- the real finishUpdate also runs detection / disturbance bookkeeping the sim doesn't have: state:update only
goonClass.finishUpdate = function(self, dt) self.state:update(dt) end

function SIM.loadTactics()
	game.DIFFICULTY_MUTATORS_BY_ID = {}
	game.registerDifficultyMutators = function(d) game.DIFFICULTY_MUTATORS_BY_ID[d.id] = { buildExclusionsList = noop } end
	game.playthrough = nil
	game.levelTime = SIM.time or 0
	game.WORLD_TILE_WIDTH = 16
	game.getObjectByID = function(id) return SIM.doorById[id] or SIM.byId[id] end
	rawset(_G, "mapEditor", { getMapConfigFileData = function() return nil end })
	rawset(_G, "weapons", { registeredByID = {} })
	local w = game.worldObject
	w.getNPCs = function() return SIM.goons end
	w.getObjects = function() return SIM.doors end
	w.getPFGridValue = function(_, i) return SIM.pfGrid[i] end
	w.setPFGridIndexValue = function(_, i, v) SIM.pfGrid[i] = v end
	-- arriving: a push goon is handed to nothing (tactics wraps combat.onFinishedWalking), others to combat's own
	SimState.onFinishedWalking = nil
	-- the mod runs in the game's mod sandbox: an env copied from MODENV (game/steam_envinit.lua, the game's own list)
	-- with a require for the mod's files; boot.lua hands the real globals over as mapEditor:getMapConfigFileData("boot.lua").G
	rawset(_G, "mapEditor", { getMapConfigFileData = function(_, n) if n == "boot.lua" then return { G = _G } end end })
	rawset(_G, "MODENV", nil)
	require("game/steam_envinit")
	local env = {}
	for k, v in pairs(MODENV) do env[k] = v end
	env.require = function(name)
		local ch = rawget(_G, "CH_" .. name)
		if not ch then return nil end
		local f = assert(loadstring(ch, "=" .. name))
		setfenv(f, env)
		return f()
	end
	SIM.modEnv = env
	local T = env.require("tactics")
	SIM.tactics = T
	return T and "tactics " .. tostring(T.startClear ~= nil) or "no tactics"
end
