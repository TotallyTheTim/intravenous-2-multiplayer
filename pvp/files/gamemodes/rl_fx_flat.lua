-- Roguelike effects, flat (Tim 2026-11-07): ROUNDS / Smash style instead of the pixelfx sprite sheets, which read as
-- clutter. Three tiers:
--   big moments (hit, block, blasts, blink, phoenix, last breath): bright and short, a white flash or one ring;
--   background (knockback, dash, slam, prone): faint grey dust under the players;
--   card procs: a short text pop above the player ("EMPOWER", "+1 ROUND", "REVIVED!", "+4").
-- rl_fx_sheets.lua is the sprite version (PVP.rlFxSheets = true loads it instead).

local FX = PVP.rlFxLib
local PAL, WHITE = FX.PAL, FX.WHITE
local G = PVP.S.G

FX.MAX_PARTS = 400
FX.auras, FX.bullets = {}, {}

local DUST = { 0.78, 0.75, 0.70 }
local GOLD = PAL.gold[6]
local ORANGE = PAL.fire[6]
local RED = PAL.blood[6]
local VIOLET = PAL.arcane[6]
local CYAN = PAL.cyber[6]
local GREEN = PAL.heal[6]
local BLUE = PAL.ice[6]

local function clock()
	return FX.clock or FX.env.now()
end

local function actorFor(n)
	local c = FX.env.coop()

	return n and c and c.players.api.actorFor(n)
end

local function smooth(u)
	u = math.max(0, math.min(1, u))

	return u * u * (3 - 2 * u)
end

local function colOf(fx, own)
	return fx and fx.e and CYAN or own
end

-- A flat circle in world units (fill, or a line w world units thick).
local function circ(mode, x, y, r, col, a, w)
	if r <= 0 or a <= 0 then
		return
	end

	local g, k, cx, cy = FX.state()

	g.setColorRaw(col[1], col[2], col[3], a)

	if mode == "line" then
		g.setLineWidth(math.max(1, (w or 1) * k))
	end

	g.circle(mode, (x - cx) * k, (y - cy) * k, r * k, math.max(16, math.floor(r * k / 3)))

	if mode == "line" then
		g.setLineWidth(1)
	end
end

-- Text -------------------------------------------------------------------------------------------------------------
local font

local function fontOf()
	if not font then
		local ok, f = pcall(function()
			return G.fonts.get("pixellari22")
		end)

		font = ok and f or G.love.graphics.newFont(16)
	end

	return font
end

local OUTLINE = { { -2, 0 }, { 2, 0 }, { 0, -2 }, { 0, 2 } }

-- str centred on world (x, y), outlined so it reads on any floor.
local function text(str, x, y, col, a, edge, sc)
	local g, k, cx, cy = FX.state()
	local f = fontOf()
	local prev = g.getFont()

	g.setFont(f)

	sc = sc or 1

	local sx = math.floor((x - cx) * k - f:getWidth(str) * sc / 2)
	local sy = math.floor((y - cy) * k - f:getHeight() * sc / 2)

	if edge then
		g.setColorRaw(edge[1], edge[2], edge[3], a)
	else
		g.setColorRaw(0, 0, 0, a * 0.75)
	end

	for _, o in ipairs(OUTLINE) do
		g.print(str, sx + o[1], sy + o[2], 0, sc, sc)
	end

	g.setColorRaw(col[1], col[2], col[3], a)
	g.print(str, sx, sy, 0, sc, sc)
	g.setFont(prev)
end

local function headY(p)
	return p.y - FX.env.radiusOf(p) - 10
end

-- Pops: one at a time per player (a newer one replaces it); numeric pops with the same tag add up while they show.
local pops = {}

local function pop(n, str, col, o)
	o = o or {}

	local t = clock()
	local key = n or (str .. tostring(o.x))
	local old = pops[key]

	if o.num and old and old.tag == o.tag and t - old.at < (old.life or 0.8) then
		o.num = o.num + old.num
	end

	pops[key] = { str = str, num = o.num, tag = o.tag, col = col, n = n, x = o.x, y = o.y, at = t, life = o.life or 0.8 }
end

FX.pop = pop

local function drawPops()
	local t = clock()

	for key, o in pairs(pops) do
		local age = t - o.at

		if age > o.life then
			pops[key] = nil
		else
			local p = actorFor(o.n)
			local x, y = o.x, o.y

			if p and p.x then
				x, y = p.x, headY(p)
			end

			if x then
				local f = age / o.life
				local str = o.num and string.format(o.str, math.floor(o.num + 0.5)) or o.str
				local rise = 6 * smooth(age / 0.15) + 4 * f
				local a = f > 0.7 and (1 - f) / 0.3 or 1

				text(str, x, y - rise - (o.drift or 0) * f, age < 0.06 and WHITE or o.col, a, o.edge, o.sc)
			end
		end
	end
end

-- Pops draw over everything (after the particles).
FX.drawBase = FX.drawBase or FX.draw

function FX.draw(c, gfx, scale)
	FX.drawBase(c, gfx, scale)

	local ok, err = pcall(drawPops)

	if not ok then
		FX.err("pops", err)
	end
end

-- Dust puffs: grey discs that grow and fade, under the players. list of { x, y, vx, vy, at, r }.
-- Tim 2026-11-07: dust should dilute, not hover: every puff drifts a random bit on top of its push (PUFF_SPREAD
-- scales both), grows to PUFF_GROW times its size and fades out as it does.
local PUFF_LIFE, PUFF_SPREAD, PUFF_GROW, PUFF_ALPHA = 0.6, 2, 2.4, 0.56

local function puff(list, x, y, vx, vy, r, at)
	local a, d = math.random() * math.pi * 2, 4 + math.random() * 8

	list[#list + 1] = { x = x, y = y, vx = ((vx or 0) + math.cos(a) * d) * PUFF_SPREAD,
		vy = ((vy or 0) + math.sin(a) * d) * PUFF_SPREAD, r = r or 3, at = at or clock() }
end

local function drawPuffs(list, t, alpha)
	for _, q in ipairs(list) do
		local age = t - q.at

		if age >= 0 and age < PUFF_LIFE then
			local f = age / PUFF_LIFE
			local e = 1 - (1 - f) ^ 2

			circ("fill", q.x + q.vx * e, q.y + q.vy * e, q.r * (1 + (PUFF_GROW - 1) * e), DUST, (alpha or PUFF_ALPHA) * (1 - f) ^ 1.5)
		end
	end
end

-- One-shots ---------------------------------------------------------------------------------------------------------

-- Hitlag look (Tim 2026-11-07): co-op's player outline turns white while the victim is frozen (pointer.lineColor).
-- Real time, not the effects clock: the outline is drawn by co-op, outside FX.draw.
FX.whiteUntil = FX.whiteUntil or {}

local WHITE_LINE = { 1, 1, 1, 1 }

local function whiteLine(p)
	local n = FX.env.netOf(p)
	local u = n and FX.whiteUntil[n]

	return u and FX.env.now() < u and WHITE_LINE or nil
end

-- A Rogue bullet hit: the victim's outline goes white for the hitlag (fx.s seconds, by damage), plus a few sparks
-- out the far side.
FX.register("hit", {
	life = 0.15,
	start = function(fx)
		local c = FX.env.coop()

		-- A big hit (60+: the Sniper, a heavy build) jolts the screen a little, wherever you watch it from.
		if fx.d and fx.d >= 60 then
			FX.shake(1 + math.min(2, (fx.d - 60) / 60), 0.18)
		end

		if c and c.pointer then
			c.pointer.lineColor = whiteLine
		end

		if fx.n then
			FX.whiteUntil[fx.n] = math.max(FX.whiteUntil[fx.n] or 0, FX.env.now() + (fx.s or 0.08))
		end

		local dx, dy = (fx.x or 0) - (fx.x2 or 0), (fx.y or 0) - (fx.y2 or 0)
		local d = math.sqrt(dx * dx + dy * dy) + 0.001

		-- The damage this hit really did (fx.d: HP lost), white with a red edge, where it landed. Every hit its own
		-- number (never added up), a little apart so a burst stays readable.
		if fx.d and fx.d >= 0.5 then
			pops[{}] = { str = "%d", num = fx.d, col = WHITE, edge = RED, x = (fx.x or 0) + (math.random() - 0.5) * 14,
				y = (fx.y or 0) - 6 + (math.random() - 0.5) * 6, at = clock(), life = 0.9, drift = 6,
				sc = math.max(0.7, math.min(2.5, 1 + 0.45 * math.log(fx.d / 35) / math.log(2))) }
		end

		for i = 1, 3 do
			local a = math.atan2(dy / d, dx / d) + (FX.rand(fx.seed, i) - 0.5) * 1.4
			local v = 140 + 80 * FX.rand(fx.seed, i + 9)

			FX.spawn({ x = fx.x, y = fx.y, vx = math.cos(a) * v, vy = math.sin(a) * v, drag = 10, life = 0.15, s = 2, pal = PAL.volt })
		end
	end,
})

-- Half the puffs over the players, half under (knockback and slam, Tim 2026-11-07: reads as dust from the feet,
-- not a hit on a plate). fx.puffs draws in the ground pass, fx.top in the normal one (def.over).
local function puff2(fx, ...)
	fx.flip = not fx.flip
	puff(fx.flip and fx.top or fx.puffs, ...)
end

-- Knockback: a small burst at the feet that goes with the push, then dust kicked up from the feet all along the
-- slide (2 puffs per 4 units the body moves).
FX.register("kb", {
	ground = true,
	life = 1.1,
	start = function(fx)
		local dx, dy = fx.x2 or 1, fx.y2 or 0
		local n = 2 * (2 + math.min(3, math.floor((fx.s or 0) / 10)))

		fx.puffs, fx.top = {}, {}

		for i = 1, n do
			local r1, r2 = FX.rand(fx.seed, i), FX.rand(fx.seed, i + 5)

			puff2(fx, fx.x + (r1 - 0.5) * 8, fx.y + (r2 - 0.5) * 8, dx * 10 + (r2 - 0.5) * 6, dy * 10 + (r1 - 0.5) * 6, 3 + r1 * 2, fx.at)
		end

		fx.lx, fx.ly = fx.x, fx.y
	end,
	draw = function(fx, age)
		local p = actorFor(fx.n)

		if p and p.x and age < 0.5 then
			local d = math.sqrt((p.x - fx.lx) ^ 2 + (p.y - fx.ly) ^ 2)

			if d >= 4 then
				fx.lx, fx.ly = p.x, p.y

				for side = -1, 1, 2 do
					puff2(fx, p.x - fx.y2 * 4 * side, p.y + fx.x2 * 4 * side, -fx.x2 * 3, -fx.y2 * 3, 3)
				end
			end
		end

		drawPuffs(fx.puffs, clock())
	end,
	over = function(fx)
		drawPuffs(fx.top, clock())
	end,
})

-- Slam into a wall: a burst of dust along the wall and a white line flash on it.
FX.register("slam", {
	ground = true,
	life = PUFF_LIFE + 0.05,
	start = function(fx)
		local cx, cy = fx.x2 or fx.x, fx.y2 or fx.y
		local a = math.atan2(cy - fx.y, cx - fx.x)
		local nx, ny = -math.sin(a), math.cos(a)

		fx.puffs, fx.top = {}, {}

		-- a ton at the impact: fanned along the wall and kicked back off it
		local n = 24 + math.floor(24 * (fx.s or 0.5))

		for i = 1, n do
			local r1, r2 = FX.rand(fx.seed, i), FX.rand(fx.seed, i + 40)
			local along, back = (r1 - 0.5) * 36, 4 + r2 * 14

			puff2(fx, cx, cy, nx * along - math.cos(a) * back, ny * along - math.sin(a) * back, 3 + r2 * 3 + (fx.s or 0.5) * 2, fx.at)
		end
	end,
	over = function(fx)
		drawPuffs(fx.top, clock(), 0.7)
	end,
	draw = function(fx, age)
		drawPuffs(fx.puffs, clock(), 0.7)

		if age < 0.1 then
			local cx, cy = fx.x2 or fx.x, fx.y2 or fx.y
			local a = math.atan2(cy - fx.y, cx - fx.x)
			local nx, ny = -math.sin(a), math.cos(a)
			local h = 6 + 8 * (fx.s or 0.5)

			FX.line(cx - nx * h, cy - ny * h, cx + nx * h, cy + ny * h, WHITE, 0.9 * (1 - age / 0.1), 2)
		end
	end,
})

-- Dash (Lunge): faint speed lines behind the player while it lasts, one puff where it starts.
FX.register("dash", {
	ground = true,
	life = (FX.env.LUNGE_TIME or 0.15) + PUFF_LIFE + 0.05,
	start = function(fx)
		fx.puffs = {}
		for _ = 1, 2 do
			puff(fx.puffs, fx.x, fx.y, -(fx.x2 or 0) * 6, -(fx.y2 or 0) * 6, 4, fx.at)
		end
	end,
	draw = function(fx, age)
		local p = actorFor(fx.n)
		local lt = FX.env.LUNGE_TIME or 0.15

		-- dust kicked up along the way, alternating feet
		if p and p.x and age <= lt then
			fx.stepT = fx.stepT or 0.03

			if age >= fx.stepT then
				fx.stepT = fx.stepT + 0.03

				for side = -1, 1, 2 do
					puff(fx.puffs, p.x - (fx.y2 or 0) * 5 * side, p.y + (fx.x2 or 0) * 5 * side, -(fx.x2 or 0) * 4, -(fx.y2 or 0) * 4, 3)
				end
			end
		end

		drawPuffs(fx.puffs, clock())

		if not (p and p.x) or age > lt + 0.05 then
			return
		end

		local dx, dy = fx.x2 or 1, fx.y2 or 0
		local nx, ny = -dy, dx
		local r = FX.env.radiusOf(p)
		local a = 0.35 * (1 - age / (lt + 0.05))

		for i = -1, 1 do
			local ox, oy = p.x - dx * r + nx * i * r * 0.6, p.y - dy * r + ny * i * r * 0.6
			local len = 10 + 4 * (1 - math.abs(i))

			FX.line(ox, oy, ox - dx * len, oy - dy * len, colOf(fx, WHITE), a, 1)
		end
	end,
})

-- Prone (Sneaky): a faint puff.
FX.register("poof", {
	ground = true,
	life = PUFF_LIFE,
	start = function(fx)
		fx.puffs = {}

		for i = 1, 6 do
			local a = i * 1.05

			puff(fx.puffs, fx.x, fx.y, math.cos(a) * 8, math.sin(a) * 8, 3, fx.at)
		end
	end,
	draw = function(fx)
		drawPuffs(fx.puffs, clock(), 0.4)
	end,
})

-- Explode: one ring out to the reach (own screen shakes when inside it). Implode: the same ring closing in.
local BLAST = 0.25

FX.register("shock", {
	life = BLAST,
	start = function(fx)
		local c = FX.env.coop()
		local me = c and c.players[1]

		if me and (fx.n == c.net.session.myId() or ((me.x - (fx.x or 0)) ^ 2 + (me.y - (fx.y or 0)) ^ 2 <= (fx.s or 110) ^ 2)) then
			FX.shake(3, 0.25)
		end
	end,
	draw = function(fx, age, f)
		local e = 1 - (1 - f) ^ 3
		local r = 12 + ((fx.s or 110) - 12) * e

		circ("fill", fx.x, fx.y, r, colOf(fx, ORANGE), 0.10 * (1 - f))
		circ("line", fx.x, fx.y, r, colOf(fx, f < 0.3 and WHITE or ORANGE), 1 - f, 3 - 2 * f)
	end,
})

FX.register("implode", {
	life = BLAST,
	draw = function(fx, age, f)
		local e = f * f
		local r = 12 + ((fx.s or 110) - 12) * (1 - e)

		circ("fill", fx.x, fx.y, r, colOf(fx, VIOLET), 0.10 * f)
		circ("line", fx.x, fx.y, r, colOf(fx, f > 0.7 and WHITE or VIOLET), 0.4 + 0.6 * f, 1 + 2 * f)
	end,
})

-- Echo: a small cyan ring where the repeat comes from.
FX.register("echo", {
	life = 0.2,
	draw = function(fx, age, f)
		circ("line", fx.x, fx.y, 8 + 10 * f, CYAN, 0.7 * (1 - f), 1)
	end,
})

-- Blink dust: a poof where the teleport leaves and one where it lands, under the players.
FX.register("blinkdust", {
	ground = true,
	life = PUFF_LIFE + 0.05,
	start = function(fx)
		fx.puffs = {}

		for _, at in ipairs({ { fx.x, fx.y }, fx.x2 and { fx.x2, fx.y2 } or nil }) do
			for i = 1, 12 do
				local a = i * math.pi / 6 + FX.rand(fx.seed, i)

				puff(fx.puffs, at[1], at[2], math.cos(a) * 12, math.sin(a) * 12, 3 + FX.rand(fx.seed, i + 7) * 2, fx.at)
			end
		end
	end,
	draw = function(fx)
		drawPuffs(fx.puffs, clock(), 0.6)
	end,
})

-- Blink: a ring closes where it left, a ring opens where it lands, a dotted streak between (it can cross walls).
FX.register("blink", {
	life = 0.35,
	start = function(fx)
		FX.event({ k = "blinkdust", x = fx.x, y = fx.y, x2 = fx.x2, y2 = fx.y2 })
	end,
	draw = function(fx, age, f)
		local col = colOf(fx, VIOLET)

		circ("line", fx.x, fx.y, 16 * (1 - f), col, 1 - f, 2)

		if fx.x2 then
			circ("line", fx.x2, fx.y2, 6 + 14 * f, col, 1 - f, 2)

			if f < 0.6 then
				FX.line(fx.x, fx.y, fx.x2, fx.y2, col, 0.6 * (1 - f / 0.6), 1, { 2, 3 }, age * 60)
			end
		end
	end,
})

local function worldSound(name, x, y)
	pcall(G.sound.playWorld, G.sound, name, nil, x, y)
end

-- Block: a white ring around the player for as long as the window is open.
FX.register("block", {
	life = FX.env.BLOCK_WINDOW or 0.3,
	start = function(fx)
		worldSound("actor_bump_light", fx.x, fx.y)
	end,
	draw = function(fx, age, f)
		local p = actorFor(fx.n)

		if p and p.x then
			local r = FX.env.radiusOf(p) + 6

			circ("fill", p.x, p.y, r, WHITE, 0.18 * (1 - f))
			circ("line", p.x, p.y, r - 3 * f, colOf(fx, WHITE), 1 - f * 0.6, 2)
		end
	end,
})

-- A bullet stopped by a block: sparks back along it, and the sound of it glancing off.
FX.register("blocked", {
	life = 0.12,
	start = function(fx)
		worldSound("impact_ricochet", fx.x, fx.y)

		for _ = 1, 6 do
			local a = math.random() * math.pi * 2
			local v = 60 + math.random() * 90

			FX.spawn({ x = fx.x, y = fx.y, vx = math.cos(a) * v, vy = math.sin(a) * v, drag = 8, life = 0.18, s = 2, pal = PAL.gold })
		end
	end,
	draw = function(fx, age, f)
		circ("line", fx.x, fx.y, 3 + 8 * f, GOLD, 1 - f, 2)
	end,
})

-- Block ready again (only this player's screen sends it).
FX.register("recharge", {
	life = 0.25,
	start = function()
		pcall(G.sound.play, G.sound, "ammo_full")
	end,
	draw = function(fx, age, f)
		local p = actorFor(fx.n)

		if p and p.x then
			circ("line", p.x, p.y, FX.env.radiusOf(p) + 4 + 8 * f, WHITE, 0.8 * (1 - f), 1)
		end
	end,
})

-- Frost Slam: a pale ring out to its reach, ice flying off it.
FX.register("frost", {
	life = 0.3,
	start = function(fx)
		for _ = 1, 16 do
			local a = math.random() * math.pi * 2
			local v = (fx.s or 100) * (1 + math.random() * 2)

			FX.spawn({ x = fx.x, y = fx.y, vx = math.cos(a) * v, vy = math.sin(a) * v, drag = 8, life = 0.3 + math.random() * 0.2, s = 2, shrink = true, pal = PAL.ice })
		end
	end,
	draw = function(fx, age, f)
		local e = 1 - (1 - f) ^ 3
		local r = 12 + ((fx.s or 100) - 12) * e

		circ("fill", fx.x, fx.y, r, BLUE, 0.15 * (1 - f))
		circ("line", fx.x, fx.y, r, colOf(fx, WHITE), 1 - f, 1 + 2 * (1 - f))
	end,
})

-- Slowed by a block card: ice bursting off the target.
local CHILL = {
	life = 0.1,
	start = function(fx)
		for _ = 1, 8 do
			local a = math.random() * math.pi * 2
			local v = 30 + math.random() * 60

			FX.spawn({ x = fx.x, y = fx.y, vx = math.cos(a) * v, vy = math.sin(a) * v, drag = 6, life = 0.3, s = 2, shrink = true, pal = PAL.ice })
		end
	end,
	draw = function()
	end,
}

FX.register("chill", CHILL)
FX.register("chilla", CHILL)

-- Timed Detonation: a blinking dot until it goes, then a quick ring as far as it reaches.
-- A Timed Detonation bomb's fuse; one stuck on a player (fx.e) rides on them and burns longer.
FX.register("bomb", {
	life = 6, -- the longest fuse (several cards); draw stops at this bomb's own
	draw = function(fx, age)
		local life = FX.env.bombFuse and FX.env.bombFuse(fx) or (fx.e and 0.8 or 0.35)

		if age > life then
			return
		end

		local x, y = fx.x, fx.y
		local c = fx.e and FX.env.coop()
		local a = c and c.players.api.actorFor(fx.e)

		if a and a.x then
			x, y = a.x, a.y
		end

		circ("fill", x, y, 2 + 2 * age / life, age * 16 % 2 < 1 and RED or WHITE, 1)
	end,
})

FX.register("bombx", {
	life = 0.18,
	start = function(fx)
		worldSound("gas_grenade_explode", fx.x, fx.y)
	end,
	draw = function(fx, age, f)
		local r = 6 + ((fx.s or 80) - 6) * (1 - (1 - f) ^ 3)

		circ("fill", fx.x, fx.y, r, ORANGE, 0.25 * (1 - f))
		circ("line", fx.x, fx.y, r, WHITE, 1 - f, 1 + 2 * (1 - f))
	end,
})

-- Healing Field: a green disc filling up until it heals, then a flash.
FX.register("healfield", {
	life = FX.env.FIELD_DELAY or 10,
	draw = function(fx, age, f)
		local r = 55 * (fx.s or 1)

		circ("fill", fx.x, fx.y, r * f, GREEN, 0.18)
		circ("line", fx.x, fx.y, r, GREEN, 0.7, 1)
	end,
})

FX.register("healburst", {
	life = 0.3,
	start = function(fx)
		worldSound("interaction_bandage_use", fx.x, fx.y)
	end,
	draw = function(fx, age, f)
		circ("fill", fx.x, fx.y, fx.s or 55, GREEN, 0.4 * (1 - f))
	end,
})

-- Radar Shot: a ring out to its range and, for its wait, a dashed red line to whoever it found (as Smart Bounce's).
FX.register("radar", {
	life = 0.35,
	draw = function(fx, age, f)
		circ("line", fx.x, fx.y, 10 + ((fx.s or 240) - 10) * f, GREEN, 0.7 * (1 - f), 1)

		local a, b = actorFor(fx.n), actorFor(fx.to)

		if a and b and a.x and b.x and age <= (FX.env.RADAR_WAIT or 0.2) then
			FX.line(a.x, a.y, b.x, b.y, RED, 0.6, 1, { 3, 2 }, age * 60)
		end
	end,
})

FX.register("radarhit", {
	life = 0.25,
	draw = function(fx, age, f)
		FX.line(fx.x2, fx.y2, fx.x, fx.y, GREEN, 0.7 * (1 - f), 1)
		circ("line", fx.x, fx.y, 18 - 6 * f, GREEN, 1 - f, 1)
	end,
})

-- Mole: dirt coming off wherever it is now, while it's in there (nothing at the hole it went in by); a burst coming
-- out. Each grain one flat dirt colour (Tim 2026-11-14): mostly dark and mid brown, now and then a light one, rarely
-- grey stone. A one-colour palette, so it doesn't fade along a ramp.
local DIRT = {}

for _, h in ipairs({ "#4a3020", "#4a3020", "#5b3f2b", "#5b3f2b", "#6e4c33", "#6e4c33", "#8a6343", "#8a6343", "#b8875c", "#c99a6c", "#6b6b6b", "#808080" }) do
	DIRT[#DIRT + 1] = { FX.hex(h) }
end

local function dirtGrain()
	local r = math.random()

	if r < 0.06 then
		return DIRT[11 + math.random(0, 1)]
	elseif r < 0.22 then
		return DIRT[9 + math.random(0, 1)]
	end

	return DIRT[math.random(1, 8)]
end

local function moleDust(x, y, n, spread)
	for _ = 1, n do
		local a = math.random() * math.pi * 2
		local v = 15 + math.random() * spread

		FX.spawn({ x = x + math.cos(a) * 6, y = y + math.sin(a) * 6, vx = math.cos(a) * v, vy = math.sin(a) * v, drag = 4, life = 0.4 + math.random() * 0.4,
			s = math.random(2, 3), shrink = true, pal = dirtGrain() })
	end
end

FX.register("mole", {
	life = 120,
	draw = function(fx, age)
		local p = actorFor(fx.n)

		-- Its own screen's flag, or the copy's: over when they're out.
		if fx.over or not (p and p.rlMoleOn) then
			if age > 0.2 then
				fx.over = true
			end

			return
		end

		if age - (fx.dustAt or -1) < 0.035 then
			return
		end

		fx.dustAt = age
		moleDust(p.x, p.y, 4, 50)
	end,
})

FX.register("moleend", {
	life = 0.05,
	start = function(fx)
		moleDust(fx.x, fx.y, 18, 80)
	end,
	draw = function()
	end,
})

-- Fake Corpse: that player's own death, at their size, until the round ends. A dark body if it can't be had.
FX.register("fakecorpse", {
	ground = true,
	life = 3600,
	start = function(fx)
		worldSound("body_fall", fx.x, fx.y)

		-- Blood on the floor, the game's own, as under a real body. Local to each screen.
		pcall(function()
			for _ = 1, 3 do
				local o = G.objects.create("blood_splatter")

				o:setDepth(15)
				o:setType("death_1_blood")
				o:setPos(fx.x + math.random(-8, 8), fx.y + math.random(-8, 8))
				o:setOwner(actorFor(fx.n))
				o:assignID()
				o:onPlacedIntoMap()
			end
		end)
	end,
	draw = function(fx, age)
		if fx.gone then
			return
		end

		local art = FX.env.corpseArt and FX.env.corpseArt(fx.to, fx.n)
		local s = fx.s or 1

		if not art then
			circ("fill", fx.x, fx.y, 13 * s, { 0.2, 0.16, 0.14 }, 1)

			return
		end

		-- The fall as the game plays it, ending on the last frame.
		local fr = art.list[math.max(1, math.min(#art.list, math.floor(age * art.fps) + 1))]

		if art.sb and not fx.slot then
			fx.sb, fx.slot = art.sb, art.sb:allocateSlot()
			art.sb:increaseVisibility() -- a batch only draws while something says it's visible
			PVP.rlCorpses = PVP.rlCorpses or {}
			PVP.rlCorpses[#PVP.rlCorpses + 1] = fx
		end

		if fx.slot then
			-- Through the actors' batch: in the world, under the lights.
			fx.sb:setColor(255, 255, 255, 255)
			fx.sb:updateSprite(fx.slot, fr.quad, fx.x, fx.y, (fx.x2 or 0) + art.rot, s, s, fr.ox, fr.oy)
		else
			local g, k, cx, cy = FX.state()

			g.setColorRaw(1, 1, 1, 1)
			g.draw(art.img, fr.quad, (fx.x - cx) * k, (fx.y - cy) * k, (fx.x2 or 0) + art.rot, s * k, s * k, fr.ox, fr.oy)
		end
	end,
})

-- Slide: a thick dust trail behind you.
FX.register("slide", {
	ground = true,
	life = (FX.env.LUNGE_TIME or 0.2) + PUFF_LIFE + 0.05,
	start = function(fx)
		fx.puffs = {}

		for _ = 1, 4 do
			puff(fx.puffs, fx.x, fx.y, -(fx.x2 or 0) * 8, -(fx.y2 or 0) * 8, 5, fx.at)
		end
	end,
	draw = function(fx, age)
		local p = actorFor(fx.n)

		if p and p.x and age <= (FX.env.LUNGE_TIME or 0.2) then
			fx.stepT = fx.stepT or 0.015

			if age >= fx.stepT then
				fx.stepT = fx.stepT + 0.015

				for side = -1, 1, 2 do
					puff(fx.puffs, p.x - (fx.y2 or 0) * 7 * side, p.y + (fx.x2 or 0) * 7 * side, -(fx.x2 or 0) * 6, -(fx.y2 or 0) * 6, 5)
				end
			end
		end

		drawPuffs(fx.puffs, clock())
	end,
})

-- Body Swap: a violet line between the two spots, a ring at each.
FX.register("swap", {
	life = 0.3,
	start = function(fx)
		worldSound("flashlight_turnon", fx.x, fx.y)
	end,
	draw = function(fx, age, f)
		FX.line(fx.x, fx.y, fx.x2, fx.y2, VIOLET, 0.8 * (1 - f), 2)
		circ("line", fx.x, fx.y, 10 + 12 * f, VIOLET, 1 - f, 2)
		circ("line", fx.x2, fx.y2, 10 + 12 * f, VIOLET, 1 - f, 2)
	end,
})

-- Block Reload: the word.
FX.register("breload", {
	start = function(fx)
		pop(fx.n, "RELOADED", WHITE)
	end,
})

-- Iron Fist landing: a quick white ring on the victim.
FX.register("clang", {
	life = 0.12,
	draw = function(fx, age, f)
		circ("line", fx.x, fx.y, 6 + 10 * f, WHITE, 1 - f, 2)
	end,
})

-- Thief Hands: the thief gets the round.
FX.register("thief", {
	start = function(fx)
		pop(fx.n, "+1 ROUND", GOLD)
	end,
})

-- Combo: the chain size, each time it grows.
FX.register("combo", {
	start = function(fx)
		pop(fx.n, "EMPOWERED", ORANGE)
	end,
})

-- Last Breath: the word and the seconds left over the player, a red ring closing on them.
FX.register("breath", {
	life = function(fx)
		return fx.s or 2
	end,
	draw = function(fx, age, f)
		local p = actorFor(fx.n)

		if not (p and p.x and FX.env.up(p)) then
			return
		end

		local r = FX.env.radiusOf(p)
		local left = math.max(0, (fx.s or 2) - age)

		circ("line", p.x, p.y, r + 2 + 10 * (1 - f), RED, 0.5 + 0.5 * f, 2)
		text(string.format("LAST BREATH %.1f", left), p.x, headY(p), RED, 1)
	end,
})

-- Phoenix: "REVIVING" with the seconds left where the body fell, then "REVIVED!" and a ring at the respawn spot.
FX.register("phoenix", {
	life = function(fx)
		return fx.s or 2
	end,
	draw = function(fx, age, f)
		local left = math.max(0, (fx.s or 2) - age)

		circ("line", fx.x, fx.y, 6 + 14 * (1 - f), ORANGE, 0.6, 2)
		text(string.format("REVIVING %.1f", left), fx.x, fx.y - 25, ORANGE, 1)
	end,
})

FX.register("rise", {
	life = 0.35,
	start = function(fx)
		pop(fx.n, "REVIVED!", ORANGE, { x = fx.x, y = fx.y - 25 })
	end,
	draw = function(fx, age, f)
		circ("line", fx.x, fx.y, 10 + 25 * (1 - (1 - f) ^ 2), ORANGE, 1 - f, 3 - 2 * f)
	end,
})

-- Auras ---------------------------------------------------------------------------------------------------------
FX.aura(function(p, n, t)
	local env = FX.env

	if not env.up(p) then
		p.rlFxHp = nil

		return
	end

	local r = env.radiusOf(p)

	-- Last Stand: the body pulses red, faster the lower the health.
	local line = env.LAST_STAND * (p.maxHealth or 100)

	if env.count(n, "laststand") > 0 and (p.health or 0) < line then
		local s = math.max(0, math.min(1, (line - p.health) / line))
		local beat = (t * (1.2 + 1.8 * s)) % 1

		circ("fill", p.x, p.y, r * 0.95, RED, (0.12 + 0.18 * s) * (beat < 0.25 and 1 - beat * 2 or 0.5))
	end

	-- Your own block recharging: a ring filling around you.
	local bf = env.blockFrac and env.blockFrac(n)

	if bf then
		FX.ring(p.x, p.y, r + 5, WHITE, 0.55, 1, -math.pi / 2, -math.pi / 2 + bf * math.pi * 2)
	end

	-- Empowered (until the next shot, or COMBO_TIME): a pulsing orange aura and rising sparks.
	local co = env.comboOf and env.comboOf(n)

	if co and t - co.at < (env.COMBO_TIME or 2) then
		local beat = 0.5 + 0.5 * math.sin(t * 14)

		circ("fill", p.x, p.y, r * 1.1, ORANGE, 0.12 + 0.12 * beat)
		circ("line", p.x, p.y, r + 3 + 2 * beat, GOLD, 0.9, 2)

		if math.random() < 0.4 then
			local a = math.random() * math.pi * 2

			FX.spawn({ x = p.x + math.cos(a) * r, y = p.y + math.sin(a) * r, vx = 0, vy = -30, life = 0.4, s = 2, shrink = true, pal = PAL.fire })
		end
	end

	-- Brawler, while it's on: a thick orange ring.
	if env.brawling and env.brawling(n) then
		circ("line", p.x, p.y, r + 4, ORANGE, 0.85, 2)
	end

	-- Slowed: an icy tint and ring as strong as the slow, ice drifting off.
	local sl = env.slowOf and env.slowOf(n) or 0

	if sl > 0.02 then
		circ("fill", p.x, p.y, r * 1.05, BLUE, 0.35 * sl)
		circ("line", p.x, p.y, r + 2, BLUE, 0.4 + 0.5 * sl, 1 + sl)

		if math.random() < 0.25 * sl then
			local a = math.random() * math.pi * 2

			FX.spawn({ x = p.x + math.cos(a) * r, y = p.y + math.sin(a) * r, vx = 0, vy = -12, life = 0.5, s = 1, pal = PAL.ice })
		end
	end

	-- Tactical Reload: a thin blue ring while reloading (the damage cut is on).
	if env.count(n, "tactical") > 0 and p.weapon then
		local ok, rel = pcall(p.weapon.isReloading, p.weapon)

		if ok and rel then
			circ("line", p.x, p.y, r + 3, BLUE, 0.6, 1)
		end
	end

	-- Titan: the heal pop the other way, "-N" HP in red, every half second.
	local titan = env.count(n, "titan")

	if titan > 0 and t - (p.rlFxTitanT or 0) >= 0.5 then
		p.rlFxTitanT = t
		pop(n, "-%d", RED, { num = (p.maxHealth or 100) * 0.025 * titan * 0.5, life = 0.5 })
	end

	-- Any heal (Regeneration, Photosynthesis, Lifesteal, Leech Fist) pops "+N" in green, adding up while it shows.
	-- Only for players with a heal card (a round reset refills everyone), and not a revive (a jump of 35% or more).
	local hp = p.health or 0
	local was = p.rlFxHp
	local heals = env.count(n, "regen") + env.count(n, "photo") + env.count(n, "lifesteal") > 0

	p.rlFxHp = hp

	if heals and was and hp > was and hp - was < 0.35 * (p.maxHealth or 100) then
		p.rlFxHeal = (p.rlFxHeal or 0) + hp - was
	end

	-- What was healed, every half second (real HP).
	if (p.rlFxHeal or 0) >= 0.5 and t - (p.rlFxHealT or 0) >= 0.5 then
		p.rlFxHealT = t
		pop(n, "+%d", GREEN, { num = p.rlFxHeal, tag = "heal", life = 0.5 })
		p.rlFxHeal = 0
	end
end)

-- Bullets ---------------------------------------------------------------------------------------------------------
FX.bullet(function(b, t)
	local env = FX.env
	local a = math.rad(b.angle or 0)

	-- Smart Bounce: a blinking glint on the waiting bullet, a faint line to its target, solid once locked.
	local pz = b.rlPause

	if pz then
		if math.floor(t * 12) % 2 == 0 then
			FX.px(b.x - 1, b.y - 1, 2, WHITE, 1)
		end

		local tgt = pz.p

		if tgt then
			local aim = pz.cur and math.rad(pz.cur) or math.atan2(tgt.y - b.y, tgt.x - b.x)
			local d = math.sqrt(((pz.tx or tgt.x) - b.x) ^ 2 + ((pz.ty or tgt.y) - b.y) ^ 2)
			local ex, ey = b.x + math.cos(aim) * d, b.y + math.sin(aim) * d

			if pz.la then
				FX.line(b.x, b.y, ex, ey, RED, 0.5, 1)
				FX.line(ex - 3, ey, ex + 3, ey, RED, 0.8, 1)
				FX.line(ex, ey - 3, ex, ey + 3, RED, 0.8, 1)
			else
				FX.line(b.x, b.y, tgt.x, tgt.y, RED, 0.25, 1, { 3, 2 }, t * 60)
			end
		end
	end

	-- DRILL: a shower of sparks back out of the hole while inside (Tim 2026-11-07: a lot more, bigger): 3 every
	-- 0.015 s, 1-3 px, some white-hot, fanned back along the way it came.
	-- Breaking out (rlDrillOut: the wall is thin enough): the last DRILL_FADE s the sparks thin out to nothing, a tell
	-- that it's about to come through. A bullet that won't make it sparks fully to the end.
	if b.rlDrilling and t - (b.rlFxSparkT or 0) > 0.015 then
		b.rlFxSparkT = t

		local n = 3

		if b.rlDrillOut then
			local v = (b.speed or 0) * (b.speedMult or 1)
			local left = v > 0 and ((b.rlDrillLen or 0) - (b.rlDrillGone or 0)) / v or 1

			n = math.floor(3 * math.max(0, math.min(1, left / 0.3)) + math.random())
		end

		for _ = 1, n do
			local s = a + math.pi + (math.random() - 0.5) * 2.2
			local v = 70 + math.random() * 130
			local hot = math.random() < 0.3

			FX.spawn({ x = b.x, y = b.y, vx = math.cos(s) * v, vy = math.sin(s) * v, drag = 6, life = 0.2 + math.random() * 0.25,
				s = hot and 3 or math.random(1, 2), shrink = true, pal = hot and PAL.volt or PAL.fire })
		end
	end

	-- Homing: a small cone ahead of the bullet, red looking, green with someone in it (and a faint line to them).
	local tg = b.rlHomeSees and b.rlHomeTarget
	local owner = b.weapon and b.weapon.owner

	if not pz and owner and env.countOf(owner, "homing") > 0 then
		local col = b.rlHomeSees and GREEN or RED
		local spread = math.rad(env.HOME_CONE or 20)
		local len = 40
		local lx, ly = b.x + math.cos(a - spread) * len, b.y + math.sin(a - spread) * len
		local rx, ry = b.x + math.cos(a + spread) * len, b.y + math.sin(a + spread) * len

		-- Faint fan lines inside, a solid outline, and a ring on the bullet.
		for j = 1, 4 do
			local f = a - spread + spread * 2 * j / 5

			FX.line(b.x, b.y, b.x + math.cos(f) * len, b.y + math.sin(f) * len, col, 0.3, 1)
		end

		FX.line(b.x, b.y, lx, ly, col, 1, 2)
		FX.line(b.x, b.y, rx, ry, col, 1, 2)
		FX.line(lx, ly, rx, ry, col, 1, 2)
		circ("line", b.x, b.y, 5, col, 0.9, 1)

		if tg and tg.x then
			FX.line(b.x, b.y, tg.x, tg.y, GREEN, 0.3, 1, { 2, 3 }, t * 40)
		end
	end

	-- Tracers by gun (Tim 2026-11-23): the Sniper a long bright streak, the SMG and LMG a thin one.
	local gid = b.weapon and b.weapon.getID and b.weapon:getID()

	if gid == "rogue_sniper" then
		FX.line(b.x, b.y, b.x - math.cos(a) * 70, b.y - math.sin(a) * 70, WHITE_LINE, 0.55, 2)
		FX.line(b.x, b.y, b.x - math.cos(a) * 30, b.y - math.sin(a) * 30, GOLD, 0.9, 2)
	elseif gid == "rogue_smg" or gid == "rogue_lmg" then
		FX.line(b.x, b.y, b.x - math.cos(a) * 18, b.y - math.sin(a) * 18, GOLD, 0.45, 1)
	end

	-- Body Swap's bullet: a violet trail.
	if b.rlSwap then
		for j = 1, 5 do
			FX.px(b.x - math.cos(a) * j * 2, b.y - math.sin(a) * j * 2, 2, VIOLET, 1 - j * 0.15)
		end
	end

	-- Empower's shot: a glowing orange core, a long trail and embers shed behind it.
	if b.rlEmpower then
		circ("fill", b.x, b.y, 6 + math.sin(t * 40), ORANGE, 0.35)
		circ("line", b.x, b.y, 8, GOLD, 0.8, 1)

		for j = 1, 10 do
			FX.px(b.x - math.cos(a) * j * 2.5, b.y - math.sin(a) * j * 2.5, j < 4 and 3 or 2, j < 4 and GOLD or ORANGE, 1 - j * 0.09)
		end

		if math.random() < 0.5 then
			local s = a + math.pi + (math.random() - 0.5) * 1.2

			FX.spawn({ x = b.x, y = b.y, vx = math.cos(s) * 60, vy = math.sin(s) * 60, drag = 5, life = 0.3, s = 2, shrink = true, pal = PAL.fire })
		end
	end

	-- Big Bullets: a faint red ring as wide as what the bullet can hit.
	local owner2 = b.weapon and b.weapon.owner
	local big = b.rlBigN or (owner2 and env.countOf(owner2, "big") or 0)

	if big > 0 then
		circ("line", b.x, b.y, (env.BIG_REACH or 10) * big, RED, 0.3, 1)
	end

	-- Cold Bullets: a pale trail.
	if b.weapon and b.weapon.owner and env.countOf(b.weapon.owner, "slow") > 0 then
		for j = 1, 3 do
			FX.px(b.x - math.cos(a) * j * 2, b.y - math.sin(a) * j * 2, 1, BLUE, 0.9 - j * 0.2)
		end
	end

	-- A blocked bullet: a short gold trail.
	if b.rlParriedBy then
		for j = 1, 4 do
			FX.px(b.x - math.cos(a) * j * 2, b.y - math.sin(a) * j * 2, 1, FX.ramp(PAL.gold, 1 - j * 0.2), 1 - j * 0.2)
		end
	end
end)

return true
