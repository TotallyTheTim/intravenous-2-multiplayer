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

-- In a session, no "You have not unlocked this weapon yet" tip (its icon sat on your own HUD) for the gun you hold:
-- not needed with the team's unlock icons. Skipped, not marked seen, so solo play still shows it once.
local tc = COOP.native.G.tipController
local QUIET_TIPS = { lockedwep = true, uniquewep = true }

if tc then
	-- The game's own function kept across hot reloads (a flag stayed set while the reload put the original back).
	local addTip = tc.coopAddTip or tc.addTip

	tc.coopAddTip = addTip
	tc.addTip = function(self, id, ...)
		if QUIET_TIPS[id] and session.role then
			return
		end

		return addTip(self, id, ...)
	end
end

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
-- The host sends its progress once its level is set up (a fresh map, a reset, a save load), to each joiner once its
-- world is in, and again whenever an unlock changes; the joiner copies it into its playthrough in memory (a joiner's
-- saves never reach the disk: sync_world.lua) and its open loadout menu catches up (gear.refreshMenu below).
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

-- to: one joiner (nil: all of them).
function prog.send(start, to)
	local session = COOP.net.session
	local pt = COOP.native.G.game.playthrough

	if not (pt and session.isHost() and session.ready()) or pvpMatch() then
		return
	end

	prog.sig = progSig(pt)

	-- Who has this level's start: a joiner that wasn't there yet gets its own once its world is in ("loaded").
	if start and not to then
		prog.startPeers = {}

		for _, n in ipairs(session.peerIds()) do
			prog.startPeers[n] = true
		end
	elseif start and prog.startPeers then
		prog.startPeers[to] = true
	end

	session.send({ t = "prog", start = start or nil, money = pt.money, w = pt:saveUnlockedWeapons(),
		m = pt:saveUnlockedMods(), a = pt:saveUnlockedAmmoTypes(), b = pt:savePlaythroughBlueprints() }, true, to)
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
		COOP.log.guard("loadout refresh", gear.refreshMenu)
	end)

	-- A joiner that joined after this level's start was sent (into a level loaded from a save, or mid-level) gets
	-- its own once its world is in. Only those: a second start would reset everyone's purse to the host's, minus
	-- what the host already spent on its loadout screen.
	session.on("loaded", function(msg)
		if session.isHost() and msg.n and not (prog.startPeers and prog.startPeers[msg.n]) then
			COOP.log.guard("progress send", prog.send, true, msg.n)
		end
	end)

	session.onPlayer(function(event, n)
		if event == "left" and prog.startPeers then
			prog.startPeers[n] = nil -- back under the same ID: a new joiner
		end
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

	local function loadEnded()
		reapply()
		COOP.log.guard("progress send", prog.send, true)
	end

	events:addFunctionReceiver(prog, loadEnded, game.EVENTS.RESET_FINISHED)
	events:addFunctionReceiver(prog, loadEnded, game.EVENTS.FINISHED_LOAD) -- a save load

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

-- The loadout screen opens at once on every machine (Tim, 2026-11-04): holding a joiner's menu until the host's
-- "prog" arrived cost seconds at every level start. Instead the open menu catches up in place whenever prog comes
-- in (and on the host when a joiner's purchase unlocks something), and a confirm drops what the host's unlocks
-- don't allow. PVP has its own shop.
do
	local G = COOP.native.G
	local lsm = G.loadoutSelectionMenu
	local session = COOP.net.session

	local function ptEvents()
		local pt = G.game.playthrough
		local mt = pt and G.getmetatable(pt)

		return mt and type(mt.__index) == "table" and mt.__index.EVENTS
	end

	local function usable(id)
		return id and G.game.getWeaponUnlocked(id) and gear.allowsGun(id) and true or false
	end

	-- fn(slot index, the slot's level default), in initLoadoutSlots' order: the player type's slot groups, each
	-- { weapon type, count, default ID or one per slot }.
	local function eachSlot(fn)
		local i = 0

		for _, g in ipairs(lsm:getLoadoutSlotData() or {}) do
			for k = 1, g[2] or 0 do
				i = i + 1
				fn(i, type(g[3]) == "table" and g[3][k] or g[3])
			end
		end
	end

	-- The open menu shows the unlocks and money as they are now. Each gun item takes its lock flag only when built
	-- (setWeapon) and the game clears it only for the buyer's own purchase (attemptBuy), so a gun unlocked elsewhere
	-- stayed unselectable. MONEY_CHANGED is what every price tag, mod/ammo element and the money display listen to.
	function gear.refreshMenu()
		local f = lsm and lsm.loadoutMenuOpen and not lsm.creating and lsm.loadoutFrame
		local ev = ptEvents()

		if not (f and f.isValid and f:isValid() and f.slotScrollers and ev) or pvpMatch() then
			return
		end

		local changed = 0

		for _, sc in pairs(f.slotScrollers) do
			for _, it in ipairs(sc.weaponItems or {}) do
				local w = it.weapon
				local locked = w and not G.game.getWeaponUnlocked(w:getID()) or nil

				if w and (it.locked or nil) ~= locked then
					it.locked = locked
					changed = changed + 1

					if not locked then
						events:fire(ev.WEAPON_BOUGHT, w) -- the game's own after-purchase update of that item
					end

					it:doFullVisualUpdate()
				end
			end
		end

		-- A slot left empty because its default wasn't unlocked when the menu opened takes it now. A slot the player
		-- emptied (false) stays empty, and picks stay as they are: a prog sent before this player's own purchase
		-- reached the host lacks it for a moment. The confirm sorts out what's still locked then.
		local slots = lsm.loadoutSlots

		eachSlot(function(i, def)
			if slots[i] == nil and usable(def) and not lsm.loadoutWeapons[def] then
				lsm:setLoadoutSlot(i, def, true, true)
			end
		end)

		events:fire(ev.MONEY_CHANGED, 0)

		if changed > 0 then
			COOP.log.info("loadout: open menu updated, " .. changed .. " gun(s) changed lock state")
		end
	end

	-- Confirm: a pick the host's unlocks don't allow (opened before prog came in, or outside the host's whitelist)
	-- falls back to that slot's level default when that one is allowed and not already picked, else the slot is
	-- empty. Attachments and ammo types go through the game's own filter (loadSelectedMods/loadSelectedAmmo keep
	-- only unlocked ones; a dropped ammo type means the gun's default ammo).
	local function dropLocked()
		local slots = lsm.loadoutSlots

		eachSlot(function(i, def)
			local id = slots[i]

			if id and not usable(id) then
				local to = def ~= id and usable(def) and not lsm.loadoutWeapons[def] and def or false

				lsm.loadoutWeapons[id] = nil
				slots[i] = to

				if to then
					lsm.loadoutWeapons[to] = true
				end

				COOP.log.info(string.format("loadout: %s isn't unlocked for the team, slot %d gets %s", id, i, tostring(to or "nothing")))
			end
		end)

		local s = lsm:saveLoadout()

		lsm:loadSelectedMods(s.mods or {})
		lsm:loadSelectedAmmo(s.ammo or {})
	end

	local origClose = lsm and lsm.closeAndGiveLoadout

	if origClose then
		lsm.closeAndGiveLoadout = function(self, ...)
			if session.isClient() and session.ready() and not pvpMatch() then
				COOP.log.guard("loadout fallback", dropLocked)
			end

			return origClose(self, ...)
		end
	end

	-- The cutscene action's "customize this weapon" step (prologue_3_2 tutorial) indexes the built menu
	-- (loadoutWeaponPreviews): only onto a menu that did open.
	local action = G.cutscenePart and G.cutscenePart.registeredActionsByID.open_loadout
	local origStart = action and action.start

	if origStart then
		action.start = function(self, ...)
			local id = self.customizeWeaponID

			if not id then
				return origStart(self, ...)
			end

			lsm:createLoadoutMenu()

			if lsm.loadoutMenuOpen and lsm.loadoutWeaponPreviews and G.weapons:getData(id) then
				COOP.log.guard("loadout customize step", function()
					local w = lsm:verifyPreviewWeapon(id)

					lsm:setLoadoutSlot(w:getType(), w:getID(), true)
					lsm:switchToCustomization(w)
				end)
			end
		end
	end
end

-- Team weapon unlocks (MODLOG item 20): extracting unlocks what every player holds, not just this machine's player.
-- The campaign is the host's playthrough (joiners run on a copy, "prog" above), and only the host finishes levels
-- (sync_world.lua), so the host's game.attemptLogUnlockedWeapons (world.transferLevelData, the
-- unlock_carried_weapons cutscene action) also unlocks its copies' guns; the change detector above sends the result
-- to the joiners. Copies carry their owner's guns and attachments ("loadout", sync_players.lua).
-- One check for both the unlock and the HUD's unlock icon (pointer.lua), so the icon shows exactly what extracting
-- gains on this machine. Never an ID outside the host's whitelist (item 13) or not registered here (modded guns).
-- apply: unlock them; else stop at the first one. Returns whether there was any.
local function heldUnlocks(p, apply)
	local G = COOP.native.G
	local pt, found = G.game.playthrough, false

	if not pt then
		return false
	end

	for _, w in ipairs(p and p.weapons or {}) do
		local id = w:getID()

		if gear.allowsGun(id) and G.weapons.registeredByID[id] then
			if not G.game.getWeaponUnlocked(id) then
				if not apply then
					return true
				end

				found = true
				pt:addUnlockedWeapon(id)
			end

			for _, m in ipairs(w:getMods() or {}) do
				if not m:getUniversalUnlock() and gear.allowsMod(m:getID()) and not pt:getModUnlocked(m, w) then
					if not apply then
						return true
					end

					found = true
					pt:unlockMod(m, w)
				end
			end
		end
	end

	return found
end

-- p holds something that extracting would unlock on this machine. Campaign with money only (the loadout's unlocks),
-- not on maps that block unlocks (maps.lua getPreventWeaponUnlocks), not in a PVP match.
function gear.wouldUnlock(p)
	local G = COOP.native.G
	local game = G.game
	local w = game.worldObject
	local mc = w and w.getMapConfig and w:getMapConfig()

	if not (p and not p.dead and game.campaign and game.getUsesMoney() and mc) or mc:getPreventWeaponUnlocks() or pvpMatch() then
		return false
	end

	return heldUnlocks(p) and true or false
end

do
	local G = COOP.native.G
	local orig = G.game.attemptLogUnlockedWeapons

	if orig then
		G.game.attemptLogUnlockedWeapons = function(...)
			orig(...)

			if not G.game.campaign or pvpMatch() then
				return
			end

			for _, r in ipairs(COOP.players.api.remotes()) do
				if COOP.log.guard("team unlocks", heldUnlocks, r, true) then
					COOP.log.info("unlocks: extracted with player " .. tostring(r.coopNet) .. "'s gear")
				end
			end
		end
	end
end

-- Shop purchases are team unlocks (Tim, 2026-11-04): a gun, attachment or ammo type bought on any player's loadout
-- screen unlocks for everyone, and only the buyer pays. Money: every player spends from its own copy of the host's
-- purse (prog above), so the buyer's copy is charged by the game's own buy and nobody else's is touched.
-- A joiner's purchase goes to the host ("buy"), which unlocks it free in its playthrough (the campaign) and passes the
-- notice on; the change detector above then sends the unlock to every joiner. The host's own purchases reach the
-- joiners the same way. Everyone gets a notice: "Tim unlocked Red dot (sight) for P320 RX (handguns)".
--   buy (reliable, buyer -> host -> everyone else): { k = "w" | "m" | "a", id, gun = weapon ID for "m" }
do
	local G = COOP.native.G
	local session = COOP.net.session

	local function low(s)
		return tostring(s or ""):lower()
	end

	local function gunNames(id)
		local d = G.weapons.registeredByID[id]
		local cat = d and d.category and G.weapons.CATEGORIES_LIST[d.category]
		local kind = cat and cat.header or d and G.weapons.TYPE_NAMES[d.type]

		return d and d.name or tostring(id), low(kind)
	end

	-- The mod's header on that gun ("Sight"), from the gun's selectableMods.
	local function modCategory(id, gun)
		local d = G.weapons.registeredByID[gun]

		for _, c in ipairs(d and d.selectableMods or {}) do
			for _, m in ipairs(c.mods or {}) do
				if (type(m) == "table" and (m.id or m[1]) or m) == id then
					return low(c.header and c.header.header)
				end
			end
		end

		return ""
	end

	local function text(msg)
		local who = session.playerName(msg.n)

		if msg.k == "w" then
			local name, kind = gunNames(msg.id)

			return COOP.T("%s unlocked %s (%s)", who, name, kind)
		elseif msg.k == "a" then
			local a = G.ammo and G.ammo.getConfig and G.ammo.getConfig(msg.id)

			return COOP.T("%s unlocked %s (%s)", who, a and a:getDisplayMenuFull() or tostring(msg.id), COOP.T("ammo"))
		end

		local m = G.weapons.getModData(msg.id)
		local gun, kind = gunNames(msg.gun)

		return COOP.T("%s unlocked %s (%s) for %s (%s)", who, m and m:getDisplayFull() or tostring(msg.id),
			modCategory(msg.id, msg.gun), gun, kind)
	end

	local function rgb(hex)
		local r, g, b = tostring(hex):match("^#(%x%x)(%x%x)(%x%x)$")

		return r and { tonumber(r, 16) / 255, tonumber(g, 16) / 255, tonumber(b, 16) / 255 } or nil
	end

	local function notice(msg)
		COOP.notify(text(msg), 6, rgb(session.playerColor(msg.n)))
	end

	-- Host: a joiner's purchase into the campaign, free. Only what this machine has registered (the whitelist is this
	-- machine's gear) and nothing already unlocked. Returns whether it was valid.
	local function unlock(msg)
		local pt = G.game.playthrough

		if msg.k == "w" then
			if not G.weapons.registeredByID[msg.id] then
				return false
			end

			if not pt:getWeaponUnlocked(msg.id) then
				pt:addUnlockedWeapon(msg.id)
			end
		elseif msg.k == "a" then
			if not (G.ammo and G.ammo.getConfig and G.ammo.getConfig(msg.id)) then
				return false
			end

			if not pt:isAmmoTypeUnlocked(msg.id) then
				pt:unlockAmmoType(msg.id)
			end
		else
			local m = G.weapons.getModData(msg.id)

			if not (m and G.weapons.registeredByID[msg.gun]) then
				return false
			end

			local w = { getID = function() return msg.gun end } -- unlockMod and getModUnlocked only read the ID

			if not pt:getModUnlocked(m, w) then
				pt:unlockMod(m, w)
			end
		end

		return true
	end

	local function live(pt)
		return pt == G.game.playthrough and G.game.campaign and session.ready() and not pvpMatch()
	end

	session.on("buy", function(msg)
		if not live(G.game.playthrough) or not (msg.k == "w" or msg.k == "m" or msg.k == "a") then
			return
		end

		if session.isHost() then
			if not unlock(msg) then
				COOP.log.info("buy: player " .. tostring(msg.n) .. "'s " .. tostring(msg.id) .. " isn't registered here, ignored")

				return
			end

			for _, n in ipairs(session.peerIds()) do
				if n ~= msg.n then
					session.send(msg, true, n)
				end
			end

			COOP.log.guard("loadout refresh", gear.refreshMenu)
		end

		notice(msg)
	end)

	local function bought(pt, msg)
		if not live(pt) then
			return
		end

		local okGun = msg.k ~= "w" or gear.allowsGun(msg.id)

		if not (okGun and (msg.k ~= "m" or gear.allowsMod(msg.id) and gear.allowsGun(msg.gun))) then
			return -- outside the host's whitelist: stays this joiner's own until the next level start
		end

		session.send(msg, true)
		msg.n = session.myId()
		notice(msg)
	end

	-- The playthrough class (shared by every playthrough object): hooked once one exists. PVP's shop wraps the
	-- object's own methods on top and is skipped above (pvpMatch).
	local hooked

	table.insert(COOP.frameFns, function()
		local pt = G.game.playthrough
		local mt = not hooked and pt and G.getmetatable(pt)
		local cls = mt and type(mt.__index) == "table" and mt.__index

		if not (cls and cls.buyWeapon and cls.buyMod and cls.buyAmmoType) then
			return
		end

		hooked = true

		local buyWeapon, buyMod, buyAmmoType = cls.buyWeapon, cls.buyMod, cls.buyAmmoType

		function cls.buyWeapon(self, w, ...)
			buyWeapon(self, w, ...)
			COOP.log.guard("team buy", bought, self, { t = "buy", k = "w", id = w:getID() })
		end

		function cls.buyMod(self, m, w, ...)
			buyMod(self, m, w, ...)
			COOP.log.guard("team buy", bought, self, { t = "buy", k = "m", id = m:getID(), gun = w:getID() })
		end

		function cls.buyAmmoType(self, id, ...)
			buyAmmoType(self, id, ...)
			COOP.log.guard("team buy", bought, self, { t = "buy", k = "a", id = id })
		end
	end)
end
