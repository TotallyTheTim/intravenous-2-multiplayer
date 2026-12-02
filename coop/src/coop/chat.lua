-- Text chat, online only. The chat key (Enter by default, rebindable under Controls) opens a line at the top left;
-- Enter sends it, Esc throws it away. While it is open every key press goes to the line, not the game.
--
-- The host keeps the chat: every line gets the host's sequence number (i) and the host sends the last LOG_LINES
-- lines to everyone each second (and at once on a new line). A joiner sends its unconfirmed lines (c: its own
-- counter) to the host each second until the host's ack (a[n] = the last c it took from player n) covers them.
-- Both go unreliable on their own channel (transport.CHAT_CHANNEL): a dropped packet costs at most a second.
--   chat (joiner -> host): { l = { { c, s }, ... } }
--   chat (host -> all):    { log = { { i, n, c, s }, ... }, a = { [n] = c } }

local chat = {
	COMMAND = "coop_chat",
	MAX_BYTES = 150, -- per line (UTF-8 bytes)
	LOG_LINES = 10, -- lines the host resends
	KEEP = 40, -- lines kept on screen (a /help is one line per command); the open chat shows what fits the zone
	RESEND = 1, -- s
	SHOW = 10, -- s a line stays up while the chat is closed
	open = false,
	text = "",
}
COOP.chat = chat

local session = COOP.net.session
local transport = COOP.net.transport

local lines = {} -- shown: { name, color, s, at }
local hostLog, hostSeq, hostAck = {}, 0, {} -- host only
local pending, myC, lastSeq = {}, 0, 0 -- joiner: unconfirmed lines, own counter, last host line shown
local sendAt = 0

-- n nil: a yellow system line (join/leave), local to each screen.
-- The name keeps the hue and saturation the player picked, always bright, over a dark shadow of the same hue:
-- a near-black pick stays readable.
local function nameColors(hex)
	local color = COOP.menu and COOP.menu.color
	local ok, L, C, H = pcall(color and color.toOklch, hex)

	if not ok then
		return "#ffffff", "#000000"
	end

	return color.fromOklch(math.max(L, 0.82), C, H), color.fromOklch(0.3, C * 0.6, H)
end

-- Mute (this screen only): by SteamID, so it follows the player across rejoins; by network ID without Steam.
local muted = {}

local function muteKey(n)
	return n and (session.playerSteamId(n) or ("n" .. tostring(n))) or nil
end

function chat.mute(n, on)
	local k = muteKey(tonumber(n))

	if k then
		muted[k] = on and true or nil
	end
end

function chat.isMuted(n)
	local k = muteKey(tonumber(n))

	return k ~= nil and muted[k] == true
end

local function show(n, s)
	local bright, dark

	if n then
		bright, dark = nameColors(session.playerColor(n))
	end

	lines[#lines + 1] = { name = n and session.playerName(n), bright = bright, dark = dark, s = s, mk = muteKey(n),
		at = love.timer.getTime(), time = COOP.native.G.os.date("%H:%M") } -- local time it arrived

	if #lines > chat.KEEP then
		table.remove(lines, 1)
	end
end

local function send(msg)
	session.send(msg, false, nil, nil, transport.CHAT_CHANNEL)
end

local function broadcast()
	local from = math.max(1, #hostLog - chat.LOG_LINES + 1)

	send({ t = "chat", log = { unpack(hostLog, from) }, a = hostAck })
end

local function hostAdd(n, c, s)
	hostSeq = hostSeq + 1
	hostLog[#hostLog + 1] = { hostSeq, n, c, s }

	if #hostLog > chat.LOG_LINES then
		table.remove(hostLog, 1)
	end

	show(n, s)
end

-- The lines this screen shows (muted players' left out). Also the lobby's chat box and the test bridge (chat_test.py).
local function visible()
	if next(muted) == nil then
		return lines
	end

	local out = {}

	for _, l in ipairs(lines) do
		if not (l.mk and muted[l.mk]) then
			out[#out + 1] = l
		end
	end

	return out
end

function chat.debugLines()
	return visible()
end

-- A yellow line on this screen only (chat command replies).
function chat.system(s)
	show(nil, tostring(s))
end

-- Enter on the open line. A "/" command keeps the line open (empty) for the next one; chat closes it.
function chat.submit()
	local s = chat.text

	if s:match("^%s*/") and COOP.chatCommand then
		chat.text = ""
	else
		chat.close()
	end

	chat.say(s)
end

-- A line from this player: typed, or a mod link from the mod differences window (coop/mods.lua).
function chat.say(s)
	s = session.cleanName(s, chat.MAX_BYTES):match("^%s*(.-)%s*$")

	if s == "" or not session.role then
		--@iv3 start
		return
	end

	-- "/smooth [n]": how teammates move on this screen (coop/net/sync_players.lua sp.STRATS), for trying them in a real
	-- game. Only this screen changes; each player picks their own. No number: show the current one.
	local smoothArg = s:match("^/smooth%s*(%d*)$")

	if smoothArg then
		local sp = COOP.net.players
		local n = tonumber(smoothArg)

		if n and sp.STRATS[n] then
			sp.STRAT = n
		end

		COOP.notify(string.format("Teammate smoothing %d: %s (/smooth 1 capped, 20 light, 24 scales with ping, 0 original)",
			sp.STRAT, sp.STRATS[sp.STRAT].name), 8)

		--@iv3 end
		return
	end

	-- "/..." goes to whoever handles chat commands (PVP's commands.lua), never to the others.
	if s:sub(1, 1) == "/" and COOP.chatCommand then
		COOP.log.guard("chat command", COOP.chatCommand, s)

		return
	end

	myC = myC + 1

	if session.isHost() then
		hostAdd(1, myC, s)
		broadcast()
	else
		pending[#pending + 1] = { myC, s }
		show(session.myId(), s)
		send({ t = "chat", l = pending })
	end

	sendAt = love.timer.getTime() + chat.RESEND
end

function chat.openLine()
	chat.open, chat.text, chat.skipText = true, "", true
	love.keyboard.setTextInput(true)
	love.keyboard.setKeyRepeat(true)
end

function chat.close()
	chat.open, chat.text = false, ""
	love.keyboard.setTextInput(false)
	love.keyboard.setKeyRepeat(false)
end

session.on("chat", function(msg)
	if session.isHost() then
		local n = msg.n
		local last = hostAck[n] or 0
		local added = false

		for _, e in ipairs(type(msg.l) == "table" and msg.l or {}) do
			local c, s = tonumber(e[1]), session.cleanName(e[2], chat.MAX_BYTES)

			if c and c > last and s ~= "" then
				last = c
				hostAdd(n, c, s)
				added = true
			end
		end

		hostAck[n] = last

		if added then
			broadcast()
		end

		return
	end

	local me = session.myId()

	for _, e in ipairs(type(msg.log) == "table" and msg.log or {}) do
		local i, n = tonumber(e[1]), tonumber(e[2])

		if i and n and i > lastSeq then
			lastSeq = i

			if n ~= me then -- our own lines went up when we sent them
				show(n, session.cleanName(e[4], chat.MAX_BYTES))
			end
		end
	end

	local acked = type(msg.a) == "table" and tonumber(msg.a[me]) or 0

	while pending[1] and pending[1][1] <= acked do
		table.remove(pending, 1)
	end
end)

session.onState(function(state)
	if state == "offline" then
		lines, hostLog, hostSeq, hostAck, pending, myC, lastSeq = {}, {}, 0, {}, {}, 0, 0

		if chat.open then
			chat.close()
		end
	end
end)

-- A player who rejoins in the same slot counts its lines from 1 again.
session.onPlayer(function(event, n, entry)
	local name = entry and entry.name or session.playerName(n)

	if event == "left" then
		hostAck[n] = nil
		show(nil, COOP.T("%s left the game", name))
	elseif event == "joined" then
		show(nil, COOP.T("%s joined the game", name))
	end
end)

table.insert(COOP.frameFns, function()
	chat.skipText = false

	if chat.open and not session.role then
		chat.close()
	end

	local now = love.timer.getTime()

	if not session.role or now < sendAt then
		return
	end

	sendAt = now + chat.RESEND

	if session.isHost() then
		if #hostLog > 0 then
			broadcast()
		end
	elseif #pending > 0 then
		send({ t = "chat", l = pending })
	end
end)

-- Input --------------------------------------------------------------------------------------------------------

-- In the game's Controls list like any other key. Bindings load before mods, so a fresh command gets its default
-- here (unless Enter already does something else).
keyBinding.DEFAULT_KEYS[chat.COMMAND] = "return"
keyBinding:addCommandName(chat.COMMAND, COOP.T("Chat (co-op)"))

if not keyBinding:getCommandKey(chat.COMMAND, true) and not keyBinding.assignedKeys["return"] then
	keyBinding:attemptBind("return", chat.COMMAND)
end

keyBinding:assignCallbackToCommand(chat.COMMAND, function()
	if session.role and game.worldObject and not chat.open then
		chat.openLine()
	end

	return true
end)

-- Tab on a "/" line (host, PVP's commands.lua): the word becomes the first match, Tab again the next (Shift+Tab back).
-- One match: it and a space. Any other edit changes chat.text and ends the cycle.
local tabCyc -- { text = line after the last Tab, head, items, i }

local function tabComplete(back)
	local cyc = tabCyc

	if not (cyc and cyc.text == chat.text) then
		local start, items = COOP.chatComplete(chat.text)

		if not start or #items == 0 then
			return
		end

		cyc = { head = chat.text:sub(1, start - 1), items = items, i = 0 }

		if #items == 1 then
			chat.text, tabCyc = cyc.head .. items[1].v .. " ", nil

			return
		end
	end

	local n = #cyc.items

	cyc.i = back and (cyc.i <= 1 and n or cyc.i - 1) or (cyc.i % n + 1)
	chat.text = cyc.head .. cyc.items[cyc.i].v
	cyc.text, tabCyc = chat.text, cyc
end

-- What fits the word being typed, for the line above the input (the usage when nothing does); while Tab cycles, the
-- current match in [ ], kept in view.
chat.HINTS = 8

local function hintLine()
	if not (COOP.chatComplete and chat.text:sub(1, 1) == "/") then
		return nil
	end

	local items, cur = nil, nil

	if tabCyc and tabCyc.text == chat.text then
		items, cur = tabCyc.items, tabCyc.i
	else
		local start, usage

		start, items, usage = COOP.chatComplete(chat.text)

		if not start then
			return nil
		elseif #items == 0 then
			return usage
		end
	end

	local from = math.max(1, (cur or 0) - chat.HINTS + 1)
	local last = math.min(#items, from + chat.HINTS - 1)
	local out = {}

	for i = from, last do
		out[#out + 1] = i == cur and ("[" .. items[i].label .. "]") or items[i].label
	end

	return (from > 1 and "…   " or "") .. table.concat(out, "   ") .. (last < #items and "   …" or "")
end

chat.debugHint = hintLine -- test bridge

local origKeyPress = inputService.handleKeyPress

-- Releases still reach the game, so a key held when the chat opened doesn't stay held.
function inputService.handleKeyPress(self, key, ...)
	if not chat.open then
		local chatKey = session.role and key == keyBinding:getCommandKey(chat.COMMAND, true) and not love.keyboard.hasTextInput()

		-- The lobby (also the pause menu's Players window) has its own chat box: the key goes there.
		if chatKey and COOP.lobbyUI and COOP.lobbyUI.focusChat and COOP.lobbyUI.focusChat() then
			return true
		end

		-- Other menus don't run key bindings: open from here, unless a text box has the keyboard.
		if chatKey and not game.worldObject then
			chat.openLine()

			return true
		end

		return origKeyPress(self, key, ...)
	end

	if key == "return" or key == "kpenter" then
		chat.submit()
	elseif key == "escape" then
		chat.close()
	elseif key == "tab" and COOP.chatComplete and chat.text:sub(1, 1) == "/" then
		COOP.log.guard("chat complete", tabComplete, love.keyboard.isDown("lshift", "rshift"))
	elseif key == "backspace" then
		-- Drop the last whole UTF-8 character.
		chat.text = chat.text:gsub("[%z\1-\127\194-\244][\128-\191]*$", "")
	end

	return true
end

local origTextInput = inputService.handleTextInput

function inputService.handleTextInput(self, text, ...)
	if not chat.open then
		return origTextInput(self, text, ...)
	end

	-- The key that opened the line may also type its character in the same frame.
	if not chat.skipText then
		chat.text = COOP.net.session.cleanName(chat.text .. text, chat.MAX_BYTES)
	end
end

-- Drawing (from render.onFrameFinished, coop/log.lua) -----------------------------------------------------------

local function rgb(hex)
	local r, g, b = tostring(hex):match("^#(%x%x)(%x%x)(%x%x)$")

	return (tonumber(r, 16) or 255) / 255, (tonumber(g, 16) or 255) / 255, (tonumber(b, 16) or 255) / 255
end

-- Always the game's Roboto (readable, has Cyrillic), sized so an average character is CHAR_W of the screen width
-- (~9 px at 1920). One font per screen width.
chat.CHAR_W = 0.0047
local fontW, font = nil, nil
local SAMPLE = "The quick brown fox jumps over the lazy dog"

local function chatFont(w)
	if fontW ~= w then
		local newFont = COOP.native.G.love.graphics.newFont
		local probe = newFont("fonts/RobotoCondensed-Regular.ttf", 100)
		local size = math.floor(100 * w * chat.CHAR_W / (probe:getWidth(SAMPLE) / #SAMPLE) + 0.5)

		probe:release()

		if font then
			font:release() -- the window was resized
		end

		fontW, font = w, newFont("fonts/RobotoCondensed-Regular.ttf", math.max(8, size))
	end

	return font
end

function chat.draw()
	-- The lobby shows the chat itself (coop/menu_lobby.lua).
	local lines = visible()

	if #lines == 0 and not chat.open or not chat.open and COOP.lobbyUI and COOP.lobbyUI.isOpen() then
		return
	end

	local layout = COOP.layout
	local g = love.graphics
	local w = g.getDimensions()
	local f = chatFont(w)
	local lh = f:getHeight()
	local d = math.max(1, math.floor(lh / 20)) -- shadow offset and padding unit
	layout.ZONES.chat.tall = chat.open

	local _, _, zoneW = layout.rect("chat")
	local maxW = zoneW - 4 * d -- the backing panel adds 2d each side
	local now = love.timer.getTime()
	local rows, total = {}, 0

	-- Open: the whole history (the last LOG_LINES lines), faded ones included. Closed: only lines still fading out.
	local function row(lead, name, body, a, bright, dark, yellow, hint)
		local _, wrapped = f:getWrap(lead .. name .. body, maxW)

		rows[#rows + 1] = { lead = lead, name = name, wrapped = wrapped, a = a, bright = bright, dark = dark, yellow = yellow,
			hint = hint }
		total = total + #wrapped * lh
	end

	for _, l in ipairs(lines) do
		local a = chat.open and 1 or math.min(1, chat.SHOW - (now - l.at))

		if a > 0 then
			if l.name then
				row(l.time .. " ", l.name, ": " .. l.s, a, l.bright, l.dark)
			else
				row(l.time .. " ", "", l.s, a, nil, nil, true)
			end
		end
	end

	if chat.open then
		local cursor = math.floor(now * 2) % 2 == 0 and "_" or ""

		local hint = hintLine()

		if hint then
			row("", "", hint, 1, nil, nil, nil, true)
		end

		row("", "", "> " .. chat.text .. cursor, 1)
	end

	if #rows == 0 then
		return
	end

	-- Left column under the game's phone dialogue, newest line at the bottom (the zone grows up). The zone is "fit":
	-- taller than the room left, the slot shrinks and the oldest lines are cut at the top (whole lines), so the input
	-- line and the hint row always show.
	layout.add("chat", total, 10, function(zx, zy, _, zh)
		local y = zy + zh - total
		local x = zx + 2 * d

		g.setScissor(zx, y + math.ceil((zy - y) / lh) * lh, maxW + 4 * d, total)

		-- The game caches setFont (engine/extralove.lua): pop() alone restores the real font but not the cache, and the
		-- next frame's setFont(f) was then skipped, drawing the chat in the game's pixel font. Set it back by hand.
		local prevFont = g.getFont()

		g.setFont(f)

		-- All white, no outline. Only the name gets a shadow in the player's colour: a very dark colour stays readable.
		for _, r in ipairs(rows) do
			local a = r.a

			-- 0.7 let bright floors (IV3's lit courtyards) wash the white text out; this is still see-through
			layout.panel(zx, y, maxW + 4 * d, #r.wrapped * lh, 0.95 * a)

			local nx = x + f:getWidth(r.lead)

			if r.name ~= "" then
				local cr, cg, cb = rgb(r.dark)

				g.setColorRaw(cr, cg, cb, a)
				g.print(r.name, nx + d, y + d)
			end

			if r.hint then
				g.setColorRaw(0.7, 0.85, 1, a) -- light blue: not a chat line
			else
				g.setColorRaw(1, 1, r.yellow and 0.33 or 1, a)
			end

			for j, l in ipairs(r.wrapped) do
				g.print(l, x, y + (j - 1) * lh)
			end

			if r.name ~= "" then
				local cr, cg, cb = rgb(r.bright)

				g.setColorRaw(cr, cg, cb, a)
				g.print(r.name, nx, y)
			end

			y = y + #r.wrapped * lh
		end

		g.setFont(prevFont)
	end)
end

return chat
