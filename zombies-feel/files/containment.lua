-- Containment: the open air is contaminated. Outside: a grimy grade, and a gas mask whose filter runs out. Indoors is safe.
-- "Outside" = the player's tile is not roof-obstructed (the game's own flag: it decides rain on the floor and the indoor sound).

local M = {}
local G, ctx, g
local random, sin, min, max, exp, floor = math.random, math.sin, math.min, math.max, math.exp, math.floor

local T = {
	FADE = 1.0, INDOORS = 0.14, -- seconds to fade; how much of the grade stays on indoors
	DRAIN = 150, LOW = 0.3, -- seconds of filter; below LOW it rasps and the rim closes in
	DRY = 90, DRY_TO = 0.4, -- indoors a filter recovers at 1/DRY per second, up to DRY_TO: never a dead end
	CHOKE = 20, -- seconds after empty until the screen is at its worst
	COUGH = { 5, 9 }, COUGH_NOISE = 700, -- the game hears at half of this (px)
	HURT_EVERY = 1.3, HURT_FLOOR = 20, -- 1 health per tick, never below the floor: the coughing gets you killed, not this
	SPARES = 5, APART = 260, TOUCH = 26,
	BREATH = 0.34, BREATH_QUIET = 0.17,
}
M.T = T

local SHADER = [[
extern Image grime; // r smog, g dirt on the glass, b grain; tiles
extern vec4 k;      // outside, mask, breath fog, bad air
extern vec4 view;   // camera corner and size, in smog tiles
extern vec4 misc;   // time, aspect, grain offset x y
extern Image wet;    // drops on the glass, see glass.lua
extern Image crack;
extern float hurt;   // 0 healthy, 1 dying: loose shards shift the picture further
extern float tired;  // out of breath: the edges go dark in pulses
extern vec4 tone;   // how much colour stays, where shadow turns to light (2x), gamma
extern vec3 low, high, gore, murk; // tints: shadows, light, blood, smog
extern vec4 fit;    // buffer to screen: game 1.5's buffer is larger than the screen and scrolls under it

vec4 effect(vec4 color, Image tex, vec2 uv, vec2 sc)
{
	vec2 scr = uv * fit.zw - fit.xy;
	vec2 q = abs(scr * 2.0 - 1.0);
	vec4 wt = Texel(wet, scr);
	vec4 cr = Texel(crack, scr);
	float groove = cr.b;
	vec2 wall = (cr.rg - 0.5) * 2.0;
	vec2 tilt = wall * (1.0 - smoothstep(0.0, 0.3, groove));
	tilt *= step(0.02, dot(tilt, tilt)); // 8 bits cannot store an exact 0.5
	float drop = smoothstep(0.0, 0.95, wt.a);
	vec2 nrm = (wt.rg - 0.5) * 2.0;
	// a bead is a small lens: it shows what lies on its other side. A sliver of broken glass only shifts the picture
	vec2 shift = (tilt * (0.5 + hurt) + wall * groove * 2.2) * vec2(0.0062, 0.0110);
	uv += (nrm * drop * vec2(0.030, 0.050) + shift) / fit.zw;
	float t = misc.x;
	vec2 w = view.xy + scr * view.zw;
	float s1 = Texel(grime, w + vec2(t * 0.011, t * 0.005)).r;
	float s2 = Texel(grime, w * 2.3 + vec2(s1 * 0.22 - t * 0.017, t * 0.012)).r;
	float smog = smoothstep(0.34, 0.74, s1 * 0.6 + s2 * 0.4);
	vec2 glass = scr * vec2(misc.y, 1.0);
	float dirt = Texel(grime, glass * 0.83).g;

	// distance to the edge of the face piece, frayed by smog so the rim is never a clean oval
	float e = pow(pow(q.x, 3.2) + pow(q.y, 3.2), 0.3125) + (s2 - 0.5) * 0.10 + (dirt - 0.25) * 0.07;
	float edge = smoothstep(0.50, 1.02, e + k.w * 0.16);

	// smear: greasy glass, worst near the rim. The taps turn with the grain, so it goes to noise instead of a grid
	float n = Texel(grime, glass * 1.9 + misc.zw).b;
	float r = k.x * 0.0008 + k.y * (edge * 0.0042 + dirt * 0.0016) + k.w * 0.0026;
	float turn = Texel(grime, glass * 2.7 + misc.wz).b * 12.0;
	vec2 d = vec2(cos(turn), sin(turn)) * r, o = vec2(-d.y, d.x) * 0.55;
	d.x /= misc.y;
	o.x /= misc.y;
	vec3 c = Texel(tex, uv).rgb;
	vec2 split = shift * (0.30 + 0.45 * groove) / fit.zw; // glass bends blue more than red
	c.r = Texel(tex, uv - split).r;
	c.b = Texel(tex, uv + split).b;
	vec3 b = (Texel(tex, uv + d).rgb + Texel(tex, uv - d).rgb + Texel(tex, uv + o).rgb + Texel(tex, uv - o).rgb) * 0.25;
	c = mix(c, b, clamp(k.x * 0.25 + k.y * (edge * 0.7 + dirt * 0.4) + k.w * 0.4, 0.0, 0.9));

	// grade: see GRADES. Reds keep their colour: blood, wounds, crosshair glow
	float y = dot(c, vec3(0.30, 0.59, 0.11));
	float red = smoothstep(0.12, 0.42, (c.r - max(c.g, c.b)) / (c.r + 0.03));
	vec3 v = mix(vec3(y), c, tone.x);
	v *= mix(low, high, smoothstep(tone.y, tone.z, y));
	v = mix(v, c * gore, red);
	v = pow(max(v, 0.0), vec3(tone.w)) * (1.0 - 0.26 * smog);
	v += murk * smog * (0.20 + 0.95 * y); // the murk only glows where there is light
	v += (n - 0.5) * (0.035 + 0.13 * sqrt(max(y, 0.0)));

	// spores: two layers of slow motes, lit by what is behind them
	for (float i = 0.0; i < 2.0; i += 1.0) {
		vec2 p = w * (15.0 + 9.0 * i) + vec2(t * (0.16 + 0.1 * i), t * 0.09 + sin(t * 0.5 + i) * 0.3);
		vec2 id = floor(p);
		vec4 h = Texel(grime, (id + 0.5) * 0.137);
		float a = t * (0.4 + h.b) + h.r * 40.0;
		float m = length(fract(p) - 0.5 - 0.3 * vec2(sin(a), cos(a * 0.8)));
		v += vec3(0.62, 0.66, 0.34) * smoothstep(0.050 + 0.05 * h.g, 0.0, m) * step(0.52, h.b) * (0.05 + 0.75 * y);
	}
	c = mix(c, v, k.x);
	c *= 1.0 - 0.42 * k.x * edge;

	// the mask: grime lit by the scene, breath on the lower glass, rubber rim
	c = mix(c, vec3(0.10, 0.095, 0.06) + b * 0.45, k.y * dirt * (0.30 + 0.45 * edge));
	float fog = k.z * k.y * smoothstep(-0.25, 0.95, (scr.y - 0.45) * 1.25 + edge * 0.45 + (s2 - 0.5) * 0.7);
	c = mix(c, vec3(0.17, 0.18, 0.145) + b * 0.42, clamp(fog, 0.0, 0.85));
	float rim = smoothstep(0.93, 1.05, e + k.w * 0.13);
	c = mix(c, vec3(0.010, 0.011, 0.008) + 0.018 * dirt, rim * k.y * 0.96);
	float lum = dot(b, vec3(0.30, 0.59, 0.11));
	float lit = 0.26 + 1.5 * lum;
	float side = dot(nrm, vec2(-0.55, -0.83)); // light falls on drops from the top left, and comes out bottom right
	vec3 water = c * (1.0 - 0.45 * smoothstep(0.35, 0.95, length(nrm))) + vec3(0.80, 0.88, 0.86) * lit * (0.95 * pow(max(side, 0.0), 2.5) + 0.34 * pow(max(-side, 0.0), 1.5));
	vec3 blood = vec3(0.42, 0.018, 0.012) * (0.22 + 1.6 * lum) * (1.0 - 0.6 * max(-side, 0.0)) + vec3(1.0, 0.55, 0.5) * lit * 0.7 * pow(max(side, 0.0), 4.0);
	c = mix(c, mix(water, blood, smoothstep(0.3, 0.6, wt.b / max(wt.a, 0.01)) * 0.90), drop);
	// each shard faces another way: it catches the light differently and mirrors another bit of the scene
	c *= 1.0 + 0.16 * (0.4 + hurt) * dot(tilt, vec2(-0.55, -0.83));
	c += Texel(tex, uv + (tilt * vec2(0.09, 0.14)) / fit.zw).rgb * vec3(0.75, 0.95, 0.90) * 0.14 * min(1.0, dot(tilt, tilt) * 2.0);
	// the wall that faces the light glints, in broken bits, the other one is in its own shadow
	float face = dot(wall, vec2(-0.55, -0.83)) * groove;
	float bits = smoothstep(0.42, 0.75, Texel(grime, scr * vec2(5.1, 2.9)).r);
	c = c * (1.0 - 0.5 * max(-face, 0.0)) + vec3(0.80, 0.92, 0.88) * lit * max(face, 0.0) * (0.10 + 0.75 * bits);
	c *= 1.0 - tired * (0.22 + 0.78 * smoothstep(0.15, 0.95, length((scr - 0.5) * 2.0) * 0.75));
	return vec4(max(c, 0.0), 1.0);
}
]]

local GRADES = { -- the first is the default, F6 walks through them; zones will pick theirs with M.grade
	{ "DEAD COLD", tone = { 0.22, 0.08, 0.60, 0.92 }, low = { 0.70, 0.98, 1.05 }, high = { 0.88, 1.02, 1.00 }, gore = { 1.55, 0.62, 0.60 }, murk = { 0.078, 0.112, 0.112 } },
	{ "TEAL AND RUST", tone = { 0.40, 0.16, 0.66, 0.92 }, low = { 0.56, 1.00, 1.06 }, high = { 1.14, 0.94, 0.66 }, gore = { 1.55, 0.62, 0.45 }, murk = { 0.070, 0.115, 0.115 } },
	{ "SICK GREEN", tone = { 0.36, 0.10, 0.60, 0.93 }, low = { 0.84, 1.04, 0.68 }, high = { 1.00, 0.95, 0.68 }, gore = { 1.35, 0.80, 0.62 }, murk = { 0.115, 0.125, 0.055 } },
}
local grade, keyWas, label = 1, false, 0
function M.grade(n)
	if n then grade, label = (n - 1) % #GRADES + 1, 2.5 end
	return grade, GRADES[grade][1]
end

local shader, grime, icon, small, big, glass
local pass, floorPass
local s -- state of this level

local function approach(v, to, d) return v < to and min(to, v + d) or max(to, v - d) end
local function rnd(a, b) return a + random() * (b - a) end
local function play(name, vol, pitch) if G.sound.getSoundData("zf_mask_" .. name) then G.sound:play("zf_mask_" .. name, nil, nil, nil, vol, pitch or 1) end end

function M.reset(lt)
	s = { out = 0, mask = 0, filter = (lt or 0) > 5 and 0.5 or 1, bad = 0, choke = 0, fog = 0, time = rnd(0, 100), age = 0, breathT = 1, breathAt = 9, exhale = 1.2, coughT = 3, hurtT = 0, title = -1, spares = {}, got = 0 }
	if glass then glass.reset() end
	if G then -- no-ops while they are still registered
		G.priorityRenderer:add(pass, G.render.MAIN_FRAMEBUFFER_PRIORITY + 0.05)
		G.priorityRenderer:add(floorPass, 14)
		G.render:requestFrameBufferMirror(pass)
	end
end

function M.sounds()
	local reg = G.register.newSoundData
	for name, n in pairs({ breath = 5, rasp = 4, cough = 4, on = 1, swap = 1 }) do
		if not G.sound.getSoundData("zf_mask_" .. name) then
			local files = {}
			for i = 1, n do files[i] = ctx.path("sounds/mask_" .. name .. i .. ".ogg") end
			ctx.guard("mask sound " .. name, reg, { name = "zf_mask_" .. name, sound = files, soundType = "static", looping = false, volume = 0.8,
				fadeDistance = 1e5, maxDistance = 620, volumeType = G.sound.VOLUME_TYPES.EFFECTS }, 1)
		end
	end
end

-- right after the game's own final pass (hurt shader, bloom, exposure all done), before talk text, HUD and menus
local function drawPass()
	if not s or s.out < 0.01 or not G.game.playerActor or not G.render.shouldMirrorBuffer then return end
	local cam, src = G.camera, G.game.mainFrameBufferObject
	local w, h = g.getDimensions()
	local bw, bh = src:getDimensions()
	local ox, oy = cam.bufferOffsetX or 0, cam.bufferOffsetY or 0 -- 0 on 1.4
	shader:send("fit", { ox / w, oy / h, bw / w, bh / h })
	shader:send("k", { s.out, s.mask, s.fog, s.bad })
	shader:send("view", { (cam.viewX or cam.x) / 760, (cam.viewY or cam.y) / 760, w / cam.scaleX / 760, h / cam.scaleY / 760 })
	for n, v in pairs(GRADES[grade]) do if n ~= 1 then shader:send(n, v) end end
	shader:send("misc", { s.time, w / h, random(), random() })
	g.push("all")
	g.origin()
	g.setShader()
	g.setScissor()
	g.setBlendMode("alpha", "alphamultiply")
	local wet, crack = glass.draw()
	g.pop() -- back to the screen the game was drawing to
	shader:send("wet", wet)
	shader:send("crack", crack)
	shader:send("tired", s.tired or 0)
	shader:send("hurt", s.hurt or 0)
	g.push("all")
	g.origin()
	g.setBlendMode("replace", "premultiplied")
	g.setColor(255, 255, 255, 255)
	g.setShader(shader)
	g.draw(src, -ox, -oy)
	g.pop()
end

-- spare filters, drawn into the world before the lighting pass, so lamps and the torch light them
local function drawFloor()
	if not s or not s.spares[1] then return end
	g.push("all")
	for _, f in ipairs(s.spares) do
		g.setColor(0, 0, 0, 110)
		g.circle("fill", f.x + 1.5, f.y + 2, 8)
		g.setColor(255, 255, 255, 255)
		g.draw(icon, f.x, f.y, f.r, 0.9, 0.9, 9, 9)
	end
	g.pop()
end

function M.init(c)
	ctx, G = c, c.G
	g = G.love.graphics
	shader = g.newShader(SHADER)
	grime = g.newImage(c.path("mask/grime.png"))
	grime:setWrap("repeat", "repeat")
	grime:setFilter("linear", "linear")
	icon = g.newImage(c.path("mask/filter.png"))
	icon:setFilter("nearest", "nearest")
	shader:send("grime", grime)
	glass = c.glass
	glass.init(c)
	pass, floorPass = G.game._zfMaskPass or {}, G.game._zfMaskFloor or {} -- the same objects after a hot reload
	G.game._zfMaskPass, G.game._zfMaskFloor = pass, floorPass
	function pass.draw() c.guard("mask pass", drawPass) end
	function floorPass.draw() c.guard("mask floor", drawFloor) end
	M.reset()
end

local function inside(x, y) return G.envController:getPosUnderRoof(x, y) end

-- Spares lie where zombies stand: always reachable, never free. Indoors first.
local function place(p)
	local spots = {}
	for _, a in ipairs(G.game.worldObject:getNPCs()) do
		if a._zf and not a.dead then
			local d = (a.x - p.x) ^ 2 + (a.y - p.y) ^ 2
			spots[#spots + 1] = { x = a.x, y = a.y, r = rnd(0, 6.28), rank = (inside(a.x, a.y) and 0 or 10) + (d < 450 ^ 2 and 5 or 0) + random() }
		end
	end
	table.sort(spots, function(a, b) return a.rank < b.rank end)
	for _, f in ipairs(spots) do
		local ok = #s.spares < T.SPARES
		for _, o in ipairs(s.spares) do ok = ok and (o.x - f.x) ^ 2 + (o.y - f.y) ^ 2 > T.APART ^ 2 end
		if ok then s.spares[#s.spares + 1] = f end
	end
end

local function breathe(step)
	s.breathT, s.breathAt = s.breathT - step, s.breathAt + step
	local low = max(0, 1 - s.filter / T.LOW)
	if s.breathT <= 0 and s.mask > 0.5 then
		local hard = low > 0.35
		s.breathAt, s.exhale = 0, hard and 0.62 or 1.25
		s.breathT = hard and rnd(1.45, 1.7) - 0.15 * low or rnd(3.1, 3.7) - low
		s.worn = (s.worn or 0) + 1 -- you stop noticing your own breath
		play(hard and "rasp" or "breath", hard and 0.3 + 0.25 * low or max(T.BREATH_QUIET, T.BREATH - 0.025 * s.worn) + 0.15 * low, rnd(0.96, 1.04))
	end
	local e = s.breathAt - s.exhale -- the glass fogs with the breath out and clears with the breath in
	local puff = e > 0 and min(1, e / 0.35) * exp(-max(0, e - 0.5) * 1.6) or 0
	s.fog = s.fog + (0.10 + 0.16 * low + puff * (0.24 + 0.22 * low) - s.fog) * min(1, step * 9)
end

function M.update(step, p)
	if not s or step <= 0 or not p or p.dead or not G.envController.roofReady or G.cutscene.state:getCutscene() then return end
	s.time, s.age = s.time + step, s.age + step
	if not s.placed and s.age > 3 then
		s.placed = true
		ctx.guard("mask spares", place, p)
	end

	local out = not inside(p.x, p.y)
	s.isOut = out
	if out and s.mask < 0.05 and not s.wearing then
		s.wearing, s.worn, s.breathT = true, 0, 1.1
		play("on", 0.5)
	elseif not out and s.mask <= 0 then
		s.wearing = nil
	end
	s.out = approach(s.out, out and 1 or T.INDOORS, step / T.FADE)
	s.mask = approach(s.mask, out and 1 or 0, step / T.FADE)
	if out and s.title < 0 and s.age > 2.5 then s.title = 0 end
	if s.title >= 0 then s.title = s.title + step end

	if out then
		s.filter = max(0, s.filter - step / T.DRAIN)
	elseif s.filter < T.DRY_TO then
		s.filter = min(T.DRY_TO, s.filter + step / T.DRY)
	end
	for i = #s.spares, 1, -1 do
		local f = s.spares[i]
		if s.filter < 0.97 and (f.x - p.x) ^ 2 + (f.y - p.y) ^ 2 < T.TOUCH ^ 2 then
			table.remove(s.spares, i)
			s.filter, s.got = 1, 2.2
			glass.renew()
			play("swap", 0.7)
		end
	end
	s.got = max(0, s.got - step)

	local empty = out and s.filter <= 0
	s.choke = approach(s.choke, empty and 1 or 0, step / (empty and T.CHOKE or 4))
	local low = max(0, 1 - s.filter / T.LOW)
	s.bad = approach(s.bad, out and 0.45 * low + 0.55 * s.choke or 0, step * 0.8)
	breathe(step)
	s.hurt = max(0, min(1, 1 - (p.health or 100) / (p.maxHealth or 100)))
	glass.update(step, out and tonumber(G.game.isRaining) or 0)

	if empty then
		s.coughT, s.hurtT = s.coughT - step, s.hurtT + step
		if s.coughT <= 0 then
			s.coughT = rnd(T.COUGH[1], T.COUGH[2]) - 2 * s.choke
			s.breathT, s.fog = 1.7, 0.75
			play("cough", 0.8, rnd(0.94, 1.04))
			G.camera:addRecoil(rnd(-3, 3), rnd(-3, 3))
			G.noise:emit(p.x, p.y, T.COUGH_NOISE, p, G.noise.SOUND_TYPES.PERSON)
		end
		if s.hurtT >= T.HURT_EVERY then
			s.hurtT = 0
			if p.health > T.HURT_FLOOR and not G.GOD_MODE then p:changeHealth(-1) end
		end
	else
		s.coughT = 1.5
	end
end

local function text(str, x, y, r, gr, b, a, space)
	local f, w = g.getFont(), 0
	for ch in str:gmatch(".") do w = w + f:getWidth(ch) + space end
	x = x - (w - space) / 2
	for ch in str:gmatch(".") do
		g.setColor(0, 0, 0, a * 0.8)
		g.print(ch, floor(x) + 2, floor(y) + 2)
		g.setColor(r, gr, b, a)
		g.print(ch, floor(x), floor(y))
		x = x + f:getWidth(ch) + space
	end
end

function M.draw()
	local p = G.game.playerActor
	if not s or not p or p.dead then return end
	local w, h = g.getDimensions()
	local u = h / 1080
	if not small or small ~= s.font then
		small = small or g.newFont(floor(17 * u))
		big = big or g.newFont(floor(44 * u))
		s.font = small
	end
	local prev = g.getFont()
	g.push("all")
	g.origin()
	g.setShader()

	local down = G.love.keyboard.isDown("f6")
	if down and not keyWas then M.grade(grade + 1) end
	keyWas = down
	if label > 0 then
		label = label - G.love.timer.getDelta()
		g.setFont(big)
		text(GRADES[grade][1] .. (s.isOut and "" or "  (outside only)"), w / 2, h * 0.16, 222, 214, 184, 255 * min(1, label), 2 * u)
	end

	-- the gauge itself is in hud.lua; this only calls out a change
	if s.got > 0 or s.filter <= 0 and s.isOut then
		g.setFont(small)
		local bad = s.filter <= 0
		text(bad and "FILTER DEAD" or "NEW FILTER", w - 75 * max(1, floor(h / 432)), h - 140 * max(1, floor(h / 432)), bad and 236 or 206, bad and 96 or 208, bad and 70 or 168, 235 * (bad and 0.65 + 0.35 * sin(s.time * 7) or min(1, s.got)), 2 * u)
	end

	-- a small light on spares close by, so they can be found in the dark
	for _, f in ipairs(s.spares) do
		local d = ((f.x - p.x) ^ 2 + (f.y - p.y) ^ 2) ^ 0.5
		if d < 230 and not p:runGenericRaycast(p.x, p.y, f.x, f.y, p, G.actor.DEFAULT_VIEWRAY_MASK).fixture then
			local x, y = G.camera:convertToScreen(f.x, f.y)
			local k = (1 - d / 230) * (0.55 + 0.45 * sin(s.time * 4))
			g.setLineWidth(2 * u)
			g.setColor(214, 222, 130, 200 * k)
			g.circle("line", x, y, (22 + 5 * sin(s.time * 4)) * u)
		end
	end

	local t = s.title
	if t >= 0 and t < 5 then
		local k = min(1, t / 0.5) * min(1, 5 - t)
		local y = h * 0.2
		g.setFont(big)
		text("CONTAINMENT ZONE", w / 2, y, 226, 214, 130, 255 * k, 10 * u)
		local half = 330 * u * min(1, t / 0.9)
		g.setLineWidth(2 * u)
		g.setColor(226, 214, 130, 150 * k)
		g.line(w / 2 - half, y + 64 * u, w / 2 + half, y + 64 * u)
		g.setFont(small)
		text("AIR IS NOT SAFE.  KEEP THE FILTER FRESH.", w / 2, y + 76 * u, 206, 206, 180, 230 * k, 3 * u)
	end
	g.setFont(prev) -- the game caches the current font, pop() alone would leave that cache wrong
	g.pop()
end

M.state = function() return s end
return M
