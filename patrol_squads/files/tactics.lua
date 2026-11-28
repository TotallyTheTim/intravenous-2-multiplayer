-- Buddy teams (Patrol Squads 0.8.0, Tim 2026-11-23): goons fight in groups of 2-3 as equals, Marine fire and
-- movement style, not leader/follower. Phase 1: grouping, line of fire, reload cover.
--   Grouping: nearby goons that see each other merge into 2s and 3s (squadmates first); a lone goon joins a 2,
--     or splits a 3 into two pairs. Re-checked every REGROUP s; a group breaks when its members drift apart.
--   Line of fire: never shoot with a groupmate, or a goon of the same or a higher level, in the way (the game has
--     no check: goon bullets hit goons); step aside instead. Lower-level goons may still be hit.
--   Reload: one at a time (a top-up waits while the buddy reloads; an empty mag always reloads). Staggered: below
--     half a mag a goon reloads early while its buddies still have more, so they don't run dry together. While one
--     reloads the others cover: hold position, slower aimed fire (sustained), shoot at once when the enemy shows,
--     else suppress the last spot. A reloader looks for cover as it starts (once per reload).
-- Callouts are the game's own (reload_combat from the native reload): no new lines.

local T = {}

local JOIN = 250 -- px: goons closer than this (and seeing each other) may group
local BREAK = 450 -- px: a groupmate further than this from the others leaves the group
local SQUAD_BONUS = 0.5 -- distance multiplier between patrol squadmates (they group first)
local LOF_CLEAR = 20 -- px: a groupmate this close to the line of fire blocks the shot (body 12 + bullet spread)
local LOF_CONE = 0.03 -- + this per px of range (a slim cone: 29 px at 300 px). Tim: minimal, the odd teamkill stays
local LOF_DEFAULT = 600 -- px of line checked when the shot has no known target
local SIDESTEP = 0.35 -- s of stepping aside after a blocked shot
local SUPPRESS_HUNCH = 4 -- s: a covering goon suppresses a last-known spot at most this old
local COVER_SLOW = 2 -- covering fire: shots this much further apart (slower, the recoil settles: more accurate)
T.PRE_COVER = true -- (Tim) medium range: walk to cover before the mag runs dry, reload there
local PRE_SHARE, PRE_BUDGET, PRE_RETRY, PRE_MAX = 0.6, 240, 2, 3 -- start at 60 % of the mag; px of path he walks for it at most; s between tries; s of walking before he reloads anyway
T.COVER_LOS = true -- reload cover must break the enemy's line of sight (Tim 2026-11-28)
local STAGGER = 0.5 -- reload early (not empty) below this share of the mag while the buddies have more than it
local LOW = 0.2 -- (game 0.8.12) below this share reload whenever no buddy is reloading: both low, or shooting on the walk to cover, ran them dry

-- Pure grouping (tests run it outside the game). list: { { id, x, y, squad, prev } } where prev is a key shared by
-- last round's groupmates; canSee(a, b). Returns a list of groups (lists of entries), sizes 1-3.
function T.group(list, canSee)
	local function d(a, b)
		return math.sqrt((a.x - b.x) ^ 2 + (a.y - b.y) ^ 2)
	end

	local function score(a, b)
		local same = a.squad ~= nil and a.squad == b.squad
		local s = d(a, b) * (same and SQUAD_BONUS or 1)

		if d(a, b) > JOIN or not (same or canSee(a, b)) then
			return nil
		end

		return s
	end

	table.sort(list, function(a, b)
		return tostring(a.id) < tostring(b.id)
	end)

	-- last round's groups stay together while their members are within BREAK of the first one still there
	local groups, byPrev, free = {}, {}, {}

	for _, e in ipairs(list) do
		local g = e.prev and byPrev[e.prev]

		if g and #g < 3 and d(g[1], e) <= BREAK then
			g[#g + 1] = e
		elseif e.prev and not g then
			g = { e }
			byPrev[e.prev] = g
			groups[#groups + 1] = g
		else
			free[#free + 1] = e
		end
	end

	for i = #groups, 1, -1 do
		if #groups[i] == 1 then
			free[#free + 1] = groups[i][1]
			table.remove(groups, i)
		end
	end

	-- free goons pair up, best pair first
	local taken = {}

	while true do
		local best, ba, bb

		for i = 1, #free do
			for j = i + 1, #free do
				local a, b = free[i], free[j]

				if not taken[a] and not taken[b] then
					local s = score(a, b)

					if s and (not best or s < best) then
						best, ba, bb = s, a, b
					end
				end
			end
		end

		if not best then
			break
		end

		taken[ba], taken[bb] = true, true
		groups[#groups + 1] = { ba, bb }
	end

	-- a lone goon joins the nearest 2 (-> 3) or splits the nearest 3 into two pairs
	for _, e in ipairs(free) do
		if not taken[e] then
			local best, bg, bm

			for _, g in ipairs(groups) do
				for _, m in ipairs(g) do
					local s = score(e, m)

					if s and (not best or s < best) then
						best, bg, bm = s, g, m
					end
				end
			end

			if bg and #bg == 2 then
				bg[3] = e
			elseif bg then
				local rest = {}

				for _, m in ipairs(bg) do
					if m ~= bm then
						rest[#rest + 1] = m
					end
				end

				for k in pairs(bg) do
					bg[k] = nil
				end

				bg[1], bg[2] = bm, e
				groups[#groups + 1] = rest
			else
				groups[#groups + 1] = { e }
			end

			taken[e] = true
		end
	end

	return groups
end

-- Pure: should a goon starting a reload go to cover? (Tim 2026-11-23: a cost, not always.) Close in: reload where you
-- stand and get the gun back up; far out with a gun that reaches (rifle): reload in the open; medium range: cover.
-- d = px to the enemy, reload = s, rangeMin = the gun's full-damage range (AK 1000, MP5 500, shotguns 200).
local CLOSE, MED = 140, 220
local SEEK = 0.5

function T.exposure(d, rangeMin)
	local far = math.max(450, math.min(800, (rangeMin or 500) * 0.6))

	if d <= CLOSE then
		return 0.2
	elseif d < MED then
		return 0.2 + 0.8 * (d - CLOSE) / (MED - CLOSE)
	elseif d <= far then
		return 1
	elseif d < far + 300 then
		return 1 - 0.8 * (d - far) / 300
	end

	return 0.2
end

function T.reloadCover(d, reload, rangeMin)
	local weight = math.max(0.6, math.min(1.3, 0.4 + 0.4 * reload))

	return T.exposure(d, rangeMin) * weight >= SEEK
end

-- Pure: does a groupmate at (bx, by) stand in the shot from (sx, sy) along angle a (rad), len px?
function T.inLine(sx, sy, a, len, bx, by)
	local dx, dy = math.cos(a), math.sin(a)
	local px, py = bx - sx, by - sy
	local along = px * dx + py * dy

	return along > 4 and along < len + LOF_CLEAR and math.abs(px * dy - py * dx) < LOF_CLEAR + LOF_CONE * along, (px * dy - py * dx)
end

-- plain global reads: in the mod sandbox the game's globals live in the chunk's environment, not in _G
if not (game and game.registerDifficultyMutators and npcStates and actor) then
	return T -- outside the game (tests): the pure part only
end

---------------------------------------------------------------- in game

local BUDDY_ID = "buddyteams"
local FORCE = true -- debug: on without the mutator (testing)
local REGROUP = 1 -- s between regrouping

local goon = actor.registeredByID.goon
local combat = npcStates.registeredByID.goon_combat
local cover = npcStates.registeredByID.goon_combat_cover
local peek = npcStates.registeredByID.goon_combat_cover_peek
local native = mapEditor:getMapConfigFileData("boot.lua")
local G = native and native.G

local warned = {}

local function warnOnce(what, err)
	if not warned[what] then
		warned[what] = true
		print("patrol_squads tactics " .. what .. ": " .. tostring(err))
	end
end

local function isHost()
	local c = G and G.COOP
	local s = c and c.net and c.net.session

	return not (s and s.ready()) or s.isHost()
end

local function on()
	return (FORCE or (game.playthrough ~= nil and game.playthrough:hasDifficultyMutator(BUDDY_ID))) and isHost()
end

T.stats = { lofBlocked = 0, topupHeld = 0, covers = 0, suppress = 0 } -- tests / debug

local function now()
	return game.levelTime or 0
end

local function usable(n)
	return n and not n.dead and not n.unconscious and n.NPC and n.IDLE_STATE == "goon_idle" and n.getWeapon
		and n:getWeapon() ~= nil and not n.missionFailureOnDeath
end

local last = { world = nil, t = -1 }

local function regroup()
	local w = game.worldObject

	if last.world == w and now() - last.t < REGROUP and now() >= last.t then
		return
	end

	last.world, last.t = w, now()

	local list = {}

	for _, n in ipairs(w:getNPCs()) do
		n._buddies = nil

		if usable(n) then
			local x, y = n:getCenter()

			list[#list + 1] = { id = n:getID(), x = x, y = y, squad = n._squadID, prev = n._buddyKey, npc = n }
		end
	end

	local groups = T.group(list, function(a, b)
		local r = a.npc:runGenericRaycast(a.x, a.y, b.x, b.y, b.npc, world.BITMASK_WORLD, a.npc)

		return not r.fixture or r.fixture == b.npc:getFixture()
	end)

	for _, g in ipairs(groups) do
		local key = g[1].id
		local members = {}

		for _, e in ipairs(g) do
			members[#members + 1] = e.npc
		end

		for _, e in ipairs(g) do
			e.npc._buddyKey = #g > 1 and key or nil
			e.npc._buddies = #g > 1 and members or nil
		end
	end
end

local function buddiesOf(n)
	regroup()

	return n._buddies or {}
end

T.buddiesOf = buddiesOf
T.regroup = regroup

-- Groups exist before any fight (house clearing and the first shot need them): regroup is throttled to REGROUP s.
local baseFinish = goon._buddyBaseFinish or goon.finishUpdate

goon._buddyBaseFinish = baseFinish

function goon.finishUpdate(self, ...)
	local r = baseFinish(self, ...)

	if on() then
		local ok, err = pcall(regroup)

		if not ok then
			warnOnce("regroup", err)
		end
	end

	return r
end

---------------------------------------------------------------- line of fire

-- Is a protected goon in self's line of fire right now?
local function lofBlocked(self, target)
	local sx, sy = self:getCenter()
	local a = self:getViewAngleRad()
	local len = LOF_DEFAULT
	local t = target or self:getBestEnemy()

	if t and t.getCenter then
		local tx, ty = t:getCenter()

		len = math.sqrt((tx - sx) ^ 2 + (ty - sy) ^ 2)
	end

	-- Groupmates are never shot. Other goons only when they're a lower level than the shooter (Tim: fewer
	-- teamkills than the base game, but they still go all out for the player).
	local lvl = self.getExperienceLevel and self:getExperienceLevel() or 1
	local inGroup = {}

	for _, m in ipairs(buddiesOf(self)) do
		inGroup[m] = true
	end

	for _, m in ipairs(game.worldObject:getNPCs()) do
		if m ~= self and not m.dead and not m.unconscious and m.IDLE_STATE == "goon_idle" then
			if inGroup[m] or (m.getExperienceLevel and m:getExperienceLevel() or 1) >= lvl then
				local bx, by = m:getCenter()
				local hit, side = T.inLine(sx, sy, a, len, bx, by)

				if hit then
					self._lofBlockedAt, self._lofSide = now(), side
					T.stats.lofBlocked = T.stats.lofBlocked + 1

					return true
				end
			end
		end
	end

	return false
end

-- Every bullet goes through weapon.fire (goons hold the trigger: the weapon fires on its own after the first
-- fireWeapon), so the check sits there, on every weapon class that has its own fire.
local wrapped = game._buddyFireWrapped or {}

game._buddyFireWrapped = wrapped

local function wrapFire(cls)
	local base = rawget(cls, "fire")

	if not base or wrapped[cls] == rawget(cls, "fire") then
		return
	end

	local orig = rawget(cls, "_buddyBaseFire") or base

	rawset(cls, "_buddyBaseFire", orig)

	local fn = function(self, ...)
		local o = self.owner

		if o and o.NPC and o.IDLE_STATE == "goon_idle" and on() then
			local ok, blocked = pcall(lofBlocked, o)

			if not ok then
				warnOnce("line of fire", blocked)
			elseif blocked then
				return false
			end
		end

		return orig(self, ...)
	end

	rawset(cls, "fire", fn)
	wrapped[cls] = fn
end

for _, cls in pairs(weapons.registeredByID) do
	local c, guard = cls, 0

	while type(c) == "table" and guard < 20 do
		wrapFire(c)

		local mt = getmetatable(c)

		c = mt and type(mt.__index) == "table" and mt.__index or nil
		guard = guard + 1
	end
end

---------------------------------------------------------------- reloading

local baseReload = combat._buddyBaseReload or combat.handleReloading

combat._buddyBaseReload = baseReload

function combat.handleReloading(self, w, ...)
	if not (on() and w and w.isReloading) then
		return baseReload(self, w, ...)
	end

	local a = self.actor
	local was = w:isReloading()

	if not was and w:getMag() > 0 then
		for _, m in ipairs(buddiesOf(a)) do
			local mw = m ~= a and m:getWeapon()

			if mw and mw.isReloading and mw:isReloading() then
				T.stats.topupHeld = T.stats.topupHeld + 1

				return true -- the buddy is reloading: keep firing, top up after
			end
		end
	end

	local r = baseReload(self, w, ...)
	local mine = buddiesOf(a)

	-- in cover with the enemy out of sight: top up below 3/4 (the game waits 5 s without a sighting first)
	-- (walking to cover to reload: once the enemy can't see him, or he's there, or the walk never started / stalled -
	-- game 0.8.12: the game's cover spots rarely hide him from a peeking player, waiting for that shot him dry)
	local pre = a._buddyPreCover and game.levelTime - ((a._buddyPreTry or 0) - PRE_RETRY)
	pre = pre and (self.id ~= "goon_combat" or (pre > 0.5 and not self.goingToCover and not self.searchingCover) or pre > PRE_MAX)

	if not was and not w:isReloading() and (pre or (self.id == "goon_combat_cover" or a._buddyPreCover) and not a:getEnemyInSight())
		and w:getMag() < w:getAlmostFullMagSize() then
		local free = true

		for _, m in ipairs(mine) do
			local mw = m ~= a and not m.dead and m:getWeapon()

			if mw and mw:isReloading() then
				free = false
			end
		end

		if free then
			w:reload()
			a:rollReloadTalkDelay()
			T.stats.coverReload = (T.stats.coverReload or 0) + 1
			r = false
		end
	end

	-- staggered: reload early while every buddy still has more than STAGGER of its mag (and none is reloading)
	-- (not while he walks to cover to reload there: the pre-cover move, unless he runs dry)
	if not was and not w:isReloading() and w:getMag() < STAGGER * w:getMagSize() and #mine > 1 and not a._buddyPreCover then
		local others = true

		for _, m in ipairs(mine) do
			local mw = m ~= a and not m.dead and m:getWeapon()

			if mw and (mw:isReloading() or mw:getMag() <= STAGGER * mw:getMagSize()) then
				others = false
			end
		end

		if others then
			w:reload()
			a:rollReloadTalkDelay()
			T.stats.early = (T.stats.early or 0) + 1
			r = false
		end
	end

	-- (the buddy-reloading case returned above: here nobody else is reloading)
	if not was and not w:isReloading() and w:getMag() <= LOW * w:getMagSize() and #mine > 1 then
		w:reload()
		a:rollReloadTalkDelay()
		T.stats.low = (T.stats.low or 0) + 1
		r = false
	end

	if not was and w:isReloading() then
		local untilT = now() + math.max(0.5, w:getWeaponBlock() or 1.5)

		for _, m in ipairs(mine) do
			if m ~= a then
				m._buddyCoverUntil = math.max(m._buddyCoverUntil or 0, untilT)
				T.stats.covers = T.stats.covers + 1
			end
		end
	end

	return r
end

-- A reload's cover search: a point further than the reload's budget isn't worth the run, stay and reload.
local baseCoverFound = combat._buddyBaseCoverFound or combat.onCoverSearchFinished

combat._buddyBaseCoverFound = baseCoverFound

function combat.onCoverSearchFinished(self, point, ...)
	local a = self.actor
	local budget = on() and a._buddyCoverBudget

	if budget and point and point.getCenter then
		a._buddyCoverBudget = nil

		local px, py = point:getCenter()
		local cx, cy = a:getCenter()
		-- (the walk there, not the straight line: round a corner the path is longer - T.walkDist when it's loaded)
		local walk = T.walkDist and T.walkDist(a, px, py) or math.sqrt((px - cx) ^ 2 + (py - cy) ^ 2)

		if walk > budget then
			self.searchingCover = false
			T.stats.coverTooFar = (T.stats.coverTooFar or 0) + 1

			return false
		end

		-- (Tim: reload cover breaks the sightlines: a point the enemy can still see is no cover, reload where he is)
		local hx, hy = a:getBestHunch()

		-- (game 0.8.12: the house walls alone passed low cover the player sees over; the game's own view ray,
		-- enemy -> spot at the enemy's height, catches that. Doors still count as open via the house check.)
		local e = a:getBestEnemy()
		local seen = hx and T.sightBlocked and not T.sightBlocked(hx, hy, px, py, true)

		if not seen and e and e.runGenericRaycastNoObject and e.getCenter then
			local ex, ey = e:getCenter()
			seen = not e:runGenericRaycastNoObject(ex, ey, px, py, e:getVirtualHeight(), 0,
				world.BITMASK_WORLD + world.PHYS_CATEGORIES.INVISIBLEWALL, e).fixture
		end

		if T.COVER_LOS and seen then
			self.searchingCover = false
			T.stats.coverSeen = (T.stats.coverSeen or 0) + 1

			return false
		end
	end

	return baseCoverFound(self, point, ...)
end

-- Covering fire is slower and aimed: the shot spacing doubles while a buddy reloads.
local baseCooldown = combat._buddyBaseCooldown or combat.applyFireCooldown

combat._buddyBaseCooldown = baseCooldown

function combat.applyFireCooldown(self, ...)
	local r = baseCooldown(self, ...)

	if on() and (self.actor._buddyCoverUntil or 0) > now() then
		self.fireCooldown = (self.fireCooldown or 0) * COVER_SLOW
	end

	return r
end

---------------------------------------------------------------- covering + stepping aside (after each combat update)

local function afterUpdate(self, dt)
	local a = self.actor

	if a.state ~= self or a.dead then
		return
	end

	local t = now()

	-- shot blocked by a groupmate: step to the side away from it
	if a._lofBlockedAt and t - a._lofBlockedAt < SIDESTEP and self.id == "goon_combat" then
		local ang = a:getViewAngleRad()
		local s = (a._lofSide or 1) > 0 and 1 or -1 -- left normal (-sin, cos) points to the side with cross < 0
		local v = a:getMoveSpeed()

		a:move(-math.sin(ang) * s * v, math.cos(ang) * s * v)
	end

	-- reloading: get into cover (Tim: reload behind something, not in the open)
	local w = a:getWeapon()
	local e0 = a:getBestEnemy()

	-- before it: at medium range a goon down to PRE_SHARE of his mag walks to cover out of the enemy's sight (still
	-- shooting) while a buddy keeps firing, and reloads there (Tim: "cover themselves into reloading"). One of a pair
	-- at a time, never while the buddy reloads or walks to cover himself.
	if T.PRE_COVER and self.id == "goon_combat" and w and e0 and not w:isReloading() and not a._buddyPreCover
		and (a._buddyPreTry or 0) <= game.levelTime and w:getMag() > 0 and w:getMag() <= PRE_SHARE * w:getMagSize() and not a:getCoverPoint()
		and not self.goingToCover and not self.searchingCover then
		local hx, hy = a:getBestHunch()
		local cx, cy = a:getCenter()
		local d = hx and math.sqrt((hx - cx) ^ 2 + (hy - cy) ^ 2) or 0
		local covered = false

		for _, m in ipairs(buddiesOf(a)) do
			local mw = m ~= a and not m.dead and m:getWeapon()

			if mw and not mw:isReloading() and not m._buddyPreCover then
				covered = true
			end
		end

		if covered and T.reloadCover(d, w:getWeaponBlock() > 0 and w:getWeaponBlock() or 1.7, w.rangeMin) then
			a._buddyPreCover, a._buddyCoverBudget, a._buddyPreTry = true, PRE_BUDGET, game.levelTime + PRE_RETRY
			self.canSearchCover, self.coverSearchTime = true, 0
			self:handleCoverSearch(e0, dt)
			T.stats.preCover = (T.stats.preCover or 0) + 1
		end
	end

	-- (done: reloaded, or the mag up again)
	if a._buddyPreCover and w and not w:isReloading() and w:getMag() > PRE_SHARE * w:getMagSize() then
		a._buddyPreCover = nil
	end

	if self.id == "goon_combat" and w and w:isReloading() and e0 and not a:getCoverPoint()
		and not self.goingToCover and not self.searchingCover and not a._buddyCoverSought then
		a._buddyCoverSought = true

		local hx, hy = a:getBestHunch()
		local cx, cy = a:getCenter()
		local d = hx and math.sqrt((hx - cx) ^ 2 + (hy - cy) ^ 2) or 0
		local left = w:getWeaponBlock() or 1.5

		if T.reloadCover(d, left, w.rangeMin) then
			-- only cover it can reach in about the reload time (run speed 80 px/s)
			a._buddyCoverBudget = math.max(96, (a.RUN_SPEED or 80) * left * 1.2)
		else
			a._buddyCoverBudget = nil
		end
	end

	if a._buddyCoverBudget and not a._buddyCoverSearched and self.id == "goon_combat" and e0 and not self.goingToCover
		and not self.searchingCover and not a:getCoverPoint() and w and w:isReloading() then
		a._buddyCoverSearched = true -- one search per reload
		self.canSearchCover, self.coverSearchTime = true, 0
		self:handleCoverSearch(e0, dt)
		T.stats.fallback = (T.stats.fallback or 0) + 1
	elseif not (w and w:isReloading()) and not a._buddyPreCover then -- (walking to cover to reload: keep its budget)
		a._buddyCoverSought, a._buddyCoverBudget, a._buddyCoverSearched = nil, nil, nil
	end

	if (a._buddyCoverUntil or 0) > t then
		local e = a:getBestEnemy()

		if self.id == "goon_combat" then
			a:setPathBlocked(true)
		end

		-- (no fireWait override: zeroing it made the game re-roll its spotting delay every frame = no shots at all)
		if e and not a:getEnemyInSight() and a:getBestHunchTime() <= SUPPRESS_HUNCH and self.handleWeaponSuppression then
			local hx, hy = a:getBestHunch()

			if hx then
				local cx, cy = a:getCenter()

				a:setTargetViewAngleOverride(math.directiontodeg(hy - cy, hx - cx))
				self:handleWeaponSuppression(e)
				T.stats.suppress = T.stats.suppress + 1
			end
		end
	end
end

T.afterUpdate = afterUpdate -- (tests: bench/gsim/reload_test.py)

for _, cls in ipairs({ combat, cover, peek }) do
	if cls then
		local base = rawget(cls, "_buddyBaseUpdate") or rawget(cls, "update")

		if base then
			rawset(cls, "_buddyBaseUpdate", base)
			rawset(cls, "update", function(self, dt, ...)
				local r = base(self, dt, ...)

				if on() then
					local ok, err = pcall(afterUpdate, self, dt)

					if not ok then
						warnOnce("cover update", err)
					end
				end

				return r
			end)
		end
	end
end

---------------------------------------------------------------- house clearing (the drill from houses.lua, in game)

local HOUSE_ID = "houseclearing"
local H = require("houses")

T.H = H
local GATHER_MAX, ENTER_MAX, RESTACK_MAX = 30, 12, 12 -- s: a step that takes longer goes on anyway (nobody freezes)
local ENTRY_GAP, DOM_HOLD = 0.6, 1.0 -- game bodies (24 px) can't overlap like the sim's: more gap
local WIN_WAIT = 10 -- s the door waits for the window team before going without them
local WIN_WALK = 450 -- px at most for the window team to its next window (no trips around the block)
local ARRIVE = 20 -- px: there (bodies shove each other a little)

local function houseOn()
	return (FORCE or (game.playthrough ~= nil and game.playthrough:hasDifficultyMutator(HOUSE_ID))) and isHost()
end

-- The level's buildings, once per world (walls, pathfinding states and doors as the game has them).
local built = setmetatable({}, { __mode = "k" })

local function buildings(w)
	if built[w] then
		return built[w]
	end

	local any = w:getNPCs()[1]

	if not any then
		return nil
	end

	local grid, pf = any.grid, any.pfGrid
	local tiles = grid.tiles
	local doors = {}

	for _, o in ipairs(w:getObjects()) do
		if o.DOOR and not o.GARAGE_DOOR then
			doors[#doors + 1] = { x = o.initX or o.x, y = o.initY or o.y, id = o.getID and o:getID() or tostring(o), door = true,
				angle = o.closedRotation and math.rad(o.closedRotation) or o.angle or 0 }
		end
	end

	local lamps = game._hcLamps -- the sim hands these in

	if not lamps then
		lamps = {}

		for _, o in ipairs(w:getObjects()) do
			if o.class == "ceiling_lamp" then
				lamps[grid:worldToIndex(o.x, o.y)] = true
			end
		end
	end

	local m = { W = grid._gridWidth, H = grid.gridHeight, tile = game.WORLD_TILE_WIDTH, doors = doors,
		wall = function(i)
			local t = tiles[i]

			return t ~= nil and t.id ~= 0 and t.wallID ~= 0
		end,
		lamps = lamps, -- { [tile] = true }: ceiling lamps (indoors only)
		walk = function(i)
			local t, p = tiles[i], pf[i] or 0

			return t ~= nil and t.id ~= 0 and t.wallID == 0 and (p == 0 or p == 1 or p == 3 or p == 4)
		end,
		window = function(i)
			return pf[i] == 5 or pf[i] == 6
		end,
		low = function(i) -- OBSTRUCTED_LOW: furniture walked around but seen over
			return pf[i] == 7
		end,
		roof = w.floorTileGrid and w.floorTileGrid.tiles and function(i) -- the level's roofs: indoor floor
			local t = w.floorTileGrid.tiles[i]
			local id = t and tonumber(t.roofID)

			return id ~= nil and id ~= 0
		end or nil,
		void = function(i)
			return not tiles[i] or tiles[i].id == 0
		end }

	built[w] = H.build(m)

	return built[w]
end

T.buildings = buildings

-- Does something opaque (a wall, a closed door; not low furniture: houses.lua's sight grid) stand between two points?
-- doorsOpen: every door counts as open (cover: a door gets opened - by the goon going there, too - it's no wall)
local ALL_OPEN = setmetatable({}, { __index = function() return true end })

function T.sightBlocked(x1, y1, x2, y2, doorsOpen)
	local w = game.worldObject
	local B = buildings(w)

	if not B then
		return false
	end

	local open = doorsOpen and ALL_OPEN or {}

	if not doorsOpen then
		for _, d in ipairs(w:getObjects()) do
			if d.DOOR and (d.opened or d.moving) and d.getID then
				open[d:getID()] = true
			end
		end
	end

	local dx, dy = x2 - x1, y2 - y1
	local d = math.sqrt(dx * dx + dy * dy)

	for s = 8, d - 8, 8 do
		if H.opaque(B, B.g.index(x1 + dx * s / d, y1 + dy * s / d), open) then
			return true
		end
	end

	return false
end

local pushes = {} -- active pushes (one per building)

local function say(push, text)
	push.log[#push.log + 1] = string.format("%.1f %s", now() - push.t0, text)
end

-- A goal on top of a teammate's goal makes two bodies fight for one spot (they shove, side-step, never settle): the
-- second one goes to the nearest free floor 28 px from every teammate's goal (same room, not a doorway, not a room
-- that isn't cleared).
local SPOT_APART = 36 -- px (bodies are 24)

local function freeSpot(g, x, y)
	local push = g._hcPush
	local B = push and push.B

	if not B then
		return x, y
	end

	local function taken(px, py, goalsOnly)
		for _, o in ipairs(push.all) do
			if o ~= g and not o.dead then
				local gl = o._hcGoal

				if gl and (gl.x - px) ^ 2 + (gl.y - py) ^ 2 < SPOT_APART ^ 2 then
					return true
				end

				-- where he stands, if he isn't walking off (an idle man's old goal is not where he is)
				local ox, oy = o:getCenter()

				if not goalsOnly and (not gl or (gl.x - ox) ^ 2 + (gl.y - oy) ^ 2 < 48 ^ 2) and (ox - px) ^ 2 + (oy - py) ^ 2 < SPOT_APART ^ 2 then
					return true
				end
			end
		end

		return false
	end

	if not taken(x, y) then
		return x, y
	end

	local home = B.roomOf[B.g.index(x, y)]

	-- nearest free spot; a crowd standing round the spot (the team at the start) can fill every ring: then just away
	-- from the others' spots (where they stand now doesn't last). Two holders got spots 8 px apart and jostled.
	for _, goalsOnly in ipairs({ false, true }) do
		for _, r in ipairs({ 16, 28, 40, 52, 68, 84 }) do
			for k = 0, 11 do
				local a = k * math.pi / 6
				local px, py = x + math.cos(a) * r, y + math.sin(a) * r
				local i = B.g.index(px, py)
				local rm = B.roomOf[i]
				local j = rm and push.roomIdx and push.roomIdx[rm.id]
				local uncleared = j and push.cleared and not push.cleared[j]

				if B.m.walk(i) and not B.doorOf[i] and rm == home and (not uncleared or rm == home) and not taken(px, py, goalsOnly) then
					return px, py
				end
			end
		end
	end

	return x, y
end

local function goTo(g, x, y, fx, fy, delay, via)
	x, y = freeSpot(g, x, y)

	local goal = { x = x, y = y, face = fx and math.directiontodeg(fy, fx) or nil, at = now() + (delay or 0), asked = nil,
		via = via }

	if g._cue then
		g._cueSaved = goal -- (distracted: the clear's order waits until he's done looking)
	else
		g._hcGoal = goal
	end
end

local function arrived(g)
	local goal = g._hcGoal

	if not goal or now() < goal.at then
		return false
	end

	local x, y = g:getCenter()
	local d2 = (goal.x - x) ^ 2 + (goal.y - y) ^ 2

	-- there; or as close as the body gets (path done, a wall or a body in the way; or stuck right next to it)
	-- (a path walked to its end counts like no path: game goon_89 stood 22 px short at his last path point 1.5 s)
	local done = not g:getPath() or (T.ARRIVE_PATHEND and g.pathIdx and g.path and g.pathIdx >= #g.path)

	return d2 < ARRIVE ^ 2 or (not goal.via and done and goal.asked and d2 < 28 ^ 2) or goal.near == true
end

-- The game's pathfinder can't be told "not through that room", so the doorways of rooms not cleared yet (and the
-- building's other entrances) are marked OBSTRUCTED in its grid (shared memory: it sees it at once) while the push
-- runs; a room's doorway opens again when its team goes in. Other goons can't path through them meanwhile either.
local function doorTiles(push, id)
	local out = {}

	for i, e in pairs(push.B.doorOf) do
		if e.id == id then
			out[#out + 1] = i
		end
	end

	return out
end

local function blockDoor(push, id)
	local w = game.worldObject
	local OB = world.PATHFIND_TILE_STATE.OBSTRUCTED

	for _, i in ipairs(doorTiles(push, id)) do
		if push.pfSaved[i] == nil then
			push.pfSaved[i] = w:getPFGridValue(i)
			w:setPFGridIndexValue(i, OB)
		end
	end
end

local function openDoor(push, id)
	local w = game.worldObject

	for _, i in ipairs(doorTiles(push, id)) do
		if push.pfSaved[i] ~= nil then
			w:setPFGridIndexValue(i, push.pfSaved[i])
			push.pfSaved[i] = nil
		end
	end
end

local function unblockAll(push)
	local w = game.worldObject

	for i, v in pairs(push.pfSaved or {}) do
		w:setPFGridIndexValue(i, v)
	end

	push.pfSaved = {}
end

local function endPush(push, why)
	if pushes[push.building] ~= push then
		return
	end

	pushes[push.building] = nil
	unblockAll(push)
	say(push, why)
	game._houseLast = push

	for _, g in ipairs(push.all) do
		g._hcPush, g._hcGoal = nil, nil
		g.velOffsetX, g.velOffsetY, g._blobN, g._blobH, g._blobD = nil, nil, nil, nil, nil
	end
end

T.endPush = endPush

-- The clear as per-room jobs (Tim 2026-11-24, as in bench/houses_sim.py): any uncleared room whose hallway is cleared
-- can be started; each has its own team (2; a small room #1 + a cover man; the first room up to 4); free goons start
-- as many rooms at once as they can staff. Goons not in a job hold the hallways from the spots (one fixed aim each)
-- that keep the most of the uncleared rooms in sight; the outside holders come in for this once the first room is
-- clear. A large cleared room keeps one of its entrants when there are people to spare.
local HOLD_CAND, LARGE_TILES = 40, 60
local stackOn, stackUpdate, stacked, need, windowPlan, windowReady

local function inBuilding(push, x, y)
	local r = push.B.roomOf[push.B.g.index(x, y)]

	return r ~= nil and r.building ~= nil and r.building.id == push.building
end

-- tiles of rooms not cleared yet (one room's own entrants may be in it)
local function unclearedTile(push, i, allow)
	local r = push.B.roomOf[i]

	if not r or not push.roomIdx[r.id] then
		return false
	end

	local j = push.roomIdx[r.id]

	return not push.cleared[j] and j ~= allow
end

-- A man who stays put (room keeper, hallway holder) must not stand in a traffic lane: the straight lines between a
-- room's doorways, or a doorway itself (the outbuilding's entry corridor jammed on a keeper standing at its corner).
local LANE_CLEAR, DOOR_CLEAR = 40, 48

local function outOfTraffic(push, x, y)
	local B = push.B
	local room = B.roomOf[B.g.index(x, y)]

	if not room then
		return x, y
	end

	local doors = {}

	for _, l in ipairs(push.links or {}) do
		if l.a == room or l.b == room then
			doors[#doors + 1] = l.e
		end
	end

	for _, en in ipairs(push.B and push.entrancesOf and push.entrancesOf[room] or {}) do
		doors[#doors + 1] = en
	end

	-- the lanes: shortest walks over the room's floor between each pair of its doorways (an L-shaped corridor's lane
	-- turns its corner), cached per room
	push.lanes = push.lanes or {}
	local lane = push.lanes[room]

	if not lane then
		lane = {}
		push.lanes[room] = lane

		local W = B.g.W

		local function inRoom(i)
			return B.roomOf[i] == room or B.doorOf[i] ~= nil
		end

		for a = 1, #doors do
			for z = a + 1, #doors do
				local s0, s1 = B.g.index(doors[a].x, doors[a].y), B.g.index(doors[z].x, doors[z].y)
				local prev, q, h = { [s0] = s0 }, { s0 }, 1

				while h <= #q and not prev[s1] do
					local c = q[h]
					h = h + 1

					for _, n in ipairs({ c + 1, c - 1, c + W, c - W }) do
						if not prev[n] and (inRoom(n) or n == s1) and (B.m.walk(n) or B.doorOf[n]) then
							prev[n] = c
							q[#q + 1] = n
						end
					end
				end

				local c = prev[s1] and s1

				while c and c ~= s0 do
					lane[c] = true
					c = prev[c]
				end
			end
		end
	end

	local function clearance(px, py)
		local m = 1e9

		for _, d in ipairs(doors) do
			m = math.min(m, math.sqrt((d.x - px) ^ 2 + (d.y - py) ^ 2) - (DOOR_CLEAR - LANE_CLEAR))
		end

		local c0 = B.g.index(px, py)

		for dy = -4, 4 do
			for dx = -4, 4 do
				local i = c0 + dy * B.g.W + dx

				if lane[i] then
					local tx, ty = B.g.centre(i)

					m = math.min(m, math.sqrt((tx - px) ^ 2 + (ty - py) ^ 2))
				end
			end
		end

		return m
	end

	if clearance(x, y) >= LANE_CLEAR then
		return x, y
	end

	local bx, by, bc = x, y, clearance(x, y)

	for _, r in ipairs({ 16, 32, 48, 64, 80, 96, 112 }) do
		for k = 0, 11 do
			local a = k * math.pi / 6
			local px, py = x + math.cos(a) * r, y + math.sin(a) * r
			local i = B.g.index(px, py)

			-- room for a body: the tile and its 8 neighbours free (furniture makes a spot unreachable)
			local W = B.g.W
			local roomy = true

			for _, n in ipairs({ i, i + 1, i - 1, i + W, i - W, i + W + 1, i + W - 1, i - W + 1, i - W - 1 }) do
				if not B.m.walk(n) then
					roomy = false
				end
			end

			if roomy and B.roomOf[i] == room and not B.doorOf[i] then
				local c = clearance(px, py)

				if c >= LANE_CLEAR then
					return px, py
				end

				if c > bc then
					bx, by, bc = px, py, c
				end
			end
		end
	end

	return bx, by
end

T.outOfTraffic = outOfTraffic

-- a room no wider than ~3 tiles on average (tiles / longest side): a corridor
function T.narrow(push, id)
	push.narrowOf = push.narrowOf or {}

	if push.narrowOf[id] ~= nil then
		return push.narrowOf[id]
	end

	local r

	for _, rr in ipairs(push.B.rooms or {}) do
		if rr.id == id then
			r = rr
		end
	end

	local res = false

	if r and #r.tiles > 0 then
		local W = push.B.g.W
		local x0, y0, x1, y1 = 1e9, 1e9, -1e9, -1e9

		for _, i in ipairs(r.tiles) do
			local cx, cy = i % W, math.floor(i / W)

			x0, y0, x1, y1 = math.min(x0, cx), math.min(y0, cy), math.max(x1, cx), math.max(y1, cy)
		end

		local long = math.max(x1 - x0 + 1, y1 - y0 + 1)
		local wide = math.min(x1 - x0 + 1, y1 - y0 + 1)

		-- straight corridor, or an L whose arms are thin
		res = #r.tiles / long <= 3.2 or #r.tiles / (long + wide) <= 3.2
	end

	push.narrowOf[id] = res

	return res
end

-- walking distance (px) along the game's own path (synchronous main pathfinder), straight line x1.5 if none
function T.walkDist(g, x, y)
	local d = T._walkDist(g, x, y)

	-- (tests: every distance the plan asked for, to compare the game with the sim)
	if T.dbgWalk then
		local gx, gy = g:getCenter()

		T.dbgWalk[#T.dbgWalk + 1] = string.format("W %s %.1f %.1f %.1f %.1f %.1f", g:getID(), gx, gy, x, y, d)
	end

	return d
end

-- tile offsets within 2 tiles, nearest first
local RING2 = {}

for dx = -2, 2 do
	for dy = -2, 2 do
		RING2[#RING2 + 1] = { dx, dy }
	end
end

table.sort(RING2, function(p, q)
	return p[1] ^ 2 + p[2] ^ 2 < q[1] ^ 2 + q[2] ^ 2
end)

-- the game's path between two grid tiles; when the start or end tile gives none (a seated goon's chair boxed in by
-- his table, a spot against a wall), from the tiles around them (start within 2 tiles, end within 1). nil if none.
function T.findPath(ax, ay, bx, by)
	for _, d in ipairs(RING2) do
		for _, e in ipairs({ { 0, 0 }, { 1, 0 }, { -1, 0 }, { 0, 1 }, { 0, -1 } }) do
			local ok, p = pcall(game.getPath, ax + d[1], ay + d[2], bx + e[1], by + e[2])

			if ok and type(p) == "table" and #p > 0 then
				return p
			end
		end
	end
end

function T._walkDist(g, x, y)
	local gx, gy = g:getCenter()
	local grid = g.grid
	local straight = math.sqrt((x - gx) ^ 2 + (y - gy) ^ 2)

	if not (grid and game.getPath and game.mainPathfinder) then
		return straight * 1.5
	end

	local sx, sy = grid:worldToGrid(gx, gy)
	local ex, ey = grid:worldToGrid(x, y)
	local path = T.findPath(sx, sy, ex, ey)

	if not path then
		return straight * 1.5
	end

	local d, px, py = 0, sx, sy

	for _, i in ipairs(path) do
		local cx, cy = grid:convertIndexToCoordinates(i)

		d = d + math.sqrt((cx - px) ^ 2 + (cy - py) ^ 2) * 16
		px, py = cx, cy
	end

	return d
end

-- a point a body can stand on: the tile and its 8 neighbours free (a point of domination behind a desk jammed both
-- entrants of the outbuilding's office for 13 s); nearest such tile in the same room, else the point itself
function T.roomySpot(push, x, y)
	local B = push.B
	local W = B.g.W
	local room = B.roomOf[B.g.index(x, y)]

	local function ok(i)
		if not B.m.walk(i) or B.roomOf[i] ~= room then
			return false
		end

		for _, n in ipairs({ i + 1, i - 1, i + W, i - W, i + W + 1, i + W - 1, i - W + 1, i - W - 1 }) do
			if not B.m.walk(n) and not B.doorOf[n] then
				return false
			end
		end

		return true
	end

	if ok(B.g.index(x, y)) then
		return x, y
	end

	for _, r in ipairs({ 12, 24, 36, 48, 64 }) do
		for k = 0, 11 do
			local a = k * math.pi / 6
			local px, py = x + math.cos(a) * r, y + math.sin(a) * r

			if ok(B.g.index(px, py)) then
				return px, py
			end
		end
	end

	return x, y
end

local function grow(job, push)
	local st = job.st
	local spots = st.spots
	local wantIn = inBuilding(push, spots[1].x, spots[1].y)
	local tries = 0

	while #spots < #job.members and tries < 40 do
		tries = tries + 1

		local base = spots[(tries - 1) % #spots + 1]

		for _, back in ipairs({ 40, 80, 120 }) do
			local x, y = base.x - base.fx * back, base.y - base.fy * back
			local i = push.B.g.index(x, y)
			local ok = push.B.m.walk(i) and inBuilding(push, x, y) == wantIn and not unclearedTile(push, i)

			for _, o in ipairs(spots) do
				if (o.x - x) ^ 2 + (o.y - y) ^ 2 < 24 ^ 2 then
					ok = false
				end
			end

			if ok then
				spots[#spots + 1] = { x = x, y = y, fx = base.fx, fy = base.fy }
				break
			end
		end
	end

	while #spots < #job.members do
		spots[#spots + 1] = spots[#spots]
	end
end

stackOn = function(push, job, spots)
	local copy = {}

	for k, s in ipairs(spots) do
		copy[k] = { x = s.x, y = s.y, fx = s.fx, fy = s.fy }
	end

	job.st = { spots = copy, owner = {}, order = {}, next = 0 }

	for _, g in ipairs(job.members) do
		g._hcTask = "stack"
	end

	grow(job, push)

	-- anyone else (the door's holders, a keeper) whose spot is on this stack moves off it
	local mine = {}

	for _, g in ipairs(job.members) do
		mine[g] = true
	end

	-- the routes the stackers will walk (the game's own paths, members to the front spot)
	local route = {}

	for _, g in ipairs(job.members) do
		local grid = g.grid

		if grid and game.getPath and game.mainPathfinder and not g.dead then
			local gx, gy = g:getCenter()
			local sx, sy = grid:worldToGrid(gx, gy)
			local ex, ey = grid:worldToGrid(job.st.spots[1].x, job.st.spots[1].y)
			local ok, path = pcall(game.getPath, sx, sy, ex, ey)

			if ok and type(path) == "table" then
				for _, i in ipairs(path) do
					local cx, cy = grid:convertIndexToCoordinates(i)

					route[#route + 1] = { x = cx * 16 - 8, y = cy * 16 - 8 }
				end
			end
		end
	end

	local function onStack(x, y)
		for _, sp in ipairs(job.st.spots) do
			if (sp.x - x) ^ 2 + (sp.y - y) ^ 2 < 44 ^ 2 then
				return true
			end
		end

		for _, p in ipairs(route) do
			if (p.x - x) ^ 2 + (p.y - y) ^ 2 < 32 ^ 2 then
				return true
			end
		end

		return false
	end

	for _, o in ipairs(push.all) do
		local gl = not mine[o] and not o.dead and o._hcGoal

		if gl and onStack(gl.x, gl.y) then
			for _, r in ipairs({ 48, 64, 80, 96, 128, 160, 200 }) do
				local moved = false

				for k = 0, 11 do
					local a = k * math.pi / 6
					local px, py = gl.x + math.cos(a) * r, gl.y + math.sin(a) * r
					local i = push.B.g.index(px, py)

					-- (and not onto another man's spot: two door holders were moved 8 px apart and jostled)
					local clash = false

					for _, q in ipairs(push.all) do
						local qg = q ~= o and q._hcGoal

						if qg and (qg.x - px) ^ 2 + (qg.y - py) ^ 2 < SPOT_APART ^ 2 then
							clash = true
						end
					end

					if not moved and not clash and push.B.m.walk(i) and not push.B.doorOf[i] and not onStack(px, py)
						and (inBuilding(push, px, py) == inBuilding(push, gl.x, gl.y)) and not unclearedTile(push, i) then
						gl.x, gl.y, gl.asked, gl.near = px, py, nil, nil
						moved = true
					end
				end

				if moved then
					break
				end
			end
		end
	end
end

-- Spots for several men at once (Tim 2026-11-26: no further man walking through a closer one to his spot): the
-- cheapest man-spot pairs first, then swap any two whose straight lines cross or whose swap shortens the total walk,
-- until nothing changes. cost(i, k) = man i to spot k. Returns { [i] = k }.
local function segCross(ax, ay, bx, by, cx, cy, dx, dy)
	local function side(px, py, qx, qy, rx, ry)
		return (qx - px) * (ry - py) - (qy - py) * (rx - px)
	end

	return side(ax, ay, bx, by, cx, cy) * side(ax, ay, bx, by, dx, dy) < 0
		and side(cx, cy, dx, dy, ax, ay) * side(cx, cy, dx, dy, bx, by) < 0
end

function T.assignSpots(men, spots, cost)
	local C, out, usedM, usedS = {}, {}, {}, {}

	for i = 1, #men do
		C[i] = {}

		for k = 1, #spots do
			C[i][k] = cost(i, k)
		end
	end

	for _ = 1, math.min(#men, #spots) do
		local bi, bk, bc

		for i = 1, #men do
			if not usedM[i] then
				for k = 1, #spots do
					if not usedS[k] and (not bc or C[i][k] < bc) then
						bi, bk, bc = i, k, C[i][k]
					end
				end
			end
		end

		out[bi], usedM[bi], usedS[bk] = bk, true, true
	end

	for _ = 1, 20 do
		local changed = false

		for i = 1, #men do
			for j = i + 1, #men do
				local a, b = out[i], out[j]

				if a and b then
					local mi, mj = men[i], men[j]
					local ix, iy = mi:getCenter()
					local jx, jy = mj:getCenter()
					local cross = segCross(ix, iy, spots[a].x, spots[a].y, jx, jy, spots[b].x, spots[b].y)

					if cross or C[i][b] + C[j][a] < C[i][a] + C[j][b] - 1 then
						out[i], out[j], changed = b, a, true
					end
				end
			end
		end

		if not changed then
			break
		end
	end

	return out
end

stackUpdate = function(push, job)
	local st = job.st

	if now() < st.next then
		return
	end

	st.next = now() + 0.25

	local first = st.spots[1]

	-- form up at the door (Tim): the shortest walk to spot 1 (the game's own pathfinder) takes spot 1, the next spot 2...;
-- they go at once, the ones behind follow the man ahead (file), standing men are walked around; latecomers (joined
-- after) take the next free spot at the back
	local mine, list = {}, {}

	for _, g in pairs(st.owner) do
		mine[g] = true
	end

	for _, g in ipairs(job.members) do
		if not mine[g] and not g.dead then
			list[#list + 1] = { g = g, d = T.walkDist(g, first.x, first.y) }
		end
	end

	table.sort(list, function(p, q)
		return p.d < q.d
	end)


	-- (the free spots, front first, to the new men together: no man's line crosses another's, no man walks through a
	-- closer one to a spot further on)
	local freeK, men = {}, {}

	for k = 1, #st.spots do
		if not st.owner[k] then
			freeK[#freeK + 1] = st.spots[k]
			freeK[#freeK].k = k
		end
	end

	for _, e in ipairs(list) do
		men[#men + 1] = e.g
	end

	local pick

	if T.BLOB.assignStack and #freeK > 0 then
		-- first there, furthest in: in order of arrival at the stack (walk to its nearest end), each man takes the free
		-- spot furthest along his way (the front when coming from behind the stack, the back when coming past the
		-- door), so nobody walks past a man already standing. (Least total walk gave the nearest man a back spot and
		-- the next one walked through him: 12 contacts in the suite instead of 3)
		pick = {}

		local order, taken = {}, {}

		for i, g in ipairs(men) do
			local d1 = T.walkDist(g, freeK[1].x, freeK[1].y)
			local dn = T.walkDist(g, freeK[#freeK].x, freeK[#freeK].y)

			order[#order + 1] = { i = i, eta = math.min(d1, dn) }
		end

		table.sort(order, function(p, q)
			return p.eta < q.eta
		end)

		for _, o in ipairs(order) do
			local bk, bd

			for k = 1, #freeK do
				if not taken[k] then
					local d = T.walkDist(men[o.i], freeK[k].x, freeK[k].y)

					if not bd or d > bd then
						bk, bd = k, d
					end
				end
			end

			if bk then
				pick[o.i], taken[bk] = bk, true
			end
		end
	else
		pick = {}

		for i = 1, #men do
			pick[i] = i <= #freeK and i or nil -- (as before: the list is by walk to spot 1, spots front first)
		end
	end

	for i, g in ipairs(men) do
		local f = pick[i] and freeK[pick[i]]

		if f then
			st.owner[f.k] = g
			goTo(g, f.x, f.y, f.fx, f.fy)
			g._hcTask = "stack"
		end
	end

	for k = 1, #st.spots do
		local g = st.owner[k]

		if g and g._hcTask == "stack" then
			g._hcAhead = k > 1 and st.owner[k - 1] or nil -- the chain: follow the man with the spot ahead
		end
	end

	-- numbers by arrival (Tim)
	local listed = {}

	for _, g in ipairs(st.order) do
		listed[g] = true
	end

	for _, g in pairs(st.owner) do
		if not listed[g] and g._hcTask == "stack" and arrived(g) then
			st.order[#st.order + 1] = g
		end
	end
end

stacked = function(job)
	local out = {}

	for _, g in ipairs(job.st.order) do
		if not g.dead and g._hcTask == "stack" and arrived(g) then
			out[#out + 1] = g
		end
	end

	return out
end

need = function(push, j, avail)
	local rm = push.plan.rooms[j]

	if rm.small then
		return math.min(2, avail) -- #1 in, #2 covers from the door frame
	end

	-- a corridor (2-3 tiles wide on average): two go in, the rest come through it afterwards (4 jammed it)
	if T.narrow(push, rm.room) then
		return math.min(2, avail)
	end

	return math.min(j == 1 and 4 or 2, avail)
end

-- Window team: wait beside a window of this job's room (back to the wall), peek as its door opens.
windowPlan = function(push, job)
	local rm = push.plan.rooms[job.k]
	local free = {}

	for _, s in ipairs(rm.windows or {}) do
		free[#free + 1] = s
	end

	local targets = {}

	for _, g in ipairs(push.wteam) do
		if not g.dead then
			local x, y = g:getCenter()
			local best, bi, br, bd

			for i, s in ipairs(free) do
				for _, rdy in ipairs(s.ready and #s.ready > 0 and s.ready or { { x = s.rx, y = s.ry } }) do
					local d = math.sqrt((rdy.x - x) ^ 2 + (rdy.y - y) ^ 2) * 1.3

					if d <= WIN_WALK and (not bd or d < bd) then
						best, bi, br, bd = s, i, rdy, d
					end
				end
			end

			if best then
				table.remove(free, bi)
				goTo(g, br.x, br.y, -best.fx, -best.fy)
				g._hcTask = "window ready"
				targets[g] = best
			end
		end
	end

	if next(targets) then
		push.win = { job = job.k, targets = targets, t0 = now() }
		say(push, string.format("window team: ready beside room %d's windows", job.k))
	end
end

windowReady = function(push, job)
	if not push.win or push.win.job ~= job.k then
		return true
	end

	if now() - push.win.t0 > WIN_WAIT then
		return true -- can't get there (the game's own pathing): the door doesn't wait forever
	end

	for g in pairs(push.win.targets) do
		if not g.dead and not arrived(g) then
			return false
		end
	end

	return true
end

local function busy(push)
	local b = {}

	for _, job in pairs(push.jobs) do
		for _, g in ipairs(job.members) do
			b[g] = true
		end
	end

	for g in pairs(push.keepers) do
		b[g] = true
	end

	for _, g in ipairs(push.wteam) do
		b[g] = true
	end

	return b
end

-- Not everyone goes in (isolate / support / clear): a small building holds one goon per 50 floor tiles (3-8); the
-- rest stay outside as security instead of clogging its hallways.
function T.roomInside(push)
	local cap = push.capacity or 8
	local n = 0

	for _, g in ipairs(push.inside) do
		if not g.dead then
			n = n + 1
		end
	end

	return cap - n
end

local function idle(push)
	local b, out = busy(push), {}

	for _, g in ipairs(push.inside) do
		if not g.dead and not b[g] then
			out[#out + 1] = g
		end
	end

	return out
end

local function frontier(push)
	local out = {}

	for j, rm in ipairs(push.plan.rooms) do
		local from = rm.from and push.roomIdx[rm.from]

		if not push.cleared[j] and not push.jobs[j] and (j == 1 or (from and push.cleared[from])) then
			out[#out + 1] = j
		end
	end

	return out
end

local function newJob(push, j, members)
	local rm = push.plan.rooms[j]
	local job = { k = j, members = members, phase = "stack", tp = now(), entrants = {} }
	local spots = {}

	if #rm.stack > 0 then
		spots = rm.stack
	elseif j == 1 then
		for _, s in ipairs(push.plan.stack) do
			spots[#spots + 1] = s
		end

		table.sort(spots, function(p, q)
			return p.n < q.n
		end)
	else
		spots = { { x = rm.dx - rm.inX * 24, y = rm.dy - rm.inY * 24, fx = rm.inX, fy = rm.inY } }
	end

	push.jobs[j] = job
	stackOn(push, job, spots)

	if #push.wteam > 0 and not push.win and rm.windows and #rm.windows > 0 then
		windowPlan(push, job)
	end

	local ids = {}

	for _, g in ipairs(members) do
		ids[#ids + 1] = g:getID()
	end

	say(push, string.format("room %d: %d assigned (%s)", j, #members, table.concat(ids, ",")))
	push.holdsDirty = true
end

-- Teams (Tim 2026-11-25): goons inside work in fixed pairs for the whole push; a room gets whole pairs (room 1:
-- two pairs, the rest one), the pair walks to the next door together, waits at the stack together and goes in
-- together. A goon whose partner is gone (dead, kept in a room, outside) pairs up with the nearest other loner.
local PAIR_MAX = 300 -- px: men further apart than this aren't paired (yet)

local function repair(push)
	local single = {}

	for _, g in ipairs(push.inside) do
		local b = g._hcBuddy

		if not g.dead and not push.keepers[g] and (not b or b.dead or push.keepers[b] or b._hcBuddy ~= g) then
			g._hcBuddy = nil
			single[#single + 1] = g
		end
	end

	-- closest two first, then the next closest (in list order the first men took their nearest and the last two were
	-- paired whatever the distance: goon_44, 700 px out, with goon_88 at the house)
	while #single >= 2 do
		local bi, bj, bd

		for i = 1, #single - 1 do
			local ax, ay = single[i]:getCenter()

			for j = i + 1, #single do
				local ox, oy = single[j]:getCenter()
				local d = (ox - ax) ^ 2 + (oy - ay) ^ 2

				if not bd or d < bd then
					bi, bj, bd = i, j, d
				end
			end
		end

		-- (only men near each other: a man far out stays single until he's here, not holding a partner back)
		if bd > PAIR_MAX ^ 2 then
			break
		end

		local b = table.remove(single, bj)
		local a = table.remove(single, bi)

		a._hcBuddy, b._hcBuddy = b, a
	end
end

T.repair = repair

local function schedule(push)
	repair(push)

	for _, j in ipairs(frontier(push)) do
		if j ~= 1 and not push.cleared[1] then
			break
		end

		local avail = idle(push)
		local full = need(push, j, 99)

		-- two stacks in one narrow hallway jam it: a second room starts in parallel only if its door is 200 px clear
		local crowded = false
		local rmj = push.plan.rooms[j]

		for k in pairs(push.jobs) do
			local o = push.plan.rooms[k]

			if (o.dx - rmj.dx) ^ 2 + (o.dy - rmj.dy) ^ 2 < 200 ^ 2 then
				crowded = true
			end
		end

		if not crowded and (#avail >= full or (not next(push.jobs) and #avail > 0)) then
			local rm = push.plan.rooms[j]

			-- units: a pair whose both men are free, else a single; the units nearest the door first
			local free, units, seen = {}, {}, {}

			for _, g in ipairs(avail) do
				free[g] = true
			end

			for _, g in ipairs(avail) do
				if not seen[g] then
					seen[g] = true

					local u = { g }
					local b = g._hcBuddy

					if b and free[b] and not seen[b] then
						seen[b] = true
						u[2] = b
					end

					-- (a unit is as far as its farthest man: the stack waits for him. By the pair's middle, a far man
					-- with a near partner looked close and got the first room)
					-- (walking distance: straight-line, a pair behind the street wall looked near and walked round)
					u.d = 0

					for _, m in ipairs(u) do
						u.d = math.max(u.d, T.walkDist(m, rm.dx, rm.dy))
					end
					units[#units + 1] = u
				end
			end

			table.sort(units, function(p, q)
				if #p ~= #q then
					return #p > #q -- whole pairs first
				end

				return p.d < q.d
			end)

			local members, want = {}, need(push, j, #avail)

			for _, u in ipairs(units) do
				if #members >= want then
					break
				end

				for _, m in ipairs(u) do
					members[#members + 1] = m
				end
			end

			newJob(push, j, members)
		end
	end
end

-- Hallway holds: from cleared rooms, the spots and fixed aims that see the most of the uncleared rooms.
local function bestHolds(push, n)
	local B = push.B
	local weight, any = {}, false

	for j, rm in ipairs(push.plan.rooms) do
		if not push.cleared[j] then
			local wgt = push.jobs[j] and 0.5 or 2

			for _, i in ipairs(B.rooms[rm.room].tiles) do
				weight[i], any = wgt, true
			end
		end
	end

	if not any or n <= 0 then
		return {}
	end

	local cand = {}

	for j, rm in ipairs(push.plan.rooms) do
		if push.cleared[j] then
			local r = B.rooms[rm.room]

			for _, i in ipairs(r.tiles) do
				local W = B.g.W

				if B.m.walk(i + 1) and B.m.walk(i - 1) and B.m.walk(i + W) and B.m.walk(i - W) then
					local x, y = B.g.centre(i)
					local ok, near = true, math.huge

					for k2, o in ipairs(push.plan.rooms) do
						local dd = (x - o.dx) ^ 2 + (y - o.dy) ^ 2

						if dd < 40 ^ 2 then
							ok = false
						end

						if not push.cleared[k2] then
							near = math.min(near, dd)
						end
					end

					if ok then
						cand[#cand + 1] = { x = x, y = y, near = near }
					end
				end
			end
		end
	end

	table.sort(cand, function(p, q)
		return p.near < q.near
	end)

	local open = {}

	for _, id in ipairs(push.opened) do
		open[id] = true
	end

	local covered, out = {}, {}

	for _ = 1, n do
		local best, bs

		for k = 1, math.min(HOLD_CAND, #cand) do
			local c = cand[k]
			local free = true

			for _, o in ipairs(out) do
				if (o.x - c.x) ^ 2 + (o.y - c.y) ^ 2 < 72 ^ 2 then
					free = false
				end
			end

			-- not on top of a stack or a man who stays (keeper)
			for _, job in pairs(push.jobs) do
				for _, sp in ipairs(job.st and job.st.spots or {}) do
					if (sp.x - c.x) ^ 2 + (sp.y - c.y) ^ 2 < 48 ^ 2 then
						free = false
					end
				end
			end

			for kg in pairs(push.keepers or {}) do
				local kx, ky = kg:getCenter()

				if (kx - c.x) ^ 2 + (ky - c.y) ^ 2 < 48 ^ 2 then
					free = false
				end
			end

			if free then
				for a = 0, 11 do
					local ang = a * math.pi / 6
					local seen = H.visible(B, c.x, c.y, ang, math.rad(100), 340, open)
					local s = 0

					for i in pairs(seen) do
						if not covered[i] then
							s = s + (weight[i] or 0)
						end
					end

					if not bs or s > bs then
						best, bs = { x = c.x, y = c.y, a = ang, seen = seen }, s
					end
				end
			end
		end

		if not best or bs <= 0 then
			break
		end

		for i in pairs(best.seen) do
			covered[i] = true
		end

		out[#out + 1] = best
	end

	return out
end

local function placeHolds(push)
	push.holdsDirty = false

	local free = idle(push)

	if not push.cleared[1] then
		return -- before the entry everyone not stacking stays where the plan put them
	end

	local spots = bestHolds(push, #free)

	-- (all spots to all free men together, no crossing lines: one by one, each spot's nearest man walked through others)
	local pick = T.BLOB.assignHold and T.assignSpots(free, spots, function(i, k)
		local x, y = free[i]:getCenter()

		return math.sqrt((x - spots[k].x) ^ 2 + (y - spots[k].y) ^ 2)
	end)

	if not pick then
		-- (as before: each spot in turn to its nearest free man)
		pick = {}

		local left = {}

		for i = 1, #free do
			left[i] = true
		end

		for k, sp in ipairs(spots) do
			local bi, bd

			for i in pairs(left) do
				local x, y = free[i]:getCenter()
				local d = (x - sp.x) ^ 2 + (y - sp.y) ^ 2

				if not bd or d < bd then
					bi, bd = i, d
				end
			end

			if bi then
				pick[bi], left[bi] = k, nil
			end
		end
	end

	for i, g in ipairs(free) do
		local s = pick[i] and spots[pick[i]]

		if s then
			local hx, hy = outOfTraffic(push, s.x, s.y)

			goTo(g, hx, hy, math.cos(s.a), math.sin(s.a))
			g._hcTask = "hall"
		end
	end

	if #spots > 0 then
		say(push, string.format("hallway holds: %d placed for the best cover", #spots))
	end
end

local function goJob(push, job)
	local j = job.k
	local rm = push.plan.rooms[j]
	local ents = {}

	for _, g in ipairs(stacked(job)) do
		if #ents < need(push, j, #job.members) then
			ents[#ents + 1] = g
		end
	end

	if #ents == 0 then
		ents[1] = job.st.owner[1] or job.members[1]
	end

	job.entrants = ents

	local dom = #rm.dom > 0 and rm.dom or { { x = rm.cx, y = rm.cy, fx = rm.inX, fy = rm.inY } }
	local ux, uy = -rm.inY, rm.inX

	local function side(x, y)
		return (x - rm.dx) * ux + (y - rm.dy) * uy >= 0 and 1 or -1
	end

	-- #1 crosses to the far side (crisscross), #2 the other point (button hook / crisscross), #3/#4 short
	local assign, used = {}, {}
	local x1, y1 = ents[1]:getCenter()

	for k = 1, math.min(2, #dom) do
		if not assign[1] and side(dom[k].x, dom[k].y) ~= side(x1, y1) then
			assign[1], used[k] = dom[k], true
		end
	end

	if not assign[1] then
		assign[1], used[1] = dom[1], true
	end

	for k = 1, math.min(2, #dom) do
		if not assign[2] and not used[k] then
			assign[2], used[k] = dom[k], true
		end
	end

	for e = 3, 4 do
		local lead = assign[e - 2]

		for k = 3, #dom do
			if not assign[e] and not used[k] and lead and side(dom[k].x, dom[k].y) == side(lead.x, lead.y) then
				assign[e], used[k] = dom[k], true
			end
		end
	end

	-- no crossing inside: an entrant's line from the doorway to his point must stay 30 px clear of the points of the
	-- men in before him (they stand there by then); swap points when it doesn't (two entrants ran into each other)
	local vx0, vy0 = rm.dx + rm.inX * 12, rm.dy + rm.inY * 12

	local function nearSeg(p, q, r)
		local ux, uy = q.x - p.x, q.y - p.y
		local L = ux * ux + uy * uy
		local t = L > 0 and math.max(0, math.min(1, ((r.x - p.x) * ux + (r.y - p.y) * uy) / L)) or 0

		return (p.x + ux * t - r.x) ^ 2 + (p.y + uy * t - r.y) ^ 2 < 30 ^ 2
	end

	local function crosses(e)
		local pe = assign[e]

		if not pe then
			return false
		end

		for k = 1, e - 1 do
			if assign[k] and nearSeg({ x = vx0, y = vy0 }, pe, assign[k]) then
				return true
			end
		end

		return false
	end

	for e = 2, #ents do
		if crosses(e) then
			for k = 1, e - 1 do
				if assign[k] then
					assign[k], assign[e] = assign[e], assign[k]

					local bad = false

					for m = 2, e do
						bad = bad or crosses(m)
					end

					if not bad then
						break
					end

					assign[k], assign[e] = assign[e], assign[k]
				end
			end
		end
	end

	local extras = 0

	for e, g in ipairs(ents) do
		local x, y = g:getCenter()

		if (rm.small or T.narrow(push, rm.room)) and e == 2 then -- small or narrow: #2 covers from the door frame
			local sd = side(x, y)
			local cx, cy = rm.dx - rm.inX * 18 + ux * sd * 20, rm.dy - rm.inY * 18 + uy * sd * 20

			if not push.B.m.walk(push.B.g.index(cx, cy)) then
				cx, cy = x, y
			end

			goTo(g, cx, cy, rm.cx - cx, rm.cy - cy, ENTRY_GAP)
		else
			local p = assign[e]

			if not p then
				local sd = extras % 2 == 0 and 1 or -1

				extras = extras + 1
				p = { x = rm.dx + rm.inX * 30 + ux * sd * 26, y = rm.dy + rm.inY * 30 + uy * sd * 26, fx = dom[1].fx, fy = dom[1].fy }
			end

			local px, py = T.roomySpot(push, p.x, p.y)

			goTo(g, px, py, p.fx, p.fy, ENTRY_GAP * (e - 1), { x = rm.dx + rm.inX * 12, y = rm.dy + rm.inY * 12 })
		end

		g._hcTask = "dom"
		g._hcEntry = e
	end

	-- the window team peeks exactly as #1 opens the door
	if push.win and push.win.job == j then
		local atDoor = math.sqrt((x1 - rm.dx) ^ 2 + (y1 - rm.dy) ^ 2) / (ents[1].RUN_SPEED or 80) + 0.3

		for g, s in pairs(push.win.targets) do
			local x, y = g:getCenter()
			local stepT = math.sqrt((s.x - x) ^ 2 + (s.y - y) ^ 2) / (g.RUN_SPEED or 80)

			goTo(g, s.x, s.y, s.fx, s.fy, math.max(0, atDoor - stepT))
			g._hcTask = "window"
		end
	end

	push.opened[#push.opened + 1] = rm.door
	openDoor(push, rm.door) -- the team goes in: the doorway is open to pathing again
	job.phase, job.tp = "entering", now()
	say(push, string.format("room %d/%d: %d in%s", j, #push.plan.rooms, #ents, push.win and push.win.job == j and " + window team looks in" or ""))
end

local function finishJob(push, job)
	local j = job.k

	push.cleared[j] = true
	push.jobs[j] = nil
	say(push, string.format("room %d clear", j))

	-- doors between two cleared rooms are free to path through again
	for _, l in ipairs(push.links or {}) do
		local a, z = push.roomIdx[l.a.id], push.roomIdx[l.b.id]

		if a and z and push.cleared[a] and push.cleared[z] then
			openDoor(push, l.e.id)
		end
	end

	if push.win and push.win.job == j then
		push.win = nil

		-- no room left with windows: the window team comes inside
		local more = false

		for k, rm in ipairs(push.plan.rooms) do
			if not push.cleared[k] and rm.windows and #rm.windows > 0 then
				more = true
			end
		end

		if not more then
			local n = 0

			for _, g in ipairs(push.wteam) do
				if T.roomInside(push) > 0 then
					push.inside[#push.inside + 1] = g
					n = n + 1
				else
					g._hcTask = "outside" -- the building is full: security outside, where he is
				end
			end

			push.wteam = {}
			say(push, string.format("window team: no windows left, %d join inside", n))
		end
	end

	if j == 1 then -- the first room is clear: the outside holders come in to hold the hallways (if there is room)
		for _, h in ipairs(push.plan.hold) do
			local g = push.byId[h.who]

			if g and not g.dead and T.roomInside(push) > 0 then
				push.inside[#push.inside + 1] = g
			end
		end

		say(push, "holders come inside to hold the hallways")
	end

	local nxt = frontier(push)
	local want = nxt[1] and need(push, nxt[1], 99) or 0

	-- a keeper only in a dead-end room: one standing in a corridor or hallway (a room others pass through) was walked
	-- into by every stack after it (crossings.py: 14 of 32 contacts)
	local rmf = push.plan.rooms[j]
	local doorsOf = 0

	for _, l in ipairs(push.links or {}) do
		if l.a.id == rmf.room or l.b.id == rmf.room then
			doorsOf = doorsOf + 1
		end
	end

	for _ in ipairs(push.entrancesOf and push.entrancesOf[(function()
		for _, rr in ipairs(push.B.rooms or {}) do
			if rr.id == rmf.room then
				return rr
			end
		end
	end)()] or {}) do
		doorsOf = doorsOf + 1
	end

	local passage = doorsOf > 1 or T.narrow(push, rmf.room)

	if not passage and rmf.tiles >= LARGE_TILES and #idle(push) + #job.members - 1 >= math.max(2, want) then
		for _, g in ipairs(job.entrants) do
			if not g.dead and not push.keepers[g] and g._hcTask == "dom" then
				push.keepers[g] = true
				g._hcTask = "keep"

				-- out of the lanes between the room's doors, watching the room's way in
				local gx, gy = g:getCenter()
				local kx, ky = outOfTraffic(push, gx, gy)
				local rmk = push.plan.rooms[j]

				goTo(g, kx, ky, rmk.dx - kx, rmk.dy - ky)
				say(push, string.format("  %s stays in room %d (large)", g:getID(), j))
				break
			end
		end
	end

	for _, g in ipairs(job.members) do
		if not push.keepers[g] then
			g._hcTask = "idle"
		end
	end

	push.holdsDirty = true
end

local function stepPush(push)
	local t = now()

	-- doors the push opened stay open (Tim): the game only auto-closes doors an NPC opened (interactorNPC)
	for _, id in ipairs(push.doors) do
		local d = game.getObjectByID(id)

		if d and d.opened and d.interactorNPC then
			d.interactorNPC = false
		end
	end

	for _, job in pairs(push.jobs) do
		if job.phase == "stack" then
			stackUpdate(push, job)

			local ready = stacked(job)
			local limit = job.k == 1 and GATHER_MAX or RESTACK_MAX

			if (#ready >= #job.members and windowReady(push, job)) or (t - job.tp > limit and #ready > 0) then
				if #ready < #job.members then
					say(push, string.format("room %d: %d of %d stacked: go (timeout)", job.k, #ready, #job.members))
				end

				goJob(push, job)
			end
		elseif job.phase == "entering" then
			local done = true

			for _, g in ipairs(job.entrants) do
				if not g.dead and not arrived(g) then
					done = false
				end
			end

			if done or t - job.tp > ENTER_MAX then
				job.phase, job.tp = "dominate", t
			end
		elseif job.phase == "dominate" and t - job.tp >= DOM_HOLD then
			finishJob(push, job)
		end
	end

	local all = true

	for j = 1, #push.plan.rooms do
		if not push.cleared[j] then
			all = false
		end
	end

	if all then
		endPush(push, string.format("building clear in %.1f s", t - push.t0))
		return
	end

	if push.holdsDirty then
		schedule(push)
		placeHolds(push)
	end

	-- check: nobody in a room that isn't cleared, except that room's entrants once they go in (the trace reports it)
	push.trespass = push.trespass or {}

	for _, g in ipairs(push.all) do
		if not g.dead then
			local x, y = g:getCenter()
			local r = push.B.roomOf[push.B.g.index(x, y)]
			local j = r and push.roomIdx[r.id]

			if j and not push.cleared[j] then
				local job = push.jobs[j]
				local ok = false

				for _, e in ipairs(job and job.phase ~= "stack" and job.entrants or {}) do
					if e == g then
						ok = true
					end
				end

				if not ok and not push.trespass[g:getID() .. ":" .. j] then
					push.trespass[g:getID() .. ":" .. j] = true
					say(push, string.format("!! %s (%s) in room %d before it's cleared, at %.0f,%.0f", g:getID(), tostring(g._hcTask), j, x, y))
				end
			end
		end
	end

	-- for the trace / debug overlay
	local n, list = 0, {}

	for j in pairs(push.cleared) do
		n = n + 1
	end

	for j, job in pairs(push.jobs) do
		list[#list + 1] = j .. ":" .. job.phase
	end

	push.phase, push.k = #list > 0 and table.concat(list, ",") or "-", n + 1
end

-- The clear's roles and rooms from where the team stands now (at the start, or at their cordon spots)
local function applyPlan(push, B, b, team, byId, px, py)
	for _, t in ipairs(team) do
		t.x, t.y = byId[t.id]:getCenter()
	end

	local plan = H.plan(B, b, team, px, py, push.cordon and push.cordon.c.door.door.id)

	push.plan = plan
	push.doors = { plan.entrance.door }

	for _, rm in ipairs(plan.rooms) do
		push.doors[#push.doors + 1] = rm.door
	end

	-- the holders keep off the stack's line and its way back along the wall (the approach and the waiting line):
	-- in a narrow lane they stood in the only passage to the door
	local lane = {}

	for _, st in ipairs(plan.stack) do
		lane[#lane + 1] = { x = st.x, y = st.y }
	end

	local back = plan.stack[#plan.stack]

	for k = 1, 8 do
		if back then
			lane[#lane + 1] = { x = back.x - back.fx * 40 * k, y = back.y - back.fy * 40 * k }
		end
	end

	local function offLane(x, y)
		for _, p in ipairs(lane) do
			if (p.x - x) ^ 2 + (p.y - y) ^ 2 < 44 ^ 2 then
				return false
			end
		end

		return B.m.walk(B.g.index(x, y)) and not H.buildingAt(B, x, y)
	end

	for _, h in ipairs(plan.hold) do
		local hx, hy = h.x, h.y

		if not offLane(hx, hy) then
			local done = false

			for _, r in ipairs({ 24, 40, 56, 72, 96, 120 }) do
				for k = 0, 11 do
					local a = k * math.pi / 6
					local px, py = h.x + math.cos(a) * r, h.y + math.sin(a) * r

					if not done and offLane(px, py) then
						hx, hy, done = px, py, true
					end
				end
			end
		end

		goTo(byId[h.who], hx, hy, h.aimX - hx, h.aimY - hy)
	end

	push.B, push.inside, push.wteam, push.byId = B, {}, {}, byId

	-- what a moving team keeps a gun on as it passes: the building's doorways and windows
	push.openings = {}

	for _, l in ipairs(b.links or {}) do
		push.openings[#push.openings + 1] = { x = l.e.x, y = l.e.y }
	end

	for _, en in ipairs(b.entrances or {}) do
		push.openings[#push.openings + 1] = { x = en.door.x, y = en.door.y }
	end

	for _, wdw in ipairs(b.windows or {}) do
		push.openings[#push.openings + 1] = { x = wdw.x, y = wdw.y }
	end
	push.roomIdx, push.cleared, push.jobs, push.keepers, push.opened = {}, {}, {}, {}, {}

	for j, rm in ipairs(plan.rooms) do
		push.roomIdx[rm.room] = j
	end

	for _, s in ipairs(plan.stack) do
		push.inside[#push.inside + 1] = byId[s.who]
	end

	for _, id in ipairs(plan.windowTeam or {}) do
		push.wteam[#push.wteam + 1] = byId[id]
	end


	push.links = b.links
	push.capacity = math.max(3, math.min(8, math.floor((b.tiles or 400) / 50)))
	push.entrancesOf = {}

	for _, en in ipairs(b.entrances or {}) do
		local l = push.entrancesOf[en.room] or {}

		l[#l + 1] = en.door
		push.entrancesOf[en.room] = l
	end

	for _, l in ipairs(b.links) do
		blockDoor(push, l.e.id) -- every door between rooms (each opens when its room's team goes in, or both sides are clear)
	end

	for _, e in ipairs(b.entrances) do
		if e.door.id ~= plan.entrance.door then
			blockDoor(push, e.door.id) -- the other ways in
		end
	end

	say(push, string.format("push on building %d: %d rooms, %d stack, %d hold, %d window", b.id, #plan.rooms, #plan.stack,
		#plan.hold, #push.wteam))
	schedule(push)
end

-- The cordon (Tim 2026-11-27: first everyone in position outside, then the clear): houses.lua's cordon (door group +
-- the windows that see the most floor), waiting spots out of view of every opening, and the move-in order with start
-- delays that keep the walks apart. When all are there (or CORDON_MAX), the clear plans its roles from those spots.
T.CORDON = true
local CORDON_MAX = 20 -- s (Tim): the door group waits for everyone in position, at most this long
local CORDON_HOLD = 2 -- s (Tim): then holds this long before the breach

local function cordonStart(push, B, b, team, byId)
	local byk = {}

	for k, t in ipairs(team) do
		byk[k] = byId[t.id]

		-- (from rest, as in the sim: a patrolling goon's last move carried him 27 px off his start and cost his first
		-- path, game b12 goon_88)
		local g = byk[k]

		if T.STOP_AT_START and g and g.body and g.body.setLinearVelocity then
			g.body:setLinearVelocity(0, 0)
			g.moveTime = 0
		end
	end

	local ok, c = pcall(H.cordon, B, b, team, function(k, x, y)
		return T.walkDist(byk[k], x, y)
	end)

	if not ok or not c or not c.posts or not c.posts[1] then
		return false
	end

	local spots, _, seenBy, weight = H.waitSpots(B, b, c)

	local function speedAt(x, y)
		return weight(B.g.index(x, y)) > 0 and 80 or 160
	end

	local function pathOf(id, x, y, sx, sy)
		local gr = byId[id].grid
		local ax, ay = gr:worldToGrid(x, y)
		local bx, by = gr:worldToGrid(sx, sy)
		local pth = T.findPath(ax, ay, bx, by)

		local pts = { x, y }

		for k = 2, (pth and #pth or 0) - 1 do
			local cx, cy = gr:convertIndexToCoordinates(pth[k])

			pts[#pts + 1] = cx * 16 - 8
			pts[#pts + 1] = cy * 16 - 8
		end

		pts[#pts + 1] = sx
		pts[#pts + 1] = sy

		return pts
	end

	local plan = H.moveIn(c, spots, pathOf, speedAt)

	if #plan == 0 then
		return false
	end

	push.cordon = { c = c, plan = plan, b = b, team = team, t0 = now(), seenBy = seenBy, weight = weight }
	push.phase = "cordon"

	for _, m in ipairs(plan) do
		local g = byId[m.id]

		g._hcTask = "cordon"
		goTo(g, m.spot.x, m.spot.y, m.post.wx - m.spot.x, m.post.wy - m.spot.y, m.delay)
	end

	say(push, string.format("cordon on building %d: %d posts, %d goons (door tiles squared: %s)", b.id, #c.posts, #plan, tostring(T._sqN)))

	if T.dbgRooms then
		for _, r in ipairs(b.rooms) do
			local sx, sy = 0, 0
			for _, i in ipairs(r.tiles) do local x, y = B.g.centre(i) sx, sy = sx + x, sy + y end
			say(push, string.format("  room id %s: %d tiles, centre %.0f,%.0f", tostring(r.id), #r.tiles, sx / #r.tiles, sy / #r.tiles))
		end
	end

	for _, m in ipairs(plan) do
		say(push, string.format("  %s -> %s %.0f,%.0f: wait %.2f s, walk %.0f px, there at %.1f s (plan)%s", m.id, m.post.kind, m.spot.x, m.spot.y,
			m.delay, m.len, m.arrive, m.post.room and string.format(" [room id %s]", tostring(m.post.room.id)) or ""))
	end

	return true
end

local breachStart
T.ROOMS = false -- the old room-by-room clear (applyPlan, jobs); off while the breach is rebuilt

local function cordonStep(push)
	local cd = push.cordon
	local all = true

	for _, m in ipairs(cd.plan) do
		local g = push.byId[m.id]

		if g and not g.dead and not arrived(g) then
			all = false
		elseif g and not m.there then
			m.there = true
			say(push, string.format("  %s at his %s spot (plan %.1f s)", m.id, m.post.kind, m.arrive))
		end
	end

	if not cd.readyT and (all or now() - cd.t0 > CORDON_MAX) then
		cd.readyT = now()
		say(push, string.format("cordon in place in %.1f s%s", now() - cd.t0, all and "" or " (timeout)"))
	end

	-- (Tim: a 2 s beat with everyone in position before the breach)
	if cd.readyT and now() - cd.readyT >= CORDON_HOLD then
		cd.done = true

		if not T.ROOMS then
			breachStart(push)
			return
		end

		for _, g in ipairs(push.all) do
			g._hcTask, g._hcGoal = nil, nil
		end

		applyPlan(push, push.B, cd.b, cd.team, push.byId, cd.px, cd.py)
	end
end

-- The breach (Tim 2026-11-27, restarted from the cordon; the old room-by-room clear is off, T.ROOMS): door teams
-- that go in together, room after room (enterRoom / breachStep below).
local BREACH_GAP, BREACH_MAX = 0.3, 15 -- s
T.TODOOR_GAP = 0 -- s between men setting off for the next door (0.4: no better in the sim)
T.ARRIVE_PATHEND = true
T.RALLY_GIVEUP = true
T.PRESS_WD = true
T.NUDGE_WD = true
T.SQUARE_DOORS = true
T.ALONE_WD = true
T.PATHEND_FLOOR = true
T.RISK_AIM = true
T.RISK_MOVING = true
T.REASK_FAST = true
T.STOP_AT_START = true
T.CUES = true
T.SWAP_ATDOOR = false -- (18 sim starts: no better; it never fired on the game starts)
T.CLAIM_STANDING = false -- (sim: no better; the opener stands as long in the sim as in game)
local DOOR_WAIT = 0.5 -- s: a team all at its door goes in this long after (Tim: not waiting for the other teams)

-- room j's index in the plan by room id
local function roomIndex(push, id)
	for k, q in ipairs(push.plan.rooms) do
		if q.room == id then
			return k
		end
	end
end

-- One team breaches room j (Tim 2026-11-27): the door opens, the men go in together nearest the door first
-- (BREACH_GAP apart) and end up stacked at the doors of the rooms they breach next (the rooms entered from this one,
-- rooms with windows first); none: on the room's points of domination. Split left / right when both sides get 2+ men
-- and have spots, else all left (right if only the right has room). The first man in takes the furthest spot.
local function enterRoom(push, team)
	local B, plan = push.B, push.plan
	local j = team.room
	local rm = plan.rooms[j]
	local men = {}

	push.doors[#push.doors + 1] = rm.door
	openDoor(push, rm.door)

	-- left / right of the way in (screen y points down: facing (inX, inY), left is (inY, -inX))
	local lx, ly = rm.inY, -rm.inX

	local function sideOf(x, y)
		return (x - rm.dx) * lx + (y - rm.dy) * ly >= 0 and 1 or -1 -- 1 = left
	end

	for _, g in ipairs(team.men) do
		if not g.dead then
			local x, y = g:getCenter()

			men[#men + 1] = { g = g, d = (x - rm.dx) ^ 2 + (y - rm.dy) ^ 2, lat = (x - rm.dx) * lx + (y - rm.dy) * ly }
		end
	end

	local pts = { [1] = {}, [-1] = {} }
	local nextDoors = 0

	-- the next doors, rooms with windows first; each gets its stack filled in order, but never 1 man alone (Tim:
	-- groups of 2 at least): a door that would leave 1 man over gets one fewer
	local doors = {}

	for k, q in ipairs(plan.rooms) do
		if q.from == rm.room and q.stack and #q.stack > 0 and not push.claimed[k] then
			doors[#doors + 1] = { k = k, q = q, win = q.windows and #q.windows > 0 }
		end
	end

	table.sort(doors, function(p, q)
		if p.win ~= q.win then
			return p.win
		end

		return p.k < q.k
	end)

	local left = 0

	for _, g in ipairs(team.men) do
		left = left + (g.dead and 0 or 1)
	end

	local total = left

	for _, dr in ipairs(doors) do
		-- (a door with room for one in its stack: a second spot 36 px behind him, if that's floor of this room)
		local st = dr.q.stack

		if #st == 1 then
			local ex, ey = st[1].x - dr.q.dx, st[1].y - dr.q.dy
			local el = math.max(1, math.sqrt(ex * ex + ey * ey))
			local bx, by = st[1].x + ex / el * 36, st[1].y + ey / el * 36

			if B.m.walk(B.g.index(bx, by)) and B.roomOf[B.g.index(bx, by)] == B.roomOf[B.g.index(st[1].x, st[1].y)] then
				st = { st[1], { x = bx, y = by } }
			end
		end

		dr.st = st

		local c = math.min(#st, left, math.max(2, math.ceil(total / #doors))) -- (an even share of the men per door)

		if left - c == 1 and c > 2 then
			c = c - 1
		end

		if c >= 2 or (c == left and c > 0 and nextDoors == 0) then
			nextDoors = nextDoors + 1
			left = left - c

			for n = 1, c do
				local sp, q = dr.st[n], dr.q
				local sd = sideOf(sp.x, sp.y)

				pts[sd][#pts[sd] + 1] = { x = sp.x, y = sp.y, fx = q.dx - sp.x, fy = q.dy - sp.y, win = dr.win,
					d = (sp.x - rm.dx) ^ 2 + (sp.y - rm.dy) ^ 2, next = dr.k }
			end
		end
	end

	if nextDoors == 0 then
		for _, p in ipairs(rm.dom or {}) do
			local sd = sideOf(p.x, p.y)

			pts[sd][#pts[sd] + 1] = { x = p.x, y = p.y, fx = p.fx, fy = p.fy, d = (p.x - rm.dx) ^ 2 + (p.y - rm.dy) ^ 2 }
		end
	end

	for _, sd in ipairs({ 1, -1 }) do
		table.sort(pts[sd], function(p, q)
			if (p.win or false) ~= (q.win or false) then
				return p.win == true
			end

			return p.d > q.d
		end)
	end

	-- (who goes left: the men standing furthest left of the door; a door in the room's corner has no other side)
	local split = #men >= 4 and #pts[1] > 0 and #pts[-1] > 0
	local nLeft = split and math.floor(#men / 2) or #men

	if nextDoors > 0 and #pts[1] > 0 and #pts[-1] > 0 then -- (stacks at the next doors: as many each side as spots)
		split, nLeft = true, math.min(#men, #pts[1])
	end
	local one = (#pts[1] > 0 or #pts[-1] == 0) and 1 or -1

	table.sort(men, function(p, q)
		return p.lat > q.lat
	end)

	for k, m in ipairs(men) do
		m.side = split and (k <= nLeft and 1 or -1) or one
	end

	table.sort(men, function(p, q)
		return p.d < q.d
	end)

	local used, taken, chosen = { [1] = 0, [-1] = 0 }, {}, {}
	local room = B.roomOf[B.g.index(rm.dx + rm.inX * 24, rm.dy + rm.inY * 24)]

	-- more men than spots on a side: a free floor tile of the room on that side (room for a body), off the doorway's
	-- lane (60 px in, 28 px either side), 36 px from every spot, nearest a point 40 px in and 40 px to that side
	local function extraSpot(sd)
		local W, best, bd = B.g.W
		local ax, ay = rm.dx + rm.inX * 40 + lx * sd * 40, rm.dy + rm.inY * 40 + ly * sd * 40

		for _, i in ipairs(room and room.tiles or {}) do
			local x, y = B.g.centre(i)
			local along, lat = (x - rm.dx) * rm.inX + (y - rm.dy) * rm.inY, (x - rm.dx) * lx + (y - rm.dy) * ly
			local ok = B.m.walk(i) and (along > 60 or math.abs(lat) > 28) and (lat * sd > 0 or #pts[-sd] == 0)

			for _, n in ipairs({ i + 1, i - 1, i + W, i - W, i + W + 1, i + W - 1, i - W + 1, i - W - 1 }) do
				ok = ok and (B.m.walk(n) or B.doorOf[n] ~= nil)
			end

			for _, list in ipairs({ taken, pts[1], pts[-1] }) do
				for _, t in ipairs(list) do
					ok = ok and (t.x - x) ^ 2 + (t.y - y) ^ 2 >= 36 ^ 2
				end
			end

			local d = (x - ax) ^ 2 + (y - ay) ^ 2

			if ok and (not bd or d < bd) then
				best, bd = { x, y }, d
			end
		end

		if best then
			return best[1], best[2]
		end
	end

	-- (Tim) a man with no room inside looks in from the door frame: outside the room, within 72 px of the door,
	-- the floor that sees the most of the room (through this door, open), 30 px from the other lookers
	local function lookSpot()
		local W, best, bs = B.g.W
		local open = { [rm.door] = true }

		for dx = -72, 72, 16 do
			for dy = -72, 72, 16 do
				local x, y = rm.dx + dx, rm.dy + dy
				local i = B.g.index(x, y)
				x, y = B.g.centre(i)

				local ok = B.m.walk(i) and not B.doorOf[i] and B.roomOf[i] ~= room and (x - rm.dx) * rm.inX + (y - rm.dy) * rm.inY < -8
					and math.abs((x - rm.dx) * lx + (y - rm.dy) * ly) > 24 -- (beside the door, never in its lane: he blocked the way in)

				for _, t in ipairs(taken) do
					ok = ok and (t.x - x) ^ 2 + (t.y - y) ^ 2 >= 30 ^ 2
				end

				if ok then
					local n = 0

					for _, ti in ipairs(room and room.tiles or {}) do
						local tx, ty = B.g.centre(ti)
						local steps = math.max(1, math.ceil(math.sqrt((tx - x) ^ 2 + (ty - y) ^ 2) / 8))
						local seen, last = true, nil

						for k = 1, steps - 1 do
							local si = B.g.index(x + (tx - x) * k / steps, y + (ty - y) * k / steps)

							if si ~= last then
								last = si

								if si ~= i and H.opaque(B, si, open) then
									seen = false
									break
								end
							end
						end

						n = n + (seen and 1 or 0)
					end

					-- (ties: nearer the door)
					local sc = n - ((x - rm.dx) ^ 2 + (y - rm.dy) ^ 2) / 1e5

					if not bs or sc > bs then
						best, bs = { x, y, n }, sc
					end
				end
			end
		end

		if best then
			return best[1], best[2], best[3]
		end
	end

	-- a small room (toilet, closet) takes one man (Tim); the rest look in
	local cap = rm.small and 1 or #men

	for _, m in ipairs(men) do
		local sd = m.side

		used[sd] = used[sd] + 1

		local p = pts[sd][used[sd]]
		local c = { sd = sd }

		if p then
			c.x, c.y = T.roomySpot(push, p.x, p.y)
			c.fx, c.fy, c.next = p.fx, p.fy, p.next

			-- (two points pulled onto nearly the same floor: the second gets a free one)
			for _, o in ipairs(taken) do
				if (o.x - c.x) ^ 2 + (o.y - c.y) ^ 2 < 36 ^ 2 then
					p = nil
				end
			end
		end

		if not p then
			c.x, c.y = extraSpot(sd)
			c.fx, c.fy, c.extra, c.next = rm.inX, rm.inY, true, nil
		end

		if c.x then
			taken[#taken + 1] = c
			chosen[#chosen + 1] = c
		end
	end

	table.sort(chosen, function(p, q)
		return (p.x - rm.dx) ^ 2 + (p.y - rm.dy) ^ 2 > (q.x - rm.dx) ^ 2 + (q.y - rm.dy) ^ 2
	end)

	for k = #chosen, cap + 1, -1 do
		table.remove(chosen, k)
	end

	-- whoever has no spot inside: a looker at the door frame
	for k = #chosen + 1, #men do
		local x, y, n = lookSpot()

		x, y = x or rm.dx - rm.inX * 30, y or rm.dy - rm.inY * 30

		local c = { x = x, y = y, fx = rm.cx - x, fy = rm.cy - y, look = n or 0, sd = 0 }

		taken[#taken + 1] = c
		chosen[#chosen + 1] = c
	end

	local vx, vy = rm.dx + rm.inX * 12, rm.dy + rm.inY * 12

	table.sort(chosen, function(p, q)
		if (p.look ~= nil) ~= (q.look ~= nil) then
			return q.look ~= nil -- (the lookers last: the men going in are the nearest the door)
		end

		return (p.x - vx) ^ 2 + (p.y - vy) ^ 2 > (q.x - vx) ^ 2 + (q.y - vy) ^ 2
	end)

	-- (game: the first man stands ~0.7 s opening the door and the next ones get in before him; then the planned first
	-- walked past them to the deepest spot. Spots go out as men actually cross into the room: deepest first)
	team.next, team.spot, team.pool, team.inside, team.k, team.roomObj, team.via = {}, {}, {}, {}, 0, room, { x = vx, y = vy }

	for _, c in ipairs(chosen) do
		if not c.look then
			team.pool[#team.pool + 1] = c
		end
	end

	for e, m in ipairs(men) do
		local c = chosen[e]

		goTo(m.g, c.x, c.y, c.fx, c.fy, BREACH_GAP * (e - 1), not c.look and { x = vx, y = vy } or nil)
		m.g._hcTask = c.look and "look" or "dom"
		m.g._hcSide = c.sd
		team.next[m.g] = c.next
		team.spot[m.g] = c
		say(push, string.format("  #%d %s %s -> %.0f,%.0f%s", e, m.g:getID(), c.look and "looks in" or c.sd == 1 and "left" or "right", c.x, c.y,
			c.look and string.format(" (sees %d of %d tiles)", c.look, room and #room.tiles or 0) or c.extra and " (extra)" or c.next and (" (at room " .. c.next .. "'s door)") or ""))
	end

	for _, c in ipairs(chosen) do
		if c.next then
			push.claimed[c.next] = true
		end
	end

	-- (Tim) the window men whose window sees into this room peek PEEK_AFTER s after its door opens (breachStep)
	for _, m in ipairs(push.cordon.plan) do
		local g = push.byId[m.id]

		if m.post.kind == "window" and g and not g.dead then
			-- (his window's room not in the plan - a pocket of floor cut off by furniture, no door: room 65 in iv1_3's
			-- building 6, so goon_54 never peeked: Tim): the planned room his window covers most, else the nearest
			local pr = m.post.room
			local planned = {}

			for _, q in ipairs(push.plan.rooms) do
				planned[q.room] = true
			end

			if pr and not planned[pr.id] then
				if m._peekRoom == nil then
					local n, best, bn = {}, false, 0

					for ti in pairs(m.post.cover or {}) do
						local r = B.roomOf[ti]

						if r and planned[r.id] then
							n[r] = (n[r] or 0) + 1

							if n[r] > bn then
								best, bn = r, n[r]
							end
						end
					end

					if not best then
						local bd = math.huge

						for _, r in ipairs(push.cordon.b.rooms) do
							if planned[r.id] then
								for _, i in ipairs(r.tiles) do
									local x, y = B.g.centre(i)
									local d = (x - m.post.wx) ^ 2 + (y - m.post.wy) ^ 2

									if d < bd then
										best, bd = r, d
									end
								end
							end
						end
					end

					m._peekRoom = best
				end

				pr = m._peekRoom or pr
			end

			local sees = pr == room

			if sees then
				push.peeks[#push.peeks + 1] = { g = g, m = m, door = rm.door, team = team }
			end
		end
	end

	team.phase, team.t = "in", now()
	say(push, string.format("room %d [id %s]: %d go in (%s)", j, tostring(room and room.id), #men, split and string.format("split %d left / %d right", nLeft, #men - nLeft)
		or (one == 1 and "all left" or "all right: no room left")))
end

-- a free team walks to the stack spots of room k's door (nearest spot to the nearest man first)
local function toDoor(push, men, k)
	local q = push.plan.rooms[k]
	local spots = {}

	for _, sp in ipairs(q.stack or {}) do
		spots[#spots + 1] = sp
	end

	push.claimed[k] = true

	local team = { room = k, men = men, phase = "toDoor", t = now() }

	-- (more men than spots: further back along the line, 36 px apart)
	local last = spots[#spots] or { x = q.dx - q.inX * 40, y = q.dy - q.inY * 40 }
	local bx, by = last.x - q.dx, last.y - q.dy
	local bl = math.max(1, math.sqrt(bx * bx + by * by))

	for k = #spots + 1, #men do
		spots[k] = { x = last.x + bx / bl * 36 * (k - #spots + (#q.stack == 0 and -1 or 0)), y = last.y + by / bl * 36 * (k - #spots + (#q.stack == 0 and -1 or 0)) }
	end

	-- (Tim: each man the spot nearest him, without crossing: a man walked past the others to the deepest spot and
	-- got pushed back)
	local pick = T.assignSpots(men, spots, function(i, k)
		local x, y = men[i]:getCenter()

		return math.sqrt((spots[k].x - x) ^ 2 + (spots[k].y - y) ^ 2)
	end)

	-- (leaving a room for the next door: the man nearest the next door sets off first, the rest TODOOR_GAP apart;
	-- three setting off at once jammed in the doorway of the room they left)
	local order = {}

	for i, g in ipairs(men) do
		local x, y = g:getCenter()

		order[#order + 1] = { i = i, d = T.walkDist(g, q.dx, q.dy) }
	end

	table.sort(order, function(p, r)
		return p.d < r.d
	end)

	for rank, o in ipairs(order) do
		local g = men[o.i]
		local sp = spots[pick[o.i] or o.i]
		local x, y = T.roomySpot(push, sp.x, sp.y)

		goTo(g, x, y, q.dx - x, q.dy - y, T.TODOOR_GAP * (rank - 1))
		g._hcTask = "stack"
	end

	push.teams[#push.teams + 1] = team
	say(push, string.format("room %d: %d go to its door", k, #men))
end

breachStart = function(push)
	local cd, B = push.cordon, push.B
	local b = cd.b

	for _, t in ipairs(cd.team) do
		t.x, t.y = push.byId[t.id]:getCenter()
	end

	local plan = H.plan(B, b, cd.team, cd.px, cd.py, cd.c.door.door.id)

	push.plan, push.doors, push.claimed, push.teams, push.done, push.cleared, push.peeks = plan, { plan.entrance.door }, { [1] = true }, {}, {}, {}, {}

	-- the rest of the building stays shut to their paths: the doors between rooms (each opens when its team goes
	-- in) and the other ways in
	for _, l in ipairs(b.links or {}) do
		blockDoor(push, l.e.id)
	end

	for _, e in ipairs(b.entrances or {}) do
		if e.door.id ~= plan.entrance.door then
			blockDoor(push, e.door.id)
		end
	end

	local men = {}

	for _, h in ipairs(cd.c.posts[1].who) do
		local g = push.byId[h.id]

		if g and not g.dead then
			men[#men + 1] = g
		end
	end

	push.teams[1] = { room = 1, men = men, phase = "atDoor", t = now() - DOOR_WAIT } -- (the cordon held 2 s already)
	push.phase = "breach"
	push.tb = now()
	say(push, string.format("breach: %d at the door, %d stay at windows", #men, #cd.plan - #men))
end

local LOOK = 2 -- s: in the room, all at their spots: look around before moving on (Tim)
local PEEK_AFTER = 0.3 -- s after a room's door opens: the window men on it peek in (Tim)

-- Making way before contact (Tim: "I'm standing, he isn't: can I move so his way round me is shorter?"): a man
-- standing at his spot whose moving teammate's path (the next 6 path points) passes within 26 px of him, the teammate
-- within MAKEWAY_R px and coming: he steps 34 px off that line (the side he's on) for 1.2 s, then back. Once per 1.5 s.
T.MAKEWAY = true
local MAKEWAY_R = 80 -- px: only for a teammate this close (further out his path still changes)

local function makeWay(push)
	local t = now()
	local B = push.B

	for _, s in ipairs(push.all) do
		if not s.dead and not s._hcYield and s._hcGoal and arrived(s) and t - (s._hcMadeWay or -9) > 1.5 then
			local sx, sy = s:getCenter()

			for _, m in ipairs(push.all) do
				local gl = m._hcGoal

				if m ~= s and not m.dead and gl and t >= gl.at and not arrived(m) and m.path and m.pathIdx and m.adjustPathCoords then
					local ax, ay = m:getCenter()
					local ax0, ay0 = ax, ay

					if (ax - sx) ^ 2 + (ay - sy) ^ 2 < MAKEWAY_R ^ 2 then
						local hit

						-- (his spot next to mine is no reason to skip him once he hasn't moved 4 px in 0.5 s: sim 91 stood
						-- 25 px short of a spot 32 px from 87 for 4 s)
						local st = m._mwStill

						if not st or (st.x - ax) ^ 2 + (st.y - ay) ^ 2 > 4 ^ 2 then
							m._mwStill = { x = ax, y = ay, t = t }
							st = m._mwStill
						end

						local stalled = t - st.t > 0.5

						for k = m.pathIdx, math.min(#m.path, m.pathIdx + 6) do
							local bx, by = m:adjustPathCoords(m.path[k])

							if bx and not hit then
								local ux, uy = bx - ax, by - ay
								local L = ux * ux + uy * uy
								local f = L > 0 and math.max(0, math.min(1, ((sx - ax) * ux + (sy - ay) * uy) / L)) or 0
								local cx, cy = ax + ux * f, ay + uy * f

								-- (not the end of his walk: he is going to a spot beside me)
								if (cx - sx) ^ 2 + (cy - sy) ^ 2 < 26 ^ 2 and ((gl.x - sx) ^ 2 + (gl.y - sy) ^ 2 > 40 ^ 2 or stalled) then
									local l = math.max(1e-6, math.sqrt(L))
									local nx, ny = -uy / l, ux / l

									if (sx - cx) * nx + (sy - cy) * ny < 0 then
										nx, ny = -nx, -ny
									end

									hit = { x = cx + nx * 34, y = cy + ny * 34, ox = cx - nx * 34, oy = cy - ny * 34 }
								end

								ax, ay = bx, by
							end
						end

						-- (Tim) first choice: I'm standing on his way to a spot further on, so I take his spot and he takes
						-- mine (same team, the shorter total walk, once per pair); else I step aside
						if hit and not (s._swapped and s._swapped[m]) then
							local team

							for _, tm in ipairs(push.teams) do
								if (tm.phase == "in" or tm.phase == "toDoor") and tm.next ~= nil or tm.phase == "toDoor" then
									local hasS, hasM = false, false

									for _, g in ipairs(tm.men) do
										hasS, hasM = hasS or g == s, hasM or g == m
									end

									if hasS and hasM then
										team = tm
									end
								end
							end

							local gs, gm = s._hcGoal, m._hcGoal
							local function d(px, py, g)
								return math.sqrt((px - g.x) ^ 2 + (py - g.y) ^ 2)
							end

							if T.dbgMW then
								say(push, string.format("  mw? %s on %s's way: team %s tasks %s/%s %.0f+%.0f vs %.0f+%.0f", s:getID(), m:getID(), tostring(team ~= nil),
									tostring(s._hcTask), tostring(m._hcTask), d(sx, sy, gm), d(ax0, ay0, gs), d(sx, sy, gs), d(ax0, ay0, gm)))
							end

							-- (standing on his line the two totals are about equal: swap unless it's 40 px longer; 126 vs 125 px refused it)
							if team and t - (team.swapT or -9) > 1.5 and s._hcTask == m._hcTask and d(sx, sy, gm) + d(ax0, ay0, gs) < d(sx, sy, gs) + d(ax0, ay0, gm) + 40 then
								team.swapT = t -- (one swap per team per 1.5 s: three chained in one frame sent men across each other)
								s._swapped, m._swapped = s._swapped or {}, m._swapped or {}
								s._swapped[m], m._swapped[s] = true, true
								goTo(s, gm.x, gm.y, nil, nil)
								s._hcGoal.face = gm.face
								goTo(m, gs.x, gs.y, nil, nil)
								m._hcGoal.face = gs.face

								if team.next then
									team.next[s], team.next[m] = team.next[m], team.next[s]
								end

								if team.spot then
									team.spot[s], team.spot[m] = team.spot[m], team.spot[s]
								end

								s._hcMadeWay = t
								say(push, string.format("  %s stands on %s's way: takes his spot, gives him his own", s:getID(), m:getID()))
								hit = nil
							end
						end

						if hit then
							local my = B.roomOf[B.g.index(sx, sy)]

							for _, p in ipairs({ { hit.x, hit.y }, { hit.ox, hit.oy } }) do
								local i = B.g.index(p[1], p[2])

								-- (clear of everyone else, where they stand and where they're going: a step aside into
								-- another man made more contacts than it saved)
								local free = true

								for _, o in ipairs(push.all) do
									if o ~= s and not o.dead then
										local ox, oy = o:getCenter()
										local og = o._hcGoal

										free = free and (ox - p[1]) ^ 2 + (oy - p[2]) ^ 2 > 32 ^ 2
											and not (og and (og.x - p[1]) ^ 2 + (og.y - p[2]) ^ 2 < 32 ^ 2)
									end
								end

								if free and not s._hcYield and B.m.walk(i) and not B.doorOf[i] and B.roomOf[i] == my then
									s._hcYield = { x = p[1], y = p[2], untilT = t + 1.2 }
									s._hcMadeWay = t
								end
							end
						end
					end
				end
			end
		end
	end
end

-- (Tim) a man who can't get to his spot because a teammate is in his way: "I take yours, you take mine". Stuck =
-- moved under 16 px in 1 s; the teammate within 48 px; swapped when that's the shorter total walk. A pair swaps once.
-- a man crossing into the room takes the deepest spot nobody inside has yet, when the man who had it is held up
-- (over 48 px from the doorway, or standing: still opening the door); that man gets his. Else he keeps his own.
local function claimOnEntry(push, team)
	local B = push.B

	for _, g in ipairs(team.men) do
		local mine = team.spot[g]

		if not g.dead and mine and not mine.look and not team.inside[g] then
			local x, y = g:getCenter()

			if B.roomOf[B.g.index(x, y)] == team.roomObj then
				team.inside[g] = true

				local want = team.pool[1]

				if want and want ~= mine then
					for _, o in ipairs(team.men) do
						if o ~= g and team.spot[o] == want and not team.inside[o] then
							local ox, oy = o:getCenter()

							local vx, vy = 0, 0

							if o.body then
								vx, vy = o.body:getLinearVelocity()
							end

							-- (held up: far back, or standing - the opener stands ~1 s at the door in game)
							if (ox - team.via.x) ^ 2 + (oy - team.via.y) ^ 2 > 48 ^ 2 or (T.CLAIM_STANDING and vx * vx + vy * vy < 20 ^ 2) then
								team.spot[o], team.next[o] = mine, mine.next
								goTo(o, mine.x, mine.y, mine.fx, mine.fy, 0, team.via)
								team.spot[g], team.next[g] = want, want.next
								goTo(g, want.x, want.y, want.fx, want.fy)
								say(push, string.format("  %s got in first: takes %s's deeper spot", g:getID(), o:getID()))
							end
						end
					end
				end

				for k, c in ipairs(team.pool) do
					if c == team.spot[g] then
						table.remove(team.pool, k)
						break
					end
				end
			end
		end
	end
end

-- using a door: he is the push door's opener and it swings or he's still at it (canUsePath false is too common, and
-- anyone near a swinging door caught the men queued behind the opener: both blocked real swaps)
local function atDoor(push, g, x, y)
	for _, id in ipairs(push.doors or {}) do
		local d = game.getObjectByID(id)

		if d and (d.opener == g or d.interactorNPC == g) and (d.moving or d.jointX and (d.jointX - x) ^ 2 + (d.jointY - y) ^ 2 < 48 ^ 2) then
			return true
		end
	end

	return false
end

local function swapBlocked(push, team, t)
	for _, a in ipairs(team.men) do
		local ga = a._hcGoal

		if not a.dead and ga and t >= ga.at and not arrived(a) then
			local x, y = a:getCenter()
			local pr = a._swapProg

			-- (opening a door isn't being stuck: in game the opener stood > 1 s and swapped his deep spot away)
			if pr and T.SWAP_ATDOOR and atDoor(push, a, x, y) then
				pr.t = t
			end

			if not pr or (pr.x - x) ^ 2 + (pr.y - y) ^ 2 > 16 ^ 2 then
				a._swapProg = { x = x, y = y, t = t }
			elseif t - pr.t > 1 then
				for _, b in ipairs(team.men) do
					local gb = b._hcGoal

					if b ~= a and not b.dead and gb and b._hcTask == a._hcTask and not (a._swapped and a._swapped[b]) then
						local bx, by = b:getCenter()

						local function d(px, py, g)
							return math.sqrt((px - g.x) ^ 2 + (py - g.y) ^ 2)
						end

						if (bx - x) ^ 2 + (by - y) ^ 2 < 48 ^ 2 and d(x, y, gb) + d(bx, by, ga) < d(x, y, ga) + d(bx, by, gb) then
							a._swapped, b._swapped = a._swapped or {}, b._swapped or {}
							a._swapped[b], b._swapped[a] = true, true
							goTo(a, gb.x, gb.y, nil, nil)
							a._hcGoal.face = gb.face
							goTo(b, ga.x, ga.y, nil, nil)
							b._hcGoal.face = ga.face
							team.next[a], team.next[b] = team.next[b], team.next[a]
							if team.spot then
								team.spot[a], team.spot[b] = team.spot[b], team.spot[a]
							end
							a._swapProg, b._swapProg = nil, nil
							say(push, string.format("  %s can't reach his spot: swaps with %s", a:getID(), b:getID()))

							break
						end
					end
				end
			end
		end
	end
end

-- A team whose men are all at its door goes in DOOR_WAIT s later, whatever the other teams are doing.
-- Inside, all there (or BREACH_MAX): LOOK s, then each man's next team is the door he stands at; the men with none
-- (extras, a room with no doors on) are free: the next room nobody has, else they wait. Nothing left: they search.
-- the building's floor (push.mine: tile -> room), swept tiles, plan index per room id, the building's doors and the
-- rooms either side of each (push.riskDoors)
local function riskInit(push, B, b)
	if push.mine then
		return
	end

	local g = B.g

	push.mine, push.swept, push.roomJ, push.riskDoors = {}, {}, {}, {}

	for _, r in ipairs(b.rooms) do
		for _, i in ipairs(r.tiles) do
			push.mine[i] = r
		end
	end

	for j, q in ipairs(push.plan.rooms) do
		push.roomJ[q.room] = j
	end

	for i, r in pairs(push.mine) do
		for _, n in ipairs({ i + 1, i - 1, i + g.W, i - g.W }) do
			local e = B.doorOf[n]

			if e then
				push.riskDoors[e] = push.riskDoors[e] or {}
				push.riskDoors[e][r] = true
			end
		end
	end
end

---------------------------------------------------------------- "huh, what's that?" (Tim 2026-11-28)
-- Cues during the clear. Quiet ones (the player's footsteps / foley / lockpicking / bumped objects heard through the
-- game's own hearing; a building door that moved with no teammate at it, seen by a teammate; a window man off his post)
-- distract the 1-2 goons nearest it that aren't mid-entry: they stop and aim at it CUE_LOOK s, then one walks to where
-- he can see it while the other covers, looks CUE_CHECK s, and both go back to their job. Loud ones (gunfire, a door
-- bash, speech, a teammate down) also stop new room entries CUE_PAUSE s, turn everyone's barrel to it, and its room
-- is cleared next. At most CUE_MAXN goons distracted at once, each goon once per CUE_COOLDOWN s. Seen = fight (as before).
local CUE_LOOK, CUE_CHECK, CUE_MAX, CUE_COOLDOWN, CUE_PAUSE, CUE_MAXN = 1.0, 1.5, 5, 6, 2.5, 2
local CUE_WALK = 160 -- px: a check spot further than this (or behind rooms not cleared): he looks from where he is
-- noise.SOUND_TYPES (noise.lua)
local SOUND_NAME = { [1] = "footsteps", [2] = "gunfire", [3] = "a rustle", [4] = "a melee hit", [6] = "something knocked",
	[8] = "a voice", [9] = "tinkering", [10] = "a door bashed", [11] = "speech", [13] = "suppressed gunfire" }
local LOUD_SOUND = { [2] = true, [13] = true, [10] = true, [11] = true, [4] = true }
local QUIET_SOUND = { [1] = true, [3] = true, [6] = true, [8] = true, [9] = true }

local function cueUnit(x, y)
	local d = math.sqrt(x * x + y * y)

	if d < 1e-6 then
		return 0, 0, 0
	end

	return x / d, y / d, d
end

local function teamPhaseOf(push, g)
	for _, team in ipairs(push.teams) do
		for _, o in ipairs(team.men) do
			if o == g then
				return team.phase
			end
		end
	end
end

local function down(g)
	return g.dead or g.unconscious
end

-- a free spot to look at (x, y) from: from the cue back towards g, the first walkable tile not in a room still to clear
local function checkSpot(push, x, y, g)
	local B = push.B
	local gx, gy = g:getCenter()
	local ux, uy, d = cueUnit(gx - x, gy - y)

	for s = 0, d, 8 do
		local px, py = x + ux * s, y + uy * s
		local i = B.g.index(px, py)
		local r = push.mine and push.mine[i]
		local j = r and push.roomJ[r.id]

		if B.m.walk(i) and not B.doorOf[i] and not (r and not (j and push.cleared[j])) then
			return px, py
		end
	end

	return gx, gy
end

local function cue(push, x, y, loud, what, hearer)
	if not push.B or push.phase ~= "breach" then
		return
	end

	local t = now()

	push.cues = push.cues or {}

	for _, c in ipairs(push.cues) do
		if t - c.t < 3 and (c.x - x) ^ 2 + (c.y - y) ^ 2 < 64 ^ 2 and (c.loud or not loud) then
			return -- (the same thing, heard by another man too)
		end
	end

	local c = { x = x, y = y, t = t, loud = loud, what = what }

	push.cues[#push.cues + 1] = c

	if loud then
		push.pauseUntil, push.loudCue = t + CUE_PAUSE, c

		local r = push.mine and push.mine[push.B.g.index(x, y)]
		local j = r and push.roomJ[r.id]

		if j and not push.cleared[j] then
			push.priorityRoom = r.id
		end
	end

	local busy = 0
	local cand = {}

	for _, g in ipairs(push.all) do
		if g._cue then
			busy = busy + 1
		elseif not down(g) and g._hcPush == push and t - (g._cueT or -99) > CUE_COOLDOWN then
			local ph = teamPhaseOf(push, g)

			if ph ~= "atDoor" and ph ~= "in" then -- (not mid-entry)
				local gx, gy = g:getCenter()
				local d2 = (gx - x) ^ 2 + (gy - y) ^ 2

				if d2 < (loud and 900 or 400) ^ 2 then
					cand[#cand + 1] = { g = g, d2 = g == hearer and -1 or d2 }
				end
			end
		end
	end

	table.sort(cand, function(p, q)
		return p.d2 < q.d2
	end)

	local n = math.min(CUE_MAXN - busy, #cand, 2)

	if not loud and n == 2 then -- (quiet: a second man only if he stands with the first)
		local ax, ay = cand[1].g:getCenter()
		local bx, by = cand[2].g:getCenter()

		if (ax - bx) ^ 2 + (ay - by) ^ 2 > 80 ^ 2 then
			n = 1
		end
	end

	local names, checker = {}, nil

	for k = 1, n do
		local g = cand[k].g
		local gx, gy = g:getCenter()
		local window = g._hcTask == "window" or g._hcTask == "cordon"

		g._cueSaved, g._cueT = g._hcGoal, t
		g._cue = { x = x, y = y, t0 = t, role = (not checker and not window) and "check" or "cover", c = c }
		g._hcGoal = { x = gx, y = gy, face = math.directiontodeg(y - gy, x - gx), at = t }

		if g._cue.role == "check" then
			checker = g
		end

		names[#names + 1] = g:getID() .. " " .. g._cue.role .. "s"
	end

	say(push, string.format("huh? %s at %.0f,%.0f%s: %s", what, x, y, loud and " (loud: entries paused)" or "",
		#names > 0 and table.concat(names, ", ") or "nobody free"))
end

T.cue = cue

-- once a frame in the breach: doors that moved with nobody at them, men down / off their window post, the
-- distracted men's look -> check -> back
local function cueStep(push)
	local t = now()
	local B = push.B

	if B and push.cordon then
		riskInit(push, B, push.cordon.b)
	end

	-- doors
	if push.riskDoors then
		push.doorSeen = push.doorSeen or {}

		for e in pairs(push.riskDoors) do
			local d = game.getObjectByID(e.id)
			local st = d and (d.opened or d.moving) and true or false

			if push.doorSeen[e.id] == nil then
				push.doorSeen[e.id] = st
			elseif push.doorSeen[e.id] ~= st then
				push.doorSeen[e.id] = st

				local near, seer = false, nil

				for _, g in ipairs(push.all) do
					if not down(g) then
						local gx, gy = g:getCenter()
						local d2 = (gx - e.x) ^ 2 + (gy - e.y) ^ 2

						if d2 < 64 ^ 2 then
							near = true
						elseif not seer and d2 < 320 ^ 2 then
							-- (he'd see it: nothing opaque between)
							local ux, uy, dd = cueUnit(e.x - gx, e.y - gy)
							local clear = true

							for s = 8, dd - 12, 8 do
								local i = B.g.index(gx + ux * s, gy + uy * s)

								if H.opaque(B, i, push.doorSeen) and not B.doorOf[i] then
									clear = false

									break
								end
							end

							seer = clear and g or nil
						end
					end
				end

				if not near and seer then
					cue(push, e.x, e.y, false, st and "a door opened" or "a door closed", seer)
				end
			end
		end
	end

	-- men down; window men off their post
	for _, g in ipairs(push.all) do
		if down(g) and not g._cueDown then
			g._cueDown = true

			local gx, gy = g:getCenter()

			cue(push, gx, gy, true, "a teammate down")
		end
	end

	for _, m in ipairs(push.cordon and push.cordon.plan or {}) do
		local g = push.byId[m.id]

		if g and not down(g) and not g._cue and m.post.kind == "window" and not m._offCue then
			local gx, gy = g:getCenter()

			if (gx - m.spot.x) ^ 2 + (gy - m.spot.y) ^ 2 > 80 ^ 2 and (gx - m.post.x) ^ 2 + (gy - m.post.y) ^ 2 > 80 ^ 2 then
				m._offCue = true
				cue(push, m.spot.x, m.spot.y, false, "a window man not at his post")
			end
		end
	end

	-- the distracted men
	for _, g in ipairs(push.all) do
		local c = g._cue

		if c then
			local age = t - c.t0
			local done = down(g) or age > CUE_MAX

			if c.role == "check" and not c.going and age >= CUE_LOOK then
				local sx, sy = checkSpot(push, c.x, c.y, g)
				local gx, gy = g:getCenter()

				c.going = true

				if (sx - gx) ^ 2 + (sy - gy) ^ 2 <= CUE_WALK ^ 2 then
					g._hcGoal = { x = sx, y = sy, face = math.directiontodeg(c.y - sy, c.x - sx), at = t }
				else
					c.arrT = t -- (too far to walk over: a longer look from here instead)
				end
			elseif c.role == "check" and c.going and not c.arrT and arrived(g) then
				c.arrT = t
			end

			if c.role == "check" and c.arrT and t - c.arrT >= CUE_CHECK then
				done = true
			elseif c.role == "cover" and age >= CUE_LOOK + CUE_CHECK then
				local checking = false

				for _, o in ipairs(push.all) do
					if o._cue and o._cue.c == c.c and o._cue.role == "check" then
						checking = true
					end
				end

				done = done or not checking
			end

			if done then
				g._cue = nil
				g._hcGoal = g._cueSaved or g._hcGoal

				if g._hcGoal then
					g._hcGoal.asked, g._hcGoal.prog = nil, nil
				end

				g._cueSaved = nil
				say(push, string.format("  %s: nothing there, back to it", g:getID()))
			end
		end
	end
end

local function breachStep(push)
	cueStep(push)
	for _, id in ipairs(push.doors) do
		local d = game.getObjectByID(id)

		if d and d.opened and d.interactorNPC then
			d.interactorNPC = false -- (the door they opened stays open)
		end
	end

	local t, busy, ready = now(), false, {}

	if T.MAKEWAY then makeWay(push) end

	-- window peeks: PEEK_AFTER s after the room's door opens, step to the glass (facing in) and stay there
	for _, pk in ipairs(push.peeks) do
		local g = pk.g

		if not g.dead and not pk.back then
			local d = game.getObjectByID(pk.door)

			if not pk.openT and d and (d.opened or d.moving) then
				pk.openT = t
			end

			if pk.openT and not pk.on and t - pk.openT >= PEEK_AFTER then
				pk.on = true
				goTo(g, pk.m.post.x, pk.m.post.y, pk.m.post.wx - pk.m.post.x, pk.m.post.wy - pk.m.post.y)
				g._hcTask = "window"
				say(push, string.format("  %s peeks into room %d", g:getID(), pk.team.room))
			end -- (Tim: he keeps looking in until the whole building is clear)
		end
	end

	for _, team in ipairs(push.teams) do
		local all = true

		for _, g in ipairs(team.men) do
			if not g.dead and not arrived(g) then
				all = false
			end
		end

		if team.phase == "in" then
			claimOnEntry(push, team)
			swapBlocked(push, team, t)
		end

		if team.phase == "toDoor" and (all or t - team.t > BREACH_MAX) then
			team.phase, team.t = "atDoor", t
		elseif team.phase == "atDoor" and not team.t then
			team.t = t
		elseif team.phase == "atDoor" and t - team.t >= DOOR_WAIT and not (push.pauseUntil and t < push.pauseUntil) then
			-- (Tim: no waiting for the other teams; partners all at this door -> at most DOOR_WAIT, then in)
			enterRoom(push, team)
		elseif team.phase == "in" and (all or t - team.t > BREACH_MAX) then
			team.phase, team.t = "look", t
			say(push, string.format("room %d: in place%s, looking round", team.room, all and "" or " (timeout)"))
		elseif team.phase == "look" and t - team.t >= LOOK then
			team.phase = "done"
			push.cleared = push.cleared or {}
			push.cleared[team.room] = true

			local byNext, free = {}, {}

			for _, g in ipairs(team.men) do
				if not g.dead then
					local k = team.next[g]

					if k then
						byNext[k] = byNext[k] or {}
						byNext[k][#byNext[k] + 1] = g
					else
						free[#free + 1] = g
					end
				end
			end

			for k, list in pairs(byNext) do
				push.teams[#push.teams + 1] = { room = k, men = list, phase = "atDoor" }
			end

			for _, g in ipairs(free) do
				push.done[#push.done + 1] = g
				g._hcFrom = team.room
			end

			say(push, string.format("room %d clear", team.room))
		end

		if team.phase == "toDoor" or team.phase == "in" or team.phase == "look" then
			busy = true
		elseif team.phase == "atDoor" then
			ready[#ready + 1] = team
		end
	end

	-- free men (Tim: a team clears the room it's next to, then the next one beside that; no walking across the map):
	-- the men who finished one room stay one team and take an open room entered from the room they just cleared,
	-- else the open room nearest them. 2-3 a room (a small room 2), never 1 left over; 1 man waits while others work.
	local guard = 0

	while #push.done > 0 and guard < 8 do
		guard = guard + 1

		local open = {}

		for k, q in ipairs(push.plan.rooms) do
			local from = q.from and roomIndex(push, q.from)

			if not push.claimed[k] and from and push.cleared[from] then
				open[#open + 1] = { k = k, q = q }
			end
		end

		if #open == 0 or (#push.done == 1 and busy) then
			break
		end

		-- the first free man's team (the men who cleared the same room), else everyone free
		local lead = push.done[1]
		local grp, rest = {}, {}

		for _, g in ipairs(push.done) do
			if g._hcFrom == lead._hcFrom then
				grp[#grp + 1] = g
			else
				rest[#rest + 1] = g
			end
		end

		if #grp == 1 and #rest > 0 then -- (alone: with the others)
			grp, rest = push.done, {}
		end

		local cx, cy = 0, 0

		for _, g in ipairs(grp) do
			local x, y = g:getCenter()

			cx, cy = cx + x / #grp, cy + y / #grp
		end

		local fromRoom = lead._hcFrom and push.plan.rooms[lead._hcFrom].room
		local best, bd

		for _, o in ipairs(open) do
			local d = (o.q.dx - cx) ^ 2 + (o.q.dy - cy) ^ 2 + (o.q.from == fromRoom and 0 or 1e9)
				- (o.q.room == push.priorityRoom and 4e9 or 0) -- (a loud cue's room first)

			if not bd or d < bd then
				best, bd = o, d
			end
		end

		local want = best.q.small and 2 or 3

		if #grp - want == 1 and not best.q.small then
			want = 4
		end

		table.sort(grp, function(g, h)
			local gx, gy = g:getCenter()
			local hx, hy = h:getCenter()

			return (gx - best.q.dx) ^ 2 + (gy - best.q.dy) ^ 2 < (hx - best.q.dx) ^ 2 + (hy - best.q.dy) ^ 2
		end)

		local go = {}

		for _, g in ipairs(grp) do
			if #go < want then
				go[#go + 1] = g
			else
				rest[#rest + 1] = g
			end
		end

		toDoor(push, go, best.k)
		push.done = rest
		busy = true
	end

	if not busy and #ready == 0 then
		local all = {}

		for _, g in ipairs(push.all) do
			all[#all + 1] = g
		end

		endPush(push, string.format("building clear in %.1f s: searching", t - push.tb))

		-- (Tim: nothing found, no door left: they go looking for the player; the game's alert state)
		for _, g in ipairs(all) do
			if not g.dead and g.state and g.state.goToAlert then
				g.state:goToAlert()
			end
		end
	end
end

local CALL_RADIUS = 1000 -- px (62 tiles) around the player: who is called to a house clear
local CALL_MIN = 4 -- at least this many, from further out if needed

-- Start a push on the building around (px, py): the free goons outside it within CALL_RADIUS (at least CALL_MIN, at
-- most n).
-- A closed door's tiles are FREE in the game's grid (WALKABLE once it has opened: door.lua), and the pathfinder only
-- refuses diagonal steps on WALKABLE tiles, so paths cut a closed doorway's corner: goons hit the frame, the game moved
-- their path point off the wall each touch and they swayed there 2 s (game b6/b7). WALKABLE now, as after a first open.
local function squareDoors(w)
	local PF

	local okW, wc = pcall(function() return world.PATHFIND_TILE_STATE end) -- (the world class global; the sim's world object is a stub)

	for _, c in ipairs({ w.PATHFIND_TILE_STATE, okW and wc or false }) do
		if not PF and type(c) == "table" and type(c.FREE) == "number" and type(c.WALKABLE) == "number" then
			PF = c
		end
	end

	T._sqN = PF and -1 or -2

	if not T.SQUARE_DOORS or not PF or not w.getObjects then
		return
	end

	T._sqN = 0

	for _, d in ipairs(w:getObjects()) do
		if d.DOOR and not d.GARAGE_DOOR and not d.opened and not d.moving and d.getPFGridUpdateIndexes then
			for _, i in ipairs(d:getPFGridUpdateIndexes() or {}) do
				if w:getPFGridValue(i) == PF.FREE then
					w:setPFGridIndexValue(i, PF.WALKABLE)
					T._sqN = T._sqN + 1
				end
			end
		end
	end
end

function T.startClear(px, py, n, alertedOnly)
	local w = game.worldObject
	squareDoors(w)
	local B = buildings(w)
	local b = B and H.buildingAt(B, px, py)

	if not b or pushes[b.id] then
		return nil, b and "already pushing" or "not in a building"
	end

	local cand = {}

	for _, g in ipairs(w:getNPCs()) do
		local st = g.state
		local answering = not alertedOnly or (st and (st.COMBAT or st.ALERT))

		-- (a goon shooting at someone, i.e. with an enemy in sight, stays in his fight)
		local busyFighting = g.getEnemyInSight and g:getEnemyInSight()

		if usable(g) and not g._hcPush and answering and not busyFighting then
			local x, y = g:getCenter()

			-- outside it, and not in a doorway (one step from a room): a goon that is effectively inside doesn't answer
			local near = false

			-- (32 px round: a guard sitting on furniture inside has no floor tile under him)
			for _, o in ipairs({ { 0, 0 }, { 16, 0 }, { -16, 0 }, { 0, 16 }, { 0, -16 }, { 32, 0 }, { -32, 0 }, { 0, 32 }, { 0, -32 },
				{ 24, 24 }, { -24, 24 }, { 24, -24 }, { -24, -24 } }) do
				local bb = H.buildingAt(B, x + o[1], y + o[2])

				if bb == b then
					near = true
				end
			end

			if not near then
				cand[#cand + 1] = { g = g, d = (x - px) ^ 2 + (y - py) ^ 2 }
			end
		end
	end

	table.sort(cand, function(p, q)
		return p.d < q.d
	end)

	local team, byId = {}, {}

	-- who is called (Tim 2026-11-25): everyone free within CALL_RADIUS of the player; fewer than CALL_MIN there: the
	-- nearest ones from further out fill up to CALL_MIN; at most n (8), nearest first
	local count = 0

	for _, c in ipairs(cand) do
		if c.d <= CALL_RADIUS ^ 2 then
			count = count + 1
		end
	end

	count = math.min(n or 8, math.max(count, math.min(CALL_MIN, #cand)))

	for k = 1, count do
		local g = cand[k].g
		local x, y = g:getCenter()
		local wp = g:getWeapon()
		local cat = wp and (wp.SHOTGUN and "SHOTGUN" or wp.PISTOL and "HANDGUN" or wp.category) or "HANDGUN"

		team[#team + 1] = { id = g:getID(), x = x, y = y, gun = type(cat) == "string" and cat or "SMG", dist = function(tx, ty)
			return T.walkDist(g, tx, ty)
		end }
		byId[g:getID()] = g
	end

	if #team < 2 then
		return nil, "no team"
	end

	local push = { building = b.id, t0 = now(), tp = now(), phase = "gather", k = 1, log = {}, all = {}, B = B, byId = byId,
		inside = {}, wteam = {}, jobs = {}, cleared = {}, roomIdx = {}, keepers = {}, opened = {}, doors = {}, openings = {} }

	for _, t in ipairs(team) do
		local g = byId[t.id]

		push.all[#push.all + 1] = g
		g._hcPush = push
		g:setSightPos(px, py)

		if g.state and g.state.id ~= "goon_combat" and g.state.goToCombat then
			g.state:goToCombat()
		end
	end

	pushes[b.id] = push
	game._housePush = push
	push.pfSaved = {}

	if T.CORDON and cordonStart(push, B, b, team, byId) then
		push.cordon.px, push.cordon.py = px, py

		return push
	end

	applyPlan(push, B, b, team, byId, px, py)

	return push
end

-- One step of every push per frame (from goon.finishUpdate's throttle-free path).
local lastStep = -1

local function stepPushes()
	if now() == lastStep then
		return
	end

	lastStep = now()

	for _, push in pairs(pushes) do
		local alive = false

		for _, g in ipairs(push.all) do
			if not g.dead and g._hcPush == push then
				alive = true
			end
		end

		if not alive then
			endPush(push, "team gone")
		else
			-- something else switched a member out of combat (waits, look-around, alert): back into the drill
			for _, g in ipairs(push.all) do
				if not g.dead and g._hcPush == push and g.state and g.state.id ~= "goon_combat" and g.state.goToCombat
					and now() - (g._hcBack or -9) > 0.5 then
					g._hcBack = now()
					g.state:goToCombat()

					if g._hcGoal then
						g._hcGoal.asked = nil
					end
				end
			end

			if push.cordon and not push.cordon.done then
				cordonStep(push)
			elseif push.teams then
				breachStep(push)
			else
				stepPush(push)
			end
		end
	end
end

-- An open door's leaf is a DOOR tile to the pathfinder (walkable, +4): paths ran along a leaf standing in the room
-- and the body got pinned on it; the native fix (bump -> use the door -> it shuts) is off for push goons. Their path
-- requests mark the tiles under open leaves (600 px around) as obstructed instead: per-request index overrides,
-- which the pathfinder threads receive with the request (found in the sim, 2026-11-25).
local doorObjs = setmetatable({}, { __mode = "k" })

local function leafBlocks(g)
	local w = game.worldObject
	local list = doorObjs[w]

	if not list then
		list = {}

		for _, o in ipairs(w:getObjects()) do
			if o.DOOR and not o.GARAGE_DOOR and o.body and o.jointX then
				list[#list + 1] = o
			end
		end

		doorObjs[w] = list
	end

	local out, seen = {}, {}
	local x, y = g:getCenter()
	local OB = world.PATHFIND_TILE_STATE.OBSTRUCTED
	local own = g.grid:worldToIndex(x, y)

	for _, o in ipairs(list) do
		if o.opened and not o.moving and (o.jointX - x) ^ 2 + (o.jointY - y) ^ 2 < 600 ^ 2 then
			local a = o.body:getAngle()

			-- (both sides of the leaf, 4 px off: a leaf on the line between two tile columns blocked only one, and
			-- the path ran through it from the other)
			for d = 8, (o.width or 48) - 2, 6 do
			for side = -4, 4, 8 do
				local lx = o.jointX + math.cos(a) * d - math.sin(a) * side
				local ly = o.jointY + math.sin(a) * d + math.cos(a) * side
				local i = g.grid:worldToIndex(lx, ly)

				-- (never the asking goon's own tile: in game goon_92 opened the street gate, its leaf swung beside
				-- him, his own tile went OBSTRUCTED and every path request came back empty for 13 s. Only that tile: with
				-- 28 px round him the leaf beside him stayed walkable and the sim's goon_59 pushed into it for 25 s)
				if i == own then
					seen[i] = true
				end

				if not seen[i] then
					seen[i] = true
					out[#out + 1] = { i, OB }
				end
			end
			end
		end
	end

	return out
end

T.leafBlocks = leafBlocks

local function askPath(self, tx, ty)
	-- stateTasks isn't in the mod sandbox's globals: through the game's own table (fallback: the native call)
	local tasks = G and G.stateTasks

	if not tasks then
		return self:initPathSearchTask(tx, ty)
	end

	local t = tasks:instantiate("get_path")
	local blocks = leafBlocks(self.actor)

	if self.actor._hcPush then
		-- (standing teammates are no longer walls for the route: long detours round them; they make way instead)

		local o = self.actor._hcAvoid

		if o and not o.dead then
			local ox, oy = o:getCenter()

			-- his tile and the four around it (bodies are 24 px, tiles 16: passing next to him still touches)
			if (ox - tx) ^ 2 + (oy - ty) ^ 2 > 40 ^ 2 then
				local i = self.actor.grid:worldToIndex(ox, oy)
				local W = self.actor.grid._gridWidth or 0

				for _, n in ipairs({ i, i + 1, i - 1, i + W, i - W }) do
					local B = self.actor._hcPush.B

					if not (B and B.doorOf[n]) then
						blocks[#blocks + 1] = { n, world.PATHFIND_TILE_STATE.OBSTRUCTED }
					end
				end
			end
		end

		self.actor._hcAvoid = nil
	end

	if #blocks > 0 then
		t.getIndexValueOverrides = function()
			return blocks
		end
	end

	-- count failed searches on the goal (the game's pathfinder needs a 2x2 gap; a spot past a desk may have none)
	local gl = self.actor._hcGoal

	t.onFail = function()
		if gl then
			gl.fails = (gl.fails or 0) + 1
		end
	end

	t:setTargetPos(tx, ty)
	self:setTask(t)
end

-- Moving as a team (Tim 2026-11-25; FM 3-06.11 3-25): goons heading the same way fall in behind each other on ONE
-- route instead of crossing each other's paths; GAP px nose to tail, nobody closes in on the man ahead (no shoving);
-- standing teammates are routed around; in the file the point man looks down his path, the middle men cover the
-- openings they pass (#2 left, #3 right: serpentine), the last man covers the rear.
local GAP = 40 -- px nose to tail (bodies are 24 px)
local FOLLOW_RANGE = 220 -- px: the man ahead this close (and headed the same way): fall in behind him
local SAME_WAY = 140 -- px: goals this close together count as the same destination
local TRAIL_STEP = 8 -- px between breadcrumbs
local INSIDE_SPEED = 43 -- the game's alert pace (86 px/s) inside and near the building; RUN further out
local PACE_NEAR = 250 -- px: within this of the goal (or inside) the team moves at the careful pace
local SECTOR_LOOK = 110 -- px: an opening this close, ahead or abeam, gets a gun on it

local function trailRecord(g, x, y)
	local tr = g._hcTrail

	if not tr then
		tr = {}
		g._hcTrail = tr
	end

	local l = tr[#tr]

	if not l or (l.x - x) ^ 2 + (l.y - y) ^ 2 >= TRAIL_STEP ^ 2 then
		tr[#tr + 1] = { x = x, y = y }

		if #tr > 60 then
			table.remove(tr, 1)
		end
	end
end

-- the point `back` px behind g along the way it came (its own position if it has no trail yet)
local function trailPoint(g, back)
	local x, y = g:getCenter()
	local tr = g._hcTrail or {}
	local left = back

	for k = #tr, 1, -1 do
		local p = tr[k]
		local d = math.sqrt((p.x - x) ^ 2 + (p.y - y) ^ 2)

		if d >= left then
			local f = left / d

			return x + (p.x - x) * f, y + (p.y - y) * f
		end

		left = left - d
		x, y = p.x, p.y
	end

	return x, y
end

local FILE_TASKS = { stack = true, hall = true, idle = true, keep = true }

-- the teammate directly ahead on the way to the same place, if any
local function leaderOf(push, g, x, y, gx, gy)
	-- in a stack chain: the man with the spot ahead, until he is there
	local ah = g._hcTask == "stack" and g._hcAhead

	if ah and not ah.dead and ah._hcTask == "stack" and ah._hcGoal and not arrived(ah) then
		local ax, ay = ah:getCenter()

		-- only while he is ahead of me on the way (closer to his spot than I am to mine + a gap)
		if (ah._hcGoal.x - ax) ^ 2 + (ah._hcGoal.y - ay) ^ 2 < (gx - x) ^ 2 + (gy - y) ^ 2 + 40 ^ 2 then
			return ah
		end
	end

	local dme = (gx - x) ^ 2 + (gy - y) ^ 2
	local best, bd

	for _, o in ipairs(push.all) do
		local ogl = o._hcGoal

		if o ~= g and not o.dead and ogl and now() >= ogl.at and FILE_TASKS[o._hcTask or ""] then
			local ox, oy = o:getCenter()
			local dd = (ox - x) ^ 2 + (oy - y) ^ 2
			local dgo = (gx - ox) ^ 2 + (gy - oy) ^ 2

			local vx, vy = 0, 0

			if o.body then
				vx, vy = o.body:getLinearVelocity()
			end

			-- he is ahead on both his way and mine, actually moving, and not following me (no cycles)
			local dmeHis = (ogl.x - x) ^ 2 + (ogl.y - y) ^ 2
			local dhimHis = (ogl.x - ox) ^ 2 + (ogl.y - oy) ^ 2

			if dd < FOLLOW_RANGE ^ 2 and dgo + 100 < dme and dhimHis + 100 < dmeHis and o._hcLead ~= g
				and vx * vx + vy * vy > 20 ^ 2 and (ogl.x - gx) ^ 2 + (ogl.y - gy) ^ 2 < SAME_WAY ^ 2
				and not arrived(o) and (not bd or dd < bd) then
				best, bd = o, dd
			end
		end
	end

	return best
end

local function standingBlocks(push, g, tx, ty, out)
	-- teammates standing still are obstacles for my route (not for my own spot or theirs if it is mine)
	local OB = world.PATHFIND_TILE_STATE.OBSTRUCTED
	local x, y = g:getCenter()

	for _, o in ipairs(push.all) do
		if o ~= g and not o.dead and o.body then
			local ox, oy = o:getCenter()
			local vx, vy = o.body:getLinearVelocity()

			-- only one who is at his spot (not one stuck on the way: two of those block each other for good), and
			-- never a doorway (the only way through)
			local i = g.grid:worldToIndex(ox, oy)

			if vx * vx + vy * vy < 15 ^ 2 and o._hcGoal and arrived(o) and not (push.B and push.B.doorOf[i])
				and (ox - x) ^ 2 + (oy - y) ^ 2 < 400 ^ 2 and (ox - x) ^ 2 + (oy - y) ^ 2 > 20 ^ 2
				and (ox - tx) ^ 2 + (oy - ty) ^ 2 > 24 ^ 2 then
				out[#out + 1] = { i, OB }
			end
		end
	end

	return out
end

T.standingBlocks = standingBlocks

-- who keeps going when two are in each other's way: entering a room > the window team > stacking > the rest; a man
-- standing at his spot outranks one walking past
local RANK = { dom = 4, window = 4, ["window ready"] = 3, stack = 2, keep = 2, hall = 1, idle = 1 }

-- who goes first when two moving teammates meet: entries > window team > stack (lower spot first) > the rest >
-- the outside holders; ties by id
function T.priority(g)
	local r = RANK[g._hcTask or ""] or -1

	local job = g._hcPush and g._hcTask == "stack"

	if job then
		for _, jb in pairs(g._hcPush.jobs or {}) do
			for k, o in pairs(jb.st and jb.st.owner or {}) do
				if o == g then
					r = r + (10 - k) * 0.05
				end
			end
		end
	end

	if g._hcTask == "dom" and g._hcEntry then
		r = r + (10 - g._hcEntry) * 0.05 -- #1 through the door before #2
	end

	return r
end

function T.rightOfWay(g)
	local r = RANK[g._hcTask or ""] or 0

	if g._hcGoal and arrived(g) then
		r = r + 0.5
	end

	return r
end

-- Fluid movement (Tim 2026-11-26): push teammates move like a soft blob instead of files, give-way waits and
-- step-asides. Each still follows his own game path; on top of it, teammates near him steer him (the game's own
-- hook: goon.usePath walks towards path point - velOffset): a soft push apart below BLOB_SEP (bodies 24 px, so close
-- without contact), and, with teammates whose routes agree (merged), a pull to their centre and a shared heading.
-- Routes that part (heading > 60 deg apart or > BLOB_MERGE px) unmerge. In narrow passages the sideways pulls drop:
-- the blob streams through, the man ahead first, the one behind eases off instead of shoving. Head-on: keep right.
T.FLUID = true
-- sep: push apart below (px); keep: pulled together above; merge: merged within; coh / ali / push: weights;
-- ahead: s of look-ahead for closing speed; room: a man at his spot steps aside for one passing this close
-- band: a man ahead of his blob's centre eases off (the blob moves at one speed); spring: links to merged teammates pull
-- to the same length (one stretched link lengthens the others: the blob spreads and gathers as a whole)
T.BLOB = { sep = 40, keep = 48, merge = 140, coh = 0.5, ali = 0.3, push = 1.5, ahead = 0.2, room = 32, band = 1.5, bandGoal = 100, bandLane = true, spring = 0,
	look = 40, lookLane = false, smooth = 0.12,
	partner = 2, pairKeep = 40, pairPull = 1.5, pairSep = 30, otherSep = 40,
	bandGap = true, bandSlack = 16, pairTravel = 120,
	sepCurve = 1.25, knn = 0, turnRate = 0, lineUp = 64, lineK = 1.5, pairReach = 160,
	leafKeep = 20, leafPush = 0.4, rally = 1, rallyWait = 4, rallyEta = 6,
	assignStack = false, assignHold = true } -- partner: 0 off, 1 tether, 2 close, 3 abreast, 4 file -- look: px of path looked ahead; smooth: s to ease direction changes

local function unit(x, y)
	local d = math.sqrt(x * x + y * y)

	if d < 1e-6 then
		return 0, 0, 0
	end

	return x / d, y / d, d
end

local function narrowAt(x, y, hx, hy)
	local B = buildings(game.worldObject)

	if not B then
		return false
	end

	local free = 0

	for _, s in ipairs({ 1, -1 }) do
		local i = B.g.index(x - hy * 24 * s, y + hx * 24 * s)

		if B.m.walk(i) and not B.doorOf[i] then
			free = free + 1
		end
	end

	-- a doorway tile under him, or walls on both sides: a one-man lane
	return free == 0 or B.doorOf[B.g.index(x, y)] ~= nil or B.doorOf[B.g.index(x + hx * 16, y + hy * 16)] ~= nil
end

function T.blobSteer(a, mates)
	-- (a push may carry its own blob settings over T.BLOB: patrol squads walk tighter than a house clear)
	local BL = a._hcPush and a._hcPush.blobK or T.BLOB
	local BLOB_SEP, BLOB_KEEP, BLOB_MERGE, BLOB_COH, BLOB_ALI, BLOB_PUSH = BL.sep, BL.keep, BL.merge, BL.coh, BL.ali, BL.push
	if not (a.path and a.realPathX) then
		a.velOffsetX, a.velOffsetY, a._blobN, a._blobH, a._blobPrev, a._blobD = nil, nil, nil, nil, nil, nil
		return
	end

	local x, y = a:getCenter()

	-- a path point a teammate stands on (or right next to) can't be reached without touching him: skip it (the
	-- pathfinder doesn't know where teammates stand)
	for _ = 1, 3 do
		local covered = false

		if a.path[(a.pathIdx or 0) + (a.pathDirection or 1)] then
			for _, o in ipairs(mates) do
				if o ~= a and not o.dead and o.body then
					local ovx, ovy = o.body:getLinearVelocity()
					local ox, oy = o:getCenter()

					if ovx * ovx + ovy * ovy < 15 ^ 2 and (ox - a.realPathX) ^ 2 + (oy - a.realPathY) ^ 2 < 22 ^ 2 then
						covered = true
					end
				end
			end
		end

		if not covered then
			break
		end

		a:advancePathIndex()

		if not a.realPathX then
			return
		end
	end

	local rx, ry = a.realPathX, a.realPathY
	local qx, qy = unit(rx - x, ry - y) -- straight at the next path point: what goon.usePath walks towards

	if qx == 0 and qy == 0 then
		return
	end

	-- route heading: the game's own path look-ahead (smoother than the next tile)
	local hx, hy = unit((a.pathLookCurX or rx) - x, (a.pathLookCurY or ry) - y)

	if hx == 0 and hy == 0 then
		hx, hy = qx, qy
	end

	a._blobH, a._blobQ = { hx, hy }, { qx, qy }

	local narrow = narrowAt(x, y, hx, hy)

	-- the doorway ahead on my path (first door tile in the next few points): two men heading into it measure who's
	-- first by it, the same point for both (each by his own next point, both were "first")
	local refX, refY = rx, ry
	local BB = buildings(game.worldObject)

	if BB and a.adjustPathCoords then
		for k = a.pathIdx or 1, math.min(#a.path, (a.pathIdx or 1) + 5) do
			local qx2, qy2 = a:adjustPathCoords(a.path[k])

			if qx2 and BB.doorOf[BB.g.index(qx2, qy2)] then
				refX, refY = qx2, qy2
				break
			end
		end
	end

	-- the path as a lane, not a string of points: the game walks every point to within 8 px, so two can't follow
	-- one path side by side (they converge on it and touch). Walk along the segment towards the next point and
	-- drift back to its line; a point passed abeam counts as reached. In a one-man lane: the points, exactly.
	local pv = a._blobPrev

	if not pv or pv.rx ~= rx or pv.ry ~= ry then
		pv = { rx = rx, ry = ry, x = pv and pv.rx or x, y = pv and pv.ry or y }
		a._blobPrev = pv
	end

	local px, py = qx, qy

	if not narrow then
		local gx, gy = unit(rx - pv.x, ry - pv.y)

		if gx ~= 0 or gy ~= 0 then
			local nextPt = a.path[(a.pathIdx or 0) + (a.pathDirection or 1)]

			if nextPt and (x - rx) * gx + (y - ry) * gy > -6 and (rx - x) ^ 2 + (ry - y) ^ 2 < 40 ^ 2 then
				a:advancePathIndex()
			end

			-- (the last point: straight at it, the lane ends there)
			if nextPt then
				local e = math.max(-1, math.min(1, ((x - rx) * -gy + (y - ry) * gx) / 40)) -- off the line, left +

				px, py = unit(gx + gy * e * 0.8, gy - gx * e * 0.8)
			end
		end
	end

	-- wall slide: the line to my next path point clips a wall corner (the game shifts points half a tile off walls;
	-- a doorway point seen from beside the frame lies through the corner): go along the free axis first, round the
	-- corner, instead of into it. In game goon_54 pressed the wall top beside the north door for 10 s (wall friction;
	-- the sim let him slide along it)
	do
		local BWs = buildings(game.worldObject)

		local function lineClear(tx, ty)
			local ux, uy, dd = unit(tx - x, ty - y)

			-- (to the target and a body radius past it: the body's front edge reaches the wall first)
			for t = 6, dd + 12, 6 do
				for _, o in ipairs({ 0, 11, -11 }) do
					local i = BWs.g.index(x + ux * t - uy * o, y + uy * t + ux * o)

					if not BWs.m.walk(i) and not BWs.doorOf[i] then
						return false
					end
				end
			end

			return true
		end

		-- (only when pressed: under 30 px/s for 0.4 s; as a rule the axis moves broke every smooth doorway diagonal)
		local vx0, vy0 = a.body:getLinearVelocity()

		if vx0 * vx0 + vy0 * vy0 < 30 ^ 2 then
			a._pressT = a._pressT or now()
		else
			a._pressT = nil
		end

		if BWs and a._pressT and now() - a._pressT > 0.4 and not lineClear(rx, ry) then
			local ddx, ddy = rx - x, ry - y
			local best

			for _, c in ipairs({ { ddx > 0 and 1 or -1, 0, math.abs(ddx) }, { 0, ddy > 0 and 1 or -1, math.abs(ddy) } }) do
				if c[3] > 2 and lineClear(x + c[1] * 16, y + c[2] * 16) and (not best or c[3] > best[3]) then
					best = c
				end
			end

			if best then
				px, py = best[1], best[2]
			end
		end
	end

	-- look-ahead (smooth): the path is a chain of 16 px tiles; heading for the next tile zigzags (the game's own walk
	-- turns ~165 deg/s down a straight hallway). Head for the furthest path point within BL.look px that I can walk
	-- to in a straight line (body-wide clear floor), like a man looking down the corridor, not at his feet.
	local BW = BL.look > 0 and buildings(game.worldObject)

	if BW and a.adjustPathCoords and (not narrow or BL.lookLane) then
		local function clear(tx, ty)
			local ux, uy, d = unit(tx - x, ty - y)

			for t = 6, d, 6 do
				local cx0, cy0 = x + ux * t, y + uy * t

				for _, o in ipairs({ 0, 11, -11 }) do
					local i = BW.g.index(cx0 - uy * o, cy0 + ux * o)

					if not BW.m.walk(i) and not BW.doorOf[i] then
						return false
					end
				end
			end

			return true
		end

		local lx, ly, walked, ax0, ay0 = nil, nil, 0, x, y

		for k = a.pathIdx or 1, math.min(#a.path, (a.pathIdx or 1) + 8) do
			local tx, ty = a:adjustPathCoords(a.path[k])

			if not tx then
				break
			end

			local seg = math.sqrt((tx - ax0) ^ 2 + (ty - ay0) ^ 2)

			-- (the point exactly BL.look along the path, partway along a segment: it slides, never jumps a tile)
			if walked + seg > BL.look then
				local f = (BL.look - walked) / math.max(seg, 1e-6)
				local mx0, my0 = ax0 + (tx - ax0) * f, ay0 + (ty - ay0) * f

				if clear(mx0, my0) then
					lx, ly = mx0, my0
				end

				break
			end

			walked = walked + seg
			ax0, ay0 = tx, ty

			if not clear(tx, ty) then
				break
			end

			lx, ly = tx, ty
		end

		if lx and (lx - x) ^ 2 + (ly - y) ^ 2 > 4 ^ 2 then
			px, py = unit(lx - x, ly - y)
		end
	end
	local sx, sy, cx, cy, ax, ay, n, fwd = 0, 0, 0, 0, 0, 0, 0, 1
	local links, backOff = {}, nil
	local minDc = 1e9
	local myRank = T.priority(a)
	local mvx, mvy = a.body:getLinearVelocity()

	-- my partner, for the partner modes: only while we're headed for spots near each other (in a clear partners also
	-- split for roles, one in, one covering; the pull dragged them back together: the apartment clear stalled)
	local bud = a._hcBuddy
	local myG, budG = a._hcGoal, bud and bud._hcGoal

	if bud and not (myG and budG and (myG.x - budG.x) ^ 2 + (myG.y - budG.y) ^ 2 < BL.bandGoal ^ 2) then
		bud = nil
	end

	-- (and only within pairReach px with clear floor between us: the pull is a straight line, through walls. In
	-- game a partner 700 px away round the building dragged goon_87 against his path at 8 px/s for 20 s)
	if bud and bud.body then
		local bx, by = bud:getCenter()
		local d2 = (bx - x) ^ 2 + (by - y) ^ 2
		local BW3 = buildings(game.worldObject)
		local seen = d2 < BL.pairReach ^ 2

		if seen and BW3 then
			local ux, uy, dd = unit(bx - x, by - y)

			for t = 8, dd - 8, 8 do
				local i = BW3.g.index(x + ux * t, y + uy * t)

				if not BW3.m.walk(i) and not BW3.doorOf[i] then
					seen = false
					break
				end
			end
		end

		if not seen then
			bud = nil
		end
	end

	for _, o in ipairs(mates) do
		if o ~= a and not o.dead and o.body then
			local ox, oy = o:getCenter()
			local ux, uy, d = unit(ox - x, oy - y)
			local oh = o.path and o._blobH -- his route heading, while he walks one
			local same = oh and oh[1] * hx + oh[2] * hy
			local along = ux * px + uy * py -- > 0: he is in front of me (on my next step, not the look-ahead)

			-- merged: close and headed the same way. Pulled together only beyond the blob's spacing (never into him)
			if d < BLOB_MERGE and d > 1 and same and same > 0.5 then
				links[#links + 1] = o
				n = n + 1
				ax, ay = ax + oh[1], ay + oh[2]

				local pull = math.max(0, math.min(1, (d - BLOB_KEEP) / 60))

				cx, cy = cx + ux * pull, cy + uy * pull
			end

			-- where we'll be in 0.2 s at these speeds: closing fast counts as close already (bodies carry momentum)
			local ovx, ovy = o.body:getLinearVelocity()

			local dp = math.sqrt((ox + ovx * BL.ahead - x - mvx * BL.ahead) ^ 2 + (oy + ovy * BL.ahead - y - mvy * BL.ahead) ^ 2)
			local dc = math.min(d, dp)

			-- (mode 2: partners may come closer; others keep otherSep, so a pair reads as a unit in the group)
			local SEP = BLOB_SEP

			if BL.partner == 2 and bud then
				SEP = o == bud and BL.pairSep or BL.otherSep
			end

			-- (Tim, sim 87/91) nearly at my spot, and he stands at his (a spot of its own, 30+ px from mine): he doesn't
			-- push me off. Stack spots are 40 px apart = the spacing: his push cancelled my last steps and I stood 25 px
			-- short for 4 s. Only body contact counts then.
			local mg, og0 = a._hcGoal, o._hcGoal

			if mg and og0 and (mg.x - x) ^ 2 + (mg.y - y) ^ 2 < 60 ^ 2 and (og0.x - ox) ^ 2 + (og0.y - oy) ^ 2 < 20 ^ 2
				and (og0.x - mg.x) ^ 2 + (og0.y - mg.y) ^ 2 >= 30 ^ 2 and o.body and select(1, o.body:getLinearVelocity()) ^ 2 + select(2, o.body:getLinearVelocity()) ^ 2 < 15 ^ 2 then
				SEP = math.min(SEP, 26)
			end

			if dc < SEP and d > 0.5 then
				local w = (SEP - dc) / (SEP - 24) -- 0 at the edge, 1 at touching (24 px), more when overlapping

				minDc = math.min(minDc, dc)

				-- (sepCurve > 1: a soft onset, the push grows late instead of flicking on at the edge)
				if BL.sepCurve ~= 1 and w > 0 then
					w = w ^ BL.sepCurve
				end
				local lx, ly = ux - along * px, uy - along * py -- the part of him across my way

				-- who goes first where two would touch: the man further along my heading; level with me (or a
				-- one-man lane, where abreast doesn't fit): right of way (task priority, then id)
				local proj = (ox - x) * px + (oy - y) * py
				local level = math.abs(proj) < 6
				local first, tie

				local myLeft = (refX - x) ^ 2 + (refY - y) ^ 2
				local hisLeft = (refX - ox) ^ 2 + (refY - oy) ^ 2

				-- (he goes through only if his spot is past the doorway on my way; a man whose spot is at the door frame
				-- isn't going through: sim room 6, #1 waited 13 s behind #2 standing at his door-frame spot)
				local og = o._hcGoal
				local through = og and ((og.x - refX) * hx + (og.y - refY) * hy) > 8

				if narrow and same and same > 0.3 and through then
					-- a one-man lane, both headed into it: first come (nearer my next point), first through
					first = hisLeft + 16 < myLeft or (math.abs(hisLeft - myLeft) <= 16 and tostring(o:getID()) < tostring(a:getID()))
				elseif level or (narrow and math.abs(proj) < 18) then
					tie = true
					local r = T.priority(o)

					first = r > myRank or (r == myRank and tostring(o:getID()) < tostring(a:getID()))
				else
					first = proj > 0
				end

				-- he goes first, the same way as me, and is in my way: ease off (no shoving). Coming the other way or
				-- standing (stopped himself, maybe waiting for me): never wait for him (two would wait for each other for
				-- good), go round him. In a lane I wait for the man nearer the way in, moving or not
				local moving = ovx * ovx + ovy * ovy > 15 ^ 2

				-- (against this man's spacing: a partner allowed to 30 px held the one behind to half speed against 40)
				if first and along > -0.2 and same and same > 0.3 and (moving or narrow) then
					fwd = math.min(fwd, math.max(0, (dc - 26) / (math.max(SEP, 30) - 26)))

					-- at a doorway, the one who waits also gives the first man room to turn in (he swings across)
					if narrow and dc < 30 then
						backOff = backOff or { -ux, -uy }
					end
				end

				-- a man standing nearly dead ahead: slow while the side push takes me round him (the further round, the
				-- faster again; never to a stop, he isn't moving out of my way)
				if not moving and along > 0.6 then
					fwd = math.min(fwd, 0.35 + 0.65 * math.max(0, (dc - 24) / (BLOB_SEP - 24)) + (1 - along) * 1.5)
				end

				-- level with him at a one-man lane and he has right of way (the tie-break can't cycle): I step back out of
				-- his way, even while he stands (he is pressed against me)
				if first and tie and narrow and d < 34 then
					backOff = backOff or { -ux, -uy }
				end

				-- each walking into the other (both next steps point at the other man): the one with less right of way
				-- backs off; waiting alone deadlocks, the other is pressed against him
				local oq = o.path and o._blobQ
				local hisInto = oq and -(ux * oq[1] + uy * oq[2]) or -1

				if along > 0.3 and hisInto > 0.3 and d < 30 then
					local r = T.priority(o)

					if r > myRank or (r == myRank and tostring(o:getID()) < tostring(a:getID())) then
						backOff = backOff or { -ux, -uy }
					end
				end

				-- push apart: across my heading always (less in a lane), along it too when he is behind / beside me
				local k = BLOB_PUSH * w * (narrow and 0.4 or 1)

				if along > 0.2 then
					-- right in front of me (nothing across to push off): pass him on the right
					if lx * lx + ly * ly < 0.15 ^ 2 then
						lx, ly = py * 0.4, -px * 0.4
					end

					sx, sy = sx - lx * k, sy - ly * k
				else
					sx, sy = sx - ux * k, sy - uy * k
				end
			end

			-- head-on (he comes my way, ahead of me, less than two bodies off my line): step aside early
			if same and same < -0.5 and d < 130 and along > 0.3 then
				-- (pass on the side we're already on: keep right only when dead on; both turning right from opposite
				-- lanes swapped lanes into each other)
				local so = (ox - x) * -py + (oy - y) * px -- he is to my right: > 0
				local off = math.abs(so)

				if off < 44 then
					local k = 0.9 * (1 - off / 44) * (narrow and 0.4 or 1)
					local side = so > 6 and -1 or 1

					sx, sy = sx - py * k * side, sy + px * k * side
				end
			end
		end
	end

	a._blobN = links

	-- open door leaves: keep 20 px off them, like off a teammate. In game the leaf is a solid body: goon_57 brushed
	-- the north door's leaf and took 4 s through the doorway with goon_54 stuck behind him (the sim's thin static leaf
	-- costs nothing to brush)
	local dlist = doorObjs[game.worldObject]

	if dlist then
		for _, o in ipairs(dlist) do
			if o.opened and o.jointX and (o.jointX - x) ^ 2 + (o.jointY - y) ^ 2 < 70 ^ 2 then
				local an = o.body:getAngle()
				local w = o.width or 48
				local vx, vy = math.cos(an) * w, math.sin(an) * w
				local t = math.max(0, math.min(1, ((x - o.jointX) * vx + (y - o.jointY) * vy) / (w * w)))
				local cx0, cy0 = o.jointX + vx * t, o.jointY + vy * t
				local ux, uy, dl = unit(x - cx0, y - cy0)

				if dl < BL.leafKeep and dl > 0.5 then
					local k = BL.leafPush * (BL.leafKeep - dl) / (BL.leafKeep - 12)

					sx, sy = sx + ux * k, sy + uy * k
				end
			end
		end
	end

	-- knn: the group pull to my BL.knn nearest merged teammates only (springs to neighbours, not to the blob's centre:
	-- a lattice holds its shape, a centre pull shifts with every man who moves)
	if BL.knn > 0 and n > BL.knn then
		local ds = {}

		for _, o in ipairs(links) do
			local ox, oy = o:getCenter()

			ds[#ds + 1] = { o = o, d = math.sqrt((ox - x) ^ 2 + (oy - y) ^ 2), ox = ox, oy = oy }
		end

		table.sort(ds, function(p1, p2) return p1.d < p2.d end)
		cx, cy = 0, 0

		for k = 1, BL.knn do
			local e = ds[k]
			local pull = math.max(0, math.min(1, (e.d - BLOB_KEEP) / 60))

			cx, cy = cx + (e.ox - x) / e.d * pull, cy + (e.oy - y) / e.d * pull
		end

		cx, cy = cx * n / BL.knn, cy * n / BL.knn -- (the pull below divides by n)
	end

	-- partner first (Tim 2026-11-26: stick close to the partner). Modes, T.BLOB.partner:
	-- 1 tether: an elastic back to him beyond pairKeep px, and the one ahead eases off until he's level
	-- 2 close: partners may come to pairSep px of each other, and the group pull is towards him only
	-- 3 abreast: I steer for the slot at his shoulder (pairKeep px to his side, the side I'm on), level with him
	-- 4 file: the one with less right of way walks in his footsteps, pairKeep px behind; the leader waits for him
	if BL.partner > 0 and bud and not bud.dead and bud.body and bud._hcPush == a._hcPush then
		local bx, by = bud:getCenter()
		local ux, uy, d = unit(bx - x, by - y)
		local bh = bud.path and bud._blobH or { hx, hy }
		local mode, K = BL.partner, BL.pairKeep

		-- (the pull and the wait only while travelling, both of us over pairTravel px from our spots: near them each
		-- man takes his own position, a stack spot, an entry; pulled there, house clears stalled)
		local myG2, budG2 = a._hcGoal, bud._hcGoal
		local travelling = myG2 and budG2 and (myG2.x - x) ^ 2 + (myG2.y - y) ^ 2 > BL.pairTravel ^ 2
			and (budG2.x - bx) ^ 2 + (budG2.y - by) ^ 2 > BL.pairTravel ^ 2

		if (mode == 1 or mode == 2) and travelling then
			if d > K then
				local k = BL.pairPull * math.min(1, (d - K) / 40)

				sx, sy = sx + ux * k, sy + uy * k
			end

			-- (ahead of him and the gap opening past pairKeep + bandSlack: wait. Just being ahead (a pair in file always
			-- is) slowed every pair to 40-80% speed)
			local ahead = (x - bx) * hx + (y - by) * hy
			local open = d - K - BL.bandSlack

			if ahead > 4 and open > 0 and bud.path then
				fwd = math.min(fwd, math.max(0.4, 1 - open / 60))
			end

			-- (mode 2 kept the group pull to the whole blob: without it the pairs drifted apart, a six-man group fell
			-- into three)
		elseif mode == 3 then
			local side = ((x - bx) * -bh[2] + (y - by) * bh[1]) >= 0 and 1 or -1
			local tx, ty = bx - bh[2] * K * side, by + bh[1] * K * side
			local vx, vy, dt0 = unit(tx - x, ty - y)
			local k = BL.pairPull * math.min(1, dt0 / 40)

			if not narrow then
				sx, sy = sx + vx * k, sy + vy * k
			end

			local ahead = (x - bx) * bh[1] + (y - by) * bh[2]

			if ahead > 10 and bud.path then
				fwd = math.min(fwd, math.max(0.4, 1 - (ahead - 10) / 50))
			end
		elseif mode == 4 then
			local r, mr = T.priority(bud), T.priority(a)
			local follower = mr < r or (mr == r and tostring(a:getID()) > tostring(bud:getID()))

			if follower and bud.path then
				local tx, ty = bx - bh[1] * K, by - bh[2] * K
				local vx, vy, dt0 = unit(tx - x, ty - y)
				local k = BL.pairPull * math.min(1, dt0 / 40)

				sx, sy = sx + vx * k, sy + vy * k
			elseif not follower and d > K + 24 and bud.path then
				fwd = math.min(fwd, math.max(0.4, 1 - (d - K - 24) / 60))
			end
		end
	end

	-- lineUp: a one-man lane coming up on my path (within BL.lineUp px): the pair goes into file before it, the one
	-- with less right of way steering in behind his partner, instead of both arriving abreast and sorting it out there
	if BL.lineUp > 0 and bud and not narrow and bud.path and a.adjustPathCoords then
		local BW2 = buildings(game.worldObject)
		local laneAhead, walked, px0, py0 = false, 0, x, y

		for k = a.pathIdx or 1, math.min(#a.path, (a.pathIdx or 1) + 6) do
			local tx, ty = a:adjustPathCoords(a.path[k])

			if not tx then
				break
			end

			walked = walked + math.sqrt((tx - px0) ^ 2 + (ty - py0) ^ 2)
			px0, py0 = tx, ty

			if walked > BL.lineUp then
				break
			end

			local i = BW2 and BW2.g.index(tx, ty)

			if i and BW2.doorOf[i] then
				laneAhead = true
				break
			end
		end

		if laneAhead then
			local r, mr = T.priority(bud), T.priority(a)
			local bx, by = bud:getCenter()
			local follower = mr < r or (mr == r and tostring(a:getID()) > tostring(bud:getID()))

			if follower then
				local bh = bud._blobH or { hx, hy }
				local tx, ty = bx - bh[1] * BL.pairKeep, by - bh[2] * BL.pairKeep
				local vx, vy, dt0 = unit(tx - x, ty - y)
				local k = BL.lineK * math.min(1, dt0 / 30)

				sx, sy = sx + vx * k, sy + vy * k

				-- (and don't overtake him on the way in)
				if (x - bx) * hx + (y - by) * hy > -BL.pairKeep * 0.5 then
					fwd = math.min(fwd, 0.6)
				end
			end
		end
	end

	if n > 0 then
		-- the blob: me and the teammates I'm merged with
		local mx, my, sum = x, y, 0

		for _, o in ipairs(links) do
			local ox, oy = o:getCenter()

			mx, my = mx + ox, my + oy
			sum = sum + math.sqrt((ox - x) ^ 2 + (oy - y) ^ 2)
		end

		mx, my = mx / (n + 1), my / (n + 1)

		-- band: ahead of the blob's centre along my way -> slower (60 px ahead: band x 60% slower, at least 40% speed).
		-- The blob for this: teammates headed for spots near mine (merged only by heading, others part soon). bandLane:
		-- in one-man lanes too (without it the hallway's front man still ran off past its end doorway)
		local gl0 = a._hcGoal

		if BL.band > 0 and (BL.bandLane or not narrow) and gl0 then
			local bx, by, bn = x, y, 1

			for _, o in ipairs(links) do
				local og = o._hcGoal

				if og and (og.x - gl0.x) ^ 2 + (og.y - gl0.y) ^ 2 < BL.bandGoal ^ 2 then
					local ox, oy = o:getCenter()

					bx, by, bn = bx + ox, by + oy, bn + 1
				end
			end

			if bn > 1 and BL.bandGap then
				-- (gap version: a group is deep by nature, six men in a street are three ranks; the front rank always
				-- being ahead of the centre held the whole group to ~58% speed. Wait only when the gap to the nearest
				-- man behind me opens past keep + bandSlack: the string pulls, not the order)
				local gapBehind

				for _, o in ipairs(links) do
					local og = o._hcGoal

					if og and (og.x - gl0.x) ^ 2 + (og.y - gl0.y) ^ 2 < BL.bandGoal ^ 2 then
						local ox, oy = o:getCenter()

						if (x - ox) * hx + (y - oy) * hy > 4 then
							local dd = math.sqrt((ox - x) ^ 2 + (oy - y) ^ 2)

							gapBehind = math.min(gapBehind or dd, dd)
						end
					end
				end

				local open = gapBehind and gapBehind - BL.keep - BL.bandSlack

				if open and open > 0 then
					fwd = math.min(fwd, math.max(0.4, 1 - BL.band * open / 60 * 0.6))
				end
			elseif bn > 1 then
				local ahead = (x - bx / bn) * hx + (y - by / bn) * hy

				if ahead > 8 then
					fwd = math.min(fwd, math.max(0.4, 1 - BL.band * (ahead - 8) / 60 * 0.6))
				end
			end
		end

		-- spring: each link towards the blob's typical link (my mean, never under the keep distance)
		if BL.spring > 0 then
			local rest = math.max(BL.keep, sum / n)

			for _, o in ipairs(links) do
				local ox, oy = o:getCenter()
				local ux, uy, d = unit(ox - x, oy - y)
				local k = BL.spring * math.max(-1, math.min(1, (d - rest) / rest))

				sx, sy = sx + ux * k, sy + uy * k
			end
		end

		-- direction-aware springs (patrol squads, Tim 2026-11-28: push.springs): a link stretched past its rest pulls
		-- back, shoulder to shoulder (across my heading) `side` strong, front-back `fb` (side = 1.5 x fb: keeping
		-- abreast matters more than the rows' depth, which still matters). Only pulls: the spacing keeps bodies apart.
		local spr = a._hcPush and a._hcPush.springs

		if spr then
			for _, o in ipairs(links) do
				local ox, oy = o:getCenter()
				local lon = (ox - x) * hx + (oy - y) * hy
				local lat = (ox - x) * -hy + (oy - y) * hx
				local kf = spr.fb * math.max(0, math.min(1, (math.abs(lon) - spr.restFB) / spr.restFB)) * (lon > 0 and 1 or -1)
				-- (narrow: no sideways pull, the blob streams through in file as everywhere else)
				local ks = narrow and 0 or spr.side * math.max(0, math.min(1, (math.abs(lat) - spr.restSide) / spr.restSide)) * (lat > 0 and 1 or -1)

				sx, sy = sx + hx * kf - hy * ks, sy + hy * kf + hx * ks
			end
		end
	end

	local dx, dy = px, py

	if n > 0 and not narrow then
		-- weaker near my own spot: I still stop where I'm meant to
		local gl = a._hcGoal
		local near = gl and math.min(1, math.sqrt((gl.x - x) ^ 2 + (gl.y - y) ^ 2) / 100) or 1

		dx, dy = dx + cx / n * BLOB_COH * near, dy + cy / n * BLOB_COH * near

		local alx, aly = unit(ax, ay)

		dx, dy = dx + alx * BLOB_ALI * near, dy + aly * BLOB_ALI * near
	end

	dx, dy = dx + sx, dy + sy

	-- never against my own path (a push from behind doesn't turn me round)
	local back = dx * px + dy * py

	if back < 0.2 then
		dx, dy = dx + px * (0.2 - back), dy + py * (0.2 - back)
	end

	local ux, uy = unit(dx, dy)

	-- coming in to my spot: ease off over the last 60 px (no running into the men standing at theirs)
	local gl = a._hcGoal

	-- (BL.arriveEase false: a patrol follower's spot walks on ahead of him; easing in kept him at ~75% for good)
	if gl and not gl.via and BL.arriveEase ~= false then
		local dg = math.sqrt((gl.x - x) ^ 2 + (gl.y - y) ^ 2)

		fwd = math.min(fwd, math.max(0.35, dg / 60))
	end

	dx, dy = ux * fwd, uy * fwd

	if a._rallyHold then
		fwd, dx, dy = 0, 0, 0 -- waiting at the junction for the man whose route joins mine
	end

	a._blobFwd = fwd -- (debug / tests: the pace this frame)

	if backOff then
		dx, dy = backOff[1] * 0.5, backOff[2] * 0.5
	end

	-- smooth: ease the walk direction and pace over BL.smooth s instead of snapping to each frame's sum
	if BL.smooth > 0 then
		local sm, t = a._blobS, now()

		if sm and t - sm.t < 0.5 then
			local k = math.min(1, (t - sm.t) / BL.smooth)

			dx, dy = sm.x + (dx - sm.x) * k, sm.y + (dy - sm.y) * k
		end

		a._blobS = { x = dx, y = dy, t = t }
	end

	-- turnRate: the walk turns at most BL.turnRate deg/s (no flicks), except about to touch someone (minDc < 28)
	if BL.turnRate > 0 then
		local tr, t = a._blobTR, now()
		local sp = math.sqrt(dx * dx + dy * dy)

		if tr and t - tr.t < 0.5 and sp > 0.05 and minDc > 28 then
			local want = math.atan2(dy, dx)
			local diff = (want - tr.a + math.pi) % (2 * math.pi) - math.pi
			local lim = math.rad(BL.turnRate) * math.max(t - tr.t, 1 / 60)

			if math.abs(diff) > lim then
				local an = tr.a + (diff > 0 and lim or -lim)

				dx, dy = math.cos(an) * sp, math.sin(an) * sp
			end
		end

		if sp > 0.05 then
			a._blobTR = { a = math.atan2(dy, dx), t = t }
		end
	end

	-- handed to the game's walk (goon.moveInDirection inside goon.usePath, hooked below). Not as velOffset (usePath
	-- walks towards path point - velOffset): the offset was worked out against this frame's path point and applied
	-- next update against a new one, a ~20 deg swing at every tile step (wiggle)
	a._blobD = { dx, dy }
	a.velOffsetX, a.velOffsetY = nil, nil
end

-- is this door on my route: my way ahead (from where I stand, through my next path points, or the doorway point I'm
-- sent through) crosses its leaf. A path running alongside a closed leaf (a hallway past side doors) doesn't.
function T.doorOnRoute(g, door)
	local jx, jy = door.jointX, door.jointY

	if not (jx and door.body) then
		return true -- not a swing door we can measure: leave it to the game
	end

	local an = door.body:getAngle()
	local w = (door.width or 48) + 4
	local ex, ey = jx + math.cos(an) * w, jy + math.sin(an) * w

	local function side(px, py, ax, ay, bx, by)
		return (bx - ax) * (py - ay) - (by - ay) * (px - ax)
	end

	local function crosses(ax, ay, bx, by)
		return side(ax, ay, jx, jy, ex, ey) * side(bx, by, jx, jy, ex, ey) <= 0
			and side(jx, jy, ax, ay, bx, by) * side(ex, ey, ax, ay, bx, by) <= 0
	end

	local x, y = g:getCenter()
	local gl = g._hcGoal

	if gl and gl.via and crosses(x, y, gl.via.x, gl.via.y) then
		return true
	end

	if g.path and g.pathIdx and g.adjustPathCoords then
		local ax, ay = x, y

		for k = g.pathIdx, math.min(#g.path, g.pathIdx + 6) do
			local px, py = g:adjustPathCoords(g.path[k])

			if px then
				if crosses(ax, ay, px, py) then
					return true
				end

				ax, ay = px, py
			end
		end
	end

	return false
end

-- where a middle man points his gun: the nearest opening on his side, else his side, ahead
-- Risk aim (Tim): the barrel goes where an enemy is most likely: 36 rays round the man (to a wall / closed door), each
-- scored by the building floor along it nobody's barrel has crossed yet (rooms not cleared) and the doorways into rooms
-- not cleared (those stay risky: someone can step out any time), nearer counting more; a direction a teammate within
-- 64 px already covers counts less. As barrels cross the floor (push.swept, marked from every man's actual barrel) the
-- risk moves on, which makes the sweep. nil: nothing left to cover (the old facing rules).
local RISK_RANGE, RISK_DT = 360, 0.15

local function riskAim(push, a, x, y, cone)
	local B, b = push.B, push.cordon and push.cordon.b

	if not B or not b or not push.plan then
		return nil
	end

	local g = B.g

	riskInit(push, B, b)

	local open = {}

	for e in pairs(push.riskDoors) do
		local d = game.getObjectByID(e.id)

		if d and (d.opened or d.moving) then
			open[e.id] = true
		end
	end

	local function uncleared(r)
		local j = r and push.roomJ[r.id]

		return r and not (j and push.cleared[j])
	end

	local function march(ang, fn)
		local dx, dy = math.cos(ang), math.sin(ang)
		local last

		for d = 8, RISK_RANGE, 8 do
			local i = g.index(x + dx * d, y + dy * d)

			if H.opaque(B, i, open) then
				-- (a closed door into an uncleared room: the risk is the door itself)
				local e = B.doorOf[i]

				if e and i ~= last then
					fn(i, d, e)
				end

				return
			end

			if i ~= last then
				fn(i, d)
				last = i
			end
		end
	end

	-- my barrel now: what it crosses is swept
	march(math.rad(a.viewAngle or 0), function(i)
		push.swept[i] = true
	end)

	if a._riskT and now() - a._riskT < RISK_DT and (a._riskCone ~= nil) == (cone ~= nil) then
		return a._riskAng
	end

	a._riskCone = cone

	a._riskT = now()

	local best, bs = nil, 0.3
	-- (never across a teammate: the barrel on a mate starts the line-of-fire sidestep - lofBlocked - and the men
	-- shuffled: 57 -> 86 bumps over the score set. Real teams don't muzzle each other either)
	local mates = {}

	for _, o in ipairs(push.all) do
		if o ~= a and not o.dead then
			local ox, oy = o:getCenter()

			if (ox - x) ^ 2 + (oy - y) ^ 2 < RISK_RANGE ^ 2 then
				mates[#mates + 1] = { ox - x, oy - y }
			end
		end
	end

	for k = 0, 35 do
		local ang = k * math.pi / 18
		local sc = 0
		local cx, cy = math.cos(ang), math.sin(ang)
		local muzzled = false

		for _, m in ipairs(mates) do
			local along = m[1] * cx + m[2] * cy

			if along > 0 and math.abs(m[1] * cy - m[2] * cx) < 16 then
				muzzled = true
			end
		end

		if muzzled or (cone and cx * cone[1] + cy * cone[2] < 0.5) then -- (walking: within 60 degrees of where I walk)
			goto nextRay
		end

		march(ang, function(i, d, e)
			local w = 0
			local de = e or B.doorOf[i]

			if de and push.riskDoors[de] then
				for r in pairs(push.riskDoors[de]) do
					if uncleared(r) then
						w = 2
					end
				end
			elseif uncleared(push.mine[i]) and not push.swept[i] then
				w = 1
			end

			sc = sc + w * 40 / (d + 40)
		end)

		for _, o in ipairs(push.all) do
			if o ~= a and not o.dead and o._riskAng then
				local ox, oy = o:getCenter()

				if (ox - x) ^ 2 + (oy - y) ^ 2 < 64 ^ 2 and math.abs((math.deg(ang) - o._riskAng + 180) % 360 - 180) < 20 then
					sc = sc * 0.4
				end
			end
		end

		if a._riskAng and math.abs((math.deg(ang) - a._riskAng + 180) % 360 - 180) < 12 then
			sc = sc * 1.15 -- (keep on target: no flicker between equal rays)
		end

		if sc > bs then
			best, bs = math.deg(ang), sc
		end

		::nextRay::
	end

	a._riskAng = best

	return best
end

local function sectorAim(push, g, x, y, hx, hy, side)
	local best, bd

	for _, o in ipairs(push.openings or {}) do
		local dx, dy = o.x - x, o.y - y
		local d2 = dx * dx + dy * dy

		if d2 < SECTOR_LOOK ^ 2 and d2 > 12 ^ 2 then
			local along = dx * hx + dy * hy
			local lat = dx * -hy + dy * hx

			if along > -0.3 * math.sqrt(d2) and (side == 0 or lat * side > 0) and (not bd or d2 < bd) then
				best, bd = o, d2
			end
		end
	end

	if best then
		return math.directiontodeg(best.y - y, best.x - x)
	end

	if side == 0 then
		return nil
	end

	-- nothing to cover: 50 degrees off the direction of travel, to his side
	local a = math.atan2(hy, hx) + side * math.rad(50)

	return math.deg(a)
end

-- A goon in a push: combat bookkeeping and vision run, its movement and facing are the drill's. Seeing the player
-- ends the push for the whole team (normal combat, with the buddy rules).
-- Rally at the junction (Tim 2026-11-26): teammates whose routes join meet where they join, the first one there
-- waits (at most rallyWait s, only for a man due within rallyEta s), then they walk on together (the blob merges
-- them; groups meet groups at the next junction). Travel only: stacking, holds, idle; never an entry.
local RALLY_TASKS = { stack = true, hall = true, idle = true, keep = true, move = true }

local function routeOf(g)
	-- my path from here: points and the walked distance to each
	local pts, x, y, d = {}, g.x, g.y, 0

	if not (g.path and g.pathIdx and g.adjustPathCoords) then
		return pts
	end

	for k = g.pathIdx, math.min(#g.path, g.pathIdx + 80) do
		local px, py = g:adjustPathCoords(g.path[k])

		if px then
			d = d + math.sqrt((px - x) ^ 2 + (py - y) ^ 2)
			pts[#pts + 1] = { px, py, d }
			x, y = px, py
		end
	end

	return pts
end

function T.rallyPlan(push)
	local BL = T.BLOB
	local t = now()

	if BL.rally == 0 or (push._rallyT and t - push._rallyT < 0.5) then
		return
	end

	push._rallyT = t

	local walkers, routes = {}, {}

	for _, g in ipairs(push.all) do
		local gl = g._hcGoal

		if not g.dead and gl and t >= gl.at and RALLY_TASKS[g._hcTask or ""] and g.path then
			walkers[#walkers + 1] = g
			routes[g] = routeOf(g)
		end
	end

	for _, g in ipairs(walkers) do
		local r = g._hcRally

		-- (keep a rally while it's live: the other man not here yet, before the deadline)
		if r and (t > r.untilT or not r.mate._hcGoal or r.mate.dead) then
			g._hcRally, r = nil, nil
		end

		if not r then
			local best

			for _, o in ipairs(walkers) do
				if o ~= g and not (o._hcRally and o._hcRally.mate == g) then
					local ra, rb = routes[g], routes[o]

					-- first point on my route where his runs alongside (24 px) for 6+ points on
					for i = 1, #ra do
						local near, jb = 0, nil

						for k = i, math.min(#ra, i + 5) do
							local hit = false

							for j = 1, #rb do
								if (ra[k][1] - rb[j][1]) ^ 2 + (ra[k][2] - rb[j][2]) ^ 2 < 24 ^ 2 then
									hit = true
									jb = jb or j
									break
								end
							end

							if hit then
								near = near + 1
							end
						end

						-- (or all the way to the end of my route: routes that only join for the last stretch)
						if near >= math.min(6, #ra - i + 1) then
							local da, db = ra[i][3], rb[jb][3]

							-- he's later there than me, but not by much: I wait for him
							if db > da + 24 and (db - da) / 160 < BL.rallyEta and (not best or da < best.da) then
								best = { x = ra[i][1], y = ra[i][2], mate = o, da = da }
							end

							break
						end
					end
				end
			end

			if best and best.da > 24 then
				g._hcRally = { x = best.x, y = best.y, mate = best.mate, untilT = t + BL.rallyWait + best.da / 160 }
			end
		end
	end
end

-- a teammate within r px (queueing behind him isn't being stuck)
local function mateNear(push, a, x, y, r)
	for _, o in ipairs(push.all) do
		if o ~= a and not o.dead then
			local ox, oy = o:getCenter()

			if (ox - x) ^ 2 + (oy - y) ^ 2 < r * r then
				return true
			end
		end
	end

	return false
end

-- every tile on the straight line between two points is floor
local function floorTo(push, x1, y1, x2, y2)
	local B = push.B

	if not B then
		return false
	end

	local n = math.max(1, math.ceil(math.sqrt((x2 - x1) ^ 2 + (y2 - y1) ^ 2) / 8))

	for k = 0, n do
		if not B.m.walk(B.g.index(x1 + (x2 - x1) * k / n, y1 + (y2 - y1) * k / n)) then
			return false
		end
	end

	return true
end

local function pushUpdate(self, dt)
	local a = self.actor
	local push = a._hcPush

	self:checkVisionEnemies()

	if a:getEnemyInSight() and not game._houseBlind then
		endPush(push, "player seen: fight")
		return false
	end

	self.combatDuration = math.max(self.combatDuration or 0, 5)
	self:handleAvatarAnimation()
	a:setPathBlocked(false)
	self:updateTasks(dt)

	local goal = a._hcGoal

	if goal and now() >= goal.at then
		local x, y = a:getCenter()

		-- through the doorway point first (run straight through, no corner cutting)
		-- (within 20 px; or within 28 px when a path to it came back empty: it is in his own tile)
		local dv = goal.via and (goal.via.x - x) ^ 2 + (goal.via.y - y) ^ 2

		if dv and (dv < 20 ^ 2 or (dv < 28 ^ 2 and goal.asked and not a:getPath() and now() - goal.asked > 0.5)) then
			goal.via, goal.asked = nil, nil
		end

		-- stuck within 48 px of the spot for 1.5 s (furniture, a body): that's as close as it gets
		if not goal.via then
			local m = goal.moved

			if not m or (m.x - x) ^ 2 + (m.y - y) ^ 2 > 4 ^ 2 then
				goal.moved = { x = x, y = y, t = now() }
			elseif now() - m.t > 1.5 and (goal.x - x) ^ 2 + (goal.y - y) ^ 2 < 48 ^ 2 then
				goal.near = true
			end

			-- jammed (bodies nudging each other keep resetting the timer above): 6 s after setting off and within
			-- 96 px, this is his spot now; the team doesn't wait
			if now() - goal.at > 6 and (goal.x - x) ^ 2 + (goal.y - y) ^ 2 < 96 ^ 2 then
				goal.near = true
			end
		end

		-- unreachable goal (two failed searches): pull it halfway back towards him; close enough: he is there
		if not goal.via and (goal.fails or 0) >= 2 then
			goal.fails = 0
			goal.x, goal.y = (goal.x + x) / 2, (goal.y + y) / 2

			if (goal.x - x) ^ 2 + (goal.y - y) ^ 2 < 28 ^ 2 then
				goal.near = true
			end

			goal.asked = nil
		end

		local tx, ty = goal.x, goal.y

		if goal.via then
			tx, ty = goal.via.x, goal.via.y
		end

		trailRecord(a, x, y)

		local far0 = (goal.x - x) ^ 2 + (goal.y - y) ^ 2 > ARRIVE ^ 2

		-- in a file: behind the man ahead, GAP back along his trail; too close: wait (never shove)
		local push = a._hcPush
		local lead = not T.FLUID and not goal.via and FILE_TASKS[a._hcTask or ""] and leaderOf(push, a, x, y, goal.x, goal.y)
		local hold = false

		a._hcLead = lead or nil

		if lead then
			local lx, ly = lead:getCenter()

			if (lx - x) ^ 2 + (ly - y) ^ 2 < (GAP + 8) ^ 2 then
				hold = true
			else
				tx, ty = trailPoint(lead, GAP)

				-- he hasn't moved yet (no trail): towards him, but stop GAP short
				if (tx - lx) ^ 2 + (ty - ly) ^ 2 < 4 then
					local d = math.sqrt((lx - x) ^ 2 + (ly - y) ^ 2)

					tx, ty = lx + (x - lx) / d * GAP, ly + (y - ly) / d * GAP
				end
			end
		end

		-- pace: careful (alert speed) inside and near the goal; run when far out
		local inside = push.B and push.B.roomOf[push.B.g.index(x, y)] ~= nil
		-- (room entries and window peeks keep the run: an entry is fast, and it is timed 0.6 s per man)
		local careful = FILE_TASKS[a._hcTask or ""] and (inside or (goal.x - x) ^ 2 + (goal.y - y) ^ 2 < PACE_NEAR ^ 2)
		local want = careful and INSIDE_SPEED or (a.RUN_SPEED or 80)

		if a.setMoveSpeed then
			a:setMoveSpeed(want) -- the game's own scaling (health, weapon slowdown) on top
		else
			a.moveSpeed = want
		end

		-- give way while walking (no contact on the way to a spot): a teammate within 40 px ahead who is moving and
		-- has priority -> wait (at most 1.5 s at a time) until he is past; one standing there -> route around him
		if not T.FLUID and not hold and not a._hcYield then
			local mvx, mvy = a.body:getLinearVelocity()
			local msp = math.sqrt(mvx * mvx + mvy * mvy)
			local hx, hy

			if msp > 15 then
				hx, hy = mvx / msp, mvy / msp
			else
				local d = math.max(1, math.sqrt((tx - x) ^ 2 + (ty - y) ^ 2))

				hx, hy = (tx - x) / d, (ty - y) / d
			end

			local waitFor, routeAround

			for _, o in ipairs(push.all) do
				if o ~= a and not o.dead and o.body then
					local ox, oy = o:getCenter()
					local dx, dy = ox - x, oy - y
					local d2 = dx * dx + dy * dy

					if d2 < 40 ^ 2 and d2 > 1 and (dx * hx + dy * hy) / math.sqrt(d2) > 0.3 then
						local ovx, ovy = o.body:getLinearVelocity()

						if ovx * ovx + ovy * ovy > 20 ^ 2 then
							local po, pa = T.priority(o), T.priority(a)

							if po > pa or (po == pa and tostring(o:getID()) < tostring(a:getID())) then
								waitFor = o
							end
						elseif o._hcGoal and not arrived(o) and now() >= o._hcGoal.at then
							waitFor = o -- he is queueing (not at his spot yet): wait behind him, don't walk into his back
						elseif not (push.B and push.B.doorOf[push.B.g.index(ox, oy)]) then
							routeAround = o
						end
					end
				end
			end

			if waitFor then
				a._hcWaitT = a._hcWaitT or now()

				if now() - a._hcWaitT < 1.5 then
					hold = true
				end
			else
				a._hcWaitT = nil
			end

			-- a teammate standing in the way makes way for a second (Tim: not a long walk round him): he steps 32 px to
			-- the side away from my line, then goes back; if he only just did, I wait instead
			if routeAround then
				local o = routeAround
				local ox, oy = o:getCenter()

				local outranks = T.priority(o) > T.priority(a)

				-- (an entrant makes way only for a man with more right of way: #2 for #1)
				if not o._hcYield and now() - (o._hcMadeWay or -9) > 2.0 and (o._hcTask ~= "dom" or not outranks) then
					-- the nearest free spot (32-72 px from him) at least 30 px off my line for the next 120 px: to the
					-- side if there is room, else further along or back (a narrow lane has no side)
					local function offLine(px, py)
						local t = math.max(0, math.min(120, (px - x) * hx + (py - y) * hy))

						return (x + hx * t - px) ^ 2 + (y + hy * t - py) ^ 2 >= 30 ^ 2
					end

					local bx, by

					for _, r in ipairs({ 32, 44, 56, 72 }) do
						for k = 0, 11 do
							local an = k * math.pi / 6
							local sx, sy = ox + math.cos(an) * r, oy + math.sin(an) * r
							local si = push.B.g.index(sx, sy)

							if not bx and offLine(sx, sy) and push.B.m.walk(si) and not push.B.doorOf[si] and not unclearedTile(push, si) then
								bx, by = sx, sy
							end
						end

						if bx then
							break
						end
					end

					if bx then
						o._hcYield = { x = bx, y = by, untilT = now() + 1.5 }
						o._hcMadeWay = now()

						if o._hcGoal then
							o._hcGoal.asked = nil
						end
					end
				end

				a._hcWaitT = a._hcWaitT or now()

				if (o._hcYield or outranks) and now() - a._hcWaitT < 1.5 then
					hold = true -- let him clear (or wait for the man who goes first) before walking on
				end
			end
		end

		-- yield: stuck 0.75 s with a teammate right in the way; the one with less right of way steps 30 px aside
		local yd = a._hcYield

		if yd and now() > yd.untilT then
			a._hcYield, yd = nil, nil
			goal.asked = nil
		end

		if not T.FLUID and not hold and not yd then
			local pg = a._hcProg

			if not pg or (pg.x - x) ^ 2 + (pg.y - y) ^ 2 > 4 ^ 2 then
				a._hcProg = { x = x, y = y, t = now() }
			elseif now() - pg.t > 0.75 and (tx - x) ^ 2 + (ty - y) ^ 2 > ARRIVE ^ 2 then
				local dx, dy = tx - x, ty - y
				local dl = math.max(1, math.sqrt(dx * dx + dy * dy))

				dx, dy = dx / dl, dy / dl

				-- who steps aside: a man standing in the passage (not mid-entry) makes way for traffic; between two on
				-- the move, the one with less right of way
				local function stepAside(who, px, py, ux, uy, t)
					local sgn = ((px - x) * -uy + (py - y) * ux) >= 0 and 1 or -1 -- away from the mover's line

					for _, sd in ipairs({ sgn, -sgn }) do
						local sx, sy = px - uy * 30 * sd, py + ux * 30 * sd
						local si = push.B.g.index(sx, sy)

						if not who._hcYield and push.B.m.walk(si) and not push.B.doorOf[si] and not unclearedTile(push, si) then
							who._hcYield = { x = sx, y = sy, untilT = now() + t }

							if who._hcGoal then
								who._hcGoal.asked = nil
							end
						end
					end
				end

				for _, o in ipairs(push.all) do
					local ox, oy = o:getCenter()

					if o ~= a and not o.dead and not o._hcYield and (ox - x) ^ 2 + (oy - y) ^ 2 < 30 ^ 2 and (ox - x) * dx + (oy - y) * dy > 0 then
						local ovx, ovy = 0, 0

						if o.body then
							ovx, ovy = o.body:getLinearVelocity()
						end

						local standing = ovx * ovx + ovy * ovy < 15 ^ 2 and o._hcTask ~= "dom"

						if standing or T.rightOfWay(o) < T.rightOfWay(a) then
							stepAside(o, ox, oy, dx, dy, 1.2) -- he moves out of my way
						else
							stepAside(a, x, y, dx, dy, 0.8) -- I make way
						end

						a._hcProg = nil
						break
					end
				end
			end
		end

		if a._hcYield then
			tx, ty, hold = a._hcYield.x, a._hcYield.y, false
		end

		-- (fluid: right onto the spot; 20 px short leaves neighbours at spots 36 px apart touching)
		local far = (tx - x) ^ 2 + (ty - y) ^ 2 > (T.FLUID and not goal.near and 8 or ARRIVE) ^ 2 or goal.via

		if hold then
			if a:getPath() then
				a:setPath(nil)
			end
		elseif far then
			local moved = goal.asked and goal.ax and (goal.ax - tx) ^ 2 + (goal.ay - ty) ^ 2 > 16 ^ 2 and now() - goal.asked > 0.25

			-- (standing with no path: 0.3 s. Game b12 goon_88 lost his first path to his patrol's leftover move and stood
			-- a full second for the 1 s re-ask; walking on without one - floor steps, give-way - keeps the 1 s)
			local still = T.REASK_FAST and a.body and (function()
				local vx, vy = a.body:getLinearVelocity()

				return vx * vx + vy * vy < 10 ^ 2
			end)()

			if not goal.asked or moved or (not a:getPath() and now() - goal.asked > ((lead or still) and 0.3 or 1.0)) then
				goal.asked, goal.ax, goal.ay = now(), tx, ty
				askPath(self, tx, ty)
			end
		end

		if T.FLUID then
			T.rallyPlan(push)

			-- at my rally point, the man I wait for not here yet: stand (the blob takes us on together)
			local rl = a._hcRally
			a._rallyHold = nil

			if rl then
				local mx, my = rl.mate:getCenter()

				-- (he can't come: not 8 px on in 0.8 s - in game 57 waited in room 4's doorway for 92, who was stuck
				-- behind him in that doorway, 2 s)
				local mp = rl.mateProg

				if not mp or (mp.x - mx) ^ 2 + (mp.y - my) ^ 2 > 8 ^ 2 then
					rl.mateProg = { x = mx, y = my, t = now() }
					mp = rl.mateProg
				end

				local stuck = T.RALLY_GIVEUP and now() - mp.t > 0.8

				if (mx - rl.x) ^ 2 + (my - rl.y) ^ 2 < 48 ^ 2 or (mx - x) ^ 2 + (my - y) ^ 2 < 56 ^ 2 or now() > rl.untilT or stuck then
					a._hcRally = nil -- he's here (or too late, or stuck): on together
				elseif (rl.x - x) ^ 2 + (rl.y - y) ^ 2 < (rl.holding and 48 or 20) ^ 2 then
					a._rallyHold, rl.holding = true, true -- (48 px once holding: the push-apart drifts him off the point)
				end
			end

			-- the last few px: inside my own tile the pathfinder has no path for it, walk straight (slowly)
			-- (at my spot I may still hold my old path: arrival doesn't clear it)
			-- (and "as close as it gets": he may be pushing at a wall with his old path, standing in the way)
			-- (a path walked to its end short of the spot counts as none: game b9 goon_89 stood 2 s at his last path point
			-- 29 px from his stack spot, the pathfinder's end cell not the spot's; room 5's breach waited on him)
			local ended = T.PATHEND_FLOOR and a:getPath() and a.pathIdx and a.path and a.pathIdx >= #a.path
				and goal.prog and (goal.prog.x - x) ^ 2 + (goal.prog.y - y) ^ 2 < 4 ^ 2 and now() - goal.prog.t > 0.5

			if not hold and not goal.via and (not a:getPath() or ended or not far or goal.near) then
				local ux, uy, d = unit(goal.x - x, goal.y - y)

				-- (not into a teammate standing on that side)
				local clear = true

				for _, o in ipairs(push.all) do
					local ox, oy = o:getCenter()

					-- (or one walking past close by: let him by first)
					local ovx, ovy = 0, 0

					if o.body then
						ovx, ovy = o.body:getLinearVelocity()
					end

					local d2 = (ox - x) ^ 2 + (oy - y) ^ 2

					if o ~= a and ((d2 < 30 ^ 2 and (ox - x) * ux + (oy - y) * uy > 0) or (d2 < 48 ^ 2 and ovx * ovx + ovy * ovy > 20 ^ 2)) then
						clear = false
					end
				end

				-- a teammate walking past close (where he'll be in 0.2 s): give him room, a short step off his line
				local gx, gy

				for _, o in ipairs(push.all) do
					if o ~= a and not o.dead and o.body and o.path then
						local ox, oy = o:getCenter()
						local ovx, ovy = o.body:getLinearVelocity()
						local sp = math.sqrt(ovx * ovx + ovy * ovy)

						if sp > 20 then
							local fx, fy = ox + ovx * T.BLOB.ahead, oy + ovy * T.BLOB.ahead
							local dn = math.min((ox - x) ^ 2 + (oy - y) ^ 2, (fx - x) ^ 2 + (fy - y) ^ 2)

							if dn < T.BLOB.room ^ 2 then
								local hx, hy = ovx / sp, ovy / sp
								local side = ((x - ox) * -hy + (y - oy) * hx) >= 0 and 1 or -1 -- the side of his line I'm on
								local B = push.B

								-- off his line; against a wall: on ahead of him; neither: stand still (not on to my spot)
								gx, gy = 0, 0

								for _, c in ipairs({ { -hy * side, hx * side } }) do
									if gx == 0 and gy == 0 and (not B or B.m.walk(B.g.index(x + c[1] * 16, y + c[2] * 16))) then
										gx, gy = c[1], c[2]
									end
								end
							end
						end
					end
				end

				if gx then
					if (gx ~= 0 or gy ~= 0) and a.moveInDirection then
						a:moveInDirection(gx * 0.5, gy * 0.5, math.atan2(gy, gx))
					end
				elseif clear and (not a:getPath() or ended) and d > 5 and a.moveInDirection and (d < 24 or (d < 48 and ((goal.fails or 0) >= 1 or ended) and floorTo(push, x, y, goal.x, goal.y))) then
					-- (up to 48 px over open floor: the game's pathfinder needs a 2-tile gap, a spot beside furniture got
					-- an empty path every time and the man stood 30 px short; the sim never showed it)
					a:moveInDirection(ux * 0.5, uy * 0.5, math.atan2(uy, ux))
				end
			end

			-- progress watchdog: walking a path but not 16 px from where I was 2 s ago: a fresh path from here. In game
			-- goon_44 swayed 8 s at a path point he couldn't reach (behind a half-open door leaf, physical in game).
			-- (Not "no closer to my spot": a route round a building leads away first; that version threw goon_92's
			-- good route away twice)
			if far and not hold and a:getPath() then
				local pg = goal.prog

				if not pg or (pg.x - x) ^ 2 + (pg.y - y) ^ 2 > 16 ^ 2 then
					goal.prog = { x = x, y = y, t = now() }
				-- the game moves a goon's path point 8 px off a wall on every touch (goon.onCollide) and only resets it at
				-- the next path cell: rubbing a door-frame corner walked it 32 px away and he swayed there 2 s (game b6
				-- goon_44, b7 goon_57). Stuck 0.6 s with the point 12+ px off its cell: put it back.
				elseif T.NUDGE_WD and now() - pg.t > 0.6 and a.realPathX and a.pathX
					and (a.realPathX - a.pathX) ^ 2 + (a.realPathY - a.pathY) ^ 2 > 12 ^ 2 then
					a.realPathX, a.realPathY = a.pathX, a.pathY
					goal.prog = { x = x, y = y, t = now() }
					say(push, string.format("  %s path point drifted off a wall: reset", a:getID()))
				-- (pressed - pushing on, under 30 px/s - for 0.8 s: no need to wait the 2 s; game 57/92 pushed 2 s on room 4's
				-- open leaf before this fired)
				-- (on the cordon walk, alone - nobody within 34 px - and not waiting on a door: 1 s; everywhere: 27 bumps in the dump start. Game b8 goon_44's path ran along door_u_97's
				-- open leaf to a point behind it; he stood 2.5 s on the wrong side. Teammates close: the 2 s, they shuffle)
				elseif now() - pg.t > ((T.PRESS_WD and a._pressT and now() - a._pressT > 0.8 and (a._blobFwd or 0) > 0.7 and not mateNear(push, a, x, y, 34)) and 0.8
					or (T.ALONE_WD and push.phase == "cordon" and a:getCanUsePath() and not mateNear(push, a, x, y, 34)) and 1.0 or 2) then
					-- a teammate right in my way (within 40 px, ahead towards my next path point): he steps aside for
					-- 1.2 s, off my line (sim room 6: #2 stood in the doorway, #1 on #2's door-frame spot, each
					-- blocking the other at 30.5 px, just outside the mutual-press rule)
					local blocker
					local rx, ry = a.realPathX or goal.x, a.realPathY or goal.y
					local hx, hy = unit(rx - x, ry - y)

					for _, o in ipairs(push.all) do
						if o ~= a and not o.dead and not o._hcYield then
							local ox, oy = o:getCenter()
							local ux, uy, d = unit(ox - x, oy - y)

							if d < 40 and ux * hx + uy * hy > 0.3 then
								blocker = o
							end
						end
					end

					local moved = false

					if blocker and push.B then
						local ox, oy = blocker:getCenter()

						for _, r in ipairs({ 32, 44, 56 }) do
							for k = 0, 11 do
								local an = k * math.pi / 6
								local sx, sy = ox + math.cos(an) * r, oy + math.sin(an) * r
								local tt = math.max(0, math.min(80, (sx - x) * hx + (sy - y) * hy))
								local si = push.B.g.index(sx, sy)

								if not moved and (x + hx * tt - sx) ^ 2 + (y + hy * tt - sy) ^ 2 >= 30 ^ 2 and push.B.m.walk(si)
									and not push.B.doorOf[si] then
									blocker._hcYield = { x = sx, y = sy, untilT = now() + 1.2 }
									moved = true
								end
							end
						end
					end

					T.stats.repath = (T.stats.repath or 0) + 1
					a:setPath(nil)
					goal.asked, goal.prog = nil, nil
				end
			end

			if far and not hold then
				T.blobSteer(a, push.all)
			else
				a.velOffsetX, a.velOffsetY, a._blobN, a._blobH, a._blobD = nil, nil, nil, nil, nil

				-- at my spot with a teammate standing against me (his spot was short of reach, or he was pushed): the
				-- one with less right of way moves his spot over (a spot 36 px from his is no use if he stands 24 off)
				if not hold and not goal.via then
					for _, o in ipairs(push.all) do
						local ovx, ovy = 0, 0

						if o.body then
							ovx, ovy = o.body:getLinearVelocity()
						end

						if o ~= a and not o.dead and ovx * ovx + ovy * ovy < 10 ^ 2 then
							local ox, oy = o:getCenter()
							local ux, uy, d = unit(x - ox, y - oy)
							local r, mr = T.priority(o), T.priority(a)

							if d < 28 and d > 0.5 and (r > mr or (r == mr and tostring(o:getID()) < tostring(a:getID()))) then
								-- (through freeSpot: not onto another man's spot)
								local nx, ny = freeSpot(a, ox + ux * 34, oy + uy * 34)
								local B = push.B

								local onSpot = false

								for _, q in ipairs(push.all) do
									local qg = q ~= a and q._hcGoal

									if qg and (qg.x - nx) ^ 2 + (qg.y - ny) ^ 2 < 30 ^ 2 then
										onSpot = true
									end
								end

								if not onSpot and (not B or B.m.walk(B.g.index(nx, ny))) and (nx - ox) ^ 2 + (ny - oy) ^ 2 >= 30 ^ 2 then
									goal.x, goal.y, goal.asked, goal.near = nx, ny, nil, nil
								end

								break
							end
						end
					end
				end
			end
		end

		-- where the gun points while moving (serpentine): point man down his path (the game's own look-ahead),
		-- middle men the openings on their side, last man the rear; standing at the goal: the goal's facing
		local cone

		if far then
			local vx, vy = a.body:getLinearVelocity()
			local sp = math.sqrt(vx * vx + vy * vy)

			cone = sp > 20 and { vx / sp, vy / sp } or nil
		end

		local risk = T.RISK_AIM and push.phase == "breach" and (not far or (T.RISK_MOVING and cone)) and riskAim(push, a, x, y, cone)
		local lc = push.loudCue

		if push.ownAim then
			-- (the push aims its men itself: patrol.lua)
		elseif a._cue then
			a:setTargetViewAngleOverride(math.directiontodeg(a._cue.y - y, a._cue.x - x)) -- (huh?)
		elseif lc and push.pauseUntil and now() < push.pauseUntil and not far then
			a:setTargetViewAngleOverride(math.directiontodeg(lc.y - y, lc.x - x))
		elseif risk then
			a:setTargetViewAngleOverride(risk)
		elseif not far and not lead and goal.face then
			a:setTargetViewAngleOverride(goal.face)
		elseif lead then
			local vx, vy = a.body:getLinearVelocity()
			local sp = math.sqrt(vx * vx + vy * vy)
			local hx, hy = sp > 5 and vx / sp or 0, sp > 5 and vy / sp or 0

			if sp <= 5 then
				local lx, ly = lead:getCenter()
				local d = math.max(1, math.sqrt((lx - x) ^ 2 + (ly - y) ^ 2))

				hx, hy = (lx - x) / d, (ly - y) / d
			end

			local depth, n = 1, lead
			while n and n._hcLead and depth < 6 do
				depth, n = depth + 1, n._hcLead
			end

			local behind = false
			for _, o in ipairs(push.all) do
				if o._hcLead == a then
					behind = true
				end
			end

			local ang

			if not behind and depth >= 2 then
				ang = math.directiontodeg(-hy, -hx) -- the last man: rear security
			else
				ang = sectorAim(push, a, x, y, hx, hy, depth % 2 == 1 and -1 or 1)
			end

			if ang then
				a:setTargetViewAngleOverride(ang)
			end
		end
	end

	return true
end

local basePushUpdate = rawget(combat, "_houseBaseUpdate") or rawget(combat, "update")

rawset(combat, "_houseBaseUpdate", basePushUpdate)
-- hearing (the game's own: reaction time, walls): a push goon's heard noise is a cue, not a walk to it
local baseHear = rawget(combat, "_hcBaseHear") or rawget(combat, "onHearSound")

rawset(combat, "_hcBaseHear", baseHear)
rawset(combat, "onHearSound", function(self, x, y, radius, typ, emitter, ...)
	local a = self.actor
	local push = a and a._hcPush

	if push and houseOn() and T.CUES then
		local o = emitter and emitter.id and game.getObjectByID(emitter.id)
		local mate = false

		for _, g in ipairs(push.all) do
			if g == o then
				mate = true
			end
		end

		if not mate and (LOUD_SOUND[typ] or QUIET_SOUND[typ]) then
			pcall(cue, push, x, y, LOUD_SOUND[typ] or false, SOUND_NAME[typ] or "a noise", a)
		end

		if a.setHearPos then
			a:setHearPos(x, y)
		end

		return
	end

	if baseHear then
		return baseHear(self, x, y, radius, typ, emitter, ...)
	end
end)

rawset(combat, "update", function(self, dt, ...)
	if self.actor._hcPush and houseOn() then
		local ok, handled = pcall(pushUpdate, self, dt)

		if not ok then
			warnOnce("house push", handled)
			endPush(self.actor._hcPush, "error: " .. tostring(handled))
		elseif handled then
			return
		end
	end

	return basePushUpdate(self, dt, ...)
end)

-- Using an open door shuts it. Goons "use" a door both when their next path point is through it (within 24 px) and
-- when they bump its leaf, both through initDoorInteractTask: that's how #2 / #3 closed the door on the team. Push
-- goons never use an open door (they walk through it; closed ones they still open).
local baseDoorTask = rawget(combat, "_houseBaseDoorTask") or combat.initDoorInteractTask

rawset(combat, "_houseBaseDoorTask", baseDoorTask)
rawset(combat, "initDoorInteractTask", function(self, door, ...)
	if self.actor._hcPush and door and door.isOpened and door:isOpened() and houseOn() then
		T.stats.doorKept = (T.stats.doorKept or 0) + 1

		return false
	end

	return baseDoorTask(self, door, ...)
end)

-- Fluid: brushing a closed door I'm not going through (a teammate's push, a side door along the hallway) doesn't open
-- it; only a door on my own route ahead does (Tim 2026-11-26: no bumps open doors). The bump handlers and usePath
-- both ask the goon first (goon.shouldInitDoorTask); the state classes' own initDoorInteractTask is reached past the
-- combat hook above (the sim showed the bump going straight to base_goon_state's).
local baseShouldDoor = rawget(goon, "_houseBaseShouldDoor") or goon.shouldInitDoorTask

rawset(goon, "_houseBaseShouldDoor", baseShouldDoor)
rawset(goon, "shouldInitDoorTask", function(self, door, ...)
	if T.FLUID and self._hcPush and door and houseOn() and not T.doorOnRoute(self, door) then
		T.stats.doorBrushed = (T.stats.doorBrushed or 0) + 1

		return false
	end

	return baseShouldDoor(self, door, ...)
end)

-- The door scan (goon.scanForDoorInPath) also reports an OPEN door within 24 px, and goon.usePath then clears the
-- path whether or not a door task starts: a push goon next to an open door (the task above refuses it) lost its path
-- every frame and re-asked every second, frozen in the doorway (found in the sim, 2026-11-25). Push goons don't
-- see open doors there: they walk through.
local baseDoorScan = rawget(goon, "_houseBaseDoorScan") or goon.scanForDoorInPath

rawset(goon, "_houseBaseDoorScan", baseDoorScan)
rawset(goon, "scanForDoorInPath", function(self, ...)
	local d = baseDoorScan(self, ...)

	if d and self._hcPush and d.isOpened and d:isOpened() and houseOn() then
		return nil
	end

	return d
end)

-- Fluid: while the game walks a push goon along his path (goon.usePath -> moveInDirection), he walks the direction
-- and pace T.blobSteer chose this frame instead of straight at the next path tile.
local baseUsePath = rawget(goon, "_houseBaseUsePath") or goon.usePath
local baseMoveIn = rawget(goon, "_houseBaseMoveIn") or goon.moveInDirection

rawset(goon, "_houseBaseUsePath", baseUsePath)
rawset(goon, "_houseBaseMoveIn", baseMoveIn)
rawset(goon, "usePath", function(self, ...)
	self._inUsePath = true

	local ok, r = pcall(baseUsePath, self, ...)

	self._inUsePath = nil

	if not ok then
		error(r, 0)
	end

	return r
end)
rawset(goon, "moveInDirection", function(self, x, y, ang, ...)
	local d = self._inUsePath and self._blobD

	if d and T.FLUID and self._hcPush then
		x, y = d[1], d[2]
		ang = (x ~= 0 or y ~= 0) and math.atan2(y, x) or ang
	end

	return baseMoveIn(self, x, y, ang, ...)
end)

-- Brushing a teammate makes the game side-step one of them for 0.3 s and throw away his path (base_goon_state
-- handleActorCollision -> avoidContact -> clearPath): in a stack or a file that happens constantly and the team
-- scatters. Push teammates don't side-step for each other: the bodies slide past (Box2D), routes are kept.
local baseBump = rawget(combat, "_houseBaseBump") or combat.shouldMoveOnBump

rawset(combat, "_houseBaseBump", baseBump)
rawset(combat, "shouldMoveOnBump", function(self, other, ...)
	local a = self.actor

	if a._hcPush and other and other._hcPush == a._hcPush and houseOn() then
		return false
	end

	return baseBump(self, other, ...)
end)

-- Two goons pressed together for 0.5 s stop colliding until 30 px apart (goon.processResolveCollision): they walk
-- through each other (in game too: 4.4 goon-seconds of overlap in one apartment clear). Push teammates keep their
-- bodies; a jam is solved by the yield in pushUpdate instead.
local baseResolve = rawget(goon, "_houseBaseResolve") or goon.addResolveCollision

rawset(goon, "_houseBaseResolve", baseResolve)
rawset(goon, "addResolveCollision", function(self, other, ...)
	if self._hcPush and other and other._hcPush == self._hcPush and houseOn() then
		return
	end

	return baseResolve(self, other, ...)
end)

-- Arriving somewhere mustn't hand a push goon to the game's look-around / cover logic.
local baseArrive = rawget(combat, "_houseBaseArrive") or rawget(combat, "onFinishedWalking")

rawset(combat, "_houseBaseArrive", baseArrive)
rawset(combat, "onFinishedWalking", function(self, ...)
	if self.actor._hcPush and houseOn() then
		return
	end

	return baseArrive(self, ...)
end)

-- The trigger (Tim): a goon saw the player inside a building and nobody sees him now -> after TRIGGER_WAIT s a
-- push on that building (up to 8 goons in alert / combat). Only heard there (no sighting): a pair checks (targeted).
-- Someone seeing the player cancels it (they fight); a building gets a new push RECHECK s after the last one.
local TRIGGER_WAIT, RECHECK, HUNCH_MAX = 2.0, 5.0, 6.0
local pending, cooldown, lastScan = {}, {}, -1

local function scanTrigger()
	if now() - lastScan < 0.5 and now() >= lastScan then
		return
	end

	lastScan = now()

	local w = game.worldObject
	local B = buildings(w)

	if not B then
		return
	end

	local anySight, best = false, {}

	for _, g in ipairs(w:getNPCs()) do
		local st = g.state

		if usable(g) and st and (st.COMBAT or st.ALERT) then
			if g:getEnemyInSight() and not game._houseBlind then
				anySight = true
			end

			local hx, hy = g:getBestHunch()
			local ht = g:getBestHunchTime()

			if hx and ht and ht <= HUNCH_MAX then
				local b = H.buildingAt(B, hx, hy)

				if b then
					local sure = (g:getSightTime() or 99) <= HUNCH_MAX
					local e = best[b.id]

					if not e or (sure and not e.sure) then
						best[b.id] = { x = hx, y = hy, sure = sure }
					end
				end
			end
		end
	end

	if anySight then
		pending = {}

		return
	end

	for id, e in pairs(best) do
		if not pushes[id] and now() >= (cooldown[id] or 0) then
			local p = pending[id]

			if not p then
				pending[id] = { t = now() }
			elseif now() - p.t >= TRIGGER_WAIT then
				pending[id], cooldown[id] = nil, now() + RECHECK

				local push = T.startClear(e.x, e.y, e.sure and 8 or 2, true)

				if push then
					say(push, e.sure and "trigger: seen inside, nobody sees him now" or "trigger: heard inside, a pair checks")
				end
			end
		end
	end

	for id in pairs(pending) do
		if not best[id] then
			pending[id] = nil
		end
	end
end

T.scanTrigger = scanTrigger

local baseFinish2 = goon.finishUpdate

function goon.finishUpdate(self, ...)
	local r = baseFinish2(self, ...)

	if houseOn() and not game._houseManual then
		local ok, err = pcall(scanTrigger)

		if not ok then
			warnOnce("house trigger", err)
		end
	end

	if next(pushes) and houseOn() then
		local ok, err = pcall(stepPushes)

		if not ok then
			warnOnce("house step", err)
		end
	end

	return r
end

if not game.DIFFICULTY_MUTATORS_BY_ID[HOUSE_ID] then
	game.registerDifficultyMutators({
		id = HOUSE_ID,
		display = "House clearing",
		description = "A player seen inside a building gets the building cleared: one goon covers the door, the rest stack up and clear it room by room.",
	})
	game.DIFFICULTY_MUTATORS_BY_ID[HOUSE_ID]:buildExclusionsList()
end

if not game.DIFFICULTY_MUTATORS_BY_ID[BUDDY_ID] then
	game.registerDifficultyMutators({
		id = BUDDY_ID,
		display = "Buddy teams",
		description = "Goons fight in pairs and threes: one reloads while the other covers, and they never shoot through each other.",
	})
	game.DIFFICULTY_MUTATORS_BY_ID[BUDDY_ID]:buildExclusionsList()
end

game._buddyTactics = T

return T
