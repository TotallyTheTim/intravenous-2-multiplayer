-- Intravenous 2 online co-op (Steam friends, host-authoritative).
-- The mod env re-executes a file on every require (no cache), so each module is required exactly once
-- here and shares state through the COOP global (mod files share one env table).

COOP = {
	VERSION = "0.4.10",
	WORKSHOP_ID = "3814521793",
	DEBUG = true, -- test build: agent bridge, overlay, F6/F7/F11 helpers, localhost menu (package.py sets false)
	players = {},      -- slot -> playerActor; slot 1 is always the game's own player
	sources = {},      -- slot -> input source
	net = {},
	frameFns = {},     -- called every frame (menus too) with dt
}

-- Couch co-op on one PC (pad or F10 keyboard as P2) is the base the online P2 is built on; dev builds only.
COOP.LOCAL_COOP = COOP.DEBUG

-- Full-env handles (_G, enet, ffi). Must run now: the loader only resolves mod paths during mod load.
COOP.native = mapEditor:getMapConfigFileData("net/boot.lua")

-- One copy of the mod per game. A local install (mods/coop) loads before the Workshop subscription, which then
-- loaded on top of it and wrapped every game function a second time. The Workshop copy is skipped for this
-- launch only: it leaves the disabled list again once all mods are in, so a settings save can't keep it off.
do
	local G = COOP.native.G

	if G.COOP_LOADED then
		return
	end

	G.COOP_LOADED = true

	local ws = G.workshop

	if ws and G.MOD_LOAD_ID == nil then
		ws.disabledMods = ws.disabledMods or {}

		for _, id in ipairs({ COOP.WORKSHOP_ID, tonumber(COOP.WORKSHOP_ID) }) do
			if not ws.disabledMods[id] then
				ws.disabledMods[id] = true
				events:addFunctionReceiver({}, function()
					ws.disabledMods[id] = nil
				end, game.EVENTS.POST_MODS_LOADED)
			end
		end
	end
end

require("coop/log")
require("coop/context")
require("coop/input")
require("coop/players")
require("coop/ai")
require("coop/camera")
require("coop/debug")
require("coop/net/steam")
require("coop/net/transport")
require("coop/net/session")
require("coop/net/snapshot")
require("coop/net/sync_players")
require("coop/net/sync_npcs")
require("coop/net/sync_world")
require("coop/net/sync_dialogue")
require("coop/revive")
require("coop/pointer")
require("coop/menu")
require("coop/agent")

table.insert(COOP.frameFns, COOP.log.tick)
table.insert(COOP.frameFns, COOP.net.session.tick)
table.insert(COOP.frameFns, COOP.net.snapshot.tick)
table.insert(COOP.frameFns, COOP.net.players.tick)
table.insert(COOP.frameFns, COOP.net.npcs.tick)
table.insert(COOP.frameFns, COOP.net.world.tick)
table.insert(COOP.frameFns, COOP.net.dialogue.tick)
table.insert(COOP.frameFns, COOP.revive.tick)
table.insert(COOP.frameFns, function()
	COOP.log.guard("outline", COOP.pointer.tick)
end)
table.insert(COOP.frameFns, COOP.agent.tick)

COOP.log.info("---- co-op " .. COOP.VERSION .. " started, steam " .. (COOP.net.steam.available and ("ok as " .. COOP.net.steam.myName()) or ("unavailable: " .. tostring(COOP.net.steam.error))))

if not COOP.native then
	COOP.log.error("net boot failed: online play unavailable")
end

COOP.log.info("co-op " .. COOP.VERSION .. " loaded. Multiplayer is in the main menu; F8 debug overlay")
