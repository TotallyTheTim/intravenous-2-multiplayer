-- Gun Game: one ladder of 19 guns, the throwing knife, then the VP9 (Tim 2026-11-21: worse than a knife), the same for everyone, rolled by the host each match.
-- Every kill moves the killer one step up; a melee or knife death (and a suicide) moves the victim one step down.
-- The first kill with the last rung wins. Dead players come back after RESPAWN seconds at a spot only they see, close
-- to the others but out of their sight. Health comes back slowly once a player stops getting hit.
-- Loaded by main.lua; the shared locals come from pvp.S.

local pvp = PVP
local S = pvp.S
-- Ladder: TIERS in order, `n` random guns from each, then the knife. Inside a tier the dearest goes first (Showdown's
-- pvp.priceOf plus the attachments; optics ride along free). Tim's balance (2026-11-03): rifles, then SMGs with the
-- Glock 18 among them (always its small mag), shotguns, then the weak tier (the sniper, and any gun that rolled a
-- burst trigger: worse than the same gun on auto), pistols, the knife. FRAG_CHANCE of the matches swap one shotgun or
-- weak rung for a frag grenade (it comes back FRAG_REFILL seconds after it's gone; molotovs and other fire never).
local KNIFE = "throwing_knife"
local LAST = "vp9" -- the final rung, after the knife
local FRAG = "frag"
local FRAG_CHANCE = 0.4
local FRAG_REFILL = 2
local WEAK = 4 -- the tier burst rolls drop into
local TIERS = {
	{ n = 6, ids = { "ak47", "ak107", "an94", "ar15", "asval", "famas", "g36c", "hk417" } },
	{ n = 5, ids = { "mac10", "mini_uzi", "mp5", "mp5sd", "mp7", "scorpionevo3", "ump40", "glock18" } },
	{ n = 3, ids = { "auto5", "m1014", "remington_870", "saiga12k", "sawn_off_shotgun" } },
	{ n = 1, ids = { "r700" } },
	{ n = 4, ids = { "deagle", "glock20", "hs2000", "p320", "p89", "sf19", "sw457s", "usp", "mk4" } },
}
local BURST = { burst_trigger_group = true, burst_trigger_group_var2 = true, burst_trigger_group_var3 = true,
	doubleshot_trigger_group = true }
-- Per gun: `force` mods replace whatever their slot would roll; `ban` mods are never rolled.
local RULES = {
	glock18 = { force = { "smaller_magazine" }, ban = { burst_trigger_group_var2 = true } },
}
local RESPAWN = 3 -- seconds dead
local CAM_AFTER = 1 -- then the camera moves to the spawn spot for the rest
-- Spawns (tuning knobs): no living enemy and no one else's pending spawn may see the spot or be closer than MIN_DIST,
-- and preferably not from PEEK ahead of an enemy along its aim either (about to round a corner). Of those, lowest
-- cost wins: walking distance to the nearest enemy away from IDEAL (~2 corners on indoor maps), up to FRONT_COST for
-- sitting in an enemy's aim (FRONT degrees either side, fading out at FRONT_DIST), up to PAIR_COST for being much
-- closer to the nearest enemy than to the second one or for sitting on the line between them (no triangle). A random
-- one of the spots within BAND of the best is taken. The walk is a flood fill on a CELL grid from every enemy at
-- once, BFS_STEP cells a frame while the player waits, at most BFS_CAP cells. A picked spot is sent to everyone
-- ("pggr") and stays off limits for RES_TIME seconds.
local MIN_DIST = 300
local IDEAL = 700
local PEEK = 150
local FRONT = 50
local FRONT_DIST = 1200
local FRONT_COST = 400
local PAIR_DIST = 1600
local PAIR_COST = 300
local BAND = 120
local RES_TIME = 5
local BFS_STEP = 150
local BFS_CAP = 4000
local REGEN_DELAY = 5 -- seconds without damage
local REGEN_STEP = 5 -- health per second (one step a second: each one is an "hp" message)
local G = S.G
local T = S.T
local coop = S.coop
local layoutOf = S.layoutOf
local now = S.now
local up = S.up
local DRAW_WINDOW = S.DRAW_WINDOW
local roomAt = S.roomAt
local rayBlocked = S.rayBlocked
local rgbOf = S.rgbOf
local quadArt = S.quadArt
local CELL = S.CELL

local mode = { id = "gungame", label = "Gun Game", respawns = true, noDrop = true, lines = {
	"Every kill gives you the next gun. 19 guns, the knife, then the VP9.",
	"Respawns on. A knife or melee death sets you back one gun.",
} }

pvp.modes[#pvp.modes + 1] = mode
pvp.modes[mode.id] = mode
pvp.ggLv = {} -- netId -> step (1 = first gun); host-decided, everyone hears it in "pgg"

local function optic(m)
	return m:find("scope", 1, true) or m:find("reflex_sight", 1, true)
end

-- One gun: each attachment slot rolls one of its mods or nothing (half the time), RULES applied. Its worth is the
-- price plus the attachments, optics free.
local function dress(rnd, id, slots, priceOf, modPrice)
	local rule = RULES[id] or {}
	local forced, mods, price, burst = {}, {}, priceOf(id), false

	for _, m in ipairs(rule.force or {}) do
		forced[m] = true
	end

	for _, slot in ipairs(slots) do
		local pick

		for _, m in ipairs(slot) do
			if forced[m] then
				pick = m
			end
		end

		if not pick and rnd() < 0.5 then
			local ok = {}

			for _, m in ipairs(slot) do
				if not (rule.ban and rule.ban[m]) then
					ok[#ok + 1] = m
				end
			end

			pick = ok[math.min(#ok, math.floor(rnd() * #ok) + 1)]
		end

		if pick then
			mods[#mods + 1] = pick
			price = price + (optic(pick) and 0 or modPrice(pick))
			burst = burst or BURST[pick] or false
		end
	end

	return { id = id, mods = mods, price = price }, burst
end

-- pool: pvp.kitPool()'s shape (only its guns are used: base game, buyable). Returns the rungs, the knife then the VP9 last.
function pvp.ggLadder(rnd, pool, priceOf, modPrice)
	local have = {}

	for _, list in ipairs({ pool.primary or {}, pool.secondary or {} }) do
		for _, id in ipairs(list) do
			have[id] = true
		end
	end

	local tiers = {}
	-- Modded guns everyone has (pool.cat, see pvp.kitPool) join the tier of their weapon category.
	local CAT = weapons.CATEGORIES or {}
	local TIER_OF = { [CAT.RIFLE or -1] = 1, [CAT.SMG or -2] = 2, [CAT.SHOTGUN or -3] = 3, [CAT.HANDGUN or -4] = 5 }
	local extra = {}

	for id, cat in pairs(pool.cat or {}) do
		local t = have[id] and TIER_OF[cat]

		if t then
			extra[t] = extra[t] or {}
			table.insert(extra[t], id)
		end
	end

	for t, tier in ipairs(TIERS) do
		local left = {}

		for _, id in ipairs(tier.ids) do
			if have[id] then
				left[#left + 1] = id
			end
		end

		table.sort(extra[t] or {})

		for _, id in ipairs(extra[t] or {}) do
			left[#left + 1] = id
		end

		tiers[t] = tiers[t] or {}

		for _ = 1, math.min(tier.n, #left) do
			local id = table.remove(left, math.min(#left, math.floor(rnd() * #left) + 1))
			local it, burst = dress(rnd, id, pool.mods[id] or {}, priceOf, modPrice)
			local to = burst and t < WEAK and WEAK or t

			tiers[to] = tiers[to] or {}
			table.insert(tiers[to], it)
		end
	end

	-- The frag takes the place of a random shotgun or weak-tier gun (never the sniper), so the ladder keeps its length.
	if rnd() < FRAG_CHANCE then
		local spots = {}

		for _, t in ipairs({ 3, WEAK }) do
			for i, it in ipairs(tiers[t] or {}) do
				if it.id ~= "r700" then
					spots[#spots + 1] = { t, i }
				end
			end
		end

		local s = spots[math.min(#spots, math.floor(rnd() * #spots) + 1)]

		if s then
			table.remove(tiers[s[1]], s[2])
			table.insert(tiers[s[1]], { id = FRAG, mods = {}, price = -1 })
		end
	end

	local ladder = {}

	for t = 1, #TIERS do
		table.sort(tiers[t] or {}, function(a, b)
			return a.price > b.price
		end)

		for _, it in ipairs(tiers[t] or {}) do
			ladder[#ladder + 1] = it
		end
	end

	ladder[#ladder + 1] = { id = KNIFE, mods = {} }

	if have[LAST] then
		ladder[#ladder + 1] = (dress(rnd, LAST, pool.mods[LAST] or {}, priceOf, modPrice))
	end

	return ladder
end

do
	local pool = { primary = {}, secondary = {}, mods = { glock18 = { { "drum_magazine", "smaller_magazine" },
		{ "burst_trigger_group_var2" } }, mp5 = { { "doubleshot_trigger_group" } } } }

	for _, tier in ipairs(TIERS) do
		for _, id in ipairs(tier.ids) do
			table.insert(pool.primary, id)
		end
	end

	table.insert(pool.primary, LAST)

	local function price(id)
		return id == "r700" and 99999 or 1000
	end
	local seed = 11
	local frags = 0

	for _ = 1, 200 do
		local l = pvp.ggLadder(function()
			seed = (seed * 16807) % 2147483647

			return seed / 2147483647
		end, pool, price, function()
			return 100
		end)
		local seen, pos = {}, {}

		for i, it in ipairs(l) do
			assert(not seen[it.id], it.id)
			seen[it.id], pos[it.id] = true, i

			if it.id == "glock18" then
				-- always the small mag, never the burst
				assert(#it.mods >= 1 and it.mods[1] == "smaller_magazine" and not it.mods[2])
			end
		end

		frags = frags + (seen[FRAG] and 1 or 0)
		-- 21 rungs, the knife then the VP9 last; the sniper after every shotgun and before every pistol, however dear.
		assert(#l == 21 and l[#l].id == LAST and l[#l - 1].id == KNIFE and pos.r700)

		local lastShotgun, firstPistol = 0, #l

		for _, id in ipairs(TIERS[3].ids) do
			lastShotgun = math.max(lastShotgun, pos[id] or 0)
		end

		for _, id in ipairs(TIERS[5].ids) do
			firstPistol = math.min(firstPistol, pos[id] or #l)
		end

		assert(lastShotgun < pos.r700 and pos.r700 < firstPistol)

		-- an MP5 on a 2-round burst sits in the weak tier: after the shotguns, before the pistols
		if pos.mp5 and l[pos.mp5].mods[1] == "doubleshot_trigger_group" then
			assert(pos.mp5 > lastShotgun and pos.mp5 < firstPistol)
		end
	end

	assert(frags > 40 and frags < 120, frags)

	-- A modded gun everyone has: in its category's tier (a modded pistol never before the shotguns).
	if weapons.CATEGORIES and weapons.CATEGORIES.HANDGUN then
		pool.primary[#pool.primary + 1] = "test_modded_pistol"
		pool.cat = { test_modded_pistol = weapons.CATEGORIES.HANDGUN }

		local hits = 0

		for _ = 1, 100 do
			local l = pvp.ggLadder(function()
				seed = (seed * 16807) % 2147483647

				return seed / 2147483647
			end, pool, price, function()
				return 100
			end)

			for i, it in ipairs(l) do
				if it.id == "test_modded_pistol" then
					hits = hits + 1
					assert(i > 10 and i < #l - 1, i)
				end
			end

			assert(#l == 21)
		end

		assert(hits > 10, hits)
		pool.cat = nil
	end
end

local function modPrice(m)
	local d = weapons.registeredModsByID and weapons.registeredModsByID[m]

	return d and tonumber(d.price) or 0
end

local function newLadder()
	local ladder = pvp.ggLadder(math.random, pvp.kitPool(), pvp.priceOf, modPrice)
	local c = coop()

	if c then
		local names = {}

		for i, it in ipairs(ladder) do
			names[i] = it.id .. (#it.mods > 0 and ("[" .. table.concat(it.mods, ",") .. "]") or "") .. " " .. tostring(it.price)
		end

		c.log.info("pvp: gungame ladder " .. table.concat(names, " "))
	end

	return { gg = ladder }
end

-- Player n is on the knife rung.
local function onKnife(n, ladder)
	local it = ladder and ladder[math.min(pvp.ggLv[n] or 1, #ladder)]

	return it ~= nil and it.id == KNIFE
end

local function level(n)
	return pvp.ggLv[n] or 1
end

local function sendLevels()
	local c = coop()
	local list = {}

	for n, s in pairs(pvp.ggLv) do
		list[#list + 1] = { n, s }
	end

	c.net.session.send({ t = "pgg", lv = list }, true)
end

-- Host: a fresh ladder every match (the start, and after each win), everyone back on step 1.
function mode.rollKit()
	pvp.ggLv = {}

	return newLadder()
end

function mode.nextKit()
	pvp.kit = mode.rollKit()
	sendLevels()
end

-- This player's rung (weapons cleared first, full ammo).
local function arm(p)
	local ladder = pvp.kit and pvp.kit.gg
	local c = coop()
	local lv = level(c.net.session.myId())

	local it = ladder[math.min(lv, #ladder)]

	pvp.giveKit(p, { items = { it } })
	p.pvpGG = lv

	-- One frag at a time (the game gives 2): the next comes FRAG_REFILL seconds after it's thrown, so no spamming.
	if it.id == FRAG and p.weapon and p.weapon.ammoType then
		pcall(p.setAmmo, p, p.weapon.ammoType, 1)
	end
	pvp.sendLoadout(p)
end

function mode.takeKit()
	local c = coop()
	local p = c and c.players[1]
	local snap = c and c.net.snapshot

	if not (pvp.kit and pvp.kit.gg and p and G.game.worldObject and pvp.loadingClear()) or (snap and (snap.preloadSeq or snap.loading)) then
		return
	end

	pvp.loadoutOpened = true

	local lsm = G.loadoutSelectionMenu

	if lsm and lsm.loadoutMenuOpen and lsm.cancel then
		pcall(lsm.cancel, lsm)
	end

	arm(p)
	pvp.markReady()
end

-- Host, every screen's kill (pvp.addKill). The kill with the last rung wins the match.
function mode.onKill(by, vic, w)
	local c = coop()
	local ladder = pvp.kit and pvp.kit.gg

	if not (c and ladder and c.net.session.isHost()) or pvp.scored or pvp.phase ~= "live" then
		return
	end

	by, vic = tonumber(by), tonumber(vic)

	if not vic then
		return
	end

	-- The winning kill is in; the winner going down inside DRAW_WINDOW (a trade) makes it a draw (mode.tick scores it).
	if pvp.ggWin then
		if vic == pvp.ggWin.by then
			pvp.ggWin.by = 0
		end

		return
	end

	if not by or by == 0 or by == vic then
		pvp.ggLv[vic] = math.max(1, level(vic) - 1)
	else
		if w == "melee" or w == KNIFE then
			pvp.ggLv[vic] = math.max(1, level(vic) - 1)
		end

		if level(by) >= #ladder then
			sendLevels()
			c.log.info("pvp: gungame won by P" .. tostring(by))
			pvp.ggWin = { by = by, at = now() + DRAW_WINDOW }

			return
		end

		pvp.ggLv[by] = level(by) + 1
	end

	sendLevels()
end

-- Spawn search --------------------------------------------------------------------------------------------------

local function enemies(c)
	local list, mine = {}, c.players[1]

	for _, p in ipairs(c.players.api.all()) do
		if p ~= mine and up(p) then
			list[#list + 1] = p
		end
	end

	return list
end

local function cellOf(x, y)
	return math.floor(x / CELL + 0.5), math.floor(y / CELL + 0.5)
end

local function key(i, j)
	return i * 65536 + j
end

-- Host: the spawn candidates (the round's spots and the flag spots: walkable, room to stand) for every screen.
local function spots()
	local out = {}

	for _, list in ipairs({ pvp.pool or {}, pvp.flagPool or {}, pvp.asg or {} }) do
		for _, s in ipairs(list) do
			if #out < 300 then
				out[#out + 1] = { x = math.floor(s.x), y = math.floor(s.y) }
			end
		end
	end

	return out
end

local function startSearch(c)
	local ph = c.players[1] and c.players[1].physics
	local s = { ph = ph, q = {}, head = 1, dist = {}, foes = enemies(c), wall = pvp.wallBetween }

	for _, p in ipairs(s.foes) do
		local i, j = cellOf(p.x, p.y)

		if not s.dist[key(i, j)] then
			s.dist[key(i, j)] = 0
			s.q[#s.q + 1] = { i, j }
		end
	end

	pvp.ggSearch = s
end

local DIRS = { { 1, 0 }, { -1, 0 }, { 0, 1 }, { 0, -1 } }

local function stepSearch(s, budget)
	if not s.ph then
		return
	end

	while budget > 0 and s.q[s.head] and s.head <= BFS_CAP do
		local i, j = s.q[s.head][1], s.q[s.head][2]
		local d = s.dist[key(i, j)]

		s.head = s.head + 1
		budget = budget - 1

		for _, dir in ipairs(DIRS) do
			local a, b = i + dir[1], j + dir[2]

			if not s.dist[key(a, b)] then
				local x2, y2 = a * CELL, b * CELL

				if not rayBlocked(s.ph, i * CELL, j * CELL, x2, y2) and roomAt(s.ph, x2, y2) then
					s.dist[key(a, b)] = d + 1
					s.q[#s.q + 1] = { a, b }
				end
			end
		end
	end
end

-- Walking distance from the nearest enemy to (x, y), or nil when the fill never got there.
local function walkDist(s, x, y)
	local i, j = cellOf(x, y)
	local best

	for _, o in ipairs({ { 0, 0 }, { 1, 0 }, { -1, 0 }, { 0, 1 }, { 0, -1 } }) do
		local d = s.dist[key(i + o[1], j + o[2])]

		if d and (not best or d < best) then
			best = d
		end
	end

	return best and best * CELL
end

-- True when someone at (x, y) (an enemy, or a player about to spawn there) rules out a spawn at sp.
local function clashes(wall, x, y, sp)
	return (x - sp.x) ^ 2 + (y - sp.y) ^ 2 < MIN_DIST ^ 2 or not wall(x, y, sp.x, sp.y)
end

-- Cost of spawning at sp (lower is better), or nil when ruled out; the second value is false when an enemy would
-- see sp after PEEK more steps along its aim (eyes: those points). taken: other players' pending spawn spots.
local function rate(s, sp, taken, eyes)
	for _, r in ipairs(taken) do
		if clashes(s.wall, r.x, r.y, sp) then
			return nil
		end
	end

	local cost, n1, n2, d1, d2 = 0, nil, nil, math.huge, math.huge

	for _, p in ipairs(s.foes) do
		if clashes(s.wall, p.x, p.y, sp) then
			return nil
		end

		local dx, dy = sp.x - p.x, sp.y - p.y
		local d = math.sqrt(dx * dx + dy * dy)
		local a = p.angleRotationRad

		if d < d1 then
			n2, d2, n1, d1 = n1, d1, p, d
		elseif d < d2 then
			n2, d2 = p, d
		end

		if a and d < FRONT_DIST and math.abs((math.atan2(dy, dx) - a + math.pi) % (2 * math.pi) - math.pi) < math.rad(FRONT) then
			cost = cost + FRONT_COST * (1 - d / FRONT_DIST)
		end
	end

	if n2 and d2 < PAIR_DIST then
		-- cos of the angle at sp between the two: -1 = right between them, in both lines of fire.
		local cos = ((n1.x - sp.x) * (n2.x - sp.x) + (n1.y - sp.y) * (n2.y - sp.y)) / (d1 * d2)

		cost = cost + PAIR_COST * ((d2 - d1) / d2 + math.max(0, -cos - 0.7) / 0.3)
	end

	local w = walkDist(s, sp.x, sp.y)
	-- Never reached: more than BFS_CAP cells of walking, or behind a door the fill can't pass. Last resort.
	cost = cost + (w and math.abs(w - IDEAL) or 100000)

	for _, e in ipairs(eyes) do
		if not s.wall(e.x, e.y, sp.x, sp.y) then
			return cost, false
		end
	end

	return cost, true
end

-- taken: other players' pending spawn spots ({ x, y }), never spawned on or in sight of.
function pvp.ggPickSpot(s, list, rnd, taken)
	taken = taken or {}

	local eyes, safe, risky, far, farD = {}, {}, {}

	for _, p in ipairs(s.foes) do
		local a = p.angleRotationRad

		if a then
			local x, y = p.x + math.cos(a) * PEEK, p.y + math.sin(a) * PEEK

			-- A peek point inside a wall would see through it (rays don't hit a body they start in).
			if not s.wall(p.x, p.y, x, y) then
				eyes[#eyes + 1] = { x = x, y = y }
			end
		end
	end

	for _, sp in ipairs(list) do
		local cost, hidden = rate(s, sp, taken, eyes)
		local near = math.huge

		for _, l in ipairs({ s.foes, taken }) do
			for _, p in ipairs(l) do
				near = math.min(near, (p.x - sp.x) ^ 2 + (p.y - sp.y) ^ 2)
			end
		end

		if not farD or near > farD then
			far, farD = sp, near
		end

		if cost then
			local into = hidden and safe or risky

			into[#into + 1] = { sp = sp, cost = cost }
		end
	end

	local pool = #safe > 0 and safe or risky
	local best = math.huge

	for _, e in ipairs(pool) do
		best = math.min(best, e.cost)
	end

	local near = {}

	for _, e in ipairs(pool) do
		if e.cost <= best + BAND then
			near[#near + 1] = e.sp
		end
	end

	-- Everything is in someone's sight: the spot furthest from everyone (and from the other pending spawns).
	return near[math.min(#near, math.floor(rnd() * #near) + 1)] or far
end

-- Other players' pending spawn spots, newest per player, dropped after RES_TIME.
pvp.ggRes = {} -- netId -> { x, y, at }

local function taken(c)
	local out, t, me = {}, now(), c.net.session.myId()

	for n, r in pairs(pvp.ggRes) do
		if t - r.at > RES_TIME then
			pvp.ggRes[n] = nil
		elseif n ~= me then
			out[#out + 1] = r
		end
	end

	return out
end

do
	-- Walls: a wall along x = 0 except where |y| > 1000 (open ends), so the left and right halves can't see each other.
	local function wall(x1, y1, x2, y2)
		return (x1 < 0) ~= (x2 < 0) and math.abs((y1 + y2) / 2) < 1000
	end
	local function pick(foes, list, tk, r)
		return pvp.ggPickSpot({ foes = foes, dist = {}, wall = wall }, list, function()
			return r or 0
		end, tk)
	end
	local A = { x = -400, y = 0 }

	-- Seen (same half), too close or behind a pending spawn: never; with nothing else the furthest spot.
	assert(pick({ A }, { { x = -900, y = 0 }, { x = 350, y = 0 } }).x == 350)
	assert(pick({ A }, { { x = -900, y = 0 }, { x = 350, y = 0 }, { x = 900, y = 0 } }, { { x = 400, y = 100 } }).x == 900)
	assert(pick({ A }, { { x = -900, y = 0 }, { x = 350, y = 0 } }, { { x = 600, y = 0 } }).x == -900)
	-- Not in the enemy's aim: facing right (+x, through the wall) the spot behind its back wins, facing left the other.
	local F, behind, ahead = { x = -100, y = 0, angleRotationRad = math.pi / 2 }, { x = 200, y = -500 }, { x = 200, y = 500 }

	assert(pick({ F }, { ahead, behind }) == behind)
	F.angleRotationRad = -math.pi / 2
	assert(pick({ F }, { ahead, behind }) == ahead)
	-- Two enemies on the left: about as far from both and off the line between them beats hugging one.
	local C = { x = -400, y = 800 }

	assert(pick({ A, C }, { { x = 100, y = 0 }, { x = 100, y = 400 } }).y == 400)
	-- Peek: a spot an enemy would see one step around the corner loses to one it wouldn't, unless that's all there is.
	local D = { x = -100, y = 900, angleRotationRad = math.pi / 2 }

	assert(pick({ D }, { { x = 300, y = 950 }, { x = 900, y = -900 } }).x == 900)
	assert(pick({ D }, { { x = 300, y = 950 } }).x == 300)
	-- Ties: rnd picks among the equally good.
	local two = { { x = 500, y = 300 }, { x = 500, y = -300 } }

	assert(pick({ A }, two, nil, 0) ~= pick({ A }, two, nil, 0.99))
	-- Walking distance: the one nearest IDEAL wins.
	local s = { foes = { A }, dist = {}, wall = wall }
	local i, j = cellOf(300, 600)

	s.dist[key(i, j)] = IDEAL / CELL
	assert(pvp.ggPickSpot(s, { { x = 300, y = -600 }, { x = 300, y = 600 } }, function()
		return 0
	end).y == 600)
end

-- This screen's player: dead -> spot picked -> camera there -> back alive with the current rung.
local function respawnTick(c, me, t)
	if pvp.scored then
		pvp.ggDeadAt, pvp.ggCam, pvp.ggSpot = nil, nil, nil

		return
	end

	if not pvp.ggDeadAt then
		pvp.ggDeadAt, pvp.ggSpot, pvp.ggCam = t, nil, nil
		startSearch(c)
	end

	local s = pvp.ggSearch

	stepSearch(s, BFS_STEP)

	if not pvp.ggSpot and t - pvp.ggDeadAt >= CAM_AFTER then
		local list = pvp.ggSpots or spots()

		local tk = taken(c)

		pvp.ggSpot = #list > 0 and pvp.ggPickSpot(s, list, math.random, tk) or { x = me.x, y = me.y }
		pvp.ggCam = pvp.ggSpot
		c.net.session.send({ t = "pggr", x = pvp.ggSpot.x, y = pvp.ggSpot.y }, true)
		c.log.info(string.format("pvp: respawn spot %d,%d (walk %s, %d cells searched, %d foes, %d taken)", pvp.ggSpot.x,
			pvp.ggSpot.y, tostring(walkDist(s, pvp.ggSpot.x, pvp.ggSpot.y)), s.head - 1, #s.foes, #tk))
	end

	if pvp.ggSpot and t - pvp.ggDeadAt >= RESPAWN and pvp.loadingClear() then
		local spot = pvp.ggSpot

		pvp.ggDeadAt, pvp.ggCam, pvp.ggSpot, pvp.ggSearch = nil, nil, nil, nil
		c.log.guard("gungame respawn", c.players.api.revive, me, spot.x, spot.y)

		if not me.dead then
			me.pvpGG = nil
			pvp.hurtAt = nil
			-- The damage card starts over with this life.
			pvp.lifeHits, pvp.lifeFrom = pvp.hits, #pvp.hits

			-- Everyone down at once put this player in the game-over state (co-op's team wipe), which revive leaves on.
			if me.state and me.state.id == "player_game_over" and me.startState then
				pcall(me.setState, me, me:getStateObject(me.startState))
			end

			-- Revive sets health without the event: the HUD bar stayed empty ("0 hp") until the next hit.
			events:fire(playerActor.EVENTS.HEALTH_CHANGED, me, me.health, 0)
			c.net.players.sendHP()
		end
	end
end

-- Spectate holds the camera while this player is dead; during the spot reveal the camera sits on the spot.
local function hookCamera(c)
	local spec = c.spectate

	if not spec or spec.pvpGG then
		return
	end

	spec.pvpGG = true

	local orig = spec.tick

	function spec.tick(...)
		local s = pvp.ggCam

		if s and pvp.match and pvp.mode == "gungame" then
			local cx, cy = camera:centerCoordinates(s.x, s.y)

			camera:setPosition(cx, cy, true)

			return
		end

		-- Everyone dead at once is co-op's team wipe: it puts this player in the game-over state and holds the camera
		-- there for good. Here everyone is about to respawn, so the camera just stays on the body.
		if pvp.match and pvp.mode == "gungame" and pvp.phase == "live" then
			for _, p in ipairs(c.players.api.all()) do
				if not p.dead then
					return orig(...)
				end
			end

			return
		end

		return orig(...)
	end
end

function mode.tick(c, me, t)
	local ladder = pvp.kit and pvp.kit.gg

	hookCamera(c)

	if not ladder or pvp.phase ~= "live" then
		pvp.ggDeadAt, pvp.ggCam, pvp.ggSpot, pvp.ggWin = nil, nil, nil, nil

		return
	end

	local gw = pvp.ggWin

	if gw and t >= gw.at then
		pvp.ggWin = nil

		if not pvp.scored then
			c.log.info("pvp: gungame round to P" .. tostring(gw.by) .. " (0 = draw)")
			pvp.endRound(gw.by)
		end
	end

	-- No pickups: a dead player's gun would skip the ladder. A thrown knife lasts while its thrower is alive and still on
	-- the knife rung (only they can pick it up, see install); every screen clears the same ones.
	if t - (pvp.ggStripAt or 0) > 0.5 then
		pvp.ggStripAt = t
		pvp.strip(true, false)

		local w = game.worldObject
		local gone = {}

		for _, o in ipairs(w and w.objects or {}) do
			local thr = o.class == KNIFE and o.thrower
			local n = thr and c.players.api.isCoopPlayer(thr) and c.players.api.netId(thr)

			if o.class == KNIFE and (not n or thr.dead or not onKnife(n, ladder)) then
				gone[#gone + 1] = o
			end
		end

		for _, o in ipairs(gone) do
			pcall(o.remove, o)
		end
	end

	if c.net.session.isHost() and pvp.ggSpotsFor ~= pvp.liveAt then
		pvp.ggSpotsFor = pvp.liveAt
		pvp.ggSpots = spots()
		c.net.session.send({ t = "pggs", s = pvp.ggSpots }, true)
		sendLevels()
	end

	if not me then
		return
	end

	if me.dead then
		return respawnTick(c, me, t)
	end

	pvp.ggDeadAt, pvp.ggCam, pvp.ggSpot = nil, nil, nil

	local lv = level(c.net.session.myId())

	if me.pvpGG ~= lv and pvp.loadingClear() then
		arm(me)
	end

	-- Frag or knife rung: none in hand (thrown) comes back FRAG_REFILL seconds later. A knife only when none of this
	-- player's knives is still lying around (they pick that one up).
	local id = ladder[math.min(lv, #ladder)].id

	if id == FRAG or id == KNIFE then
		local held = false

		for _, w in ipairs(me.getWeapons and me:getWeapons() or {}) do
			if w.getID and w:getID() == id and (not w.ammoType or (me.ammo and (me.ammo[w.ammoType] or 0) > 0)) then
				held = true
			end
		end

		if id == KNIFE and not held then
			for _, o in ipairs(game.worldObject and game.worldObject.objects or {}) do
				if o.class == KNIFE and o.thrower == me then
					held = true
				end
			end
		end

		if held then
			pvp.ggOutAt = nil
		else
			pvp.ggOutAt = pvp.ggOutAt or t

			if t - pvp.ggOutAt >= FRAG_REFILL then
				pvp.ggOutAt = nil
				arm(me)
			end
		end
	end

	if t - (pvp.ggTickAt or 0) < 1 then
		return
	end

	pvp.ggTickAt = t

	-- Spare ammo never runs out for guns (the mag still has to be reloaded); frags and knives come back as above.
	for _, w in ipairs(me.getWeapons and me:getWeapons() or {}) do
		local at = w.ammoType

		if at and w.type ~= weapons.TYPES.GADGET and me.ammo and me.ammo[at] and me.ammo[at] < (w.magSize or 1) * 2 then
			pcall(me.setAmmo, me, at, 9999)
		end
	end

	if up(me) and t - (pvp.hurtAt or -math.huge) >= REGEN_DELAY and me.maxHealth and me.health < me.maxHealth then
		local old = me.health

		me.health = math.min(me.maxHealth, me.health + REGEN_STEP)
		events:fire(playerActor.EVENTS.HEALTH_CHANGED, me, me.health - old, old)
	end
end

function mode.install(c)
	local session = c.net.session

	-- Co-op says "You are out of lives" on every death (lives are 0 in a match); here every death respawns.
	local rv = c.revive

	if rv and rv.onDown and not rv.pvpGG then
		rv.pvpGG = true

		local origDown = rv.onDown

		function rv.onDown(p)
			if not (pvp.match and pvp.mode == "gungame") then
				return origDown(p)
			end

			local notify = c.notify

			c.notify = function() end

			local ok, err = pcall(origDown, p)

			c.notify = notify

			if not ok then
				error(err, 0)
			end
		end
	end

	-- Nobody drops a gun (key or death): a dropped gun would let someone skip the ladder.
	local origDrop = playerActor.dropWeapon

	if origDrop and not playerActor.pvpGGDrop then
		playerActor.pvpGGDrop = true

		function playerActor.dropWeapon(self, ...)
			if pvp.match and pvp.modeDef().noDrop then
				return
			end

			return origDrop(self, ...)
		end
	end

	local sp = c.net.players
	local origDeathDrop = sp and sp.deathDrop

	if origDeathDrop and not sp.pvpGG then
		sp.pvpGG = true

		function sp.deathDrop(p, ...)
			if pvp.match and pvp.modeDef().noDrop then
				return
			end

			return origDeathDrop(p, ...)
		end
	end

	-- A thrown knife: only its thrower can take it back, and only while on the knife rung.
	local knifeObj = G.objects and G.objects.registeredByID and G.objects.registeredByID[KNIFE] -- as main.lua reaches it
	local origEligible = knifeObj and knifeObj.getEligiblePickUp

	if origEligible and not knifeObj.pvpGG then
		knifeObj.pvpGG = true

		function knifeObj.getEligiblePickUp(self, p, ...)
			if pvp.match and pvp.mode == "gungame" then
				local ladder = pvp.kit and pvp.kit.gg

				if not (ladder and p == c.players[1] and self.thrower == p and onKnife(session.myId(), ladder)) then
					return false
				end
			end

			return origEligible(self, p, ...)
		end
	end

	-- Co-op's "OUT" / "Spectating" lines while dead: here the countdown and the spawn spot say it.
	local pt = c.pointer

	if pt and pt.drawOwnStatus and not pt.pvpGG then
		pt.pvpGG = true

		local origStatus = pt.drawOwnStatus

		function pt.drawOwnStatus(...)
			if pvp.match and pvp.mode == "gungame" and pvp.phase == "live" then
				return
			end

			return origStatus(...)
		end
	end

	--   pgg (reliable, host -> all): { lv = { { netId, step }, ... } }
	session.on("pgg", function(msg)
		if session.isHost() or type(msg.lv) ~= "table" then
			return
		end

		pvp.ggLv = {}

		for _, e in ipairs(msg.lv) do
			if type(e) == "table" and tonumber(e[1]) and tonumber(e[2]) then
				pvp.ggLv[tonumber(e[1])] = tonumber(e[2])
			end
		end
	end)

	--   pggs (reliable, host -> all): { s = { { x, y }, ... } } spawn candidates for this round
	session.on("pggs", function(msg)
		if not session.isHost() and type(msg.s) == "table" then
			pvp.ggSpots = msg.s
		end
	end)

	--   pggr (reliable, player -> host -> all): { x, y, w = netId (set by the host when it forwards) } a pending
	--   respawn spot, off limits for everyone else for RES_TIME seconds.
	session.on("pggr", function(msg)
		local who = session.isHost() and msg.n or tonumber(msg.w) or msg.n
		local x, y, me = tonumber(msg.x), tonumber(msg.y), session.myId()

		if not (who and x and y) or who == me then
			return
		end

		if session.isHost() then
			session.send({ t = "pggr", x = x, y = y, w = who }, true)
		end

		pvp.ggRes[who] = { x = x, y = y, at = now() }

		-- Two picks crossed on the wire: the lower ID keeps its spot, the other picks again next frame (there are
		-- RESPAWN - CAM_AFTER seconds left for it).
		local mine = pvp.ggSpot

		if mine and pvp.ggDeadAt and who < me and clashes(pvp.wallBetween, x, y, mine) then
			c.log.info(string.format("pvp: respawn spot %d,%d clashes with P%d's, picking again", mine.x, mine.y, who))
			pvp.ggSpot = nil
		end
	end)
end

-- Drawing ---------------------------------------------------------------------------------------------------------

-- The gun's small icon (the HUD's gold one; the cyan idle sprite was too faint on the panel), cached per id.
local icons = {}

local function iconOf(id)
	if icons[id] == nil then
		local wc = weapons.registeredByID[id]

		icons[id] = wc and (quadArt(wc.uiIcon) or quadArt(wc.uiIconIdle)) or false
	end

	return icons[id] or nil
end

-- Left of the HUD frame (health bars): all rungs as a column from the top of the screen down to the frame's bottom and
-- as wide as the room left of the frame, the first at the bottom and the knife on top, the one in hand lit, the ones
-- done dimmed. Each player is a dot over the left end of their rung (this screen's player ringed). Fades while
-- the cursor is near it. Drawn directly, not through the layout zones, so it stays up while dead (the frame hides
-- then: its last spot is kept).
local FADE_NEAR = 60 -- reference px around the column
local frameAt

local function drawLadder(c, ladder)
	local L = layoutOf()

	if not L then
		return
	end

	local g = G.love.graphics
	local W, H = g.getDimensions()
	local me = G.game.playerActor
	local frame = me and me.hudFrame

	if frame and frame.isValid and frame:isValid() and frame.isVisible then
		frameAt = { x = frame.x, bottom = frame.y + (frame.h or 0) }
	end

	local k = L.k()
	local n = #ladder
	local mine = c.net.session.myId()
	local lv = math.min(level(mine), n)
	local pad = 3 * k
	local dotW = 8 * k
	local x, y = 4 * k, 4 * k
	-- No frame seen yet (dead from the start): the frame's spot at 1080p, 180 px in and 90 up.
	local right = frameAt and frameAt.x - 4 * k or 90 * k
	local bottom = math.min(H - 4 * k, frameAt and frameAt.bottom or H - 45 * k)
	local colW = math.max(20 * k, right - x)
	local colH = bottom - y
	local rowH = (colH - pad * 2) / n
	local iconW = colW - pad * 2

	-- Cursor near: fade to 20 % (eased so it doesn't blink).
	local mx, my = G.love.mouse.getPosition()
	local m = FADE_NEAR * k / 2
	local near = mx > x - m and mx < x + colW + m and my > y - m and my < y + colH + m
	local want = near and 0.2 or 1

	pvp.ggAlpha = (pvp.ggAlpha or 1) + (want - (pvp.ggAlpha or 1)) * 0.2

	local a = pvp.ggAlpha

	L.panel(x, y, colW, colH, a)

	-- One scale for every icon (set by the widest/tallest one), so a sprite pixel is the same size on every gun and a
	-- pistol stays smaller than a rifle.
	local maxW, maxH = 1, 1

	for i = 1, n do
		local art = iconOf(ladder[i].id)

		if art then
			maxW, maxH = math.max(maxW, art.w), math.max(maxH, art.h)
		end
	end

	local sc = math.min((iconW - 2 * k) / maxW, (rowH - 2 * k) / maxH)

	sc = sc >= 1 and math.floor(sc) or sc

	-- Players per rung: others first, this screen's player last (drawn on top, ringed).
	local at = {}

	for _, p in ipairs(c.players.api.all()) do
		local id = c.players.api.netId(p)

		if id and id ~= mine then
			local s = math.min(level(id), n)

			at[s] = at[s] or {}
			table.insert(at[s], id)
		end
	end

	at[lv] = at[lv] or {}
	table.insert(at[lv], mine)

	for i = 1, n do
		local ry = y + pad + (n - i) * rowH
		local ix = x + pad

		if i == lv then
			g.setColorRaw(1, 1, 1, 0.2 * a)
			g.rectangle("fill", x + pad, ry, colW - pad * 2, rowH)
		end

		local art = iconOf(ladder[i].id)

		if art then
			g.setColorRaw(1, 1, 1, (i == lv and 1 or i < lv and 0.3 or 0.7) * a)
			g.draw(art.img, art.quad, math.floor(ix + (iconW - art.w * sc) / 2), math.floor(ry + (rowH - art.h * sc) / 2), 0, sc, sc)
		end

		-- Over the left end of the icon; more players on a rung step right.
		for j, id in ipairs(at[i] or {}) do
			local cx = x + pad + dotW / 2 + (j - 1) * dotW * 0.9
			local cy = ry + rowH / 2
			local r, gg, b = rgbOf(id)

			g.setColorRaw(r, gg, b, a)
			g.circle("fill", cx, cy, 3.5 * k, 12)

			if id == mine then
				g.setLineWidth(math.max(1, k))
				g.setColorRaw(1, 1, 1, a)
				g.circle("line", cx, cy, 4.5 * k, 12)
			end
		end
	end
end

-- While dead: where this player comes back (only this screen draws it) and the countdown.
local function drawRespawn(c)
	local s = pvp.ggSpot
	local L = layoutOf()
	local left = RESPAWN - (now() - (pvp.ggDeadAt or now()))

	if L then
		local txt = T("Respawning in %d", math.max(1, math.ceil(left)))
		local kk = L.k()

		L.add("centre", L.labelHeight(txt, kk), 31, function(x, y, w)
			L.label(txt, x, y, w, kk, "white", "centre")
		end)
	end

	if not s then
		return
	end

	local g = G.love.graphics
	local k = camera.scaleX or 1
	local sx, sy = (s.x - camera.x) * k, (s.y - camera.y) * k
	local pulse = 0.6 + 0.4 * math.sin(now() * 8)

	g.push("all")
	g.origin()
	g.setCanvas()
	g.setShader()
	g.setScissor()
	g.setLineWidth(math.max(2, k * 2))
	g.setColorRaw(0.3, 1, 0.5, pulse)
	g.circle("line", sx, sy, 26 * k, 32)
	g.circle("fill", sx, sy, 6 * k, 16)
	g.pop()
end

function mode.draw()
	local c = coop()
	local ladder = pvp.kit and pvp.kit.gg

	if not (c and ladder and game.worldObject) or pvp.scored then
		return
	end

	local g = G.love.graphics
	local depth = g.getStackDepth()

	pcall(function()
		local me = c.players[1]

		if (me and me.dead) or (c.layout and c.layout.hudUp()) then
			g.push("all")
			g.origin()
			g.setCanvas()
			g.setShader()
			g.setScissor()
			drawLadder(c, ladder)
			g.pop()
		end

		if pvp.ggDeadAt then
			drawRespawn(c)
		end
	end)

	while g.getStackDepth() > depth do
		g.pop()
	end
end
