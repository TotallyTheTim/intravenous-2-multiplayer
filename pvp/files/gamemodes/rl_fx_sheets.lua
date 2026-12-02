-- Roguelike effects from the pixelfx atlas (fx/atlas.png + fx/atlas.lua, made by iv2-fx/pack_iv2.py). Loaded after
-- rl_fx.lua (the drawing helpers, clock and event plumbing); every Roguelike effect plays from the atlas.
-- Lines whose length and angle change every frame (Smart Bounce laser, Homing lock line, Blink
-- streak) are still drawn live, in the same palettes.

local FX = PVP.rlFxLib
local PAL, WHITE = FX.PAL, FX.WHITE
local S = PVP.S
local L = S.G.love

local dir = rawget(S.G, "MOD_DIRECTORY") -- only set while the game loads mods: keep it for later

local function modPaths(file)
	return { "mods/pvp/files/" .. file, dir and (tostring(dir):gsub("[/\\]+$", "") .. "/files/" .. file) or nil }
end

local function readFile(path)
	if path:match("^%a:") or path:match("^/") then
		local f = S.G.io.open(path, "rb")

		if not f then
			return nil
		end

		local data = f:read("*a")

		f:close()

		return data
	end

	return L.filesystem.read(path)
end

-- The frame table: the mod's own require, else the file read directly.
local okA, ATLAS = pcall(require, "fx/atlas")

if not (okA and type(ATLAS) == "table" and ATLAS.fx) then
	ATLAS = nil

	for _, path in ipairs(modPaths("fx/atlas.lua")) do
		local src = readFile(path)
		local fn = src and loadstring(src, "fx/atlas")
		local ok, res = pcall(fn or error)

		if ok and type(res) == "table" and res.fx then
			ATLAS = res

			break
		end
	end
end

if not ATLAS then
	print("pvp: effects atlas missing, no Roguelike effects")
	PVP.rlFxAtlasErr = "atlas.lua"

	return false
end

-- The image loads on first use (at mod load the graphics side may not be ready yet), retried once a second.
local img, imgTry = nil, -10

local function image()
	if img or FX.env.now() - imgTry < 1 then
		return img
	end

	imgTry = FX.env.now()

	for _, path in ipairs(modPaths("fx/atlas.png")) do
		local ok, res = pcall(function()
			local data = assert(readFile(path))

			return L.graphics.newImage(L.image.newImageData(L.filesystem.newFileData(data, "atlas.png")))
		end)

		if ok and res then
			img = res
			img:setFilter("nearest", "nearest")
			PVP.rlFxAtlasErr = nil

			return img
		end

		PVP.rlFxAtlasErr = "image: " .. tostring(res)
	end
end

local quads = {}

local function quad(key, i)
	local d = ATLAS.fx[key]

	if not d then
		return nil
	end

	local q = quads[key]

	if not q then
		q = {}
		quads[key] = q

		for j = 1, d.n do
			q[j] = L.graphics.newQuad(d.f[j * 2 - 1], d.f[j * 2], d.w, d.h, ATLAS.W, ATLAS.H)
		end
	end

	return q[i], d
end

FX.atlas = ATLAS

-- Frame index for `key` at `age` seconds: loops wrap, one-shots return nil once played out (or hold the last frame).
local function frameAt(key, age, hold)
	local d = ATLAS.fx[key]

	if not d or age < 0 then
		return nil
	end

	local i = math.floor(age * d.fps) + 1

	if d.loop then
		return (i - 1) % d.n + 1
	elseif i > d.n then
		return hold and d.n or nil
	end

	return i
end

-- Draw frame i of `key` centred at world (x, y), rotated rot radians, scaled s, tinted { r, g, b, a }.
local function blit(key, i, x, y, rot, s, tint)
	local q, d = quad(key, i)
	local im = q and image()

	if not im then
		return false
	end

	local g, k, camX, camY = FX.state()

	if tint then
		g.setColorRaw(tint[1], tint[2], tint[3], tint[4] or 1)
	else
		g.setColorRaw(1, 1, 1, 1)
	end

	g.draw(im, q, (math.floor(x) - camX) * k, (math.floor(y) - camY) * k, rot or 0, k * (s or 1), k * (s or 1), d.px, d.py)

	return true
end

FX.blit = blit

local ECHO_TINT = { 0.55, 1, 1, 0.75 }

local function tintOf(fx)
	return fx and fx.e and ECHO_TINT or nil
end

local function bodyScale(p)
	return p and math.max(1, FX.env.radiusOf(p) / 15) or 1
end

local function actorFor(n)
	local c = FX.env.coop()

	return n and c and c.players.api.actorFor(n)
end

-- Plays: sheets started by code (dash steps, blood drops, heal motes...), each { key, x, y, at, rot, s, tint, follow }.
local plays = {}

local function play(key, x, y, o)
	if not ATLAS.fx[key] then
		return
	end

	o = o or {}
	o.key, o.x, o.y, o.at = key, x, y, FX.clock or FX.env.now()
	plays[#plays + 1] = o

	while #plays > 160 do
		table.remove(plays, 1)
	end
end

FX.play = play

local GROUND = { ["dash-step"] = true, ["blood-drop"] = true }

local function drawPlays(t, ground)
	for i = #plays, 1, -1 do
		local o = plays[i]
		local f = frameAt(o.key, t - o.at, false)

		if not f then
			if not ground then
				table.remove(plays, i)
			end
		elseif (GROUND[o.key] or false) ~= ground then
			-- the other pass draws it
		else
			local x, y = o.x, o.y

			if o.follow then
				x, y = o.follow.x + (o.ox or 0), o.follow.y + (o.oy or 0)
			end

			blit(o.key, f, x, y, o.rot, o.s, o.tint)
		end
	end
end

-- Sheet-backed one-shots. life = the sheet's length (or the event's own duration).
local function oneShot(kind, key, extra)
	local d = ATLAS.fx[key]

	if not d then
		return
	end

	FX.register(kind, {
		life = function(fx)
			return extra and extra.life and extra.life(fx) or d.n / d.fps
		end,
		start = extra and extra.start,
		draw = function(fx, age, f)
			if extra and extra.draw then
				return extra.draw(fx, age, f)
			end

			local i = frameAt(key, age, false)

			if i then
				blit(key, i, fx.x, fx.y, extra and extra.rot and extra.rot(fx) or 0, fx.sc, tintOf(fx))
			end
		end,
	})
end

local function dirOf(fx)
	local dx, dy = fx.x2 or 1, fx.y2 or 0

	return math.atan2(dy, dx)
end

-- Explode: own screen shakes when inside the blast.
oneShot("shock", "explode", {
	start = function(fx)
		local c = FX.env.coop()
		local me = c and c.players[1]

		if me and (fx.n == c.net.session.myId() or ((me.x - (fx.x or 0)) ^ 2 + (me.y - (fx.y or 0)) ^ 2 <= (fx.s or 110) ^ 2)) then
			FX.shake(3, 0.25)
		end
	end,
})
oneShot("implode", "implode")
oneShot("parry", "parry")
oneShot("echo", "echo")
oneShot("clang", "clang")
oneShot("poof", "poof")

-- Blink: out at the start, in at the end, a dotted violet streak between (it can cross walls).
if ATLAS.fx["blink-in"] then
	FX.register("blink", {
		life = 0.6,
		draw = function(fx, age, f)
			local tint = tintOf(fx)
			local io = frameAt("blink-out", age)
			local ii = frameAt("blink-in", age)

			if io then
				blit("blink-out", io, fx.x, fx.y, 0, 1, tint)
			end

			if ii and fx.x2 then
				blit("blink-in", ii, fx.x2, fx.y2, 0, 1, tint)
			end

			if fx.x2 and f < 0.5 then
				local col = FX.ramp(FX.palOf(fx, PAL.arcane), 0.8 - f)

				FX.line(fx.x, fx.y, fx.x2, fx.y2, col, 0.7 * (1 - f * 2), 1, { 2, 3 }, age * 60)
			end
		end,
	})
end

-- Slam: at the wall contact, rotated so the sheet's wall (8 px to its right) lines up with it.
oneShot("slam", "slam", {
	draw = function(fx, age)
		local i = frameAt("slam", age)

		if i then
			local cx, cy = fx.x2 or fx.x, fx.y2 or fx.y
			local a = math.atan2(cy - fx.y, cx - fx.x)

			blit("slam", i, cx - math.cos(a) * 8, cy - math.sin(a) * 8, a, 1, tintOf(fx))
		end
	end,
})

-- Knockback: one of 8 sheets by how far the push throws (units), rotated along the push, plus footstep dust behind
-- the body while it slides (level 3 and up).
local KB_STEPS = { 4, 9, 16, 26, 40, 60, 95 } -- push distance where each next level starts

if ATLAS.fx["kb@1"] then
	local function kbLevel(s)
		local lv = 1

		for i, d in ipairs(KB_STEPS) do
			if (s or 0) >= d then
				lv = i + 1
			end
		end

		return lv
	end

	FX.register("kb", {
		life = function(fx)
			local d = ATLAS.fx["kb@" .. kbLevel(fx.s)]

			return d.n / d.fps
		end,
		draw = function(fx, age)
			local lv = kbLevel(fx.s)
			local key = "kb@" .. lv
			local i = frameAt(key, age)
			local a = dirOf(fx)

			if i then
				blit(key, i, fx.x, fx.y, a, 1, tintOf(fx))
			end

			local p = lv >= 3 and actorFor(fx.n)

			if p and age < 0.08 + 0.03 * lv then
				fx.stepT = fx.stepT or 0.03

				if age >= fx.stepT then
					fx.side = -(fx.side or 1)
					fx.stepT = fx.stepT + 0.035

					local nx, ny = -math.sin(a), math.cos(a)

					play("dash-step", p.x + nx * 5 * fx.side, p.y + ny * 5 * fx.side, { rot = a })
				end
			end
		end,
	})
end

-- A bullet hit: the sheet's hit point is the body's left edge, travel along +x: rotate to shooter -> victim.
oneShot("hit", "hit", {
	draw = function(fx, age)
		local i = frameAt("hit", age)

		if i then
			local a = math.atan2((fx.y or 0) - (fx.y2 or fx.y or 0), (fx.x or 0) - (fx.x2 or (fx.x or 0) - 1))

			blit("hit", i, fx.x, fx.y, a, 1)
		end
	end,
})

-- Dash: a footstep puff every 0.04 s alternating feet behind the player, wind streaks while it lasts.
if ATLAS.fx["dash-step"] then
	FX.register("dash", {
		life = (FX.env.LUNGE_TIME or 0.15) + 0.05,
		draw = function(fx, age)
			local p = actorFor(fx.n)

			if not p then
				return
			end

			local a = dirOf(fx)
			local tint = tintOf(fx)
			local wi = frameAt("dash-wind", age)

			if wi then
				local lt = FX.env.LUNGE_TIME or 0.15
				local e = math.min(1, age / 0.05, math.max(0, (lt + 0.05 - age) / 0.08))
				local tw = tint and { tint[1], tint[2], tint[3], (tint[4] or 1) * e } or { 1, 1, 1, e }

				blit("dash-wind", wi, p.x, p.y, a, bodyScale(p) * (0.85 + 0.15 * e), tw)
			end

			fx.stepT = fx.stepT or 0

			if age >= fx.stepT then
				fx.side = -(fx.side or 1)
				fx.stepT = fx.stepT + 0.04

				local nx, ny = -math.sin(a), math.cos(a)

				play("dash-step", p.x + nx * 5 * fx.side, p.y + ny * 5 * fx.side, { rot = a, tint = tint })
			end
		end,
	})
end

-- Lifesteal / Leech orbs and the Thief round fly from the victim to the attacker (code moves the sprite).
local function flyer(kind, key, count, arrive)
	if not ATLAS.fx[key] then
		return
	end

	FX.register(kind, {
		life = 0.85,
		draw = function(fx, age, f)
			local p = actorFor(fx.n)
			local tx, ty = p and p.x or fx.x2 or fx.x, p and p.y or fx.y2 or fx.y
			local i = frameAt(key, age)

			for j = 1, count do
				local spread = (j - (count + 1) / 2) * 0.6
				local hold = 0.15 + j * 0.03
				local u = math.max(0, math.min(1, (age - hold) / 0.4))
				local e = u * u * (3 - 2 * u)
				-- pop out a little to the side first, then whip home along a curve
				local dx, dy = tx - fx.x, ty - fx.y
				local len = math.sqrt(dx * dx + dy * dy) + 0.001
				local nx, ny = -dy / len, dx / len
				local popx = fx.x + nx * spread * 10 * math.min(1, age / 0.12)
				local popy = fx.y + ny * spread * 10 * math.min(1, age / 0.12)
				local bend = math.sin(e * math.pi) * spread * 18
				local x = popx + (tx - popx) * e + nx * bend
				local y = popy + (ty - popy) * e + ny * bend

				if u < 1 and i then
					blit(key, i, x, y, math.atan2(ty - y, tx - x), 1)
				end
			end

			if age >= 0.55 + count * 0.03 and not fx.arrived and p then
				fx.arrived = true

				if arrive then
					play(arrive, 0, 0, { follow = p })
				end
			end
		end,
	})
end

flyer("steal", "orb", 2, "heal-flash")
flyer("leech", "orb", 5, "heal-flash")
flyer("thief", "brass", 1, "plus-one")

-- Countdowns: the frame follows progress, not time.
local function progress(kind, key, follow)
	local d = ATLAS.fx[key]

	if not d then
		return
	end

	FX.register(kind, {
		life = function(fx)
			return fx.s or 2
		end,
		draw = function(fx, age, f)
			local p = follow and actorFor(fx.n)

			if follow and not (p and FX.env.up(p)) then
				return
			end

			local i = math.max(1, math.min(d.n, math.floor(f * d.n) + 1))

			blit(key, i, p and p.x or fx.x, p and p.y or fx.y, 0, bodyScale(p))
		end,
	})
end

progress("breath", "breath", true)
progress("phoenix", "phoenix-wait", false)

if ATLAS.fx["phoenix-rise"] then
	FX.register("rise", {
		life = ATLAS.fx["phoenix-rise"].n / ATLAS.fx["phoenix-rise"].fps,
		draw = function(fx, age)
			local p = actorFor(fx.n)
			local i = frameAt("phoenix-rise", age)

			if i then
				blit("phoenix-rise", i, p and p.x or fx.x, p and p.y or fx.y, 0, bodyScale(p))
			end
		end,
	})
end

-- Dust on the floor goes under the players.
for _, kind in ipairs({ "kb", "poof" }) do
	if FX.kinds[kind] then
		FX.kinds[kind].ground = true
	end
end

-- Auras ---------------------------------------------------------------------------------------------------------
-- The sheet parts replace every live aura and bullet effect.
FX.auras, FX.bullets = {}, {}

-- States (auras, bullet loops) fade and grow in over FADE and fade out the same way instead of popping. obj keeps
-- the state per name; the last key drawn keeps playing while it fades out.
local FADE = 0.18

local function fader(obj, name, on, key)
	obj.rlFxF = obj.rlFxF or {}

	local st = obj.rlFxF[name] or { a = 0 }

	obj.rlFxF[name] = st

	if on then
		st.key = key
	end

	st.a = math.max(0, math.min(1, st.a + (on and 1 or -1) * FX.dt / FADE))

	return st.a, st.key
end

local function stateBlit(obj, name, on, key, x, y, rot, sc, t)
	local a, k2 = fader(obj, name, on, key)

	if a <= 0 or not k2 then
		return
	end

	local e = a * a * (3 - 2 * a)

	blit(k2, frameAt(k2, t) or 1, x, y, rot or 0, (sc or 1) * (0.8 + 0.2 * e), { 1, 1, 1, e })
end

FX.stateBlit = stateBlit

FX.aura(function(p, n, t)
	local env = FX.env
	local alive = env.up(p)
	local sc = bodyScale(p)

	-- Last Stand: heartbeat rim by how far under the line, blood drops at a rate by the same.
	local line = env.LAST_STAND * (p.maxHealth or 100)
	local ls = alive and env.count(n, "laststand") > 0 and (p.health or 0) < line
	local s = ls and math.max(0, math.min(1, (line - p.health) / line)) or 0

	stateBlit(p, "laststand", ls, "laststand-aura@" .. (s < 0.34 and 1 or s < 0.67 and 2 or 3), p.x, p.y, 0, sc, t)

	if ls then
		p.rlFxDropT = (p.rlFxDropT or 0) - FX.dt

		if p.rlFxDropT <= 0 then
			p.rlFxDropT = 1 / (1 + 5 * s)
			play("blood-drop", p.x, p.y, { rot = math.random() * math.pi * 2, s = sc })
		end
	end

	stateBlit(p, "ironfist", alive and env.count(n, "ironfist") > 0 and not p.weapon, "ironfist-aura", p.x, p.y, 0, sc, t)

	local reloading = false

	if alive and env.count(n, "tactical") > 0 and p.weapon then
		local ok, rel = pcall(p.weapon.isReloading, p.weapon)

		reloading = ok and rel and true or false
	end

	stateBlit(p, "tactical", reloading, "tactical-aura", p.x, p.y, 0, sc, t)

	-- Combo: flames by chain size, the number slams in when it grows and holds while the chain lasts.
	local cb = alive and env.count(n, "combo") > 0 and PVP.rlComboOf[n]
	local chain = cb and env.now() - cb.at <= env.COMBO_TIME

	stateBlit(p, "combo", chain, chain and ("combo-aura@" .. (cb.s <= 1 and 1 or cb.s <= 3 and 2 or 3)), p.x, p.y, 0, sc, t)

	if chain and cb.s >= 2 then
		local nk = "combo-num@" .. math.min(5, cb.s)

		if not p.rlFxCombo or p.rlFxCombo.s ~= cb.s then
			p.rlFxCombo = { s = cb.s, at = t }
		end

		local i = frameAt(nk, t - p.rlFxCombo.at, true)

		if i then
			blit(nk, i, p.x, p.y, 0, 1)
		end
	else
		p.rlFxCombo = nil
	end

	if not alive then
		return
	end

	-- Regeneration / Photosynthesis: motes while health goes up.
	local hp = p.health or 0

	if p.rlFxHp and hp > p.rlFxHp + 0.01 then
		p.rlFxHealT = t
	end

	p.rlFxHp = hp

	if p.rlFxHealT and t - p.rlFxHealT < 0.3 then
		local r = env.radiusOf(p)

		if env.count(n, "regen") > 0 then
			p.rlFxPlusT = (p.rlFxPlusT or 0) - FX.dt

			if p.rlFxPlusT <= 0 then
				p.rlFxPlusT = 0.22
				local a = math.random() * math.pi * 2

				play("regen-plus", p.x + math.cos(a) * r * 0.8, p.y + math.sin(a) * r * 0.8)
			end
		end

		local light = env.count(n, "photo") > 0 and env.light(p) or 0
		local part = math.max(0, math.min(1, (light - 0.2) / 0.6))

		if part > 0 then
			p.rlFxLeafT = (p.rlFxLeafT or 0) - FX.dt

			if p.rlFxLeafT <= 0 then
				p.rlFxLeafT = 0.35 - 0.25 * part
				local a = math.random() * math.pi * 2

				play("photo-mote", p.x + math.cos(a) * r, p.y + math.sin(a) * r)
			end
		end
	end
end)

-- Bullets ---------------------------------------------------------------------------------------------------------
FX.bullet(function(b, t)
	local env = FX.env
	local owner = b.weapon and b.weapon.owner
	local a = math.rad(b.angle or 0)

	-- Smart Bounce: glint on the stuck bullet, a laser to the aim point, the lock-on marker once locked.
	local pz = b.rlPause

	if pz then
		b.rlFxPaused = true

		local tgt = pz.p

		if tgt then
			local aim = pz.cur and math.rad(pz.cur) or math.atan2(tgt.y - b.y, tgt.x - b.x)
			local d = math.sqrt(((pz.tx or tgt.x) - b.x) ^ 2 + ((pz.ty or tgt.y) - b.y) ^ 2)
			local ex, ey = b.x + math.cos(aim) * d, b.y + math.sin(aim) * d

			if pz.la then
				FX.line(b.x, b.y, ex, ey, FX.PAL.blood[5], 0.9, 1)
				FX.line(b.x, b.y, ex, ey, FX.PAL.blood[7], 0.35, 1, { 1, 3 }, t * 120)
				pz.fxLockAt = pz.fxLockAt or t

				local age = t - pz.fxLockAt
				local i = frameAt("lockon", age, false)
				local d0 = ATLAS.fx.lockon

				if not i and d0 then
					-- hold on the loop-friendly tail (0.15..0.5 s)
					local first = math.floor(0.15 * d0.fps) + 1
					i = first + math.floor((age - 0.15) * d0.fps) % math.max(1, d0.n - first + 1)
				end

				blit("lockon", i or 1, ex, ey, 0, 1)
			elseif math.floor(t * 30) % 3 ~= 0 then
				FX.line(b.x, b.y, tgt.x, tgt.y, FX.PAL.blood[4], 0.45, 1, { 3, 2 }, t * 60)
			end
		end
	elseif b.rlFxPaused then
		b.rlFxPaused = nil
		play("smart-kick", b.x, b.y, { rot = a })
	end

	stateBlit(b, "glint", pz ~= nil, "smart-glint", b.x, b.y, 0, 1, t)

	-- DRILL: sparks back out of the wall while inside, a puff on the way out.
	if b.rlDrilling then
		b.rlFxDrill = true
		blit("drill", frameAt("drill", t) or 1, b.x, b.y, a, 1)
	elseif b.rlFxDrill then
		b.rlFxDrill = nil
		play("drill-out", b.x, b.y, { rot = a })
	end

	-- Homing: the scanner ahead; once it sees someone, a faint green line to them.
	local homing = owner and env.countOf(owner, "homing") > 0 and not pz

	-- Homing: a big cone ahead (drawn, not a sheet, as before the sheets): red while it searches, green once it has
	-- someone, shrinking onto them and holding. Grows in when the bullet is fired, eases between the two states.
	local hs = b.rlFxHome

	if not hs then
		hs = { open = 0, lock = 0 }
		b.rlFxHome = hs
	end

	local dt = FX.dt
	hs.open = math.max(0, math.min(1, hs.open + (homing and 1 or -1) * dt / 0.15))
	hs.lock = math.max(0, math.min(1, hs.lock + ((homing and b.rlHomeSees) and 1 or -1) * dt / 0.18))

	if hs.open > 0 then
		local g, k, camX, camY = FX.state()
		local e = hs.open * hs.open * (3 - 2 * hs.open)
		local l = hs.lock * hs.lock * (3 - 2 * hs.lock)
		local tg = b.rlHomeTarget
		local tdist = tg and tg.x and math.sqrt((tg.x - b.x) ^ 2 + (tg.y - b.y) ^ 2) or 90
		-- searching: the full cone, 90 long; locked: narrows and pulls in to the target's distance
		local cone = math.rad(env.HOME_CONE or 15) * (1 - 0.6 * l)
		local len = (90 + (math.min(90, tdist) - 90) * l) * e
		local red, green = FX.PAL.blood, FX.PAL.matrix
		local function col(i)
			return l > 0.5 and green[i] or red[i]
		end

		-- a faint fill, light rather than paint
		local sx, sy = (b.x - camX) * k, (b.y - camY) * k
		local pts = { sx, sy }

		for i = 0, 10 do
			local an = a - cone + 2 * cone * i / 10

			pts[#pts + 1] = sx + math.cos(an) * len * k
			pts[#pts + 1] = sy + math.sin(an) * len * k
		end

		local fr, fg, fb = 0.95 + (0.25 - 0.95) * l, 0.2 + (0.85 - 0.2) * l, 0.2 + (0.3 - 0.2) * l

		g.setColorRaw(fr, fg, fb, (0.07 + 0.05 * l) * e)
		g.polygon("fill", pts)

		-- pixel edges and the front arc: bright near the bullet, dimmer out along the edges
		for _, side in ipairs({ -1, 1 }) do
			local an = a + side * cone

			FX.line(b.x, b.y, b.x + math.cos(an) * len, b.y + math.sin(an) * len, col(5), 0.55 * e, 1, { 3, 2 }, -t * 40)
		end

		FX.ring(b.x, b.y, len, col(6), 0.85 * e, 1, a - cone, a + cone)

		if l < 0.5 then
			-- scanning: a bright dot sweeping side to side along the front arc, with a short fading trail
			for j = 0, 3 do
				local ph = math.sin((t - j * 0.025) * 7)
				local an = a + ph * cone

				FX.px(b.x + math.cos(an) * len - 0.5, b.y + math.sin(an) * len - 0.5, j == 0 and 2 or 1, j == 0 and FX.WHITE or col(6), (1 - j * 0.25) * e)
			end
		else
			-- locked: ticks either side of the target point, pulsing
			local pulse = 0.6 + 0.4 * math.sin(t * 14)
			local ex, ey = b.x + math.cos(a) * len, b.y + math.sin(a) * len
			local nx, ny = -math.sin(a), math.cos(a)

			for _, side in ipairs({ -1, 1 }) do
				FX.line(ex + nx * side * 3, ey + ny * side * 3, ex + nx * side * 6, ey + ny * side * 6, col(7), pulse * e, 1)
			end

			FX.px(ex - 1, ey - 1, 2, FX.WHITE, pulse * e)

			if tg and tg.x then
				FX.line(b.x, b.y, tg.x, tg.y, green[6], 0.25 * l, 1, { 2, 3 }, t * 40)
			end
		end

		g.setColorRaw(1, 1, 1, 1)
	end

	-- A parried bullet: a short gold trail.
	if b.rlParriedBy then
		for j = 1, 4 do
			FX.px(b.x - math.cos(a) * j * 2, b.y - math.sin(a) * j * 2, 1, FX.ramp(FX.PAL.gold, 1 - j * 0.2), 1 - j * 0.2)
		end
	end
end)

FX.groundHooks[#FX.groundHooks + 1] = function(t)
	drawPlays(t, true)
end

-- The plays draw last, over everything else this frame.
FX.aura(function(p)
	local c = FX.env.coop()

	if c and p == c.players.api.all()[1] then
		drawPlays(FX.clock or FX.env.now(), false)
	end
end)

return true
