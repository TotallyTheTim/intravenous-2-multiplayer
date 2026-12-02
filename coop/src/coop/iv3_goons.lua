--@only iv3
-- IV3 only (PORTING.md item 6). IV3's new goon systems are world-level and read game.playerActor, i.e. this
-- screen's player: the killzone / assault planner (killzone_prevention.lua), the squad fallback's hold (combat_tactics
-- fallback.lua) and the grenade flush-out (goon_logic_helper_thread_manager.lua). With teammates they ignored everyone
-- but this screen's player: a joiner camping a room never got flushed out, and the host walking away "disengaged"
-- the fight the joiner was in.
-- Each runs here with game.playerActor = the player it is about: the live player nearest the spot the goons last
-- had a player at (killzone last-known position, else the killzone's player spot, else the killzone itself).
-- Like the rest of the AI, this only matters on the machine that owns the goons (coop/net/own.lua).

local iv3goons = {}
COOP.iv3goons = iv3goons

local G = COOP.native and COOP.native.G

if not (G and G.require) then
	COOP.log.error("iv3_goons: no game require (net boot failed); IV3 squad tactics see only this screen's player")

	return iv3goons
end

local function nearestPlayer(x, y)
	if not x then
		return nil
	end

	local best, bestD

	for _, p in ipairs(COOP.players.api.alive()) do
		if not p.coopHidden and not (p.getInvisible and p:getInvisible()) then
			local d = (p.x - x) ^ 2 + (p.y - y) ^ 2

			if not bestD or d < bestD then
				best, bestD = p, d
			end
		end
	end

	return best
end

-- The player a killzone planner is about.
function iv3goons.focusFor(kz)
	local x, y = kz:getLastKnownPosition()

	if not x then
		x, y = kz.playerX, kz.playerY
	end

	if not x then
		x, y = kz.killX, kz.killY
	end

	return nearestPlayer(x, y) or game.playerActor
end

-- Wrap tbl[name] so it runs with game.playerActor = pick(self). Kept once per table (hot reloads re-run this file).
local function asFocus(tbl, name, pick)
	local origKey = "__coopOrig_" .. name
	local orig = rawget(tbl, origKey) or rawget(tbl, name)

	if not orig then
		COOP.log.error("iv3_goons: " .. name .. " not found; it sees only this screen's player")

		return
	end

	rawset(tbl, origKey, orig)
	tbl[name] = function(self, ...)
		local p = #COOP.players.api.all() > 1 and pick(self)

		if not p or p == game.playerActor then
			return orig(self, ...)
		end

		return COOP.context.run(p, nil, orig, self, ...)
	end
end

local kz = G.require("game/world/killzone_prevention")

if type(kz) == "table" then
	-- update: camping/disengage distances; evaluatePosition + setKillzoneCoords: where the player is when a killzone
	-- forms; updateOpen: lost-sight tracking; changeAssaultPlan: who the breach is aimed at.
	for _, name in ipairs({ "update", "evaluatePosition", "setKillzoneCoords", "updateOpen", "changeAssaultPlan" }) do
		asFocus(kz, name, iv3goons.focusFor)
	end
end

local tactics = G.require("game/world/combat_tactics")

if type(tactics) == "table" then
	-- The fallback's hold branch aims the holders at game.playerActor.
	asFocus(tactics, "changeFallbackPlan", function()
		local w = game.worldObject

		return w and w.getKillzonePrevention and w:getKillzonePrevention() and iv3goons.focusFor(w:getKillzonePrevention())
	end)
end

local helper = G.require("game/actors/goon_logic_helper_thread_manager")

if type(helper) == "table" and rawget(helper, "getFlushOutTarget") then
	-- Grenade / smoke flush-out of a camping or dead-ended player: the player the killzone is about.
	local origFlush = rawget(helper, "__coopOrig_getFlushOutTarget") or helper.getFlushOutTarget

	helper.__coopOrig_getFlushOutTarget = origFlush
	helper.getFlushOutTarget = function(self, ...)
		local k = self.killzonePrevention

		return k and #COOP.players.api.all() > 1 and iv3goons.focusFor(k) or origFlush(self, ...)
	end
else
	COOP.log.error("iv3_goons: getFlushOutTarget not found; flush-out aims at this screen's player only")
end

-- IV3's actor visibility culling (quadtree_visibility_handler) can still draw a teammate's copy in the frame after
-- co-op removed it (avatar already nil): playerActor.draw crashed (player_controller.lua:9189, Tim 2026-12-01, iv2_map0).
do
	local origKey = "__coopOrig_draw"
	local origDraw = rawget(playerActor, origKey) or playerActor.draw

	rawset(playerActor, origKey, origDraw)
	playerActor.draw = function(self, ...)
		if not self.avatar then
			return
		end

		return origDraw(self, ...)
	end
end

-- IV3's playerActor.remove ends with self.unloadWeaponsTutorScript:exit(), but scripts:attemptMakeActive only hands
-- that script to the first player: a teammate's copy has nil, so its removal (every level change, a teammate
-- leaving) errored right after actor.remove and skipped the rest of the cleanup (the half-removed copy then crashed
-- the draw above). A no-op stand-in lets remove() finish.
do
	local NOOP_SCRIPT = { exit = function() end }
	local origKey = "__coopOrig_remove"
	local origRemove = rawget(playerActor, origKey) or playerActor.remove

	rawset(playerActor, origKey, origRemove)
	playerActor.remove = function(self, ...)
		if self.unloadWeaponsTutorScript == nil then
			self.unloadWeaponsTutorScript = NOOP_SCRIPT
		end

		return origRemove(self, ...)
	end
end

-- IV3 shows a "DEAD" banner from the player's own death (createDeadIndicator). Remember it per player for the level,
-- so the team-wipe code (coop/spectate.lua) doesn't put its "MISSION FAILURE" banner on top of it.
do
	local origKey = "__coopOrig_createDeadIndicator"
	local origDead = rawget(playerActor, origKey) or playerActor.createDeadIndicator

	if origDead then
		rawset(playerActor, origKey, origDead)
		playerActor.createDeadIndicator = function(self, ...)
			self.coopDeadIndicator = true

			return origDead(self, ...)
		end
	end

	events:addFunctionReceiver({}, function()
		for _, p in ipairs(COOP.players.api.all()) do
			p.coopDeadIndicator = nil
		end
	end, game.EVENTS.MAP_LOADED)

	events:addFunctionReceiver({}, function()
		for _, p in ipairs(COOP.players.api.all()) do
			p.coopDeadIndicator = nil
		end
	end, game.EVENTS.FINISHED_LOAD)
end

-- The loader's warning for an IV3 build this port wasn't tested on: shown once, the first time the main menu is up.
table.insert(COOP.frameFns, function()
	local warn = rawget(G, "IV2PORT_VERSION_WARNING")

	if warn and not iv3goons.warned and G.mainMenu and G.mainMenu.active then
		iv3goons.warned = true
		COOP.notify(warn, 20, "red")
	end
end)

return iv3goons
