-- print() is a no-op outside DEBUG_MODE and mods get no filesystem, so the overlay is the only log.

local log = {
	lines = {},
	max = 14,
	visible = COOP.DEBUG, -- F8 toggles; release builds start without the debug overlay
	errors = 0,
}
COOP.log = log

-- Mirror the latest line into the window title: readable from outside the game (automation, crashes
-- in the overlay itself).
local function title(line)
	pcall(love.window.setTitle, "Intravenous 2 [coop] " .. line)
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
		pcall(G.love.filesystem.append, "coop_log.txt", line)
	end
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

	while #log.lines > log.max do
		table.remove(log.lines, 1)
	end
end

function COOP.notify(text, seconds)
	COOP.toast = { text = COOP.T(text), untilTime = love.timer.getTime() + (seconds or 4) }
	log.info(text)
end

function log.info(msg)
	push("", msg)
end

function log.error(msg)
	log.errors = log.errors + 1
	log.lastError = tostring(msg)
	log.visible = true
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
	if G.love.quit == nil then
		G.love.quit = function()
			COOP.boot("QUIT: game shutting down normally (window closed or quit)")
			pcall(G.love.filesystem.append, "coop_log.txt", G.os.date("%H:%M:%S ") .. "QUIT: game shutting down normally\n")
		end
	else
		traced(G.love, "quit", "love.quit")
	end
end

local titleTimer = 0

-- Called from the per-frame tick: keeps the window title on the live status line.
function log.tick(dt)
	rotateOnce()
	titleTimer = titleTimer - dt

	if titleTimer <= 0 then
		titleTimer = 0.5
		title(log.status() .. " | " .. tostring(log.lines[#log.lines]) .. " | draws=" .. log.drawCalls .. " errs=" .. log.errors .. " " .. tostring(log.lastError or ""))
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
			g.rectangle("fill", 4, 4, 620, 18 * (#log.lines + 1) + 8)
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
	if COOP.toast and love.timer.getTime() < COOP.toast.untilTime then
		drawGuard("toast", function()
			local g = love.graphics

			g.push("all")
			g.origin()
			g.setCanvas()
			g.setShader()
			log.toastFont = log.toastFont or g.newFont(20)
			g.setFont(COOP.wideFont(log.toastFont, COOP.toast.text))

			local w = love.graphics.getDimensions()

			g.setColorRaw(0, 0, 0, 0.65)
			g.rectangle("fill", 0, 60, w, 36)
			g.setColorRaw(1, 1, 1, 1)
			g.printf(COOP.toast.text, 10, 66, w - 20, "center")
			g.pop()
		end)
	end

	-- With the Multiplayer panel open the panel shows it instead (the banner covered the panel).
	if COOP.banner and not (COOP.menu and COOP.menu.isOpen()) then
		drawGuard("banner", function()
			local g = love.graphics

			g.push("all")
			g.origin()
			g.setCanvas()
			g.setShader()
			log.bannerFont = log.bannerFont or g.newFont(28)

			local text = COOP.T(COOP.banner)

			g.setFont(COOP.wideFont(log.bannerFont, text))

			local w, h = love.graphics.getDimensions()

			g.setColorRaw(0, 0, 0, 0.6)
			g.rectangle("fill", 0, h * 0.4 - 10, w, 54)
			g.setColorRaw(1, 1, 1, 1)
			g.printf(text, 0, h * 0.4, w, "center")
			g.pop()
		end)
	end

	return origFrameFinished(self, ...)
end
