-- Gunfight: one random kit for everyone, a new one every 2 rounds; a flag that ends the round.
-- Loaded by main.lua; the shared locals come from pvp.S.

local pvp = PVP
local S = pvp.S
-- The flag's spot is shown (grey) from the start of a round; FLAG_AT seconds in it goes live and
-- one living player alone within FLAG_R of it for FLAG_HOLD seconds wins the round.
local FLAG_AT = 60
local FLAG_R = 48
local FLAG_HOLD = 8
local G = S.G
local T = S.T
local coop = S.coop
local gunArt = S.gunArt
local layoutOf = S.layoutOf
local nameOf = S.nameOf
local now = S.now
local quadArt = S.quadArt
local roomAt = S.roomAt
local up = S.up

local mode = { id = "gunfight", label = "Gunfight", lines = {
	"Same random kit for everyone, new every 2 rounds.",
	"Last one standing or hold the flag. First to %d wins.",
} }

function mode.rollKit()
	return pvp.rollAmmo(pvp.rollKit(math.random, pvp.kitPool()))
end

-- A new kit on rounds 1, 3, 5, ... A match win starts the count over at round 1 (wipeIfWon).
function mode.nextKit()
	pvp.gfRound = pvp.champion and 1 or (pvp.gfRound or 1) + 1

	if pvp.gfRound % 2 == 1 then
		pvp.kit = mode.rollKit()
		pvp.flagKeep = nil
	end
end

pvp.modes[#pvp.modes + 1] = mode
pvp.modes[mode.id] = mode

-- Gunfight: one kit for everyone, rolled by the host. `pool` lists ids by kind ({ primary, secondary, armor,
-- gadget }) plus mods[gunId] = { slot1 = { modId, ... }, ... } (pvp.kitPool). `rnd()` in [0, 1).
-- Returns { armor = id or nil, items = { { id = gunId, mods = { modId, ... } }, ... } }.
-- Host: a random bullet type per gun (FMJ / hollow point / AP ...), from the gun's own list. Kept in the kit so
-- every screen gives the same; a mod that changes the caliber makes giveKit fall back to the default.
function pvp.rollAmmo(kit)
	for _, it in ipairs(kit and kit.items or {}) do
		local wc = weapons.registeredByID[it.id]
		local list = wc and wc.ammoTypeList

		if type(list) == "table" and #list > 1 then
			it.ammo = list[math.random(#list)]
		end
	end

	return kit
end

function pvp.rollKit(rnd, pool)
	local function one(list)
		if list and #list > 0 then
			return list[math.min(#list, math.floor(rnd() * #list) + 1)]
		end
	end

	local function gun(id)
		local mods = {}

		-- One attachment per slot, or none (the extra index past the end).
		for _, slot in ipairs(pool.mods[id] or {}) do
			mods[#mods + 1] = slot[math.min(#slot + 1, math.floor(rnd() * (#slot + 1)) + 1)]
		end

		return { id = id, mods = mods }
	end

	local kit = { items = {} }

	-- 1 in 4 kits are pistol-only (was 1 in 10: it almost never happened; Tim, 2026-10-29).
	if rnd() < 0.75 then
		local id = one(pool.primary)

		if id then
			kit.items[#kit.items + 1] = gun(id)
		end
	end

	local side = one(pool.secondary)

	if side then
		kit.items[#kit.items + 1] = gun(side)
	end

	if rnd() >= 0.5 then
		kit.armor = one(pool.armor)
	end

	local left = {}

	for i, id in ipairs(pool.gadget or {}) do
		left[i] = id
	end

	for _ = 1, math.min(#left, math.floor(rnd() * 4)) do
		kit.items[#kit.items + 1] = gun(table.remove(left, math.min(#left, math.floor(rnd() * #left) + 1)))
	end

	return kit
end

do
	local pool = { primary = { "p1", "p2" }, secondary = { "s1", "s2" }, armor = { "a1", "a2" },
		gadget = { "g1", "g2", "g3", "g4" }, mods = { p1 = { { "m1", "m2" }, { "m3" } }, s2 = { { "m4" } } } }
	local lo = pvp.rollKit(function()
		return 0
	end, pool)

	assert(#lo.items == 2 and lo.items[1].id == "p1" and lo.items[2].id == "s1" and not lo.armor)
	assert(lo.items[1].mods[1] == "m1" and lo.items[1].mods[2] == "m3" and #lo.items[2].mods == 0)

	-- No primary, last pistol with its slot left empty, last vest, three different gadgets.
	local hi = pvp.rollKit(function()
		return 0.99
	end, pool)

	assert(#hi.items == 4 and hi.items[1].id == "s2" and #hi.items[1].mods == 0 and hi.armor == "a2")
	assert(hi.items[2].id == "g4" and hi.items[3].id == "g3" and hi.items[4].id == "g2")

	local seed = 7

	for _ = 1, 200 do
		local k = pvp.rollKit(function()
			seed = (seed * 16807) % 2147483647

			return seed / 2147483647
		end, pool)
		local sides, gadgets, count = 0, {}, 0

		for _, it in ipairs(k.items) do
			if it.id:sub(1, 1) == "s" then
				sides = sides + 1
			elseif it.id:sub(1, 1) == "g" then
				assert(not gadgets[it.id])
				gadgets[it.id], count = true, count + 1
			end
		end

		assert(sides == 1 and count <= 3)
	end
end

local function nameStr(v, fallback)
	return type(v) == "string" and v or fallback
end

-- Rows for a gunfight kit: guns (pictured with their attachments), then armor, then each gadget. The pictures come
-- from the guns this player actually holds; a gun not found there (dropped, or not given yet) shows its plain icon.
function pvp.kitRows(kit, held)
	local T_ = weapons.TYPES or {}
	local rows, gadgets, have = {}, {}, {}

	for _, w in ipairs(held or {}) do
		if w.getID then
			have[w:getID()] = w
		end
	end

	for _, it in ipairs(type(kit.items) == "table" and kit.items or {}) do
		local wc = weapons.registeredByID[it.id]

		if wc then
			local row = { name = nameStr(wc.name, it.id) }

			if wc.type == T_.PRIMARY or wc.type == T_.SECONDARY then
				row.label = T(wc.type == T_.PRIMARY and "Primary" or "Secondary")
				-- The render's base is the idle sprite (cyan); the plain uiIcon is gold. Same look with or without mods.
				row.art = have[it.id] and gunArt(have[it.id]) or quadArt(wc.uiIconIdle) or quadArt(wc.uiIcon)
				rows[#rows + 1] = row
			else
				row.icon = quadArt(wc.uiIcon)
				gadgets[#gadgets + 1] = row
			end
		end
	end

	local ad = kit.armor and G.armor and G.armor.registeredByID and G.armor.registeredByID[kit.armor]

	if kit.armor then
		rows[#rows + 1] = { label = T("Armor"), name = nameStr(ad and ad.display, kit.armor), icon = ad and quadArt(ad.hudIcon) }
	end

	for i, row in ipairs(gadgets) do
		row.label = i == 1 and T("Equipment") or nil
		rows[#rows + 1] = row
	end

	return rows
end

-- Gunfight: the kit card from getting the kit until the countdown ends. "NEW" on the rounds it was rerolled.
function pvp.kitCardUp()
	return pvp.gunfight() and pvp.kitShown and (pvp.phase == "kits" or pvp.phase == "count")
end

function pvp.drawKitCard()
	if not pvp.kitCardUp() then
		return
	end

	local c = coop()
	local p = c and c.players[1]
	local held = p and p.getWeapons and p:getWeapons()

	pvp.drawCard(T(pvp.kitNew and "NEW LOADOUT" or "LOADOUT"), pvp.kitRows(pvp.kitShown, held))
end

-- The candidate nearest the middle of all candidates for which ok(spot) holds (not inside a wall).
-- Without rnd: the candidate nearest the middle of all spots. With rnd: a random one from the half nearest the middle,
-- so the flag moves around but stays centre-ish.
function pvp.flagSpot(spots, ok, rnd)
	if #spots == 0 then
		return nil
	end

	if rnd then
		local cx, cy = 0, 0

		for _, s in ipairs(spots) do
			cx, cy = cx + s.x / #spots, cy + s.y / #spots
		end

		local good = {}

		for _, s in ipairs(spots) do
			if ok(s) then
				good[#good + 1] = { s = s, d = (s.x - cx) ^ 2 + (s.y - cy) ^ 2 }
			end
		end

		table.sort(good, function(a, b)
			return a.d < b.d
		end)

		local pick = good[math.floor(rnd() * math.ceil(#good / 2)) + 1]

		return pick and pick.s
	end

	local cx, cy = 0, 0

	for _, s in ipairs(spots) do
		cx, cy = cx + s.x / #spots, cy + s.y / #spots
	end

	local best, bestD

	for _, s in ipairs(spots) do
		local d = (s.x - cx) ^ 2 + (s.y - cy) ^ 2

		if (not bestD or d < bestD) and ok(s) then
			best, bestD = s, d
		end
	end

	return best
end

do
	local spots = { { x = 0, y = 0 }, { x = 100, y = 0 }, { x = 50, y = 10 }, { x = 50, y = 0 } }

	assert(pvp.flagSpot(spots, function()
		return true
	end) == spots[4])
	assert(pvp.flagSpot(spots, function(s)
		return s ~= spots[4]
	end) == spots[3])
	assert(pvp.flagSpot({}, function()
		return true
	end) == nil)
	assert(pvp.flagSpot(spots, function()
		return true
	end, function()
		return 0.99
	end) == spots[3]) -- 4 spots: random from the nearest 2
end

-- In a vent (crawling in, inside, climbing out) doesn't count as standing on the flag.
local function inVent(p)
	local ok, st = pcall(p.getState, p)

	return ok and type(st) == "table" and (st.VENT or tostring(st.id):find("vent", 1, true)) and true or false
end

-- Every screen times the hold for its own bar; only the host's ends the round.
function pvp.flagTick(t)
	local c = coop()

	if not (c and pvp.gunfight() and pvp.phase == "live") or pvp.scored then
		pvp.flagHold = nil

		return
	end

	local f = pvp.flag

	if not f then
		if c.net.session.isHost() then
			local ph = c.players[1] and c.players[1].physics
			-- A new random spot with every new kit (every 2 rounds); the rounds in between reuse it.
			local s = pvp.flagKeep or pvp.flagSpot(pvp.flagPool or pvp.pool or {}, function(p)
				return not ph or roomAt(ph, p.x, p.y)
			end, math.random)

			pvp.flagKeep = s

			if s then
				pvp.flag = { x = s.x, y = s.y }
				c.net.session.send({ t = "pflag", x = s.x, y = s.y }, true)
				c.log.info(string.format("pvp: flag at %d,%d", s.x, s.y))
			end
		end

		return
	end

	-- Grey until FLAG_AT: shown, can't be taken.
	if t - (pvp.liveAt or t) < FLAG_AT then
		pvp.flagHold = nil

		return
	end

	local inside

	-- Two players on it contest it, unless they're teammates (the first one in holds it for the team).
	for _, p in ipairs(c.players.api.all()) do
		if up(p) and not inVent(p) and (p.x - f.x) ^ 2 + (p.y - f.y) ^ 2 <= FLAG_R * FLAG_R then
			if inside == nil then
				inside = p
			elseif inside and not pvp.sameTeam(c.players.api.netId(inside), c.players.api.netId(p)) then
				inside = false
			end
		end
	end

	if not inside then
		pvp.flagHold = nil

		return
	end

	if not (pvp.flagHold and pvp.flagHold.p == inside) then
		pvp.flagHold = { p = inside, since = t }
	end

	if t - pvp.flagHold.since >= FLAG_HOLD and c.net.session.isHost() then
		local n = c.players.api.netId(inside)

		c.log.info("pvp: flag taken by P" .. tostring(n))
		pvp.endRound(n or 0)
	end
end

-- The flag in the world (pole, cloth, capture circle), a hold bar over it, and "The flag is up!" for a few seconds.
function pvp.drawFlag()
	local f = pvp.flag

	if not (pvp.gunfight() and pvp.phase == "live" and pvp.liveAt) then
		return
	end

	local g = G.love.graphics
	local depth = g.getStackDepth()
	local k = camera.scaleX or 1
	local sx, sy = f and (f.x - camera.x) * k, f and (f.y - camera.y) * k
	local since = now() - pvp.liveAt
	local active = since >= FLAG_AT
	local cr, cg, cb = 1, 0.85, 0.2

	if not active then
		cr, cg, cb = 0.55, 0.55, 0.55
	end
	local hold = pvp.flagHold
	local c = coop()

	pcall(function()
		local sw, sh = g.getDimensions()

		g.push("all")
		g.origin()
		g.setCanvas()
		g.setShader()
		g.setScissor()
		if f then
			g.setLineWidth(math.max(2, k * 2))
			g.setColorRaw(cr, cg, cb, 0.9)
			g.circle("line", sx, sy, FLAG_R * k, 48)
			g.setColorRaw(0.9, 0.9, 0.9, 1)
			g.line(sx, sy, sx, sy - 40 * k)
			g.setColorRaw(cr, cg, cb, 1)
			g.polygon("fill", sx, sy - 40 * k, sx + 22 * k, sy - 33 * k, sx, sy - 26 * k)

			-- Off screen: a small flag pinned to the screen edge in the flag's direction (from the screen centre).
			local m = 40 * k

			if sx < m or sx > sw - m or sy < m or sy > sh - m then
				local cx, cy = sw / 2, sh / 2
				local dx, dy = sx - cx, sy - cy
				local f2 = math.min((cx - m) / math.max(math.abs(dx), 1e-6), (cy - m) / math.max(math.abs(dy), 1e-6))
				local ex, ey = cx + dx * f2, cy + dy * f2
				local a = math.atan2(dy, dx)
				local ca, sa = math.cos(a), math.sin(a)
				local ik = k

				g.setColorRaw(0, 0, 0, 0.6)
				g.circle("fill", ex, ey + 4 * ik, 20 * ik, 24)
				g.setColorRaw(cr, cg, cb, 1)
				g.polygon("fill", ex + ca * 28 * ik, ey + sa * 28 * ik, ex + ca * 18 * ik - sa * 7 * ik,
					ey + sa * 18 * ik + ca * 7 * ik, ex + ca * 18 * ik + sa * 7 * ik, ey + sa * 18 * ik - ca * 7 * ik)
				g.setLineWidth(math.max(1, ik * 2))
				g.setColorRaw(0.9, 0.9, 0.9, 1)
				g.line(ex - 4 * ik, ey + 16 * ik, ex - 4 * ik, ey - 12 * ik)
				g.setColorRaw(cr, cg, cb, 1)
				g.polygon("fill", ex - 4 * ik, ey - 12 * ik, ex + 12 * ik, ey - 7 * ik, ex - 4 * ik, ey - 2 * ik)
			end
		end

		g.pop()

		local L = layoutOf()

		-- Top of the screen ("topcentre" zone): how long until the flag goes live, a bar filling under the count.
		if not active and L then
			local txt = T("Flag in %d", math.ceil(FLAG_AT - since))
			local ks = L.small()
			local ph = L.labelHeight(txt, ks)
			local part = since / FLAG_AT

			L.add("topcentre", ph, 10, function(x, y, w)
				local ar, ag, ab = L.color("accent")
				local tw = L.textOf(txt):getWidth() * ks

				L.panel(x, y, w, ph)
				g.setColorRaw(ar, ag, ab, 0.45)
				g.rectangle("fill", x, y, w * part, ph)
				L.text(txt, x + (w - tw) / 2, y + L.PAD_Y * ks, ks, "white")
			end)
		end

		-- Who holds the flag: a bar over it, and a line in the centre stack.
		local function say(txt, color)
			if L then
				local kk = L.k()

				L.add("centre", L.labelHeight(txt, kk), 31, function(x, y, w)
					L.label(txt, x, y, w, kk, color, "centre")
				end)
			end
		end

		if f and hold and not pvp.scored then
			local part = math.min(1, (now() - hold.since) / FLAG_HOLD)
			local bw, bh = 60 * k, 6 * k
			local bx, by = sx - bw / 2, sy - 52 * k

			g.push("all")
			g.origin()
			g.setCanvas()
			g.setShader()
			g.setScissor()
			g.setColorRaw(0, 0, 0, 0.7)
			g.rectangle("fill", bx, by, bw, bh)
			g.setColorRaw(1, 0.85, 0.2, 1)
			g.rectangle("fill", bx, by, bw * part, bh)
			g.pop()
			say(T("%s is taking the flag", nameOf(c.players.api.netId(hold.p))), "white")
		elseif f and active and since - FLAG_AT < 4 then
			say(T("The flag is up!"), "gold")
		end
	end)

	while g.getStackDepth() > depth do
		g.pop()
	end
end

-- Gunfight's "kits" phase: no menu and no money. The host's kit, then ready (the countdown waits for everyone).
-- A joiner without the kit yet waits here for it (prst / prnd / pspawn carry it).
function pvp.takeKit()
	local c = coop()
	local p = c and c.players[1]
	local lsm = G.loadoutSelectionMenu

	-- A joiner resetting along with the host gets its player from the host's record ("preloadok") afterwards,
	-- which put back the respawned copy's mk4 over the kit: wait for that first.
	local snap = c and c.net.snapshot

	if not (pvp.kit and p and G.game.worldObject and pvp.loadingClear()) or (snap and (snap.preloadSeq or snap.loading)) then
		return
	end

	pvp.loadoutOpened = true

	if lsm and lsm.loadoutMenuOpen and lsm.cancel then
		pcall(lsm.cancel, lsm)
	end

	pvp.giveKit(p, pvp.kit)
	p.pvpKit = true
	pvp.sendLoadout(p)

	local names = { tostring(pvp.kit.armor) }

	for _, it in ipairs(pvp.kit.items or {}) do
		names[#names + 1] = tostring(it.id) .. "[" .. table.concat(it.mods or {}, ",") .. "]"
	end

	-- Every message carries a fresh copy of the kit, so "new" is judged by content.
	local sig = table.concat(names, " ")

	pvp.kitNew = pvp.kitSig ~= sig
	pvp.kitSig, pvp.kitShown = sig, pvp.kit

	c.log.info("pvp: kit " .. table.concat(names, " ") .. " -> weapons " .. tostring(p.weapons and #p.weapons))
	pvp.markReady()
end

mode.takeKit = pvp.takeKit
