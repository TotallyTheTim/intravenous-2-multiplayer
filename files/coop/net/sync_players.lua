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
	remote = nil, -- latest ps from the other side
	applying = false, -- true while applying host-authoritative damage/death on the client
}
COOP.net.players = sp

local session = COOP.net.session
local context = COOP.context
local P = COOP.players
local CONTROLLER = inputService.INPUT_TYPES.CONTROLLER

-- Every playerActor method the game's key binds / pad actions call (key_binds.lua, input_joystick.lua),
-- except movement/aim (streamed), slow-mo (host world only) and selection-cycling UI.
local ACTIONS = {
	"handleFireKey", "handleFireKeyRelease", "handleAimKey", "handleAimKeyRelease",
	"attemptReload", "attemptReloadRelease", "attemptMelee", "attemptMeleeRelease",
	"attemptSprintStart", "attemptSprintEnd", "attemptSelectWeapon", "attemptProne",
	"attemptClimb", "attemptClimbEnd", "handleWeaponHolster", "handleWeaponHolsterRelease",
	"handleDropWeapon", "handleDropWeaponRelease", "handleDropArmor", "attemptSwitchFiremode",
	"attemptEndSwitchFiremode", "attemptStartSwitchAmmo", "handleFinishSwitchAmmo", "attemptWhistle",
	"attemptUnloadNearbyWeapons", "attemptNightvision", "handleNVGUseRelease", "attemptUseMic", "attemptUseMicEnd",
}

function sp.online()
	return session.ready() and game.worldObject ~= nil
end

-- Input source for slot 2 while online: move axes and aim from the latest ps.
function sp.source()
	return {
		name = "net",
		net = true,
		read = function(self, out)
			local s = sp.remote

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
		use = COOP.revive and COOP.revive.holdingInteract() or nil, -- holding E: teammate revive
	}, false)
end

session.on("ps", function(msg)
	if not sp.awaitingLoad then
		sp.remote = msg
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
	local r = P[2]

	if stateAction then
		if r and not r.dead then
			context.run(r, CONTROLLER, stateAction, r)
		end

		return
	end

	local r = P[2]

	if r and not r.dead and playerActor[msg.a] then
		if msg.look then
			r:setLookDelta(math.cos(msg.look), math.sin(msg.look))
			r:snapLookAngle()
		end

		if msg.x and ((r.x - msg.x) ^ 2 + (r.y - msg.y) ^ 2) > 16 then
			r:setPos(msg.x, msg.y)
		end

		context.run(r, CONTROLLER, function()
			playerActor[msg.a](r, msg.arg)
		end)
	end
end)

-- Host-authoritative health. Host slot 1 is the client's slot 2 and vice versa.
local function hpOf(p)
	return p and { hp = p.health, max = p.maxHealth, dead = p.dead and true or false, x = p.x, y = p.y } or nil
end

local function sendHP()
	session.send({ t = "hp", host = hpOf(P[1]), client = hpOf(P[2]) }, true)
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
	elseif not h.dead and p.dead then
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
	if session.isClient() then
		applyHP(P[1], msg.client)
		applyHP(P[2], msg.host)

		-- The client's own death screen offers R, but resets are the host's call.
		local allDown = msg.client and msg.client.dead and msg.host and msg.host.dead

		if allDown then
			COOP.banner = "Both down - waiting for the host to press R"
		elseif COOP.banner == "Both down - waiting for the host to press R" then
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

-- The networked slot only exists while connected; offline play has no remote player.
session.onState(function(state)
	if state ~= "ready" and COOP.sources[2] and COOP.sources[2].net then
		COOP.input.detach(2)
	end

	sp.awaitingLoad = false
	sp.remote = nil
end)

-- Host P1's loadout for the avatar the client spawns (sent with the snapshot).
function sp.spawnCarry(slot)
	if session.isClient() and slot == 2 then
		return sp.hostCarry
	end
end

function sp.tick(dt)
	if not sp.online() then
		sp.remote = nil

		return
	end

	if not COOP.sources[2] then
		COOP.input.attach(2, sp.source())
	end

	sp.timer = sp.timer - dt

	if sp.timer <= 0 then
		sp.timer = sp.RATE
		sendState()
	end

	if session.isHost() then
		sp.hpTimer = sp.hpTimer - dt

		if sp.hpTimer <= 0 then
			sp.hpTimer = sp.HP_RATE
			sendHP()
		end
	end

	-- Keep the remote actor on the position its owner reports.
	local r, s = P[2], sp.remote

	if r and s and not r.dead then
		local dx, dy = s.x - r.x, s.y - r.y
		local d = math.sqrt(dx * dx + dy * dy)

		if d > sp.SNAP_DIST then
			r:setPos(s.x, s.y)
		elseif d > 2 then
			r:setPos(r.x + dx * sp.NUDGE, r.y + dy * sp.NUDGE)
		end
	end
end
