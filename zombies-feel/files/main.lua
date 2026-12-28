-- Zombies: Feel Test. Guards on any campaign map become the dead.
-- What the design rests on (from watching v0.1 frame by frame):
--   contact  : an attack is a body thrown at you. Bodies cannot overlap in the physics (27 px), so the sprite leans in instead.
--   readable : arms spread + rising snarl -> aim locks -> commit. Every attack can be dodged and a miss costs the zombie more than you.
--   agency   : held is not a cutscene. You walk, shoot, and one key press (melee) breaks it.
--   bodies   : bullets change what a zombie can do (falls, crawls, limps); only the head is certain. Bodies on the floor are never safe.
--   quiet    : a small director leaves you alone for a while, then sends something. Noise is what really brings them.

local VERSION = "0.8.0"
local native = game._zfNative or mapEditor:getMapConfigFileData("boot.lua")
game._zfNative = native
local G = native and native.G
local husk = game._zfHusk or mapEditor:getMapConfigFileData("husk.lua")
game._zfHusk = husk
local hud = game._zfHud
if not hud then
	hud = mapEditor:getMapConfigFileData("hud.lua")
	if hud then hud.init({ G = G, path = function(n) return n end }) end
end
game._zfHud = hud
local glass = game._zfGlass or mapEditor:getMapConfigFileData("glass.lua")
game._zfGlass = glass
local skin = game._zfSkin
if not skin then
	skin = mapEditor:getMapConfigFileData("skin.lua")
	if skin then skin.init({ G = G, path = function(n) return n end }) end
end
game._zfSkin = skin
local prompt = game._zfPrompt
if not prompt then
	prompt = mapEditor:getMapConfigFileData("prompt.lua")
	if prompt then prompt.init({ G = G }) end
end
game._zfPrompt = prompt
local goon = actor.registeredByID.goon
local baseGoon = npcStates.registeredByID.base_goon_state
local baseState = npcStates.registeredByID.base_state

if not (G and goon and baseGoon and baseState) then
	error("zombies_feel: game classes missing")
end
if husk then husk.init({ G = G }) end
local ENV = G.getfenv(1)

-- Tuning. px, px/s, seconds. 30.5 px = 1 m. WANDER/WALK/HURRY/RUN/CRAWL are game move speeds: real speed is about double.
local T = {
	TOTAL = 32, RUNNERS = 0.12, FEIGN = 7, DECOY = 5, -- FEIGN: lying down, will get up. DECOY: really dead. A blood pool tells them apart.
	HP = { walker = 165, runner = 85 }, POISE = { walker = 150, runner = 75 }, POISE_BACK = 45,
	WANDER = 13, WALK = 34, HURRY = 56, HURRY_AT = 190, RUN = 96, CRAWL = 15,
	SIGHT = 380, SENSE = 34, MEMORY = 2.6, CALL = 150, FRENZY = 300,
	NOTICE = { 0.5, 0.95 },

	ATTACKERS = 3, HOLDERS = 2, COOLDOWN = { 0.3, 0.9 }, ORBIT = 52,
	GRAB_AT = 66, GRAB_WINDUP = 0.56, GRAB_V = 235, GRAB_T = 0.26,
	SWIPE = 0.3, SWIPE_AT = 44, SWIPE_WINDUP = 0.34, SWIPE_V = 150, SWIPE_T = 0.16, SWIPE_DMG = 13,
	TACKLE_AT = { 62, 135 }, TACKLE_WINDUP = 0.44, TACKLE_V = 345, TACKLE_T = 0.42, TACKLE_DMG = 21, TACKLE_KNOCK = 290,
	LOCK = 0.15, REACH = 33, MISS = 0.95, HIT_REST = 0.55, KNOCK = 110,
	HOLD_SPEED = { 0.55, 0.32, 0.18 }, FIRST_BITE = 0.8, BITE_EVERY = 1.0, BITE = 17, HOLD_REST = 1.1,
	SHOVE_V = 270, SHOVE_COOL = 1.1, STOMP_AT = 44,

	ZONE = { head = 2.6, torso = 0.5, leg = 0.4, limb = 0.4 },
	HEAD_IN = { 3, 0.07, 6, 0.035 }, STEADY = 2, -- head chance by distance from the centre line; x STEADY once you stand still for 0.4 s, x 0.5 running
	LEG = 0.2, FAKE = 0.24, FAKE_HP = 45, DOWN = { 1.2, 2.6 }, RISE = 1.0,
	SEP = 25,
	CALM = { 50, 85 }, CUE = { 24, 42 }, PEAK = 70, LAMP = 55,
	RUN_OUT = 7, REST = 9, SHOVE_COST = 0.24, STOMP_COST = 0.2, HIT_COST = 0.1, -- stamina: seconds of sprint, seconds to get it all back
}

local STATE = "zf_zombie"
local KEEP = {
	[STATE] = true, goon_dead = true, goon_choked = true, goon_cut_throat = true, goon_receive_throat_cut = true,
	goon_subdued = true, goon_tazed = true, goon_waking_up = true, goon_hit_by_object = true, goon_burning = true, goon_inside_dumpster = true,
	goon_cutscene = true,
}
local ALLOW = {
	onEntered = true, onLeave = true, onVisionRangeSet = true, onEnteredVisionUpdate = true, onEnteredSpeedUpdate = true,
	onMapEditorStateSet = true, onExperienceLevelChanged = true, onWeaponSet = true, onDifficultyChanged = true,
	onCoverPointSet = true, onCoverPointRemoved = true, onPatrolRouteSet = true, onFinalizedLevelStart = true,
	onDie = true, onUnconscious = true, onBackChoke = true, onBackKill = true,
	onHitTaser = true, onHitTranquilizer = true, onHitRubberSlug = true,
}

local random, sin, cos, atan2, sqrt, pi = math.random, math.sin, math.cos, math.atan2, math.sqrt, math.pi
local min, max, abs, exp = math.min, math.max, math.abs, math.exp
local ONCE, LOOP = tdas.ANIMATION_TYPES.PLAYONCE, tdas.ANIMATION_TYPES.LOOP
local LEGS, TORSO = playerAvatar.SECTIONS.LEGS, playerAvatar.SECTIONS.TORSO
local function rnd(a, b) return a + random() * (b - a) end
local function noop() end
local function angDiff(a, b) return abs((a - b + pi) % (2 * pi) - pi) end

local logged = {}
local function logOnce(what, err)
	if not logged[what] then
		logged[what] = true
		G.love.filesystem.append("zf_log.txt", VERSION .. " " .. what .. ": " .. tostring(err) .. "\n")
	end
end

local function guard(what, f, ...)
	local g = G.love.graphics
	local depth = g.getStackDepth()
	local ok, err = pcall(f, ...)
	if not ok then
		while g.getStackDepth() > depth do g.pop() end -- a failed draw must not leave its push behind, that crashes the game later
		logOnce(what, err)
	end
	return ok and err
end

-- one-player module state; reset() on every level (re)start
local run
local function reset()
	run = {
		list = {}, attackers = {}, held = {}, stam = 1, stamT = 0, pantT = 0, dark = 0, dim = 0, slides = {}, later = {}, clock = 0, kx = 0, ky = 0, drag = 0, holdRest = 0, shoveCool = 0, shake = 0,
		still = 0, stomps = 0, voices = 0, scream = -9, int = 0, phase = "calm", phaseT = rnd(18, 28), cueT = 8, lampT = 20, heartT = 0, near = 1e9,
		stats = { windup = 0, hit = 0, miss = 0, hold = 0, bite = 0, shove = 0, down = 0, crawl = 0, head = 0, fake = 0, stomp = 0, cue = 0, tackle = 0 },
	}
end
reset()

local function isZ(a) return a.IDLE_STATE == "goon_idle" and not a.missionFailureOnDeath end
local function gone(a) return a.dead or a.unconscious or a.IN_DEATH_QUEUE or a.health <= 0 or a._isValid == false end

---------------------------------------------------------------- sound

local VOICES = { idle = 8, notice = 5, shriek = 4, attack = 6, hurt = 6, die = 4, bite = 4, gore = 4, shuffle = 8, slam = 4, heart = 1, far = 4 }
local REACHES = { shuffle = 260, idle = 480, far = 1500, notice = 900, shriek = 1000 }
if not sound.getSoundData("zf_idle") then
	for name, n in pairs(VOICES) do
		local files = {}
		for i = 1, n do files[i] = "sounds/" .. name .. i .. ".ogg" end
		guard("sound " .. name, register.newSoundData, {
			name = "zf_" .. name, sound = files, soundType = "static", looping = false, volume = 0.8,
			fadeDistance = name == "heart" and 1e5 or 130, maxDistance = REACHES[name] or 620, volumeType = sound.VOLUME_TYPES.EFFECTS,
		}, name == "shuffle" and 2 or 1)
	end
end

local contain = game._zfContain
if not contain then
	contain = mapEditor:getMapConfigFileData("containment.lua")
	if contain then
		guard("mask init", contain.init, { G = G, glass = glass, guard = guard, path = function(n) return n end, run = function() return run end })
		guard("mask sounds", contain.sounds)
	end
	game._zfContain = contain
end

local MUFFLED = { type = "lowpass", volume = 0.6, highgain = 0.12 }

local function clearLine(a, p)
	local fx = p:runGenericRaycast(p.x, p.y, a.x, a.y, a, actor.DEFAULT_VIEWRAY_MASK).fixture
	if not fx or fx == a:getFixture() then return true end
	local u = fx.getUserData and fx:getUserData()
	return type(u) == "table" and u._zf ~= nil -- another zombie in between hides nothing
end

local function snd(name, a, vol, pitch)
	if not sound.getSoundData(name) then return end
	return sound:playWorld(name, a, a.x, a.y, vol, pitch)
end

-- everything a zombie's throat does goes through here: capped, pitched per zombie, muffled behind walls
local function say(a, z, what, vol, pitch, force)
	if not force and (run.voices >= 3 or z.clock < (z.mute or 0)) then return end
	run.voices = run.voices + 1
	z.mute = z.clock + (what == "idle" and 1.8 or 0.5)
	local c = snd("zf_" .. what, a, vol, z.pitch * (pitch or 1) * rnd(0.94, 1.06))
	local p = game.playerActor
	if type(c) == "table" and c.setFilter and p and not clearLine(a, p) then guard("muffle", c.setFilter, c, MUFFLED) end
end

---------------------------------------------------------------- juice

local hitstopUntil
local function hitstop(s)
	if game.getSloMo() or hitstopUntil then return end
	run.oldScale = game.timescale
	game.timescale = 0.05
	hitstopUntil = G.love.timer.getTime() + s
end

local function kick(nx, ny, power)
	camera:addRecoil(nx * power, ny * power)
	run.shake = max(run.shake, power)
end

local function later(t, f) run.later[#run.later + 1] = { t, f } end

local function hurtScreen(k)
	local h = playerActor.hurtEffectState
	if h then h.intensity = max(h.intensity or 0, k) end
end

local function gibs(a, nx, ny, lo, hi, force)
	local lists = actor.gibs
	if not (gibGenerator and lists) then return end
	gibGenerator:emit(lists[random(#lists)], { spread = 55, force = force, amount = { lo, hi }, velocityVariance = { 0.3, 1 } },
		{ x = a.x, y = a.y, xNormal = nx, yNormal = ny, angle = atan2(ny, nx) })
end

local function spray(x, y, ang)
	local i = game.worldObject:getHitImpactBuffer():retrieve()
	i:setImpactType(4)
	i:setPos(x, y)
	i:setAngle(ang - math.pi / 2)
	i:onPlacedIntoMap()
end

local function pool(a, x, y) guard("pool", a.createBlood, a, "death_1_blood", x or 0, y or 0) end

local function drip(a)
	local d = objects.create("blood_droplet")
	d:setPos(a.x + rnd(-4, 4), a.y + rnd(-4, 4))
	d:assignID()
	d:setOwner(a)
	d:onPlacedIntoMap()
	d:pickSprite()
end

---------------------------------------------------------------- one zombie

local function zf(a)
	local z = a._zf
	if not z then
		local kind = random() < T.RUNNERS and "runner" or "walker"
		z = {
			kind = kind, mode = "wander", t = rnd(0, 3), clock = 0, phase = rnd(0, 6.28), look = rnd(0, 0.25), cool = 0, groan = rnd(20, 120), repath = 0,
			mul = rnd(0.72, 1.3), limp = rnd(0.25, 1), cad = rnd(4.2, 6.4), lean = rnd(-13, 13), size = rnd(0.95, 1.07), side = random() < 0.5 and -1 or 1,
			arms = random() < 0.55, pitch = kind == "runner" and rnd(1, 1.15) or rnd(0.78, 1.08), poise = T.POISE[kind], legs = 0, twitch = rnd(1, 6),
			roll = 0, off = 0, ox = 0, oy = 0, sx = 1, sy = 1, jx = 0, jy = 0, jr = 0, dOff = 0, dRoll = 0, dSx = 1, dSy = 1, slow = 0,
		}
		a._zf = z
	end
	return z
end

-- Modes only set targets (off = lean along aim, roll, sx, sy); this blends to them, so nothing ever snaps, and adds hit jerks on top.
local function draw(a, z, dt)
	local k = 1 - exp(-(z.snap or 16) * dt)
	z.dOff, z.dRoll = z.dOff + (z.off - z.dOff) * k, z.dRoll + (z.roll - z.dRoll) * k
	z.dSx, z.dSy = z.dSx + (z.sx - z.dSx) * k, z.dSy + (z.sy - z.dSy) * k
	local f = exp(-11 * dt)
	z.jx, z.jy, z.jr = z.jx * f, z.jy * f, z.jr * f
	local g = z.aim or math.rad(a.viewAngle)
	a.avatar.drawOffX = cos(g) * z.dOff + z.ox + z.jx
	a.avatar.drawOffY = sin(g) * z.dOff + z.oy + z.jy
	a.avatar:setRenderScale(z.dSx * z.size, z.dSy * z.size)
	a:setUpdated(true)
end

local function neutral(z) z.off, z.roll, z.ox, z.oy, z.sx, z.sy, z.snap = 0, 0, 0, 0, 1, 1, nil end

local function frozen(a, id, cycle)
	a:setAnimation(id, 0.001, LOOP, true)
	a.avatar:setCycle(TORSO, cycle)
end

local function reach(a, z, on)
	if on == z.reaching then return end
	z.reaching = on
	if on then frozen(a, a.ANIM_UNARMED_TAKE_ITEM, 0.42) else a:goToAimAnimation() end
end

local function release(a)
	run.attackers[a] = nil
	if run.held[a] then
		run.held[a] = nil
		run.holdRest = T.HOLD_REST
	end
end

local function setMode(a, z, mode, t)
	z.mode, z.t = mode, t or 0
	z.aim = (mode == "windup" or mode == "lunge" or mode == "rest" or mode == "hold") and z.aim or nil
	neutral(z)
end

local function free(a) a:setVelocityDamping(30) end

local function lie(a, z, anim, rate)
	z.lying, z.reaching = true, nil
	a:setPath(nil)
	a.avatar:setSectionState(LEGS, false)
	a:setStandState(actor.POSITION_STATE.PRONE)
	a:setBulletHeight(190) -- a shot aimed at the floor in front of you should hit what lies there
	a:setAnimation(anim, rate, ONCE, true)
end

local function stand(a, z)
	z.lying, z.reaching = nil, nil
	a:setStandState(actor.POSITION_STATE.STAND)
	a.avatar:setSectionState(LEGS, true)
	a:goToAimAnimation()
end

local function knockDown(a, z, nx, ny, v, t)
	if z.lying then return end
	release(a)
	local facing = math.rad(a.viewAngle)
	local dot = cos(facing) * nx + sin(facing) * ny
	z.fall = dot > 0.45 and "FORWARD" or dot < -0.45 and "BACKWARD" or "SIDE"
	setMode(a, z, "down", t or rnd(T.DOWN[1], T.DOWN[2]))
	lie(a, z, a["ANIM_KNOCKDOWN_" .. z.fall], 1.9)
	a:setVelocityDamping(6)
	z.kx, z.ky, z.kt = nx * v, ny * v, 0.3
	z.poise = T.POISE[z.kind]
	run.stats.down = run.stats.down + 1
	later(0.22, function() if a._zf == z then snd("body_fall", a, 0.9, rnd(0.8, 1)) end end)
end

local function stagger(a, z, nx, ny, v, t)
	if z.lying then return end
	release(a)
	free(a)
	reach(a, z, false)
	a:setPath(nil)
	setMode(a, z, "stagger", t)
	z.kx, z.ky, z.kt = nx * v, ny * v, 0.2
end

local LOOKS = { "bandit1", "bandit2", "bandit3", "bandit4", "truck", "motor", "police", "bodyg" }

local function strip(a, z)
	z.ready = true
	if a.weapon then a:setWeapon(nil) end
	guard("items", a.removeItems, a) -- radio and flashlight: an EMP makes them crackle and flicker
	guard("light", a.setLightSource, a, nil)
	guard("patrol", a.clearPatrolRoute, a)
	guard("patrol2", a.clearRelaxedPatrolRoute, a)
	a:setupHealth(T.HP[z.kind], T.HP[z.kind])
	a.skinColor = z.kind == "runner" and { 0.02, 0.45, 0.6 } or { rnd(0.2, 0.3), rnd(0.25, 0.45), rnd(0.45, 0.62) } -- h, s, v
	if husk and husk.on and not z.husk then husk.dress(a, z) end
	a.animVar = LOOKS[random(#LOOKS)]
	local d = rnd(0.72, 1)
	z.tint = z.kind == "runner" and { r = 235, g = 150, b = 135, a = 255 } or { r = 180 * d, g = 200 * d, b = 155 * d, a = 255 }
	for _, an in ipairs(a.avatar.animationsList) do an.color, an.setColor = z.tint, noop end -- the game darkens a corpse; ours keep their colour
	guard("skin", a.avatar.onSkinColorChanged, a.avatar, a.skinColor)
	guard("look", a.avatar.updateVariantFrames, a.avatar)
	a:setStandState(actor.POSITION_STATE.STAND) -- a save can hold one that was lying down
	a.avatar:setSectionState(LEGS, true)
	a:goToAimAnimation()
	if z.feign then
		a:setViewAngle(rnd(-180, 180))
		setMode(a, z, "feign", 0)
		lie(a, z, random() < 0.5 and a.ANIM_UNCONSCIOUS_STILL or a.ANIM_DEATH_1_STILL, 1)
		if z.feign == "dead" then pool(a, rnd(-6, 6), rnd(-6, 6)) end
	end
end

local function steer(a, z, nx, ny, spd)
	if a.path then a:setPath(nil) end
	for i = 1, #run.list do
		local o = run.list[i]
		if o ~= a and not o._zf.lying then
			local dx, dy = a.x - o.x, a.y - o.y
			local d2 = dx * dx + dy * dy
			if d2 < T.SEP * T.SEP and d2 > 0.01 then
				local d = sqrt(d2)
				local w = (1 - d / T.SEP) * 1.4
				nx, ny = nx + dx / d * w, ny + dy / d * w
			end
		end
	end
	local l = sqrt(nx * nx + ny * ny)
	if l < 0.05 then return end
	a:setMoveSpeed(spd)
	a:moveInDirection(nx / l, ny / l, atan2(ny, nx))
end

-- One good leg, one that drags: a push, then a near stop while the body tips over the bad side.
local function lurch(z, spd, dt)
	if z.kind == "runner" then
		z.roll = sin(z.clock * 13 + z.phase) * 9 + z.lean * 0.5
		return spd * (z.legs > 0 and 0.6 or 1)
	end
	z.hitch = (z.hitch or rnd(1, 5)) - dt
	if z.hitch < 0 then
		z.roll = z.lean + z.side * 22
		if z.hitch > -0.28 then return spd * 0.05 end
		if z.hitch < -0.45 then z.hitch = rnd(1.5, 6) end
		return spd * 2.6
	end
	z.phase = z.phase + dt * z.cad * (0.55 + spd / 60)
	local s = sin(z.phase)
	local limp = min(1.2, z.limp + z.legs * 0.4)
	z.roll = z.lean + s * (8 + 10 * limp) * z.side
	local g = z.phase * 0.5
	z.ox, z.oy = cos(g) * 1.6 * limp, sin(g) * 1.6 * limp
	return spd * z.mul * max(0.22, 1 + s * 0.75 * limp) * (z.legs > 0 and 0.7 or 1) * (z.slow > 0 and 0.25 or 1)
end

local function pathTo(self, a, z, x, y, dt)
	z.repath = z.repath - dt
	if z.repath > 0 then return end
	z.repath = rnd(0.5, 0.9)
	local gx, gy = a.grid:worldToGrid(x, y)
	if gx == z.gx and gy == z.gy and a.path then return end
	z.gx, z.gy = gx, gy
	a:setPathID(G.pathComputeQueue:addToQueue(a:getPathID(), a, a, gx, gy, self:getPathTileValueOverrides()))
end

-- They go to where the noise was, not to you, and the further away, the worse they place it.
local function investigate(a, z, x, y, delay)
	if z.mode ~= "wander" and z.mode ~= "search" then return end
	local e = min(130, sqrt((a.x - x) ^ 2 + (a.y - y) ^ 2) * 0.16) + 15
	setMode(a, z, "search", rnd(14, 24))
	z.gox, z.goy, z.repath, z.probes = x + rnd(-e, e), y + rnd(-e, e), delay or rnd(0.1, 1.2), random(2, 4)
end

local function call(a, x, y, r)
	for i = 1, #run.list do
		local o = run.list[i]
		if o ~= a and (o.x - a.x) ^ 2 + (o.y - a.y) ^ 2 < r * r then investigate(o, zf(o), x, y) end
	end
end

local function openTile(a, x, y)
	local gx, gy = a.grid:worldToGrid(x, y)
	return not a.grid:outOfBounds(gx, gy) and game.worldObject:getPFGridValue(a.grid:getTileIndex(gx, gy)) == 0
end

-- low walls and desks stop feet, not eyes: no progress for half a second means walk round it
local function blocked(a, z, d)
	if z.clock - (z.stuckT or 0) > 0.5 then
		if z.sees and d > 48 and z.stuckX and z.clock - z.stuckT < 0.8 and (a.x - z.stuckX) ^ 2 + (a.y - z.stuckY) ^ 2 < (z.noLegs and 2 or 5) ^ 2 then
			z.detour, z.repath = z.clock + 1.5, 0
		end
		z.stuckT, z.stuckX, z.stuckY = z.clock, a.x, a.y
	end
	return z.clock < (z.detour or 0)
end

local function knows(z, p)
	z.seenAt, z.gox, z.goy = z.clock, p.x, p.y
end

local function perceive(self, a, z, p, d, dt)
	z.look = z.look - dt
	z.since = (z.since or 0) + dt
	if z.look > 0 then return end
	local since = z.since
	z.since = 0
	z.look = rnd(0.12, 0.22) + (d > 500 and 0.3 or 0)
	z.sees = false
	if p.dead or d > T.SIGHT or p.invisible then return end -- invisible: in a vent or closet
	if d < T.SENSE or z.mode == "chase" or z.mode == "crawl" then
		z.sees = clearLine(a, p)
	else
		-- not a switch: it needs a moment to make you out. Far, dark and standing still buys you time
		if self:checkVisionRaw(p) then
			local need = (0.35 + 2.4 * d / T.SIGHT) * (1.7 - min(1, p:getVisibility() or 1)) * (run.still < 0 and 0.55 or run.still > 0.4 and 1.6 or 1)
			z.aware = (z.aware or 0) + since / need
		else
			z.aware = max(0, (z.aware or 0) - since * 0.3)
		end
		z.sees = z.aware >= 1
		if not z.sees and z.aware > 0.45 and not z.wary then -- stops and turns its head: your last chance to get out of its sight
			z.wary = true
			a:setPath(nil)
			a:setTurnSpeed(70)
			a:setTargetViewAngle(math.deg(atan2(p.y - a.y, p.x - a.x)))
			if z.mode == "wander" then z.t = max(z.t, 3) else z.pause = 1.5 end
		elseif z.aware < 0.2 then z.wary = nil end
	end
	if not z.sees then return end
	knows(z, p)
	z.aware, z.wary = 0, nil
	if z.mode == "wander" or z.mode == "search" then
		a:setPath(nil)
		reach(a, z, false)
		setMode(a, z, "notice", z.kind == "runner" and 0.75 or rnd(T.NOTICE[1], T.NOTICE[2]))
	end
end

---------------------------------------------------------------- hurting the player

local function hurt(a, p, dmg, nx, ny)
	p:takeDamage(dmg, actor.DAMAGE_TYPE.MELEE, a, a)
	run.int = min(100, run.int + dmg * 1.5)
	hurtScreen(0.75)
	call(a, p.x, p.y, T.FRENZY)
	pool(p, nx * 14, ny * 14)
	if dmg > 8 and run.clock - (run.crackT or -9) > 2.5 then -- one blow, one crack: a flurry of bites must not blind you
		run.crackT = run.clock
		glass.hit(nx, ny, dmg)
		snd("glass_break", p, 0.35, rnd(1.5, 1.8))
	end
end

local function push(nx, ny, v) run.kx, run.ky = nx * v, ny * v end

local function count(t)
	local n = 0
	for a in pairs(t) do
		if gone(a) then t[a] = nil else n = n + 1 end
	end
	return n
end

local function startHold(a, z, p)
	run.held[a] = true
	run.stats.hold = run.stats.hold + 1
	local g = z.aim
	setMode(a, z, "hold", T.FIRST_BITE)
	z.aim, z.bitten, z.snap, z.bites = g, false, 26, 0
	z.lying, z.reaching = nil, nil
	frozen(a, playerAvatar.ANIM_KILL_GOON, 0.12)
	snd("grab_body", a, 6, 0.8)
	snd("impact_player", p, 0.5, 0.7)
	kick(cos(g), sin(g), 1.4)
	hurtScreen(0.35)
end

local function connect(a, z, p)
	local nx, ny = cos(z.aim), sin(z.aim)
	free(a)
	a.body:setLinearVelocity(0, 0)
	run.attackers[a] = nil
	if z.attack == "grab" and run.holdRest <= 0 and count(run.held) < T.HOLDERS then
		startHold(a, z, p)
		return
	end
	run.stats.hit = run.stats.hit + 1
	if z.attack == "tackle" then
		run.stats.tackle = run.stats.tackle + 1
		hurt(a, p, T.TACKLE_DMG, nx, ny)
		push(nx, ny, T.TACKLE_KNOCK)
		snd("zf_slam", p, 1, 1.1)
		hitstop(0.05)
		kick(nx, ny, 3)
		z.lying = nil
		knockDown(a, z, nx, ny, 60, 1.2)
		a:setAnimation(a.ANIM_KNOCKDOWN_FORWARD, 0.001, LOOP, true) -- already in the air: land, do not start the fall again
		a.avatar:setCycle(TORSO, 0.97)
		return
	end
	hurt(a, p, T.SWIPE_DMG, nx, ny)
	push(nx, ny, T.KNOCK)
	snd("impact_player", p, 1, rnd(0.8, 0.95))
	snd("melee_hit_elbow", a, 0.9, rnd(0.65, 0.8))
	kick(nx, ny, 1.6)
	setMode(a, z, "rest", T.HIT_REST)
end

---------------------------------------------------------------- what they do

local tick = {}

function tick.wander(self, a, z, p, d, ang, dt)
	reach(a, z, false)
	z.t = z.t - dt
	if a.path then
		a:setMoveSpeed(lurch(z, T.WANDER, dt))
	else
		z.roll = z.lean + sin(z.clock * 1.1 + z.phase) * 6 -- sways on the spot
	end
	if z.t > 0 then return end
	z.t = rnd(3, 10)
	if random() < 0.7 then
		z.t = rnd(6, 28)
		a:setPath(nil)
		a:setTurnSpeed(60)
		a:setTargetViewAngle(a.viewAngle + rnd(-100, 100))
		return
	end
	local w, r = rnd(0, 2 * pi), rnd(40, 170)
	if openTile(a, a.x + cos(w) * r, a.y + sin(w) * r) then
		a:setTurnSpeed(130)
		z.repath = 0
		pathTo(self, a, z, a.x + cos(w) * r, a.y + sin(w) * r, dt)
	end
end

-- it has seen something: stops dead, the head comes round, then it screams and the others hear
function tick.notice(self, a, z, p, d, ang, dt)
	local before = z.t
	z.t = z.t - dt
	a:setTurnSpeed(300)
	a:setTargetViewAngle(math.deg(ang))
	z.roll = z.lean + (random() < 0.2 and rnd(-24, 24) or 0)
	z.sy = 1.05
	if before > 0.42 and z.t <= 0.42 then
		if z.kind == "runner" then
			say(a, z, "shriek", 1.3, 1, true)
			call(a, p.x, p.y, T.CALL * 1.6)
		elseif z.quiet == nil then
			z.quiet = random() < 0.5
		end
		if z.kind == "runner" or z.quiet then -- some just come, without a word
		elseif run.clock - run.scream > 6 then
			run.scream = run.clock
			say(a, z, "notice", 1.2, 1, true)
			call(a, p.x, p.y, T.CALL)
		else
			say(a, z, "attack", 0.7, 0.8)
		end
	end
	if z.t <= 0 then setMode(a, z, "chase") end
end

function tick.search(self, a, z, p, d, ang, dt)
	reach(a, z, false)
	z.t = z.t - dt
	if z.pause and z.pause > 0 then
		z.pause = z.pause - dt
		z.roll = z.lean + sin(z.clock * 2.3) * 8
		return
	end
	a:setTurnSpeed(220)
	a:setMoveSpeed(lurch(z, z.kind == "runner" and T.RUN * 0.55 or T.WALK, dt))
	if z.t <= 0 then
		setMode(a, z, "wander", rnd(0, 2))
		return
	end
	if (z.gox - a.x) ^ 2 + (z.goy - a.y) ^ 2 < 34 ^ 2 then
		z.probes = (z.probes or 0) - 1
		if z.probes < 0 then
			setMode(a, z, "wander", rnd(1, 4))
			return
		end
		-- nothing here: looks round, then tries another spot close by
		a:setPath(nil)
		z.pause = rnd(0.7, 2)
		a:setTargetViewAngle(a.viewAngle + rnd(-120, 120))
		for _ = 1, 6 do
			local w, r = rnd(0, 2 * pi), rnd(60, 190)
			if openTile(a, z.gox + cos(w) * r, z.goy + sin(w) * r) then
				z.gox, z.goy = z.gox + cos(w) * r, z.goy + sin(w) * r
				break
			end
		end
		return
	end
	pathTo(self, a, z, z.gox, z.goy, dt)
end

local function startAttack(a, z, kind, windup, ang)
	run.attackers[a] = true
	run.stats.windup = run.stats.windup + 1
	a:setPath(nil)
	reach(a, z, false)
	z.attack = kind
	setMode(a, z, "windup", windup * rnd(0.92, 1.1))
	z.len, z.aim = z.t, ang
	if kind == "swipe" then
		a:setAnimation(random() < 0.5 and a.ANIM_UNARMED_MELEE_R or a.ANIM_UNARMED_MELEE_L, 0.4 / z.t, ONCE, true)
	else
		frozen(a, playerAvatar.ANIM_GRAB_BODY, 0.16) -- both arms wide open: this one is going to grab you
	end
	-- the sample rises for about 0.6 s, so it ends when the lunge starts
	say(a, z, "attack", kind == "swipe" and 1 or 1.1, 0.57 / (z.t * z.pitch), true)
end

function tick.chase(self, a, z, p, d, ang, dt)
	if p.dead or z.clock - (z.seenAt or 0) > T.MEMORY then
		local vx, vy = p.body:getLinearVelocity()
		setMode(a, z, "search")
		investigate(a, z, (z.gox or p.x) + vx * 0.5, (z.goy or p.y) + vy * 0.5, 0)
		return
	end
	local runner = z.kind == "runner"
	local spd = lurch(z, runner and T.RUN or (d < T.HURRY_AT and T.HURRY or T.WALK), dt)
	a:setTurnSpeed(runner and 420 or 210)
	reach(a, z, not runner and z.arms and z.sees and d < 150)
	z.cool = z.cool - dt

	local round = z.cool <= 0 and blocked(a, z, d)
	if not z.sees or d > 260 or round then
		a:setMoveSpeed(spd)
		pathTo(self, a, z, z.gox or p.x, z.goy or p.y, dt)
		return
	end

	a:setTargetViewAngle(math.deg(ang))
	if z.cool <= 0 and count(run.attackers) < T.ATTACKERS and z.slow <= 0 then
		if runner then
			if d > T.TACKLE_AT[1] and d < T.TACKLE_AT[2] then return startAttack(a, z, "tackle", T.TACKLE_WINDUP, ang) end
			if d < T.SWIPE_AT then return startAttack(a, z, "swipe", T.SWIPE_WINDUP, ang) end
		else
			local swipe = z.nextSwipe or run.holdRest > 0
			if swipe and d < T.SWIPE_AT then
				z.nextSwipe = random() < T.SWIPE
				return startAttack(a, z, "swipe", T.SWIPE_WINDUP, ang)
			elseif not swipe and d < T.GRAB_AT and count(run.held) < T.HOLDERS then
				z.nextSwipe = random() < T.SWIPE
				return startAttack(a, z, "grab", T.GRAB_WINDUP, ang)
			end
		end
	end

	if z.cool > 0 and d < T.ORBIT + 22 then
		-- not its turn: drifts round you instead of queueing, which is what closes the way out
		local r = max(-1, min(1, (d - T.ORBIT) / 14))
		steer(a, z, cos(ang) * r - sin(ang) * z.side * 0.9, sin(ang) * r + cos(ang) * z.side * 0.9, spd * 0.7)
	elseif d > 29 then
		local bend = z.side * min(0.6, d / 420) * (0.6 + 0.4 * sin(z.clock * 0.9 + z.phase))
		steer(a, z, cos(ang + bend), sin(ang + bend), spd)
	end
end

function tick.windup(self, a, z, p, d, ang, dt)
	z.t = z.t - dt
	local k = 1 - max(0, z.t) / z.len
	if z.t > T.LOCK then
		a:setTurnSpeed(240)
		a:setTargetViewAngle(math.deg(ang))
		z.aim = math.rad(a.viewAngle)
	else
		a:setTargetViewAngle(math.deg(z.aim))
	end
	local e = 1 - (1 - k) * (1 - k)
	local deep = z.attack == "tackle" and 1.5 or z.attack == "swipe" and 0.6 or 1
	z.off, z.sx, z.sy = -7 * e * deep, 1 + 0.1 * e * deep, 1 - 0.08 * e * deep
	z.roll = z.lean * (1 - e) + (z.t < T.LOCK and rnd(-7, 7) or 0)
	if d < 48 and z.t > T.LOCK then a.body:setLinearVelocity(-cos(ang) * 40, -sin(ang) * 40) end
	if z.t <= 0 then
		local g = z.aim
		setMode(a, z, "lunge", z.attack == "tackle" and T.TACKLE_T or z.attack == "swipe" and T.SWIPE_T or T.GRAB_T)
		z.aim, z.snap, z.len = g, 40, z.t
		a:setVelocityDamping(2)
		if z.attack == "swipe" then
			a:setAnimation(a.ANIM_UNARMED_MELEE_R, 1 / (T.SWIPE_T * 1.8), ONCE, true)
		elseif z.attack == "tackle" then
			lie(a, z, a.ANIM_KNOCKDOWN_FORWARD, 1.5) -- throws its whole body: the fall is the attack
		end
		snd("melee_swing", a, 2, 0.65)
	end
end

function tick.lunge(self, a, z, p, d, ang, dt)
	z.t = z.t - dt
	local v = z.attack == "tackle" and T.TACKLE_V or z.attack == "swipe" and T.SWIPE_V or T.GRAB_V
	a.body:setLinearVelocity(cos(z.aim) * v, sin(z.aim) * v)
	z.off, z.sx, z.sy = 5, 0.94, 1.12
	if d < T.REACH + (z.attack == "swipe" and 5 or 0) and angDiff(ang, z.aim) < 1.05 and not p.dead then
		connect(a, z, p)
	elseif z.t <= 0 then
		run.stats.miss = run.stats.miss + 1
		release(a)
		if z.attack == "tackle" then
			-- flies past and lands on its face: the best moment to stomp it, or run
			z.lying = nil
			knockDown(a, z, cos(z.aim), sin(z.aim), 190, 1.5)
			a:setAnimation(a.ANIM_KNOCKDOWN_FORWARD, 0.001, LOOP, true)
			a.avatar:setCycle(TORSO, 0.97)
		else
			a:setVelocityDamping(8)
			local g = z.aim
			setMode(a, z, "rest", z.attack == "swipe" and 0.6 or T.MISS)
			z.aim, z.missed = g, true
		end
	end
end

function tick.rest(self, a, z, p, d, ang, dt)
	z.t = z.t - dt
	if z.missed and z.t < 0.6 then free(a) end
	z.off = z.missed and 7 * min(1, z.t / 0.4) or 0
	z.roll = z.side * (z.missed and 30 or 10) * min(1, z.t / 0.5)
	if z.t <= 0 then
		free(a)
		z.missed = nil
		z.cool = rnd(T.COOLDOWN[1], T.COOLDOWN[2])
		a:goToAimAnimation()
		z.reaching = nil
		setMode(a, z, "chase")
	end
end

function tick.stagger(self, a, z, p, d, ang, dt)
	z.t = z.t - dt
	z.roll = z.side * 26 * max(0, min(1, z.t / 0.3))
	if z.t <= 0 then
		z.cool = max(z.cool, 0.3)
		setMode(a, z, "chase")
	end
end

-- hanging on you: pressed against your body, arms round you, working its way to the bite
function tick.hold(self, a, z, p, d, ang, dt)
	if p.dead or d > 62 or not run.held[a] then
		release(a)
		a:goToAimAnimation()
		z.reaching = nil
		setMode(a, z, "rest", 0.5)
		return
	end
	z.aim = ang
	a:setTurnSpeed(900)
	a:setTargetViewAngle(math.deg(ang))
	local vx, vy = p.body:getLinearVelocity()
	local pull = max(-60, min(160, (d - 27) * 12))
	a.body:setLinearVelocity(vx + cos(ang) * pull, vy + sin(ang) * pull)
	z.t = z.t - dt
	local rear = max(0, min(1, (0.4 - z.t) / 0.25)) -- head comes back just before it goes in
	z.off = 4 - 7 * rear
	z.roll = sin(z.clock * 21 + z.phase) * 7
	if z.bite and z.bite > 0 then
		z.bite = z.bite - dt
		z.off, z.sy = 10, 1.12
	else
		z.sy = 1
	end
	if z.t <= 0 then
		z.t, z.bite, z.bitten = max(0.7, T.BITE_EVERY - 0.15 * z.bites), 0.16, true
		run.stats.bite = run.stats.bite + 1
		hurt(a, p, T.BITE + 5 * min(z.bites, 2), cos(ang), sin(ang))
		z.bites = z.bites + 1
		say(a, z, "bite", 1.3, 1, true)
		spray(p.x, p.y, ang + pi)
		kick(cos(ang), sin(ang), 1.8)
	end
end

function tick.down(self, a, z, p, d, ang, dt)
	z.t = z.t - dt
	if z.t < 0.9 and not z.kt then z.ox = rnd(-0.7, 0.7) end -- stirs before it moves
	if z.t > 0 then return end
	free(a)
	if z.noLegs then
		setMode(a, z, "crawl")
		a:setAnimation(playerAvatar.ANIM_CRAWL, 0.8, LOOP, true)
		run.stats.crawl = run.stats.crawl + 1
		return
	end
	setMode(a, z, "rise", T.RISE)
	a:setAnimation(a["ANIM_KNOCKDOWN_GETUP_" .. (z.fall or "FORWARD")], 1 / T.RISE, ONCE, true)
	say(a, z, "idle", 0.9, 0.9)
end

function tick.rise(self, a, z, p, d, ang, dt)
	z.t = z.t - dt
	if z.t > 0 then return end
	stand(a, z)
	z.cool = max(z.cool, 0.25)
	setMode(a, z, "chase")
	if d < 260 then knows(z, p) else z.seenAt = z.seenAt or -99 end
end

-- legs gone: slower than you can walk, easy to lose sight of, and it takes you by the ankles
function tick.crawl(self, a, z, p, d, ang, dt)
	local s = sin(z.clock * 4.4 + z.phase)
	local spd = T.CRAWL * max(0.1, 1 + s)
	a.avatar:setAnimSpeed(0.35 + 0.6 * max(0, s), TORSO)
	a:setTurnSpeed(95)
	z.cool = z.cool - dt
	z.roll = s * 7
	if z.clock - (z.seenAt or -99) > 9 then a:setPath(nil) return end
	z.trail = (z.trail or 0) - dt
	if z.trail <= 0 and (z.drops or 0) < 16 then
		z.trail, z.drops = 1.1, (z.drops or 0) + 1
		guard("drip", drip, a)
	end
	if z.bite and z.bite > 0 then
		z.bite = z.bite - dt
		z.off = 10
		return
	end
	z.off = 0
	if blocked(a, z, d) or not z.sees then
		a:setMoveSpeed(spd)
		pathTo(self, a, z, z.gox or p.x, z.goy or p.y, dt)
		return
	end
	a:setTargetViewAngle(math.deg(ang))
	if d < 36 then
		if z.cool <= 0 and angDiff(ang, math.rad(a.viewAngle)) < 0.8 then
			z.cool, z.bite = 1.3, 0.2
			run.ankle = 0.9
			run.stats.bite = run.stats.bite + 1
			hurt(a, p, 7, cos(ang), sin(ang))
			say(a, z, "bite", 1, 1.15, true)
			kick(rnd(-1, 1), rnd(-1, 1), 1.2)
		end
	else
		steer(a, z, cos(ang), sin(ang), spd)
	end
end

-- One of the bodies on the floor. Usually lets you walk past first.
function tick.feign(self, a, z, p, d, ang, dt)
	if z.twitching then
		z.t = z.t - dt
		z.ox, z.oy = rnd(-1.6, 1.6), rnd(-1.2, 1.2)
		if z.t <= 0 then
			z.twitching, z.risen, z.feign = nil, true, nil
			free(a)
			setMode(a, z, "rise", 0.95)
			a:setAnimation(a.REGAIN_CONSCIOUSNESS, 1.05, ONCE, true)
			say(a, z, "notice", 1.1, 0.85, true)
			knows(z, p)
		end
		return
	end
	if z.feign == "dead" then return end
	if z.wake then z.wake = z.wake - dt
	elseif d < 74 and not p.dead and clearLine(a, p) then z.wake = rnd(0.5, 1.7) end
	if z.wake and z.wake <= 0 and d < 420 then
		z.twitching, z.t = true, 0.5
		snd("zf_shuffle", a, 0.9, 0.8)
	end
end

---------------------------------------------------------------- hurting them

local function bloody(z, k)
	local t = z.tint
	if t then t.r, t.g, t.b = max(110, t.r * (1 - k * 0.2)), max(60, t.g * (1 - k)), max(55, t.b * (1 - k)) end
end

-- it bursts close to your face: some of it lands on the visor
local function splash(a, k)
	local p = game.playerActor
	local dx, dy = a.x - p.x, a.y - p.y
	local d = max(1, sqrt(dx * dx + dy * dy))
	if d < 135 then glass.blood(dx / d, dy / d, k * (1.15 - d / 135)) end
end

local function headBurst(a, nx, ny)
	run.stats.head = run.stats.head + 1
	if husk and a._zf then husk.wound(a, a._zf, true) end
	gibs(a, nx, ny, 5, 9, 85)
	splash(a, 1.3)
	spray(a.x, a.y, atan2(ny, nx))
	pool(a, nx * 16, ny * 16)
	pool(a, nx * 30 + rnd(-6, 6), ny * 30 + rnd(-6, 6))
	snd("zf_gore", a, 1.3, rnd(0.9, 1.1))
	hitstop(0.045)
	kick(nx, ny, 0.9)
end

local function react(a, z, zone, nx, ny, dmg)
	local p = game.playerActor
	knows(z, p)
	bloody(z, 0.09)
	if husk then husk.wound(a, z) end
	z.jx, z.jy, z.jr = nx * 6, ny * 6, rnd(-1, 1) * 16
	z.slow = max(z.slow, 0.14)
	if z.mode == "feign" then
		z.feign = z.feign == "dead" and "dead" or z.feign
		if z.feign ~= "dead" then z.wake = 0 end
		return
	end
	if z.lying then return end
	if z.mode == "wander" or z.mode == "search" or z.mode == "notice" then
		reach(a, z, false)
		setMode(a, z, "chase")
	end
	if zone == "leg" then
		z.legs = z.legs + 1
		if z.legs >= 2 then
			z.noLegs = true
			a.health = min(a.health, 45)
			gibs(a, nx, ny, 2, 4, 45)
			snd("zf_gore", a, 0.9, 1.2)
			knockDown(a, z, nx, ny, 90, 1)
		elseif random() < 0.4 then
			knockDown(a, z, nx, ny, 80)
		else
			stagger(a, z, nx, ny, 60, 0.45)
		end
	elseif zone == "head" then
		stagger(a, z, nx, ny, 130, 0.75)
	else
		z.poise = z.poise - dmg
		if z.poise <= 0 then
			knockDown(a, z, nx, ny, 170)
		elseif zone == "limb" then
			z.jr = z.side * 42
			stagger(a, z, nx, ny, 90, 0.35)
		end
	end
	if random() < 0.6 then say(a, z, "hurt", 0.9) end
end

-- goes down like the dead. No blood pool: that is the tell.
local function fakeDeath(a, z, nx, ny)
	run.stats.fake = run.stats.fake + 1
	a.health = T.FAKE_HP
	z.risen = true
	if z.mode == "rise" or z.mode == "lunge" then z.lying = nil end
	knockDown(a, z, nx, ny, 120)
	setMode(a, z, "feign")
	z.feign, z.wake = "wait", rnd(6, 17)
	say(a, z, "die", 1, 1, true)
end

local function zoneOf(a, b)
	local nx, ny = b:getNormals()
	local off = abs((a.x - b.x) * ny - (a.y - b.y) * nx)
	local H, p = T.HEAD_IN, game.playerActor
	local k = run.still > 0.4 and T.STEADY or run.still < 0 and 0.5 or 1
	if a._zf.lying then k = 2 end
	if random() < k * (off < H[1] and H[2] or off < H[3] and H[4] or 0) then return "head", nx, ny end
	if off > 8.5 then return "limb", nx, ny end
	if random() < T.LEG then return "leg", nx, ny end
	return "torso", nx, ny
end

local function spend(k) run.stam, run.stamT = max(0, run.stam - k), 1.1 end

local function shove(p)
	local clean = false
	run.shoveCool = T.SHOVE_COOL
	run.stats.shove = run.stats.shove + 1
	local weak = run.stam < T.SHOVE_COST -- nothing left in your arms
	spend(T.SHOVE_COST)
	for a in pairs(run.held) do
		if not a._zf.bitten and a._zf.t < 0.45 then clean = true end
	end
	for i = 1, #run.list do
		local o = run.list[i]
		local dx, dy = o.x - p.x, o.y - p.y
		local d = max(1, sqrt(dx * dx + dy * dy))
		local held = run.held[o]
		if (held or d < 46) and not o._zf.lying then
			local z = o._zf
			if held and not weak and (not z.bitten and z.t < 0.45 or random() < 0.2) then
				knockDown(o, z, dx / d, dy / d, T.SHOVE_V) -- timed as the head rears back: it goes over
			else
				stagger(o, z, dx / d, dy / d, T.SHOVE_V * (weak and 0.45 or held and 0.9 or 0.55), weak and 0.25 or held and 0.6 or 0.35)
			end
			z.cool = rnd(0.25, 0.8)
		end
	end
	run.holdRest = T.HOLD_REST
	snd("player_kick", p, 1.2)
	hitstop(clean and 0.045 or 0.03)
	kick(cos((p.angleRotationRad or 0)), sin((p.angleRotationRad or 0)), 1.6)
end

local function underfoot(p)
	local best, bd
	for i = 1, #run.list do
		local o = run.list[i]
		if o._zf.lying and o._zf.mode ~= "lunge" then
			local d = sqrt((o.x - p.x) ^ 2 + (o.y - p.y) ^ 2)
			if d < T.STOMP_AT and d < (bd or 99) then best, bd = o, d end
		end
	end
	return best
end

local function stomp(a, p)
	run.stomps, run.stats.stomp = run.stomps + 1, run.stats.stomp + 1
	run.shoveCool = 0.55
	later(0.16, function()
		if gone(a) or not a._zf.lying or (a.x - p.x) ^ 2 + (a.y - p.y) ^ 2 > 62 ^ 2 then return end
		local g = atan2(a.y - p.y, a.x - p.x)
		headBurst(a, cos(g), sin(g))
		game._zfOrig.takeDamage(a, 999, actor.DAMAGE_TYPE.BULLET, p, p)
	end)
end

-- melee key: throw off whoever holds you, else crush what lies at your feet, else the game's own strike
local function meleeKey(p)
	if p.dead or not p.inputEnabled or p.actionBlacklist[playerActor.ACTION_IDS.WEAPONINTERACT] then return false end
	if next(run.held) then
		if run.shoveCool <= 0 then shove(p) end
		return true
	end
	if run.shoveCool <= 0 and p.state.id ~= "player_carrying_body" then
		local a = underfoot(p)
		if a and run.stam >= T.STOMP_COST then spend(T.STOMP_COST) stomp(a, p) else spend(T.HIT_COST) end -- the strike animation plays along
	end
	return false
end

---------------------------------------------------------------- the state

local fresh = not npcStates.registeredByID[STATE]
local S = npcStates.registeredByID[STATE] or { id = STATE }

S.avoidObstacles, S.shouldReturnToPatrol = false, false
S.animSpeedDivider, S.speedCutoff, S.runCutoff = 58, 0.1, 1.9 -- slow feet still visibly step

for _, cls in ipairs({ baseState, baseGoon }) do
	for k, v in pairs(cls) do
		if type(v) == "function" and k:match("^on%u") and not ALLOW[k] then S[k] = noop end
	end
end
for _, k in ipairs({ "postTakeDamage", "attemptTripBullet", "attemptTripMelee", "handleActorCollision", "avoidContact",
	"handleObjectCollision", "handlePlayerCollision", "goToIdle", "queryAllies", "openRadio", "attemptLoseWeapon", "setScene", "getConversation" }) do
	S[k] = noop
end
baseGoon.dummyifyGoTos(S)
S.goToIdle = noop
S.goToBurning = nil -- a flare in the body sets it alight

-- A scripted guard that gets alarmed becomes one of ours while the game still thinks it just made an alerted one.
for _, id in ipairs({ "goon_alert", "goon_combat", "goon_suspicion" }) do
	for k, v in pairs(npcStates.registeredByID[id] or {}) do
		if type(v) == "function" and k:match("^set%u") and not S[k] and not baseGoon[k] and not baseState[k] then S[k] = noop end
	end
end

function S.canReceiveBackAttack(self) return not zf(self.actor).lying end

function S.onEntered(self, ...)
	baseGoon.onEntered(self, ...)
	local a = self.actor
	a:setPath(nil)
	a:setDestPos(nil, nil)
	a:setTargetPos(nil, nil)
	a.viewAngOverride = nil
	local z = zf(a)
	z.reaching = nil
	if z.ready then -- back from being tased or knocked out
		a:cancelPathfind()
		if a.weapon then a:setWeapon(nil) end
		if z.noLegs then
			setMode(a, z, "crawl")
			lie(a, z, playerAvatar.ANIM_CRAWL, 0.8)
			a:setAnimation(playerAvatar.ANIM_CRAWL, 0.8, LOOP, true)
		else
			if z.lying then stand(a, z) end
			setMode(a, z, "chase")
		end
		z.seenAt = z.clock - 1
	end
end

function S.onLeave(self, ...)
	local a = self.actor
	release(a)
	free(a)
	if baseGoon.onLeave then return baseGoon.onLeave(self, ...) end
end

function S.onDie(self, ...)
	release(self.actor)
	guard("splash", splash, self.actor, 0.8)
	run.int = min(100, run.int + 5)
	return baseGoon.onDie(self, ...)
end

function S.onPathFound(self, path)
	local a = self.actor
	local z = zf(a)
	local m = z.mode
	if m == "wander" or m == "search" or m == "chase" or m == "crawl" then
		a:setPathDirection(1)
		a:setPath(path)
	end
end

function S.onHearSound(self, x, y, radius, typ, emitter)
	local by = emitter and emitter.id and game.getObjectByID(emitter.id)
	if by and by._zf then return end
	local a = self.actor
	local z = zf(a)
	if z.mode == "feign" and z.feign ~= "dead" and not z.wake and typ == noise.SOUND_TYPES.GUNFIRE and random() < 0.3 then z.wake = rnd(1, 6) end
	-- steps have to keep coming before it cares; a shot, or anything right next to it, is enough at once
	z.ears = max(0, (z.ears or 0) - (z.clock - (z.earT or 0)) * 0.35) + 1
	z.earT = z.clock
	if typ ~= noise.SOUND_TYPES.GUNFIRE and z.ears < 3 and (x - a.x) ^ 2 + (y - a.y) ^ 2 > 80 ^ 2 then return end
	investigate(a, z, x, y)
end

-- A closed door: every zombie's thump counts for the same door, so a crowd gets through what one cannot.
function S.initDoorInteractTask(self, door)
	local z = zf(self.actor)
	if z.mode ~= "wander" then z.door = door end
	return false
end

local function bang(a, z, dt)
	z.bang = (z.bang or 0.4) - dt
	z.off, z.roll = z.bang < 0.12 and 9 or -4, sin(z.bang * 9) * 8
	if z.bang > 0 then return end
	z.bang = rnd(0.55, 0.95)
	local door = z.door
	z.door, z.repath, z.gx = nil, 0, nil
	a:setPath(nil)
	door._zfBangs = (door._zfBangs or 0) + (z.lying and 0.5 or 1)
	snd("zf_slam", a, 1.2, rnd(0.85, 1.1))
	if random() < 0.4 then say(a, z, "attack", 0.8, 0.85) end
	if door._zfBangs >= 5 and not door.locked then
		door._zfBangs, door.bashDamage = 0, 8 -- the game's 80 would half kill you through the door
		guard("door", a.bashDoor, a, door)
	end
end

local function think(self, dt)
	local a, p = self.actor, game.playerActor
	local z = zf(a)
	z.clock = z.clock + dt
	if not z.ready then strip(a, z) end
	if not p or gone(a) then return end
	if dialogueHandler:isActive() then -- you cannot move or shoot while a scene talks
		if run.held[a] or z.mode == "lunge" or z.mode == "windup" then release(a) free(a) setMode(a, z, "chase") end
		a:setPath(nil)
		a.body:setLinearVelocity(0, 0)
		return
	end

	local dx, dy = p.x - a.x, p.y - a.y
	local d, ang = sqrt(dx * dx + dy * dy), atan2(dy, dx)
	z.slow = max(0, z.slow - dt)
	z.poise = min(T.POISE[z.kind], z.poise + T.POISE_BACK * dt)

	if z.kt then -- being thrown
		z.kt = z.kt - dt
		a.body:setLinearVelocity(z.kx, z.ky)
		local f = exp(-6 * dt)
		z.kx, z.ky = z.kx * f, z.ky * f
		if z.kt <= 0 then z.kt = nil end
	end

	if z.mode ~= "feign" and z.mode ~= "down" then
		z.groan = z.groan - dt
		if z.groan <= 0 then
			z.groan = z.mode == "wander" and rnd(50, 140) or z.mode == "search" and rnd(12, 30) or rnd(6, 13) -- quiet is the rule, so a sound means something
			if d < 420 then say(a, z, "idle", z.mode == "wander" and 0.7 or 1) end
		end
		z.twitch = z.twitch - dt
		if z.twitch <= 0 then z.twitch, z.jr = rnd(1.5, 7), rnd(-1, 1) * 30 end
		perceive(self, a, z, p, d, dt)
	end

	if z.door and (z.mode == "chase" and not z.sees or z.mode == "search" or z.mode == "crawl") then
		bang(a, z, dt)
	else
		z.door = nil
		tick[z.mode](self, a, z, p, d, ang, dt)
	end
	draw(a, z, dt)
end

function S.update(self, dt)
	guard("think", think, self, dt)
	if not zf(self.actor).lying then self:handleAvatarAnimation() end
end

if fresh then npcStates:registerNew(S, "base_goon_state") end

---------------------------------------------------------------- hooks on the game (kept once across a reload)

local orig = game._zfOrig
if not orig then
	orig = {
		setState = goon.setState, takeDamage = goon.takeDamage, rot = goon.getAngleRotation, full = goon.getFullRateUpdates,
		talk = goon.attemptTalk, collide = goon.shouldCollide, speed = playerActor.updateMoveSpeed, melee = playerActor.attemptMelee,
		pupdate = playerActor.update, frame = render.onFrameFinished, initAnim = playerAvatar._initAnimation, bullet = goon.onHitBullet,
		trip = goon.goToTripped, deathAnim = goon.goToDeathAnimation, step = goon.playFootstep, drop = goon.dropInventory, reset = goon.reset,
	}
	game._zfOrig = orig
end
orig.final = orig.final or goon.onFinalizedLevelStart
orig.scene = orig.scene or goon.goToSceneState
orig.fullName = orig.fullName or goon.getName
local marks = objects.getClassData("goon_info_display")
orig.mark = orig.mark or marks._display

rawset(goon, "goToSceneState", function(self, ...) -- a level's guard chats claim their speakers at load, long before they start
	if isZ(self) then return false end
	return orig.scene(self, ...)
end)

function marks._display(self, ...) -- every "!", "?" and radio icon over a head; cameras share the class
	if self.actor and isZ(self.actor) then return end
	return orig.mark(self, ...)
end

rawset(goon, "onFinalizedLevelStart", function(self, ...) -- the dead take no seat: the camera monitor would ask our state questions only its guard can answer
	if isZ(self) and self.interactObject then self:setInteractionObject(nil) end
	return orig.final(self, ...)
end)

rawset(goon, "reset", function(self, ...) -- a level restart reuses the same guards
	self._zf = nil
	run.world = nil -- the next frame starts the level over: tension, filter, spares
	orig.reset(self, ...)
	if self._zfRole and not gone(self) then
		local z = zf(self)
		z.kind, z.feign = "walker", self._zfRole
	end
end)

rawset(goon, "setState", function(self, st, ...)
	if st and st.id and isZ(self) and not KEEP[st.id] and not (st.DUMMY and not self._zf) then st = self:getStateObject(STATE) or st end
	return orig.setState(self, st, ...)
end)

rawset(goon, "onHitBullet", function(self, bullet, hit)
	local z = self._zf
	if not z or gone(self) then return orig.bullet(self, bullet, hit) end
	local zone, nx, ny = zoneOf(self, bullet)
	z.zone, z.nx, z.ny, z.hitDmg, z.fell = zone, nx, ny, 0, nil
	local r = orig.bullet(self, bullet, hit)
	z.zone = nil
	if z.fell then return r end
	if gone(self) then
		z.killV = 60 + min(200, z.hitDmg * 2)
		if zone == "head" then guard("burst", headBurst, self, nx, ny) else guard("die", say, self, z, "die", 1, 1, true) end
	else
		guard("react", react, self, z, zone, nx, ny, z.hitDmg)
	end
	return r
end)

rawset(goon, "takeDamage", function(self, dmg, typ, attacker, src)
	local z = self._zf
	if not z then return orig.takeDamage(self, dmg, typ, attacker, src) end
	if attacker and attacker._zf then return end
	if typ == actor.DAMAGE_TYPE.MELEE then -- fists and kicks kill and knock back instead of the guards' knock-out
		if attacker and attacker.x and self.health > dmg and not z.lying then
			local g = atan2(self.y - attacker.y, self.x - attacker.x)
			z.poise = z.poise - 50
			if z.poise <= 0 then guard("knock", knockDown, self, z, cos(g), sin(g), 210) else guard("stagger", stagger, self, z, cos(g), sin(g), 220, 0.6) end
			z.jr = z.side * 30
			knows(z, attacker)
			hitstop(0.035)
		end
		return actor.takeDamage(self, dmg, actor.DAMAGE_TYPE.BULLET, attacker, src)
	end
	if z.zone then
		z.hitDmg = z.hitDmg + dmg
		dmg = dmg * T.ZONE[z.zone]
		if dmg >= self.health and z.zone ~= "head" and not z.risen and not z.noLegs and random() < T.FAKE then
			z.fell = true
			guard("fake", fakeDeath, self, z, z.nx, z.ny)
			return
		end
	end
	return orig.takeDamage(self, dmg, typ, attacker, src)
end)

rawset(goon, "goToTripped", function(self, ...)
	local z, p = self._zf, game.playerActor
	if not z then return orig.trip(self, ...) end
	local g = atan2(self.y - p.y, self.x - p.x)
	guard("kick", knockDown, self, z, cos(g), sin(g), 230)
end)

rawset(goon, "goToDeathAnimation", function(self, ...)
	local z = self._zf
	if not z then return orig.deathAnim(self, ...) end
	self.avatar.drawOffX, self.avatar.drawOffY = 0, 0
	free(self)
	if z.lying then -- already on the floor: stays as it lies
		if z.mode == "rise" or z.mode == "crawl" then self:setAnimation(self.ANIM_DEATH_1_STILL, 1, ONCE, true) end
		pool(self, 0, 0)
	else
		orig.deathAnim(self, ...)
	end
	if z.killV and z.nx then run.slides[#run.slides + 1] = { self, z.nx * z.killV, z.ny * z.killV, 0.28 } end
end)

rawset(goon, "playFootstep", function(self, ...)
	local z, p = self._zf, game.playerActor
	if not z or z.kind == "runner" then return orig.step(self, ...) end
	if p and (self.x - p.x) ^ 2 + (self.y - p.y) ^ 2 < 300 ^ 2 then snd("zf_shuffle", self, z.mode == "wander" and 0.16 or 0.4, rnd(0.8, 1.1) * z.pitch) end
end)

rawset(goon, "dropInventory", function(self, ...) -- the level's own guards keep their keycards, our extras have nothing to give
	if not self._zfExtra then return orig.drop(self, ...) end
end)

rawset(goon, "getName", function(self) return isZ(self) and "Corpse" or orig.fullName(self) end) -- without the game's "(Unconscious)" and "(Dead)"

rawset(goon, "getAngleRotation", function(self)
	local z = self._zf
	return orig.rot(self) + (z and not gone(self) and z.dRoll + z.jr or 0)
end)

rawset(goon, "getFullRateUpdates", function(self)
	local p = game.playerActor
	if self._zf and p and (self.x - p.x) ^ 2 + (self.y - p.y) ^ 2 > 420 ^ 2 then return false end
	return orig.full(self)
end)

rawset(goon, "attemptTalk", function(self, ...)
	if not self._zf then return orig.talk(self, ...) end
end)

rawset(goon, "shouldCollide", function(self, fix)
	local z = self._zf
	local o = z and fix.getUserData and fix:getUserData()
	if o and o._zf then return false end -- soft separation instead: hard bodies jam in doorways
	if o and o.PLAYER and z.lying and z.mode ~= "lunge" then return false end -- step over the bodies
	return orig.collide(self, fix)
end)

function playerActor.updateMoveSpeed(self, ...)
	local r = orig.speed(self, ...)
	local k = (1 - (run.drag or 0)) * (run.winded and 0.62 or 1)
	if self.moveSpeed then self.moveSpeed, self.topSpeed = self.moveSpeed * k, self.topSpeed * k end
	return r
end

function playerActor.attemptMelee(self, ...)
	if self == game.playerActor and guard("melee", meleeKey, self) then return end
	return orig.melee(self, ...)
end

function playerActor.update(self, dt, ...)
	local r = orig.pupdate(self, dt, ...)
	if self == game.playerActor and (run.kx ~= 0 or run.ky ~= 0) and self.body and not self.dead then
		local wx, wy = self:getVelocity()
		self.body:setLinearVelocity((wx or 0) + run.kx, (wy or 0) + run.ky)
		local f = exp(-9 * dt)
		run.kx, run.ky = run.kx * f, run.ky * f
		if run.kx * run.kx + run.ky * run.ky < 25 then run.kx, run.ky = 0, 0 end
	end
	return r
end

function playerAvatar._initAnimation(self, name)
	local an = orig.initAnim(self, name)
	local z = self.owner and self.owner._zf
	if z and z.tint then an.color, an.setColor = z.tint, noop end
	if z and name == playerAvatar.ANIM_CRAWL then an.events = {} end -- its events play metal vent sounds
	return an
end

---------------------------------------------------------------- filling the level

local function reachable(p)
	local w, g = game.worldObject, game.worldObject:getFloorTileGrid()
	local sx, sy = g:worldToGrid(p.x, p.y)
	local s = g:getTileIndex(sx, sy)
	local seen, q, i = { [s] = true }, { s }, 1
	while i <= #q do
		local x, y = g:indexToGrid(q[i])
		i = i + 1
		for _, o in ipairs({ { 1, 0 }, { -1, 0 }, { 0, 1 }, { 0, -1 } }) do
			local nx, ny = x + o[1], y + o[2]
			if not g:outOfBounds(nx, ny) then
				local n = g:getTileIndex(nx, ny)
				local v = w:getPFGridValue(n)
				if not seen[n] and (v == 0 or v == 1 or v == 3) then -- free, walkable, door
					seen[n] = true
					q[#q + 1] = n
				end
			end
		end
	end
	return q, g
end

local function spawn(x, y, feign)
	local a = actor.new("goon")
	a:setStartPos(x, y)
	a:assignID()
	a:makeActive()
	a:onPlacedIntoMap()
	a:filterEnemies()
	a._zfExtra = true
	if feign then
		local z = zf(a)
		z.kind, z.feign = "walker", feign
		a._zfRole = feign
	end
	a:setState(a:getStateObject(STATE))
	return a
end

local function plan(p)
	local q, g = reachable(p)
	local n, spots = 0, {}
	for _, a in ipairs(game.worldObject:getNPCs()) do
		if isZ(a) then n = n + 1 end -- the dead count too, or loading a save refills the level
	end
	local function hidden(x, y)
		local gx, gy = g:worldToGrid(x, y)
		return not g:outOfBounds(gx, gy) and game.worldObject:getPFGridValue(g:getTileIndex(gx, gy)) == 0
			and p:runGenericRaycast(p.x, p.y, x, y, p, actor.DEFAULT_VIEWRAY_MASK).fixture
	end
	local bodies, tries = T.FEIGN + T.DECOY, 0
	while n + #spots < T.TOTAL and tries < 900 and #q > 50 do
		tries = tries + 1
		local cx, cy = g:indexToWorld(q[random(#q)])
		local d = sqrt((cx - p.x) ^ 2 + (cy - p.y) ^ 2)
		if bodies > 0 then
			if d > 220 and d < 1500 and hidden(cx, cy) then
				spots[#spots + 1] = { cx, cy, bodies > T.FEIGN and "dead" or "wait" }
				bodies = bodies - 1
			end
		elseif d > 330 and d < 1700 then
			for _ = 1, random(2, 5) do -- small groups, not an even spread
				local x, y = cx + rnd(-45, 45), cy + rnd(-45, 45)
				if hidden(x, y) then spots[#spots + 1] = { x, y } end
			end
		end
	end
	return spots
end

---------------------------------------------------------------- the director

local function cue(p)
	run.stats.cue = run.stats.cue + 1
	local pick = random(3)
	if pick == run.lastCue then pick = pick % 3 + 1 end
	run.lastCue = pick
	if pick == 1 and run.lampT <= 0 then
		local best, bd
		for _, l in ipairs(game.worldObject:getObjectsByClass(objects.getClassID("ceiling_lamp")) or {}) do
			local d = (l.x - p.x) ^ 2 + (l.y - p.y) ^ 2
			if d < 330 ^ 2 and d < (bd or 1e9) and l.disrupt then best, bd = l, d end
		end
		if best then
			run.lampT = T.LAMP
			best:disrupt()
			return
		end
	elseif pick == 2 then
		local g = rnd(0, 2 * pi)
		sound:playWorld("zf_far", nil, p.x + cos(g) * 420, p.y + sin(g) * 420, 0.6, rnd(0.85, 1))
		return
	end
	-- a few that never saw you drift your way: they come looking, they don't know where you are
	local seed, group = nil, 0
	for i = 1, #run.list do
		local o = run.list[(i + random(#run.list)) % #run.list + 1]
		local d = sqrt((o.x - p.x) ^ 2 + (o.y - p.y) ^ 2)
		if o._zf.mode == "wander" and d > 320 and d < 1200 and (not seed or (o.x - seed.x) ^ 2 + (o.y - seed.y) ^ 2 < 260 ^ 2) and not clearLine(o, p) then
			seed = seed or o
			investigate(o, o._zf, p.x + rnd(-380, 380), p.y + rnd(-380, 380))
			group = group + 1
			if group >= 3 then break end
		end
	end
end

-- Sprinting, shoving and stomping empty your lungs. Then you pant, they hear it, and the edges of your sight go dark in pulses.
local function breath(p, step, v2)
	run.stamT = run.stamT - step
	if v2 > 3600 and p.speedIndex == p:getMaxSpeedIndex() then -- top speed differs per gun and wound, so not judged by speed
		run.stam, run.stamT = max(0, run.stam - step / T.RUN_OUT), 0.9
	elseif run.stamT <= 0 then run.stam = min(1, run.stam + step / T.REST * (run.still > 0.4 and 1.5 or 1)) end
	local was = run.winded
	run.winded = run.stam <= 0 or run.winded and run.stam < 0.4
	if was ~= run.winded then p:updateMoveSpeed() end
	local low = max(0, (0.5 - run.stam) / 0.5)
	run.pantT = run.pantT - step
	if low > 0.1 and run.pantT <= 0 then
		run.pantT = 2.3 - 1.1 * low
		sound:play("zf_mask_rasp", nil, nil, nil, 0.25 + 0.5 * low, rnd(1.05, 1.15))
		noise:emit(p.x, p.y, 240 + 360 * low, p, noise.SOUND_TYPES.PERSON)
		if random() < 0.35 + 0.65 * low then run.dark = low end
	end
	run.dark = run.dark * exp(-2.1 * step)
	run.dim = run.dim + (run.dark - run.dim) * min(1, step * 7)
	local s = contain and contain.state()
	if s then s.tired = min(0.85, run.dim * 0.9 + low * 0.12) end
end

local function direct(p, dt, near, chasing)
	run.phaseT, run.lampT = run.phaseT - dt, run.lampT - dt
	run.int = max(0, min(100, run.int + (chasing > 0 and near * 3 + count(run.held) * 12 or -4) * dt))
	if run.phase == "calm" then
		if run.phaseT <= 0 then run.phase, run.cueT = "build", 0 end
	elseif run.phase == "build" then
		run.cueT = run.cueT - dt
		if run.int > T.PEAK then
			run.phase, run.phaseT = "peak", 4
		elseif run.cueT <= 0 and chasing < 3 then
			run.cueT = rnd(T.CUE[1], T.CUE[2])
			guard("cue", cue, p)
		end
	elseif run.phase == "peak" then
		if run.phaseT <= 0 then run.phase = "fade" end
	elseif run.int < 22 then
		run.phase, run.phaseT = "calm", rnd(T.CALM[1], T.CALM[2])
	end
	-- your own pulse, only when it is close: silence the rest of the time
	local fear = max(chasing > 0 and 1 - run.near / 330 or 0, (45 - (p.health or 100)) / 45, count(run.held) > 0 and 0.9 or 0)
	run.heartT = run.heartT - dt
	if fear > 0.12 and run.heartT <= 0 and not p.dead then
		run.heartT = 1.05 - 0.6 * min(1, fear)
		sound:play("zf_heart", nil, nil, nil, 0.35 + 0.6 * fear, 1)
	end
end

---------------------------------------------------------------- per frame

game.fogOfWar = true
guard("fog", function() render:setupActorShaders() end)

local font
local function drawHud()
	local p = game.playerActor
	if not p or p.dead or not (next(run.held) or run.under) then return end
	local g = G.love.graphics
	local key = keyBinding:getNiceCommandKey(keyBinding.COMMANDS.MELEE) or "MELEE"
	local x, y = camera:convertToScreen(p.x, p.y)
	g.push("all")
	g.origin()
	g.setShader()
	if next(run.held) then
		local t = 9
		for a in pairs(run.held) do t = min(t, a._zf.t) end
		local k = max(0, 1 - t / T.BITE_EVERY) -- closes on you as the bite comes
		g.setLineWidth(3)
		g.setColor(230, 40, 30, 90 + 150 * k)
		g.circle("line", x, y, 120 - 62 * k)
		prompt.hint(key, "SHOVE", x, y - 150, k)
	elseif run.stomps < 3 then
		prompt.hint(key, "STOMP", x, y - 110, 0)
	end
	g.pop()
end

local function frame(dt)
	local t = G.love.timer.getTime()
	if hitstopUntil and t >= hitstopUntil then
		hitstopUntil = nil
		if game.timescale == 0.05 then game.timescale = run.oldScale or 1 end -- dying in between sets its own
	end
	local w, p = game.worldObject, game.playerActor
	if not (w and p and p.body) or mapEditor:isActive() then return end
	local lt = game.levelTime or 0
	if w ~= run.world or lt < (run.lt or 0) - 0.5 then
		reset()
		run.world = w
		if contain then guard("mask reset", contain.reset, lt) end
	end
	local step = max(0, min(0.1, lt - (run.lt or lt))) -- level time: stops with the pause menu
	run.lt = lt
	if lt < 0.3 then return end
	run.clock = run.clock + step
	if contain then guard("mask", contain.update, step, p) end

	if not run.spots then run.spots = guard("plan", plan, p) or {} end
	for _ = 1, 2 do
		local s = table.remove(run.spots)
		if s then guard("spawn", spawn, s[1], s[2], s[3]) end
	end

	run.list, run.near = {}, 1e9
	local near, chasing = 0, 0
	for _, a in ipairs(w:getNPCs()) do
		if a._zf and not gone(a) and a.state and a.state.id == STATE then
			run.list[#run.list + 1] = a
			local m = a._zf.mode
			if m ~= "wander" and m ~= "search" and m ~= "feign" then
				local d = sqrt((a.x - p.x) ^ 2 + (a.y - p.y) ^ 2)
				if d < 450 then chasing = chasing + 1 end
				if d < 150 then near = near + 1 end
				run.near = min(run.near, d)
			end
		end
	end
	if step <= 0 then return end

	run.voices = max(0, run.voices - step * 4)
	run.holdRest, run.shoveCool = run.holdRest - step, run.shoveCool - step
	run.ankle = max(0, (run.ankle or 0) - step)
	guard("direct", direct, p, step, near, chasing)

	for i = #run.later, 1, -1 do
		local l = run.later[i]
		l[1] = l[1] - step
		if l[1] <= 0 then
			table.remove(run.later, i)
			guard("later", l[2])
		end
	end
	for i = #run.slides, 1, -1 do -- a corpse has no physics body any more, so it is moved by hand
		local s = run.slides[i]
		local a = s[1]
		local nx, ny = a.x + s[2] * step, a.y + s[3] * step
		s[4] = s[4] - step
		if s[4] <= 0 or not openTile(a, nx + s[2] * 0.05, ny + s[3] * 0.05) then
			table.remove(run.slides, i)
		else
			a:setPos(nx, ny)
			a:setUpdated(true)
			local f = exp(-9 * step)
			s[2], s[3] = s[2] * f, s[3] * f
		end
	end

	local vx, vy = p.body:getLinearVelocity()
	local v2 = vx * vx + vy * vy
	run.still = v2 < 400 and max(0, run.still) + step or v2 > 110 * 110 and -1 or 0

	breath(p, step, v2)

	local n = count(run.held)
	local low = n == 0 and run.stomps < 3 and underfoot(p)
	run.under = low and low._zf.mode ~= "feign" and low -- the hint must not give a faker away
	local want = n > 0 and 1 - T.HOLD_SPEED[min(n, 3)] or run.ankle > 0 and 0.45 or 0
	local new = run.drag + (want - run.drag) * min(1, step * 12)
	if abs(new - run.drag) > 0.002 then
		run.drag = new
		p:updateMoveSpeed()
	end
	if n > 0 then
		hurtScreen(0.25 + 0.1 * n)
		if random() < 0.3 then camera:addRecoil(rnd(-0.25, 0.25) * n, rnd(-0.25, 0.25) * n) end
	end

	if run.shake > 0.05 then
		run.shake = run.shake * exp(-14 * dt)
		camera:addRecoil(rnd(-1, 1) * run.shake * 0.35, rnd(-1, 1) * run.shake * 0.35)
	end
end

-- Test hook, only when zf_dev.txt exists in the save folder: runs zf_cmd.lua once, writes the result to zf_out.txt.
local fs, devT = G.love.filesystem, 0
local function dev(dt)
	devT = devT - dt
	if devT > 0 or not fs.getInfo("zf_dev.txt") then return end
	devT = 0.15
	local src = fs.read("zf_cmd.lua")
	if not src then return end
	fs.remove("zf_cmd.lua")
	local f, err = G.loadstring(src)
	local ok, res = false, err
	if f then ok, res = pcall(f) end
	fs.write("zf_out.txt", tostring(ok) .. "|" .. tostring(res))
end

function render.onFrameFinished(self, ...)
	if orig.frame then orig.frame(self, ...) end
	local dt = G.love.timer.getDelta()
	guard("frame", frame, dt)
	guard("draw", drawHud)
	if contain then guard("mask hud", contain.draw) end
	if hud then guard("gear hud", hud.draw, contain, run) end
	if prompt then guard("prompt", prompt.draw) end
	if game._zfTick then guard("zfTick", game._zfTick, dt) end
	guard("dev", dev, dt)
end

local function reload() -- test_drive.py hot
	local f, err = G.loadstring(fs.read("zf_main.lua"), "@zf_main.lua")
	if not f then return err end
	G.setfenv(f, ENV)
	local old = run
	f()
	game._zf.setRun(old)
	return "reloaded " .. game._zf.VERSION
end

game._zf = {
	VERSION = VERSION, T = T, run = function() return run end, setRun = function(r) for k, v in pairs(run) do if r[k] == nil then r[k] = v end end run = r end, zf = zf, spawn = spawn, setMode = setMode, reload = reload,
	stand = stand, lie = lie, knockDown = knockDown, startHold = startHold, melee = meleeKey, cue = cue,
}
