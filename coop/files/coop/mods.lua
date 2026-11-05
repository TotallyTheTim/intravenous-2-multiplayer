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

	if mods.diff[n] then
		COOP.notify(T("%s has different mods - see the player list", session.playerName(n)), 6)
	end
end)

session.onState(function(state)
	if state == "offline" then
		mods.diff = {}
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
	local menu, ui = COOP.menu, COOP.menuUI.panel("Mod differences", { width = mods.WIDTH, class = "CoopMenuFrame" })
	local C, W = COOP.menuUI.COLORS, mods.WIDTH

	ui.frame.coopBack = true -- X / Esc: back to the Multiplayer window
	ui.paragraph("Joiners whose mods differ from yours. Map packs aren't compared.", C.GREY)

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
		for n = 1, COOP.MAX_PLAYERS do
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
	ui.buttonRow({ { "Back", function()
		menu.open(back)
	end } })
	ui.finish()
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
