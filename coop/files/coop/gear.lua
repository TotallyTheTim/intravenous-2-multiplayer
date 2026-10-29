-- Host gear whitelist for loadout screens: joiners only see weapons/armor/attachments the host also has
-- registered, so a joiner's DLC or mods can't put unknown gear into the shared campaign (MODLOG item 13).
-- Host and offline: no filter. Synced once per session (and again when rules are pushed).

local gear = {}
COOP.gear = gear

-- Joiner-only filters; nil means show everything this machine has.
gear.guns = nil -- id -> true
gear.armor = nil
gear.mods = nil

local function idsOf(map)
	local list = {}

	for id in pairs(map or {}) do
		if type(id) == "string" then
			list[#list + 1] = id
		end
	end

	table.sort(list)

	return list
end

local function pack(map)
	return table.concat(idsOf(map), ",")
end

local function unpackList(s)
	local out = {}

	for id in tostring(s or ""):gmatch("[^,]+") do
		out[id] = true
	end

	return out
end

function gear.localSets()
	local G = COOP.native.G
	local guns, arm, mods = {}, {}, {}

	for id in pairs(G.weapons and G.weapons.registeredByID or {}) do
		guns[id] = true
	end

	for id in pairs(G.armor and G.armor.registeredByID or {}) do
		arm[id] = true
	end

	for id in pairs(G.weapons and G.weapons.registeredModsByID or {}) do
		mods[id] = true
	end

	return guns, arm, mods
end

function gear.clear()
	gear.guns, gear.armor, gear.mods = nil, nil, nil
end

function gear.apply(msg)
	gear.guns = unpackList(msg.g)
	gear.armor = unpackList(msg.a)
	gear.mods = unpackList(msg.m)
	COOP.log.info(string.format("gear: host whitelist guns=%d armor=%d mods=%d",
		#idsOf(gear.guns), #idsOf(gear.armor), #idsOf(gear.mods)))
end

function gear.send()
	local session = COOP.net.session

	if not session.isHost() then
		return
	end

	local guns, arm, mods = gear.localSets()

	session.send({ t = "gear", g = pack(guns), a = pack(arm), m = pack(mods) }, true)
end

function gear.allowsGun(id)
	return not gear.guns or gear.guns[id] == true
end

function gear.allowsArmor(id)
	return not gear.armor or gear.armor[id] == true
end

function gear.allowsMod(id)
	return not gear.mods or gear.mods[id] == true
end

local function filterWeaponList(src)
	if not (gear.guns and src) then
		return src
	end

	local list = {}

	for t, guns in pairs(src) do
		list[t] = {}

		for _, g in ipairs(guns) do
			local id = type(g) == "table" and g.id or g

			if gear.allowsGun(id) then
				list[t][#list[t] + 1] = g
			end
		end
	end

	return list
end

local function filterArmorVisible(visible)
	if not (gear.armor and visible) then
		return visible
	end

	local out = {}

	for _, a in ipairs(visible) do
		if a and gear.allowsArmor(a.id) then
			out[#out + 1] = a
		end
	end

	return out
end

local hooked = false

function gear.install()
	local G = COOP.native and COOP.native.G

	if hooked or not G then
		return
	end

	hooked = true

	-- Campaign object can be replaced; re-hook when missing the marker (same pattern as PVP hookShop).
	local function hookCampaign()
		local camp = G.game and G.game.campaign

		if not camp or rawget(camp, "coopGearList") or not camp.getLoadoutWeaponList then
			return
		end

		camp.coopGearList = true

		local orig = camp.getLoadoutWeaponList

		function camp.getLoadoutWeaponList(self)
			return filterWeaponList(orig(self))
		end
	end

	local lsm = G.loadoutSelectionMenu
	local origCreate = lsm and lsm.createLoadoutMenu

	if origCreate then
		function lsm.createLoadoutMenu(...)
			hookCampaign()

			local arm = G.armor
			local visible = arm and arm.registeredVisible
			local filtered = filterArmorVisible(visible)

			if arm and filtered ~= visible then
				arm.registeredVisible = filtered
			end

			local r = { pcall(origCreate, ...) }

			if arm and filtered ~= visible then
				arm.registeredVisible = visible
			end

			if not r[1] then
				error(r[2], 0)
			end

			return unpack(r, 2)
		end
	end

	-- Attachments: a joiner with extra mods must not unlock ones the host lacks.
	local game = G.game

	if game and game.getModUnlocked then
		local origMod = game.getModUnlocked

		function game.getModUnlocked(mod, weapon)
			local id = type(mod) == "table" and (mod.getID and mod:getID() or mod.id) or mod

			if id and not gear.allowsMod(id) then
				return false
			end

			return origMod(mod, weapon)
		end
	end

	hookCampaign()
	table.insert(COOP.frameFns, function()
		COOP.log.guard("gear campaign", hookCampaign)
	end)
end

local session = COOP.net.session

session.on("gear", function(msg)
	if session.isHost() then
		return
	end

	gear.apply(msg)
end)

session.onState(function(state)
	if state == "offline" then
		gear.clear()
	elseif state == "ready" and session.isHost() then
		gear.send()
	end
end)

session.onPlayer(function(event)
	if event == "joined" and session.isHost() then
		gear.send()
	end
end)

-- A save made with another gear mod (an armor "stealth" nobody else has) froze its loading screen for good: the
-- loadout setup looked the armor up, got nil and errored inside the loading coroutine ("Reading savefile" /
-- "Loading the world" forever, playtest 2026-10-26). Unknown armor, guns or attachments in a loaded loadout are dropped.
do
	local G = COOP.native.G
	local L = G.loadoutSelectionMenu
	local orig = L and L.loadLoadout

	if orig then
		L.loadLoadout = function(self, data, ...)
			if type(data) == "table" then
				if data.armor ~= nil and not (G.armor and G.armor.getData and G.armor:getData(data.armor)) then
					COOP.log.info("loadout: unknown armor " .. tostring(data.armor) .. " dropped (made with another mod?)")
					data.armor = nil
				end

				local wc = G.weapons and G.weapons.registeredByID
				local getMod = G.weapons and G.weapons.getModData

				if type(data.mods) == "table" and getMod then
					for gun, list in pairs(data.mods) do
						if type(list) == "table" then
							for i = #list, 1, -1 do
								local m = list[i]
								local id = type(m) == "table" and m[1]

								if id == nil or not getMod(id) then
									COOP.log.info("loadout: unknown attachment " .. tostring(id) .. " on " .. tostring(gun) .. " dropped (made with another mod?)")
									table.remove(list, i)
								end
							end
						end
					end
				end

				for i, w in ipairs(data) do
					if type(w) == "string" and wc and not wc[w] then
						COOP.log.info("loadout: unknown gun " .. w .. " dropped (made with another mod?)")
						data[i] = false
					end
				end
			end

			return orig(self, data, ...)
		end
	end
end

gear.install()

-- Host campaign progress for loadout screens: unlocked guns, attachments, ammo types, blueprints and money.
-- A mission started from mission select (game.loadMapNew) gets them in its finish callback, game.onLoadMapNewFinish,
-- from this machine's gamedata.iv (transferNewGameData, getMaxLevelMoney). The joiner's preload (snapshot.lua)
-- carries the host's playthrough from before that callback ran and loads without it, so the joiner's loadout screen
-- had an empty campaign: nothing unlocked, no money (playtests, "a mission the joiner hasn't played").
-- The host sends its progress once its level is set up and again whenever an unlock changes; the joiner copies it
-- into its playthrough in memory (a joiner's saves never reach the disk: sync_world.lua).
-- Money: each player spends from its own copy of the host's money on its loadout screen. The copy is reset to the
-- host's at every level start, restart and reset, as single player gives back the level start money on a restart.
--   prog (reliable): { w, m, a, b = unlock lists in the game's save format, money, start = level start }
local prog = {}
gear.prog = prog

local function pvpMatch()
	local G = COOP.native.G

	return G.PVP and G.PVP.match -- PVP keeps its own purse and shop for the match
end

-- ponytail: counts only, a lock plus an unlock in one frame goes unnoticed until the next level start.
local function progSig(pt)
	local n = #pt.unlockedWeapons + #pt.unlockedAmmoTypes + #pt.unlockedModBlueprints

	for _, m in ipairs(pt.unlockedMods) do
		n = n + (type(m) == "table" and #m.weapons or 1)
	end

	return n
end

function prog.send(start)
	local session = COOP.net.session
	local pt = COOP.native.G.game.playthrough

	if not (pt and session.isHost() and session.ready()) or pvpMatch() then
		return
	end

	prog.sig = progSig(pt)
	session.send({ t = "prog", start = start or nil, money = pt.money, w = pt:saveUnlockedWeapons(),
		m = pt:saveUnlockedMods(), a = pt:saveUnlockedAmmoTypes(), b = pt:savePlaythroughBlueprints() }, true)
end

-- replace: the host's lists and level start money as they are (level start). Otherwise only add the host's new
-- unlocks: what this joiner bought on its open loadout screen stays.
function prog.apply(msg, replace)
	local G = COOP.native.G
	local pt = G.game.playthrough

	if not pt or pvpMatch() then
		return
	end

	local merge = not replace or nil

	if replace then
		pt:loadUnlockedWeapons({ unlockedWeapons = msg.w })
		pt.money = prog.money
	else
		for _, id in ipairs(msg.w or {}) do
			pt:addUnlockedWeapon(id, true)
		end
	end

	pt:loadUnlockedMods(msg.m, merge)
	pt:loadUnlockedAmmoTypes(msg.a, merge)
	pt:loadUnlockedModBlueprints(msg.b or {}, merge)

	-- A restart gives back the playthrough the level started with: the host's, not the one from before this arrived.
	local lsd, w = G.game.levelStartData, G.game.worldObject

	if replace and lsd and w and lsd.mapID == w:getMapID() then
		lsd.playthrough = pt:save()
	end

	if replace then
		COOP.log.info(string.format("progress: host's guns=%d mods=%d ammo=%d money=%s", #(msg.w or {}), #(msg.m or {}),
			#(msg.a or {}), tostring(prog.money)))
	end
end

-- Joiner: this machine's own load can end after the host's progress arrived and overwrite it (the restart's
-- levelStartData, the reset's checkpoint), so it goes in again at the end of the load.
local function reapply()
	if prog.started and prog.last and COOP.net.session.isClient() then
		COOP.log.guard("host progress", prog.apply, prog.last, true)
	end
end

do
	local G = COOP.native.G
	local session = COOP.net.session

	session.on("prog", function(msg)
		if not session.isClient() then
			return
		end

		if msg.start then
			prog.started, prog.money = true, msg.money
		end

		prog.last = msg
		COOP.log.guard("host progress", prog.apply, msg, msg.start)
	end)

	-- A new world is coming (it carries the host's playthrough as of then): progress from the last one is stale.
	local function forget()
		if session.isClient() then
			prog.last, prog.started, prog.money = nil, nil, nil
		end
	end

	session.on("preload", forget)
	session.on("snapshot", forget)

	-- Runs at the end of every map load (new mission, next level, restart), after the finish callback set the money.
	local origStore = G.game.storeLevelStartData

	G.game.storeLevelStartData = function(...)
		reapply()
		origStore(...)
		COOP.log.guard("progress send", prog.send, true)
	end

	events:addFunctionReceiver(prog, function()
		reapply()
		COOP.log.guard("progress send", prog.send, true)
	end, game.EVENTS.RESET_FINISHED)

	table.insert(COOP.frameFns, function()
		local pt = G.game.playthrough

		if pt and session.isHost() and session.ready() then
			local s = COOP.log.guard("progress check", progSig, pt)

			if s ~= prog.sig then
				if prog.sig then
					COOP.log.guard("progress send", prog.send, false)
				end

				prog.sig = s
			end
		end
	end)

	-- Joiner: the level runs on the host's progress. This machine's gamedata.iv (best money per level, new game+
	-- unlocks, trust per level) stays its own single-player record, or its next new game would start with the host's.
	for _, name in ipairs({ "storeMaxLevelMoney", "attemptLogMiscUnlocks", "logLevelTrustLevel" }) do
		local orig = G.game[name]

		if orig then
			G.game[name] = function(...)
				if session.isClient() then
					return
				end

				return orig(...)
			end
		end
	end
end

-- Joiner: the loadout screen opens only once the host's unlocks and money for this level are in (prog with start,
-- or a snapshot, which carries the host's whole playthrough) and the host itself is in the level, plus a second to
-- be sure: opened before the host's "prog" arrived it showed the joiner's own unlocks and money (Tim, 2026-10-26).
-- Capped at 15 s. PVP has its own shop.
do
	local G = COOP.native.G
	local lsm = G.loadoutSelectionMenu
	local orig = lsm and lsm.createLoadoutMenu
	local WAIT_TEXT = "Getting the host's unlocks..."

	if orig then
		local held, since, readyAt

		session.on("snapshot", function()
			prog.viaSnapshot = true
		end)

		session.on("preload", function()
			prog.viaSnapshot = nil
		end)

		lsm.createLoadoutMenu = function(...)
			if session.isClient() and session.ready() and not (G.PVP and G.PVP.match) and not prog.passing then
				held = { n = select("#", ...), ... }
				since, readyAt = love.timer.getTime(), nil
				COOP.log.info("loadout: waiting for the host's unlocks before opening")

				return
			end

			return orig(...)
		end

		table.insert(COOP.frameFns, function()
			if not held then
				if COOP.banner == WAIT_TEXT then
					COOP.banner = nil
				end

				return
			end

			local t = love.timer.getTime()
			local sw = COOP.net.world
			local synced = (prog.started or prog.viaSnapshot) and game.worldObject and not (sw and sw.remoteLoad)

			readyAt = synced and (readyAt or t) or nil

			if (readyAt and t - readyAt >= 1) or t - since > 15 or not session.ready() then
				local h = held

				held = nil

				if not readyAt then
					COOP.log.info("loadout: no host unlocks after 15 s, opening anyway")
				end

				prog.passing = true
				COOP.log.guard("loadout menu", orig, unpack(h, 1, h.n))
				prog.passing = nil
			else
				COOP.banner = COOP.banner or WAIT_TEXT
			end
		end)
	end
end
