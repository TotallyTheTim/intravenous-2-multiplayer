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
	LOG_LINES = 10, -- lines the host resends; also what an open chat shows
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

local function show(n, s)
	local bright, dark

	if n then
		bright, dark = nameColors(session.playerColor(n))
	end

	lines[#lines + 1] = { name = n and session.playerName(n), bright = bright, dark = dark, s = s,
		at = love.timer.getTime(), time = COOP.native.G.os.date("%H:%M") } -- local time it arrived

	if #lines > chat.LOG_LINES then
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

-- Test bridge (chat_test.py).
function chat.debugLines()
	return lines
end

-- Enter on the open line.
function chat.submit()
	local s = chat.text

	chat.close()
	chat.say(s)
end

-- A line from this player: typed, or a mod link from the mod differences window (coop/mods.lua).
function chat.say(s)
	s = session.cleanName(s, chat.MAX_BYTES):match("^%s*(.-)%s*$")

	if s == "" or not session.role then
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

local origKeyPress = inputService.handleKeyPress

-- Releases still reach the game, so a key held when the chat opened doesn't stay held.
function inputService.handleKeyPress(self, key, ...)
	if not chat.open then
		-- Menus (the lobby) don't run key bindings: open from here, unless a text box has the keyboard.
		if session.role and not game.worldObject and key == keyBinding:getCommandKey(chat.COMMAND, true)
			and not love.keyboard.hasTextInput() then
			chat.openLine()

			return true
		end

		return origKeyPress(self, key, ...)
	end

	if key == "return" or key == "kpenter" then
		chat.submit()
	elseif key == "escape" then
		chat.close()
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
-- (~10.5 px at 1920). One font per screen width.
chat.CHAR_W = 0.0055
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
	if #lines == 0 and not chat.open then
		return
	end

	local layout = COOP.layout
	local g = love.graphics
	local w = g.getDimensions()
	local f = chatFont(w)
	local lh = f:getHeight()
	local d = math.max(1, math.floor(lh / 20)) -- shadow offset and padding unit
	local _, _, zoneW = layout.rect("chat")
	local maxW = zoneW - 4 * d -- the backing panel adds 2d each side
	local now = love.timer.getTime()
	local rows, total = {}, 0

	-- Open: the whole history (the last LOG_LINES lines), faded ones included. Closed: only lines still fading out.
	local function row(lead, name, body, a, bright, dark, yellow)
		local _, wrapped = f:getWrap(lead .. name .. body, maxW)

		rows[#rows + 1] = { lead = lead, name = name, wrapped = wrapped, a = a, bright = bright, dark = dark, yellow = yellow }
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

		row("", "", "> " .. chat.text .. cursor, 1)
	end

	if #rows == 0 then
		return
	end

	-- Left column under the game's phone dialogue, newest line at the bottom (the zone grows up).
	layout.add("chat", total, 10, function(zx, y)
		local x = zx + 2 * d

		-- The game caches setFont (engine/extralove.lua): pop() alone restores the real font but not the cache, and the
		-- next frame's setFont(f) was then skipped, drawing the chat in the game's pixel font. Set it back by hand.
		local prevFont = g.getFont()

		g.setFont(f)

		-- All white, no outline. Only the name gets a shadow in the player's colour: a very dark colour stays readable.
		for _, r in ipairs(rows) do
			local a = r.a

			layout.panel(zx, y, maxW + 4 * d, #r.wrapped * lh, 0.7 * a)

			local nx = x + f:getWidth(r.lead)

			if r.name ~= "" then
				local cr, cg, cb = rgb(r.dark)

				g.setColorRaw(cr, cg, cb, a)
				g.print(r.name, nx + d, y + d)
			end

			g.setColorRaw(1, 1, r.yellow and 0.33 or 1, a)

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
