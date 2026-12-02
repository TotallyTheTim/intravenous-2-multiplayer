-- Roguelike effects: a small pixel-art effects layer drawn in world space after the frame (over the lit scene, so
-- effects stay bright in the dark). Everything snaps to the world pixel grid (1 world unit = 1 art pixel, drawn at
-- the camera's scale), so it matches the game's own sprites instead of reading as smooth vector shapes.
--
-- Pieces:
--   FX.kinds[k]   one-shot effects, started by an event (roguelike.lua's addFx / sendFx: { k, x, y, x2, y2, s, n, e }).
--                 { life = seconds or function(fx), start = function(fx) (optional), draw = function(fx, age, f) }
--                 f = age / life (0..1). fx.e = 1 for an Echo repeat (draw it in FX.ECHO colours).
--   FX.auras      per-player effects drawn every frame for every player: function(p, n, t) (in registration order).
--   FX.bullets    per-bullet effects for Rogue bullets in flight: function(b, t).
--   FX.parts      pixel particles: FX.spawn{ x, y, vx, vy, drag, gx, gy, life, s, pal, add, a, shrink }.
--   FX.shake(strength, seconds): camera shake on this screen (the game's own camera recoil).
--
-- Size rule (Tim): effects stay within about 1.5x the body's width; layer them over and under the body instead of
-- making them wide. A normal body is 15 units in radius (FX.radiusOf(p) for the real size).

local FX = {}

PVP.rlFxLib = FX
FX.kinds = {}
FX.auras = {}
FX.bullets = {}
FX.parts = {}
FX.live = {} -- started one-shots
FX.MAX_PARTS = 700

local function hex(h)
	h = h:gsub("#", "")

	return { tonumber(h:sub(1, 2), 16) / 255, tonumber(h:sub(3, 4), 16) / 255, tonumber(h:sub(5, 6), 16) / 255 }
end

FX.hex = hex

local function pal(list)
	local out = {}

	for i, h in ipairs(list) do
		out[i] = hex(h)
	end

	return out
end

-- Palettes (dark to bright), the pixelfx ramps.
FX.PAL = {
	fire = pal({ "#1f0b10", "#4a1118", "#8c1d1c", "#cc3a1a", "#f2701f", "#ffae35", "#ffe27a", "#fff8d6" }),
	ember = pal({ "#1a0a0e", "#3d1012", "#701a14", "#a8301a", "#e0561e", "#ff8a2a", "#ffc46a" }),
	smoke = pal({ "#0e0c12", "#1d1a22", "#2e2a35", "#433e4b", "#5c5664", "#7b7484", "#a39cab" }),
	dust = pal({ "#1c1610", "#33281c", "#4f3f2c", "#6e5a40", "#927a58", "#b89f78", "#dcc8a2" }),
	ice = pal({ "#0c1430", "#162c5c", "#1f4f94", "#2f7fcc", "#58b4ec", "#9bdcff", "#d8f4ff", "#ffffff" }),
	electric = pal({ "#0a0f2e", "#172a78", "#2550d0", "#3f8cff", "#7cc8ff", "#c8f0ff", "#ffffff" }),
	volt = pal({ "#24160a", "#5e3a0c", "#a8680f", "#e8a218", "#ffd23c", "#fff08a", "#ffffff" }),
	holy = pal({ "#2a1c08", "#5a3e10", "#9a6c18", "#d8a428", "#ffd84a", "#fff09a", "#fffbe6", "#ffffff" }),
	heal = pal({ "#08201a", "#0f3f2c", "#17663e", "#24924e", "#3ec466", "#7ee88a", "#c8ffc4", "#ffffff" }),
	arcane = pal({ "#140a26", "#2b1252", "#481c88", "#6b2cc0", "#9a48ec", "#c684ff", "#ecc8ff", "#ffffff" }),
	shadow = pal({ "#050308", "#0f0a18", "#1c1230", "#2c1a4a", "#432468", "#5e3290", "#8048b8", "#a970e0" }),
	blood = pal({ "#14040a", "#3a0a14", "#6a101c", "#a01824", "#d42a30", "#ff5a50", "#ff9a8a" }),
	stone = pal({ "#0e0e12", "#1c1c24", "#2c2c38", "#42424f", "#5c5c6b", "#7d7d8c", "#a4a4b2", "#d0d0da" }),
	gold = pal({ "#1e1206", "#4a2c08", "#86520c", "#c48412", "#f0b424", "#ffe066", "#fff6c4", "#ffffff" }),
	leaf = pal({ "#0c1a0e", "#163418", "#225224", "#357530", "#4f9a3a", "#7cc048", "#b4e070", "#e4ffb0" }),
	metal = pal({ "#0c0e14", "#1c2230", "#2e3648", "#4a5468", "#6e7a90", "#9aa6ba", "#d0d8e6", "#ffffff" }),
	bone = pal({ "#1a1814", "#3a352c", "#5e5648", "#8a806c", "#b8ad96", "#e4dcc8", "#fffaf0" }),
	cyber = pal({ "#041418", "#08303a", "#0c5260", "#108088", "#18b4b0", "#4ce8d8", "#b4fff0", "#ffffff" }),
	matrix = pal({ "#020a04", "#05200c", "#0a3c16", "#106624", "#1a9a34", "#3cd650", "#a4ffa8", "#e8ffe8" }),
}

FX.ECHO = FX.PAL.cyber -- Echo repeats are drawn in this ramp instead of their own
FX.WHITE = { 1, 1, 1 }

-- Colour f (0 = darkest, 1 = brightest) of a ramp, in hard steps (no smooth gradients).
function FX.ramp(p, f)
	f = math.max(0, math.min(1, f or 1))

	return p[math.max(1, math.min(#p, math.floor(f * (#p - 1) + 0.5) + 1))]
end

-- The palette an effect should use: its own, or the Echo one for a repeat.
function FX.palOf(fx, own)
	return fx and fx.e and FX.ECHO or own
end

-- Deterministic per-effect randomness (looks the same on every screen and every frame): FX.rand(seed, i) in 0..1.
function FX.rand(seed, i)
	local x = math.sin((seed or 0) * 12.9898 + (i or 0) * 78.233) * 43758.5453

	return x - math.floor(x)
end

-- Per-frame state, set by FX.draw.
local g, k, camX, camY = nil, 1, 0, 0

function FX.state()
	return g, k, camX, camY
end

-- One world-pixel square (s world pixels wide) at world (x, y). a: alpha.
function FX.px(x, y, s, col, a)
	s = s or 1
	g.setColorRaw(col[1], col[2], col[3], a or 1)
	g.rectangle("fill", (math.floor(x) - camX) * k, (math.floor(y) - camY) * k, s * k, s * k)
end

local px = FX.px

-- A pixel ring (or arc from a0 to a1, radians) of radius r around (x, y).
function FX.ring(x, y, r, col, a, s, a0, a1)
	s = s or 1
	a0, a1 = a0 or 0, a1 or math.pi * 2

	if r <= 0 then
		return
	end

	local n = math.max(6, math.floor((a1 - a0) * r / s))

	for i = 0, n do
		local an = a0 + (a1 - a0) * i / n

		px(x + math.cos(an) * r - s / 2, y + math.sin(an) * r - s / 2, s, col, a)
	end
end

-- A pixel line; dash = { on, off } in pixels for a dashed one (phase shifts it along).
function FX.line(x1, y1, x2, y2, col, a, s, dash, phase)
	s = s or 1

	local dx, dy = x2 - x1, y2 - y1
	local len = math.sqrt(dx * dx + dy * dy)
	local n = math.max(1, math.floor(len / s))

	for i = 0, n do
		local d = i * s

		if not dash or ((d + (phase or 0)) % (dash[1] + dash[2])) < dash[1] then
			px(x1 + dx * i / n - s / 2, y1 + dy * i / n - s / 2, s, col, a)
		end
	end
end

-- A filled pixel disc (coarse, s-pixel cells).
function FX.disc(x, y, r, col, a, s)
	s = s or 2

	for oy = -r, r, s do
		local w = math.sqrt(math.max(0, r * r - oy * oy))

		for ox = -w, w, s do
			px(x + ox, y + oy, s, col, a)
		end
	end
end

-- Soft additive glow (not pixel-snapped on purpose: light, not paint). Keep a low (0.1..0.4).
function FX.glow(x, y, r, col, a)
	g.setBlendMode("add")
	g.setColorRaw(col[1], col[2], col[3], a or 0.25)
	g.circle("fill", (x - camX) * k, (y - camY) * k, r * k, 24)
	g.setColorRaw(col[1], col[2], col[3], (a or 0.25) * 0.6)
	g.circle("fill", (x - camX) * k, (y - camY) * k, r * 0.55 * k, 20)
	g.setBlendMode("alpha")
end

-- Pixel text-free glyphs: a list of strings, "#" = pixel, drawn centred at (x, y).
function FX.glyph(rows, x, y, col, a, s)
	s = s or 1

	local h, w = #rows, #rows[1]

	for r = 1, h do
		local row = rows[r]

		for cc = 1, #row do
			if row:sub(cc, cc) == "#" then
				px(x + (cc - 1 - w / 2) * s, y + (r - 1 - h / 2) * s, s, col, a)
			end
		end
	end
end

-- Particles -----------------------------------------------------------------------------------------------------

-- p: { x, y, vx, vy, drag (per second, 0..), gx, gy (accel), life, s (size), pal, add (glow), a, shrink, hue (0..1
-- start brightness in the ramp, cools to 0) }
function FX.spawn(p)
	if #FX.parts >= FX.MAX_PARTS then
		table.remove(FX.parts, 1)
	end

	p.age = 0
	p.vx, p.vy = p.vx or 0, p.vy or 0
	p.life = p.life or 0.5
	p.s = p.s or 1
	p.pal = p.pal or FX.PAL.dust
	FX.parts[#FX.parts + 1] = p

	return p
end

local function drawParts(dt)
	local list = FX.parts

	for i = #list, 1, -1 do
		local p = list[i]

		p.age = p.age + dt

		if p.age >= p.life then
			table.remove(list, i)
		else
			local drag = math.max(0, 1 - (p.drag or 0) * dt)

			p.vx, p.vy = (p.vx + (p.gx or 0) * dt) * drag, (p.vy + (p.gy or 0) * dt) * drag
			p.x, p.y = p.x + p.vx * dt, p.y + p.vy * dt

			local f = p.age / p.life
			local col = FX.ramp(p.pal, (p.hue or 1) * (1 - f * 0.8))
			local s = p.shrink and math.max(1, math.floor(p.s * (1 - f) + 0.5)) or p.s
			local a = (p.a or 1) * (f > 0.7 and (1 - f) / 0.3 or 1)

			if p.add then
				g.setBlendMode("add")
			end

			px(p.x - s / 2, p.y - s / 2, s, col, a)

			if p.add then
				g.setBlendMode("alpha")
			end
		end
	end
end

-- Camera shake: a few small kicks of the game's own camera recoil, 30 a second, alternating direction and dying
-- off. strength = the first kick in screen px (an explosion is about 3; a gun shot's own recoil is 0.25).
local shake = { s = 0, untilT = 0, next = 0, a = 0 }

function FX.shake(strength, seconds)
	local now = FX.env.now()

	shake.s = math.min(4, math.max(now < shake.untilT and shake.s or 0, strength or 2))
	shake.untilT = math.max(shake.untilT, now + (seconds or 0.25))
	shake.len = seconds or 0.25
end

local function shakeTick(t)
	local cam = camera
	local real = FX.env.now()

	if not (cam and cam.addRecoil) or real >= shake.untilT or shake.s <= 0 or real < shake.next then
		return
	end

	shake.next = real + 1 / 30
	shake.a = shake.a + math.pi + (math.random() - 0.5) * 1.2

	local m = shake.s * (shake.untilT - real) / (shake.len or 0.25)

	pcall(cam.addRecoil, cam, math.cos(shake.a) * m, math.sin(shake.a) * m)
end

-- Registration ----------------------------------------------------------------------------------------------------

function FX.register(kind, def)
	FX.kinds[kind] = def
end

function FX.aura(fn)
	FX.auras[#FX.auras + 1] = fn
end

function FX.bullet(fn)
	FX.bullets[#FX.bullets + 1] = fn
end

-- A one-shot started (every screen calls this for every effect event, its own and others').
function FX.event(fx)
	local def = FX.kinds[fx.k]

	if not def then
		return
	end

	fx.at = FX.clock or FX.env.now() -- the effects clock (tests can slow it down: PVP.rlFxSlow)
	fx.seed = fx.seed or math.floor((fx.x or 0) * 7 + (fx.y or 0) * 13 + fx.at * 1000) % 100000

	if def.start then
		local ok, err = pcall(def.start, fx)

		if not ok then
			FX.err("start " .. fx.k, err)
		end
	end

	if def.draw then
		FX.live[#FX.live + 1] = fx

		while #FX.live > 60 do
			table.remove(FX.live, 1)
		end
	end
end

function FX.err(what, err)
	FX.errs = FX.errs or {}

	if not FX.errs[what] then
		FX.errs[what] = true

		local c = FX.env.coop()

		if c then
			c.log.info("pvp fx " .. what .. " failed: " .. tostring(err))
		end
	end
end

local lastT
local drawGround -- defined below with the ground layer

-- Everything, once a frame (roguelike.lua's mode.draw, world space after the frame).
function FX.draw(c, gfx, scale)
	local env = FX.env
	local real = env.now()
	local dt = lastT and math.max(0, math.min(0.1, real - lastT)) or 0

	lastT = real
	-- Effects run on their own clock: PVP.rlFxSlow (tests) slows every effect down for screenshots.
	dt = PVP.rlFxStep or dt * (PVP.rlFxSlow or 1) -- rlFxStep: a fixed step a frame (tests record frame by frame)
	FX.clock = (FX.clock or real) + dt

	local t = FX.clock
	g, k = gfx, scale
	camX, camY = camera.x, camera.y
	FX.view = { camX, camY, k } -- the camera as it was drawn this frame (tests crop recordings with it)
	FX.t, FX.dt = t, dt

	g.setBlendMode("alpha")
	shakeTick(t)

	for _, p in ipairs(c.players.api.all()) do
		local n = env.netOf(p)

		for i, fn in ipairs(FX.auras) do
			local ok, err = pcall(fn, p, n, t)

			if not ok then
				FX.err("aura " .. i, err)
			end
		end
	end

	for b in pairs(env.bullets() or {}) do
		if b.active then
			for i, fn in ipairs(FX.bullets) do
				local ok, err = pcall(fn, b, t)

				if not ok then
					FX.err("bullet " .. i, err)
				end
			end
		end
	end

	local okG, errG = pcall(drawGround, c, t)

	if not okG then
		g.setStencilTest()
		FX.err("ground", errG)
	end

	for i = #FX.live, 1, -1 do
		local fx = FX.live[i]
		local def = FX.kinds[fx.k]
		local life = def and (type(def.life) == "function" and def.life(fx) or def.life) or 0.6
		local age = t - fx.at

		if not def or age > life then
			table.remove(FX.live, i)
		elseif def.ground then
			-- drawn under the players by drawGround; def.over draws the part that goes over them (here)
			if def.over then
				local ok, err = pcall(def.over, fx, age, age / life)

				if not ok then
					FX.err("over " .. fx.k, err)
				end
			end
		else
			local ok, err = pcall(def.draw, fx, age, age / life)

			if not ok then
				FX.err("draw " .. fx.k, err)
				table.remove(FX.live, i)
			end
		end
	end

	drawParts(dt)
	g.setBlendMode("alpha")
end

-- The ground layer (knockback dust, footstep puffs, blood): drawn in this pass but cut out where the players' bodies
-- are (a stencil of their circles), so it reads as under them while staying as bright as the rest.
-- Kinds with `ground = true` draw here, plus FX.groundHooks (the sheet plays marked ground).
FX.groundHooks = {}

drawGround = function(c, t)
	local players = c.players.api.all()

	g.stencil(function()
		for _, p in ipairs(players) do
			if FX.env.up(p) then
				g.circle("fill", (p.x - camX) * k, (p.y - camY) * k, FX.env.radiusOf(p) * 0.92 * k, 24)
			end
		end
	end, "replace", 1)
	g.setStencilTest("equal", 0)

	for _, fx in ipairs(FX.live) do
		local def = FX.kinds[fx.k]

		if def and def.ground then
			local life = type(def.life) == "function" and def.life(fx) or def.life or 0.6
			local age = t - fx.at

			if age <= life then
				local okD, err = pcall(def.draw, fx, age, age / life)

				if not okD then
					FX.err("ground " .. fx.k, err)
				end
			end
		end
	end

	for i, fn in ipairs(FX.groundHooks) do
		local okH, err = pcall(fn, t)

		if not okH then
			FX.err("ground hook " .. i, err)
		end
	end

	g.setStencilTest()
	g.setColorRaw(1, 1, 1, 1)
end

-- Card rarity shine (picker and Tab): screen space, called by the card drawing.

function FX.cardShine(gfx, x, y, w, h, tier, t)
	local set = gfx.setColorRaw or gfx.setColor
	local per = 2 * (w + h)

	-- A point on the border, d pixels clockwise from the top-left corner.
	local function edge(d)
		d = d % per

		if d < w then
			return x + d, y
		elseif d < w + h then
			return x + w, y + d - w
		elseif d < 2 * w + h then
			return x + w - (d - w - h), y + h
		end

		return x, y + h - (d - 2 * w - h)
	end

	if tier == "r" then
		-- Faint blue shimmer: a short run of pixels crawling along the border.
		local head = (t * 60) % per

		for i = 0, 14 do
			local ex, ey = edge(head - i * 2)

			set(0.55, 0.8, 1, 0.45 * (1 - i / 15))
			gfx.rectangle("fill", math.floor(ex) - 1, math.floor(ey) - 1, 2, 2)
		end
	elseif tier == "l" then
		local gold = FX.PAL.gold
		local u = (t % 2.5) / 2.5

		-- Diagonal shine band sweeping across in the first 0.8 s of each 2.5 s.
		if u < 0.32 then
			local band = (u / 0.32) * (w + h) - h
			local bw = math.max(4, math.floor(w * 0.08))

			gfx.setBlendMode("add")

			for row = 0, h - 1, 2 do
				local bx = x + band + (h - row) * 0.5
				local x0, x1 = math.max(x, bx), math.min(x + w, bx + bw)

				if x1 > x0 then
					set(gold[7][1], gold[7][2], gold[7][3], 0.22)
					gfx.rectangle("fill", math.floor(x0), y + row, math.floor(x1 - x0), 2)
				end
			end

			gfx.setBlendMode("alpha")
		end

		-- Three twinkle stars popping on the border, each on its own phase and spot.
		for i = 1, 3 do
			local cyc = math.floor(t / 1.1 + i * 0.37)
			local ph = (t / 1.1 + i * 0.37) % 1

			if ph < 0.45 then
				local ex, ey = edge(FX.rand(cyc, i) * per)
				local s = ph < 0.15 and 1 or ph < 0.3 and 3 or 2
				local c = gold[ph < 0.3 and 7 or 6]

				ex, ey = math.floor(ex), math.floor(ey)
				set(c[1], c[2], c[3], 0.95)
				gfx.rectangle("fill", ex - 1, ey - s - 1, 2, s * 2 + 2)
				gfx.rectangle("fill", ex - s - 1, ey - 1, s * 2 + 2, 2)
				set(1, 1, 1, 1)
				gfx.rectangle("fill", ex - 1, ey - 1, 2, 2)
			end
		end
	end

	set(1, 1, 1, 1)
	gfx.setBlendMode("alpha")
end

return FX
