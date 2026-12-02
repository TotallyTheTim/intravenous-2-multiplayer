-- Player HUD in each player's roster colour (multiplayer only):
--   outline: a thin line around every living or downed player's sprite, yours included (not once bled out).
--   pointer: a short line around your own player pointing at a teammate that is off screen; longer and
--            more solid the closer they are.
--   bar:     the teammate's name, health and gun, stacked above your own HUD panel (bottom left): as wide as
--            that panel, with its health bar sprite at its size, the gun's HUD icon next to it and the HUD's
--            text shadow (the HUD's own font read worse there: pixellari stays). Names and colours come from
--            the session roster.

local pointer = {
	-- Sizes in world units (a player is 38 wide), scaled by the camera: the same size at any resolution and
	-- zoom setting (4K zoomed out, 720p zoomed in alike).
	LENGTH = 15,
	WIDTH = 2,
	DISTANCE = 70, -- from your player's centre to the start of the line
	NEAR = 500, -- world units to the teammate where the line is at its biggest, FAR at its smallest
	FAR = 2500,
	MARKER_SIZE = 7, -- bleed-out drop, world units
	MARKER_ABOVE = 34, -- how far above a body's centre its marker sits
	VENT_ALPHA = 0.5, -- outline strength for a player in a vent
	MARGIN = 12, -- screen pixels: teammate this close to the screen edge counts as off screen
	COLOR = { 0.25, 0.9, 1, 0.95 }, -- offline (local co-op): no roster colour
	-- Team box, in HUD scale units (_SH): the game's HUD panel puts its health bar at 6,3 and 78x8
	-- (hud_frame.lua setup). The gun sits right of the bar, always on the bar's row (Tim): it gets everything up to
	-- ICON_EDGE from the box's right edge, standing upright (rotated) over the name and bar rows so it comes out bigger.
	BAR_X = 6,
	BAR_Y = 3,
	BAR_W = 78,
	BAR_H = 8,
	BODY_W = 106, -- the frame sprite (hud_full, 112 wide) is transparent right of this: the panel's visible width
	WELL_W = 89, -- hud_full's top left corner: the bracket well around the health and armor bars, drawn behind ours
	WELL_H = 20,
	ROW_H = 14, -- the well's inside: health bar, gap, armor bar
	ICON_EDGE = 2,
	BAR_GAP = 4, -- above the HUD panel
	NAME_LINES = 2, -- a longer name wraps onto this many lines, the last one cut with "..."
	FONT = "pixellari_world_13",
	-- More than MINI_OVER players: each teammate is one bar MINI_H HUD units tall (10 px at 1080p), 1 px border in
	-- their colour, name over it; the bars shrink to the zone (never below MINI_MIN px), the rest is cut off.
	--@iv2 start
	MINI_OVER = 4,
	MINI_H = 5.6,
	MINI_MIN = 4,
	--@iv2 end
	--@iv3 start
	MINI_OVER = 8, -- the player cap: up to here the boxes scale (drawBar), never the one-line bars
	MINI_H = 5.6,
	MINI_MIN = 4,
	-- Teammate box scale by teammate count (index 1 = 2 players): roomier with few, the rest shrink to fit (drawBar).
	SCALE_MAX = { 1.25, 1.12, 1 },
	SCALE_MIN = 0.5,
	--@iv3 end
}
COOP.pointer = pointer

-- IV3's HUD panel (hud_frame.lua setup): health bar at 5,4 and 110x9; its hud_full sprite has no IV2 bracket well
-- at the top left, so the box draws its own inner panel (mateBox). The gun column starts right of the longer bar.
if COOP.layout and COOP.layout.THEME == "iv3" then
	pointer.BAR_X, pointer.BAR_Y, pointer.BAR_W, pointer.BAR_H = 5, 4, 110, 9
	pointer.WELL_W = 120
	pointer.ROW_H = 10 -- just the health bar: no IV2 well with an armor row under it
end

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
		-- on screen: the outline shows them; downed, a marker above the body too
		pointer.drawMarker(mate, mx, my - pointer.MARKER_ABOVE * k, k)

		return
	end

	-- Dead for good (bled out, killed in PVP): nobody to go to.
	if select(3, COOP.revive.stateOf(mate)) then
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

	-- The host can turn the line off for everyone (PVP balance). A downed teammate's marker below stays: it's how you
	-- find them.
	if COOP.rules.pointers ~= false then
		g.setLineWidth(pointer.WIDTH * (1.5 - 0.75 * t) * k)
		g.line(x1, y1, x1 + c * len, y1 + s * len)
	end

	-- just past the arrow's tip
	local gap = len + pointer.MARKER_SIZE * 1.2 * k

	pointer.drawMarker(mate, x1 + c * gap, y1 + s * gap, k * 0.8)
end

function pointer.draw()
	local me = game.playerActor

	if not shouldDraw() or not me then
		return
	end

	-- Spectating: the arrows start at the player the camera follows, not at this screen's own (off-screen) body.
	local from = COOP.spectate and COOP.spectate.target or me

	for _, mate in ipairs(mates()) do
		if mate ~= from then
			drawPointer(from, mate)
		end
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
			-- Another mod can recolour a line for a moment (PVP Roguelike hitlag: white): pointer.lineColor(p) ->
			-- { r, g, b, a } or nil for the roster colour.
			-- pointer.lineTint(p) -> { r, g, b } or nil: the line's colour instead of the roster's (PVP teams).
			local okC, col = pcall(pointer.lineColor or function() end, p)
			local okT, tint = pcall(pointer.lineTint or function() end, p)

			if not (okC and type(col) == "table") and okT and type(tint) == "table" then
				col = { tint[1], tint[2], tint[3], inVent and pointer.VENT_ALPHA or 1 }
				okC = true
			end

			edgeShader:send("lineColor", okC and type(col) == "table" and col or { colorOf(p, inVent and pointer.VENT_ALPHA or 1) })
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
local lsIdleSince = nil
-- Sticky: once this level's loading screen is cleared, brief isActive() blips must not hide outlines all session
-- (playtest 2026-10-20/23: joiner "loading screen not removed" forever while host rule was on).
local lsCleared = false

-- The loading screen is gone once hide() removes it, or once it has been idle long enough that we force-remove
-- the leftover "Press any key" layer (same crash risk as PVP if done from draw; pointer.tick is fine).
pointer.LS_GRACE = 2

local function loadingGone(ls)
	if lsCleared then
		return true
	end

	-- A joiner held for the host keeps its loading screen: removed, it showed a frozen world without a HUD.
	if ls and not ls.REMOVED and COOP.net.snapshot and COOP.net.snapshot.hostWaiting then
		return false
	end

	if not ls or ls.REMOVED then
		lsIdleSince = nil
		lsCleared = true

		return true
	end

	if ls:isActive() then
		lsIdleSince = nil

		return false
	end

	local now = COOP.native.G.love.timer.getTime()

	lsIdleSince = lsIdleSince or now

	if now - lsIdleSince < pointer.LS_GRACE and not ls.finished then
		return false
	end

	-- Idle (and finished, or grace elapsed): drop the layer so it can't block outlines for the rest of the level.
	local G = COOP.native.G
	local lr = G and G.layerRenderer

	if lr and lr.removeLayer then
		pcall(lr.removeLayer, lr, ls)
	end

	if not pointer.lsLogged then
		pointer.lsLogged = true
		COOP.log.info(string.format("loading screen cleared for outlines (REMOVED=%s finished=%s grace=%.1fs)",
			tostring(ls.REMOVED), tostring(ls.finished), pointer.LS_GRACE))
	end

	lsIdleSince = nil
	lsCleared = true

	return true
end

-- New load / level: allow the loading screen to block outlines again until it clears.
function pointer.resetLoadingGate()
	lsCleared, lsIdleSince, pointer.lsLogged = false, nil, nil
	calmFrames = 0
end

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
	-- hostWaiting: joiner may already be in the world with the loading layer cleared while still "waiting for the
	-- host to continue". That flag used to hide outlines all session (playtest 2026-10-20). Loading / cutscene
	-- gates below are enough; the hold banner is separate.
	local safe = inSession() and shouldDraw(1) and not COOP.net.snapshot.loading and not game.worldObject.isResetting
		and loadingGone(ls) and not COOP.net.world.pendingCs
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
	-- A line another mod forces on (pointer.lineColor: PVP's hitlag flash) shows even with the rule off (PVP turns
	-- outlines off so they don't give enemies away).
	-- pointer.lineShow(p) -> true: another mod shows this line whatever the rule (PVP teams: your teammates).
	local forced = pointer.lineColor
	local shown = pointer.lineShow

	if show then
		for _, p in ipairs(COOP.players.api.all()) do
			local scripted = p.state and p.state.id == "player_dummy"
			local want = COOP.rules.outlines

			if not want and shown then
				local okS, on = pcall(shown, p)

				want = okS and on == true
			end

			if not want and forced then
				local okF, col = pcall(forced, p)

				want = okF and type(col) == "table"
			end

			if want and p.avatar and not scripted and not (p.dead and select(3, COOP.revive.stateOf(p))) then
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
			or not loadingGone(ls) and "loading screen not removed"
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
	return COOP.wideFont(COOP.native.G.fonts.get(pointer.FONT), text) -- more readable than the HUD font (Tim)
end

-- Word wrap the way the game's labels do it (string.wrap in engine/extrastring.lua is font:getWrap), as a list of
-- lines; past maxLines the rest is folded into the last line and cut with "...".
local function wrapLines(font, text, w, maxLines)
	local _, lines = font:getWrap(text, w)

	lines[1] = lines[1] or "" -- an empty name: one empty line, so a status still has a line to join

	if #lines > maxLines then
		lines[maxLines] = fit(font, table.concat(lines, " ", maxLines), w)

		for i = #lines, maxLines + 1, -1 do
			lines[i] = nil
		end
	end

	return lines
end

-- Text objects carry their own font: love.graphics.setFont is wrapped by the game with a "last font" cache
-- that a push/pop around our drawing leaves stale (our font was then never really set again, and the
-- game's next text could come out in the wrong font). Drawing a Text never touches that cache.
-- Keyed font -> wrap width (0: none) -> string, so a lookup builds no key string each frame.
local textCache, textCount = {}, 0

local function textObject(font, str, wrapW, maxLines)
	local byW = textCache[font] and textCache[font][wrapW or 0]
	local t = byW and byW[str]

	if t then
		return t
	end

	-- A live ping or bleed-out countdown keeps changing: start over instead of keeping every version.
	textCount = textCount + 1

	if textCount > 200 then
		textCache, textCount, byW = {}, 1, nil
	end

	if not byW then
		textCache[font] = textCache[font] or {}
		byW = {}
		textCache[font][wrapW or 0] = byW
	end

	t = love.graphics.newText(font, wrapW and table.concat(wrapLines(font, str, wrapW, maxLines or 1), "\n") or str)
	byW[str] = t

	return t
end

-- The HUD's text style (hud_ammo_display.lua addMagShadow): a 1-unit outline in GENERIC_TEXT_SHADOW all round.
local function drawShadowed(t, x, y, o, r, g, b, a)
	local gfx = love.graphics

	x, y = math.floor(x), math.floor(y)
	gfx.setColorRaw(20 / 255, 21 / 255, 21 / 255, a)
	gfx.draw(t, x + o, y)
	gfx.draw(t, x - o, y)
	gfx.draw(t, x, y + o)
	gfx.draw(t, x, y - o)
	gfx.setColorRaw(r, g, b, a)
	gfx.draw(t, x, y)
end

-- Name line(s) plus "(paused)", lives and F8 ping, per teammate. Rebuilt only when one of those changes (the ping
-- about once a second), so a normal frame compares a few values and builds no strings.
local labels = setmetatable({}, { __mode = "k" })

--@iv2 start
local function nameLabel(mate, w)
--@iv2 end
--@iv3 start
local function nameLabel(mate, w, sc)
	sc = sc or 1
--@iv3 end
	local n = COOP.players.api.netId(mate)
	local name = nameOf(mate)
	local ms = n and COOP.net.players.states[n]
	local paused = (ms and ms.fz) and true or false
	local _, _, _, lives = COOP.revive.stateOf(mate)

	lives = (lives and COOP.rules and COOP.rules.lives and COOP.rules.lives > 0) and lives or false

	local ping = COOP.log.visible and COOP.net.session.pingTo(n)

	ping = ping and math.floor(ping + 0.5) or false

	local L = labels[mate]

	--@iv2 start
	if L and L.name == name and L.paused == paused and L.lives == lives and L.ping == ping and L.w == w then
	--@iv2 end
	--@iv3 start
	if L and L.name == name and L.paused == paused and L.lives == lives and L.ping == ping and L.w == w and L.sc == sc then
	--@iv3 end
		return L
	end

	local suffix = (paused and ("  " .. COOP.T("(paused)")) or "")
		.. (lives and ("  " .. COOP.T("%d lives", lives)) or "")
		.. (ping and ("  " .. ping .. "ms") or "")
	--@iv2 start
	local font = pointer.barFont(name .. suffix)
	local lines = wrapLines(font, name, w, pointer.NAME_LINES)
	--@iv2 end
	--@iv3 start
	-- More players: smaller boxes (pointer.drawBar), the name in Pixellari at the box's scale, one line when small.
	local font = sc == 1 and pointer.barFont(name .. suffix)
		or COOP.wideFont(pointer.miniFont(math.max(8, math.floor(COOP.native.G.fonts.get(pointer.FONT):getHeight() * sc * 0.85 + 0.5))), name .. suffix)
	local lines = wrapLines(font, name, w, sc >= 0.8 and pointer.NAME_LINES or 1)
	--@iv3 end
	local last = #lines

	-- The status goes after the name when it fits there, else on its own line: the name gives way, not the ping.
	if suffix ~= "" then
		if font:getWidth(lines[last] .. suffix) <= w then
			lines[last] = lines[last] .. suffix
		else
			lines[last + 1] = fit(font, (suffix:gsub("^%s+", "")), w)
		end
	end

	if L and L.text then
		L.text:release()
	end

	--@iv2 start
	L = { name = name, paused = paused, lives = lives, ping = ping, w = w, text = love.graphics.newText(font, table.concat(lines, "\n")) }
	--@iv2 end
	--@iv3 start
	L = { name = name, paused = paused, lives = lives, ping = ping, w = w, sc = sc, text = love.graphics.newText(font, table.concat(lines, "\n")) }
	--@iv3 end
	labels[mate] = L

	return L
end

-- The HUD frame's own sprites (hud_frame.lua, hud_health.lua): the bracket well cut from the top left of the frame
-- (hud_full), the health bar cut to the health fraction (hud_health_bar) and the light cap at its end
-- (hud_health_border). Our own quads on their texture: the HUD's copies (…_rt) belong to this screen's own bar.
local hud

local function hudSprites()
	if hud == nil then
		local ql = COOP.native.G.quadLoader
		local full = ql and ql:getQuadStructure("hud_full")

		hud = false

		if full then
			local function quad(name)
				local s = ql:getQuadStructure(name)

				return s and { s = s, q = love.graphics.newQuad(s.x, s.y, s.w, s.h, s.imgW, s.imgH) }
			end

			hud = {
				well = { s = full, q = love.graphics.newQuad(full.x, full.y, pointer.WELL_W, pointer.WELL_H, full.imgW, full.imgH) },
				bar = quad("hud_health_bar"),
				cap = quad("hud_health_border"),
			}
		end
	end

	return hud
end

-- The gun's HUD icon as the ammo panel draws it (hud_ammo_display.lua doUpdateIcon / draw): the icon with its
-- mods (weapon:getIconBuffer(), "hover" frame) when one is built, else the plain one (weapon:getHUDIcon()).
-- Returns texture, quad, width, height (icon pixels), or nil (no gun, no icon).
local function weaponIcon(w)
	if not w or not w.getHUDIcon then
		return nil
	end

	local buf = w.getIconBuffer and w:getIconBuffer()

	if buf and buf.buffer and buf.hover then
		return buf.buffer, buf.hover, buf.w, buf.h
	end

	local name = w:getHUDIcon()
	local s = name and COOP.native.G.quadLoader:getQuadStructure(name)

	if s then
		return s.texture, s.quad, s.w, s.h
	end
end

-- The game's own "exfiltrate with it to unlock" hint icon (tip_controller.lua "lockedwep": a gun and a padlock) while
-- p holds something extracting would unlock on this screen's campaign (coop/gear.lua wouldUnlock), `h` px tall.
-- Returns its width and draw(x, y) (top left of an `h` tall row), or 0 when there's nothing to show.
local function unlockIcon(p, h)
	-- Never in PVP: nothing is extracted, and its own guns (the Roguelike starting weapons) aren't campaign unlocks.
	local pv = COOP.native.G.PVP

	if pv and pv.match then
		return 0
	end

	local ok, would = pcall(COOP.gear.wouldUnlock, p)

	if not (ok and would) then
		return 0
	end

	-- A small padlock (6 x 8 pixels at u), drawn over the corner of the gun picture: it never takes layout room, so
	-- nothing shifts when it comes and goes (Tim 2026-12-01: the old gun+padlock hint moved the boxes around).
	local u = math.max(1, math.floor(h / 8))

	return 6 * u, function(x, y)
		local g = love.graphics
		local r, gg, b = COOP.layout.color("gold")

		x, y = math.floor(x), math.floor(y + (h - 8 * u) / 2)
		g.setColorRaw(0, 0, 0, 0.85) -- outline, readable on any gun colour
		g.rectangle("fill", x - u, y + 2 * u, 8 * u, 7 * u)
		g.rectangle("fill", x, y - u, 6 * u, 4 * u)
		g.setColorRaw(r, gg, b, 1)
		g.rectangle("fill", x + u, y, 4 * u, u) -- shackle
		g.rectangle("fill", x + u, y, u, 3 * u)
		g.rectangle("fill", x + 4 * u, y, u, 3 * u)
		g.rectangle("fill", x, y + 3 * u, 6 * u, 5 * u) -- body
		g.setColorRaw(0, 0, 0, 0.85)
		g.rectangle("fill", x + 2 * u + math.floor(u / 2), y + 5 * u, u, 2 * u) -- keyhole
	end
end

pointer.unlockIcon = unlockIcon -- tests: unlockIcon(p, 10) ~= 0 when this screen shows the icon for p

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
		local pvpG = COOP.native.G.PVP

		-- PVP: the next round brings everyone back by itself, nothing to tell
		return COOP.T(pvpG and pvpG.match and "OUT" or "OUT - back after a restart or the next level"), 0, true
	end

	-- Seconds, not a percentage of a budget nobody knows.
	return COOP.T("BLEEDING OUT - %d s", math.ceil(frac * COOP.revive.budget())), frac, false
end

pointer.statusOf = bleedStatus -- tests: what this screen shows for a player (nil: nothing)

-- Marker for a downed teammate: a red blood drop pulsing like their bleed-out bar; bled out, none. Drawn above the
-- body (on screen) or past the tip of the arrow pointing at them (off screen). `k` is the screen scale.
function pointer.drawMarker(p, x, y, k)
	if p == COOP.players[1] then
		return -- your own body: the centred BLEEDING OUT line covers it
	end

	local status, frac, out = bleedStatus(p)

	if not status or out then
		return
	end

	pointer.drawDrop(x, y, pointer.MARKER_SIZE * k, pulse(p, frac))
end

-- A grey skull `s` big centred on x, y: a bled-out teammate (HUD box, mini bar).
function pointer.drawSkull(x, y, s)
	local g = love.graphics

	g.setColorRaw(0.75, 0.75, 0.72, 0.95)
	g.circle("fill", x, y, s * 0.6)
	g.rectangle("fill", x - s * 0.32, y + s * 0.3, s * 0.64, s * 0.42)
	g.setColorRaw(0.1, 0.1, 0.1, 1)
	g.circle("fill", x - s * 0.22, y - s * 0.05, s * 0.15)
	g.circle("fill", x + s * 0.22, y - s * 0.05, s * 0.15)
	g.rectangle("fill", x - s * 0.05, y + s * 0.15, s * 0.1, s * 0.12)
end

-- A blood drop `s` big centred on x, y, brightness following `glow` (the bleed-out pulse).
function pointer.drawDrop(x, y, s, glow)
	local g = love.graphics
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

-- One teammate's box; `below` is the y its bottom edge sits at. Returns the box's top. As wide as the HUD panel,
-- its health bar where and as big as the panel's own, the gun icon right of it. Down: a status line under the
-- name, and the health bar becomes the bleed-out bar (draining, pulsing).
-- Host: someone asking to join (public game, Join Game without a code) gets a box where teammates' boxes go,
-- "Tim wants to join" and where to answer, in gold. Same size and style as a teammate's box.
-- Both boxes return their height and a draw(bx, by): the layout (coop/layout.lua, "mates" zone) stacks them.
local function joinRequestBox(entry, boxW)
	local G = COOP.native.G
	local g = love.graphics
	local sh = G._SH or function(v) return v end
	local u = math.max(1, math.floor(sh(1)))
	local edge = math.max(2, math.floor(sh(2)))
	local innerW = boxW - sh(pointer.BAR_X) * 2
	local name = COOP.T("%s wants to join", tostring(entry.name or "?"))
	local hint = COOP.T("Pause menu > Players")
	local nameText = textObject(pointer.barFont(name), name, innerW, pointer.NAME_LINES)
	local hintText = textObject(pointer.barFont(hint), hint, innerW, 1)
	local boxH = sh(pointer.BAR_Y) * 2 + nameText:getHeight() + sh(2) + hintText:getHeight()

	return boxH, function(bx, by)
		local x, y = bx + sh(pointer.BAR_X), by + sh(pointer.BAR_Y)
		local glow = 0.75 + 0.25 * math.sin(love.timer.getTime() * 4)

		g.setColorRaw(COOP.layout.color("hud"))
		g.rectangle("fill", bx, by, boxW, boxH)
		g.setColorRaw(1, 0.83 * glow, 0.3 * glow, 1)
		g.rectangle("fill", bx, by, edge, boxH)
		drawShadowed(nameText, x, y, u, 1, 0.83, 0.3, 1)
		drawShadowed(hintText, x, y + nameText:getHeight() + sh(2), u, 0.7, 0.7, 0.7, 1)
	end
end

--@iv2 start
local function mateBox(mate, boxW)
--@iv2 end
--@iv3 start
local function mateBox(mate, boxW, sc)
	sc = sc or 1
--@iv3 end
	local G = COOP.native.G
	local g = love.graphics
	local sh = G._SH or function(v) return v end
	local u = math.max(1, math.floor(sh(1)))
	local edge = math.max(2, math.floor(sh(2)))
	--@iv2 start
	local barW, barH = sh(pointer.BAR_W), sh(pointer.BAR_H)
	--@iv2 end
	--@iv3 start
	local function sv(v) -- vertical sizes: the box gets shorter with more players, never narrower
		return sh(v) * sc
	end
	local barW, barH = sh(pointer.BAR_W), sv(pointer.BAR_H)
	--@iv3 end
	local status, bleedFrac, out = bleedStatus(mate)
	local bleeding = status and not out
	-- No status text (it made the box huge): bleeding out, the bar drains and a drop pulses where the gun was; out,
	-- a skull stands there instead.
	local tex, iq, iw, ih = weaponIcon(mate.weapon)
	local slotX = sh(pointer.WELL_W) -- from the box's left edge: right of the bar well's bracket
	local slotW = boxW - slotX - sh(pointer.ICON_EDGE)
	local innerW = slotX - sh(pointer.BAR_X) - sh(2) -- text stops short of the gun column
	--@iv2 start
	local rowH = sh(pointer.ROW_H)
	local dropS = bleeding and math.min(slotW, rowH) * 0.4
	-- unlock padlock: over the gun's bottom-right corner (drawn last), so the name keeps its room
	local unlockW, drawUnlock = unlockIcon(mate, math.floor(G.fonts.get(pointer.FONT):getHeight() * 0.8))
	local unlockH = drawUnlock and math.floor(G.fonts.get(pointer.FONT):getHeight() * 0.8)
	local label = nameLabel(mate, innerW)
	--@iv2 end
	--@iv3 start
	local rowH = sv(pointer.ROW_H)
	local dropS = bleeding and math.min(slotW, rowH) * 0.4
	-- unlock padlock: over the gun's bottom-right corner (drawn last), so the name keeps its room
	local unlockH = math.floor(G.fonts.get(pointer.FONT):getHeight() * 0.8 * sc)
	local unlockW, drawUnlock = unlockIcon(mate, unlockH)
	local label = nameLabel(mate, innerW, sc)
	--@iv3 end
	local textH = label.text:getHeight()
	-- Zombie maps: the score sits between the name and the HP bar, so the box grows by one line.
	local zmod = G.ZOMBIES
	local score = zmod and zmod.isMap and zmod.isMap() and zmod.scoreOf and tostring(zmod.scoreOf(mate))
	local scoreObj = score and textObject(G.fonts.get(pointer.FONT), score)
	local scoreH = score and scoreObj:getHeight() + sh(2) or 0
	--@iv2 start
	local slotH = textH + sh(2) + scoreH + rowH -- the gun stands upright over all the rows
	local boxH = sh(pointer.BAR_Y) + slotH + sh(pointer.BAR_Y)
	--@iv2 end
	--@iv3 start
	local slotH = textH + sv(2) + scoreH + rowH -- the gun stands upright over all the rows
	local boxH = math.floor(sv(pointer.BAR_Y) + slotH + sv(pointer.BAR_Y) + 0.5)
	--@iv3 end
	local k = tex and iw > 0 and ih > 0 and math.min(slotW / ih, slotH / iw)

	k = k and (k >= 1 and math.floor(k) or k) -- whole-number upscales keep the pixel art sharp

	return boxH, function(bx, by)
		--@iv2 start
		local x, y = math.floor(bx + sh(pointer.BAR_X)), by + sh(pointer.BAR_Y)
		--@iv2 end
		--@iv3 start
		local x, y = math.floor(bx + sh(pointer.BAR_X)), by + sv(pointer.BAR_Y)
		--@iv3 end
		local frac = (bleeding or status) and bleedFrac or math.max(0, math.min(1, (mate.health or 0) / math.max(1, mate.maxHealth or 1)))
		local glow = bleeding and pulse(mate, bleedFrac) or 1

		-- the HUD frame's body colour, opaque like it, with its bracket well behind the bar row at the HUD's scale;
		-- left edge in the teammate's pointer colour
		local hs = hudSprites()
		local ss = barW / pointer.BAR_W -- sprite px to screen px, as the HUD scales its own
		--@iv2 start
		local rowY = y + textH + sh(2) + scoreH
		--@iv2 end
		--@iv3 start
		local rowY = y + textH + sv(2) + scoreH
		--@iv3 end

		g.setColorRaw(COOP.layout.color("hud"))
		g.rectangle("fill", bx, by, boxW, boxH)

		if COOP.layout.THEME == "iv3" then
			-- IV3: the dark track behind the bar, exactly the bar's size like the HUD's own (a taller panel here read
			-- as a grey shadow under the bar, Tim 2026-12-01)
			g.setColorRaw(COOP.layout.color("hudInner"))
			g.rectangle("fill", x, rowY, barW, barH)
		elseif hs then
			g.setColorRaw(1, 1, 1, 1)
			--@iv2 start
			g.draw(hs.well.s.texture, hs.well.q, bx, rowY - sh(pointer.BAR_Y), 0, ss, ss)
			--@iv2 end
			--@iv3 start
			g.draw(hs.well.s.texture, hs.well.q, bx, rowY - sv(pointer.BAR_Y), 0, ss, ss * sc)
			--@iv3 end
		end

		g.setColorRaw(colorOf(mate, 1))
		g.rectangle("fill", bx, by, edge, boxH)

		if mate.dead then
			drawShadowed(label.text, x, y, u, 0.6, 0.6, 0.6, 1)
		else
			drawShadowed(label.text, x, y, u, rgb(209, 198, 173))
		end

		--@iv2 start
		rowY = y + textH + sh(2)
		--@iv2 end
		--@iv3 start
		rowY = y + textH + sv(2)
		--@iv3 end

		if score then
			drawShadowed(scoreObj, x, rowY, u, 0.9, 0.15, 0.12, 1)
			rowY = rowY + scoreH
		end


		-- health bar as the HUD draws its own (hud_health.lua): the bar sprite cut to the fraction in the well, the
		-- light cap at its end while it's partly full; bleeding out, the same bar drains with the budget and pulses
		local barY = math.floor(rowY)
		local v = 0.45 + 0.55 * glow

		if frac > 0 then
			if hs and hs.bar then
				local s = hs.bar.s

				hs.bar.q:setViewport(s.x, s.y, s.w * frac, s.h, s.imgW, s.imgH)
				g.setColorRaw(v, v, v, 1)
				--@iv2 start
				g.draw(s.texture, hs.bar.q, x, barY, 0, ss, ss)

				if hs.cap and frac < 1 then
					g.draw(hs.cap.s.texture, hs.cap.q, x + sh(pointer.BAR_W * frac - 1), barY, 0, ss, ss)
				--@iv2 end
				--@iv3 start
				g.draw(s.texture, hs.bar.q, x, barY, 0, ss, ss * sc)

				if hs.cap and frac < 1 then
					g.draw(hs.cap.s.texture, hs.cap.q, x + sh(pointer.BAR_W * frac - 1), barY, 0, ss, ss * sc)
				--@iv3 end
				end
			else
				g.setColorRaw(v * 0.8, v * 0.125, v * 0.125, 1)
				g.rectangle("fill", x, barY, barW * frac, barH)
			end
		end

		-- right column: a pulsing drop on the bar row while bleeding out, else the gun in hand standing upright
		-- (muzzle up) in the column's middle
		if bleeding then
			pointer.drawDrop(bx + slotX + slotW / 2, rowY + rowH / 2, dropS, glow)
		elseif out then
			pointer.drawSkull(bx + slotX + slotW / 2, y + slotH / 2, math.min(slotW, slotH) * 0.35)
		elseif k then
			if mate.dead then
				g.setColorRaw(0.5, 0.5, 0.5, 0.8)
			else
				g.setColorRaw(1, 1, 1, 1)
			end

			g.draw(tex, iq, math.floor(bx + slotX + slotW / 2), math.floor(y + slotH / 2), math.pi / 2, k, k, iw / 2, ih / 2)
		end

		if drawUnlock and not out then
			drawUnlock(bx + boxW - unlockW - sh(2), by + boxH - unlockH - sh(2))
		end

		-- IV3: the frame's 1 px edge, so the box reads as part of the HUD under it
		if COOP.layout.THEME == "iv3" then
			g.setColorRaw(COOP.layout.color("hudEdge"))
			g.setLineWidth(u)
			g.rectangle("line", bx + u / 2, by + u / 2, boxW - u, boxH - u)
		end
	end
end

-- This screen's own player is down: the camera follows a teammate, so the own bleed-out shows as lines in the
-- centre stack (coop/layout.lua), pulsing like the boxes.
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

	local layout = COOP.layout
	local big, small = layout.k(), layout.small()

	-- one centred label; the status itself big, the hints under it small
	local function line(k, text, r, gr, b)
		layout.add("centre", layout.labelHeight(text, k), 20, function(x, y, w)
			layout.label(text, x, y, w, k, { r, gr, b }, "centre", 1, k == big and "ticks" or nil)
		end)
	end

	if status then
		local glow = out and 1 or pulse(me, frac)

		if out then
			line(big, status, 0.7, 0.7, 0.7)
		else
			line(big, status, 0.8 + 0.2 * glow, 0.13 + 0.3 * glow, 0.13 + 0.3 * glow)
		end
	end

	-- Down: what to do about it (nothing showed it, the downed player didn't know a teammate can revive them).
	if status and not out then
		local by

		for reviver, r in pairs(COOP.revive.active or {}) do
			if r.target == me then
				local n = COOP.players.api.netId(reviver)

				by = n and COOP.net.session.playerName(n)
			end
		end

		line(small, by and COOP.T("%s is reviving you", by) or COOP.T("A teammate can revive you - hold on"), 0.82, 0.78, 0.68)
	end

	-- Spectating (coop/spectate.lua): whom, and how to switch - only when there is someone to switch to.
	if watching then
		line(big, COOP.T("Spectating %s", watching), 0.82, 0.78, 0.68)
	end

	if tip then
		line(small, COOP.T("[%s] next player", pointer.nextKeyName()), 0.6, 0.6, 0.6)
	end
end

-- Any mouse button moves on (coop/players.lua hooks handleMouseClick), so the tip names the Shoot key when that's
-- a mouse button (the one a player naturally clicks), else the left button. Names come from the game ("LMB", in
-- its language).
function pointer.nextKeyName()
	local ok, name = pcall(function()
		local key = keyBinding:getCommandKey(keyBinding.COMMANDS.FIRE, true)

		return keyBinding:getShortKeyDisplay(type(key) == "number" and key or keyBinding.MOUSE_KEYS.LEFT)
	end)

	return ok and name or "LMB"
end

-- Lives left (host rule, not infinite): one line at the bottom right, "3 lives remaining".
function pointer.livesText(left)
	-- "Dead = dead": no counter at all (a red "No lives left" from the first second read like a failure).
	if not left or (COOP.rules and COOP.rules.lives == 0) then
		return nil
	end

	return left == 0 and COOP.T("No lives left") or left == 1 and COOP.T("1 life remaining") or COOP.T("%d lives remaining", left)
end

do -- with the default rules: a hot reload (test builds) runs this during a match (PVP: lives 0)
	local rules = COOP.rules

	COOP.rules = nil

	local ok = pointer.livesText(3) == COOP.T("%d lives remaining", 3) and pointer.livesText(1) == COOP.T("1 life remaining")
		and not pointer.livesText(nil)

	COOP.rules = rules
	assert(ok)
end

function pointer.drawLives()
	local me = COOP.players[1]
	local text = me and pointer.livesText(select(4, COOP.revive.stateOf(me)))

	if not text then
		return
	end

	local layout = COOP.layout
	local k = layout.small()

	layout.add("bottomright", layout.labelHeight(text, k), 10, function(x, y, w)
		layout.label(text, x, y, w, k, "red", "right")
	end)
end

-- Minimized mode: bar height and how many bars show for n bars in `room` px, `nominal` px each.
local function miniBars(n, room, nominal)
	local h = math.max(pointer.MINI_MIN, math.min(nominal, math.floor(room / math.max(1, n))))

	return h, math.max(0, math.min(n, math.floor(room / h)))
end

pointer.miniBars = miniBars -- tests

-- 64 bars: 10 px at 1080p (zone ~650-730 px), 6-7 px at 720p (~430-490 px), 13 px at 1440p.
for _, c in ipairs({ { 64, 649, 10, 10, 64 }, { 64, 432, 7, 6, 64 }, { 64, 486, 7, 7, 64 }, { 5, 649, 10, 10, 5 }, { 64, 100, 7, 4, 25 } }) do
	local h, shown = miniBars(c[1], c[2], c[3])

	assert(h == c[4] and shown == c[5] and h * shown <= c[2], "miniBars " .. table.concat(c, " "))
end

-- Pixellari at the bar's own height (the game's sizes are all too tall for a 10 px bar), with the game's own
-- per-letter fallback (Roboto Bold, game/fonts.lua): without it a name with a dash or an ellipsis went all Roboto.
local miniFonts = {}

local function miniFont(size)
	if miniFonts[size] == nil then
		local g = COOP.native.G.love.graphics
		local ok, f = pcall(g.newFont, "fonts/Pixellari.ttf", size)

		if ok then
			f:setFilter("nearest", "nearest", 0)

			local okB, bold = pcall(g.newFont, "fonts/RobotoCondensed-Bold.ttf", size)

			if okB then
				pcall(f.setFallbacks, f, bold)
				miniFonts[-size] = bold -- kept alive with the font that falls back on it
			end
		end

		miniFonts[size] = ok and f or false
	end

	return miniFonts[size] or COOP.native.G.fonts.get(pointer.FONT)
end

--@iv3 start
pointer.miniFont = miniFont -- nameLabel (above) uses it for scaled boxes

--@iv3 end
-- Name cut to the bar (whole UTF-8 characters, see fit), rebuilt only when the name, tag or width changes.
local miniLabels = setmetatable({}, { __mode = "k" })

local function miniLabel(mate, w, size, tag)
	local name = nameOf(mate)
	local L = miniLabels[mate]

	if L and L.name == name and L.w == w and L.size == size and L.tag == tag then
		return L
	end

	local font = COOP.wideFont(miniFont(size), name)
	local tagText = tag and textObject(miniFont(size), tag)
	local room = w - (tagText and tagText:getWidth() + size or 0)

	L = { name = name, w = w, size = size, tag = tag, tagText = tagText, text = textObject(font, fit(font, name, math.max(0, room))) }
	miniLabels[mate] = L

	return L
end

-- One bar: player colour border, the HUD's health red cut to health (bleeding out: the bleed-out budget, pulsing),
-- name left and a short tag right ("OUT", "(paused)"). The fill and the empty bar are both dark, so the name is
-- light with the HUD's dark shadow and reads at every health level.
local function drawMiniBar(mate, x, y, w, h)
	local g = love.graphics
	local status, bleedFrac, out = bleedStatus(mate)
	local bleeding = status and not out
	local n = COOP.players.api.netId(mate)
	local ms = n and COOP.net.players.states[n]
	local tag = not out and (ms and ms.fz) and COOP.T("(paused)") or nil
	local frac = status and bleedFrac or math.max(0, math.min(1, (mate.health or 0) / math.max(1, mate.maxHealth or 1)))
	local v = bleeding and 0.45 + 0.55 * pulse(mate, bleedFrac) or 1
	local pad = math.max(1, math.floor(h / 4))

	g.setColorRaw(colorOf(mate, 1))
	g.rectangle("fill", x, y, w, h)
	g.setColorRaw(COOP.layout.color("hud"))
	g.rectangle("fill", x + 1, y + 1, w - 2, h - 2)

	if frac > 0 and not mate.dead or bleeding then
		g.setColorRaw(v * 183 / 255, v * 38 / 255, v * 38 / 255, 1) -- hud_health_bar #b72626
		g.rectangle("fill", x + 1, y + 1, math.floor((w - 2) * frac + 0.5), h - 2)
	end

	-- right end: a skull when bled out, else the unlock icon (coop/gear.lua wouldUnlock is false for the dead)
	local unlockW, drawUnlock = unlockIcon(mate, h - 2)
	local right = out and h or drawUnlock and unlockW + pad or 0

	if out then
		pointer.drawSkull(x + w - pad - h / 2, y + h / 2, h * 0.7)
	elseif drawUnlock then
		drawUnlock(x + w - pad - unlockW, y + 1)
	end

	if h < 6 then
		return -- no readable text this small
	end

	local L = miniLabel(mate, w - pad * 2 - right, h, tag)
	local ty = y + math.floor((h - L.text:getHeight()) / 2)
	local c = mate.dead and not bleeding and 0.6 or 1

	for _, t in ipairs({ { L.text, x + pad }, L.tagText and { L.tagText, x + w - pad - right - L.tagText:getWidth() } or nil }) do
		g.setColorRaw(20 / 255, 21 / 255, 21 / 255, 1)
		g.draw(t[1], math.floor(t[2]) + 1, ty + 1)
		g.setColorRaw(c, c * 0.95, c * 0.85, 1)
		g.draw(t[1], math.floor(t[2]), ty)
	end
end

-- Cursor near the boxes: the whole stack fades to 20 % like the PVP ladder (pvp gungame.lua drawLadder), eased so
-- it doesn't blink. The stack's rect is only known as the layout draws it, so the test uses last frame's. Every
-- colour set while a box draws is scaled through a stand-in setColorRaw, so the skull, drop and texts fade with it.
local FADE_NEAR = 60 -- reference px around the stack
local drawn = {} -- union of the items drawn last frame: x1, y1, x2, y2

pointer.mateAlpha = 1

local function faded(draw)
	return function(x, y, w, h)
		drawn.x1 = math.min(drawn.x1 or x, x)
		drawn.y1 = math.min(drawn.y1 or y, y)
		drawn.x2 = math.max(drawn.x2 or x + w, x + w)
		drawn.y2 = math.max(drawn.y2 or y + h, y + h)

		local g = love.graphics
		local set, a = g.setColorRaw, pointer.mateAlpha

		g.setColorRaw = function(r, gg, b, al)
			set(r, gg, b, (al or 1) * a)
		end

		local ok, err = pcall(draw, x, y, w, h)

		g.setColorRaw = set

		if not ok then
			error(err, 0)
		end
	end
end

function pointer.drawBar()
	local session = COOP.net.session
	-- A host alone still sees join requests (the boxes otherwise need a teammate).
	local requests = session.isHost() and type(session.pending) == "table" and #session.pending > 0

	if not shouldDraw(requests and 1 or 2) or not session.role then
		return
	end

	pointer.drawLives()

	-- The "mates" zone sits on the HUD frame and only shows with this screen's own HUD up, out of the way of the
	-- weapon/ammo switcher (coop/layout.lua hudUp); it has no rect without the frame.
	local layout = COOP.layout
	local list = mates()
	local mini = #COOP.players.api.all() > pointer.MINI_OVER

	layout.ZONES.mates.mini = mini

	local _, _, boxW, zoneH = layout.rect("mates")

	if not boxW then
		return
	end

	local mx, my = COOP.native.G.love.mouse.getPosition()
	local m = FADE_NEAR * layout.k() / 2
	local near = drawn.x1 and mx > drawn.x1 - m and mx < drawn.x2 + m and my > drawn.y1 - m and my < drawn.y2 + m

	pointer.mateAlpha = pointer.mateAlpha + ((near and 0.2 or 1) - pointer.mateAlpha) * 0.2
	drawn.x1, drawn.y1, drawn.x2, drawn.y2 = nil, nil, nil, nil

	-- Your own unlock padlock: on the bottom-right corner of the HUD's gun picture, above the gun's name strip. It sits
	-- on the game's panel, not in the teammate stack, so the boxes above never move when it comes and goes.
	local G = COOP.native.G
	local sh = G._SH or function(v) return v end
	local lockH = math.floor(G.fonts.get(pointer.FONT):getHeight() * 0.8)
	local unlockW, drawUnlock = unlockIcon(COOP.players[1], lockH)
	local frame = G.game.playerActor and G.game.playerActor.hudFrame
	local wep = frame and frame.weaponHUD

	if drawUnlock and wep and wep.w and frame.isVisible and layout.hudUp() then
		-- right of the gun, left of the magazine pips; the bottom ~17 units are the name strip
		drawUnlock(wep.x + wep.w - unlockW - sh(16), wep.y + wep.h - lockH - sh(19))
	end

	if mini then
		local shown = {}

		for _, mate in ipairs(list) do
			if mate ~= COOP.players[1] then
				shown[#shown + 1] = mate
			end
		end

		local barH, count = miniBars(#shown, zoneH, math.max(1, math.floor((COOP.native.G._SH or function(v) return v end)(pointer.MINI_H) + 0.5)))

		if count > 0 then
			-- one layout item for all bars: no gap between them (the zone's gap is per item)
			layout.add("mates", barH * count, 10, faded(function(bx, by)
				for i = 1, count do
					drawMiniBar(shown[i], bx, by + (i - 1) * barH, boxW, barH)
				end
			end))
		end
	end

	--@iv2 start
	for _, mate in ipairs(mini and {} or list) do
		-- while you're down the camera follows a teammate; your own bleed-out is the centred line instead
		if mate ~= COOP.players[1] then
			local h, draw = mateBox(mate, boxW)
	--@iv2 end
	--@iv3 start
	-- Box scale by teammate count (Tim, 2026-12-01): 2 players get the roomiest box, every extra player a bit less, and
	-- 2-8 players all fit one column: the stack grows only a little past 4 players, the boxes shrink to fit it.
	-- While you're down the camera follows a teammate; your own bleed-out is the centred line instead.
	local others = {}

	for _, mate in ipairs(mini and {} or list) do
		if mate ~= COOP.players[1] then
			others[#others + 1] = mate
		end
	end

	local sc = 1

	if #others > 0 then
		local n = #others
		local base = mateBox(others[1], boxW, 1)
		local budget = math.min(zoneH * 0.95, base * 3 * (1 + 0.15 * math.max(0, n - 3)))

		sc = math.max(pointer.SCALE_MIN, math.min(pointer.SCALE_MAX[n] or 1, budget / (n * base)))
	end

	pointer.boxScale = sc -- tests

	for _, mate in ipairs(others) do
		do
			local h, draw = mateBox(mate, boxW, sc)
	--@iv3 end

			layout.add("mates", h, 10, faded(draw))
		end
	end

	if requests then
		for _, entry in ipairs(session.pending) do
			local h, draw = joinRequestBox(entry, boxW)

			layout.add("mates", h, 20, faded(draw))
		end
	end
end

events:addFunctionReceiver({}, function()
	pointer.resetLoadingGate()
end, game.EVENTS.MAP_LOADED)

events:addFunctionReceiver({}, function()
	pointer.resetLoadingGate()
end, game.EVENTS.FINISHED_LOAD)

events:addFunctionReceiver({}, function()
	pointer.resetLoadingGate()
end, game.EVENTS.RESET_STARTED)
