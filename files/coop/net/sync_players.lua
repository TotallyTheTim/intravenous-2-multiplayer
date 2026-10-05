-- Player sync, symmetric on both sides: each side owns its local player (slot 1, moved by its own keyboard/
-- mouse/pad) and shows the other side's player in slot 2, driven by a "net" input source.
--   ps  (unreliable, ~30 Hz): position, velocity-derived move axes, look angle -> feeds the remote's source,
--       plus a position correction so the remote can't drift.
--   act (reliable): discrete actions (fire, aim, reload, melee, sprint, weapon select, prone), replayed on the
--       remote actor through the same playerActor methods the game's input calls.
--   hp  (reliable, host -> client): health/death. The host is the only authority on damage; the client
--       ignores damage its local simulation computes for either player.

local sp = {
	RATE = 1 / 30,
	SNAP_DIST = 64, -- farther than this from the reported position: teleport
	NUDGE = 0.25, -- otherwise close this fraction of the gap per frame
	HP_RATE = 0.2,
	timer = 0,
	hpTimer = 0,
	states = {}, -- latest ps per remote player (network ID -> msg)
	joinerCarry = {}, -- host: each joiner's loadout (network ID -> carry), last pick or checkpoint
	carries = {}, -- joiner: every player's loadout from the last snapshot (network ID -> carry)
	awaiting = {}, -- host: joiners that haven't loaded the world they were sent yet (network ID -> true)
	applying = false, -- true while applying host-authoritative damage/death on the client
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
-- result is sent as "wep") and the climb key (vaults are sent as "climb", door key actions as "dact").
local ACTIONS = {
	"handleFireKey", "handleFireKeyRelease", "handleAimKey", "handleAimKeyRelease",
	"attemptReload", "attemptReloadRelease", "attemptMelee", "attemptMeleeRelease",
	"attemptSprintStart", "attemptSprintEnd", "attemptProne",
	"handleWeaponHolster", "handleWeaponHolsterRelease",
	"handleDropWeapon", "handleDropWeaponRelease", "handleDropArmor", "attemptSwitchFiremode",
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

local function sendState()
	local p = P[1]

	if not p or p.dead or p ~= game.playerActor then
		return
	end

	local mx, my = moveAxes(p)

	session.send({
		t = "ps",
		x = p.x,
		y = p.y,
		mx = mx,
		my = my,
		look = p.targetLookAngRad or p:getViewAngleRad(),
		st = p.state and p.state.id,
	}, false)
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
end, game.EVENTS.FINISHED_LOAD)

-- Posture. Replayed actions are fire-and-forget: if the copy can't do it at that moment (mid-action, input
-- briefly off) it stays different for good (seen: a prone host shown standing). The owner streams its state
-- and the copy is corrected when it has disagreed for a moment, through the game's own transitions.
FREE = { player_main_state = true, player_prone = true }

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

function playerActor.setState(self, state, ...)
	if state and state.id == "player_climbing_over_wall" and self == P[1] and self == game.playerActor
		and not context.inSwap() and sp.online() then
		session.send({ t = "climb", x = self.x, y = self.y, lx = self.lookNormalX, ly = self.lookNormalY }, true)
	end

	return origSetState(self, state, ...)
end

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
				session.send({ t = "act", a = name, arg = (...), look = self.targetLookAngRad, x = self.x, y = self.y }, true)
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

		context.run(r, KEYBOARD, function()
			playerActor[msg.a](r, msg.arg)
		end)
	end
end)

-- Host-authoritative health. Host slot 1 is the client's slot 2 and vice versa.
local function hpOf(p)
	return p and { hp = p.health, max = p.maxHealth, dead = p.dead and true or false, x = p.x, y = p.y } or nil
end

-- Every player's health, keyed by network ID (host's own player included).
local function sendHP()
	local l = { [session.myId()] = hpOf(P[1]) }

	for _, r in ipairs(P.api.remotes()) do
		if r.coopNet then
			l[r.coopNet] = hpOf(r)
		end
	end

	session.send({ t = "hp", l = l }, true)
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
		p.health = h.hp
	end

	-- Max health can be cut by reviving (coop/revive.lua); the host's value is the real one.
	if h.max and not p.dead then
		p.coopMaxCap = h.max
		p.maxHealth = h.max
	end

	sp.applying = false
end

session.on("hp", function(msg)
	if session.isClient() and msg.l then
		local allDown = true

		for n, h in pairs(msg.l) do
			applyHP(P.api.actorFor(n), h)
			allDown = allDown and h.dead
		end

		-- The client's own death screen offers R, but resets are the host's call.
		if allDown then
			COOP.banner = "Everyone is down - waiting for the host to press R"
		elseif COOP.banner == "Everyone is down - waiting for the host to press R" then
			COOP.banner = nil
		end
	end
end)

local origTakeDamage = playerActor.takeDamage

function playerActor.takeDamage(self, ...)
	if session.isClient() and sp.online() and P.api.isCoopPlayer(self) and not sp.applying then
		return
	end

	return origTakeDamage(self, ...)
end

local origDie = playerActor._die

function playerActor._die(self, ...)
	if session.isClient() and sp.online() and P.api.isCoopPlayer(self) and not sp.applying then
		return
	end

	return origDie(self, ...)
end

-- Local slots of remote players: network ID -> slot (2..4), stable while that player stays.
sp.slots = {}

local function releaseSlot(n)
	local slot = sp.slots[n]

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
function sp.spawnCarry(slot)
	local n = COOP.sources[slot] and COOP.sources[slot].netId

	if session.isClient() and n then
		return sp.carries[n]
	elseif session.isHost() and n then
		return sp.joinerCarry[n] -- that joiner's own loadout (last pick or checkpoint), nil before the first
	end
end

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

	if session.isHost() then
		sp.hpTimer = sp.hpTimer - dt

		if sp.hpTimer <= 0 then
			sp.hpTimer = sp.HP_RATE
			sendHP()
		end
	end

	for _, r in ipairs(P.api.remotes()) do
		local s = sp.states[r.coopNet]

		if s and not r.dead then
			reconcile(r, s, dt)
		end

		-- Keep the remote actor on the position its owner reports (only while it moves freely: climbing and
		-- closets place the actor themselves).
		if s and not r.dead and FREE[r.state and r.state.id] then
			local dx, dy = s.x - r.x, s.y - r.y
			local d = math.sqrt(dx * dx + dy * dy)

			if d > sp.SNAP_DIST then
				r:setPos(s.x, s.y)
			elseif d > 2 then
				r:setPos(r.x + dx * sp.NUDGE, r.y + dy * sp.NUDGE)
			end
		end
	end
end
