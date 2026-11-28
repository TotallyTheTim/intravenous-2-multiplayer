-- House clearing, the planning part (Patrol Squads 0.8.x, Tim 2026-11-23). Pure: no game globals, so the same code
-- runs in game and in the headless sim (iv2-squads/bench/houses_sim.py).
--   build(map): buildings and rooms from the tile grid. Floor split by walls and doors into areas; big ones or
--     ones touching the level edge are outside, the rest are rooms; rooms joined by a door are one building; a door with outside
--     on one side is an entrance. Windows =
--     window/climbable tiles next to a building.
--   plan(B, building, team, px, py): the push, as a room-clearing drill (see H.plan).
-- map = { W, H, tile, walk(i), window(i), void(i), doors = { { x, y, angle (rad), door, garage, id } } }
-- Tile index i = cy * W + cx; tile (cx, cy) covers x in ((cx - 1) * tile, cx * tile] (the game's worldToGrid).

local H = {}

local MIN_TILES = 24 -- smaller enclosed areas aren't buildings (closets on their own, kiosks)
local OUTSIDE_TILES = 1500 -- an area bigger than this is outside (streets, yards)
-- open-fronted buildings (see H.build). guess = false: only on levels with a roof grid; the wall/lamp guess for
-- roofless levels marks walled yards as buildings (iv2_map3: compound walls, lamps over the paths)
H.OPEN = { ray = 320, seed = 13, grow = 10, walled = 0.6, lampR = 176, guess = false }
local STACK_OUT = 18 -- px: stack spots this far out from the wall line
local STACK_FIRST = 40 -- px from the door centre to the first spot on each side (out of the leaf's swing)
local STACK_GAP = 40 -- px between stacked goons (game bodies are 24 px: 32 had them touching)
local WINDOW_CLEAR = 40 -- px: no stack or hold spot this close to one of the building's windows
local ROLE_SLACK = 120 -- px of walk a preferred gun outweighs when picking roles
local HOLD_NEAR, HOLD_FAR = 110, 230 -- px out from the door for the holder

local function newGrid(m)
	local T, W = m.tile or 16, m.W
	local g = { T = T, W = W }

	function g.index(x, y)
		-- the game's worldToGrid (ceil); the small offset keeps rounding (door angles, -1e-16 normals) from tipping a
		-- point that sits exactly on a tile edge into the next tile
		return math.ceil(y / T - 1e-3) * W + math.ceil(x / T - 1e-3)
	end

	function g.centre(i)
		local cx = i % W

		return cx * T - T / 2, (i - cx) / W * T - T / 2
	end

	return g
end

-- Straight line clear of walls / obstructions (tile samples every 6 px).
local function los(g, m, ax, ay, bx, by, doorOf)
	local d = math.sqrt((bx - ax) ^ 2 + (by - ay) ^ 2)
	local n = math.max(1, math.ceil(d / 6))

	for k = 1, n - 1 do
		local i = g.index(ax + (bx - ax) * k / n, ay + (by - ay) * k / n)

		if not m.walk(i) and not doorOf[i] then
			return false
		end
	end

	return true
end

function H.build(m)
	local g, W = newGrid(m), m.W
	local doorOf, doors = {}, {}

	for k, d in ipairs(m.doors or {}) do
		if d.door and not d.garage and d.x then
			local a = d.angle or 0
			local ca, sa = math.cos(a), math.sin(a)

			-- doors are nearly always axis-aligned; the saved angle is rounded: snap, or edges land in the wrong tile
			ca = math.abs(ca) < 1e-3 and 0 or math.abs(ca) > 1 - 1e-6 and (ca > 0 and 1 or -1) or ca
			sa = math.abs(sa) < 1e-3 and 0 or math.abs(sa) > 1 - 1e-6 and (sa > 0 and 1 or -1) or sa
			local e = { id = d.id or k, x = d.x, y = d.y, tx = ca, ty = sa, nx = -sa, ny = ca, tiles = {} }

			for s = -20, 20, 8 do
				local i = g.index(d.x + ca * s, d.y + sa * s)

				if not doorOf[i] then
					doorOf[i] = e
					e.tiles[#e.tiles + 1] = i
				end
			end

			doors[#doors + 1] = e
		end
	end

	-- areas: 4-connected walkable floor, walls and door leaves as borders. Big areas, or ones touching the level's
	-- empty edge, are outside; the rest are rooms.
	local function floor(i)
		return m.walk(i) and not doorOf[i]
	end

	local areaOf, rooms, outside, areas = {}, {}, {}, {}

	for cy = 1, m.H do
		for cx = 1, W - 1 do
			local s = cy * W + cx

			if floor(s) and not areaOf[s] then
				local r = { tiles = {}, edge = false }
				areas[#areas + 1] = r
				local stack = { s }

				areaOf[s] = r

				while #stack > 0 do
					local i = table.remove(stack)

					r.tiles[#r.tiles + 1] = i

					for _, n in ipairs({ i + 1, i - 1, i + W, i - W }) do
						if m.void and m.void(n) then
							r.edge = true -- touches the level's empty edge: a street or yard
						end

						if floor(n) and not areaOf[n] then
							areaOf[n] = r
							stack[#stack + 1] = n
						end
					end
				end

				local n = #r.tiles

				if n > OUTSIDE_TILES or r.edge then
					outside[r] = true
				else
					r.id = #rooms + 1
					r.open = {}
					rooms[#rooms + 1] = r
				end
			end
		end
	end

	-- Open-fronted buildings (Tim 2026-11-25: any opening is a way in, even 20 tiles wide): inside the outside areas,
	-- indoor floor becomes rooms too. Indoor = the game's roof grid where the level has one; otherwise floor that
	-- tall stuff surrounds: of 16 sight lines (H.OPEN.ray px) at least H.OPEN.seed hit something tall, and the patch grows
	-- into neighbours with at least H.OPEN.grow (so the mouth of a wide opening still belongs to it). A patch is a
	-- building only if it's MIN_TILES..OUTSIDE_TILES and (without roofs) at least H.OPEN.walled of its border is wall,
	-- which keeps alleys, hedge corridors and yards between houses outside (plus a ceiling lamp, see below).
	local hasRoof = false

	if m.roof then
		for i in pairs(areaOf) do
			if m.roof(i) then
				hasRoof = true

				break
			end
		end
	end

	-- real walls only: trees, cars and crates around a road don't make it a room
	local function tall(i)
		if m.wall then
			return m.wall(i) and not (m.window and m.window(i))
		end

		return not m.walk(i) and not (m.window and m.window(i)) and not (m.low and m.low(i)) and not (m.void and m.void(i))
			and not doorOf[i]
	end

	local encl = {}

	local function enclosure(i)
		if encl[i] then
			return encl[i]
		end

		local x, y = g.centre(i)
		local hits = 0

		for k = 0, 15 do
			local a = k * math.pi / 8
			local dx, dy = math.cos(a) * g.T, math.sin(a) * g.T

			for step = 1, H.OPEN.ray / g.T do
				local j = g.index(x + dx * step, y + dy * step)

				if m.void and m.void(j) then
					break
				elseif tall(j) then
					hits = hits + 1

					break
				end
			end
		end

		encl[i] = hits

		return hits
	end

	-- without roofs: walled in AND under a ceiling lamp's light (lampR px), so a walled yard or parking lot next to a
	-- lit garage doesn't join it
	local lampList

	local function lit(i)
		if not m.lamps then
			return true
		end

		if not lampList then
			lampList = {}

			for li in pairs(m.lamps) do
				local x, y = g.centre(li)

				lampList[#lampList + 1] = { x, y }
			end
		end

		local x, y = g.centre(i)

		for _, l in ipairs(lampList) do
			if (l[1] - x) ^ 2 + (l[2] - y) ^ 2 <= H.OPEN.lampR ^ 2 then
				return true
			end
		end

		return false
	end

	local function indoor(i, need)
		if hasRoof then
			return m.roof(i)
		end

		return enclosure(i) >= need and lit(i)
	end

	local indoorSeen = {}

	for _, area in ipairs(areas) do
		if outside[area] and (hasRoof or H.OPEN.guess) then
			for _, s in ipairs(area.tiles) do
				if not indoorSeen[s] and indoor(s, H.OPEN.seed) then
					local r = { tiles = {}, openFront = true }
					local stack = { s }

					indoorSeen[s] = true

					while #stack > 0 do
						local i = table.remove(stack)

						r.tiles[#r.tiles + 1] = i

						for _, n in ipairs({ i + 1, i - 1, i + W, i - W }) do
							if not indoorSeen[n] and areaOf[n] == area and indoor(n, H.OPEN.grow) then
								indoorSeen[n] = true
								stack[#stack + 1] = n
							end
						end
					end

					local mine = {}

					for _, i in ipairs(r.tiles) do
						mine[i] = true
					end

					local wall, edge = 0, 0

					for _, i in ipairs(r.tiles) do
						for _, n in ipairs({ i + 1, i - 1, i + W, i - W }) do
							if not mine[n] then
								edge = edge + 1

								if tall(n) or doorOf[n] or (m.window and m.window(n)) then
									wall = wall + 1
								end
							end
						end
					end

					local n = #r.tiles

					-- and (without roofs) a ceiling lamp inside: the game only hangs those indoors (hedge corridors, walled
					-- yards and alleys have none)
					local lit = hasRoof or not m.lamps

					if not lit then
						for _, i in ipairs(r.tiles) do
							if m.lamps[i] then
								lit = true

								break
							end
						end
					end

					if H.OPEN.debug then
						local x0, y0 = g.centre(r.tiles[1])

						H.OPEN.debug[#H.OPEN.debug + 1] = string.format("n=%d walled=%.2f lit=%s at %d,%d", n, wall / math.max(1, edge), tostring(lit), x0, y0)
					end

					if n >= MIN_TILES and n <= OUTSIDE_TILES and lit and (hasRoof or wall >= H.OPEN.walled * edge) then
						r.id = #rooms + 1
						r.open = {}
						rooms[#rooms + 1] = r

						for _, i in ipairs(r.tiles) do
							areaOf[i] = r
						end
					end
				end
			end
		end
	end

	local roomOf = {}

	for _, r in ipairs(rooms) do
		for _, i in ipairs(r.tiles) do
			roomOf[i] = r
		end
	end

	local function outdoor(i)
		return areaOf[i] ~= nil and outside[areaOf[i]] == true
	end

	-- doors: what's on each side
	local parent = {}

	local function find(r)
		while parent[r] and parent[r] ~= r do
			r = parent[r]
		end

		return r
	end

	local function side(e, s)
		for _, off in ipairs({ 14, 22, 30 }) do
			local x, y = e.x + e.nx * off * s, e.y + e.ny * off * s
			local i = g.index(x, y)

			if roomOf[i] then
				return roomOf[i], x, y
			elseif outdoor(i) then
				return "out", x, y
			end
		end
	end

	local entrances, links = {}, {}

	for _, e in ipairs(doors) do
		local a, ax, ay = side(e, 1)
		local b, bx, by = side(e, -1)

		if type(a) == "table" and type(b) == "table" and a ~= b then
			parent[find(a)] = find(b)
			links[#links + 1] = { e = e, a = a, b = b }
		elseif type(a) == "table" and b == "out" then
			entrances[#entrances + 1] = { door = e, room = a, ox = bx, oy = by, ix = ax, iy = ay }
		elseif type(b) == "table" and a == "out" then
			entrances[#entrances + 1] = { door = e, room = b, ox = ax, oy = ay, ix = bx, iy = by }
		end
	end

	-- rooms split only by low furniture (a counter, a bed row: walked around, seen over) are one building, so a
	-- doorless pocket behind them and its windows belong to the house (Tim 2026-11-25)
	if m.low then
		local lowSeen = {}

		for _, r in ipairs(rooms) do
			for _, i in ipairs(r.tiles) do
				for _, n0 in ipairs({ i + 1, i - 1, i + W, i - W }) do
					if m.low(n0) and not lowSeen[n0] then
						local stack = { n0 }

						lowSeen[n0] = true

						while #stack > 0 do
							local c = table.remove(stack)

							for _, n in ipairs({ c + 1, c - 1, c + W, c - W }) do
								if roomOf[n] and find(roomOf[n]) ~= find(r) then
									parent[find(roomOf[n])] = find(r)
								elseif m.low(n) and not lowSeen[n] then
									lowSeen[n] = true
									stack[#stack + 1] = n
								end
							end
						end
					end
				end
			end
		end
	end

	-- openings of open-fronted rooms: every run of indoor floor touching outdoor floor is an entrance (no leaf)
	for _, r in ipairs(rooms) do
		if r.openFront then
			local mouth, inMouth = {}, {}

			for _, i in ipairs(r.tiles) do
				for _, n in ipairs({ i + 1, i - 1, i + W, i - W }) do
					if floor(n) and outdoor(n) and not inMouth[i] then
						inMouth[i] = n
						mouth[#mouth + 1] = i
					end
				end
			end

			local done = {}

			for _, s0 in ipairs(mouth) do
				if not done[s0] then
					local seg, stack = {}, { s0 }

					done[s0] = true

					while #stack > 0 do
						local i = table.remove(stack)

						seg[#seg + 1] = i

						for _, n in ipairs({ i + 1, i - 1, i + W, i - W, i + W + 1, i + W - 1, i - W + 1, i - W - 1 }) do
							if inMouth[n] and not done[n] then
								done[n] = true
								stack[#stack + 1] = n
							end
						end
					end

					local cx, cy, nx, ny = 0, 0, 0, 0

					for _, i in ipairs(seg) do
						local x, y = g.centre(i)
						local ox, oy = g.centre(inMouth[i])

						cx, cy, nx, ny = cx + x / #seg, cy + y / #seg, nx + (ox - x), ny + (oy - y)
					end

					local l = math.sqrt(nx * nx + ny * ny)

					if l > 0 then
						nx, ny = nx / l, ny / l
					else
						nx, ny = 0, 1
					end

					-- the mouth tile nearest the segment's middle (a bent mouth's mean can sit on a wall)
					local bi, bd = seg[1], math.huge

					for _, i in ipairs(seg) do
						local x, y = g.centre(i)
						local d = (x - cx) ^ 2 + (y - cy) ^ 2

						if d < bd then
							bi, bd = i, d
						end
					end

					local ex, ey = g.centre(bi)
					local e = { id = "opening_" .. r.id .. "_" .. #entrances + 1, x = ex, y = ey, nx = nx, ny = ny, tx = -ny, ty = nx,
						tiles = {}, opening = true, width = #seg * g.T }

					entrances[#entrances + 1] = { door = e, room = r, ox = ex + nx * 24, oy = ey + ny * 24, ix = ex - nx * 16, iy = ey - ny * 16 }
				end
			end
		end
	end

	local byRoot, buildings, ordered = {}, {}, {}

	for _, r in ipairs(rooms) do
		local root = find(r)
		local b = byRoot[root]

		if not b then
			b = { rooms = {}, entrances = {}, links = {}, windows = {}, tiles = 0 }
			byRoot[root] = b
			ordered[#ordered + 1] = b -- first-seen order: the same building ids on every machine and run
		end

		b.rooms[#b.rooms + 1] = r
		b.tiles = b.tiles + #r.tiles
		r.building = b
	end

	for _, en in ipairs(entrances) do
		local b = en.room.building

		b.entrances[#b.entrances + 1] = en
	end

	for _, l in ipairs(links) do
		local b = l.a.building

		b.links[#b.links + 1] = l
	end

	for _, b in ipairs(ordered) do
		if b.tiles >= MIN_TILES and #b.entrances > 0 then
			local seen = {}

			for _, r in ipairs(b.rooms) do
				for _, i in ipairs(r.tiles) do
					for _, n in ipairs({ i + 1, i - 1, i + W, i - W, i + W + 1, i + W - 1, i - W + 1, i - W - 1 }) do
						if not seen[n] and m.window(n) then
							seen[n] = true

							local x, y = g.centre(n)

							b.windows[#b.windows + 1] = { x = x, y = y }
						end
					end
				end
			end

			buildings[#buildings + 1] = b
			b.id = #buildings
		end
	end

	return { m = m, g = g, doorOf = doorOf, roomOf = roomOf, areaOf = areaOf, rooms = rooms, buildings = buildings,
		stats = { rooms = #rooms, doors = #doors, entrances = #entrances, links = #links } }
end

function H.buildingAt(B, x, y)
	local r = B.roomOf[B.g.index(x, y)]

	return r and r.building and r.building.id and r.building or nil, r
end

local function nearWindow(b, x, y)
	for _, w in ipairs(b.windows) do
		if (w.x - x) ^ 2 + (w.y - y) ^ 2 < WINDOW_CLEAR ^ 2 then
			return true
		end
	end

	return false
end

-- Room-clearing drill (US Army FM 3-06.11 / USMC MOUT; Tim's notes: isolate, support, clear):
--   isolate: 1 in 4 covers the entrance from outside (rifle first); the rest stack on ONE side of the door, tight
--     to the wall, ~1 m apart; the team enters in quick succession (no stopping in the doorway: the fatal funnel).
--   points of domination: #1 and #2 go along the entry wall in opposite directions toward the corners, #3 and #4
--     stop short on the same sides; everyone faces into the room (sectors that don't cross), short hold, clear.
--   next room: stack on the near side of its door, a pair enters, the rest hold the hallway; pairs leapfrog.
local DOM_IN = { 20, 60 } -- px in from the entry wall for points of domination
local DOM_LAT = 150 -- px: no further along the wall than this (big halls: don't run the whole wall)
local SHORT = 0.45 -- #3 / #4 stop at this share of #1 / #2's distance along the wall
local FRONT_LEN, FRONT_HALF = 240, 34 -- px: the strip straight out from a door (no waiting there)
local SMALL_TILES = 30 -- a room smaller than this (toilet, closet): one goes in, #2 covers from the door frame
local DOM_APART = 32 -- px at least between two points of domination (bodies)

-- A tile with a body's room around it (4 neighbours floor of the same room or a door).
local function roomy(B, r, i)
	local W = B.g.W

	for _, n in ipairs({ i + 1, i - 1, i + W, i - W }) do
		if B.roomOf[n] ~= r and not B.doorOf[n] then
			return false
		end
	end

	return true
end

-- Points of domination for room r entered at door centre (cx, cy) heading (dx, dy) into the room.
local function domination(B, r, cx, cy, dx, dy)
	local ux, uy = -dy, dx
	local sx, sy, n = 0, 0, 0
	local best = { {}, {} } -- [side] = candidates

	for _, i in ipairs(r.tiles) do
		local x, y = B.g.centre(i)

		sx, sy, n = sx + x, sy + y, n + 1

		local along = (x - cx) * dx + (y - cy) * dy
		local lat = (x - cx) * ux + (y - cy) * uy

		if along >= DOM_IN[1] and along <= DOM_IN[2] and math.abs(lat) >= 20 and roomy(B, r, i) then
			local side = lat > 0 and 1 or 2

			best[side][#best[side] + 1] = { x = x, y = y, lat = math.abs(lat), along = along }
		end
	end

	local mx, my = sx / math.max(1, n), sy / math.max(1, n)

	local chosen = {}

	local function pick(list, want)
		local b, bs

		for _, c in ipairs(list) do
			local s = math.abs(c.lat - want) + 0.3 * c.along

			for _, o in ipairs(chosen) do
				if (o.x - c.x) ^ 2 + (o.y - c.y) ^ 2 < DOM_APART ^ 2 then
					s = s + 1000 -- too close to a point already taken: only if nothing else
				end
			end

			if not bs or s < bs then
				b, bs = c, s
			end
		end

		chosen[#chosen + 1] = b

		return b
	end

	local function far(list)
		local m = 0

		for _, c in ipairs(list) do
			m = math.max(m, math.min(DOM_LAT, c.lat))
		end

		return m
	end

	if #best[1] == 0 and #best[2] == 0 then
		-- a narrow room (hallway): no room beside the door line. #1 goes deep, #2 stops short behind him.
		local line = {}

		for _, i in ipairs(r.tiles) do
			local x, y = B.g.centre(i)
			local along = (x - cx) * dx + (y - cy) * dy

			if along >= DOM_IN[1] and along <= 110 then
				line[#line + 1] = { x = x, y = y, along = along, lat = math.abs((x - cx) * ux + (y - cy) * uy) }
			end
		end

		local function at(want)
			local b, bs

			for _, c in ipairs(line) do
				local s = math.abs(c.along - want) + c.lat

				if not bs or s < bs then
					b, bs = c, s
				end
			end

			return b
		end

		local deep, short = at(100), at(36)
		local pts = {}

		for _, p in ipairs({ deep, short }) do
			if p and not (pts[1] and pts[1].x == p.x and pts[1].y == p.y) then
				local fx, fy = mx - p.x, my - p.y
				local l = math.sqrt(fx * fx + fy * fy)

				if l < 8 then
					fx, fy, l = dx, dy, 1
				end

				pts[#pts + 1] = { x = p.x, y = p.y, fx = fx / l, fy = fy / l }
			end
		end

		return pts, mx, my
	end

	local f1, f2 = far(best[1]), far(best[2])
	-- #1 goes to the deeper side, #2 the other; a door in a corner: both down the one wall
	local a, z, fa, fz = best[1], best[2], f1, f2

	if f2 > f1 then
		a, z, fa, fz = best[2], best[1], f2, f1
	end

	local pts = {}

	pts[1] = pick(a, fa)

	if #z > 0 then
		pts[2] = pick(z, fz)
		pts[3] = pick(a, fa * SHORT)
		pts[4] = pick(z, fz * SHORT)
	else
		pts[2] = pick(a, fa * 0.6)
		pts[3] = pick(a, fa * 0.3)
	end

	local out = {}

	for k = 1, 4 do
		local p = pts[k]

		if p then
			local fx, fy = mx - p.x, my - p.y
			local l = math.sqrt(fx * fx + fy * fy)

			if l < 1 then
				fx, fy, l = dx, dy, 1
			end

			out[#out + 1] = { x = p.x, y = p.y, fx = fx / l, fy = fy / l }
		end
	end

	return out, mx, my
end

-- Stack spots on one side of a door: (cx, cy) door centre, (ox, oy) out direction (toward the team), ok(x, y).
-- split: both sides of the door, alternating (#1 one side, #2 the other: inside doors in a hallway).
local function stackSpots(cx, cy, ox, oy, count, ok, split)
	local ux, uy = -oy, ox
	local sides = {}

	for _, s in ipairs({ 1, -1 }) do
		local list = {}

		for k = 0, count + 2 do
			local x = cx + ox * STACK_OUT + ux * s * (STACK_FIRST + STACK_GAP * k)
			local y = cy + oy * STACK_OUT + uy * s * (STACK_FIRST + STACK_GAP * k)

			if not ok(x, y) then
				break -- a stack is one unbroken line along the wall
			end

			list[#list + 1] = { x = x, y = y, fx = -ux * s, fy = -uy * s }
		end

		sides[#sides + 1] = list
	end

	table.sort(sides, function(p, q)
		return #p > #q
	end)

	if split and #sides[2] > 0 then
		local list = {}

		for k = 1, math.max(#sides[1], #sides[2]) do
			list[#list + 1] = sides[1][k]
			list[#list + 1] = sides[2][k]
		end

		return list
	end

	local list = sides[1]

	if #list < count and #sides[2] > 0 then -- one side too short: split stack
		for _, p in ipairs(sides[2]) do
			list[#list + 1] = p
		end
	end

	return list
end

-- The game's sight rule (state._checkVision -> runGenericRaycast, DEFAULT_VIEWRAY_MASK, genericResolveHeight): a
-- fixture in WALL+OBJECT+PLAYER+NPC+INVISIBLEWALL stops a goon's (180) look at a player (190) only if it stands
-- >= ~180 high (between 180 and 190 depending on where along the ray). Windows and low walls are 85, sofas, beds,
-- tables and counters 50-170: seen over. Walls 500, cupboards/shelves/closets 260-280, invisible walls 300: block.
local VIEW_MASK, ACTOR_CATS, SIGHT_H = 1 + 256 + 2 + 4 + 64, 2 + 4, 180

-- fixtures as { cat, sensor, vh, obst, door, pts = {x1, y1, ...} }: the sim hands them in (game._hcSightFx),
-- in game they come from the Box2D world
local function sightFixtures()
	if game._hcSightFx then
		return game._hcSightFx
	end

	local list, w = {}, game.worldObject

	for _, b in ipairs(w and w.boxWorld and w.boxWorld:getBodies() or {}) do
		local bu = b:getUserData()

		for _, f in ipairs(b:getFixtures()) do
			local s = f:getShape()

			if s:getType() == "polygon" then
				local u = f:getUserData()

				u = type(u) == "table" and u or (type(bu) == "table" and bu) or nil

				local ok, h = pcall(function()
					return u and (u.wallHeight or (u.getVirtualHeight and u:getVirtualHeight()))
				end)

				list[#list + 1] = { cat = (f:getFilterData()), sensor = f:isSensor(), vh = ok and tonumber(h) or nil,
					obst = u and (u.OBSTACLE or u.wall) and true or false, door = u and u.class and tostring(u.class):find("door") and true,
					pts = { b:getWorldPoints(s:getPoints()) } }
			end
		end
	end

	return list
end

local function band(a, b) -- the mod sandbox has no bit library
	local r, k = 0, 1

	while a > 0 and b > 0 do
		if a % 2 == 1 and b % 2 == 1 then
			r = r + k
		end

		a, b, k = math.floor(a / 2), math.floor(b / 2), k * 2
	end

	return r
end

local function inPoly(p, x, y)
	local inside, n = false, #p / 2
	local j = n

	for i = 1, n do
		local xi, yi, xj, yj = p[2 * i - 1], p[2 * i], p[2 * j - 1], p[2 * j]

		if (yi > y) ~= (yj > y) and x < (xj - xi) * (y - yi) / (yj - yi) + xi then
			inside = not inside
		end

		j = i
	end

	return inside
end

-- { [tile] = true } for tiles that stop sight (doors left out: opaque() handles them by open/closed)
function H.sightGrid(B)
	local g, out = B.g, {}

	for _, f in ipairs(sightFixtures()) do
		local blocks = not f.sensor and band(f.cat, VIEW_MASK) ~= 0 and band(f.cat, ACTOR_CATS) == 0 and not f.door
			and (not f.obst or (f.vh or 0) >= SIGHT_H)

		if blocks then
			local p = f.pts
			local x0, y0, x1, y1, cx, cy = math.huge, math.huge, -math.huge, -math.huge, 0, 0

			for k = 1, #p, 2 do
				x0, x1 = math.min(x0, p[k]), math.max(x1, p[k])
				y0, y1 = math.min(y0, p[k + 1]), math.max(y1, p[k + 1])
				cx, cy = cx + p[k] * 2 / #p, cy + p[k + 1] * 2 / #p
			end

			out[g.index(cx, cy)] = true

			for ty = math.floor(y0 / 16) * 16 + 8, y1, 16 do
				for tx = math.floor(x0 / 16) * 16 + 8, x1, 16 do
					if inPoly(p, tx, ty) then
						out[g.index(tx, ty)] = true
					end
				end
			end
		end
	end

	return out
end

-- open = { [door id] = true } for doors standing open.
local function opaque(B, i, open)
	local d = B.doorOf[i]

	if d then
		return not (open and open[d.id])
	end

	B.sight = B.sight or H.sightGrid(B)

	return B.sight[i] or false
end

H.opaque = opaque

-- Tiles seen from (x, y) looking at ang (rad): a fov-wide cone, range px. Returns { [tile] = true }.
function H.visible(B, x, y, ang, fov, range, open, out)
	out = out or {}

	local rays = math.max(6, math.floor(fov / math.rad(4)))

	for k = 0, rays do
		local a = ang - fov / 2 + fov * k / rays
		local dx, dy = math.cos(a), math.sin(a)

		for d = 6, range, 7 do
			local i = B.g.index(x + dx * d, y + dy * d)

			if opaque(B, i, open) then
				break
			end

			out[i] = true
		end
	end

	return out
end

local FOV, SIGHT = math.rad(100), 340 -- a goon's look, for planning holds
local WIN_SPACING = 40 -- px between window spots (one per window, not per glass tile)

-- Outdoor tiles someone inside room r can see through its windows: rays out of every window tile, +-80 degrees
-- around straight out, VIEW px. Standing there before the room is cleared = being exposed to it.
local VIEW = 260

local function roomView(B, r)
	local m, g, W = B.m, B.g, B.g.W
	local view, seenWin = {}, {}

	for _, i in ipairs(r.tiles) do
		for _, d in ipairs({ { 1, 0 }, { -1, 0 }, { 0, 1 }, { 0, -1 } }) do
			local w = i + d[1] + d[2] * W

			if m.window(w) and not seenWin[w] then
				seenWin[w] = true

				local wx, wy = g.centre(w)
				local out = math.atan2(d[2], d[1])

				for k = -20, 20 do
					local a = out + k * math.rad(4)
					local dx, dy = math.cos(a), math.sin(a)

					for dist = 8, VIEW, 7 do
						local j = g.index(wx + dx * dist, wy + dy * dist)

						if B.roomOf[j] == r or m.window(j) then
							-- still on the room's side of the glass
						elseif B.doorOf[j] or B.roomOf[j] or not (m.walk(j) or (m.low and m.low(j))) then
							break -- a wall, a door, tall furniture or another room
						else
							view[j] = true
						end
					end
				end
			end
		end
	end

	return view
end

-- Spots outside room r to look in through its windows: { x, y, fx, fy } (facing in), each with ready spots
-- (one per side if there is one) outside the room's view: waiting there, nobody inside can see you.
local function roomWindows(B, r, view)
	local m, g, W = B.m, B.g, B.g.W
	local out = {}

	for _, i in ipairs(r.tiles) do
		for _, d in ipairs({ { 1, 0 }, { -1, 0 }, { 0, 1 }, { 0, -1 } }) do
			local w = i + d[1] + d[2] * W

			if m.window(w) then
				local o = w + d[1] + d[2] * W

				if m.window(o) then
					o = o + d[1] + d[2] * W -- a two-tile sill
				end

				local o2 = o + d[1] + d[2] * W
				-- right outside the glass if there's floor there, else one tile further out
				local spot = (m.walk(o) and not B.roomOf[o]) and o or ((m.walk(o2) and not B.roomOf[o2]) and o2 or nil)

				if spot then
					local x, y = g.centre(spot)
					local dup = false

					for _, s in ipairs(out) do
						if (s.x - x) ^ 2 + (s.y - y) ^ 2 < WIN_SPACING ^ 2 then
							dup = true
						end
					end

					if not dup then
						-- ready spots: the nearest unseen outdoor tile on each side of the window (tight to the wall)
						local ux, uy = d[2], -d[1]
						local ready = {}

						for _, side in ipairs({ 1, -1 }) do
							local best, bd

							for oy = -7, 7 do
								for ox = -7, 7 do
									local qx, qy = x + ox * 16, y + oy * 16
									local qi = g.index(qx, qy)
									local lat = (qx - x) * ux + (qy - y) * uy

									-- the same outside area as the window (not the yard behind a fence, not another house)
									if lat * side > 8 and m.walk(qi) and not B.roomOf[qi] and not B.doorOf[qi] and not view[qi]
										and B.areaOf[qi] == B.areaOf[spot] then
										local dd = (qx - x) ^ 2 + (qy - y) ^ 2
										local hug = not m.walk(qi + 1) or not m.walk(qi - 1) or not m.walk(qi + W) or not m.walk(qi - W)

										-- close to the window and tight against a wall (out of sight, not out in the open)
										if dd <= 48 ^ 2 and hug and (not bd or dd < bd) then
											best, bd = { x = qx, y = qy }, dd
										end
									end
								end
							end

							ready[#ready + 1] = best
						end

						out[#out + 1] = { x = x, y = y, fx = -d[1], fy = -d[2], ready = ready,
							rx = ready[1] and ready[1].x or x, ry = ready[1] and ready[1].y or y }
					end
				end
			end
		end
	end

	return out
end

-- Hallway holds while a pair enters room `target` from room `from` through door e: spots in `from` near the door
-- (out of the doorway) and ONE fixed aim each, picked to keep the most of the not-yet-cleared building in sight
-- (uncleared rooms count most, cleared ones a little, the target none: the pair has it). Greedy, n holds.
local function hallwayHolds(B, b, from, target, e, cleared, open, n, avoid)
	local g = B.g
	local cand = {}

	for _, i in ipairs(from.tiles) do
		local x, y = g.centre(i)
		local d2 = (x - e.x) ^ 2 + (y - e.y) ^ 2

		-- not straight out from the door (e.tx/ty runs along the leaf: lat is the distance off the door's line)
		local offLine = math.abs((x - e.x) * e.tx + (y - e.y) * e.ty)

		if d2 < 120 ^ 2 and d2 > 30 ^ 2 and roomy(B, from, i) and offLine >= FRONT_HALF then
			local ok = true

			for _, a in ipairs(avoid) do
				if (a.x - x) ^ 2 + (a.y - y) ^ 2 < 40 ^ 2 then -- room for the stacked pair
					ok = false
				end
			end

			if ok then
				cand[#cand + 1] = { x = x, y = y, d2 = d2 }
			end
		end
	end

	table.sort(cand, function(p, q)
		return p.d2 < q.d2
	end)

	local weight = {}

	for _, r in ipairs(b.rooms) do
		local w = r == target and 0 or cleared[r] and 0.5 or 2

		for _, i in ipairs(r.tiles) do
			weight[i] = w
		end
	end

	local covered, holds = {}, {}

	for _ = 1, n do
		local best, bs

		for k = 1, math.min(#cand, 36) do
			local c = cand[k]

			for step = 0, 11 do
				local a = step * math.pi / 6
				local seen = H.visible(B, c.x, c.y, a, FOV, SIGHT, open)
				local s = 0

				for i in pairs(seen) do
					if not covered[i] then
						s = s + (weight[i] or 0)
					end
				end

				if not bs or s > bs then
					best, bs = { x = c.x, y = c.y, fx = math.cos(a), fy = math.sin(a), seen = seen }, s
				end
			end
		end

		if not best or bs <= 0 then
			break
		end

		for i in pairs(best.seen) do
			covered[i] = true
		end

		holds[#holds + 1] = { x = best.x, y = best.y, fx = best.fx, fy = best.fy, score = bs }

		for k = #cand, 1, -1 do
			if (cand[k].x - best.x) ^ 2 + (cand[k].y - best.y) ^ 2 < 26 ^ 2 then
				table.remove(cand, k)
			end
		end
	end

	return holds
end

-- team: { { id, x, y, gun = "RIFLE" | "SMG" | "SHOTGUN" | "HANDGUN" } }
function H.plan(B, b, team, px, py, doorId)
	local m, g = B.m, B.g
	local tx, ty = 0, 0

	for _, t in ipairs(team) do
		tx, ty = tx + t.x / #team, ty + t.y / #team
	end

	local en, bd

	for _, e in ipairs(b.entrances) do
		local d = (e.ox - tx) ^ 2 + (e.oy - ty) ^ 2

		if e.door.id == doorId then
			d = -1 -- (the cordon's door)
		end

		if not bd or d < bd then
			en, bd = e, d
		end
	end

	local c = en.door
	local nx, ny = en.ox - c.x, en.oy - c.y
	local nl = math.sqrt(nx * nx + ny * ny)

	nx, ny = nx / nl, ny / nl

	-- roles by walk to the entrance (Tim 2026-11-27: the near men stack, nobody waits for a far man to reach the door
	-- while a near one idles on a hold): farthest -> window team, next -> holders, the nearest stack in order.
	-- Guns only break near-ties (ROLE_SLACK px): rifle / SMG hold, shotguns lead the entry.
	for _, t in ipairs(team) do
		t.walk = t.dist and t.dist(en.ox, en.oy) or math.sqrt((t.x - en.ox) ^ 2 + (t.y - en.oy) ^ 2) * 1.5
	end

	local holdGun = { RIFLE = 1, SMG = 1 }
	local rest = {}

	for _, t in ipairs(team) do
		rest[#rest + 1] = t
	end

	-- takes the man with the largest key off rest
	local function takeFar(key)
		table.sort(rest, function(a, z)
			return key(a) > key(z)
		end)

		return table.remove(rest, 1)
	end

	local windowTeam = {}

	-- more than 4 answered: a pair checks through the windows from outside, room by room with the entry team
	if #team > 4 then
		for _ = 1, 2 do
			windowTeam[#windowTeam + 1] = takeFar(function(t)
				return t.walk
			end)
		end
	end

	local nHold = #team >= 3 and math.max(1, math.floor(#team / 4)) or 0
	local holders = {}

	for _ = 1, nHold do
		holders[#holders + 1] = takeFar(function(t)
			return t.walk + (holdGun[t.gun] and ROLE_SLACK or 0)
		end)
	end

	local entry = rest

	table.sort(entry, function(a, z)
		return a.walk - (a.gun == "SHOTGUN" and ROLE_SLACK or 0) < z.walk - (z.gun == "SHOTGUN" and ROLE_SLACK or 0)
	end)

	-- where the building's rooms can see out through their windows: nobody waits there before it's cleared
	local seenFrom = {}

	for _, r in ipairs(b.rooms) do
		for i in pairs(roomView(B, r)) do
			seenFrom[i] = true
		end
	end

	-- nobody waits straight out from the door they're going to open: whoever is behind it fires down that line
	local function inFront(x, y)
		local along = (x - c.x) * nx + (y - c.y) * ny
		local lat = math.abs((x - c.x) * -ny + (y - c.y) * nx)

		return along > -8 and along < FRONT_LEN and lat < FRONT_HALF
	end

	-- a stack spot is backed by the door's own wall (not past the corner, out in the open)
	local function walled(x, y)
		local function ours(j)
			return B.roomOf[j] ~= nil and B.roomOf[j].building == b
		end

		-- the wall right behind the spot, with this building's rooms behind that wall (1-2 tiles thick)
		local j1 = g.index(x - nx * (STACK_OUT + 10), y - ny * (STACK_OUT + 10))

		if ours(j1) then
			return true
		end

		if m.walk(j1) then
			return false
		end

		for _, back in ipairs({ 26, 42 }) do
			if ours(g.index(x - nx * (STACK_OUT + back), y - ny * (STACK_OUT + back))) then
				return true
			end
		end

		return false
	end

	local outsideOk = function(x, y)
		local i = g.index(x, y)

		return m.walk(i) and not B.roomOf[i] and not B.doorOf[i] and not nearWindow(b, x, y) and not seenFrom[i]
			and not inFront(x, y) and walled(x, y) and los(g, m, x, y, en.ox, en.oy, B.doorOf)
	end
	local spots = stackSpots(c.x, c.y, nx, ny, #entry, outsideOk)
	local stack = {}
	local first = spots[1]

	if not first then -- no wall to stack on: beside the door anyway, never in front of it
		for _, sd in ipairs({ 1, -1 }) do
			local x, y = c.x + nx * STACK_OUT - ny * sd * (FRONT_HALF + 16), c.y + ny * STACK_OUT + nx * sd * (FRONT_HALF + 16)

			if not first and m.walk(g.index(x, y)) then
				first = { x = x, y = y, fx = ny * sd, fy = -nx * sd }
			end
		end

		first = first or { x = c.x + nx * STACK_OUT - ny * (FRONT_HALF + 16), y = c.y + ny * STACK_OUT + nx * (FRONT_HALF + 16), fx = ny, fy = -nx }
	end

	-- more goons than wall: a second row straight out behind the first spot (never two on one spot)
	for j = 1, #entry - #spots do
		local x, y = first.x + nx * STACK_GAP * j, first.y + ny * STACK_GAP * j

		if not m.walk(g.index(x, y)) then
			break
		end

		spots[#spots + 1] = { x = x, y = y, fx = first.fx, fy = first.fy }
	end

	for k, t in ipairs(entry) do
		local s = spots[k] or { x = first.x + nx * STACK_GAP * k, y = first.y + ny * STACK_GAP * k, fx = first.fx, fy = first.fy }

		stack[#stack + 1] = { who = t.id, n = k, x = s.x, y = s.y, fx = s.fx, fy = s.fy }
	end

	local hold, ux, uy = {}, -ny, nx

	for k, t in ipairs(holders) do
		for pass = 1, 2 do -- out of every room's view if possible, else anywhere with a line to the door
		for dist = HOLD_NEAR, HOLD_FAR, 20 do
			local found

			for _, lat in ipairs({ 56, -56, 88, -88, 120, -120 }) do -- at an angle, never straight out from the door
				local x = c.x + nx * dist + ux * lat * (k == 1 and 1 or -1)
				local y = c.y + ny * dist + uy * lat * (k == 1 and 1 or -1)
				local i = g.index(x, y)

				if m.walk(i) and not B.roomOf[i] and not nearWindow(b, x, y) and (pass == 2 or not seenFrom[i]) and not inFront(x, y)
					and los(g, m, x, y, c.x, c.y, B.doorOf) then
					found = { x = x, y = y }
					break
				end
			end

			if found then
				hold[#hold + 1] = { who = t.id, x = found.x, y = found.y, aimX = c.x, aimY = c.y }
				break
			end
		end

		if hold[#hold] and hold[#hold].who == t.id then
			break
		end
		end
	end

	-- the holders' spots were made side by side in team order: whoever stands on the other side would cross the
	-- other man's way (Tim: no further man walking through a closer one). Swap when that's the shorter total walk.
	if #hold == 2 then
		local pos = {}

		for _, t in ipairs(holders) do
			pos[t.id] = t
		end

		local a, b = hold[1], hold[2]
		local pa, pb = pos[a.who], pos[b.who]

		if pa and pb then
			local function d(p, h)
				return math.sqrt((p.x - h.x) ^ 2 + (p.y - h.y) ^ 2)
			end

			if d(pa, b) + d(pb, a) < d(pa, a) + d(pb, b) then
				a.who, b.who = b.who, a.who
			end
		end
	end

	-- rooms in order from the entrance; each entered from the hallway (Tim): of the cleared rooms next to it, the one
	-- with the most doors (the hall), never through a side room. Each with its door, stack spots, points of domination.
	local degree, at = {}, {}

	for _, l in ipairs(b.links) do
		degree[l.a] = (degree[l.a] or 0) + 1
		degree[l.b] = (degree[l.b] or 0) + 1
	end

	for _, e in ipairs(b.entrances) do
		degree[e.room] = (degree[e.room] or 0) + 1
	end

	local rooms, seen = {}, { [en.room] = true }
	local queue = { { room = en.room, door = c, dx = -nx, dy = -ny, from = nil } }
	local cleared, open = {}, { [c.id] = true } -- doors the push opens stay open

	while #queue > 0 do
		local q = table.remove(queue, 1)

		at[q.room] = #rooms + 1
		local dom, mx, my = domination(B, q.room, q.door.x, q.door.y, q.dx, q.dy)
		local near = {}

		if q.from then
			local from = q.from

			near = stackSpots(q.door.x, q.door.y, -q.dx, -q.dy, 4, function(x, y)
				local i = g.index(x, y)

				return B.roomOf[i] == from and not B.doorOf[i] and roomy(B, from, i) -- room for a body, not against a wall
			end, true)
		end

		local holds = {}
		local view = roomView(B, q.room)

		if q.from then
			open[q.door.id] = true
			holds = hallwayHolds(B, b, q.from, q.room, q.door, cleared, open, 2, { near[1], near[2] })
		end

		rooms[#rooms + 1] = { room = q.room.id, from = q.from and q.from.id or nil, door = q.door.id, dx = q.door.x, dy = q.door.y, inX = q.dx, inY = q.dy,
			dom = dom, stack = near, cx = mx, cy = my, tiles = #q.room.tiles, holds = holds, small = #q.room.tiles < SMALL_TILES,
			windows = roomWindows(B, q.room, view), view = (function()
				local l = {}

				for i in pairs(view) do
					l[#l + 1] = i
				end

				return l
			end)() }
		cleared[q.room] = true

		-- next: a room next to the cleared ones, entered from its best cleared neighbour (most doors = the hall;
		-- ties: the one cleared first)
		local best, bscore

		for _, l in ipairs(b.links) do
			for _, pair in ipairs({ { l.a, l.b }, { l.b, l.a } }) do
				local from, to = pair[1], pair[2]

				if at[from] and not seen[to] then
					local score = (degree[from] or 0) * 1000 - at[from]

					if not bscore or score > bscore then
						best, bscore = { l = l, from = from, to = to }, score
					end
				end
			end
		end

		if best then
			seen[best.to] = true

			local e = best.l.e
			local s

			-- which side of the door is the new room (probe past the door's own tiles, like the building finder)
			for _, off in ipairs({ 14, 22, 30 }) do
				if not s then
					if B.roomOf[g.index(e.x + e.nx * off, e.y + e.ny * off)] == best.to then
						s = 1
					elseif B.roomOf[g.index(e.x - e.nx * off, e.y - e.ny * off)] == best.to then
						s = -1
					end
				end
			end

			s = s or 1

			queue[#queue + 1] = { room = best.to, door = e, dx = e.nx * s, dy = e.ny * s, from = best.from }
		end
	end

	return { building = b.id, entrance = { x = c.x, y = c.y, ox = en.ox, oy = en.oy, door = c.id },
		stack = stack, hold = hold, rooms = rooms, windowTeam = (function()
			local ids = {}

			for _, t in ipairs(windowTeam) do
				ids[#ids + 1] = t.id
			end

			return ids
		end)(), playerX = px, playerY = py }
end


-- ---------------------------------------------------------------------------------------------- the cordon (Tim 2026-11-25)
-- Who goes where around the building before anyone goes in. Windows are scored by the building floor they see that
-- no picked window sees yet (greedy: several windows into one room count only what they add); windows are picked
-- while they add at least MIN_GAIN of the floor; the door gets at least DOOR_MIN goons plus everyone not needed at a
-- window. Goons are matched to posts by walking distance, shortest pair first (a post gets its nearest goon unless he
-- has a nearer post already).
local DOOR_MIN = 3
local MIN_GAIN, MIN_GAIN_TILES = 0.02, 4 -- a window must add this share of the floor (or this many tiles) to get a goon
local MAX_WALK = 1600 -- px: a window whose goon would walk further is dropped (he goes to the door)
local POST_OUT = 28 -- px outside the glass
local WIN_FOV, WIN_RANGE = math.rad(100), 340

-- one post per window (touching glass tiles = one window): just outside it, facing in, with the floor it sees
function H.windowPosts(B, b)
	local g, m, W = B.g, B.m, B.g.W
	local mine, glass = {}, {}

	for _, r in ipairs(b.rooms) do
		mine[r] = true
	end

	for _, w in ipairs(b.windows) do
		glass[g.index(w.x, w.y)] = true
	end

	local seen, posts = {}, {}

	for i in pairs(glass) do
		if not seen[i] then
			local grp, q = {}, { i }

			seen[i] = true

			while #q > 0 do
				local c = table.remove(q)

				grp[#grp + 1] = c

				for _, n in ipairs({ c + 1, c - 1, c + W, c - W }) do
					if glass[n] and not seen[n] then
						seen[n] = true
						q[#q + 1] = n
					end
				end
			end

			local cx, cy = 0, 0

			for _, c in ipairs(grp) do
				local x, y = g.centre(c)

				cx, cy = cx + x / #grp, cy + y / #grp
			end

			-- outward: from the room tiles next to the glass towards the outdoor ones
			local ox, oy, no, ix, iy, ni = 0, 0, 0, 0, 0, 0
			local inRoom, best = {}, nil -- the room this window is in (Tim: peek when THAT room's door opens)

			for _, c in ipairs(grp) do
				for _, nb in ipairs({ c + 1, c - 1, c + W, c - W }) do
					if not glass[nb] and m.walk(nb) then
						local x, y = g.centre(nb)

						if mine[B.roomOf[nb] or false] then
							ix, iy, ni = ix + x, iy + y, ni + 1
							inRoom[B.roomOf[nb]] = (inRoom[B.roomOf[nb]] or 0) + 1
							if not best or inRoom[B.roomOf[nb]] > inRoom[best] then best = B.roomOf[nb] end
						elseif not B.roomOf[nb] then
							ox, oy, no = ox + x, oy + y, no + 1
						end
					end
				end
			end

			if no > 0 and ni > 0 then
				local nx, ny = ox / no - ix / ni, oy / no - iy / ni
				local l = math.sqrt(nx * nx + ny * ny)

				nx, ny = nx / l, ny / l

				local px, py = cx + nx * POST_OUT, cy + ny * POST_OUT
				local pi = g.index(px, py)

				if m.walk(pi) and not B.roomOf[pi] then
					local cover, n = {}, 0

					for t in pairs(H.visible(B, px, py, math.atan2(-ny, -nx), WIN_FOV, WIN_RANGE)) do
						if mine[B.roomOf[t] or false] then
							cover[t] = true
							n = n + 1
						end
					end

					posts[#posts + 1] = { kind = "window", x = px, y = py, wx = cx, wy = cy, fx = -nx, fy = -ny, cover = cover, n = n, room = best,
						hw = #grp * g.T / 2 }
				end
			end
		end
	end

	return posts
end

-- team: { {id, x, y} }; dist(k, x, y): walking distance of team[k] to a point (the game's paths in game).
-- Returns { door = entrance, posts = { picked posts with .count and .who = {ids} }, windows = all window posts,
--   floor = building tiles, covered = tiles the picked windows see }
function H.cordon(B, b, team, dist)
	-- the door: the entrance nearest the team (straight line from their middle)
	local mx, my = 0, 0

	for _, t in ipairs(team) do
		mx, my = mx + t.x / #team, my + t.y / #team
	end

	local door, bd

	for _, en in ipairs(b.entrances) do
		local d = (en.ox - mx) ^ 2 + (en.oy - my) ^ 2

		if not bd or d < bd then
			door, bd = en, d
		end
	end

	local floor = b.tiles
	local wins = H.windowPosts(B, b)
	local slots = #team - math.min(#team, DOOR_MIN)
	local covered, picked = {}, {}

	while slots > 0 do
		local best, bg

		for _, w in ipairs(wins) do
			if not w.picked then
				local gain = 0

				for t in pairs(w.cover) do
					if not covered[t] then
						gain = gain + 1
					end
				end

				w.gain = gain

				if not bg or gain > bg then
					best, bg = w, gain
				end
			end
		end

		if not best or bg < math.min(MIN_GAIN * floor, MIN_GAIN_TILES) then
			break
		end

		best.picked, best.count, best.who = true, 1, {}
		best.added = bg

		for t in pairs(best.cover) do
			covered[t] = true
		end

		picked[#picked + 1] = best
		slots = slots - 1
	end

	local dfx, dfy = door.ix - door.ox, door.iy - door.oy
	local dl = math.max(1e-6, math.sqrt(dfx * dfx + dfy * dfy))
	local doorPost = { kind = "door", x = door.ox, y = door.oy, wx = door.door.x, wy = door.door.y, count = #team - #picked, who = {},
		fx = dfx / dl, fy = dfy / dl, hw = door.door.width and door.door.width / 2 or 24, doorId = door.door.id }
	local posts = { doorPost }

	for _, w in ipairs(picked) do
		posts[#posts + 1] = w
	end

	-- windows first (Tim: focus on the windows): shortest goon-window pairs first, a window gets its nearest goon
	-- unless he already has a nearer window; then the door takes everyone left (at least DOOR_MIN: only #team -
	-- DOOR_MIN windows can be picked)
	local taken = {}

	local function match(list)
		local pairs_ = {}

		for k = 1, #team do
			if not taken[k] then
				for _, p in ipairs(list) do
					pairs_[#pairs_ + 1] = { k = k, p = p, d = dist(k, p.x, p.y) }
				end
			end
		end

		table.sort(pairs_, function(u, v)
			return u.d < v.d
		end)

		for _, pr in ipairs(pairs_) do
			if not taken[pr.k] and #pr.p.who < pr.p.count then
				taken[pr.k] = true
				pr.p.who[#pr.p.who + 1] = { id = team[pr.k].id, k = pr.k, d = pr.d, x = team[pr.k].x, y = team[pr.k].y }
			end
		end
	end

	local winPosts = {}

	for i = 2, #posts do
		winPosts[#winPosts + 1] = posts[i]
	end

	match(winPosts)

	-- (cheapest pairs first can still cross: swap two window men when that's the shorter total walk)
	for _ = 1, 10 do
		local changed = false

		for i = 1, #winPosts do
			for j = i + 1, #winPosts do
				local wi, wj = winPosts[i].who[1], winPosts[j].who[1]

				if wi and wj and #winPosts[i].who == 1 and #winPosts[j].who == 1 then
					local pi, pj = winPosts[i], winPosts[j]

					if dist(wi.k, pj.x, pj.y) + dist(wj.k, pi.x, pi.y) < wi.d + wj.d - 1 then
						local ni = { id = wj.id, k = wj.k, x = wj.x, y = wj.y, d = dist(wj.k, pi.x, pi.y) }
						local nj = { id = wi.id, k = wi.k, x = wi.x, y = wi.y, d = dist(wi.k, pj.x, pj.y) }

						pi.who[1], pj.who[1], changed = ni, nj, true
					end
				end
			end
		end

		if not changed then
			break
		end
	end

	match({ doorPost })

	-- a window whose goon is too far away (a walk out of a maze): dropped, the goon goes to the door instead
	for pidx = #posts, 2, -1 do
		local p = posts[pidx]

		if p.who[1] and p.who[1].d > MAX_WALK then
			doorPost.who[#doorPost.who + 1] = p.who[1]
			doorPost.count = doorPost.count + 1
			p.picked = false
			table.remove(posts, pidx)

			for t in pairs(p.cover) do
				covered[t] = nil
			end

			for _, q in ipairs(posts) do
				if q.kind == "window" then
					for t in pairs(q.cover) do
						covered[t] = true
					end
				end
			end
		end
	end

	local nc = 0

	for _ in pairs(covered) do
		nc = nc + 1
	end

	return { door = door, posts = posts, windows = wins, floor = floor, covered = nc }
end


-- ------------------------------------------------------------------------------------------ waiting spots (Tim 2026-11-25)
-- Where the cordon waits outside: never in view of any opening of the building (a goon just inside a window or the
-- breached door would see him: the game's sight rule, windows and low stuff see-through), next to cover or the
-- building's wall where possible, close to its own opening. One spot per goon of each post, SPOT_GAP apart.
local SPOT_R = 240 -- px walk from a post's outside point to look for spots
local SPOT_GAP = 36 -- px between spots (bodies are 24)
local CHAIN = 56 -- px: a group's next spot within this of the one before
local DOOR_SEEN = 0.25 -- in view only through a (shut) door: counts this much yellow
local SPOT_COVER = 120 -- px a spot scores as nearer when it touches cover or the wall (Tim: cover beats a bare spot near the window)
H.SPOT_EXTRA = 3 -- candidates per goon a post needs (Tim: generate spares, score them later)
H.SPOT_MIN = 6 -- and at least this many per post (a window's 3 nearest missed good cover a bit further out)
-- final score (lower = better, Tim 2026-11-25): walk to the opening + yellow crossed on the way in - covered shoulders
H.SPOT_W = { dist = 1, yellow = 2, shoulder = 60, seen = 200 } -- seen: standing in view (x its weight)

-- seen from inside through an opening: a goon standing 3-7 tiles in, near the middle of the opening (EYE_IN px deep,
-- EYE_SPREAD of the half-width to the sides). Shallower or wider eyes = a wider no-go arc outside (Tim: too wide at
-- 24 px / 0.8).
local EYE_IN, EYE_SPREAD = { 48, 80, 112 }, 0.4

local function eyes(B, post)
	local out, tx, ty = {}, -post.fy, post.fx

	for _, d in ipairs(EYE_IN) do
		for _, f in ipairs({ -1, 0, 1 }) do
			local x, y = post.wx + post.fx * d + tx * post.hw * EYE_SPREAD * f, post.wy + post.fy * d + ty * post.hw * EYE_SPREAD * f

			if B.roomOf[B.g.index(x, y)] then
				out[#out + 1] = { x, y }
			end
		end
	end

	return out
end

local function sees(B, ax, ay, bx, by, open)
	local d = math.sqrt((bx - ax) ^ 2 + (by - ay) ^ 2)
	local n = math.max(1, math.ceil(d / 8))
	local last

	for k = 1, n - 1 do
		local i = B.g.index(ax + (bx - ax) * k / n, ay + (by - ay) * k / n)

		if i ~= last then
			last = i

			if opaque(B, i, open) then
				return false
			end
		end
	end

	return true
end

-- cordon: H.cordon's result. Returns { [post] = { {x, y, cover, score, dist, yellow, shoulders, seen, best} } } (count * SPOT_EXTRA spots, best
-- score first; best = among the post's count best) and the exposed tiles { [tile] = weight (1 or DOOR_SEEN) }.
function H.waitSpots(B, b, cordon)
	local g, m, W = B.g, B.m, B.g.W

	-- every opening of the building watches: all window spots and every entrance
	local watchers = {}

	for _, w in ipairs(cordon.windows) do
		watchers[#watchers + 1] = w
	end

	for _, en in ipairs(b.entrances) do
		local fx, fy = en.ix - en.ox, en.iy - en.oy
		local l = math.max(1e-6, math.sqrt(fx * fx + fy * fy))

		watchers[#watchers + 1] = { wx = en.door.x, wy = en.door.y, fx = fx / l, fy = fy / l, hw = en.door.width and en.door.width / 2 or 24 }
	end

	local eyeList = {}

	for _, w in ipairs(watchers) do
		for _, e in ipairs(eyes(B, w)) do
			e.w = w
			eyeList[#eyeList + 1] = e
		end
	end

	local function free(i)
		return m.walk(i) and not B.roomOf[i] and not B.doorOf[i]
	end

	local function blocker(i)
		return not m.walk(i) and not (m.void and m.void(i))
	end

	-- in view, as a weight: 1 = seen with every door shut (through glass, an open front), DOOR_SEEN = only seen
	-- through a door (shut while the team waits: Tim, a door counts 25%), 0 = hidden
	local closed, allOpen = {}, setmetatable({}, { __index = function() return true end })
	local exposed, verdict, seenBy = {}, {}, {}

	local function isExposed(i)
		if verdict[i] == nil then
			local x, y = g.centre(i)
			local v = 0

			local by

			for _, e in ipairs(eyeList) do
				if (e[1] - x) ^ 2 + (e[2] - y) ^ 2 < 520 ^ 2 then
					if sees(B, e[1], e[2], x, y, closed) then
						v, by = 1, e.w

						break
					elseif v == 0 and sees(B, e[1], e[2], x, y, allOpen) then
						v, by = DOOR_SEEN, e.w
					end
				end
			end

			verdict[i] = v

			if v > 0 then
				exposed[i], seenBy[i] = v, by
			end
		end

		return verdict[i]
	end

	local taken, result = {}, {}

	local function clear(x, y)
		for _, t in ipairs(taken) do
			if (t[1] - x) ^ 2 + (t[2] - y) ^ 2 < SPOT_GAP ^ 2 then
				return false
			end
		end

		return true
	end

	-- windows first (one goon each, they're the thin posts), then the door group
	local order = {}

	for _, p in ipairs(cordon.posts) do
		if p.kind == "window" then
			order[#order + 1] = p
		end
	end

	for _, p in ipairs(cordon.posts) do
		if p.kind == "door" then
			order[#order + 1] = p
		end
	end

	for _, p in ipairs(order) do
		local need = math.max(H.SPOT_MIN, (p.count or 1) * H.SPOT_EXTRA)
		local got, before = {}, #taken

		-- not enough hidden ground near the opening: look further out (up to 3x), until the post has all its candidates
		for reach = SPOT_R, SPOT_R * 3, SPOT_R do
			for k = #taken, before + 1, -1 do
				taken[k] = nil -- the spots of a pass that came up short go back
			end

			-- walking distance from the post's outside point (a flood over outdoor floor): a spot across a hedge or a wall
			-- is near in a straight line but a long walk
			local cands = {}
			local s0 = g.index(p.x, p.y)
			local dist, queue, head = { [s0] = 0 }, { s0 }, 1

			while head <= #queue do
				local i = queue[head]

				head = head + 1

				local x, y = g.centre(i)
				local d = dist[i]

				if d >= 20 and isExposed(i) < 1 then
					local cover = false

					for _, n in ipairs({ i + 1, i - 1, i + W, i - W }) do
						if blocker(n) then
							cover = true
						end
					end

					cands[#cands + 1] = { x = x, y = y, cover = cover, dist = d, score = d - (cover and SPOT_COVER or 0) }
				end

				for _, n in ipairs({ i + 1, i - 1, i + W, i - W }) do
					if dist[n] == nil and free(n) and d + g.T <= reach then
						dist[n] = d + g.T
						queue[#queue + 1] = n
					end
				end
			end

			table.sort(cands, function(u, v)
				return u.score < v.score
			end)

			got = {}

			for _, c in ipairs(cands) do
				if #got >= need then
					break
				end

				if clear(c.x, c.y) then
					got[#got + 1] = c
					taken[#taken + 1] = { c.x, c.y }
				end
			end

			if #got >= need then
				break
			end
		end

		-- the walk in: shortest route from the post's goons (a flood from where they stand, through any floor but this
		-- building's rooms), and how much of it is in view of an opening
		local srcs, par = {}, {}
		local q, h = {}, 1

		for _, wgo in ipairs(p.who or {}) do
			if wgo.x then
				local si = g.index(wgo.x, wgo.y)

				if par[si] == nil then
					par[si] = false
					q[#q + 1] = si
				end
			end
		end

		local want, left = {}, 0

		for _, c in ipairs(got) do
			local ci = g.index(c.x, c.y)

			if not want[ci] then
				want[ci] = true
				left = left + 1
			end
		end

		local function passable(i)
			local r = B.roomOf[i]

			return (m.walk(i) or B.doorOf[i] ~= nil) and not (r and r.building == b)
		end

		while h <= #q and left > 0 do
			local i = q[h]

			h = h + 1

			if want[i] then
				want[i] = nil
				left = left - 1
			end

			for _, n in ipairs({ i + 1, i - 1, i + W, i - W }) do
				if par[n] == nil and passable(n) then
					par[n] = i
					q[#q + 1] = n
				end
			end
		end

		for _, c in ipairs(got) do
			local i, yellow = g.index(c.x, c.y), 0

			if #q == 0 or par[i] == nil then
				yellow = nil -- no goons on this post (or no way there): not scored on the walk in
			else
				while i do
					yellow = yellow + g.T * isExposed(i)

					i = par[i]
				end
			end

			-- shoulders: solid tiles beside the spot, square to the line towards the opening
			local fx, fy = p.wx - c.x, p.wy - c.y
			local fl = math.max(1e-6, math.sqrt(fx * fx + fy * fy))

			fx, fy = fx / fl, fy / fl

			local sh = 0

			for _, side in ipairs({ -1, 1 }) do
				local sx, sy = -fy * side, fx * side

				for _, o in ipairs({ { 16, 0 }, { 16, 10 }, { 24, 0 } }) do
					if blocker(g.index(c.x + sx * o[1] + fx * o[2], c.y + sy * o[1] + fy * o[2])) then
						sh = sh + 1

						break
					end
				end
			end

			c.yellow, c.shoulders, c.seen = yellow, sh, isExposed(g.index(c.x, c.y))
			c.score = H.SPOT_W.dist * c.dist + H.SPOT_W.yellow * (yellow or 0) - H.SPOT_W.shoulder * sh + H.SPOT_W.seen * c.seen
		end

		table.sort(got, function(u, v)
			return u.score < v.score
		end)

		-- only the spots the post needs (the spares were for the scoring: Tim). A group (the door) lines up: after the
		-- best spot, each next one is the best within CHAIN px of the one before (Tim: #5 stands behind #4, not out in
		-- front where the rest have to pass him); none that close = the best one left.
		if (p.count or 1) > 1 then
			local chain, used = { got[1] }, { [got[1]] = true }

			while #chain < (p.count or 1) and #chain < #got do
				local last, pick = chain[#chain], nil

				for _, c in ipairs(got) do
					if not used[c] and (c.x - last.x) ^ 2 + (c.y - last.y) ^ 2 <= CHAIN ^ 2 then
						pick = c

						break
					end
				end

				if not pick then
					for _, c in ipairs(got) do
						if not used[c] then
							pick = c

							break
						end
					end
				end

				used[pick] = true
				chain[#chain + 1] = pick
			end

			for k, c in ipairs(chain) do
				c.chain = k
			end

			got = chain
		end

		for k = #got, (p.count or 1) + 1, -1 do
			got[k] = nil
		end

		for _, c in ipairs(got) do
			c.best = true
		end

		result[p] = got
	end

	-- seenBy: { [tile] = the opening (wx, wy) that sees it }; isExposed: the weight of any tile, on demand
	return result, exposed, seenBy, isExposed
end


-- ------------------------------------------------------------------------------------------- moving in (Tim 2026-11-25)
-- Who takes which waiting spot, and when he sets off. In each post the goon nearest the opening (time to walk there)
-- takes the spot nearest the opening, the next the next (Tim). Then, nearest goon first, each gets the shortest start
-- delay (MOVE_DELAY steps) that keeps him clear of those before him: a clash = a moment two goons are closer than a
-- body (paths on their timing, a goon standing at his spot after arriving).
-- pathOf(id, x, y, sx, sy) -> { x1, y1, x2, y2, ... } from his position to the spot (the game's path); speedAt(x, y) ->
-- px/s there (Tim: run out of view, walk in the yellow).
-- Returns { { id, post, spot, path, len, delay, arrive } } in setting-off order.
local MOVE_SPEED, MOVE_NEAR, MOVE_DT = 160, 26, 0.1 -- px/s, px apart counts as a clash, s between checks
local MOVE_DELAY, MOVE_DELAY_MAX, MOVE_ROUNDS = 0.25, 6, 4

local function polyLen(pts)
	local l = 0

	for k = 3, #pts, 2 do
		l = l + math.sqrt((pts[k] - pts[k - 2]) ^ 2 + (pts[k + 1] - pts[k - 1]) ^ 2)
	end

	return l
end

-- seconds to reach each point of a path (speedAt(x, y): px/s on that stretch; run out of view, walk in it)
local function timing(pts, speedAt)
	local ts = { 0 }

	for k = 3, #pts, 2 do
		local seg = math.sqrt((pts[k] - pts[k - 2]) ^ 2 + (pts[k + 1] - pts[k - 1]) ^ 2)
		local v = speedAt and speedAt((pts[k] + pts[k - 2]) / 2, (pts[k + 1] + pts[k - 1]) / 2) or MOVE_SPEED

		ts[#ts + 1] = ts[#ts] + seg / v
	end

	return ts
end

-- where a goon on this path is at time t (delay first, then along the path on its timing, then standing at the end)
local function posAt(pts, ts, delay, t)
	local u = t - delay

	if u <= 0 then
		return pts[1], pts[2]
	end

	for k = 2, #ts do
		if u <= ts[k] then
			local f = (ts[k] > ts[k - 1]) and (u - ts[k - 1]) / (ts[k] - ts[k - 1]) or 1
			local j = 2 * k - 1

			return pts[j - 2] + (pts[j] - pts[j - 2]) * f, pts[j - 1] + (pts[j + 1] - pts[j - 1]) * f
		end
	end

	return pts[#pts - 1], pts[#pts]
end

local function clashes(a, b)
	local tEnd = math.max(a.delay + a.dur, b.delay + b.dur)
	local n = 0

	for t = 0, tEnd, MOVE_DT do
		-- two goons both standing (at their starts or their spots) don't clash: only when one of them moves
		local am = t > a.delay and t < a.delay + a.dur
		local bm = t > b.delay and t < b.delay + b.dur

		if am or bm then
			local ax, ay = posAt(a.path, a.ts, a.delay, t)
			local bx, by = posAt(b.path, b.ts, b.delay, t)

			if (ax - bx) ^ 2 + (ay - by) ^ 2 < MOVE_NEAR ^ 2 then
				n = n + 1
			end
		end
	end

	return n
end

function H.moveIn(cordon, spots, pathOf, speedAt)
	local planned = {}

	for _, p in ipairs(cordon.posts) do
		local who, sp = p.who or {}, spots[p] or {}
		local n = math.min(#who, #sp)

		if n > 0 then
			local paths = {}

			for a = 1, #who do
				paths[a] = {}

				for k = 1, #sp do
					local pts = pathOf(who[a].id, who[a].x, who[a].y, sp[k].x, sp[k].y)

					local ts = timing(pts, speedAt)

					paths[a][k] = { path = pts, len = polyLen(pts), ts = ts, dur = ts[#ts] }
				end
			end

			-- Tim: the goon nearest the opening gets the spot nearest the opening, the next one the next, and so on
			local byNear = {}

			for a = 1, #who do
				local pts = pathOf(who[a].id, who[a].x, who[a].y, p.x, p.y)

				byNear[a] = { a = a, t = timing(pts, speedAt) }
				byNear[a].t = byNear[a].t[#byNear[a].t]
			end

			table.sort(byNear, function(u, v)
				return u.t < v.t
			end)

			local spotOrder = {}

			for k = 1, #sp do
				spotOrder[k] = k
			end

			table.sort(spotOrder, function(u, v)
				if sp[u].chain and sp[v].chain then
					return sp[u].chain < sp[v].chain -- the line from the door outwards
				end

				return sp[u].dist < sp[v].dist
			end)

			local best = {}

			for r = 1, n do
				best[byNear[r].a] = spotOrder[r]
			end

			for a, k in pairs(best) do
				local pk = paths[a][k]

				planned[#planned + 1] = { id = who[a].id, post = p, spot = sp[k], path = pk.path, len = pk.len, ts = pk.ts, dur = pk.dur, delay = 0 }
			end
		end
	end

	-- release order: nearest first; each waits the least that keeps him clear of everyone released before him
	table.sort(planned, function(u, v)
		return u.dur < v.dur
	end)

	for k, m in ipairs(planned) do
		local bestD, bestN = 0, math.huge

		for d = 0, MOVE_DELAY_MAX, MOVE_DELAY do
			m.delay = d

			local n = 0

			for j = 1, k - 1 do
				n = n + clashes(m, planned[j])
			end

			if n < bestN then
				bestD, bestN = d, n
			end

			if n == 0 then
				break
			end
		end

		m.delay = bestD
	end

	-- a goon standing at his spot early blocks the ones still walking past it, and only HIS delay can fix that: a
	-- few rounds where everyone picks the delay that clashes least with all the others (ties: the shorter wait)
	for _ = 1, MOVE_ROUNDS do
		local changed = false

		for _, m in ipairs(planned) do
			local bestD, bestN = m.delay, math.huge

			for d = 0, MOVE_DELAY_MAX, MOVE_DELAY do
				m.delay = d

				local n = 0

				for _, o in ipairs(planned) do
					if o ~= m then
						n = n + clashes(m, o)
					end
				end

				if n < bestN then
					bestD, bestN = d, n
				end
			end

			changed = changed or bestD ~= m.delay
			m.delay = bestD
		end

		if not changed then
			break
		end
	end

	for _, m in ipairs(planned) do
		local n = 0

		for _, o in ipairs(planned) do
			if o ~= m then
				n = n + clashes(m, o)
			end
		end

		m.clash, m.arrive = n, m.delay + m.dur
	end

	table.sort(planned, function(u, v)
		return u.delay < v.delay or (u.delay == v.delay and u.dur < v.dur)
	end)

	return planned
end

return H
