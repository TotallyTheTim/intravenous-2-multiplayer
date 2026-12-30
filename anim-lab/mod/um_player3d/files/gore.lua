-- Blood on the floor and in the air (blood.lua, bits.lua, gel.lua do the arithmetic), as pictures in the game's world:
--   floor: tiles of one sheet, kept until the level goes; the furthest from the player gives way when all are used
--   low:   what hangs from a body, over the bodies and under everyone standing
--   air:   drops and splinters, over everyone
-- local Gore = chunk("gore.lua", wounds, Blood, Bits, Gel); Gore.host(makeBatch); Gore.frame(anim, dt) once a frame
local W, Blood, Bits, Gel = ...
local lg, floor = love.graphics, math.floor
local G = {}
local TILE, COLS = 128, 8
local AW, AH = 1024, 768
local ALPHA = 0.92                    -- not quite solid: the game then keeps the floor's own relief and wetness under it
local sheet, air, low, quads, whole
local tiles, used, slots, waiting = {}, {}, {}, {}
local make, level, batch, top, under
local gen = 0

local function build()
	local function canvas(w, h) local c = lg.newCanvas(w, h, {format = "rgba8", dpiscale = 1, msaa = 0}) c:setFilter("nearest", "nearest") return c end
	sheet, air, low = canvas(TILE * COLS, TILE * COLS), canvas(AW, AH), canvas(AW, AH)
	quads = {}
	for i = 0, COLS * COLS - 1 do quads[i + 1] = lg.newQuad(i % COLS * TILE, floor(i / COLS) * TILE, TILE, TILE, TILE * COLS, TILE * COLS) end
	whole = lg.newQuad(0, 0, AW, AH, AW, AH)
end
function G.host(makeBatch, generation) make, gen = makeBatch, generation end

-- landed: whole pixels, put on the sheet together once a frame
local function stamp(x, y, shade, c)
	c = c or Blood.colour(shade)
	local i, j = floor(x / TILE), floor(y / TILE)
	local key = j * 65536 + i
	local list = waiting[key]
	if not list then list = {i = i, j = j} waiting[key] = list end
	list[#list + 1] = {x - i * TILE + 0.5, y - j * TILE + 0.5, c[1] / 255, c[2] / 255, c[3] / 255, ALPHA}
end
local function paint(canvas, points, x, y, w, h, fresh)
	lg.push("all")
	lg.origin() lg.setShader() lg.setColor(255, 255, 255, 255) lg.setColorMask(true, true, true, true) lg.setPointSize(1)
	lg.setCanvas(canvas) lg.setScissor(x, y, w, h)
	if fresh then lg.clear(0, 0, 0, 0) end
	lg.setBlendMode("replace", "premultiplied")
	lg.translate(x, y)
	if points[1] then lg.points(points) end
	lg.pop()
end
local function cellFor(key, list, px, py)
	local t = tiles[key]
	if t then return t end
	local cell
	for i = 1, COLS * COLS do if not used[i] then cell = i break end end
	if not cell then
		local far, worst = -1, nil
		for k, q in pairs(tiles) do
			local d = ((q.i + 0.5) * TILE - px) ^ 2 + ((q.j + 0.5) * TILE - py) ^ 2
			if d > far then far, worst = d, k end
		end
		cell = tiles[worst].cell
		tiles[worst] = nil
	end
	t = {cell = cell, i = list.i, j = list.j, fresh = true}
	tiles[key], used[cell] = t, true
	return t
end
local function place(b, slot, quad, x, y, height)
	b:setColor(255, 255, 255, 255)
	b:updateSprite(slot, quad, x, y, 0, 1, 1, 0, 0)
	if b.worldPass then b:setSpriteHeight(slot, height) end
end

-- a wall in a drop's way: looked up once for each, over the whole way it could go
function W.blocked(x0, y0, x1, y1, p)
	if not p.far then
		p.ox, p.oy = x0, y0
		local ex, ey = x0 + p.vx * 0.8, y0 + p.vy * 0.8
		p.far = W.wall and W.wall(x0, y0, ex, ey) or 1
		p.far = p.far < 1 and p.far ^ 2 * ((ex - x0) ^ 2 + (ey - y0) ^ 2) or 1e9
	end
	if (x1 - p.ox) ^ 2 + (y1 - p.oy) ^ 2 < p.far then return false end
	p.far = nil                       -- it goes another way from here
	return true
end

function G.frame(player, anim, dt)
	W.flow(dt)
	local flying = W.blood.d[1] or W.bits.d[1]
	local hanging = W.threads.h[1] or W.threads.t[1]
	if not (next(waiting) or next(tiles) or flying or hanging) then return end
	local lv = player:getAvatar()
	if not batch or level ~= lv then
		if not (anim and anim.spriteBatch) then return end
		if not sheet then build() end
		if level then tiles, used, slots = {}, {}, {} end
		level = lv
		batch = make("um_gorefloor_" .. gen, sheet, anim.spriteBatch, 1.5)
		local a, u = make("um_goreair_" .. gen, air, anim.spriteBatch, 205), make("um_gorelow_" .. gen, low, anim.spriteBatch, 41)
		top, under = {batch = a, slot = a:allocateSlot(), canvas = air}, {batch = u, slot = u:allocateSlot(), canvas = low}
	end
	local px, py = player:getPos()
	for key, list in pairs(waiting) do
		local t = cellFor(key, list, px, py)
		local c = t.cell - 1
		paint(sheet, list, c % COLS * TILE, floor(c / COLS) * TILE, TILE, TILE, t.fresh)
		if t.fresh then
			slots[t.cell] = slots[t.cell] or batch:allocateSlot()
			place(batch, slots[t.cell], quads[t.cell], t.i * TILE, t.j * TILE, 0.9)
			t.fresh = nil
		end
		waiting[key] = nil
	end
	batch:markAsActive()
	local ax, ay = floor(px - AW / 2), floor(py - AH / 2)
	local height = player:getRenderHeight()
	local function picture(P, busy, draw)
		if not busy then
			if P.shown then P.shown = false P.batch:updateSprite(P.slot, whole, 0, 0, 0, 0, 0, 0, 0) end
			return
		end
		local points = {}
		draw(function(x, y, c)
			x, y, c = x - ax, y - ay, c or Blood.COLOURS[4]
			if x >= 0 and y >= 0 and x < AW and y < AH then points[#points + 1] = {x + 0.5, y + 0.5, c[1] / 255, c[2] / 255, c[3] / 255, 1} end
		end)
		paint(P.canvas, points, 0, 0, AW, AH, true)
		place(P.batch, P.slot, whole, ax, ay, height + (P == top and 5 or 0))
		P.batch:markAsActive()
		P.shown = true
	end
	picture(under, hanging, function(put)
		for _, p in ipairs(W.threads.h) do Gel.strip(p, put) end
		for _, p in ipairs(W.threads.t) do Gel.draw(p, put) end
	end)
	picture(top, flying, function(put)
		for _, p in ipairs(W.blood.d) do Blood.drop(p, put) end
		for _, p in ipairs(W.bits.d) do Bits.draw(p, put) end
	end)
end
W.worn, W.stamp = true, stamp
return G
