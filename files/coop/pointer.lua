-- Player HUD in each player's roster colour (multiplayer only):
--   outline: a thin line around every living or downed player's sprite, yours included (not once bled out).
--   pointer: a short line around your own player pointing at a teammate that is off screen; longer and
--            more solid the closer they are.
--   bar:     the teammate's name and health, stacked above your own HUD panel (bottom left), in the game's
--            health bar colours. Names and colours come from the session roster.

local pointer = {
	-- Sizes in world units (a player is 38 wide), scaled by the camera: the same size at any resolution and
	-- zoom setting (4K zoomed out, 720p zoomed in alike).
	LENGTH = 15,
	WIDTH = 2,
	DISTANCE = 70, -- from your player's centre to the start of the line
	NEAR = 500, -- world units to the teammate where the line is at its biggest, FAR at its smallest
	FAR = 2500,
	MARKER_SIZE = 7, -- bleed-out drop / bled-out skull, world units
	MARKER_ABOVE = 34, -- how far above a body's centre its marker sits
	VENT_ALPHA = 0.5, -- outline strength for a player in a vent
	MARGIN = 12, -- screen pixels: teammate this close to the screen edge counts as off screen
	COLOR = { 0.25, 0.9, 1, 0.95 }, -- offline (local co-op): no roster colour
	BAR_W = 78, -- the game's own health bar size (hud_frame.lua), in HUD scale units
	BAR_H = 6,
	BAR_GAP = 4, -- above the HUD panel
	FONT = "pixellari_world_13",
}
COOP.pointer = pointer

local function toScreen(x, y)
	return (x - camera.x) * camera.scaleX, (y - camera.y) * camera.scaleY
end

-- minPlayers: 2 for teammate HUD (default), 1 for the outline (yours shows alone too).
local function shouldDraw(minPlayers)
	local G = COOP.native and COOP.native.G

	if not game.worldObject or not COOP.players[1] or #COOP.players.api.all() < (minPlayers or 2) then
		return false
	end

	if G and (G.cutscene.state:getCutscene() or G.loadingScreen:isActive() or G.mainMenu:getIngameMenuCreated() or G.mainMenu.active) then
		return false
	end

	return true
end

-- Everyone but "me": whoever the camera follows (after your death, the teammate you spectate).
local function mates()
	local list = {}

	for _, p in ipairs(COOP.players.api.all()) do
		if p ~= game.playerActor then
			list[#list + 1] = p
		end
	end

	return list
end

-- The teammate's roster colour ("#rrggbb"), 0-1 floats.
local function colorOf(p, a)
	local n = COOP.players.api.netId(p)
	local hex = n and COOP.net.session.role and COOP.net.session.playerColor(n)
	local r, g, b = tostring(hex):match("^#(%x%x)(%x%x)(%x%x)$")

	if not r then
		return pointer.COLOR[1], pointer.COLOR[2], pointer.COLOR[3], a or pointer.COLOR[4]
	end

	return tonumber(r, 16) / 255, tonumber(g, 16) / 255, tonumber(b, 16) / 255, a or pointer.COLOR[4]
end

local function drawPointer(me, mate)
	local g = love.graphics
	local w, h = g.getDimensions()
	local mx, my = toScreen(mate.x, mate.y)

	local k = camera.scaleX or 1

	if mx > pointer.MARGIN and mx < w - pointer.MARGIN and my > pointer.MARGIN and my < h - pointer.MARGIN then
		-- on screen: the outline shows them; downed or bled out, a marker above the body too
		pointer.drawMarker(mate, mx, my - pointer.MARKER_ABOVE * k, k)

		return
	end

	-- Range: 0 for a teammate just off screen, 1 at FAR and beyond. Close: long, thick and solid; far: short,
	-- thin and faint.
	local t = math.max(0, math.min(1, (math.sqrt((mate.x - me.x) ^ 2 + (mate.y - me.y) ^ 2) - pointer.NEAR) / (pointer.FAR - pointer.NEAR)))
	local r, gr, b = colorOf(mate)

	g.setColorRaw(r, gr, b, 1 - 0.5 * t)

	local px, py = toScreen(me.x, me.y)
	local a = math.atan2(my - py, mx - px)
	local c, s = math.cos(a), math.sin(a)
	local x1, y1 = px + c * pointer.DISTANCE * k, py + s * pointer.DISTANCE * k
	local len = pointer.LENGTH * (1.6 - t) * k

	g.setLineWidth(pointer.WIDTH * (1.5 - 0.75 * t) * k)
	g.line(x1, y1, x1 + c * len, y1 + s * len)

	-- just past the arrow's tip
	local gap = len + pointer.MARKER_SIZE * 1.2 * k

	pointer.drawMarker(mate, x1 + c * gap, y1 + s * gap, k * 0.8)
end

function pointer.draw()
	local me = game.playerActor

	if not shouldDraw() or not me then
		return
	end

	for _, mate in ipairs(mates()) do
		drawPointer(me, mate)
	end

	pointer.drawOwnStatus()
end

-- Outline ------------------------------------------------------------------------------------------------------

-- Every living player (you too) gets a 1-sprite-pixel outline in their roster colour, nothing on the sprite
-- itself. Only in a multiplayer session (hosting alone counts). The game's own highlight (outlineShader) can't
-- do this: one final shader draws all its objects and always fills their inside with a pulse. So this is its
-- own renderer, drawn right after the game's highlights: per player, its sprite goes into a buffer and EDGE
-- paints the empty pixels that touch it.
local EDGE = [[
extern vec2 px;
extern vec4 lineColor;

vec4 effect(vec4 color, Image tex, vec2 uv, vec2 screen)
{
	if (Texel(tex, uv).a > 0.0) {
		return vec4(0.0);
	}

	float n = max(max(Texel(tex, uv + vec2(px.x, 0.0)).a, Texel(tex, uv - vec2(px.x, 0.0)).a),
		max(Texel(tex, uv + vec2(0.0, px.y)).a, Texel(tex, uv - vec2(0.0, px.y)).a));

	return n > 0.0 ? lineColor : vec4(0.0);
}
]]

local outline = { list = {} } -- the render object; list: players to outline this frame
pointer.outline = outline
local edgeShader, buffer

local function inSession()
	local s = COOP.net.session

	return s.role ~= nil and s.ready()
end

function outline:draw()
	if #self.list == 0 then
		return
	end

	local g = love.graphics
	local target = g.getCanvas()
	local w, h = g.getDimensions()

	if target then
		w, h = target:getDimensions()
	end

	-- A driver that rejects the shader (or the canvas) costs the outlines, never the game: the renderer calls this
	-- outside any of the mod's guards.
	if self.broken then
		return
	end

	local ok, err = pcall(function()
		if not buffer or buffer:getWidth() ~= w or buffer:getHeight() ~= h then
			buffer = g.newCanvas(w, h)
		end

		edgeShader = edgeShader or g.newShader(EDGE)
	end)

	if not ok then
		self.broken = true
		COOP.log.error("player outlines off, graphics driver refused them: " .. tostring(err))

		return
	end

	local step = math.max(1, math.floor((camera.scaleX or 1) + 0.5)) -- one sprite pixel on screen

	edgeShader:send("px", { step / w, step / h })

	-- Called with the world camera applied (the game's own outline pass unsets it too): screen space here,
	-- camera back on at the end. camera:set/unset push and pop the transform, so they stay outside our push.
	camera:unset()
	g.push("all")
	-- The world pass can leave a vision stencil or a multiply blend. Either one hides the line on a
	-- black screen (a joiner spectating through an empty cone).
	g.setStencilTest()
	g.setBlendMode("alpha")

	for _, p in ipairs(self.list) do
		g.setCanvas(buffer)
		g.clear(0, 0, 0, 0)
		g.setShader()
		g.setColorRaw(1, 1, 1, 1)
		camera:set()

		-- The list is from this frame's tick: a player despawned since (session ended, slot freed) has no
		-- avatar any more (crash, 2026-10-07). Anything else going wrong costs the outline, never the game.
		local ok, err = p.avatar ~= nil and COOP.players.api.isCoopPlayer(p), nil

		if ok then
			ok, err = pcall(p.drawOutline, p)
		end

		camera:unset()
		g.setCanvas(target)

		if ok then
			g.setShader(edgeShader)
			-- In a vent (crawling, entering, leaving, down inside): half strength, they're out of sight.
			local inVent = p.state and tostring(p.state.id):find("vent") ~= nil

			edgeShader:send("lineColor", { colorOf(p, inVent and pointer.VENT_ALPHA or 1) })
			g.setColorRaw(1, 1, 1, 1)
			g.draw(buffer, 0, 0)
		elseif err then
			COOP.log.error("outline sprite: " .. tostring(err))
		end
	end

	g.pop()
	camera:set()
end

-- Frames in a row the scene has been calm enough to draw outlines (see pointer.tick).
local calmFrames = 0

pointer.CALM_FRAMES = 60

function pointer.tick()
	local list = {}
	local G = COOP.native.G
	local ls = G.loadingScreen

	-- Drawing a player's sprite again is only safe while nothing rebuilds it. A loading screen closing straight
	-- into a cutscene (new campaign: the host continues, the joiner's hold ends, the intro sets up its actors)
	-- frees and rebuilds sprites, and drawing one in between killed the joiner's game without a crash log
	-- (2026-10-07, 2/2 with outlines on, 0/1 off). So: no load, reset, loading screen (even "Press any key"),
	-- pending cutscene or held join, and then only after CALM_FRAMES such frames in a row.
	-- Dialogue counts too: between an intro's lines no cutscene object runs, yet its actors are still posed (a
	-- second joiner death, 2026-10-07, clicking through the prologue intro). So does anyone else's cutscene or load.
	local dh = G.dialogueHandler
	local talking = dh and dh.currentDialogue ~= nil and not dh.currentDialogue.finished
	local safe = inSession() and shouldDraw(1) and not COOP.net.snapshot.loading and not game.worldObject.isResetting
		and ls and ls.REMOVED and not COOP.net.snapshot.hostWaiting and not COOP.net.world.pendingCs
	-- Not someone else's cutscene: that rebuilds nothing here, and the joiner (told by the host) hid its outlines while
	-- the host kept them (playtest 2026-10-14). This screen's own cutscene still counts (shouldDraw, pendingCs).
	local calm = safe and not talking

	calmFrames = calm and calmFrames + 1 or 0

	-- Downed: keep the lines. anyCutscene() is true on a joiner whenever the host says someone is in a
	-- scene, and false on the host for that same report, so only the joiner's outlines vanished.
	-- A cutscene that is actually playing here still waits (shouldDraw); so does a sprite rebuild.
	local me = COOP.players[1]
	local down = me and me.dead and me == game.playerActor
	local show = (down and safe) or calmFrames > pointer.CALM_FRAMES

	-- Living and downed players (still revivable) get one; a bled-out body doesn't, nor anyone a cutscene drives.
	-- The host can turn them off for everyone (COOP.rules.outlines).
	if show and COOP.rules.outlines then
		for _, p in ipairs(COOP.players.api.all()) do
			local scripted = p.state and p.state.id == "player_dummy"

			if p.avatar and not scripted and not (p.dead and select(3, COOP.revive.stateOf(p))) then
				list[#list + 1] = p
			end
		end
	end

	outline.list = list

	-- Playtest 2026-10-20: a joiner had no outlines all session while the host's rule was on and the host saw them.
	-- Whatever hides them for 5 s goes into the log (once per new reason), so the next log says which.
	local why

	if COOP.rules.outlines and inSession() and #list == 0 and game.worldObject then
		why = not shouldDraw(1) and "cutscene, menu or loading screen up"
			or COOP.net.snapshot.loading and "a world load still marked as running"
			or game.worldObject.isResetting and "level resetting"
			or not (ls and ls.REMOVED) and "loading screen not removed"
			or COOP.net.snapshot.hostWaiting and "held for the host"
			or COOP.net.world.pendingCs and "cutscene pending"
			or talking and "dialogue open"
			or not show and "settling"
			or string.format("no player qualifies (%d players: %s)", #COOP.players.api.all(), (function()
				local t = {}

				for _, p in ipairs(COOP.players.api.all()) do
					t[#t + 1] = string.format("avatar=%s state=%s dead=%s", tostring(p.avatar ~= nil),
						tostring(p.state and p.state.id), tostring(p.dead))
				end

				return table.concat(t, "; ")
			end)())
	end

	local now = G.love.timer.getTime()

	if why ~= pointer.hiddenWhy then
		pointer.hiddenWhy, pointer.hiddenSince = why, now
	elseif why and why ~= pointer.hiddenLogged and now - pointer.hiddenSince > 5 then
		pointer.hiddenLogged = why
		COOP.log.info("outlines hidden for 5 s: " .. why)
	end

	local renderer = COOP.native.G.priorityRenderer

	-- The renderer list is rebuilt with each level: join it again whenever it isn't there.
	if #list > 0 and not renderer.activeRenderMap[outline] then
		renderer:add(outline, COOP.native.G.outlineShader.RENDER_PRIORITY + 0.1)
	end
end

-- Names come from the session roster (each player's display name, Steam name as fallback).
local function nameOf(p)
	local n = COOP.players.api.netId(p)

	return n and COOP.net.session.playerName(n) or COOP.T("Friend")
end

-- Health bar ---------------------------------------------------------------------------------------------------

-- Cut to fit `w` pixels, ending in "..." when cut.
local function fit(font, text, w)
	if font:getWidth(text) <= w then
		return text
	end

	-- Whole characters: cutting a byte off a Cyrillic (any multi-byte) name left broken UTF-8, which LÖVE refuses.
	while #text > 0 and font:getWidth(text .. "...") > w do
		local cut = #text

		while cut > 1 and text:byte(cut) >= 128 and text:byte(cut) < 192 do -- a UTF-8 continuation byte
			cut = cut - 1
		end

		text = text:sub(1, cut - 1)
	end

	return text .. "..."
end

local function rgb(r, g, b, a)
	return r / 255, g / 255, b / 255, (a or 255) / 255
end

-- The game's pixel font draws boxes for anything outside Latin (a Cyrillic Steam name showed as boxes), and
-- it has its own box glyphs, so a font fallback never kicks in. Names with non-ASCII characters use the
-- game's Roboto (Cyrillic and more) at the same height instead.
function pointer.barFont(text)
	return COOP.wideFont(COOP.native.G.fonts.get(pointer.FONT), text)
end

-- Text objects carry their own font: love.graphics.setFont is wrapped by the game with a "last font" cache
-- that a push/pop around our drawing leaves stale (our font was then never really set again, and the
-- game's next text could come out in the wrong font). Drawing a Text never touches that cache.
local textCache = {}

local function textObject(font, str)
	local key = tostring(font) .. "|" .. str
	local t = textCache[key]

	if not t then
		t = love.graphics.newText(font, str)
		textCache[key] = t -- a handful of names per session
	end

	return t
end

local function switcherOpen(me)
	local G = COOP.native.G

	for _, mod in ipairs({ "game/player/player_weapon_selection_fade_out_state", "game/player/player_ammo_selection_state" }) do
		local ok, st = pcall(G.require, mod)

		if ok and st and st.isActive and st:isActive() then
			return true
		end
	end

	return me.weaponSelection ~= nil
end

-- Bleed-out pulse: slow while there's time, faster the closer to 0 (once a second at full, ~3x a second at the
-- end). One phase per player, advanced by real frame time so a changing speed never jumps.
local pulsePhase, pulseAt = {}, {}

local function pulse(p, frac)
	local hz = 0.5 + 2.5 * (1 - frac) ^ 1.5
	local now = love.timer.getTime()

	-- once per frame: the box, the marker and the centred line share one player's pulse
	if pulseAt[p] ~= now then
		pulseAt[p] = now
		pulsePhase[p] = ((pulsePhase[p] or 0) + love.timer.getDelta() * hz * 2 * math.pi) % (2 * math.pi)
	end

	return 0.5 + 0.5 * math.sin(pulsePhase[p]) -- 0..1
end

-- Nobody standing: game over / waiting for the host's R. Bleed-out timers and markers mean nothing then.
local function teamDown()
	for _, p in ipairs(COOP.players.api.all()) do
		if not p.dead then
			return false
		end
	end

	return true
end

-- "BLEEDING OUT - 38%", "DEAD - back next level" or nil (alive, or the whole team down), plus the bleed fraction
-- left.
local function bleedStatus(p)
	if not COOP.revive or teamDown() then
		return nil
	end

	local down, frac, out = COOP.revive.stateOf(p) -- down as the host says

	if not down then
		return nil
	end

	if out then
		return COOP.T("DEAD - back next level"), 0, true
	end

	return COOP.T("BLEEDING OUT - %d%%", math.ceil(frac * 100)), frac, false
end

pointer.statusOf = bleedStatus -- tests: what this screen shows for a player (nil: nothing)

-- Marker for a downed teammate: a red blood drop pulsing like their bleed-out bar; bled out, a grey skull. Drawn
-- above the body (on screen) or past the tip of the arrow pointing at them (off screen). `k` is the screen scale.
function pointer.drawMarker(p, x, y, k)
	if p == COOP.players[1] then
		return -- your own body: the centred BLEEDING OUT line covers it
	end

	local status, frac, out = bleedStatus(p)

	if not status then
		return
	end

	local g = love.graphics
	local s = pointer.MARKER_SIZE * k

	if out then
		g.setColorRaw(0.75, 0.75, 0.72, 0.95)
		g.circle("fill", x, y, s * 0.6)
		g.rectangle("fill", x - s * 0.32, y + s * 0.3, s * 0.64, s * 0.42)
		g.setColorRaw(0.1, 0.1, 0.1, 1)
		g.circle("fill", x - s * 0.22, y - s * 0.05, s * 0.15)
		g.circle("fill", x + s * 0.22, y - s * 0.05, s * 0.15)
		g.rectangle("fill", x - s * 0.05, y + s * 0.15, s * 0.1, s * 0.12)

		return
	end

	local glow = pulse(p, frac)
	local v = 0.55 + 0.45 * glow

	-- drop: a round bottom with a point on top, a dark rim so it reads on light floors
	g.setColorRaw(0, 0, 0, 0.6)
	g.circle("fill", x, y + s * 0.3, s * 0.62)
	g.polygon("fill", x, y - s * 0.95, x - s * 0.58, y + s * 0.1, x + s * 0.58, y + s * 0.1)
	g.setColorRaw(0.9 * v, 0.08 * v, 0.08 * v, 1)
	g.circle("fill", x, y + s * 0.3, s * 0.5)
	g.polygon("fill", x, y - s * 0.75, x - s * 0.47, y + s * 0.12, x + s * 0.47, y + s * 0.12)
	g.setColorRaw(1, 0.6, 0.6, 0.6 * v)
	g.circle("fill", x - s * 0.17, y + s * 0.2, s * 0.12)
end

-- One teammate's box; `below` is the y its bottom edge sits at. Returns the box's top. Down: a status line
-- under the name, and the health bar becomes the bleed-out bar (draining, pulsing).
local function drawOneBar(mate, frame, below)
	local G = COOP.native.G
	local g = love.graphics
	local sh = G._SH or function(v) return v end
	local font = pointer.barFont(nameOf(mate))
	local pad, edge = sh(4), math.max(2, math.floor(sh(2)))
	local barW, barH = sh(pointer.BAR_W), sh(pointer.BAR_H)
	local name = fit(font, nameOf(mate), barW)
	local text = textObject(font, name)
	local textH = font:getHeight()
	local status, bleedFrac, out = bleedStatus(mate)
	local statusFont = status and pointer.barFont(status)
	local statusText = status and textObject(statusFont, status)
	local statusH = status and statusFont:getHeight() + sh(2) or 0
	-- Zombie maps: the score sits between the name and the HP bar, so the box grows by one line.
	local zmod = G.ZOMBIES
	local score = zmod and zmod.isMap and zmod.isMap() and zmod.scoreOf and tostring(zmod.scoreOf(mate))
	local scoreFont = score and G.fonts.get(pointer.FONT)
	local scoreObj = score and textObject(scoreFont, score)
	local scoreH = score and scoreFont:getHeight() + sh(2) or 0
	local innerW = math.max(barW, status and statusFont:getWidth(status) or 0, score and scoreFont:getWidth(score) or 0)
	local boxW, boxH = innerW + pad * 2 + edge, pad + textH + sh(2) + scoreH + statusH + barH + pad
	local bx, by = frame.x, below - sh(pointer.BAR_GAP) - boxH
	local x, y = bx + edge + pad, by + pad
	local frac = status and bleedFrac or math.max(0, math.min(1, (mate.health or 0) / math.max(1, mate.maxHealth or 1)))
	local glow = status and not out and pulse(mate, bleedFrac) or 1

	-- box like the HUD panel, left edge in the teammate's pointer colour
	g.setColorRaw(rgb(22, 22, 30, 235))
	g.rectangle("fill", bx, by, boxW, boxH)
	g.setColorRaw(rgb(52, 52, 64))
	g.setLineWidth(1)
	g.rectangle("line", bx + 0.5, by + 0.5, boxW - 1, boxH - 1)
	g.setColorRaw(colorOf(mate, 1))
	g.rectangle("fill", bx, by, edge, boxH)

	-- name (shadow + text)
	g.setColorRaw(0, 0, 0, 0.8)
	g.draw(text, math.floor(x + 1), math.floor(y + 1))

	if mate.dead then
		g.setColorRaw(0.6, 0.6, 0.6, 1)
	else
		g.setColorRaw(rgb(209, 198, 173))
	end

	g.draw(text, math.floor(x), math.floor(y))

	local barY = y + textH + sh(2)

	if score then
		g.setColorRaw(0, 0, 0, 0.8)
		g.draw(scoreObj, math.floor(x + 1), math.floor(barY + 1))
		g.setColorRaw(0.9, 0.15, 0.12, 1)
		g.draw(scoreObj, math.floor(x), math.floor(barY))
		barY = barY + scoreH
	end

	if status then
		g.setColorRaw(0, 0, 0, 0.8)
		g.draw(statusText, math.floor(x + 1), math.floor(barY + 1))

		if out then
			g.setColorRaw(0.6, 0.6, 0.6, 1)
		else
			g.setColorRaw(0.8 + 0.2 * glow, 0.13 + 0.25 * glow, 0.13 + 0.25 * glow, 1)
		end

		g.draw(statusText, math.floor(x), math.floor(barY))
		barY = barY + statusH
	end

	-- health bar (hud_health.lua colours); bleeding out: the same bar drains with the budget and pulses
	g.setColorRaw(rgb(0, 0, 0, 150))
	g.rectangle("fill", x, barY, barW, barH)
	g.setColorRaw((0.45 + 0.55 * glow) * 0.8, (0.45 + 0.55 * glow) * 0.125, (0.45 + 0.55 * glow) * 0.125, 1)
	g.rectangle("fill", x, barY, barW * frac, barH)

	if out then
		g.setColorRaw(0.5, 0.5, 0.5, 1)
	else
		g.setColorRaw(rgb(209, 198, 173))
	end

	g.rectangle("line", x - 0.5, barY - 0.5, barW + 1, barH + 1)

	return by
end

-- This screen's own player is down: the camera follows a teammate, so the own bleed-out shows as one line at
-- the top centre, pulsing like the boxes.
function pointer.drawOwnStatus()
	local me = COOP.players[1]

	if not me or not COOP.net.session.role or not shouldDraw() then
		return
	end

	local status, frac, out = bleedStatus(me)
	local spec = COOP.spectate
	local watching = spec and spec.label()
	local tip = spec and spec.canSwitch()

	if not status and not watching and not tip then
		return
	end

	local G = COOP.native.G
	local g = love.graphics
	local ok, font = pcall(G.fonts.get, "pixellari24")

	font = ok and font or G.fonts.get(pointer.FONT)

	local small = G.fonts.get(pointer.FONT)
	local w = g.getDimensions()
	local y = math.floor(g.getHeight() * 0.18)

	-- one centred line with a drop shadow
	local function line(f, text, r, gr, b)
		f = COOP.wideFont(f, text)

		local t = textObject(f, text)
		local x = math.floor((w - f:getWidth(text)) / 2)

		g.setColorRaw(0, 0, 0, 0.8)
		g.draw(t, x + 2, y + 2)
		g.setColorRaw(r, gr, b, 1)
		g.draw(t, x, y)
		y = y + f:getHeight() + 4
	end

	if status then
		local glow = out and 1 or pulse(me, frac)

		if out then
			line(font, status, 0.7, 0.7, 0.7)
		else
			line(font, status, 0.8 + 0.2 * glow, 0.13 + 0.3 * glow, 0.13 + 0.3 * glow)
		end
	end

	-- Spectating (coop/spectate.lua): whom, and how to switch - only when there is someone to switch to.
	if watching then
		line(font, COOP.T("Spectating %s", watching), 0.82, 0.78, 0.68)
	end

	if tip then
		line(small, COOP.T("[Left click] next player"), 0.6, 0.6, 0.6)
	end
end

-- Lives left (host rule, not infinite): one line at the bottom right, "3 lives remaining".
function pointer.livesText(left)
	if not left then
		return nil
	end

	return left == 0 and COOP.T("No lives left") or left == 1 and COOP.T("1 life remaining") or COOP.T("%d lives remaining", left)
end

assert(pointer.livesText(3) == COOP.T("%d lives remaining", 3) and pointer.livesText(1) == COOP.T("1 life remaining") and not pointer.livesText(nil))

function pointer.drawLives()
	local me = COOP.players[1]
	local text = me and pointer.livesText(select(4, COOP.revive.stateOf(me)))

	if not text then
		return
	end

	local g = love.graphics
	local G = COOP.native.G
	local ok, font = pcall(G.fonts.get, "pixellari24")

	font = ok and font or G.fonts.get(pointer.FONT)

	font = COOP.wideFont(font, text)

	local t = textObject(font, text)
	local w, h = g.getDimensions()
	local m = math.floor(16 * h / 1080)
	local x, y = w - font:getWidth(text) - m, h - font:getHeight() - m

	g.setColorRaw(0, 0, 0, 0.8)
	g.draw(t, x + 2, y + 2)
	g.setColorRaw(0.85, 0.2, 0.2, 1)
	g.draw(t, x, y)
end

function pointer.drawBar()
	if not shouldDraw() or not COOP.net.session.role then
		return
	end

	pointer.drawLives()

	local me = game.playerActor
	local frame = me and me.hudFrame

	-- Only with this screen's own HUD up, and out of the way of the weapon/ammo switcher.
	if not me or not frame or not frame:isValid() or not frame.isVisible or switcherOpen(me) then
		return
	end

	local below = frame.y

	for _, mate in ipairs(mates()) do
		-- while you're down the camera follows a teammate; your own bleed-out is the centred line instead
		if mate ~= COOP.players[1] then
			below = drawOneBar(mate, frame, below)
		end
	end
end
