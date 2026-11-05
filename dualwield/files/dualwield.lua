-- Dual-wield pistols: the mod (what it does: main.lua). main.lua loads it after its one-copy check.

local VERSION = DUALWIELD_VERSION

local DATA = require("akimbo_anims")
local TEX = "textures/dualwield_akimbo"

spritesheetParser:parse(TEX)
spritesheetParser:parse("textures/dualwield_icons") -- loadout icons: tools/build_icons.py
render:registerActorSpritesheet(TEX .. ".png") -- actor shadows look their spritebatch up by texture

local TORSO = playerAvatar.SECTIONS.TORSO
local E = weapons.ANIM_EVENTS

local GUNS = {"deagle", "glock18", "glock20", "hs2000", "mk4", "p320", "p89", "sf19", "sw457s", "usp"}
local MOD_ID = {}

for _, id in ipairs(GUNS) do
	MOD_ID[id] = "akimbo_" .. id
end

-- Accuracy: the attachment's stat changes (the game's valueMods: base value x (1 + v), listed on the attachment and
-- in the loadout stats like any other attachment's). Wider first shot (spread, shot deviation) and a cone that opens
-- faster and further while firing (spread-per-shot, max additive spread): about x1.6 by each gun's 3rd shot.
local ACCURACY = {{"spread", 0.15}, {"shotDeviation", 0.15}, {"spreadPerShot", 1.0}, {"maxSpreadIncrease", 0.5}}
-- The guns converge on the crosshair, but never closer than 8 m (weapons.PIXEL_TO_MS = 30.5 px per metre).
local CONVERGE_MIN = 8 * (weapons.PIXEL_TO_MS or 30.5)
local SLOWDOWN = 1.5 -- x the gun's final slowdown
-- HUD: the second gun, rotated 180 deg, below-left of the icon (tools/build_icons.py: per icon quad, its top-left
-- offset from the icon's, in icon pixels; nudged per gun so the two neither overlap nor touch).
local ICON_PAIR = require("akimbo_icons")
local ICON_PAIR_DEFAULT = {-10, 5}

local function event(id)
	return function(_, owner)
		owner:attemptWeaponEvent(id)
	end
end

-- Reload events come from the art manifest (akimbo_anims.lua). Without them, the old 53-frame reload's moments
-- (reload_akimbo_v2/FRAMES.txt: mags out 2 = left, 3 = right; left gun 15/17/20, right 40/42/45), scaled to the
-- art's length. The left gun's MAGOUT always comes first (attemptCreateDroppedMag below counts on it).
local RELOAD_EVENTS = {
	{2, "MAGOUT"},
	{3, "MAGOUT"},
	{15, "MAGINSERTING"},
	{17, "MAGIN"},
	{20, "BOLTCLOSE", true},
	{40, "MAGINSERTING"},
	{42, "MAGIN"},
	{45, "BOLTCLOSE", true}
}
local WITH_BOLT = {reloadEmpty = true, reloadUnloaded = true}

local function reloadEvents(state, frames, listed)
	local t = {}

	if listed then
		for f, name in pairs(listed) do
			if E[name] then
				t[tonumber(f)] = event(E[name])
			end
		end

		return t
	end

	for _, e in ipairs(RELOAD_EVENTS) do
		if WITH_BOLT[state] or not e[3] then
			t[math.max(1, math.floor(e[1] * frames / 53 + 0.5))] = event(E[e[2]])
		end
	end

	return t
end

local function eventsFor(state, d)
	if state:find("^reload") then
		return reloadEvents(state, d.frames, d.events)
	elseif state:find("^fire") or state == "takeItem" or state == "interact" then
		return {[d.frames] = avatar.genericGoToAim}
	elseif state:find("^melee") then
		return {[d.frames] = actor._genericAnimFinished}
	end
end

-- Reload length: every akimbo frame takes the gun's own per-frame time, i.e. the gun's handling time for that
-- reload / the frame count of the game's own animation it stands for (d.real: 18, or 15 for the unloaded and
-- empty-chambered ones), at each skill level. So each gun's half of the reload lasts as long as its real reload.
-- Handling key per akimbo state; the one-gun reload is drawn from the empty reload (manifest real_animation).
local HANDLING_OF = {reload = "reload", reloadEmpty = "reloadEmpty", reloadUnloaded = "reloadUnloaded",
	reloadEmptyChambered = "reloadEmptyChambered", reloadUnloadedChambered = "reloadUnloadedChambered",
	reload_half = "reloadEmpty"}

local function reloadTime(handling, state, d)
	local h = handling and (handling[HANDLING_OF[state]] or handling.reloadEmpty or handling.reload)
	local k = d.frames / (d.real or 18)

	if type(h) == "table" then
		local t = {}

		for i, v in ipairs(h) do
			t[i] = type(v) == "number" and v * k or v
		end

		return t
	elseif type(h) == "number" then
		return h * k
	end

	local t = d.frames / (d.fps or 12.5) -- no handling at all: the art's own tempo

	return {"sgr", t, t * 0.912, t * 0.824, t * 0.765}
end

-- Old 53-frame art only (no reload_half state): the one-gun reload cut from the reload. Aim, left mag release (2),
-- the left gun's reload (4-23), the right gun drawn back (8, 7..4), aim (1).
local HALF_RANGES = {{1, 2}, {4, 23}, {8, 8}, {7, 7}, {6, 6}, {5, 5}, {4, 4}, {1, 1}}

-- Config key -> akimbo state. fire is filled per side; states without art keep the gun's own animation.
local CONFIG_KEYS = {"reload", "reloadEmpty", "reloadUnloaded", "reloadEmptyChambered", "reloadUnloadedChambered", "aim",
	"idle", "walk", "takeItem", "interact", "melee"}

-- One animation set per gun family (families with art in akimbo_anims.lua; mk23 is the fallback).
local FAMILY = {}

for fam, fd in pairs(DATA.families) do
	local f = {anims = {}, swap = {animations = {}, handling = {}}}
	local states = fd.states

	for state, d in pairs(states) do
		local name = "player_akimbo_" .. fam .. "_" .. state

		f.anims[state] = tdas.countGoon(name)

		actor.genericRegisterActorAnimation(f.anims[state], TORSO, d.frames, d.frames > 1 and name .. "_" or name,
			eventsFor(state, d), d.offsets or DATA.offset)
	end

	local r = states.reload

	if states.reload_half then
		f.half, f.halfData = f.anims.reload_half, states.reload_half
	elseif r and r.frames == 53 then
		local frames = 0

		for _, range in ipairs(HALF_RANGES) do
			frames = frames + range[2] - range[1] + 1
		end

		local name = "player_akimbo_" .. fam .. "_reload_half"

		f.half = tdas.countGoon(name)
		actor.registerActorAnimationSpriteRange(f.half, TORSO, HALF_RANGES, "player_akimbo_" .. fam .. "_reload_", {
			[2] = event(E.MAGOUT),
			[16] = event(E.MAGINSERTING), -- reload frame 17
			[18] = event(E.MAGIN) -- reload frame 19
		}, r.offsets and r.offsets[1] or DATA.offset)
		f.halfData = {frames = frames, fps = r.fps, real = r.real}
	end

	for _, k in ipairs(CONFIG_KEYS) do
		if f.anims[k] then
			f.swap.animations[k] = f.anims[k]
		end
	end

	-- Melee: variant A, the right gun strikes and the left arm pulls back (Tim, after trying B: both guns punch,
	-- no longer packed). Set by CONFIG_KEYS above.
	f.states = states

	-- The two muzzles: from the art manifest (frame 1 of fire_left / fire_right) when it gives them, else measured
	-- on pose_v9 (gun tips at x 16-19 / 28-31, y 8; pivot 23.5, 34). side > 0 is the player's right hand.
	local fl, fr = states.fire_left, states.fire_right

	f.muzzle = {
		left = fl and fl.muzzle or {forward = 26, side = -6},
		right = fr and fr.muzzle or {forward = 26, side = 6}
	}
	FAMILY[fam] = f
end

-- Vanilla player sprite set (by its aim animation) -> family: p89 = the long pistols, sw457 = the SW457S, mk4
-- suppressed/unsuppressed, mk23 = any other pistol with a suppressor. Families without art use mk23's.
local FAMILY_OF = {
	[playerAvatar.ANIM_PISTOL_LONG_AIM] = "p89",
	[playerAvatar.ANIM_PISTOL_SHORT_AIM] = "sw457",
	[playerAvatar.ANIM_MK4_UNSUPP_AIM] = "mk4unsup",
	[playerAvatar.ANIM_MK4_SUPP_AIM] = "mk4sup",
	[playerAvatar.ANIM_PISTOL_SUPPRESSED_AIM] = "mk23"
}

local function copy(t)
	local c = {}

	for k, v in pairs(t or {}) do
		c[k] = v
	end

	return c
end

-- Derived configs, built from whatever player config the gun has at the time (vanilla, suppressed, MK4 supp/unsupp).
-- Copies only: the gun's own config tables are shared with every other instance and with goons.
-- cfg.animations fires the left gun, cfg.animsRight the right one.
local derived = setmetatable({}, {__mode = "k"})

local function akimboConfig(src)
	local cfg = derived[src]

	if not cfg then
		-- unknown sprite sets (modded pistols with their own animations): p89, the P320's family
		local f = FAMILY[FAMILY_OF[src.animations and src.animations.aim] or "p89"] or FAMILY.p89 or FAMILY.mk23

		cfg = copy(src)
		cfg.animations = copy(src.animations)
		cfg.handling = copy(src.handling)

		for k, v in pairs(f.swap.animations) do
			cfg.animations[k] = v
		end

		for k in pairs(f.swap.animations) do
			if k:find("^reload") then
				cfg.handling[k] = reloadTime(src.handling, k, f.states[k])
			end
		end

		if f.halfData then
			cfg.akHalfTime = reloadTime(src.handling, "reload_half", f.halfData)
		end

		cfg.animsRight = copy(cfg.animations)
		cfg.animations.fire = f.anims.fire_left
		cfg.animsRight.fire = f.anims.fire_right
		cfg.akFamily = f
		derived[src] = cfg
	end

	return cfg
end

local function akimbo(self)
	return rawget(self, "_akimbo") and self.owner and not self.owner.NPC and self.wepConfig and self.wepConfig.animsRight
end

-- Every pistol (and its suppressor swap) goes through updateWeaponConfig, so one hook covers them all.
local base = weapons:getData("base_weapon")
local updateWeaponConfig, fire, getShootPosition, getMuzzlePosition, getShootAngle, updateSpread =
	base.updateWeaponConfig, base.fire, base.getShootPosition, base.getMuzzlePosition, base.getShootAngle,
	base.updateSpread
local finishReload, cancelReload, onHolstered, attemptCreateDroppedMag =
	base.finishReload, base.cancelReload, base.onHolstered, base.attemptCreateDroppedMag
local getSlowdown, getSlowdownMenu = base.getSlowdown, base.getSlowdownMenu

function base.updateWeaponConfig(self)
	local ok = updateWeaponConfig(self)

	if ok and rawget(self, "_akimbo") and not self.owner.NPC and MOD_ID[self.id] then
		self.wepConfig = akimboConfig(self.wepConfig)

		self:setupAnimations(false)
		self:setupVariables(false)
	end

	return ok
end

-- Each gun has its own spread state: the weapon's fields hold the gun that fires next (so the crosshair shows
-- that gun), _akOther holds the other one. _akActive = which gun (0 left, 1 right) the fields belong to.
local GUN_STATE = {"addSpread", "spreadWait", "spreadSine"}

local function useGun(self, g)
	if (rawget(self, "_akActive") or 0) == g then
		return
	end

	local o = rawget(self, "_akOther") or {addSpread = 0, spreadWait = 0, spreadSine = self.spreadSine}
	local cur = {}

	for _, k in ipairs(GUN_STATE) do
		cur[k] = self[k]
		self[k] = o[k]
	end

	self._akOther, self._akActive = cur, g
end

local function resetGuns(self)
	self._akShots, self._akOther, self._akActive, self._akCool = nil, nil, nil, nil
end

-- Trigger pulls alternate guns, left first after every reload: _akShots counts the shots since the last reload
-- (even = left gun next). The firing gun gives the animation, bullet side, muzzle and spread.
-- Fire rate: each gun keeps the vanilla cooldown D (shotDelay, or singleFireDelay for semi-auto) between its own
-- shots, and the next shot waits for the next gun's cooldown, but at least D/2 after the last shot so the two guns
-- interleave evenly: L 0, R D/2, L D, ... = 2x the gun's rate. Shots without a cooldown (binary trigger release)
-- just pass to the next gun.
function base.fire(self, noCooldown, ...)
	if not akimbo(self) or self.mag <= 0 then
		return fire(self, noCooldown, ...)
	end

	local n = rawget(self, "_akShots") or 0
	local g = n % 2
	local right = g == 1
	local muzzle = self.wepConfig.akFamily.muzzle[right and "right" or "left"]
	local mag, block = self.mag, self.weaponBlock

	useGun(self, g)

	self._akSide = muzzle.side
	self.activeAnims = right and self.wepConfig.animsRight or self.wepConfig.animations
	self.muzzleOffset = muzzle -- muzzle light; the flash sprites carry their own (below)

	local r = fire(self, noCooldown, ...)

	self._akSide = nil

	if self.mag < mag then
		self._akShots = n + 1

		if not noCooldown then
			local cool = rawget(self, "_akCool") or {0, 0}
			local d = self.weaponBlock - block

			cool[g + 1] = d
			self._akCool = cool
			self.weaponBlock = math.max(cool[2 - g], d * 0.5)
		end

		useGun(self, 1 - g)
	end

	local sprites = rawget(self, "muzzleSprites")

	if sprites and sprites[1] then
		sprites[1].akMuzzle = muzzle -- createMuzzleFlash puts the newest flash first
	end

	return r
end

-- The bullet leaves from the firing gun: shifted sideways only, so it can't start on the far side of a wall.
function base.getShootPosition(self)
	local x, y = getShootPosition(self)
	local side = rawget(self, "_akSide")

	if side then
		local a = math.rad(self.owner:getShootAngle()) + math.pi * 0.5

		x, y = x + math.cos(a) * side, y + math.sin(a) * side
	end

	return x, y
end

-- While a gun fires: aim it at the crosshair point (lookDelta = crosshair - player, at least CONVERGE_MIN away).
-- The normal spread and shot deviation still apply on top.
function base.getShootAngle(self, angle, halfSpread)
	local side = rawget(self, "_akSide")

	if not side then
		return getShootAngle(self, angle, halfSpread)
	end

	local o = self.owner
	local dx, dy = o.lookDeltaX, o.lookDeltaY
	local dist = math.max(CONVERGE_MIN, dx and dy and math.sqrt(dx * dx + dy * dy) or 0)

	return getShootAngle(self, angle - math.deg(math.atan2(side, dist)), halfSpread)
end

-- Runs every weapon update, after the game's own spread recovery. The other gun's cooldown and spread recover
-- the same way (spreadWait, then spreadDecrease, only while the trigger is up, as vanilla).
function base.updateSpread(self, dt)
	updateSpread(self, dt)

	if not akimbo(self) then
		return
	end

	local cool, o = rawget(self, "_akCool"), rawget(self, "_akOther")

	if cool then
		cool[1], cool[2] = math.max(0, cool[1] - dt), math.max(0, cool[2] - dt)
	end

	if o then
		if not self.firing or self.mag == 0 then
			if o.spreadWait > 0 then
				o.spreadWait = o.spreadWait - dt
			elseif o.addSpread > 0 then
				o.addSpread = math.max(0, o.addSpread - self.spreadDecrease * dt)
			end
		end
	end
end

-- A flash (and its smoke) stays on the gun that fired it, also when the other gun fires before it fades.
function base.getMuzzlePosition(self, angle, sprite)
	local own = sprite and rawget(self, "_akimbo") and sprite.akMuzzle

	if not own then
		return getMuzzlePosition(self, angle, sprite)
	end

	local keep = self.muzzleOffset

	self.muzzleOffset = own

	local x, y = getMuzzlePosition(self, angle, sprite)

	self.muzzleOffset = keep

	return x, y
end

function base.getSlowdown(self)
	local s = getSlowdown(self)

	return rawget(self, "_akimbo") and s * SLOWDOWN or s
end

function base.getSlowdownMenu(self)
	local s = getSlowdownMenu(self)

	return rawget(self, "_akimbo") and s * SLOWDOWN or s
end

-- Per-reload bookkeeping: shots since the reload (one-gun reload, which gun fires next) and mags dropped.
function base.finishReload(self, ...)
	self._akShots, self._akMagsOut = nil, nil

	return finishReload(self, ...)
end

function base.cancelReload(self, ...)
	local r = cancelReload(self, ...)

	self._akShots = nil

	return r
end

function base.onHolstered(self, ...)
	resetGuns(self) -- the game resets the (active) spread here too

	return onHolstered(self, ...)
end

-- Reserve: the same as one gun. The extra reserve from armor is per mag, so it counts the single gun's mag.
local function singleMag(f)
	return function(self, ...)
		if not rawget(self, "_akimbo") then
			return f(self, ...)
		end

		local m = self.magSize

		self.magSize = m / 2

		local ok, r = pcall(f, self, ...)

		self.magSize = m

		if not ok then
			error(r, 0)
		end

		return r
	end
end

for _, k in ipairs({"getAmmoLimit", "getMenuAmmoLimit", "getBonusAmmo", "getBonusAmmoMenu"}) do
	if base[k] then
		base[k] = singleMag(base[k])
	end
end

-- Mags fly out on their gun's side. Vanilla drops the (right-hand) mag at side +6 and throws it 75-105 deg off the
-- aim, i.e. to the right; the left gun's mag (sign -1) gets both mirrored: side -6, -105 to -75 deg.
local function onSide(self, sign, f, ...)
	local offset, ang = self.magDropPositionOffset, self.magDropAngOffset

	self.magDropPositionOffset = {forward = offset.forward, side = sign * math.abs(offset.side)}
	self.magDropAngOffset = sign > 0 and {math.abs(ang[1]), math.abs(ang[2])} or {-math.abs(ang[2]), -math.abs(ang[1])}

	local ok, err = pcall(f, self, ...)

	self.magDropPositionOffset, self.magDropAngOffset = offset, ang

	if not ok then
		error(err, 0)
	end
end

-- Loose rounds (above the chambers) of the gun that is NOT dropping its mag first, i.e. the right gun's: each gun
-- has magSize/2 + 1 after a full reload and shots alternate from the left, so L fired ceil(n/2), R floor(n/2).
-- When that doesn't add up (a pickup merge, a short reserve at the last reload, a cancelled reload, a load), the
-- loose rounds are split ceil (left) / floor (right).
local function rightLoose(self, loose)
	local n, s = rawget(self, "_akShots") or 0, self.magSize / 2
	local l, r = s - math.ceil(n / 2), s - math.floor(n / 2)

	if l >= 0 and r >= 0 and l + r == loose then
		return r
	end

	return math.floor(loose / 2)
end

-- Two mags on an akimbo reload, one per gun: the left gun's MAGOUT comes first (RELOAD_EVENTS / the art manifest), a one-gun
-- reload has only the left one. Vanilla's MAGOUT drops the mag (attemptCreateDroppedMag -> createDroppedMag(angle,
-- true)) only on an empty or tactical reload (weapon.lua animReloadSound[MAGOUT]: isMagEmpty() or tacReload), once
-- per reload (reloadEmptyMagMade); a regular reload with rounds left keeps the mag and tops it up. Here each of
-- those drops becomes one mag per gun, each holding its own gun's loose rounds (the rest stay in the gun until
-- its own MAGOUT). Rounds are only moved, never made: the game's clearToChamber puts mag - chambers in the mag.
function base.attemptCreateDroppedMag(self)
	if not (akimbo(self) and self.dropEmptyMags) then
		return attemptCreateDroppedMag(self)
	end

	local due, out = rawget(self, "_akMagsDue") or 2, rawget(self, "_akMagsOut") or 0

	if out >= due then
		return
	end

	local later = due - out - 1 -- mags still to drop after this one
	local loose = math.max(0, self.mag - self.chamberAmount)
	local keep = out == 0 and rightLoose(self, loose) or 0
	local unloaded, before = self.unloaded, self.mag

	keep = math.max(0, math.min(keep, loose))

	self.mag = self.mag - keep

	onSide(self, out == 0 and -1 or 1, self.createDroppedMag, self.owner:getShootAngle(), true)

	self.mag = self.mag + keep
	-- the gun keeps its chambers plus the other gun's loose rounds; the dropped mag took the rest
	if self.mag ~= math.min(before, self.chamberAmount) + keep then
		print("[dualwield] mag split: " .. tostring(before) .. " -> " .. tostring(self.mag) .. " (keep " .. keep .. ")")
	end
	self._akMagsOut = out + 1
	self.reloadEmptyMagMade = later == 0

	if later > 0 then
		self.unloaded = unloaded -- else the MAGOUT handler skips the second mag
	end
end

-- Ammo-type switch reload: the MAGOUT handler calls onMagOutAmmoTypeSwitch instead. Vanilla gives the mag's rounds
-- back to the reserve (any overflow drops as a loaded mag) or, with an empty gun, drops the empty mag. Akimbo: the
-- left MAGOUT does that for the whole gun (all rounds back, overflow mag to the left); the right MAGOUT drops the
-- right gun's empty mag to the right only when the guns were empty, as vanilla does for one gun.
local onMagOutAmmoTypeSwitch = base.onMagOutAmmoTypeSwitch

if onMagOutAmmoTypeSwitch then
	function base.onMagOutAmmoTypeSwitch(self, ...)
		if not akimbo(self) then
			return onMagOutAmmoTypeSwitch(self, ...)
		end

		local out = rawget(self, "_akMagsOut") or 0

		self._akMagsOut = out + 1

		if out == 0 then
			self._akSwitchRounds = self.mag > 0

			return onSide(self, -1, onMagOutAmmoTypeSwitch, ...)
		elseif out == 1 and not rawget(self, "_akSwitchRounds") then
			return onSide(self, 1, onMagOutAmmoTypeSwitch, ...)
		end
	end
end

-- Shell casings come out of the gun that fired (the game ejects to the gun's right, from the body centre).
local getShellPosition = base.getShellPosition

function base.getShellPosition(self, angle, ...)
	local x, y = getShellPosition(self, angle, ...)
	local side = rawget(self, "_akSide")

	if side and angle then
		local a = math.rad(angle) + math.pi * 0.5

		x, y = x + math.cos(a) * side, y + math.sin(a) * side
	end

	return x, y
end

-- One-gun reload after exactly one shot (the left gun's) since the last reload, with only that round missing.
-- Pistols only.
local pistolBase = weapons:getData("pistol_reload_weapon_base")
local getReloadAnimation, calculateFullReloadTime = pistolBase.getReloadAnimation, pistolBase.calculateFullReloadTime

local function halfReload(self)
	return akimbo(self) and self.wepConfig.akFamily.half and self.wepConfig.akHalfTime and not self.unloaded and rawget(self, "_akShots") == 1
		and self.mag + 1 >= self.magSize + self.chamberAmount
end

-- The same two hooks on the base weapon too, for akimbo handguns that aren't pistol-class (e.g. a modded TEC-9 on
-- the MP5 class): pistol_reload_weapon_base overrides both and calls its own, so pistols never run these twice.
-- Vanilla non-pistols are untouched: akimbo() is false for them.
for _, cls in ipairs({pistolBase, base}) do
	local getAnim, calcTime = cls.getReloadAnimation, cls.calculateFullReloadTime

	if getAnim and calcTime then
		function cls.getReloadAnimation(self, tac)
			if not self.lastReloadEventAnimationID and halfReload(self) then
				return self.wepConfig.akFamily.half
			end

			return getAnim(self, tac)
		end

		-- Runs once at the start of each (non-resumed) reload.
		function cls.calculateFullReloadTime(self, tac)
			if halfReload(self) then
				self._akMagsDue = 1
				self.fullReloadTime = self:_setupReloadLength(self.wepConfig.akHalfTime)

				return
			end

			self._akMagsDue = 2

			return calcTime(self, tac)
		end
	end
end

-- Mag: akimbo doubles the gun's final mag. Value mods add their delta to the current value (base + sum), so while
-- akimbo is on, every other mod's delta to magSize counts twice; turning akimbo on doubles, off halves. That keeps
-- magSize = 2x the single gun's in any order of adding or removing mods. The reserve (maxAmmo) is untouched.
-- (Pistol ammo types don't touch magSize; their adjustments are multiplicative anyway.)
local modBase = weapons.getModData("base_weapon_mod")

local function doubled(f)
	return function(mod, wep, ...)
		if type(wep) ~= "table" or not rawget(wep, "_akimbo") then
			return f(mod, wep, ...)
		end

		local m = wep.magSize
		local r = f(mod, wep, ...)

		wep.magSize = 2 * wep.magSize - m

		return r
	end
end

modBase.applyValues = doubled(modBase.applyValues)
modBase.removeValues = doubled(modBase.removeValues)

local function refresh(wep, on)
	wep._akimbo = on
	-- each gun keeps its own chamber (2 x the class's: 2 for a pistol, 0 for an open bolt); nil = the class's again
	local cls = on and type(wep.getBase) == "function" and wep:getBase()
	local own = cls and tonumber(cls.chamberAmount) or 1

	wep.chamberAmount = on and 2 * own or nil

	resetGuns(wep)

	if wep:updateWeaponConfig() and wep.owner.getWeapon and wep.owner:getWeapon() == wep then
		wep:_setupAnimations()
	end
end

-- Category tile icons. The header is shared by every gun, so its sprites are only the fallback (the P89's own icon);
-- the tile shows the current gun's icon (below).
weapons.addModHeader("dual_wield", _T("WEAPON_MOD_HEADER_DUAL_WIELD", "Dual Wield"), "weapon_mod_internal",
	"hud_wep_p89_inactive", "hud_wep_p89_idle", "hud_wep_p89_inactive", 16)

local SLOT = {} -- gun id -> its Dual Wield selectableMods entry (the loadout menu stores mods with their slot)

-- The two-gun icon composite for an icon quad (tools/build_icons.py, vanilla guns only), else the gun's own.
local function pairIcon(icon)
	local name = icon and "dualwield_" .. icon

	return name and quadLoader:getQuadStructure(name) and name or icon
end

-- Modded pistols get the P89's two-gun loadout icons and previews: we ship no art made from other mods.
local P89 = weapons:getData("p89")

-- Price (Tim): max(gun price + 500, B), B = damage x mag x min(rpm, 600) / 333 + 450, rounded up to 50. Base values
-- (inherited through the class chain), not the doubled mag; a gun missing a stat just gets gun price + 500.
local function akimboPrice(gun)
	local a = (tonumber(gun.price) or 0) + 500
	local dmg, mag, rpm = tonumber(gun.damage), tonumber(gun.magSize), tonumber(gun.rateOfFire)

	if not (dmg and mag and rpm) then
		return a
	end

	return math.max(a, math.ceil((dmg * mag * math.min(rpm, 600) / 333 + 450) / 50) * 50)
end

local function registerGun(id, gun, modded)
	if gun and not SLOT[id] then
		MOD_ID[id] = MOD_ID[id] or "akimbo_" .. id

		local art = modded and P89 or gun

		local mod = {
			id = MOD_ID[id],
			name = _T("WEAPON_MOD_AKIMBO_SHORT", "Akimbo"),
			nameFull = _T("WEAPON_MOD_AKIMBO_FULL", "Dual wield"),
			description = {
				{_T("WEAPON_MOD_AKIMBO_DESC6", "Double the gun, double the fire rate, double the mags, double the reload."), true}
			},
			universalUnlock = false,
			price = akimboPrice(gun),
			valueMods = ACCURACY,
			useInIconRender = false,
			icon = pairIcon(art.uiIcon), -- the gun's own icon twice
			iconInactive = pairIcon(art.uiIconInactive)
		}

		-- The attachment's stat lines: the description line covers the doubles (Tim), then the minuses: the real
		-- changes (ACCURACY, applied by the game) and SLOWDOWN, which this mod applies itself (getSlowdown), so it is
		-- listed only: the game builds the text from getValueModsList but applies only valueMods.
		local shown = {{"slowdown", SLOWDOWN - 1}}

		function mod.getValueModsList()
			return {ACCURACY, shown}
		end

		function mod.apply(_, wep)
			if not rawget(wep, "_akimbo") then
				wep.magSize = wep.magSize * 2

				refresh(wep, true)
			end
		end

		function mod.remove(_, wep)
			if rawget(wep, "_akimbo") then
				wep.magSize = wep.magSize / 2

				refresh(wep, false)
			end
		end

		local all = weapons.registeredMods

		for i = #all, 1, -1 do -- a hot reload (test builds) registers it again: the game's list would hold both
			if all[i].id == mod.id then
				table.remove(all, i)
			end
		end

		weapons.registerWeaponMod(mod, "base_weapon_mod")
		-- Attachment tile previews (loadout_mod_element / the fitted category tile take gun.modIcons[mod] first):
		-- the two-gun layout in the vanilla preview colours, dualwield_pv_<gun icon stem>_<state> (tools/build_icons.py).
		-- On the gun's own copy of modIcons (it may be inherited or shared). Without them: mod.icon / iconInactive.
		local stem = type(art.uiIcon) == "string" and (art.uiIcon:gsub("_[a-z]+$", ""))
		local pv = {}

		for _, s in ipairs({"active", "hover", "idle"}) do
			local name = stem and "dualwield_pv_" .. stem .. "_" .. s

			pv[s] = name and quadLoader:getQuadStructure(name) and name or nil
		end

		if pv.active and pv.hover and pv.idle then
			local icons = copy(type(gun.modIcons) == "table" and gun.modIcons or nil)

			icons[mod.id] = pv
			gun.modIcons = icons

			-- Kraken Imports rebuilds every modIcons[k] as texture_table[k][body][stock][barrel] when its guns change
			-- parts (system.lua): without an entry for our id that indexes nil and the level load dies at
			-- "Finalizing". This entry answers any part path with our preview set.
			if type(gun.texture_table) == "table" then
				gun.texture_table[mod.id] = setmetatable(copy(pv), {__index = function(t) return t end})
			end
		end

		-- Not gun:addModToWeapon: its _createdHeaders check reads through the class chain (p320 inherits usp's).
		-- weapons:setupModCategoryMaps() runs after all mods load and builds the slot's index/map.
		SLOT[id] = {header = weapons.getModHeader("dual_wield"), mods = {mod.id}}

		local sel = assert(rawget(gun, "selectableMods"), id)

		for i = #sel, 1, -1 do -- a hot reload (test builds) runs this file again
			if type(sel[i]) == "table" and sel[i].header and sel[i].header.id == "dual_wield" then
				table.remove(sel, i)
			end
		end

		table.insert(sel, SLOT[id])
		-- No free hand to rack the slide: akimbo conflicts with the no-booster suppressor (both ways; the game's
		-- _setupModCategoryMap mirrors each entry). On the gun's own copy: modConflicts tables are often shared
		-- (weapons.genericPistolModConflicts) with other guns.
		local mc = {}

		for k, v in pairs(type(gun.modConflicts) == "table" and gun.modConflicts or {}) do
			mc[k] = type(v) == "table" and copy(v) or v
		end

		mc[mod.id] = {"suppressor_pistol_manual"}
		mc.suppressor_pistol_manual = type(mc.suppressor_pistol_manual) == "table" and mc.suppressor_pistol_manual or {}
		table.insert(mc.suppressor_pistol_manual, mod.id)
		gun.modConflicts = mc
		gun:markModBuildRequired()
	end
end

for _, id in ipairs(GUNS) do
	registerGun(id, weapons:getData(id))
end

-- Modded pistols: after every mod has loaded (game init calls weapons:setupModCategoryMaps once, right after the
-- POST_MODS_LOADED / ON_START_FINISH events), every player secondary from any campaign's loadout list that is a
-- pistol (pistol_reload_weapon_base's PISTOL flag: excludes the VP9's tube reload) and not a cutscene gun gets the
-- slot too. Animations come from the gun's own vanilla sprite set (FAMILY_OF; unknown -> p89); its sounds and
-- everything else stay its own. Anything odd about a gun just skips it.
local function isModdedPistol(id, gun)
	return type(gun) == "table" and not SLOT[id] and id ~= "vp9" and id ~= "cutscene_mk23" and not rawget(gun, "BASE")
		and (gun.PISTOL or gun.category == weapons.CATEGORIES.HANDGUN and gun.type == weapons.TYPES.SECONDARY)
		and type(rawget(gun, "selectableMods")) == "table" and type(gun.uiIcon) == "string"
		and type(gun.uiIconInactive) == "string" and type(gun.magSize) == "number"
end

local function registerModdedPistols()
	local found = {}

	for _, c in ipairs(game.campaigns or {}) do
		local lists = c.getLoadoutWeaponList and c:getLoadoutWeaponList()
		local list = lists and lists[weapons.TYPES.SECONDARY]

		for _, id in ipairs(type(list) == "table" and list or {}) do
			local gun = weapons:getData(id)

			if not found[id] and isModdedPistol(id, gun) then
				found[id] = true

				local ok, err = pcall(registerGun, id, gun, true)

				if ok then
					print("[dualwield] Dual Wield slot added to " .. tostring(id))
				else
					print("[dualwield] skipped " .. tostring(id) .. ": " .. tostring(err))
				end
			end
		end
	end
end

local setupModCategoryMaps = weapons.setupModCategoryMaps

function weapons.setupModCategoryMaps(...)
	local ok, err = pcall(registerModdedPistols)

	if not ok then
		print("[dualwield] modded pistol scan failed: " .. tostring(err))
	end

	return setupModCategoryMaps(...)
end

-- LoadoutModCategory._updateWeaponIcon picks the tile sprite: with the mod fitted, the mod's own icon (the gun's
-- icon twice, dualwield_<icon>); without it, the header's hover or idle sprite. For this category only, the
-- not-fitted sprites become the current gun's own icon: hover/selected = its red one (uiIconInactive, like the
-- category icons' red hover), idle = its teal one (uiIconIdle).
local okTile, tile = pcall(gui.getClassTable, "LoadoutModCategory")

if okTile and tile and tile._updateWeaponIcon then
	local updateWeaponIcon = tile._updateWeaponIcon

	function tile._updateWeaponIcon(self, ...)
		local r = updateWeaponIcon(self, ...)
		local header = self.modCategory and self.modCategory.header

		if header and header.id == "dual_wield" and not self.active then
			local w = loadoutSelectionMenu and loadoutSelectionMenu.getModWeapon and loadoutSelectionMenu:getModWeapon()
			local icon = w and (self.uiIcon == header.iconIdle and w.uiIconIdle or w.uiIconInactive)

			if icon then
				self.uiIcon = icon
			end
		end

		return r
	end
end

-- HUD (bottom left): the second gun, rotated 180 deg, below-left of the weapon icon. Anchor: the game's own icon
-- stays exactly where the game puts it (iconX, iconY; same mods drawn on it); the copy's top-left is that icon's
-- top-left + ICON_PAIR[icon] icon pixels, scaled like the icon. It is one more sprite (plain icon) or one more draw
-- of the icon buffer (icon with mods), turned by pi about its bottom-right corner so it covers its own box
-- pixel-exactly. Sprite depth -0.46, just under the icon's -0.45: lower draws first (hud_ammo_selection puts its
-- icon shadow at -0.45 under the icon at -0.4).
local okHud, hud = pcall(gui.getClassTable, "HUDAmmoDisplay")

-- With mods the HUD draws the icon buffer: the gun sprite (uiIconIdle's size) sits in it at (ox, oy), the most
-- any mod overlay pokes out left / up (the game's _prepareWeaponIcon does the same sums). A rotated buffer puts
-- the gun's left overhang (a suppressor) on its right, toward the front gun's grip, so the copy moves left by it.
local function bufferPair(w, b, off)
	local base = quadLoader:getQuadStructure(w.uiIconIdle or w.uiIcon)
	local ox, oy = 0, 0

	for _, m in ipairs(w.mods or {}) do
		local ok, x0, y0 = pcall(function()
			local hover = m:getUseInIconRender() and m:getIconHover(w)

			if hover then
				return w:getModIconRenderPosition(hover, base, m:getModIconData(w))
			end
		end)

		if ok and x0 then
			ox, oy = math.max(ox, -x0), math.max(oy, -(y0 or 0))
		end
	end

	local gr, gb = b.w - ox - base.w, b.h - oy - base.h -- overhang right / down

	-- The rotated gun goes at the front gun (buffer + (ox, oy)) + off, moved left by both side overhangs (ox + gr);
	-- in the rotated buffer the gun sits at (gr, gb). So the rotated buffer's top-left, from the front buffer's:
	return off[1] - 2 * gr, off[2] + oy - gb
end

if okHud and hud then
	local hudUpdateSprites, hudDraw = hud.updateSprites, hud.draw

	function hud.updateSprites(self, ...)
		local r = hudUpdateSprites(self, ...)
		local w = self.weapon
		local on = w and rawget(w, "_akimbo") and not self.iconBuffer and self.uiIcon

		if on or rawget(self, "_akBack") then
			local icon = self.uiIcon or "hud_wep_unarmed_inactive"
			local q = quadLoader:getQuadStructure(icon)
			local f = self.iconW / q.w
			local off = ICON_PAIR[icon] or ICON_PAIR_DEFAULT

			self:setNextSpriteColor(255, 255, 255, on and 255 * self.parent:getMouseAlpha() or 0)

			self._akBack = self:allocateSprite(rawget(self, "_akBack"), icon, self.iconX + _SH(off[1] * f),
				self.iconY + _SH(off[2] * f), math.pi, self.iconW, self.iconH, q.w, q.h, -0.46)
		end

		return r
	end

	function hud.draw(self, ...)
		local w, b = self.weapon, self.iconBuffer

		if b and b.buffer and b.hover and w and rawget(w, "_akimbo") then
			local dx, dy = bufferPair(w, b, ICON_PAIR[w.uiIconInactive] or ICON_PAIR_DEFAULT)

			love.graphics.setColor(255, 255, 255, 255 * self.parent:getMouseAlpha())
			love.graphics.draw(b.buffer, b.hover, self.iconX + dx * self.iconSW, self.iconY + dy * self.iconSH,
				math.pi, self.iconSW, self.iconSH, b.w, b.h)
		end

		return hudDraw(self, ...)
	end
end

-- Laser (laser_pointer / laser_pointer_ir): the game draws it from the player's shoot position to the crosshair
-- hit point (aimLineRenderer.update). For an akimbo gun it starts at the gun that fires next and runs along that
-- gun's bullet line (same convergence as the shots), as long as the line to the hit point.
local aimLine = playerActor.aimLineRenderer

if aimLine and aimLine.update then
	local aimUpdate = aimLine.update

	function aimLine.update(self, ...)
		local o = self.weaponOwner
		local w = o and o.getWeapon and o:getWeapon()

		if not (w and w.LASER_ACTIVE and akimbo(w) and self.hitX and self.hitY) or rawget(o, "getShootPosition") ~= nil then
			return aimUpdate(self, ...)
		end

		local side = w.wepConfig.akFamily.muzzle[(rawget(w, "_akShots") or 0) % 2 == 1 and "right" or "left"].side
		local px, py = o:getShootPosition()
		local hx, hy = self.hitX, self.hitY
		local a = math.rad(o:getShootAngle()) + math.pi * 0.5
		local gx, gy = px + math.cos(a) * side, py + math.sin(a) * side
		local dx, dy = o.lookDeltaX, o.lookDeltaY
		local dist = math.max(CONVERGE_MIN, dx and dy and math.sqrt(dx * dx + dy * dy) or 0)
		local len = math.sqrt((hx - px) ^ 2 + (hy - py) ^ 2)
		local la = math.atan2(hy - py, hx - px) - math.atan2(side, dist)

		o.getShootPosition = function()
			return gx, gy
		end
		self.hitX, self.hitY = gx + math.cos(la) * len, gy + math.sin(la) * len

		local ok, err = pcall(aimUpdate, self, ...)

		o.getShootPosition = nil
		self.hitX, self.hitY = hx, hy

		if not ok then
			error(err, 0)
		end
	end
end

-- In-level: the second gun as its own item. Dropping an akimbo pistol drops one gun; the player keeps the other.
local function modSet(wep)
	local ids = {}

	for _, m in ipairs(wep:getMods()) do
		if m:getID() ~= MOD_ID[wep.id] then
			ids[#ids + 1] = m:getID()
		end
	end

	table.sort(ids)

	return table.concat(ids, ",")
end

-- The held akimbo gun becomes a single gun again; returns the other gun as a new single gun with the same mods,
-- ammo type and the dropped share of the mag (built the way the game loads a saved dropped weapon).
local function splitOff(wep)
	if wep:isReloading() then
		wep:cancelReload()
	end

	local data = wep:save()
	local mods = {}

	for _, m in ipairs(data.mods or {}) do
		if (type(m) == "table" and m.id or m) ~= MOD_ID[wep.id] then
			mods[#mods + 1] = m
		end
	end

	local total = wep:getMag()
	local dropped = math.floor(total / 2)

	data.mods, data.mag, data.reloading, data.fullReloadTime, data.fullReloadTimeStart = mods, dropped, false, 0, 0

	local other = weapons:instantiate(wep.id)

	other:load(data)
	wep:removeMod(wep:getModByID(MOD_ID[wep.id]), true)
	wep:setMag(total - dropped)
	wep:prepareWeaponIcon()

	return other
end

local isAkimbo = function(wep)
	return wep and rawget(wep, "_akimbo") and MOD_ID[wep.id]
end

-- Only the player's own drop (drop key) splits; a swap for another pistol (attemptPickUpWeapon passes
-- noOverflow = true) drops the whole pair, still akimbo.
local dropWeapon = playerActor.dropWeapon

function playerActor.dropWeapon(self, wep, noOverflow, ...)
	if noOverflow ~= nil or not isAkimbo(wep) then
		return dropWeapon(self, wep, noOverflow, ...)
	end

	local obj = splitOff(wep):makeWorldObject(self:getCenter())

	obj:playDropSound(0)
	obj:setSuspicious(true)
	self:calculateWeaponNoise()

	return wep:getAmmoType()
end

-- Holding the drop key throws the weapon: throw one gun, keep the other.
local throwState = npcStates:getData("player_throwing_weapon")

if throwState and throwState._throw then
	local throw = throwState._throw

	function throwState._throw(self, ...)
		local wep = self.weapon

		if not isAkimbo(wep) then
			return throw(self, ...)
		end

		local other = splitOff(wep)
		local x, y = self.actor:getPos()
		local obj = other:makeWorldObject(x, y)
		local a = math.rad(self.actor:getLookAngle() - 180)

		obj:makePhysical(a)
		obj:applyForce(math.cos(a) * self.throwPower, math.sin(a) * self.throwPower)
		self.actor:calculateWeaponNoise()
		self.actor:setState(self.actor:getStateObject("player_post_throw_cooldown"))
	end
end

-- Picking up a second identical gun: an extra prompt on a world pistol of the held pistol's id with the same
-- attachments and ammo type. It adds the akimbo mod to the held gun (saved with its mods like any attachment;
-- free: see keepInLoadout) and moves the world gun's rounds into the mag; its reserve goes to the player as vanilla.
local function canDual(obj, ply)
	local held, w = ply.PLAYER and ply:getWeapon(), obj.weapon

	return held and w and w.id == held.id and MOD_ID[held.id] and not rawget(held, "_akimbo")
		and not rawget(w, "_akimbo") and held.selectableModsMap and held.selectableModsMap[MOD_ID[held.id]]
		and w:getAmmoType() == held:getAmmoType() and modSet(w) == modSet(held)
end

-- A pair made in a level stays a pair: the akimbo mod becomes owned for that gun (free; the game would also unlock
-- it at level end, game.attemptLogUnlockedWeapons, as for any mod on a carried gun) and is added to the loadout
-- menu's selection for that gun (selectedMods, which the next level's loadout and the save's levelStartData use).
local function keepInLoadout(held)
	local id, modId = held.id, MOD_ID[held.id]
	local mod = weapons.getModData(modId)
	local pt = game.playthrough

	if pt and mod and not pt:getModUnlocked(mod, held) then
		pt:unlockMod(mod, held)
	end

	local menu = loadoutSelectionMenu
	local sel = menu and menu.selectedMods

	if sel and SLOT[id] then
		sel[id] = sel[id] or {}

		if not menu:_hasModInList(sel[id], modId) then
			table.insert(sel[id], {modId, SLOT[id]})
		end
	end
end

local dropped = objects.getClassData("dropped_weapon")

if dropped and dropped.interactionList then
	local list = dropped.interactionList

	for i = #list, 1, -1 do -- a hot reload (test builds) runs this file again
		if list[i].coopKey == "dualwield" then
			table.remove(list, i)
		end
	end

	-- First in the list (Tim): when it applies it's the default action and gets the first quick key, ahead of
	-- "Take"/"Swap" and "Unload"; when it doesn't (actionCheck false) those behave exactly as vanilla.
	table.insert(list, 1, {
		-- A stable name for this option: mods that replay interactions key on it, not on the bit id this insert shifts.
		coopKey = "dualwield",
		getText = function(obj)
			-- not _format2: an engine global the mod sandbox doesn't expose (crashed on hover in 0.5.0)
			local name = obj.weapon:getName()

			return (_T("ACTION_DUAL_WIELD", "Dual wield ${WEAPON}"):gsub("%${WEAPON}", function()
				return name
			end))
		end,
		actionCheck = function(obj, ply)
			return obj:checkPickupValidity(ply) and canDual(obj, ply)
		end,
		interact = function(obj, ply)
			if not canDual(obj, ply) then
				return
			end

			local held, w = ply:getWeapon(), obj.weapon

			if held:isReloading() then
				held:cancelReload()
			end

			held:addMod(weapons.initWeaponMod(MOD_ID[held.id]), true)
			held:setMag(held:getMag() + w:getMag())
			held:prepareWeaponIcon()
			obj:giveReserveAmmo(ply)
			sound:playWorld(w:getPickupSound(), ply, ply.x, ply.y)
			-- Not for a remote player's copy (marked coopNet): that would change this machine's unlocks and next loadout.
			if not rawget(ply, "coopNet") then
				keepInLoadout(held)
			end
			ply:goToTakeState()
			obj:remove()
		end
	})
	-- The game's own numbering (one bit per option, by list position), as at class registration.
	dropped:enumerateActions()
end

-- Test bridge: dw_test.lua only exists in a test install (never in the repo or a release).
pcall(require, "dw_test")
