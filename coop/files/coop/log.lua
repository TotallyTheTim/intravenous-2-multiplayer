-- print() is a no-op outside DEBUG_MODE and mods get no filesystem, so the overlay is the only log.

local log = {
	lines = {},
	max = 14,
	visible = false, -- only F8 opens it: players got it mid-game (test builds started with it, errors opened it)
	errors = 0,
}
COOP.log = log

-- Mirror the latest line into the window title: readable from outside the game (automation, crashes
-- in the overlay itself).
-- Test builds only: the harness reads the live status from the title; players saw it in the taskbar and on stream.
-- At most every 0.5 s (a setTitle per log line cost frames in a busy level); force: the tick's status title, which
-- carries the latest line anyway. A log line only gets through when that tick is late (stuck frame, crash).
local titleAt = -math.huge
local titleNew = {}

local function title(line, force)
	if COOP.DEBUG then
		local t = love.timer.getTime()

		if force or t - titleAt >= 0.5 then
			titleAt = t
			pcall(love.window.setTitle, "Intravenous 2 [coop] " .. line)
		end
	end
end

-- Everything also goes to <save dir>\coop_log.txt (%APPDATA%\intravenous2), so players can send it in.
local G = COOP.native and COOP.native.G

-- One log per game launch keeps it small enough to send. The previous launch's log is kept as
-- coop_log_prev.txt, since after a crash the useful one is the run before the restart.
-- While mods load, the save folder isn't readable yet (read returns nil, so the old log was never moved and
-- coop_log.txt grew over 180 launches): rotate on the first frame and hold the lines logged before it.
local held = {}

local function rotate()
	local fs = G.love.filesystem
	local old = fs.read("coop_log.txt")

	if old then
		fs.write("coop_log_prev.txt", old)
		fs.remove("coop_log.txt")
	end
end

local function toFile(line)
	if not (G and G.love and G.love.filesystem) then
		return
	end

	COOP.boot(line) -- on disk right away during startup (coop_boot.txt, main.lua)
	line = G.os.date("%H:%M:%S ") .. line .. "\n"

	if held then
		held[#held + 1] = line
	else
		-- Batched: one open/append/close per line cost real time in bursts (hundreds of lines a second). Written
		-- within FLUSH_EVERY, and errors right away (the line before a crash is the one that matters).
		log.pending[#log.pending + 1] = line

		if #log.pending > 50 or line:find(" ERR ", 9, true) then
			log.flush()
		end
	end
end

log.pending, log.FLUSH_EVERY, log.flushedAt = {}, 0.25, 0

function log.flush()
	if #log.pending > 0 and G and G.love and G.love.filesystem then
		pcall(G.love.filesystem.append, "coop_log.txt", table.concat(log.pending))
		log.pending = {}
	end

	log.flushedAt = G and G.love and G.love.timer.getTime() or 0
end

local function rotateOnce()
	if held then
		COOP.boot("first frame")
	end

	if held and G and G.love and G.love.filesystem then
		pcall(rotate)
		pcall(G.love.filesystem.append, "coop_log.txt", table.concat(held))
	end

	held = nil
end

local function push(prefix, msg)
	toFile(prefix .. tostring(msg))
	table.insert(log.lines, prefix .. tostring(msg))
	title(prefix .. tostring(msg))

	-- The tick's title shows every line since its last one (the harness greps for marker lines like CONTINUED).
	if COOP.DEBUG then
		titleNew[#titleNew + 1] = prefix .. tostring(msg)

		if #titleNew > 4 then
			table.remove(titleNew, 1)
		end
	end

	while #log.lines > log.max do
		table.remove(log.lines, 1)
	end
end

-- Up to TOASTS at once, newest at the bottom: one slot made every notice wipe the one before ("X joined" hid a
-- join refusal's reason). The same text again only extends its time.
log.TOASTS = 3
COOP.toasts = {}

function COOP.notify(text, seconds)
	local t, untilTime = COOP.T(text), love.timer.getTime() + (seconds or 4)

	log.info(text)

	for _, o in ipairs(COOP.toasts) do
		if o.text == t then
			o.untilTime = untilTime

			return
		end
	end

	table.insert(COOP.toasts, { text = t, untilTime = untilTime })

	while #COOP.toasts > log.TOASTS do
		table.remove(COOP.toasts, 1)
	end
end

function log.info(msg)
	push("", msg)
end

function log.error(msg)
	log.errors = log.errors + 1
	log.lastError = tostring(msg)

	push("ERR ", msg)
end

-- Every hook body runs through this so a mod bug degrades to an overlay line instead of a crash.
function log.guard(where, fn, ...)
	local ok, a, b, c = pcall(fn, ...)

	if not ok then
		log.error(where .. ": " .. tostring(a))

		return nil
	end

	return a, b, c
end

-- Silent exits (no crashlog, no QUIT line) and slow long sessions: every second coop_alive_<pid>.txt is
-- overwritten with what this instance was doing (state, last net traffic, Lua heap, graphics objects), so after a
-- silent death it holds the last second before it, and side by side over a session it shows what grows.
local function heartbeat(frames, worst)
	local s = COOP.net.session
	local p = COOP.players[1]
	local st = G.love.graphics.getStats()
	local counts, parts = s and s.counts or {}, {}

	for t, n in pairs(counts) do
		parts[#parts + 1] = t .. "=" .. n
	end

	table.sort(parts)

	if s then
		s.counts = {}
	end

	local text = string.format("%s frame=%d fps=%d worst_dt=%.3f lua_kb=%d tex_mb=%.0f images=%d canvases=%d fonts=%d "
		.. "draws=%d frameFns=%d level=%s session=%s/%s P1=%s msgs: %s | last: %s",
		G.os.date("%H:%M:%S"), frames, G.love.timer.getFPS(), worst, G.collectgarbage("count"), st.texturememory / 1048576,
		st.images, st.canvases, st.fonts, st.drawcalls, #COOP.frameFns, tostring(game.worldObject ~= nil),
		tostring(s and s.role), tostring(s and s.state), tostring(p and p.state and p.state.id),
		table.concat(parts, " "), tostring(log.lines[#log.lines]))

	pcall(G.love.filesystem.write, "coop_alive_" .. tostring(COOP.agent and COOP.agent.pid) .. ".txt", text)
end

-- Startup watch for games that close without a crash log (coop_boot.txt): a heartbeat every second for the first
-- minute (how far did it get: splash, menu, level, session), and a trace of whoever asks the game to quit.
function log.watchBoot()
	local start, last, frames, worst = G.love.timer.getTime(), -1, 0, 0

	table.insert(COOP.frameFns, function(dt)
		frames = frames + 1
		worst = math.max(worst, dt or 0)

		local t = math.floor(G.love.timer.getTime() - start)

		if t > last then
			last = t
			pcall(heartbeat, frames, worst)
			worst = 0

			if t <= 60 then
				local s = COOP.net.session

				COOP.boot(string.format("alive frame=%d splash=%s menu=%s level=%s session=%s/%s", frames,
					tostring(G.splash and G.splash.images ~= nil and next(G.splash.images) ~= nil),
					tostring(G.mainMenu and G.mainMenu.active), tostring(game.worldObject ~= nil),
					tostring(s and s.role), tostring(s and s.state)))
			end
		end
	end)

	local function traced(owner, name, label)
		local orig = owner and owner[name]

		if type(orig) == "function" then
			owner[name] = function(...)
				local msg = "QUIT via " .. label .. ": " .. (G.debug.traceback():gsub("\n%s*", " / ")):sub(1, 800)

				COOP.boot(msg)
				pcall(G.love.filesystem.append, "coop_log.txt", G.os.date("%H:%M:%S ") .. msg .. "\n")

				return orig(...)
			end
		end
	end

	traced(G.love.event, "quit", "love.event.quit")
	traced(G.os, "exit", "os.exit")

	-- love.quit runs on every orderly shutdown (window closed too). The game has none: a logging one, returning
	-- nothing so the quit goes ahead. No "QUIT" line at all before a close means the process died (native crash).
	-- Closing the window also says goodbye: without it the others heard nothing until the 60 s timeout.
	local function bye()
		local s = COOP.net and COOP.net.session

		if s and s.role then
			pcall(s.leave, "left")
		end
	end

	if G.love.quit == nil then
		G.love.quit = function()
			log.flush()
			COOP.boot("QUIT: game shutting down normally (window closed or quit)")
			pcall(G.love.filesystem.append, "coop_log.txt", G.os.date("%H:%M:%S ") .. "QUIT: game shutting down normally\n")
			bye()
		end
	else
		traced(G.love, "quit", "love.quit")

		local orig = G.love.quit

		G.love.quit = function(...)
			bye()

			return orig(...)
		end
	end
end

local titleTimer = 0

-- Called from the per-frame tick: keeps the window title on the live status line.
function log.tick(dt)
	rotateOnce()

	if #log.pending > 0 and G.love.timer.getTime() - log.flushedAt >= log.FLUSH_EVERY then
		log.flush()
	end

	titleTimer = titleTimer - dt

	if titleTimer <= 0 then
		titleTimer = 0.5
		local lines = #titleNew > 0 and table.concat(titleNew, " | ") or tostring(log.lines[#log.lines])

		titleNew = {}
		title(log.status() .. " | " .. lines .. " | draws=" .. log.drawCalls .. " errs=" .. log.errors .. " " .. tostring(log.lastError or ""), true)
	end
end

function log.status()
	local p1, p2 = COOP.players[1], COOP.players[2]
	local function desc(p)
		if not p then
			return "-"
		end

		local ammo = ""

		if p.weapon then
			local ok, txt = pcall(p.weapon.getLoadedAmmoText, p.weapon)

			ammo = " ammo=" .. (ok and tostring(txt) or "?")
		end

		return string.format("%d,%d hp=%s w=%d%s%s%s", p.x or 0, p.y or 0, tostring(p.health), #(p.weapons or {}), ammo, p.dead and " DEAD" or "", p.inputEnabled and "" or " noinput")
	end

	local targeting = p2 and COOP.ai and COOP.ai.countTargeting(p2) or 0

	local net = COOP.net.session and COOP.net.session.status() or "offline"
	local pid = COOP.agent and COOP.agent.pid and ("pid" .. COOP.agent.pid .. " ") or ""

	return string.format("%s[%s] P1 %s | P2 %s tgt=%d ts=%.2f [%s]", pid, net, desc(p1), desc(p2), targeting, game.timescale or -1, COOP.sources[2] and COOP.sources[2].name or "no input")
end

-- Game bug: setupCursor (every resolution change) frees self.cursor, a field nothing sets, instead of the
-- cursorIdle/cursorClick it made last time. Each change leaked two Windows cursors until the process hit its
-- handle limit: "Cannot create cursor: CreateIconIndirect() ... Window Manager objects", a crash (often at
-- startup in tests, two games at once). Free the old ones; if Windows still refuses, keep the system cursor.
do
	local origSetupCursor = render.setupCursor

	function render.setupCursor(self, ...)
		love.mouse.setCursor()

		for _, k in ipairs({ "cursorIdle", "cursorClick" }) do
			if self[k] then
				pcall(self[k].release, self[k])
				self[k] = nil
			end
		end

		local ok, err = pcall(origSetupCursor, self, ...)

		if not ok then
			love.graphics.setCanvas() -- the failed copy left its cursor canvas bound
			love.mouse.setCursor()
			self.cursorIdle, self.cursorClick = nil, nil
			log.error("game cursor unavailable, using the system cursor: " .. tostring(err))
		end
	end
end

-- Game bug: sound.manager.play stores the source actor in the pooled channel (setPositionData) before it checks
-- the volume. A sound too far away to hear never plays, so remove() never clears that parent: the channel keeps the
-- actor, and through actor.worldObject the whole level, after a save load (31 of 39 old NPCs + the old world were
-- still alive after reload + full GC; a level is ~200 MB of Lua). Drop the parent of a sound that didn't start.
do
	local origPlay = sound.manager.play

	function sound.manager.play(self, ...)
		local c, played = origPlay(self, ...)

		if c and not c.processing then
			c.parent = nil
		end

		return c, played
	end
end

-- Player-facing text in the game's look (as the PVP mod draws it): the pixel font, whole-number scale for the
-- screen size, a drop shadow instead of a grey bar. Cached per string; the cache is dropped when it grows, so
-- texts with changing numbers can't pile up.
local textCache, textCount = {}, 0

function log.textScale()
	local _, h = love.graphics.getDimensions()

	return math.max(1, math.floor(h / 540 + 0.25))
end

local function textOf(str)
	local t = textCache[str]

	if t then
		return t
	end

	if textCount > 300 then
		textCache, textCount = {}, 0
	end

	local font

	pcall(function()
		font = G.fonts.get("pixellari22")
	end)

	font = COOP.wideFont(font or love.graphics.newFont(18), str)
	t = love.graphics.newText(font, str)
	textCache[str], textCount = t, textCount + 1

	return t
end

-- Centred at cx, top at y, scale k, shrunk to fit maxW pixels. Returns the height drawn.
function log.drawText(str, cx, y, k, r, g, b, a, maxW)
	local gr = love.graphics
	local t = textOf(str)
	local tw, th = t:getWidth(), t:getHeight()

	if maxW and tw * k > maxW then
		k = math.max(0.5, maxW / tw)
	end

	local x = math.floor(cx - tw * k / 2)

	gr.setColorRaw(0, 0, 0, 0.85 * (a or 1))
	gr.draw(t, x + k, math.floor(y) + k, 0, k, k)
	gr.setColorRaw(r or 1, g or 1, b or 1, a or 1)
	gr.draw(t, x, math.floor(y), 0, k, k)

	return th * k
end

local origFrameFinished = render.onFrameFinished

log.drawCalls = 0

-- love.draw runs every frame in menus and levels alike, so the mod's per-frame work (network, agent,
-- title) hangs off it rather than off the player update.
-- A drawing that errors between its push and pop left the push on the stack: one more every frame until LÖVE's
-- stack limit crashed the game (a Cyrillic name broke the health bar every frame, 2026-10-08). Unwind after it.
local function drawGuard(where, fn)
	local g = love.graphics
	local depth = g.getStackDepth()

	log.guard(where, fn)

	while g.getStackDepth() > depth do
		g.pop()
	end
end

function render.onFrameFinished(self, ...)
	log.drawCalls = log.drawCalls + 1

	local dt = love.timer.getDelta()

	for _, fn in ipairs(COOP.frameFns) do
		log.guard("frame", fn, dt)
	end

	-- Player-facing screen-space drawing (teammate pointer), before the debug overlay.
	drawGuard("pointer", function()
		if COOP.pointer then
			local g = love.graphics

			g.push("all")
			g.origin()
			g.setCanvas()
			g.setShader()
			COOP.pointer.draw()
			COOP.pointer.drawBar()
			g.pop()
		end
	end)

	if log.visible then
		drawGuard("overlay", function()
			local g = love.graphics

			g.push("all")
			g.origin()
			g.setCanvas()
			g.setShader()
			g.setScissor()
			g.setStencilTest()
			g.setColorMask(true, true, true, true)
			g.setBlendMode("alpha")
			log.font = log.font or g.newFont(14)
			g.setFont(log.font)

			local y = 8

			g.setColorRaw(0, 0, 0, 0.6)
			g.rectangle("fill", 4, 4, 620, 18 * (#log.lines + 2) + 8)
			g.setColorRaw(1, 0.85, 0.3, 1)
			local hint = COOP.T("Press F8 again to close the debug view")

			g.setFont(COOP.wideFont(log.font, hint)) -- the default font has no Cyrillic
			g.print(hint, 10, y)
			g.setFont(log.font)
			y = y + 18
			g.setColorRaw(0.6, 1, 0.6, 1)
			g.print("[coop] " .. log.status(), 10, y)

			for i = 1, #log.lines do
				local line = log.lines[i]

				y = y + 18

				if line:sub(1, 4) == "ERR " then
					g.setColorRaw(1, 0.4, 0.4, 1)
				else
					g.setColorRaw(1, 1, 1, 1)
				end

				g.print(line, 10, y)
			end

			if COOP.net.npcs and COOP.net.npcs.drawDebug then
				COOP.net.npcs.drawDebug(g)
			end

			if COOP.net.own then
				COOP.net.own.drawDebug(g)
			end

			g.pop()
		end)
	end

	-- Short player-facing notices (COOP.notify): connection events etc., top of the screen.
	local now = love.timer.getTime()

	for i = #COOP.toasts, 1, -1 do
		if now >= COOP.toasts[i].untilTime then
			table.remove(COOP.toasts, i)
		end
	end

	if #COOP.toasts > 0 then
		drawGuard("toast", function()
			local g = love.graphics
			local w, h = g.getDimensions()
			local k = log.textScale()
			local y = math.floor(h * 0.07)

			g.push("all")
			g.origin()
			g.setCanvas()
			g.setShader()

			for _, o in ipairs(COOP.toasts) do
				local a = math.min(1, (o.untilTime - now) * 2) -- fades out over its last half second

				y = y + log.drawText(o.text, w / 2, y, k, 1, 1, 1, a, w * 0.8) + 4 * k
			end

			g.pop()
		end)
	end

	if COOP.chat then
		drawGuard("chat", COOP.chat.draw)
	end

	-- With the Multiplayer panel open the panel shows it instead (the banner covered the panel).
	if COOP.banner and not (COOP.menu and COOP.menu.isOpen()) then
		drawGuard("banner", function()
			local g = love.graphics

			local w, h = g.getDimensions()
			local k = log.textScale()
			local y = math.floor(h * 0.28)

			g.push("all")
			g.origin()
			g.setCanvas()
			g.setShader()
			y = y + log.drawText(COOP.T(COOP.banner), w / 2, y, k + 1, 1, 1, 1, 1, w * 0.9) + 6 * k

			-- One line per player under it (COOP.bannerLines = { { text, r, g, b }, ... }): who is doing what.
			for _, l in ipairs(COOP.bannerLines or {}) do
				y = y + log.drawText(l[1], w / 2, y, k, l[2], l[3], l[4], 1, w * 0.9) + 2 * k
			end

			g.pop()
		end)
	end

	return origFrameFinished(self, ...)
end
