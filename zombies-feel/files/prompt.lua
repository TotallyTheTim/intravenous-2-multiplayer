-- What you can use is marked with four corner lines and a key next to it: no glow, no blue menu.
-- The game's own menu and key prompts keep running (selection, texts, positions); only their drawing is replaced.
local M = {}
local G, g, floor, min, max, ceil = nil, nil, math.floor, math.min, math.max, math.ceil
local LIT, DIM = { 222, 214, 184 }, { 168, 160, 136 }
local seen = {} -- object -> how far its corners have closed in, 0..1

local function unit() return max(1, floor(g.getHeight() / 432)) end

-- World box of whatever the object would draw for its outline: works for bodies, items, doors and windows alike.
local x1, y1, x2, y2
local function note(_, quad, x, y, r, sx, sy, ox, oy)
	if type(quad) == "number" or not quad then return end
	local _, _, w, h = quad:getViewport()
	r, sx, ox, oy = r or 0, sx or 1, ox or 0, oy or 0
	sy = sy or sx
	local c, s = math.cos(r), math.sin(r)
	for i = 0, 3 do
		local px, py = ((i % 2) * w - ox) * sx, (floor(i / 2) * h - oy) * sy
		local X, Y = x + px * c - py * s, y + px * s + py * c
		x1, y1, x2, y2 = min(x1, X), min(y1, Y), max(x2, X), max(y2, Y)
	end
end

function M.box(o)
	x1, y1, x2, y2 = 1e9, 1e9, -1e9, -1e9
	local real = g.draw
	g.draw = note
	local ok, err = pcall(o.drawOutline, o)
	g.draw = real
	if not ok then error(err, 0) end
	if x2 < x1 then
		local w, h = o:getSize()
		x1, y1, x2, y2 = o.x, o.y, o.x + (w or 16), o.y + (h or 16)
	end
	if o.avatar then -- body frames have a wide empty border
		local cx, cy, k = (x1 + x2) / 2, (y1 + y2) / 2, 0.34
		return cx - (x2 - x1) * k, cy - (y2 - y1) * k, cx + (x2 - x1) * k, cy + (y2 - y1) * k
	end
	return x1, y1, x2, y2
end

local function text(str, x, y, c, a)
	g.setColor(0, 0, 0, 220 * a)
	local u = unit()
	g.print(str, x + u, y + u)
	g.setColor(c[1], c[2], c[3], 255 * a)
	g.print(str, x, y)
end

local function cap(str, x, y, font, a) -- worn keyboard key, returns its width
	local u = unit()
	local h = font:getHeight() + 4 * u
	local w = max(h, font:getWidth(str) + 6 * u)
	g.setColor(16, 15, 14, 255 * a) g.rectangle("fill", x, y + 2 * u, w, h)
	g.setColor(58, 58, 54, 255 * a) g.rectangle("fill", x, y, w, h)
	g.setColor(196, 190, 170, 255 * a) g.rectangle("fill", x + 2 * u, y + u, w - 4 * u, h - 4 * u)
	g.setColor(24, 20, 16, 255 * a)
	g.print(str, floor(x + (w - font:getWidth(str)) / 2), y + 2 * u)
	return w
end

local function key(s, x, y, font, a)
	if s.joystick and s.joyKeyQuad then
		local q, h = s.joyKeyQuad, font:getHeight() + 4 * unit()
		g.setColor(255, 255, 255, 255 * a)
		g.draw(q.texture, q.quad, x, y - unit(), 0, h / q.h, h / q.h)
		return q.w * h / q.h
	end
	return cap(s.binding or "?", x, y, font, a)
end

local function corners(o, dt)
	local k = min(1, (seen[o] or 0) + dt * 7)
	seen[o] = k
	local u = unit()
	local a, b, c, d = M.box(o)
	a, b = G.camera:convertToScreen(a, b)
	c, d = G.camera:convertToScreen(c, d)
	local grow = (2 + 7 * (1 - k) ^ 2) * u
	a, b, c, d = floor(a - grow), floor(b - grow), ceil(c + grow), ceil(d + grow)
	local n = max(3 * u, min(7 * u, floor(min(c - a, d - b) * 0.3)))
	for pass = 1, 2 do
		local s = pass == 1 and u or 0
		if pass == 1 then g.setColor(0, 0, 0, 170 * k) else g.setColor(LIT[1], LIT[2], LIT[3], 255 * k) end
		for i = 0, 3 do
			local rx, ry = i % 2 == 1, i > 1
			g.rectangle("fill", (rx and c - n or a) + s, (ry and d - u or b) + s, n, u)
			g.rectangle("fill", (rx and c - u or a) + s, (ry and d - n or b) + s, u, n)
		end
	end
	return a, b, c, d
end

local function menu(box, o, a, b, c, d)
	local u, sel = unit(), G.objectSelector
	local font = box.keyPrompt.fontObject
	g.setFont(font)
	local lh = font:getHeight() + 3 * u
	local opt = box.activeOption
	local act = opt and opt.text or ""
	local total, at = 0, 0
	for i, x in ipairs(box.objects) do
		local n = #x:getInteractOptions(G.game.playerActor).options
		if i < sel:getObjectIndex() then at = at + n end
		total = total + n
	end
	at = at + (sel:getCurrentInteractionOptionIndex() or 1)

	local name = not o.avatar and o:getName() or nil -- a body is plainly a body
	if name == act then name = nil end
	local w = font:getHeight() + 14 * u + max(font:getWidth(act), name and font:getWidth(name) or 0)
	local x = c + 5 * u
	if x + w > g.getWidth() - 8 * u then x = a - 5 * u - w end
	local y = floor(max(8 * u, min(g.getHeight() - 60 * u, (b + d) / 2 - lh)))
	if name then text(name, x, y - lh, DIM, 0.9) end
	text(act, x + key(box.keyPrompt, x, y, font, 1) + 5 * u, y + 2 * u, LIT, 1)
	if total > 1 then
		local py = y + lh + 7 * u
		for i = 1, min(total, 12) do
			if i == at then g.setColor(190, 30, 24, 255) else g.setColor(96, 92, 80, 255) end
			g.rectangle("fill", x + (i - 1) * 8 * u, py, 6 * u, 2 * u)
		end
		if box.cyclePrompt:getVisible() then
			text(box.cyclePrompt.binding or "", x + min(total, 12) * 8 * u + 2 * u, py - floor(font:getHeight() / 2) + u, DIM, 1)
		end
	end
	return x, y
end

function M.draw()
	local p, sh, sel = G.game.playerActor, G.outlineShader, G.objectSelector
	local f = p and p.hudFrame
	if not f or not f:isValid() or not f:getVisible() or p.dead then return end
	local dt = min(0.05, G.love.timer.getDelta())
	local box = sel.descBox
	if box and not (box:isValid() and box:getVisible()) then box = nil end
	local cur = box and sel:getCurrentInteractableObject()
	g.push("all")
	g.origin()
	g.setShader()
	local live = {}
	for _, d in ipairs(sh.drawObjects) do
		local o = d[1]
		if o:isValid() then
			live[o] = true
			local a, b, c, e = corners(o, dt)
			if o == cur then
				M.x, M.y = menu(box, o, a, b, c, e)
			end
		end
	end
	g.pop()
	for o in pairs(seen) do if not live[o] then seen[o] = nil end end
end

local function bare(s) -- sprites the game made before we took over would stay on screen
	if not s._zfBare then
		s:hideSprites()
		s._zfBare = true
	end
end

-- key prompts during play (doors, climbing, ammo) get the same key; the ones in menus keep theirs
local function ours(s)
	if s._zfOurs == nil then
		local f = G.game.playerActor and G.game.playerActor.hudFrame
		s._zfOurs = s.centeringObject and not s.centeringObject.GUI or f and f:isValid() and f:getVisible() or false
	end
	return s._zfOurs
end

-- "C SHOVE" above the player, k 0..1 turns the word red as the bite comes
function M.hint(name, word, x, y, k)
	local u, font = unit(), G.fonts.get("pixellari20")
	g.setFont(font)
	local w = max(font:getHeight() + 4 * u, font:getWidth(name) + 6 * u) + 5 * u + font:getWidth(word)
	x = floor(x - w / 2)
	text(word, x + cap(name, x, y, font, 1) + 5 * u, y + 2 * u, { LIT[1] + 10 * k, LIT[2] * (1 - 0.75 * k), LIT[3] * (1 - 0.8 * k) }, 1)
end

local function promptDraw(s)
	local a, u, font = s.globalAlpha, unit(), s.fontObject
	g.setFont(font)
	g.push()
	if s.centeringObject and s.centeringObject.DOOR_CONTROLLER then g.translate(0, 12 * u) end -- clear of the door itself
	local w = s.showKey and key(s, 0, 0, font, a) or 0
	if s.text then
		local x = s.align == s.ALIGN.LEFT and -(s.textW + 5 * u) or w + 5 * u
		text(s.text, x, 2 * u, s.showKey and LIT or DIM, a)
	end
	g.pop()
end

function M.init(ctx)
	G = ctx.G
	g = G.love.graphics
	G = setmetatable({}, { __index = function(_, k) return ctx.G[k] end })
	outlineShader._zfPrompt = M
	outlineShader.draw = function() end -- the green fill
	local box = G.gui.getClassTable("ObjectInteractionDisplay")
	box.updateSprites = bare
	box.draw = function() end
	local place = box.centerOnObject
	box.centerOnObject = function(s, ...) -- the item description under the menu follows the new spot
		for _, k in ipairs({ s.keyPrompt, s.cyclePrompt, s.cyclePromptBack, s.joyCyclePrompt }) do k._zfMute = true end
		if M.x then s:setPos(M.x, M.y + 14 * unit() - s.h + 24 * unit()) else place(s, ...) end
	end
	local pr = G.gui.getClassTable("HUDKeyPrompt")
	local up, dr = pr.updateSprites, pr.draw
	pr.updateSprites = function(s, ...) if s._zfMute or ours(s) then bare(s) else up(s, ...) end end
	pr.draw = function(s, ...)
		if s._zfMute then return end
		if ours(s) then promptDraw(s) else dr(s, ...) end
	end
end

return M
