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

-- color: optional { r, g, b } (0..1) for the text, e.g. the player it is about.
function COOP.notify(text, seconds, color)
	local t, untilTime = COOP.T(text), love.timer.getTime() + (seconds or 4)

	log.info(text)

	for _, o in ipairs(COOP.toasts) do
		if o.text == t then
			o.untilTime = untilTime

			return
		end
	end

	table.insert(COOP.toasts, { text = t, untilTime = untilTime, color = color })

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

	local tx = {}

	for t, b in pairs(s and s.tx or {}) do
		tx[#tx + 1] = t .. "=" .. b
	end

	table.sort(tx)

	if s then
		s.counts, s.tx = {}, {}
	end

	local text = string.format("%s frame=%d fps=%d worst_dt=%.3f lua_kb=%d tex_mb=%.0f images=%d canvases=%d fonts=%d "
		.. "draws=%d frameFns=%d level=%s session=%s/%s P1=%s msgs: %s tx_bytes: %s | last: %s",
		G.os.date("%H:%M:%S"), frames, G.love.timer.getFPS(), worst, G.collectgarbage("count"), st.texturememory / 1048576,
		st.images, st.canvases, st.fonts, st.drawcalls, #COOP.frameFns, tostring(game.worldObject ~= nil),
		tostring(s and s.role), tostring(s and s.state), tostring(p and p.state and p.state.id),
		table.concat(parts, " "), table.concat(tx, " "), tostring(log.lines[#log.lines]))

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

--@iv3 start
-- IV3 engine race: the sound thread swaps a channel's source for a fresh clone (sound_worker_thread, a stream whose
-- effect changed) and releases the old one at once, but the main thread hears of the swap only in its next
-- processResults. A play in between set the volume on the released source: "Cannot use object after it has been
-- released" (sound_container.resetVolume, iv2_map3 mk4 pump, 2026-12-01). Co-op plays every teammate's weapon
-- sounds too, so it hit more often. Until the new source arrives, calls on a released one are skipped.
do
	local okSC, SC = pcall(COOP.native.G.require, "engine/sound_container")

	if okSC and type(SC) == "table" then
		local function released(self)
			local o = self.soundObj

			return o ~= nil and not pcall(o.getVolume, o)
		end

		for _, k in ipairs({ "setPitch", "onPlayed", "setVolume", "resetVolume", "_updateSound" }) do
			local orig = SC[k]

			if type(orig) == "function" then
				SC[k] = function(self, ...)
					if released(self) then
						return
					end

					return orig(self, ...)
				end
			end
		end

		local origPlaying = SC.isPlaying

		if type(origPlaying) == "function" then
			SC.isPlaying = function(self, ...)
				if released(self) then
					return (self.pendingPlays or 0) > 0
				end

				return origPlaying(self, ...)
			end
		end
	end
end

--@iv3 end
-- Player-facing text: the pixel font at a whole-number scale, on the layout's panels (coop/layout.lua).
function log.textScale()
	return COOP.layout.k()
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

gui.register("CoopHudLayer", {
	canHover = false,
	ignoreMouse = true,
	draw = function()
		local g = love.graphics

		g.push("all")
		g.origin()
		g.setShader()
		log.guard("pointer", function()
			COOP.pointer.draw()
			COOP.pointer.drawBar()
			--@iv3 start

			if COOP.debug and COOP.debug.drawTruth then
				COOP.debug.drawTruth()
			end
			--@iv3 end
		end)
		g.pop()
		log.guard("hud layout", COOP.layout.flush, { mates = true })
	end,
}, "Panel")

function render.onFrameFinished(self, ...)
	log.drawCalls = log.drawCalls + 1

	local dt = love.timer.getDelta()

	for _, fn in ipairs(COOP.frameFns) do
		log.guard("frame", fn, dt)
	end

	-- Teammate names, pointers and boxes draw on the game's HUD layer (CoopHudLayer, just above the health bar's
	-- gui depth), so fades, the loadout menu, darkeners and cutscene fades cover them like the game's own HUD
	-- (Tim 2026-11-22: they were drawn here, over everything). Re-added whenever a level rebuilt the gui.
	drawGuard("hud layer", function()
		local el = log.hudLayer

		if COOP.pointer and game.worldObject and game.hudController and not (el and el:isValid()) then
			el = gui.create("CoopHudLayer")
			el:setPos(0, 0)
			el:setSize(love.graphics.getWidth(), love.graphics.getHeight())
			el:addDepth(playerActor.HUD_DEPTH + 1)
			game.addHUDElement(el)
			log.hudLayer = el
		elseif el and el:isValid() and (el.w ~= love.graphics.getWidth() or el.h ~= love.graphics.getHeight()) then
			el:setSize(love.graphics.getWidth(), love.graphics.getHeight())
		end
	end)

	-- Pings under the HUD (layout.flush below draws the HUD zones).
	drawGuard("ping", function()
		if COOP.ping then
			local g = love.graphics

			g.push("all")
			g.origin()
			g.setCanvas()
			g.setShader()
			COOP.ping.draw()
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

	-- Short player-facing notices (COOP.notify): connection events etc. Top right, under the PVP kill feed.
	local layout = COOP.layout
	local now = love.timer.getTime()
	local k, small = layout.k(), layout.small()

	for i = #COOP.toasts, 1, -1 do
		if now >= COOP.toasts[i].untilTime then
			table.remove(COOP.toasts, i)
		end
	end

	for _, o in ipairs(COOP.toasts) do
		local a = math.min(1, (o.untilTime - now) * 2) -- fades out over its last half second

		layout.add("topright", layout.labelHeight(o.text, small), 20, function(x, y, w)
			layout.label(o.text, x, y, w, small, o.color or "white", "right", a, "stripe")
		end)
	end

	if COOP.chat then
		drawGuard("chat", COOP.chat.draw)
	end

	-- With the Multiplayer panel open the panel shows it instead (the banner covered the panel).
	if COOP.banner and not (COOP.menu and COOP.menu.isOpen()) then
		local text = COOP.T(COOP.banner)

		layout.add("centre", layout.labelHeight(text, k), 10, function(x, y, w)
			layout.label(text, x, y, w, k, "white", "centre", 1, "ticks")
		end)

		-- One line per player under it (COOP.bannerLines = { { text, r, g, b }, ... }): who is doing what.
		for _, l in ipairs(COOP.bannerLines or {}) do
			layout.add("centre", layout.labelHeight(l[1], small), 11, function(x, y, w)
				layout.label(l[1], x, y, w, small, { l[2], l[3], l[4] }, "centre")
			end)
		end
	end

	-- Everything queued in the zones this frame (both mods'), in one go.
	drawGuard("layout", layout.flush)

	return origFrameFinished(self, ...)
end
