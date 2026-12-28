-- The player's gear as the HUD: blood bag (health), the gun's own magazine (ammo), a suit gauge (mask filter).
-- Art: make_hud_art.py, one prerendered frame per state.
local M = {}
local G, g, floor, min, max, ceil, sin = nil, nil, math.floor, math.min, math.max, math.ceil, math.sin
local SUB = 6 -- in-between frames per round pushed in, as in make_hud_art.py
local STEPS, MW, MH, AH, AC, CW = 40, 118, 126, 56, 30, 180
-- geo start, written by make_hud_art.py
local GEO = {
	pistol = { cap = 15, L = 27, h = 9, mL = 31, top = 31, xB = 65, xE = 103, yc = 26, w = 62 },
	heavy = { cap = 7, L = 35, h = 12, mL = 33, top = 22, xB = 75, xE = 121, yc = 16, w = 70 },
	stick = { cap = 32, L = 18, h = 6, mL = 18, top = 11, xB = 43, xE = 72, yc = 8, w = 45 },
	mp5 = { cap = 30, L = 19, h = 6, mL = 18, top = 12, xB = 44, xE = 74, yc = 9, w = 72 },
	stanag = { cap = 30, L = 38, h = 6, mL = 18, top = 12, xB = 63, xE = 112, yc = 9, w = 79 },
	ak = { cap = 30, L = 31, h = 6, mL = 18, top = 5, xB = 56, xE = 98, yc = 2, w = 97 },
	ak545 = { cap = 30, L = 34, h = 6, mL = 18, top = 10, xB = 59, xE = 104, yc = 7, w = 84 },
	slim = { cap = 10, L = 27, h = 9, mL = 35, top = 14, xB = 69, xE = 107, yc = 9, w = 63 },
	box = { cap = 20, L = 40, h = 8, mL = 18, top = 14, xB = 65, xE = 116, yc = 10, w = 76 },
	dmr = { cap = 10, L = 51, h = 9, mL = 18, top = 54, xB = 76, xE = 138, yc = 49, w = 164 },
	saiga = { cap = 5, L = 38, h = 15, mL = 18, top = 28, xB = 63, xE = 112, yc = 20, w = 76 },
	bolt = { cap = 4, L = 54, h = 9, mL = 18, top = 72, xB = 79, xE = 144, yc = 67, w = 170 },
	tube = { cap = 0, L = 30, h = 12, mL = 18, top = 0, xB = 52, xE = 96, yc = 70, w = 122 },
	single = { cap = 0, L = 30, h = 15, mL = 18, top = 0, xB = 52, xE = 96, yc = 96, w = 122 },
}
-- geo end
local MAXSIZE = { barrels = 2, single = 1 }
local KIND = { deagle = "heavy", sw457s = "heavy", vp9 = "slim", mk4 = "slim", mini_uzi = "stick", mac10 = "stick", ump40 = "stick", mp7 = "stick",
	mp5 = "mp5", scorpionevo3 = "mp5", ar15 = "stanag", famas = "stanag", ak47 = "ak", ak107 = "ak545", an94 = "ak545", asval = "box", hk417 = "dmr", saiga12k = "saiga", r700 = "bolt",
	sawn_off_shotgun = "barrels", flare_gun = "single", tazer = "single", tranqrifle = "single", multilauncher = "single",
	-- Workshop: Kraken Imports, blackTIE's Extended Arsenal
	m21 = "dmr", svd = "dmr", patriot = "stanag", thompson = "stick", tecnine = "stick", walter_pp = "slim", ak74 = "ak545", aks74u = "ak545", yc9 = "slim",
	g3 = "dmr", hk33 = "stanag", omen = "dmr", sr3 = "box", vityaz = "mp5", vr82 = "saiga", kimber = "heavy", dl_car = "heavy",
	pistol_reload_weapon_base = "pistol", tube_reload_weapon_base = "tube" }
local DRUMS = { "drum_magazine", "betac_mag" }
local NODRUM = { dmr = true, bolt = true, heavy = true } -- too low on the screen for a drum under it
local img, quads = {}, {}
local health, kick, lastHealth = nil, 0, nil
local A = { drop = 1, x = 100, cases = {}, recoil = 0, flash = 0, load = 1, back = 0 } -- the gun on show and where its parts are

function M.init(ctx)
	G = ctx.G
	g = G.love.graphics
	M.path = ctx.path
	for _, n in ipairs({ "bag", "air", "digits", "ticket", "meters", "lungs" }) do M.image(n) end
	for _, n in ipairs({ "drum", "flash", "barrel3", "barrel4", "barrel5", "barrel6", "barrel7", "barrel8", "forend", "dbl_barrels", "dbl_action", "dbl_shell", "tube3", "tube4", "tube5", "tube6", "tube7", "tube8" }) do M.image(n) end
	for k, G in pairs(GEO) do
		M.image("act_" .. k)
		if G.cap > 0 then M.image("mag_" .. k) end
	end -- now: mod files can't be opened once the game has started
end

function M.image(n)
	if not img[n] then
		img[n] = g.newImage(M.path("hud/" .. n .. ".png"))
		img[n]:setFilter("nearest", "nearest")
	end
	return img[n]
end

local function cell(n, i, w, h, x, y, u, r)
	local im = M.image(n)
	local key = n .. i
	if not quads[key] then quads[key] = g.newQuad((i % 8) * w, floor(i / 8) * h, w, h, im:getDimensions()) end
	g.draw(im, quads[key], floor(x), floor(y), r or 0, u, u)
end

local function number(str, x, y, u)
	local im = M.image("digits")
	for ch in tostring(str):gmatch("%d") do
		local key = "d" .. ch
		if not quads[key] then quads[key] = g.newQuad(ch * 6, 0, 6, 7, im:getDimensions()) end
		g.draw(im, quads[key], floor(x), floor(y), 0, u, u)
		x = x + 6 * u
	end
end

-- a gun from another mod gets the magazine of the gun it is based on, else one that fits its size
function M.kind(w)
	local size = w.magSize or 0
	if size <= 0 or w.ammoDisplayClass ~= "HUDAmmoDisplay" or w.usingSpecial then return end -- gadgets keep the game's panel
	local c = w
	for _ = 1, 6 do
		local k = c and KIND[c.id]
		if k and size <= (MAXSIZE[k] or 999) then return k end
		if not c or c.baseClass == c then break end
		c = c.baseClass
	end
	return size == 1 and "single" or size == 2 and "barrels" or size <= 8 and "heavy" or size <= 20 and "pistol" or "stanag"
end

local function drum(w, kind)
	if NODRUM[kind] or GEO[kind].cap == 0 then return end
	if w.id == "patriot" then return true end
	for _, id in ipairs(DRUMS) do if w:isModActive(id) then return true end end
end

function M.frame(mag, size, cap) -- never looks empty with a round left, never full with one gone
	if mag >= size then return min(size, cap) end
	if mag <= 0 then return 0 end
	if size <= cap then return mag end -- every round it can hold is drawn: show the real count
	return max(min(mag, 3), min(cap - 1, floor(mag / size * cap + 0.5))) -- the last three are always exact
end

---------------------------------------------------------------- the gun: only what holds and fires the round
local function ease(t) t = max(0, min(1, t)) return t * t * (3 - 2 * t) end
local function piece(n, x, y, w, h, px, py, r)
	local key = n .. x .. "_" .. y .. "_" .. w -- the bolt is cut to length
	local im = M.image(n)
	if not quads[key] then quads[key] = g.newQuad(x, y, w, h, im:getDimensions()) end
	local u = A.u
	if r then g.draw(im, quads[key], A.ox + px * u, A.oy + py * u, r, u, u, w / 2, h / 2)
	else g.draw(im, quads[key], A.ox + floor(px + 0.5) * u, A.oy + floor(py + 0.5) * u, 0, u, u) end
end

-- the same, turned around a point: the barrel of a break-open gun and what sits in it
local function hinged(n, x, y, w, h, px, py, r, hx, hy)
	local key = n .. x .. "_" .. y .. "_" .. w
	local im = M.image(n)
	if not quads[key] then quads[key] = g.newQuad(x, y, w, h, im:getDimensions()) end
	g.draw(im, quads[key], A.ox + hx * A.u, A.oy + hy * A.u, r, A.u, A.u, hx - px, hy - py)
end

local function fade(k) g.setColor(255, 255, 255, A.alpha * max(0, min(1, k))) end

local function eject(n, qx, qy, w, h, x, y)
	if #A.cases > 14 then table.remove(A.cases, 1) end
	A.cases[#A.cases + 1] = { n, qx, qy, w, h, x = x, y = y, vx = -25 - 45 * math.random(), vy = -110 - 50 * math.random(), r = 0, vr = -7 - 9 * math.random(), t = 0 }
end

local function manual(w)
	local id = w:getFiremodeID()
	return id == "pumpaction" or id == "boltaction"
end

-- part: 0 live round, 1 empty case, 2 the bullet alone. px, py: where its base sits on the bore line
local function round(kind, part, px, py, r)
	local G = GEO[kind]
	local w, hh = G.L + 2, G.h + 2
	if r then piece("act_" .. kind, part * 60, AH * 2, w, hh, px + G.L / 2, py, r)
	else piece("act_" .. kind, part * 60, AH * 2, w, hh, px - 1, py - floor(G.h / 2) - 1) end
end

-- barrel, bolt and the round between them. back: 0 closed .. 1 all the way back. from: where the next round comes from
local function action(kind, back, chambered, feeding, fx, fy, a)
	local G = GEO[kind]
	local y = G.yc - AC
	local travel = floor((G.xB - G.mL + 2) * back + 0.5)
	piece("act_" .. kind, 0, 0, CW, AH, 0, y)
	if feeding then -- pushed out of the magazine, nose up the ramp, into the chamber
		local t = 1 - back
		local rise = ease(t * 1.5)
		fade(a or 1)
		round(kind, 0, fx + (G.xB - fx) * t, fy + (G.yc - fy) * rise, -0.22 * math.sin(math.pi * min(1, t * 1.25)))
		fade(1)
	elseif chambered then round(kind, chambered == "spent" and 1 or 0, G.xB - travel, G.yc) end
	piece("act_" .. kind, 2 + travel, AH, CW - 2 - travel, AH, 2, y) -- the rear of the bolt disappears into the receiver
	if A.flash > 0 then
		local xe = G.xE + (kind == "tube" and A.barrel or 0)
		piece("flash", A.flash > 0.5 and 0 or 30, 0, 30, 28, xe, G.yc - 14)
		if kind ~= "tube" then round(kind, 2, xe - G.L + 60 * (1 - A.flash), G.yc) end
	end
end

local function throw(kind) -- the empty case leaves through the port on top
	local G = GEO[kind]
	A.spent = false
	eject("act_" .. kind, 60, AH * 2, G.L + 2, G.h + 2, G.mL + G.L / 2, G.yc - 2)
end

-- one shot or one release: advances A.t and returns how far back the bolt is, what is in the chamber, how far the next round is up
local function cycle(w, kind, dt, mag, holdOpen)
	local k = A.t
	if k then
		if A.block then -- pump and bolt guns: in step with the time the game blocks the next shot
			k = w.weaponBlock > 0 and not w.reloading and max(k, (1 - w.weaponBlock / A.block - 0.22) / 0.62) or 1
		else k = k + dt / A.dur end
		A.t = k
		if k >= 0.4 and A.spent then
			throw(kind)
		end
		if k >= 1 then A.t, A.block, k = nil, nil, nil end
	end
	if not k then
		if mag > 0 then return 0, "live" end
		return holdOpen and 1 or 0, A.spent and "spent" or nil
	end
	if k <= 0 then return 0, A.spent and "spent" or "live" end
	if k < 0.4 then return ease(k / 0.4), A.spent and "spent" or nil end
	if mag <= 0 then return holdOpen and 1 or 1 - ease((k - 0.5) / 0.5) end
	return 1 - ease((k - 0.48) / 0.52), nil, true
end

local function width(w, kind)
	if kind == "barrels" then return 86 end
	if kind == "tube" then return GEO.tube.xB + max(3, min(8, w.magSize)) * (GEO.tube.L + 1) + 46 end
	return GEO[kind].cap > 0 and drum(w, kind) and max(GEO[kind].w, GEO[kind].mL + 64) or GEO[kind].w
end

local function drawGun(w, kind, p, dt)
	local size, mag = w.magSize, w.mag or 0
	local prev = A.mag or mag
	A.mag = mag
	A.recoil, A.flash, A.load = max(0, A.recoil - dt * 9), max(0, A.flash - dt * 14), min(1, A.load + dt / (A.loadT or 0.2))
	local rl = w.reloading and (w.fullReloadTimeStart or 0) > 0 and 1 - max(0, min(1, (w.fullReloadTime or 0) / w.fullReloadTimeStart)) or w.reloading and 0.5 or nil
	if mag < prev and not w.reloading and kind ~= "barrels" then
		if A.spent then throw(kind) end -- faster than the bolt can be shown: the last case goes out anyway
		A.hand = nil
		A.recoil, A.flash, A.spent, A.t = 1, 1, true, kind ~= "single" and 0 or nil
		A.block = manual(w) and max(0.05, w.weaponBlock or 0) or nil
		A.dur = max(0.07, min(0.17, (w.shotDelay or 0.1) * 0.95))
	elseif mag > prev then
		local slot = w.reloading and w.reloadState ~= nil and max(0.12, w.reloadTime or 0.3) -- the game counts a round when the hand starts on it
		if slot then A.load, A.loadT = 0, slot * 0.85 end
		if prev == 0 and kind ~= "single" and kind ~= "barrels" and not (slot and kind == "bolt") then -- the first one goes straight into the chamber
			A.t, A.dur, A.block, A.spent, A.load, A.hand = slot and 0.4 or 0.5, slot or 0.2, nil, false, 1, slot
		end
	end
	A.ox = A.ox - floor(A.recoil * 3) * A.u
	local reserve = p:getAmmo(w.ammoType) or 0

	if kind == "barrels" then
		local open = rl and ease(rl / 0.18) * (1 - ease((rl - 0.84) / 0.16)) or 0
		local by, ay = MH - 62 - 40 - open * 12 - A.recoil * 5, MH - 62 + open * 3
		if mag < prev and not w.reloading then A.recoil, A.flash = 1, 1 end
		if rl and rl > 0.25 and not A.dumped then
			A.dumped = true
			for i = 1, 2 do if i <= 2 - mag then eject("dbl_shell", 34, 0, 34, 34, 22 + (i - 1) * 42, by + 24) end end
		elseif not rl then A.dumped = false end
		local fresh = min(2, mag + reserve)
		piece("dbl_barrels", 0, 0, 86, 48, 0, by)
		for i = 1, 2 do -- the left barrel fires first
			local live, x, y = i > 2 - mag, 5 + (i - 1) * 42, by + 7
			if rl and rl > 0.25 and not live then
				local k = ease((rl - (i == 1 and 0.45 or 0.6)) / 0.15)
				if k > 0 and 3 - i <= fresh then -- thumbed in from below
					fade(k * 2)
					piece("dbl_shell", 0, 0, 34, 34, x + (1 - k) * -14, y + (1 - k) * 34)
					fade(1)
				end
			else piece("dbl_shell", live and 0 or 34, 0, 34, 34, x, y) end
			if A.flash > 0 and i == 2 - mag then
				g.setColor(255, 190, 90, 200 * A.flash)
				g.circle("line", A.ox + (x + 17) * A.u, A.oy + (y + 17) * A.u, (17 + 6 * (1 - A.flash)) * A.u)
				g.setColor(255, 255, 255, A.alpha)
			end
		end
		piece("dbl_action", 0, 0, 86, 62, 0, ay)
		return
	end

	local G = GEO[kind]
	if kind == "single" then
		-- breaks open like the real ones: the barrel tips down, the burnt hull is pulled, a new one slides in, it snaps shut
		if mag > 0 then A.spent = false end
		local tip, part, out, a = 0, mag > 0 and 0 or A.spent and 1 or nil, 0, 1
		if rl and mag <= 0 then
			tip = 0.42 * ease(rl / 0.16) * (1 - ease((rl - 0.86) / 0.1))
			if A.spent then out = 30 * ease((rl - 0.2) / 0.14) end
			if rl > 0.42 then part, out, a = 0, 34 * (1 - ease((rl - 0.52) / 0.2)), (rl - 0.42) / 0.12 end
		end
		local hx, hy, split = G.xB + 8, G.yc + floor(G.h / 2) + 5, G.xB - 5
		piece("act_single", 0, 0, split, AH, 0, G.yc - AC)
		hinged("act_single", split, 0, CW - split, AH, split, G.yc - AC, tip, hx, hy)
		piece("act_single", 2, AH, CW - 2, AH, 2, G.yc - AC)
		if out >= 30 and A.spent and rl then
			A.spent, part = false, nil
			eject("act_single", 60, AH * 2, G.L + 2, G.h + 2, G.xB - 16, G.yc - 16)
		end
		if part then
			fade(a)
			hinged("act_single", part * 60, AH * 2, G.L + 2, G.h + 2, G.xB - 1 - out, G.yc - floor(G.h / 2) - 1, tip, hx, hy)
			fade(1)
		end
		if A.flash > 0 then piece("flash", A.flash > 0.5 and 0 or 30, 0, 30, 28, G.xE, G.yc - 14) end
		if mag < prev and not w.reloading and w.id == "flare_gun" then A.star = 0 end
		if A.star then -- only the burning star leaves; the hull stays in the barrel
			A.star = A.star + dt / 0.55
			local k = A.star
			if k >= 1 then A.star = nil else
				for i = 5, 0, -1 do
					local t = max(0, k - i * 0.035)
					local sx, sy = A.ox + (G.xE + 6 + 190 * t) * A.u, A.oy + (G.yc - 60 * t + 34 * t * t) * A.u
					g.setColor(255, 70 + 20 * (5 - i), 40, A.alpha * (1 - k) * (0.18 + 0.1 * (5 - i)))
					g.circle("fill", sx, sy, (7 - i) * A.u)
				end
				local sx, sy = A.ox + (G.xE + 6 + 190 * k) * A.u, A.oy + (G.yc - 60 * k + 34 * k * k) * A.u
				g.setColor(255, 240, 200, A.alpha * (1 - k * k))
				g.circle("fill", sx, sy, 3 * A.u)
				fade(1)
			end
		end
		return
	end

	if kind == "tube" then
		local cap, S = max(3, min(8, size)), G.L + 1
		local yt = G.yc + floor(G.h / 2) + 7
		A.barrel = cap * S + 22 - (G.xE - G.xB) + 2
		local pump = w:getFiremodeID() == "pumpaction"
		local back, chambered, feeding = cycle(w, kind, dt, mag, not pump and not (w.reloading and mag > 0))
		local fits = function(n) return size <= 8 and max(0, min(cap, n)) or M.frame(max(0, n), size - ((w.chamberAmount or 0) == 0 and 1 or 0), cap) end
		local yr, n = yt + 4 + G.h / 2, max(0, mag - 1)
		local push, mover, ma, my = 0, nil, 1, 0 -- how far the stack is pushed in, by the round at its rear
		if A.t and A.t < 0.4 and mag > 0 then push, mover = 1 - ease(A.t / 0.4), true -- the spring sends the next one out onto the lifter
		elseif A.load < 1 and n > 0 and w.reloading then -- thumbed in: fades in under the port, comes up, shoves the rest forward
			push, mover, ma, my = ease((A.load - 0.4) / 0.6), true, A.load / 0.25, 15 * (1 - ease((A.load - 0.1) / 0.3))
		end
		local shown = fits(n)
		if A.t and A.t < 0.4 then shown = fits(mag) end
		local f = shown * SUB
		if mover and shown > 0 then f = min((shown - 1) * SUB + floor(push * SUB), shown * SUB - 1) end
		piece("barrel" .. cap, 0, 0, cap * S + 22, G.h + 10, G.xB + 2, G.yc - G.h / 2 - 5)
		piece("tube" .. cap, 0, f * (G.h + 10), cap * S + 18, G.h + 10, G.xB, yt)
		if mover and shown > 0 then
			fade(ma)
			round(kind, 0, G.xB + 3 + (floor(push * SUB) / SUB - 1) * S, yr + my)
			fade(1)
		end
		if pump then -- the pump and its bar travel with the bolt
			local x = G.xB + cap * S - 52 - back * 30
			g.setColor(98, 100, 94, A.alpha)
			g.rectangle("fill", A.ox + (G.mL - 8) * A.u, A.oy + floor(yt + G.h + 10) * A.u, max(0, floor(x - G.mL + 10)) * A.u, 2 * A.u)
			g.setColor(255, 255, 255, A.alpha)
			piece("forend", 0, 0, 64, 13, x, yt + G.h + 8)
		end
		-- the lifter raises the next shell from the tube to the bolt while the action is open
		action(kind, back, chambered, feeding, G.xB + 3 - S, yr, A.hand and A.t and (A.t - 0.4) / 0.2)
		return
	end

	-- box and stick magazines
	local back, chambered, feeding = cycle(w, kind, dt, mag, true)
	local inMag, cap = max(0, mag - (A.t and A.t < 0.4 and 0 or 1)), size
	if (w.chamberAmount or 0) == 0 or kind == "bolt" then cap = size - 1 end
	local dy, alpha = 0, 1
	if w.reloading and w.reloadState ~= nil then -- loose rounds pressed in one by one, with the bolt open
		if manual(w) then
			local was = A.back
			A.back, A.t, feeding = min(1, A.back + dt / 0.16), nil, nil
			back = ease(A.back)
			if back < 1 then inMag, chambered = max(0, mag - (A.press and 0 or 1)), not A.press and mag > 0 and "live" or nil
			else -- the round that came out of the chamber is the first to be pressed down
				if was < 1 and A.load >= 1 and mag > 0 then A.load, A.loadT = 0.35, 0.2 end
				inMag, chambered, A.press = mag, nil, true
			end
		end
	elseif rl then
		if rl < 0.45 then dy = 110 * ease(rl / 0.3)
		else -- the new one comes up full
			dy, inMag = 110 * (1 - ease((rl - 0.45) / 0.3)), min(cap, inMag + reserve)
		end
		alpha = 1 - dy / 130
	elseif A.press then -- close the bolt on what was loaded
		A.press, A.t, A.dur, A.block, A.back = false, 0.48, 0.3, nil, 0
		back, chambered, feeding, inMag = 1, nil, mag > 0, max(0, mag - 1)
	end
	fade(alpha)
	local i = M.frame(min(inMag, cap), max(1, cap), G.cap)
	local press, top = A.press and back >= 1 and A.load < 1 and inMag > 0, A.press and inMag > cap
	if kind == "bolt" then
		local push = press and not top and ease((A.load - 0.45) / 0.55) or 1
		i = i * SUB
		if press and not top and i > 0 then i = min(i - SUB + floor(push * SUB), i - 1) end
		if press or top then -- held over the open action, then pressed down onto the others; one too many for the magazine stays on top
			fade(press and A.load / 0.3 or 1)
			local pitch = G.h + 0.6
			A.over = { G.mL + 1, G.top + 1 + G.h / 2 + (top and 0 or push - 1) * pitch - (press and 16 * (1 - ease(A.load / 0.45)) or 0) - (top and pitch or 0), press and A.load / 0.3 or 1 }
		else A.over = nil end
		fade(alpha)
	end
	if drum(w, kind) then -- the neck is the top of the normal magazine
		if inMag > 0 then i = max(i, min(6, inMag)) end
		local n = M.frame(min(inMag, cap), max(1, cap), 30)
		piece("mag_" .. kind, (i % 8) * MW, floor(i / 8) * MH, MW, G.top + 20, 0, dy)
		piece("drum", (n % 8) * 88, floor(n / 8) * 88, 88, 88, max(-4, G.mL + (G.L + 3) / 2 - 44), G.top + 8 + dy)
	else piece("mag_" .. kind, (i % 8) * MW, floor(i / 8) * MH, MW, MH, 0, dy) end
	g.setColor(255, 255, 255, A.alpha)
	action(kind, back, chambered, feeding, G.mL + 1, G.top + 1 + G.h / 2)
	if kind == "bolt" and A.over then
		fade(A.over[3])
		round(kind, 0, A.over[1], A.over[2])
		fade(1)
	end
end

local function gun(w, kind, p, u, sh, alpha)
	local t = min(0.05, G.gameDT or 0.016) -- game time: stops in the pause menu, slows down with slow motion
	local real = min(0.05, G.love.timer.getDelta())
	if w ~= A.gun then -- the old gun goes down, the new one comes up
		A.drop = A.gun and min(1, A.drop + real * 9) or 1
		if A.drop >= 1 then
			A.gun, A.kind, A.mag, A.t, A.block, A.spent, A.press = w, kind, nil, nil, nil, false, false
			A.load, A.flash, A.recoil, A.back, A.star = 1, 0, 0, 0, nil
		end
	else A.drop = max(0, A.drop - real * 6) end
	A.u, A.alpha = u, alpha
	A.ox, A.oy = 100 * u, sh - (MH + 5) * u + floor(150 * ease(A.drop)) * u
	if A.gun and A.kind then
		g.setColor(255, 255, 255, alpha)
		drawGun(A.gun, A.kind, p, t)
	end
	A.ox, A.oy = 100 * u, sh - (MH + 5) * u
	for i = #A.cases, 1, -1 do
		local c = A.cases[i]
		c.t, c.vy = c.t + t, c.vy + 520 * t
		c.x, c.y, c.r = c.x + c.vx * t, c.y + c.vy * t, c.r + c.vr * t
		if c.y > 160 then table.remove(A.cases, i) else
			g.setColor(255, 255, 255, alpha)
			piece(c[1], c[2], c[3], c[4], c[5], c.x, c.y, c.r)
		end
	end
	-- ammo ticket and meters sit against whatever gun is out
	local goal = 100 + (kind and width(w, kind) + 10 or 0)
	A.x = A.x + (goal - A.x) * min(1, real * 12)
	if math.abs(goal - A.x) < 0.5 then A.x = goal end
	return floor(A.x) * u
end

-- the game's own panel stays alive (it measures light and noise) but is drawn see-through; gadgets keep their panel
local function takeOver(f)
	if f._zfHud == M then return end
	f._zfHud, f._zfA = M, 0
	f.getMouseAlpha = function(s) return s._zfA end
	f.think = function() end
	f.mouseAlpha = 0
	for _, d in ipairs({ f.chargeDisp, f.visiblyArmed }) do
		local old = d.updateSprites
		d.updateSprites = function(s)
			f._zfA = 1
			old(s)
			f._zfA = 0
		end
		d:queueSpriteUpdate()
	end
	-- the inhaler moves from beside the health bar to above the blood bag, clear of the guns
	local sh = g.getHeight()
	local fx, fy = f:getPos(true)
	f.chargeDisp:setPos(12 * max(1, floor(sh / 432)) - fx, sh - 146 * max(1, floor(sh / 432)) - f.chargeDisp.h - fy)
	for _, d in ipairs({ f, f.healthDisplay, f.armorDisplay, f.lightDisplay, f.noiseDisplay, f.moveSpeed }) do d:queueSpriteUpdate() end
end

local function panel(f, gun)
	local a = f.weaponHUD
	if not a then return end
	if a._zfHud ~= M then
		a._zfHud = M
		for _, n in ipairs({ "updateSprites", "draw" }) do
			local old = a[n]
			a[n] = function(...)
				f._zfA = a._zfGun and 0 or 1
				old(...)
				f._zfA = 0
			end
		end
	end
	if a._zfGun ~= gun then
		a._zfGun = gun
		a:queueSpriteUpdate()
	end
end

-- a scan of your own lungs is the stamina bar: the less air, the fewer airways light up and the higher the diaphragm
local breath, pulse, air = 0, 0, 1
local function lungs(run, u, sh, dt, a)
	local tired = 1 - run.stam
	breath = breath + dt * (0.28 + 1.2 * tired)
	pulse = (pulse + dt * (1.1 + 1.6 * tired)) % 1
	air = air + (run.stam - air) * min(1, dt * 5)
	local v = min(1, max(0, 0.10 + 0.78 * air + (0.06 + 0.07 * tired) * sin(breath * 6.283)))
	g.setColor(255, 255, 255, a)
	cell("lungs", floor(v * 23 + 0.5) + (pulse < 0.22 and 24 or 0) + (run.winded and 48 or 0), 68, 74, 54 * u, sh - 212 * u, u)
end

function M.draw(mask, run)
	local p = G.game.playerActor
	local f = p and p.hudFrame
	if not f or not f:isValid() then return end
	takeOver(f)
	local w = p:getWeapon()
	local kind = w and M.kind(w)
	panel(f, kind ~= nil)
	if p.dead or not f:getVisible() then return end

	local dt = min(0.05, G.love.timer.getDelta())
	local sw, sh = g.getDimensions()
	local u = max(1, floor(sh / 432))
	local hp = max(0, p.health or 0) / max(1, p.maxHealth or 100)
	health = health and health + (hp - health) * min(1, dt * 7) or hp
	if lastHealth and hp < lastHealth - 0.005 then kick = 1 end
	lastHealth = hp
	kick = max(0, kick - dt * 3)

	g.push("all")
	g.origin()
	g.setShader()
	local mx, my = G.camera.mouseX or 0, G.camera.mouseY or 0
	local left = (mx < (A.x + 100) * u and my > sh - 140 * u) and 90 or 255 -- see-through while you aim there

	-- blood bag: swings when you are hurt
	local x, y = 10 * u, sh - 138 * u
	local n = hp <= 0 and 0 or max(1, floor(health * STEPS + 0.5))
	g.setColor(255, 255, 255, left)
	cell("bag", min(STEPS, n), 76, 134, x + sin(kick * 14) * 3 * u * kick, y, u, sin(kick * 11) * 0.05 * kick)
	local str = tostring(ceil(max(0, p.health or 0)))
	local k = #str < 3 and 2 * u or u
	g.setColor(90, 14, 12, left)
	number(str, x + (14 + 25) * u - (#str * 6 - 1) * k / 2, y + (18 + 45.5) * u - 3.5 * k, k)

	if run then lungs(run, u, sh, dt, left) end
	x = gun(w, kind, p, u, sh, left)
	if kind then
		local mag = w.mag or 0
		g.setColor(255, 255, 255, left)
		g.draw(M.image("ticket"), x, sh - 80 * u, 0, u, u)
		local low = mag <= w.magSize * 0.17
		g.setColor(low and 170 or 34, low and 20 or 24, 18, left)
		number(mag, x + 5 * u, sh - 77 * u, 2 * u)
		g.setColor(96, 78, 52, left)
		number(min(999, p:getAmmo(w.ammoType) or 0), x + 5 * u, sh - 62 * u, u)
		local mode = w.firemodeConfigs and w.firemodeConfigs[w:getFiremodeID()]
		for i = 1, mode and min(3, mode.activeIcons or 0) or 0 do g.rectangle("fill", x + (24 + i * 4) * u, sh - 61 * u, 2 * u, 5 * u) end
	end

	-- light, noise and armour
	y = sh - 47 * u
	local arm = f.armorDisplay and f.armorDisplay.armor
	local rows = arm and 3 or 2
	local im = M.image("meters")
	quads.meters = quads.meters or {}
	quads.meters[rows] = quads.meters[rows] or g.newQuad(0, 0, 94, rows * 13 - 2, im:getDimensions())
	g.setColor(255, 255, 255, left)
	g.draw(im, quads.meters[rows], x, y, 0, u, u)
	local function bar(i, v, r, gr, b)
		g.setColor(r, gr, b, left)
		for c = 0, floor(min(1, max(0, v)) * 14 + 0.5) - 1 do g.rectangle("fill", x + (37 + c * 4) * u, y + (i * 13 + 2) * u, 3 * u, 7 * u) end
	end
	local noise = (f.noiseDisplay.entNoise or 0) / 1000
	bar(0, f.lightDisplay.entLight or 0, 214, 200, 120)
	bar(1, noise, 150, 160, 70)
	bar(1, noise - 1, 196, 48, 28)
	if arm then bar(2, arm:getHealth() / max(1, arm:getMaxHealth()), 120, 150, 156) end

	-- the suit gauge comes up while the mask is on, or while you carry a worn filter
	local s = mask and mask.state()
	if s then
		local a = min(1, max(s.mask, s.filter < 0.97 and 0.55 or 0, s.got))
		if a > 0.02 then
			local v = s.filter * STEPS
			if s.filter < 0.3 and s.isOut then v = v + sin(s.time * 31) * 0.7 end -- the needle trembles
			local over = mx > sw - 150 * u and my > sh - 116 * u
			g.setColor(255, 255, 255, over and 90 or 255)
			cell("air", max(0, min(STEPS, floor(v + 0.5))), 150, 116, sw - 150 * u, sh - 116 * a * u, u)
		end
	end
	g.pop()
end

return M
