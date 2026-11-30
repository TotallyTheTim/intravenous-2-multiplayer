-- Fluid patrol squads (Tim 2026-11-28, after the house clear's blob): a squad walks a patrol route as one soft group.
-- The leader walks the route's points (each point's wait and look angle). Every other man follows a spot on the
-- leader's trail (the ground the leader actually walked): in pairs behind him where the way is wide, in single file
-- where it isn't, easing between the two instead of snapping. On top of that the fluid rules from the clear: a man
-- keeps a soft distance from his squadmates (only the one moving gives way: nobody shoves a man who stands), keeps
-- right when he meets other goons, and the leader eases off / stands when someone lags. At a turnaround the man nearest
-- the next point takes the lead and the trail is laid through where everyone stands, so nobody walks through anybody.
-- MODE "rigid" is the comparison: hard slots, hard speed rules, no spacing or keep-right (roughly today's squads).
--
-- The host calls P.update(state, dt) for a goon with ._pt set (sim: from the combat state; game: from idle).
local P = {}

P.MODE = "fluid" -- "fluid" | "blob" (the clear's blob walks the men: tactics.lua pushUpdate) | "rigid"
P.K = {
	walk = 35, catch = 43, -- px/s: patrol pace, catching up
	lat = 15, abreast = 30, row = 40, gap = 40, -- formation: sideways off the trail, pair partner, rows, file spacing
	need = 18, -- px of floor each side of a man's centre to walk abreast there
	wideOld = false, -- also wide where the old check (+-33 px from the trail line) says so
	wideSlack = 0, -- px of floor across the way past two abreast before the squad pairs up (measured wall to wall)
	sep = 34, sepW = 2.0, -- soft spacing between squadmates (bodies are 24)
	file = 36, -- px: a squadmate this close ahead of him: he walks no faster than that man (streams, no shoving)
	other = 36, right = 0.6, -- spacing from other goons; keep-right weight when meeting one
	gain = 1.5, -- px/s of extra pace per px behind his spot
	lagSlow = 40, lagStop = 140, -- px a clone is off his spot: the leader eases off / stands
	-- blob springs (Tim): shoulder to shoulder 1.5 x front-back; rest lengths before a link pulls
	springFB = 1.0, springSideX = 1.5, restSide = 36, restFB = 42, -- (32 / 38: same tightness, 54 s touching vs 39)
	blobSmooth = 0.3, -- s the blob eases a man's walk direction and pace over (the clear: 0.12)
	aimEase = 0.4, -- s: the walking direction the aim follows is eased over this
	aimTurn = 120, -- deg/s a patrol man's aim turns at most (blob mode: no snapping round)
	paceEase = 4, -- 1/s: a man's pace follows its target this fast (no jumps frame to frame)
	wallGap = 16, -- px from a man's place to the nearest wall (across the way)
	blobDirect = 60, -- px: blob mode, a man this close to his place (clear floor between) walks straight to it with the
	-- fluid steering instead of the blob (formation accuracy); 0: off
	blobNoNear = false, -- blob: never settle for "as close as it gets" (the clear's goal.near) short of his place
	blobBand = 0, blobPartner = 0, -- the blob's pacing rules (the clear: 1.5 / 2)
	blobSep = 42, blobKeep = 48, -- the blob's spacing for patrol squads (the clear: 40 / 48)
	frontKeep = 0, -- px: the leader eases off when his nearest squadmate is further (0: off)
	blobLagSlow = 40, blobLagStop = 140, -- (70 / 180 tried: 41 -> 56 bumps, hardly faster)
	arrive = 10, -- px: at a route point
	direct = 96, -- px: a spot this close with nothing in between is walked to straight (no path)
	pathEvery = 0.6, pathMove = 24, -- re-path to a moved spot
	ease = 24, -- px/s the formation offsets change (no snapping)
	stand = 6, -- px from his spot while the leader stands: stand too
	turnMode = "inplace", -- (Tim picked inplace) turnarounds / the start: rerank (nearest to the next point leads, snap to places) | inplace |
	-- mirror | spring (see reform)
	easeMode = "linear", -- how places change: linear (`ease` px/s) | exp (closes a share of the gap: easeTau s)
	easeTau = 1.2,
	formSprings = true, -- false: no springs for formQuiet s after a turn (they pull while men are still finding places)
	formQuiet = 3,
	turnEase = 10, -- px/s the men ease into formation after a turn (spring mode)
	rampAll = true, -- (Tim picked option 2) -- the leader's ramp up after every stop in any mode
	ramp = 1.5, -- s the leader takes to get up to pace after a stop (spring mode)
	turnHalt = 0.8, turnHaltMax = 2, -- a turnaround point: wait till the squad has stopped (at least / at most past the wait)
	latEase = 12, -- (Tim: option 3) px/s a man moves sideways into his place (depth: `ease`)
	assignTurn = true, -- reform: followers' ranks by least walking to the new places (else depth + pair swap)
	sideLook = 60, -- deg: a follower walking further off the squad's way than this aims down the way
	backStep = 15, -- px/s a man ahead of his spot steps back into it while the squad stands
	backWithLead = true, -- a place drops back no faster than the leader walks (never backwards on the ground)
	noBack = false, -- a follower never walks back against the squad to his spot (sideways only)
	settle = 1.0, -- s the new leader holds after a turnaround while the men settle into their new places
}

local function now()
	return game.levelTime or 0
end

local function unit(x, y)
	local d = math.sqrt(x * x + y * y)

	if d < 1e-6 then
		return 0, 0, 0
	end

	return x / d, y / d, d
end

---------------------------------------------------------------- the ground (pathfinding grid + closed door leaves)

local OBSTRUCTED = { [2] = true, [4] = true, [5] = true, [6] = true, [7] = true }

local function walkable(g, x, y)
	local i = g.grid:worldToIndex(x, y)
	local v = i and game.worldObject:getPFGridValue(i)

	return v ~= nil and not OBSTRUCTED[v]
end

local function segHit(x1, y1, x2, y2, x3, y3, x4, y4)
	local d = (x2 - x1) * (y4 - y3) - (y2 - y1) * (x4 - x3)

	if d == 0 then
		return false
	end

	local t = ((x3 - x1) * (y4 - y3) - (y3 - y1) * (x4 - x3)) / d
	local u = ((x3 - x1) * (y2 - y1) - (y3 - y1) * (x2 - x1)) / d

	return t >= 0 and t <= 1 and u >= 0 and u <= 1
end

-- nothing in the way of a straight walk from a to b: floor all along (8 px steps) and no door leaf across it
local function clearLine(g, ax, ay, bx, by)
	local ux, uy, d = unit(bx - ax, by - ay)

	for s = 8, d, 8 do
		if not walkable(g, ax + ux * s, ay + uy * s) then
			return false
		end
	end

	for _, o in ipairs(game.worldObject:getObjects()) do
		if o.DOOR and o.jointX and o.body and math.abs(o.jointX - ax) < 200 and math.abs(o.jointY - ay) < 200 then
			local a = o.body:getAngle()
			local ex, ey = o.jointX + math.cos(a) * (o.width or 48), o.jointY + math.sin(a) * (o.width or 48)

			if segHit(ax, ay, bx, by, o.jointX, o.jointY, ex, ey) then
				return false
			end
		end
	end

	return true
end

-- room for two abreast at (x, y) across heading (hx, hy), measured wall to wall; and the sideways shift that centres
-- the pair there. (Game 2026-11-30: measured from the trail line, a leader walking near one wall - the turnaround
-- picked the man on that side - put the whole leg in single file in a street wide enough for pairs.)
local function wideAt(g, x, y, hx, hy)
	local nx, ny = -hy, hx
	local r = P.K.lat + P.K.need

	-- (the narrowest of three cuts 24 px apart along the way: one cut runs out through a doorway in the side wall -
	-- the 64 px hallway past room 6 counted as wide and the pairs bumped the whole way)
	local function free(sd, o)
		local d = 0

		while d < r + 32 and walkable(g, x + hx * o + nx * sd * (d + 4), y + hy * o + ny * sd * (d + 4)) do
			d = d + 4
		end

		return d
	end

	local dp, dm = math.min(free(1, -24), free(1, 0), free(1, 24)), math.min(free(-1, -24), free(-1, 0), free(-1, 24))

	if dp + dm < 2 * r + P.K.wideSlack then
		-- (only adds pairs where every cut is wide: the old check alone, from the trail line, otherwise - in the 64 px
		-- hallway the narrow verdict put the dead end's turnarounds in single file: 13 -> 32 bumps)
		return P.K.wideOld and walkable(g, x + nx * r, y + ny * r) and walkable(g, x - nx * r, y - ny * r) or false, 0
	end

	return true, math.max(0, r - dm) - math.max(0, r - dp)
end

---------------------------------------------------------------- the trail (where the leader walked)

local function trailPush(tr, x, y)
	local l = tr[#tr]

	if l then
		local d = math.sqrt((x - l.x) ^ 2 + (y - l.y) ^ 2)

		if d < 6 then
			return
		end

		tr[#tr + 1] = { x = x, y = y, s = l.s + d }
	else
		tr[1] = { x = x, y = y, s = 0 }
	end

	while #tr > 2 and tr[#tr].s - tr[2].s > 600 do
		table.remove(tr, 1)
	end
end

-- the point s px along the trail, and the heading there. Before its start: straight on back from it (on floor, g
-- given), so a short trail - a turnaround rebuilt through men standing close - doesn't put three men on one spot
local function trailAt(tr, s, g)
	if s <= tr[1].s or #tr == 1 then
		local b = tr[2] or tr[1]
		local hx, hy = unit(b.x - tr[1].x, b.y - tr[1].y)
		local x, y = tr[1].x, tr[1].y

		if g and (hx ~= 0 or hy ~= 0) then
			local over = tr[1].s - s

			for d = 8, over, 8 do
				local nx, ny = tr[1].x - hx * d, tr[1].y - hy * d

				if not walkable(g, nx, ny) then
					break
				end

				x, y = nx, ny
			end
		end

		return x, y, hx, hy
	end

	for k = 2, #tr do
		local a, b = tr[k - 1], tr[k]

		if s <= b.s or k == #tr then
			-- (past the last point - the leader walked on but not 6 px yet: on along the last stretch, so places slide
			-- forward smoothly instead of jumping 6 px at a time)
			local f = (s - a.s) / math.max(1e-6, b.s - a.s)

			f = k == #tr and math.min(f, 1 + 12 / math.max(1e-6, b.s - a.s)) or math.min(1, f)
			local hx, hy = unit(b.x - a.x, b.y - a.y)

			return a.x + (b.x - a.x) * f, a.y + (b.y - a.y) * f, hx, hy
		end
	end
end

---------------------------------------------------------------- squads

P.squads = {}

-- members: goons, leader first; route: { points = { { x, y, wait, look } }, circular }
function P.newSquad(members, route, k)
	local sq = { members = members, route = route, k = k or 1, dir = 1, phase = "walk", log = {}, id = #P.squads + 1 }

	sq.trail = {}

	for r = #members, 1, -1 do
		trailPush(sq.trail, members[r]:getCenter())
	end

	for r, g in ipairs(members) do
		g._pt = { sq = sq, rank = r, back = 0, lat = 0 }
	end

	sq.needReform = true -- (turn modes other than rerank: the start too keeps everyone where he stands)

	P.squads[#P.squads + 1] = sq

	return sq
end

local function say(sq, text)
	sq.log[#sq.log + 1] = string.format("%.1f %s", now(), text)
end

local function leader(sq)
	for _, g in ipairs(sq.members) do
		if not g.dead and g._pt.rank == 1 then
			return g
		end
	end
end

-- ranks again from the men alive (a dead leader: the next man leads)
local function rerank(sq, order)
	local r = 0

	for _, g in ipairs(order or sq.members) do
		if not g.dead then
			r = r + 1
			g._pt.rank = r
		end
	end

	sq.n = r
end

-- (forward back, sideways) of rank r in a squad of n, both formations; leader (0, 0)
local function slot(r, n, wide)
	local K = P.K

	if r == 1 then
		return 0, 0
	end

	if not wide then
		return K.gap * (r - 1), 0
	end

	if n == 2 then
		return 0, K.abreast -- (two: side by side)
	end

	local row = math.floor(r / 2) -- 2, 3 -> row 1; 4, 5 -> row 2
	local side = (r % 2 == 0) and -1 or 1

	return K.row * row, K.lat * side
end

local function askPath(st, g, x, y)
	local p = g._pt

	p.ask = { x = x, y = y, t = now() }
	st:initPathSearchTask(x, y)
end

---------------------------------------------------------------- blob mode: the clear's movement walks the men

-- Each squad is a push of its own (tactics.lua's fields; no clear runs on it): pushUpdate walks every man to the
-- goal patrol.lua sets (his spot on the trail / the route point) with the fluid blob (merging with squadmates going
-- the same way, cohesion, shared heading, spring links, streaming in narrow places), its watchdogs and re-paths.
local function blobGoal(g, tx, ty, speed)
	local sq = g._pt.sq

	-- (the host sets P.T to the tactics it loaded: loading tactics a second time re-hooks combat.update and
	-- throws away the clear's and this module's hooks)
	assert(P.T, "patrol.lua blob mode: P.T (tactics) not set by the host")

	if not sq.push then
		local K = P.K

		sq.push = { all = sq.members, B = P.T.buildings(game.worldObject), log = {}, phase = "patrol", k = 0, roomIdx = {},
			cleared = {}, jobs = {}, teams = {}, done = {}, peeks = {},
			-- (band / partner off by default: patrol.lua sets every man's pace itself; with them the blob held the
			-- followers to the leader's speed - 73-80% of theirs - and they never closed the gap behind him)
			blobK = setmetatable({ sep = K.blobSep, keep = K.blobKeep, otherSep = K.blobSep, pairSep = math.min(K.blobSep, 30),
				band = K.blobBand, partner = K.blobPartner, arriveEase = false, smooth = K.blobSmooth },
				{ __index = P.T.BLOB }),
			ownAim = true,
			springs = K.springFB > 0 and { fb = K.springFB, side = K.springFB * K.springSideX, restSide = K.restSide, restFB = K.restFB } or nil }

		for k = 2, #sq.members - 1, 2 do -- (partners: ranks 2+3, 4+5)
			sq.members[k]._hcBuddy, sq.members[k + 1]._hcBuddy = sq.members[k + 1], sq.members[k]
		end
	end

	g._hcPush, g._hcTask = sq.push, "patrol"

	if speed <= 0 then
		tx, ty = g:getCenter()
	end

	local goal = g._hcGoal

	if not goal then
		g._hcGoal = { x = tx, y = ty, at = 0 }
	else
		goal.x, goal.y = tx, ty
	end

	local want = math.max(18, math.min(P.K.catch, speed))
	local p = g._pt
	local dt = now() - (p.paceT or now())

	p.paceT = now()
	p.pace = (p.pace or want) + (want - (p.pace or want)) * math.min(1, dt * P.K.paceEase)
	g.moveSpeed = p.pace

end

local function stand(g)
	if P.MODE == "blob" then
		local x, y = g:getCenter()

		if not g._hcGoal or ((g._hcGoal.x - x) ^ 2 + (g._hcGoal.y - y) ^ 2 > 12 ^ 2 and g._pt.rank == 1) then
			blobGoal(g, x, y, 0)
		end

		return
	end

	if g.getPath and g:getPath() and g.state and g.state.clearPath then
		g.state:clearPath()
	end
end

local function faceTo2(g, deg)
	if g.setTargetViewAngleOverride then
		g:setTargetViewAngleOverride(deg)
	end
end

local function faceTo(g, deg)
	if P.MODE == "blob" then
		g._pt.faceWant = deg -- (aimed in P.update: turned to at aimTurn deg/s)

		return
	end

	if g.setTargetViewAngleOverride then
		g:setTargetViewAngleOverride(deg)
	elseif g.setTargetViewAngle then
		g:setTargetViewAngle(deg)
	end
end

-- steering on top of the direction (dx, dy) he wants to walk: soft spacing from squadmates (only when he moves),
-- spacing + keep right from other goons coming his way
local function steer(g, dx, dy)
	if P.MODE == "rigid" then
		return dx, dy
	end

	local K = P.K
	local x, y = g:getCenter()
	local sx, sy = 0, 0

	for _, o in ipairs(game.worldObject:getNPCs()) do
		if o ~= g and not o.dead then
			local ox, oy = o:getCenter()
			local ux, uy, d = unit(x - ox, y - oy)
			local mate = o._pt and o._pt.sq == g._pt.sq
			local r = mate and K.sep or K.other

			if d < r and d > 0 then
				sx, sy = sx + ux * (r - d) / r * K.sepW, sy + uy * (r - d) / r * K.sepW
			end

			-- meeting someone not of my squad, walking my way: keep right
			if not mate and d < 96 and o.body then
				local vx, vy = o.body:getLinearVelocity()
				local ovx, ovy, osp = unit(vx, vy)

				if osp > 10 and ovx * dx + ovy * dy < -0.3 and (ox - x) * dx + (oy - y) * dy > 0 then
					sx, sy = sx - dy * K.right, sy + dx * K.right -- (right of (dx, dy) on screen: (-dy, dx))
				end
			end
		end
	end

	return unit(dx + sx, dy + sy)
end

-- walk towards (tx, ty) at speed px/s: straight when close and clear, else the game's path (with the steering)
local function walkTo(st, g, tx, ty, speed)
	g._pt.direct = nil

	-- (walking: aim where he walks - once he really walks, not at the first nudge. Here, not only in blobGoal: a man
	-- walking straight to his place kept the stand-facing - the corner's right-hand men walked a whole leg looking back)
	if speed > 0 and g.body then
		local vx, vy = g.body:getLinearVelocity()

		if vx * vx + vy * vy > 25 ^ 2 then
			g._pt.faceWant = nil
		end
	end

	if P.MODE == "blob" then
		g._pt.speed = speed

		local K = P.K
		local x, y = g:getCenter()
		local d2 = (tx - x) ^ 2 + (ty - y) ^ 2

		-- (in at blobDirect px, out only past blobDirect + 20: switching at one line flipped him between the two)
		local r = g._pt.wasDirect and K.blobDirect + 20 or K.blobDirect

		if K.blobDirect > 0 and g._pt.rank > 1 and d2 < r ^ 2 and clearLine(g, x, y, tx, ty) then
			g._pt.direct, g._pt.wasDirect = true, true -- (P.update keeps him: no pushUpdate this frame)
		else
			g._pt.wasDirect = nil

			if K.blobNoNear and g._hcGoal then
				g._hcGoal.near = nil
			end

			return blobGoal(g, tx, ty, speed)
		end
	end

	local K = P.K
	local x, y = g:getCenter()
	local ux, uy, d = unit(tx - x, ty - y)
	local p = g._pt

	g.moveSpeed = K.catch
	p.speed = speed

	if d < 3 or speed <= 0 then
		stand(g)
		p.dir = nil

		return
	end

	if d < K.direct and clearLine(g, x, y, tx, ty) then
		if P.MODE == "blob" then
			-- (blob's direct stretch: no path to drop, and the same eased pace as the blob walking)
			local dt = now() - (p.paceT or now())

			p.paceT = now()
			p.pace = (p.pace or speed) + (speed - (p.pace or speed)) * math.min(1, dt * K.paceEase)
			speed = p.pace

			-- (and his blob path dropped: the game kept walking it on top of this - two pushes, pace zigzag)
			if g.getPath and g:getPath() and g.state and g.state.clearPath then
				g.state:clearPath()
			end
		else
			stand(g)
		end

		local hx, hy = steer(g, ux, uy)
		local f = math.min(1, speed / K.catch)

		p.dir = nil
		g:moveInDirection(hx * f, hy * f, math.atan2(hy, hx))

		return
	end

	local a = p.ask

	if not g:getPath() or not a or now() - a.t > K.pathEvery or (a.x - tx) ^ 2 + (a.y - ty) ^ 2 > K.pathMove ^ 2 then
		if not a or now() - a.t > 0.25 then
			askPath(st, g, tx, ty)
		end
	end

	p.dir = { f = math.min(1, speed / K.catch) } -- (the path's own direction, steered: see moveInDirection below)
end

-- the game walks a path through goon.moveInDirection (from usePath): a patrol man's pace and steering go on top
local goonClass = actor and actor.registeredByID and actor.registeredByID.goon

if goonClass then
	local base = rawget(goonClass, "_ptBaseMoveIn") or goonClass.moveInDirection

	rawset(goonClass, "_ptBaseMoveIn", base)
	rawset(goonClass, "moveInDirection", function(self, x, y, ang, ...)
		local p = self._pt

		if p and p.dir and self._inUsePath then
			local hx, hy = steer(self, x, y)

			x, y = hx * p.dir.f, hy * p.dir.f
			ang = (x ~= 0 or y ~= 0) and math.atan2(y, x) or ang
		end

		return base(self, x, y, ang, ...)
	end)
end

---------------------------------------------------------------- the leader

local function routePoint(sq, k)
	return sq.route.points[k]
end

local function nextIndex(sq)
	local n = #sq.route.points
	local k = sq.k + sq.dir

	if sq.route.circular then
		return (k - 1) % n + 1, sq.dir
	end

	if k < 1 or k > n then
		return sq.k - sq.dir, -sq.dir
	end

	return k, sq.dir
end

-- the worst lag: how far the furthest clone is off his spot (walking only; a man standing for the squad doesn't count)
local function worstLag(sq)
	local w = 0

	for _, g in ipairs(sq.members) do
		local p = g._pt

		if not g.dead and p.rank > 1 and p.tx then
			local x, y = g:getCenter()

			w = math.max(w, math.sqrt((p.tx - x) ^ 2 + (p.ty - y) ^ 2))
		end
	end

	return w
end

-- A turnaround (or the start) without anybody changing place (Tim: "just everyone turn around, the game works out
-- who leads, then they spring into place"): the man furthest forward along the new way (nx, ny) leads; the trail is a
-- straight line back from him; every man's place is exactly where he stands now (depth behind the leader, offset to
-- the side), so nobody moves when it happens. inplace: from there they ease into the formation at `ease` px/s as they
-- walk; mirror: they keep this shape for the whole leg (the back row leads); spring: they ease in at turnEase px/s and
-- the leader ramps up to pace over `ramp` s. Everyone turns to the new way while the squad settles.
local function reform(sq, nx, ny)
	local K = P.K
	local men = {}

	for _, m in ipairs(sq.members) do
		if not m.dead then
			local mx, my = m:getCenter()

			men[#men + 1] = { g = m, f = mx * nx + my * ny }
		end
	end

	table.sort(men, function(a, b)
		return a.f > b.f
	end)

	local order = {}

	for _, o in ipairs(men) do
		order[#order + 1] = o.g
	end

	-- the followers' ranks: whichever order needs the least walking (sum of squared distances) from where each man
	-- stands to his new place, wide or single file as the way is just behind the leader. (Ranking by depth plus a
	-- left/right swap per pair forced crossings: in the alley the old leader stood right behind the new one, where
	-- the new number 2 belongs, and the man beside the leader walked round him.)
	if P.K.assignTurn and #order > 2 and #order <= 6 then
		local lx, ly = order[1]:getCenter()
		local n = #order
		local wide, shift = wideAt(order[1], lx - nx * K.row, ly - ny * K.row, nx, ny)
		local spots = {}

		for r = 2, n do
			local b, l = slot(r, n, wide)

			l = l ~= 0 and l + shift or l
			spots[r] = { lx - nx * b - ny * l, ly - ny * b + nx * l }
		end

		local rest, best, bestC = {}, nil, math.huge

		for r = 2, n do
			rest[#rest + 1] = order[r]
		end

		local used, cur = {}, {}

		local function try(r, c)
			if c >= bestC then
				return
			end

			if r > n then
				best, bestC = {}, c

				for k = 1, #cur do
					best[k] = cur[k]
				end

				return
			end

			for k, m in ipairs(rest) do
				if not used[k] then
					local mx, my = m:getCenter()

					used[k], cur[r - 1] = true, m
					try(r + 1, c + (mx - spots[r][1]) ^ 2 + (my - spots[r][2]) ^ 2)
					used[k] = nil
				end
			end
		end

		try(2, 0)

		for r = 2, n do
			order[r] = best[r - 1]
		end
	else
		-- each pair (ranks 2+3, 4+5): the one standing on the left of the new way gets the left place (even rank), so
		-- easing into the formation never crosses them over
		for r = 2, #order - 1, 2 do
			local ax, ay = order[r]:getCenter()
			local bx, by = order[r + 1]:getCenter()

			if (ax - bx) * -ny + (ay - by) * nx > 0 then
				order[r], order[r + 1] = order[r + 1], order[r]
			end
		end
	end

	rerank(sq, order)

	local lx, ly = order[1]:getCenter()

	sq.trail = {}

	local back = 0

	for d = 8, 240, 8 do
		if not walkable(order[1], lx - nx * d, ly - ny * d) then
			break
		end

		back = d
	end

	for d = back, 0, -8 do
		trailPush(sq.trail, lx - nx * d, ly - ny * d)
	end

	trailPush(sq.trail, lx, ly)

	for r, m in ipairs(order) do
		local p = m._pt
		local mx, my = m:getCenter()

		p.back = math.max(0, (lx - mx) * nx + (ly - my) * ny)
		p.lat = (mx - lx) * -ny + (my - ly) * nx
		p.snap, p.keepBack, p.keepLat, p.slow = nil, nil, nil, nil
		p.fromTurn = true

		if r > 1 and K.turnMode == "mirror" then
			p.keepBack, p.keepLat = p.back, p.lat
		elseif r > 1 and K.turnMode == "spring" then
			p.slow = true
		end
	end

	sq.turnFace = math.deg(math.atan2(ny, nx))
	sq.phase, sq.settleT, sq.formT = "settle", now(), now()
	say(sq, string.format("reform (%s): %s leads", K.turnMode, order[1]:getID()))
end

local function leaderStep(st, g, sq)
	local K = P.K
	local x, y = g:getCenter()

	-- (blob: the ease-in to a spot only while the squad stands; walking, the spots move on ahead of the men)
	if sq.push and sq.push.blobK then
		sq.push.blobK.arriveEase = sq.phase ~= "walk" and true or false

		-- (no springs while the men are finding their places after a turn: they pulled them about)
		if not K.formSprings then
			sq.push.springsOn = sq.push.springsOn or sq.push.springs
			sq.push.springs = (sq.formT and now() - sq.formT < K.formQuiet) and nil or sq.push.springsOn
		end
	end
	local pt = routePoint(sq, sq.k)

	trailPush(sq.trail, x, y)

	if sq.needReform then
		sq.needReform = nil

		if K.turnMode ~= "rerank" and P.MODE ~= "rigid" then
			local pt0 = routePoint(sq, sq.k)
			local ux, uy = unit(pt0.x - x, pt0.y - y)

			reform(sq, ux, uy)

			return
		end
	end

	if sq.phase == "settle" then
		stand(g)

		if sq.turnFace then
			faceTo(g, sq.turnFace)
		end

		if now() - sq.settleT >= K.settle then
			sq.phase, sq.turnFace, sq.walkT = "walk", nil, now()
		end

		return
	end

	if sq.phase == "walk" then
		local d = math.sqrt((pt.x - x) ^ 2 + (pt.y - y) ^ 2)

		if d <= K.arrive then
			sq.phase, sq.waitT = "wait", now()

			-- (does the next leg turn back? then the squad stops completely before it turns: a turnaround with no
			-- wait reformed while the men were still walking in, and they bounced off each other)
			do
				local k2 = nextIndex(sq)
				local nxt = routePoint(sq, k2)
				local th = sq.trail[#sq.trail]
				local tp = sq.trail[math.max(1, #sq.trail - 4)]
				local hx, hy = unit(th.x - tp.x, th.y - tp.y)
				local nx, ny = unit(nxt.x - pt.x, nxt.y - pt.y)

				sq.reversing = hx * nx + hy * ny < -0.3
			end
			stand(g)
			say(sq, string.format("%s at point %d, waits %.1f s", g:getID(), sq.k, pt.wait or 0))

			return
		end

		local lag = worstLag(sq)
		local speed

		if P.MODE ~= "rigid" then
			-- (blob: the men keep the blob's own shape, ~40 px off the formation spots as a matter of course)
			local ls, lt = K.lagSlow, K.lagStop

			if P.MODE == "blob" then
				ls, lt = K.blobLagSlow, K.blobLagStop
			end

			speed = K.walk * math.max(0, math.min(1, 1 - (lag - ls) / (lt - ls)))

			-- (Tim: the front man closer to the rest) the nearest squadmate further than frontKeep: ease off, down
			-- to 60% pace at frontKeep + 40 px
			if K.frontKeep > 0 then
				local near

				for _, m in ipairs(sq.members) do
					if m ~= g and not m.dead then
						local mx, my = m:getCenter()
						local dm = math.sqrt((mx - x) ^ 2 + (my - y) ^ 2)

						near = math.min(near or dm, dm)
					end
				end

				if near and near > K.frontKeep then
					speed = speed * math.max(0.6, 1 - 0.4 * (near - K.frontKeep) / 40)
				end
			end
		else
			speed = lag > K.lagStop and 0 or K.walk
		end

		-- (spring: up to pace over `ramp` s after a stop, no setting off at full walk)
		if (K.turnMode == "spring" or K.rampAll) and sq.walkT then
			speed = speed * math.max(0.25, math.min(1, (now() - sq.walkT) / K.ramp))
		end

		g._pt.tx, g._pt.ty = pt.x, pt.y
		walkTo(st, g, pt.x, pt.y, speed)
	else
		stand(g)

		if pt.look then
			faceTo(g, pt.look)
		end

		local waited = now() - sq.waitT
		local ready = waited >= (pt.wait or 0)

		if ready and sq.reversing and K.turnMode ~= "rerank" and P.MODE ~= "rigid" then
			local still = waited >= K.turnHalt

			for _, m in ipairs(sq.members) do
				if still and not m.dead and m.body then
					local vx, vy = m.body:getLinearVelocity()

					still = vx * vx + vy * vy < 10 ^ 2
				end
			end

			ready = still or waited >= (pt.wait or 0) + K.turnHaltMax
		end

		if ready then
			local prev = routePoint(sq, sq.k)
			local k, dir = nextIndex(sq)
			local nxt = routePoint(sq, k)
			local th = sq.trail[#sq.trail]
			local tp = sq.trail[math.max(1, #sq.trail - 4)]
			local hx, hy = unit(th.x - tp.x, th.y - tp.y)
			local nx, ny = unit(nxt.x - prev.x, nxt.y - prev.y)

			sq.k, sq.dir, sq.phase, sq.walkT = k, dir, "walk", now()

			if hx * nx + hy * ny < -0.3 and K.turnMode ~= "rerank" and P.MODE ~= "rigid" then
				reform(sq, nx, ny)

				return
			end

			-- turnaround: the man nearest the next point leads; the trail runs through where everyone stands
			if hx * nx + hy * ny < -0.3 then
				local order = {}

				for _, m in ipairs(sq.members) do
					if not m.dead then
						local mx, my = m:getCenter()

						order[#order + 1] = { g = m, d = (mx - nxt.x) ^ 2 + (my - nxt.y) ^ 2 }
					end
				end

				table.sort(order, function(a, b)
					return a.d < b.d
				end)

				local men = {}

				for _, o in ipairs(order) do
					men[#men + 1] = o.g
				end

				-- each pair (ranks 2+3, 4+5): whoever stands on the left of the new way takes the left place (even
				-- ranks), so nobody crosses; and every man's place is set at once, no easing from his old one (the
				-- old leader kept walking at the new leader's back for seconds)
				for r = 2, #men - 1, 2 do
					local ax, ay = men[r]:getCenter()
					local bx, by = men[r + 1]:getCenter()

					if (ax - bx) * -ny + (ay - by) * nx > 0 then
						men[r], men[r + 1] = men[r + 1], men[r]
					end
				end

				for _, m in ipairs(men) do
					m._pt.snap = true
				end

				rerank(sq, men)
				sq.trail = {}

				for r = #men, 1, -1 do
					trailPush(sq.trail, men[r]:getCenter())
				end

				-- (fluid) the new leader holds while everyone settles into the new places: walking off at once ran
				-- him into men still walking in
				if P.MODE ~= "rigid" then
					sq.phase, sq.settleT = "settle", now()
				end

				say(sq, string.format("turnaround: %s leads", men[1]:getID()))
			end
		end
	end
end

---------------------------------------------------------------- a follower

local function followStep(st, g, sq)
	local K = P.K
	local p = g._pt
	local lead = leader(sq)

	if not lead then
		return
	end

	local tr = sq.trail
	local S = tr[#tr].s
	local wantBack, wantLat

	-- (the trail's live end: where the leader is now, not its last stored point)
	do
		local lx, ly = lead:getCenter()
		local l = tr[#tr]

		S = S + math.min(12, math.sqrt((lx - l.x) ^ 2 + (ly - l.y) ^ 2))
	end

	-- the formation where he'd stand: wide enough there for pairs?
	local fx, fy, hx, hy = trailAt(tr, S - K.row * math.floor(p.rank / 2), g)
	local wide, shift = wideAt(g, fx, fy, hx, hy)

	wantBack, wantLat = slot(p.rank, sq.n or #sq.members, wide)

	if wantLat ~= 0 then
		wantLat = wantLat + shift
	end

	if p.keepBack and wide then -- (mirror: the shape they turned round in, for the whole leg)
		wantBack, wantLat = p.keepBack, p.keepLat
	end

	if p.snap then
		p.back, p.lat, p.snap = wantBack, wantLat, nil
	elseif P.MODE ~= "rigid" then
		local dt = now() - (p.t or now())
		local e = (p.slow and K.turnEase or K.ease) * math.max(dt, 0)

		if p.slow and math.abs(wantBack - p.back) < 2 and math.abs(wantLat - p.lat) < 2 then
			p.slow = nil
		end

		if K.easeMode == "exp" then
			-- (a share of the gap per second: fast while far, gently at the end, no hard stop - and no faster than
			-- `ease` px/s)
			local f = 1 - math.exp(-math.max(dt, 0) / K.easeTau)

			p.back = p.back + math.max(-e, math.min(e, (wantBack - p.back) * f))
			p.lat = p.lat + math.max(-e, math.min(e, (wantLat - p.lat) * f))
		else
			local el = math.min(e, K.latEase * math.max(dt, 0)) -- (sideways slower: the fan-out into pairs swung them)
			local eb = e

			-- (his place drops back no faster than the leader walks on: it never moves backwards on the ground. After a
			-- turnaround the man beside the new leader had his place eased 40 px back while the leader stood, then walked
			-- back to it and turned round again - most of the wiggle and touching after turns)
			if K.backWithLead and p.fromTurn and wantBack > p.back and lead.body then
				local vx, vy = lead.body:getLinearVelocity()

				eb = math.min(e, math.sqrt(vx * vx + vy * vy) * math.max(dt, 0))
			end

			p.back = p.back + math.max(-e, math.min(eb, wantBack - p.back))

			if math.abs(wantBack - p.back) < 2 then
				p.fromTurn = nil -- (in place after the turn: the rule is only for the reform's easing - at a stop where the
				-- way narrows a man must drop back into file beside a standing leader)
			end
			p.lat = p.lat + math.max(-el, math.min(el, wantLat - p.lat))
		end

		-- (closing in when the file squeezes: no slower than the man in front would need)
		if wantBack < p.back and not p.slow and not p.keepBack then
			p.back = wantBack + math.min(p.back - wantBack, 12)
		end
	else
		p.back, p.lat = wantBack, wantLat
	end

	p.t = now()

	local x0, y0, ax, ay = trailAt(tr, S - p.back, g)
	local tx, ty = x0 - ay * p.lat, y0 + ax * p.lat

	if p.lat ~= 0 and not walkable(g, tx, ty) then
		tx, ty = x0, y0
	end

	-- (a place a body's width from a wall: nudged in, else he brushes the wall every few frames - the follower's pace
	-- sawtoothed 52-81 px/s, his steering swinging off and back)
	for _ = 1, 3 do
		local moved = false

		for _, sd in ipairs({ 1, -1 }) do
			local cx, cy = -ay * sd, ax * sd

			if not walkable(g, tx + cx * K.wallGap, ty + cy * K.wallGap) then
				tx, ty, moved = tx - cx * 4, ty - cy * 4, true
			end
		end

		if not moved then
			break
		end
	end

	-- (his spot on top of someone not of the squad - a goon standing in the way: beside him instead)
	if P.MODE ~= "rigid" then
		for _, o in ipairs(game.worldObject:getNPCs()) do
			if not o.dead and not (o._pt and o._pt.sq == sq) then
				local ox, oy = o:getCenter()

				if (ox - tx) ^ 2 + (oy - ty) ^ 2 < 30 ^ 2 then
					for _, side in ipairs(p.lat < 0 and { -1, 1 } or { 1, -1 }) do -- (his own side first: a pair splits round him)
						local sx, sy = ox - ay * 34 * side, oy + ax * 34 * side

						if walkable(g, sx, sy) then
							tx, ty = sx, sy

							break
						end
					end
				end
			end
		end
	end

	p.tx, p.ty = tx, ty

	-- formation accuracy (scored by the tests): where he stands relative to the leader, along / across the leader's
	-- heading, against his ideal place (depth, side) - not the eased one
	do
		local lx, ly = lead:getCenter()
		local _, _, lhx, lhy = trailAt(tr, S, g)
		local gx, gy = g:getCenter()
		local ab = (lx - gx) * lhx + (ly - gy) * lhy
		local al = (gx - lx) * -lhy + (gy - ly) * lhx

		p.ferr = math.sqrt((ab - wantBack) ^ 2 + (al - wantLat) ^ 2)
		p.ferrB, p.ferrL = ab - wantBack, al - wantLat
	end

	local x, y = g:getCenter()
	local d = math.sqrt((tx - x) ^ 2 + (ty - y) ^ 2)
	local leadSpeed = 0

	if lead.body then
		local vx, vy = lead.body:getLinearVelocity()

		leadSpeed = math.sqrt(vx * vx + vy * vy)
	end

	-- the squad stands: so does he, once at his spot (facing out to his side)
	-- (hysteresis: stands within `stand` px, walks again only past 14: hovering at the line flipped his aim)
	local still = sq.phase == "wait" or sq.phase == "settle"

	-- (ahead of his spot by more than `stand` while the squad stands: no hysteresis, he steps back into it - the file
	-- in the dead end stood nose to tail, 24 px, all wait)
	local ahead = -((tx - x) * ax + (ty - y) * ay)

	p.standing = still and (d < K.stand or (p.standing and d < 14 and ahead <= K.stand)) or nil

	if p.standing or (sq.phase == "settle" and sq.turnFace) then
		stand(g)

		if sq.phase == "settle" and sq.turnFace then
			faceTo(g, sq.turnFace) -- (turning round with the squad)
		else
			faceTo(g, math.deg(math.atan2(ay, ax)) + (p.lat < 0 and -90 or p.lat > 0 and 90 or 180))
		end

		return
	end

	-- how far behind (+) / ahead (-) of his spot along the way
	local along = (tx - x) * ax + (ty - y) * ay

	p.wayAng = math.deg(math.atan2(ay, ax))
	local speed

	-- his spot behind him along the way: never walk back against the squad, only sideways; the spot comes to him.
	-- (After a turnaround the spots ease sideways while the squad settles: a man walked back 20-30 px, then swung
	-- round forward - S-curves and bumps in every case's first 3 s after a turn.)
	if P.MODE ~= "rigid" and K.noBack and along < 0 then
		tx, ty = tx - ax * along, ty - ay * along
		d = math.sqrt((tx - x) ^ 2 + (ty - y) ^ 2)
		along = 0
	end

	if P.MODE ~= "rigid" then
		speed = math.max(0, math.min(K.catch, leadSpeed + K.gain * along))

		if along < 0 and d < 12 then
			speed = math.max(0, leadSpeed * 0.5) -- (ahead of his spot: ease off, don't stop dead)
		end

		if still and along < -K.stand then
			speed = K.backStep -- (the squad stands, he overran his spot: step back into it)
		end

		if d > 24 then
			speed = math.max(speed, K.walk) -- (well off his spot: walk there)
		end
	else
		speed = along > 8 and K.catch or along < -4 and 0 or K.walk
	end

	-- streaming: a squadmate right ahead of me (on my way to my spot): no faster than him
	if P.MODE ~= "rigid" then
		local hx, hy = unit(tx - x, ty - y)

		for _, o in ipairs(sq.members) do
			if o ~= g and not o.dead then
				local ox, oy = o:getCenter()
				local ux, uy, od = unit(ox - x, oy - y)

				if od < K.file and ux * hx + uy * hy > 0.7 and o.body then
					local vx, vy = o.body:getLinearVelocity()

					speed = math.min(speed, math.sqrt(vx * vx + vy * vy) * 0.9)
				end
			end
		end
	end

	walkTo(st, g, tx, ty, speed)
end

---------------------------------------------------------------- the host's hook

function P.update(st, dt)
	local g = st.actor
	local p = g._pt
	local sq = p and p.sq

	if not sq or g.dead then
		return false
	end

	if st.updateTasks and (P.MODE ~= "blob" or p.direct) then -- (blob: pushUpdate runs the tasks)
		st:updateTasks(dt)
	end

	if g.setPathBlocked then
		g:setPathBlocked(false)
	end

	-- a dead leader: the next man leads
	if not leader(sq) or (leader(sq) ~= g and p.rank == 1) then
		rerank(sq)
	end

	sq.n = sq.n or #sq.members

	if p.rank == 1 then
		leaderStep(st, g, sq)
	else
		followStep(st, g, sq)
	end

	-- blob: the aim, smooth. Standing with a look wanted: that; walking: his walking direction (velocity, eased);
	-- turned towards at most aimTurn deg/s
	if P.MODE == "blob" then
		local want = p.faceWant

		if not want and g.body then
			local vx, vy = g.body:getLinearVelocity()

			-- (the walking direction eased over aimEase s first: the body wobbles, the gun shouldn't)
			local k = math.min(1, dt / P.K.aimEase)

			p.hvx = (p.hvx or vx) + (vx - (p.hvx or vx)) * k
			p.hvy = (p.hvy or vy) + (vy - (p.hvy or vy)) * k

			if p.hvx * p.hvx + p.hvy * p.hvy > 15 ^ 2 then
				want = math.deg(math.atan2(p.hvy, p.hvx))

				-- (a follower stepping sideways into his place keeps looking down the squad's way: his aim swung with
				-- every sidestep after a turn)
				if p.wayAng and p.rank > 1 and math.abs((want - p.wayAng + 180) % 360 - 180) > P.K.sideLook then
					want = p.wayAng
				end
			end
		end

		if want then
			local cur = p.aim or g.viewAngle or want
			local d = (want - cur + 180) % 360 - 180
			local step = P.K.aimTurn * dt

			p.aim = cur + math.max(-step, math.min(step, d))
			faceTo2(g, p.aim)
		end
	end

	return P.MODE ~= "blob" or p.direct == true -- (blob: on to combat.update = tactics' pushUpdate, which walks him)
end

-- wraps a state class's update: goons with ._pt run P.update
function P.install(stateClass)
	local base = rawget(stateClass, "_ptBaseUpdate") or rawget(stateClass, "update")

	rawset(stateClass, "_ptBaseUpdate", base)
	rawset(stateClass, "update", function(self, dt, ...)
		if self.actor and self.actor._pt then
			local ok, handled = pcall(P.update, self, dt)

			if not ok then
				P.lastError = handled
			elseif handled then
				return
			end
		end

		local r = base(self, dt, ...)
		local g = self.actor

		-- (blob: the combat state's own vision code turned a walking leader's view in the game - a +-60 deg sweep every
		-- 1.5 s; the sim stubs it out. The patrol's aim again after it, so it holds.)
		if P.MODE == "blob" and g and g._pt and g._pt.aim and not g.dead then
			faceTo2(g, g._pt.aim)
		end

		return r
	end)
end

return P
