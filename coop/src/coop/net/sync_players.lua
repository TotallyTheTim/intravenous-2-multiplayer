-- Player sync, symmetric on both sides: each side owns its local player (slot 1, moved by its own keyboard/
-- mouse/pad) and shows the other side's player in slot 2, driven by a "net" input source.
--   ps  (unreliable, COOP.PS_RATE Hz, 12 by default): position, velocity, move axes, look angle -> feeds the
--       remote's source, plus a position correction toward where the owner is now (position + velocity * age).
--   act (reliable): discrete actions (fire, aim, reload, melee, sprint, weapon select, prone), replayed on the
--       remote actor through the same playerActor methods the game's input calls.
--   hp  (reliable, relayed): this machine's own player's health/death. Each player owns itself: its copies
--       elsewhere only lose health or die through this (hits on a copy go to its owner, coop/net/hits.lua).

local sp = {
	-- ps per second: COOP.PS_RATE, read at every send so another mod can change it (PVP may want 60). 30 Hz was a
	-- third of all traffic (netcap.py, 2026-10-28); between packets the copy walks on the streamed move axes.
	PS_RATE = 12,
	-- Past PS_FULL_UPTO players the rate drops as PS_FULL_UPTO / players, never under PS_MIN: the host relays every
	-- joiner's ps to every other joiner, so its upload grows with players^2 (8 players at 12 Hz: 6 Hz each).
	PS_FULL_UPTO = 4,
	PS_MIN = 4,
	SNAP_DIST = 64, -- farther than this from the reported position: teleport
	LERP = 15, -- otherwise close the gap at this rate per second (0.25 a frame at 60 fps, as before)
	LEAD_MAX = 0.25, -- aim at position + velocity * (packet age + half the round trip), at most this many seconds
	-- Copy smoothing, tuned with test3_move.py (frame traces of both screens at 0-150 ms simulated lag):
	STILL_SPEED = 5, -- px/s: below this the owner stands still (no prediction)
	SPEED_CAP = 1.5, -- the copy moves at most this times the owner's speed ...
	CATCH_UP = 40, -- ... plus this many px/s (to close a gap while the owner stands)
	BACK_SPEED = 15, -- px/s: at most this fast against the owner's direction (overshoot after a turn or stop)
	DEAD_ZONE = 0.5, -- px: closer than this the copy stays put (was 2: copies stopped up to 2 px off)
	HP_RATE = 0.2, -- check for a change this often
	HP_KEEP = 1, -- unchanged health still goes out this often
	timer = 0,
	hpTimer = 0,
	states = {}, -- latest ps per remote player (network ID -> msg)
	-- Host, by player key (session.playerKey: Steam ID, the same across rejoins):
	--   records: each joiner's whole player (actor save: spot, health, loadout, keys, down) as of the last save.
	--            Kept in the save file under "coop" too, so a reload gives every joiner its own player back.
	--   plans:   how each joiner's player comes back the next time it spawns here: { rec = record } (reload,
	--            quickload, rejoin), { carry = loadout } (new level, restart) or nil (a new player: level spawn,
	--            nothing in hand, full health).
	--   startCarry: each joiner's loadout as of the start of this level (what a restart gives back).
	records = {},
	plans = {},
	startCarry = {},
	--   downCarries: each joiner's loadout as of its last down ("dcarry"); endCarries: those still down at the level
	--   end, which the next level gives them instead of what the body has left.
	downCarries = {},
	endCarries = {},
	ownDownCarry = nil, -- every machine: this screen's player's loadout as of its last down
	SAVE_VERSION = 1,
	START_WINDOW = 10, -- level seconds after a new level's start in which a joiner's start loadout is taken
	carries = {}, -- joiner: every player's loadout from the last snapshot (network ID -> carry)
	awaiting = {}, -- host: joiners that haven't loaded the world they were sent yet (network ID -> true)
	applying = false, -- true while applying a teammate's own health/death to its copy here
}
COOP.net.players = sp

local session = COOP.net.session
local context = COOP.context
local P = COOP.players
local CONTROLLER = inputService.INPUT_TYPES.CONTROLLER
-- Replayed actions take the game's keyboard paths: on the controller paths reload/drop/NVG/holster open
-- hold-menus (shared game states that take over this screen's input). Aim comes from the replayed look angle.
local KEYBOARD = inputService.INPUT_TYPES.KEYBOARD

-- Every playerActor method the game's key binds / pad actions call (key_binds.lua, input_joystick.lua),
-- except movement/aim (streamed), slow-mo (host world only), weapon/ammo selection (the game's menus: the
-- result is sent as "wep"), the climb key (vaults are sent as "climb", door key actions as "dact") and weapon
-- drops (sent as "wdrop" once the drop happened: a replayed key could drop a different gun or none).
-- Replayed actions whose result depends on where the player stands (see the "act" handler).
local POSITIONED = { handleFireKey = true, attemptMelee = true, handleDropArmor = true, attemptUnloadNearbyWeapons = true }

local ACTIONS = {
	"handleFireKey", "handleFireKeyRelease", "handleAimKey", "handleAimKeyRelease",
	"attemptReload", "attemptReloadRelease", "attemptMelee", "attemptMeleeRelease",
	"attemptSprintStart", "attemptSprintEnd", "attemptProne",
	"handleWeaponHolster", "handleWeaponHolsterRelease",
	"handleDropArmor", "attemptSwitchFiremode",
	"attemptEndSwitchFiremode", "attemptWhistle",
	"attemptUnloadNearbyWeapons", "attemptNightvision", "handleNVGUseRelease", "attemptUseMic", "attemptUseMicEnd",
}

function sp.online()
	return session.ready() and game.worldObject ~= nil
end

-- Input source for a remote player's slot while online: move axes and aim from that player's latest ps.
function sp.source(n)
	return {
		name = "net",
		net = true,
		netId = n,
		read = function(self, out)
			local s = sp.states[n]

			if s then
				-- A cutscene step turned this copy (sync_world pose hold): it keeps that angle until the scene ends.
				local held = COOP.net.world and COOP.net.world.poseLook and COOP.net.world.poseLook(n)
				local look = held or s.look

				out.axes.leftx, out.axes.lefty = s.mx, s.my
				out.axes.rightx, out.axes.righty = math.cos(look), math.sin(look)
			end

			return true
		end,
	}
end

local function moveAxes(p)
	local top = p.getTopSpeed and p:getTopSpeed() or 0

	if top <= 0 then
		return 0, 0
	end

	local mx, my = (p.xVel or 0) / top, (p.yVel or 0) / top
	local m = math.sqrt(mx * mx + my * my)

	if m < 0.15 then
		return 0, 0
	elseif m > 1 then
		return mx / m, my / m
	end

	return mx, my
end

local sendWeapon, reconcile, FREE

-- The owner's ammo for the gun in hand: { weapon ID, rounds loaded, reserve of its type }.
local function ammoOf(p)
	local w = p.weapon

	if not w or not w.getID then
		return nil
	end

	return w:getID(), w.mag, w.ammoType and p.ammo and p.ammo[w.ammoType]
end

-- A copy holds its owner's ammo. Each screen's copy spent its own rounds and could run dry (or fail a replayed
-- reload) while its owner still had ammo: it stopped shooting on that screen, and goons fell over from bullets
-- nobody saw fire (playtest 2026-10-14). Only for the same gun: mid-switch the numbers belong to the other one.
local function takeAmmo(r, wid, mag, reserve)
	local w = r and r.weapon

	if not (w and wid and w.getID and w:getID() == wid) then
		return
	end

	if mag and w.mag ~= mag then
		w.mag = mag
	end

	if reserve and w.ammoType and r.ammo and r.ammo[w.ammoType] ~= nil and r.ammo[w.ammoType] ~= reserve and r.setAmmo then
		COOP.log.guard("copy reserve ammo", r.setAmmo, r, w.ammoType, reserve)
	end
end

local function sendState()
	local p = P[1]

	if not p or p.dead or p ~= game.playerActor then
		return
	end

	local mx, my = moveAxes(p)
	local ax, ay = COOP.net.own.attention(p)
	local wid, mag, reserve = ammoOf(p)
	local vx, vy = 0, 0

	if p.body and not p.body:isDestroyed() then
		vx, vy = p.body:getLinearVelocity()
	end

	-- Our world isn't running (pause menu, loadout screen, waiting for a teammate): the level clock stood still since
	-- the last state. The ownership referee hands what we own to someone whose world runs (coop/net/own.lua).
	local lt = game.levelTime

	sp.paused = lt ~= nil and lt == sp.lastLevelTime
	sp.lastLevelTime = lt

	session.send({
		t = "ps",
		x = math.floor(p.x + 0.5), -- whole units: a double costs 9 bytes, a small integer 1-3
		y = math.floor(p.y + 0.5),
		vx = math.floor(vx + 0.5),
		vy = math.floor(vy + 0.5),
		mx = mx,
		my = my,
		look = p.targetLookAngRad or p:getViewAngleRad(),
		ad = math.floor(p:getAimData():getMouseDistance()),
		ax = ax, -- attention point: the host's ownership referee (coop/net/own.lua)
		ay = ay,
		fz = sp.paused or nil,
		wid = wid, -- ammo of the gun in hand (takeAmmo)
		mg = mag,
		rs = reserve,
		st = p.state and p.state.id,
		-- The look (animVar): "player" masked, "plyhair" bare-headed (maps, the balaclava cutscene). Copies start on
		-- their type's default, so a teammate wore the mask on one screen only (Tim's playtest 2026-11-22). "" = nil.
		av = p.animVar or "",
		vi = p.state and p.state.id == "player_vent" and p.state.targetIndex or nil, -- tile along the vent shaft
		-- Closet object id while entering/hiding: copies that missed the interact still look outside (PVP 2026-10-23).
		ci = p.state and p.state.CLOSET and p.state.getCloset and p.state:getCloset() and p.state:getCloset().getID and p.state:getCloset():getID() or nil,
	}, false)
end

-- Teammates' crosshairs: the distance from the body comes from the one shared aim data, i.e. this screen's
-- mouse. Use the distance that teammate aims at instead (ps.ad).
-- Only drawn with the F8 debug view on: a dot showing where someone else aims gave them away (PVP: "someone is
-- aiming at me, but from where?"). The sprite alpha override applies when think() rebuilds the sprites.
do
	local crosshair = COOP.native.G.gui.getClassTable("WeaponCrosshair")
	local origUpdate = crosshair and crosshair.updateCrosshair
	local origDraw = crosshair and crosshair.draw

	local function mate(self)
		local owner = self.weaponOwner

		return owner and owner ~= P[1] and owner.coopNet
	end

	if origUpdate then
		crosshair.updateCrosshair = function(self, ...)
			local n = mate(self)
			local s = n and sp.states[n]

			if n then
				self:setSpriteAlphaOverride(COOP.log.visible and 1 or 0)
			end

			if not (s and s.ad) then
				return origUpdate(self, ...)
			end

			self.mouseDistance = s.ad
			self:verifyHit()
		end
	end

	if origDraw then
		-- the reload / spread circles are drawn here, not as sprites
		crosshair.draw = function(self, ...)
			if mate(self) and not COOP.log.visible then
				return
			end

			return origDraw(self, ...)
		end
	end
end

-- Weapon in hand and its ammo type, sent when either changes; the other side plays the normal holster/draw.
local lastWep

local function weaponKey(p)
	local w = p.weapon

	if not w then
		return "none"
	end

	return tostring(w:getID()) .. "/" .. tostring(w.getAmmoType and w:getAmmoType())
end

sendWeapon = function()
	local p = P[1]

	if not p or p.dead or p ~= game.playerActor or p.targetWeapon then
		return
	end

	local key = weaponKey(p)

	if key ~= lastWep then
		lastWep = key

		local w, index = p.weapon, nil

		for i, other in ipairs(p.weapons) do
			if other == w then
				index = i
			end
		end

		session.send({ t = "wep", i = index, id = w and w:getID(), ammo = w and w.getAmmoType and w:getAmmoType() }, true)
	end
end

session.on("wep", function(msg)
	local r = P.api.actorFor(msg.n)

	if not r or r.dead or not msg.i then
		return
	end

	local w = r.weapons[msg.i]

	if not w or w:getID() ~= msg.id then
		w = nil

		for _, other in ipairs(r.weapons) do
			if other:getID() == msg.id then
				w = other
			end
		end
	end

	-- A gun the copy never got: a cutscene's (give_cutscene_weapon / give_weapon arm game.playerActor only, so the
	-- owner holds cutscene_mk23 and its copy here stayed empty-handed, Tim 2026-10-31). Made the way the scene makes
	-- it, and dropped again once the owner holds something else.
	if not w and msg.id and weapons.registeredByID and weapons.registeredByID[msg.id] then
		w = COOP.log.guard("copy gets the owner's gun", function()
			local gun = weapons:instantiate(msg.id)

			gun.coopFromStream = true
			context.run(r, KEYBOARD, r.addWeapon, r, gun, false, true)

			return gun
		end)
	end

	if not w then
		return
	end

	for _, other in ipairs(r.weapons) do
		if other.coopFromStream and other ~= w then
			COOP.log.guard("copy drops a streamed gun", function()
				context.run(r, KEYBOARD, r.removeWeapon, r, other, false)
				other:remove()
			end)

			break
		end
	end

	context.run(r, KEYBOARD, function()
		if r.weapon ~= w and r.targetWeapon ~= w then
			r:beginWeaponSwitch(w)
		end

		if msg.ammo and w.getAmmoType and w:getAmmoType() ~= msg.ammo and w.switchAmmoType then
			w:switchAmmoType(msg.ammo)
		end
	end)
end)

events:addFunctionReceiver(sp, function()
	lastWep = nil -- new world: resend
	sp.lastInv = nil
end, game.EVENTS.FINISHED_LOAD)

-- Dropped weapons. A dropped gun is a new world object whose ID each machine counts on its own, so "pick up
-- object X" meant a different gun (or none) elsewhere. Every dropped gun gets a network tag (coopWid) that
-- is the same on all machines: a player's drop is tagged by its owner and sent as "wdrop" (exact spot); the
-- other machines drop the same weapon from their copy of that player and give it that tag. A goon's drop
-- happens on every machine (deaths/knockouts come from the host) and is tagged from the goon's ID.
--   wdrop (reliable, relayed): { wid, typ = weapon type ID, x, y, w = weapon:save(), d = death drop,
--     am, an = ammo ID and count of the death drop's ammo box (tag wid .. "a") }
local lastDropped = nil -- dropped_weapon object created by the drop in progress
local dropSeq = 0

do
	local objects = COOP.native.G.objects
	local origCreate = objects.create

	objects.create = function(class, ...)
		local o = origCreate(class, ...)

		if class == "dropped_weapon" then
			lastDropped = o
		elseif class == "throwing_knife" then
			sp.newKnives[#sp.newKnives + 1] = { o = o, at = love.timer.getTime() }
		end

		return o
	end

	-- Tags survive saves, so a joiner loading the host's world knows them too: guns, goons' keys, thrown knives.
	for _, name in ipairs({ "dropped_weapon", "keycard", "keychain", "throwing_knife", "ammo_pickup" }) do
		local cls = objects.getClassData(name)
		local origSave, origLoad = cls and cls.save, cls and cls.load

		if origSave and origLoad then
			cls.save = function(self, ...)
				local data = origSave(self, ...)

				if data then
					data.coopWid = self.coopWid
				end

				return data
			end

			cls.load = function(self, data, ...)
				self.coopWid = data and data.coopWid
				return origLoad(self, data, ...)
			end
		end
	end
end

local goon = actor.registeredByID and actor.registeredByID.goon
local origGoonDrop = goon and goon.dropWeapon

if origGoonDrop then
	function goon.dropWeapon(self, ...)
		local obj = origGoonDrop(self, ...)

		if obj and self.getID and self:getID() then
			obj.coopWid = "npc:" .. self:getID()
		end

		return obj
	end
end

-- Loose rounds next to a dropped gun, as the game drops ammo it can't carry (playerActor.dropOverflowAmmo).
local function ammoBox(id, n, x, y, wid)
	local o = COOP.native.G.objects.create("ammo_pickup")

	o:setPos(x + 8, y)
	o:assignID()
	o:setAmmo(id, n)
	o:onPlacedIntoMap()
	o.coopWid, o.coopDeath = wid, true

	return o
end

-- A death drop: the player's whole reserve for the dropped gun goes into a box beside it, tagged like the gun.
local function dropReserve(p, gun, msg)
	local id = gun.weapon and gun.weapon:getAmmoType()
	local n = id and id ~= "unused" and p:getAmmo(id) or 0

	gun.coopDeath = true

	if n > 0 then
		p:removeAmmo(id, n)
		ammoBox(id, n, msg.x, msg.y, msg.wid .. "a")
		msg.am, msg.an = id, n
	end
end

-- Killed for good (coop/revive.lua: bled out or out of lives; in PVP every down, lives are 0): the gun in hand
-- hits the floor as it was, with this player's reserve for it in an ammo box next to it, for anyone to take.
-- Only the player's own machine drops; copies get it as one "wdrop" (d = death, am/an = the box).
-- A level that ends with this player still dead gives it back what it had when it went down (sp.takeDownCarry).
function sp.deathDrop(p)
	local w = p == P[1] and sp.online() and p.weapon

	if not w or not w.getAmmoType or (w.canDrop and not w:canDrop()) then
		return
	end

	sp.deathDropping = true
	-- noOverflow: the reserve goes in one tagged box; the game's own overflow boxes would only be on this screen.
	-- noEquip: a body doesn't draw its next gun (that brought the weapon HUD back on a spectating screen).
	COOP.log.guard("death drop", p.dropWeapon, p, w, true, true)
	sp.deathDropping = false
end

-- Wrapped again after every mod has loaded, so this is the outermost wrapper: a mod that drops on its own path
-- (dualwield splits a pair and drops one gun) still gets its gun tagged and sent. Only the outermost call sends.
local dropDepth = 0

local function wrapDrop(origPlayerDrop)
	return function(self, w, ...)
		if dropDepth > 0 then
			return origPlayerDrop(self, w, ...)
		end

		lastDropped = nil
		dropDepth = dropDepth + 1
		local r = { pcall(origPlayerDrop, self, w, ...) }
		dropDepth = dropDepth - 1

		if not r[1] then
			error(r[2], 0)
		end

		local obj = lastDropped

		if obj and self == P[1] and not context.inSwap() and not sp.applyingDrop and sp.online() then
			dropSeq = dropSeq + 1
			obj.coopWid = session.myId() .. ":" .. dropSeq

			-- The gun as it was (mag, chamber, mods, ammo type): the floor copies used to start with default ammo.
			local msg = { t = "wdrop", wid = obj.coopWid, typ = w and w:getID(), x = obj.x, y = obj.y, w = obj.weapon and obj.weapon:save() }

			if sp.deathDropping then
				msg.d = true
				COOP.log.guard("death drop ammo", dropReserve, self, obj, msg)
			end

			session.send(msg, true)
		elseif obj and self ~= P[1] and P.api.isCoopPlayer(self) and not sp.applyingDrop and sp.online() then
			-- A teammate's copy dropping on its own (swap on a replayed pickup, death): only the owner's wdrop puts
			-- a gun on the floor, else the floor got an extra one and the next wdrop took the wrong gun.
			COOP.log.guard("remove copy's drop", obj.remove, obj)
		end

		return unpack(r, 2)
	end
end

local coopDrop = wrapDrop(playerActor.dropWeapon)

playerActor.dropWeapon = coopDrop

events:addFunctionReceiver({}, function()
	if playerActor.dropWeapon ~= coopDrop then
		coopDrop = wrapDrop(playerActor.dropWeapon)
		playerActor.dropWeapon = coopDrop
	end
end, game.EVENTS.POST_MODS_LOADED)

-- Thrown knives: every machine throws its own copy (the throw is a replayed action), and each lands where its own
-- world sends it. A knife that hit a goon still standing on the thrower's screen but already dead on another's flew on
-- there and lay somewhere else (playtest 2026-10-14). Each knife gets the same tag everywhere (thrower, throw number)
-- and the thrower's machine says where it came to rest. Tagged, it's picked up by tag too, like a dropped gun.
--   knife (reliable, relayed): { wid, x, y }
sp.newKnives, sp.knifeSeq, sp.myKnives = {}, {}, setmetatable({}, { __mode = "k" })

local function tagKnives()
	local now = love.timer.getTime()

	for i = #sp.newKnives, 1, -1 do
		local k = sp.newKnives[i]
		local o, t = k.o, k.o.thrower
		local n = t and P.api.isCoopPlayer(t) and P.api.netId(t)

		if n then
			sp.knifeSeq[n] = (sp.knifeSeq[n] or 0) + 1
			o.coopWid = "k" .. n .. ":" .. sp.knifeSeq[n]

			if t == P[1] then
				sp.myKnives[o] = true
			end
		end

		-- Thrown by a player, or a knife some other way (a save's, an NPC's): decided within a second.
		if n or t or now - k.at > 1 or o._isValid == false then
			table.remove(sp.newKnives, i)
		end
	end

	for o in pairs(sp.myKnives) do
		if o._isValid == false or not o.coopWid then
			sp.myKnives[o] = nil
		elseif o.collided and sp.online() then
			sp.myKnives[o] = nil
			session.send({ t = "knife", wid = o.coopWid, x = math.floor(o.x + 0.5), y = math.floor(o.y + 0.5) }, true)
		end
	end
end

session.on("knife", function(msg)
	local o = msg.n ~= session.myId() and sp.findDropped(msg.wid)

	if o and o.x and ((o.x - msg.x) ^ 2 + (o.y - msg.y) ^ 2) > 4 then
		if o.body and not o.body:isDestroyed() then
			o.body:setLinearVelocity(0, 0)
			o.body:setPosition(msg.x, msg.y)
		end

		COOP.log.guard("knife spot", o.setPos, o, msg.x, msg.y)
	end
end)

events:addFunctionReceiver({}, function()
	sp.newKnives, sp.knifeSeq = {}, {}
end, game.EVENTS.FINISHED_LOAD)

-- Night vision on a teammate's copy: only the flag. The whole thing ran on the copy and put its NVG light cone (aimed
-- with this screen's crosshair) and the NVG screen effect on this screen (playtest 2026-10-14: "a flashlight from
-- the crosshair").
for _, name in ipairs({ "enableNVG", "disableNVG" }) do
	local orig = playerActor[name]

	if orig then
		playerActor[name] = function(self, ...)
			if sp.online() and self ~= P[1] and P.api.isCoopPlayer(self) then
				self.nvgActive = name == "enableNVG"

				return
			end

			return orig(self, ...)
		end
	end
end

-- With only the flag on, the game stopped moving the copy's normal view cone (it moves the NVG cone instead), so
-- the cone froze where NVG went on: a second, stale light scene on this screen until NVG went off again.
do
	local orig = playerActor.updateViewConePosition

	function playerActor.updateViewConePosition(self, ...)
		if self.nvgActive and sp.online() and self ~= P[1] and P.api.isCoopPlayer(self) then
			self.nvgActive = false
			local ok, err = pcall(orig, self, ...)
			self.nvgActive = true

			if not ok then
				error(err, 0)
			end

			return
		end

		return orig(self, ...)
	end
end

-- DLC armor (Supporter Pack) exists only in its owners' games. A teammate wearing it crashed loadArmor here
-- (armor.instantiate of an unknown id) before loadWeapons ran, so their copy spawned with no guns.
-- Unknown armor loads as none; loadWeapons already skips unknown guns.
do
	local orig = playerActor.loadArmor
	local byID = COOP.native.G.armor.registeredByID

	function playerActor.loadArmor(self, data, ...)
		if data and data.armor and not byID[data.armor.id] then
			COOP.log.info("armor " .. tostring(data.armor.id) .. " isn't in this game (DLC?): loaded without it")
			data.armor = nil
		end

		return orig(self, data, ...)
	end
end

session.on("wdrop", function(msg)
	local r = P.api.actorFor(msg.n)

	if not r or r == P[1] or not msg.typ or sp.findDropped(msg.wid) then
		return
	end

	-- The gun is made from its type, not taken from the copy: after a same-type swap (pick up a Deagle, drop
	-- your Deagle) the copy's Deagle is the new one. The copy's inventory follows the owner's "loadout".
	lastDropped = nil
	sp.applyingDrop = true
	COOP.log.guard("wdrop gun", function()
		COOP.native.G.weapons:instantiate(msg.typ):makeWorldObject(msg.x, msg.y)
	end)
	sp.applyingDrop = false

	local gun = lastDropped

	if gun then
		gun.coopWid = msg.wid
		gun:setPos(msg.x, msg.y)

		-- The owner's mag, chamber and mods, through the game's own loader (it swaps in a fresh weapon).
		if msg.w and msg.w.id == msg.typ then
			COOP.log.guard("wdrop gun state", gun.loadWeaponData, gun, { weapon = msg.w })
		end
	end

	if msg.d then
		if gun then
			gun.coopDeath = true
		end

		-- Dead players send no "loadout": their copy here still held the gun.
		local held = r.getWeaponByClass and r:getWeaponByClass(msg.typ)

		if held then
			COOP.log.guard("death drop: copy lets go", function()
				-- No next gun to hand, as on the owner's side (deathDrop).
				r:removeWeapon(held, true)
				held:remove()
			end)
		end

		if msg.am and (msg.an or 0) > 0 then
			COOP.log.guard("death drop ammo box", ammoBox, msg.am, msg.an, msg.x, msg.y, msg.wid .. "a")
		end
	end
end)

-- The world object with this network tag, if this machine has it.
function sp.findDropped(wid)
	for _, o in ipairs(game.worldObject and game.worldObject.objects or {}) do
		if o.coopWid == wid and o._isValid ~= false then
			return o
		end
	end
end

-- What each player carries is decided on their own machine: when the weapon list or ammo types change
-- (pickup, drop, swap with a gun on the floor), the copies elsewhere load the same loadout ("loadout",
-- coop/net/sync_world.lua). Replayed pickups alone drifted apart over a long mission.
-- Attachments count too: a mod added or removed mid-level (dualwield drops one gun of a pair: same gun id, akimbo
-- mod gone) changed nothing else, so the copies kept the old gun. Sorted: the key must not change with mod order.
local function modsKey(w)
	local ids = {}

	for _, m in ipairs(w.getMods and w:getMods() or {}) do
		ids[#ids + 1] = tostring(m.getID and m:getID() or m.id)
	end

	table.sort(ids)

	return table.concat(ids, "+")
end

local function inventoryKey(p)
	local parts = {}

	for _, w in ipairs(p.weapons or {}) do
		-- A cutscene's gun (give_cutscene_weapon: cutscene_mk23) isn't gear: its "loadout" made every copy reload the
		-- owner's saved gear (removeWeapons + loadInterLevelData) and dropped the copy's gun for the whole scene
		-- (runs 10-11: copy "none" during the walk). The copy gets it through "wep" instead.
		if not tostring(w:getID()):find("^cutscene_") then
			parts[#parts + 1] = tostring(w:getID()) .. "/" .. tostring(w.getAmmoType and w:getAmmoType()) .. "/" .. modsKey(w)
		end
	end

	return table.concat(parts, ",")
end

local function sendInventory()
	local p = P[1]

	if not p or p.dead or p ~= game.playerActor or p.targetWeapon then
		return
	end

	local key = inventoryKey(p)

	if key ~= sp.lastInv then
		local first = sp.lastInv == nil

		sp.lastInv = key

		if not first then
			local carry = {}

			COOP.log.guard("inventory save", p.saveInterLevelData, p, carry)
			session.send({ t = "loadout", data = carry }, true)
		end
	end
end

-- Posture. Replayed actions are fire-and-forget: if the copy can't do it at that moment (mid-action, input
-- briefly off) it stays different for good (seen: a prone host shown standing). The owner streams its state
-- and the copy is corrected when it has disagreed for a moment, through the game's own transitions.
FREE = { player_main_state = true, player_prone = true }

-- States a player walks around in: its copy keeps to the reported position there too. Carrying or dragging a body
-- wasn't in it, so a copy carrying a body drifted from its owner for good (the body with it).
local FOLLOW = { player_main_state = true, player_prone = true, player_carrying_body = true, player_grabbing_body = true }

reconcile = function(r, s, dt)
	local mine, theirs = r.state and r.state.id, s.st

	if not theirs or mine == theirs then
		r.coopMismatch = 0

		return
	end

	r.coopMismatch = (r.coopMismatch or 0) + dt

	if r.coopMismatch < 0.6 then
		return
	end

	-- The owner crawled into a vent but the replayed interact missed, so the copy stood outside it while its
	-- owner was in the vent (PVP, 2026-10-22). It climbs in through the nearest entry; the tile sync in
	-- sp.update moves it along the shaft.
	if theirs == "player_vent" and FREE[mine] and r.coopMismatch >= 1 then
		r.coopMismatch = 0

		local best, bestD = nil, 200 * 200

		for _, o in ipairs(game.worldObject and game.worldObject.objects or {}) do
			if o.getInside and o.ventShaft then
				local d = (o.x - r.x) ^ 2 + (o.y - r.y) ^ 2

				if d < bestD then
					best, bestD = o, d
				end
			end
		end

		if best then
			COOP.log.info("P" .. tostring(r.coopNet) .. " copy missed the vent -> climbing in")
			context.run(r, KEYBOARD, function()
				best:getInside(r)
			end)
		end

		return
	end

	-- Same for closets: int often returned "no option" while the owner was already inside, so the copy stood
	-- in the open next to the closet (PVP logs 2026-10-23). Prefer the streamed closet id, else nearest.
	if (theirs == "player_closet" or theirs == "player_closet_enter") and FREE[mine] and r.coopMismatch >= 1 then
		r.coopMismatch = 0

		local closet = s.ci and game.getObjectByID(s.ci)

		if not (closet and closet.getInside) then
			local best, bestD = nil, 120 * 120

			for _, o in ipairs(game.worldObject and game.worldObject.objects or {}) do
				if o.class == "closet" and o.getInside then
					local cx, cy = o.x, o.y

					if o.getCenter then
						cx, cy = o:getCenter()
					end

					local d = (cx - (s.x or r.x)) ^ 2 + (cy - (s.y or r.y)) ^ 2

					if d < bestD then
						best, bestD = o, d
					end
				end
			end

			closet = best
		end

		if closet then
			COOP.log.info("P" .. tostring(r.coopNet) .. " copy missed the closet -> climbing in")
			context.run(r, KEYBOARD, function()
				closet:getInside(r)
			end)
		end

		return
	end

	-- The owner moves freely but the copy is stuck in some action or pose (seen: shown sitting while standing):
	-- put it back on its feet; the prone toggle above settles the rest.
	if FREE[theirs] and not FREE[mine] and r.coopMismatch >= 2 then
		r.coopMismatch = 0
		COOP.log.info("P" .. tostring(r.coopNet) .. " copy stuck in " .. tostring(mine) .. " -> standing up")
		COOP.log.guard("unstick", function()
			r:setState(r:getStateObject(r.startState))
			P.api.standUp(r)
		end)

		return
	elseif not (FREE[mine] and FREE[theirs]) and not (theirs == "player_main_state" and mine == "player_closet") then
		return -- give a running action time to finish
	end

	r.coopMismatch = 0

	context.run(r, KEYBOARD, function()
		if FREE[mine] and FREE[theirs] then
			r:attemptProne() -- toggles between standing and prone
		elseif theirs == "player_main_state" and mine == "player_closet" then
			r.state:handleInteract() -- step out
		else
			return
		end

		if COOP.DEBUG then
			COOP.log.info("posture: " .. tostring(mine) .. " -> " .. tostring(theirs))
		end
	end)
end

-- Door poses on a teammate's copy (sync_world "dact" on a door it doesn't own): a timed kick, and lockpicking.
-- The real lockpick states can't run on a copy: they unlock the door when their timer ends and need a door peek
-- side (the old player_lockpicking_enter crash). So the copy stays in its normal state and wears the owner's
-- streamed lockpick state (ps.st) as the same torso animations, and drops them as soon as the owner's state moves
-- on or its stream goes quiet (left, froze, a level load): a pose never outlives its owner's.
local PICK = { player_lockpicking_enter = "ANIM_LOCKPICK_ENTER", player_lockpicking = "ANIM_LOCKPICK",
	player_breaking_lock = "ANIM_LOCKPICK", player_lockpicking_leave = "ANIM_LOCKPICK_FINISH" }
local PICK_RATE = { ANIM_LOCKPICK_ENTER = 1 / 0.5, ANIM_LOCKPICK = 1, ANIM_LOCKPICK_FINISH = 1 / 0.8 } -- state lengths
local PICK_STALE = 1.5 -- seconds without a ps

local function doorPose(r, s, dt)
	local G = COOP.native.G
	local av = r.getAvatar and r:getAvatar()

	if not av then
		return
	end

	local torso, types = G.playerAvatar.SECTIONS.TORSO, G.tdas.ANIMATION_TYPES
	local free = not r.dead and r.state and FREE[r.state.id]

	if r.coopKickT then
		r.coopKickT = r.coopKickT - dt

		if r.coopKickT <= 0 then
			r.coopKickT = nil

			if free and av:getCurAnim(torso) == G.playerActor.ANIM_KICK_TORSO then
				r:goToAimAnimation()
			end
		end
	end

	local key = free and r.state.id == "player_main_state" and s and love.timer.getTime() - (s.at or 0) < PICK_STALE
		and PICK[s.st] or nil

	if key and r.coopPickDoor and not r.coopPickOffset then
		local d = r.coopPickDoor

		-- The real state draws the player shifted toward the door (door.adjustLockpickOffset).
		if d.adjustLockpickOffset and d.body and d:isValid() then
			COOP.log.guard("lockpick offset", d.adjustLockpickOffset, d, r)
		end

		r.coopPickOffset = true
	end

	if key ~= r.coopPick then
		r.coopPick = key

		if key then
			local loop = key == "ANIM_LOCKPICK"

			av:setAnimation(G.playerAvatar[key], PICK_RATE[key], loop and types.RANDOMFRAME + types.LOOP or types.PLAYONCE, true)
		else
			if r.coopPickOffset and (free or r.dead) then
				av:setDrawOffset(0, 0)
			end

			r.coopPickDoor, r.coopPickOffset = nil, nil

			local cur = av:getCurAnim(torso)

			if free and (cur == G.playerAvatar.ANIM_LOCKPICK_ENTER or cur == G.playerAvatar.ANIM_LOCKPICK
				or cur == G.playerAvatar.ANIM_LOCKPICK_FINISH) then
				r:goToAimAnimation()
			end
		end
	elseif key == "ANIM_LOCKPICK" and av:getCurAnim(torso) ~= G.playerAvatar.ANIM_LOCKPICK then
		-- A replayed aim key or weapon setup on the copy set its torso back while the owner still picks.
		av:setAnimation(G.playerAvatar.ANIM_LOCKPICK, 1, types.RANDOMFRAME + types.LOOP, true)
	end
end

-- Vaults. Sprinting into a low wall or window vaults on its own (no key), so it is sent when it starts: the
-- copy is put on the same spot facing the same way, and the game's own wall check + climb do the rest.
local origSetState = playerActor.setState

-- Closets: bashing out is the climb key inside a closet. It is sent as "cbash" (the copies bash out too), and
-- anyone bashing out of a closet takes everyone hiding in it along: your own player bashes out with them.
local function closetOf(p)
	return p.state and p.state.id == "player_closet" and p.state.getCloset and p.state:getCloset() or nil
end

local function bashOut(p)
	context.run(p, KEYBOARD, function()
		p.state:handleClimb()
	end)
end

function playerActor.setState(self, state, ...)
	local own = self == P[1] and self == game.playerActor and not context.inSwap() and sp.online()

	if state and state.id == "player_climbing_over_wall" and own then
		-- The vault itself too (start, end, height, wall type): a copy whose own wall search failed (another
		-- player type, its gun, a spot a few units off) still vaults (Tim's IV1 playtest 2026-11-22: copies just
		-- slid through walls and doorways).
		--@iv2 start
		local c = self.climbCoords or {}
		local wall = type(c[6]) == "table" and c[6].id or nil

		session.send({ t = "climb", x = self.x, y = self.y, lx = self.lookNormalX, ly = self.lookNormalY,
			c = c[1] and { c[1], c[2], c[3], c[4], c[5] } or nil, w = wall }, true)
		--@iv2 end
		--@iv3 start
		-- IV3: handleClimb clears climbCoords (resetClimbableWall) right before this setState, so the vault is read
		-- off the climbing state itself: start, end, duration (normal / fast / high) and the wall. Every message
		-- before this fix had no coords and copies never vaulted (they slid through, pushed back and forth).
		local c = self.climbCoords or {}
		local wallData = state.climbWallData or c[6]
		local wall = type(wallData) == "table" and wallData.id or nil

		session.send({ t = "climb", x = self.x, y = self.y, lx = self.lookNormalX, ly = self.lookNormalY,
			c = c[1] and { c[1], c[2], c[3], c[4], c[5] } or nil, w = wall,
			s = state.startX and { state.startX, state.startY, state.endX, state.endY, state.startClimbDuration } or nil }, true)
		--@iv3 end
	end

	local bashing = state and state.id == "player_closet_bashing" and P.api.isCoopPlayer(self) and closetOf(self)

	if bashing and own then
		session.send({ t = "cbash" }, true)
	end

	-- Peek/lockpick states take their door's peek side on entry. The game only enters them when there is one
	-- (getCanPeek), but a door a teammate opened, bashed or swung in between has none: onEntered died on the nil
	-- normals and the next update crashed (player_lockpicking_enter, enterTime nil). Don't enter the state then.
	if state and state.getPeekAngle and state.object and state.object.getPeekSide and not state.object:getPeekSide(self) then
		COOP.log.info("no peek side for " .. tostring(state.id) .. ", not entering it")

		if self.state and self.state.getPeekAngle then
			self:returnToNormal()
		end

		return
	end

	local r = { pcall(origSetState, self, state, ...) }

	if not r[1] then
		error(r[2], 0)
	end

	local me = P[1]

	if bashing and me and me ~= self and not me.dead and closetOf(me) == bashing then
		-- Usually from inside a teammate's replay (a swap), where the send above doesn't fire for us.
		if sp.online() then
			session.send({ t = "cbash" }, true)
		end

		COOP.log.guard("bash out together", bashOut, me)
	end

	return unpack(r, 2)
end

session.on("cbash", function(msg)
	local r = P.api.actorFor(msg.n)

	if r and r ~= P[1] and not r.dead and closetOf(r) then
		COOP.log.guard("closet bash replay", bashOut, r)
	end
end)

--@iv3 start
-- The owner's vault as it was (msg.s: start, end, duration), on the copy: same path, same length, same animation.
-- Latency: the message left when the owner's vault started, so the copy starts skipped ahead by half the ping and
-- plays the animation that much faster: both land at the same moment (Tim 2026-12-01: start the copy where the
-- owner is now). Skipping is capped at 40 % of the vault.
function sp.replayVault(r, msg)
	local sx, sy, ex, ey, dur = unpack(msg.s)
	local main = r:getStateObject("player_main_state")
	local st = r:getStateObject("player_climbing_over_wall")

	if not (main and st and r.avatar) then
		return false
	end

	if r.state ~= main and r.returnToNormal then
		r:returnToNormal()
	end

	local NG = COOP.native.G
	local playerAvatar, tdas = NG.playerAvatar, NG.tdas
	local wall = msg.w and walls and walls.getData and walls:getData(msg.w) or false
	local ping = tonumber(session.pingTo(msg.n)) or 0
	local skip = math.min(dur * 0.4, math.max(0, ping / 2000))
	local anim, playback = playerAvatar.ANIM_CLIMB_OVER_WALL, main.climbPlayback

	if dur >= (main.climbDurationHigh or 2) then
		anim, playback = playerAvatar.ANIM_CLIMB_OVER_HIGH_WALL, 0.4
	elseif main.climbDurationFast and math.abs(dur - main.climbDurationFast) < 0.01 then
		playback = main.climbPlaybackFast
	end

	r:attemptCancelReload()
	st:setClimbDuration(dur)
	st:setStartPos(sx, sy)
	st:setEndPos(ex, ey)
	st:setClimbWallData(wall)
	r.avatar:setAnimation(anim, playback * dur / math.max(0.05, dur - skip), tdas.ANIMATION_TYPES.PLAYONCE, true)
	r:resetClimbableWall()
	r:setState(st)
	st.climbDuration = dur - skip -- the state's own update moves the copy along start -> end by this countdown

	return r.state == st
end

--@iv3 end
session.on("climb", function(msg)
	local r = P.api.actorFor(msg.n)

	if not r or r.dead then
		return
	end

	r:setPos(msg.x, msg.y)
	r.lookNormalX, r.lookNormalY = msg.lx, msg.ly

	context.run(r, KEYBOARD, function()
		--@iv2 start
		local ok = r.state and r.state.handleClimb and r:findClimbableWall() and r.state:handleClimb()
		local how = "own wall check"

		-- Its own check found nothing: the owner's vault as it was.
		local wall = not ok and type(msg.c) == "table" and msg.w and walls and walls.getData and walls:getData(msg.w)

		if wall and tonumber(msg.c[5]) then
		--@iv2 end
		--@iv3 start
		-- IV3: the wall check is a physics sensor that needs two frames (setupClimbEval -> evalClimbableWall), so
		-- a copy can't check on the spot (IV2: findClimbableWall). Replay the owner's vault as it was.
		local ok, how = false, "owner's coords"

		if type(msg.s) == "table" and tonumber(msg.s[5]) then
			ok, how = COOP.log.guard("climb replay", sp.replayVault, r, msg), "owner's vault"
		elseif type(msg.c) == "table" and tonumber(msg.c[5]) then
		--@iv3 end
			if not (r.state and r.state.canClimb) and r.returnToNormal then
				r:returnToNormal()
			end

			--@iv2 start
			r.climbCoords = { msg.c[1], msg.c[2], msg.c[3], msg.c[4], msg.c[5], wall }
			r.climbAvailable = true
			ok = r.state and r.state.handleClimb and r.state:handleClimb()
			how = "owner's coords"
			--@iv2 end
			--@iv3 start
			-- [6] is the wall for a wall vault, false for an obstacle (IV3 setupClimbEval). Filled in place: the
			-- game copies into this table and keeps it.
			local wall = msg.w and walls and walls.getData and walls:getData(msg.w) or false
			local c = r.climbCoords or {}

			c[1], c[2], c[3], c[4], c[5], c[6] = msg.c[1], msg.c[2], msg.c[3], msg.c[4], msg.c[5], wall
			r.climbCoords = c
			r.climbAvailable = true

			if r.state and r.state.handleClimb then
				r.state:handleClimb()
			end

			ok = r.state and r.state.id == "player_climbing_over_wall" -- handleClimb returns nothing in IV3
			--@iv3 end
		end

		if COOP.DEBUG or not ok then
			--@iv2 start
			COOP.log.info("climb replay P" .. tostring(msg.n) .. ": " .. (ok and ("vaulting (" .. how .. ")") or "no vault"))
			--@iv2 end
			--@iv3 start
			COOP.log.info("climb replay P" .. tostring(msg.n) .. ": " .. (ok and ("vaulting (" .. how .. ")") or ("no vault: coords="
				.. tostring(type(msg.c) == "table" and msg.c[5]) .. " state=" .. tostring(r.state and r.state.id)
				.. " avail=" .. tostring(r.climbAvailable))))
			--@iv3 end
		end
	end)
end)

-- Host: this joiner's player still lives in the world before a reset or load (its new world, a snapshot or the reset
-- alongside, isn't in yet). Its states describe that old world: after a team wipe and R, the respawned copy snapped to
-- the last "ps" (where the joiner died) and the snapshot then loaded the joiner there (Steam report 2026-10-28).
local function oldWorld(n)
	return sp.awaiting[n] or COOP.net.snapshot.pending[n]
end

--@iv3 start
-- Copy smoothing strategies (frame-trace experiments, test3_smooth.py). sp.STRAT picks one; test builds can switch it at
-- runtime. Fields: lead = share of the prediction (position + velocity * (packet age + half ping)), still = no prediction
-- for a standing owner, lerp = gap closed per second, cap = never faster than the owner (1.5x + 40 px/s), back = px/s
-- allowed against the owner's direction (nil: free), dz = dead zone px, snapAll = replayed keys teleport the copy when
-- more than 4 px off (the original), interp = show the owner this many s in the past from received positions (no
-- guessing), decay = prediction tau (s), steer = move at the owner's velocity plus a correction, adaptBack = back speed
-- grows with the error.
sp.STRATS = {
	[0] = { name = "original", lead = 1, lerp = 15, dz = 2, snapAll = true },
	{ name = "capped prediction (shipped 0.1.6)", lead = 1, still = true, lerp = 15, cap = true, back = 15, dz = 0.5 },
	{ name = "no prediction", lead = 0, lerp = 15, cap = true, dz = 0.5 },
	{ name = "half prediction", lead = 0.5, still = true, lerp = 15, cap = true, back = 15, dz = 0.5 },
	{ name = "interpolation buffer", interp = 0.1, lerp = 30, cap = true, dz = 0.5 },
	{ name = "decaying prediction", lead = 1, decay = 0.1, still = true, lerp = 15, cap = true, back = 15, dz = 0.5 },
	{ name = "fast catch-up", lead = 1, still = true, lerp = 25, cap = true, back = 15, dz = 0.5 },
	{ name = "slow catch-up", lead = 1, still = true, lerp = 8, cap = true, back = 15, dz = 0.5 },
	{ name = "velocity steering", lead = 1, still = true, steer = 8, cap = true, back = 15, dz = 0.5 },
	{ name = "adaptive pull-back", lead = 1, still = true, lerp = 15, cap = true, back = 15, adaptBack = true, dz = 0.5 },
	-- Hybrids (round 2). net: prediction fades out when position updates arrive late or go missing (Tim's idea);
	-- lerpNear/lerpFar: gentle when close (keeps the path), fast when far (keeps the position); wp: walk the received
	-- positions in order (no corner cutting), catch = extra speed per second of backlog, endLead = prediction past the
	-- last one; combo: strategy for a good / bad connection.
	[10] = { name = "half prediction + net-adaptive", lead = 0.5, still = true, lerp = 15, cap = true, back = 15, dz = 0.5, net = true },
	[11] = { name = "full prediction + net-adaptive", lead = 1, still = true, lerp = 15, cap = true, back = 15, dz = 0.5, net = true },
	[12] = { name = "fast catch-up + net-adaptive", lead = 1, still = true, lerp = 25, cap = true, back = 15, dz = 0.5, net = true },
	[13] = { name = "half prediction + fast catch-up", lead = 0.5, still = true, lerp = 25, cap = true, back = 15, dz = 0.5 },
	[14] = { name = "3/4 prediction, medium catch-up", lead = 0.75, still = true, lerp = 20, cap = true, back = 15, dz = 0.5 },
	[15] = { name = "distance catch-up, half prediction", lead = 0.5, still = true, lerpNear = 8, lerpFar = 30, cap = true, back = 15, dz = 0.5 },
	[16] = { name = "distance catch-up, full + net", lead = 1, still = true, lerpNear = 8, lerpFar = 30, cap = true, back = 15, dz = 0.5, net = true },
	[17] = { name = "waypoints", wp = true, catch = 4, endLead = 0.5, dz = 0.5 },
	[18] = { name = "waypoints + prediction + net", wp = true, catch = 6, endLead = 1, dz = 0.5, net = true },
	[19] = { name = "switch: fast (good net) / capped (bad net)", combo = { 6, 1 } },
	-- Smoothed capped prediction (round 3, Tim: "more visually correct but technically worse positioned isn't that bad").
	-- smooth = the predicted target glides toward each new prediction with this time constant (s) instead of jumping
	-- with every packet; lerpSlow/lerpFast = correction rate for a standing / running owner (blend up to lerpRef px/s).
	[20] = { name = "capped + light smoothing", lead = 1, still = true, smooth = 0.05, lerpSlow = 6, lerpFast = 15, lerpRef = 150, cap = true, back = 15, dz = 0.5 },
	[21] = { name = "capped + medium smoothing", lead = 1, still = true, smooth = 0.1, lerpSlow = 4, lerpFast = 14, lerpRef = 150, cap = true, back = 15, dz = 0.5 },
	[22] = { name = "capped + heavy smoothing", lead = 1, still = true, smooth = 0.18, lerpSlow = 3, lerpFast = 12, lerpRef = 150, cap = true, back = 12, dz = 0.5 },
	-- Ping-scaled (round 4, Tim: "more smoothing and more prediction based on ping"). pingSmooth = { low, high }: the
	-- smoothing time constant goes from low (ping ~0) to high (ping 600 ms); leadPing: the prediction may reach half the
	-- ping + 0.15 s (up to 0.5 s) instead of a flat 0.25 s; leadSmooth: the prediction also covers the smoothing's own
	-- delay (its time constant), so smoothing doesn't add lag.
	[23] = { name = "light smoothing, scales with ping", lead = 1, still = true, pingSmooth = { 0.04, 0.16 }, lerpSlow = 6, lerpFast = 15, lerpRef = 150, cap = true, back = 15, dz = 0.5 },
	[24] = { name = "ping-scaled smoothing + prediction", lead = 1, still = true, pingSmooth = { 0.04, 0.16 }, leadPing = true, lerpSlow = 6, lerpFast = 15, lerpRef = 150, cap = true, back = 15, dz = 0.5 },
	[25] = { name = "ping-scaled + predicts the smoothing delay", lead = 1, still = true, pingSmooth = { 0.04, 0.16 }, leadPing = true, leadSmooth = true, lerpSlow = 6, lerpFast = 15, lerpRef = 150, cap = true, back = 15, dz = 0.5 },
}
sp.STRAT = 20 -- light smoothing (Tim 2026-12-01; /smooth <n> in chat switches it on this screen)
sp.hist = {} -- network ID -> last received positions { t, x, y } (interpolation buffer)

local function histAt(n, t)
	local h = sp.hist[n]

	if not h or #h == 0 then
		return nil
	end

	if t <= h[1][1] then
		return h[1][2], h[1][3]
	end

	for i = #h, 1, -1 do
		local a = h[i]

		if a[1] <= t then
			local b = h[i + 1]

			if not b then
				return a[2], a[3]
			end

			local k = (t - a[1]) / math.max(1e-6, b[1] - a[1])

			return a[2] + (b[2] - a[2]) * k, a[3] + (b[3] - a[3]) * k
		end
	end
end

-- Connection quality for player n, 0..1: 1 while position updates come on time (12/s), falling as the newest one gets
-- older than expected or updates went missing in the last second.
local function netQuality(n, now)
	local h = sp.hist[n]

	if not h or #h < 2 then
		return 1
	end

	local age = now - h[#h][1]
	local gaps = 0

	for i = #h, 2, -1 do
		if now - h[i][1] > 1 then
			break
		end

		if h[i][1] - h[i - 1][1] > 0.15 then
			gaps = gaps + 1
		end
	end

	local q = 1 - math.max(0, age - 0.12) / 0.2 - gaps * 0.25

	return math.max(0, math.min(1, q))
end

sp.netQuality = netQuality

-- Waypoint following: the copy walks the received positions in order (r.coopWp = sequence number reached).
local function followWaypoints(r, s, st, dt, now, q)
	local h = sp.hist[r.coopNet]

	if not h or #h == 0 then
		return false
	end

	local reached = r.coopWp or 0
	local backlog, nextP = 0, nil

	for _, p in ipairs(h) do
		if p[4] > reached then
			nextP = nextP or p
			backlog = backlog + 1
		end
	end

	local vx, vy = s.vx or 0, s.vy or 0
	local speed = math.sqrt(vx * vx + vy * vy)
	local tx, ty

	if nextP then
		tx, ty = nextP[2], nextP[3]
	else
		local lead = speed < sp.STILL_SPEED and 0 or math.min(sp.LEAD_MAX, now - (s.at or now)) * st.endLead * (st.net and q or 1)

		tx, ty = s.x + vx * lead, s.y + vy * lead
	end

	local dx, dy = tx - r.x, ty - r.y
	local d = math.sqrt(dx * dx + dy * dy)

	if d > sp.SNAP_DIST then
		r:setPos(s.x, s.y)
		r.coopWp = h[#h][4]

		return true
	end

	-- at the owner's speed, faster with a backlog of waypoints (each ~1/12 s behind), a minimum to finish a stop
	local v = math.max(speed, 40) * (1 + st.catch * backlog / 12)
	local step = v * dt

	if nextP and d <= step then
		r:setPos(tx, ty)
		r.coopWp = nextP[4]
	elseif d > (st.dz or 0.5) then
		local k = math.min(1, step / d)

		r:setPos(r.x + dx * k, r.y + dy * k)
	end

	return true
end

-- Move copy r toward its owner's reported state s (one frame).
function sp.follow(r, s, dt)
	local st = sp.STRATS[sp.STRAT] or sp.STRATS[1]
	local now = love.timer.getTime()
	local q = netQuality(r.coopNet, now)

	if st.combo then
		st = sp.STRATS[q >= 0.9 and st.combo[1] or st.combo[2]]
	end

	if st.wp then
		followWaypoints(r, s, st, dt, now, q)

		return
	end

	local half = (session.pingTo(r.coopNet) or COOP.net.transport.rtt() or 0) / 2000
	local vx, vy = s.vx or 0, s.vy or 0
	local speed = math.sqrt(vx * vx + vy * vy)
	local tx, ty

	if st.interp then
		tx, ty = histAt(r.coopNet, now - st.interp)
		tx, ty = tx or s.x, ty or s.y
	else
		local smooth = st.smooth

		if st.pingSmooth then
			smooth = st.pingSmooth[1] + (st.pingSmooth[2] - st.pingSmooth[1]) * math.min(1, half / 0.3)
		end

		local leadMax = st.leadPing and math.min(0.5, half + 0.15) or sp.LEAD_MAX
		local lead = math.min(leadMax, now - (s.at or now) + half + (st.leadSmooth and smooth or 0)) * (st.lead or 0)

		if st.net then
			lead = lead * q
		end

		if st.still and speed < sp.STILL_SPEED then
			lead = 0
		elseif st.decay then
			lead = st.decay * (1 - math.exp(-lead / st.decay))
		end

		tx, ty = s.x + vx * lead, s.y + vy * lead
	end

	local smooth = st.smooth

	if st.pingSmooth then
		smooth = st.pingSmooth[1] + (st.pingSmooth[2] - st.pingSmooth[1]) * math.min(1, half / 0.3)
	end

	if smooth then
		-- the target glides: a new packet's prediction no longer moves it in one step
		if not r.coopTx or (r.coopTx - tx) ^ 2 + (r.coopTy - ty) ^ 2 > sp.SNAP_DIST ^ 2 then
			r.coopTx, r.coopTy = tx, ty
		else
			local a = 1 - math.exp(-dt / smooth)

			r.coopTx, r.coopTy = r.coopTx + (tx - r.coopTx) * a, r.coopTy + (ty - r.coopTy) * a
		end

		tx, ty = r.coopTx, r.coopTy
	end

	local dx, dy = tx - r.x, ty - r.y
	local d = math.sqrt(dx * dx + dy * dy)

	if d > sp.SNAP_DIST then
		r:setPos(s.x, s.y)

		return
	end

	if d <= (st.dz or 0.5) then
		return
	end

	local mx, my

	if st.steer then
		mx, my = (vx + dx * st.steer) * dt, (vy + dy * st.steer) * dt
	else
		local lerp = st.lerp

		if not lerp and st.lerpSlow then
			lerp = st.lerpSlow + (st.lerpFast - st.lerpSlow) * math.min(1, speed / st.lerpRef)
		elseif not lerp then
			lerp = st.lerpNear + (st.lerpFar - st.lerpNear) * math.min(1, d / 20)
		end
		local k = math.min(1, dt * lerp)

		mx, my = dx * k, dy * k
	end

	if st.cap then
		local step = math.sqrt(mx * mx + my * my)
		-- Never faster than the owner could go (a sprint start jumped the copy 7 px in one frame, the owner moves ~1),
		-- and only crawling back against the owner's own direction (prediction overshoot after a turn or stop).
		local cap = (speed * sp.SPEED_CAP + sp.CATCH_UP) * dt

		if st.back and speed >= sp.STILL_SPEED and mx * vx + my * vy < 0 then
			cap = (st.adaptBack and st.back + math.max(0, d - 10) * 10 or st.back) * dt
		end

		if step > cap and step > 0 then
			mx, my = mx * cap / step, my * cap / step
		end
	end

	r:setPos(r.x + mx, r.y + my)
end

--@iv3 end
session.on("ps", function(msg)
	if not oldWorld(msg.n) then
		msg.at = love.timer.getTime()
		sp.states[msg.n] = msg
		--@iv3 start

		local h = sp.hist[msg.n] or {}

		sp.histSeq = (sp.histSeq or 0) + 1
		h[#h + 1] = { msg.at, msg.x, msg.y, sp.histSeq }

		if #h > 30 then
			table.remove(h, 1)
		end

		sp.hist[msg.n] = h
		--@iv3 end
	end
end)

-- Local actions -> remote replay.
-- Wrapped again once every mod has loaded, so this stays the outermost wrapper: a weapon mod that replaces one of
-- these outright (a Workshop gun pack's own attemptReload, without calling the old one) dropped the "act", and the
-- teammates never saw that player reload. Only the outermost call sends (actDepth).
local actDepth, actWrapped = 0, {}

-- The copy replays a key without the game's gates (its input is always on, it has no tutorial blacklist, no
-- weapon wheel, no fire-angle limit), so a click blocked here still fired the copy on the other screens: flash,
-- sound and bullets on tutorial maps, in cutscenes and teammate-wait freezes, on a weapon wheel pick (2026-11-04).
-- Fire/aim with a gun go out only if the click reached the gun (onLeftClick/onRightClick): every gate the game has
-- or gets sits before that. The gun's own checks (cooldown, empty mag, reload) still run on the copy as before.
local WEAPON_CLICK = { handleFireKey = "onLeftClick", handleAimKey = "onRightClick" }

-- Without a gun, fire/aim are punch/kick; with the melee key, the game's gates in front of the state
-- (player_controller handleFireKey/handleAimKey/attemptMelee, player_main_state handleMelee/handleKick).
local function strikeAllowed(self, name)
	local ids = playerActor.ACTION_IDS

	if not self.inputEnabled or self.dead or self:hasActionBlacklist(ids.AGGRESSIVE) then
		return false
	end

	if name == "attemptMelee" then
		return not self:hasActionBlacklist(ids.WEAPONINTERACT)
	end

	-- The state's own gates (tutorial and cutscene states can't kick or punch): the click did nothing here, but the
	-- copies (always in the main state) kicked on every other screen.
	local st = self.state

	if not self.weapon and name == "handleAimKey" and not (st and st.canKick) then
		return false
	end

	if not self.weapon and name == "handleFireKey" and st and st.melee == false then
		return false
	end

	-- An open weapon wheel takes the click (fire picks, aim cancels).
	if self.weaponSelection and not self.targetWeapon then
		return name == "handleFireKey" and not self.weapons[self.weaponSelection]
	end

	return true
end

local function wrapAction(name, orig)
	local f = function(self, ...)
		if actDepth > 0 then
			return orig(self, ...)
		end

		local msg

		if self == P[1] and self == game.playerActor and not context.inSwap() and sp.online() then
			-- Exact aim and spot ride along so a replayed shot leaves where it left here, not where the
			-- last 30 Hz state put it.
			local wid, mag, reserve = ammoOf(self)

			-- And the ammo as it was before the action: the copy fires (or reloads) from the same count.
			msg = { t = "act", a = name, arg = (...), look = self.targetLookAngRad, x = self.x, y = self.y,
				wid = wid, mg = mag, rs = reserve }
		end

		local click = msg and WEAPON_CLICK[name]
		local wep = click and self.weapon and self.weapon[click] and self.weapon
		local own, reached

		if wep then
			-- Instance-level stand-in for the call only; own = a gun's own instance method, if it had one.
			local real = wep[click]

			own = rawget(wep, click)
			wep[click] = function(...)
				reached = true

				return real(...)
			end
		elseif msg and (click or name == "attemptMelee") and not strikeAllowed(self, name) then
			msg = nil
		end

		-- A prone press that changed nothing here (a scripted state, mid-action: the IV1 prologue's player_dummy) went
		-- out anyway, and the copy lay down for good: reconcile leaves a copy alone while its owner is scripted
		-- (Tim's DLC playtest 2026-11-22). Prone is sent after the call, only when the posture changed.
		local prone = msg and name == "attemptProne"
		local was = prone and (tostring(self.standState) .. tostring(self.state and self.state.id))

		if msg and not wep and not prone then
			session.send(msg, true)
		end

		actDepth = actDepth + 1
		local r = { pcall(orig, self, ...) }
		actDepth = actDepth - 1

		if prone and r[1] and was ~= (tostring(self.standState) .. tostring(self.state and self.state.id)) then
			session.send(msg, true)
		end

		if wep then
			wep[click] = own

			if reached then
				session.send(msg, true)
			end
		end

		if not r[1] then
			error(r[2], 0)
		end

		return unpack(r, 2)
	end

	actWrapped[name] = f
	playerActor[name] = f
end

for _, name in ipairs(ACTIONS) do
	if playerActor[name] then
		wrapAction(name, playerActor[name])
	end
end

events:addFunctionReceiver({}, function()
	for _, name in ipairs(ACTIONS) do
		local cur = playerActor[name]

		if cur and cur ~= actWrapped[name] then
			wrapAction(name, cur)
		end
	end
end, game.EVENTS.POST_MODS_LOADED)

-- Interact keys: an object interaction goes out as "int" (sync_world); when there is none the press goes
-- to the player's state instead (drop a carried body, cancel lockpicking, ...), which is sent here.
--@iv2 start
local origInteract, origInteractTwo = playerActor.attemptInteract, playerActor.attemptInteractTwo
--@iv2 end
--@iv3 start
-- IV3: the keys call beginPrimaryInteract / beginSecondaryInteract (IV2: attemptInteract / attemptInteractTwo).
-- Same logic: objectSelector:handleInteractBegin first, the player's state only when nothing was interacted with.
local origInteract, origInteractTwo = playerActor.beginPrimaryInteract, playerActor.beginSecondaryInteract
--@iv3 end

local function localOnline(self)
	return self == P[1] and self == game.playerActor and not context.inSwap() and sp.online()
end

--@iv2 start
function playerActor.attemptInteract(self, ...)
--@iv2 end
--@iv3 start
function playerActor.beginPrimaryInteract(self, ...)
--@iv3 end
	if not localOnline(self) then
		return origInteract(self, ...)
	end

	if not self.inputEnabled then
		return
	end

	--@iv2 start
	if not objectSelector:attemptInteract(self) then
	--@iv2 end
	--@iv3 start
	if not objectSelector:handleInteractBegin(self, 1) then
	--@iv3 end
		session.send({ t = "act", a = "stateInteract" }, true)
		self.state:handleInteract()
	end
end

--@iv2 start
function playerActor.attemptInteractTwo(self, ...)
--@iv2 end
--@iv3 start
function playerActor.beginSecondaryInteract(self, ...)
--@iv3 end
	if not localOnline(self) then
		return origInteractTwo(self, ...)
	end

	if not self.inputEnabled then
		return true
	end

	--@iv2 start
	if playerActor.mousewheelObjectInteraction and objectSelector:attemptInteract(self, 2) then
	--@iv2 end
	--@iv3 start
	if objectSelector:handleInteractBegin(self, 2) then
	--@iv3 end
		return true
	end

	session.send({ t = "act", a = "stateInteractTwo" }, true)

	--@iv2 start
	if not self.state:handleInteractTwo() and inputService:isKeyboard() and not playerActor.mousewheelObjectInteraction then
		objectSelector:cycleInteractionObject(-1, self)
	end
	--@iv2 end
	--@iv3 start
	return self.state:handleInteractTwo()
	--@iv3 end
end

local STATE_ACTIONS = {
	stateInteract = function(r)
		r.state:handleInteract()
	end,
	stateInteractTwo = function(r)
		r.state:handleInteractTwo()
	end,
}

session.on("act", function(msg)
	local stateAction = STATE_ACTIONS[msg.a]
	local r = P.api.actorFor(msg.n)

	if stateAction then
		if r and not r.dead then
			context.run(r, CONTROLLER, stateAction, r)
		end

		return
	end

	local r = P.api.actorFor(msg.n)

	if r and not r.dead and playerActor[msg.a] then
		if msg.look then
			r:setLookDelta(math.cos(msg.look), math.sin(msg.look))
			r:snapLookAngle()
		end

		-- Only actions that put something into the world from the player's spot (shots, melee, armor drop, unloading
		-- guns) take the owner's position: a sprint start/stop, aim or reload snapped a walking copy 5-7 px in one
		-- frame every time (frametrace). The rest is left to the smooth follow in applyTargets.
		local far = msg.x and ((r.x - msg.x) ^ 2 + (r.y - msg.y) ^ 2) or 0

		--@iv2 start
		if msg.x and (far > sp.SNAP_DIST ^ 2 or (POSITIONED[msg.a] and far > 16)) then
		--@iv2 end
		--@iv3 start
		local snapAll = (sp.STRATS[sp.STRAT] or {}).snapAll

		if msg.x and (far > sp.SNAP_DIST ^ 2 or ((snapAll or POSITIONED[msg.a]) and far > 16)) then
		--@iv3 end
			r:setPos(msg.x, msg.y)
		end

		takeAmmo(r, msg.wid, msg.mg, msg.rs)

		context.run(r, KEYBOARD, function()
			playerActor[msg.a](r, msg.arg)
		end)
	end
end)

-- Vents: going in or out waits for the other screens. The owner asks ("vreq", resent every VENT_RESEND
-- until answered); each screen puts its copy through the same entry or exit and answers ("vack") once the
-- copy is really in or out. A lost packet or a missed replay costs a short wait at the vent, not a copy
-- standing outside while its owner crawls (PVP, 2026-10-22). After VENT_WAIT the owner goes anyway.
local VENT_RESEND, VENT_WAIT = 0.15, 3
local ventSeq = 0
local G = COOP.native.G

local function ventAsk(k, msg, go)
	if #session.peerIds() == 0 then
		return go()
	end

	if sp.vent and sp.vent.k == k then
		return -- already asking
	end

	local need = {}

	for _, n in ipairs(session.peerIds()) do
		need[n] = true
	end

	ventSeq = ventSeq + 1
	msg.t, msg.k, msg.seq = "vreq", k, ventSeq
	sp.vent = { k = k, seq = ventSeq, need = need, t0 = love.timer.getTime(), at = 0, go = go, msg = msg, x = P[1].x, y = P[1].y }
end

local function ventTick()
	local v = sp.vent
	local p = P[1]

	if not v then
		return
	end

	local st = p and p.state
	local gone = not p or p.dead
		or (v.k == "in" and (st.VENT or (p.x - v.x) ^ 2 + (p.y - v.y) ^ 2 > 64 * 64)) -- walked off
		or (v.k == "out" and not (st.id == "player_vent" and st.exitAvailable)) -- crawled on

	if gone then
		sp.vent = nil

		return
	end

	for n in pairs(v.need) do
		if not session.roster[n] then
			v.need[n] = nil -- left the game
		end
	end

	local t = love.timer.getTime()

	if next(v.need) and t - v.t0 < VENT_WAIT then
		if t >= v.at then
			v.at = t + VENT_RESEND
			session.send(v.msg, false)
		end

		return
	end

	if next(v.need) then
		COOP.log.info("vent " .. v.k .. ": no answer after " .. VENT_WAIT .. " s, going anyway")
	end

	sp.vent = nil
	sp.ventGo = true
	COOP.log.guard("vent " .. v.k, v.go)
	sp.ventGo = false
end

sp.ventTick = ventTick

-- On this screen: put the asker's copy in (or out) like its owner. True once it is.
local function ventPut(r, msg)
	if not r or r.dead or r == P[1] then
		return true -- no copy here to wait for
	end

	if msg.k == "in" then
		if not (r.state and r.state.VENT) then
			local entry = game.getObjectByID(msg.id)

			if not (entry and entry.getInside) then
				return true
			end

			context.run(r, KEYBOARD, function()
				entry:getInside(r)
			end)
		end

		return r.state and r.state.VENT
	end

	if r.state and r.state.id == "player_vent" then
		r:setPos(msg.x, msg.y)
		r.state.targetIndex = msg.vi or r.state.targetIndex
		r.state.exitAvailable = true
		context.run(r, KEYBOARD, function()
			r.state:doAttemptExit(msg.prone)
		end)
	end

	return not (r.state and r.state.VENT) or r.state.id == "player_vent_exit"
end

session.on("vreq", function(msg)
	if ventPut(P.api.actorFor(msg.n), msg) then
		session.send({ t = "vack", to = msg.n, seq = msg.seq }, false)
	end
end)

session.on("vack", function(msg)
	local v = sp.vent

	if v and msg.to == session.myId() and msg.seq == v.seq then
		v.need[msg.n] = nil
	end
end)

do
	-- The classes come from the registries: require() of these files returns true, not the table.
	local entryMod = G.objects.registeredByID.vent_entry
	local origInside = entryMod and entryMod.getInside

	if origInside then
		function entryMod.getInside(self, by, ...)
			if sp.ventGo or not localOnline(by) then
				return origInside(self, by, ...)
			end

			local n, args = select("#", ...), { ... }

			ventAsk("in", { id = self:getID() }, function()
				origInside(self, by, unpack(args, 1, n))
			end)
		end
	end

	-- Prone: the state marks every goon in view that can't see the prone player with the blue "hidden" icon (one icon
	-- and one _PRONE_VIS flag per goon). A teammate's copy ran that scan on this screen too, so one player lying
	-- down showed the icons to everyone (Tim 2026-11-22). Copies keep the rest of the update, without the goon list.
	local proneState = G.npcStates.registeredByID.player_prone
	local origProneUpdate = proneState and proneState.update

	if origProneUpdate and not proneState.coopOrigUpdate then
		proneState.coopOrigUpdate = origProneUpdate

		local NONE = {}

		function proneState.update(self, dt, ...)
			if self.actor == context.screenPlayer() then
				return origProneUpdate(self, dt, ...)
			end

			local list = self.actorVisObjList

			self.actorVisObjList = NONE

			local ok, err = pcall(origProneUpdate, self, dt, ...)

			self.actorVisObjList = list

			if not ok then
				error(err, 0)
			end
		end
	end

	local ventState = G.npcStates.registeredByID.player_vent
	local origExit = ventState and ventState.doAttemptExit

	if origExit then
		function ventState.doAttemptExit(self, prone, ...)
			if sp.ventGo or not self.exitAvailable or not localOnline(self.actor) then
				return origExit(self, prone, ...)
			end

			local p = self.actor

			ventAsk("out", { x = p.x, y = p.y, vi = self.targetIndex, prone = prone }, function()
				origExit(self, prone)
			end)
		end
	end
end

-- Health: each machine sends its own player's.
local function hpOf(p)
	return p and { hp = p.health, max = p.maxHealth, dead = p.dead and true or false, x = p.x, y = p.y } or nil
end

local function sendHP()
	local h = hpOf(P[1])

	sp.hpSent = h and (h.hp .. "/" .. tostring(h.max) .. "/" .. tostring(h.dead)) or nil
	sp.hpSentAt = love.timer.getTime()
	session.send({ t = "hp", l = { [session.myId()] = h } }, true)
end

-- The tick's send: on a change, else every HP_KEEP (it was 5 a second, reliable, unchanged).
local function sendHPIfChanged()
	local h = hpOf(P[1])
	local key = h and (h.hp .. "/" .. tostring(h.max) .. "/" .. tostring(h.dead)) or nil

	if key ~= sp.hpSent or love.timer.getTime() - (sp.hpSentAt or -math.huge) >= sp.HP_KEEP then
		sendHP()
	end
end

sp.sendHP = sendHP

local function applyHP(p, h)
	if not p or not h then
		return
	end

	sp.applying = true

	if h.dead and not p.dead then
		-- A dead player stops streaming ps, so the corpse goes where the host says it fell.
		p:setPos(h.x, h.y)
		COOP.log.guard("net death", p._die, p, {})
	elseif not h.dead and (p.dead or (p.state and p.state.DEAD)) then
		-- Also a body left in its dead state while flagged alive (shown dead here, alive elsewhere).
		COOP.log.guard("net revive", P.api.revive, p, h.x, h.y)
	elseif not p.dead and p.health ~= h.hp then
		local old = p.health

		p.health = h.hp
		events:fire(playerActor.EVENTS.HEALTH_CHANGED, p, h.hp - old, old)
	end

	-- Its own max health (armor, skills).
	if h.max and not p.dead then
		p.maxHealth = h.max
	end

	sp.applying = false
end

-- Host: a joiner still in the world before a reload (dead, after a team wipe) kept sending "down". That went onto
-- its fresh copy in the checkpoint ("P2 spawned (saved)" then "P2 is down"), the snapshot sent it to the joiner
-- down, and it never got up at the checkpoint (2026-10-23). Not until it has loaded this world.
local function staleSender(n)
	n = tonumber(n)

	return session.isHost() and n and (oldWorld(n) or love.timer.getTime() - (COOP.net.own.resetAt or 0) < 2)
end

session.on("hp", function(msg)
	for n, h in pairs(msg.l or {}) do
		local p = P.api.actorFor(n)

		if p ~= P[1] and not staleSender(n) then
			applyHP(p, h)
		end
	end

	-- A joiner's own death screen offers R, but resets are the host's call (session). PVP restarts rounds by itself.
	if session.isClient() then
		local pvpG = COOP.native.G.PVP
		local allDown = #P.api.alive() == 0 and not (pvpG and pvpG.match)

		if allDown then
			COOP.banner = "Everyone is down - waiting for the host to press R"
		elseif COOP.banner == "Everyone is down - waiting for the host to press R" then
			COOP.banner = nil
		end
	end
end)

local function zombieMap()
	local z = COOP.native.G and COOP.native.G.ZOMBIES

	return z and z.isMap and z.isMap()
end

-- A co-op player, or the grenade / bullet they threw.
local function playerSrc(a)
	if P.api.isCoopPlayer(a) then
		return a
	end

	if type(a) ~= "table" then
		return nil
	end

	if P.api.isCoopPlayer(a.owner) then
		return a.owner
	end

	if P.api.isCoopPlayer(a.thrower) then
		return a.thrower
	end

	local function grab(fn)
		if type(a[fn]) ~= "function" then
			return nil
		end

		local ok, v = pcall(a[fn], a)

		return ok and P.api.isCoopPlayer(v) and v or nil
	end

	return grab("getThrower") or grab("getFirer") or grab("getOwner")
end

local origTakeDamage = playerActor.takeDamage

-- An enemy that is dead or knocked out on the host hurts nobody: a bullet still in flight when its shooter died,
-- or a shooter only a joiner still saw standing (2026-10-07: players hit by enemies that were dead on the host).
local function harmless(attacker)
	return type(attacker) == "table" and attacker.class ~= nil and not P.api.isCoopPlayer(attacker)
		and (attacker.dead or attacker.unconscious or (attacker.isDead and attacker:isDead()))
end

function playerActor.takeDamage(self, damage, damageType, attacker, ...)
	if sp.online() and P.api.isCoopPlayer(self) and harmless(attacker) then
		return
	end

	-- Zombie maps, friendly fire off (host rule), cutscenes/loadouts and the seconds after (coop/net/sync_world.lua):
	-- no team damage. Your own grenade still hurts you.
	if P.api.isCoopPlayer(self) and (zombieMap() or not COOP.rules.ff or COOP.net.world.friendlyFireOff()) then
		local src = playerSrc(attacker)

		if src and src ~= self then
			return
		end
	end

	-- Friendly fire that lands on this screen's own player: say who (not in PVP, where it's the point).
	local pvpG = COOP.native.G.PVP

	if self == P[1] and sp.online() and not (pvpG and pvpG.match) then
		local src = playerSrc(attacker)

		if src and src ~= self and love.timer.getTime() - (sp.ffToastAt or -10) > 3 then
			local n = P.api.netId(src)

			sp.ffToastAt = love.timer.getTime()
			COOP.notify(COOP.T("%s shot you", n and COOP.net.session.playerName(n) or COOP.T("A teammate")), 3)
		end
	end

	return origTakeDamage(self, damage, damageType, attacker, ...)
end

-- A teammate's copy only loses health or dies through that teammate's own "hp": setHealth is a second way in, next
-- to takeDamage (a copy shown down and bleeding out while its owner stood). Healing (regen, medkits) stays local.
local function copyOf(p)
	return sp.online() and p ~= P[1] and P.api.isCoopPlayer(p) and not sp.applying
end

local origSetHealth = playerActor.setHealth

function playerActor.setHealth(self, hp, ...)
	if copyOf(self) and type(hp) == "number" and hp < (self.health or 0) then
		return
	end

	return origSetHealth(self, hp, ...)
end

local origDie = playerActor._die

function playerActor._die(self, ...)
	if copyOf(self) then
		return
	end

	return origDie(self, ...)
end

-- A dead player's body stopped bullets: a goon behind a teammate's corpse couldn't be hit. Bullets take anything in
-- their category that isn't flagged NPC/OBSTACLE/WALL without a height check (bullet.lua rayCastCallback), and a
-- player is none of those (solo, a dead player is game over). Dead goons lie low and bullets pass over; a dead
-- player is skipped the same way. Downed (still revivable) players keep their hitbox. The class's callback is
-- read on every rayCast, so wrapping it covers every bullet.
do
	local bullet = COOP.native.G.objects.registeredByID.bullet
	local origRay = bullet and bullet.rayCastCallback

	if origRay then
		bullet.rayCastCallback = function(fixture, ...)
			local u = fixture:getUserData()

			if u and u.PLAYER and u.dead then
				return 1
			end

			return origRay(fixture, ...)
		end
	end
end

-- Local slots of remote players: network ID -> slot (2..COOP.MAX_PLAYERS), stable while that player stays.
sp.slots = {}
sp.slotKeys = {}

-- Host: the key a joiner's loadout is kept under.
function sp.carryKey(n)
	return session.playerKey(n) or n
end

local function saveCarry(p)
	local carry = {}

	if p and not p.dead and pcall(p.saveInterLevelData, p, carry) then
		return carry
	end
end

-- This screen's player going down (players.lua, before deathDrop): its loadout as it was, for a level that ends with
-- it still down or dead (Tim: "put the dead and downed loadouts alive and well on the next level"). Joiners send it
-- to the host, which builds their next level (levelStartCarries): by the time the host moves on, the levelend revive
-- has already stood them up with what the body had left.
function sp.takeDownCarry(p)
	local carry = {}

	if not pcall(p.saveInterLevelData, p, carry) then
		return
	end

	carry.health = p.maxHealth or carry.health -- the next level starts it at full health, not at 0
	sp.ownDownCarry = carry

	if session.isClient() and session.ready() then
		session.send({ t = "dcarry", data = carry }, true)
	end
end

--   dcarry (reliable, joiner -> host): { data }  that joiner's loadout as it went down
session.on("dcarry", function(msg)
	if session.isHost() and msg.n and type(msg.data) == "table" then
		sp.downCarries[sp.carryKey(msg.n)] = msg.data
	end
end)

-- Host, the level is ending: which joiners are still down, with what they had when they went down.
function sp.noteEndCarries()
	sp.endCarries = {}

	for _, r in ipairs(P.api.remotes()) do
		local key = r.dead and r.coopNet and sp.carryKey(r.coopNet)

		if key and sp.downCarries[key] then
			sp.endCarries[key] = sp.downCarries[key]
		end
	end
end

-- Host: a player as a record, or nil when it can't be stored (anything the save file couldn't hold).
function sp.recordOf(p)
	local ok, data = pcall(context.run, p, CONTROLLER, p.save, p)
	local rec = ok and data and { data = data, dead = p.dead and true or false }

	if rec and pcall(COOP.native.bitser.dumps, rec) then
		return rec
	end

	COOP.log.info("player record not storable: " .. tostring(ok and "bad data" or data))
end

local function releaseSlot(n)
	local slot = sp.slots[n]

	-- Leaving mid-level: a rejoin in this level gets this player back as it left (spot, health, loadout, down).
	if session.isHost() and slot and sp.slotKeys[n] and not sp.awaiting[n] and P[slot] then
		local rec = sp.recordOf(P[slot])

		if rec then
			sp.plans[sp.slotKeys[n]] = { rec = rec }
		end
	end

	sp.slotKeys[n] = nil

	sp.slots[n] = nil
	sp.states[n] = nil
	sp.awaiting[n] = nil

	if slot and COOP.sources[slot] and COOP.sources[slot].net then
		COOP.input.detach(slot) -- despawns that player (players.onSourceDetached)
	end
end

-- Every player in the roster gets a slot with a net input source; the player spawns there.
local function syncSlots()
	local present = {}

	for _, n in ipairs(session.peerIds()) do
		present[n] = true

		if not sp.slots[n] then
			for slot = 2, COOP.MAX_PLAYERS do
				if not COOP.sources[slot] and not P[slot] then
					sp.slots[n] = slot
					sp.slotKeys[n] = session.isHost() and sp.carryKey(n) or nil -- still known once the roster forgot n
					COOP.input.attach(slot, sp.source(n))

					break
				end
			end
		end
	end

	for n in pairs(sp.slots) do
		if not present[n] then
			releaseSlot(n)
		end
	end
end

session.onPlayer(function(event, n)
	if event == "left" then
		releaseSlot(n)
	end
end)

-- The networked slots only exist while connected; offline play has no remote players.
session.onState(function(state)
	if state ~= "ready" then
		for n in pairs(sp.slots) do
			releaseSlot(n)
		end
	end

	sp.awaiting = {}
	sp.states = {}
end)

-- Host P1's loadout for the avatar the client spawns (sent with the snapshot).
-- How the player in this slot spawns: { carry }, { rec } or { new = true } (host); a joiner spawns its
-- teammates with the loadouts the host sent ({ carry }, nil: the host's player's).
function sp.spawnPlan(slot)
	local n = COOP.sources[slot] and COOP.sources[slot].netId

	if session.isClient() and n then
		return sp.carries[n] and { carry = sp.carries[n] }
	elseif session.isHost() and n then
		return sp.plans[sp.carryKey(n)] or { new = true }
	end
end

-- Host: level start loadouts, like the game's own levelStartData for the host's player. A new level starts each
-- joiner with what it carried out of the last one; restarting the level gives back what it had at its start
-- (it kept its mid-level loadout and health, or got the host's). A joiner without one (joined mid-level) gets
-- the level's own start gear, as a new player does.
local function levelStartCarries(mapID, restart)
	local lsd = COOP.native.G.game.levelStartData
	local ends = sp.endCarries

	sp.endCarries = {} -- one level end's worth: a later load (restart, save) starts from what it has then

	local present = {}

	for _, n in ipairs(session.peerIds()) do
		present[sp.carryKey(n)] = n
	end

	-- Whoever isn't here is a new player in the next level.
	sp.plans = {}
	-- Records are spots in the map they were saved in. The hideout makes no level-start save to replace them, so a
	-- reset there (Steve knocked out, R) put the joiner at its spot from the last mission: out of bounds (Steam bug).
	sp.records = {}

	if restart and lsd and lsd.mapID == mapID then
		-- No start loadout recorded (joined after the start window): the level's own start gear, as a new player
		-- gets. lsd.playerData is the host's player, which handed the joiner the host's picks.
		for key in pairs(present) do
			sp.plans[key] = sp.startCarry[key] and { carry = sp.startCarry[key] } or { new = true }
		end

		COOP.log.info("level restart: joiners get their level start loadouts")

		return
	end

	-- A new level: everyone carries in what they have now. The start loadout itself is taken once the level is
	-- built (sp.tick), like the game's levelStartData: the new level can change it (max health).
	sp.startCarry, sp.startOpen = {}, true

	-- Unless the level switches character (Sean -> Steve: Mob Corporate Front starts Steve with a VP9). The game
	-- gives the host's player that character's start gear; joiners carried their old loadout in, plus more
	-- (2026-10-07). An empty plan spawns them with the host's start loadout instead.
	local maps = COOP.native.G.maps
	local function playerType(id)
		local ok, d = pcall(maps.getData, maps, id)

		return ok and type(d) == "table" and d.playerType or nil
	end

	local from, to = game.worldObject and playerType(game.worldObject.mapID), playerType(mapID)

	if from and to and from ~= to then
		for key in pairs(present) do
			sp.plans[key] = {}
		end

		COOP.log.info(string.format("new level switches character (%s -> %s): joiners start with the host's loadout", from, to))

		return
	end

	-- The game itself only carries gear (and health) into the next level when the exit says so (multi-part
	-- missions: extraction "save inter-level data", level_change); then game.playerInterLevelData holds the
	-- host's. Otherwise the next level starts fresh: the hideout empty-handed, a new mission at full health.
	-- Joiners carried theirs in regardless: guns in the hideout (shooting each other), low health in a brand new
	-- level (Tim, 2026-10-13). Now they start like the host.
	local carried = COOP.native.G.game.playerInterLevelData

	if not (carried and next(carried)) then
		for key in pairs(present) do
			sp.plans[key] = {}
		end

		COOP.log.info("new level without carried gear: joiners start fresh like the host")

		return
	end

	for _, r in ipairs(P.api.remotes()) do
		local key = r.coopNet and sp.carryKey(r.coopNet)
		local carry = ends[key]

		if carry then
			COOP.log.info(string.format("P%s was down at the level end: carries its gear from when it went down", tostring(r.coopNet)))
		else
			carry = r.coopNet and saveCarry(r)
		end

		if carry then
			sp.plans[sp.carryKey(r.coopNet)] = { carry = carry }
		end
	end
end

-- Host: each joiner's start loadout, from its player's first moments in a new level.
local function takeStartCarries()
	if (game.levelTime or 0) > sp.START_WINDOW then
		sp.startOpen = false

		return
	end

	for _, r in ipairs(P.api.remotes()) do
		local key = r.coopNet and sp.carryKey(r.coopNet)

		if key and not sp.startCarry[key] and not sp.awaiting[r.coopNet] then
			sp.startCarry[key] = saveCarry(r)
		end
	end
end

do
	local game_ = COOP.native.G.game
	local origLoadMap = game_.loadMap

	game_.loadMap = function(mapID, restart, ...)
		if session.isHost() and session.ready() then
			COOP.log.guard("level start loadouts", levelStartCarries, mapID, restart)
		end

		return origLoadMap(mapID, restart, ...)
	end
end

-- Host, saving: every joiner present becomes a record (absent ones keep theirs), and the records go into the save
-- under "coop". The game reads only the fields it knows from a save, so without the mod that key is ignored (the
-- joiners just aren't there) and the next vanilla save drops it.
function sp.takeRecords()
	for _, r in ipairs(P.api.remotes()) do
		local rec = r.coopNet and not sp.awaiting[r.coopNet] and sp.recordOf(r)

		if rec then
			sp.records[sp.carryKey(r.coopNet)] = rec
		end
	end

	COOP.revive.saveState() -- everyone's bleed-out budget, the host's too
end

local hooks = COOP.native.G.hook

if hooks and hooks.add then
	hooks.add("saveGame", "coop_players", function(data)
		if session.isHost() and session.ready() and type(data) == "table" then
			local coop = { v = sp.SAVE_VERSION, players = sp.records, start = sp.startCarry, bleed = COOP.revive.saved }

			-- Never cost a save: data the file can't hold stays out.
			if pcall(COOP.native.bitser.dumps, coop) then
				data.coop = coop
			end
		end

		return data
	end)
else
	COOP.log.error("save hook not found; joiners are not kept in saves")
end

-- Host, loading a save: its records are every joiner's player (none: new players). Joiners' own loads also end in
-- FINISHED_LOAD; those are not the host's save.
local function onSaveLoaded()
	if not session.isHost() or COOP.net.snapshot.loading then
		return
	end

	local coop = COOP.native.G.game.saveData and COOP.native.G.game.saveData.coop
	local ok = type(coop) == "table" and coop.v == sp.SAVE_VERSION and type(coop.players) == "table"

	sp.records = ok and coop.players or {}
	sp.startCarry = ok and type(coop.start) == "table" and coop.start or {}
	COOP.revive.loadState(ok and coop.bleed)
	sp.plans = {}

	for key, rec in pairs(sp.records) do
		sp.plans[key] = { rec = rec }
	end

	local count = 0

	for _ in pairs(sp.records) do
		count = count + 1
	end

	COOP.log.info(string.format("save loaded: %d joiner(s) kept in it", count))
end

events:addFunctionReceiver({}, function()
	COOP.log.guard("joiner records", onSaveLoaded)
end, game.EVENTS.FINISHED_LOAD)

-- Host, quickload / reset to the last save: everyone comes back as that save had them. A joiner that save doesn't
-- hold (joined after it) was already playing here, so it isn't a new player: its level start loadout, else the
-- host's ({} plan). Everyone is usually down at R, so its current loadout can't be read.
events:addFunctionReceiver({}, function()
	if session.isHost() then
		sp.plans = {}

		for _, n in ipairs(session.peerIds()) do
			local key = sp.carryKey(n)

			sp.plans[key] = sp.startCarry[key] and { carry = sp.startCarry[key] } or {}
		end

		for key, rec in pairs(sp.records) do
			sp.plans[key] = { rec = rec }
		end
	end
end, game.EVENTS.RESET_STARTED)

-- The copies respawn after a reset: their owners' last states are from before it (see oldWorld).
events:addFunctionReceiver({}, function()
	sp.states = {}
end, game.EVENTS.RESET_FINISHED)

-- ps per second with this many players in the session (see PS_FULL_UPTO).
function sp.psRate(count)
	local rate = math.max(1, tonumber(COOP.PS_RATE) or sp.PS_RATE)

	return math.max(math.min(rate, sp.PS_MIN), rate * math.min(1, sp.PS_FULL_UPTO / math.max(1, count)))
end

function sp.tick(dt)
	if not sp.online() then
		sp.states = {}

		return
	end

	syncSlots()

	sp.timer = sp.timer - dt

	if sp.timer <= 0 then
		sp.timer = 1 / sp.psRate(#session.peerIds() + 1)
		sendState()
	end

	sendWeapon()
	sendInventory()
	tagKnives()
	ventTick()

	if session.isHost() and sp.startOpen and not COOP.native.G.loadingScreen:isActive() then
		takeStartCarries()
	end

	sp.hpTimer = sp.hpTimer - dt

	if sp.hpTimer <= 0 then
		sp.hpTimer = sp.HP_RATE
		sendHPIfChanged()
	end

	for _, r in ipairs(P.api.remotes()) do
		local s = sp.states[r.coopNet]

		if s and not r.dead then
			reconcile(r, s, dt)

			if s.av ~= nil then
				local look = s.av ~= "" and s.av or nil

				if r.animVar ~= look and r.setAnimVariant then
					COOP.log.guard("copy look", r.setAnimVariant, r, look)
				end
			end
			takeAmmo(r, s.wid, s.mg, s.rs)
		end

		COOP.log.guard("door pose", doorPose, r, s, dt)

		-- In a vent the game moves a player tile by tile along the shaft (state.targetIndex), driven by its own
		-- input: a copy fed only replayed keys never advanced and sat at the entry ("stuck at the start of the
		-- vent", both directions). The copy takes the owner's tile, and its position follows like below.
		local inVent = s and not r.dead and s.st == "player_vent" and r.state and r.state.id == "player_vent"

		if inVent and s.vi and r.state.targetIndex ~= s.vi then
			r.state.targetIndex = s.vi
		end

		-- Keep the remote actor on the position its owner reports (only while it moves freely or crawls through a
		-- vent: climbing and closets place the actor themselves).
		if s and not r.dead and not r.coopPosHold and (FOLLOW[r.state and r.state.id] or inVent) then
			-- Toward where the owner is now, not where the packet said it was (as NPC puppets, sync_npcs applyTargets):
			-- at 12 Hz the copy trailed a running owner by a whole packet and got pulled back between packets.
			--@iv2 start
			local half = (session.pingTo(r.coopNet) or COOP.net.transport.rtt() or 0) / 2000
			local vx, vy = s.vx or 0, s.vy or 0
			local speed = math.sqrt(vx * vx + vy * vy)
			-- A stopped owner is where it says: predicting ahead of it only overshot (and pulled back).
			local lead = speed < sp.STILL_SPEED and 0 or math.min(sp.LEAD_MAX, love.timer.getTime() - (s.at or love.timer.getTime()) + half)
			local dx, dy = s.x + vx * lead - r.x, s.y + vy * lead - r.y
			local d = math.sqrt(dx * dx + dy * dy)

			if d > sp.SNAP_DIST then
				r:setPos(s.x, s.y)
			elseif d > sp.DEAD_ZONE then
				local k = math.min(1, dt * sp.LERP)
				local mx, my = dx * k, dy * k
				local step = math.sqrt(mx * mx + my * my)
				-- Never faster than the owner could go (a sprint start jumped the copy 7 px in one frame, the owner
				-- moves ~1), and only crawling back against the owner's own direction: the prediction ran past a
				-- turn or a stop, the owner's next packets bring it back without a visible bounce (frametrace).
				local cap = (speed * sp.SPEED_CAP + sp.CATCH_UP) * dt

				if speed >= sp.STILL_SPEED and mx * vx + my * vy < 0 then
					cap = sp.BACK_SPEED * dt
				end

				if step > cap then
					mx, my = mx * cap / step, my * cap / step
				end

				r:setPos(r.x + mx, r.y + my)
			end
			--@iv2 end
			--@iv3 start
			COOP.log.guard("follow", sp.follow, r, s, dt)
			--@iv3 end
		end

		-- After the snap: a respawn's spot wins over the "ps" that still says where the body fell.
		-- The first health packet is the only teleport the owner gets, so this has to be the spawn.
		if r.coopPosHold and r.coopSpawnX and love.timer.getTime() < r.coopPosHold then
			r:setPos(r.coopSpawnX, r.coopSpawnY)
		elseif r.coopPosHold then
			r.coopPosHold = nil
		end
	end
end

-- Magazines picked up off the floor (dropped_mag) go into a weapon with addMagazine, which then refreshes the
-- owner's HUD: owner:getHUDFrame():onGotAmmo(). A teammate's copy has no HUD, so the replayed pickup crashed on
-- the host halfway (2026-10-07, Sean's apartment: the pistol's magazine) and the two worlds disagreed about it.
-- Without a HUD the magazine still goes in.
do
	local wc = COOP.native.G.weapons and COOP.native.G.weapons.registeredByID
	local base = wc and wc.empty_mag and wc.empty_mag.addMagazine

	if base then
		local function addMagazine(self, prefabID, ...)
			local owner = self.owner

			if owner and owner.getHUDFrame and not owner:getHUDFrame() then
				self.mags = self.mags or {}
				table.insert(self.mags, prefabID)

				return
			end

			return base(self, prefabID, ...)
		end

		for _, class in pairs(wc) do
			if type(class) == "table" and class.addMagazine == base then
				class.addMagazine = addMagazine
			end
		end
	end
end

-- Ammo picked up by someone without a gun for it goes to a teammate who has one (2026-10-07, Sean's apartment
-- part 2: the host took the pistol, the joiner its loaded magazine, and the host could never reload). Every
-- pickup of loose ammo (a loaded magazine, an ammo box) ends in giveAmmo. Both machines run the same pickup,
-- so the teammate is chosen by network ID (the same everywhere): the lowest one carrying a gun for that ammo.
do
	local function usesAmmo(p, id)
		for _, w in ipairs(p.weapons or {}) do
			if w.ammoType == id then
				return true
			end
		end

		return false
	end

	-- Only for pickups: giveAmmo also restores loadouts (spawns, reloads, level starts), maybe before the gun is in.
	local function pickupPath(owner, name)
		local orig = owner and owner[name]

		if type(orig) == "function" then
			owner[name] = function(...)
				local was = sp.ammoPickup

				sp.ammoPickup = true

				local r = { pcall(orig, ...) }

				sp.ammoPickup = was

				if not r[1] then
					error(r[2], 0)
				end

				return unpack(r, 2)
			end
		end
	end

	local objs = COOP.native.G.objects.registeredByID

	pickupPath(objs.dropped_mag, "pickUpAmmo") -- a loaded magazine on the floor
	pickupPath(objs.ammo_pickup and objs.ammo_pickup.interactionList and objs.ammo_pickup.interactionList[1], "interact") -- an ammo box

	local origGiveAmmo = playerActor.giveAmmo

	function playerActor.giveAmmo(self, id, amount, ...)
		if sp.ammoPickup and id and session.ready() and P.api.isCoopPlayer(self) and not self.coopRoutingAmmo and not usesAmmo(self, id) then
			local best, bestN

			for _, p in ipairs(P.api.all()) do
				local n = P.api.netId(p)

				if p ~= self and not p.dead and n and usesAmmo(p, id) and (not bestN or n < bestN) then
					best, bestN = p, n
				end
			end

			if best then
				COOP.log.info(string.format("%s ammo goes to P%d, who has a gun for it", tostring(id), bestN))
				best.coopRoutingAmmo = true

				local r = { pcall(origGiveAmmo, best, id, amount, ...) }

				best.coopRoutingAmmo = nil

				if not r[1] then
					error(r[2], 0)
				end

				return unpack(r, 2)
			end
		end

		return origGiveAmmo(self, id, amount, ...)
	end
end
