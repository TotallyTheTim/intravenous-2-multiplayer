-- Intravenous 2 online co-op (Steam friends; each entity simulated by its nearest player, coop/net/own.lua).
-- The mod env re-executes a file on every require (no cache), so each module is required exactly once
-- here and shares state through the COOP global (mod files share one env table).

COOP = {
	--@iv2 start
	VERSION = "0.5.83",
	--@iv2 end
	--@iv3 start
	VERSION = "iv3-0.1.20", -- same source as IV2 co-op (coop/src); distinct so IV2 and IV3 builds never handshake
	--@iv3 end
	WORKSHOP_ID = "3814521793",
	DEBUG = true, -- test build: agent bridge, overlay, F6/F7/F11 helpers, localhost menu (package.py sets false)
	NET_LOG = true, -- desync state log (coop_sync_states_p<n>.txt) + handshake TRACE lines
	PS_RATE = 12, -- player position updates per second; read at every send, other mods may change it (PVP: 60)
	-- Hard cap on players per session (host + joiners): slot tables, net IDs, lobby choices, enet peers all follow it.
	-- Must match on every machine (it ships with VERSION). Tested at 2-4; 8 is the target; up to 64 runs but the
	-- host relays every joiner's stream to every other joiner (O(n^2) bandwidth) and ownership is O(players x NPCs).
	MAX_PLAYERS = 8,
	players = {},      -- slot -> playerActor; slot 1 is always the game's own player
	sources = {},      -- slot -> input source
	net = {},
	frameFns = {},     -- called every frame (menus too) with dt
}

-- Couch co-op on one PC (pad or F10 keyboard as P2) is the base the online P2 is built on; dev builds only.
COOP.LOCAL_COOP = COOP.DEBUG

-- Full-env handles (_G, enet, ffi). Must run now: the loader only resolves mod paths during mod load.
COOP.native = mapEditor:getMapConfigFileData("net/boot.lua")

-- Boot log: <save dir>\coop_boot.txt, one per launch, every line written to disk right away (coop_log.txt holds
-- its first lines until the first frame). For games that close at startup without a crash log (a native
-- crash or a quit): the last line shows how far it got. Written for the first BOOT_SECONDS only.
COOP.BOOT_SECONDS = 120

function COOP.boot(msg)
	local G = COOP.native and COOP.native.G

	if not (G and G.love and G.love.filesystem and G.love.timer) then
		return
	end

	COOP.bootStart = COOP.bootStart or G.love.timer.getTime()

	local t = G.love.timer.getTime() - COOP.bootStart

	if t <= COOP.BOOT_SECONDS then
		pcall(G.love.filesystem.append, "coop_boot.txt", string.format("%s +%6.2fs %s\n", G.os.date("%H:%M:%S"), t, tostring(msg)))
	end
end

-- Game and LÖVE version, OS, graphics driver (a shader a driver rejects is a startup crash on one PC only) and the
-- launch arguments (a Steam invite starts the game with a connect argument and joins during startup).
function COOP.environment()
	local G = COOP.native.G
	local parts = {}

	local function add(label, fn)
		local ok, a, b, c, d = pcall(fn)

		parts[#parts + 1] = label .. "=" .. (ok and table.concat({ tostring(a), b and tostring(b) or nil, c and tostring(c) or nil,
			d and tostring(d) or nil }, " ") or "?")
	end

	add("game", function()
		return G.GAME_VERSION or (G.game and (G.game.VERSION or G.game.version)) or G.VERSION
	end)
	add("love", G.love.getVersion)
	add("os", G.love.system.getOS)
	add("gpu", G.love.graphics.getRendererInfo)
	add("args", function()
		return table.concat(G.arg or {}, " ")
	end)
	add("workshop", function()
		return G.workshop ~= nil
	end)

	return table.concat(parts, " | ")
end

-- One copy of the mod per game. A local install (mods/coop) loads before the Workshop subscription, which then
-- loaded on top of it and wrapped every game function a second time. The Workshop copy is skipped for this
-- launch only: it leaves the disabled list again once all mods are in, so a settings save can't keep it off.
do
	local G = COOP.native.G
	local source = G.debug and G.debug.getinfo(1, "S").source or "?"

	if G.COOP_LOADED then
		COOP.boot("second copy of the mod skipped (" .. tostring(source) .. ", " .. COOP.VERSION .. ")")

		return
	end

	G.COOP_LOADED = true
	pcall(G.love.filesystem.write, "coop_boot.txt", "")
	COOP.boot("co-op " .. COOP.VERSION .. (COOP.DEBUG and " (debug)" or "") .. " loading from " .. tostring(source)
		.. " | MOD_LOAD_ID " .. tostring(G.MOD_LOAD_ID))
	COOP.boot("environment: " .. COOP.environment())

	local ws = G.workshop

	if ws and G.MOD_LOAD_ID == nil then
		ws.disabledMods = ws.disabledMods or {}

		local skip = { COOP.WORKSHOP_ID, tonumber(COOP.WORKSHOP_ID) }

		-- Test builds: IV2_COOP_ALONE=1 in the game's environment (the harness sets it) = co-op alone, every Workshop
		-- mod skipped for this launch too (the same way, so the player's own mod settings never change). Local mods:
		-- move their folders out. (The save dir isn't readable yet while mods load, so no marker file.)
		if COOP.DEBUG and G.os.getenv("IV2_COOP_ALONE") == "1" then
			local ok, list = pcall(G.steam and G.steam.GetInstalledModData or function() end)

			for _, m in ipairs(ok and type(list) == "table" and list or {}) do
				skip[#skip + 1] = m.id
			end

			COOP.boot("test: co-op alone, " .. (#skip - 2) .. " Workshop mods skipped")
		end

		-- "Match the host's mods" (coop/mods.lua) restarted the game: its one-launch list, read and deleted here.
		-- Workshop mods are skipped like the second copy; local folders after this one through loadLocalMod, which
		-- love.filesystem.loadMods looks up for each folder. Folders before this one (and Workshop items before it)
		-- have already loaded.
		--@iv2 start
		local once = G.os.getenv("APPDATA") and (G.os.getenv("APPDATA") .. "/intravenous2/coop_skip_once.txt")
		--@iv2 end
		--@iv3 start
		local once = G.os.getenv("APPDATA") and (G.os.getenv("APPDATA") .. "/intravenous3_borderline/coop_skip_once.txt")
		--@iv3 end
		local f = once and G.io.open(once, "rb")

		if f then
			local text = f:read("*a") or ""
			local skipLocal, nW = {}, 0

			f:close()
			G.os.remove(once)
			COOP.skipOnce = { join = nil, skipLocal = skipLocal }

			for line in text:gmatch("[^\r\n]+") do
				local wid = line:match("^skip w:(%d+)$")
				local lname = line:match("^skip l:(.+)$")
				local key, secret = line:match("^join (%S+) ?(%x*)$")

				if wid then
					skip[#skip + 1] = wid
					skip[#skip + 1] = tonumber(wid)
					nW = nW + 1
				elseif lname then
					skipLocal[lname] = true
				elseif key then
					COOP.skipOnce.join = { key = key, secret = secret ~= "" and secret or nil }
				end
			end

			COOP.boot("matching the host's mods: " .. nW .. " Workshop mods skipped this launch")

			local lf = G.love.filesystem
			local origLocal = lf.loadLocalMod

			if next(skipLocal) and origLocal then
				lf.loadLocalMod = function(path, name, ...)
					if skipLocal[name] then
						return false
					end

					return origLocal(path, name, ...)
				end
				events:addFunctionReceiver({}, function()
					lf.loadLocalMod = origLocal

					-- Not a failed mod: skipped for this launch (the game's mod menu lists failed ones).
					local failed = lf.failedLoadModDirectories or {}

					for i = #failed, 1, -1 do
						if skipLocal[failed[i]] then
							table.remove(failed, i)
						end
					end
				end, game.EVENTS.POST_MODS_LOADED)
			end
		end

		COOP.skippedMods = skip -- not loaded this launch: coop/mods.lua leaves them out of the mod comparison

		for _, id in ipairs(skip) do
			if not ws.disabledMods[id] then
				ws.disabledMods[id] = true
				events:addFunctionReceiver({}, function()
					ws.disabledMods[id] = nil
				end, game.EVENTS.POST_MODS_LOADED)
			end
		end
	end
end

require("coop/hot") -- before the rest: it records what each module patches, for reloads in test builds

--@iv2 start
for _, module in ipairs({ "coop/log", "coop/layout", "coop/i18n", "coop/context", "coop/input", "coop/players", "coop/ai", "coop/camera",
--@iv2 end
--@iv3 start
for _, module in ipairs({ "coop/log", "coop/layout", "coop/i18n", "coop/context", "coop/input", "coop/players", "coop/ai", "coop/iv3_goons", "coop/camera",
--@iv3 end
	"coop/debug", "coop/net/steam", "coop/net/lobby", "coop/net/transport", "coop/net/session", "coop/net/own", "coop/net/snapshot",
	"coop/net/sync_players", "coop/net/sync_npcs", "coop/net/sync_world", "coop/net/sync_throw", "coop/net/hits", "coop/net/sync_dialogue", "coop/net/sync_log", "coop/revive", "coop/spectate", "coop/chat", "coop/ping",
	"coop/pointer", "coop/gear", "coop/menu", "coop/menu_request", "coop/menu_mp", "coop/menu_find", "coop/menu_lobby", "coop/menu_ended", "coop/mods", "coop/agent" }) do
	COOP.boot("loading " .. module)
	COOP.hot.require(module)
end

COOP.boot("all modules loaded")
COOP.log.watchBoot()

-- Post-load wiring; COOP.hot re-runs it after a reload so it picks up the fresh module tables.
function COOP.wire()
	COOP.layout.wide = COOP.wideFont
	COOP.layout.onError = function(zone, err)
		COOP.log.error("layout " .. zone .. ": " .. tostring(err))
	end

	table.insert(COOP.frameFns, COOP.log.tick)
	table.insert(COOP.frameFns, COOP.net.session.tick)
	table.insert(COOP.frameFns, COOP.net.snapshot.tick)
	table.insert(COOP.frameFns, COOP.net.own.tick)
	table.insert(COOP.frameFns, COOP.net.players.tick)
	table.insert(COOP.frameFns, COOP.net.npcs.tick)
	table.insert(COOP.frameFns, COOP.net.world.tick)
	table.insert(COOP.frameFns, COOP.net.dialogue.tick)
	table.insert(COOP.frameFns, COOP.revive.tick)
	table.insert(COOP.frameFns, function()
		COOP.log.guard("spectate", COOP.spectate.tick)
	end)
	table.insert(COOP.frameFns, function()
		COOP.log.guard("outline", COOP.pointer.tick)
	end)
	table.insert(COOP.frameFns, function(dt)
		COOP.log.guard("sync log", COOP.net.syncLog.update, dt)
	end)
	table.insert(COOP.frameFns, COOP.agent.tick)
end

COOP.hot.run("wire", COOP.wire)
COOP.hot.flush() -- what main.lua does from here on isn't a module's (G.COOP below: a reload would undo it)

COOP.log.info("---- co-op " .. COOP.VERSION .. " started, steam " .. (COOP.net.steam.available and ("ok as " .. COOP.net.steam.myName()) or ("unavailable: " .. tostring(COOP.net.steam.error))))

if not COOP.native then
	COOP.log.error("net boot failed: online play unavailable")
end

COOP.log.info("co-op " .. COOP.VERSION .. " loaded. Multiplayer is in the main menu; F8 debug overlay")

-- Other mods (zombies) read the session and the player list off the game env.
if COOP.native and COOP.native.G then
	COOP.native.G.COOP = COOP
end
