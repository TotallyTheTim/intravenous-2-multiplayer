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
if G and G.love and G.love.filesystem then
	pcall(function()
		local fs = G.love.filesystem
		local old = fs.read("coop_log.txt")

		if old then
			fs.write("coop_log_prev.txt", old)
			fs.remove("coop_log.txt")
		end
	end)
end

local function toFile(line)
	if G and G.love and G.love.filesystem then
		pcall(G.love.filesystem.append, "coop_log.txt", G.os.date("%H:%M:%S ") .. line .. "\n")
	end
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
	COOP.toast = { text = tostring(text), untilTime = love.timer.getTime() + (seconds or 4) }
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

local titleTimer = 0

-- Called from the per-frame tick: keeps the window title on the live status line.
function log.tick(dt)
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

local origFrameFinished = render.onFrameFinished

log.drawCalls = 0

-- love.draw runs every frame in menus and levels alike, so the mod's per-frame work (network, agent,
-- title) hangs off it rather than off the player update.
function render.onFrameFinished(self, ...)
	log.drawCalls = log.drawCalls + 1

	local dt = love.timer.getDelta()

	for _, fn in ipairs(COOP.frameFns) do
		log.guard("frame", fn, dt)
	end

	-- Player-facing screen-space drawing (teammate pointer), before the debug overlay.
	log.guard("pointer", function()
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
		log.guard("overlay", function()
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

			g.pop()
		end)
	end

	-- Short player-facing notices (COOP.notify): connection events etc., top of the screen.
	if COOP.toast and love.timer.getTime() < COOP.toast.untilTime then
		log.guard("toast", function()
			local g = love.graphics

			g.push("all")
			g.origin()
			g.setCanvas()
			g.setShader()
			log.toastFont = log.toastFont or g.newFont(20)
			g.setFont(log.toastFont)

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
		log.guard("banner", function()
			local g = love.graphics

			g.push("all")
			g.origin()
			g.setCanvas()
			g.setShader()
			log.bannerFont = log.bannerFont or g.newFont(28)
			g.setFont(log.bannerFont)

			local w, h = love.graphics.getDimensions()

			g.setColorRaw(0, 0, 0, 0.6)
			g.rectangle("fill", 0, h * 0.4 - 10, w, 54)
			g.setColorRaw(1, 1, 1, 1)
			g.printf(COOP.banner, 0, h * 0.4, w, "center")
			g.pop()
		end)
	end

	return origFrameFinished(self, ...)
end
