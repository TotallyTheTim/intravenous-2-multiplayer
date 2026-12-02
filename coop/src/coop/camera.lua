-- Shared camera: the primary's own camera call (player_state.handleCamera → camera:setPosition) is
-- shifted to the midpoint of all living players. Mouse aim stays correct because the game derives P1's
-- look direction from world-space mouse coordinates. Cutscene camera moves pass a 4th argument and are
-- left alone. Kept separate so split screen / off-screen arrows can replace it later.

local cam = {
	LEASH_FRACTION = 0.8, -- each player may be this fraction of the half-screen from the midpoint
}
COOP.camera = cam

local function midpoint()
	local list = COOP.players.api.alive()

	if #list < 2 then
		return nil
	end

	local sx, sy = 0, 0

	for _, p in ipairs(list) do
		sx, sy = sx + p.x, sy + p.y
	end

	return sx / #list, sy / #list
end

function cam.leashRadius()
	local hw, hh = camera.halfScrWScaled or 400, camera.halfScrHScaled or 225

	return math.min(hw, hh) * cam.LEASH_FRACTION * 2
end

local origSetPosition = camera.setPosition

function camera.setPosition(self, x, y, snap, scripted, ...)
	-- Online each instance follows its own player; the shared screen is local co-op only.
	if not scripted and not COOP.net.session.role and not COOP.context.inSwap() and game.playerActor and not game.playerActor.dead then
		local mx, my = midpoint()

		if mx then
			x, y = x + (mx - game.playerActor.x), y + (my - game.playerActor.y)
		end
	end

	return origSetPosition(self, x, y, snap, scripted, ...)
end

-- Leash for a non-primary player: drop the part of its movement that points further away from the
-- primary once it is at the edge, so both stay on the shared screen.
function cam.constrain(p)
	local primary = game.playerActor

	if not primary or primary == p or primary.dead or COOP.net.session.role then
		return
	end

	local dx, dy = p.x - primary.x, p.y - primary.y
	local dist = math.sqrt(dx * dx + dy * dy)

	if dist < cam.leashRadius() or dist == 0 then
		return
	end

	local nx, ny = dx / dist, dy / dist
	local mx, my = p.moveDirX or 0, p.moveDirY or 0
	local away = mx * nx + my * ny

	if away > 0 then
		p:setMoveDirection(mx - nx * away, my - ny * away)
	end
end

-- Screen isolation. Anything run for the other player (context swap: its update, replayed actions) acts on
-- that player only. The game's player code also drives this screen: camera follows/pans (closet, vault,
-- door bash, kicking, cinematic actions), weapon recoil kick, mouse warps (joystick aim), HUD hide/show, slow motion, blur and
-- shared UI states (weapon/ammo menus, flashbang and hurt overlays). From a swap those would move this
-- screen to the other player or hand it their menu, so they do nothing there.
do
	local G = COOP.native and COOP.native.G
	local inSwap = COOP.context.inSwap

	local function guard(tbl, names)
		for _, name in ipairs(names) do
			local orig = tbl and tbl[name]

			if orig then
				tbl[name] = function(...)
					if inSwap() then
						return
					end

					return orig(...)
				end
			end
		end
	end

	guard(camera, { "setPosition", "setMousePosition", "addCameraApproach", "clearCameraApproachActions",
		"setZoomLevel", "setScale", "saveFocus", "restoreFocus", "blockInputFor", "addRecoil" })

	if G then
		guard(G.love.mouse, { "setPosition", "setGrabbed", "setVisible" })
		guard(G.game, { "hideHUD", "showHUD", "setTimescale" })
		guard(G.frameController, { "startRenderingBlur", "stopRenderingBlur" })
		guard(G.mouseVisibilityHandler, { "forceShowMouse" })
		guard(G.objectSelector, { "hideUI", "showUI" })

		-- Sounds without a position (reload, weapon select, firemode, low ammo) play at full volume as "your
		-- own": for a teammate they come from where that teammate is, so far away means quiet.
		local origPlay = G.sound.play

		G.sound.play = function(self, snd, ent, x, y, ...)
			if x == nil and inSwap() and game.playerActor then
				x, y = game.playerActor:getPos()
			end

			return origPlay(self, snd, ent, x, y, ...)
		end

		-- Vents: entering makes that vent the screen's one active shaft (darkening + vent overlay) and its entry
		-- the stencil mask; leaving clears both. The vent states call these from event callbacks too, outside any
		-- swap, so the caller is tagged with its actor and only this screen's player gets through.
		local ventActor = nil -- actor whose vent code is running

		-- The classes come from the registries: require() of these files returns true, not the class, so these
		-- tags were never on until 0.5.9.
		local function tag(tbl, name, actorOf)
			local orig = tbl and tbl[name]

			if orig then
				tbl[name] = function(self, ...)
					local prev = ventActor

					ventActor = actorOf(self, ...)
					local r = { pcall(orig, self, ...) }
					ventActor = prev

					if not r[1] then
						error(r[2], 0)
					end

					return unpack(r, 2)
				end
			end
		end

		local function stateActor(self)
			return self.actor
		end

		local states = G.npcStates.registeredByID

		tag(states.player_vent, "setVent", stateActor)
		tag(states.player_vent, "onLeave", stateActor)
		tag(states.player_dead_vent, "setVent", stateActor)
		tag(states.player_dead_vent, "onLeave", stateActor)
		tag(states.player_vent_exit, "setExitVentObject", stateActor)
		tag(G.objects.registeredByID.vent_entry, "getInside", function(_, by)
			return by
		end)

		local function screenGuard(tbl, names)
			for _, name in ipairs(names) do
				local orig = tbl and tbl[name]

				if orig then
					tbl[name] = function(...)
						if inSwap() or (ventActor and ventActor ~= COOP.context.screenPlayer()) then
							return
						end

						return orig(...)
					end
				end
			end
		end

		local okVent, ventShaft = pcall(G.require, "game/vent_shaft/vent_shaft")

		if okVent and type(ventShaft) == "table" then
			screenGuard(ventShaft, { "onPlayerEntered", "onPlayerLeft" })
		end

		screenGuard(G.ventShaftController, { "setInteractedEntry" })

		local shared = {}

		for _, mod in ipairs({ "game/player/player_weapon_selection_fade_out_state", "game/player/player_ammo_selection_state",
			"game/player/use_nvg_state", "game/player/player_flashbanged_effect", "game/player/player_hurt_effect_state",
			"game/player/radio_chatter_state" }) do
			local ok, state = pcall(G.require, mod)

			if ok and type(state) == "table" then
				shared[state] = true
			end
		end

		-- player_slomo returns nothing from require; it is playerActor.sloMo.
		shared[G.playerActor.sloMo] = true

		local gss = G.gameStateService
		local origAdd = gss.addState

		gss.addState = function(self, state, ...)
			if inSwap() and shared[state] then
				return
			end

			return origAdd(self, state, ...)
		end
	end
end

-- Screen effects: one shared hurt effect (hit flash, low-health and death desaturation, NVG tint) and one
-- flashbang effect. The player code drives them for whichever player it handles, so the other player's
-- hits, NVG and death showed on this screen, and a newly spawned co-op player even took the effect over
-- (playerActor.init sets itself as its player): when that player died, this screen turned gray. They now
-- only follow this screen's player.
do
	local screenPlayer = COOP.context.screenPlayer
	local owner = nil -- the player whose method is running and may touch the effects

	for _, name in ipairs({ "takeDamage", "enableNVG", "disableNVG", "blind", "load", "loadNVG", "reset", "init", "remove" }) do
		local orig = playerActor[name]

		if orig then
			playerActor[name] = function(self, ...)
				local prev = owner

				owner = self
				local r = { pcall(orig, self, ...) }
				owner = prev

				if not r[1] then
					error(r[2], 0)
				end

				return unpack(r, 2)
			end
		end
	end

	local function foreign(p)
		if COOP.players.api and COOP.players.api.restoringSingletons then
			return false -- the handover/revive hands the effect to the new primary on purpose
		end

		local mine = screenPlayer()

		return p ~= nil and mine ~= nil and p ~= mine
	end

	for _, fx in ipairs({ playerActor.hurtEffectState, playerActor.blindEffectState }) do
		for name, orig in pairs(fx) do
			if type(orig) == "function" and not name:find("^get") and not name:find("^is") then
				fx[name] = function(self, ...)
					-- Outside those methods, whatever runs for a teammate (its states: the security monitor view's
					-- shader override) counts as theirs too.
					local by = owner or (COOP.context.inSwap() and game.playerActor or nil)

					if name == "setPlayerObject" then
						if foreign((...)) then
							return
						end
					elseif foreign(by) then
						return
					end

					return orig(self, ...)
				end
			end
		end
	end

	-- The other player's night vision cone would light up this screen's view. The scope's aim cone blur is one
	-- screen shader too: a teammate aiming down a scope blurred this screen (applyAimCone runs in every
	-- player's update).
	for _, name in ipairs({ "enableNVGCone", "disableNVGCone", "applyAimCone" }) do
		local orig = playerActor[name]

		playerActor[name] = function(self, ...)
			if foreign(self) then
				return
			end

			return orig(self, ...)
		end
	end

	-- The HUD health bar takes every player's health events: a teammate's hit played the loss flash on this
	-- screen's bar (measured from the teammate's health). It only follows the player it shows.
	local hudHealth = COOP.native.G.gui.getClassTable("HUDHealth")
	local origEvent = hudHealth and hudHealth.handleEvent

	if origEvent then
		local HEALTH = { [playerActor.EVENTS.HEALTH_CHANGED] = true, [playerActor.EVENTS.HEALTH_REGEN_ADDED] = true }

		hudHealth.handleEvent = function(self, event, p, ...)
			if HEALTH[event] and p ~= self.actor then
				return
			end

			return origEvent(self, event, p, ...)
		end
	end

	-- A killed ammo panel (the old level's HUD) still got setWeapon after a map change: kill() clears nameTextStruct
	-- and setupNameText indexed it, so leaving the loading screen errored and the host stayed on it, its joiners on
	-- "waiting for the host to continue" (after a PVP match, 2026-10-26). A killed panel has nothing to show.
	local ammo = COOP.native.G.gui.getClassTable("HUDAmmoDisplay")
	local origSetWeapon = ammo and ammo.setWeapon

	if origSetWeapon then
		ammo.setWeapon = function(self, ...)
			if not self.nameTextStruct then
				return
			end

			return origSetWeapon(self, ...)
		end
	end
end
