-- Fungal growths worn by the zombies: a lumpy mass where the head was, roots and feelers under it, ribs and tumours on the back.
-- They go through the game's own actor sprite batches: same shader (fog of war, line of sight), same light, same draw order as bodies.
-- init() wraps playerAvatar.draw / leaveVisibilityRange, so nothing else has to call draw().
local M = {}
local sin, cos, pi, max, min, random = math.sin, math.cos, math.pi, math.max, math.min, math.random

local CELL, COLS, ROWS = 48, 6, 4
local LOW, HIGH, FLOOR = 1, 2, 3 -- between legs and torso, over the torso, over a body on the floor
local DEPTHS = { 45.3, 45.6, 20.25 } -- the game: legs 20.3, torso 45.4 / 45.5, bodies on the floor 20.2
local SLOTS = { 2, 2, 4 } -- LOW holds under, back; HIGH holds wound, head; FLOOR all four, in that order
local BURST = { 2, 6 }

-- { head, under, back } = column in rows 1, 2, 3 of growth.png
local WALKER = { { 1, 1, 1 }, { 1, 2, 3 }, { 2, 2, 1 }, { 2, 5, 3 }, { 3, 1, 2 }, { 3, 5, 1 }, { 4, 3, 3 }, { 4, 1, 2 }, { 5, 4, 4 }, { 6, 3, 2 } }
local RUNNER = { { 6, 3, 2 }, { 5, 4, 2 }, { 6, 3, 4 } }

-- Where the head is in each frame of the falls (px from the sprite's origin, y < 0 = the way it faces). Anything not listed: 0, 0.
local ANCHOR = {
	actor_death_1 = { 0, -1, 0, 4, 0, 4, 0, 4, 0, 3, 0, 4, 0, 6, -1, 14, 0, 19, 0, 20, 0, 20 },
	actor_death_1_still = { 1, 21 },
	actor_death_2 = { 0, 1, 0, 0, 0, -3, 0, -3, 0, -3, 0, -3, 0, 18, 1, 23, 1, 22 },
	actor_death_3 = { -3, 6, -4, 10, -2, 25, -1, 26 },
	actor_death_4 = { 0, -4, 0, 3, 0, 3, 0, 3, 0, 3, 0, -2, 0, -14, 1, -21, 1, -23 },
	actor_unconscious_still = { 2, 21 },
	goon_knockdown_back = { 0, -4, 0, 10, 0, 20, 1, 25, 1, 24 },
	goon_knockdown_getup_back = { 0, 23, 0, 19, 0, 17, 0, 17, 0, 13, 0, 11, 0, 8, 0, 4, 0, 0 },
	goon_knockdown_forward = { 0, -1, -1, -6, 0, -25, 0, -29, 0, -29 },
	goon_knockdown_getup_forward = { 1, -28, 1, -23, 0, -18, 0, -18, 0, -18, 0, -18, 0, -11, 0, -6, 0, 0 },
	goon_knockdown_side = { -1, -5, -2, -10, -2, -21, -2, -18, -2, -18 },
	goon_knockdown_getup_side = { -1, -23, -2, -19, 0, -16, 0, -15, 0, -15, 0, -15, 0, -10, 0, -3, 0, 0 },
}

local G, TORSO, names
local quads, batches = {}, {}

function M.init(ctx)
	if M.on or M.off then return M.on end
	G = ctx.G
	local ok, img = pcall(G.cache.getImage, ctx.path and ctx.path("husk/growth.png") or "husk/growth.png")
	if not ok or not img then
		M.off, M.err = true, "growth.png: " .. tostring(img)
		return false
	end
	for r = 1, ROWS do
		quads[r] = {}
		for c = 1, COLS do quads[r][c] = G.love.graphics.newQuad((c - 1) * CELL, (r - 1) * CELL, CELL, CELL, COLS * CELL, ROWS * CELL) end
	end
	local shader = G.spriteBatchController:getContainer("player_torso"):getShader()
	for i, depth in ipairs(DEPTHS) do
		local id = "zf_husk_" .. i
		local b = G.spriteBatchController:getContainer(id)
		if not b then
			b = G.render:initActorSpritebatch(id, img, 256, "stream", depth, false, true, false, true)
			b:setShader(shader) -- later changes come from render.setupActorShaders
			b:increaseVisibility() -- puts it in the render order, for good
		end
		batches[i] = b
	end

	local P = G.playerAvatar
	TORSO, names = P.SECTIONS.TORSO, G.tdas.nameByCount
	local draw, leave = P.draw, P.leaveVisibilityRange
	function P.draw(self, ...)
		draw(self, ...)
		local a = self.owner
		local z = a and a._zf
		if z and M.on then
			local good, err = pcall(M.draw, a, z)
			if not good then M.on, M.off, M.err = false, true, err end
		end
	end
	function P.leaveVisibilityRange(self, ...) -- also runs when the actor is removed
		local z = self.owner and self.owner._zf
		if z and z.husk then M.release(z) end
		return leave(self, ...)
	end
	M.on = true
	return true
end

function M.dress(a, z)
	local set = z.kind == "runner" and RUNNER or WALKER
	local v = set[random(#set)]
	z.husk = {
		head = v[1], under = v[2], back = v[3], size = 0.88 + random() * 0.24, flip = random() < 0.5 and -1 or 1,
		ph = random() * 6.28, rate = 1.6 + random() * 1.6, turn = (random() - 0.5) * 0.7, wounds = 0, wx = (random() < 0.5 and -1 or 1) * (4 + random() * 4),
		slots = { false, false, false },
	}
end

-- One more hit shows. burst = true: the head mass is gone, a torn rim is left.
function M.wound(a, z, burst)
	local h = z.husk
	if not h then return end
	h.wounds, h.hit = min(3, h.wounds + 1), 1
	h.burst = h.burst or burst
end

function M.release(z)
	local s = z.husk.slots
	for i = 1, 3 do
		if s[i] then
			for k = 1, SLOTS[i] do batches[i]:deallocateSlot(s[i][k]) end
			s[i] = false
		end
	end
end

local function hide(h, i)
	local s = h.slots[i]
	if s and not s.hidden then
		for k = 1, SLOTS[i] do batches[i]:hideSprite(s[k]) end
		s.hidden = true
	end
end

local function slots(h, i)
	local s = h.slots[i]
	if not s then
		s = {}
		for k = 1, SLOTS[i] do s[k] = batches[i]:allocateSlot() end
		table.sort(s) -- a batch draws in slot order
		h.slots[i] = s
	end
	s.hidden = false
	return s
end

-- the body being drawn, shared with put() so that a frame makes no garbage
local X, Y, rot, sx, sy, cr, sr, red, green, blue, alpha

local function put(batch, slot, row, col, x, y, turn, kx, ky)
	x, y = x * sx, y * sy
	batch:setColor(red, green, blue, alpha)
	batch:updateSprite(slot, quads[row][col], X + cr * x - sr * y, Y + sr * x + cr * y, rot + turn, kx * sx, ky * sy, CELL / 2, CELL / 2)
end

function M.draw(a, z)
	if not z.husk then M.dress(a, z) end
	local h, av = z.husk, a.avatar
	local list = av.curAnimObjs[TORSO]
	local an = list and list[1]
	if not (an and an.x and an.spriteBatch) or an.skip or not av.sectionStates[TORSO] then
		hide(h, LOW) hide(h, HIGH) hide(h, FLOOR)
		return
	end

	local name = names[av.curSectionAnim[TORSO]]
	local hx, hy, t = 0, 0, ANCHOR[name]
	if t then
		local f = max(1, min(#t / 2, an.curRenderFrame or 1))
		hx, hy = t[f * 2 - 1], t[f * 2]
	end
	local floor = an.spriteBatch:getDepth() < 30
	local long = hy > 10 and -1 or hy < -10 and 1 or 0 -- stretched out: which way the body lies from the head
	local low, high
	if floor then
		hide(h, LOW) hide(h, HIGH)
		low = slots(h, FLOOR)
		high = low
	else
		hide(h, FLOOR)
		low, high = slots(h, LOW), slots(h, HIGH)
	end

	-- alive: it breathes, the feelers grope, now and then a fit runs through it; swells before an attack, flinches when hit
	local c = z.clock or 0
	local ph, live = h.ph, not a.dead
	local pulse, sway, twitch = 0, 0, 0
	if live then
		pulse = sin(c * h.rate + ph) * 0.05 + (z.mode == "windup" and 0.14 or 0)
		sway = sin(c * 1.3 + ph) * 0.16 + sin(c * 3.1 + ph * 2) * 0.07
		if sin(c * 0.83 + ph * 3) > 0.9 or z.mode == "windup" then twitch = sin(c * 47 + ph) * 0.16 end
		if h.hit then
			twitch = twitch + sin(c * 60) * 0.3 * h.hit
			h.hit = h.hit > 0.06 and h.hit * 0.9 or nil
		end
	end

	X, Y, rot, sx, sy = an.x, an.y, an.rot, an.scaleX, an.scaleY
	cr, sr = cos(rot), sin(rot)
	local tint = z.tint
	red, green, blue, alpha = 255, 255, 255, 255 * (an.alpha or 1)
	if tint then red, green, blue = 105 + tint.r * 0.58, 105 + tint.g * 0.58, 105 + tint.b * 0.58 end

	local bottom, top, first = batches[floor and FLOOR or LOW], batches[floor and FLOOR or HIGH], floor and 3 or 1
	local face = long == -1 and pi or 0
	local size, flip = h.size, h.flip
	put(bottom, low[1], 2, h.under, hx, hy, face + sway + twitch, size * flip * (1 - pulse), size * (1 + pulse))
	if long ~= 0 then
		put(bottom, low[2], 3, h.back, hx * 0.5, hy + long * 14, face, flip, 0.9 + pulse * 0.3)
	else
		put(bottom, low[2], 3, h.back, hx, hy + 4, 0, flip * 1.05, 0.7 + pulse * 0.5)
	end
	if h.wounds > 0 then
		put(top, high[first], 4, h.wounds, hx + h.wx, hy + long * 13, ph, 1, 1)
	else
		top:hideSprite(high[first])
	end
	local row, col = 1, h.head
	if h.burst or name == "actor_death_2" then row, col = BURST[1], BURST[2] end
	put(top, high[first + 1], row, col, hx, hy, face + h.turn + sway * 0.3 + twitch * 0.7, size * flip * (1 + pulse), size * (1 + pulse * 0.6))
end

return M
