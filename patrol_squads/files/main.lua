-- Patrol Squads: every patrol route gets a squad. The route's own goon leads; clones ("<name>-clone-patrol") walk
-- the same route in formation (2: side by side, 3: leader in front + 2, 4: 2x2, 5: 2 + 1 + 2).
-- Movement follows iv2-squads/sim.py: only the leader patrols (native patrol on the route's own tile path, moved
-- off the walls and smoothed once per leg). The squad shares one track (the leader's legs); every clone walks that
-- track to its place (leader's track distance + slot); places that overlap slide back, nobody overtakes where two
-- can't stand side by side; at a turnaround each walks in only as far as there is room, turns where it stands, and
-- the formation mirrors (back row leads) so nobody passes anybody. The leader slows for clones that lag.
-- Combat: one member in combat warns the whole squad, cover is picked near the squad, and members stuck in endless
-- alert go back to the route after ALERT_RETURN s and rejoin the squad there. A dead leader is replaced.

local VERSION = "0.8.16"
local native = mapEditor:getMapConfigFileData("boot.lua")
local G = native and native.G

local MUTATOR_ID = "patrolsquads"
local FORCE = true -- on for every playthrough, mutator or not (the multiplayer mod's squads)
local SQUAD_SIZE = 5 -- most goons per squad, leader included (formations exist for 2-5)
local PX_PER_GOON = 120 -- a route gets at most (route length / 120 px) goons in total; under 2: no squad
local IGNORE_LENGTH = false -- debug: every route gets SQUAD_SIZE goons regardless of its length
local CHANCE = 1 -- share of patrol routes that get a squad
local DEBUG_DRAW = false -- Shift+F8 in game: squad overlay on + every NPC blind to you (watch them patrol)
local SUFFIX = "-clone-patrol"

local LAT, ROW = 14, 40 -- sideways offset from the route line; distance between rows (16 px clear behind a body)
local BODY = 24 -- goon hitbox (goon.hitboxW)
local LINE = BODY + 6 -- spacing in line while turning round
local NEED = LAT + 4 -- room each side of the line (body centre) a side-by-side pair needs
local TOL, SLOW_BAND = 10, 30 -- ahead of the slowest by TOL: slow down; by TOL + SLOW_BAND: stand
local MIN_SPEED = 25 -- slower than ~22 px/s the walk animation stops (slides in the stand pose)
local MAX_WAIT = 6 -- seconds standing for the squad, then it walks on for WALK_ON s (a squadmate may be stuck)
local WALK_ON = 3
local FOLLOW_EVERY = 0 -- s between re-planning the clones' places (every frame: they move smoothly with them)
local FOLLOW_GAIN = 1.2 -- px/s of extra speed per px a clone is behind its place (less when ahead)
local STOP_SPEED = 16 -- a clone that should go slower than this stands (the squad has stopped)
local HANDOVER = true -- after a turnaround the goon at the front takes over the patrol (else: formation mirrors)
local SPUR_MIN = 48 -- px: a dead-end stretch at least this long off a junction is a spur worth guarding
local OFF_RATE = 12 -- px/s a goon's spacing drifts toward its formation place (no jumps)
local LOOKAHEAD = 40 -- px of track a clone's path runs past its place, so it never walks off the end
local HURRY = 60 -- px of track behind its place: a clone walks at patrol pace (43) instead of 35
local LAG_SLOW, LAG_WAIT = 30, 160 -- px a clone lags behind its place: the leader eases off / stands
local SNAG_AFTER = 2.5 -- s wanting to walk without moving: skip a waypoint (3x: native pathfinding)
local STUCK_AFTER = 1.2 -- s wanting to walk without moving 3 px: boxed in, the squad stops waiting for it
local REJOIN = 64 -- px from the squad line: further off, path back natively to the patrol point first
local TURN_DEG = 100 -- sharper bends are pinned when smoothing (dead-end tips must still be reached)
local RETRACE_NODES = 6 -- a turnaround: the next leg's first nodes go back over this leg
local COHESION = 200 -- px: in combat, cover further than this from the squad centre is ignored
local ALERT_RETURN = 30 -- s in alert without seeing the player, then back to the route
local TILE = game.WORLD_TILE_WIDTH

-- (forward, lateral) per slot, leader first. Lateral +: right of the walking direction.
local FORMATIONS = {
	[2] = { { 0, -LAT }, { 0, LAT } },
	[3] = { { ROW, 0 }, { 0, -LAT }, { 0, LAT } },
	[4] = { { ROW, -LAT }, { ROW, LAT }, { 0, -LAT }, { 0, LAT } },
	[5] = { { 2 * ROW, -LAT }, { 2 * ROW, LAT }, { ROW, 0 }, { 0, -LAT }, { 0, LAT } },
}

local goon = actor.registeredByID.goon
local idle = npcStates.registeredByID.goon_idle
local combat = npcStates.registeredByID.goon_combat
local coverPoint = objects.registeredByID and objects.registeredByID.cover_point

if not (goon and idle and combat and world and game.registerDifficultyMutators) then
	error("patrol_squads: goon / goon_idle / goon_combat / world missing")
end

-- v0.1 put clones in this state. Kept so those saves still load (they come back as plain idle goons).
if not npcStates.registeredByID.squad_following then
	npcStates:registerNew({ id = "squad_following" }, "goon_idle")
end

-- The co-op mod is optional and may load after us, so look it up when needed.
local function isHost()
	local c = G and G.COOP
	local s = c and c.net and c.net.session

	return not (s and s.ready()) or s.isHost()
end

local function enabled()
	return FORCE or (game.playthrough ~= nil and game.playthrough:hasDifficultyMutator(MUTATOR_ID))
end

local function usable(npc)
	return npc and not npc.dead and not npc.unconscious
end

local function dist(ax, ay, bx, by)
	return math.sqrt((ax - bx) ^ 2 + (ay - by) ^ 2)
end

local function sign(v)
	return v > 0 and 1 or v < 0 and -1 or 0
end

local warned = {}

local function warnOnce(what, err)
	if not warned[what] then
		warned[what] = true
		print("patrol_squads " .. VERSION .. " " .. what .. ": " .. tostring(err))
	end
end

-- Seeded RNG (Park-Miller): the same level always gives the same squads, on every machine.
local function seeded(str)
	local h = 5381

	for i = 1, #str do
		h = (h * 33 + str:byte(i)) % 2147483647
	end

	h = h == 0 and 1 or h

	return function(a, b)
		h = h * 16807 % 2147483647

		local f = (h - 1) / 2147483646

		if not a then
			return f
		end

		if not b then
			a, b = 1, a
		end

		return a + math.floor(f * (b - a + 1))
	end
end

---------------------------------------------------------------- squads (cached once per frame)

local cache = { t = false }

local function rebuild()
	local w, sq = game.worldObject, {}

	for _, npc in ipairs(w:getNPCs()) do
		if npc._squadID then
			local s = sq[npc._squadID] or {}

			sq[npc._squadID] = s
			s[#s + 1] = npc
		end
	end

	-- Ranks follow the living members, so a dead leader is replaced and the formation shrinks with the squad.
	for _, s in pairs(sq) do
		table.sort(s, function(a, b)
			return (a._squadRank or 99) < (b._squadRank or 99)
		end)

		local alive, sx, sy = {}, 0, 0

		for _, m in ipairs(s) do
			if usable(m) then
				alive[#alive + 1] = m

				local x, y = m:getPos()

				sx, sy = sx + x, sy + y
			end
		end

		for i, m in ipairs(alive) do
			m._squadRank, m._squadSize = i, #alive
		end

		s.cx, s.cy = #alive > 0 and sx / #alive or nil, #alive > 0 and sy / #alive or nil
	end

	cache.world, cache.t, cache.squads = w, game.levelTime, sq
end

local function squadOf(npc)
	if cache.world ~= game.worldObject or cache.t ~= game.levelTime then
		rebuild()
	end

	return cache.squads[npc._squadID] or { npc }
end

-- (forward, lateral) of this goon's slot, mirrored after an odd number of turnarounds.
local function slotOf(npc)
	local f = npc._squadRank and FORMATIONS[npc._squadSize or 0]
	local s = f and f[npc._squadRank]

	if not s then
		return nil
	end

	if npc._squadFlip then
		return f[1][1] - s[1], -s[2]
	end

	return s[1], s[2]
end

---------------------------------------------------------------- geometry

local OBSTRUCTED = world.PATHFIND_TILE_STATE.OBSTRUCTED

local function walkablePx(npc, x, y)
	local grid = npc.grid
	local cx, cy = grid:worldToGrid(x, y)
	local i = grid:getTileIndex(cx, cy)
	local t = grid.tiles and grid.tiles[i]

	return t ~= nil and t.id ~= 0 and t.wallID == 0 and npc.pfGrid[i] ~= OBSTRUCTED
end

-- Whole 24 px body fits at (x, y).
local function clearBody(npc, x, y)
	local r = BODY / 2 - 1

	for dx = -r, r, r do
		for dy = -r, r, r do
			if not walkablePx(npc, x + dx, y + dy) then
				return false
			end
		end
	end

	return true
end

-- Open floor all along the segment (4 px steps): a spot can be clear on its own yet sit past a thin wall.
local function openBetween(npc, ax, ay, bx, by)
	local n = math.ceil(math.sqrt((bx - ax) ^ 2 + (by - ay) ^ 2) / 4)

	for i = 1, n do
		if not walkablePx(npc, ax + (bx - ax) * i / n, ay + (by - ay) * i / n) then
			return false
		end
	end

	return true
end

-- (x, y) moved `lat` px right of heading (hx, hy) (screen y points down, so right = (-hy, hx)), shrunk to fit.
local function sideStep(npc, x, y, hx, hy, lat)
	local m = math.sqrt(hx * hx + hy * hy)

	if lat == 0 or m == 0 then
		return x, y
	end

	local rx, ry = -hy / m, hx / m
	local l = lat

	while math.abs(l) >= 2 do
		if clearBody(npc, x + rx * l, y + ry * l) and openBetween(npc, x, y, x + rx * l, y + ry * l) then
			return x + rx * l, y + ry * l
		end

		l = l - 2 * sign(l)
	end

	return x, y
end

local function tileCentre(grid, node)
	local cx, cy = grid:convertIndexToCoordinates(node)
	local x, y = grid:gridToWorld(cx, cy)

	return x - TILE * 0.5, y - TILE * 0.5
end

local function findNode(path, node, near)
	for _, k in ipairs({ near, near + 1, near - 1 }) do
		if path[k] == node then
			return k
		end
	end

	for k = 1, #path do
		if path[k] == node then
			return k
		end
	end
end

---------------------------------------------------------------- the squad's line, per route leg

local function neighbour(route, m, dir)
	local n = #route:getIndexes()
	local nxt = m + dir

	if nxt >= 1 and nxt <= n then
		return nxt
	end

	if route:getCircular() then
		return nxt < 1 and n or 1
	end

	return m - dir -- back-and-forth route turns around here
end

-- Copy of the route's tile path from point a to neighbour b (paths[i]: i -> i+1; the table is shared, copy it).
local function legNodes(route, a, b)
	local paths = route:getPaths()
	local n = #route:getIndexes()
	local p, rev

	-- The wrap-around leg (n -> 1) only exists on circular routes; on a 2-point back-and-forth route "2 -> 1" is
	-- the first leg walked backwards, not a closing leg.
	local circ = route:getCircular()

	if b == a + 1 or (circ and a == n and b == 1) then
		p = paths and paths[a]
	elseif a == b + 1 or (circ and b == n and a == 1) then
		p, rev = paths and paths[b], true
	end

	if not p then
		return nil
	end

	local out = {}

	for i = 1, #p do
		out[i] = p[rev and #p + 1 - i or i]
	end

	return out
end

local function heading(pts, k)
	local a, b = pts[math.max(1, k - 2)], pts[math.min(#pts, k + 2)]

	return b[1] - a[1], b[2] - a[2]
end

-- The free span across the path at (x, y): body-centre offsets along the normal (-60..60 px, 2 px steps) where the
-- whole body fits, the run nearest to the path. Nil when there is none.
local function span(npc, x, y, nx, ny)
	local lo, hi, best

	for o = -60, 60, 2 do
		if clearBody(npc, x + nx * o, y + ny * o) then
			lo, hi = lo or o, o
		elseif lo then
			if not best or math.abs((lo + hi) / 2) < math.abs((best[1] + best[2]) / 2) then
				best = { lo, hi }
			end

			lo, hi = nil, nil
		end
	end

	if lo and (not best or math.abs((lo + hi) / 2) < math.abs((best[1] + best[2]) / 2)) then
		best = { lo, hi }
	end

	return best
end

-- Centre: where a pair fits, get off whichever wall the path hugs; where it doesn't, the middle of the hallway
-- (the squad then walks in line). Smooth: average out the 8-way tile zigzag where the whole body still fits.
-- Smoothing leaves leg ends and sharp bends alone so patrol points and dead-end tips are still reached.
local function buildLine(npc, nodes)
	local grid, n = npc.grid, #nodes
	local raw, pins = {}, { [1] = true, [n] = true }

	for k, node in ipairs(nodes) do
		raw[k] = { tileCentre(grid, node) }
	end

	for k = 3, n - 2 do
		local a1 = math.atan2(raw[k][2] - raw[k - 2][2], raw[k][1] - raw[k - 2][1])
		local a2 = math.atan2(raw[k + 2][2] - raw[k][2], raw[k + 2][1] - raw[k][1])

		if math.abs((a2 - a1 + math.pi) % (2 * math.pi) - math.pi) > math.rad(TURN_DEG) then
			pins[k] = true
		end
	end

	local pts = {}

	for k = 1, n do
		local x, y = raw[k][1], raw[k][2]

		do -- sideways only, so route points and tips stay reachable; smoothing below skips them
			local hx, hy = heading(raw, k)
			local m = math.sqrt(hx * hx + hy * hy)
			local s = m > 0 and span(npc, x, y, -hy / m, hx / m)

			if s then
				local nx, ny = -hy / m, hx / m
				local shift

				if s[2] - s[1] >= 2 * NEED then
					shift = math.max(s[1] + NEED, math.min(s[2] - NEED, 0)) -- a pair fits: just off the walls
				else
					shift = (s[1] + s[2]) / 2 -- in line: middle of the hallway
				end

				x, y = x + nx * shift, y + ny * shift
			end
		end

		pts[k] = { x, y }
	end

	for _ = 1, 4 do
		local new = {}

		for k = 1, n do
			new[k] = pts[k]
		end

		for k = 3, n - 2 do
			if not pins[k] then
				local sx, sy = 0, 0

				for j = k - 2, k + 2 do
					sx, sy = sx + pts[j][1], sy + pts[j][2]
				end

				sx, sy = sx / 5, sy / 5

				if clearBody(npc, sx, sy) then
					new[k] = { sx, sy }
				end
			end
		end

		pts = new
	end

	local arc = { 0 }

	for k = 2, n do
		arc[k] = arc[k - 1] + dist(pts[k - 1][1], pts[k - 1][2], pts[k][1], pts[k][2])
	end

	return { nodes = nodes, pts = pts, arc = arc }
end

local LINES = setmetatable({}, { __mode = "k" }) -- route -> "a>b" -> line or false

local function legLine(npc, route, a, b)
	local byRoute = LINES[route] or {}
	local key = a .. ">" .. b

	LINES[route] = byRoute

	if byRoute[key] == nil then
		local nodes = legNodes(route, a, b)

		byRoute[key] = nodes and #nodes > 1 and buildLine(npc, nodes) or false
	end

	return byRoute[key] or nil
end

-- The out-leg goes back over the in-leg (dead end, route end): a turnaround.
local RETRACE = setmetatable({}, { __mode = "k" })

local function retraces(npc, inL, outL)
	local byIn = RETRACE[inL] or {}

	RETRACE[inL] = byIn

	if byIn[outL] == nil then
		local turn = false

		local k = math.min(RETRACE_NODES, #outL.nodes, #inL.nodes)

		if k >= 2 then
			local grid, seen = npc.grid, {}

			for _, node in ipairs(inL.nodes) do
				local cx, cy = grid:convertIndexToCoordinates(node)

				for dx = -1, 1 do
					for dy = -1, 1 do
						seen[(cx + dx) .. "," .. (cy + dy)] = true
					end
				end
			end

			turn = true

			for i = 1, k do
				local cx, cy = grid:convertIndexToCoordinates(outL.nodes[i])

				if not seen[cx .. "," .. cy] then
					turn = false
					break
				end
			end
		end

		byIn[outL] = turn
	end

	return byIn[outL]
end

---------------------------------------------------------------- the squad's track (only the leader patrols)

-- Per squad: the legs the leader walked / walks (squad line per leg, s0 = track distance where the leg starts),
-- the leader's track distance S, and the formation flip. Clones never patrol: each one walks the track to its slot.
local STATE = setmetatable({}, { __mode = "k" }) -- world -> squad id -> state

game._squadState = STATE -- debug bridge / harness traces read it

local function stateOf(id)
	local w = game.worldObject
	local byWorld = STATE[w] or {}

	STATE[w] = byWorld
	byWorld[id] = byWorld[id] or { legs = {}, first = 1, last = 0, flip = false }

	return byWorld[id]
end

local function sAt(s, id, n)
	local L = s.legs[id]

	return L.s0 + L.line.arc[n]
end

-- (leg id, node) on the track at distance S, clamped to the track.
local function locate(s, S)
	for id = s.last, s.first, -1 do
		local L = s.legs[id]

		if L and S >= L.s0 then
			local arc, n = L.line.arc, 1

			while n < #arc and arc[n + 1] <= S - L.s0 do
				n = n + 1
			end

			return id, n
		end
	end

	return s.first, 1
end

local function trackPos(npc, s, id, n, lat)
	local pts = s.legs[id].line.pts
	local p = pts[n]

	if not lat or lat == 0 then
		return p[1], p[2]
	end

	local hx, hy = heading(pts, n)

	return sideStep(npc, p[1], p[2], hx, hy, lat)
end

-- Next node along the track (legs share their route point: a new leg continues from its 2nd node).
local function nextNode(s, id, n)
	if n < #s.legs[id].line.pts then
		return id, n + 1
	end

	if s.legs[id + 1] then
		return id + 1, math.min(2, #s.legs[id + 1].line.pts)
	end
end

-- Nearest track node to (x, y), scanning forward from (id, n) for at most `count` nodes.
local function nearestOnTrack(s, x, y, id, n, count)
	local bid, bn, bd = id, n, math.huge

	while id and count > 0 do
		local p = s.legs[id].line.pts[n]
		local d = dist(x, y, p[1], p[2])

		if d < bd then
			bid, bn, bd = id, n, d
		end

		id, n = nextNode(s, id, n)
		count = count - 1
	end

	return bid, bn, bd
end

local function leaderOf(members)
	for _, m in ipairs(members) do
		if m._squadRank == 1 and usable(m) then
			return m
		end
	end
end

local function following(c)
	return usable(c) and c.state and c.state.id == c.IDLE_STATE
end

local function stuck(m)
	return m._squadWantsToWalk and game.levelTime - (m._squadMovedAt or game.levelTime) > STUCK_AFTER
end

-- Turnaround: everyone turns where they stand. Each clone's place moves to the same spot on the way back and the
-- formation mirrors (back row leads), so nobody has to pass anybody.
local function mirror(s, members)
	local L, old = s.legs[s.last], s.legs[s.last - 1]

	for _, c in ipairs(members) do
		if c._squadRank ~= 1 and c._fId then
			local x, y = c:getPos()
			local _, n, d = nearestOnTrack(s, x, y, s.last, 1, #L.line.pts)

			c._fPrefix = nil

			-- Not on the stretch the route comes back over (the turn was up a spur, I'm in the corridor it leaves
			-- from): keep walking my old leg to where the new leg passes, then join it there. Jumping straight onto
			-- the new leg cut diagonally across walls and corners (the knots at spur ends).
			if d > 24 and old and c._fId == s.last - 1 then
				local jp, best, bj = L.line.pts[n], math.huge, nil

				for k = c._fN, #old.line.pts do
					local p = old.line.pts[k]
					local dd = dist(p[1], p[2], jp[1], jp[2])

					if dd < best then
						best, bj = dd, k
					end
				end

				if bj and best <= 24 and bj > c._fN then
					local ks = {}

					for k = c._fN + 1, bj do
						ks[#ks + 1] = k
					end

					c._fPrefix = { line = old.line, ks = ks }
				end
			end

			c._fId, c._fN, c._fGoalId = s.last, n, nil
		end
	end

	s.placeGen = (s.placeGen or 0) + 1 -- everyone keeps its spacing and gets a new place from its order in the line
end

-- After a turnaround the goon at the front of the line (furthest along the way back) takes over the patrol; the old
-- leader, now at the back, becomes a follower where it stands. Nobody runs past the others to get to the front.
local function handOver(s, members, old, route, m, dir)
	local L = s.legs[s.last]
	local _, on = nearestOnTrack(s, old.x, old.y, s.last, 1, #L.line.pts)
	local front, frontS = nil, sAt(s, s.last, on) + 10

	for _, c in ipairs(members) do
		if c ~= old and following(c) and c._fId and s.legs[c._fId] then
			local cS = c._fPrefix and -math.huge or sAt(s, c._fId, c._fN)

			if cS > frontS then
				front, frontS = c, cS
			end
		end
	end

	if not front then
		return false
	end

	front._squadRank, old._squadRank = 1, front._squadRank
	old:clearPatrolRoute()
	old._squadPath, old._fId, old._fN, old._fGoalId = nil, s.last, on, nil
	old:setPath(nil)

	local st = front:getStateObject(front.IDLE_STATE)

	st.patrolDirection, st.walkPathTime, st.patrolTimeout = dir, nil, 0
	front._squadPath, front._fPrefix = nil, nil
	front:setPath(nil)
	front:setActivePatrolRoute(route, m, true)
	cache.t = false -- ranks changed: rebuild the squad list now
	st:startPathForCurPatrolPoint()

	return true
end

-- Track bookkeeping from the leader's native patrol: a new leg when its patrol point changes; its track distance.
local function syncLeader(lead, s, members)
	local route = lead:getActivePatrolRoute()
	local st = lead:getStateObject(lead.IDLE_STATE)
	local m = lead:getPatrolRouteIndex()
	local dir = st.patrolDirection or 1

	if not (route and m) then
		return false
	end

	if s.route ~= route then
		s.legs, s.first, s.last, s.route, s.S = {}, 1, 0, route, nil
	end

	local L = s.legs[s.last]

	if not L or L.m ~= m then
		local from = L and L.m
		local line = from and legLine(lead, route, from, m) or legLine(lead, route, neighbour(route, m, -dir), m)

		if not line then
			return false
		end

		local turned = L and L.turnIn

		s.last = s.last + 1
		s.legs[s.last] = { line = line, m = m, s0 = L and (L.s0 + L.line.arc[#L.line.arc]) or 0 }

		if s.last - s.first > 4 then
			s.legs[s.first] = nil
			s.first = s.first + 1
		end

		if turned then
			mirror(s, members)

			if not HANDOVER then
				s.flip = not s.flip
			end
		end

		L = s.legs[s.last]

		-- Does the next leg go back over this one? (Not for the very first leg: the leader only starts here.)
		local out = legLine(lead, route, m, neighbour(route, m, dir))

		L.turnIn = s.last > 1 and out ~= nil and retraces(lead, line, out)

		-- A spur: the route only doubles back over the end of this leg (a dead end off a junction), not the whole
		-- leg. The leader takes half the squad in; the other half guards the junction (computeTargets).
		if L.turnIn then
			local grid, seen = lead.grid, {}

			for _, node in ipairs(out.nodes) do
				local cx, cy = grid:convertIndexToCoordinates(node)

				for dx = -1, 1 do
					for dy = -1, 1 do
						seen[(cx + dx) .. "," .. (cy + dy)] = true
					end
				end
			end

			local j = #line.nodes

			while j > 1 do
				local cx, cy = grid:convertIndexToCoordinates(line.nodes[j - 1])

				if not seen[cx .. "," .. cy] then
					break
				end

				j = j - 1
			end

			local arc = line.arc

			if j > 2 and arc[#arc] - arc[j] >= SPUR_MIN and arc[j] >= 32 then
				local a, b = line.pts[j], line.pts[math.max(1, j - 3)]

				L.spurS, L.spurAng = L.s0 + arc[j], math.deg(math.atan2(b[2] - a[2], b[1] - a[1]))
			end
		end

		if turned and HANDOVER and handOver(s, members, lead, route, m, dir) then
			return false -- the new leader runs the patrol (and this bookkeeping) from the next frame on
		end
	end

	for _, mm in ipairs(members) do
		mm._squadFlip = s.flip
	end

	local pts, arc = L.line.pts, L.line.arc
	local x, y = lead:getPos()
	local n, S

	if lead.path and lead.path == lead._squadPath and lead.pathIdx and lead._squadLine == L.line then
		n = math.max(1, math.min(#pts, lead._squadFirst + lead.pathIdx - 1))
		S = L.s0 + math.max(0, arc[n] - dist(x, y, pts[n][1], pts[n][2]))
	else
		local _, nn = nearestOnTrack(s, x, y, s.last, 1, #pts)

		S = L.s0 + arc[nn]
	end

	local now = game.levelTime

	if s.S and s.vAt and now > s.vAt then
		local v = (S - s.S) / (now - s.vAt)

		s.v = (s.v or 0) * 0.85 + math.max(0, math.min(60, v)) * 0.15
	end

	s.S, s.m, s.dir, s.vAt = S, m, dir, now

	return true
end

-- Every clone's target place on the track (shared per squad, a few times a second).
local function computeTargets(s, lead, members)
	local fl = slotOf(lead)
	local L = s.legs[s.last]
	local endS = L.s0 + L.line.arc[#L.line.arc]
	local order = {}

	for _, c in ipairs(members) do
		if c ~= lead and following(c) and slotOf(c) then
			order[#order + 1] = c
		end
	end

	table.sort(order, function(a, b)
		local sa = a._fPrefix and a._fS or a._fId and s.legs[a._fId] and sAt(s, a._fId, a._fN) or -1
		local sb = b._fPrefix and b._fS or b._fId and s.legs[b._fId] and sAt(s, b._fId, b._fN) or -1

		return sa > sb
	end)

	-- Places go by order in the line, not by rank: the clone furthest along takes the front-most free place, and a
	-- side-by-side pair takes left/right by the side each one is already on. Nobody crosses anybody (after a
	-- turnaround the mirrored formation would otherwise send clones through each other).
	local places = {}
	local f = FORMATIONS[lead._squadSize or 0] or {}

	for r = 2, #f do
		local pf, pl = f[r][1], f[r][2]

		if s.flip then
			pf, pl = f[1][1] - pf, -pl
		end

		places[#places + 1] = { pf, pl }
	end

	table.sort(places, function(a, b)
		return a[1] > b[1] or (a[1] == b[1] and a[2] < b[2])
	end)

	local function side(c)
		local L2 = c._fId and s.legs[c._fId]

		if not L2 then
			return 0
		end

		local pts, x, y = L2.line.pts, c:getPos()
		local hx, hy = heading(pts, c._fN)
		local m = math.sqrt(hx * hx + hy * hy)

		return m > 0 and ((x - pts[c._fN][1]) * -hy + (y - pts[c._fN][2]) * hx) / m or 0
	end

	local gen = tostring(s.placeGen or 0) .. ":" .. #order
	local fresh = false

	for _, c in ipairs(order) do
		fresh = fresh or c._placeGen ~= gen
	end

	local i = fresh and 1 or #order + 1

	while i <= #order do
		local j = i

		while places[j + 1] and places[j + 1][1] == places[i][1] and order[j + 1] do
			j = j + 1
		end

		local row = {}

		for k = i, j do
			row[#row + 1] = order[k]
		end

		table.sort(row, function(a, b)
			return side(a) < side(b)
		end)

		for k = i, j do
			local p = places[k] or { 0, 0 }

			local c = row[k - i + 1]
			local cS = c._fId and s.legs[c._fId] and sAt(s, c._fId, c._fN)

			if c._fPrefix and cS then
				local pts, left = c._fPrefix.line.pts, 0
				local px, py = c:getPos()

				for _, k in ipairs(c._fPrefix.ks) do
					left = left + dist(px, py, pts[k][1], pts[k][2])
					px, py = pts[k][1], pts[k][2]
				end

				cS = cS - left
			end

			c._squadPlace, c._placeGen = p, gen
			c._off = cS and (cS - s.S) or (p[1] - fl) -- start from where it is: no jump, no waiting for others
		end

		i = j + 1
	end

	local placed = { { lead:getPos() } }
	local prevS, prevLat

	s.targets = {}

	local now = game.levelTime
	local dt = math.max(0, math.min(0.1, now - (s.offAt or now)))

	s.offAt = now

	for q, c in ipairs(order) do
		local f, l = c._squadPlace[1], c._squadPlace[2]
		local want = f - fl
		local off = c._off or want

		off = off + math.max(-OFF_RATE * dt, math.min(OFF_RATE * dt, want - off))
		c._off = off

		local S = s.S + off

		c._guardAng = nil

		-- Turnaround ahead: walk in only as far as there is room for me in the line. Up a spur: the first half goes
		-- in with the leader, the rest stop short of the junction and guard it (facing back the way we came).
		if L.turnIn then
			local inCount = L.spurS and #order >= 2 and math.floor(#order / 2) or #order

			if q <= inCount then
				S = math.min(S, endS - q * LINE)
			else
				S = math.min(S, L.spurS - 8 - (q - inCount - 1) * LINE)
				c._guardAng = L.spurAng
			end
		end

		S = math.min(S, endS)

		-- No overtaking where two can't stand side by side.
		if prevS then
			local id1, n1 = locate(s, prevS)
			local ax, ay = trackPos(c, s, id1, n1, l)
			local bx, by = trackPos(c, s, id1, n1, prevLat)

			if dist(ax, ay, bx, by) < BODY + 2 then
				S = math.min(S, prevS)
			end
		end

		local id, n = locate(s, S)
		local px, py = trackPos(c, s, id, n, l)

		-- A place that overlaps one already taken slides back along the track.
		for _ = 1, 20 do
			local free = true

			for _, p in ipairs(placed) do
				if dist(px, py, p[1], p[2]) < BODY + 2 then
					free = false
					break
				end
			end

			if free then
				break
			end

			S = S - 4
			id, n = locate(s, S)
			px, py = trackPos(c, s, id, n, l)
		end

		s.targets[c] = { S = math.max(S, s.legs[s.first].s0), id = id, n = n, lat = l }
		placed[#placed + 1] = { px, py }
		prevS, prevLat = S, l
	end

	s.targetsAt, s.targetsLeg = game.levelTime, s.last
end

-- A clone: find my place on the track, walk the track to my target place (path re-issued when it moves).
local function follow(c, s, lead, members)
	if c:getActivePatrolRoute() then
		c:clearPatrolRoute() -- clones never patrol on their own
	end

	if not s.S or s.last == 0 then
		c._squadMode = "no track"

		return
	end

	if not s.targets or s.targetsLeg ~= s.last or game.levelTime - (s.targetsAt or -9) > FOLLOW_EVERY then
		computeTargets(s, lead, members)
	end

	local tgt = s.targets[c]

	if not tgt then
		return
	end

	local x, y = c:getPos()
	local id, n, d
	local pre, preLeft = c._fPrefix, 0

	if pre then
		local pts = pre.line.pts

		while #pre.ks > 0 and dist(x, y, pts[pre.ks[1]][1], pts[pre.ks[1]][2]) < 20 do
			table.remove(pre.ks, 1)
		end

		if #pre.ks == 0 or not (c._fId and s.legs[c._fId]) then
			c._fPrefix, pre = nil, nil
		else
			local px, py = x, y

			for _, k in ipairs(pre.ks) do
				preLeft = preLeft + dist(px, py, pts[k][1], pts[k][2])
				px, py = pts[k][1], pts[k][2]
			end
		end
	end

	if pre then
		id, n, d = c._fId, c._fN, 0 -- the join point; my position counts back from it
	elseif c._fId and s.legs[c._fId] then
		-- Forward only: a back-and-forth route's track runs over the same tiles twice; looking back even a few
		-- nodes slid the pointer onto the other pass, so the clone thought it was far behind and circled.
		id, n, d = nearestOnTrack(s, x, y, c._fId, c._fN, 60)
	else
		-- Finding myself on the track: newest leg first. The nearest node over the whole history can be an old leg
		-- that passes close by, and then I'd walk the whole history to catch up.
		for leg = s.last, s.first, -1 do
			local L = s.legs[leg]

			if L then
				id, n, d = nearestOnTrack(s, x, y, leg, 1, #L.line.pts)

				if d <= REJOIN then
					break
				end
			end
		end
	end

	if d > REJOIN then
		-- Off the track (back from a fight, shoved away): walk to my place the native way, then pick the track up.
		c._squadMode, c._fId = "rejoin", nil

		if not c:getPath() and game.levelTime - (c._fRejoinAt or -9) > 2 then
			c._fRejoinAt = game.levelTime

			local tx, ty = trackPos(c, s, tgt.id, tgt.n, tgt.lat)

			c:getStateObject(c.IDLE_STATE):initPathSearchTask(tx, ty)
		end

		return
	end

	c._fId, c._fN = id, n

	local myS, now = sAt(s, id, n) - preLeft, game.levelTime

	c._fS = myS

	if not c._fProgS or myS > c._fProgS + 8 or tgt.S - myS < 20 then
		c._fProgS, c._fProgAt = myS, now
	elseif now - c._fProgAt > 3 then
		for _ = 1, 2 do
			local ni, nn = nextNode(s, id, n)

			if ni then
				id, n = ni, nn
			end
		end

		c._fId, c._fN, c._fGoalId = id, n, nil

		c._fProgS, c._fProgAt = sAt(s, id, n), now
	end

	local lag = tgt.S - (sAt(s, id, n) - preLeft)

	c._fLag = lag

	-- Speed matching: the squad's speed plus a correction for the gap to my place. No stop at my place: I keep
	-- walking with the squad; only when the squad has stopped (or I'm well ahead) do I stand.
	local v = (s.v or 0) + FOLLOW_GAIN * lag

	if lag > HURRY then
		v = math.max(v, c.PATROL_SPEED)
	end

	v = math.min(v, c.PATROL_SPEED)

	if v < STOP_SPEED then
		c._squadMode = lag < -30 and "hold" or "in slot"

		if c._guardAng and lag > -30 then
			c._squadMode = "guard"
			c:setTargetViewAngle(c._guardAng)
		end

		return true -- stand: idle.update pauses the path, it is kept for when the squad moves on
	end

	-- Path to a bit past my place (extended, not rebuilt, while my place moves along it).
	local ahead = tgt.S + LOOKAHEAD
	local gid, gn = locate(s, ahead)

	if c._fGoalId ~= gid or (c._fGoalN or 0) < gn - 1 or not c:getPath() or c._fLat ~= tgt.lat or (pre and c._fPreN ~= #pre.ks) then
		local nodes, pts = {}, {}
		local i, k = nextNode(s, id, n)

		if pre then
			for _, pk in ipairs(pre.ks) do
				local lp = pre.line.pts
				local hx, hy = heading(lp, pk)

				nodes[#nodes + 1] = pre.line.nodes[pk]
				pts[#pts + 1] = { sideStep(c, lp[pk][1], lp[pk][2], hx, hy, tgt.lat) }
			end

			i, k = id, n -- then the join point itself
		end

		c._fPreN = pre and #pre.ks

		while i and #nodes < 200 do
			local px, py = trackPos(c, s, i, k, tgt.lat)

			-- Skip waypoints I'm already on: bunched clones all aiming at one spot shoved each other forever.
			if #nodes > 0 or dist(x, y, px, py) > 20 or (i == gid and k >= gn) then
				nodes[#nodes + 1] = s.legs[i].line.nodes[k]
				pts[#pts + 1] = { px, py }
			end

			if i == gid and k >= gn then
				break
			end

			i, k = nextNode(s, i, k)
		end

		if #nodes > 0 then
			c._squadPath, c._fPts, c._fGoalId, c._fGoalN, c._fLat = nodes, pts, gid, gn + 4, tgt.lat
			c:setPathDirection(1)
			c:setPath(nodes)
		end
	end

	c:setMoveSpeed(math.max(v, MIN_SPEED))
	c._squadMode = lag > HURRY and "hurry" or "follow"

	return false
end

-- The leader: walks its patrol; slows or stands while a clone that is really on its way lags far behind.
local function leadSteer(lead, s, members)
	local worst, culprit = 0, nil

	for _, c in ipairs(members) do
		if c ~= lead and following(c) and c._fLag and c._squadMode ~= "rejoin" and not stuck(c) and c._fLag > worst then
			worst, culprit = c._fLag, c
		end
	end

	lead._squadWaitFor = culprit and culprit._squadMode

	if worst > LAG_WAIT then
		lead._squadMode = "wait"

		return true
	elseif worst > LAG_SLOW then
		lead._squadMode = "slow"
		lead:setMoveSpeed(lead.WALK_SPEED - (lead.WALK_SPEED - MIN_SPEED) * math.min(1, (worst - LAG_SLOW) / (LAG_WAIT / 2)))
	else
		lead._squadMode = "lead"
		lead:useWalkSpeed()
	end

	return false
end

---------------------------------------------------------------- the leader walks its legs on the squad line

-- Walk the current leg on the squad line instead of pathfinding. Leader only. Returns true when it took over.
local function squadPath(st)
	local a = st.actor
	local route = a:getActivePatrolRoute()

	if not (a._squadRank == 1 and slotOf(a) and route and route == a.relaxedPatrolRoute) then
		return false
	end

	local m = a:getPatrolRouteIndex()
	local line = m and legLine(a, route, neighbour(route, m, -(st.patrolDirection or 1)), m)

	if not line then
		return false
	end

	local x, y = a:getPos()
	local first, best = 1, math.huge

	for k, p in ipairs(line.pts) do
		local d = dist(x, y, p[1], p[2])

		if d < best then
			first, best = k, d
		end
	end

	if best > REJOIN then
		return false -- far off the line (after a fight): path back natively first
	end

	a._squadLine, a._squadFirst = line, first

	-- Turnaround leg: the leader also stops at its place in the line, behind clones that are further in (after a
	-- mirror they lead). Insisting on the route point meant walking through them: both waited forever.
	local last = #line.nodes
	local s = a._squadID and stateOf(a._squadID)
	local members = s and squadOf(a)

	if s then
		pcall(syncLeader, a, s, members) -- the new leg goes onto the track now, before its path is cut
	end

	local L = s and s.legs[s.last]

	if L and L.line == line and L.turnIn and s.S then
		local q = 0

		for _, c in ipairs(members) do
			if c ~= a and following(c) and c._fId and s.legs[c._fId] and sAt(s, c._fId, c._fN) > s.S then
				q = q + 1
			end
		end

		local stop = line.arc[#line.arc] - q * LINE

		while last > first and line.arc[last] > stop do
			last = last - 1
		end
	end

	if first >= last then
		-- Already at the leg's end: no path (a 1-node path never finishes); the patrol counts it as arrived.
		a._squadPath = nil

		if a:getPath() then
			a:setPath(nil)
		end

		return true
	end

	local sub = {}

	for k = first, last do
		sub[#sub + 1] = line.nodes[k]
	end

	a._squadPath = sub
	a:setPathDirection(1)
	a:setPath(sub)

	return true
end

local function trySquadPath(st)
	local ok, res = pcall(squadPath, st)

	if not ok then
		warnOnce("squadPath", res)
	end

	return ok and res
end

-- Waypoints: the leader's on its squad line + its sideways slot; a clone's are precomputed with its path.
local baseAdjust = goon._squadBaseAdjust or goon.adjustPathCoords

goon._squadBaseAdjust = baseAdjust

function goon.adjustPathCoords(self, node)
	local path = self.path

	if path and path == self._squadPath and self.state and self.state.id == self.IDLE_STATE then
		local k = findNode(path, node, self.pathIdx or 1)

		if k and self._squadRank ~= 1 and self._fPts and self._fPts[k] then
			return self._fPts[k][1], self._fPts[k][2]
		end

		local line = self._squadLine
		local i = k and line and self._squadFirst + k - 1
		local p = i and line.pts[i]

		if p and self._squadRank == 1 then
			local _, lat = slotOf(self)

			if not lat or lat == 0 then
				return p[1], p[2]
			end

			local hx, hy = heading(line.pts, i)

			return sideStep(self, p[1], p[2], hx, hy, lat)
		end
	end

	return baseAdjust(self, node)
end

local baseStartPoint = idle._squadBaseStartPoint or idle.startPathForPatrolPoint
local baseStartCur = idle._squadBaseStartCur or idle.startPathForCurPatrolPoint

idle._squadBaseStartPoint, idle._squadBaseStartCur = baseStartPoint, baseStartCur

function idle.startPathForPatrolPoint(self, point)
	if trySquadPath(self) then
		return
	end

	return baseStartPoint(self, point)
end

-- Also used after a door, a fight or a removed path: pick the line up again where the leader stands.
function idle.startPathForCurPatrolPoint(self)
	local a = self.actor

	if not a:getPath() and trySquadPath(self) then
		return true
	end

	return baseStartCur(self)
end

-- Breaks at patrol points: the native look angle, side slots turned a little outwards.
local baseAdvance = idle._squadBaseAdvance or idle.advancePatrol

idle._squadBaseAdvance = baseAdvance

function idle.advancePatrol(self, ...)
	local r = baseAdvance(self, ...)
	local a = self.actor
	local _, lat = slotOf(a)

	if lat and lat ~= 0 and self.walkPathTime and self.walkPathTime > 0 and a.targetViewAng then
		a:setTargetViewAngle(a.targetViewAng + sign(lat) * 25)
	end

	return r
end

-- Back from a fight: a clone doesn't patrol (it walks back to its place on the squad's track instead).
local baseReturn = idle._squadBaseReturn or idle.returnToPatrol

idle._squadBaseReturn = baseReturn

function idle.returnToPatrol(self, ...)
	local a = self.actor

	if a._squadID and a._squadRank ~= 1 and slotOf(a) then
		return
	end

	return baseReturn(self, ...)
end

-- A clone that became the leader (the leader died) takes over the patrol where the squad is.
local function ensurePatrol(a, s)
	if not a:getActivePatrolRoute() and a.relaxedPatrolRoute then
		a:getStateObject(a.IDLE_STATE).patrolDirection = s.dir or 1
		a:setActivePatrolRoute(a.relaxedPatrolRoute, s.m or 1, true)
	end
end

---------------------------------------------------------------- stats: where squads lose time (debug mode, bench)

-- Per squad: goon-seconds by (leader/clone, what it was doing, standing or moving) + seconds two bodies overlap.
-- Written to squads_stats.txt in the save folder every 10 s while debug mode (Shift+F8) or game._squadStatsOn is on.
local statsWritten = -math.huge
local NL = string.char(10)

local function statsOn()
	return DEBUG_DRAW or game._squadStatsOn
end

local function statTick(a, st8, dt, s, members)
	local x, y = a:getPos()
	local moved = a._statX and dist(x, y, a._statX, a._statY) or 0

	a._statX, a._statY = x, y

	local cause = a._squadMode or "?"

	if a._squadRank == 1 then
		s.onBreak = st8.walkPathTime and st8.walkPathTime > 0 or false
	end

	if s.onBreak and (a._squadRank == 1 or cause == "in slot" or cause == "hold") then
		cause = "break" -- the squad stops together for the leader's break at a patrol point
	elseif cause == "wait" or cause == "slow" then
		cause = cause .. " for " .. tostring(a._squadWaitFor)
	end

	local st = s.stats or { time = 0, bump = 0 }
	local key = (a._squadRank == 1 and "leader " or "clone ") .. cause .. (moved < dt * 8 and " [stand]" or " [move]")

	s.stats = st
	st[key] = (st[key] or 0) + dt

	if a._squadRank == 1 then
		st.time = st.time + dt

		for i = 1, #members do
			for j = i + 1, #members do
				local p, q = members[i], members[j]

				if usable(p) and usable(q) then
					local px, py = p:getPos()
					local qx, qy = q:getPos()

					if dist(px, py, qx, qy) < BODY - 2 then
						st.bump = st.bump + dt
					end
				end
			end
		end
	end
end

local function writeStats()
	local fs = G and G.love and G.love.filesystem
	local w = game.worldObject
	local byWorld = w and STATE[w]

	if not (fs and fs.write and byWorld) then
		return
	end

	local body, total, all, standing, breaks = {}, {}, 0, 0, 0

	for id, s in pairs(byWorld) do
		local st = s.stats

		if st and st.time > 0 then
			local keys = {}

			for k, v in pairs(st) do
				if k ~= "time" and k ~= "bump" then
					keys[#keys + 1] = k
					total[k] = (total[k] or 0) + v
					all = all + v

					if k:find("%[stand%]") then
						if k:find("break") then
							breaks = breaks + v
						else
							standing = standing + v
						end
					end
				end
			end

			table.sort(keys, function(p, q)
				return st[p] > st[q]
			end)

			body[#body + 1] = ("%s: %.0f s, bodies overlapping %.1f s"):format(id, st.time, st.bump)
			total.bump = (total.bump or 0) + st.bump

			for _, k in ipairs(keys) do
				body[#body + 1] = ("  %7.1f s  %s"):format(st[k], k)
			end
		end
	end

	local keys = {}

	for k in pairs(total) do
		if k ~= "bump" then
			keys[#keys + 1] = k
		end
	end

	table.sort(keys, function(p, q)
		return total[p] > total[q]
	end)

	local head = {
		("patrol_squads %s, map %s, level time %.0f s"):format(VERSION, tostring(w.getMapID and w:getMapID()), game.levelTime),
		("standing still (not on a break): %.1f%% of %.0f goon-seconds; breaks %.1f%%; bodies overlapping %.1f s"):format(
			100 * standing / math.max(1, all), all, 100 * breaks / math.max(1, all), total.bump or 0),
		"all squads:",
	}

	for _, k in ipairs(keys) do
		head[#head + 1] = ("  %7.1f s  %s"):format(total[k], k)
	end

	fs.write("squads_stats.txt", table.concat(head, NL) .. NL .. NL .. "per squad:" .. NL .. table.concat(body, NL) .. NL)
end

local baseIdleUpdate = idle._squadBaseUpdate or idle.update

idle._squadBaseUpdate = baseIdleUpdate

function idle.update(self, dt)
	local a = self.actor

	if self.id == a.IDLE_STATE and a._squadID and slotOf(a) and usable(a) then
		local x, y = a:getPos()

		if not a._squadLastX or dist(x, y, a._squadLastX, a._squadLastY) > 3 then
			a._squadLastX, a._squadLastY, a._squadMovedAt = x, y, game.levelTime
		end

		local members, s = squadOf(a), stateOf(a._squadID)
		local ok, stand = true, false

		if a._squadRank == 1 then
			ensurePatrol(a, s)
			ok, stand = pcall(function()
				return syncLeader(a, s, members) and leadSteer(a, s, members)
			end)
		else
			local lead = leaderOf(members)

			if lead and following(lead) then
				ok, stand = pcall(follow, a, s, lead, members)
			else
				a._squadMode = "no leader"
			end
		end

		if not ok then
			warnOnce("squad update", stand)
			stand = false
		end

		if stand and a._squadRank == 1 then
			a._squadWaited = (a._squadWaited or 0) + dt

			if a._squadWaited > MAX_WAIT + WALK_ON then
				a._squadWaited = 0
			end
		else
			a._squadWaited = 0
		end

		stand = stand and (a._squadRank ~= 1 or a._squadWaited < MAX_WAIT)
		a._squadWantsToWalk = not stand and a:getPath() ~= nil

		-- Snagged (a prop or corner the line passes too close to): skip a waypoint; three times: let the native
		-- pathfinder take this stretch (it steers round obstacles the line doesn't know about).
		if a._squadWantsToWalk and game.levelTime - (a._squadMovedAt or game.levelTime) > SNAG_AFTER then
			a._squadMovedAt, a._squadSnags = game.levelTime, (a._squadSnags or 0) + 1

			if a._squadSnags < 3 and a.path and a.pathIdx and a.pathIdx < #a.path then
				a.pathIdx = a.pathIdx + 1
				a:setupCellCoordinates()
				a._squadMode = "unsnag"
			else
				a._squadSnags = 0
				a._squadPath = nil
				a:setPath(nil)
				a._squadMode = "native path"

				if a._squadRank == 1 then
					baseStartCur(self)
				else
					local s = stateOf(a._squadID)
					local tgt = s.targets and s.targets[a]

					if tgt and s.legs[tgt.id] then
						self:initPathSearchTask(trackPos(a, s, tgt.id, tgt.n, tgt.lat))
					end
				end
			end
		elseif game.levelTime - (a._squadMovedAt or game.levelTime) < 0.5 then
			a._squadSnags = 0
		end

		if stand then
			a:setPathUseDelay(0.1) -- pauses walking and starting the next leg; counts down natively
		elseif a._squadWaited >= MAX_WAIT then
			a._squadMode = "walk on"
		end

		if statsOn() then
			statTick(a, self, dt, s, members)

			if a._squadRank == 1 and game.levelTime - statsWritten > 10 then
				statsWritten = game.levelTime
				pcall(writeStats)
			end
		end
	end

	return baseIdleUpdate(self, dt)
end

-- Native idle chats stop both goons for the whole conversation; a squad on patrol keeps walking.
local baseStartConvo = idle._squadBaseStartConvo or idle.attemptStartConversation
local baseCanTalkTo = idle._squadBaseCanTalkTo or idle.canTalkTo

idle._squadBaseStartConvo, idle._squadBaseCanTalkTo = baseStartConvo, baseCanTalkTo

function idle.attemptStartConversation(self, ...)
	if slotOf(self.actor) then
		return false
	end

	return baseStartConvo(self, ...)
end

function idle.canTalkTo(self, ...)
	if slotOf(self.actor) then
		return false
	end

	return baseCanTalkTo(self, ...)
end

---------------------------------------------------------------- combat

-- One member in combat: the rest of the squad is warned the native way (startle, then combat with its info).
local baseCombatEnter = combat._squadBaseEnter or combat.onEntered

combat._squadBaseEnter = baseCombatEnter

function combat.onEntered(self, ...)
	local r = baseCombatEnter(self, ...)
	local a = self.actor

	if a._squadID then
		for _, m in ipairs(squadOf(a)) do
			if m ~= a and usable(m) and m.state and not m.state.COMBAT then
				local ok, err = pcall(m.onCombatWarned, m, a)

				if not ok then
					warnOnce("onCombatWarned", err)
				end
			end
		end
	end

	return r
end

-- Cover near the squad: points further than COHESION from the squad centre don't count for its members.
if coverPoint then
	for _, fn in ipairs({ "providesCombatCover", "providesCover" }) do
		local key = "_squadBase_" .. fn
		local base = coverPoint[key] or coverPoint[fn]

		coverPoint[key] = base

		if base then
			coverPoint[fn] = function(self, target, g, ...)
				if g and g._squadID and usable(g) then
					local s = squadOf(g)

					if s.cx then
						local x, y = self:getPos()

						if dist(x, y, s.cx, s.cy) > COHESION then
							return false
						end
					end
				end

				return base(self, target, g, ...)
			end
		end
	end
end

-- After a fight the native AI stays in alert forever; a squad member goes back to the route after ALERT_RETURN s
-- without seeing the player (returnToPatrol above then puts it back into the squad).
local baseGoonUpdate = goon._squadBaseGoonUpdate or goon.update

goon._squadBaseGoonUpdate = baseGoonUpdate

function goon.update(self, dt, ...)
	local r = baseGoonUpdate(self, dt, ...)
	local st = self.state

	if self._squadID and st and st.ALERT and not st.COMBAT and usable(self) then
		if self:getEnemyInSight() then
			self._squadAlertT = 0
		else
			self._squadAlertT = (self._squadAlertT or 0) + dt

			if self._squadAlertT > ALERT_RETURN then
				self._squadAlertT = 0

				local ok, err = pcall(function()
					if st.setAlways then
						st:setAlways(false)
					end

					st:goToIdle()
				end)

				if not ok then
					warnOnce("alert return", err)
				end
			end
		end
	elseif self._squadID then
		self._squadAlertT = 0
	end

	return r
end

---------------------------------------------------------------- route ownership and saves

-- A clone shares the leader's route without owning it; the native clear would unregister the leader's route.
local baseClearRoute = goon._squadBaseClearRoute or goon.clearRelaxedPatrolRoute

goon._squadBaseClearRoute = baseClearRoute

function goon.clearRelaxedPatrolRoute(self)
	if self._squadClone then
		self.relaxedPatrolRoute = nil

		return
	end

	return baseClearRoute(self)
end

local baseSave = goon._squadBaseSave or goon.save
local baseLoad = goon._squadBaseLoad or goon.load

goon._squadBaseSave, goon._squadBaseLoad = baseSave, baseLoad

function goon.save(self)
	local d = baseSave(self)

	d.squadID, d.squadRank, d.squadSize = self._squadID, self._squadRank, self._squadSize
	d.squadClone, d.squadFlip = self._squadClone, self._squadFlip

	if self._squadClone then
		d.squadRoute, d.relaxedPatrolRoute = d.relaxedPatrolRoute, nil
	end

	return d
end

function goon.load(self, d, ...)
	baseLoad(self, d, ...)

	self._squadID, self._squadRank, self._squadSize = d.squadID, d.squadRank, d.squadSize
	self._squadClone, self._squadFlip = d.squadClone, d.squadFlip

	local route = d.squadRoute and game.idlePatrolController:getRouteByID(d.squadRoute)

	if route then
		self.relaxedPatrolRoute = route
	end
end

---------------------------------------------------------------- spawning

-- Same as the zombies mod: actor ids come from a per-class counter that map NPCs also used.
local function claimID(npc)
	npc:assignID()

	local id = npc:getID()

	for _, other in ipairs(game.worldObject:getNPCs()) do
		if other ~= npc and other:getID() == id then
			local n = 1

			while game.getObjectByID(id .. "b" .. n) do
				n = n + 1
			end

			npc:setID(id .. "b" .. n)

			return
		end
	end
end

-- Spawn spots for the whole squad (index = rank): in single file along the squad's own route line, front rank
-- furthest along (never a straight line through walls), each at its slot's side where there is open floor across,
-- none overlapping. The formation then only has to spread out, nobody has to pass anybody.
local function spawnSpots(leader, slots)
	local route = leader:getRelaxedPatrolRoute()
	local x, y = leader:getPos()
	local pts, from = {}, leader:getPatrolRouteIndex() or 1
	local spots = {}

	for _ = 1, 3 do
		local to = neighbour(route, from, 1)
		local line = legLine(leader, route, from, to)

		if not line then
			break
		end

		for _, p in ipairs(line.pts) do
			pts[#pts + 1] = p
		end

		from = to
	end

	local k0, best = nil, math.huge

	for k, p in ipairs(pts) do
		local d = dist(x, y, p[1], p[2])

		if d < best then
			k0, best = k, d
		end
	end

	for rank = 1, #slots do
		spots[rank] = { x, y } -- no line (route without stored paths): on the leader, physics pushes them apart
	end

	if not k0 then
		return spots
	end

	-- arc along the line from the leader's spot to each line point
	local along = { [k0] = 0 }

	for k = k0 + 1, #pts do
		along[k] = along[k - 1] + dist(pts[k - 1][1], pts[k - 1][2], pts[k][1], pts[k][2])
	end

	local taken = {}

	for rank = 1, #slots do
		local want = (#slots - rank) * LINE

		for k = k0, #pts do
			if along[k] >= want then
				local hx, hy = heading(pts, k)
				local sx, sy = sideStep(leader, pts[k][1], pts[k][2], hx, hy, slots[rank][2])
				local free = clearBody(leader, sx, sy)

				for _, t in ipairs(taken) do
					free = free and dist(sx, sy, t[1], t[2]) >= BODY + 2
				end

				if free then
					spots[rank] = { sx, sy }
					break
				end
			end
		end

		taken[#taken + 1] = spots[rank]
	end

	return spots
end

local function makeClone(leader, rank, lvl, weaponID, skin, spot)
	local c = actor.new(leader.class)
	local route = leader:getRelaxedPatrolRoute()

	c:setStartPos(spot[1], spot[2])
	c:setViewAngle(leader.viewAngle or 0)
	c:setSkinColor(skin)
	c.presentAtDay, c.presentAtNight = leader.presentAtDay, leader.presentAtNight

	if weaponID and weapons.registeredByID[weaponID] then
		c:setStartingWeapon(weaponID)

		local w = weapons:instantiate(weaponID)

		c:setWeapon(w)

		if w.postLoad then
			w:postLoad()
		end
	end

	c:setExperienceLevel(lvl)
	c.mapNameKey = ""
	c.mapName = leader:_getName() .. SUFFIX
	c:updateMapName()
	c._squadID, c._squadRank, c._squadSize, c._squadClone = leader._squadID, rank, leader._squadSize, true
	claimID(c)
	c:makeActive()
	c:onPlacedIntoMap()
	c:setPathUseDelay(0) -- map goons get canUsePath from their load(); without it a clone never starts walking
	c.relaxedPatrolRoute = route -- never active: clones follow the leader's track

	return c
end

-- Walking length of one patrol (px): legs along the route's tile paths, straight lines where a leg has none.
local function routeLength(npc, route)
	local pts = route:getIndexes()
	local n, total = #pts, 0
	local last = route:getCircular() and n or n - 1

	for i = 1, last do
		local j = i % n + 1
		local line = legLine(npc, route, i, j)

		if line then
			total = total + line.arc[#line.arc]
		else
			local ax, ay = pts[i]:getPos()
			local bx, by = pts[j]:getPos()

			total = total + dist(ax, ay, bx, by)
		end
	end

	return total
end

local function isLeader(npc)
	return usable(npc) and npc.IDLE_STATE == idle.id and npc.getRelaxedPatrolRoute and npc:getRelaxedPatrolRoute()
		and not npc._squadID
		and not npc.missionFailureOnDeath and actor.registeredByID[npc.class] ~= nil and npc.getExperienceLevel
end

-- One squad: the leader moves to the front of its spot line, clones fill the other ranks. Seeded per level + leader.
local function spawnSquad(leader, size, mapKey, carried, skins)
	local rnd = seeded(mapKey .. "|" .. leader:getID())
	local top = math.max(1, math.min(3, leader:getExperienceLevel() or 1))
	local own = leader.weapon and leader.weapon:getID()
	local spots = spawnSpots(leader, FORMATIONS[size])

	leader._squadID, leader._squadRank, leader._squadSize = leader:getID(), 1, size
	leader:setPos(spots[1][1], spots[1][2]) -- the leader moves to the front of its squad, on its own route

	for rank = 2, size do
		local lvl = rnd(1, top)
		local pool = {}

		for _, e in ipairs(carried) do
			if e.lvl <= lvl then
				pool[#pool + 1] = e.id
			end
		end

		makeClone(leader, rank, lvl, #pool > 0 and pool[rnd(#pool)] or own, rnd(skins), spots[rank])
	end
end

-- Loadouts: a clone's level is 1..the leader's level, its gun is one carried on this level by a goon of that level
-- or lower (so nothing out of place), all seeded by level + leader so the same level gives the same squads.
local function spawnSquads(w)
	local maxSize = math.max(2, math.min(5, SQUAD_SIZE))
	local mapKey = tostring(w.getMapID and w:getMapID() or "") .. "|" .. tostring(w.getMapName and w:getMapName() or "")
	local carried, leaders = {}, {}
	local skins = math.max(1, #(goon.skinColors or {}))

	for _, npc in ipairs(w:getNPCs()) do
		if npc.weapon and npc.getExperienceLevel and not npc._squadClone then
			carried[#carried + 1] = { lvl = npc:getExperienceLevel(), id = npc.weapon:getID() }
		end
	end

	for _, npc in ipairs(w:getNPCs()) do
		if isLeader(npc) and seeded(mapKey .. "|chance|" .. npc:getID())() < CHANCE then
			leaders[#leaders + 1] = npc
		end
	end

	local clones, squads = 0, 0

	for _, leader in ipairs(leaders) do
		-- Short patrols get small squads (or none): five goons on a 300 px loop only get in each other's way.
		local size = IGNORE_LENGTH and maxSize
			or math.min(maxSize, math.floor(routeLength(leader, leader:getRelaxedPatrolRoute()) / PX_PER_GOON))

		if size >= 2 then
			squads, clones = squads + 1, clones + size - 1
			spawnSquad(leader, size, mapKey, carried, skins)
		end
	end

	print("patrol_squads " .. VERSION .. ": " .. clones .. " clones in " .. squads .. " squads (" .. #leaders .. " routes)")
end

-- onMapStarted runs on a fresh map load only (not on loading a save, where the clones come back from the save).
-- Spawn before the native loop so the clones get its per-NPC onMapStarted (health) too.
local baseStarted = world._squadBaseStarted or world.onMapStarted

world._squadBaseStarted = baseStarted

function world.onMapStarted(self, ...)
	if enabled() and isHost() then
		local ok, err = pcall(spawnSquads, self)

		if not ok then
			print("patrol_squads: " .. tostring(err))
		end
	end

	return baseStarted(self, ...)
end

---------------------------------------------------------------- debug overlay

local COLORS = { { 230, 25, 75 }, { 60, 180, 75 }, { 67, 99, 216 }, { 245, 130, 49 }, { 145, 30, 180 }, { 70, 240, 240 } }

local function drawSquads()
	local g = love.graphics

	if cache.world ~= game.worldObject or cache.t ~= game.levelTime then
		rebuild()
	end

	local n = 0

	for _, s in pairs(cache.squads or {}) do
		n = n + 1

		local c = COLORS[(n - 1) % #COLORS + 1]

		for _, m in ipairs(s) do
			if usable(m) then
				local x, y = m:getPos()
				local line = m._squadLine

				if m._squadRank == 1 and line then
					local flat = {}

					for _, p in ipairs(line.pts) do
						flat[#flat + 1], flat[#flat + 2] = p[1], p[2]
					end

					if #flat >= 4 then
						g.setColor(c[1], c[2], c[3], 160)
						g.line(flat)
					end
				end

				g.setColor(c[1], c[2], c[3], 220)
				g.circle("line", x, y, BODY / 2)

				local mode = (m.state and m.state.id ~= m.IDLE_STATE) and m.state.id or (m._squadMode or "?")

				g.setColor(255, 255, 255, 230)
				g.print(("r%d %s"):format(m._squadRank or 0, mode), x - 20, y - 26)
			end
		end
	end
end

-- Debug mode: nobody sees the player (vision only; noise still carries). Every NPC state's vision check goes through
-- base_state (goon_idle has its own), so these two cover them all.
for _, id in ipairs({ "base_state", "goon_idle" }) do
	local st = npcStates.registeredByID[id]
	local base = st and (st._squadBaseVision or st.checkVisionEnemies)

	if base then
		st._squadBaseVision = base
		st.checkVisionEnemies = function(self, ...)
			if DEBUG_DRAW then
				return
			end

			return base(self, ...)
		end
	end
end

-- One draw object for the life of the game (the priority renderer isn't cleared between maps); replaced on reload.
if game._squadDebugDraw then
	pcall(priorityRenderer.remove, priorityRenderer, game._squadDebugDraw)
end

local keyWas = false

game._squadDebugDraw = {
	draw = function()
		local kb = love.keyboard
		local down = kb.isDown("f8") and (kb.isDown("lshift") or kb.isDown("rshift"))

		if down and not keyWas then
			DEBUG_DRAW = not DEBUG_DRAW
		end

		keyWas = down

		if DEBUG_DRAW and game.worldObject then
			local ok, err = pcall(drawSquads)

			if not ok then
				warnOnce("debug draw", err)
			end
		end
	end,
}

priorityRenderer:add(game._squadDebugDraw, game.MAIN_FRAMEBUFFER_PRIORITY + 0.1)

if not game.DIFFICULTY_MUTATORS_BY_ID[MUTATOR_ID] then
	game.registerDifficultyMutators({
		id = MUTATOR_ID,
		display = "Patrol squads",
		description = "Patrols walk in groups: every patrol route gets extra goons walking it in formation with the patroller."
	})
	game.DIFFICULTY_MUTATORS_BY_ID[MUTATOR_ID]:buildExclusionsList()
end

-- Buddy teams (tactics.lua): its own file, so the headless bench (which loads main.lua alone) is unaffected.
local okTactics, errTactics = pcall(require, "tactics")

if not okTactics then
	warnOnce("tactics", errTactics)
end

-- Fluid patrol (patrol.lua, sim-tuned): loaded for patrol_game_test.py only; no squad uses it until one is made with
-- P.newSquad. Combat-state hook as in the sim (bench/gsim/core.lua), blob mode walks through tactics' pushUpdate.
local okPatrol, P = pcall(require, "patrol")

if okPatrol and okTactics then
	P.T = errTactics
	P.MODE = "blob"
	P.install(combat)
	game._squadPatrol = P
elseif not okPatrol then
	warnOnce("patrol", P)
end
