-- Player sync, symmetric on both sides: each side owns its local player (slot 1, moved by its own keyboard/
-- mouse/pad) and shows the other side's player in slot 2, driven by a "net" input source.
--   ps  (unreliable, ~30 Hz): position, velocity-derived move axes, look angle -> feeds the remote's source,
--       plus a position correction so the remote can't drift.
--   act (reliable): discrete actions (fire, aim, reload, melee, sprint, weapon select, prone), replayed on the
--       remote actor through the same playerActor methods the game's input calls.
--   hp  (reliable, relayed): this machine's own player's health/death. Each player owns itself: its copies
--       elsewhere only lose health or die through this (hits on a copy go to its owner, coop/net/hits.lua).

local sp = {
	RATE = 1 / 30,
	SNAP_DIST = 64, -- farther than this from the reported position: teleport
	NUDGE = 0.25, -- otherwise close this fraction of the gap per frame
	HP_RATE = 0.2,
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
				out.axes.leftx, out.axes.lefty = s.mx, s.my
				out.axes.rightx, out.axes.righty = math.cos(s.look), math.sin(s.look)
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

	-- Our world isn't running (pause menu, loadout screen, waiting for a teammate): the level clock stood still since
	-- the last state. The ownership referee hands what we own to someone whose world runs (coop/net/own.lua).
	local lt = game.levelTime

	sp.paused = lt ~= nil and lt == sp.lastLevelTime
	sp.lastLevelTime = lt

	session.send({
		t = "ps",
		x = p.x,
		y = p.y,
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
		vi = p.state and p.state.id == "player_vent" and p.state.targetIndex or nil, -- tile along the vent shaft
	}, false)
end

-- Teammates' crosshairs: the distance from the body comes from the one shared aim data, i.e. this screen's
-- mouse. Use the distance that teammate aims at instead (ps.ad).
do
	local crosshair = COOP.native.G.gui.getClassTable("WeaponCrosshair")
	local origUpdate = crosshair and crosshair.updateCrosshair

	if origUpdate then
		crosshair.updateCrosshair = function(self, ...)
			local owner = self.weaponOwner
			local s = owner and owner ~= P[1] and owner.coopNet and sp.states[owner.coopNet]

			if not (s and s.ad) then
				return origUpdate(self, ...)
			end

			self.mouseDistance = s.ad
			self:verifyHit()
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

	if not w then
		return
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
--   wdrop (reliable, relayed): { wid, typ = weapon type ID, x, y }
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
	for _, name in ipairs({ "dropped_weapon", "keycard", "keychain", "throwing_knife" }) do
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

local origPlayerDrop = playerActor.dropWeapon

function playerActor.dropWeapon(self, w, ...)
	lastDropped = nil
	local r = { pcall(origPlayerDrop, self, w, ...) }

	if not r[1] then
		error(r[2], 0)
	end

	local obj = lastDropped

	if obj and self == P[1] and not context.inSwap() and not sp.applyingDrop and sp.online() then
		dropSeq = dropSeq + 1
		obj.coopWid = session.myId() .. ":" .. dropSeq
		session.send({ t = "wdrop", wid = obj.coopWid, typ = w and w:getID(), x = obj.x, y = obj.y }, true)
	elseif obj and self ~= P[1] and P.api.isCoopPlayer(self) and not sp.applyingDrop and sp.online() then
		-- A teammate's copy dropping on its own (swap on a replayed pickup, death): only the owner's wdrop puts
		-- a gun on the floor, else the floor got an extra one and the next wdrop took the wrong gun.
		COOP.log.guard("remove copy's drop", obj.remove, obj)
	end

	return unpack(r, 2)
end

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

session.on("wdrop", function(msg)
	local r = P.api.actorFor(msg.n)

	if not r or r == P[1] or not msg.typ or sp.findDropped(msg.wid) then
		return
	end

	-- The gun is made from its type, not taken from the copy: after a same-type swap (pick up a Deagle, drop
	-- your Deagle) the copy's Deagle is the new one. The copy's inventory follows the owner's "loadout".
	-- ponytail: the floor gun starts with default ammo; send the owner's mag count if that shows.
	lastDropped = nil
	sp.applyingDrop = true
	COOP.log.guard("wdrop gun", function()
		COOP.native.G.weapons:instantiate(msg.typ):makeWorldObject(msg.x, msg.y)
	end)
	sp.applyingDrop = false

	if lastDropped then
		lastDropped.coopWid = msg.wid
		lastDropped:setPos(msg.x, msg.y)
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
local function inventoryKey(p)
	local parts = {}

	for _, w in ipairs(p.weapons or {}) do
		parts[#parts + 1] = tostring(w:getID()) .. "/" .. tostring(w.getAmmoType and w:getAmmoType())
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
		session.send({ t = "climb", x = self.x, y = self.y, lx = self.lookNormalX, ly = self.lookNormalY }, true)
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

session.on("climb", function(msg)
	local r = P.api.actorFor(msg.n)

	if not r or r.dead then
		return
	end

	r:setPos(msg.x, msg.y)
	r.lookNormalX, r.lookNormalY = msg.lx, msg.ly

	context.run(r, KEYBOARD, function()
		local ok = r.state and r.state.handleClimb and r:findClimbableWall() and r.state:handleClimb()

		if COOP.DEBUG then
			COOP.log.info("climb replay: " .. (ok and "vaulting" or "no wall here"))
		end
	end)
end)

session.on("ps", function(msg)
	if not sp.awaiting[msg.n] then
		msg.at = love.timer.getTime()
		sp.states[msg.n] = msg
	end
end)

-- Local actions -> remote replay.
for _, name in ipairs(ACTIONS) do
	local orig = playerActor[name]

	if orig then
		playerActor[name] = function(self, ...)
			if self == P[1] and self == game.playerActor and not context.inSwap() and sp.online() then
				-- Exact aim and spot ride along so a replayed shot leaves where it left here, not where the
				-- last 30 Hz state put it.
				local wid, mag, reserve = ammoOf(self)

				-- And the ammo as it was before the action: the copy fires (or reloads) from the same count.
				session.send({ t = "act", a = name, arg = (...), look = self.targetLookAngRad, x = self.x, y = self.y,
					wid = wid, mg = mag, rs = reserve }, true)
			end

			return orig(self, ...)
		end
	end
end

-- Interact keys: an object interaction goes out as "int" (sync_world); when there is none the press goes
-- to the player's state instead (drop a carried body, cancel lockpicking, ...), which is sent here.
local origInteract, origInteractTwo = playerActor.attemptInteract, playerActor.attemptInteractTwo

local function localOnline(self)
	return self == P[1] and self == game.playerActor and not context.inSwap() and sp.online()
end

function playerActor.attemptInteract(self, ...)
	if not localOnline(self) then
		return origInteract(self, ...)
	end

	if not self.inputEnabled then
		return
	end

	if not objectSelector:attemptInteract(self) then
		session.send({ t = "act", a = "stateInteract" }, true)
		self.state:handleInteract()
	end
end

function playerActor.attemptInteractTwo(self, ...)
	if not localOnline(self) then
		return origInteractTwo(self, ...)
	end

	if not self.inputEnabled then
		return true
	end

	if playerActor.mousewheelObjectInteraction and objectSelector:attemptInteract(self, 2) then
		return true
	end

	session.send({ t = "act", a = "stateInteractTwo" }, true)

	if not self.state:handleInteractTwo() and inputService:isKeyboard() and not playerActor.mousewheelObjectInteraction then
		objectSelector:cycleInteractionObject(-1, self)
	end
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

		if msg.x and ((r.x - msg.x) ^ 2 + (r.y - msg.y) ^ 2) > 16 then
			r:setPos(msg.x, msg.y)
		end

		takeAmmo(r, msg.wid, msg.mg, msg.rs)

		context.run(r, KEYBOARD, function()
			playerActor[msg.a](r, msg.arg)
		end)
	end
end)

-- Health: each machine sends its own player's.
local function hpOf(p)
	return p and { hp = p.health, max = p.maxHealth, dead = p.dead and true or false, x = p.x, y = p.y } or nil
end

local function sendHP()
	session.send({ t = "hp", l = { [session.myId()] = hpOf(P[1]) } }, true)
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

session.on("hp", function(msg)
	for n, h in pairs(msg.l or {}) do
		local p = P.api.actorFor(n)

		if p ~= P[1] then
			applyHP(p, h)
		end
	end

	-- A joiner's own death screen offers R, but resets are the host's call (session).
	if session.isClient() then
		local allDown = #P.api.alive() == 0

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

-- Local slots of remote players: network ID -> slot (2..4), stable while that player stays.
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
			for slot = 2, 4 do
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
-- the host's start loadout, as the host's own player does.
local function levelStartCarries(mapID, restart)
	local lsd = COOP.native.G.game.levelStartData

	local present = {}

	for _, n in ipairs(session.peerIds()) do
		present[sp.carryKey(n)] = n
	end

	-- Whoever isn't here is a new player in the next level.
	sp.plans = {}

	if restart and lsd and lsd.mapID == mapID then
		for key in pairs(present) do
			sp.plans[key] = { carry = sp.startCarry[key] or lsd.playerData }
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
		local carry = r.coopNet and saveCarry(r)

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

function sp.tick(dt)
	if not sp.online() then
		sp.states = {}

		return
	end

	syncSlots()

	sp.timer = sp.timer - dt

	if sp.timer <= 0 then
		sp.timer = sp.RATE
		sendState()
	end

	sendWeapon()
	sendInventory()
	tagKnives()

	if session.isHost() and sp.startOpen and not COOP.native.G.loadingScreen:isActive() then
		takeStartCarries()
	end

	sp.hpTimer = sp.hpTimer - dt

	if sp.hpTimer <= 0 then
		sp.hpTimer = sp.HP_RATE
		sendHP()
	end

	for _, r in ipairs(P.api.remotes()) do
		local s = sp.states[r.coopNet]

		if s and not r.dead then
			reconcile(r, s, dt)
			takeAmmo(r, s.wid, s.mg, s.rs)
		end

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
			local dx, dy = s.x - r.x, s.y - r.y
			local d = math.sqrt(dx * dx + dy * dy)

			if d > sp.SNAP_DIST then
				r:setPos(s.x, s.y)
			elseif d > 2 then
				r:setPos(r.x + dx * sp.NUDGE, r.y + dy * sp.NUDGE)
			end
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
