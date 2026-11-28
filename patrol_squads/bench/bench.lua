-- Headless bench: runs the UNCHANGED mod (files/main.lua) on a stand-in for the game, on a level exported from the
-- real game (bench/maps/*.json, converted to MAP by bench.py). Only what the mod touches is modelled: the tile grid
-- and pathfinding grid, goons with the native idle patrol (advancePatrol etc. as decompiled), path following at the
-- real walk speeds, body pushing, doors (see "doors" below; --nodoors turns them off), raw pf tile states (pf 2/5/6/7
-- block; --oldpf = only 2, like the first export). No vision or combat. Prepended by bench.py: MAP, ARGS, MOD_SRC.
-- Writes clash.txt (per squad member every 0.25 s), doors.txt (door events), doors_summary.txt next to the stats.

local OUT = ARGS.out
local DT = 1 / 60
local OBSTRUCTED = 2
local TILE = 16
local DOORS, GAMEREF = {}, nil -- door model (filled below, after the game table exists)

local function game_levelTime()
	return GAMEREF.levelTime
end

---------------------------------------------------------------- grid

local W, H = MAP.width, MAP.height
local tiles, pf = {}, {}

-- PATHFIND_TILE_STATE (world.lua): FREE 0, WALKABLE 1, OBSTRUCTED 2, DOOR 3, GARAGE_DOOR 4, CLIMBABLE 5, WINDOW 6,
-- OBSTRUCTED_LOW 7. Paths never cross 2/5/6/7 (pathfinder_thread_shared obstructedTileTypes); feet don't either.
local WALKABLE, DOORTILE = 1, 3
local BLOCKS = { [2] = true, [5] = true, [6] = true, [7] = true }

if ARGS.oldpf then -- like the first export: only OBSTRUCTED blocks (what the mod itself checks)
	BLOCKS = { [2] = true }
end

for cy = 0, #MAP.rows - 1 do
	local row = MAP.rows[cy + 1]
	local prow = MAP.pf and MAP.pf[cy + 1]

	for cx = 0, W - 1 do
		local c = row:sub(cx + 1, cx + 1)
		local i = cy * W + cx

		tiles[i] = { id = c == " " and 0 or 1, wallID = c == "#" and 1 or 0 }

		if prow then -- raw pf state per tile (export v2)
			pf[i] = tonumber(prow:sub(cx + 1, cx + 1)) or OBSTRUCTED
		else -- old export: only OBSTRUCTED was kept
			pf[i] = (c == "x" or c == "#" or c == " ") and OBSTRUCTED or 0
		end
	end
end

local grid = { tiles = tiles, _gridWidth = W, gridWidth = W, gridHeight = H, tileWidth = TILE, tileHeight = TILE }

function grid:getTileIndex(cx, cy)
	return cy * W + cx
end

function grid:convertIndexToCoordinates(i)
	local x = i % W

	return x, math.ceil((i - x) / W)
end

function grid:gridToWorld(cx, cy)
	return cx * TILE, cy * TILE
end

function grid:worldToGrid(x, y)
	return math.min(W, math.max(1, math.ceil(x / TILE))), math.min(H, math.max(1, math.ceil(y / TILE)))
end

local function walkableTile(cx, cy)
	local i = cy * W + cx
	local t = tiles[i]

	return t and t.id ~= 0 and t.wallID == 0 and not BLOCKS[pf[i]]
end

local function walkablePx(x, y)
	return walkableTile(math.ceil(x / TILE), math.ceil(y / TILE))
end

-- Feet vs walls: a small box (goons squeeze through 1-tile doors in game; the 24 px hitbox is for bullets/bodies).
local FOOT = 6

local function footClear(x, y)
	return walkablePx(x - FOOT, y - FOOT) and walkablePx(x + FOOT, y - FOOT) and walkablePx(x - FOOT, y + FOOT)
		and walkablePx(x + FOOT, y + FOOT)
end

-- A body already inside an obstruction (spawned there, or pushed) may move anywhere: physics would push it out.
local function stepOK(n, x, y)
	return footClear(x, y) or not footClear(n.x, n.y)
end

-- A*, 8-way, no corner cutting, the game's tile costs (pathfinder_thread setScoreAdjust): WALKABLE +1.5, DOOR +4,
-- +4 when a 4-neighbour is blocked.
local function astar(sx, sy, tx, ty)
	if not walkableTile(tx, ty) then
		return nil
	end

	local function extra(cx, cy)
		local v = pf[cy * W + cx]
		local e = v == WALKABLE and 1.5 or v == DOORTILE and 4 or 0

		if not (walkableTile(cx, cy - 1) and walkableTile(cx, cy + 1) and walkableTile(cx - 1, cy) and walkableTile(cx + 1, cy)) then
			e = e + 4
		end

		return e
	end

	local start, goal = sy * W + sx, ty * W + tx
	local open, came, cost = { start }, { [start] = false }, { [start] = 0 }
	local f = { [start] = 0 }
	local closed = {}

	while #open > 0 do
		local bi, best = 1, math.huge

		for k, n in ipairs(open) do
			if f[n] < best then
				bi, best = k, f[n]
			end
		end

		local cur = table.remove(open, bi)

		if cur == goal then
			break
		end

		closed[cur] = true

		local cx, cy = cur % W, math.floor(cur / W)

		for dx = -1, 1 do
			for dy = -1, 1 do
				if (dx ~= 0 or dy ~= 0) and walkableTile(cx + dx, cy + dy)
					and (dx == 0 or dy == 0 or (walkableTile(cx + dx, cy) and walkableTile(cx, cy + dy))) then
					local n = (cy + dy) * W + cx + dx

					if not closed[n] then
						local c = cost[cur] + ((dx ~= 0 and dy ~= 0) and 1.414 or 1) + extra(cx + dx, cy + dy)

						if not cost[n] or c < cost[n] then
							if not cost[n] then
								open[#open + 1] = n
							end

							cost[n], came[n] = c, cur
							f[n] = c + math.sqrt(((cx + dx) - tx) ^ 2 + ((cy + dy) - ty) ^ 2)
						end
					end
				end
			end
		end

		if #open > 4000 then
			return nil
		end
	end

	if came[goal] == nil then
		return nil
	end

	local path, n = {}, goal

	while n do
		table.insert(path, 1, n)
		n = came[n]
	end

	return path
end

---------------------------------------------------------------- routes

local routes = {}

for _, r in ipairs(MAP.routes) do
	local route = { id = r.id, circular = r.circular, points = {}, paths = r.paths }

	for i, p in ipairs(r.points) do
		route.points[i] = {
			x = p.x, y = p.y, wait = p.wait or 0, look = p.look or 0, waitR = p.waitR or 0, lookR = p.lookR or 0,
			getPos = function(self) return self.x, self.y end,
			getWaitLength = function(self) return self.wait end,
			getLookAngle = function(self) return self.look end,
			getWaitLengthReverse = function(self) return self.waitR end,
			getLookAngleReverse = function(self) return self.lookR end,
		}
	end

	function route:getIndexes() return self.points end
	function route:getPaths() return self.paths end
	function route:getCircular() return self.circular end
	function route:getID() return self.id end
	function route:setInUse() end
	function route:setDefaultUser() end

	routes[r.id] = route
end

---------------------------------------------------------------- engine stand-ins

local npcs, byID = {}, {}
local idCounter = 0

local worldClass = { PATHFIND_TILE_STATE = { OBSTRUCTED = OBSTRUCTED } }

function worldClass.onMapStarted(self) end

local worldObject = setmetatable({ npcs = npcs, mapID = MAP.map }, { __index = worldClass })

function worldClass.getNPCs(self) return self.npcs end
function worldClass.getMapID(self) return self.mapID end
function worldClass.getMapName(self) return self.mapID end

local npcStates = { registeredByID = {} }

function npcStates.registerNew(self, st, base)
	self.registeredByID[st.id] = st

	if base then
		setmetatable(st, { __index = self.registeredByID[base] })
		st.baseClass = self.registeredByID[base]
	end
end

local baseState = { id = "base_state" }

function baseState.checkVisionEnemies() end
function baseState.update() end

npcStates.registeredByID.base_state = baseState

local idle = setmetatable({ id = "goon_idle", shouldReturnToPatrol = true }, { __index = baseState })
local combat = setmetatable({ id = "goon_combat", COMBAT = true }, { __index = baseState })

function combat.onEntered() end

npcStates.registeredByID.goon_idle = idle
npcStates.registeredByID.goon_combat = combat

-- goon_idle as decompiled (states/idle.lua update / advancePatrol / startPathFor... / onPathRemoved)
function idle.update(self, dt)
	local a = self.actor
	local walking = false

	if self.walkPathTime and self.walkPathTime > 0 then
		self.walkPathTime = self.walkPathTime - dt
		walking = true

		if self.walkPathTime <= 0 then
			self:onFinishedPatrolWait()
		end
	end

	if not walking and not a:getPath() and a:getCanUsePath() and a:getActivePatrolRoute() then
		if self.patrolTimeout > 0 then
			self.patrolTimeout = math.max(0, self.patrolTimeout - dt)

			if self.patrolTimeout <= 0 then
				self:startPathForCurPatrolPoint()
			end
		else
			self:advancePatrol()
		end
	end
end

function idle.onFinishedPatrolWait(self)
	self:advancePatrol()
end

function idle.clearQueuedPatrolPoint(self)
	self.walkPathTime = nil
end

function idle.advancePatrol(self)
	local a = self.actor
	local route = a:getActivePatrolRoute()

	if not route then
		return
	end

	local idx, pts, dir = a:getPatrolRouteIndex(), route:getIndexes(), self.patrolDirection

	if self.walkPathTime and self.walkPathTime <= 0 then
		self:clearQueuedPatrolPoint()
	else
		local p = pts[idx]
		local ang, wait

		if dir == 1 then
			ang, wait = p:getLookAngle(), p:getWaitLength()
		else
			ang, wait = p:getLookAngleReverse(), p:getWaitLengthReverse()
		end

		if wait > 0 then
			self.walkPathTime = wait
			a:setTargetViewAngle(ang)

			return
		end
	end

	local nxt = idx + dir
	local np = pts[nxt]

	if not np then
		if route:getCircular() then
			self.patrolDirection, nxt = 1, 1
		elseif dir == 1 then
			self.patrolDirection, nxt = -1, math.max(1, #pts - 1)
		else
			self.patrolDirection, nxt = 1, math.min(#pts, 2)
		end

		np = pts[nxt]

		if not np then
			self.patrolDirection, nxt = 1, 1
			np = pts[1]
		end
	end

	a:setPatrolRouteIndex(nxt)
	self:startPathForPatrolPoint(np)
end

function idle.startPathForPatrolPoint(self, point)
	self:initPathSearchTask(point:getPos())
end

function idle.startPathForCurPatrolPoint(self)
	local a = self.actor

	if a:getPath() then
		return
	end

	local route = a:getActivePatrolRoute()
	local p = route and route:getIndexes()[a:getPatrolRouteIndex()]

	if p then
		local px, py = p:getPos()
		local gx, gy = grid:worldToGrid(px, py)
		local ax, ay = grid:worldToGrid(a:getPos())

		if gx ~= ax and gy ~= ay then -- sic: the game checks both coordinates differ
			self:initPathSearchTask(px, py)
		end

		return true
	end

	return false
end

function idle.initPathSearchTask(self, x, y)
	local a = self.actor
	local sx, sy = grid:worldToGrid(a:getPos())
	local tx, ty = grid:worldToGrid(x, y)
	local path = astar(sx, sy, tx, ty)

	if path and #path > 1 then
		a:setPathDirection(1)
		a:setPath(path)
	end
end

function idle.onPathRemoved(self)
	self.patrolTimeout = 1.5
end

function idle._onPathRemoved(self)
	self:onPathRemoved()
end

function idle.onFinishedWalking(self)
	self:advancePatrol()
end

function idle.onPatrolRouteSet(self, route, noAdvance)
	if not noAdvance then
		self:advancePatrol()
	end
end

function idle.returnToPatrol(self)
	local a = self.actor

	if not a:getActivePatrolRoute() and a.relaxedPatrolRoute then
		a:setActivePatrolRoute(a.relaxedPatrolRoute)
	else
		self:startPathForCurPatrolPoint()
	end
end

-- Door-related native idle methods (idle.lua / base_goon_state.lua / state.lua as decompiled).
function idle.clearPath(self)
	self.actor:setPath(nil)
	self:handleEnterPathing()
end

function idle.handleEnterPathing(self)
	if self.id == self.actor.IDLE_STATE then
		-- getShouldReturnToInitialSpot is false for every goon here (all have a relaxed route or stand still)
		if not self.actor.static then
			self:returnToPatrol()
		end
	end
end

function idle.onFinishMoveAway(self)
	self:handleEnterPathing()
end

function idle.returnToPatrolling(self)
	if self.actor:getActivePatrolRoute() then
		self:returnToPatrol()
	end
end

function idle.onTaskFinished(self, task)
	if task.id == "interact_door" then
		local a = self.actor
		local route = a:getActivePatrolRoute()

		if route then
			local p = route:getIndexes()[math.max(1, a:getPatrolRouteIndex())]

			if p then
				self:startPathForPatrolPoint(p)

				return true
			end
		end
	end
end

-- toucher bumped by a swinging door: walks 0.3 s in the opener->door direction, loses its path
function idle._onDoorOpenFail(self, opener, toucher, door)
	if toucher == self.actor then
		local ang = math.atan2(door.y - opener.y, door.x - opener.x)

		toucher:setMoveDir(math.cos(ang), math.sin(ang), 0.3)
		toucher:disableObjectCollision(door, 44)
		self:clearPath()
	elseif toucher == opener then
		toucher:disableObjectCollision(door, 44)
	end

	if self.doorTask then
		self.doorTask:onDoorOpenFail(opener, toucher, door)
	end
end

function idle.onDoorOpenFail(self, opener, toucher, door)
	self:_onDoorOpenFail(opener, toucher, door)
end

-- pathDoorBusyAttempts 2, pathBusyTimeCutoff 10, pathBlockOnDoorBusy 4
function idle.onDoorInPathUsedByAnotherActor(self, door)
	local a = self.actor

	if a.lastOpenDoor == door and a.lastOpenDoorTimes >= 2 and game_levelTime() - a.lastOpenDoorTime < 10 then
		a:blockPathFor(4)
		DOORS.log("busy_block", door, a)
	end
end

function idle.attemptStartConversation() return false end
function idle.canTalkTo() return false end
function idle.checkVisionEnemies() end

-- goon
local goon = {
	class = "goon", IDLE_STATE = "goon_idle", START_STATE = "goon_idle", WALK_SPEED = 35, PATROL_SPEED = 43,
	skinColors = { 1, 2, 3, 4, 5 }, name = "Goon",
}

local actor = { registeredByID = { goon = goon } }

function actor.new(cls)
	local cl = actor.registeredByID[cls] or goon
	local g = setmetatable({}, { __index = cl })

	g.x, g.y, g.grid, g.pfGrid, g.stateMap = 0, 0, grid, pf, {}
	g.moveSpeed, g.pathUseDelay, g.pathDirection, g.expLevel = 35, 0, 1, 2
	g.noColl, g.pathBlockTime, g.lastOpenDoorTimes = {}, 0, 0
	g.state = g:getStateObject("goon_idle")

	return g
end

function goon.getStateObject(self, id)
	local s = self.stateMap[id]

	if not s then
		s = setmetatable({ actor = self, patrolDirection = 1, patrolTimeout = 0 }, { __index = npcStates.registeredByID[id] })
		self.stateMap[id] = s
	end

	return s
end

function goon.getPos(self) return self.x, self.y end
function goon.setPos(self, x, y) self.x, self.y = x, y end
function goon.setStartPos(self, x, y) self.startX, self.startY, self.x, self.y = x, y, x, y end
function goon.setViewAngle(self, a) self.viewAngle = a end
function goon.setTargetViewAngle(self, a) self.targetViewAng = a end
function goon.setSkinColor(self, c) self.skinColorID = c end
function goon.setStartingWeapon(self, w) self.startingWeapon = w end
function goon.getStartingWeapon(self) return self.startingWeapon end
function goon.setWeapon(self, w) self.weapon = w end
function goon.setExperienceLevel(self, l) self.expLevel = l end
function goon.getExperienceLevel(self) return self.expLevel end
function goon.getExperienceConfig(self) return { health = 75 + 10 * (self.expLevel or 1) } end
function goon.updateMapName() end
function goon._getName(self) return self.name end
function goon.assignID(self) idCounter = idCounter + 1 self.id = self.class .. "_" .. idCounter end
function goon.getID(self) return self.id end
function goon.setID(self, id) self.id = id end
function goon.makeActive(self) npcs[#npcs + 1] = self byID[self.id] = self end
function goon.onPlacedIntoMap() end
function goon.onMapStarted() end
function goon.getRelaxedPatrolRoute(self) return self.relaxedPatrolRoute end
function goon.getActivePatrolRoute(self) return self.patrolRoute end
function goon.getPatrolRouteIndex(self) return self.patrolRouteIdx end
function goon.setPatrolRouteIndex(self, i) self.patrolRouteIdx = i end

function goon.setActivePatrolRoute(self, route, idx, noAdvance)
	self.patrolRoute, self.patrolRouteIdx = route, idx or 1

	if self.state then
		self.state:onPatrolRouteSet(route, noAdvance)
	end
end

function goon.clearPatrolRoute(self) self.patrolRoute, self.patrolRouteIdx = nil, nil end
function goon.clearRelaxedPatrolRoute(self) self.relaxedPatrolRoute = nil end
function goon.setMoveSpeed(self, v) self.moveSpeed = v end
function goon.useWalkSpeed(self) self.moveSpeed = self.WALK_SPEED end
function goon.usePatrolSpeed(self) self.moveSpeed = self.PATROL_SPEED end
function goon.getEnemyInSight() return false end
function goon.onCombatWarned() end
function goon.setupCellCoordinates() end
function goon.getPath(self) return self.path end
function goon.setPathDirection(self, d) self.pathDirection = d end
function goon.getCanUsePath(self) return self.canUsePath end
function goon.setPathUseDelay(self, d) self.pathUseDelay, self.canUsePath = d, d <= 0 end
function goon.save(self) return {} end
function goon.load() end

function goon.adjustPathCoords(self, node)
	local cx, cy = grid:convertIndexToCoordinates(node)

	return cx * TILE - TILE / 2, cy * TILE - TILE / 2
end

function goon.setPath(self, p)
	if p and #p == 0 then
		p = nil
		self.state:onFinishedWalking()
	end

	if not p then
		self.path = nil

		if self.state then
			self.state:_onPathRemoved()
		end

		return
	end

	self.path, self.pathIdx = p, 1

	if #p > 1 then
		local x, y = self:adjustPathCoords(p[1])

		if math.sqrt((x - self.x) ^ 2 + (y - self.y) ^ 2) < 12 then
			self.pathIdx = 2
		end
	end
end

function goon.getState(self) return self.state end
function goon.setMoveDir(self, x, y, d) self.moveDirX, self.moveDirY, self.moveDuration = x, y, d end
function goon.blockPathFor(self, t) self.pathBlockTime = t end
function goon.disableObjectCollision(self, obj, d) self.noColl[obj] = d end
function goon.getEnableDoorCollision(self, door) return self.lastOpenDoor ~= door end
function goon.enableObjectCollision(self, obj) self.noColl[obj] = nil end
function goon.getInitialized() return true end

function goon.onOpenDoor(self, door) -- updateDoorOpenHistory
	local prev = self.lastOpenDoor

	self.lastOpenDoor, self.lastOpenDoorTime = door, game_levelTime()
	self.lastOpenDoorTimes = prev == door and self.lastOpenDoorTimes + 1 or 0
end

function goon.getApproachingTile(self, tile, n)
	local p = self.path

	if not p then
		return false
	end

	local tx, ty = grid:convertIndexToCoordinates(tile)

	for k = self.pathIdx or 1, math.min(#p, (self.pathIdx or 1) + n) do
		local x, y = grid:convertIndexToCoordinates(p[k])

		if math.sqrt((tx - x) ^ 2 + (ty - y) ^ 2) <= 1.5 then
			return true
		end
	end

	return false
end

-- Native-ish movement: walk to the current waypoint at moveSpeed, next waypoint within 4 px, end of path ->
-- onFinishedWalking (the idle state's advancePatrol). Feet can't enter walls (slide along them).
function goon.update(self, dt)
	if self.pathUseDelay > 0 then
		self:setPathUseDelay(math.max(0, self.pathUseDelay - dt))
	end

	if self.state then
		self.state:update(dt)

		if self.state.doorTask then
			self.state.doorTask:update(dt)
		end
	end

	-- goon.lua update: a move-away (door bump) beats the path; pathBlockTime (door busy) pauses it
	if self.moveDuration then
		local nx, ny = self.x + self.moveDirX * self.moveSpeed * dt, self.y + self.moveDirY * self.moveSpeed * dt

		if stepOK(self, nx, ny) then
			self.x, self.y = nx, ny
		end

		self.moveDuration = self.moveDuration - dt

		if self.moveDuration <= 0 then
			self.moveDuration = nil
			self.state:onFinishMoveAway()
		end

		return
	end

	local path = self.path

	if not path then
		self.pathBlockTime = math.max(0, self.pathBlockTime - dt)

		return
	end

	if self.pathBlockTime > 0 then
		self.pathBlockTime = self.pathBlockTime - dt

		return
	end

	if not self.canUsePath then
		return
	end

	if DOORS.scan(self) then -- usePath: a door in the way -> door task, path cleared
		return
	end

	path = self.path

	if not path then
		return
	end

	local tx, ty = self:adjustPathCoords(path[self.pathIdx])
	local dx, dy = tx - self.x, ty - self.y
	local d = math.sqrt(dx * dx + dy * dy)
	local step = self.moveSpeed * dt

	if d <= math.max(4, step) then
		if stepOK(self, tx, ty) then
			self.x, self.y = tx, ty
		end

		self.pathIdx = self.pathIdx + 1

		if self.pathIdx > #path then
			self.path = nil
			self.state:onFinishedWalking()
		end

		return
	end

	local nx, ny = self.x + dx / d * step, self.y + dy / d * step

	if stepOK(self, nx, ny) then
		self.x, self.y = nx, ny
	elseif stepOK(self, nx, self.y) then
		self.x = nx
	elseif stepOK(self, self.x, ny) then
		self.y = ny
	end
end

---------------------------------------------------------------- the mod, loaded unchanged

local files = {}
local fsMock = {
	write = function(name, data)
		local f = io.open(OUT .. "/" .. name, "w")

		f:write(data)
		f:close()
	end,
}
local G = { love = { filesystem = fsMock } }

local game = {
	worldObject = worldObject, levelTime = 0, WORLD_TILE_WIDTH = TILE, MAIN_FRAMEBUFFER_PRIORITY = 1000000,
	DIFFICULTY_MUTATORS_BY_ID = {}, _squadStatsOn = true,
	idlePatrolController = { getRouteByID = function(_, id) return routes[id] end },
}

function game.getObjectByID(id) return byID[id] end

GAMEREF = game

---------------------------------------------------------------- doors
-- objects/door.lua, door_sliding.lua, actors/states/tasks/interact_door_task.lua, goon.lua usePath/scanForDoorInPath,
-- idle.lua _onDoorOpenFail, as decompiled. Leaf = 48 px segment; hinged leaves swing round the joint at 1.5 pi rad/s
-- (eased), sliding ones slide 48 px at 100 px/s. Closed doors are free in the pf grid: paths go through, the goon whose
-- next path node lies past a closed leaf opens it. Garage / elevator doors are left to their grid state.
local HPI = math.pi / 2
local DOOR_R = 12 -- goon physics circle (actor._initHitbox: hitboxW / 2)
local doorList = {}
local doorLog = io.open(OUT .. "/doors.txt", "w")

DOORS.counts = {}

local function radDiff(a, b)
	local d = (a - b) % (2 * math.pi)

	return d > math.pi and 2 * math.pi - d or d
end

local function truncRad(a)
	a = a % (2 * math.pi)

	return a > math.pi and a - 2 * math.pi or a
end

function DOORS.log(ev, d, a, extra)
	DOORS.counts[ev] = (DOORS.counts[ev] or 0) + 1
	doorLog:write(("%.2f|%s|%s|%s|%.0f|%.0f|%s\n"):format(game.levelTime, ev, tostring(d.id), a and a.id or "-",
		a and a.x or d.x, a and a.y or d.y, extra or ""))

	if a then
		a._doorEv, a._doorEvT = ev, game.levelTime
	end
end

local Door = {}

Door.__index = Door

function Door:place()
	local c, s = math.cos(self.ang), math.sin(self.ang)

	if self.sliding then
		self.x, self.y = self.jx + (24 + self.s) * c, self.jy + (24 + self.s) * s
	else
		self.x, self.y = self.jx + 24 * c, self.jy + 24 * s
	end

	self.ax, self.ay, self.bx, self.by = self.x - 24 * c, self.y - 24 * s, self.x + 24 * c, self.y + 24 * s
end

-- an open, still leaf marks its tiles DOOR (+4 path cost); moving or closed: back to the map's own states
function Door:setPF(open)
	if self.pfTiles then
		for i, v in pairs(self.pfTiles) do
			pf[i] = v
		end

		self.pfTiles = nil
	end

	if open then
		self.pfTiles = {}

		for k = 0, 8 do
			local cx, cy = grid:worldToGrid(self.ax + (self.bx - self.ax) * k / 8, self.ay + (self.by - self.ay) * k / 8)
			local i = cy * W + cx

			if not self.pfTiles[i] and not BLOCKS[pf[i]] and pf[i] ~= DOORTILE then
				self.pfTiles[i] = pf[i]
				pf[i] = DOORTILE
			end
		end
	end
end

function Door:setMoving()
	self.moving = true
	self:setPF(false)
end

-- getAngleOffset: open away from the actor (side of the leaf tip it stands on)
function Door:angleOffset(a)
	local tx, ty = self.x + 24 * math.cos(self.ang), self.y + 24 * math.sin(self.ang)

	if truncRad(math.atan2(ty - a.y, tx - a.x) - self.closedRad) < 0 then
		return -HPI, -1
	end

	return HPI, 1
end

function Door:setupClosing(dir)
	self.closing = true

	if self.sliding then
		self.target, self.dir = 0, -1

		return
	end

	self.target, self.start = self.closedRad, self.ang
	self.dir = dir or -(self.dir or 1)
end

function Door:setupOpening(a)
	if self.sliding then
		self.target, self.dir, self.closing = self.invert and -48 or 48, 1, false

		return
	end

	local off, sgn = self:angleOffset(a)
	local tgt = self.closedRad + off

	if radDiff(tgt, self.ang) - HPI > 0.001 then
		return self:setupClosing(sgn)
	end

	self.target, self.start, self.dir, self.closing = tgt, self.ang, sgn, false
end

-- adjustMoveAngle: false when the target is reached
function Door:moveStep(dt)
	if self.sliding then
		local d, st = self.target - self.s, 100 * dt

		if math.abs(d) > st then
			self.s = self.s + (d > 0 and st or -st)
			self:place()

			return true
		end

		self.s = self.target
		self:place()

		return false
	end

	local k = math.min(1, 0.25 + math.abs(self.ang - self.target) / math.max(1e-6, math.abs(self.start - self.target)))
	local step = self.dir * dt * k * 1.5 * math.pi
	local before = radDiff(self.target, self.ang)

	if before > math.abs(step) and radDiff(self.target, self.ang + step) < before then
		self.ang = self.ang + step
		self:place()

		return true
	end

	self.ang = self.target -- reached (or a step that would turn away: snap, the game's wrap logic never does that)
	self:place()

	return false
end

function Door:interact(a) -- interactDoor + doInteractDoor (NPC opener; NPCs ignore locks)
	if self.opener and self.opener ~= a then
		self.opener.state:onDoorOpenFail(self.opener, a, self)
		a.state:onDoorOpenFail(self.opener, a, self)
	end

	self.closeTimeout, self.interactorNPC = 1, true

	if self.moving then
		if self.closing then
			self:setupOpening(a)
		else
			self:setupClosing()
		end
	elseif self.opened then
		self:setupClosing()
	else
		self:setupOpening(a)
	end

	if self.sliding or radDiff(self.target, self.ang) > 0.01 then
		self:setMoving()
	end

	if self.opener then
		self.lastOpener = self.opener
	end

	self.opener = a
	DOORS.log(self.closing and "npc_close" or "npc_open", self, a)

	return true
end

function Door:inFront(a)
	if self.sliding then
		return radDiff(math.atan2(self.y - a.y, self.x - a.x), self.ang - math.pi) < HPI
	end

	local tx, ty = self.x + 24 * math.cos(self.ang), self.y + 24 * math.sin(self.ang)

	return radDiff(math.atan2(ty - a.y, tx - a.x), self.ang + HPI * self.dir) > HPI
end

-- onCollide: a leaf that starts touching an actor in its way early in the swing turns back (bumpClose)
function Door:onCollide(a)
	if not (self.moving and not self.bumpClose and self:inFront(a)) then
		return
	end

	if not self.sliding then
		if radDiff(self.ang, math.atan2(a.y - self.y, a.x - self.x)) >= 0.8 * math.pi then
			return
		end

		if radDiff(self.ang, self.target) <= HPI * 0.75 then
			return
		end
	end

	if self.closing then
		self:setupOpening(a)
	else
		self:setupClosing()
	end

	DOORS.log("bump", self, a, self.opener and self.opener.id)

	if self.opener then
		self.opener.state:onDoorOpenFail(self.opener, a, self)
		a.state:onDoorOpenFail(self.opener, a, self)
	end

	self.bumpClose = true
end

function Door:update(dt)
	if self.moving then
		if not self:moveStep(dt) then -- openLogic: finished
			self.opened = not self.closing
			self.inUse = false
			self.moving, self.bumpClose = false, false

			if self.opener then
				self.lastOpener = self.opener
			end

			self.opener = nil
			self:setPF(self.opened)
		end
	elseif self.interactorNPC then -- hasActorsNearby: no living actor in a 140 px square for 1 s -> close
		local near = false

		for _, n in ipairs(npcs) do
			if math.abs(n.x - self.x) <= 70 and math.abs(n.y - self.y) <= 70 then
				near = true

				break
			end
		end

		if near then
			self.closeTimeout = 1
		elseif self.closeTimeout then
			self.closeTimeout = self.closeTimeout - dt

			if self.closeTimeout <= 0 then
				self.closeTimeout, self.interactorNPC = nil, nil
				self:setupClosing()
				self:setMoving()
				DOORS.log("autoclose", self)
			end
		end
	end
end

local Task = { id = "interact_door" }

Task.__index = Task

function Task:onDoorOpenFail(opener, toucher, door)
	if opener == self.actor then
		self.reopen = true
	end
end

function Task:blockAllies() -- blockNearbyAllies: 300 px box, next 10 path nodes within 1.5 tiles of the opener's tile
	local a, d = self.actor, self.door
	local tile = grid:getTileIndex(grid:worldToGrid(a.x, a.y))

	for _, n in ipairs(npcs) do
		if n ~= a and not self.blockedMap[n] and math.abs(n.x - a.x) <= 150 and math.abs(n.y - a.y) <= 150
			and n:getApproachingTile(tile, 10) then
			self.blockedMap[n] = true
			self.blocked[#self.blocked + 1] = n
			n:setPathUseDelay(1.25)
			n:disableObjectCollision(d, 44)
			n.state:onDoorInPathUsedByAnotherActor(d)
			n._doorWaitFor = d
			DOORS.log("ally_wait", d, n, a.id)
		end
	end
end

function Task:begin() -- beginOpeningDoor
	self.reopen = false

	local a, d = self.actor, self.door

	if not d.moving then
		d:interact(a)
	end

	a:setPathUseDelay(1.25)
	a:disableObjectCollision(d, 44)
	a:onOpenDoor(d)
	self:blockAllies()
end

function Task:update(dt)
	local d, st, a = self.door, self.state, self.actor

	if d.moving then
		self:blockAllies()

		return
	end

	if self.reopen then
		DOORS.log("reopen", d, a)
		self:begin()

		return
	end

	st:clearPath()
	a:setPathUseDelay(0)
	st.doorTask = nil
	st:onTaskFinished(self) -- finish(): onTaskFinished, onFinish (returnToPatrolling), removeTask -> unrestrictDoor
	st:returnToPatrolling()
	a:setPathUseDelay(0)
	d.inUse = false

	for _, n in ipairs(self.blocked) do
		n:setPathUseDelay(0)

		if n:getEnableDoorCollision(d) then
			n:enableObjectCollision(d)
		end

		n._doorWaitFor = nil
		n.state:clearPath()
	end
end

local function segHit(px, py, qx, qy, ax, ay, bx, by) -- segment p-q against a-b: fraction along p-q or nil
	local rx, ry, sx, sy = qx - px, qy - py, bx - ax, by - ay
	local den = rx * sy - ry * sx

	if math.abs(den) < 1e-9 then
		return nil
	end

	local t = ((ax - px) * sy - (ay - py) * sx) / den
	local u = ((ax - px) * ry - (ay - py) * rx) / den

	return t >= 0 and t <= 1 and u >= 0 and u <= 1 and t or nil
end

-- usePath -> scanForDoorInPath (every frame): ray from the goon to path node pathIdx + 1
function DOORS.scan(a)
	local p = a.path
	local tx, ty = a:adjustPathCoords(p[math.min(#p, a.pathIdx + 1)])
	local best, bt

	for _, d in ipairs(DOORS.near(a.x, a.y)) do
		if math.abs(d.x - a.x) < 100 and math.abs(d.y - a.y) < 100 then
			local t = segHit(a.x, a.y, tx, ty, d.ax, d.ay, d.bx, d.by)

			if t and (not bt or t < bt) then
				best, bt = d, t
			end
		end
	end

	if not best then
		return false
	end

	local d = best
	local within = math.sqrt((a.x - d.x) ^ 2 + (a.y - d.y) ^ 2) <= 24

	if (d.opened and not within) or (a.noColl[d] and not within) then
		return false
	end

	local st = a.state

	if not d.moving and not d.inUse and not a.moveDuration then
		if not st.doorTask then
			local task = setmetatable({ actor = a, state = st, door = d, blocked = {}, blockedMap = {} }, Task)

			d.inUse = true
			st.doorTask = task
			task:begin()
			a.canUsePath = false
		end
	else
		DOORS.log("busy_clear", d, a) -- door moving / in use by someone else: path dropped, stands
	end

	st:clearPath()

	return true
end

-- after movement: leaves push actors out (static body), new contacts may bump the swing back
function DOORS.collide()
	for _, n in ipairs(npcs) do
		for d, far in pairs(n.noColl) do
			if math.sqrt((n.x - d.x) ^ 2 + (n.y - d.y) ^ 2) > far then
				n.noColl[d] = nil
			end
		end
	end

	for _, n in ipairs(npcs) do
		for _, d in ipairs(DOORS.near(n.x, n.y)) do
			if math.abs(n.x - d.x) < 40 and math.abs(n.y - d.y) < 40 and not n.noColl[d] then
				local sx, sy = d.bx - d.ax, d.by - d.ay
				local t = math.max(0, math.min(1, ((n.x - d.ax) * sx + (n.y - d.ay) * sy) / (sx * sx + sy * sy)))
				local qx, qy = d.ax + sx * t, d.ay + sy * t
				local dx, dy = n.x - qx, n.y - qy
				local dd = math.sqrt(dx * dx + dy * dy)

				if dd < DOOR_R then
					if not d.touchers[n] then
						d.touchers[n] = true
						d:onCollide(n)
					end

					if not n.noColl[d] then
						if dd < 0.01 then
							dx, dy, dd = -sy / 48, sx / 48, 1
						end

						local px, py = qx + dx / dd * DOOR_R, qy + dy / dd * DOOR_R

						if stepOK(n, px, py) then
							n.x, n.y = px, py
						end

						n._doorPushT = game.levelTime
					end
				elseif dd > DOOR_R + 1 then
					d.touchers[n] = nil
				end
			else
				d.touchers[n] = nil
			end
		end
	end
end

function DOORS.update(dt)
	for _, d in ipairs(doorList) do
		d:update(dt)
	end
end

for _, e in ipairs(not ARGS.nodoors and MAP.doors or {}) do
	if e.door and not e.garage then
		local c = math.rad(e.closed or 0)
		local d = setmetatable({ id = e.id, class = e.class, closedRad = c, ang = c, s = 0, dir = 1, touchers = {},
			sliding = e.class == "door_sliding", invert = e.invertMove }, Door)

		d.jx, d.jy = e.jx or e.x - 24 * math.cos(c), e.jy or e.y - 24 * math.sin(c)

		if e.opened then -- open at map start: side unknown, take +90 (sliding: open slot)
			d.opened = true
			d.ang = d.sliding and c or c + HPI
			d.s = d.sliding and (d.invert and -48 or 48) or 0
		end

		d:place()
		d:setPF(d.opened)
		doorList[#doorList + 1] = d
	end
end

DOORS.list = doorList

-- doors by 128 px cell of the hinge (a leaf never leaves 48 px of it); near() = the 3x3 cells round a point
local CELL, cells, nearCache = 128, {}, {}

for _, d in ipairs(doorList) do
	local k = math.floor(d.jx / CELL) * 65536 + math.floor(d.jy / CELL)

	cells[k] = cells[k] or {}
	table.insert(cells[k], d)
end

function DOORS.near(x, y)
	local cx, cy = math.floor(x / CELL), math.floor(y / CELL)
	local key = cx * 65536 + cy
	local l = nearCache[key]

	if not l then
		l = {}

		for i = -1, 1 do
			for j = -1, 1 do
				for _, d in ipairs(cells[(cx + i) * 65536 + cy + j] or {}) do
					l[#l + 1] = d
				end
			end
		end

		nearCache[key] = l
	end

	return l
end

function game.registerDifficultyMutators(t)
	t.buildExclusionsList = function() end
	game.DIFFICULTY_MUTATORS_BY_ID[t.id] = t
end

local weaponsRegistered = {}

for _, n in ipairs(MAP.npcs) do
	if n.weapon then
		weaponsRegistered[n.weapon] = { id = n.weapon }
	end
end

local env = {
	mapEditor = { getMapConfigFileData = function() return { G = G } end },
	actor = actor, npcStates = npcStates, world = worldClass, game = game,
	objects = { registeredByID = {} },
	weapons = {
		registeredByID = weaponsRegistered,
		instantiate = function(_, id) return { getID = function() return id end, postLoad = function() end } end,
	},
	priorityRenderer = { add = function() end, remove = function() end },
	love = { keyboard = { isDown = function() return false end }, graphics = {} },
	print = function(...) io.write("[mod] ", table.concat({ ... }, " "), "\n") end,
}

setmetatable(env, { __index = _G })

local chunk = assert(loadstring(MOD_SRC, "@files/main.lua"))

setfenv(chunk, env)
chunk()

---------------------------------------------------------------- the level

for _, n in ipairs(MAP.npcs) do
	local g = actor.new("goon")

	g.id, g.class, g.expLevel = n.id, n.class or "goon", n.level or 1
	g.IDLE_STATE = n.idle or "goon_idle"
	g.weapon = n.weapon and env.weapons.instantiate(nil, n.weapon) or nil
	g.startingWeapon = n.weapon

	local route = n.route and routes[n.route]

	if route and g.IDLE_STATE == "goon_idle" and g.class == "goon" then
		local p = route.points[1]

		g:setStartPos(p.x, p.y)
		g.relaxedPatrolRoute = route
		g:setActivePatrolRoute(route, 1, true)
	else
		g:setStartPos(n.x, n.y)
		g.static = true
	end

	g:setPathUseDelay(0)
	g:makeActive()
end

worldObject:onMapStarted()

---------------------------------------------------------------- run

local trace = io.open(OUT .. "/trace.txt", "w")
local steps = math.floor(ARGS.seconds / DT)

local clash = io.open(OUT .. "/clash.txt", "w")
local CLASH_EVERY = 15 -- frames per clash sample (0.25 s)

for step = 1, steps do
	game.levelTime = game.levelTime + DT
	DOORS.update(DT)

	for _, n in ipairs(npcs) do
		if not n.static then
			n:update(DT)
		end
	end

	-- bodies push each other apart (24 px apart), never into walls; standing NPCs don't budge
	for i = 1, #npcs do
		local a = npcs[i]

		for j = i + 1, #npcs do
			local b = npcs[j]
			local dx, dy = b.x - a.x, b.y - a.y

			if dx < 24 and dx > -24 and dy < 24 and dy > -24 then
				local d = math.sqrt(dx * dx + dy * dy)

				if d < 24 then
					if d < 0.01 then
						dx, dy, d = 1, 0, 1
					end

					local push = (24 - d) / 2
					local ux, uy = dx / d * push, dy / d * push
					local sa, sb = a.static and 0 or (b.static and 2 or 1), b.static and 0 or (a.static and 2 or 1)

					if sa > 0 and stepOK(a, a.x - ux * sa, a.y - uy * sa) then
						a.x, a.y = a.x - ux * sa, a.y - uy * sa
					end

					if sb > 0 and stepOK(b, b.x + ux * sb, b.y + uy * sb) then
						b.x, b.y = b.x + ux * sb, b.y + uy * sb
					end
				end
			end
		end
	end

	DOORS.collide()

	-- clash samples: per squad member, every 0.25 s: displacement, body overlap time, mode, door involvement
	local sqs = game._squadState and game._squadState[worldObject]

	for i = 1, #npcs do
		local a = npcs[i]

		if a._squadID then
			for j = i + 1, #npcs do
				local b = npcs[j]

				if b._squadID == a._squadID and math.abs(a.x - b.x) < 20 and math.abs(a.y - b.y) < 20
					and (a.x - b.x) ^ 2 + (a.y - b.y) ^ 2 < 400 then
					a._cOvl, b._cOvl = (a._cOvl or 0) + DT, (b._cOvl or 0) + DT
				end
			end
		end
	end

	if step % CLASH_EVERY == 0 then
		local out = {}

		for _, n in ipairs(npcs) do
			if n._squadID then
				local st = sqs and sqs[n._squadID]
				local moved = n._cX and math.sqrt((n.x - n._cX) ^ 2 + (n.y - n._cY) ^ 2) or 99
				local door = n.state.doorTask and "opening" or n._doorWaitFor and "ally_wait" or n.moveDuration and "bumped"
					or n.pathBlockTime > 0 and "busy_block" or (n._doorEvT and game.levelTime - n._doorEvT < 1 and n._doorEv)
					or (n._doorPushT and game.levelTime - n._doorPushT < 0.3 and "leaf_push") or "-"
				local route = n.relaxedPatrolRoute and n.relaxedPatrolRoute.id or "?"

				out[#out + 1] = ("%.2f|%s|%s|%d|%d|%s|%.1f|%.1f|%.2f|%.2f|%s|%s|%s"):format(game.levelTime, n._squadID, n.id,
					n._squadRank or 0, n._squadSize or 0, route, n.x, n.y, moved, n._cOvl or 0, tostring(n._squadMode), door,
					tostring(st and st.onBreak or false))
				n._cX, n._cY, n._cOvl = n.x, n.y, 0
			end
		end

		clash:write(table.concat(out, "\n"), "\n")
	end

	if step % (ARGS.every or 30) == 0 then
		local out = { ("T %.2f"):format(game.levelTime) }

		for _, n in ipairs(npcs) do
			if n._squadID then
				local st = game._squadState and game._squadState[worldObject] and game._squadState[worldObject][n._squadID]
				local tg = st and st.targets and st.targets[n]

				out[#out + 1] = ("%s|%s|%d|%s|%.1f|%.1f|lag=%s S=%s tS=%s flip=%s brk=%s leg=%s turnIn=%s v=%s place=%s"):format(
					n._squadID, n.id, n._squadRank or 0, tostring(n._squadMode), n.x, n.y,
					tostring(n._fLag and math.floor(n._fLag)), tostring(st and st.S and math.floor(st.S)), tostring(tg and math.floor(tg.S)),
					tostring(st and st.flip), tostring(st and st.onBreak), tostring(st and st.last), tostring(st and st.legs[st.last] and st.legs[st.last].turnIn),
					tostring(st and st.v and math.floor(st.v)), n._squadPlace and (n._squadPlace[1] .. "," .. n._squadPlace[2]) or "-")
					.. (" ptr=%s:%s path=%s idx=%s can=%s spd=%.0f wp=%s"):format(tostring(n._fId), tostring(n._fN), tostring(n.path and #n.path), tostring(n.pathIdx),
					tostring(n.canUsePath), n.moveSpeed or -1, n.path and n.pathIdx and n.path[n.pathIdx] and ("%.0f,%.0f"):format(n:adjustPathCoords(n.path[n.pathIdx])) or "-")
			end
		end

		trace:write(table.concat(out, "\n"), "\n")
	end
end

trace:close()
clash:close()
doorLog:close()

do
	local f = io.open(OUT .. "/doors_summary.txt", "w")
	local keys = {}

	for k in pairs(DOORS.counts) do
		keys[#keys + 1] = k
	end

	table.sort(keys)

	for _, k in ipairs(keys) do
		f:write(("%s %d\n"):format(k, DOORS.counts[k]))
	end

	f:write(("doors %d\n"):format(#DOORS.list))
	f:close()
end

-- squad tracks at the end (debug): legs with their route point, length, turnaround flag
local dbg = io.open(OUT .. "/tracks.txt", "w")

for id, st in pairs(game._squadState and game._squadState[worldObject] or {}) do
	local lead = byID[id]
	local r = lead and lead.relaxedPatrolRoute

	dbg:write(("%s route=%s circ=%s pts=%d\n"):format(id, r and r.id or "?", tostring(r and r.circular), r and #r.points or 0))

	for leg = st.first, st.last do
		local L = st.legs[leg]

		if L then
			dbg:write(("  leg %d -> point %d  nodes=%d  arc=%.0f  turnIn=%s\n"):format(leg, L.m, #L.line.nodes, L.line.arc[#L.line.arc], tostring(L.turnIn)))
		end
	end
end

dbg:close()
io.write(("bench done: %s, %.0f s simulated, %d npcs\n"):format(MAP.map, game.levelTime, #npcs))
