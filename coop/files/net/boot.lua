-- Runs through mapEditor.getMapConfigFileData (map_editor.lua: loadstring in the game's global env) during
-- mod load. That is the only route from the mod sandbox to require/ffi/enet; it resolves paths relative to
-- the mod folder only while the game is loading mods, so main.lua calls it once and keeps the handles.
return {
	G = _G,
	enet = require("enet"),
	ffi = require("ffi"),
	bitser = require("engine/bitser"), -- MODENV.bitser is nil: the game only keeps it as a local
}
