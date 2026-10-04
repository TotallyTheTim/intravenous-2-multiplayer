-- Intravenous 2 co-op (local and online).
-- The mod env re-executes a file on every require (no cache), so each module is required exactly once
-- here and shares state through the COOP global (mod files share one env table).

COOP = {
	VERSION = "0.1.0",
	DEBUG = true, -- F7 P2-to-interactable, F11 teleport-to-enemy, F8 kill primary (test helpers)
	players = {},      -- slot -> playerActor; slot 1 is always the game's own player
	sources = {},      -- slot -> input source
	net = {},
	frameFns = {},     -- called every frame (menus too) with dt
}

-- Full-env handles (_G, enet, ffi). Must run now: the loader only resolves mod paths during mod load.
COOP.native = mapEditor:getMapConfigFileData("net/boot.lua")

require("coop/log")
require("coop/context")
require("coop/input")
require("coop/players")
require("coop/ai")
require("coop/camera")
require("coop/debug")
require("coop/net/transport")
require("coop/net/session")
require("coop/net/snapshot")
require("coop/net/sync_players")
require("coop/net/sync_npcs")
require("coop/net/sync_world")
require("coop/menu")
require("coop/agent")

table.insert(COOP.frameFns, COOP.log.tick)
table.insert(COOP.frameFns, COOP.net.session.tick)
table.insert(COOP.frameFns, COOP.net.snapshot.tick)
table.insert(COOP.frameFns, COOP.net.players.tick)
table.insert(COOP.frameFns, COOP.net.npcs.tick)
table.insert(COOP.frameFns, COOP.net.world.tick)
table.insert(COOP.frameFns, COOP.agent.tick)

if not COOP.native then
	COOP.log.error("net boot failed: online play unavailable")
end

COOP.log.info("co-op " .. COOP.VERSION .. " loaded. F9 overlay, any gamepad joins as P2, F10 toggles keyboard P2")
