-- Mod differences, host only: every joiner sends the mods it runs once it is in; the host compares them with its
-- own and gets a notice in the lobby / pause Players window, behind it a list per joiner (theirs only, yours only)
-- with the mod's Workshop page to post in the chat or open. Nothing is refused: a different mod often still works.
--   modlist (joiner -> host, reliable): { m = { { key, title }, ... } }   key "w:<Workshop id>" or "l:<folder>"
--
-- Which mods count: the ones with code. A Workshop item or local mod without a main.lua only adds maps (the game
-- registers its maps and skips it as a mod: steam.LoadMod, love.filesystem.loadMods), and a map a joiner lacks
-- can't be loaded by the host's level start anyway, so map packs are left out. The co-op and PVP mods themselves
-- too: the handshake refuses another co-op version, PVP compares its own.

local mods = {
	MAX = 200, -- entries taken from one joiner
	WIDTH = 660,
	LIST_ROWS = 10, -- rows shown at once; more scroll
	URL = "https://steamcommunity.com/sharedfiles/filedetails/?id=%s",
	IGNORE = { coop = true, pvp = true, ["3814521793"] = true, ["3827905708"] = true }, -- folders / Workshop ids
	diff = {}, -- host: slot -> { extra = { mod, ... }, missing = { mod, ... } }; mod = { key, title, id }
	fake = {}, -- tests: extra entries this game claims to run
}
COOP.mods = mods

local G = COOP.native and COOP.native.G
local session = COOP.net.session
local T = COOP.T

local function read(path)
	local f = G and G.io and G.io.open(path, "rb")
	local s = f and f:read("*a")

	if f then
		f:close()
	end

	return s
end

local function title(metadataPath)
	local s = read(metadataPath)
	local t = s and s:match('"title"%s*:%s*"(.-[^\\])"')

	return t and session.cleanName((t:gsub("\\(.)", "%1")), 96) or nil
end

local function entry(key, name)
	return { key = key, title = name, id = key:match("^w:(%d+)$") }
end

-- This game's mods with code, read once (they can't change until a restart).
function mods.list()
	if not mods.mine then
		local mine, off = {}, {}
		local lf = G.love.filesystem
		local ws = G.workshop

		for _, id in ipairs(COOP.skippedMods or {}) do
			off[tostring(id)] = true
		end

		for id in pairs(ws and ws.disabledMods or {}) do
			off[tostring(id)] = true
		end

		-- Local mods: loadedModDirectories only lists folders with files/main.lua.
		local ok, base, rel = pcall(lf.getModsFolder, G.RELEASE)

		for _, name in ipairs(lf.loadedModDirectories or {}) do
			if not mods.IGNORE[name] then
				mine[#mine + 1] = entry("l:" .. name, ok and title(base .. rel .. name .. "/metadata") or name)
			end
		end

		-- Workshop items: the item folder is the mod's files/ folder (steam.LoadMod reads <dir>/main.lua).
		for _, m in ipairs(ws and ws.activeMods or {}) do
			local id = tostring(m.id)

			if not off[id] and not mods.IGNORE[id] and m.dir and read(m.dir .. "/main.lua") then
				mine[#mine + 1] = entry("w:" .. id, title(m.dir .. "/metadata") or T("Workshop item %s", id))
			end
		end

		mods.mine = mine
	end

	local all = { unpack(mods.mine) }

	for _, m in ipairs(mods.fake) do
		all[#all + 1] = m
	end

	return all
end

-- Host: joiners whose mods differ.
function mods.count()
	local c = 0

	for _ in pairs(mods.diff) do
		c = c + 1
	end

	return c
end

function mods.send()
	local list = {}

	for _, m in ipairs(mods.list()) do
		list[#list + 1] = { m.key, m.title }
	end

	session.send({ t = "modlist", m = list }, true)
end

session.on("modlist", function(msg)
	local n = msg.n

	if not session.isHost() or not session.roster[n] then
		return
	end

	local theirs, theirKeys, myKeys = {}, {}, {}

	for i, e in ipairs(type(msg.m) == "table" and msg.m or {}) do
		local key = type(e) == "table" and type(e[1]) == "string" and e[1]

		if i > mods.MAX then
			break
		elseif key and (key:match("^w:%d+$") or key:match("^l:.")) and not theirKeys[key] then
			key = session.cleanName(key, 96)
			theirKeys[key] = true
			theirs[#theirs + 1] = entry(key, session.cleanName(e[2], 96) ~= "" and session.cleanName(e[2], 96) or key)
		end
	end

	local d = { extra = {}, missing = {} }

	for _, m in ipairs(mods.list()) do
		myKeys[m.key] = true

		if not theirKeys[m.key] then
			d.missing[#d.missing + 1] = m
		end
	end

	for _, m in ipairs(theirs) do
		if not myKeys[m.key] then
			d.extra[#d.extra + 1] = m
		end
	end

	mods.diff[n] = (#d.extra > 0 or #d.missing > 0) and d or nil

	-- The joiner works out its own side too ("Match the host's mods").
	local mine = {}

	for _, m in ipairs(mods.list()) do
		mine[#mine + 1] = { m.key, m.title }
	end

	session.send({ t = "modhost", m = mine }, true, n)

	if mods.diff[n] then
		COOP.notify(T("%s has different mods - see the player list", session.playerName(n)), 6)
	end
end)

-- Joiner: the host's mods against this game's. hostDiff = { extra = the host's you don't have, missing = yours the
-- host doesn't }, as the host's diff rows read from the viewer's side.
--   modhost (host -> one joiner, reliable): { m = { { key, title }, ... } }, the answer to its modlist
session.on("modhost", function(msg)
	if session.isHost() then
		return
	end

	local hostKeys, myKeys, d = {}, {}, { extra = {}, missing = {} }

	for i, e in ipairs(type(msg.m) == "table" and msg.m or {}) do
		local key = type(e) == "table" and type(e[1]) == "string" and e[1]

		if i > mods.MAX then
			break
		elseif key and (key:match("^w:%d+$") or key:match("^l:[%w%._%- ]+$")) and not hostKeys[key] then
			hostKeys[key] = true

			if not mods.isMine(key) then
				d.extra[#d.extra + 1] = entry(key, session.cleanName(e[2], 96) ~= "" and session.cleanName(e[2], 96) or key)
			end
		end
	end

	for _, m in ipairs(mods.list()) do
		myKeys[m.key] = true

		if not hostKeys[m.key] then
			d.missing[#d.missing + 1] = m
		end
	end

	mods.hostDiff = (#d.extra > 0 or #d.missing > 0) and d or nil

	if mods.hostDiff then
		COOP.notify(T("Your mods differ from the host's - see the host in the player list"), 6)
	end
end)

function mods.isMine(key)
	for _, m in ipairs(mods.list()) do
		if m.key == key then
			return true
		end
	end

	return false
end

-- Joiner, Steam: restart without this game's mods the host doesn't run, then join the same host again. The list
-- lasts one launch (coop/files/main.lua reads and deletes it), so the player's own mod settings never change. Steam
-- starts the game again RELAUNCH_WAIT s after this one quits (a launch while the old process lives is ignored).
mods.RELAUNCH_WAIT = 10
--@iv2 start
mods.APP_ID = 2608270
--@iv2 end
--@iv3 start
mods.APP_ID = 4890770 -- IV3 Borderline (IV2: 2608270)
--@iv3 end

function mods.canRestart()
	return session.isClient() and session.kind == "steam" and session.joinTarget ~= nil and mods.hostDiff ~= nil
		and #mods.hostDiff.missing > 0 and G.os and G.os.execute ~= nil
end

function mods.restartMatching()
	if not mods.canRestart() then
		return false
	end

	local dir = G.os.getenv("APPDATA")
	--@iv2 start
	local f = dir and G.io.open(dir .. "/intravenous2/coop_skip_once.txt", "wb")
	--@iv2 end
	--@iv3 start
	local f = dir and G.io.open(dir .. "/intravenous3_borderline/coop_skip_once.txt", "wb")
	--@iv3 end

	if not f then
		COOP.log.error("mods: can't write the skip list")

		return false
	end

	-- Never log the secret (logs get posted): the file is the player's own.
	f:write("join " .. tostring(session.joinTarget) .. " " .. (session.joinSecret or "") .. "\n")

	for _, m in ipairs(mods.hostDiff.missing) do
		f:write("skip " .. m.key .. "\n")
	end

	f:close()
	COOP.log.info("mods: restarting without " .. #mods.hostDiff.missing .. " mods the host doesn't run")
	G.os.execute(string.format('start "" /min cmd /c "ping -n %d 127.0.0.1 >nul & start steam://rungameid/%d"',
		mods.RELAUNCH_WAIT + 1, mods.APP_ID))
	session.leave("restarting to match the host's mods")
	-- A moment for the "bye" to go out.
	mods.quitAt = G.love.timer.getTime() + 0.5

	return true
end

table.insert(COOP.frameFns, function()
	if mods.quitAt and G.love.timer.getTime() >= mods.quitAt then
		mods.quitAt = nil
		G.love.event.quit()
	end
end)

-- After that restart: join the same host (steam.lua's launch join path, once the main menu has settled).
if COOP.skipOnce and COOP.skipOnce.join and COOP.net.steam then
	COOP.net.steam.pendingJoin, COOP.net.steam.pendingSecret = COOP.skipOnce.join.key, COOP.skipOnce.join.secret
	COOP.log.info("mods: restarted to match the host's mods, joining again")
end

session.onState(function(state)
	if state == "offline" then
		mods.diff, mods.hostDiff = {}, nil
	elseif state == "ready" and session.isClient() then
		mods.send()
	end
end)

session.onPlayer(function(event, n)
	if event == "left" then
		mods.diff[n] = nil
	end
end)

function mods.url(m)
	return string.format(mods.URL, m.id)
end

function mods.sendToChat(m)
	COOP.chat.say(mods.url(m))
end

function mods.openPage(m)
	if not COOP.net.steam.openWebPage(mods.url(m)) then
		G.love.system.openURL(mods.url(m))
	end
end

-- The list window. back: the Multiplayer window's view to return to.
function mods.open(back)
	COOP.menuUI.overlay("Mod differences", mods.WIDTH, function(ui)
		mods.fill(ui, back)
	end)
end

function mods.fill(ui, back)
	local menu = COOP.menu
	local C, W = COOP.menuUI.COLORS, mods.WIDTH

	local joiner = not session.isHost()

	ui.paragraph(joiner and "The host's mods against yours. Map packs aren't compared."
		or "Joiners whose mods differ from yours. Map packs aren't compared.", C.GREY)

	local function section(heading, list)
		if #list == 0 then
			return
		end

		ui.label(heading, 20, C.GREY, "pixellari18")
		ui.row(26)

		for _, m in ipairs(list) do
			-- Titles are other players' text: never through T's format.
			ui.label(session.cleanName(m.title, 56), 20)

			if m.id then
				ui.button("Send to chat", W - 315, 150, function()
					mods.sendToChat(m)
				end).coopId = "modChat" .. m.id
				ui.button("Open in browser", W - 160, 150, function()
					mods.openPage(m)
				end).coopId = "modOpen" .. m.id
			else
				ui.label("local mod", W - 160, C.GREY, "pixellari18")
			end

			ui.row()
		end
	end

	ui.scroll(mods.LIST_ROWS * 35, function()
		local hd = joiner and mods.hostDiff

		if hd then
			section("The host has, you don't:", hd.extra)
			section("You have, the host doesn't:", hd.missing)
		end

		for n = 1, joiner and 0 or COOP.MAX_PLAYERS do
			local d = mods.diff[n]

			if d then
				ui.label(session.cleanName(session.playerName(n), 96), 10, C.GOLD)
				ui.row(30)
				section("They have, you don't:", d.extra)
				section("You have, they don't:", d.missing)
				ui.row(8)
			end
		end
	end, "mods")

	ui.divider()

	-- Only skipping is possible: a mod you're missing has to be subscribed to on its Workshop page first.
	if joiner and mods.canRestart() then
		ui.paragraph("Restart without your mods the host doesn't have, then join again. Only for this launch: your mod settings stay as they are. Mods that load before co-op can't be skipped.", C.GREY)
	end

	local row = { { "Back", function()
		menu.open(back)
	end } }

	if joiner and mods.canRestart() then
		table.insert(row, 1, { "Restart to match the host", mods.restartMatching })
	end

	ui.buttonRow(row)
end

-- Test hooks (agent bridge). fakeN: this game claims N extra Workshop mods (ids 9000000001...) and resends.
function mods.debugFake(nFake)
	mods.fake = {}

	for i = 1, nFake do
		mods.fake[i] = entry("w:" .. (9000000000 + i), "Fake mod " .. i)
	end

	if session.isClient() and session.ready() then
		mods.send()
	end
end

-- "slot:extra keys/missing keys;..." on the host, "" with no differences.
function mods.debugState()
	local out = {}

	for n = 1, COOP.MAX_PLAYERS do
		local d = mods.diff[n]

		if d then
			local e, m = {}, {}

			for _, x in ipairs(d.extra) do
				e[#e + 1] = x.key
			end

			for _, x in ipairs(d.missing) do
				m[#m + 1] = x.key
			end

			out[#out + 1] = n .. ":" .. table.concat(e, ",") .. "/" .. table.concat(m, ",")
		end
	end

	return table.concat(out, ";")
end

-- "scroll,max,grip" of a list in the open window (key: "mods", "lobby", "browser"), or "none".
function mods.debugScroll(key)
	local f = COOP.menu.frame
	local sp = f and f:isValid() and f.coopScroll and f.coopScroll[key or "mods"]

	if not sp then
		return "none"
	end

	return string.format("%d,%d,%s", sp:getScroll(), math.max(0, sp.canvas.rawH - sp.h), tostring(sp.btnGrip.isVisible))
end
