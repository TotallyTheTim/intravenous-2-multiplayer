-- Rogue gun sound per build (Tim 2026-11-07, "algorithm 8" in iv2-harness/gunsnd/builds.py). Every screen renders each
-- player's fire sound from their build when their cards change, and the game plays it like any gun sound.
--   model   = the P89 band model (rl_gunsound_data: 28 one-third-octave bands, measured dB envelope every 2 ms for
--             0.3 s, then per band [level, T60]; the lowest bands are sines)
--   shaped  by the build: weight = log2(total damage), snap = log2(fire rate) -> lows / mids / highs / T60 / tail,
--             crack from the bullet speed (none when "subsonic"), pitch
--   shifted toward a shotgun by (Barrage + Shotgun cards) / 4 x the measured Glock 18 -> M1014 difference
--   blended toward the Glock 20 by damage and the Scorpion by fire rate (dB, band by band)
-- Rendering: band noise (the same for every build, made once) x each band's envelope, summed; ~20 ms a build, done in
-- slices from GS.tick so nothing hitches. Nothing is sent: every screen gets the same numbers from the same cards.

local GS = {}
local D -- the data table
local SR, N, HOP, EARLY, NB
local alloc
local bank        -- NB arrays of N samples: unit-RMS band noise (or nil while it's being made)
local queue = {}  -- keys waiting to render
local jobs = {}   -- key -> { params, state }
local ready = {}  -- key -> sound name
local work        -- the running coroutine

local function clamp01(x)
	return math.max(0, math.min(1, x))
end

local function log2(x)
	return math.log(x) / math.log(2)
end

-- deps: { data = <rl_gunsound_data table>, ffi = optional LuaJIT ffi }
function GS.init(deps)
	D = deps.data
	SR, HOP, EARLY = D.SR, D.HOP, D.EARLY
	N = math.floor(D.DUR * SR)
	NB = #D.third

	if deps.ffi then
		local ffi = deps.ffi

		alloc = function(n)
			return ffi.new("float[?]", n)
		end
	else
		alloc = function(n)
			local t = {}

			for i = 0, n - 1 do
				t[i] = 0
			end

			return t
		end
	end
end

-- A deterministic generator (the same noise on every screen, no bit library needed): Park-Miller, exact in doubles.
local function noiseGen(seed)
	local s = seed % 2147483646 + 1

	return function()
		s = s * 16807 % 2147483647

		return s / 1073741823.5 - 1
	end
end

-- The noise bank, one band per step (yield between bands).
local function makeBank(yield)
	local b = {}

	for i = 1, NB do
		local x = alloc(N)
		local rnd = noiseGen(12345 + i * 7919)

		for k = 0, N - 1 do
			x[k] = rnd()
		end

		for _, s in ipairs(D.sos[i]) do
			local b0, b1, b2, a1, a2 = s[1], s[2], s[3], s[4], s[5]
			local x1, x2, y1, y2 = 0, 0, 0, 0

			for k = 0, N - 1 do
				local v = x[k]
				local y = b0 * v + b1 * x1 + b2 * x2 - a1 * y1 - a2 * y2

				x2, x1, y2, y1 = x1, v, y1, y
				x[k] = y
			end
		end

		local e = 0

		for k = 0, N - 1 do
			e = e + x[k] * x[k]
		end

		local g = 1 / math.sqrt(e / N + 1e-24)

		for k = 0, N - 1 do
			x[k] = x[k] * g
		end

		b[i] = x
		yield()
	end

	bank = b
end

GS._makeBank = makeBank -- offline tests (iv2-harness/gunsnd/gs_test.py)

local function copyModel(m)
	local out = { early = {}, tail = {} }

	for i = 1, NB do
		local r = {}

		for j, v in ipairs(m.early[i]) do
			r[j] = v
		end

		out.early[i] = r
		out.tail[i] = { m.tail[i][1], m.tail[i][2] }
	end

	return out
end

-- Build stats -> model + pitch. dmg: damage per bullet (x the plain Rogue), shots: bullets per trigger pull,
-- rof: fire rate x, speed: bullet speed x, cards: Barrage + Shotgun cards.
function GS.model(p)
	local Dmg = math.max(1e-3, p.dmg * p.shots)
	local weight, snap = log2(Dmg), log2(math.max(1e-3, p.rof))
	local k = 0.5
	local lows = 4 + 3 * k * weight
	local mids = 2 - 1 * k * weight
	local hi = k * (weight - 2 * snap)
	local t60m = 1.15 * 2 ^ (k * (0.2 * weight - 0.3 * snap))
	local tail = -2 * k * weight
	local crack = p.speed >= 1 and 6 - 6 * log2(p.speed) or 16
	local pitch = 2 ^ (k * (-0.12 * weight + 0.05 * snap))
	local m = copyModel(D.base)
	local kb = (p.cards or 0) / 4

	-- Anchors: Glock 20 by damage, Scorpion by fire rate (at most 90 % together).
	local wg = clamp01(weight / 2) * 0.8
	local ws = clamp01(snap) * 0.7

	if wg + ws > 0.9 then
		wg, ws = wg * 0.9 / (wg + ws), ws * 0.9 / (wg + ws)
	end

	for i = 1, NB do
		local f = D.third[i]
		local e = m.early[i]

		for j = 1, #e do
			local t = (j - 1) * HOP / SR * 1000
			local v = e[j]

			if f >= 2000 then
				v = v - crack * clamp01((8 - t) / 4)
			end

			if f >= 6000 then
				v = v - hi
			end

			if f < 250 then
				v = v + lows * clamp01((130 - t) / 10)
			elseif f < 2000 then
				v = v - mids
			end

			v = v + kb * D.shotgun.early[i][j]
			e[j] = v * (1 - wg - ws) + wg * D.glock20.early[i][j] + ws * D.scorpion.early[i][j]
		end

		local lv, t6 = m.tail[i][1] - tail + kb * D.shotgun.tail[i][1], m.tail[i][2] * t60m * math.exp(kb * D.shotgun.tail[i][2])

		m.tail[i][1] = lv * (1 - wg - ws) + wg * D.glock20.tail[i][1] + ws * D.scorpion.tail[i][1]
		m.tail[i][2] = math.exp(math.log(t6) * (1 - wg - ws) + wg * math.log(D.glock20.tail[i][2]) + ws * math.log(D.scorpion.tail[i][2]))
	end

	return m, pitch
end

-- Model -> N samples (yield between bands). Envelope in dB, interpolated per sample, then the measured tail.
function GS.render(m, yield, offset)
	local out = alloc(N)
	local fr = HOP / SR
	local early = EARLY

	for i = 1, NB do
		local e, lv, t6 = m.early[i], m.tail[i][1], m.tail[i][2]
		local sine = D.base.sines[i]
		local src = bank[i]
		local nfr = #e
		local w, ph = 0, 0

		if sine then
			w, ph = 2 * math.pi * sine[1] / SR, sine[2]
		end

		for k = 0, N - 1 do
			local t = k / SR
			local db

			if t <= early then
				local x = t / fr
				local j = math.floor(x)
				local a = x - j

				j = math.min(j, nfr - 2)
				db = e[j + 1] + (e[j + 2] - e[j + 1]) * math.min(1, a)
			else
				db = lv - 60 * (t - early) / t6
			end

			local g = math.exp(db * 0.11512925464970229) -- 10^(db/20)
			local u = sine and 1.4142135623730951 * math.sin(w * k + ph) or src[(k + (offset or 0)) % N]

			out[k] = out[k] + u * g
		end

		yield()
	end

	return out
end

-- Play k times faster (pitch), with a 20 ms fade at the end.
function GS.repitch(y, k, len)
	len = len or N
	local n = math.floor((len - 1) / k)
	local out = alloc(n)

	for i = 0, n - 1 do
		local x = i * k
		local j = math.floor(x)
		local a = x - j

		out[i] = y[j] * (1 - a) + y[math.min(len - 1, j + 1)] * a
	end

	local fade = math.floor(0.02 * SR)

	for i = math.max(0, n - fade), n - 1 do
		out[i] = out[i] * (n - 1 - i) / fade
	end

	return out, n
end

function GS.peak(y, n)
	local p = 0

	for i = 0, n - 1 do
		p = math.max(p, math.abs(y[i]))
	end

	return p
end

-- Stats -> cache key (rounded so tiny differences share a sound).
function GS.key(p)
	return string.format("%s|%.2f|%.2f|%.2f|%.2f|%d", tostring(p.gun), p.dmgRatio or p.dmg, p.total or 0, p.rate or p.rof, p.speed,
		p.shots or 1)
end

-- In game -------------------------------------------------------------------------------------------------------
-- hooks: { love, sound, register, registered, now, log, template = "p89_fire" }
local H

function GS.attach(hooks)
	H = hooks
end

-- Attempt 10 (Tim 2026-11-22, iv2-harness/gunsnd/gun_attempts.py; the generated P89 base "does not sound good"):
-- each starting weapon's own recording is the base (BASE_DEFS), card layers by tier on top (at most 2), pitch from the
-- real damage and fire rate (soft-capped at +-6 semitones), then ROUNDS' two-stage shot (a 6 ms click, the bang 25 ms
-- later) and soft compression. Playback (roguelike.lua): at most 20 shot sounds a second per shooter, and a new shot
-- fades the last one out over 250 ms instead of cutting it. The older notes below describe the layers.
-- ROUNDS-style layering (Tim 2026-11-08, iv2-harness/gunsnd/rounds_demo.py + rounds_sound_notes.md) --------------
-- Per build: 6 variations of the plain Rogue (the base model rendered at 6 noise offsets) + discrete layers made of the
-- game's own gun recordings, switched on by tier: damage x1.4 Deagle "punch", x2.5 Glock 20 "boom", x5 Remington 870
-- "cannon" (low-passed 2.5 kHz); bullet speed x1.4 Scorpion "crack", x2.5 AR-15 "snap" (high-passed 1.5 kHz); fire
-- rate x1.8 MP7 "rapid"; bullets > 1 Saiga "shotgun", >= 16 sawn-off "spray". At most 3 layers by priority; the base
-- is the lowest priority (3 card layers replace it); all parts loudness-matched, 2 parts -3 dB each, 3+ -6 dB. Weight =
-- pitch: -1.2 semitones per doubling of total damage, +0.4 per doubling of fire rate. Each shot plays a variation
-- other than the last one (pickVariant) with +-0.25 semitone.
local VARIANTS = 1 -- one recording per gun; the game's +-0.25 semitone pitch variance does the variety
local LAYER_DEFS = {
	{ id = "spray", prio = 9, path = "sounds/weapons/sawn_off/fire.ogg" },
	{ id = "shotgun", prio = 8, path = "sounds/weapons/saiga12k/fire.ogg" },
	{ id = "cannon", prio = 7, path = "sounds/weapons/870/fire.ogg", filter = "lp2500" },
	{ id = "boom", prio = 6, path = "sounds/weapons/glock20/fire.ogg" },
	{ id = "punch", prio = 5, path = "sounds/weapons/desert_eagle/fire.ogg" },
	{ id = "snap", prio = 4, path = "sounds/weapons/ar15/fire.ogg", filter = "hp1500" },
	{ id = "crack", prio = 3, path = "sounds/weapons/evo/fire.ogg", filter = "hp1500" },
}
-- Each starting weapon's base: its own gun's recording (roguelike.lua pvp.RL_GUNS).
local BASE_DEFS = {
	{ id = "rogue", path = "sounds/weapons/glock20/fire.ogg" },
	{ id = "rogue_shotgun", path = "sounds/weapons/saiga12k/fire.ogg" },
	{ id = "rogue_sniper", path = "sounds/weapons/r700/fire.ogg" },
	{ id = "rogue_smg", path = "sounds/weapons/mac10/fire.ogg" },
	{ id = "rogue_lmg", path = "sounds/weapons/g36c/fire.ogg" },
}
local LAYER_LEN = 0.9 -- seconds kept of each recording
local MATCH_RMS = 0.1 -- every part's RMS over its first 0.25 s
local layers, bases -- id -> { y, n } ; gun id -> { y, n }

local function filterInPlace(y, n, sos)
	for _, f in ipairs(sos) do
		local b0, b1, b2, a1, a2 = f[1], f[2], f[3], f[4], f[5]
		local x1, x2, y1, y2 = 0, 0, 0, 0

		for i = 0, n - 1 do
			local v = y[i]
			local o = b0 * v + b1 * x1 + b2 * x2 - a1 * y1 - a2 * y2

			x2, x1, y2, y1 = x1, v, y1, o
			y[i] = o
		end
	end
end

local function matchRms(y, n)
	local m, e = math.min(n, math.floor(0.25 * SR)), 0

	for i = 0, m - 1 do
		e = e + y[i] * y[i]
	end

	local g = MATCH_RMS / math.sqrt(e / math.max(1, m) + 1e-20)

	for i = 0, n - 1 do
		y[i] = y[i] * g
	end
end

-- A recording -> mono float at SR, from its onset, LAYER_LEN long. H.decode(path) -> get(frame, channel), frames, rate,
-- channels.
local function loadLayer(def, yield)
	local get, frames, rate, ch = H.decode(def.path)
	local function mono(i)
		local v = 0

		for c = 1, ch do
			v = v + get(i, c)
		end

		return v / ch
	end
	local peak = 0

	for i = 0, frames - 1 do
		peak = math.max(peak, math.abs(mono(i)))

		if i % 8192 == 0 then
			yield()
		end
	end

	local on = 0

	while on < frames - 1 and math.abs(mono(on)) < 0.05 * peak do
		on = on + 1
	end

	local n = math.max(1, math.min(math.floor(LAYER_LEN * SR), math.floor((frames - on - 1) * SR / rate)))
	local y = alloc(n)

	for i = 0, n - 1 do
		local x = on + i * rate / SR
		local j = math.floor(x)
		local a = x - j

		y[i] = mono(j) * (1 - a) + mono(math.min(frames - 1, j + 1)) * a

		if i % 8192 == 0 then
			yield()
		end
	end

	if def.filter then
		filterInPlace(y, n, D.filters[def.filter])
	end

	matchRms(y, n)

	return { y = y, n = n }
end

local function prepare(yield)
	if not bases then
		local b = {}

		for _, def in ipairs(BASE_DEFS) do
			local ok, r = pcall(loadLayer, def, yield)

			if ok then
				b[def.id] = r
			else
				H.log("pvp: gun sound base " .. def.id .. " failed: " .. tostring(r))
			end

			yield()
		end

		bases = b
	end

	if not layers then
		local l = {}

		for _, def in ipairs(LAYER_DEFS) do
			local ok, r = pcall(loadLayer, def, yield)

			if ok then
				l[def.id] = r
			else
				H.log("pvp: gun sound layer " .. def.id .. " failed: " .. tostring(r))
			end

			yield()
		end

		layers = l
	end
end

GS._prepare = prepare -- offline tests

-- Which layers a build gets (ids, highest priority first) and whether the base stays.
function GS.layersFor(p)
	local total = p.total or p.dmg * p.shots
	local on = {}

	if p.shots >= 16 then
		on[#on + 1] = "spray"
	elseif p.shots > 1 then
		on[#on + 1] = "shotgun"
	end

	if total >= 5 then
		on[#on + 1] = "cannon"
	elseif total >= 2.5 then
		on[#on + 1] = "boom"
	elseif total >= 1.4 then
		on[#on + 1] = "punch"
	end

	if p.speed >= 2.5 then
		on[#on + 1] = "snap"
	elseif p.speed >= 1.4 then
		on[#on + 1] = "crack"
	end

	local prio = {}

	for _, d in ipairs(LAYER_DEFS) do
		prio[d.id] = d.prio
	end

	table.sort(on, function(a, b)
		return prio[a] > prio[b]
	end)

	local picked = {}

	for i = 1, #on do
		if #picked < 2 and layers and layers[on[i]] then
			picked[#picked + 1] = on[i]
		end
	end

	return picked, true -- the gun's own recording always stays
end

-- p.dmgRatio: damage per trigger pull against the gun's own; p.rate: fire rate against the gun's own. Small shifts as
-- before, extremes flatten out at +-6 semitones (Tim: the needle gun and 3 Heavy went chipmunk / rumble).
function GS.semitones(p)
	local l2 = math.log(2)
	local st = -1.2 * math.log(math.max(p.dmgRatio or p.dmg * p.shots, 1e-3)) / l2 + 0.4 * math.log(math.max(p.rate or p.rof, 1e-3)) / l2
	local e = math.exp(2 * st / 6)

	return 6 * (e - 1) / (e + 1)
end

-- One variation of a build: the parts summed with the ROUNDS gains, then pitched.
function GS.mixBuild(p, v)
	local picked, useBase = GS.layersFor(p)
	local parts = {}

	for _, id in ipairs(picked) do
		parts[#parts + 1] = layers[id]
	end

	if useBase then
		parts[#parts + 1] = bases[p.gun] or bases.rogue
	end

	local g = #parts <= 1 and 1 or #parts == 2 and 10 ^ (-3 / 20) or 10 ^ (-6 / 20)
	local n = 0

	for _, q in ipairs(parts) do
		n = math.max(n, q.n)
	end

	local y = alloc(n)

	for _, q in ipairs(parts) do
		local src, qn = q.y, q.n

		for i = 0, qn - 1 do
			y[i] = y[i] + src[i] * g
		end
	end

	local z, zn = GS.repitch(y, 2 ^ (GS.semitones(p) / 12), n)

	-- ROUNDS' two-stage shot: a 6 ms click (the base's first samples, high-passed by a difference), then the bang 25 ms
	-- later; then soft compression (tanh), as attempt 10.
	local base = bases[p.gun] or bases.rogue
	local cn, gap = math.floor(0.006 * SR), math.floor(0.025 * SR)
	local out = alloc(zn + gap)

	for i = 1, math.min(cn, base.n) - 1 do
		local w = 0.5 - 0.5 * math.cos(2 * math.pi * i / cn)

		out[i] = (base.y[i] - base.y[i - 1]) * w * 2.5
	end

	for i = 0, zn - 1 do
		out[gap + i] = z[i]
	end

	for i = 0, zn + gap - 1 do
		local e = math.exp(6 * out[i])

		out[i] = (e - 1) / (e + 1) / 3
	end

	return out, zn + gap
end

-- Variations of each registered build sound, and the last one each played.
local variants, lastVar = {}, {}

-- The name to play for a build's sound: one of its variations, never the same twice in a row.
function GS.pickVariant(name)
	local list = variants[name]

	if not list or #list < 2 then
		return name
	end

	local i = math.random(#list - 1)

	if i >= (lastVar[name] or 0) then
		i = i + 1
	end

	lastVar[name] = i

	return list[i]
end

-- Level (Tim 2026-11-07). No limiter: a tanh limiter (0.1.80-0.1.81) flattened the crack by ~7 dB and made the game
-- sound unlike the approved Python renders. Like the Python renders, one scale for every build: the plain Rogue
-- peaks at PEAK; a spikier build that would pass it is scaled down (never clipped). Loudness against the vanilla P89
-- (its file is -9 dBFS RMS over 0.3 s, played at volume 0.6) comes from the playback volume, at most 1.
local PEAK = 0.98
local P89_RMS_DB = -9.0 + 20 * math.log10(0.6)
local scale, volume

local function rmsDb(y, g, n)
	local e = 0

	for i = 0, n - 1 do
		e = e + (y[i] * g) ^ 2
	end

	return 10 * math.log10(e / n + 1e-20)
end

-- From the plain Rogue's render: the shared scale and the playback volume.
function GS.levelFrom(y, peak)
	scale = PEAK / math.max(1e-9, peak or GS.peak(y, N))
	volume = math.min(1, 10 ^ ((P89_RMS_DB - rmsDb(y, scale, math.floor(0.3 * SR))) / 20))

	return scale, volume
end

-- One build's samples at the shared scale (lower only if it would pass PEAK).
function GS.levelFor(y, n)
	return math.min(scale, PEAK / math.max(1e-9, GS.peak(y, n)))
end

local function register(name, y, n)
	local sd = H.love.sound.newSoundData(n, SR, 16, 1)

	local g = GS.levelFor(y, n)

	for i = 0, n - 1 do
		sd:setSample(i, y[i] * g)
	end

	local tpl = H.sound.getSoundData(H.template or "p89_fire")
	local data = {
		name = name,
		soundType = "static",
		volume = volume or (tpl and tpl.volume) or 0.6,
		maxDistance = tpl and tpl.maxDistance or 1000,
		fadeDistance = tpl and tpl.fadeDistance or 800,
		looping = false,
		pitchVariance = { 0.9857, 1.0145 }, -- +-0.25 semitone (ROUNDS); the variations do the rest
		volumeType = tpl and tpl.volumeType,
		sound = name,
	}

	H.register.newSoundData(data)

	local src = H.love.audio.newSource(sd)

	H.registered.soundChannels[name] = {}

	local c = H.sound.makeSoundContainer(H.sound.getSoundData(name), src)

	table.insert(H.registered.soundChannels[name], c)
	H.sound.duplicateContainers(c, 7, src) -- 8 voices: shots overlap now (a new one fades the last over 250 ms)
end

local function run()
	local budgetEnd = 0
	local function yield()
		if H.now() >= budgetEnd then
			coroutine.yield()
		end
	end

	work = coroutine.create(function()
		prepare(yield)

		if not scale and bases.rogue then
			-- The level from the plain Rogue Pistol's finished shot (click and compression included).
			local y, n = GS.mixBuild({ gun = "rogue", dmgRatio = 1, total = 1, rate = 1, speed = 1, shots = 1 }, 1)

			GS.levelFrom(y, GS.peak(y, n))
			H.log(string.format("pvp: gun sound scale %.3f, volume %.2f, layers ready", scale, volume))
		end

		while queue[1] do
			local key = table.remove(queue, 1)
			local job = jobs[key]
			local first = "rl_gun_" .. (#H.registered.soundDataList + 1)
			local list = {}
			local ok, err = pcall(function()
				for v = 1, VARIANTS do
					local z, n = GS.mixBuild(job.p, v)
					local name = v == 1 and first or first .. "_" .. v

					register(name, z, n)
					list[#list + 1] = name
				end
			end)

			if ok then
				ready[key] = first
				variants[first] = list

				local picked, useBase = GS.layersFor(job.p)

				H.log(string.format("pvp: gun sound %s ready (%s): %s%s, %+.1f st", first, key, table.concat(picked, "+"),
					useBase and (#picked > 0 and "+base" or "base") or "", GS.semitones(job.p)))
			else
				ready[key] = false
				H.log("pvp: gun sound failed " .. tostring(err))
			end

			jobs[key] = nil
			yield()
		end
	end)

	return function(budget)
		budgetEnd = H.now() + budget
	end
end

local setBudget

-- The fire sound name for these stats, or nil while it's still being made (queued on first ask).
function GS.request(p)
	local key = GS.key(p)
	local r = ready[key]

	if r ~= nil then
		return r or nil
	end

	if not jobs[key] then
		jobs[key] = { p = p }
		queue[#queue + 1] = key
	end

	return nil
end

-- Every frame: render for up to `budget` seconds.
function GS.tick(budget)
	if not (queue[1] or (work and coroutine.status(work) ~= "dead")) then
		return
	end

	if not work or coroutine.status(work) == "dead" then
		setBudget = run()
	end

	setBudget(budget or 0.002)

	local ok, err = coroutine.resume(work)

	if not ok then
		H.log("pvp: gun sound worker " .. tostring(err))
		work = nil
		queue = {}
	end
end

function GS.pending()
	return #queue
end

return GS
