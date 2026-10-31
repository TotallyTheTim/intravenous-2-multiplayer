-- PVP on a campaign map. Requires the multiplayer mod (it reads G.COOP when a match starts, not at file load:
-- a Workshop copy of co-op loads after local mods).
-- The host picks a map. Doors unlock, NPCs and cameras go away, and each player is put on a different
-- spot (editor player_spawn_1..8 when those exist, otherwise where an NPC stood). The map's own
-- player_spawn is never used. With more than 4 spots the host draws a random set that cannot see
-- each other; 4 or fewer editor spots are used in number order.
-- Shots are still decided on the shooter's screen. The player who was hit checks that shot against
-- where they actually were a short moment ago. A miss on that check still hurts, at CHIP of the damage.
-- Outlines stay off for the match. The off-screen line shows for 1 second out of every 6.

local VERSION = "0.1.37"
local native = mapEditor:getMapConfigFileData("boot.lua")
local G = native and native.G

-- "0.1.10" > "0.1.9": numeric parts, left to right.
local function newer(a, b)
	local pa, pb = {}, {}

	for n in tostring(a):gmatch("%d+") do
		pa[#pa + 1] = tonumber(n)
	end

	for n in tostring(b):gmatch("%d+") do
		pb[#pb + 1] = tonumber(n)
	end

	for i = 1, math.max(#pa, #pb) do
		if (pa[i] or 0) ~= (pb[i] or 0) then
			return (pa[i] or 0) > (pb[i] or 0)
		end
	end

	return false
end

assert(newer("0.1.10", "0.1.9") and not newer("0.1.9", "0.1.10") and not newer("0.1.30", "0.1.30"))

-- One copy per game, and the newest one. Two installs (an old mods/ folder next to a newer one, or a local copy next
-- to the Workshop subscription) both loaded and hooked the game twice; the first one in wasn't always the newest.
-- Every copy reads the VERSION of every other installed copy (local mods, then enabled Workshop items) and steps
-- aside when one is newer. Same version: the first one in wins.
local function newestInstalled()
	local best, older = nil, {}
	local io_, lf = G and G.io, G and G.love and G.love.filesystem

	local function consider(path, id)
		local f = io_ and io_.open(path, "rb")
		local src = f and f:read(4096)

		if f then
			f:close()
		end

		local v = src and src:find("PVP on a campaign map", 1, true) and src:match('local VERSION = "([^"]+)"')

		if v and (not best or newer(v, best)) then
			best = v
		end

		if v and id and newer(VERSION, v) then
			older[#older + 1] = id
		end
	end

	pcall(function()
		local base, rel = lf.getModsFolder(G.RELEASE)

		for _, name in ipairs(lf.getDirectoryItems(rel)) do
			consider(base .. rel .. name .. "/files/main.lua")
		end
	end)
	pcall(function()
		local off = G.workshop and G.workshop.disabledMods or {}

		for _, m in ipairs(G.steam.GetInstalledModData() or {}) do
			if not (off[m.id] or off[tonumber(m.id)]) then
				consider(m.dir .. "/files/main.lua", m.id)
			end
		end
	end)

	return best, older
end

do
	local best, older = nil, {}

	if G then
		best, older = newestInstalled()
	end

	if (best and newer(best, VERSION)) or (G and G.PVP_LOADED) then
		if G and G.print then
			G.print("pvp " .. VERSION .. " skipped: " .. (G.PVP_LOADED and ("PVP " .. tostring(G.PVP_LOADED) .. " already loaded")
				or ("a newer copy (" .. best .. ") is installed")))
		end

		return
	end

	if G then
		G.PVP_LOADED = VERSION
	end

	-- Copies older than this guard don't check: an older Workshop copy (it loads after local mods) is kept off for
	-- this launch only, and comes back once all mods are in so a settings save can't keep it off (as co-op does).
	local ws = G and G.workshop

	if ws and #older > 0 then
		ws.disabledMods = ws.disabledMods or {}

		for _, id in ipairs(older) do
			if not ws.disabledMods[id] then
				ws.disabledMods[id] = true
				events:addFunctionReceiver({}, function()
					ws.disabledMods[id] = nil
				end, game.EVENTS.POST_MODS_LOADED)
			end
		end
	end
end

local CHIP = 0.15 -- fraction kept when the victim's recent position says the shot missed
local BODY = 22 -- half a player's width (a player is 38 wide); the rewind check uses this radius
local LEAD_MAX = 0.6 -- seconds of position history the hit check may look back over
local HIT_SLACK = 48 -- how far the victim may have been from where the shooter saw them (puppet smoothing)
local PAGE = 7
local SPAWNS = 8 -- editor objects player_spawn_1 .. player_spawn_8 (more players than spots share them, pvp.assign)
local SHARE_OFFSET = 64 -- a second player on a spot stands this far off it
local BOARD_ROWS = 8 -- round board rows; more players fold into "+N more"
local STRIP_FOR = 12 -- seconds after a (re)load in which loose items are removed (later drops stay)
local PLACE_FOR = 8 -- seconds the intro is allowed to drag a player off their spot before we put them back
local SHOW = 1 -- seconds the off-screen line is visible
local LOOP = 6 -- then hidden for the rest of this many seconds
local START_MONEY = 1000 -- round 1 cash, already in hand. A cheap pistol is 500.
local STARTER = "mk4" -- the poopy .22 pistol, same as zombies
local STARTER_AMMO = "22LR"
local ARMOR_PRICE = { kevlar = 700, plate = 1450, plate_kevlar = 2300 } -- mid +250, top +500 vs 0.1.11
-- PVP prices. Campaign "unique" guns are only ever found, never sold, and guns the campaign hands out for
-- free have price 0: the loadout menu shows both as "Unavailable weapon". In a match every shop gun is
-- non-unique and costs PRICE[id], else its campaign price, else FALLBACK_PRICE. Primaries get +500 in
-- priceOf on top of that; glock18 is +250 here.
local PRICE = {
	-- Free/unique guns, priced against the campaign shop by damage, fire rate, accuracy, ammo (penetration) and
	-- how far attachments can take them (2026-10-23 estimates, see MODLOG).
	mk4 = 0, deagle = 3000, glock18 = 2750, ak107 = 4500, hk417 = 5500, m1014 = 3500,
	-- remington_870: 550+500 primary = 1050 (over start cash). saiga12k: 7000+500 = 7500 (1k under campaign+bump).
	remington_870 = 550, saiga12k = 7000,
	mini_uzi = 1250, vp9 = 300, p89 = 700, sw457s = 600, sawn_off_shotgun = 700,
	molotov = 500, tazer = 300, throwing_knife = 300, disruptor = 500, flashbang = 100,
}
local FALLBACK_PRICE = 1000
-- Base-game guns, taken when this file loads: mods load before the game's DLCs (game.lua: loadMods, then
-- loadDLCS). DLC guns exist only for owners; another player's game can't even build them. Armor: only the
-- three base vests in ARMOR_PRICE (DLC or modded armor is hidden and can't be worn).
local BASE_GUN = {}
local BASE_MOD = {} -- attachments, same reason: a DLC attachment on a Gunfight gun can't exist on other screens

do
	local g = mapEditor:getMapConfigFileData("boot.lua")
	g = g and g.G

	for id in pairs(g and g.weapons and g.weapons.registeredByID or {}) do
		BASE_GUN[id] = true
	end

	for id in pairs(g and g.weapons and g.weapons.registeredModsByID or {}) do
		BASE_MOD[id] = true
	end
end
local NEXT_ROUND = 10 -- seconds from a round's end to the next round
-- Removed when a round starts: anything to pick up (money, guns, mags, ammo, armor, healing, keys, intel).
-- Throwables (bottles, bricks) stay.
local ITEMS = {
	money_pickup = true, dropped_weapon = true, dropped_magazine = true, ammo_pickup = true, armor = true,
	bandage = true, pizza = true, beer = true, soda_can = true, keycard = true, keychain = true,
	objective_pickup = true, mod_blueprint = true,
}
-- Removed all round: level exits, story (cutscene/dialogue), NPC spawners and tutorial tips.
local TRIGGERS = {
	level_change = true, level_return = true, extraction_trigger = true, extraction_trigger_npc = true,
	cutscene_trigger = true, cutscene_activator = true, dialogue_trigger = true, npc_spawn = true,
	npc_spawn_trigger = true, tip_trigger = true,
}
-- Tazer mine and healing; tranq rifle, taser and multi-launcher don't work in multiplayer yet. Both EMPs
-- are out of PVP (Tim, 2026-10-29). The motion mine is back in.
local NO_BUY = {
	tazermine = true, painkillers = true, medkit = true,
	tranqrifle = true, tazer = true, multilauncher = true, disruptor = true, disruptor_bag = true,
	noisemaker = true, empty_mag = true,
}
-- The zone: a circle around a random spawn spot. It waits, then shrinks to ZONE_MIN over ZONE_SHRINK seconds.
-- Spawn spots: random points a goon can see, kept only if a player there can walk REACH units away.
local REACH = 400 -- ~10 m (a player is 38 wide)
local CELL = 40 -- flood-fill step for that walk check
local TRIES = 8 -- candidate points per goon (most are behind a wall: indoor maps)
local ZONE_WAIT = 30
local ZONE_SHRINK = 90
local ZONE_MIN = 120
local ZONE_DPS = 8 -- health per second outside it (player health ~100-120, regen is slower)
-- Gunfight has no zone. The flag's spot is shown (grey) from the start of a round; FLAG_AT seconds in it goes live and
-- one living player alone within FLAG_R of it for FLAG_HOLD seconds wins the round.
local FLAG_AT = 60
local FLAG_R = 48
local FLAG_HOLD = 8
local WINS = 5 -- first player to this many round wins resets money and the count
local DOOR = { door = true, door_garage = true, door_sliding = true, keycard_door = true }

local pvp = {
	version = VERSION,
	page = 0,
	ledger = {}, -- "attackerNetId:victimNetId" -> damage actually applied
	hist = {}, -- this screen's player, { t, x, y }, last LEAD_MAX+ seconds
}

-- Player-facing PVP text. Lives in this mod only (not co-op's i18n). English keys; Russian when the
-- game language is ru. Menus that run before a match still use T; gameplay hooks stay match-gated.
local RU = {
	["PVP"] = "PVP",
	["Can't start:"] = "Нельзя начать:",
	["Round over"] = "Раунд окончен",
	["%s    dealt %d    taken %d    wins %d    $%d"] = "%s    нанесено %d    получено %d    побед %d    $%d",
	["%s WINS THE MATCH!"] = "%s ПОБЕЖДАЕТ В МАТЧЕ!",
	["%s wins the round"] = "%s побеждает в раунде",
	["Draw"] = "Ничья",
	["Next round in %d"] = "Следующий раунд через %d",
	["%s is still picking their loadout..."] = "%s ещё выбирает снаряжение...",
	["%s are still picking their loadout..."] = "%s ещё выбирают снаряжение...",
	[" and "] = " и ",
	["No campaign maps found"] = "Кампанийные карты не найдены",
	["No shared custom maps"] = "Нет общих пользовательских карт",
	["See custom maps"] = "Пользовательские карты",
	["View campaign maps"] = "Карты кампании",
	["Not everyone has this map"] = "Эта карта есть не у всех",
	["Previous"] = "Назад",
	["Next"] = "Далее",
	["PVP needs the multiplayer mod."] = "PVP нужен мод мультиплеера.",
	["$%d    wins %d/%d"] = "$%d    побед %d/%d",
	["Maps"] = "Карты",
	["PVP options"] = "Настройки PVP",
	["Maps:"] = "Карты:",
	["Fog of War: on"] = "Туман войны: вкл",
	["Fog of War: off"] = "Туман войны: выкл",
	["Ricochet party: on"] = "Рикошеты: вкл",
	["Ricochet party: off"] = "Рикошеты: выкл",
	["Health:"] = "Здоровье:",
	["Normal"] = "Обычное",
	["Double"] = "Двойное",
	["Triple"] = "Тройное",
	["Back"] = "Назад",
	["down"] = "ранен",
	["Mode:"] = "Режим:",
	["Showdown"] = "Схватка",
	["The flag is up!"] = "Флаг поднят!",
	["Flag in %d"] = "Флаг через %d",
	["%s is taking the flag"] = "%s захватывает флаг",
	["Earn cash, buy better gear each round."] = "Зарабатывай и покупай снаряжение каждый раунд.",
	["Stay inside the zone. First to 5 wins."] = "Оставайся в зоне. Нужно 5 побед.",
	["Same random kit for everyone, new every 2 rounds."] = "Один случайный набор у всех, новый каждые 2 раунда.",
	["Last one standing or hold the flag. First to 5 wins."] = "Выживи последним или удержи флаг. Нужно 5 побед.",
	["Gunfight"] = "Перестрелка",
	["GUNFIGHT"] = "ПЕРЕСТРЕЛКА",
	["SHOWDOWN"] = "СХВАТКА",
	["SELECTED"] = "ВЫБРАНО",
	["%s    dealt %d    taken %d    wins %d"] = "%s    нанесено %d    получено %d    побед %d",
	["Wins %d/%d"] = "Победы %d/%d",
	["NEW LOADOUT"] = "НОВОЕ СНАРЯЖЕНИЕ",
	["LOADOUT"] = "СНАРЯЖЕНИЕ",
	["Primary"] = "Основное",
	["Secondary"] = "Дополнительное",
	["Equipment"] = "Экипировка",
	["Armor"] = "Броня",
	["DAMAGE TAKEN"] = "ПОЛУЧЕННЫЙ УРОН",
	["DAMAGE DONE"] = "НАНЕСЁННЫЙ УРОН",
	["None"] = "Нет",
	["+%d more"] = "ещё %d",
	["Melee"] = "Ближний бой",
	["Fire"] = "Огонь",
	["Zone"] = "Зона",
}

local function isRussian()
	local tr = (G and G.translation) or translation

	return tr ~= nil and tr.currentLanguage == "ru"
end

local function T(text, ...)
	text = tostring(text)

	local t = isRussian() and RU[text] or text

	if select("#", ...) > 0 then
		return t:format(...)
	end

	return t
end

-- True only while a PVP-menu match is live (or a joiner has the host's spawn assignment for that map).
function pvp.active()
	return pvp.match == true
end

-- Ray from (ox, oy) through (ax, ay), forward only. True when (px, py) is within `body` of that ray.
function pvp.rayHit(ox, oy, ax, ay, px, py, body)
	local dx, dy = ax - ox, ay - oy
	local len = math.sqrt(dx * dx + dy * dy)

	if len < 1 then
		return (px - ox) ^ 2 + (py - oy) ^ 2 <= body * body
	end

	dx, dy = dx / len, dy / len

	local t = (px - ox) * dx + (py - oy) * dy

	if t < 0 then
		return false
	end

	local cx, cy = ox + dx * t, oy + dy * t

	return (px - cx) ^ 2 + (py - cy) ^ 2 <= body * body
end

-- Indexes into spots. `sees(a, b)` means those two points can see each other.
-- `rnd()` in [0, 1) picks the first spot. When every remaining spot is visible to someone already
-- placed, the farthest one is used anyway so the match still starts.
function pvp.pick(spots, count, sees, rnd)
	local n = #spots

	if n == 0 or count <= 0 then
		return {}
	end

	count = math.min(count, n)
	rnd = rnd or math.random

	local used, chosen = {}, {}

	local function free()
		local list = {}

		for i = 1, n do
			if not used[i] then
				list[#list + 1] = i
			end
		end

		return list
	end

	local function hidden(i)
		for _, j in ipairs(chosen) do
			if sees(spots[i], spots[j]) then
				return false
			end
		end

		return true
	end

	-- One of the 3 farthest from the spots already taken: always the farthest gave the same set every round.
	local function farthest(pool)
		if #chosen == 0 then
			return pool[math.max(1, math.ceil(rnd() * #pool))]
		end

		local ranked = {}

		for _, i in ipairs(pool) do
			local d = math.huge

			for _, j in ipairs(chosen) do
				d = math.min(d, (spots[i].x - spots[j].x) ^ 2 + (spots[i].y - spots[j].y) ^ 2)
			end

			ranked[#ranked + 1] = { i = i, d = d }
		end

		table.sort(ranked, function(a, b)
			return a.d > b.d
		end)

		local top = math.min(3, #ranked)

		return ranked[math.max(1, math.ceil(rnd() * top))].i
	end

	local first = farthest(free())

	used[first] = true
	chosen[1] = first

	while #chosen < count do
		local pool = {}

		for _, i in ipairs(free()) do
			if hidden(i) then
				pool[#pool + 1] = i
			end
		end

		if #pool == 0 then
			pool = free()
		end

		local i = farthest(pool)

		used[i] = true
		chosen[#chosen + 1] = i
	end

	return chosen
end

assert(pvp.rayHit(0, 0, 100, 0, 50, 10, 22))
assert(not pvp.rayHit(0, 0, 100, 0, 50, 40, 22))
assert(not pvp.rayHit(0, 0, 100, 0, -10, 0, 22))
assert(math.abs(100 * CHIP - 15) < 1e-9)

do
	local spots = { { x = 0, y = 0 }, { x = 10, y = 0 }, { x = 0, y = 100 }, { x = 10, y = 100 } }
	local function sameRow(a, b)
		return math.abs(a.y - b.y) < 1
	end
	local got = pvp.pick(spots, 2, sameRow, function()
		return 0
	end)

	assert(#got == 2)
	assert(spots[got[1]].y ~= spots[got[2]].y)
	assert(#pvp.pick(spots, 2, function()
		return true
	end, function()
		return 0
	end) == 2)
end

local function coop()
	local c = G and G.COOP

	if c and c.net and c.net.session and c.players and c.players.api then
		return c
	end
end

local function now()
	return G.love.timer.getTime()
end

-- The co-op mod's screen layout (coop/layout.lua: zones that keep clear of the game's HUD); nil with a co-op too
-- old to have it, and then nothing of ours is drawn on screen.
local function layoutOf()
	local c = coop()

	return c and c.layout
end

local function each(list, fn)
	if not list then
		return
	end

	if #list > 0 then
		for i = 1, #list do
			fn(list[i])
		end
	else
		for _, o in pairs(list) do
			fn(o)
		end
	end
end

function pvp.sample(t)
	local best, bestD

	for _, s in ipairs(pvp.hist) do
		local d = math.abs(s.t - t)

		if not bestD or d < bestD then
			best, bestD = s, d
		end
	end

	if best then
		return best.x, best.y
	end
end

-- True when a wall sits between the two points, short of the body at the end.
function pvp.wallBetween(x1, y1, x2, y2)
	local c = coop()
	local p = c and c.players[1]

	if not (p and p.physics) or (c.net.own and c.net.own.loading and c.net.own.loading()) then
		return false
	end

	local dist = math.sqrt((x2 - x1) ^ 2 + (y2 - y1) ^ 2)

	if dist < 1 then
		return false
	end

	local WALL = world.PHYS_CATEGORIES and world.PHYS_CATEGORIES.WALL
	local band = (bit or G.bit) and (bit or G.bit).band
	local best = 1

	p.physics:rayCast(x1, y1, x2, y2, function(fixture, x, y, xn, yn, fraction)
		if fixture:isSensor() then
			return 1
		end

		local ud = fixture:getUserData()
		local isWall = false

		if ud then
			isWall = ud.WALL and true or false
		elseif WALL and band then
			isWall = band(fixture:getFilterData(), WALL) ~= 0
		end

		if isWall and fraction < best then
			best = fraction

			return fraction
		end

		return 1
	end)

	return best * dist < dist - BODY
end

-- The victim's check. True = full damage. No shot geometry (an old co-op build): full damage.
function pvp.agree(msg)
	local ox, oy = tonumber(msg.ox), tonumber(msg.oy)

	if not ox or not oy then
		return true
	end

	local c = coop()
	local lead = math.min(LEAD_MAX, ((c and c.net.transport.rtt and c.net.transport.rtt()) or 0) / 2000 + 1 / 30)
	local x, y = pvp.sample(now() - lead)

	if not x then
		return true
	end

	-- Where the shooter saw this player when the bullet landed. Was this player near there at some moment the
	-- shooter could have been seeing (up to a round trip plus the puppet delay ago)? The old check drew a line
	-- through the shooter's mouse: bullet spread missed that line and ~2/3 of all damage was cut (2026-10-22).
	local hx, hy = tonumber(msg.hx), tonumber(msg.hy)

	if hx and hy then
		local back = math.min(LEAD_MAX, ((c and c.net.transport.rtt and c.net.transport.rtt()) or 0) / 1000 + 0.2)
		local t0 = now() - back
		local near

		for _, s in ipairs(pvp.hist) do
			if s.t >= t0 and (s.x - hx) ^ 2 + (s.y - hy) ^ 2 <= (HIT_SLACK + BODY) ^ 2 then
				near = s

				break
			end
		end

		-- Near where the shooter saw it: full damage. The shooter's bullet already hit this player's copy on its
		-- screen, walls included. A wall re-check here cut ~half of all hits to CHIP with the victim exactly where the
		-- shooter saw it (point blank too): the shooter saw a kill, the victim lived on and shot back ("ghost kill",
		-- 2026-10-26 playtest logs: 53 of 98 and 37 of 92 hits partial, nearly all "nearest 0").
		return near ~= nil
	end

	local ax, ay = tonumber(msg.ax), tonumber(msg.ay)
	local hit

	if ax and ay then
		hit = pvp.rayHit(ox, oy, ax, ay, x, y, BODY)
	else
		local rd = tonumber(msg.rd) or 48

		hit = (x - ox) ^ 2 + (y - oy) ^ 2 <= (rd + BODY) ^ 2
	end

	if not hit then
		return false
	end

	local ok, blocked = pcall(pvp.wallBetween, ox, oy, x, y)

	return not (ok and blocked)
end

function pvp.note(by, vic, amt)
	if not (by and vic and amt) then
		return
	end

	local k = tostring(by) .. ":" .. tostring(vic)

	pvp.ledger[k] = (pvp.ledger[k] or 0) + amt
end

-- Every hit this round that cost health, as the victim's screen applied it (pdmg): the damage report.
pvp.hits = {}

function pvp.addHit(by, vic, amt, w)
	amt = tonumber(amt)

	if vic and amt and amt > 0 and #pvp.hits < 2000 then
		pvp.hits[#pvp.hits + 1] = { by = by, vic = vic, amt = amt, w = w }
	end
end

-- The weapon behind a hit, as an id (weapons.registeredByID) or "melee" / "fire" / "zone". The source object comes
-- first: a grenade, mine, knife or fire lands after the thrower switched to a gun, so the held gun named the wrong
-- weapon. A bullet passes its gun; shrapnel has none (pvp.bullet is the bullet being applied).
local SRC_WEAPON = {
	frag_grenade = "frag", shrapnel = "frag", flashbang_thrown = "flashbang", gas_grenade_thrown = "gas_grenade",
	gas_spreading = "gas_grenade", molotov_thrown = "molotov", motion_sensor_mine = "motion_sensor_mine",
	throwing_knife = "throwing_knife", tazer_mine = "tazermine", flare_projectile = "flare_gun",
}
pvp.fireWid = {} -- fire root key (co-op's coopFire: x * 100000 + y) -> weapon id that lit it

local function weaponId(o)
	if type(o) == "table" and o.getID and weapons and weapons.registeredByID then
		local ok, id = pcall(o.getID, o)

		return ok and type(id) == "string" and weapons.registeredByID[id] and id or nil
	end
end

function pvp.weaponOf(attacker, src, kind)
	if pvp.zoneHit then
		return "zone"
	end

	local DT = actor and actor.DAMAGE_TYPE or {}

	if type(src) == "table" then
		local cls = src.class

		if cls == "fire_spreading" then
			local root = src.rootSpread or src

			return root.pvpWid or pvp.fireWid[root.coopFire] or "fire"
		end

		if SRC_WEAPON[cls] then
			return SRC_WEAPON[cls]
		end

		local id = weaponId(src)

		if id then
			return id
		end
	end

	local b = pvp.bullet

	if type(b) == "table" and SRC_WEAPON[b.class] then
		-- A shard carries the weapon of the blast that threw it (pvp.blastWid): a mine's shards are shrapnel too.
		return b.pvpWid or SRC_WEAPON[b.class]
	end

	if kind == DT.FIRE then
		return "fire"
	end

	if kind == DT.MELEE and src == nil then
		return "melee"
	end

	return weaponId(type(attacker) == "table" and attacker.weapon) or (type(b) == "table" and weaponId(b.weapon)) or nil
end

local PSEUDO_WEAPON = { melee = "Melee", fire = "Fire", zone = "Zone" }

function pvp.weaponName(w)
	if PSEUDO_WEAPON[w] then
		return T(PSEUDO_WEAPON[w])
	end

	local wc = type(w) == "string" and weapons and weapons.registeredByID[w]

	if not wc then
		return nil
	end

	local ok, name = pcall(wc.getName, wc)

	return ok and type(name) == "string" and name or type(wc.name) == "string" and wc.name or w
end

-- Thrown knives (victim side, applied to the hit's damage). The game's knife skips armor: throwing_knife.onCollide
-- calls takeDamage with 30-90 by speed, while bullets and blasts go through playerActor.modulateArmorDamage. So it
-- never killed a 105 hp player and plate did nothing. PVP rule: the knife kills outright unless the vest can take
-- it, i.e. no armor, or armor with no more health left than the knife's damage (nearly broken). A vest that can
-- take it goes through the game's own armor math as a zero-penetration hit: kevlar lets 67% through, plate 50%,
-- plate+kevlar 46%, and the vest wears by the full damage (plate breaks on the 3rd knife, kevlar on the 5th).
local KNIFE_KILL = 1000

function pvp.knifeDamage(p, dmg)
	local a = p and p.armor

	if not a or (a.health or 0) <= dmg then
		return KNIFE_KILL
	end

	local ok, out = pcall(p.modulateArmorDamage, p, dmg, 0)

	return ok and tonumber(out) or dmg
end

assert(pvp.knifeDamage({}, 90) == KNIFE_KILL)
assert(pvp.knifeDamage({ armor = { health = 60 } }, 90) == KNIFE_KILL)
assert(pvp.knifeDamage({ armor = { health = 250 }, modulateArmorDamage = function(_, d) return d / 2 end }, 90) == 45)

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

local function mapId()
	local w = game.worldObject

	return w and w.getMapID and w:getMapID() or nil
end

local function classList(class)
	local cid = objects.getClassID and objects.getClassID(class)
	local w = game.worldObject

	return cid and w and w.getObjectsByClass and w:getObjectsByClass(cid) or nil
end

local function point(o)
	if not o then
		return nil
	end

	local x, y = o.x, o.y

	if o.getCenter then
		local ok, a, b = pcall(o.getCenter, o)

		if ok and a then
			x, y = a, b
		end
	end

	if x and y then
		return { x = x, y = y }
	end
end

local function near(list, x, y, r)
	for _, s in ipairs(list) do
		if (s.x - x) ^ 2 + (s.y - y) ^ 2 < r * r then
			return true
		end
	end
end

function pvp.editorSpots()
	local out = {}

	for i = 1, SPAWNS do
		each(classList("player_spawn_" .. i), function(o)
			local s = point(o)

			if s then
				s.n = i
				out[#out + 1] = s
			end
		end)
	end

	return out
end

function pvp.npcSpots()
	local skip = {}

	each(classList("player_spawn"), function(o)
		local s = point(o)

		if s then
			skip[#skip + 1] = s
		end
	end)

	local w = game.worldObject
	local out = {}

	-- Chairs and camera desks: a goon that hasn't sat down yet still stands right next to its seat.
	for _, o in ipairs(w and w.objects or {}) do
		if o.getSitAnimation or o.NPC_INTERACT then
			local s = point(o)

			if s then
				skip[#skip + 1] = s
			end
		end
	end

	for _, n in ipairs(w and w.getNPCs and w:getNPCs() or {}) do
		local s = point(n)
		-- A goon sitting at a desk (or the camera monitor) sits inside the furniture: a player put there is stuck.
		local st = tostring(n.state and n.state.id or "")
		local seated = st:find("sitting") or st:find("security_cameras")

		if s and not seated and not near(skip, s.x, s.y, 50) and not near(out, s.x, s.y, 20) then
			out[#out + 1] = s
		end
	end

	return out
end

-- Walls and furniture (desks, chairs, closets) have category bit 1; invisible walls are 64. Doors, lamps and
-- actors don't block: doors open.
local function solid(f)
	if f:isSensor() then
		return false
	end

	local ud = f:getUserData()

	if type(ud) == "table" and (ud.WALL or ud.class == "invisible_wall") then
		return true
	end

	local band = (bit or G.bit).band

	return band(f:getFilterData(), 1) ~= 0
end

local function rayBlocked(ph, x1, y1, x2, y2)
	if (x2 - x1) ^ 2 + (y2 - y1) ^ 2 < 1 then
		return false
	end

	local hit = false

	ph:rayCast(x1, y1, x2, y2, function(f)
		if solid(f) then
			hit = true

			return 0
		end

		return 1
	end)

	return hit
end

-- Room for a player's body at (x, y): no wall through it, not inside a piece of furniture.
local function roomAt(ph, x, y)
	local r = BODY

	if rayBlocked(ph, x - r, y, x + r, y) or rayBlocked(ph, x, y - r, x, y + r) then
		return false
	end

	local inside = false

	ph:queryBoundingBox(x - 1, y - 1, x + 1, y + 1, function(f)
		if solid(f) and f:testPoint(x, y) then
			inside = true

			return false
		end

		return true
	end)

	return not inside
end

-- Flood fill on a CELL grid from (x, y): true once a cell REACH away is reached. A desk corner or a closet
-- runs out of cells first.
function pvp.canLeave(ph, x, y)
	local seen = { [0] = { [0] = true } }
	local queue, head = { { 0, 0 } }, 1
	local steps = math.ceil(REACH / CELL)

	while queue[head] and head <= 1500 do
		local i, j = queue[head][1], queue[head][2]

		head = head + 1

		if i * i + j * j >= steps * steps then
			return true
		end

		for _, d in ipairs({ { 1, 0 }, { -1, 0 }, { 0, 1 }, { 0, -1 } }) do
			local a, b = i + d[1], j + d[2]

			seen[a] = seen[a] or {}

			if not seen[a][b] then
				seen[a][b] = true

				local x1, y1 = x + i * CELL, y + j * CELL
				local x2, y2 = x + a * CELL, y + b * CELL

				if not rayBlocked(ph, x1, y1, x2, y2) and roomAt(ph, x2, y2) then
					queue[#queue + 1] = { a, b }
				end
			end
		end
	end

	return false
end

-- Host. Random points near each goon that the goon has a clear line to, with room to stand and a way out.
function pvp.walkSpots()
	local c = coop()
	local w = game.worldObject
	local ph = c and c.players[1] and c.players[1].physics

	if not (w and ph) then
		return {}
	end

	local seats, out = {}, {}

	for _, o in ipairs(w.objects or {}) do
		if o.getSitAnimation or o.NPC_INTERACT or o.class == "player_spawn" then
			local s = point(o)

			if s then
				seats[#seats + 1] = s
			end
		end
	end

	for _, n in ipairs(w.getNPCs and w:getNPCs() or {}) do
		local from = point(n)

		for _ = 1, from and TRIES or 0 do
			local a, d = math.random() * math.pi * 2, 48 + math.random() * 192
			local x, y = from.x + math.cos(a) * d, from.y + math.sin(a) * d

			if not near(seats, x, y, 50) and not near(out, x, y, 64) and not rayBlocked(ph, from.x, from.y, x, y)
				and roomAt(ph, x, y) and pvp.canLeave(ph, x, y) then
				out[#out + 1] = { x = x, y = y }
			end
		end
	end

	return out
end

-- The first round's spots, kept as plain points. Later rounds cannot ask the NPC list again:
-- those NPCs are already gone, and the empty list used to fall through to (0, 0).
function pvp.captureSpots()
	if pvp.pool and #pvp.pool > 0 then
		return pvp.pool
	end

	local spots = pvp.editorSpots()

	if #spots > 0 then
		spots.ordered = true
	else
		local ok, walk = pcall(pvp.walkSpots)

		spots = ok and #walk >= 2 and walk or pvp.npcSpots()

		if not ok then
			coop().log.info("pvp: walk spots failed " .. tostring(walk))
		end
	end

	if #spots > 0 then
		pvp.pool = spots
	end

	-- Flag candidates: walkable points around the goons (editor spawn spots alone are too few).
	if not pvp.flagPool then
		local ok, walk = pcall(pvp.walkSpots)

		pvp.flagPool = ok and #walk > 0 and walk or spots
	end

	return spots
end

-- Standing room at (x, y) with a clear line from `base` (the spot a second player shares): true/false, nil without a
-- physics world (menu, self-test).
function pvp.spotFree(x, y, base)
	local c = coop()
	local ph = c and c.players[1] and c.players[1].physics

	if not ph then
		return nil
	end

	local ok, r = pcall(function()
		return roomAt(ph, x, y) and not rayBlocked(ph, base.x, base.y, x, y)
	end)

	return ok and r or nil
end

-- A second player's point at `base`: SHARE_OFFSET off it (then 2x, 3x) round 8 angles seeded by `round`, the first
-- with room to stand and a line from the spot (free), out of sight of the points other spots' players got (sees);
-- else the first free one; else the plain offset (the old behaviour: a wall or an enemy in view).
local function shareSpot(base, round, others, free, sees)
	local best

	for d = 1, 3 do
		for j = 0, 7 do
			local a = round * 2.4 + j * math.pi / 4
			local p = { x = base.x + math.cos(a) * SHARE_OFFSET * d, y = base.y + math.sin(a) * SHARE_OFFSET * d }

			if free(p.x, p.y, base) ~= false then
				local hidden = true

				for _, o in ipairs(others) do
					if sees(p, o) then
						hidden = false

						break
					end
				end

				if hidden then
					return p
				end

				best = best or p
			end
		end
	end

	return best or { x = base.x + math.cos(round * 2.4) * SHARE_OFFSET, y = base.y + math.sin(round * 2.4) * SHARE_OFFSET }
end

-- Host only. One list sent to everyone, so each machine puts the same player on the same spot.
-- free / sees: pvp.spotFree and "no wall between" unless given (the self-test below).
function pvp.assign(spots, ids, free, sees)
	local ordered = spots.ordered and #spots <= 4

	free = free or pvp.spotFree
	sees = sees or function(a, b)
		local ok, blocked = pcall(pvp.wallBetween, a.x, a.y, b.x, b.y)

		if not ok then
			return true
		end

		return not blocked
	end

	local idx = ordered and {} or pvp.pick(spots, #ids, sees, math.random)

	if ordered then
		for i = 1, math.min(#ids, #spots) do
			idx[i] = i
		end
	end

	-- Who goes where: the order that puts everyone farthest from their own spot last round (Tim: spawning in the
	-- same place two rounds in a row felt fixed). Up to 4 players every order is tried; more keep the drawn order.
	local last = pvp.lastSpawn or {}
	local order = {}

	for i = 1, #ids do
		order[i] = i
	end

	if #ids <= 4 then
		local best, bestScore

		local function score(perm)
			local sum = 0

			for i, n in ipairs(ids) do
				local s, l = spots[idx[perm[i]]], last[n]

				if s and l then
					sum = sum + math.min(math.sqrt((s.x - l.x) ^ 2 + (s.y - l.y) ^ 2), 2000)
				end
			end

			return sum + math.random() -- ties (first round) broken at random
		end

		local function permute(k)
			if k > #order then
				local sc = score(order)

				if not bestScore or sc > bestScore then
					best, bestScore = { unpack(order) }, sc
				end

				return
			end

			for i = k, #order do
				order[k], order[i] = order[i], order[k]
				permute(k + 1)
				order[k], order[i] = order[i], order[k]
			end
		end

		permute(1)
		order = best or order
	end

	local asg = {}
	local placed = {} -- shared points so far { x, y, b = spot index }: the next ones stay out of their sight

	pvp.lastSpawn = {}

	for i, n in ipairs(ids) do
		local b = idx[order[i]]
		local s = spots[b]

		-- More players than spots: double up on the drawn spots in turn, next to them (shareSpot).
		if not s and #idx > 0 then
			local k = order[i] - 1
			local others = {}

			b = idx[k % #idx + 1]

			-- Every other spot in use, and the shared points already placed at them.
			for _, j in ipairs(idx) do
				if j ~= b then
					others[#others + 1] = spots[j]
				end
			end

			for _, p in ipairs(placed) do
				if p.b ~= b then
					others[#others + 1] = p
				end
			end

			s = shareSpot(spots[b], math.floor(k / #idx), others, free, sees)
			placed[#placed + 1] = { x = s.x, y = s.y, b = b }
		elseif not s and spots[1] then
			local a = (i - 1) / math.max(1, #ids) * math.pi * 2

			s = { x = spots[1].x + math.cos(a) * 220, y = spots[1].y + math.sin(a) * 220 }
		end

		-- No spot at all: leave them on the map. Inventing (0, 0) put the next round outside the level
		-- once the NPCs those spots came from had been removed.
		if s and not (s.x == 0 and s.y == 0) then
			asg[#asg + 1] = { n = n, x = s.x, y = s.y }
			pvp.lastSpawn[n] = { x = s.x, y = s.y }
		end
	end

	return asg
end

-- Two editor spots, two players: the second round swaps them.
do
	local spots = { { x = 100, y = 100 }, { x = 1000, y = 100 }, ordered = true }
	local a = pvp.assign(spots, { 1, 2 })
	local b = pvp.assign(spots, { 1, 2 })

	assert(a[1].x ~= b[1].x and a[2].x ~= b[2].x)

	-- 8 players, 3 spots: everyone placed, nobody on the same point.
	local many = pvp.assign({ { x = 100, y = 100 }, { x = 1000, y = 100 }, { x = 100, y = 1000 }, ordered = true }, { 1, 2, 3, 4, 5, 6, 7, 8 })
	local seen = {}

	assert(#many == 8)

	for _, s in ipairs(many) do
		local key = math.floor(s.x) .. "," .. math.floor(s.y)

		assert(not seen[key])
		seen[key] = true
	end

	-- Shared points avoid walls: with everything west of a spot blocked, nobody lands west of their spot.
	local three = { { x = 100, y = 100 }, { x = 1000, y = 100 }, { x = 100, y = 1000 }, ordered = true }
	local walled = pvp.assign(three, { 1, 2, 3, 4, 5, 6, 7, 8 }, function(x, y, base)
		return x >= base.x
	end)

	for _, s in ipairs(walled) do
		local nearest = math.huge

		for _, b in ipairs(three) do
			nearest = math.min(nearest, math.abs(b.x - s.x) + math.abs(b.y - s.y))
		end

		assert(nearest <= 3 * SHARE_OFFSET * 1.5 and (s.x >= 100 - 0.01) and (s.x < 900 or s.x >= 1000 - 0.01))
	end

	-- And sight: points on the spots' row (y < 150) see each other, so the third player leaves the row.
	local row = pvp.assign({ { x = 100, y = 100 }, { x = 1000, y = 100 }, ordered = true }, { 1, 2, 3 }, function()
		return true
	end, function(a, b)
		return a.y < 150 and b.y < 150
	end)

	local off = 0

	for _, s in ipairs(row) do
		if s.y > 100.5 then
			off = off + 1
			assert(s.y >= 150, s.y)
		end
	end

	assert(#row == 3 and off == 1)

	pvp.lastSpawn = nil
end

local function rosterIds()
	local c = coop()
	local ids = {}

	if c.net.session.roster then
		for n in pairs(c.net.session.roster) do
			ids[#ids + 1] = n
		end
	end

	table.sort(ids)

	if #ids == 0 then
		ids[1] = c.net.session.myId()
	end

	return ids
end

-- items: also remove loose items (round start only: a gun a player drops mid-round stays).
-- keepDrops: not a dead player's gun and ammo box (co-op tags them coopDeath), even in the first STRIP_FOR s.
function pvp.strip(items, keepDrops)
	local c = coop()
	local w = game.worldObject

	if not w then
		return
	end

	local gone = {}

	for _, o in ipairs(w.objects or {}) do
		if DOOR[o.class] and o.setLocked then
			pcall(o.setLocked, o, false)
		elseif o.class == "security_camera" and o.breakCam and not o.broken then
			pcall(o.breakCam, o, c and c.players[1])
		elseif TRIGGERS[o.class] or (items and ITEMS[o.class] and not (keepDrops and o.coopDeath)) then
			gone[#gone + 1] = o
		end
	end

	-- Not while walking w.objects: remove() takes the object out of that list.
	for _, o in ipairs(gone) do
		if o.remove then
			pcall(o.remove, o)
		end
	end

	local npcs = w.getNPCs and w:getNPCs() or {}

	for i = #npcs, 1, -1 do
		local n = npcs[i]

		if n and n.remove and not (c and c.players.api.isCoopPlayer(n)) then
			pcall(n.remove, n)
		end
	end
end

function pvp.place()
	local c = coop()

	if not (c and pvp.asg) then
		return
	end

	for _, s in ipairs(pvp.asg) do
		local p = c.players.api.actorFor(s.n)

		if p and p.pvpSpot ~= s and p.setPos and not (s.x == 0 and s.y == 0) then
			local ok = pcall(function()
				if p.adjustSpawnPosition then
					p:setPos(p:adjustSpawnPosition(s.x, s.y))
				else
					p:setPos(s.x, s.y)
				end
			end)

			if ok then
				p.pvpSpot = s
			end
		end
	end
end

function pvp.pushRules()
	local c = coop()
	local s = c and c.settings

	if not s then
		return
	end

	if not pvp.saved then
		pvp.saved = { outlines = s.outlines, lives = s.lives, ff = s.ff }
	end

	s.outlines, s.lives, s.ff = false, 0, true

	if c.net.session.isHost() then
		c.net.session.send({ t = "rules", ff = true, ol = false, lives = 0, max = c.net.session.maxPlayers }, true)
	end
end

function pvp.restoreRules()
	local c = coop()
	local s = pvp.saved

	if not (s and c and c.settings) then
		return
	end

	c.settings.outlines, c.settings.lives, c.settings.ff = s.outlines, s.lives, s.ff
	pvp.saved = nil

	-- Joiners still had ol=false from pushRules until something else sent `rules` (friend saw no outlines
	-- for the rest of the session / later campaign levels).
	if c.net.session.isHost() then
		c.net.session.send({
			t = "rules",
			ff = s.ff,
			ol = s.outlines,
			lives = s.lives,
			max = c.net.session.maxPlayers,
		}, true)
	end
end

-- Maps made for PVP (ID or menu name starts with PVP_, any case) go first; the rest keep their order.
local function pvpFirst(list)
	local first, rest = {}, {}

	for _, id in ipairs(list) do
		local d = G.maps and G.maps:getData(id)
		local ok, name = pcall(function()
			return d and d:getMenuName()
		end)
		local tagged = id:lower():find("^pvp_") or (ok and type(name) == "string" and name:lower():find("^pvp_"))
		local t = tagged and first or rest

		t[#t + 1] = id
	end

	for _, id in ipairs(rest) do
		first[#first + 1] = id
	end

	return first
end

function pvp.maps()
	local fs = G.love.filesystem
	local items = fs.getDirectoryItems and fs.getDirectoryItems("maps") or {}
	local list = {}

	for _, name in ipairs(items) do
		local id = name:match("^(iv2_map.*)%.gdsmap$")

		if id and not id:find("intro") then
			list[#list + 1] = id
		end
	end

	-- Mission order: by the number in the ID (iv2_map3 before iv2_map10), then the rest of the ID.
	local function key(id)
		local num, rest = id:match("^iv2_map(%d+)(.*)$")

		return tonumber(num) or 999, rest or id
	end

	table.sort(list, function(a, b)
		local na, ra = key(a)
		local nb, rb = key(b)

		if na ~= nb then
			return na < nb
		end

		return ra < rb
	end)

	return pvpFirst(list)
end

-- Custom maps (maps.lua registerModMap/registerNew, game.getMaps): map-editor saves are maps/*.gdsmap in the save
-- folder, loaded by file name; mod and Workshop maps sit in maps.registeredModMaps, ID from the map's .lua, file
-- inside the mod's own folder (modDirectory, absolute). Campaign and DLC maps are registered without modLevel.
-- A joiner loads the host's map by ID from its own disk (co-op preload, and a snapshot re-reads the map file too),
-- so a custom map only counts when every player has the same file: ID plus size and MD5.
local CUSTOM_CAP = 256 -- custom maps a player sends, and the host accepts per player
local sigCache = {} -- path + size + modtime -> "size:md5", so each file is hashed once

local function fileSig(path, dir)
	local f, size, mod

	if dir then
		f = G.io and G.io.open((tostring(dir):gsub("[/\\]+$", "")) .. "/" .. path, "rb")

		if not f then
			return nil
		end

		size = f:seek("end")
	else
		local info = G.love.filesystem.getInfo(path)

		if not (info and info.type == "file") then
			return nil
		end

		size, mod = info.size, info.modtime
	end

	local key = tostring(dir) .. "|" .. path .. "|" .. tostring(size) .. "|" .. tostring(mod)

	if not sigCache[key] then
		local data

		if f then
			f:seek("set")
			data = f:read("*a")
		else
			data = G.love.filesystem.read(path)
		end

		local ok, hex = pcall(function()
			return G.love.data.encode("string", "hex", G.love.data.hash("md5", data))
		end)

		sigCache[key] = tostring(size) .. ":" .. (ok and hex or "?")
	end

	if f then
		f:close()
	end

	return sigCache[key]
end

-- This machine's custom maps: { id, key = "id|size:md5" }, one per ID.
function pvp.customMaps()
	local M = G.maps
	local fs = G.love.filesystem
	local out, seen = {}, {}

	local function add(id, path, dir)
		if type(id) ~= "string" or id == "" or #id > 100 or seen[id] then
			return
		end

		local ok, sig = pcall(fileSig, path, dir)

		if ok and sig then
			seen[id] = true
			out[#out + 1] = { id = id, key = id .. "|" .. sig }
		end
	end

	for _, d in ipairs(M and M.registeredModMaps or {}) do
		if type(d) == "table" and d.levelListed ~= false and type(d.realPath) == "string" then
			add(d.id, d.realPath, d.modDirectory)
		end
	end

	for _, name in ipairs(fs.getDirectoryItems and fs.getDirectoryItems("maps") or {}) do
		local id = name:match("^(.+)%.gdsmap$")
		local d = id and M and M:getData(id)

		if id and not (d and not d.modLevel) then
			add(id, "maps/" .. name)
		end
	end

	return out
end

-- Host: custom map IDs every connected player has (same ID and file), PVP_ maps first, then by ID.
function pvp.sharedCustom()
	local me = coop().net.session.myId()
	local list = {}

	for _, m in ipairs(pvp.customMaps()) do
		local all = true

		for _, n in ipairs(rosterIds()) do
			if n ~= me and not ((pvp.peerMaps or {})[n] or {})[m.key] then
				all = false

				break
			end
		end

		if all then
			list[#list + 1] = m.id
		end
	end

	table.sort(list, function(a, b)
		return a:lower() < b:lower()
	end)

	return pvpFirst(list)
end

-- Co-op's menu.dialog makes every row a button. Here a row without a function is a plain text line, and an empty
-- row ({}) is a small gap.
function pvp.dialog(title, actions)
	local c = coop()

	c.menu.close()

	local width = 320
	local okF, font = pcall(fonts.get, "pixellari22")

	for _, a in ipairs(okF and font and actions or {}) do
		if type(a[1]) == "table" then
			for _, r in ipairs(a[1]) do
				width = math.max(width, (math.ceil(_US(font:getWidth(T(r[1])))) + 20) * #a[1] + 10)
			end
		elseif a[1] then
			width = math.max(width, math.ceil(_US(font:getWidth(T(a[1])))) + 30)
		end
	end

	local frame = gui.create("Frame")

	frame:setAnimated(false)
	frame:setAlphaTarget(1)
	frame:setSize(width, 40 + 35 * #actions)
	frame:setFont("pixellari24")
	frame:setTitle(T(title))
	frame:addDepth(1000)

	local y, h = _S(35), 40

	for _, a in ipairs(actions) do
		if not a[1] then
			y, h = y + _S(12), h + 12
		elseif type(a[1]) == "table" then
			local n = #a[1]
			local bw = math.floor((width - 10 - 5 * (n - 1)) / n)

			for i, r in ipairs(a[1]) do
				local b = gui.create("CoopActionButton", frame)

				b:setPos(_S(5 + (i - 1) * (bw + 5)), y)
				b:setSize(bw, 30)
				b:setFont("pixellari22")
				b:setText(T(r[1]))
				b.coopAction = r[2]
			end
		elseif a[2] then
			local b = gui.create("CoopActionButton", frame)

			b:setPos(_S(5), y)
			b:setSize(frame.rawW - 10, 30)
			b:setFont("pixellari22")
			b:setText(T(a[1]))
			b.coopAction = a[2]
		else
			local l = gui.create("Label", frame)

			l:setFont("pixellari22")
			l:setPos(_S(10), y + _S(5))
			l:setText(T(a[1]))
		end

		if a[1] then
			y, h = y + _S(35), h + 35
		end
	end

	frame:setSize(width, h)
	frame:center()
	frameController:push(frame)
	c.menu.frame = frame
end

-- Joiners without PVP (or another version) used to play plain co-op on the same map while the host played PVP.
-- Joiners answer "pask" with their version; the map list asks when it opens.
function pvp.missing()
	local c = coop()
	local session = c.net.session
	local out = {}

	for _, n in ipairs(rosterIds()) do
		if n ~= session.myId() and (pvp.vers or {})[n] ~= VERSION then
			local v = (pvp.vers or {})[n]
			local name = session.playerName and session.playerName(n) or ("P" .. tostring(n))

			-- English templates: pvp.dialog runs T() on each row.
			out[#out + 1] = v and string.format("%s has PVP %s (you %s)", name, v, VERSION)
				or string.format("%s has no PVP mod", name)
		end
	end

	return out
end

function pvp.start(id)
	local c = coop()

	if not (c and c.net.session.isHost()) then
		return
	end

	local missing = pvp.missing()

	-- Someone may have joined since the list was drawn: a joiner without the file can't load the map.
	if #missing == 0 then
		local custom, shared = false, false

		for _, m in ipairs(pvp.customMaps()) do
			custom = custom or m.id == id
		end

		for _, s in ipairs(custom and pvp.sharedCustom() or {}) do
			shared = shared or s == id
		end

		if custom and not shared then
			missing = { "Not everyone has this map" }
		end
	end

	if #missing > 0 then
		local actions = { { "Can't start:" } }

		for _, line in ipairs(missing) do
			actions[#actions + 1] = { line }
		end

		pvp.dialog("PVP", actions)
		c.net.session.send({ t = "pask" }, true)

		return
	end

	if c.menu and c.menu.close then
		c.menu.close()
	end

	pvp.arm = true
	pvp.match = true
	pvp.phase = "wait"
	pvp.ready = {}
	pvp.waiting = nil
	pvp.roundWin = nil
	pvp.pool = nil
	pvp.flagPool, pvp.flagKeep = nil, nil
	pvp.flag, pvp.flagHold = nil, nil
	pvp.stripUntil = nil
	pvp.champion = nil
	pvp.ledger, pvp.hits = {}, {}
	pvp.board = nil
	pvp.asg = nil
	pvp.wipePurse()
	pvp.savePurse()
	pvp.fog = pvp.opts.fog
	pvp.ric = pvp.opts.ric
	pvp.hp = pvp.opts.hp
	pvp.mode = pvp.opts.mode
	pvp.gfRound = 1
	pvp.kit = pvp.mode == "gunfight" and pvp.rollAmmo(pvp.rollKit(math.random, pvp.kitPool())) or nil
	c.net.session.send({ t = "prst", fog = pvp.fog, ric = pvp.ric, hp = pvp.hp, mode = pvp.mode, kit = pvp.kit }, true)
	pvp.pushRules()

	local ls = G.loadingScreen

	if ls then
		ls.finished = false
	end

	c.log.info("pvp: loading " .. tostring(id))
	pvp.starting = true

	local ok, err = pcall(G.game.loadMap, id)

	pvp.starting = false

	if not ok then
		-- loadMap failed: clear match so campaign hooks stay vanilla.
		pvp.endMatch()
		error(err, 0)
	end
end

function pvp.onMap()
	local c = coop()

	if not c then
		return
	end

	local id = mapId()

	if pvp.asgMap and id and id ~= pvp.asgMap then
		pvp.asg, pvp.match, pvp.asgMap = nil, false, nil
	end

	if c.net.session.isHost() and pvp.arm then
		pvp.arm = false
		pvp.match = true
		pvp.ledger, pvp.hits = {}, {}
		pvp.board = nil

		local spots = pvp.captureSpots()

		pvp.asg = pvp.assign(spots, rosterIds())
		pvp.asgMap = id
		c.net.session.send({ t = "pspawn", map = id, spots = pvp.asg }, true)
		c.log.info(string.format("pvp: %d spots, %d players", #spots, #pvp.asg))
	end

	if not pvp.match and not (pvp.asgMap and id == pvp.asgMap) then
		return
	end

	pvp.match = true
	pvp.loadedAt = now()
	pvp.strip(true)
	pvp.place()
	pvp.stripUntil = now() + STRIP_FOR
	pvp.placeUntil = now() + PLACE_FOR
	pvp.pushRules()

	local me = c.players[1]

	if me then
		me.pvpArmed = nil
	end

	pvp.loadoutOpened = nil
	pvp.phase = "wait"
	pvp.ready = {}
	pvp.waiting = nil
	pvp.roundWin = nil
	pvp.countUntil = nil
	pvp.zone = nil
	pvp.released = nil
end

function pvp.endMatch()
	-- The next load (campaign) drops the fog again; see initBaseSystems in install().
	pvp.fog, pvp.ric, pvp.hp = nil, nil, nil
	pvp.mode, pvp.kit, pvp.kitSig, pvp.kitShown = nil, nil, nil, nil

	if not (pvp.match or pvp.asg or pvp.arm) then
		pvp.unguardLoadDraw()

		return
	end

	pvp.match, pvp.arm, pvp.asg, pvp.asgMap = false, false, nil, nil
	pvp.clearBlockers()
	pvp.feed = {}
	pvp.phase, pvp.zone, pvp.countUntil, pvp.nextAt, pvp.waiting, pvp.roundWin = nil, nil, nil, nil, nil, nil
	pvp.flag, pvp.flagHold, pvp.flagPool = nil, nil, nil
	pvp.stripUntil, pvp.placeUntil, pvp.loadoutOpened = nil, nil, nil
	pvp.unguardLoadDraw()
	pvp.restoreRules()
	local c = coop()

	if c then
		c.log.info("pvp: match over")
	end
end

-- Co-op's alive() is "not dead". A player can sit at 0 health in the walking state when the
-- death queue never finishes them, and the round then waits forever.
local function up(p)
	return p and not p.dead and (p.health or 0) > 0
end

-- No wide-camera "spectate": it kept rebuilding light buffers (setScale) and broke the lighting.
-- Dead players use co-op's normal spectate (camera follows a living teammate / enemy).

local textCache = {}

local function textOf(str)
	local t = textCache[str]

	if t then
		return t
	end

	local font

	pcall(function()
		font = G.fonts.get("pixellari22")
	end)
	font = font or G.love.graphics.newFont(16)

	local c = coop()

	if c and c.wideFont then
		font = c.wideFont(font, str)
	end

	t = G.love.graphics.newText(font, str)
	textCache[str] = t

	return t
end

local function nameOf(n)
	local c = coop()
	local row = c and c.net.session.roster and c.net.session.roster[n]

	return row and row.name or ("P" .. tostring(n))
end

-- Kill feed, top right: "Killer  WEAPON  Victim" in roster colours, newest at the bottom, FEED_FOR seconds each.
pvp.feed, pvp.FEED_FOR, pvp.FEED_MAX = {}, 6, 5

-- w: weapon id (pvp.weaponOf), named on this screen in its own language; wn: a name an older PVP sent instead.
function pvp.addKill(by, vic, w, wn)
	table.insert(pvp.feed, { by = by, vic = vic, w = w, wn = wn, t = now() })

	while #pvp.feed > pvp.FEED_MAX do
		table.remove(pvp.feed, 1)
	end
end

local function rgbOf(n)
	local c = coop()
	local hex = c and c.net.session.playerColor(n) or "#ffffff"
	local r, g, b = hex:match("#(%x%x)(%x%x)(%x%x)")

	return r and tonumber(r, 16) / 255 or 1, g and tonumber(g, 16) / 255 or 1, b and tonumber(b, 16) / 255 or 1
end

function pvp.drawFeed()
	local t0 = now()

	for i = #pvp.feed, 1, -1 do
		if t0 - pvp.feed[i].t > pvp.FEED_FOR then
			table.remove(pvp.feed, i)
		end
	end

	if #pvp.feed == 0 then
		return
	end

	-- Top right ("topright" zone), one label per kill, the toasts stack under them.
	local L = layoutOf()

	if not L then
		return
	end

	local k = L.small()
	local _, _, zoneW = L.rect("topright")
	local padX, padY = L.PAD_X, L.PAD_Y

	for _, e in ipairs(pvp.feed) do
		local a = math.min(1, (pvp.FEED_FOR - (t0 - e.t)) * 2)
		-- right to left: victim, weapon, killer
		local parts = {
			{ nameOf(e.vic), { rgbOf(e.vic) } },
			{ "  " .. tostring(pvp.weaponName(e.w) or e.wn or T("down")):upper() .. "  ", { 0.75, 0.75, 0.75 } },
		}

		if e.by and e.by ~= e.vic then
			parts[#parts + 1] = { nameOf(e.by), { rgbOf(e.by) } }
		end

		local wide, lh = 0, 0

		for _, p in ipairs(parts) do
			local t = L.textOf(p[1])

			wide, lh = wide + t:getWidth(), math.max(lh, t:getHeight())
		end

		-- A long line (long names plus "MOTION MINE") shrinks to the zone instead of running across the screen.
		local kk = math.min(k, (zoneW - padX * 2 * k) / math.max(1, wide))
		local pw, ph = wide * kk + padX * 2 * kk, lh * kk + padY * 2 * kk

		L.add("topright", ph, 10, function(x, y, w)
			local bx = x + w - pw
			local tx = bx + pw - padX * kk

			L.panel(bx, y, pw, ph, a, "stripe")

			for _, p in ipairs(parts) do
				tx = tx - L.textOf(p[1]):getWidth() * kk
				L.text(p[1], tx, y + padY * kk, kk, p[2], a)
			end
		end)
	end
end

function pvp.drawBoard()
	pvp.showing = false

	if not pvp.match or not game.worldObject then
		return
	end

	local c = coop()
	local all = c.players.api.all()

	if #all < 2 then
		return
	end

	local living = 0

	for _, p in ipairs(all) do
		if up(p) then
			living = living + 1
		end
	end

	-- Last player standing ends it. Waiting for that player to die too left a 3-player
	-- round open after the other two were already out. A taken flag ends it with players still up.
	if living >= 2 and not pvp.scored then
		return
	end

	pvp.showing = true

	local rows = {}

	for n, e in pairs(c.net.session.roster or {}) do
		local dealt, taken = 0, 0

		for key, amt in pairs(pvp.ledger) do
			local by, vic = key:match("^(%d+):(%d+)$")

			if tonumber(by) == n then
				dealt = dealt + amt
			end

			if tonumber(vic) == n then
				taken = taken + amt
			end
		end

		rows[#rows + 1] = { n = n, name = e.name or ("P" .. tostring(n)), dealt = dealt, taken = taken }
	end

	table.sort(rows, function(a, b)
		return a.n < b.n
	end)

	if #rows == 0 then
		return
	end

	local lines, more = {}, #rows - BOARD_ROWS

	lines[#lines + 1] = T("Round over")

	-- Too many to list: the best BOARD_ROWS (wins, then damage dealt), the rest as "+N more".
	if more > 0 then
		table.sort(rows, function(a, b)
			local wa, wb = pvp.entry(a.n).wins or 0, pvp.entry(b.n).wins or 0

			if wa ~= wb then
				return wa > wb
			end

			return a.dealt > b.dealt or (a.dealt == b.dealt and a.n < b.n)
		end)
		for i = #rows, BOARD_ROWS + 1, -1 do
			rows[i] = nil
		end
	end

	for _, row in ipairs(rows) do
		local e = pvp.entry(row.n)

		if pvp.gunfight() then
			lines[#lines + 1] = T("%s    dealt %d    taken %d    wins %d", row.name, math.floor(row.dealt + 0.5),
				math.floor(row.taken + 0.5), e.wins)
		else
			lines[#lines + 1] = T("%s    dealt %d    taken %d    wins %d    $%d", row.name, math.floor(row.dealt + 0.5),
				math.floor(row.taken + 0.5), e.wins, e.money)
		end
	end

	if more > 0 then
		lines[#lines + 1] = T("+%d more", more)
	end

	-- Last row of the centre stack, under the winner line.
	local L = layoutOf()

	if not L then
		return
	end

	local k = L.small()
	local _, _, zoneW = L.rect("centre")
	local pad, gap = 8 * k, 3 * k
	local w, lh = 0, 0

	for _, line in ipairs(lines) do
		local t = L.textOf(line)

		w, lh = math.max(w, t:getWidth()), math.max(lh, t:getHeight())
	end

	-- Wide rows (four names with money) shrink to the zone.
	k = math.min(k, (zoneW - pad * 2) / math.max(1, w))

	local pw, ph = w * k + pad * 2, #lines * lh * k + (#lines - 1) * gap + pad * 2

	L.add("centre", ph, 50, function(x, y, zw)
		local bx = x + (zw - pw) / 2
		local ty = y + pad

		L.panel(bx, y, pw, ph, 1, "ticks")

		for i, line in ipairs(lines) do
			L.text(line, bx + pad, ty, k, i == 1 and "accent" or "white")
			ty = ty + lh * k + gap
		end
	end)
end

local CARD_W = 420 -- the right-edge cards (kit, damage report), before scaling

-- Round result in the middle of the screen (the board's one line was easy to miss).
function pvp.drawWinner()
	if not (pvp.showing and pvp.roundWin) then
		return
	end

	-- The match win is the big moment (large, gold); a round win happens every round (smaller, white).
	local text
	local big = pvp.champion ~= nil

	if big then
		text = T("%s WINS THE MATCH!", nameOf(pvp.champion))
	elseif pvp.roundWin > 0 then
		text = T("%s wins the round", nameOf(pvp.roundWin))
	else
		text = T("Draw")
	end

	-- Centre stack, above the round board; the card sits in its own zone on the right now.
	local L = layoutOf()

	if not L then
		return
	end

	local k = L.k() + (big and 1 or 0)
	local _, _, zoneW = L.rect("centre")

	L.add("centre", L.labelHeight(text, k, zoneW), 40, function(x, y, w)
		L.label(text, x, y, w, k, big and "gold" or "white", "centre", 1, "ticks")
	end)
end

function pvp.drawCount()
	local text

	if pvp.phase == "count" and pvp.countUntil then
		local left = math.ceil(pvp.countUntil - now())

		text = left >= 1 and tostring(left)
	elseif pvp.nextAt then
		local left = math.ceil(pvp.nextAt - now())

		text = left >= 1 and T("Next round in %d", left)
	elseif pvp.phase == "kits" and pvp.waiting and #pvp.waiting > 0 and (pvp.ready or {})[coop().net.session.myId()] then
		local names = {}

		for _, n in ipairs(pvp.waiting) do
			names[#names + 1] = nameOf(n)
		end

		local who = #names == 1 and names[1]
			or (table.concat(names, ", ", 1, #names - 1) .. T(" and ") .. names[#names])

		text = #names == 1 and T("%s is still picking their loadout...", who)
			or T("%s are still picking their loadout...", who)
	end

	if not text then
		return
	end

	local L = layoutOf()

	if not L then
		return
	end

	local k = L.k()
	local _, _, zoneW = L.rect("centre")

	L.add("centre", L.labelHeight(text, k, zoneW), 30, function(x, y, w)
		L.label(text, x, y, w, k, "accent", "centre", 1, "ticks")
	end)
end

-- A card on the right edge, COD style: a title, then rows { label, name, sub, art, icon, right }. label is the small
-- grey line, art a picture above the name ({ img, quad, w, h }), icon the same shape but one line high at the right
-- end of the name line, sub a dim line under it, right a right-aligned value.
-- The loadout preview uses it; a "damage taken" report can reuse it later (name = attacker, art = gun,
-- right = "100 // 1").
local ART_H = 80

-- A quad by name from the game's atlases, as card art.
local function quadArt(name)
	local q = name and G.quadLoader:getQuadStructure(name)

	return q and { img = q.texture, quad = q.quad, w = q.w, h = q.h }
end

-- The gun as the loadout menu shows it, with the attachments it has now. Without any, its idle sprite: the same cyan
-- base the render draws on. The game's render (iconBufferData, weapon.lua
-- _prepareWeaponIcon) was only built when the gun was added, before giveKit put the mods on, or queued for a later
-- frame (iconBuilder): the card showed the bare gun or last round's build. Rebuilt here, in a draw, whenever the
-- gun's mod list differs from the last build, then cut to the pixels it uses (the buffer has empty margins, which
-- made a rifle come out smaller than a pistol). Plain icon when no attachment shows on the render.
local function gunArt(w)
	local ids = {}

	for _, m in ipairs(w.mods or {}) do
		ids[#ids + 1] = m.getID and m:getID() or tostring(m)
	end

	local sig = table.concat(ids, ",")

	if w.pvpArtSig ~= sig then
		local g = G.love.graphics

		w.pvpArtSig, w.pvpArt = sig, nil
		g.push("all")

		local ok = pcall(w._prepareWeaponIcon, w)

		g.pop()

		local d = w.iconBufferData

		if ok and d and d.buffer and d.active then
			local qx, qy, qw, qh = d.active:getViewport()
			local okD, data = pcall(d.buffer.newImageData, d.buffer, 1, 1, qx, qy, qw, qh)
			local x0, y0, x1, y1 = qw, qh, -1, -1

			for y = 0, okD and qh - 1 or -1 do
				for x = 0, qw - 1 do
					local _, _, _, a = data:getPixel(x, y)

					if a > 0 then
						x0, y0, x1, y1 = math.min(x0, x), math.min(y0, y), math.max(x1, x), math.max(y1, y)
					end
				end
			end

			if okD then
				data:release()
			end

			if x1 < x0 then
				x0, y0, x1, y1 = 0, 0, qw - 1, qh - 1
			end

			local bw, bh = d.buffer:getDimensions()

			w.pvpArt = { img = d.buffer, quad = g.newQuad(qx + x0, qy + y0, x1 - x0 + 1, y1 - y0 + 1, bw, bh),
				w = x1 - x0 + 1, h = y1 - y0 + 1 }
		end
	end

	-- The game frees the buffer when the gun is removed (weapon.remove -> releaseWeaponIcon).
	if w.pvpArt and w.iconBufferData and w.iconBufferData.buffer == w.pvpArt.img then
		return w.pvpArt
	end

	return quadArt(w.uiIconIdle) or quadArt(w.uiIcon)
end

-- Text wider than room is squeezed, never cut or spilled past the card.
local function fitText(g, str, x, y, room, r, gr, b, a)
	local t = textOf(str)
	local s = math.min(1, room / math.max(1, t:getWidth()))

	g.setColorRaw(r, gr, b, a)
	g.draw(t, x, y, 0, s, 1)

	return t:getHeight()
end

-- "32, 32, 36, ..." cut at a comma to fit room, instead of squeezed unreadable.
local function fitList(str, room)
	if textOf(str):getWidth() <= room then
		return str
	end

	local parts = {}

	for p in str:gmatch("[^,]+") do
		parts[#parts + 1] = p
	end

	while #parts > 1 do
		parts[#parts] = nil

		local s = table.concat(parts, ",") .. ", ..."

		if textOf(s):getWidth() <= room then
			return s
		end
	end

	return str
end

-- A card on the right edge. rows: { head } a section bar like the title, or { label, name, sub, art, icon, right,
-- color, dim }: label (grey) over the art, then the name line (icon and right-hand text at its end), then sub.
function pvp.drawCard(title, rows, titleIcon)
	local L = layoutOf()

	if not L then
		return
	end

	local g = G.love.graphics
	local _, sh = g.getDimensions()
	local w, pad, lh = CARD_W, 12, textOf("Ag"):getHeight()
	local bar = lh + pad * 2 - 4
	local heights, total = {}, bar + 4

	for i, r in ipairs(rows) do
		heights[i] = r.head and bar
			or pad * 2 + lh * ((r.label and 1 or 0) + 1 + (r.sub and 1 or 0)) + (r.art and ART_H + 6 or 0)
		total = total + heights[i] + 4
	end

	total = total - 4

	-- The corner brackets sit 6 px outside the card: 12 extra each way.
	local kBase = math.max(0.75, sh / 1080)
	local pr, pg, pb = L.color("panel")

	-- Right edge under the kill feed ("card" zone); a card taller than the room left shrinks to it.
	L.add("card", (total + 12) * kBase, 10, function(zx, zy, zw, zh)
		local k = math.min(kBase, zh / (total + 12), zw / (w + 12))

		g.translate(math.floor(zx + zw - (w + 6) * k), math.floor(zy + 6 * k))
		g.scale(k, k)

		local function drawBar(y, text)
			g.setColorRaw(pr, pg, pb, 0.95)
			g.rectangle("fill", 0, y, w, bar)
			fitText(g, text, pad, y + pad - 2, w - pad * 2, 1, 1, 1, 1)
		end

		drawBar(0, title)

		-- titleIcon: e.g. the vest you wore, top right of the damage card.
		if titleIcon then
			local s = (lh * 1.2) / titleIcon.h

			g.setColorRaw(1, 1, 1, 1)
			g.draw(titleIcon.img, titleIcon.quad, w - pad - titleIcon.w * s, (bar - titleIcon.h * s) / 2, 0, s, s)
		end

		local y = bar + 4

		for i, r in ipairs(rows) do
			if r.head then
				drawBar(y, r.head)
			else
				local rt = r.right and textOf(r.right)
				local room = w - pad * 2 - (rt and rt:getWidth() + pad or 0)
				local ty = y + pad

				-- Near-opaque: at 0.72 a bright floor behind part of the card read as the row ending there.
				g.setColorRaw(pr * 0.5, pg * 0.5, pb * 0.5, 0.9)
				g.rectangle("fill", 0, y, w, heights[i])

				if r.label then
					ty = ty + fitText(g, r.label, pad, ty, room, 0.6, 0.6, 0.6, 1)
				end

				if r.art then
					local a = r.art
					-- Whole-number scale keeps the pixel art sharp; a gun too wide for the card shrinks to fit.
					local s = math.min((w - pad * 2) / a.w, ART_H / a.h)

					s = s >= 1 and math.min(3, math.floor(s)) or s
					g.setColorRaw(1, 1, 1, 1)
					g.draw(a.img, a.quad, math.floor(pad + (w - pad * 2 - a.w * s) / 2), math.floor(ty + (ART_H - a.h * s) / 2), 0, s, s)
					ty = ty + ART_H + 6
				end

				-- A small icon one text line high at the end of the name line; the name never runs under it.
				local nameRoom = room

				if r.icon then
					local ic = r.icon
					local s = math.min(lh / ic.h, 96 / ic.w)

					nameRoom = room - ic.w * s - pad
					g.setColorRaw(1, 1, 1, 1)
					g.draw(ic.img, ic.quad, pad + room - ic.w * s, ty + (lh - ic.h * s) / 2, 0, s, s)
				end

				if rt then
					g.setColorRaw(1, 1, 1, 1)
					g.draw(rt, w - pad - rt:getWidth(), ty)
				end

				local cr, cg, cb = 1, 1, 1

				if r.color then
					cr, cg, cb = r.color[1], r.color[2], r.color[3]
				elseif r.dim then
					cr, cg, cb = 0.6, 0.6, 0.6
				end

				ty = ty + fitText(g, r.name or "", pad, ty, nameRoom, cr, cg, cb, 1)

				if r.sub then
					fitText(g, fitList(r.sub, w - pad * 2), pad, ty, w - pad * 2, 0.62, 0.8, 0.45, 1)
				end
			end

			y = y + heights[i] + 4
		end

		-- Corner brackets 6 px outside the whole card: an L of two 18x3 bars at each corner.
		local o, len, th, bottom = 6, 18, 3, y - 4

		g.setColorRaw(1, 1, 1, 0.9)

		for _, cx in ipairs({ -o, w + o }) do
			for _, cy in ipairs({ -o, bottom + o }) do
				local dx, dy = cx < 0 and 0 or -len, cy < 0 and 0 or -len

				g.rectangle("fill", cx + dx, cy - (cy < 0 and 0 or th), len, th)
				g.rectangle("fill", cx - (cx < 0 and 0 or th), cy + dy, th, len)
			end
		end
	end)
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

-- Damage report rows for player `me` this round: DAMAGE TAKEN (the card's title) then DAMAGE DONE, one row per
-- opponent and weapon: "damage // hits", the single hits under it. Every hit is one the victim's screen applied
-- (pvp.hits, from pdmg), so both players' cards show the same numbers.
local REPORT_ROWS = 3 -- per section; the rest fold into "+N more"

function pvp.damageRows(me)
	local sections = { {}, {} }
	local index = {}

	for _, h in ipairs(pvp.hits) do
		local s, other = nil, nil

		if h.vic == me then
			s, other = 1, h.by
		elseif h.by == me then
			s, other = 2, h.vic
		end

		if s then
			local key = s .. "|" .. tostring(other) .. "|" .. tostring(h.w)
			local g = index[key]

			if not g then
				g = { other = other, w = h.w, total = 0, hits = {} }
				index[key] = g
				table.insert(sections[s], g)
			end

			local a = math.floor(h.amt + 0.5)

			g.total = g.total + a
			g.hits[#g.hits + 1] = tostring(a)
		end
	end

	local rows = {}

	for s, list in ipairs(sections) do
		if s == 2 then
			rows[#rows + 1] = { head = T("DAMAGE DONE") }
		end

		table.sort(list, function(a, b)
			return a.total > b.total
		end)

		for i, g in ipairs(list) do
			if i > REPORT_ROWS then
				rows[#rows + 1] = { name = T("+%d more", #list - REPORT_ROWS), dim = true }

				break
			end

			local wc = type(g.w) == "string" and weapons.registeredByID[g.w]
			local icon = wc and quadArt(wc.uiIcon)
			local name = g.other and nameOf(g.other) or pvp.weaponName(g.w) or "?"

			-- No picture (melee, fire): the weapon by name. The zone is its own name.
			if not icon and g.other and pvp.weaponName(g.w) then
				name = name .. "  -  " .. pvp.weaponName(g.w)
			end

			rows[#rows + 1] = { name = name, color = g.other and { rgbOf(g.other) } or nil, icon = icon,
				right = string.format("%d // %d", g.total, #g.hits), sub = table.concat(g.hits, ", ") }
		end

		if #list == 0 then
			rows[#rows + 1] = { name = T("None"), dim = true }
		end
	end

	return rows
end

-- While you're dead this round and at the round's end (next to the round board), until the next round starts.
function pvp.damageCardUp()
	local c = coop()
	local me = c and c.players[1]

	return pvp.match and me and game.worldObject and (pvp.showing or me.dead) and not pvp.kitCardUp()
end

function pvp.drawDamage()
	local c = coop()

	if not pvp.damageCardUp() then
		return
	end

	-- The vest this player wore this round (a dead player's copy may have dropped it: then the kit's).
	local p = c.players[1]
	local vest = p and p.armor and p.armor.hudIcon
	local kitVest = pvp.gunfight() and pvp.kitShown and pvp.kitShown.armor
	local ad = kitVest and G.armor.registeredByID[kitVest]

	pvp.drawCard(T("DAMAGE TAKEN"), pvp.damageRows(c.net.session.myId()), quadArt(vest or (ad and ad.hudIcon)))
end

function pvp.armPlayer()
	local c = coop()
	local p = c and c.players[1]

	-- Our own clock: game.levelTime stays at 0.5 on some maps in a match (Warehouse Complex), so nobody got the
	-- starter pistol there.
	if not (p and pvp.match) or p.dead or p.pvpArmed or now() - (pvp.loadedAt or 0) < 2 then
		return
	end

	local function count()
		local weps = p.getWeapons and p:getWeapons()

		return weps and #weps or 0
	end

	if count() > 0 then
		p.pvpArmed = true

		return
	end

	-- Only the starter. The map's own start kit (cfg:giveLoadout) put a Mini Uzi in hand on some maps.
	pvp.giveGun(p, STARTER)

	local e = pvp.entry(c.net.session.myId())

	for id in pairs(e.guns or {}) do
		pvp.giveGun(p, id)
	end

	p.pvpArmed = true
	c.log.info("pvp: weapons " .. tostring(count()))
end

-- Health can hit 0 while the actor stays in the walking state (the death queue never
-- finishes them). Co-op then still counts them as alive, so a 3-player round never ends.
function pvp.finishDowns()
	local c = coop()

	if not c then
		return
	end

	local sp = c.net and c.net.players

	for _, p in ipairs(c.players.api.all()) do
		if (p.health or 0) > 0 then
			p.pvpDownTried = nil
		elseif not p.dead and p.health and p.health <= 0 and p._die and not p.pvpDownTried then
			p.pvpDownTried = true

			-- The gun in their hands hits the floor. Co-op does it in _die below (sp.deathDrop: lives are 0 in a
			-- match, so every down is final), with its mag, mods and an ammo box. Only an older co-op without
			-- that drops here. Only this machine's own player drops; a copy's drop is deleted by co-op.
			if not (sp and sp.deathDrop) and p == c.players[1] and p.weapon and p.dropWeapon then
				pcall(p.dropWeapon, p, p.weapon)
			end

			local was = sp and sp.applying

			if sp then
				sp.applying = true
			end

			local ok, err = pcall(p._die, p, {})

			if sp then
				sp.applying = was
			end

			if not ok then
				c.log.info("pvp: down failed " .. tostring(err))
			elseif p.dead then
				c.log.info("pvp: down")
			else
				c.log.info("pvp: still up at 0 hp")
			end
		end
	end
end

-- Players block each other in a match. Co-op keeps all players in one negative collision group (players.lua,
-- noPlayerCollision, every frame), and the other players on this screen are copies driven by their owner's input
-- plus a pull toward the reported spot. Real copy-vs-player contacts would let a copy shove this player and get
-- shoved and pulled back (jitter). Instead each live copy gets a kinematic circle at its spot that only this
-- screen's player collides with (playerActor.shouldCollide in install() turns the contact off for copies): Box2D
-- stops you there and nothing moves the copy. Every screen does this for its own player.
-- Category "invisible wall" (in the player's mask; bullets, knives and the mod's wall checks ignore it), mask
-- "player", group -22: not co-op's -21, so players still meet it by category/mask; blockers never meet each other.
local BLOCK_GROUP = -22
-- Copy states whose position follows the owner (co-op sync_players FOLLOW); vents, closets and climbs place it.
local BLOCK_STATES = { player_main_state = true, player_prone = true, player_carrying_body = true, player_grabbing_body = true }
pvp.blockers = {} -- copy -> { body = stand-in, ph = the physics world it lives in }

function pvp.clearBlockers()
	for p, b in pairs(pvp.blockers) do
		if not b.body:isDestroyed() then
			pcall(b.body.destroy, b.body)
		end

		pvp.blockers[p] = nil
	end
end

-- ponytail: off until pvp_collide_knife.py passes (0.1.21 test: the host never got closer than 139 to the joiner).
pvp.COLLIDE = false

function pvp.syncBlockers()
	local c = coop()
	local ph = game.worldObject and game.worldObject:getPhysics()

	if not (pvp.COLLIDE and c and ph) then
		return pvp.clearBlockers()
	end

	local live = {}

	for _, p in ipairs(c.players.api.remotes()) do
		local body = p.body

		if body and not body:isDestroyed() and not p.dead and BLOCK_STATES[p.state and p.state.id] then
			live[p] = true

			local b = pvp.blockers[p]

			if b and (b.ph ~= ph or b.body:isDestroyed()) then
				pcall(b.body.destroy, b.body)
				b = nil
			end

			if not b then
				local shape = p.fixture and p.fixture:getShape()
				local r = shape and shape.getRadius and shape:getRadius() or BODY - 3
				local lp = G.love.physics
				local nb = lp.newBody(ph, body:getX(), body:getY(), "kinematic")

				lp.newFixture(nb, lp.newCircleShape(r), 1):setFilterData(world.PHYS_CATEGORIES.INVISIBLEWALL, world.PHYS_CATEGORIES.PLAYER, BLOCK_GROUP)
				b = { body = nb, ph = ph }
				pvp.blockers[p] = b
			end

			b.body:setPosition(body:getX(), body:getY())
		end
	end

	for p, b in pairs(pvp.blockers) do
		if not live[p] then
			if not b.body:isDestroyed() then
				pcall(b.body.destroy, b.body)
			end

			pvp.blockers[p] = nil
		end
	end
end

function pvp.knifeContacts(c)
	if not pvp.flying then
		return
	end

	local t = now()

	for k, since in pairs(pvp.flying) do
		if since == true then
			since = t
			pvp.flying[k] = t
		end

		if k.collided or k.REMOVED or not k.z or k.z <= 0 or t - since > 3 then
			pvp.flying[k] = nil
		elseif not k.body then
			-- Not physical (yet): onCollide indexes self.body ("knife hits player: 'body' a nil value").
			if not pvp.knifeNoBodyLogged then
				pvp.knifeNoBodyLogged = true
				c.log.info("pvp: tracked knife has no body yet (z " .. tostring(k.z) .. ", id " .. tostring(k.getID and k:getID()) .. ")")
			end
		else
			for _, p in ipairs(c.players.api.all()) do
				local r = (p.hitboxW or 38) * 0.5 + 6
				local fx = p.fixture or (p.getFixture and p:getFixture())

				if p ~= k.thrower and not p.dead and fx and (p.x - k.x) ^ 2 + (p.y - k.y) ^ 2 <= r * r then
					pvp.flying[k] = nil
					c.log.guard("knife hits player", k.onCollide, k, fx)

					break
				end
			end
		end
	end
end

function pvp.tick()
	local c = coop()

	if not (c and pvp.match) then
		return
	end

	local me = c.players[1]
	local t = now()

	pvp.knifeContacts(c)

	-- Ghost-kill trace: a player seen dead on this screen and alive again in the same round (a kill the victim's own
	-- machine didn't agree with). Round resets bring everyone back with full health, so only a live round counts.
	for _, p in ipairs(c.players.api.all()) do
		if p.dead then
			p.pvpSeenDead = true
		elseif p.pvpSeenDead then
			p.pvpSeenDead = nil

			if pvp.phase == "live" then
				c.log.info(string.format("pvp: P%s alive again mid-round (hp %.0f)", tostring(c.players.api.netId(p)), p.health or -1))
			end
		end
	end

	if me and not me.dead then
		local h = pvp.hist

		h[#h + 1] = { t = t, x = me.x, y = me.y }

		local cut = t - (LEAD_MAX + 0.1)

		while h[1] and h[1].t < cut do
			table.remove(h, 1)
		end
	end

	-- All round: a script can spawn NPCs or lock a door at any time. Items only right after the (re)load.
	-- stripUntil is set once the map is in and the spawn spots are taken (they come from the NPCs).
	if pvp.stripUntil and t - (pvp.strippedAt or 0) > 0.5 then
		pvp.strippedAt = t
		pvp.strip(pvp.stripUntil and t < pvp.stripUntil, true)
	end

	pvp.place()
	pvp.hookMoney()
	pvp.hookShop()
	pvp.guardLoadDraw()
	pvp.finishDowns()
	pvp.syncBlockers()
	pvp.checkRound()

	-- Nobody moves until every connected player is in the level, the loadout is closed, and the countdown ends.
	if pvp.phase ~= "count" and pvp.phase ~= "live" and pvp.everyoneHere() then
		pvp.phase = "kits"
	end

	-- Gunfight: co-op's "new player" loadout screen never opens (that's the shop's way in), and a player who spawns
	-- mid-round (joined late, or respawned by co-op) gets the round's kit right away.
	if pvp.gunfight() then
		local sp = c.net.players
		local lsm = G.loadoutSelectionMenu

		if sp then
			sp.menuPending = nil
		end

		if pvp.phase == "live" and pvp.kit and me and not me.dead and not me.pvpKit and pvp.loadingClear() then
			if lsm and lsm.loadoutMenuOpen and lsm.cancel then
				pcall(lsm.cancel, lsm)
			end

			pvp.giveKit(me, pvp.kit)
			me.pvpKit = true
			pvp.sendLoadout(me)
			c.log.info("pvp: mid-round kit")
		end
	end

	if pvp.phase == "kits" then
		pvp.openLoadout()
	elseif pvp.phase == "count" and pvp.countUntil and t >= pvp.countUntil then
		pvp.phase = "live"
		pvp.liveAt = now()
		pvp.released = nil
		pvp.ensureStarter(me)
		-- Everyone has reset and has their copies now: the kit sent at takeKit can land before the other side's reset
		-- (which then put back the saved loadout), so the host showed up without a gun there (playtest 2026-10-29).
		pvp.sendLoadout(me)
	end

	pvp.holdStill()
	pvp.zoneTick(me, t)
	pvp.flagTick(t)

	-- Co-op drops a joiner 32 units from whoever it copied. For the first seconds, put anyone that far off their spot back.
	-- Not once the round is live: Gunfight goes live ~4 s after the reset, and players kept being pulled back to their
	-- spawn until PLACE_FOR ran out (playtest 2026-10-29).
	if pvp.placeUntil and t < pvp.placeUntil and pvp.phase ~= "live" then
		for _, s in ipairs(pvp.asg or {}) do
			local p = c.players.api.actorFor(s.n)

			if p and (p.x - s.x) ^ 2 + (p.y - s.y) ^ 2 > 48 * 48 then
				p.pvpSpot = nil
			end
		end

		pvp.place()
	end

	if pvp.resetAt and t >= pvp.resetAt and c.net.session.isHost() and game.worldObject and game.worldObject.beginReset then
		pvp.resetAt = nil
		pvp.reroll = true
		pcall(game.worldObject.beginReset, game.worldObject)
	end
end

function pvp.report()
	local c = coop()
	local w = game.worldObject
	local lines = {}
	local function add(s)
		lines[#lines + 1] = s
	end

	add("ver=" .. VERSION)
	add("match=" .. tostring(pvp.match))
	add("mode=" .. tostring(pvp.mode))
	add("map=" .. tostring(mapId()))
	add("npcs=" .. tostring(w and w.getNPCs and #w:getNPCs() or -1))

	local locked = 0

	for _, o in ipairs(w and w.objects or {}) do
		if DOOR[o.class] and o.locked then
			locked = locked + 1
		end
	end

	add("locked=" .. locked)
	add("scale=" .. tostring(camera and camera.scaleX))

	if pvp.asg then
		for _, s in ipairs(pvp.asg) do
			local p = c and c.players.api.actorFor(s.n)
			local px, py = p and p.x or -1, p and p.y or -1

			add(string.format("spot p%d -> %d,%d at %d,%d dead=%s", s.n, s.x, s.y, px, py, tostring(p and p.dead)))
		end
	end

	for key, amt in pairs(pvp.ledger) do
		add("dmg " .. key .. " " .. tostring(math.floor(amt + 0.5)))
	end

	local me = c and c.players[1]

	add(string.format("me hp=%s weapons=%s outlines=%s", tostring(me and me.health), tostring(me and me.weapons and #me.weapons),
		tostring(c and c.rules and c.rules.outlines)))

	local miss = { dmg = 100, ox = (me and me.x or 0) + 600, oy = me and me.y or 0, ax = (me and me.x or 0) + 900, ay = me and me.y or 0 }

	add("chipAgree=" .. tostring(me and pvp.agree(miss)))
	local pid = c and c.agent and c.agent.pid or 0

	G.love.filesystem.write("pvp_state_" .. tostring(pid) .. ".txt", table.concat(lines, "\n"))
end

local function attackerId(attacker)
	local c = coop()
	local api = c and c.players and c.players.api

	if not api then
		return nil
	end

	if api.isCoopPlayer(attacker) then
		return api.netId(attacker)
	end

	if type(attacker) ~= "table" then
		return nil
	end

	if api.isCoopPlayer(attacker.owner) then
		return api.netId(attacker.owner)
	end

	if api.isCoopPlayer(attacker.thrower) then
		return api.netId(attacker.thrower)
	end
end

local function purseKey(n)
	local c = coop()
	local sid = c and c.net.session.playerKey(n)

	if sid and sid ~= "" then
		return tostring(sid)
	end

	return "slot" .. tostring(n)
end

function pvp.wipePurse()
	pvp.purse = {}
	pvp.scored = nil
	pvp.didReset = false
end

function pvp.loadPurse()
	if pvp.purse then
		return
	end

	pvp.purse = {}

	local ok, data = pcall(G.love.filesystem.read, "pvp_purse.txt")

	if not (ok and type(data) == "string") then
		return
	end

	for line in data:gmatch("[^\n]+") do
		local sid, money, wins, round, guns = line:match("^(%S+) (%d+) (%d+) (%d+) ?(.*)$")

		if sid then
			local owned = {}

			for id in tostring(guns or ""):gmatch("[^,]+") do
				owned[id] = true
			end

			pvp.purse[sid] = { money = tonumber(money), wins = tonumber(wins), round = tonumber(round), guns = owned }
		end
	end
end

function pvp.savePurse()
	local c = coop()

	if not (c and c.net.session.isHost()) then
		return
	end

	local lines = {}

	for sid, e in pairs(pvp.purse or {}) do
		local guns = {}

		for id in pairs(e.guns or {}) do
			guns[#guns + 1] = id
		end

		table.sort(guns)
		lines[#lines + 1] = string.format("%s %d %d %d %s", sid, e.money or 0, e.wins or 0, e.round or 1, table.concat(guns, ","))
	end

	table.sort(lines)
	pcall(G.love.filesystem.write, "pvp_purse.txt", table.concat(lines, "\n"))
end

function pvp.entry(n)
	pvp.loadPurse()

	local key = purseKey(n)
	local e = pvp.purse[key]

	if not e then
		e = { money = START_MONEY, wins = 0, round = 1, guns = {} }
		pvp.purse[key] = e
	end

	e.guns = e.guns or {}

	-- Old purses (pvp_purse.txt, prnd rows) can still list a gun that's out of PVP now (the EMPs).
	for id in pairs(NO_BUY) do
		e.guns[id] = nil
	end

	-- Always free: the starter pistol and its crappy ammo. Everything else is paid.
	e.guns[STARTER] = true
	e.guns["ammo:" .. STARTER_AMMO] = true

	return e
end

-- After round r ends, everyone is paid 500 + 250*r (750, 1000, 1250, ...). Round 1 starts on 1000.
-- A kill pays nothing. Five wins is announced here and the purse resets when the next round starts.
function pvp.scoreRound(winN)
	if pvp.scored then
		return
	end

	pvp.scored = true
	pvp.didReset = false
	pvp.loadPurse()

	local c = coop()
	local ids = rosterIds()
	local round = pvp.entry(ids[1]).round or 1
	local pay = 500 + 250 * round

	winN = tonumber(winN)

	for _, n in ipairs(ids) do
		local e = pvp.entry(n)

		e.money = (e.money or 0) + pay
		e.round = round + 1

		if n == winN then
			e.wins = (e.wins or 0) + 1
		end
	end

	for _, n in ipairs(ids) do
		if (pvp.entry(n).wins or 0) >= WINS then
			pvp.champion = n
		end
	end

	-- The purse stays through the win screen. It goes back to round 1 when the next round starts.
	if c then
		c.log.info(string.format("pvp: round %d paid %d champion=%s", round, pay, tostring(pvp.champion)))
	end

	pvp.savePurse()
end

function pvp.livingCount()
	local c = coop()
	local n, who = 0, nil

	for _, p in ipairs(c and c.players.api.all() or {}) do
		if up(p) then
			n = n + 1
			who = p
		end
	end

	return n, who
end

function pvp.checkRound()
	local c = coop()

	-- A moment after the countdown released everyone. This waited for game.levelTime >= 4, which stays at 0.5
	-- on some maps in a match (Warehouse Complex): the round was never scored and no winner was shown.
	if not (c and pvp.match and pvp.phase == "live") or pvp.scored or now() - (pvp.liveAt or 0) < 1 then
		return
	end

	if #c.players.api.all() < 2 then
		return
	end

	local n, who = pvp.livingCount()

	if n >= 2 then
		return
	end

	if not c.net.session.isHost() then
		return
	end

	pvp.endRound(who and c.players.api.netId(who) or 0)
end

-- Host: the round goes to `win` (0 = draw); everyone hears it in "prnd".
function pvp.endRound(win)
	local c = coop()

	pvp.roundWin = win
	pvp.scoredAt = now()
	pvp.scoreRound(win)

	local rows = {}

	for _, n in ipairs(rosterIds()) do
		local e = pvp.entry(n)
		local guns = {}

		for id in pairs(e.guns or {}) do
			guns[#guns + 1] = id
		end

		table.sort(guns)
		rows[#rows + 1] = { n = n, money = e.money, wins = e.wins, round = e.round, guns = table.concat(guns, ",") }
	end

	-- Gunfight: a new kit on rounds 1, 3, 5, ... A match win starts the count over at round 1 (wipeIfWon).
	if pvp.mode == "gunfight" then
		pvp.gfRound = pvp.champion and 1 or (pvp.gfRound or 1) + 1

		if pvp.gfRound % 2 == 1 then
			pvp.kit = pvp.rollAmmo(pvp.rollKit(math.random, pvp.kitPool()))
			pvp.flagKeep = nil
		end
	end

	c.net.session.send({ t = "prnd", win = win, reset = pvp.didReset and true or nil, rows = rows, next = NEXT_ROUND,
		kit = pvp.kit }, true)
	pvp.resetAt = now() + NEXT_ROUND
	pvp.nextAt = pvp.resetAt
end

function pvp.priceOf(id)
	local data = weapons.registeredByID[id]
	local p

	if PRICE[id] then
		p = PRICE[id]
	else
		-- The price field, not getPrice: a gun that inherits from another (g36c from ar15, saiga12k from ak47)
		-- found its parent's patched getPrice and charged the parent's PVP price.
		p = data and tonumber(data.price) or 0
		p = p > 0 and p or FALLBACK_PRICE
	end

	-- Every primary is $500 more than the base PVP/campaign price (0.1.12).
	if data and weapons.TYPES and data.type == weapons.TYPES.PRIMARY then
		p = p + 500
	end

	return p
end

-- The loadout menu asks the campaign playthrough. During a match those answers are this player's purse.
function pvp.hookMoney()
	local pt = G.game and G.game.playthrough

	if not pt or pt.pvpMoney then
		return
	end

	pt.pvpMoney = true

	local origBuy = pt.buyWeapon
	local origGet = pt.getMoney

	function pt.buyWeapon(self, w)
		if not pvp.match then
			return origBuy(self, w)
		end

		local id = w and w.getID and w:getID()

		if id then
			pvp.unlock(id)
		end

		local ev = self.EVENTS and self.EVENTS.MONEY_CHANGED

		if ev and G.events and G.events.fire then
			pcall(G.events.fire, G.events, ev, 0)
		end
	end

	local origUnlocked = G.game.getWeaponUnlocked
	local origHas = G.game.hasMoney
	local origUses = G.game.getUsesMoney
	local origPtUnlocked = pt.getWeaponUnlocked

	function G.game.getWeaponUnlocked(id)
		if not pvp.match then
			return origUnlocked(id)
		end

		local c = coop()
		local e = c and pvp.entry(c.net.session.myId())

		return e and e.guns and e.guns[id] and true or false
	end

	-- The loadout menu asks the playthrough whether a unique gun may sit in a slot. The campaign answer
	-- swapped the Ruger for the slot's default gun (the Mini Uzi).
	if origPtUnlocked then
		function pt.getWeaponUnlocked(self, id)
			if not pvp.match then
				return origPtUnlocked(self, id)
			end

			return G.game.getWeaponUnlocked(id)
		end
	end

	function G.game.hasMoney(price)
		if not pvp.match then
			return origHas(price)
		end

		local c = coop()
		local e = c and pvp.entry(c.net.session.myId())

		return e and (tonumber(price) or 0) <= (e.money or 0)
	end

	function G.game.getUsesMoney()
		if pvp.match then
			return true
		end

		return origUses()
	end

	local origChange = pt.changeMoney
	local origHasPt = pt.hasMoney
	local origMod = pt.getModUnlocked

	function pt.hasMoney(self, price)
		if not pvp.match then
			return origHasPt(self, price)
		end

		return (tonumber(price) or 0) <= pt.getMoney(self)
	end

	-- Attachments call changeMoney on the campaign purse. That field is often nil, so the
	-- charge was skipped, and when it was not, the menu still displayed our purse.
	function pt.changeMoney(self, delta)
		if not pvp.match then
			return origChange(self, delta)
		end

		local c = coop()
		local e = c and pvp.entry(c.net.session.myId())

		if not e then
			return
		end

		e.money = math.max(0, (e.money or 0) + (tonumber(delta) or 0))
		self.money = e.money
		pvp.syncMoney()

		local ev = self.EVENTS and self.EVENTS.MONEY_CHANGED

		if ev and G.events and G.events.fire then
			pcall(G.events.fire, G.events, ev, delta)
		end
	end

	function pt.getMoney(self)
		if not pvp.match then
			return origGet(self)
		end

		local c = coop()
		local e = c and pvp.entry(c.net.session.myId())

		self.money = e and e.money or 0

		return self.money
	end

	-- Found = visible with a price. Bought = in the purse. Campaign unlock facts are ignored.
	local origGameMod = G.game.getModUnlocked
	local origGameAmmo = G.game.getAmmoTypeUnlocked

	function G.game.getModUnlocked(mod, weapon)
		if not pvp.match then
			return origGameMod(mod, weapon)
		end

		if mod and mod.isFree and mod:isFree() then
			return true
		end

		local price = mod and mod.getPrice and tonumber(mod:getPrice()) or 0

		if price <= 0 then
			return true
		end

		local id = mod and mod.getID and mod:getID()
		local c = coop()
		local e = c and pvp.entry(c.net.session.myId())

		return id and e and e.guns["mod:" .. id] and true or false
	end

	function G.game.getAmmoTypeUnlocked(id)
		if not pvp.match then
			return origGameAmmo(id)
		end

		local cfg = G.ammo and G.ammo.getConfig and G.ammo.getConfig(id)

		if cfg and cfg.isFree and cfg:isFree() then
			return true
		end

		local c = coop()
		local e = c and pvp.entry(c.net.session.myId())

		return e and e.guns["ammo:" .. tostring(id)] and true or false
	end

	if origMod then
		function pt.getModUnlocked(self, mod, weapon)
			if not pvp.match then
				return origMod(self, mod, weapon)
			end

			return G.game.getModUnlocked(mod, weapon)
		end
	end

	local origBuyMod = pt.buyMod

	if origBuyMod then
		function pt.buyMod(self, mod, weapon)
			if not pvp.match then
				return origBuyMod(self, mod, weapon)
			end

			local id = mod and mod.getID and mod:getID()
			local price = mod and mod.getPrice and tonumber(mod:getPrice()) or 0

			if not id or not pvp.unlock("mod:" .. id, price) then
				return
			end

			if self.unlockMod then
				pcall(self.unlockMod, self, mod, weapon)
			end

			local ev = self.EVENTS and self.EVENTS.MOD_UNLOCKED

			if ev and G.events and G.events.fire then
				pcall(G.events.fire, G.events, ev, mod, weapon)
			end
		end
	end

	local origBuyAmmo = pt.buyAmmoType

	if origBuyAmmo then
		function pt.buyAmmoType(self, id)
			if not pvp.match then
				return origBuyAmmo(self, id)
			end

			local cfg = G.ammo and G.ammo.getConfig and G.ammo.getConfig(id)
			local price = cfg and cfg.getPrice and tonumber(cfg:getPrice()) or 0

			if not pvp.unlock("ammo:" .. tostring(id), price) then
				return
			end

			if self.unlockAmmoType then
				pcall(self.unlockAmmoType, self, id)
			end
		end
	end

	local lsm = G.loadoutSelectionMenu
	local origArmor = lsm and lsm.setLoadoutArmor

	if origArmor and not lsm.pvpArmor then
		lsm.pvpArmor = true

		function lsm.setLoadoutArmor(self, id)
			if not pvp.match or pvp.applyingKit or not id then
				return origArmor(self, id)
			end

			if not ARMOR_PRICE[id] then
				return
			end

			local c = coop()
			local e = c and pvp.entry(c.net.session.myId())

			if e and e.guns["armor:" .. id] then
				return origArmor(self, id)
			end

			-- Only a click on an armor tile buys. The menu also puts back the armor of a saved loadout, and that
			-- bought Kevlar on its own when the loadout opened ($700 gone before anyone clicked).
			if not pvp.armorClick then
				return
			end

			if not pvp.unlock("armor:" .. id, pvp.armorPrice(id)) then
				return
			end

			return origArmor(self, id)
		end
	end
end

-- The shop (match only): base-game guns, no mines/healing. Campaign loadouts are filtered by co-op's
-- host gear whitelist (coop/gear.lua); this must not run outside pvp.match.
function pvp.hookShop()
	local camp = G.game.campaign

	if not camp or rawget(camp, "pvpList") or not camp.getLoadoutWeaponList then
		return
	end

	camp.pvpList = true

	local origList = camp.getLoadoutWeaponList

	function camp.getLoadoutWeaponList(self)
		local src = origList(self)

		if not (pvp.match and src) then
			return src
		end

		local list = {}

		for t, guns in pairs(src) do
			list[t] = {}

			for _, g in ipairs(guns) do
				local id = type(g) == "table" and g.id or g

				if BASE_GUN[id] and not NO_BUY[id] and weapons.registeredByID[id] then
					list[t][#list[t] + 1] = id
				end
			end
		end

		return list
	end
end

-- The "press any key" screen is still a drawn layer after isActive() goes false. Opening the
-- loadout on top of it, then closing that menu, called hide() from inside the loading screen's
-- own draw. hide() cleared the coroutine and the next line, coroutine.status, crashed.
-- Only active during a PVP match; endMatch restores the original draw so campaign loads stay clean.
function pvp.guardLoadDraw()
	local ls = G.loadingScreen

	if not pvp.match or not ls or not ls.draw then
		return
	end

	if ls.pvpDraw then
		return
	end

	ls.pvpOrigDraw = ls.draw
	ls.pvpDraw = true

	function ls.draw(self, ...)
		local orig = self.pvpOrigDraw

		if not pvp.match then
			if orig then
				return orig(self, ...)
			end

			return
		end

		if type(self.loadingCoroutine) ~= "thread" then
			local lr = G.layerRenderer

			if lr and lr.removeLayer then
				pcall(lr.removeLayer, lr, self)
			end

			return
		end

		return orig(self, ...)
	end
end

function pvp.unguardLoadDraw()
	local ls = G.loadingScreen

	if not ls or not ls.pvpDraw then
		return
	end

	if ls.pvpOrigDraw then
		ls.draw = ls.pvpOrigDraw
	end

	ls.pvpDraw = nil
	ls.pvpOrigDraw = nil
end

function pvp.loadingClear()
	local ls = G.loadingScreen

	if not ls or type(ls.loadingCoroutine) ~= "thread" then
		return true
	end

	-- Still building the map. The finished screen can be dismissed from this tick, which is
	-- outside its draw.
	if ls.finished and ls.attemptGoToGame then
		pcall(ls.attemptGoToGame, ls)
	end

	return false
end

function pvp.everyoneHere()
	local c = coop()

	if not (c and pvp.loadingClear()) then
		return false
	end

	local ids = rosterIds()

	if #ids < 1 then
		return false
	end

	for _, n in ipairs(ids) do
		if not c.players.api.actorFor(n) then
			return false
		end
	end

	return true
end

function pvp.holdStill()
	local c = coop()
	local me = c and c.players[1]
	local world = c and c.net and c.net.world

	if pvp.phase == "live" then
		if world then
			world.ffOffUntil = 0
		end

		if me and not me.dead and not pvp.released and me.setInputState then
			pvp.released = true
			pcall(me.setInputState, me, true)
		end

		return
	end

	pvp.released = nil

	if me and not me.dead then
		if me.setInputState then
			pcall(me.setInputState, me, false)
		end

		if me.setLinearVelocity then
			pcall(me.setLinearVelocity, me, 0, 0)
		end
	end
end

function pvp.syncMoney()
	local c = coop()

	if not c then
		return
	end

	local e = pvp.entry(c.net.session.myId())

	if c.net.session.isHost() then
		pvp.savePurse()
	else
		c.net.session.send({ t = "pmoney", money = e.money }, true)
	end
end

-- Five wins is announced on the board. The purse, the locks and the count clear when the next round starts.
function pvp.wipeIfWon()
	local hit = false

	for _, n in ipairs(rosterIds()) do
		if (pvp.entry(n).wins or 0) >= WINS then
			hit = true
		end
	end

	if not hit then
		return
	end

	for _, n in ipairs(rosterIds()) do
		local e = pvp.entry(n)

		e.money, e.wins, e.round, e.guns, e.kit = START_MONEY, 0, 1, {}, nil
		e.guns[STARTER] = true
		e.guns["ammo:" .. STARTER_AMMO] = true
	end

	pvp.champion = nil
	pvp.savePurse()
end

function pvp.markReady()
	local c = coop()

	if not (c and pvp.match and pvp.phase == "kits") then
		return
	end

	local lsm = G.loadoutSelectionMenu
	local e = pvp.entry(c.net.session.myId())

	if lsm and lsm.saveLoadout and not pvp.gunfight() then
		local ok, kit = pcall(lsm.saveLoadout, lsm)

		if ok and type(kit) == "table" then
			e.kit = kit
		end
	end

	pvp.ready = pvp.ready or {}
	pvp.ready[c.net.session.myId()] = true

	if not c.net.session.isHost() then
		c.net.session.send({ t = "pready" }, true)
	end

	pvp.tryCount()
end

function pvp.tryCount()
	local c = coop()

	if not (c and c.net.session.isHost()) or pvp.phase ~= "kits" then
		return
	end

	local waiting = {}

	for _, n in ipairs(rosterIds()) do
		if not pvp.ready[n] then
			waiting[#waiting + 1] = n
		end
	end

	-- Everyone who already picked sees who they're waiting for.
	if #waiting > 0 then
		pvp.waiting = waiting
		c.net.session.send({ t = "pwait", ids = waiting }, true)

		return
	end

	pvp.waiting = nil
	pvp.phase = "count"
	pvp.countUntil = now() + 3
	pvp.zone = not pvp.gunfight() and pvp.pickZone() or nil

	if pvp.zone then
		pvp.zone.start = pvp.countUntil
	end

	c.net.session.send({ t = "pcount", zone = pvp.zone }, true)
	c.log.info("pvp: countdown")
end

-- Host. Center: a random spawn spot (always somewhere a player can stand). Start radius: past every
-- player's spot, so nobody starts outside.
function pvp.pickZone()
	local pool = pvp.pool or {}

	if #pool == 0 then
		return nil
	end

	local ctr = pool[math.random(#pool)]
	local far = 0

	for _, s in ipairs(pvp.asg or {}) do
		far = math.max(far, math.sqrt((s.x - ctr.x) ^ 2 + (s.y - ctr.y) ^ 2))
	end

	return { x = ctr.x, y = ctr.y, r0 = far + 300, r1 = ZONE_MIN, wait = ZONE_WAIT, dur = ZONE_SHRINK }
end

function pvp.zoneRadius(t)
	local z = pvp.zone
	local k = (t - z.start - z.wait) / z.dur

	k = math.max(0, math.min(1, k))

	return z.r0 + (z.r1 - z.r0) * k
end

-- Each machine hurts only its own player (it owns that player's health; the others see it through co-op's hp).
function pvp.zoneTick(me, t)
	local z = pvp.zone

	if not (z and pvp.phase == "live" and up(me)) or pvp.scored then
		pvp.zoneAt = nil

		return
	end

	local out = (me.x - z.x) ^ 2 + (me.y - z.y) ^ 2 > pvp.zoneRadius(t) ^ 2

	if not out then
		pvp.zoneAt = nil

		return
	end

	pvp.zoneAt = pvp.zoneAt or t

	if t - pvp.zoneAt >= 0.5 then
		pvp.zoneAt = t
		pvp.zoneHit = true
		pcall(me.takeDamage, me, ZONE_DPS * 0.5, actor and actor.DAMAGE_TYPE and actor.DAMAGE_TYPE.FIRE)
		pvp.zoneHit = nil
	end
end

-- The circle, plus a dark tint outside it. Screen space, after the frame (like the scoreboard).
function pvp.drawZone()
	local z = pvp.zone

	if not (z and z.start and (pvp.phase == "live" or pvp.phase == "count")) then
		return
	end

	local g = G.love.graphics
	local depth = g.getStackDepth()
	local k = camera.scaleX or 1
	local sx, sy = (z.x - camera.x) * k, (z.y - camera.y) * k
	local r = pvp.zoneRadius(now()) * k

	pcall(function()
		local sw, sh = g.getDimensions()

		g.push("all")
		g.origin()
		g.setCanvas()
		g.setShader()
		g.setScissor()

		local stencil = pcall(g.stencil, function()
			g.circle("fill", sx, sy, r, 96)
		end, "replace", 1)

		if stencil then
			g.setStencilTest("equal", 0)
			g.setColorRaw(0.45, 0.05, 0.05, 0.35)
			g.rectangle("fill", 0, 0, sw, sh)
			g.setStencilTest()
		end

		g.setLineWidth(math.max(2, k * 2))
		g.setColorRaw(1, 0.25, 0.2, 0.9)
		g.circle("line", sx, sy, r, 96)
		g.pop()
	end)

	while g.getStackDepth() > depth do
		g.pop()
	end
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

	for _, p in ipairs(c.players.api.all()) do
		if up(p) and not inVent(p) and (p.x - f.x) ^ 2 + (p.y - f.y) ^ 2 <= FLAG_R * FLAG_R then
			inside = inside == nil and p or false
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

function pvp.openLoadout()
	local lsm = G.loadoutSelectionMenu

	if pvp.phase ~= "kits" or not (pvp.match and lsm and lsm.createLoadoutMenu) or pvp.loadoutOpened then
		return
	end

	if pvp.gunfight() then
		return pvp.takeKit()
	end

	if lsm.loadoutMenuOpen then
		pvp.loadoutOpened = true

		return
	end

	if not (G.game.worldObject and G.game.playerActor) then
		return
	end

	if not pvp.loadingClear() then
		return
	end

	pvp.loadoutOpened = true

	local c = coop()
	local e = c and pvp.entry(c.net.session.myId())

	pvp.applyingKit = true

	if e and e.kit then
		lsm.loadedLoadout = e.kit
	else
		-- Round 1 / wiped: the mk4 is already free, so the menu opens with it selected. Slot 2 is the pistol
		-- slot; in slot 1 (primary) the menu threw it out and put the slot default, the Mini Uzi, there.
		lsm.loadedLoadout = { [2] = STARTER, armor = nil, mods = {}, ammo = {} }
	end

	-- The armor row is built from armor.registeredVisible. DLC armor would be bought here and then crash the
	-- spawn on every screen without that DLC.
	local arm = G.armor
	local visible = arm.registeredVisible
	local base = {}

	for _, a in ipairs(visible) do
		if ARMOR_PRICE[a.id] then
			base[#base + 1] = a
		end
	end

	arm.registeredVisible = base

	local ok, err = pcall(lsm.createLoadoutMenu, lsm)

	arm.registeredVisible = visible
	pvp.applyingKit = false

	local worn = lsm.getLoadoutArmor and lsm:getLoadoutArmor()

	if worn and not (e and e.guns["armor:" .. worn]) and lsm.setLoadoutArmor then
		pcall(lsm.setLoadoutArmor, lsm, nil)
	end

	if c then
		c.log.info(ok and "pvp: loadout menu" or ("pvp: loadout menu failed " .. tostring(err)))
	end
end

function pvp.fitStarterAmmo(gun)
	if not (gun and gun.getID and gun:getID() == STARTER) then
		return
	end

	if gun.setAmmoTypeList then
		pcall(gun.setAmmoTypeList, gun, { STARTER_AMMO })
	end

	if gun.setAmmoType then
		pcall(gun.setAmmoType, gun, STARTER_AMMO)
	end

	if gun.maxOutAmmo then
		pcall(gun.maxOutAmmo, gun)
	end
end

function pvp.giveGun(p, id)
	if not (p and p.addWeapon and weapons and weapons.instantiate) then
		return
	end

	local have = p.getWeapons and p:getWeapons()

	if have then
		for _, w in ipairs(have) do
			if w.getID and w:getID() == id then
				pvp.fitStarterAmmo(w)

				return
			end
		end
	end

	local ok, gun = pcall(weapons.instantiate, weapons, id)

	if ok and gun then
		pvp.fitStarterAmmo(gun)
		pcall(p.addWeapon, p, gun, false, nil, nil, true)

		if gun.maxOutAmmo then
			pcall(gun.maxOutAmmo, gun)
		end
	end
end

-- Empty kit: the .22 pistol. Always force its crappy ammo if they kept it.
function pvp.ensureStarter(p)
	if not p or p.dead then
		return
	end

	local weps = p.getWeapons and p:getWeapons() or {}

	-- A map's own start kit can hand out an EMP (iv2_map0's disruptor).
	for i = #weps, 1, -1 do
		local w = weps[i]

		if w.getID and NO_BUY[w:getID()] and p.removeWeapon then
			if pcall(p.removeWeapon, p, w) and w.remove then
				pcall(w.remove, w)
			end
		end
	end

	weps = p.getWeapons and p:getWeapons() or {}

	if #weps == 0 then
		pvp.giveGun(p, STARTER)
		weps = p.getWeapons and p:getWeapons() or {}
	end

	for _, w in ipairs(weps) do
		pvp.fitStarterAmmo(w)
	end
end

function pvp.gunfight()
	return pvp.match == true and pvp.mode == "gunfight"
end

-- Host, for pvp.rollKit: the shop's guns (base game, buyable), the three vests, base-game attachments per gun.
function pvp.kitPool()
	local types = weapons.TYPES
	local pool = { primary = {}, secondary = {}, gadget = {}, armor = {}, mods = {} }

	for id in pairs(BASE_GUN) do
		local data = weapons.registeredByID[id]
		local list = data and not NO_BUY[id] and id ~= "empty_mag" and id ~= "preview_weapon"
			and not id:find("^cutscene_") and not rawget(data, "BASE")
			and (data.type == types.PRIMARY and pool.primary or data.type == types.SECONDARY and pool.secondary
				or data.type == types.GADGET and pool.gadget)

		if list then
			list[#list + 1] = id

			local slots = {}

			for _, s in ipairs(data.selectableMods or {}) do
				local ok = {}

				for _, m in ipairs(s.mods or {}) do
					if BASE_MOD[m] then
						ok[#ok + 1] = m
					end
				end

				if #ok > 0 then
					slots[#slots + 1] = ok
				end
			end

			pool.mods[id] = slots
		end
	end

	for id in pairs(ARMOR_PRICE) do
		pool.armor[#pool.armor + 1] = id
	end

	for _, k in ipairs({ "primary", "secondary", "gadget", "armor" }) do
		table.sort(pool[k])
	end

	return pool
end

-- Like the loadout menu's giveLoadoutToPlayer: empty hands, the vest, then each gun with its attachments and full ammo.
function pvp.giveKit(p, kit)
	pcall(p.removeWeapons, p)
	pcall(p.clearAmmo, p)

	local vest = kit.armor and ARMOR_PRICE[kit.armor] and G.armor and select(2, pcall(G.armor.instantiate, kit.armor))

	pcall(p.setArmor, p, type(vest) == "table" and vest or nil)

	for _, it in ipairs(type(kit.items) == "table" and kit.items or {}) do
		local id = type(it) == "table" and it.id
		local ok, gun = false, nil

		if BASE_GUN[id] and weapons.registeredByID[id] then
			ok, gun = pcall(weapons.instantiate, weapons, id)
		end

		if ok and gun and pcall(p.addWeapon, p, gun, true) then
			-- A mod whose requirement didn't get rolled (e.g. a suppressor without a threaded barrel) is skipped.
			for _, m in ipairs(type(it.mods) == "table" and it.mods or {}) do
				local okV, valid = pcall(gun.getModAddValidity, gun, m)

				if BASE_MOD[m] and okV and valid then
					pcall(gun.addMod, gun, weapons.initWeaponMod(m), nil, true)
				end
			end

			local okL, list = pcall(gun.getAmmoTypeList, gun)

			if it.ammo and okL and type(list) == "table" then
				for _, a in ipairs(list) do
					if a == it.ammo then
						pcall(gun.setAmmoType, gun, a)
					end
				end
			end

			for _, fn in ipairs({ "maxOutAmmo", "giveStartingAmmo", "verifyWeaponIcon" }) do
				if gun[fn] then
					pcall(gun[fn], gun)
				end
			end
		end
	end

	pcall(p.calculateGearNoise, p)
	pcall(p.postGiveLoadout, p)
end

-- What co-op's loadout menu sends on MENU_CLOSED (coop/net/sync_world.lua): the copies elsewhere load this player's
-- weapons. A kit given without the menu sent nothing, and co-op's inventory diff can skip it.
function pvp.sendLoadout(p)
	local c = coop()

	if not (c and p and not p.dead and p.saveInterLevelData) then
		return
	end

	local carry = {}

	if pcall(p.saveInterLevelData, p, carry) then
		c.net.session.send({ t = "loadout", data = carry }, true)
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

function pvp.applyUnlock(n, id, money)
	local e = pvp.entry(n)

	e.guns[id] = true

	if money then
		e.money = money
	end

	local c = coop()

	if c and c.net.session.myId() == n and c.players[1] and up(c.players[1]) and not tostring(id):find(":") then
		pvp.giveGun(c.players[1], id)
	end
end

function pvp.armorPrice(id)
	return ARMOR_PRICE[id] or 1200
end

-- Armor is free in the campaign, so its loadout tiles have no price. In a match an unbought one shows the
-- same price tag as a gun (red when the purse is short); clicking it buys it.
function pvp.armorTag(el)
	local id = el.armorData and el.armorData.id
	local c = coop()
	local e = c and pvp.match and id and pvp.entry(c.net.session.myId())

	if not e or e.guns["armor:" .. id] then
		if el.pvpTag then
			el.pvpTag:kill()
			el.pvpTag = nil
		end

		return
	end

	if not el.pvpTag then
		el.pvpTag = gui.create("LoadoutPricetag", el)
		el.pvpTag:setScaler("bshud")
	end

	el.pvpTag:updateDisplay(pvp.armorPrice(id))
	el.pvpTag:setPos(el.w - el.pvpTag.w, el.h - el.pvpTag.h)
end

function pvp.unlock(id, price)
	local c = coop()
	local n = c.net.session.myId()
	local e = pvp.entry(n)

	if e.guns[id] then
		return true
	end

	price = price or pvp.priceOf(id)

	if e.money < price then
		c.log.info("pvp: can't afford " .. tostring(id))

		return false
	end

	e.money = e.money - price
	pvp.applyUnlock(n, id, e.money)

	if c.net.session.isHost() then
		pvp.savePurse()
		c.net.session.send({ t = "punlock", who = n, id = id, money = e.money }, true)
	else
		c.net.session.send({ t = "punlock", id = id, money = e.money }, true)
	end

	c.log.info(string.format("pvp: unlocked %s $%d", tostring(id), e.money))

	-- The money counters only redraw on this event. Attachment, ammo and armor buys never sent it.
	local pt = G.game.playthrough
	local ev = pt and pt.EVENTS and pt.EVENTS.MONEY_CHANGED

	if ev and G.events and G.events.fire then
		pcall(G.events.fire, G.events, ev, -price)
	end

	return true
end

-- The mission's name as the campaign menu shows it; parts of one mission share a name, so those keep their ID.
function pvp.mapLabel(id, seen)
	local data = G.maps and G.maps:getData(id)
	local ok, name = pcall(function()
		return data and data:getMenuName()
	end)

	if not ok or type(name) ~= "string" or name == "" or name == id then
		return id
	end

	if seen[name] then
		return name .. " (" .. id .. ")"
	end

	seen[name] = true

	return name
end

-- pvp.custom: the custom-maps view. pvp.mapsAuto: the screen just opened, so the view follows whether everyone
-- shares a custom map (the answers to "pask" can arrive after it is drawn: see the "pver" handler).
function pvp.openMaps()
	local c = coop()

	c.net.session.send({ t = "pask" }, true)
	local shared = pvp.sharedCustom()

	if pvp.mapsAuto then
		pvp.custom = #shared > 0
	end

	local maps = pvp.custom and shared or pvp.maps()

	pvp.listed, pvp.mapsShown = maps, table.concat(shared, ",")
	-- The list can shrink under us (a player left, a file went away).
	pvp.page = math.max(0, math.min(pvp.page, math.floor((#maps - 1) / PAGE)))

	local start = pvp.page * PAGE + 1
	local actions = { { "Maps:" } }
	local seen = {}

	for i = 1, start - 1 do
		pvp.mapLabel(maps[i], seen)
	end

	if #maps == 0 then
		actions[#actions + 1] = { pvp.custom and "No shared custom maps" or "No campaign maps found" } -- T'd in dialog
	end

	for i = start, math.min(#maps, start + PAGE - 1) do
		local id = maps[i]

		actions[#actions + 1] = { pvp.mapLabel(id, seen), function()
			pvp.start(id)
		end }
	end

	actions[#actions + 1] = {}

	if start > 1 then
		actions[#actions + 1] = { "Previous", function()
			pvp.page, pvp.mapsAuto = pvp.page - 1, false
			pvp.openMaps()
		end }
	end

	if start + PAGE - 1 < #maps then
		actions[#actions + 1] = { "Next", function()
			pvp.page, pvp.mapsAuto = pvp.page + 1, false
			pvp.openMaps()
		end }
	end

	actions[#actions + 1] = {}
	actions[#actions + 1] = { pvp.custom and "View campaign maps" or "See custom maps", pvp.toggleMaps }
	actions[#actions + 1] = { "PVP options", pvp.openOptions }
	pvp.dialog("PVP", actions)
	pvp.mapsFrame = c.menu.frame
end

function pvp.toggleMaps()
	pvp.custom, pvp.mapsAuto, pvp.page = not pvp.custom, false, 0
	pvp.openMaps()
end

-- The map screen as it opens: custom maps when every player shares one, else the campaign.
function pvp.mapsScreen()
	pvp.mapsAuto, pvp.page = true, 0
	pvp.openMaps()
end

function pvp.open()
	local c = coop()

	if not c then
		local frame = gui.create("Frame")

		frame:setAnimated(false)
		frame:setSize(360, 90)
		frame:setFont("pixellari22")
		frame:setTitle(T("PVP"))
		frame:addDepth(1000)

		local l = gui.create("Label", frame)

		l:setPos(_S(10), _S(36))
		l:setText(T("PVP needs the multiplayer mod."))
		frame:center()
		frameController:push(frame)

		return
	end

	local session = c.net.session

	if pvp.match and session.role then
		local e = pvp.entry(session.myId())
		-- Already formatted; dialog's T() leaves it alone (no exact RU key).
		local actions = {
			{ pvp.gunfight() and T("Wins %d/%d", e.wins, WINS) or T("$%d    wins %d/%d", e.money, e.wins, WINS) },
		}

		if session.role == "host" then
			actions[#actions + 1] = { "Maps", pvp.mapsScreen }
		end

		pvp.dialog("PVP", actions)

		return
	end

	if session.role ~= "host" then
		return
	end

	pvp.mapsScreen()
end

-- Host options for the next match, sent with "prst". Saved in pvp_options.txt (one "key value" per line).
-- hp: health multiplier (1-3).
pvp.opts = { fog = false, mode = "classic", ric = false, hp = 1 }

function pvp.loadOptions()
	local ok, data = pcall(G.love.filesystem.read, "pvp_options.txt")

	for k, v in tostring(ok and data or ""):gmatch("(%a+) (%S+)") do
		if k == "fog" or k == "ric" then
			pvp.opts[k] = v == "1"
		elseif k == "mode" and (v == "classic" or v == "gunfight") then
			pvp.opts.mode = v
		elseif k == "hp" and tonumber(v) then
			pvp.opts.hp = math.max(1, math.min(3, math.floor(tonumber(v))))
		end
	end
end

function pvp.saveOptions()
	local o = pvp.opts

	pcall(G.love.filesystem.write, "pvp_options.txt", string.format("fog %d\nric %d\nmode %s\nhp %d\n",
		o.fog and 1 or 0, o.ric and 1 or 0, o.mode, o.hp))
end

pvp.loadOptions()

function pvp.openOptions()
	-- Exactly one mode is selected: "> SHOWDOWN SELECTED <"; the other is its plain name.
	local function mode(id, label)
		local on = pvp.opts.mode == id

		return { on and ("> " .. T(label:upper()) .. " " .. T("SELECTED") .. " <") or T(label), function()
			pvp.opts.mode = id
			pvp.saveOptions()
			pvp.openOptions()
		end }
	end

	local function hp(n, label)
		return { pvp.opts.hp == n and ("> " .. T(label) .. " <") or label, function()
			pvp.opts.hp = n
			pvp.saveOptions()
			pvp.openOptions()
		end }
	end

	pvp.dialog("PVP options", {
		{ pvp.opts.fog and "Fog of War: on" or "Fog of War: off", function()
			pvp.opts.fog = not pvp.opts.fog
			pvp.saveOptions()
			pvp.openOptions()
		end },
		{ pvp.opts.ric and "Ricochet party: on" or "Ricochet party: off", function()
			pvp.opts.ric = not pvp.opts.ric
			pvp.saveOptions()
			pvp.openOptions()
		end },
		{ "Health:" },
		{ { hp(1, "Normal"), hp(2, "Double"), hp(3, "Triple") } },
		{ "Mode:" },
		mode("classic", "Showdown"),
		{ "Earn cash, buy better gear each round." },
		{ "Stay inside the zone. First to 5 wins." },
		mode("gunfight", "Gunfight"),
		{ "Same random kit for everyone, new every 2 rounds." },
		{ "Last one standing or hold the flag. First to 5 wins." },
		{ "Back", pvp.openMaps },
	})
end

-- A dropped gun can be left in the world with no weapon in it (picked up, or removed by a sync, on another screen)
-- while it is still in the interaction list; the game's unload check then indexes the nil weapon (crash 2026-10-29,
-- iv2_map13_side: dropped_weapon isUnloadValid 'weapon' nil). The menu entries are plain function fields, so each
-- one gets a guard: an empty gun offers nothing. Not match-gated: it only ever turns a crash into "no option".
do
	local objs = G and G.objects
	local dw = objs and objs.getClassData and objs.getClassData("dropped_weapon")

	for _, entry in ipairs(dw and dw.interactionList or {}) do
		for _, key in ipairs({ "actionCheck", "getText", "interact", "onCycledTo", "onCycledAway" }) do
			local orig = entry[key]

			if type(orig) == "function" then
				entry[key] = function(self, ...)
					if not self.weapon then
						return key == "getText" and "" or false
					end

					return orig(self, ...)
				end
			end
		end
	end

	if dw and dw.isUnloadValid then
		local origUnload = dw.isUnloadValid

		function dw.isUnloadValid(self, ...)
			return self.weapon ~= nil and origUnload(self, ...)
		end
	end
end

local installed = false

local function install()
	local c = coop()

	if installed or not c then
		return
	end

	installed = true
	G.PVP = pvp

	local armorTile = gui.getClassTable and gui.getClassTable("LoadoutArmorSelection")

	if armorTile and armorTile.onPick then
		local origPick = armorTile.onPick

		function armorTile.onPick(self, ...)
			-- Campaign loadout must never see this flag (setLoadoutArmor only charges when match+click).
			if pvp.match then
				pvp.armorClick = true
			end

			local ok, err = pcall(origPick, self, ...)

			pvp.armorClick = false

			if not ok then
				error(err, 0)
			end
		end
	end

	if armorTile and armorTile.updateArmorSprite then
		local origSprite = armorTile.updateArmorSprite

		function armorTile.updateArmorSprite(self, ...)
			origSprite(self, ...)

			if pvp.match then
				c.log.guard("pvp armor tag", pvp.armorTag, self)
			end
		end
	end

	for id, data in pairs(weapons.registeredByID) do
		if BASE_GUN[id] and data.getUnique and data.getPrice then
			local origUnique, origPrice, origText = data.getUnique, data.getPrice, data.getPriceText

			function data.getUnique(self)
				if not pvp.match then
					return origUnique(self)
				end

				return false
			end

			function data.getPrice(self)
				-- self:getID(): the loadout menu shows a "preview_weapon" per gun, whose getID is that gun's. By the
				-- class id it was priced as preview_weapon (no price -> FALLBACK_PRICE): every tag said $1,000.
				if not pvp.match then
					return origPrice(self)
				end

				return pvp.priceOf(self.getID and self:getID() or id)
			end

			-- The tag shows this text, made once from the campaign price: "$0" on guns the campaign gives away,
			-- while the match charged PRICE.
			function data.getPriceText(self)
				if not pvp.match then
					return origText(self)
				end

				return "$" .. G.string.comma(pvp.priceOf(self.getID and self:getID() or id))
			end
		end
	end

	-- Trigger mods (binary, improved, burst, auto) need a campaign blueprint fact before they can be bought.
	local modBase = weapons.registeredModsByID and weapons.registeredModsByID.base_weapon_mod

	if modBase and modBase.getCanPurchase then
		local origCan = modBase.getCanPurchase

		function modBase.getCanPurchase(self)
			if not pvp.match then
				return origCan(self)
			end

			return true
		end
	end

	for i = 1, SPAWNS do
		local n = i

		pcall(objects.registerNew, {
			class = "player_spawn_" .. n,
			name = "PVP spawn " .. n,
			mapedDesc = "PVP spawn. Up to 4 are used in number order. More than 4 are a random draw, out of sight of each other. The map's own player_spawn is ignored.",
			MAP_EDITOR = true,
			STATIC_OBJECT = true,
			INTERACT = false,
			PLAYER_INTERACT = false,
			width = 16,
			height = 16,
		}, "map_object")
	end

	local session = c.net.session
	local origSend = session.send

	function session.send(msg, reliable, to)
		if pvp.match and msg and msg.t == "hit" and pvp.shot and type(msg.id) == "string" and msg.id:match("^p%d") and not msg.door then
			msg.ox, msg.oy, msg.ax, msg.ay, msg.rd = pvp.shot.x, pvp.shot.y, pvp.shot.ax, pvp.shot.ay, pvp.shot.rd
			msg.hx, msg.hy = pvp.shot.hx, pvp.shot.hy
			msg.kn, msg.kw = pvp.shot.kn, pvp.shot.kw
			msg.w = pvp.shot.w
			-- Shot log (shooter side): what this screen saw. The victim logs its side in onHit.
			c.log.info(string.format("pvp: shot %s dmg=%.0f from %.0f,%.0f saw them at %.0f,%.0f", msg.id, tonumber(msg.dmg) or -1,
				tonumber(msg.ox) or -1, tonumber(msg.oy) or -1, tonumber(msg.hx) or -1, tonumber(msg.hy) or -1))
		end

		-- The weapon that lit a fire rides on co-op's fire messages (host-decided: a joiner's roots come from these).
		if pvp.match and msg and msg.t == "fire" and msg.k then
			msg.pw = pvp.fireWid[msg.k]
		end

		return origSend(msg, reliable, to)
	end

	session.on("fire", function(msg)
		if pvp.match and msg.k and type(msg.pw) == "string" then
			pvp.fireWid[msg.k] = msg.pw
		end
	end)

	-- What pvp.weaponOf reads: the bullet being applied (shrapnel carries no gun) and the weapon that lit each fire.
	local origOnBullet = playerActor.onHitBullet

	if origOnBullet then
		function playerActor.onHitBullet(self, bullet, ...)
			local was = pvp.bullet

			pvp.bullet = bullet

			local r = { pcall(origOnBullet, self, bullet, ...) }

			pvp.bullet = was

			if not r[1] then
				error(r[2], 0)
			end

			return unpack(r, 2)
		end
	end

	-- pvp[field] = wid (or wid(self)) while cls[name] runs.
	local function tagDuring(cls, name, field, wid)
		local orig = cls and cls[name]

		if not orig then
			return
		end

		cls[name] = function(self, ...)
			local was = pvp[field]

			pvp[field] = type(wid) == "function" and wid(self) or wid

			local r = { pcall(orig, self, ...) }

			pvp[field] = was

			if not r[1] then
				error(r[2], 0)
			end

			return unpack(r, 2)
		end
	end

	-- Every fire starts in one of these (co-op sync_throw.lua); a frag's incendiary shards call the flare's createFire.
	tagDuring(G.objects.registeredByID.molotov_thrown, "resolveExplosion", "fireTag", "molotov")
	tagDuring(G.objects.registeredByID.flare_projectile, "createFire", "fireTag", function(self)
		return self.class == "shrapnel" and (self.pvpWid or "frag") or "flare_gun"
	end)

	-- Shrapnel: the motion mine is a frag_grenade subclass, so its blast also throws the frag's 30 shards, and a
	-- shard is a pooled "shrapnel" bullet with no gun: every shard read as a frag, so a mine's damage and kills were
	-- listed as a frag grenade (the blast itself is 100 at the centre; the shards often land the kill). Each blast
	-- stamps the shards it throws (createShrapnel sets their firer) with its own weapon id.
	tagDuring(G.objects.registeredByID.frag_grenade, "performBlast", "blastWid", function(self)
		return SRC_WEAPON[self.class]
	end)

	local shrapnelCls = G.objects.registeredByID.shrapnel
	local origShardFirer = shrapnelCls and shrapnelCls.setFirer

	if origShardFirer then
		function shrapnelCls.setFirer(self, ...)
			self.pvpWid = pvp.blastWid

			return origShardFirer(self, ...)
		end
	end

	local fireCls = G.objects.registeredByID.fire_spreading
	local origStartFire = fireCls and fireCls.startSpreading

	if origStartFire then
		function fireCls.startSpreading(self, ...)
			if pvp.match and pvp.fireTag and self.class == "fire_spreading" then
				self.pvpWid = pvp.fireTag
				pvp.fireWid[math.floor(self.x + 0.5) * 100000 + math.floor(self.y + 0.5)] = pvp.fireTag
			end

			return origStartFire(self, ...)
		end
	end

	-- Match blockers (pvp.syncBlockers): only this screen's own living player bumps into them. world.preSolveCallback
	-- asks the player's shouldCollide and switches the contact off for a copy (its own blocker sits on it).
	local origCollide = playerActor.shouldCollide

	function playerActor.shouldCollide(self, fixture, ...)
		if fixture:getGroupIndex() == BLOCK_GROUP then
			return self == c.players[1] and not self.dead
		end

		return origCollide(self, fixture, ...)
	end

	-- A thrown knife that hits someone still standing turns them toward the thrower: getEnemyInSight, setSightPos,
	-- setDestPos, which only goons have. On a player that errored inside the physics callback before the knife was
	-- stopped and marked collided, so it flew on (no rest spot sent, nothing to pick up). A player reports "already
	-- sees an enemy" for the length of the call, which skips that part.
	local knifeObj = G.objects and G.objects.registeredByID.throwing_knife
	local origKnifeHit = knifeObj and knifeObj.onCollide

	if origKnifeHit then
		local function seen()
			return true
		end

		function knifeObj.onCollide(self, fixture, ...)
			local ud = fixture and fixture:getUserData()

			if not (type(ud) == "table" and ud.PLAYER and ud.getEnemyInSight == nil) then
				return origKnifeHit(self, fixture, ...)
			end

			ud.getEnemyInSight = seen

			local ok, err = pcall(origKnifeHit, self, fixture, ...)

			ud.getEnemyInSight = nil

			if not ok then
				error(err, 0)
			end
		end

		-- Knives never touched players at all: a thrown object's category (PHYSICS_IMPACTABLE + INTERACTABLE) isn't in
		-- the player's mask (player_controller.lua:84), so Box2D never reported the contact; the knife flew through
		-- (playtest 2026-10-26). In a match, a knife in flight that reaches a player other than its thrower hits them
		-- through the game's own onCollide (checked each tick, pvp.knifeContacts).
		local origSetThrower = knifeObj.setThrower

		if origSetThrower then
			function knifeObj.setThrower(self, thrower, ...)
				if pvp.match then
					pvp.flying = pvp.flying or {}
					pvp.flying[self] = true
				end

				return origSetThrower(self, thrower, ...)
			end
		end
	end

	local origDamage = playerActor.takeDamage

	function playerActor.takeDamage(self, damage, damageType, attacker, ...)
		-- Motion mine: every screen places its own copy, and co-op dropped the blast on the victim's screen (the
		-- placer is a copy there). Each screen hurts only its own player; copies take nothing (no "hit" sent).
		local mineSrc = ...
		local mine = pvp.match and type(mineSrc) == "table" and mineSrc.class == "motion_sensor_mine"
			and c.players.api.isCoopPlayer(self)

		if mine and self ~= c.players[1] then
			return
		end

		local hits = c.net.hits
		local wasApplying = hits and hits.applying

		if mine and hits then
			hits.applying = true
		end

		if pvp.match and c.players.api.isCoopPlayer(self) and self ~= c.players[1] then
			local me = c.players[1]
			local aim = me and me.getAimData and me:getAimData()
			local ax, ay

			if aim and aim.getMousePos then
				ax, ay = aim:getMousePos()
			end

			local ox, oy = me and me.x, me and me.y

			if type(attacker) == "table" and attacker ~= me and attacker.x then
				ox, oy = attacker.x, attacker.y
			end

			local rd

			if ox and self.x then
				rd = math.sqrt((self.x - ox) ^ 2 + (self.y - oy) ^ 2)
			end

			-- A thrown knife hands itself in after the attacker. The hit says so: the victim applies the knife rule.
			local src = ...

			pvp.shot = { x = ox, y = oy, ax = ax, ay = ay, rd = rd, hx = self.x, hy = self.y,
				kn = type(src) == "table" and src.class == "throwing_knife" or nil }
			pvp.shot.kw = pvp.shot.kn and (src.coopWid or tostring(src)) or nil
			pvp.shot.w = pvp.weaponOf(attacker, src, damageType)
		end

		-- Health option: this player takes 1/hp of every hit (the bar keeps its normal max). Not a knife: its PVP
		-- damage stays, so it hits relatively harder at double/triple health.
		-- Nor the tazer mine's 200 lethal (onHitTaserMine): it is an instant kill at any health.
		local knife = (hits and hits.applying and pvp.knifeHit and not mine)
			or (type(mineSrc) == "table" and mineSrc.class == "throwing_knife")
			or (damageType == actor.DAMAGE_TYPE.LETHAL and type(damage) == "number" and damage >= 200)

		if pvp.match and self == c.players[1] and (pvp.hp or 1) > 1 and type(damage) == "number" and not knife then
			damage = damage / pvp.hp
		end

		local before = self.health
		local ret = { pcall(origDamage, self, damage, damageType, attacker, ...) }

		pvp.shot = nil

		-- The hit message already arrived scaled. Record what this player actually lost, then tell the others. Also
		-- what this screen applies itself (own grenade or mine, fire, the zone): that had no feed entry or report line.
		local applying = c.net.hits and c.net.hits.applying

		if pvp.match and self == c.players[1] then
			local lost = (before or 0) - (self.health or 0)

			if lost > 0 then
				local by = attackerId(attacker)
				-- The killing blow: this machine owns its player's health, so it decides, for every kill feed.
				local kill = (before or 0) > 0 and (self.health or 0) <= 0
				-- A hit from another screen carries the shooter's weapon; co-op passes the copy's held gun instead.
				local w = applying and pvp.hitWid or pvp.weaponOf(attacker, ..., damageType)

				if mine then
					w = "motion_sensor_mine"
				elseif applying and pvp.knifeHit then
					w = "throwing_knife"
				end

				pvp.note(by, session.myId(), lost)
				pvp.addHit(by, session.myId(), lost, w)
				-- wn: for an older PVP's kill feed.
				session.send({ t = "pdmg", by = by, vic = session.myId(), amt = lost, kill = kill or nil, w = w,
					wn = kill and pvp.weaponName(w) or nil }, true)

				if kill then
					pvp.addKill(by, session.myId(), w)
				end
			end
		end

		if mine and hits then
			hits.applying = wasApplying
		end

		if not ret[1] then
			error(ret[2], 0)
		end

		return unpack(ret, 2)
	end

	-- A mine that goes off on one screen goes off on all: someone running over it, or a shot, can differ per screen.
	local mineClass = G.objects.registeredByID.motion_sensor_mine
	local origMineExplode = mineClass and mineClass._explode

	if origMineExplode then
		function mineClass._explode(self, ...)
			if pvp.match and not self.pvpRemote and not self.exploded and self.getCenter then
				local x, y = self:getCenter()

				session.send({ t = "pmine", x = x, y = y }, true)
			end

			return origMineExplode(self, ...)
		end
	end

	session.on("pmine", function(msg)
		local x, y = tonumber(msg.x), tonumber(msg.y)

		if not (pvp.match and x and y and origMineExplode) then
			return
		end

		local best, bestD = nil, 64 * 64

		each(classList("motion_sensor_mine"), function(o)
			if not o.exploded and o.getCenter then
				local ox, oy = o:getCenter()
				local d = (ox - x) ^ 2 + (oy - y) ^ 2

				if d < bestD then
					best, bestD = o, d
				end
			end
		end)

		if best then
			best.pvpRemote = true
			c.log.guard("pvp mine", mineClass._explode, best)
		end
	end)

	local function onHit(msg)
		-- Read by the takeDamage wrapper above while co-op's handler applies this same hit (it runs right after).
		pvp.knifeHit = pvp.match and msg.kn and true or nil
		pvp.hitWid = pvp.match and type(msg.w) == "string" and msg.w or nil

		if not pvp.match or not msg.dmg or msg.door or msg.ko then
			return
		end

		if type(msg.id) ~= "string" or not msg.id:match("^p%d+$") then
			return
		end

		local target = c.net.own.deref(msg.id)

		if target ~= c.players[1] then
			return
		end

		-- One hit per knife: the same knife was sometimes applied twice (Tim, 2026-10-26).
		if msg.kn and type(msg.kw) == "string" then
			pvp.knivesHit = pvp.knivesHit or {}

			if pvp.knivesHit[msg.kw] then
				c.log.info("pvp: knife " .. msg.kw .. " already hit, second hit dropped")
				msg.dmg = 0

				return
			end

			pvp.knivesHit[msg.kw] = true
		end

		local full = msg.dmg
		local agree = pvp.agree(msg)

		if not agree then
			msg.dmg = full * CHIP
		elseif msg.kn then
			msg.dmg = pvp.knifeDamage(c.players[1], full)
		end

		-- Shot log (victim side): where this player really was around then, against where the shooter saw it.
		local hx, hy = tonumber(msg.hx), tonumber(msg.hy)
		local nearest

		for _, s in ipairs(pvp.hist) do
			if hx and hy and s.t >= now() - LEAD_MAX then
				local d = math.sqrt((s.x - hx) ^ 2 + (s.y - hy) ^ 2)

				nearest = nearest and math.min(nearest, d) or d
			end
		end

		c.log.info(string.format("pvp: hit by %s dmg %.0f -> %.0f (%s) | they saw me at %.0f,%.0f, I'm at %.0f,%.0f, nearest %s (limit %d) hp %.0f",
			tostring(msg.att), tonumber(full) or -1, tonumber(msg.dmg) or -1, agree and "full" or "partial", hx or -1, hy or -1,
			c.players[1].x or -1, c.players[1].y or -1, nearest and string.format("%.0f", nearest) or "?", HIT_SLACK + BODY,
			c.players[1].health or -1))
	end

	session.on("hit", onHit)

	local list = session.handlers.hit

	for i, fn in ipairs(list or {}) do
		if fn == onHit then
			table.remove(list, i)
			table.insert(list, 1, fn)

			break
		end
	end

	session.on("prst", function(msg)
		if c.net.session.isHost() then
			return
		end

		pvp.wipePurse()
		pvp.fog = msg.fog and true or false
		pvp.ric = msg.ric and true or false
		pvp.hp = math.max(1, math.min(3, tonumber(msg.hp) or 1))
		pvp.mode = msg.mode == "gunfight" and "gunfight" or "classic"
		pvp.kit = type(msg.kit) == "table" and msg.kit or nil
	end)

	session.on("prnd", function(msg)
		if not pvp.match or c.net.session.isHost() or pvp.scored then
			return
		end

		pvp.scored = true
		pvp.roundWin = tonumber(msg.win)

		if type(msg.kit) == "table" then
			pvp.kit = msg.kit
		end

		pvp.scoredAt = now()
		pvp.nextAt = now() + (tonumber(msg.next) or NEXT_ROUND)
		pvp.loadPurse()

		for _, row in ipairs(msg.rows or {}) do
			local e = pvp.entry(row.n)

			e.money, e.wins, e.round = row.money, row.wins, row.round or 1
			e.guns = {}

			for id in tostring(row.guns or ""):gmatch("[^,]+") do
				e.guns[id] = true
			end

			if (e.wins or 0) >= WINS then
				pvp.champion = row.n
			end
		end
	end)

	session.on("pmoney", function(msg)
		if not pvp.match or not c.net.session.isHost() then
			return
		end

		local e = pvp.entry(msg.n)

		e.money = tonumber(msg.money) or e.money
		pvp.savePurse()
	end)

	-- Version and custom maps ("id|size:md5" strings): a joiner tells the host once it is in the session; the host
	-- asks again whenever someone joins and whenever the map screen opens.
	local function sendVer()
		local cm = {}
		local ok, mine = pcall(pvp.customMaps)

		for i, m in ipairs(ok and mine or {}) do
			if i > CUSTOM_CAP then
				break
			end

			cm[i] = m.key
		end

		c.net.session.send({ t = "pver", v = VERSION, cm = cm }, true)
	end

	session.onState(function(state)
		if state == "ready" and not c.net.session.isHost() then
			sendVer()
		end
	end)

	session.onPlayer(function(event, n)
		if event == "joined" and c.net.session.isHost() then
			c.net.session.send({ t = "pask" }, true)

			-- Someone (re)joining mid-match only got pspawn at match start, so it played plain co-op on the PVP
			-- map: no PVP rules, no damage. Only to that player; the others' board stays.
			if pvp.match and pvp.asg and n then
				c.net.session.send({ t = "pspawn", map = pvp.asgMap, spots = pvp.asg, fog = pvp.fog, ric = pvp.ric, hp = pvp.hp, mode = pvp.mode, kit = pvp.kit,
					flag = pvp.flag }, true, n)
				pvp.pushRules()
			end
		end
	end)

	session.on("pask", function()
		if not c.net.session.isHost() then
			sendVer()
		end
	end)

	session.on("pver", function(msg)
		if not (c.net.session.isHost() and msg.n) then
			return
		end

		pvp.vers = pvp.vers or {}
		pvp.vers[msg.n] = tostring(msg.v)

		-- From a peer: only strings of sane length, at most CUSTOM_CAP of them. Older PVP sends no list (none shared).
		local set, count = {}, 0

		for _, k in ipairs(type(msg.cm) == "table" and msg.cm or {}) do
			if count >= CUSTOM_CAP then
				break
			end

			if type(k) == "string" and #k <= 200 then
				set[k], count = true, count + 1
			end
		end

		pvp.peerMaps = pvp.peerMaps or {}
		pvp.peerMaps[msg.n] = set

		-- The map screen was drawn before this answer: redraw it when the shared custom maps changed (only then, as
		-- the redraw asks again).
		local f = pvp.mapsFrame

		if f and c.menu.frame == f and f.isValid and f:isValid() then
			local ok, shared = pcall(pvp.sharedCustom)

			if ok and table.concat(shared, ",") ~= pvp.mapsShown then
				pvp.openMaps()
			end
		end
	end)

	session.on("pready", function(msg)
		if not pvp.match or not c.net.session.isHost() then
			return
		end

		pvp.ready = pvp.ready or {}
		pvp.ready[msg.n] = true

		-- A (re)joiner ready during a running round never got its pcount: it stayed frozen and unhittable until
		-- the next round. It joins now, with the zone as far along as everyone else's.
		if (pvp.phase == "count" or pvp.phase == "live") and msg.n then
			local start = pvp.zone and pvp.zone.start or pvp.countUntil or now()

			c.net.session.send({ t = "pcount", zone = pvp.zone, late = now() - start }, true, msg.n)

			return
		end

		pvp.tryCount()
	end)

	session.on("pflag", function(msg)
		local x, y = tonumber(msg.x), tonumber(msg.y)

		if pvp.match and not c.net.session.isHost() and x and y then
			pvp.flag = { x = x, y = y }
		end
	end)

	session.on("pwait", function(msg)
		if pvp.match and not c.net.session.isHost() then
			pvp.waiting = msg.ids
		end
	end)

	session.on("pcount", function(msg)
		if not pvp.match or c.net.session.isHost() then
			return
		end

		pvp.waiting = nil

		pvp.phase = "count"
		pvp.countUntil = now() + 3
		pvp.zone = type(msg.zone) == "table" and msg.zone or nil

		local late = tonumber(msg.late)

		if late then
			pvp.countUntil = now() + math.max(0, -late)
		end

		if pvp.zone then
			pvp.zone.start = late and now() - late or pvp.countUntil
		end
	end)

	session.on("punlock", function(msg)
		if not pvp.match then
			return
		end

		if c.net.session.isHost() then
			if msg.who then
				return
			end

			pvp.applyUnlock(msg.n, msg.id, tonumber(msg.money))
			pvp.savePurse()
			c.net.session.send({ t = "punlock", who = msg.n, id = msg.id, money = msg.money }, true)

			return
		end

		if msg.who and msg.who ~= c.net.session.myId() then
			pvp.applyUnlock(msg.who, msg.id, tonumber(msg.money))
		end
	end)

	session.on("pdmg", function(msg)
		if not pvp.match or msg.n == session.myId() then
			return
		end

		local w = type(msg.w) == "string" and msg.w or nil

		pvp.note(msg.by, msg.vic, msg.amt)
		pvp.addHit(msg.by, msg.vic, msg.amt, w)

		if msg.kill then
			pvp.addKill(msg.by, msg.vic, w, type(msg.wn) == "string" and msg.wn or nil)
		end
	end)

	-- A map the PVP mod didn't load (the normal map loader, a save) is a normal campaign level. The match ended
	-- only when the map id changed, so the same map came up as PVP again. The host ends it before loading and
	-- tells the joiners first ("pend"), so nobody's copy of the level gets stripped for PVP.
	for _, name in ipairs({ "loadMap", "load" }) do
		local orig = G.game[name]

		G.game[name] = function(...)
			if not pvp.starting and (pvp.match or pvp.asg) and c.net.session.isHost() then
				pvp.endMatch()
				c.net.session.send({ t = "pend" }, true)
			end

			return orig(...)
		end
	end

	session.on("pend", function()
		if not c.net.session.isHost() then
			pvp.endMatch()
		end
	end)

	session.on("pspawn", function(msg)
		pvp.asg = msg.spots
		pvp.asgMap = msg.map
		pvp.match = true

		if msg.fog ~= nil then
			pvp.fog = msg.fog and true or false
		end

		if msg.ric ~= nil then
			pvp.ric = msg.ric and true or false
		end

		if tonumber(msg.hp) then
			pvp.hp = math.max(1, math.min(3, tonumber(msg.hp)))
		end

		-- Only the host's pspawn to a (re)joiner carries these; round-start pspawns leave them alone.
		if msg.mode then
			pvp.mode = msg.mode == "gunfight" and "gunfight" or "classic"
		end

		if type(msg.kit) == "table" then
			pvp.kit = msg.kit
		end

		if type(msg.flag) == "table" then
			pvp.flag = msg.flag
		end
		pvp.ledger, pvp.hits = {}, {}
		pvp.board = nil
		textCache = {}

		if mapId() == msg.map then
			pvp.onMap()
		end
	end)

	session.onState(function(state)
		if state == "offline" then
			pvp.endMatch()
		end
	end)

	events:addFunctionReceiver({}, function()
		c.log.guard("pvp map", pvp.onMap)
	end, game.EVENTS.MAP_LOADED)

	-- The zone, board and match state outlived the level: the red circle stayed on the main menu.
	events:addFunctionReceiver({}, function()
		c.log.guard("pvp menu end", pvp.endMatch)
	end, game.EVENTS.RETURNING_TO_MAIN_MENU)

	events:addFunctionReceiver({}, function()
		if not pvp.match then
			return
		end

		pvp.ledger, pvp.hits = {}, {}
		pvp.fireWid = {}
		textCache = {}

		for _, p in ipairs(c.players.api.all()) do
			p.pvpSpot = nil
			p.pvpDownTried = nil
		end

		pvp.hist = {}
		pvp.scored = nil
		pvp.reroll = nil
		pvp.loadoutOpened = nil
		pvp.phase = "wait"
		pvp.ready = {}
		pvp.waiting = nil
		pvp.roundWin = nil
		pvp.countUntil = nil
		pvp.nextAt = nil
		pvp.zone = nil
		pvp.flag, pvp.flagHold = nil, nil
		pvp.released = nil
		pvp.wipeIfWon()

		if c.net.session.isHost() then
			local spots = pvp.captureSpots()

			pvp.asg = pvp.assign(spots, rosterIds())
			pvp.asgMap = mapId()
			c.net.session.send({ t = "pspawn", map = pvp.asgMap, spots = pvp.asg }, true)
		end

		pvp.loadedAt = now()
		pvp.strip(true)
		pvp.place()
		pvp.stripUntil = now() + STRIP_FOR
		pvp.placeUntil = now() + PLACE_FOR
	end, game.EVENTS.RESET_FINISHED)

	table.insert(c.frameFns, function()
		c.log.guard("pvp", pvp.tick)
	end)

	local origDraw = c.pointer and c.pointer.draw

	if origDraw then
		function c.pointer.draw()
			-- Off-screen arrows blink 1 s on / 5 s off while you're alive. While dead (spectating), keep the
			-- HUD up the whole time: the "DEAD - back next level" / Spectating line used to blink with them.
			local me = c.players[1]
			local spectating = me and me.dead

			if pvp.match and not spectating and (now() % LOOP) >= SHOW then
				return
			end

			-- Outlines off leaves the fog stencil up, and that stencil throws away
			-- anything drawn outside the vision cone, including this off-screen line.
			local g = G.love.graphics

			if g.setStencilTest then
				g.setStencilTest()
			end

			if g.setBlendMode then
				g.setBlendMode("alpha")
			end

			if pvp.match then
				pvp.lineDrew = (pvp.lineDrew or 0) + 1

				if not pvp.lineLogged then
					pvp.lineLogged = true
					c.log.info("pvp: pointer line")
				end
			end

			return origDraw()
		end
	end

	if c.pointer and c.pointer.livesText then
		local origLives = c.pointer.livesText

		function c.pointer.livesText(left)
			if pvp.match then
				return nil
			end

			return origLives(left)
		end
	end

	local origRegen = playerActor.addHealthRegen
	local origRegenTick = playerActor.regenerateHealth

	if origRegen then
		function playerActor.addHealthRegen(self, ...)
			if pvp.match then
				return 0
			end

			return origRegen(self, ...)
		end
	end

	if origRegenTick then
		function playerActor.regenerateHealth(self, ...)
			if pvp.match then
				return
			end

			return origRegenTick(self, ...)
		end
	end

	if G.loadoutSelectionMenu and G.loadoutSelectionMenu.EVENTS then
		events:addFunctionReceiver({}, function()
			c.log.guard("pvp ready", pvp.markReady)
		end, G.loadoutSelectionMenu.EVENTS.MENU_CLOSED)
	end

	local origFrame = render.onFrameFinished

	-- The zone (world space) is drawn right away, under everything. The rest goes into the co-op layout's zones
	-- (c.layout, coop/layout.lua) before the co-op wrap (origFrame) flushes them, so both mods' lines share one stack.
	function render.onFrameFinished(self, ...)
		if pvp.match then
			c.log.guard("pvp zone", pvp.drawZone)
			c.log.guard("pvp flag", pvp.drawFlag)
			c.log.guard("pvp board", pvp.drawBoard)
			c.log.guard("pvp winner", pvp.drawWinner)
			c.log.guard("pvp count", pvp.drawCount)
			c.log.guard("pvp kit card", pvp.drawKitCard)
			c.log.guard("pvp damage", pvp.drawDamage)
			c.log.guard("pvp feed", pvp.drawFeed)
		end

		return origFrame(self, ...)
	end

	-- Host-only button in the co-op lobby (older co-op without the list: no button).
	if c.menu and c.menu.hostButtons then
		table.insert(c.menu.hostButtons, { "PVP", pvp.open })
	end

	-- Fog of War option: set where the game applies its own mutators (initWorld, right after initBaseSystems,
	-- before the players exist), so every player's fog buffer is built with it. The campaign playthrough is never
	-- touched; a later campaign load clears it here and the save's own mutators (applied next) set it again.
	local origInitBase = G.game.initBaseSystems

	G.game.initBaseSystems = function(...)
		origInitBase(...)

		local want = pvp.fog and true or false

		if want or pvp.fogSet then
			G.game.fogOfWar = want
			pvp.fogSet = want or nil
			c.log.guard("pvp fog shaders", G.render.setupActorShaders, G.render)
		end

		-- Ricochet party: the game's own mutator (bullets always bounce off walls), every screen.
		local wall = G.walls and G.walls.defaultWallClass

		if wall and (pvp.ric or pvp.ricSet) then
			wall.ricochetAng = pvp.ric and math.rad(180) or wall._ricochetAng
			pvp.ricSet = pvp.ric or nil
		end
	end

	-- No cutscenes in a match. The trigger objects are stripped, but scripts, objectives and NPC events still call
	-- start (all paths go through cutscene.state:start). Installed after co-op's hook, so the host refuses before
	-- co-op revives everyone and sends the scene, and a joiner refuses a scene sent anyway.
	local cst = G.cutscene and G.cutscene.state

	if cst and cst.start then
		local origCs = cst.start

		cst.start = function(self, id, ...)
			if pvp.match then
				c.log.info("pvp: cutscene " .. tostring(id) .. " refused during a match")

				return
			end

			return origCs(self, id, ...)
		end
	end

	-- Every key that has a template has the same placeholders in its translation.
	local function marks(s)
		local m = {}

		for p in (s:gsub("%%%%", "")):gmatch("%%[-%d]*%a") do
			m[#m + 1] = p
		end

		return table.concat(m, " ")
	end

	for en, ru in pairs(RU) do
		assert(marks(en) == marks(ru), "pvp i18n placeholders differ: " .. en)
	end

	c.log.info("pvp " .. VERSION .. " loaded")
end

if coop() then
	install()
else
	events:addFunctionReceiver({}, install, game.EVENTS.POST_MODS_LOADED)
end
