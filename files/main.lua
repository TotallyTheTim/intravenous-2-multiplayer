-- Intravenous 2 local co-op.
-- The mod env re-executes a file on every require (no cache), so each module is required exactly once
-- here and shares state through the COOP global (mod files share one env table).

COOP = {
	VERSION = "0.1.0",
	DEBUG = true, -- F7 P2-to-interactable, F11 teleport-to-enemy, F8 kill primary (test helpers)
	players = {},      -- slot -> playerActor; slot 1 is always the game's own player
	sources = {},      -- slot -> input source
}

require("coop/log")
require("coop/context")
require("coop/input")
require("coop/players")
require("coop/ai")
require("coop/camera")
require("coop/debug")

COOP.log.info("co-op " .. COOP.VERSION .. " loaded. F9 overlay, F10 toggle keyboard P2, hold Back on a pad to join")
