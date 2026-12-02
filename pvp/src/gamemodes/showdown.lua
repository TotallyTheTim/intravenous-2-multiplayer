-- Showdown (id "classic"): money, the shop and unlocks, the loadout menu, the shrinking zone.
-- Loaded by main.lua; the shared locals come from pvp.S.

local pvp = PVP
local S = pvp.S
-- The zone: a circle around a random spawn spot. It waits, then shrinks to ZONE_MIN over ZONE_SHRINK seconds.
local ZONE_WAIT = 30
local ZONE_SHRINK = 90
local ZONE_MIN = 120
local ZONE_DPS = 8 -- health per second outside it (player health ~100-120, regen is slower)
local ARMOR_PRICE = S.ARMOR_PRICE
local BASE_GUN = S.BASE_GUN
local FALLBACK_PRICE = S.FALLBACK_PRICE
local G = S.G
local NO_BUY = S.NO_BUY
local PRICE = S.PRICE
local STARTER = S.STARTER
local coop = S.coop
local now = S.now
local up = S.up

local mode = { id = "classic", label = "Showdown", lines = {
	"Earn cash, buy better gear each round.",
	"Stay inside the zone. First to %d wins.",
} }

pvp.modes[#pvp.modes + 1] = mode
pvp.modes[mode.id] = mode

-- Gun prices from the gun's own stats, the same sum for vanilla, DLC and modded guns (fitted 2026-11-04 to the old
-- hand-set table; MODLOG). damage per shot (pellets count 70 %) ^1.695 x rpm ^0.441 x biggest mag ^0.764 x
-- (armor pen + 5) ^0.366 / (shot deviation + 0.5) ^0.177. Biggest mag: the stock mag plus the gun's best magazine
-- attachment (the gun's own modOverrides, else the attachment's "+magSize"). Pellet guns: the mag counts 30 % more
-- than on a 5-shell tube (a drum Saiga dearer, a sawn-off cheaper). Gadgets and PRICE entries (MK4 free) as set.
local K, W_DMG, W_RPM, W_MAG, W_PEN, W_ACC = math.exp(-4.558), 1.695, 0.441, 0.764, 0.366, 0.177

local function magAdd(data, m)
	local o = type(data.modOverrides) == "table" and type(data.modOverrides[m]) == "table" and data.modOverrides[m].magSize
	local mod = weapons.registeredModsByID and weapons.registeredModsByID[m]

	if tonumber(o) then
		return tonumber(o)
	end

	for _, v in ipairs(mod and type(mod.valueMods) == "table" and mod.valueMods or {}) do
		if type(v) == "table" and v[1] == "magSize" and (v[3] == "+" or v[3] == nil) then
			return tonumber(v[2]) or 0
		end
	end

	return 0
end

function pvp.maxMag(data)
	local best = 0

	for _, slot in ipairs(type(data.selectableMods) == "table" and data.selectableMods or {}) do
		for _, m in ipairs(type(slot) == "table" and slot.mods or {}) do
			best = math.max(best, magAdd(data, m))
		end
	end

	return (tonumber(data.magSize) or 0) + best
end

function pvp.statPrice(data)
	local dmg, rpm = tonumber(data.damage), tonumber(data.rateOfFire)
	local pellets = math.max(1, tonumber(data.shots) or 1)
	local mag = pvp.maxMag(data)

	if not (dmg and rpm and dmg > 0 and rpm > 0 and mag > 0) then
		return nil
	end

	local p = K * (dmg * (pellets * 0.7 + 0.3)) ^ W_DMG * rpm ^ W_RPM * mag ^ W_MAG
		* ((tonumber(data.armorPenetration) or 0) + 5) ^ W_PEN / ((tonumber(data.shotDeviation) or 1) + 0.5) ^ W_ACC

	if pellets > 1 then
		p = p * (mag / 5) ^ (0.3 * W_MAG)
	end

	if p ~= p or p == math.huge then
		return nil -- odd modded stats (NaN / inf): the gun's own price field instead
	end

	return math.max(50, math.floor(p / 50 + 0.5) * 50)
end

function pvp.priceOf(id)
	local data = weapons.registeredByID[id]

	if PRICE[id] then
		return PRICE[id]
	end

	local types = weapons.TYPES or {}
	local p = data and (data.type == types.PRIMARY or data.type == types.SECONDARY) and pvp.statPrice(data)

	if p then
		return p
	end

	-- Gadgets and anything without gun stats: the price field, not getPrice: a gun that inherits from another
	-- found its parent's patched getPrice and charged the parent's PVP price.
	p = data and tonumber(data.price) or 0

	return p > 0 and p or FALLBACK_PRICE
end

-- The loadout menu asks the campaign playthrough. During a match those answers are this player's purse.
function pvp.hookMoney()
	local pt = G.game and G.game.playthrough

	-- The mod table, not true: after a hot reload (test builds) the fresh pvp hooks again (the reload took the old
	-- hooks out).
	if not pt or pt.pvpMoney == pvp then
		return
	end

	pt.pvpMoney = pvp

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

		-- Another mod's attachment not every player has: locked (pvp.modAllowed).
		if mod and not pvp.modAllowed(mod.getID and mod:getID() or mod.id) then
			return false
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

	if not camp or rawget(camp, "pvpList") == pvp or not camp.getLoadoutWeaponList then -- pvp, not true: see hookMoney
		return
	end

	camp.pvpList = pvp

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

function pvp.openLoadout()
	local lsm = G.loadoutSelectionMenu

	if pvp.phase ~= "kits" or not (pvp.match and lsm and lsm.createLoadoutMenu) or pvp.loadoutOpened then
		return
	end

	if pvp.modeDef().takeKit then
		return pvp.modeDef().takeKit()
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
	--@iv2 start
	local id = el.armorData and el.armorData.id
	--@iv2 end
	--@iv3 start
	local data = el.armorData or el.armor -- IV3 LoadoutArmorSelectionNew keeps it in .armor
	local id = data and data.id
	--@iv3 end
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
