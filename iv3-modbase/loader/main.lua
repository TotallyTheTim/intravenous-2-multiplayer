-- IV3 mod base loader. Lives in %APPDATA%\intravenous3_borderline\main.lua (the save dir wins over the exe).
-- 1. Runs IV3's own main.lua (read live from the player's IV3 exe through the umbase\iv3game link; the copy the
--    installer extracted, iv3_orig_main.lua, is the fallback).
-- 2. At the point IV2 used to load mods (just before maps:registerModMaps("maps/autoload/")) it runs IV3's dormant
--    mod loader on mods\<name>\files\main.lua, from three folders (see loadAllMods).
-- 3. Optional test bridge: only when the file um_bridge.on exists in the save folder, runs <save>\um_cmd.lua every
--    0.5 s and writes um_cmd_out.txt. Off by default: it executes whatever Lua is dropped in that file.
-- Log: <save>\um_log.txt (one line per step; errors with traceback). Mods can call UM_LOG("text") (reach it through
-- mapEditor:getMapConfigFileData("boot.lua").G.UM_LOG, see mods/hello_mod).
local origRequire = require
local fs = love.filesystem
local logLines = {}

local function log(s)
	logLines[#logLines + 1] = tostring(s)
	pcall(fs.write, "um_log.txt", table.concat(logLines, "\n") .. "\n")
end

UM_LOG = log

-- The installer's folder links are symlinks to PhysFS; LOVE only follows them with symlinks enabled.
fs.setSymlinksEnabled(true)

-- Mods load from (each name once, first found wins):
--   1. IV3's own mods folder, next to the exe that is running. First: IV3's loadMods unmounts and remounts the game's
--      folders, and after that the game folder isn't at intravenous/ any more, so a pass after another one listed
--      0 mods there.
--   2. the save folder (%APPDATA%\intravenous3_borderline\mods),
--   3. the mods folder of the IV3 the installer found (umbase/iv3game): with a second IV3 folder on the PC (an old
--      Steam library) the installer could pick the other one.
function loadAllMods()
	local origFolder, origLoad = fs.getModsFolder, fs.loadLocalMod
	local saveDir = fs.getSaveDirectory():gsub("\\", "/")
	local seen = {}

	local function from(label, base, rel)
		local n = #fs.getDirectoryItems(rel)
		log("mods in " .. label .. ": " .. (base or "") .. rel .. " (" .. n .. " entries)")
		if n == 0 then return end
		if base then fs.getModsFolder = function() return base, rel end end
		fs.loadLocalMod = function(dir, name)
			if seen[name] then
				log("  skipped " .. name .. " (already loaded)")
				return false
			end
			local loaded = origLoad(dir, name)
			if loaded then seen[name] = true end
			return loaded
		end
		local ok, err = pcall(fs.loadMods)
		fs.getModsFolder, fs.loadLocalMod = origFolder, origLoad
		if not ok then log("FAIL " .. label .. " mods: " .. tostring(err)) end
	end

	local gameBase, gameRel = fs.getModsFolder(RELEASE)
	log("  running exe folder " .. tostring(fs.getSourceBaseDirectory()) .. ", working dir " .. tostring(fs.getWorkingDirectory())
		.. " (mods are opened from " .. tostring(gameBase) .. ")")
	from("IV3 folder (running)", nil, gameRel)
	from("save folder", saveDir .. "/", "mods/")
	if fs.getInfo("umbase/iv3game/mods", "directory") then
		from("IV3 folder (installer's)", saveDir .. "/", "umbase/iv3game/mods/")
	end
	-- loadMods counts a skipped duplicate as failed: keep only names that never loaded from anywhere.
	local failed = fs.failedLoadModDirectories or {}
	for i = #failed, 1, -1 do
		if seen[failed[i]] then table.remove(failed, i) end
	end
end

function require(name)
	local result = origRequire(name)
	if name == "game/maps" and maps then
		require = origRequire
		local register = maps.registerModMaps
		local done = false
		maps.registerModMaps = function(self, path, ...)
			if not done and path == "maps/autoload/" then
				done = true
				local ok, err = pcall(loadAllMods)
				log("mods: ok=" .. tostring(ok) .. " err=" .. tostring(err) .. " loaded=" .. tostring(fs.loadedMods)
					.. " dirs=" .. table.concat(fs.loadedModDirectories or {}, ",")
					.. " failed=" .. table.concat(fs.failedLoadModDirectories or {}, ","))
			end
			return register(self, path, ...)
		end
	end
	return result
end

-- conf.lua (already run) marks this as a locked demo. Unlocking restores the full build: launch options work again
-- (--debug shows the map editor / modding / workshop menus) and the demo-only wishlist/thank-you/quit screens go.
-- Debug mode itself stays opt-in.
-- IV3 builds this was tested on. Another one may have moved what the loader and the mods hook: say so in the log and
-- in the main menu (the mods still load).
TESTED_IV3_VERSIONS = { ["1.9.0"] = true }
UM_VERSION_WARNING = not TESTED_IV3_VERSIONS[tostring(GAME_VERSION)]
	and ("IV3 mod base: IV3 " .. tostring(GAME_VERSION) .. " is newer than this loader was tested on (1.9.0). If it "
		.. "crashes, check for an update of the loader.") or nil

if UM_VERSION_WARNING then
	log("WARNING " .. UM_VERSION_WARNING)
end

DEMO_BUILD = false
DEBUG_LOCKED = false

log("IV3 mod base loader start " .. os.date())
-- IV3's own main.lua, straight from the player's IV3 exe every launch (umbase/iv3game is a link to the IV3
-- folder): after an IV3 update the new main runs with the new files. The copy the installer extracted
-- (iv3_orig_main.lua) is only the fallback.
local mainResult
local okMount, mounted = pcall(fs.mount, "umbase/iv3game/intravenous3_borderline.exe", "iv3src/", true)
local liveMain = okMount and mounted and fs.getInfo("iv3src/main.lua") and fs.load("iv3src/main.lua")

if liveMain then
	log("IV3 main.lua: live from the exe")
	package.loaded.iv3_orig_main = nil
	mainResult = liveMain("iv3_orig_main")
else
	log("IV3 main.lua: installed copy (run install.bat again to read it from the game directly)")
	mainResult = origRequire("iv3_orig_main")
end

local function pollCommand()
	local src = fs.getInfo("um_cmd.lua") and fs.read("um_cmd.lua")
	if not src then return end
	fs.remove("um_cmd.lua")
	local fn, err = loadstring(src, "=um_cmd")
	local ok, res
	if fn then ok, res = xpcall(fn, debug.traceback) else ok, res = false, err end
	fs.write("um_cmd_out.txt", "ok=" .. tostring(ok) .. "\n" .. tostring(res) .. "\n")
end

-- Test bridge, opt-in (create an empty um_bridge.on in the save folder). IV3's love.run is its own endless loop that
-- calls love.event.pump once a frame.
if fs.getInfo("um_bridge.on") then
	log("test bridge ON (um_bridge.on found)")
	local origPump = love.event.pump
	local nextPoll = 0
	love.event.pump = function(...)
		local t = love.timer.getTime()
		if t >= nextPoll then
			nextPoll = t + 0.5
			pcall(pollCommand)
		end
		return origPump(...)
	end
end

return mainResult
