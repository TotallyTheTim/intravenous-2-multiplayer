-- Roguelike: everyone has the Rogue (a P89 copy: 5 rounds, 2 s reload, 35 damage: 3 hits on 100 HP). Each match starts with every
-- player picking 1 of 3 random cards; after a round everyone but the winner picks one (a draw: everyone). Cards stack and
-- last until the match is won. The zone closes in as in Showdown. Hold Tab to see everyone's cards.
-- Who has what lives on the host (pvp.rlCards) and goes to everyone in "prlc". Each card is applied where it is
-- decided: damage taken on the victim's own screen (takeDamage, pvp.lua), gun stats on the shooter's, size on all.

local pvp = PVP
local S = pvp.S
local G = S.G
local T = S.T
local coop = S.coop
local layoutOf = S.layoutOf
local nameOf = S.nameOf
local now = S.now
local up = S.up
local rosterIds = S.rosterIds

local ROGUE = "rogue"
local BURST = "rlburst" -- the Rogue's own burst fire mode (Burst cards)
local PICK_TIME = 60 -- seconds to pick before a random card is taken for you
local TIMER_SHOWN = 30 -- the countdown only shows for the last this many (no rush at first)
local HOME_RATE = 1 / 24 -- Homing turns a bullet up to HOME_TURN degrees this often
local HOME_TURN, HOME_TURN_MORE = 2.5, 1.25 -- first card, each extra
local HOME_CONE = 20 -- half the cone, degrees (K.HOME_CONE_MORE: each extra card)
local HOME_RANGE = 1000
local SMART_WAIT = 0.4
local SMART_LOCK = 0.1 -- the aim locks this long into the wait
local SMART_FOLLOW = 3 -- after the lock the aim may still drift this many degrees toward the target, over the rest
local LAST_STAND = 0.3 -- Last Stand: below this share of max health
--@iv2 start
local DRILL_UNITS = 32 * 0.7 * 1.2 -- depth a DRILL card lets a bullet through (Tim 2026-11-07: 30% less than 2 walls of 16)
local DRILL_WALL = 16 -- each wall hit drills this far at DRILL_SPEED
--@iv2 end
--@iv3 start
-- DRILL (Tim 2026-12-02): damage is what a bullet drills with. Each unit of wall costs DRILL_LOSS_FLAT damage plus
-- DRILL_LOSS_PCT of what's left; under DRILL_MIN the bullet dies inside. Walls are 16 units: a Rogue shot (35) gets
-- through one with ~8 damage left, 50 ~1.6 walls, 100 ~51 units (3 walls), 300 ~129 (8). Measured on COOP_TEST with 0.9
-- flat first: 100 lost 25 per wall, 5 walls deep (too far, 2026-12-02). Inside it moves at its speed / (1 + slow): slow 0 at 300 damage,
-- 0.5 at 100, 2 at 50, ~7.5 at 25, from DRILL_SLOW_A * ((300 / damage) ^ DRILL_SLOW_P - 1).
local DRILL_WALL = 16 -- a drill with no measured length goes this far
--@iv3 end
local DRILL_OBJECT = 0.5 -- an object (crate, table, door...) costs half a wall's depth
-- Block, numbers from ROUNDS (Block.cs and its card prefabs, decompiled 2026-11-08). 1 ROUNDS unit = 20 units here.
-- Block and newer card numbers, in one table: LuaJIT allows 200 locals per chunk and this file reached that.
local K = {}
--@iv3 start
K.DRILL_MIN = 5
K.DRILL_LOSS_FLAT = 1.6
K.DRILL_LOSS_PCT = 0.005
K.DRILL_SLOW_A, K.DRILL_SLOW_P, K.DRILL_SLOW_FULL = 0.0755, 1.85, 300
K.DRILL_SLOW_MAX = 8 -- 800% slower at most: a nearly spent bullet still crawls out instead of stopping
-- Every drilling bullet gets at least pvp.rlDrillMinUnits(damage) in all (one budget per bullet, not per wall): the old
-- DRILL card's depth (32 * 0.7 * 1.2 = 26.9, about 1.7 walls) from 20 damage up, less for weaker bullets (Tim
-- 2026-12-02): 10 damage 20 units, 5 damage 10, straight lines in between and down to 0. Damage never drops below
-- DRILL_MIN on the way.
K.DRILL_MIN_UNITS = 32 * 0.7 * 1.2

-- Damage left after drilling `units` of wall (the per-unit step d = d * (1 - pct) - flat, in closed form).
function pvp.rlDrillAfter(d, units)
	local k = 1 - K.DRILL_LOSS_PCT
	local kn = k ^ math.max(0, units)

	return d * kn - K.DRILL_LOSS_FLAT * (1 - kn) / (1 - k)
end

-- Units of wall a bullet with `d` damage gets through before it's down to DRILL_MIN.
function pvp.rlDrillReach(d)
	if not d or d <= K.DRILL_MIN then
		return 0
	end

	local k = 1 - K.DRILL_LOSS_PCT
	local c = K.DRILL_LOSS_FLAT / (1 - k)

	return math.log((K.DRILL_MIN + c) / (d + c)) / math.log(k)
end

function pvp.rlDrillMinUnits(d)
	d = math.max(0, d or 0)

	if d >= 20 then
		return K.DRILL_MIN_UNITS
	elseif d >= 10 then
		return 20 + (K.DRILL_MIN_UNITS - 20) * (d - 10) / 10
	elseif d >= 5 then
		return 10 + 2 * (d - 5)
	end

	return 2 * d
end

-- How much slower inside a wall: 0.5 = half again as long.
function pvp.rlDrillSlow(d)
	if (d or 0) >= K.DRILL_SLOW_FULL then
		return 0
	end

	return math.min(K.DRILL_SLOW_MAX, K.DRILL_SLOW_A * ((K.DRILL_SLOW_FULL / math.max(1, d or 1)) ^ K.DRILL_SLOW_P - 1))
end

do
	local function near(a, b, e)
		return math.abs(a - b) <= e
	end

	assert(near(pvp.rlDrillMinUnits(20), 26.88, 0.01) and pvp.rlDrillMinUnits(10) == 20 and pvp.rlDrillMinUnits(5) == 10
		and near(pvp.rlDrillMinUnits(15), 23.44, 0.01) and pvp.rlDrillMinUnits(100) == K.DRILL_MIN_UNITS, "drill minimum")
	assert(near(pvp.rlDrillSlow(100), 0.5, 0.02) and near(pvp.rlDrillSlow(50), 2, 0.05) and pvp.rlDrillSlow(300) == 0, "drill slow")
	assert(near(pvp.rlDrillAfter(100, pvp.rlDrillReach(100)), K.DRILL_MIN, 0.01), "drill reach")
	assert(pvp.rlDrillReach(100) > 40 and pvp.rlDrillReach(100) < 65 and pvp.rlDrillReach(300) > 110, "drill depth")
end
--@iv3 end

K.BLOCK_WINDOW = 0.21 -- immune this long from each block; every bullet stopped restarts it (ROUNDS' 0.3 less 30%, Tim 2026-11-08)
K.BLOCK_CD = 4 -- cooldown from the press; +BLOCK_ADD per block card, Blink and Defender x0.7 instead
K.BLOCK_ADD = 0.25
K.GLITCH_TWICE = 0.3 -- Glitched Block: the second block comes this long after the first
K.BLOCK_STEP = 0.2 -- Implode holds the other block cards back this long; Echo's repeat comes this long after
K.BLOCK_GRACE = 0.4 -- a shooter's hit decided on their screen before they saw this bullet turn: still blocked
K.BLOCK_OWN_AGE = 0.25 -- your own bullet can be blocked once it's this old (a ricochet, not the shot leaving)
K.IMPLODE_PULL = 0.1 -- Implode: the pull and slow land this long after the block
K.BLOCK_SLOW = 0.5 -- Implode / Explode slow
K.FROST_SLOW = 0.5 -- Frost Slam, flat inside its reach (Tim 2026-11-08)
K.COLD_SLOW = 0.005 -- Cold Bullets: slow per point of the bullet's own damage, per card (Tim 2026-11-08)
K.SLOW_DECAY = 0.3 -- Implode / Explode's slow fades this much a second; no slow ever passes SLOW_MAX
K.SLOW_MAX = 0.9
K.SLOW_FADE = 4 -- Frost Slam and Cold Bullets add up, and always fade to nothing over this long from the last one
-- More ROUNDS cards. Bomb: bullets leave one where they end (its size follows the bullet's damage, 55 = 1x, half
-- weighted; +70% per extra card). Hurts everyone in sight, the shooter too, less toward the edge.
K.BOMB_DELAY = 0.35
K.BOMB_STICK = 0.8 -- a bomb stuck on a player goes off later

K.BOMB_DAMAGE = 30
K.BOMB_RADIUS = 80
K.BOMB_PUSH = 42
K.FIELD_DELAY = 10 -- Healing Field: heals anyone in it once, through walls (10 s, not ROUNDS' 1.5: time to counter it, Tim 2026-11-08)
K.FIELD_HEAL = 0.5 -- of max HP, at most FIELD_CAP
K.FIELD_CAP = 150
K.FIELD_RADIUS = 55
K.FIELD_LEVEL = 0.7
-- Radar Shot: the closest enemy in sight within RANGE, RADAR_WAIT after the block (as Smart Bounce's wait); one shot per
-- card, a whole burst with Burst cards in any fire mode, at RADAR_BURST damage. All free.
K.RADAR_RANGE = 240
K.RADAR_GAP = 0.1
K.RADAR_WAIT = 0.2
K.RADAR_BURST = 0.7
-- Grow: damage x e^(GROW_RATE x distance) up to GROW_MAX units (ROUNDS at 60 fps: 4/60 per unit over 40 units).
K.EMPOWER_DMG = 2 -- Empower: the next shot (ROUNDS' 1.5, too weak: Tim 2026-11-21)
K.EMPOWER_SPEED = 1.75
K.REWIND_TIME = 3 -- Rewind: seconds back per card
K.REWIND_CD = 5 -- Rewind: block cooldown per card, flat
K.BIG_REACH = 10 -- Big Bullets: extra hit reach per card (units, past the body; 14 -> 10, Tim 2026-11-22)
K.DIVE_DODGE = 0.5 -- Dolphin Dive: chance a hit misses while diving
K.HOME_CONE_MORE = 10 -- Homing: degrees of half-cone per extra card
K.SQUEEZE_MAX = 0.7 -- too big for a gap: this share of your speed when barely too big
K.SQUEEZE_MIN = 0.1 -- ...and this when only a normal body fits
K.MOLE_REACH = 64 -- Mole: how deep into a wall you go, from the nearest open floor (4 walls of 16; Tim 2026-11-14: twice the 2)
K.MOLE_SPEED = 1.25 -- of crawling speed, doubled per extra card (Tim 2026-11-14: was 30% of walking, too slow)
K.MOLE_CRAWL = 36 -- crawl speed, units/s: walkSpeedProne 20 against walkSpeed 30 = a measured 54 (estimate, not measured)
K.SQUEEZE_SMALL = 7 -- under normal health a body fits a 1-wall gap (16), everyone else a 2-wall gap (32)
K.ZONE_PULL = 12 -- Zone Magnet: units a second per card while the zone closes, holder on the zone's edge (Tim 2026-11-18: 8 was too weak)
K.ZONE_FAR = 3 -- Zone Magnet: pull cap for a holder far outside the zone, times ZONE_PULL
K.ZONE_STILL = 0.25 -- of ZONE_PULL while the zone waits or has closed
K.ZONE_ROOM = 300 -- units the centre may drift from its start even before the zone shrinks
K.LIGHTS_SHARE = 100 -- Lights Out: percent of the lamps
K.LIGHTS_TIME = 4 -- they go out (and come back) one after another over this long, nearest the player first (mostly)
K.LIGHTS_DEAD = 5 -- the holder died: the lights stay out this long
K.LIGHTS_NEAR = 5 -- the holder dying or Fake Corpse: this many nearby lights go for good
K.FAKE_JUMP = 70 -- Fake Corpse: how far from the body you end up
K.FAKE_SAFE_MORE, K.FAKE_JUMP_MORE = 0.25, 30 -- Fake Corpse: each extra card
K.FAKE_AT = 0.5 -- Fake Corpse: going below this share of the bar
K.FAKE_SAFE = 0.5 -- immune and stuck prone this long
K.FAKE_FADE = 5 -- from FAKE_ALPHA back to solid over this long, or at once on standing up
K.FAKE_ALPHA = 0.1
K.FAKE_HP = 2 -- everyone else's health bar for you reads empty this long
K.BOMB_REF = 30 -- a Timed Detonation bullet of this damage has the plain radius
K.SQUEEZE_AFTER = 0.2
K.GROW_RATE = 4 / 60 / 20 / 3 * 0.8 -- a third of ROUNDS' (Tim 2026-11-08), 20% less (2026-11-21)
K.GROW_MAX = 800
K.BRAWL_MULT = 3 -- Brawler: health and seconds, for the first card; half of each per extra card
K.BRAWL_TIME = 3
local COMBO_TIME = 2
local BLINK_RANGE = 120 -- 3 m
-- Reach per card kind and how much each extra card scales it (ROUNDS' levelScaleM).
K.IMPLODE_RADIUS = 180
K.IMPLODE_LEVEL = 0.8
K.EXPLODE_RADIUS = 130
K.EXPLODE_LEVEL = 0.5
K.FROST_RADIUS = 100
K.FROST_LEVEL = 0.7
local PUSH_DIST, PUSH_TIME = 140, 0.2 -- Explode: how far it throws, scaled by EXPLODE_LEVEL per extra card
local PULL_TIME, PULL_GAP = 0.15, 30 -- Implode: how long the pull takes, where it stops (body to body)
local LUNGE_TIME = 0.2
local LUNGE_SPEED, LUNGE_HIT, LUNGE_THROW = 650, 30, 100 -- Lunge: units/s; body slam damage (per card) and throw
local KNOCK, KNOCK_MAX = 0.5, 40 -- gun hit: units pushed per damage point (50 -> 25), at most this per bullet
local KNOCK_DECAY = 9 -- knockback velocity falls off at this rate (1/s): an impulse of d * KNOCK_DECAY slides d units
local KNOCK_MAXV = 1600 -- top knockback speed (units/s)
local KNOCK_PELLETS = 0.6 -- split shots (Shotgun, Barrage) push each pellet up to 60% harder: 1 + 0.6 * (1 - 1 / pellets)
local KNOCK_STREAK, KNOCK_STREAK_T = 0.05, 0.35 -- rapid hits from one shooter: +5% per hit in the streak (up to 5)
-- Hitlag (Smash): a Rogue hit freezes the victim white for HITLAG_BASE + HITLAG_PER per damage point of one bullet
-- (50 -> 0.024 s, a Barrage pellet ~0.01 s), at most HITLAG_MAX, then the knockback lands. Hits during a freeze extend
-- it up to HITLAG_CAP from its start; after one, HITLAG_COOL with no freeze so a stream can't stun-lock.
local HITLAG_BASE, HITLAG_PER, HITLAG_MAX = 0.004, 0.0004, 0.03 -- 20% of the first numbers (Tim 2026-11-08: stunlocks)
local HITLAG_CAP, HITLAG_COOL = 0.04, 0.3
local SLAM_V, SLAM_PER, SLAM_MAXD = 180, 35, 35 -- into a wall faster than SLAM_V: 1 damage per SLAM_PER over it, max
local RECOIL = 5 -- own shot: units per plain 50-damage bullet's worth fired
local addFx, sendFx, localFx -- the effects helpers (defined with the block code, used earlier too)
--@iv2 start
local DRILL_SPEED = 16 / 0.8 * 0.7 -- speed inside a wall (units/s): each wall face takes about 1.14 s (a tile wall has two)
--@iv2 end
local PHOENIX_DELAY = 2 -- seconds dead before a Phoenix respawn
local PHOENIX_GRACE = 1.5 -- host: a respawn just announced still counts as alive while its health arrives
local RADIUS = 15 -- the player's hit circle (hitboxW 30 / 2)
local VENT_MAX = 1.7 -- health multiplier above which you don't fit in a vent

-- Empower's shot (ROUNDS' Empower.Attack): only its fastest pellet. `shot.done`: its block cards go off once.
function pvp.rlEmpowerBullet(b, shot)
	b:setDamage((b.damage or 0) * K.EMPOWER_DMG, (b.gibDamage or 0) * K.EMPOWER_DMG)
	b:setSpeed((b.speed or 0) * K.EMPOWER_SPEED)
	b.rlEmpower = shot

	-- The empowered glow ends with the shot, on every screen.
	local o = b.weapon and b.weapon.owner
	local c = o and coop()
	local n = c and c.players.api.netId(o)

	if n and pvp.rlComboOf then
		pvp.rlComboOf[n] = nil
	end
end

local CARDS = {
	{ id = "huge", tier = "c", kind = "body", name = "Huge", text = "+120% health, -10% movement speed, reloading takes 25% longer." },
	{ id = "tactical", tier = "c", kind = "body", name = "Tactical Reload", text = "Take 60% less damage while reloading." },
	{ id = "pressr", tier = "c", kind = "gun", name = "Press R?", text = "+75% bullets per magazine (multiplies with other mag cards, rounded up)." },
	{ id = "phoenix", tier = "l", kind = "body", name = "Phoenix", text = "-50% health. Once per round you revive where you died, with a free block that also resets its cooldown." },
	{ id = "quick", tier = "c", kind = "gun", name = "Quickshot", text = "+80% bullet speed." },
	{ id = "ricochet", tier = "r", kind = "gun", name = "Ricochet", text = "+3 ricochets. Bullets always bounce off walls, 30% slower and 25% less damage per bounce." },
	{ id = "sneaky", tier = "r", kind = "body", name = "Sneaky", text = "While prone you are see-through." },
	{ id = "glass", tier = "r", kind = "fight", name = "Glass Cannon", text = "+60% damage, -40% health." },
	{ id = "hands", tier = "r", kind = "gun", name = "Fast Hands", text = "Reload 50% faster." },
	{ id = "lifesteal", tier = "r", kind = "fight", name = "Lifesteal", text = "Heal 30% of the damage you deal." },
	{ id = "fullauto", tier = "r", kind = "gun", name = "Full Auto", text = "The Rogue gets a full-auto mode (fire mode key). +100% fire rate, +35% in the mag, 62% damage, 50% less accurate." },
	{ id = "heavy", tier = "c", kind = "fight", name = "Heavy Rounds", text = "+50% damage, +50% knockback, -25% fire rate, -15% bullet speed. Doors break faster." },
	{ id = "light", tier = "c", kind = "fight", name = "Light Rounds", text = "-20% damage, -30% knockback, +40% bullet speed, +35% fire rate, +20% in the mag, reload 15% faster." },
	{ id = "laststand", tier = "c", kind = "body", name = "Last Stand", text = "Below 30% health you take 50% less damage." },
	{ id = "noscope", tier = "r", kind = "fight", name = "NO SCOPE", text = "Four times less accurate. Twice the damage." },
	{ id = "swift", tier = "c", kind = "body", name = "Swift", text = "Move 20% faster." },
	{ id = "homing", tier = "l", kind = "gun", name = "Homing", text = "Bullets curve toward anyone in a 40 degree cone ahead of them, you too. Bullets 60% slower, 20% faster while they see a target. Extra cards: a wider cone (+20 degrees) and faster turning." },
	{ id = "smart", tier = "l", kind = "gun", name = "Smart Bounce", text = "+1 ricochet. A bounce waits 0.4 s, then flies at the visible enemy nearest its path. Smart bounces keep full damage and speed." },
	{ id = "shotgun", tier = "r", kind = "fight", name = "Shotgun", text = "3 bullets per shot (+1 per extra card) at 50% damage each. Full damage to 3 m, down to 25% at 20 m. 30% less accurate." },
	{ id = "barrage", tier = "l", kind = "fight", name = "Barrage", text = "4x the bullets per shot, 72% less damage each. Less accurate." },
	{ id = "burst", tier = "r", kind = "gun", name = "Burst", text = "Adds a burst mode: +2 rounds per burst, +15% in the mag. Bursts fire twice as fast." },
	{ id = "marksman", tier = "r", kind = "gun", name = "Marksman", text = "Half the fire rate. Three times as accurate." },
	{ id = "precision", tier = "c", kind = "gun", name = "Precision", text = "50% more accurate. +15% bullet speed." },
	{ id = "regen", tier = "c", kind = "body", name = "Regeneration", text = "Regen 1% of your max health a second (at most 3 health) when standing still and not taking damage for 1 second." },
	{ id = "lunge", tier = "r", kind = "fight", name = "Lunge", text = "Blocking launches you forward. Ramming someone hits them for up to 30 by your speed. Ends in a second block. +0.25 s block cooldown." },
	{ id = "blink", tier = "r", kind = "fight", name = "Blink Strike", text = "Blocking teleports you 3 m forward, through walls. -30% block cooldown, +25% health." },
	{ id = "implode", tier = "r", kind = "fight", name = "Implode", text = "Blocking pulls everyone near you in and slows them, then your other block cards play. +50% health, +0.25 s block cooldown." },
	{ id = "explode", tier = "r", kind = "fight", name = "Explode", text = "Blocking blasts everyone near you away and slows them. Slamming into a wall hurts. +50% health, +0.25 s block cooldown." },
	{ id = "defender", tier = "r", kind = "fight", name = "Defender", text = "-30% block cooldown. +30% health." },
	{ id = "frost", tier = "c", kind = "fight", name = "Frost Slam", text = "Blocking slows everyone near you 50%, fading over 4 s. +30% health, +0.25 s block cooldown." },
	{ id = "breload", tier = "l", kind = "fight", name = "Block Reload", text = "Blocking reloads your gun at once. +0.25 s block cooldown." },
	{ id = "field", tier = "c", kind = "fight", name = "Healing Field", text = "Blocking leaves a field that heals anyone in it 50% of their max health (at most 150) after 10 s, enemies too. +30% health, +0.25 s block cooldown." },
	{ id = "radar", tier = "r", kind = "fight", name = "Radar Shot", text = "0.2 s after a block, a free shot at the closest enemy you can see within 6 m. With Burst cards a whole free burst at 70% damage, in any mode. +30% health, +0.25 s block cooldown." },
	{ id = "timed", tier = "c", kind = "gun", name = "Timed Detonation", text = "Bullets do no damage themselves: they leave a bomb on every wall they hit, where they end, and stuck to anyone they hit. It goes off for 90% of the bullet's damage, less further from it; you get hurt too. More cards: -10% damage, +70% range and a 50% longer fuse each. Reloading takes 0.25 s longer." },
	{ id = "grow", tier = "r", kind = "gun", name = "Grow", text = "Bullets get bigger and deal more damage the farther they fly (x1.2 at 5 m, x1.4 at 10 m, x2 at 20 m). Reloading takes 0.25 s longer." },
	{ id = "titan", tier = "l", kind = "body", name = "Titan", text = "+300% health. You lose 2.5% of your max health a second: 40 s from full." },
	{ id = "spray", tier = "l", kind = "gun", name = "Spray and Pray", text = "Adds a full-auto mode. +100% fire rate, half the damage, and every shot has a 50% chance not to use a bullet. 30% less accurate, 30% slower bullets." },
	{ id = "mole", tier = "r", kind = "body", name = "Mole", text = "While prone, push into a wall to crawl into it. Go anywhere up to 4 walls from open floor, out into whatever is on the other side (outlined while prone). A bit faster than crawling, you can't stand up inside. Each extra card doubles the speed." },
	{ id = "fake", tier = "l", kind = "body", name = "Fake Corpse", text = "Dropping below 50% health leaves a corpse of you, jumps you away from it and drops you prone, nearly invisible and immune for 0.5 s. You fade back in over 5 s, or at once by standing up. Your health bar reads empty to others for 2 s. Once a round per card. Extra cards: +0.25 s immune, 30 units farther." },
	--@iv2 start
	{ id = "iv3prone", tier = "r", kind = "gun", name = "IV 3 Prone", text = "Shoot while lying prone, once you're fully down (not while getting down or up). While prone: half the accuracy, half the fire rate, reloads take twice as long." },
	--@iv2 end
	--@iv3 start
	{ id = "iv3prone", tier = "r", kind = "gun", once = true, name = "Prone shooting", text = "Shoot while lying prone, once you're fully down (not while getting down or up)." },
	--@iv3 end
	{ id = "slide", tier = "r", kind = "body", name = "Dolphin Dive", text = "Going prone while sprinting dives you forward as far as a Lunge, without hitting anyone. 50% chance to dodge a hit while diving (extra cards don't add to it)." },
	{ id = "lightsout", tier = "r", kind = "body", name = "Lights Out", text = "Going prone slowly turns off every light, spreading out from you. Standing up, or 5 s after you die, they slowly come back from where you are. Fake Corpse turns off 5 nearby lights for good." },
	{ id = "swap", tier = "r", kind = "gun", name = "Body Swap", text = "The first shot of every mag swaps you with whoever it hits, and still does its damage. Every bullet of that shot swaps. Miss and that's your swap gone." },
	{ id = "toploader", tier = "c", kind = "gun", name = "Top Loader", text = "Reload one bullet at a time, each one (mag size / 2) times faster than a full reload. Shooting stops it." },
	{ id = "zonemagnet", tier = "c", kind = "body", name = "Zone Magnet", text = "While the zone closes it drifts slowly toward you. Everyone with this card pulls on it." },
	{ id = "getover", tier = "r", kind = "gun", name = "Get Over Here", text = "Your bullets pull players toward you instead of pushing them, +50% knockback. A second card flips it back to a push, +50% again." },
	-- Brawler removed (Tim 2026-11-23). Its code stays (brawling) for no one: count(n, "brawler") is 0.
	{ id = "kickback", tier = "c", kind = "gun", name = "Kickback", text = "Your bullets knock players back twice as far." },
	{ id = "echo", tier = "r", kind = "fight", name = "Echo", text = "Every block triggers another block 0.2 s later. +30% health, +0.25 s block cooldown." },
	{ id = "combo", tier = "r", kind = "fight", name = "Empower", text = "Blocking makes the fastest bullet of your next shot do +100% damage and fly 75% faster. Where it first hits, your block cards go off. +0.25 s block cooldown." },
	{ id = "photo", tier = "r", kind = "body", name = "Photosynthesis", text = "In the light, heal up to 4% of your max health a second (at most 12 health) after 2 s without damage. Nothing in the dark." },
	{ id = "thief", tier = "r", kind = "fight", name = "Thief Hands", text = "Bullets you block go into your mag, and can overfill it. +0.25 s block cooldown." },
	--@iv2 start
	{ id = "drill", tier = "l", kind = "gun", name = "DRILL", text = "Bullets slowly drill through walls about 1.5 walls thick (each card adds as much). They know before going in: the sparks die down just before one breaks out, too thick and it stops inside. No ricochets. Quickshot drills faster and deeper." },
	--@iv2 end
	--@iv3 start
	{ id = "drill", tier = "l", kind = "gun", once = true, name = "DRILL", text = "Bullets drill through walls. Every bit of wall costs damage and the bullet dies inside when it runs out: a 100 damage shot gets through about 3 walls, 300 about 8; any shot of 20 or more at least about 1.7 walls, less below. Weak bullets drill slowly, strong ones barely slow down. No ricochets." },
	--@iv3 end
	{ id = "slow", tier = "c", kind = "gun", name = "Cold Bullets", text = "Hits slow the target 0.5% per point of the bullet's damage (25% a plain bullet), adding up to 90% at most. Fades over 4 s. Reloading takes 0.25 s longer." },
	{ id = "lastbreath", tier = "l", kind = "body", name = "Last Breath", text = "When you die, stay alive for 2 more seconds." },
	{ id = "count", tier = "r", kind = "gun", name = "Make It Count", text = "65% fewer bullets in the mag (rounded up), triple the damage." },
	{ id = "bundle", tier = "r", kind = "gun", name = "Bundled Ammo", text = "65% fewer bullets in the mag (rounded up), each shot fires 3 bullets at full damage." },
	{ id = "spin", tier = "r", kind = "gun", name = "Spin 'r up!", text = "Fire rate starts at -50% and spins up while you keep firing, to +100% after 1.5 s of continuous fire (any fire mode). Each extra card: +50% more top speed, 1 s more to get there. Stop for a moment and it winds down. +50% bullets per magazine, -35% damage." },
	{ id = "camper", tier = "c", kind = "gun", name = "Camper", text = "Standing still: twice as accurate, 30% faster bullets. Less the faster you move: nothing at a run, worse than normal at a sprint." },
	{ id = "rewind", tier = "r", kind = "fight", name = "Rewind", text = "After your other block cards, a block rewinds you to where you were 3 s ago (+3 s per card), with the health and ammo you had then. +5 s block cooldown." },
	--@iv3 start
	-- Resolved by the host when picked (addPick): neither stays in your cards.
	{ id = "lucky", tier = "r", kind = "fight", name = "Lucky Draw", text = "Draw 3 random cards. Good or bad: any card can come up, glitches too (never Lucky Draw itself)." },
	{ id = "steal", tier = "m", kind = "fight", name = "Thief", text = "Steal 2 random cards from the other players. With more players some may lose none; in a 1v1 both come from the same player." },
	--@iv3 end
	{ id = "big", tier = "c", kind = "gun", name = "Big Bullets", text = "Your bullets hit anyone who comes within 10 units of them (+10 per card), even around a corner. A faint red ring shows their reach." },
}
-- Starting weapons (Tim 2026-11-22): the host allows some in the lobby; with more than one each player picks before
-- their first card. Each is its own weapon (the look of its base gun); every card works on its numbers. About the same
-- damage over a mag and its reload (100 HP): Rogue 3 hits, Shotgun 2 up close, Sniper 2, SMG and LMG 9.
--   mag, dmg (per bullet), rof (a minute), reload (s), spread and speed (x the Rogue's), pellets, auto (full-auto mode)
--   Feel (Tim 2026-11-23, "the new guns feel weird"): kick = recoil push + own screen shake per shot (x the Rogue's, also
--   scaled by damage), knock = knockback on a hit (x, by real damage), falloff = pellets lose their damage over this many seconds (x the damage cards),
--   slowFire / slowAfter = move speed while firing (LMG) / for a moment after a shot (Sniper), lag = hitlag cap x.
pvp.RL_GUNS = {
	{ id = "rogue", card = "gun_rogue", base = "p89", parent = "pistol_reload_weapon_base", name = "Rogue Pistol",
		mag = 4, dmg = 35, rof = 200, reload = 2, spread = 1, speed = 1, pellets = 1, kick = 1, knock = 1,
		text = "4 rounds, 35 damage, 200 a minute. 2 s reload." },
	{ id = "rogue_shotgun", card = "gun_shotgun", base = "saiga12k", parent = "ak47", name = "Shotgun",
		mag = 3, dmg = 12, rof = 120, reload = 2.2, spread = 3, speed = 1.4, pellets = 5, kick = 1.8, knock = 1.8, falloff = 1.5,
		text = "3 shells, 5 pellets of 12 damage each, 120 a minute. Wide spread, pellets lose damage over 1.5 s, hard knockback. 2.2 s reload." },
	{ id = "rogue_sniper", card = "gun_sniper", base = "r700", parent = "tube_reload_weapon_base", name = "Sniper",
		mag = 1, dmg = 90, rof = 60, reload = 2.6, spread = 0.5, speed = 3.5, pellets = 1, kick = 2.5, knock = 2.2,
		slowAfter = 0.7, lag = 2,
		text = "1 round, 90 damage. Twice as accurate, very fast bullets, big knockback. Slows you a moment after each shot. 2.6 s reload." },
	{ id = "rogue_smg", card = "gun_smg", base = "mini_uzi", name = "SMG",
		mag = 12, dmg = 10, rof = 720, reload = 2, spread = 1.5, speed = 1.4, pellets = 1, auto = true, kick = 0.6, knock = 0.9,
		text = "12 rounds, 10 damage, 720 a minute, full auto. 50% less accurate. 2 s reload." },
	{ id = "rogue_lmg", card = "gun_lmg", base = "g36c", parent = "ar15", name = "LMG",
		mag = 45, dmg = 12, rof = 330, reload = 6.5, spread = 1.3, speed = 1.3, pellets = 1, auto = true, kick = 0.8, knock = 1,
		slowFire = 0.75,
		text = "45 rounds, 12 damage, 330 a minute, full auto. 30% less accurate, 25% slower while firing. 6.5 s reload." },
}
pvp.RL_WEAPON, pvp.RL_GUNCARD = {}, {} -- weapon id -> gun; gun card id -> gun

for _, g in ipairs(pvp.RL_GUNS) do
	pvp.RL_WEAPON[g.id], pvp.RL_GUNCARD[g.card] = g, g
	-- Gun cards: never in the random offer (tier "g" isn't in TIERS), only in a gun pick.
	CARDS[#CARDS + 1] = { id = g.card, tier = "g", kind = "gun", name = g.name, text = g.text }
end

CARDS[#CARDS + 1] = { id = "whosgun", tier = "l", kind = "gun", name = "Who's gun is this?",
	text = "+25% damage. Right after this card, switch to any starting weapon, even ones the host turned off. Your cards carry over." }

local CARD = {}

for _, cd in ipairs(CARDS) do
	CARD[cd.id] = cd
end

-- The guns the host allows this match (pvp.kit.guns, from the lobby option), as weapon ids; the Rogue if none.
function pvp.rlAllowedGuns()
	local out = {}

	for id in tostring(pvp.kit and pvp.kit.guns or ""):gmatch("[^,]+") do
		if pvp.RL_WEAPON[id] then
			out[#out + 1] = id
		end
	end

	if #out == 0 then
		out[1] = "rogue"
	end

	return out
end

-- Player n's gun: the last gun card they picked, else the only allowed one (no pick then), else the Rogue.
function pvp.rlGunOf(n)
	local list = pvp.rlCards[n] or {}

	for i = #list, 1, -1 do
		local g = pvp.RL_GUNCARD[list[i]]

		if g then
			return g
		end
	end

	local allowed = pvp.rlAllowedGuns()

	return #allowed == 1 and pvp.RL_WEAPON[allowed[1]] or pvp.RL_GUNS[1]
end

-- A gun pick waiting for player n: "all" right after Who's gun is this?, "allowed" when the host allows several and
-- n hasn't picked one this match; nil otherwise.
function pvp.rlGunPending(n)
	local last, who = 0, 0

	for i, id in ipairs(pvp.rlCards[n] or {}) do
		if pvp.RL_GUNCARD[id] then
			last = i
		elseif id == "whosgun" then
			who = i
		end
	end

	if who > last then
		return "all"
	end

	if last == 0 and #pvp.rlAllowedGuns() > 1 then
		return "allowed"
	end
end

function pvp.rlGunOffer(which)
	local out = {}

	for _, id in ipairs(which == "all" and {} or pvp.rlAllowedGuns()) do
		out[#out + 1] = pvp.RL_WEAPON[id].card
	end

	if which == "all" then
		for _, g in ipairs(pvp.RL_GUNS) do
			out[#out + 1] = g.card
		end
	end

	return out
end

-- The gun's own icon (its base gun's, as the loadout menu shows it), for the weapon pick.
function pvp.rlGunArt(gun)
	local def = weapons.registeredByID[gun.id] or weapons.registeredByID[gun.base]
	local q = def and G.quadLoader:getQuadStructure(def.uiIconIdle or def.uiIcon)

	return q and { img = q.texture, quad = q.quad, w = q.w, h = q.h }
end

-- Spin 'r up!: how spun up player n's gun is, 0..1, by seconds of continuous fire (Tim 2026-11-22): full after SPIN_TIME
-- s, SPIN_MORE more per extra card (more cards spin higher but take longer). Fire counts as continuous while the next
-- shot comes within the hold: SPIN_HOLD s or 2.5 of the gun's normal shots (rlBurstGap is 2), whichever is longer, so
-- single fire, bursts (their gap is 2 shots) and slow guns spin up too, not only full auto. Past the hold it winds down
-- at SPIN_DOWN a second. Kept on every screen from the shots it sees (copies fire here too).
K.SPIN_TIME, K.SPIN_MORE, K.SPIN_HOLD, K.SPIN_DOWN = 1.5, 1, 0.7, 0.8
pvp.rlSpin = pvp.rlSpin or {}

function pvp.rlSpinOf(n, t)
	local sp = pvp.rlSpin[n]

	if not sp then
		return 0
	end

	local idle = t - sp.at - (sp.hold or K.SPIN_HOLD)

	return idle > 0 and math.max(0, sp.s - idle * K.SPIN_DOWN) or sp.s
end

-- gap: two of the gun's normal shots, in s (its rlBurstGap).
function pvp.rlSpinShot(n, t, cards, gap)
	local sp = pvp.rlSpin[n]
	local s = pvp.rlSpinOf(n, t)
	local hold = math.max(K.SPIN_HOLD, 1.25 * (gap or 0))

	-- The time since the last shot counts only while the fire is continuous.
	if sp and t - sp.at <= hold then
		s = s + (t - sp.at) / (K.SPIN_TIME + K.SPIN_MORE * math.max(0, (cards or 1) - 1))
	end

	pvp.rlSpin[n] = { s = math.min(1, s), at = t, hold = hold }
end

-- Fire rate factor from the spin: 0.5 cold, 2 fully spun (+0.5 more per extra card).
function pvp.rlSpinRof(cards, s)
	return cards > 0 and 0.5 + s * (1.5 + 0.5 * (cards - 1)) or 1
end

assert(pvp.rlSpinRof(0, 1) == 1 and pvp.rlSpinRof(1, 0) == 0.5 and pvp.rlSpinRof(1, 1) == 2)

-- Camper: from how fast the player really moves (its body's velocity / 2, the game's speed scale: 30 walking slowly,
-- 90 running, more sprinting): 1 at a standstill, 0 at a run, -0.5 at a sprint.
function pvp.rlCamp(p)
	local vx, vy = 0, 0

	if p and p.body and not p.body:isDestroyed() then
		vx, vy = p.body:getLinearVelocity()
	elseif p and p.velocityLength then
		vx = p.velocityLength
	end

	local v = math.sqrt(vx * vx + vy * vy) / 2

	if v <= 15 then
		return 1
	elseif v <= 90 then
		return 1 - (v - 15) / 75
	end

	return -math.min(0.5, (v - 90) / 120)
end

assert(pvp.rlCamp({ velocityLength = 0 }) == 1 and pvp.rlCamp({ velocityLength = 180 }) == 0)

function pvp.rlGunOfWeapon(w)
	return w and w.getID and pvp.RL_WEAPON[w:getID()] or pvp.RL_GUNS[1]
end

-- Move speed while firing (LMG) or just after a shot (Sniper): p.rlShotAt is set by every shot this screen sees.
function pvp.rlFireSlow(p, t)
	local w = p and p.weapon
	local g = w and pvp.RL_WEAPON[w.getID and w:getID() or ""]
	local since = t - (p and p.rlShotAt or -9)

	if g and g.slowFire and since < 0.25 then
		return g.slowFire
	elseif g and g.slowAfter and since < 0.5 then
		return g.slowAfter
	end

	return 1
end

function pvp.rlIsGun(id)
	return id ~= nil and pvp.RL_WEAPON[id] ~= nil
end

local mode = { id = "roguelike", label = "Roguelike", zone = true, noDrop = true, realHp = true, lines = {
	"Everyone has the Rogue. Pick a card each game,",
	"and after every round you don't win. First to %d wins.",
	"Right click blocks.",
} }

pvp.modes[#pvp.modes + 1] = mode
pvp.modes[mode.id] = mode

pvp.rlCards = pvp.rlCards or {} -- netId -> { "huge", "quick", ... } in pick order (repeats stack)
pvp.rlCnt = pvp.rlCnt or {} -- netId -> { huge = 2, ... }
pvp.rlUsed = pvp.rlUsed or {} -- netId -> Phoenix respawns used this round
pvp.rlUsedAt = pvp.rlUsedAt or {}

local function on()
	return pvp.match == true and pvp.mode == mode.id
end

-- Hook guards hold this load's token, not true: a hot reload puts the game's functions back and runs this file again,
-- and a new token lets it hook them again (a plain flag left on the game's tables kept the hooks off after a reload).
local INSTALL = {}

local function netOf(p)
	local c = coop()

	return c and p and c.players.api.netId(p)
end

-- A falloff gun's bullet: its share of damage left, from 1 down to 0 over falloff seconds. The loss is a fixed amount
-- a second (the plain pellet's damage over falloff), so a pellet with more damage (cards) lasts longer, and faster
-- bullets go further before they fade.
function pvp.rlPelletFade(b)
	local w = b.weapon
	local g = w and w.getID and pvp.RL_WEAPON[w:getID()]

	if not (g and g.falloff and b.rlAge) then
		return 1
	end

	local om = pvp.rlOutMult and w.owner and pvp.rlOutMult(netOf(w.owner)) or 1

	return math.max(0, 1 - b.rlAge / (g.falloff * math.max(0.1, om)))
end

local function count(n, id)
	local t = n and pvp.rlCnt[n]

	return t and t[id] or 0
end

local function countOf(p, id)
	return on() and count(netOf(p), id) or 0
end

-- A bomb's fuse: 0.35 s (0.8 s stuck on a player), x1.5 for each Timed Detonation card past the first (Tim 2026-11-23).
function pvp.rlBombFuse(fx)
	local n = fx.n and pvp.rlCards and count(fx.n, "timed") or 1

	return (fx.e and K.BOMB_STICK or K.BOMB_DELAY) * 1.5 ^ math.max(0, n - 1)
end

-- Shared randomness for Rogue bullets: every screen draws the same numbers for the same shot, pellet and bounce.
-- A shot's seed comes from (shooter, shot number, match): never sent, derived the same way everywhere. Draws are
-- stateless hashes of (seed, stream, n), so a lost or late message can't shift later ones.
local bit = bit or require("bit")
local RNG = {}

-- Park-Miller minimal standard (exact in doubles), a few rounds over the mixed key.
function RNG.pm(seed, s, n)
	local x = (seed * 7919 + s * 104729 + n * 1299709) % 2147483646 + 1

	for _ = 1, 3 do
		x = x * 48271 % 2147483647
	end

	return x / 2147483647
end

-- xorshift32 over the key (bit ops are 32-bit signed in LuaJIT: normalise to 0..1).
function RNG.xs(seed, s, n)
	local x = bit.bxor(bit.tobit(seed), bit.tobit(s * 668265263), bit.tobit(n * 374761393))

	if x == 0 then
		x = 2463534242
	end

	for _ = 1, 3 do
		x = bit.bxor(x, bit.lshift(x, 13))
		x = bit.bxor(x, bit.rshift(x, 17))
		x = bit.bxor(x, bit.lshift(x, 5))
	end

	return (x % 4294967296) / 4294967296
end

-- MurmurHash3's 32-bit finaliser (fmix32) over the key: a strong integer hash.
local function mul32(a, b)
	-- 32-bit wrap-around multiply from 16-bit halves (doubles stay exact).
	local al, ah = a % 65536, math.floor(a / 65536) % 65536

	return (al * b + ((ah * b) % 65536) * 65536) % 4294967296
end

function RNG.fmix(seed, s, n)
	local h = (seed + s * 2654435761 + n * 40503) % 4294967296

	h = bit.bxor(h, bit.rshift(bit.tobit(h), 16)) % 4294967296
	h = mul32(h, 2246822507)
	h = bit.bxor(h, bit.rshift(bit.tobit(h), 13)) % 4294967296
	h = mul32(h, 3266489909)
	h = bit.bxor(h, bit.rshift(bit.tobit(h), 16)) % 4294967296

	return h / 4294967296
end

-- fmix with the seed hashed on its own first: neighbouring seeds (shot 41, shot 42) land far apart.
function RNG.fmix2(seed, s, n)
	local hs = math.floor(RNG.fmix(seed, 0, 0) * 4294967296)

	return RNG.fmix(hs, s, n)
end

pvp.rlRng = pvp.rlRng or "fmix2" -- measured best overall (rl_sync_results); tests switch it
pvp.RNG = RNG

local function draw(seed, s, n)
	return RNG[pvp.rlRng](seed, s, n)
end

-- The shot's seed on every screen.
local function shotSeed(n, k)
	local m = (pvp.kit and pvp.kit.m) or 0

	return math.floor(draw(m % 2147483647, n, k) * 2147483646) + 1
end

-- Split shots (Shotgun, Barrage): the pellets' speeds spread evenly over PELLET_SPREAD either way, dealt out in a random
-- order, the same on every screen: 3 pellets are -5%, 0 and +5% (Tim 2026-11-08).
K.PELLET_SPREAD = 0.05

function pvp.rlPelletOffset(i, n, rnd)
	if n <= 1 then
		return 0
	end

	local order = {}

	for j = 1, n do
		order[j] = j
	end

	for j = n, 2, -1 do
		local k = math.floor(rnd(j) * j) + 1

		order[j], order[k] = order[k], order[j]
	end

	return K.PELLET_SPREAD * (2 * (order[i] - 1) / (n - 1) - 1)
end

do
	local seen = {}

	for i = 1, 3 do
		seen[#seen + 1] = pvp.rlPelletOffset(i, 3, function()
			return 0.4
		end)
	end

	table.sort(seen)
	assert(math.abs(seen[1] + 0.05) < 1e-9 and math.abs(seen[2]) < 1e-9 and math.abs(seen[3] - 0.05) < 1e-9)
	assert(pvp.rlPelletOffset(1, 1, nil) == 0)
end

local function pelletOffsetOf(seed, i, n)
	return pvp.rlPelletOffset(i, n, function(j)
		return draw(seed, 4000 + j, 7)
	end)
end

function pvp.rlPelletSpeed(b, sp, seed, i, n)
	if n > 1 and sp then
		b:setSpeed(sp * (1 + pelletOffsetOf(seed, i, n)))
	end
end

-- The one pellet of a shot that Empower goes on.
function pvp.rlPelletFastest(seed, i, n)
	return n <= 1 or pelletOffsetOf(seed, i, n) >= K.PELLET_SPREAD - 1e-9
end

-- math.random replaced by the (seed, stream) draws while fn runs: the game's own spread / speed / bounce code then
-- rolls the same numbers on every screen. Always put back.
local function seeded(seed, stream, fn, ...)
	local orig, k = math.random, 0

	math.random = function(lo, hi)
		k = k + 1

		local r = draw(seed, stream, k)

		if lo == nil then
			return r
		elseif hi == nil then
			return math.floor(r * lo) + 1
		end

		return lo + math.floor(r * (hi - lo + 1))
	end

	local r = { pcall(fn, ...) }

	math.random = orig

	if not r[1] then
		error(r[2], 0)
	end

	return unpack(r, 2)
end

pvp.rlSeeded = seeded

-- Bullets per shot from the cards (Shotgun +75% each rounded up, Barrage x4 each), capped at MAX_SHOTS: past the cap
-- each bullet hits harder instead (64 -> 32 bullets at double damage). Returns bullets, damage factor.
local MAX_SHOTS = 32

local function shotsOf(shotgun, barrage, bundle, pellets)
	-- Shotgun: 3 pellets, +1 per extra card (Tim 2026-11-07). Bundled Ammo: 3x, each at full damage. pellets: the gun's.
	local raw = (shotgun > 0 and 2 + shotgun or 1) * 4 ^ barrage * 3 ^ (bundle or 0) * (pellets or 1)
	local n = math.min(MAX_SHOTS, raw)

	return n, raw / n
end

assert(shotsOf(0, 0) == 1 and shotsOf(1, 0) == 3 and shotsOf(0, 1) == 4 and shotsOf(2, 0) == 4)
assert(select(2, shotsOf(0, 3)) == 2 and shotsOf(0, 3) == 32 and select(2, shotsOf(0, 2)) == 1)

-- One accuracy number per player: spread times this (NO SCOPE x4, Shotgun x1.3, Barrage x1.6, Full Auto x1.5, Marksman /3,
-- Precision /1.5). The gun's own spread and, with several bullets a shot, the pellet spread both follow it.
local function inaccuracyOf(n)
	return 4 ^ count(n, "noscope") * 1.3 ^ (count(n, "shotgun") + count(n, "spray")) * 1.6 ^ count(n, "barrage") * 1.5 ^ count(n, "fullauto")
		/ 3 ^ count(n, "marksman") / 1.5 ^ count(n, "precision")
end

local CLUMP = 4.5 -- pellet spread in degrees at 1x, as the M1014's clumpSpread

-- Glitch cards (Tim 2026-11-13): every round each copy rolls 3 stats from its pool, two of them good and the third
-- good or bad, and a glitchy share that grows with how good the roll came out. Pools: { stat, best, worst, add }; a
-- stat's value runs from neutral (1, or 0 for add) to best at u = 1 and to worst at u = -1. Every screen rolls the same
-- from (match, player, round, copy): nothing is sent.
local GLITCH = {
	gbody = { { "hp", 3, 0.7 }, { "speed", 1.3, 0.8 }, { "size", 0.75, 1.5 } },
	ggun = { { "mag", 8, -3, true }, { "rof", 1.6, 0.75 }, { "bspeed", 1.8, 0.8 }, { "dmg", 1.7, 0.75 }, { "reload", 0.625, 1.3 } },
	gblock = { { "window", 2.5, 0.7 }, { "cd", 0.6, 1.25 }, { "twice", 0.4, 0, true } },
}
local GLITCH_MAX = 0.75 -- total glitchy share, all copies

-- One copy's roll: { stats = { { stat, value, u }, ... }, g = glitchy share }. rnd(i) -> [0, 1).
function pvp.rlGlitchRoll(id, rnd)
	local pool, order = GLITCH[id], {}

	for i = 1, #pool do
		order[i] = i
	end

	for i = #order, 2, -1 do
		local j = 1 + math.floor(rnd(i) * i)

		order[i], order[j] = order[j], order[i]
	end

	local out, budget = { stats = {} }, 0

	for k = 1, 3 do
		local st = pool[order[k]]
		local u = 0.25 + 0.75 * rnd(10 + k)

		if k == 3 then
			local r = rnd(20)

			-- "twice" has no bad side: a bad roll there is a small good one.
			u = rnd(21) < 0.5 and st[3] ~= 0 and -(0.2 + 0.6 * r) or 0.1 + 0.4 * r
		end

		local base = st[4] and 0 or 1
		local v = base + math.abs(u) * ((u >= 0 and st[2] or st[3]) - base)

		out.stats[k] = { st[1], st[1] == "mag" and math.floor(v + 0.5) or v, u }
		budget = budget + u
	end

	out.g = math.max(0.15, math.min(0.4, 0.08 + 0.13 * budget))

	return out
end

do
	local i = 0
	local r = pvp.rlGlitchRoll("ggun", function()
		i = i + 1
		return (i * 0.37) % 1
	end)

	assert(#r.stats == 3 and r.g >= 0.15 and r.g <= 0.4)

	for _, id in ipairs({ "gbody", "ggun", "gblock" }) do
		for s = 1, 50 do
			local rr = pvp.rlGlitchRoll(id, function(k)
				return (math.sin(s * 12.9898 + k * 78.233) * 43758.5453) % 1
			end)

			assert(rr.stats[1][3] > 0 and rr.stats[2][3] > 0)
		end
	end
end

local glitchCache = {}

-- Player n's glitch cards this round, all copies together: multipliers (hp, speed, size, rof, bspeed, dmg, reload,
-- window, cd), adds (mag, twice: the chance of a second block) and g, the glitchy share. copies: each copy's roll.
local NO_GLITCH = { hp = 1, speed = 1, size = 1, rof = 1, bspeed = 1, dmg = 1, reload = 1, window = 1, cd = 1, mag = 0, twice = 0, g = 0, copies = {} }

local function glitchOf(n)
	local list = n and pvp.rlCards[n]
	local cnt = n and pvp.rlCnt[n]

	if not (list and cnt and ((cnt.gbody or 0) + (cnt.ggun or 0) + (cnt.gblock or 0)) > 0 and pvp.kit) then
		return NO_GLITCH
	end

	local m, rl = (pvp.kit.m or 0) % 2147483647, pvp.kit.rl or 0
	local key = m .. ":" .. rl .. ":" .. table.concat(list, ",")
	local hit = glitchCache[n]

	if hit and hit.key == key then
		return hit
	end

	local out = { key = key, copies = {}, mag = 0, twice = 0, g = 0 }

	for k, v in pairs(NO_GLITCH) do
		if out[k] == nil then
			out[k] = v
		end
	end

	local seen = {}

	for _, id in ipairs(list) do
		if GLITCH[id] then
			seen[id] = (seen[id] or 0) + 1

			local kind = id == "gbody" and 1 or id == "ggun" and 2 or 3
			local seed = math.floor(draw(m, n * 16 + kind, rl * 64 + seen[id]) * 2147483646) + 1
			local roll = pvp.rlGlitchRoll(id, function(i)
				return draw(seed, 7, i)
			end)

			roll.id = id
			out.copies[#out.copies + 1] = roll
			out.g = out.g + roll.g

			for _, st in ipairs(roll.stats) do
				local s, v = st[1], st[2]

				if s == "mag" then
					out.mag = out.mag + v
				elseif s == "twice" then
					out.twice = 1 - (1 - out.twice) * (1 - v)
				else
					-- Percentages add up, as Huge's do (multiplied, two body rolls reached +540% health).
					out[s] = math.max(0.1, out[s] + v - 1)
				end
			end
		end
	end

	out.g = math.min(GLITCH_MAX, out.g)
	glitchCache[n] = out

	return out
end

pvp.rlGlitchOf = glitchOf

-- A roll as card text: "+87% health, -12% speed, +20% size. 23% glitchy."
local GLITCH_NAMES = { hp = "health", speed = "speed", size = "size", mag = "in the mag", rof = "fire rate", bspeed = "bullet speed",
	dmg = "damage", reload = "reload time", window = "block window", cd = "block cooldown", twice = "chance to block twice" }

local function glitchLine(roll)
	local parts = {}

	for _, st in ipairs(roll.stats) do
		local s, v = st[1], st[2]
		local txt

		if s == "mag" then
			txt = string.format("%+d", v)
		elseif s == "twice" then
			txt = string.format("%d%%", math.floor(v * 100 + 0.5))
		else
			txt = string.format("%+d%%", math.floor((v - 1) * 100 + 0.5))
		end

		parts[#parts + 1] = txt .. " " .. T(GLITCH_NAMES[s])
	end

	return table.concat(parts, ", ") .. ". " .. T("%d%% glitchy.", math.floor(roll.g * 100 + 0.5))
end

pvp.rlGlitchLine = glitchLine

-- All of player n's copies of one glitch card as one roll (Tab tooltip, toasts): stats in the order first rolled,
-- added up the way glitchOf does; glitchy shares added, capped.
local function glitchTotal(n, id)
	local out, at = { stats = {}, g = 0 }, {}

	for _, roll in ipairs(glitchOf(n).copies) do
		if roll.id == id then
			out.g = out.g + roll.g

			for _, st in ipairs(roll.stats) do
				local s, v = st[1], st[2]
				local cur = at[s]

				if not cur then
					cur = { s, s == "mag" and 0 or s == "twice" and 0 or 1 }
					at[s] = cur
					out.stats[#out.stats + 1] = cur
				end

				cur[2] = s == "mag" and cur[2] + v or s == "twice" and 1 - (1 - cur[2]) * (1 - v) or math.max(0.1, cur[2] + v - 1)
			end
		end
	end

	out.g = math.min(GLITCH_MAX, out.g)

	return #out.stats > 0 and out or nil
end

pvp.rlGlitchTotal = glitchTotal

local function setCards(n, list)
	pvp.rlCards[n] = list
	local cnt = {}

	for _, id in ipairs(list) do
		cnt[id] = (cnt[id] or 0) + 1
	end

	pvp.rlCnt[n] = cnt
end

-- Health multiplier from the cards: Huge +120% each, Phoenix x0.5, Glass Cannon x0.6. block: the block cards' bonus.
function pvp.rlHealth(huge, phoenix, glass, blink, block)
	return (1 + 1.2 * huge + 0.25 * (blink or 0) + (block or 0)) * 0.5 ^ phoenix * 0.6 ^ glass
end

-- Size follows health as mass (Tim 2026-11-13): the body's area grows with health, so +100% health is x1.41 across,
-- and a weaker body shrinks the same way, down to 10%. No upper limit.
function pvp.rlScale(hp)
	return math.max(0.1, math.sqrt(math.max(0, hp)))
end

-- Vent crawl speed: 2x at 30% health, 1x at 100%, half at 170% (straight lines in between).
function pvp.rlVentSpeed(hp)
	if hp <= 1 then
		return 1 + (1 - math.max(hp, 0.3)) / 0.7
	end

	return 1 - 0.5 * (math.min(hp, VENT_MAX) - 1) / 0.7
end

-- Window vaults: the game wants climbable wall tiles playerActor.sidesWallCheck (12) either side of where you vault, so
-- a 1-tile window (16 wide) is too narrow for everyone. Bigger players need that much more width (and landing room);
-- under 100% health it's a quarter, so 1-tile windows work when you aim near their middle.
function pvp.rlWindowSize(hp)
	return hp < 1 and 0.25 or pvp.rlScale(hp)
end

assert(pvp.rlVentSpeed(0.3) == 2 and pvp.rlVentSpeed(0.1) == 2 and pvp.rlVentSpeed(1) == 1)
assert(math.abs(pvp.rlVentSpeed(1.7) - 0.5) < 1e-9 and math.abs(pvp.rlVentSpeed(0.65) - 1.5) < 1e-9)
assert(pvp.rlWindowSize(0.5) == 0.25 and pvp.rlWindowSize(1) == 1 and pvp.rlWindowSize(1.8) > 1.3)

assert(pvp.rlHealth(0, 0, 0) == 1 and math.abs(pvp.rlHealth(1, 1, 0) - 1.1) < 1e-9)
assert(math.abs(pvp.rlScale(0.5) - math.sqrt(0.5)) < 1e-9 and pvp.rlScale(0.001) == 0.1 and pvp.rlScale(9) == 3)

-- Health from the cards. noGlitch: without Glitched Body's health roll (which doesn't grow the body).
local function bodyHealth(n, noGlitch)
	return (noGlitch and 1 or glitchOf(n).hp) * pvp.rlHealth(count(n, "huge"), count(n, "phoenix"), count(n, "glass"), count(n, "blink"),
		0.5 * (count(n, "implode") + count(n, "explode")) + 0.3 * (count(n, "echo") + count(n, "frost") + count(n, "defender") + count(n, "field") + count(n, "radar")) + 3 * count(n, "titan"))
end

-- Brawler (ROUNDS' StatsAfterDealingDamage, but after taking damage: Tim 2026-11-08): health and max x BRAWL_MULT keep
-- the bar where it is, here as damage divided. Every screen sees every hit. The body stays its size: growing in a
-- fight could wedge it in a wall.
pvp.rlBrawl = pvp.rlBrawl or {} -- netId -> time of their last hit taken

local function brawling(n)
	local b = count(n, "brawler")

	return b > 0 and pvp.rlBrawl[n] and now() - pvp.rlBrawl[n] <= K.BRAWL_TIME + K.BRAWL_TIME / 2 * (b - 1) and K.BRAWL_MULT + K.BRAWL_MULT / 2 * (b - 1) or nil
end

pvp.rlBrawling = brawling

local function healthOf(n)
	return bodyHealth(n) * (brawling(n) or 1)
end

-- Body size of player n: mass from health (not Glitched Body's), times Glitched Body's own size roll.
local function sizeOf(n)
	-- Huge: 10% bigger again per card, on top of what its health adds (Tim 2026-11-13).
	return math.max(0.1, pvp.rlScale(bodyHealth(n, true)) * glitchOf(n).size * 1.1 ^ count(n, "huge"))
end

pvp.rlSizeOf = sizeOf

local function scaleOf(p)
	if not on() then
		return 1
	end

	return sizeOf(netOf(p))
end

local function prone(p)
	local st = p and p.state

	return st ~= nil and tostring(st.id):find("prone", 1, true) ~= nil
end

-- 4 different cards, at random.
--@iv2 start
-- Rarity: a slot is common 60%, rare 30%, legendary 10% (of the tiers that still have a card left), then any card of
-- that tier. 4 different cards.
local TIERS = { { "c", 60 }, { "r", 30 }, { "l", 10 } }

function pvp.rlOffer(rnd)
--@iv2 end
--@iv3 start
-- Rarity: a slot is common 60, rare 30, legendary 6, mythic 0.25 (weights over the tiers that still have a card left;
-- legendary was 10 until 2026-12-02), then any card of that tier. 4 different cards. have: the player's card counts
-- (pvp.rlCnt[n]): a card that works only once (once = true) isn't offered again.
local TIERS = { { "c", 60 }, { "r", 30 }, { "l", 6 }, { "m", 0.25 } }

function pvp.rlOffer(rnd, have)
--@iv3 end
	local left = {}

	for _, cd in ipairs(CARDS) do
		--@iv2 start
		left[cd.tier] = left[cd.tier] or {}
		table.insert(left[cd.tier], cd.id)
		--@iv2 end
		--@iv3 start
		if not (cd.once and have and (have[cd.id] or 0) > 0) then
			left[cd.tier] = left[cd.tier] or {}
			table.insert(left[cd.tier], cd.id)
		end
		--@iv3 end
	end

	local out = {}

	for i = 1, 4 do
		local total = 0

		for _, t in ipairs(TIERS) do
			total = total + (#(left[t[1]] or {}) > 0 and t[2] or 0)
		end

		local r, pick = rnd() * total, nil

		for _, t in ipairs(TIERS) do
			if #(left[t[1]] or {}) > 0 then
				pick = pick or t[1]

				if r < t[2] then
					pick = t[1]

					break
				end

				r = r - t[2]
			end
		end

		local list = left[pick]

		out[i] = table.remove(list, math.min(#list, math.floor(rnd() * #list) + 1))
	end

	return out
end

do
	local o = pvp.rlOffer(function()
		return 0.99
	end)

	assert(#o == 4 and o[1] ~= o[2] and o[2] ~= o[3] and o[1] ~= o[3] and o[4] ~= o[1] and o[4] ~= o[3])

	--@iv2 start
	-- The first slot's tiers over many offers: about 60 / 30 / 10.
	local seed, n = 11, { c = 0, r = 0, l = 0 }
	--@iv2 end
	--@iv3 start
	-- The first slot's tiers over many offers: about 62 / 31 / 6 / 0.25.
	local seed, n = 11, { c = 0, r = 0, l = 0, m = 0 }
	--@iv3 end

	for _ = 1, 3000 do
		local first = pvp.rlOffer(function()
			seed = (seed * 16807) % 2147483647

			return seed / 2147483647
		end)[1]

		n[CARD[first].tier] = n[CARD[first].tier] + 1
	end

	--@iv2 start
	assert(n.c > 1600 and n.c < 2000 and n.r > 700 and n.r < 1100 and n.l > 180 and n.l < 420)
	--@iv2 end
	--@iv3 start
	assert(n.c > 1700 and n.c < 2050 and n.r > 780 and n.r < 1080 and n.l > 110 and n.l < 280 and n.m < 30, "offer tiers")

	-- A once-card the player has is never offered again.
	for _ = 1, 200 do
		for _, id in ipairs(pvp.rlOffer(math.random, { drill = 1, iv3prone = 1 })) do
			assert(id ~= "drill" and id ~= "iv3prone", "once-card offered twice")
		end
	end
	--@iv3 end
end

-- The Rogue gun --------------------------------------------------------------------------------------------------

-- A P89 copy (its animations, sounds and icons). weapons.register multiplies a few fields of what it's given, and the
-- copy is of an already registered P89, so those are put back first. Hot reload: the existing entry is updated.
local function c_players1()
	local c = coop()

	return c and c.players[1]
end

-- One starting weapon (pvp.RL_GUNS): a copy of its base gun with the Rogue's rules. Called for each by registerRogue.
function pvp.rlRegisterGun(spec)
	local ws = weapons
	local base = ws and ws.registeredByID and ws.registeredByID[spec.base]
	local p89 = ws and ws.registeredByID and ws.registeredByID.p89

	if not (base and p89) then
		return
	end

	local def = ws.registeredByID[spec.id]

	if not def then
		def = {}

		for k, v in pairs(base) do
			def[k] = v
		end

		def.noiseRadius = base.noiseRadius and base.noiseRadius / 1.25

		if spec.id == ROGUE then
			def.spreadPerShot = base.spreadPerShot and base.spreadPerShot / 1.5
			def.casingConfig = "9x19"
		end

		def.id = spec.id
		def.name = spec.name
		def.trivia = spec.text
		def.NPC = false
		def.unique = true
		def.price = 0
		def.magSize = spec.mag
		def.ammoOnGive = spec.mag * 2
		def.maxAmmo = 999
		def.reloadDuration = spec.reload
		def.reloadDurationFull = spec.reload
		def.ricochetTimes = 0
		-- Under the base gun's own parent (its reload style, fire code); nil = base_weapon.
		ws:register(def, spec.parent)

		-- The others aim like the Rogue, scaled: one accuracy baseline for every gun (tuneGun multiplies on top).
		local rog = ws.registeredByID[ROGUE]

		if spec.id ~= ROGUE and rog then
			def.spread, def.shotDeviation, def.focusSpread = rog.spread * spec.spread, rog.shotDeviation * spec.spread,
				rog.focusSpread * spec.spread
			def.spreadPerShot = rog.spreadPerShot and rog.spreadPerShot * spec.spread
		end

		-- Only PVP hands it out: off the loadout menu's lists (by type, category, unique).
		local function drop(list)
			for i = #(list or {}), 1, -1 do
				if list[i] == def then
					table.remove(list, i)
				end
			end
		end

		drop(ws.registeredByType and ws.registeredByType[def.type])
		drop(ws.registeredUniqueWeapons)

		for _, cat in pairs(ws.categoriesByType and ws.categoriesByType[def.type] or {}) do
			drop(cat.weapons)
		end
	end

	local getSpeed = base.getBulletSpeed

	function def.getBulletSpeed(self)
		local o = self.owner

		-- 16% of a P89's bullet speed: slow enough to dodge and lead (Tim, 2026-11-06, -20% 2026-11-08), times the gun's.
		return (p89.bulletSpeed or getSpeed(self)) * 0.16 * 1.3 * spec.speed * (pvp.rlSpeedTest or 1) * (1 + 0.8 * countOf(o, "quick")) * 0.85 ^ countOf(o, "heavy") * 1.4 ^ countOf(o, "light")
			* 1.15 ^ countOf(o, "precision") * (countOf(o, "homing") > 0 and 0.4 * 0.8 ^ (countOf(o, "homing") - 1) or 1) * 0.7 ^ countOf(o, "spray")
			* (on() and glitchOf(netOf(o)).bspeed or 1) * (1 + 0.3 * (o and pvp.rlCamp(o) or 0)) ^ countOf(o, "camper")
	end

	-- Hip fire only (Tim 2026-11-07): right mouse does nothing with the Rogue in a Roguelike match, left click fires
	-- (weapon.onLeftClick -> attemptFire, no aim check). Right click blocks (handleAimKey). Anyone already aiming drops out.
	local baseRight = base.onRightClick

	function def.onRightClick(self, ...)
		if on() then
			if self.owner and self.owner.getAiming and self.owner:getAiming() then
				self.owner:leaveAimMode()
			end

			return
		end

		return baseRight(self, ...)
	end

	-- Two-sound mix (soundFor / tuneGun's w.rlMix): while this gun fires, its fire sound plays at the first share and
	-- the second sound plays with it at the second share. sound.playWorld is wrapped once; only a Rogue firing matches.
	local baseFire = base.fire

	function def.fire(self, ...)
		pvp.rlFiring = self

		if on() and self.owner then
			local t = now()

			self.owner.rlRunFrom = (t - (self.owner.rlShotAt or -9) < 0.35) and self.owner.rlRunFrom or t
			self.owner.rlShotAt = t

			if self.owner == c_players1() and pvp.rlFxLib and pvp.rlFxLib.shake then
				local run = math.min(1, (t - self.owner.rlRunFrom) / 2)
				local k = (spec.kick or 1) * math.min(2, spec.dmg * (pvp.rlOutMult and pvp.rlOutMult(netOf(self.owner)) or 1) / 35)

				pcall(pvp.rlFxLib.shake, 0.6 * k * (1 + (spec.slowFire and run or 0)), 0.08 + 0.04 * (spec.kick or 1))
			end
		end

		if on() and self.owner and countOf(self.owner, "spin") > 0 then
			pvp.rlSpinShot(netOf(self.owner), now(), countOf(self.owner, "spin"), self.rlBurstGap)
		end

		local r = { pcall(baseFire, self, ...) }

		pvp.rlFiring = nil

		-- Spray and Pray: half the shots don't use a bullet (own player; the mag is this screen's).
		if r[1] and on() and self.owner == c_players1() and countOf(self.owner, "spray") > 0 and math.random() < 0.5 then
			self.mag = (self.mag or 0) + (self.ammoPerShot or 1)
		end

		if not r[1] then
			error(r[2], 0)
		end

		return unpack(r, 2)
	end

	-- No armor in a Roguelike match (Tim 2026-11-23): a vest from someone's campaign loadout cut hits to 50-80% (a
	-- 54 Sniper hit landed as 44). Bullets and blasts on a player go through this on the shooter's screen.
	local PA = G.playerActor or playerActor

	if PA and PA.modulateArmorDamage then
		PA.pvpRLArmorOrig = PA.pvpRLArmorOrig or PA.modulateArmorDamage

		local origArmor = PA.pvpRLArmorOrig

		function PA.modulateArmorDamage(self, dmg, pen, ...)
			if on() then
				return dmg, true
			end

			return origArmor(self, dmg, pen, ...)
		end
	end

	local SND = G.sound or sound

	if SND and SND.playWorld and SND.pvpRLMix ~= INSTALL then
		SND.pvpRLMix = INSTALL

		local origPlay = SND.playWorld

		function SND.playWorld(self, name, parent, x, y, vol, ...)
			local w = pvp.rlFiring
			local m = w and w.rlMix

			if m and name == m[1] then
				pcall(origPlay, self, m[3], parent, x, y, (vol or 1) * m[4], ...)

				return origPlay(self, name, parent, x, y, (vol or 1) * m[2], ...)
			end

			-- Generated Rogue sounds (rl_gunsound.lua) play dry: they already carry the P89 recording's own room tail, and
			-- the game's world echo on top (echoWorld_*, recorded at about -10 dB under the body of the shot) made them
			-- "glorpy" in game (Tim 2026-11-07). sound:play keeps the distance fade and the volume settings.
			if type(name) == "string" and name:sub(1, 7) == "rl_gun_" then
				-- a different variation every shot (never the same twice in a row)
				name = pvp.rlGunSound and pvp.rlGunSound.pickVariant(name) or name

				-- Attempt 10 playback, per gun: at most 20 shot sounds a second (faster shots don't restart it), and a new
				-- shot fades the last one out over 250 ms instead of cutting it (pvp.rlSoundFadeTick).
				local gw, t = pvp.rlFiring, now()
				local st = gw and gw.rlSnd

				if st and t - st.at < 0.05 then
					return
				end

				local c = SND.play(self, name, parent, x, y, vol, ...)

				if st and st.c and st.c ~= c then
					pvp.rlSoundFades = pvp.rlSoundFades or {}
					pvp.rlSoundFades[st.c] = t
				end

				if gw then
					gw.rlSnd = { at = t, c = c }
				end

				if pvp.rlSoundFades then
					pvp.rlSoundFades[c] = nil -- reused for this shot: not fading any more
				end

				return c
			end

			return origPlay(self, name, parent, x, y, vol, ...)
		end
	end

	-- Set on every load (not only the first registration) so a hot reload picks up a new value.
	def.damage = spec.dmg -- the Rogue: three hits kill a plain 100 HP player (Tim 2026-11-22; was 50)
	def.damageMin = spec.dmg
	def.gibDamage = spec.dmg
	-- The Rogue is slow on purpose: 200 a minute, one shot per 0.3 s (the P89 is 500).
	def.rateOfFire = spec.rof
	def.shotDelay = 60 / def.rateOfFire

	-- Infinite reserve (tuneGun keeps it topped up): the HUD shows only what's in the mag, and no chambered extra.
	def.chamberAmount = 0
	-- No empty mags on the floor every 5 shots (as the VP9: register makes staged reloads follow this flag).
	def.dropEmptyMags = false
	def.useStagedReloads = false

	function def.getReserveText()
		return ""
	end

	-- No chamber, so no tactical reload: with the game's default reload setting a tap of R asked for one and nothing
	-- happened. Every R press is a full reload.
	function def.getCanTacReload()
		return false
	end

	-- A saved gun (co-op rebuilding a player from its carried loadout) comes back with its last mode number before this
	-- round's cards have given it that mode: the game indexed a missing mode and errored. Unknown numbers mean semi.
	local baseSetFiremode = base.setFiremode

	function def.setFiremode(self, i, ...)
		if not (self.firemodes or {})[i] then
			i = 1
		end

		return baseSetFiremode(self, i, ...)
	end

	-- A burst finishes on one click (the game stops a burst when the trigger is let go: a 5-round burst at this fire
	-- rate is ~0.8 s, so a click cut it short). Not with an empty mag or a reload, so it can't keep firing.
	local baseFireState = base.setFireState

	function def.setFireState(self, on, ...)
		if not on and self.firing and self.firemodeID == BURST and (self.shotBurst or 0) > 0
			and (self.shotBurst or 0) < (self.burst or 0) and (self.mag or 0) > 0 and not self.reloading then
			return
		end

		local done = not on and self.firing and self.firemodeID == BURST and (self.shotBurst or 0) >= (self.burst or 1)
		local r = baseFireState(self, on, ...)

		if done and self.blockWeaponFor then
			pcall(self.blockWeaponFor, self, self.rlBurstGap or 0.6, true)
		end

		return r
	end

	-- Several bullets a shot: each one somewhere in clumpSpread around the aim, as the game's shotguns do. Pellet 1 of
	-- our own shot starts a new shot (seed, base angle); the pellet spread is drawn from that seed.
	function def.getBulletAngle(self, a, i)
		i = i or 1

		if i == 1 and self.owner == c_players1() and on() and not pvp.rlSyncOff then
			local c = coop()

			pvp.rlShotK = (pvp.rlShotK or 0) + 1
			-- np: bullets this shot really fires (a glitch can double it or make it none).
			self.rlShot = { k = pvp.rlShotK, seed = shotSeed(c.net.session.myId(), pvp.rlShotK), a = a, i = 0,
				np = math.min(MAX_SHOTS, (self.shots or 1) * (pvp.rlGlitchShot and pvp.rlGlitchShot() or 1)) }
		end

		local sh = self.rlShot
		-- A doubled single bullet spreads its pair like pellets (on every screen: their prls says np).
		local c = self.clumpSpread or (sh and (sh.np or 1) > (self.shots or 1) and CLUMP) or nil

		if not c then
			return a
		end

		if sh and not pvp.rlSyncOff then
			return a + (draw(sh.seed, i, 0) - 0.5) * c
		end

		return math.randomf(a - c * 0.5, a + c * 0.5)
	end

	-- Bullet creation. Our own shot: each pellet made under its seed, and pellet 1 tells the others ("prls") exactly what
	-- to spawn. A copy's shot on this screen: no bullets of its own (they come from that player's prls).
	local baseCreate = base._createBullet

	function def.createPlayerBullet(self, x, y, ang, h, va, sp, dt, shotNum)
		local mine = self.owner == c_players1()

		if on() and not pvp.rlSyncOff and not mine then
			return
		end

		local sh = mine and on() and not pvp.rlSyncOff and self.rlShot
		local b

		if sh and sh.np == 0 then
			return -- glitch: the shot fires nothing (the round is still spent)
		end

		if sh then
			sh.i = sh.i + 1
			b = seeded(sh.seed, sh.i * 8, baseCreate, self, x, y, ang, h, va, sp)
			b.rlSeed, b.rlIdx, b.rlBorn = sh.seed, sh.i, now()
			pvp.rlPelletSpeed(b, sp, sh.seed, sh.i, sh.np)

			if sh.i == 1 and pvp.rlEmpowerNext then
				pvp.rlEmpowerNext = nil
				sh.em = {}
			end

			if sh.em and pvp.rlPelletFastest(sh.seed, sh.i, sh.np) then
				pvp.rlEmpowerBullet(b, sh.em)
			end

			-- Body Swap: the first shot of a mag, every bullet of it (Tim 2026-11-13: Barrage swaps chaos). The shot shares
			-- one table of who it already swapped: a second pellet into the same player would swap them straight back.
			if sh.i == 1 and pvp.rlSwapReady ~= false and countOf(self.owner, "swap") > 0 then
				pvp.rlSwapReady = false
				sh.sw = {}
			end

			if sh.sw then
				b.rlSwap = sh.sw
			end

			if sh.i == 1 then
				local c = coop()

				-- Recoil: a small push back, by how much damage the shot puts out.
				if pvp.rlPush and pvp.rlOutMult then
					local a = math.rad(ang or 0)

					local gk = pvp.rlGunOfWeapon(self)

					pvp.rlPush(-math.cos(a), -math.sin(a), RECOIL * sh.np * pvp.rlOutMult(netOf(self.owner)) * (gk.kick or 1)
						* gk.dmg / 35 / gk.pellets, nil, nil, nil, true)
				end

				if c and c.net.session.ready() then
					c.net.session.send({ t = "prls", k = sh.k, a = sh.a, x = x, y = y, h = h, va = va, sp = sp, np = sh.np, em = sh.em and 1 or nil, sw = sh.sw and 1 or nil }, true)
				end
			end
		else
			b = baseCreate(self, x, y, ang, h, va, sp)
		end

		b:setFlybyEmit(true)
		b:setNearbyBulletTrace(true)
		b:setShotNumber(shotNum)
		b:update(dt)

		if not b:getStored() then
			b:makeActive(true)
			game.addBullet(b)
		end

		-- Glitch double shot: the game made this shot's own bullets; the extra ones follow on the same seed.
		if sh and sh.i == (self.shots or 1) and sh.np > sh.i then
			for j = sh.i + 1, sh.np do
				def.createPlayerBullet(self, x, y, def.getBulletAngle(self, sh.a, j), h, va, sp, dt, shotNum)
			end
		end
	end

	-- Another player's shot from their prls: the same pellets, same seed, moved on by the time the message took.
	function pvp.rlSpawnShot(w, seed, a, x, y, h, va, sp, n, age, em, dm, sw)
		local saved = w.rlShot
		local shot = em and {} or nil

		w.rlShot = { seed = seed, np = n }

		for i = 1, math.max(1, math.min(MAX_SHOTS, n or 1)) do
			local ang = def.getBulletAngle(w, a, i + 0) -- i > 1 never starts a shot; i == 1 only does for our own gun
			local b = seeded(seed, i * 8, baseCreate, w, x, y, ang, h, va, sp)

			b.rlSeed, b.rlIdx, b.rlBorn = seed, i, now() - math.max(0, math.min(0.3, age or 0)) -- born when it was fired
			pvp.rlPelletSpeed(b, sp, seed, i, n or 1)

			if dm then
				b:setDamage((b.damage or 0) * dm, (b.gibDamage or 0) * dm)
			end

			if shot and pvp.rlPelletFastest(seed, i, n or 1) then
				pvp.rlEmpowerBullet(b, shot)
			end

			if sw then
				b.rlSwap = true -- shown only: the shooter's own screen asks for the swaps
			end

			b:setFlybyEmit(true)
			b:setNearbyBulletTrace(true)

			-- Catch up on the message's trip, in small steps (walls and bounces on the way still happen).
			local left = math.max(0, math.min(0.3, age or 0))

			b:update(1 / 60)

			while left > 0 and not b:getStored() and b.active ~= false do
				local st = math.min(1 / 60, left)

				b:update(st)
				left = left - st
			end

			if not b:getStored() then
				b:makeActive(true)
				game.addBullet(b)
			end
		end

		w.rlShot = saved
	end

	function def.getLoadedAmmoText(self)
		return tostring(self.mag)
	end

	function def.getRicochetTimes(self)
		if countOf(self.owner, "drill") > 0 then
			return 0 -- DRILL replaces bouncing
		end

		return 3 * countOf(self.owner, "ricochet") + countOf(self.owner, "smart")
	end

	-- 2 s flat for every kind of reload (tactical, empty, unloaded); Fast Hands takes 1/3 off per card.
	function def._setupReloadLength(self)
		local len = spec.reload / (1 + 0.5 * countOf(self.owner, "hands")) * 1.25 ^ countOf(self.owner, "huge") * 0.85 ^ countOf(self.owner, "light")
			+ 0.25 * (countOf(self.owner, "slow") + countOf(self.owner, "timed") + countOf(self.owner, "grow"))

		--@iv2 start
		len = len * (on() and glitchOf(netOf(self.owner)).reload or 1) * (pvp.rlProneShot(self.owner) and 2 or 1)
		--@iv2 end
		--@iv3 start
		len = len * (on() and glitchOf(netOf(self.owner)).reload or 1)
		--@iv3 end

		-- Top Loader: this is one bullet's reload.
		return countOf(self.owner, "toploader") > 0 and len / math.max(1, (self.magSize or 2) / 2) or len
	end

	-- Top Loader: a finished reload adds one bullet; mode.tick starts the next until the mag is full or you shoot.
	local baseFinish = base.finishReload

	function def.finishReload(self, ...)
		local before = self.mag or 0
		local r = baseFinish(self, ...)

		if countOf(self.owner, "toploader") > 0 and self.setMag then
			self:setMag(math.min(self.mag or 0, before + 1))
			self.rlTopMore = true

			local o = self.owner

			if o and o.hudFrame and o.hudFrame.onReloaded then
				pcall(o.hudFrame.onReloaded, o.hudFrame, self)
			end
		end

		return r
	end

	-- Shooting stops it, even mid-bullet.
	local baseLeft = base.onLeftClick

	function def.onLeftClick(self, ...)
		if countOf(self.owner, "toploader") > 0 then
			self.rlTopMore = nil

			if self.reloading and (self.mag or 0) > 0 and self.cancelReload then
				self:cancelReload()
				self.weaponBlock = 0
			end
		end

		return baseLeft(self, ...)
	end
end

local function registerRogue()
	for _, g in ipairs(pvp.RL_GUNS) do
		pvp.rlRegisterGun(g)
	end
end

pvp.rlRegister = registerRogue
registerRogue()

local function rogueOf(p)
	for _, w in ipairs(p and p.getWeapons and p:getWeapons() or {}) do
		if w.getID and pvp.rlIsGun(w:getID()) then
			return w
		end
	end
end

-- Mag size from Press R?; reserve kept topped up (the game's own reserve with a 5 round mag ran dry in 2 rounds).
-- Burst: a fire mode of our own, its length from the owner's Burst cards (3, 5, 7 ...). Added to the game's shared
-- table of modes once; only the Rogue lists it.

local function burstSize(p)
	return 1 + 2 * countOf(p, "burst")
end

do
	local cfgs = weapons.registeredByID.base_weapon and weapons.registeredByID.base_weapon.firemodeConfigs

	if cfgs then
		cfgs[BURST] = {
			iconCount = 5,
			burst = 3,
			icon = "hud_firemode_bullet",
			--@iv3 start
			-- IV3 draws the lit bullets with their own sprite; without it the HUD crashed when Burst was picked
			-- (hud_ammo_display setupFiremodeSprites, quad nil, PVP_TILES2 2026-12-01).
			activeIcon = "hud_firemode_bullet_color",
			--@iv3 end
			iconScale = 1,
			activeIcons = 3, -- always 3 on the HUD, however long the burst: full auto shows 5
			onSwitch = function(_, w)
				w:setFullAuto(true)
				w:setBurst(burstSize(w.owner))
			end,
			getText = function(_, w)
				return T("%d-round burst", burstSize(w and w.owner))
			end,
		}
	end
end

-- This screen's own choice of fire mode, kept across rounds (each round hands out a new gun).
pvp.rlMode = pvp.rlMode
pvp.rlModeSeen = pvp.rlModeSeen or {}
-- Every other player's fire mode as they last told us ("prlm"): their copy here fires the way they do.
pvp.rlModeOf = pvp.rlModeOf or {}
-- Thief Hands: stolen rounds over the mag's size (ours, and the others' as they said in "prla"). The game won't fire a
-- gun holding more than its mag size, so the size grows by this until those rounds are spent or the gun reloads.
pvp.rlBonus = pvp.rlBonus or 0
pvp.rlBonusOf = pvp.rlBonusOf or {}

local function modesOf(p)
	local list = { "semiauto" }
	local w = rogueOf(p)
	local spec = w and pvp.RL_WEAPON[w:getID()]

	if countOf(p, "fullauto") + countOf(p, "spray") > 0 or (spec and spec.auto) then
		list[#list + 1] = "fullauto"
	end

	if countOf(p, "burst") > 0 then
		list[#list + 1] = BURST
	end

	return list
end

-- Fire sound by build (Tim 2026-11-07): from the gun's fire rate, damage per bullet and bullets per shot (whatever
-- cards made them). Every vanilla fire sound was measured (iv2-harness/gunsnd): "weight" = low-end boom, darkness and
-- loudness, "snap" = how short its tail is, both 0..1 over the set. The Rogue wants weight by damage per trigger pull
-- (20 -> 0, 110 -> 1 on the P89's scale) and snap by fire rate (250 rpm -> 0, 1200 -> 1); the vanilla gun's own stats
-- count too (half weight). More than one bullet a shot only picks shotguns. The two nearest play together, by volume
-- (equal power), unless the second would be under SOUND_MIX of the blend.
local SOUNDS = { -- measured from the vanilla fire sounds (iv2-harness/gunsnd: analyze.py, bake.py; 2026-11-07)
	{ "ak107_fire", 0.43, 0.63, 850, 45, false }, -- ak107
	{ "ak103_fire", 0.37, 0.51, 600, 55, false }, -- ak47
	{ "ar15_fire", 0.26, 0.53, 900, 45, false }, -- ar15
	{ "auto5_fire", 0.68, 0.24, 400, 108, true }, -- auto5
	{ "deagle_fire", 0.68, 0.4, 400, 86, false }, -- deagle
	{ "famas_fire", 0.3, 0.51, 1100, 46, false }, -- famas
	{ "g36c_fire", 0.56, 0.76, 750, 44, false }, -- g36c
	{ "glock18_fire", 0.32, 0.49, 1200, 31, false }, -- glock18
	{ "glock20_fire", 1.0, 0.72, 500, 43, false }, -- glock20
	{ "hk417_fire", 0.39, 0.77, 600, 60, false }, -- hk417
	{ "hs2000_fire", 0.61, 0.7, 500, 36, false }, -- hs2000
	{ "m1014_fire", 0.63, 0.14, 450, 130, true }, -- m1014
	{ "mac10_fire", 0.61, 0.41, 1090, 42, false }, -- mac10
	{ "muzi_fire", 0.57, 0.64, 950, 32, false }, -- mini_uzi
	{ "mk4_fire", 0.01, 0.78, 550, 27, false }, -- mk4
	{ "mp5_fire", 0.18, 0.7, 800, 35, false }, -- mp5
	{ "mp7_fire", 0.36, 0.74, 950, 28, false }, -- mp7
	{ "p89_fire", 0.4, 0.59, 500, 32, false }, -- p89
	{ "r700_fire", 0.43, 0.08, 90, 65, false }, -- r700
	{ "r870_fire", 0.84, 0.45, 150, 130, true }, -- remington_870
	{ "saiga12k_fire", 0.49, 0.35, 600, 120, true }, -- saiga12k
	{ "sawnoff_fire", 0.49, 0.0, 1000, 120, true }, -- sawn_off
	{ "evo_fire", 0.0, 1.0, 1150, 34, false }, -- scorpion_evo3
	{ "sf19_fire", 0.6, 0.68, 500, 32, false }, -- sf19
	{ "sw457s_fire", 0.45, 0.69, 500, 37, false }, -- sw457s
	{ "ump40_fire", 0.46, 0.55, 650, 38, false }, -- ump40
	{ "mk23_fire", 0.52, 0.88, 500, 41, false }, -- usp
}
local SOUND_MIX = 0.38

local function clamp01(x)
	return math.max(0, math.min(1, x))
end

-- rofMult / dmgMult: the Rogue's fire rate and per-bullet damage over its base (P89: 500 rpm, 32). Returns sound 1,
-- its share, sound 2 or nil, its share.
local function soundFor(rofMult, dmgMult, shots)
	local D, rpm, multi = 32 * dmgMult * shots, 500 * rofMult, shots > 1
	local wt = clamp01((math.log(D) - math.log(20)) / (math.log(110) - math.log(20)))
	local sn = clamp01((math.log(rpm) - math.log(250)) / (math.log(1200) - math.log(250)))
	local a, b, da, db

	for _, g in ipairs(SOUNDS) do
		if g[6] == multi then
			local st = ((math.log(g[4]) - math.log(rpm)) / 1.5) ^ 2 + ((math.log(g[5]) - math.log(D)) / 1.5) ^ 2
			local d = (g[2] - wt) ^ 2 + (g[3] - sn) ^ 2 + 0.5 * st

			if not da or d < da then
				b, db, a, da = a, da, g, d
			elseif not db or d < db then
				b, db = g, d
			end
		end
	end

	if not a then
		return "p89_fire", 1
	end

	local share = b and da / (da + db + 1e-9) or 0

	if share < SOUND_MIX then
		return a[1], 1
	end

	return a[1], 1 - share, b[1], share
end

do
	assert(soundFor(1, 1, 1) == "p89_fire")
	assert(soundFor(1, 0.5, 3):match("saiga") or soundFor(1, 0.5, 3):match("auto5"))
	assert(soundFor(0.75, 1.5, 1) == "deagle_fire")
end

pvp.rlSoundFor = soundFor

--@iv2 start
-- IV 3 Prone (Tim 2026-11-14): shooting allowed in the prone state itself, never while going down or getting up.
--@iv2 end
--@iv3 start
-- Prone shooting (was "IV 3 Prone", Tim 2026-11-14; no penalties since 2026-12-02): shooting in the prone state itself,
-- never while going down or getting up. Without the card nobody shoots prone in a Roguelike match (IV3's prone state
-- allows the gun for everyone; IV2's didn't).
--@iv3 end
function pvp.rlProneShot(p)
	return on() and p ~= nil and countOf(p, "iv3prone") > 0 and p.state ~= nil and p.state.id == "player_prone"
end

local function tuneGun(p, refill)
	local w = rogueOf(p)

	if not w then
		return
	end

	local gl = on() and glitchOf(netOf(p)) or NO_GLITCH
	local spec = pvp.RL_WEAPON[w:getID()] or pvp.RL_GUNS[1]

	-- One ammo, the gun's own damage (Tim 2026-11-23: a Sniper with 2x Heavy hit for 18). The guns are built on game
	-- weapons that keep their ammo types: the ammo key put the Sniper (an R700) on subsonic (x0.63 damage) and his
	-- shots went 90 -> 51 -> 8 -> 1 over the rounds as the multiplier stacked. No other ammo, no ammo switch, and the
	-- damage put back to the gun's every time (the cards multiply it on the victim's screen, not here).
	local baseAmmo = w.getBaseAmmoType and w:getBaseAmmoType()

	if baseAmmo then
		if w.ammoType ~= baseAmmo and w.setAmmoType then
			pcall(w.setAmmoType, w, baseAmmo)
		end

		w.ammoTypeSwitch = nil

		if not (w.ammoTypeList and #w.ammoTypeList == 1 and w.ammoTypeList[1] == baseAmmo) then
			w.ammoTypeList = { baseAmmo }
		end
	end

	if w.damage ~= spec.dmg then
		w.damage, w.damageMin = spec.dmg, spec.dmg
	end

	local mag = pvp.rlMagSize(countOf(p, "pressr"), countOf(p, "fullauto"), countOf(p, "light"), countOf(p, "burst"), countOf(p, "count") + countOf(p, "bundle"), gl.mag, spec.mag * 1.5 ^ countOf(p, "spin"))
	local mineGun = p == c_players1()

	if mineGun then
		-- Spent stolen rounds shrink the bonus; a reload ends it.
		if w.isReloading and w:isReloading() then
			pvp.rlBonus = 0
		else
			pvp.rlBonus = math.max(0, math.min(pvp.rlBonus, (w.mag or 0) - mag))
		end

		if pvp.rlBonusSent ~= pvp.rlBonus then
			pvp.rlBonusSent = pvp.rlBonus

			local c = coop()

			if c and c.net.session.ready() then
				c.net.session.send({ t = "prla", b = pvp.rlBonus }, true)
			end
		end

		mag = mag + pvp.rlBonus
	else
		mag = mag + (pvp.rlBonusOf[netOf(p) or -1] or 0)
	end

	local magChanged = w.magSize ~= mag

	w.magSize = mag
	w.almostFullMag = math.ceil(mag * 0.75)

	-- More loaded than the mag holds (it shrank) and the game won't fire the gun at all.
	if (w.mag or 0) > mag + (w.chamberAmount or 0) then
		w.mag = mag
	end

	-- Bullets per shot: Shotgun +75% each (rounded up), Barrage x4 each. One round per shot either way.
	w.shots = shotsOf(countOf(p, "shotgun"), countOf(p, "barrage"), countOf(p, "bundle"), spec.pellets)

	-- Fire modes: semi, then Full Auto's, then Burst's. A mode just unlocked becomes this player's choice.
	local mine = c_players1 and p == c_players1()
	local list = modesOf(p)
	local ids = table.concat(list, ",")

	if mine then
		-- A full-auto gun starts in full auto.
		if spec.auto and pvp.rlAutoFor ~= spec.id then
			pvp.rlAutoFor, pvp.rlMode = spec.id, "fullauto"
		end

		for _, id in ipairs({ "fullauto", "spray", "burst" }) do
			local n = countOf(p, id)

			if n > (pvp.rlModeSeen[id] or 0) then
				pvp.rlMode = id == "burst" and BURST or "fullauto"
			end

			pvp.rlModeSeen[id] = n
		end
	end

	-- The mode this gun should be in: ours as chosen, a copy's as its owner said.
	local wanted = mine and pvp.rlMode or pvp.rlModeOf[netOf(p) or -1]
	local want = 1

	for i, id in ipairs(list) do
		if id == wanted then
			want = i
		end
	end

	if w.rlModes ~= ids and w.setFiremode then
		w.rlModes = ids
		w.firemodes = #list > 1 and list or nil
		pcall(w.setupFiremodeShotsCount, w)
		pcall(events.fire, events, weapons.EVENTS.FIREMODE_ADDED, w, list[#list])
		pcall(w.setFiremode, w, want)
	elseif mine and w.getFiremodeID then
		pvp.rlMode = w:getFiremodeID()
	elseif not mine and w.firemode ~= want and w.setFiremode then
		-- A copy follows its owner (its replayed fire mode key can land it on another mode).
		pcall(w.setFiremode, w, want)
	end

	-- Tell the others when ours changes (and again for each new gun, so a new round's copies match).
	if mine and w.getFiremodeID then
		local id = w:getFiremodeID()

		if pvp.rlModeSent ~= id or w.rlModeSentFor ~= true then
			pvp.rlModeSent, w.rlModeSentFor = id, true

			local c = coop()

			if c and c.net.session.ready() then
				c.net.session.send({ t = "prlm", m = id }, true)
			end
		end
	end

	if w.firemodeID == BURST and w.burst ~= burstSize(p) then
		w.burst = burstSize(p)
	end

	-- Fire rate: 200 a minute, then the cards, each: Full Auto +100%, Spray and Pray +100%, Heavy Rounds -25%, Light Rounds +35%, Marksman
	-- half; in burst mode Burst's +25% each.
	local spinN = countOf(p, "spin")
	local rof = spec.rof * pvp.rlSpinRof(spinN, spinN > 0 and pvp.rlSpinOf(netOf(p), now()) or 0) * 2 ^ countOf(p, "fullauto") * 2 ^ countOf(p, "spray") * 0.75 ^ countOf(p, "heavy") * 1.35 ^ countOf(p, "light")
		--@iv2 start
		* 0.5 ^ countOf(p, "marksman") * gl.rof * (pvp.rlProneShot(p) and 0.5 or 1)
		--@iv2 end
		--@iv3 start
		* 0.5 ^ countOf(p, "marksman") * gl.rof
		--@iv3 end

	local baseRof = rof

	-- Burst: twice the rate inside a burst (+25% per extra Burst card); between bursts 2 normal shots' time.
	w.rlBurstGap = 2 * 60 / rof

	if w.firemodeID == BURST then
		rof = rof * 2 * 1.25 ^ (countOf(p, "burst") - 1)
	end

	w.rateOfFire, w.shotDelay = math.floor(rof + 0.5), 60 / rof

	-- The build's fire sound, only in a Roguelike match (the P89's otherwise): the generated one (rl_gunsound.lua,
	-- from damage / bullets / fire rate / bullet speed / Barrage + Shotgun cards) once it's rendered; until then the
	-- nearest vanilla sounds (soundFor above).
	local s1, v1, s2, v2 = "p89_fire", 1

	if on() and pvp.rlOutMult then
		local n = netOf(p)
		-- The gun and its real numbers (rl_gunsound.lua attempt 10): damage per trigger pull against the gun's own and
		-- against the plain Rogue's 35, the fire rate against the gun's own (1/8-octave steps: Spin 'r up! doesn't
		-- render a new sound every frame).
		local om, sh = pvp.rlOutMult(n), w.shots or 1
		local rate = 2 ^ (math.floor(math.log(math.max(0.01, baseRof / spec.rof)) / math.log(2) * 8 + 0.5) / 8)
		local gen = pvp.rlGunSound and pvp.rlGunSound.request({
			gun = spec.id,
			dmg = om,
			dmgRatio = om * sh / spec.pellets,
			total = spec.dmg * om * sh / 35,
			shots = sh,
			rof = baseRof / 200,
			rate = rate,
			speed = (1 + 0.8 * countOf(p, "quick")) * 0.85 ^ countOf(p, "heavy") * 1.4 ^ countOf(p, "light")
				* 1.15 ^ countOf(p, "precision") * (countOf(p, "homing") > 0 and 0.4 * 0.8 ^ (countOf(p, "homing") - 1) or 1) * gl.bspeed,
			cards = countOf(p, "barrage") + countOf(p, "shotgun"),
		})

		if gen then
			s1 = gen
		else
			s1, v1, s2, v2 = soundFor(rof / 200, pvp.rlOutMult(n), w.shots or 1)
		end
	end

	w.rlMix = s2 and { s1, math.sqrt(v1), s2, math.sqrt(v2) } or nil

	if w.fireSound ~= s1 then
		w.fireSound = s1
		pcall(w.setupFireSound, w)
	end

	-- Spread (hip, per-shot deviation, aimed) and the pellet spread all from the one accuracy number.
	local def = weapons.registeredByID[w:getID()] or weapons.registeredByID[ROGUE]
	local camp = countOf(p, "camper")
	--@iv2 start
	local sp = on() and 1.3 * inaccuracyOf(netOf(p)) * (camp > 0 and 2 ^ (-pvp.rlCamp(p) * camp) or 1) * (pvp.rlProneShot(p) and 2 or 1) or 1
	--@iv2 end
	--@iv3 start
	local sp = on() and 1.3 * inaccuracyOf(netOf(p)) * (camp > 0 and 2 ^ (-pvp.rlCamp(p) * camp) or 1) or 1
	--@iv3 end

	w.spread, w.shotDeviation, w.focusSpread = def.spread * sp, def.shotDeviation * sp, def.focusSpread * sp
	w.clumpSpread = w.shots > 1 and CLUMP * sp or nil

	if refill and w.maxOutAmmo then
		pcall(w.maxOutAmmo, w)
	end

	-- The HUD's mag count only redraws on its own events: a bigger mag (Press R?, Burst) showed the old number.
	if mine and (refill or magChanged) and p.hudFrame and p.hudFrame.onReloaded then
		pcall(p.hudFrame.onReloaded, p.hudFrame, w)
	end

	local at = w.ammoType

	if at and p.getAmmo and p.setAmmo and (p:getAmmo(at) or 0) < 50 then
		pcall(p.setAmmo, p, at, 99)
	end
end

local function arm(p)
	local g = pvp.rlGunOf(netOf(p))

	pvp.giveKit(p, { items = { { id = g.id, mods = g.mods or {} } } })
	tuneGun(p, true)
	pvp.sendLoadout(p)
end

-- Rounds and picks (host) ---------------------------------------------------------------------------------------

local function sendCards()
	local c = coop()
	local list = {}

	for n, cards in pairs(pvp.rlCards) do
		list[#list + 1] = { n, table.concat(cards, ",") }
	end

	c.net.session.send({ t = "prlc", c = list }, true)
end

local function wipeCards()
	pvp.rlCards, pvp.rlCnt, pvp.rlPicked = {}, {}, {}
end

-- The kit: { m = match token, rl = round number, pick = { netId, ... } } (who picks a card in this round's "kits"
-- phase). The token tells a new match's round 1 from the last one's on screens that never saw endMatch.
function mode.rollKit()
	wipeCards()
	sendCards()

	return { m = math.random(1, 2 ^ 30), rl = 1, pick = rosterIds(), fresh = true, guns = pvp.opts.rlg or "rogue" }
end

-- Host, a round was scored (pvp.roundWin, pvp.champion are set). A match win starts a new game: cards wiped, all pick.
function mode.nextKit()
	local round = (pvp.kit and pvp.kit.rl or 0) + 1
	local pick = {}

	if pvp.champion then
		wipeCards()
		sendCards()
		pick = rosterIds()
	elseif (tonumber(pvp.roundWin) or 0) ~= 0 then
		for _, n in ipairs(rosterIds()) do
			if n ~= tonumber(pvp.roundWin) and not pvp.sameTeam(n, pvp.roundWin) then
				pick[#pick + 1] = n
			end
		end
	else
		pick = rosterIds() -- a draw: everyone gets a card
	end

	pvp.kit = { m = pvp.kit and pvp.kit.m, rl = round, pick = pick, fresh = pvp.champion and true or nil,
		guns = pvp.kit and pvp.kit.guns or pvp.opts.rlg }
end

local function mayPick(n, round)
	if not (pvp.kit and pvp.kit.rl == round) or (pvp.rlPicked or {})[n] == round then
		return false
	end

	for _, m in ipairs(pvp.kit.pick or {}) do
		if m == n then
			return true
		end
	end

	return false
end

local function addPick(n, id, round)
	local gun = pvp.RL_GUNCARD[id]

	-- A gun: only while one is pending for n, and only an offered kind (the host's list, or any after Who's gun).
	if gun then
		local which = pvp.rlGunPending(n)
		local ok = false

		for _, cid in ipairs(which and pvp.rlGunOffer(which) or {}) do
			ok = ok or cid == id
		end

		if not ok then
			return
		end
	elseif not (CARD[id] and mayPick(n, round)) then
		return
	else
		pvp.rlPicked = pvp.rlPicked or {}
		pvp.rlPicked[n] = round
	end

	local list = {}

	for i, v in ipairs(pvp.rlCards[n] or {}) do
		list[i] = v
	end

	--@iv3 start
	if id == "lucky" or id == "steal" then
		local got = id == "lucky" and pvp.rlLuckyDraw(n, list, math.random) or pvp.rlSteal(n, list, math.random)

		setCards(n, list)
		sendCards()
		pvp.rlAnnounce(n, id, got)
		coop().log.info("pvp: P" .. tostring(n) .. " picked " .. id .. ": " .. table.concat(got, ","))

		return
	end

	--@iv3 end
	list[#list + 1] = id
	setCards(n, list)
	sendCards()
	coop().log.info("pvp: P" .. tostring(n) .. " picked " .. id)
--@iv3 start
end

-- Cards Lucky Draw and Thief can hand out: not guns, not the ones that act when picked (a gun pick, these two).
function pvp.rlMovable(id)
	local cd = CARD[id]

	return cd ~= nil and cd.tier ~= "g" and id ~= "whosgun" and id ~= "lucky" and id ~= "steal"
end

-- Lucky Draw (host): 3 random cards of any tier onto `list`, a once-card only if it isn't there yet. Returns them.
function pvp.rlLuckyDraw(n, list, rnd)
	local has, got = {}, {}

	for _, v in ipairs(list) do
		has[v] = true
	end

	for _ = 1, 3 do
		local pool = {}

		for _, cd in ipairs(CARDS) do
			if pvp.rlMovable(cd.id) and not (cd.once and has[cd.id]) then
				pool[#pool + 1] = cd.id
			end
		end

		if #pool == 0 then
			break
		end

		local id = pool[math.min(#pool, math.floor(rnd() * #pool) + 1)]

		list[#list + 1], has[id], got[#got + 1] = id, true, id
	end

	return got
end

-- Thief (host): 2 cards taken at random out of every card the other players (not your team) hold, each card as likely
-- as any other, so with more players some lose none. Returns them.
function pvp.rlSteal(n, list, rnd)
	local has, got = {}, {}

	for _, v in ipairs(list) do
		has[v] = true
	end

	for _ = 1, 2 do
		local pool = {}

		for m, cards in pairs(pvp.rlCards) do
			if m ~= n and not pvp.sameTeam(m, n) then
				for i, id in ipairs(cards) do
					if pvp.rlMovable(id) and not (CARD[id].once and has[id]) then
						pool[#pool + 1] = { m = m, i = i }
					end
				end
			end
		end

		if #pool == 0 then
			break
		end

		local e = pool[math.min(#pool, math.floor(rnd() * #pool) + 1)]
		local theirs = {}

		for i, v in ipairs(pvp.rlCards[e.m]) do
			theirs[i] = v
		end

		local id = table.remove(theirs, e.i)

		setCards(e.m, theirs)
		list[#list + 1], has[id], got[#got + 1] = id, true, id
		got[#got + 1] = "@" .. tostring(e.m)
	end

	return got
end

-- What Lucky Draw / Thief gave: a toast on every screen ("prlx"). got: card ids, Thief's with "@netId" after each.
function pvp.rlAnnounce(n, id, got)
	local c = coop()

	c.net.session.send({ t = "prlx", n = n, k = id, g = table.concat(got, ",") }, true)
	pvp.rlShowAnnounce(n, id, table.concat(got, ","))
end

function pvp.rlShowAnnounce(n, id, g)
	local c = coop()
	local parts, who = {}, nil

	for v in tostring(g or ""):gmatch("[^,]+") do
		local from = v:match("^@(%d+)$")

		if from then
			parts[#parts] = parts[#parts] and T("%s (from %s)", parts[#parts], nameOf(tonumber(from))) or nil
		else
			parts[#parts + 1] = CARD[v] and T(CARD[v].name) or v
		end
	end

	who = nameOf(tonumber(n))

	local line = #parts > 0 and T("%s: %s got %s", T(CARD[id] and CARD[id].name or id), who, table.concat(parts, ", "))
		or T("%s: %s got nothing", T(CARD[id] and CARD[id].name or id), who)

	c.notify(line, 8, id == "steal" and { 0.85, 0.45, 1 } or { 0.45, 0.7, 1 })
end

do
	-- Lucky Draw / Thief self-checks on a scratch card table.
	local saved, savedCnt, savedTeam = pvp.rlCards, pvp.rlCnt, pvp.sameTeam
	pvp.sameTeam = function() return false end -- no lobby yet while this file loads
	local seq = 0
	local function rnd()
		seq = seq + 1

		return (seq * 0.37) % 1
	end

	pvp.rlCards, pvp.rlCnt = {}, {}
	setCards(1, { "drill" })
	setCards(2, { "huge", "lastbreath" })

	local mine = { "drill" }
	local drawn = pvp.rlLuckyDraw(1, mine, rnd)

	assert(#drawn == 3 and #mine == 4, "lucky draw: 3 cards")

	for _, id in ipairs(drawn) do
		assert(id ~= "lucky" and id ~= "steal" and id ~= "drill" and CARD[id].tier ~= "g", "lucky draw: " .. id)
	end

	local stolen = pvp.rlSteal(1, mine, rnd)

	assert(#mine == 6 and #pvp.rlCards[2] == 0 and stolen[2] == "@2" and stolen[4] == "@2", "thief: both from the only other player")
	pvp.rlCards, pvp.rlCnt, pvp.sameTeam = saved, savedCnt, savedTeam
--@iv3 end
end

-- This screen ------------------------------------------------------------------------------------------------------

local function choose(id)
	local c = coop()
	local o = pvp.rlOpen

	if not (c and o) then
		return
	end

	pvp.rlOpen = nil
	pvp.rlChosen = { id = id, at = now() }

	if CARD[id] and CARD[id].glitch then
		pvp.rlGlBurst = now()
	end

	local me = c.net.session.myId()

	if c.net.session.isHost() then
		addPick(me, id, o.round)
	else
		c.net.session.send({ t = "prlp", card = id, r = o.round }, true)
		-- Shown right away; the host's prlc that follows says the same.
		local list = {}

		for i, v in ipairs(pvp.rlCards[me] or {}) do
			list[i] = v
		end

		list[#list + 1] = id
		setCards(me, list)
	end

	-- A new gun: in hand now (its copies follow through the loadout). Then this round's card, if not picked yet.
	if pvp.RL_GUNCARD[id] then
		arm(c.players[1])

		if mayPick(me, o.round) then
			pvp.rlOpen = { round = o.round, offer = pvp.rlOffer(function()
				return G.love.math.random()
			--@iv2 start
			end), at = now() }
			--@iv2 end
			--@iv3 start
			end, pvp.rlCnt[me]), at = now() }
			--@iv3 end

			return
		end
	end

	-- Who's gun is this?: the gun pick right after it, every gun.
	if id == "whosgun" then
		pvp.rlOpen = { round = o.round, offer = pvp.rlGunOffer("all"), at = now(), gun = true }

		return
	end

	tuneGun(c.players[1], true)

	-- A new glitch card: this round's roll for it as a toast.
	local total = CARD[id] and CARD[id].glitch and glitchTotal(me, id)

	if total then
		c.notify(T(CARD[id].name) .. ": " .. glitchLine(total), 8, { 1, 0.45, 0.85 })
	end

	pvp.markReady()
end

mode.choose = choose -- the test harness picks through this
mode.CARDS = CARDS -- the chat commands (commands.lua) look names up here

-- Test harness: set a player's cards (host: everyone hears it).
function mode.setCards(n, list)
	setCards(n, list)

	if coop().net.session.isHost() then
		sendCards()
	end
end

function mode.takeKit()
	local c = coop()
	local p = c and c.players[1]
	local snap = c and c.net.snapshot

	if not (pvp.kit and pvp.kit.rl and p and G.game.worldObject and pvp.loadingClear()) or (snap and (snap.preloadSeq or snap.loading)) then
		return
	end

	pvp.loadoutOpened = true
	pvp.rlUsed, pvp.rlUsedAt, pvp.rlDeadAt, pvp.rlBreath = {}, {}, nil, nil
	pvp.rlChain, pvp.rlPulled = nil, {}
	pvp.rlBlockNext, pvp.rlBlockUntil, pvp.rlBlockGrace, pvp.rlComboOf = nil, {}, {}, {}
	pvp.rlBombs, pvp.rlFields, pvp.rlBrawl, pvp.rlEmpowerNext, pvp.rlMole = {}, {}, {}, nil, nil
	pvp.rlFade, pvp.rlFakeUsed, pvp.rlFakeUntil, pvp.rlFakeHpUntil, pvp.rlSlide, pvp.rlFakeWas = {}, 0, nil, nil, nil, nil

	-- Last round's corpses.
	for _, fx in ipairs(pvp.rlCorpses or {}) do
		fx.gone = true

		if fx.sb and fx.slot then
			pcall(fx.sb.deallocateSlot, fx.sb, fx.slot)
			pcall(fx.sb.decreaseVisibility, fx.sb)
		end
	end

	pvp.rlCorpses = {}
	pvp.rlBlackouts, pvp.rlLightsMine, pvp.rlSwapReady = {}, nil, true
	pvp.rlLightsEnd()

	for o, back in pairs(pvp.rlLampsOff) do
		if back > now() + 60 and not o.broken then
			pvp.rlLampsOff[o] = nil
			pcall(o.enable, o)
		end
	end

	for _, pl in ipairs(c.players.api.all()) do
		pl.rlSqueezed, pl.rlSqueezeK, pl.rlSqueezeR, pl.rlMoleOn = nil, nil, nil, nil
	end
	pvp.rlKnock, pvp.rlKnockFx, pvp.rlKnockStreak, pvp.rlLag, pvp.rlSlow = { vx = 0, vy = 0 }, nil, nil, nil, {}
	pvp.rlBonus = 0

	local lsm = G.loadoutSelectionMenu

	if lsm and lsm.loadoutMenuOpen and lsm.cancel then
		pcall(lsm.cancel, lsm)
	end

	arm(p)

	local me = c.net.session.myId()
	local round = pvp.kit.rl

	-- Glitch cards rerolled: a burst of ghosting and this round's rolls as toasts.
	if pvp.rlGlReset then
		pvp.rlGlReset()
	end

	local glKey = tostring(pvp.kit.m) .. ":" .. round

	if pvp.rlGlShown ~= glKey and #glitchOf(me).copies > 0 then
		pvp.rlGlShown = glKey
		pvp.rlGlBurst = now()

		for _, id in ipairs({ "gbody", "ggun", "gblock" }) do
			local total = glitchTotal(me, id)

			if total then
				c.notify(T(CARD[id].name) .. ": " .. glitchLine(total), 8, { 1, 0.45, 0.85 })
			end
		end
	end

	local key = tostring(pvp.kit.m) .. ":" .. round

	-- A starting weapon first, when the host allows several (or after Who's gun is this?).
	local gunPick = pvp.rlGunPending(me)

	if gunPick and pvp.rlShownRound ~= key then
		pvp.rlShownRound = key
		pvp.rlOpen = { round = round, offer = pvp.rlGunOffer(gunPick), at = now(), gun = true }
	elseif mayPick(me, round) and pvp.rlShownRound ~= key then
		pvp.rlShownRound = key
		-- love.math's generator, not math.random: the game reseeds math.random with fixed seeds while it builds the
		-- floors (floors.lua), so every round's reset dealt the same 4 cards (Tim 2026-11-07).
		pvp.rlOpen = { round = round, offer = pvp.rlOffer(function()
			return G.love.math.random()
		--@iv2 start
		end), at = now() }
		--@iv2 end
		--@iv3 start
		end, pvp.rlCnt[me]), at = now() }
		--@iv3 end
	else
		pvp.markReady()
	end
end

-- One bullet's damage from player n's cards, as a factor on the gun's plain 35.
pvp.rlComboOf = pvp.rlComboOf or {} -- netId -> { s = 1, at = when they last blocked } (Empower)

local function outMult(n)
	local sg = count(n, "shotgun")

	-- Shotgun: 150% a shot over its pellets, +10% per extra card.
	return 0.9 ^ count(n, "timed") * 0.5 ^ count(n, "spray") * 3 ^ count(n, "count") * 1.6 ^ count(n, "glass") * 1.5 ^ count(n, "heavy") * 0.8 ^ count(n, "light") * 2 ^ count(n, "noscope") * 0.62 ^ count(n, "fullauto")
		* (sg > 0 and 1.5 * 1.1 ^ (sg - 1) / (2 + sg) or 1) * 0.28 ^ count(n, "barrage")
		* select(2, shotsOf(count(n, "shotgun"), count(n, "barrage"), count(n, "bundle"), pvp.rlGunOf(n).pellets)) * glitchOf(n).dmg
		* 1.25 ^ count(n, "whosgun") * 0.65 ^ count(n, "spin")
end

pvp.rlOutMult = outMult

-- Mag size (Tim 2026-11-22): the base 5 times a factor per card, so stacks grow fast, rounded up once at the end:
-- Press R? x1.75, Full Auto x1.35, Light Rounds x1.2, Burst x1.15, Make It Count and Bundled Ammo x0.35 (65% less).
-- add: flat (Glitched Gun). At least 1.
function pvp.rlMagSize(pressr, fullauto, light, burst, third, add, base)
	local m = (base or 5) * 1.75 ^ pressr * 1.35 ^ fullauto * 1.2 ^ light * 1.15 ^ burst * 0.35 ^ third

	return math.max(1, math.ceil(m - 1e-9) + (add or 0))
end

assert(pvp.rlMagSize(0, 0, 0, 0, 0) == 5 and pvp.rlMagSize(1, 0, 0, 0, 0) == 9 and pvp.rlMagSize(0, 1, 0, 0, 0) == 7)
assert(pvp.rlMagSize(1, 3, 0, 0, 0) == 22 and pvp.rlMagSize(2, 0, 0, 0, 0) == 16 and pvp.rlMagSize(0, 0, 1, 0, 0) == 6)
assert(pvp.rlMagSize(0, 0, 0, 1, 0) == 6 and pvp.rlMagSize(0, 0, 0, 0, 1) == 2 and pvp.rlMagSize(1, 0, 0, 0, 1) == 4)

local FALL_NEAR, FALL_FAR, FALL_MIN = 120, 800, 0.25 -- 3 m, 20 m (40 units a metre)

function pvp.rlFalloff(d)
	return math.max(FALL_MIN, math.min(1, 1 - (1 - FALL_MIN) * (d - FALL_NEAR) / (FALL_FAR - FALL_NEAR)))
end

assert(pvp.rlFalloff(50) == 1 and pvp.rlFalloff(800) == FALL_MIN and pvp.rlFalloff(2000) == FALL_MIN)
assert(math.abs(pvp.rlFalloff(460) - 0.625) < 1e-9)

-- Hitlag for one of by's Rogue bullets hitting vic (both net ids): by the bullet's damage after by's cards, over
-- vic's health (a Huge body freezes less). Every screen gets the same number from the same cards.
local function hitlagOf(by, vic)
	local g = pvp.rlGunOf(by)

	return math.min(HITLAG_MAX * (g.lag or 1), HITLAG_BASE + HITLAG_PER * 50 * outMult(by) * g.dmg / 35 / healthOf(vic))
end

pvp.rlBlockUntil = pvp.rlBlockUntil or {} -- netId -> end of their block window, on every screen (prlfx "block")
pvp.rlBlockGrace = pvp.rlBlockGrace or {} -- this screen: shooter netId -> their hits don't land until then

local function blocking(n)
	return now() < (pvp.rlBlockUntil[n] or 0)
end

-- Damage this player takes (pvp.lua's takeDamage, own player only). by: the attacker's netId or nil.
function mode.hurt(self, damage, by)
	if pvp.rlGod or now() < (pvp.rlFakeUntil or 0) then
		return 0 -- tests: nothing lands; Fake Corpse: nothing at all for a moment
	end

	local me = netOf(self)
	local k = 1

	-- Real health (Tim 2026-11-22): a 50 bullet takes 50. Health cards raise max HP (pvp.rlMaxTick) instead of dividing
	-- the damage, and a hit from another screen arrives scaled by the save's difficulty (bullets: realPlayerDamage,
	-- the rest: damageMult), undone here. Own slams, bombs and the zone call takeDamage unscaled.
	-- (The shooter's screen undoes its difficulty before sending: pvp.lua, realHp. Slams, bombs and the zone call
	-- takeDamage unscaled.)
	local hits0 = coop() and coop().net.hits
	-- Whose gun and cards this hit carries: a blocked bullet's firer (pvp.hitStatsBy), else the attacker.
	local sb = hits0 and hits0.applying and pvp.hitStatsBy or by

	if by and by ~= me then
		k = k * outMult(sb)
	elseif by and sb ~= by then
		k = k * outMult(sb) -- my own bullet, blocked back at me: hits as I shot it
	end

	-- Blocking: no player's damage lands, your own ricochets included. The zone (no attacker) still does, as ROUNDS'
	-- out of bounds ignores a block.
	if by and (blocking(me) or now() < (pvp.rlBlockGrace[by] or 0)) then
		return 0
	end

	-- Timed Detonation (Tim 2026-11-23): the bullet itself does nothing; the bomb it sticks on you does the damage.
	if by and by ~= me and hits0 and hits0.applying and pvp.rlIsGun(pvp.hitWid) and count(sb, "timed") > 0 then
		return 0
	end

	local ls = count(me, "laststand")

	if ls > 0 and (self.health or 0) < LAST_STAND * (self.maxHealth or 100) then
		k = k * 0.5 ^ ls
	end

	local tac = count(me, "tactical")
	local w = self.weapon

	if tac > 0 and w and w.isReloading and w:isReloading() then
		k = k * 0.4 ^ tac
	end

	-- Dolphin Dive: a hit from someone may miss while diving (one chance whatever the cards).
	if by and by ~= me and pvp.rlSlide and count(me, "slide") > 0 and math.random() < K.DIVE_DODGE then
		return 0
	end

	-- Last Breath: a hit that would kill leaves 1 health and nothing touches you for 2 s (per card); then you go down
	-- (mode.tick), credited to whoever landed it.
	local lb = pvp.rlBreath

	if lb then
		return 0
	end

	-- Shotgun falloff: full damage to 3 m, then down to 25% at 20 m (Tim 2026-11-07), by the shooter's distance now.
	local fall = 1

	if by and by ~= me and pvp.rlIsGun(pvp.hitWid) and count(sb, "shotgun") > 0 then
		local c0 = coop()
		local a = c0 and c0.players.api.actorFor(by)

		if a and a.x then
			fall = pvp.rlFalloff(math.sqrt((self.x - a.x) ^ 2 + (self.y - a.y) ^ 2))
			k = k * fall
		end
	end

	local final = damage * k

	if count(me, "lastbreath") > 0 and (self.health or 0) > 0 and (self.health or 0) - final <= 0 and pvp.phase == "live" then
		pvp.rlBreath = { at = now() + 2 * count(me, "lastbreath"), by = by }
		sendFx({ k = "breath", x = self.x, y = self.y, s = 2 * count(me, "lastbreath") })
		coop().log.info("pvp: last breath")

		return math.max(0, (self.health or 0) - 1)
	end

	-- Gun knockback: someone else's Rogue hit nudges this player away from them (bigger hits further).
	local c = coop()
	local hits = c and c.net.hits

	-- Cold Bullets: by the bullet's own damage (cards, Grow, bounces), not what this player's bar loses.
	if final > 0 and by and by ~= me and hits and hits.applying and pvp.rlIsGun(pvp.hitWid) and count(sb, "slow") > 0 then
		sendFx({ k = "chilla", to = me, x = self.x, y = self.y, s = K.COLD_SLOW * damage * outMult(sb) * count(sb, "slow") })
	end

	if final > 0 and by and by ~= me and hits and hits.applying and pvp.rlIsGun(pvp.hitWid) and pvp.rlPush and now() >= (pvp.rlSwapAt or 0) then
		local a = c.players.api.actorFor(by)
		local dx, dy = a and a.x and self.x - a.x, a and a.y and self.y - a.y
		local d = dx and math.sqrt(dx * dx + dy * dy) or 0

		if d > 1 then
			-- Same push at any Health option (it already divided the damage). Split shots push each pellet a bit
			-- harder (shotguns throw people), a fast streak from one shooter builds up, Kickback doubles it.
			local pellets = shotsOf(count(sb, "shotgun"), count(sb, "barrage"), count(sb, "bundle"), pvp.rlGunOf(sb).pellets)
			local st = pvp.rlKnockStreak
			local t = now()

			if st and st.by == by and t - st.at <= KNOCK_STREAK_T then
				st.n, st.at = math.min(5, st.n + 1), t
			else
				st = { by = by, at = t, n = 0 }
				pvp.rlKnockStreak = st
			end

			-- By the gun's own damage per bullet after the shooter's cards (not what the bar lost: difficulty and the
			-- Health option scale that), divided over a bigger body's health (Huge is harder to move).
			local bg = pvp.rlGunOf(sb)
			local dist = math.min(KNOCK_MAX * (bg.knock or 1), KNOCK * 50 * outMult(sb) * bg.dmg / 35 * (bg.knock or 1) / healthOf(me))
				* (1 + KNOCK_PELLETS * (1 - 1 / math.max(1, pellets or 1)))
				* (1 + KNOCK_STREAK * st.n)
				* 2 ^ count(sb, "kickback") * 1.5 ^ count(sb, "heavy") * 0.7 ^ count(sb, "light") * fall

			-- Get Over Here: +50% a card, and each card flips the direction.
			local over = count(sb, "getover")
			local dir = over % 2 == 1 and -1 or 1

			pvp.rlPush(dir * dx / d, dir * dy / d, dist * 1.5 ^ over, nil, nil, by, nil, ROGUE)

			local lag, h = pvp.rlLag, hitlagOf(sb, me)

			if lag and t < lag.untilT then
				lag.untilT = math.min(lag.from + HITLAG_CAP, math.max(lag.untilT, t + h))
			elseif not lag or t >= lag.untilT + HITLAG_COOL then
				pvp.rlLag = { from = t, untilT = t + h }
			end
		end
	end

	return final
end

-- Host, pvp.livingCount: a dead player with a Phoenix respawn left (or one just announced) still counts.
function mode.pending(p)
	local n = netOf(p)

	if not n then
		return false
	end

	return (pvp.rlUsed[n] or 0) < count(n, "phoenix") or now() - (pvp.rlUsedAt[n] or -10) < PHOENIX_GRACE
end

-- Slow: every screen keeps each player's slow. Frost Slam and Cold Bullets (stack) add up to SLOW_MAX and always fade
-- out over SLOW_FADE from the last one (Tim 2026-11-08). Implode / Explode only raise it, fading SLOW_DECAY a second.
-- A block stops it. The owner's screen moves them slower (updateMoveSpeed); every screen draws it.
pvp.rlSlow = pvp.rlSlow or {}

local function addSlow(n, amt, stack)
	if blocking(n) then
		return
	end

	local sl = pvp.rlSlow[n] or { s = 0, rate = K.SLOW_DECAY }

	if stack then
		sl.s = math.min(K.SLOW_MAX, sl.s + amt)
		sl.rate = sl.s / K.SLOW_FADE
	elseif amt > sl.s then
		sl.s, sl.rate = amt, K.SLOW_DECAY
	end

	pvp.rlSlow[n] = sl
end

function pvp.rlSlowOf(n)
	local sl = pvp.rlSlow[n]

	return sl and math.min(K.SLOW_MAX, sl.s) or 0
end

-- Lifesteal: the shooter's own screen heals them 30% of each hit they land, per card.
function mode.onHit(by, vic, amt, w, full)
	local c = coop()
	local me = c and c.players[1]
	local n = c and c.net.session.myId()

	-- Effects for everyone watching (every screen gets every hit once).
	if c then
		local bn, vn = tonumber(by), tonumber(vic)
		local va, ba = vn and c.players.api.actorFor(vn), bn and c.players.api.actorFor(bn)

		if va and va.x and ba and ba.x and bn ~= vn then
			if pvp.rlIsGun(w) then
				localFx({ k = "hit", x = va.x, y = va.y, x2 = ba.x, y2 = ba.y, s = hitlagOf(bn, vn), n = vn, d = math.max(amt, full or 0) })
			end

			if count(bn, "lifesteal") > 0 then
				localFx({ k = "steal", x = va.x, y = va.y, n = bn, s = amt })
			end
		end
	end

	if tonumber(vic) and (tonumber(amt) or 0) > 0 then
		pvp.rlBrawl[tonumber(vic)] = now()
	end

	if not (me and tonumber(by) == n and tonumber(vic) ~= n and up(me)) then
		return
	end

	local share = 0.3 * count(n, "lifesteal")

	if share <= 0 then
		return
	end

	local max = me.maxHealth or 100

	-- amt: the HP the victim really lost.
	me.health = math.min(max, (me.health or 0) + amt * share)
	events:fire(playerActor.EVENTS.HEALTH_CHANGED, me, me.health, 0)
	c.net.players.sendHP()
end

-- This screen's player just turned a bullet fired by `by` around.
function pvp.rlBlockedBullet(by)
	local c = coop()
	local me = c and c.players[1]
	local n = c and c.net.session.myId()

	if not (me and up(me)) then
		return
	end

	if by then
		pvp.rlBlockGrace[by] = now() + K.BLOCK_GRACE
	end

	-- Thief Hands: into the mag, past its size if need be.
	local g = count(n, "thief") > 0 and rogueOf(me)

	if g then
		local add = count(n, "thief")

		g.mag = (g.mag or 0) + add
		pvp.rlBonus = (pvp.rlBonus or 0) + add
		tuneGun(me)

		if me.hudFrame and me.hudFrame.onReloaded then
			pcall(me.hudFrame.onReloaded, me.hudFrame, g)
		end

		sendFx({ k = "thief", x = me.x, y = me.y })
	end

end

-- Safe = the walkable spot farthest from every living opponent, inside the zone when there is one.
-- ponytail: straight-line distance, not walking distance (Gun Game's search) or sight lines; upgrade if it spawns
-- people next to someone through a thin wall.
function pvp.rlSafeSpot(spots, foes, inside)
	local best, bestD

	for _, s in ipairs(spots) do
		if not inside or inside(s) then
			local d = math.huge

			for _, f in ipairs(foes) do
				d = math.min(d, (s.x - f.x) ^ 2 + (s.y - f.y) ^ 2)
			end

			if not bestD or d > bestD then
				best, bestD = s, d
			end
		end
	end

	return best
end

do
	local spots = { { x = 0, y = 0 }, { x = 500, y = 0 }, { x = 1000, y = 0 } }

	assert(pvp.rlSafeSpot(spots, { { x = 0, y = 0 } }) == spots[3])
	assert(pvp.rlSafeSpot(spots, { { x = 0, y = 0 } }, function(s)
		return s.x < 800
	end) == spots[2])
end

local function phoenixTick(c, me, t)
	local n = c.net.session.myId()

	if not (me and me.dead and pvp.phase == "live") or pvp.scored or (pvp.rlUsed[n] or 0) >= count(n, "phoenix") then
		pvp.rlDeadAt = nil

		return
	end

	if not pvp.rlDeadAt then
		pvp.rlDeadAt = t
		sendFx({ k = "phoenix", x = me.x, y = me.y, s = PHOENIX_DELAY })
	end

	if t - pvp.rlDeadAt < PHOENIX_DELAY or not pvp.loadingClear() then
		return
	end

	pvp.rlDeadAt = nil

	local spot = { x = me.x, y = me.y } -- back where you died, blocking (below)

	pvp.rlUsed[n] = (pvp.rlUsed[n] or 0) + 1
	c.net.session.send({ t = "prlu", u = pvp.rlUsed[n] }, true)
	c.log.guard("phoenix respawn", c.players.api.revive, me, spot.x, spot.y)
	c.log.info(string.format("pvp: phoenix respawn at %d,%d", spot.x, spot.y))
	sendFx({ k = "rise", x = spot.x, y = spot.y })

	if not me.dead then
		pvp.hurtAt = nil
		pvp.lifeHits, pvp.lifeFrom = pvp.hits, #pvp.hits

		-- As Gun Game: everyone down at once left the game-over state on.
		if me.state and me.state.id == "player_game_over" and me.startState then
			pcall(me.setState, me, me:getStateObject(me.startState))
		end

		arm(me)
		events:fire(playerActor.EVENTS.HEALTH_CHANGED, me, me.health, 0)
		c.net.players.sendHP()

		-- A free block on the way back: it fires even on cooldown and leaves the block ready.
		pvp.rlBlockNext, pvp.rlEmpowerNext = nil, nil
		pvp.rlTryBlock()
		pvp.rlBlockNext = nil
	end
end

-- Effects every screen draws: "blink" (purple/blue pulse at both ends), "block" (opens their block window), "shock" (a
-- blast ring), "combo" (Empower, for COMBO_TIME), "chill" (slows player `to`). Sent as prlfx so everyone sees them.
pvp.rlFx = pvp.rlFx or {}

-- A wall slam: the game's own chips off the wall that was hit (as a bullet's hit would throw), on every screen.
local function wallChips(fx)
	local wo = game.worldObject
	local ph = wo and wo:getPhysics()
	local gib = G.gibGenerator
	local x, y, x2, y2 = fx.x, fx.y, fx.x2, fx.y2

	if not (ph and gib and x and x2) then
		return
	end

	local dx, dy = x2 - x, y2 - y
	local d = math.sqrt(dx * dx + dy * dy)

	if d < 1 then
		return
	end

	dx, dy = dx / d, dy / d

	local wall, hx, hy, nx, ny

	ph:rayCast(x, y, x + dx * (d + 40), y + dy * (d + 40), function(f, fx1, fy1, fnx, fny, fr)
		local u = f:getUserData()

		if f:isSensor() or type(u) ~= "table" or not (u.hitParticles and u.gibConfigRicochet) then
			return -1
		end

		wall, hx, hy, nx, ny = u, fx1, fy1, fnx, fny

		return fr
	end)

	if not wall then
		return
	end

	local cfg = wall.gibConfigRicochet
	local f0, n0 = cfg.force, cfg.amount
	local rogue = weapons.registeredByID[ROGUE]
	local base = rogue and tonumber(rogue.gibDamage) or 1
	local st = math.max(0.2, math.min(1, fx.s or 0.5))

	cfg.force, cfg.amount = 3 * base * (0.5 + st), { 3 + math.floor(3 * st), 5 + math.floor(5 * st) }
	pcall(gib.emit, gib, wall.hitParticles, cfg, { x = hx, y = hy, xNormal = nx, yNormal = ny, angle = math.atan2(ny, nx) })
	cfg.force, cfg.amount = f0, n0
end

function addFx(fx)
	-- FX.event below moves fx.at to the effects clock, which can run behind real time: gameplay reads t.
	local t = now()

	fx.at = t
	pvp.rlFx[#pvp.rlFx + 1] = fx

	if fx.k == "slam" then
		pcall(wallChips, fx)
	end

	if (fx.k == "shock" or fx.k == "implode") and pvp.rlRoom then
		pcall(pvp.rlRoom, fx)
	end

	if pvp.rlFxLib and pvp.rlFxLib.event then
		pvp.rlFxLib.event(fx)
	end

	if fx.k == "combo" and fx.n then
		pvp.rlComboOf[fx.n] = { s = fx.s, at = t }
	end

	if fx.k == "glitch" and fx.n then
		pvp.rlGlitchSeen = pvp.rlGlitchSeen or {}
		pvp.rlGlitchSeen[fx.n] = t + (fx.s or 0.35)
	end

	if fx.k == "block" and fx.n then
		pvp.rlBlockUntil[fx.n] = t + K.BLOCK_WINDOW * glitchOf(fx.n).window
	end

	if (fx.k == "chill" or fx.k == "chilla") and fx.to then
		addSlow(fx.to, fx.s or 0, fx.k == "chilla")
	end

	if (fx.k == "lightsout" or fx.k == "lightsend") and fx.n then
		pvp.rlBlackouts = pvp.rlBlackouts or {}
		pvp.rlBlackouts[fx.n] = fx.k == "lightsout" or nil

		if fx.k == "lightsout" then
			pvp.rlLightsStart(fx.x or 0, fx.y or 0, t)
		elseif not next(pvp.rlBlackouts) then
			pvp.rlLightsEnd(fx.x or 0, fx.y or 0, t)
		end
	end

	if fx.k == "lights5" then
		pvp.rlLightsNear(fx.x or 0, fx.y or 0, t)
	end

	if fx.k == "fakecorpse" and fx.n then
		pvp.rlFade = pvp.rlFade or {}
		pvp.rlFade[fx.n] = t
	end

	if fx.k == "bomb" then
		pvp.rlBombs = pvp.rlBombs or {}
		pvp.rlBombs[#pvp.rlBombs + 1] = { x = fx.x, y = fx.y, s = fx.s or 1, r = fx.x2 or K.BOMB_RADIUS, by = fx.n, d = fx.y2,
			on = fx.e, at = t + pvp.rlBombFuse(fx) }
	end

	-- Another player's body changing for a gap or a wall: their copy here has to match.
	if (fx.k == "squeeze" or fx.k == "mole" or fx.k == "moleend") and fx.n then
		local c = coop()
		local p = c and fx.n ~= c.net.session.myId() and c.players.api.actorFor(fx.n)

		if p and fx.k == "squeeze" then
			p.rlSqueezed = fx.s == 1 or nil
			p.rlSqueezeR = fx.s == 1 and fx.x2 or nil
		elseif p then
			p.rlMoleOn = fx.k == "mole" or nil
		end
	end

	if fx.k == "healfield" then
		pvp.rlFields = pvp.rlFields or {}
		pvp.rlFields[#pvp.rlFields + 1] = { x = fx.x, y = fx.y, s = fx.s or 1, at = t + K.FIELD_DELAY }
	end

	while #pvp.rlFx > 40 do
		table.remove(pvp.rlFx, 1)
	end
end

function sendFx(fx)
	local c = coop()

	fx.n = fx.n or (c and c.net.session.myId())
	addFx(fx)

	if c and c.net.session.ready() then
		c.net.session.send({ t = "prlfx", k = fx.k, x = fx.x, y = fx.y, x2 = fx.x2, y2 = fx.y2, s = fx.s, e = fx.e, to = fx.to }, true)
	end
end

-- An effect only this screen draws (every screen sees the same cause itself: a hit, a bullet).
function localFx(fx)
	if pvp.rlFxLib and pvp.rlFxLib.event then
		fx.at = now()
		pvp.rlFxLib.event(fx)
	end
end

-- Something a walking body bumps into: not a sensor, not an actor, and in the actors' collision mask. Ceiling lamps
-- have a solid fixture only bullets hit (category 32+2048); counting it squeezed big bodies under every lamp.
K.WALK_MASK = 1 + 64 + 128 + 256 + 16384 -- actor.P_MASK minus NPC: WALL, INVISIBLEWALL, GRENADE, OBJECT, PHYSICS_IMPACTABLE

local function blocksWalk(f)
	local u = f:getUserData()

	if f:isSensor() or (type(u) == "table" and (u.ACTOR or u.PLAYER or u.class == "bullet" or u.class == "impact_particle")) then
		return false
	end

	return bit.band(f:getFilterData(), K.WALK_MASK) ~= 0
end

pvp.rlBlocksWalk = blocksWalk


-- The first solid thing (wall, crate: not actors, not sensors) on the line, as a distance; or the full length.
local function clearAhead(x, y, dx, dy, len)
	local ph = game.worldObject and game.worldObject:getPhysics()
	local best = len

	if ph then
		ph:rayCast(x, y, x + dx * len, y + dy * len, function(f, hx, hy, nx, ny, fr)
			if not blocksWalk(f) then
				return -1
			end

			best = math.min(best, fr * len)

			return fr
		end)
	end

	return best
end

-- Sight for Homing, Smart Bounce, Implode and Explode (Tim 2026-11-07): walls, doors and tall objects block it, as
-- they block a player's view (the game: an obstacle blocks sight when virtualHeight > 190; tables and cars don't).
local function sightBlocked(x1, y1, x2, y2)
	local ph = game.worldObject and game.worldObject:getPhysics()

	if not ph or (x2 - x1) ^ 2 + (y2 - y1) ^ 2 < 1 then
		return false
	end

	local blocked = false

	ph:rayCast(x1, y1, x2, y2, function(f)
		local u = f:getUserData()

		if f:isSensor() or type(u) ~= "table" or u.ACTOR or u.PLAYER or u.class == "bullet" or u.class == "impact_particle" then
			return -1
		end

		if u.WALL or u.class == "door" or (tonumber(u.virtualHeight) or 0) > 190 then
			blocked = true

			return 0
		end

		return -1
	end)

	return blocked
end

pvp.rlSightBlocked = sightBlocked

-- The room (Tim 2026-11-07): doors, lamps and props near a point, from the game's door and shootable-object quadtrees.
local function roomNear(x, y, r)
	local w, out, seen = game.worldObject, {}, {}

	for _, get in ipairs({ "getDoorQuadTree", "getAimableObjectQuadTree" }) do
		local okQ, list = pcall(function()
			return w[get](w):query(x - r, y - r, r * 2, r * 2)
		end)

		for _, o in ipairs(okQ and list or {}) do
			if type(o) == "table" and not seen[o] and o.x and (o.x - x) ^ 2 + (o.y - y) ^ 2 <= r * r then
				seen[o] = true
				out[#out + 1] = o
			end
		end
	end

	return out
end

local function isDoor(o)
	return o.class == "door" or o.takeDoorDamage ~= nil
end

-- Swing a closed door open toward (px, py): door:startOpening(angle offset from closed, direction +-1). The leaf
-- turns toward the side the point is on (cross product of the leaf direction and the point).
local function openToward(o, px, py)
	if o.opened or o.moving or o.locked or not o.body then
		return false
	end

	local a = o.body:getAngle()
	local side = math.cos(a) * (py - o.y) - math.sin(a) * (px - o.x) >= 0 and 1 or -1
	local okR, rot = pcall(o.getOpenRotation, o)
	local mag = math.abs(okR and tonumber(rot) or math.pi / 2)

	return pcall(o.startOpening, o, side * mag, side)
end

-- Lamps Implode switched off, back on at this time.
pvp.rlLampsOff = pvp.rlLampsOff or {}

-- Every screen runs this for every Explode / Implode it sees (doors and lamps are each screen's own objects; co-op
-- keeps doors in line with the host). Explode: the game's own explosion hit on doors, lamps, extinguishers... in
-- sight. Implode: doors in sight swing open (opened by the imploder), lamps go dark IMPLODE_DARK seconds.
local IMPLODE_DARK = 1.5

function pvp.rlRoom(fx)
	local c = coop()
	local who = c and fx.n and c.players.api.actorFor(fx.n)
	local x, y, r = fx.x, fx.y, fx.s or K.EXPLODE_RADIUS

	if not (x and y and game.worldObject) then
		return
	end

	for _, o in ipairs(roomNear(x, y, r)) do
		if not pvp.wallBetween(x, y, o.x, o.y) then
			if fx.k == "shock" then
				if o.onHitExplosion then
					pcall(o.onHitExplosion, o, { x = x, y = y, owner = who }, 25)
				end
			elseif isDoor(o) then
				openToward(o, x, y)
			elseif o.disable and o.enable and o.getEnabled and not o.broken then
				local okE, en = pcall(o.getEnabled, o)

				if okE and en and pcall(o.disable, o) then
					pvp.rlLampsOff[o] = now() + IMPLODE_DARK
				end
			end
		end
	end
end

-- A Rogue bullet passing under a lamp (Tim 2026-11-07): the first one turns it off 0.5 s, the second 1 s, the third
-- breaks it (the game's own explosion hit). Each bullet counts once per lamp. Every screen runs its own bullets'
-- copies, as with Implode's lamps.
local LAMP_OFF, LAMP_UNDER = { 0.5, 1.0 }, 14

function pvp.rlBulletLamps(b)
	for _, o in ipairs(roomNear(b.x, b.y, LAMP_UNDER)) do
		if o.disable and o.enable and o.getEnabled and not o.broken and not isDoor(o) then
			b.rlLamps = b.rlLamps or {}

			if not b.rlLamps[o] then
				b.rlLamps[o] = true
				o.rlBulletHits = (o.rlBulletHits or 0) + 1

				local off = LAMP_OFF[o.rlBulletHits]

				if off then
					if pcall(o.disable, o) then
						pvp.rlLampsOff[o] = math.max(pvp.rlLampsOff[o] or 0, now() + off)
					end
				else
					pvp.rlLampsOff[o] = nil
					pcall(o.onHitExplosion, o, { x = b.x, y = b.y, owner = b.firer }, 25)
				end
			end
		end
	end
end

-- Timed Detonation's bombs break the lamps in their blast (Tim 2026-11-18), on every screen as Explode's do.
function pvp.rlBombLamps(x, y, r)
	for _, o in ipairs(roomNear(x, y, r)) do
		if o.disable and o.enable and o.getEnabled and not o.broken and not isDoor(o) and o.onHitExplosion
			and not pvp.wallBetween(x, y, o.x, o.y) then
			pvp.rlLampsOff[o] = nil
			pcall(o.onHitExplosion, o, { x = x, y = y }, 25)
		end
	end
end

local function lampTick(t)
	for o, back in pairs(pvp.rlLampsOff) do
		if t >= back then
			pvp.rlLampsOff[o] = nil

			if not o.broken and not (pvp.rlLightsOff and pvp.rlLightsOff[o]) then
				pcall(o.enable, o)
			end
		end
	end
end

-- A body running into a door (wall slam, Lunge): it bursts open instead. True if there was a closed door.
local function bargeDoor(me, x, y)
	for _, o in ipairs(roomNear(x, y, 24)) do
		if isDoor(o) and not o.opened and not o.locked then
			openToward(o, me.x, me.y)

			return true
		end
	end

	return false
end

-- Teleport landing: the first open spot from the full range back toward the start, or the closest one beside it.
-- Open: no wall or crate on the body and a floor tile under it (the void around a map has none), so Blink goes
-- through walls but never out of the map.
local function solidAt(ph, x, y, r)
	local hit = false

	ph:queryBoundingBox(x - r, y - r, x + r, y + r, function(f)
		if blocksWalk(f) then
			hit = true

			return false
		end

		return true
	end)

	return hit
end

-- Floor tile ids that count as outside the map: whatever fills its outer ring (tile 100 on the campaign maps).
local outsideOf = setmetatable({}, { __mode = "k" })

local function outsideTiles(grid)
	if outsideOf[grid] then
		return outsideOf[grid]
	end

	local seen, total, set = {}, 0, {}
	local W, H = grid.gridWidth or 0, grid.gridHeight or 0

	local function look(x, y)
		local tile = grid.tiles[grid:getTileIndex(x, y)]
		local id = tile and tonumber(tile.id)

		if id then
			seen[id] = (seen[id] or 0) + 1
			total = total + 1
		end
	end

	for x = 1, W do
		look(x, 1)
		look(x, H)
	end

	for y = 2, H - 1 do
		look(1, y)
		look(W, y)
	end

	for id, n in pairs(seen) do
		if id ~= 0 and n >= total * 0.2 then
			set[id] = true
		end
	end

	outsideOf[grid] = set

	return set
end

local function onFloor(grid, x, y)
	local ok, inside = pcall(function()
		local gx, gy = grid:worldToGrid(x, y)

		if grid:outOfBounds(gx, gy) then
			return false
		end

		local tile = grid.tiles[grid:getTileIndex(gx, gy)]

		return tile ~= nil and tile.id ~= 0 and not outsideTiles(grid)[tonumber(tile.id)]
	end)

	return not ok or inside -- no grid answer: walls alone decide
end

-- Room to stand on a real floor tile (not the black void round the map, not inside a wall/prop). True without a world.
function pvp.rlStandable(x, y, r)
	local wo = game.worldObject
	local ph = wo and wo:getPhysics()

	if not ph then
		return true
	end

	local grid = wo.getFloorTileGrid and wo:getFloorTileGrid()

	return not solidAt(ph, x, y, (r or RADIUS) + 1) and (not grid or onFloor(grid, x, y))
end

-- mole: Blink + Mole (Tim 2026-11-14) also lands inside a wall where a mole may be (pvp.rlMoleOk); the third return
-- is true for such a spot.
function pvp.rlBlinkSpot(x0, y0, dx, dy, range, r, mole)
	local wo = game.worldObject
	local ph = wo and wo:getPhysics()

	if not ph then
		return nil
	end

	local grid = wo.getFloorTileGrid and wo:getFloorTileGrid()

	local function open(x, y)
		return not solidAt(ph, x, y, r + 1) and (not grid or onFloor(grid, x, y))
	end

	for d = range, 8, -8 do
		local x, y = x0 + dx * d, y0 + dy * d

		if open(x, y) then
			return x, y, false
		end

		-- ponytail: each check may rebuild Mole's map round a new spot (a few ms); cache per spot if blinks hitch
		if mole and pvp.rlMoleOk and pvp.rlMoleOk(x, y) then
			return x, y, true
		end

		for rr = 8, 40, 8 do
			for k = 0, 7 do
				local a = k * math.pi / 4
				local sx, sy = x + math.cos(a) * rr, y + math.sin(a) * rr

				if open(sx, sy) then
					return sx, sy, false
				end
			end
		end
	end
end

-- Pushes on this screen's player (knockback, recoil, Implode / Explode): extra velocity on top of the walk for a
-- moment. A throw (slam) that a wall stops short hurts, credited to whoever threw.
pvp.rlPulled = pvp.rlPulled or {}

local function selfHit(c, me, dmg, by, wid)
	local hits = c.net.hits
	local was, oldWid = hits and hits.applying, pvp.hitWid

	-- As a networked hit (co-op only lets a copy hurt this player that way), so it counts for the thrower.
	if hits then
		hits.applying = true
	end

	pvp.hitWid = wid or "melee"
	pcall(me.takeDamage, me, dmg, actor.DAMAGE_TYPE.MELEE, by and c.players.api.actorFor(by) or nil)
	pvp.hitWid = oldWid

	if hits then
		hits.applying = was
	end
end

-- Mole (Tim 2026-11-18): prone keeps bullets off a Mole, so an enemy bullet hitting a wall within K.MOLE_HIT of this
-- screen's player in it hurts them, once per bullet.
K.MOLE_HIT = 12

function pvp.rlMoleBullet(b)
	local c = coop()
	local me = c and c.players[1]
	local w = type(b) == "table" and b.weapon
	local owner = w and w.owner

	if not (pvp.rlMole and me and up(me) and owner and owner ~= me and b.x and not b.rlMoleHit and pvp.phase == "live") then
		return
	end

	local dx, dy = b.x - me.x, b.y - me.y

	if dx * dx + dy * dy > (RADIUS * scaleOf(me) + K.MOLE_HIT) ^ 2 then
		return
	end

	local ok, dmg = pcall(b.getDamage, b)

	dmg = ok and tonumber(dmg) or tonumber(b.damage)

	if dmg and dmg > 0 then
		b.rlMoleHit = true
		selfHit(c, me, dmg, netOf(owner), w.getID and w:getID() or nil)
	end
end

-- Knockback is one velocity on top of the walk that slides off at KNOCK_DECAY: every push adds an impulse to it, so
-- hits the same way stack and opposite ones cancel. Moving into a wall fast enough slams: damage by the impact speed,
-- credited to whoever pushed last, as "knockback" (not melee). dur and slam are no longer used (old callers pass them).
pvp.rlKnock = pvp.rlKnock or { vx = 0, vy = 0 }

function pvp.rlPush(dx, dy, dist, dur, slam, by, quiet, w)
	local me = c_players1()

	if not (me and up(me)) or not (dist and dist > 0.5) or blocking(netOf(me)) then
		return
	end

	local kn = pvp.rlKnock

	kn.vx, kn.vy = kn.vx + dx * dist * KNOCK_DECAY, kn.vy + dy * dist * KNOCK_DECAY

	local v = math.sqrt(kn.vx * kn.vx + kn.vy * kn.vy)

	if v > KNOCK_MAXV then
		kn.vx, kn.vy = kn.vx * KNOCK_MAXV / v, kn.vy * KNOCK_MAXV / v
	end

	if by and by ~= netOf(me) then
		kn.by, kn.w = by, w or "knockback"
	end

	-- One dust effect a frame for everything that pushed this frame (a shotgun's pellets are one puff).
	if not quiet then
		local f = pvp.rlKnockFx or { x = 0, y = 0, s = 0 }

		f.x, f.y, f.s = f.x + dx * dist, f.y + dy * dist, f.s + dist
		pvp.rlKnockFx = f
	end
end

local function pushTick(c, me, t)
	local kn = pvp.rlKnock
	local lag = pvp.rlLag

	-- Hitlag: held still, the knockback (and its dust) waits until the freeze ends.
	if lag and t < lag.untilT and me and me.body and up(me) then
		me.body:setLinearVelocity(0, 0)
		pvp.rlPushing, pvp.rlKnockAt = true, t

		return
	end

	local f = pvp.rlKnockFx

	if f and me then
		pvp.rlKnockFx = nil

		local l = math.sqrt(f.x * f.x + f.y * f.y)

		if l > 0.5 then
			sendFx({ k = "kb", x = me.x, y = me.y, x2 = f.x / l, y2 = f.y / l, s = f.s })
		end
	end

	local dt = math.max(0, math.min(0.1, t - (pvp.rlKnockAt or t)))

	pvp.rlKnockAt = t

	if kn.vx == 0 and kn.vy == 0 and not pvp.rlPushing then
		return
	end

	if not (me and me.body and up(me)) then
		kn.vx, kn.vy, pvp.rlPushing = 0, 0, nil

		return
	end

	local v = math.sqrt(kn.vx * kn.vx + kn.vy * kn.vy)

	if v > 1 then
		-- Into a wall: the speed it hits with is what hurts, then it stops dead.
		local ux, uy = kn.vx / v, kn.vy / v
		local r = (me.fixture and me.fixture:getShape():getRadius()) or RADIUS
		local step = v * math.max(dt, 1 / 60) + 2

		if clearAhead(me.x, me.y, ux, uy, step + r) - r < step - 1 then
			local dmg = math.min(SLAM_MAXD, math.max(0, (v - SLAM_V) / SLAM_PER))

			if dmg >= 1 then
				-- Into a closed door: it bursts open and the slam hurts half as much (Tim 2026-11-07).
				local okD, door = pcall(bargeDoor, me, me.x + ux * (r + 4), me.y + uy * (r + 4))

				if okD and door then
					dmg = dmg * 0.5
				end

				selfHit(c, me, dmg, kn.by, "knockback")
				sendFx({ k = "slam", x = me.x, y = me.y, x2 = me.x + ux * r, y2 = me.y + uy * r, s = math.min(1, dmg / SLAM_MAXD + 0.2) })

				if pvp.rlFxLib and pvp.rlFxLib.shake then
					pvp.rlFxLib.shake(1 + 2 * math.min(1, dmg / SLAM_MAXD), 0.25)
				end
			end

			kn.vx, kn.vy, v = 0, 0, 0
		end
	end

	local decay = math.exp(-KNOCK_DECAY * dt)

	kn.vx, kn.vy = kn.vx * decay, kn.vy * decay

	if v * decay < 4 then
		kn.vx, kn.vy = 0, 0
	end

	-- On top of the walk velocity the player itself wants (xVel / yVel): the body's would keep last frame's push.
	local wx, wy = me:getVelocity()

	if pvp.rlLunge then
		wx, wy = me.body:getLinearVelocity() -- the lunge just set it
	end

	wx, wy = tonumber(wx) or 0, tonumber(wy) or 0

	if kn.vx ~= 0 or kn.vy ~= 0 then
		me.body:setLinearVelocity(wx + kn.vx, wy + kn.vy)
		pvp.rlPushing = true
	elseif pvp.rlPushing then
		pvp.rlPushing = nil
		me.body:setLinearVelocity(wx, wy)
	end
end

-- A push for player `to`: applied here when it's this screen's player, else sent to their screen.
local function sendPush(c, to, dx, dy, dist, dur, slam)
	local session = c.net.session

	if to == session.myId() then
		pvp.rlPush(dx, dy, dist, dur, slam, session.myId())
	elseif session.ready() then
		session.send({ t = "prlk", to = to, dx = dx, dy = dy, d = dist, du = dur, sl = slam and 1 or nil }, true)
	end
end

local function lookOf(me)
	local a = math.rad(me.getViewAngle and me:getViewAngle() or 0)

	return me.lookNormalX or math.cos(a), me.lookNormalY or math.sin(a)
end

-- Block cooldown as ROUNDS' Block.Cooldown(): (base + adds) x multipliers.
local function blockCooldown(n)
	local add = 0

	for _, id in ipairs({ "lunge", "implode", "explode", "frost", "echo", "combo", "thief", "breload", "field", "radar" }) do
		add = add + count(n, id)
	end

	return (K.BLOCK_CD + K.BLOCK_ADD * add) * 0.7 ^ (count(n, "blink") + count(n, "defender")) * glitchOf(n).cd + K.REWIND_CD * count(n, "rewind")
end

function pvp.rlBlockFrac(n)
	local c = coop()
	local next = pvp.rlBlockNext

	if not (c and next and n == c.net.session.myId()) then
		return nil
	end

	local cd = blockCooldown(n)

	return math.max(0, math.min(1, 1 - (next - now()) / cd))
end

-- Everyone else within reach of (x, y), in sight (not through walls, doors or tall objects). pulledToo: someone just
-- pulled in counts even if their copy here still lags behind. fn(p, netId, away x, away y, distance).
local function around(c, me, x, y, reach, pulledToo, fn)
	local t = now()

	for _, p in ipairs(c.players.api.all()) do
		local pn = netOf(p)
		local ox, oy = p.x - x, p.y - y
		local d = math.sqrt(ox * ox + oy * oy)
		local pulled = pulledToo and pn and t - (pvp.rlPulled[pn] or -10) < 0.5

		if p ~= me and pn and up(p) and (d <= reach or pulled) and not (d > 1 and sightBlocked(x, y, p.x, p.y)) then
			local dx, dy = lookOf(me)

			fn(p, pn, d > 1 and ox / d or dx, d > 1 and oy / d or dy, d)
		end
	end
end

local function chill(p, pn, amt, stack)
	sendFx({ k = stack and "chilla" or "chill", to = pn, x = p.x, y = p.y, s = amt })
end

-- The closest enemy in sight within Radar Shot's range.
local function radarTarget(c, me)
	local best, bestD

	for _, p in ipairs(c.players.api.all()) do
		if p ~= me and up(p) and p.x then
			local d = math.sqrt((p.x - me.x) ^ 2 + (p.y - me.y) ^ 2)

			if d < K.RADAR_RANGE and (not bestD or d < bestD) and not sightBlocked(me.x, me.y, p.x, p.y) then
				best, bestD = p, d
			end
		end
	end

	return best
end

-- A free shot (ROUNDS' RadarShot): no ammo, same pellets on every screen. The first getBulletAngle of our own gun takes
-- the next shot number, so the seed is worked out for that number.
local function radarShot(c, me, n)
	local w = rogueOf(me)
	local best = radarTarget(c, me)

	if not (w and best) then
		return
	end

	local x, y = w:getShootPosition()
	local a = math.deg(math.atan2(best.y - y, best.x - x))
	local k = (pvp.rlShotK or 0) + 1
	local h, va, sp, np = me:getWeaponBulletHeight(), w:getAimAngle(), w:getBulletSpeed(), w.shots or 1
	local dm = count(n, "burst") > 0 and K.RADAR_BURST or nil

	pvp.rlSpawnShot(w, shotSeed(n, k), a, x, y, h, va, sp, np, 0, nil, dm)
	pvp.rlShotK = k
	sendFx({ k = "radarhit", x = best.x, y = best.y, x2 = me.x, y2 = me.y })

	if c.net.session.ready() then
		c.net.session.send({ t = "prls", k = k, a = a, x = x, y = y, h = h, va = va, sp = sp, np = np, dm = dm }, true)
	end

	pcall(G.sound.playWorld, G.sound, w.fireSound, me, x, y)
end

local function level(n, id, m)
	return 1 + (count(n, id) - 1) * m
end

-- One step of a block, aimed where this player looks now. x, y: where it goes off, for Empower's shot (else on them).
local function blockStep(c, me, n, k, kind, x, y)
	local dx, dy = lookOf(me)
	local echo = kind == "echo" and 1 or nil
	local ax, ay = x or me.x, y or me.y
	local away = math.sqrt((ax - me.x) ^ 2 + (ay - me.y) ^ 2)

	-- Empower: Lunge and Blink go toward where the shot landed.
	if x and away > 1 then
		dx, dy = (ax - me.x) / away, (ay - me.y) / away
	end

	if k == "window" then
		sendFx({ k = "block", x = me.x, y = me.y, e = echo })
	elseif k == "dash" then
		pvp.rlLunge = { untilT = now() + LUNGE_TIME, dx = dx, dy = dy }
		sendFx({ k = "dash", x = me.x, y = me.y, x2 = dx, y2 = dy, e = echo })
	elseif k == "blink" then
		local r = (me.fixture and me.fixture:getShape():getRadius()) or RADIUS
		local mole = count(n, "mole") > 0
		local bx, by, inWall = pvp.rlBlinkSpot(me.x, me.y, dx, dy, x and away or BLINK_RANGE * count(n, "blink"), r, mole)

		if bx and (bx - me.x) ^ 2 + (by - me.y) ^ 2 > 64 then
			local x0, y0 = me.x, me.y

			if pvp.rlLunge then
				pvp.rlLunge.px = nil
			end

			me:setPos(bx, by)
			sendFx({ k = "blink", x = x0, y = y0, x2 = me.x, y2 = me.y, e = echo })

			-- Blink + Mole: into a wall, down and in it at once; out of one, up at once.
			if inWall then
				pvp.rlMoleInto(me, bx, by)
			elseif pvp.rlMole then
				pvp.rlMoleOut(me)
			end
		end
	elseif k == "implode" then
		sendFx({ k = "implode", x = ax, y = ay, s = K.IMPLODE_RADIUS * level(n, "implode", K.IMPLODE_LEVEL), e = echo })
	elseif k == "pull" then
		local t = now()

		around(c, me, ax, ay, K.IMPLODE_RADIUS * level(n, "implode", K.IMPLODE_LEVEL), false, function(p, pn, ux, uy, d)
			pvp.rlPulled[pn] = t
			sendPush(c, pn, -ux, -uy, math.max(0, d - PULL_GAP), PULL_TIME)
			chill(p, pn, K.BLOCK_SLOW)
		end)
	elseif k == "explode" then
		local m = level(n, "explode", K.EXPLODE_LEVEL)
		local reach = K.EXPLODE_RADIUS * m

		around(c, me, ax, ay, reach, true, function(p, pn, ux, uy)
			sendPush(c, pn, ux, uy, PUSH_DIST * m, PUSH_TIME, true)
			chill(p, pn, K.BLOCK_SLOW)
		end)

		sendFx({ k = "shock", x = ax, y = ay, s = reach, e = echo })
	elseif k == "frost" then
		local m = level(n, "frost", K.FROST_LEVEL)
		local reach = K.FROST_RADIUS * m

		around(c, me, ax, ay, reach, false, function(p, pn)
			chill(p, pn, K.FROST_SLOW * m, true)
		end)

		sendFx({ k = "frost", x = ax, y = ay, s = reach, e = echo })
	elseif k == "breload" then
		local g = rogueOf(me)

		if g then
			if g:isReloading() then
				pcall(g.finishReload, g)
			end

			g:maxOutAmmo()

			if me.hudFrame and me.hudFrame.onReloaded then
				pcall(me.hudFrame.onReloaded, me.hudFrame, g)
			end

			sendFx({ k = "breload", x = me.x, y = me.y })
		end
	elseif k == "field" then
		sendFx({ k = "healfield", x = ax, y = ay, s = level(n, "field", K.FIELD_LEVEL) })
	elseif k == "radar" then
		local tg = radarTarget(c, me)

		sendFx({ k = "radar", x = me.x, y = me.y, s = K.RADAR_RANGE, to = tg and netOf(tg) or nil })
	elseif k == "radarshot" then
		radarShot(c, me, n)
	elseif k == "rewind" then
		pvp.rlRewindTo(c, me, n)
	elseif k == "combo" then
		pvp.rlEmpowerNext = true
		sendFx({ k = "combo", s = 1, x = me.x, y = me.y })
	end
end

-- One block in ROUNDS' order (Block.IDoBlock): the window and Lunge at once, then Implode, which holds everything else
-- back BLOCK_STEP and opens the window again when that's over; then Block Reload and Blink, then the rest. So Implode
-- pulls people in and Explode throws them out from where you land. Echo repeats it all (kind "echo") and Lunge's end
-- blocks once more (kind "charge", no new lunge); neither starts another cooldown. Empower's shot landing (kind
-- "empower", x, y) sets the cards off there, without a window on the player.
local function queueBlock(n, t, kind, steps, x, y)
	local function add(at, k)
		steps[#steps + 1] = { at = at, k = k, kind = kind, seq = #steps, x = x, y = y }
	end

	if kind ~= "empower" then
		add(t, "window")
	end

	if count(n, "lunge") > 0 and kind ~= "charge" then
		add(t, "dash")
	end

	local after = t

	if count(n, "implode") > 0 then
		add(t, "implode")
		add(t + K.IMPLODE_PULL, "pull")
		after = t + K.BLOCK_STEP

		if kind ~= "empower" then
			add(after, "window")
		end
	end

	for _, k in ipairs({ "breload", "blink", "explode", "frost", "field", "radar" }) do
		if count(n, k) > 0 then
			add(after, k)
		end
	end

	-- Radar Shot, after its wait: a shot per card, or a burst each with Burst cards (whatever the fire mode).
	local me = coop().players[1]
	local shots = count(n, "radar") * (count(n, "burst") > 0 and me and burstSize(me) or 1)

	for i = 1, shots do
		add(after + K.RADAR_WAIT + (i - 1) * K.RADAR_GAP, "radarshot")
	end

	if not kind then
		if count(n, "combo") > 0 then
			add(after, "combo")
		end

		for i = 1, count(n, "echo") do
			queueBlock(n, t + i * K.BLOCK_STEP, "echo", steps)
		end

		-- Rewind: after everything else this block (and its echoes) does.
		if count(n, "rewind") > 0 then
			local last = t

			for _, s in ipairs(steps) do
				last = math.max(last, s.at)
			end

			add(last + 0.05, "rewind")
		end
	end

	table.sort(steps, function(a, b)
		if a.at ~= b.at then
			return a.at < b.at
		end

		return a.seq < b.seq
	end)

	return steps
end

-- Empower's shot landed (only the shooter's screen calls this).
function pvp.rlEmpowerLand(x, y)
	local c = coop()

	if c and x then
		pvp.rlChain = queueBlock(c.net.session.myId(), now(), "empower", pvp.rlChain or {}, x, y)
	end
end

-- Right click, this screen's player: a block unless it's still recharging.
function pvp.rlTryBlock()
	local c = coop()
	local me = c and c.players[1]
	local t = now()

	if not (on() and me and up(me) and pvp.phase == "live") or (pvp.rlBlockNext and t < pvp.rlBlockNext) then
		return false
	end

	local n = c.net.session.myId()

	pvp.rlBlockNext = t + blockCooldown(n)
	pvp.rlChain = queueBlock(n, t, nil, pvp.rlChain or {})

	-- Glitched Block: now and then the whole block goes off again (as Echo's repeat, no new cooldown).
	if math.random() < glitchOf(n).twice then
		queueBlock(n, t + K.GLITCH_TWICE, "echo", pvp.rlChain)
	end

	return true
end

-- The axes this player is walking along but not getting anywhere on: { ux, uy, speed }. Per axis: pressing W+D into a
-- corner still slides along it, and a single diagonal check missed the gap straight ahead.
function pvp.rlPushAxes(me, t)
	local wx, wy = me:getVelocity()

	wx, wy = tonumber(wx) or 0, tonumber(wy) or 0

	-- Over a tenth of a second: frame to frame a body pressed against a wall jitters enough to look like it's moving.
	local snap = pvp.rlPushSnap

	if not snap or snap.me ~= me or t - snap.t > 0.5 then
		pvp.rlPushSnap = { me = me, t = t, x = me.x, y = me.y, list = {} }

		return pvp.rlPushSnap.list, wx, wy
	end

	if t - snap.t >= 0.1 then
		local dt, list = t - snap.t, {}

		if math.abs(wx) >= 3 and math.abs(me.x - snap.x) / dt < math.abs(wx) * 0.25 then
			list[#list + 1] = { wx > 0 and 1 or -1, 0, math.abs(wx) }
		end

		if math.abs(wy) >= 3 and math.abs(me.y - snap.y) / dt < math.abs(wy) * 0.25 then
			list[#list + 1] = { 0, wy > 0 and 1 or -1, math.abs(wy) }
		end

		snap.t, snap.x, snap.y, snap.list = t, me.x, me.y, list
	end

	return snap.list, wx, wy
end

-- Can a body of radius r get big + r + 20 units along (ux, uy) from (x, y)? A small search over a grid in front of it,
-- forward and sideways up to `big`. Measured against a 2-unit search over real PVP Tiles geometry (2026-11-08): 1060 of
-- 1079 right and never a wrong yes for the big body; a straight ray got 606, measuring the gap's width 865.
function pvp.rlCanPass(ph, x, y, ux, uy, r, big)
	local need = big + r + 20
	local step = math.max(3, r / 2)
	local px, py = -uy, ux
	local seen, q, head = { ["0,0"] = true }, { { 0, 0 } }, 1

	while q[head] and head < 300 do
		local c = q[head]

		head = head + 1

		if c[1] >= need then
			return true
		end

		for _, o in ipairs({ { step, 0 }, { 0, step }, { 0, -step } }) do
			local a, b = c[1] + o[1], c[2] + o[2]
			local key = a .. "," .. b

			if not seen[key] and math.abs(b) <= big then
				seen[key] = true

				if not solidAt(ph, x + ux * a + px * b, y + uy * a + py * b, r) then
					q[#q + 1] = { a, b }
				end
			end
		end
	end

	return false
end

-- Too big for a gap: this screen's player, walking at one a smaller body can get through, gets that body and a slower
-- walk until there's room for their full size again. Predicted, so no waiting to get stuck: full size is blocked just
-- ahead, the small search says the smaller body passes. A flat wall or a closed door fails the search. Each axis on its
-- own, so W+D at a corner works. The owner's screen decides: collisions with the map are theirs.
local function squeezeTick(me, t, dt)
	if not me then
		return
	end

	local big = RADIUS * scaleOf(me)
	local target = sizeOf(netOf(me)) < 1 and K.SQUEEZE_SMALL or RADIUS
	local ph = game.worldObject and game.worldObject:getPhysics()
	local x0, y0 = pvp.rlSqueezeX, pvp.rlSqueezeY

	pvp.rlSqueezeX, pvp.rlSqueezeY = me.x, me.y

	local function set(on)
		if (me.rlSqueezed or false) ~= on then
			me.rlSqueezed = on or nil
			me.rlSqueezeR = on and target or nil
			me.rlSqueezeK = on and 0.4 or nil
			pvp.rlSqueezeAt = nil
			-- Everyone's copy of this body has to fit too: at full size it jammed in the gap and jumped around.
			sendFx({ k = "squeeze", s = on and 1 or 0, x = me.x, y = me.y, x2 = target })

			if me.updateMoveSpeed then
				pcall(me.updateMoveSpeed, me)
			end
		end
	end

	if big <= target + 0.5 or not (ph and me.x and up(me)) then
		set(false)

		return
	end

	local wx, wy = me:getVelocity()

	wx, wy = tonumber(wx) or 0, tonumber(wy) or 0

	local function aheadBlocked()
		return (math.abs(wx) >= 3 and solidAt(ph, me.x + (wx > 0 and 14 or -14), me.y, big))
			or (math.abs(wy) >= 3 and solidAt(ph, me.x, me.y + (wy > 0 and 14 or -14), big))
	end

	if me.rlSqueezed then
		if not solidAt(ph, me.x, me.y, big) and not aheadBlocked() then
			set(false)

			return
		end

		-- How tight: the gap's width here and just ahead against the body. Barely too big SQUEEZE_MAX, down to SQUEEZE_MIN
		-- when only the smallest body fits.
		if math.abs(wx) + math.abs(wy) > 1 then
			local ux, uy = 0, 0

			if math.abs(wx) >= math.abs(wy) then
				ux = wx > 0 and 1 or -1
			else
				uy = wy > 0 and 1 or -1
			end

			local half = big

			for _, o in ipairs({ 0, big }) do
				local x, y = me.x + ux * o, me.y + uy * o

				half = math.min(half, (clearAhead(x, y, -uy, ux, big + 2) + clearAhead(x, y, uy, -ux, big + 2)) / 2)
			end

			local tight = math.max(0, math.min(1, (big - half) / (big - target)))
			local k = K.SQUEEZE_MAX - (K.SQUEEZE_MAX - K.SQUEEZE_MIN) * tight

			if math.abs(k - (me.rlSqueezeK or 0)) > 0.02 then
				me.rlSqueezeK = k

				if me.updateMoveSpeed then
					pcall(me.updateMoveSpeed, me)
				end
			end
		end

		return
	end

	-- Ten times a second, only while walking: the search is the costly part.
	if t - (pvp.rlSqueezeAt or 0) < 0.1 then
		return
	end

	pvp.rlSqueezeAt = t

	for _, a in ipairs({ { wx > 0 and 1 or -1, 0, math.abs(wx) }, { 0, wy > 0 and 1 or -1, math.abs(wy) } }) do
		if a[3] >= 3 and solidAt(ph, me.x + a[1] * 14, me.y + a[2] * 14, big) and pvp.rlCanPass(ph, me.x, me.y, a[1], a[2], target - 1, big) then
			set(true)

			return
		end
	end
end

-- Mole's map round a spot, in MOLE.CELL cells: open floor, and wall within MOLE_REACH of open floor (where a mole may
-- be). Tim 2026-11-13: crawl anywhere 4 walls from any open floor, out into whatever room is on the other side. Built
-- MOLE.VIEW cells each way (plus the reach, so edge cells see their floor), again once the player is 32 off its middle.
-- Cell edges on multiples of 8, so a 16-unit wall is exactly 2 cells.
local MOLE = { CELL = 8, VIEW = 16, EDGES = { { -1, 0 }, { 1, 0 }, { 0, -1 }, { 0, 1 } } }

-- Wall (or crate) at this exact point. queryBoundingBox alone sees Box2D's padded boxes, a few units fatter than
-- the wall: the preview came out thicker than the walls and DRILL drilled ~6 units past them.
function MOLE.solid(ph, x, y)
	local hit = false

	ph:queryBoundingBox(x - 0.5, y - 0.5, x + 0.5, y + 0.5, function(f)
		if blocksWalk(f) and f:testPoint(x, y) then
			hit = true

			return false
		end

		return true
	end)

	return hit
end

function MOLE.key(i, j)
	return (i + 512) * 1024 + j + 512
end

function MOLE.map(x, y)
	local wo = game.worldObject
	local ph = wo and wo:getPhysics()
	local m = pvp.rlMoleMap

	if not ph then
		return nil
	end

	if m and m.wo == wo and math.abs(x - m.x) < 32 and math.abs(y - m.y) < 32 then
		return m
	end

	local grid = wo.getFloorTileGrid and wo:getFloorTileGrid()
	local C, V, D = MOLE.CELL, MOLE.VIEW, math.floor(K.MOLE_REACH / MOLE.CELL)
	local open, wall = {}, {}

	m = { wo = wo, x = math.floor(x / C) * C + C / 2, y = math.floor(y / C) * C + C / 2, ok = {} }

	for i = -V - D, V + D do
		for j = -V - D, V + D do
			local px, py = m.x + i * C, m.y + j * C

			-- The void behind a wall counts as wall (Tim 2026-11-14: only 1 wall deep before, most walls have void
			-- behind them); MOLE_REACH from the floor still keeps you near the map.
			if not MOLE.solid(ph, px, py) and (not grid or onFloor(grid, px, py)) then
				open[MOLE.key(i, j)] = true
				m.ok[MOLE.key(i, j)] = true
			else
				wall[MOLE.key(i, j)] = true
			end
		end
	end

	for i = -V, V do
		for j = -V, V do
			if wall[MOLE.key(i, j)] then
				for a = -D, D do
					for b = -D, D do
						if a * a + b * b <= D * D and open[MOLE.key(i + a, j + b)] then
							m.ok[MOLE.key(i, j)] = "wall"

							break
						end
					end

					if m.ok[MOLE.key(i, j)] then
						break
					end
				end
			end
		end
	end

	pvp.rlMoleMap = m

	return m
end

-- May a mole's middle be here: open floor, or wall close enough to some.
function MOLE.ok(x, y)
	local m = MOLE.map(x, y)

	if not m then
		return false
	end

	return m.ok[MOLE.key(math.floor((x - m.x) / MOLE.CELL + 0.5), math.floor((y - m.y) / MOLE.CELL + 0.5))] ~= nil
end

pvp.rlMoleOk = MOLE.ok

-- DRILL with Mole's wall test: how much wall from (x, y) along (dx, dy) before open floor, 1-unit steps; nil when
-- there's still wall after `max`. Tim 2026-11-13: a drill should know before it starts whether it gets through.
-- Exact shapes (MOLE.solid).
function MOLE.through(x, y, dx, dy, max)
	local ph = game.worldObject and game.worldObject:getPhysics()

	if not ph then
		return nil
	end

	for d = 1, max do
		if not MOLE.solid(ph, x + dx * d, y + dy * d) then
			return d
		end
	end

	return nil
end

pvp.rlDrillThrough = MOLE.through

-- Where a mole can go, on this screen, while prone with the card: its outline in scattered dirt dots, faded
-- to nothing at 75% of the map's reach (Tim 2026-11-14).
MOLE.view = pvp.rlMoleView or {}
pvp.rlMoleView = MOLE.view

function MOLE.view:draw()
	local c = coop()
	local me = c and c.players[1]

	-- A hot reload can leave an older copy registered: only the current one draws.
	if self ~= pvp.rlMoleView or not (me and me.x and on() and pvp.rlMoleShow) then
		return
	end

	local m = MOLE.map(me.x, me.y)

	if not m then
		return
	end

	local g = G.love.graphics
	local C, V = MOLE.CELL, MOLE.VIEW
	local a = pvp.rlMole and 0.9 or 0.6
	local fadeAt = 0.75 * V * C -- gone well inside the map's edge: its square corners don't show

	g.push("all")
	g.setShader()
	g.setBlendMode("alpha")

	for i = -V, V do
		for j = -V, V do
			if m.ok[MOLE.key(i, j)] == "wall" then
				local x, y = m.x + i * C, m.y + j * C
				local fade = 1 - math.sqrt((x - me.x) ^ 2 + (y - me.y) ^ 2) / fadeAt

				if fade > 0 then
					-- The outline in dirt dots: 2 along each edge where the next cell isn't reachable wall (the wall's
					-- face, or the end of the reach), each nudged a little along and across it by a hash of the spot
					-- (the same every frame, so they sit still), a few shades.
					local cx, cy = math.floor(x / C), math.floor(y / C)
					local col = a * math.min(1, fade * 1.5)

					for side, e in ipairs(MOLE.EDGES) do
						if m.ok[MOLE.key(i + e[1], j + e[2])] ~= "wall" then
							for d = 0, 1 do
								local hsh = math.sin(cx * 12.9898 + cy * 78.233 + side * 7.31 + d * 37.719) * 43758.5453
								local r1 = hsh - math.floor(hsh)
								local h2 = r1 * 91.17 + d * 13.3
								local r2 = h2 - math.floor(h2)
								local along = (d + 0.15 + 0.7 * r1) / 2 * C - C / 2 -- spread over the edge's half
								local across = (r2 - 0.5) * 3 -- up to 1.5 either side of the edge
								local px = x + e[1] * (C / 2 + across) + e[2] * along
								local py = y + e[2] * (C / 2 + across) + e[1] * along
								local shade = 0.75 + 0.25 * r2

								g.setColorRaw(0.95 * shade, 0.68 * shade, 0.3 * shade, col)
								g.rectangle("fill", px - 0.75, py - 0.75, 1.5, 1.5)
							end
						end
					end
				end
			end
		end
	end

	g.pop()
end

-- Blink + Mole: straight into the mole state at (x, y), prone with no going-down animation; and straight out, standing.
function pvp.rlMoleInto(me, x, y)
	if not prone(me) then
		local st = me:getStateObject("player_prone_enter")

		pcall(me.setState, me, st)
		pcall(st.onDurationOver, st)
	end

	pvp.rlMole = { x = x, y = y, px = x, py = y }
	me.rlMoleOn = true
	sendFx({ k = "mole", x = x, y = y })
end

function pvp.rlMoleOut(me)
	pvp.rlMole, me.rlMoleOn = nil, nil
	sendFx({ k = "moleend", x = me.x, y = me.y })

	if prone(me) then
		pcall(me.setState, me, me:getStateObject("player_prone_exit"))
		pcall(me.returnToNormal, me)
	end
end

-- Mole: this screen's player, prone and pushing at a wall, goes into it: no collisions, you steer yourself slowly, any
-- way you press, anywhere moleOk says (never out into the void). Reaching open floor, either side, ends it. You can't
-- stand up inside (attemptProne). True while in the wall.
local function moleTick(c, me, t, dt)
	local m = pvp.rlMole
	local ph = game.worldObject and game.worldObject:getPhysics()
	local rr = G.priorityRenderer

	pvp.rlMoleShow = (m or (prone(me) and count(c.net.session.myId(), "mole") > 0)) and up(me) and pvp.phase == "live" or nil

	-- The renderer list is rebuilt with each level: join it again whenever it isn't there.
	if pvp.rlMoleShow and rr and rr.activeRenderMap and not rr.activeRenderMap[MOLE.view] and G.outlineShader then
		rr:add(MOLE.view, G.outlineShader.RENDER_PRIORITY + 0.1)
	end

	local function done()
		pvp.rlMole, me.rlMoleOn = nil, nil
		sendFx({ k = "moleend", x = me.x, y = me.y })
	end

	if m then
		if not up(me) or pvp.phase ~= "live" or not ph or count(c.net.session.myId(), "mole") <= 0 then
			done()

			return false
		end

		local r = RADIUS * scaleOf(me)
		local wx, wy = me:getVelocity()

		wx, wy = tonumber(wx) or 0, tonumber(wy) or 0

		local want = math.sqrt(wx * wx + wy * wy)
		local x, y = m.px, m.py

		if want > 1 then
			local step = K.MOLE_CRAWL * K.MOLE_SPEED * 2 ^ (count(c.net.session.myId(), "mole") - 1) * dt
			local nx, ny = x + wx / want * step, y + wy / want * step
			if MOLE.ok(nx, ny) then
				x, y = nx, ny
			end
		end

		m.px, m.py = x, y
		me:setPos(x, y)

		if me.body then
			me.body:setLinearVelocity(0, 0)
		end

		-- Out once the body has room on real floor (not in the void behind a wall).
		if pvp.rlStandable(x, y, r - 2) then
			done()

			return false
		end

		return true
	end

	local cards = count(c.net.session.myId(), "mole")
	local x0, y0 = pvp.rlMoleX, pvp.rlMoleY

	pvp.rlMoleX, pvp.rlMoleY = me.x, me.y

	if cards <= 0 or not up(me) or not prone(me) or not me.x or not ph then
		return false
	end

	-- In at once (Tim 2026-11-14: the 0.25 s push made slides and dashes bounce off): moving at a wall, along the
	-- movement and each axis of it, looking further ahead the faster you go so a dive or a dash can't skip past.
	local wx, wy = me:getVelocity()

	wx, wy = tonumber(wx) or 0, tonumber(wy) or 0

	local v = math.sqrt(wx * wx + wy * wy)

	if v < 3 then
		return false
	end

	local r = (me.fixture and me.fixture:getShape():getRadius()) or RADIUS
	local len = r + 8 + v * math.max(dt or 0, 1 / 60)
	local dirs = { { wx / v, wy / v } }

	if math.abs(wx) >= 3 then
		dirs[#dirs + 1] = { wx > 0 and 1 or -1, 0 }
	end

	if math.abs(wy) >= 3 then
		dirs[#dirs + 1] = { 0, wy > 0 and 1 or -1 }
	end

	for _, a in ipairs(dirs) do
		local hit = clearAhead(me.x, me.y, a[1], a[2], len)

		-- Onto the wall's face (it may be a dash away): out in the open the mole would end next frame.
		local sx, sy = me.x + a[1] * (hit + 1), me.y + a[2] * (hit + 1)

		if hit < len - 0.01 and MOLE.ok(sx, sy) then
			pvp.rlMole = { x = sx, y = sy, px = sx, py = sy }
			me.rlMoleOn = true
			me:setPos(sx, sy)
			sendFx({ k = "mole", x = sx, y = sy })

			return true
		end
	end

	return false
end

-- Fake Corpse: this screen's player crossing FAKE_AT. Health keeps being what it is; everyone else's bar lies a while.
local function fakeTick(c, me, t)
	local n = c.net.session.myId()

	if pvp.rlFakeHpUntil and t >= pvp.rlFakeHpUntil then
		pvp.rlFakeHpUntil = nil
		c.net.players.sendHP()
	end

	local cards = count(n, "fake")
	local max = me and me.maxHealth or 100
	local above = me and (me.health or 0) >= K.FAKE_AT * max
	local was = pvp.rlFakeWas

	pvp.rlFakeWas = above

	if cards <= 0 or not (me and up(me)) or pvp.phase ~= "live" or above or not was or (pvp.rlFakeUsed or 0) >= cards then
		return
	end

	pvp.rlFakeUsed = (pvp.rlFakeUsed or 0) + 1
	pvp.rlFakeUntil = t + K.FAKE_SAFE + K.FAKE_SAFE_MORE * (cards - 1)
	pvp.rlFakeHpUntil = t + K.FAKE_HP

	local _, _, _ = pcall(function()
		local w = me.weapon

		if w and w.isReloading and w:isReloading() and w.cancelReload then
			w:cancelReload()
		end
	end)

	local a = math.rad(me.getAngleRotation and me:getAngleRotation() or 0)
	local deaths = G.playerActor and G.playerActor.deathAnimations or {}

	-- One of the deaths the game plays for a player, the same on every screen.
	sendFx({ k = "fakecorpse", x = me.x, y = me.y, x2 = a, s = sizeOf(n), to = math.random(1, math.max(1, #deaths)) })

	if count(n, "lightsout") > 0 then
		sendFx({ k = "lights5", x = me.x, y = me.y })
	end

	if not prone(me) and pvp.rlForceProne then
		pvp.rlForceProne(me)
	end

	-- Off the body, or the next bullet at it finds you: the open direction farthest from the nearest enemy, in sight of
	-- the corpse so never through a wall.
	local foe, foeD

	for _, p in ipairs(c.players.api.all()) do
		if p ~= me and up(p) and p.x then
			local d = (p.x - me.x) ^ 2 + (p.y - me.y) ^ 2

			if not foeD or d < foeD then
				foe, foeD = p, d
			end
		end
	end

	local bestX, bestY, bestScore

	for j = 0, 7 do
		local ang = j * math.pi / 4
		local jump = K.FAKE_JUMP + K.FAKE_JUMP_MORE * (cards - 1)
		local x, y = me.x + math.cos(ang) * jump, me.y + math.sin(ang) * jump
		local score = foe and (x - foe.x) ^ 2 + (y - foe.y) ^ 2 or 0

		if (not bestScore or score > bestScore) and pvp.rlStandable(x, y, RADIUS * sizeOf(n)) and not sightBlocked(me.x, me.y, x, y) then
			bestX, bestY, bestScore = x, y, score
		end
	end

	if bestX then
		me:setPos(bestX, bestY)
	end

	c.net.players.sendHP()
end

-- Slide: going prone at a sprint, a Lunge's distance along the way you were running. Nothing is hit.
local function slideTick(me, t)
	local s = pvp.rlSlide

	if not s then
		return
	end

	if not (me and me.body and up(me)) then
		pvp.rlSlide = nil
	elseif t < s.untilT then
		me.body:setLinearVelocity(s.dx * LUNGE_SPEED, s.dy * LUNGE_SPEED)
	else
		pvp.rlSlide = nil
		me.body:setLinearVelocity(0, 0)
	end
end

-- Top Loader's next bullet, and Body Swap's next mag: a reload that ended gives the swap back.
function pvp.rlGunTick(me)
	local w = me and rogueOf(me)

	if not w then
		return
	end

	local reloading = w.isReloading and w:isReloading()

	if pvp.rlWasReloading and not reloading then
		pvp.rlSwapReady = true
	end

	pvp.rlWasReloading = reloading

	if w.rlTopMore and not reloading then
		if (w.mag or 0) >= (w.magSize or 0) or countOf(me, "toploader") <= 0 then
			w.rlTopMore = nil
		elseif w.canReload and w:canReload() then
			pcall(w.reload, w)
		end
	end
end

-- Lights Out, every screen. One list of every working lamp, as the quadtree's shared list has to be emptied.
function pvp.rlLampList()
	local w = game.worldObject
	local out = {}
	local ok, list = pcall(function()
		return w:getAimableObjectQuadTree():query(0, 0, 99999, 99999)
	end)
	local seen = {}

	for _, o in ipairs(ok and list or {}) do
		if type(o) == "table" and not seen[o] and o.disable and o.enable and o.getEnabled and not o.broken and o.x then
			seen[o] = true
			out[#out + 1] = o
		end
	end

	if ok and type(list) == "table" then
		for i = #list, 1, -1 do
			list[i] = nil
		end
	end

	return out
end

-- The same lamps on every screen (by position), going out one by one over LIGHTS_TIME: near (x, y) first, with enough
-- randomness that it spreads rather than sweeps.
function pvp.rlLightsStart(x, y, t)
	local picked = {}

	for _, o in ipairs(pvp.rlLampList()) do
		local h = math.floor(o.x * 7 + o.y * 13)

		if h % 100 < K.LIGHTS_SHARE and o:getEnabled() and not (pvp.rlLightsOff or {})[o] then
			picked[#picked + 1] = { o = o, key = math.sqrt((o.x - x) ^ 2 + (o.y - y) ^ 2) * (0.5 + (h * 37 % 100) / 100) }
		end
	end

	table.sort(picked, function(a, b)
		return a.key < b.key
	end)

	-- A blackout starting again: lamps still waiting to come back stay out.
	local q = {}

	for _, e in ipairs(pvp.rlLightsQueue or {}) do
		if not e.on then
			q[#q + 1] = e
		end
	end

	pvp.rlLightsQueue = q

	for i, p in ipairs(picked) do
		pvp.rlLightsQueue[#pvp.rlLightsQueue + 1] = { o = p.o, at = t + K.LIGHTS_TIME * (i - 1) / math.max(1, #picked) }
	end
end

-- Nobody holds it any more: back on one by one over LIGHTS_TIME, nearest (x, y) first. No x: all at once (round reset).
function pvp.rlLightsEnd(x, y, t)
	if x then
		local list = {}

		for o in pairs(pvp.rlLightsOff or {}) do
			list[#list + 1] = { o = o, d = (o.x - x) ^ 2 + (o.y - y) ^ 2 }
		end

		table.sort(list, function(a, b)
			return a.d < b.d
		end)

		pvp.rlLightsQueue = {}

		for i, e in ipairs(list) do
			pvp.rlLightsQueue[i] = { o = e.o, on = true, at = t + K.LIGHTS_TIME * (i - 1) / math.max(1, #list) }
		end

		return
	end

	pvp.rlLightsQueue = {}

	for o in pairs(pvp.rlLightsOff or {}) do
		if not o.broken and not pvp.rlLampsOff[o] then
			pcall(o.enable, o)
		end
	end

	pvp.rlLightsOff = {}
end

-- The nearest few lights, for the rest of the round.
function pvp.rlLightsNear(x, y, t)
	local list = pvp.rlLampList()

	table.sort(list, function(a, b)
		return (a.x - x) ^ 2 + (a.y - y) ^ 2 < (b.x - x) ^ 2 + (b.y - y) ^ 2
	end)

	local left = K.LIGHTS_NEAR

	for _, o in ipairs(list) do
		if left <= 0 then
			break
		end

		if o:getEnabled() and pcall(o.disable, o) then
			left = left - 1
			pvp.rlLampsOff[o] = t + 3600
		end
	end
end

function pvp.rlLightsTick(c, me, t)
	local has = me and up(me) and pvp.phase == "live" and prone(me) and count(c.net.session.myId(), "lightsout") > 0

	if has and not pvp.rlLightsMine then
		pvp.rlLightsMine = true
		sendFx({ k = "lightsout", x = me.x, y = me.y })
	elseif has then
		pvp.rlLightsEndAt = nil
	elseif pvp.rlLightsMine then
		-- Died with the lights out: they stay out LIGHTS_DEAD more seconds (not past the round).
		if me and not up(me) and pvp.phase == "live" then
			pvp.rlLightsEndAt = pvp.rlLightsEndAt or t + K.LIGHTS_DEAD
		end

		if not pvp.rlLightsEndAt or t >= pvp.rlLightsEndAt or pvp.phase ~= "live" then
			pvp.rlLightsMine, pvp.rlLightsEndAt = nil, nil
			sendFx({ k = "lightsend", x = me and me.x or 0, y = me and me.y or 0 })
		end
	end

	local q = pvp.rlLightsQueue

	if q then
		pvp.rlLightsOff = pvp.rlLightsOff or {}

		while q[1] and t >= q[1].at do
			local e = table.remove(q, 1)

			if e.on then
				if pvp.rlLightsOff[e.o] and not e.o.broken and not pvp.rlLampsOff[e.o] then
					pcall(e.o.enable, e.o)
				end

				pvp.rlLightsOff[e.o] = nil
			elseif not e.o.broken and e.o:getEnabled() and pcall(e.o.disable, e.o) then
				pvp.rlLightsOff[e.o] = true
			end
		end
	end
end

-- Zone Magnet, host: every card pulls the zone's centre toward its holder, so equal pulls cancel out. Full speed while
-- the zone closes, ZONE_STILL of it while it waits or has closed (Tim 2026-11-18). It stays inside where the zone
-- started (or ZONE_ROOM from it, so a zone that hasn't shrunk yet can move). Joiners glide to the host's centre.
function pvp.rlZoneTick(c, t, dt)
	local z = pvp.zone

	if not (z and z.start and pvp.phase == "live" and not pvp.scored) then
		return
	end

	if not c.net.session.isHost() then
		if z.tx then
			local a = math.min(1, (dt or 0) * 10)

			z.x, z.y = z.x + (z.tx - z.x) * a, z.y + (z.ty - z.y) * a
		end

		return
	end

	local k = (t - z.start - z.wait) / z.dur
	local px, py = 0, 0

	for _, p in ipairs(c.players.api.all()) do
		local cards = countOf(p, "zonemagnet")

		if cards > 0 and up(p) and p.x then
			local dx, dy = p.x - z.x, p.y - z.y
			local d = math.sqrt(dx * dx + dy * dy)

			-- By how far out the holder is (Tim 2026-11-18): ZONE_PULL at the edge, slower toward the centre, up to
			-- ZONE_FAR times it outside.
			local f = math.min(K.ZONE_FAR, d / math.max(1, pvp.zoneRadius(t)))

			if d > 1 then
				px, py = px + dx / d * cards * f, py + dy / d * cards * f
			end
		end
	end

	if px == 0 and py == 0 then
		return
	end

	local speed = K.ZONE_PULL * ((k > 0 and k < 1) and 1 or K.ZONE_STILL) * dt

	z.x0, z.y0 = z.x0 or z.x, z.y0 or z.y
	z.x, z.y = z.x + px * speed, z.y + py * speed

	local ox, oy = z.x - z.x0, z.y - z.y0
	local away = math.sqrt(ox * ox + oy * oy)
	local room = math.max(K.ZONE_ROOM, z.r0 - pvp.zoneRadius(t))

	if away > room and away > 0 then
		z.x, z.y = z.x0 + ox / away * room, z.y0 + oy / away * room
	end

	if t - (pvp.rlZoneSent or 0) > 0.1 then
		pvp.rlZoneSent = t
		c.net.session.send({ t = "prlz", x = z.x, y = z.y }, true)
	end
end

-- Titan: 2.5% of max health a second per card, no cap (40 s from full). Below nothing, you die.
local function titanTick(c, me, t)
	local n = c.net.session.myId()
	local cards = count(n, "titan")
	local last = pvp.rlTitanAt or t

	if cards <= 0 or not (me and up(me)) or pvp.phase ~= "live" then
		pvp.rlTitanAt = nil

		return
	end

	if t - last < 0.125 then
		pvp.rlTitanAt = last

		return
	end

	pvp.rlTitanAt = t
	me.health = (me.health or 0) - (me.maxHealth or 100) * 0.025 * cards * (t - last)

	if me.health <= 0 then
		me.health = 0.01
		pcall(me.takeDamage, me, 1000, actor.DAMAGE_TYPE.LETHAL, nil)
	else
		events:fire(playerActor.EVENTS.HEALTH_CHANGED, me, me.health, 0)
		c.net.players.sendHP()
	end
end

-- Real max HP for this screen's player: 100 x the Health option x the health cards (Brawler's while it lasts). A change
-- keeps the share of the bar (Brawler: x3 health and back); before a round is live it's a full bar (a reset puts the
-- game's 105 back). Co-op's "hp" message carries max, so everyone's bars follow.
function pvp.rlMaxTick(c, me)
	if not (me and up(me)) then
		return
	end

	local want = 100 * (pvp.hp or 1) * healthOf(c.net.session.myId())
	local old = me.maxHealth or want

	-- The game's own max (Resilience skill: 105-120), put back when the match ends (a reset keeps maxHealth).
	pvp.rlBaseMax = pvp.rlBaseMax or old
	local hp = me.health or 0

	if pvp.phase ~= "live" then
		hp = want
	elseif math.abs(old - want) > 0.01 then
		hp = hp * want / math.max(1, old)
	end

	if math.abs(old - want) > 0.01 or math.abs((me.health or 0) - hp) > 0.01 then
		pcall(me.setMaxHealth, me, want)
		me.health = math.min(want, hp)
		events:fire(playerActor.EVENTS.HEALTH_CHANGED, me, me.health, 0)
		c.net.players.sendHP()
	end
end

-- Rewind (this screen's player): where you were, your health and mag, every 0.1 s for as far back as the cards reach.
function pvp.rlRewindTick(c, me, t)
	local cards = count(c.net.session.myId(), "rewind")
	local h = pvp.rlRewind

	if cards <= 0 or not (me and up(me) and me.x) or pvp.phase ~= "live" then
		pvp.rlRewind = nil

		return
	end

	if not h then
		h = {}
		pvp.rlRewind = h
	end

	if h[#h] and t - h[#h].t < 0.1 then
		return
	end

	local g = rogueOf(me)

	h[#h + 1] = { t = t, x = me.x, y = me.y, hp = me.health, mag = g and g.mag }

	while h[1] and t - h[1].t > K.REWIND_TIME * cards + 0.5 do
		table.remove(h, 1)
	end
end

-- The block's rewind: back to the newest moment at least REWIND_TIME x cards ago (or the oldest kept), in a glitch.
function pvp.rlRewindTo(c, me, n)
	local h = pvp.rlRewind
	local t = now()
	local back = K.REWIND_TIME * count(n, "rewind")
	local s

	for i = #(h or {}), 1, -1 do
		s = h[i]

		if t - h[i].t >= back then
			break
		end
	end

	if not (s and up(me)) then
		return
	end

	local x0, y0 = me.x, me.y

	if pvp.rlLunge then
		pvp.rlLunge.px = nil
	end

	if pvp.rlMole and pvp.rlMoleOut then
		pcall(pvp.rlMoleOut, me)
	end

	me:setPos(s.x, s.y)

	if me.body then
		me.body:setLinearVelocity(0, 0)
	end

	if s.hp and s.hp > 0 then
		me.health = math.min(me.maxHealth or 100, s.hp)
		events:fire(playerActor.EVENTS.HEALTH_CHANGED, me, me.health, 0)
		c.net.players.sendHP()
	end

	local g = rogueOf(me)

	if g and s.mag then
		if g:isReloading() then
			pcall(g.finishReload, g)
		end

		g.mag = s.mag

		if me.hudFrame and me.hudFrame.onReloaded then
			pcall(me.hudFrame.onReloaded, me.hudFrame, g)
		end
	end

	pvp.rlRewind = {}
	pvp.rlGlBurst = t -- this screen's ghosting
	sendFx({ k = "glitch", x = x0, y = y0, s = 0.6 })
	sendFx({ k = "blink", x = x0, y = y0, x2 = me.x, y2 = me.y })
end

-- Bombs and Healing Fields, on every screen: each screen only applies them to its own player.
local function areaTick(c, me, t)
	local n = c.net.session.myId()
	local alive = me and up(me) and pvp.phase == "live"
	local list = pvp.rlBombs or {}

	for i = #list, 1, -1 do
		local b = list[i]

		if t >= b.at then
			table.remove(list, i)

			local r = b.r
			local on = b.on and c.players.api.actorFor(b.on)

			-- Stuck on someone: it goes off wherever they are now.
			if on and on.x then
				b.x, b.y = on.x, on.y
			end

			localFx({ k = "bombx", x = b.x, y = b.y, s = r })
			pcall(pvp.rlBombLamps, b.x, b.y, r)

			if alive then
				local ox, oy = me.x - b.x, me.y - b.y
				local d = math.sqrt(ox * ox + oy * oy)
				local fall = 1 - math.max(0, d - RADIUS) / r

				-- A Mole is inside the wall that would block the blast.
				if fall > 0 and (pvp.rlMole or not sightBlocked(b.x, b.y, me.x, me.y)) then
					-- mode.hurt multiplies by the attacker's cards: the size already has them.
					selfHit(c, me, (b.d or K.BOMB_DAMAGE * b.s) * math.min(1, fall) / (b.by and b.by ~= n and outMult(b.by) or 1), b.by, "bomb")

					if d > 1 then
						pvp.rlPush(ox / d, oy / d, K.BOMB_PUSH * b.s * fall, nil, nil, b.by, nil, "bomb")
					end
				end
			end
		end
	end

	list = pvp.rlFields or {}

	for i = #list, 1, -1 do
		local f = list[i]

		if t >= f.at then
			table.remove(list, i)
			localFx({ k = "healburst", x = f.x, y = f.y, s = K.FIELD_RADIUS * f.s })

			if alive and (me.x - f.x) ^ 2 + (me.y - f.y) ^ 2 <= (K.FIELD_RADIUS * f.s) ^ 2 then
				me.health = math.min(me.maxHealth or 100, (me.health or 0) + math.min(K.FIELD_HEAL * (me.maxHealth or 100), K.FIELD_CAP) * f.s)
				events:fire(playerActor.EVENTS.HEALTH_CHANGED, me, me.health, 0)
				c.net.players.sendHP()
			end
		end
	end
end

-- This screen's player: runs the block's steps, the recharge cue and Lunge's charge.
local function blockTick(c, me, t)
	local n = c.net.session.myId()

	if pvp.rlBlockNext and t >= pvp.rlBlockNext then
		pvp.rlBlockNext = nil

		if me and up(me) then
			localFx({ k = "recharge", x = me.x, y = me.y, n = n })
		end
	end

	local ch = pvp.rlChain

	if ch then
		if not (me and up(me)) or pvp.phase ~= "live" then
			pvp.rlChain = nil
		else
			while ch[1] and t >= ch[1].at do
				local st = table.remove(ch, 1)

				c.log.guard("block " .. st.k, blockStep, c, me, n, st.k, st.kind, st.x, st.y)
			end

			if not ch[1] then
				pvp.rlChain = nil
			end
		end
	end

	local lg = pvp.rlLunge

	if lg and me and me.body then
		if t < lg.untilT then
			me.body:setLinearVelocity(lg.dx * LUNGE_SPEED, lg.dy * LUNGE_SPEED)
			pcall(bargeDoor, me, me.x + lg.dx * 20, me.y + lg.dy * 20)

			-- Body slam (Tim 2026-11-07): the first player the lunge runs into takes up to LUNGE_HIT by the speed you hit
			-- them at (the knockback rides on it), is thrown on, and the lunge stops.
			-- Speed = how far the body really moved since the last tick (a lunge into a wall or a crowd is slow).
			local speed = LUNGE_SPEED

			if lg.px and t > lg.pt then
				speed = math.sqrt((me.x - lg.px) ^ 2 + (me.y - lg.py) ^ 2) / (t - lg.pt)
			end

			lg.px, lg.py, lg.pt = me.x, me.y, t
			local mine = RADIUS * sizeOf(n)

			for _, p in ipairs(c.players.api.all()) do
				local pn = netOf(p)

				if p ~= me and pn and up(p) and p.x then
					local ox, oy = p.x - me.x, p.y - me.y
					local d = math.sqrt(ox * ox + oy * oy)

					if d <= mine + RADIUS * sizeOf(pn) + 6 and ox * lg.dx + oy * lg.dy > 0 then
						local f = math.min(1, speed / LUNGE_SPEED)

						pcall(p.takeDamage, p, LUNGE_HIT * f * count(n, "lunge"), actor.DAMAGE_TYPE.MELEE, me)
						sendPush(c, pn, lg.dx, lg.dy, LUNGE_THROW * f, PUSH_TIME, true)
						sendFx({ k = "clang", x = (me.x + p.x) / 2, y = (me.y + p.y) / 2 })
						pvp.rlLunge = nil
						me.body:setLinearVelocity(0, 0)
						pvp.rlChain = queueBlock(n, t, "charge", pvp.rlChain or {})

						break
					end
				end
			end
		else
			pvp.rlLunge = nil

			if up(me) then
				pvp.rlChain = queueBlock(n, t, "charge", pvp.rlChain or {})
			end
		end
	end

	pushTick(c, me, t)
	pcall(lampTick, t)
end

-- Glitches (this screen's player) --------------------------------------------------------------------------------
-- Glitch cards make the player misbehave now and then, more often the higher their glitchy share g:
--   primed: for up to GL_PRIMED s the next shot, click or reload glitches: the shot fires double or nothing, the
--     mouse jumps, reload drops you prone or (reloading behind cover) steps you out into an enemy's sight;
--   inverted controls for GL_INVERT s;
--   frozen for GL_FREEZE s while an enemy can see you;
--   a warp: a little hop standing still, a longer one ahead walking. Into a wall or off the floor is allowed, but
--     then it snaps back GL_BACK_MIN..GL_BACK_MAX s later (Tim 2026-11-13).
-- Each one shows GL_LEAD s ahead in the screen's pink / blue ghosting (drawGlitch), which fades GL_LEAD after.
K.GL_LEAD = 0.2
K.GL_PRIMED = 1.5
K.GL_PRIME_RATE = 0.6 -- a second, times g (25% glitchy: one every ~7 s)
K.GL_INVERT = 0.25
K.GL_INVERT_RATE = 0.2 -- 25%: one every ~20 s
K.GL_FREEZE = 0.4
K.GL_FREEZE_RATE = 0.27 -- a second in sight of an enemy; 25%: one every ~15 s in the open
K.GL_SEEN = 600 -- an enemy this close with a clear line: "in the open"
K.GL_JUMP = 40 -- mouse jump, screen pixels
K.GL_STEP = 40 -- stepping out of cover: at most this far
K.GL_SHOW = 0.35 -- others see the glitch on this player this long
K.GL_WARP_RATE = 0.3 -- 25%: one every ~13 s
K.GL_WARP_STILL = { 8, 18 } -- units, standing still (any direction)
K.GL_WARP_WALK = { 30, 75 } -- units, walking (the way you're going)
K.GL_BACK_MIN, K.GL_BACK_MAX = 0.01, 0.3

pvp.rlGl = pvp.rlGl or { wins = {} }

local function glReset()
	pvp.rlGl = { wins = {} }
	pvp.rlFreezeUntil, pvp.rlInvUntil, pvp.rlGlBurst = nil, nil, nil

	if pvp.rlMirrorOn and G.render then
		pvp.rlMirrorOn = nil
		pcall(G.render.unrequestFrameBufferMirror, G.render, pvp.rlMirrorTok)
	end
end

pvp.rlGlReset = glReset

-- An overlay window from a to b (real time); b moves to the moment the glitch really happens.
local function glWindow(a, b)
	local w = { a = a, b = b }

	table.insert(pvp.rlGl.wins, w)

	return w
end

-- A glitch went off now: the ghosting fades from here, and the others see this player glitch.
local function glFired(w)
	local t = now()
	local me = c_players1()

	if w then
		w.b = math.min(w.b, t)
	end

	if me then
		sendFx({ k = "glitch", x = me.x, y = me.y, s = K.GL_SHOW })
	end
end

-- The primed window, if it's open now: taken (one glitch per window).
local function glTake()
	local pr = pvp.rlGl.prime
	local t = now()

	if pr and t >= pr.w.a and t <= pr.w.b then
		pvp.rlGl.prime = nil

		return pr.w
	end
end

local function glEnemies(me, fn)
	local c = coop()

	for _, p in ipairs(c.players.api.all()) do
		if p ~= me and up(p) and p.x then
			local d = math.sqrt((p.x - me.x) ^ 2 + (p.y - me.y) ^ 2)

			if d <= K.GL_SEEN and fn(p, d) then
				return p
			end
		end
	end
end

local function exposed(me)
	return glEnemies(me, function(p)
		return not sightBlocked(me.x, me.y, p.x, p.y)
	end) ~= nil
end

-- Behind cover from an enemy that a short sidestep would show you to: { ux, uy, d } or nil.
local function stepOut(me)
	local spot

	glEnemies(me, function(p, d)
		if not sightBlocked(me.x, me.y, p.x, p.y) then
			return false
		end

		local ex, ey = (p.x - me.x) / d, (p.y - me.y) / d
		local r = RADIUS * scaleOf(me)

		for _, dist in ipairs({ 12, 24, K.GL_STEP }) do
			for _, side in ipairs({ 1, -1 }) do
				local ux, uy = -ey * side, ex * side
				local x, y = me.x + ux * dist, me.y + uy * dist

				if clearAhead(me.x, me.y, ux, uy, dist + r) >= dist + r and pvp.rlStandable(x, y, r) and not sightBlocked(x, y, p.x, p.y) then
					spot = { ux, uy, dist }

					return true
				end
			end
		end
	end)

	return spot
end

-- Own shot (pellet 1): how many times its bullets it really fires: 2, 0 or 1.
function pvp.rlGlitchShot()
	local w = on() and glTake()

	if not w then
		return 1
	end

	glFired(w)

	return math.random() < 0.6 and 2 or 0
end

-- Own click: the mouse may jump. Returns nothing; the click goes on.
function pvp.rlGlitchClick()
	local pr = pvp.rlGl.prime

	if not (on() and pr and now() >= pr.w.a and math.random() < 0.4) then
		return
	end

	local w = glTake()
	local ms = G.love.mouse
	local a = math.random() * 2 * math.pi
	local mx, my = ms.getPosition()

	pcall(ms.setPosition, mx + math.cos(a) * K.GL_JUMP, my + math.sin(a) * K.GL_JUMP)
	glFired(w)
end

-- Own reload key: true when the glitch took it (you went prone instead of reloading).
function pvp.rlGlitchReload(me)
	if not on() then
		return false
	end

	local w = glTake()

	if not w then
		return false
	end

	local sp = stepOut(me)

	if sp then
		pvp.rlPush(sp[1], sp[2], sp[3], nil, nil, nil, true)
		glFired(w)

		return false -- the reload still happens, out in the open
	end

	pcall(me.attemptProne, me)
	glFired(w)

	return true
end

local function glitchTick(c, me, t, dt)
	local gl = glitchOf(c.net.session.myId())
	local st = pvp.rlGl
	local g = gl.g

	for i = #st.wins, 1, -1 do
		if t > st.wins[i].b + K.GL_LEAD then
			table.remove(st.wins, i)
		end
	end

	if st.prime and t > st.prime.w.b then
		st.prime = nil
	end

	local back = st.warp and st.warp.back

	-- A warp into a wall goes back when it's time, or at once if this player can't glitch any more.
	if back and (t >= back.at or g <= 0 or not (me and up(me)) or pvp.phase ~= "live") then
		st.warp = nil

		if me and up(me) then
			me:setPos(back.x, back.y)

			if me.body then
				me.body:setLinearVelocity(0, 0)
			end
		end
	end

	if g <= 0 or not (me and up(me)) or pvp.phase ~= "live" then
		st.prime, st.inv, st.frz, st.warp = nil, nil, nil, nil

		return
	end

	dt = math.min(0.1, dt)

	if not st.prime and math.random() < dt * g * K.GL_PRIME_RATE then
		st.prime = { w = glWindow(t + K.GL_LEAD, t + K.GL_LEAD + K.GL_PRIMED) }
	end

	-- Reloading behind cover while primed: out you step.
	local rg = rogueOf(me)

	if st.prime and t >= st.prime.w.a and rg and rg.isReloading and rg:isReloading() then
		local sp = stepOut(me)

		if sp then
			pvp.rlPush(sp[1], sp[2], sp[3], nil, nil, nil, true)
			glFired(glTake())
		end
	end

	if not st.inv and math.random() < dt * g * K.GL_INVERT_RATE then
		st.inv = { w = glWindow(t + K.GL_LEAD, t + K.GL_LEAD + K.GL_INVERT) }
	end

	if st.inv and t >= st.inv.w.a then
		if not st.inv.on then
			st.inv.on = true
			pvp.rlInvUntil = st.inv.w.b
			glFired()
		elseif t > st.inv.w.b then
			st.inv = nil
		end
	end

	if not st.frz and math.random() < dt * g * K.GL_FREEZE_RATE and exposed(me) then
		st.frz = { w = glWindow(t + K.GL_LEAD, t + K.GL_LEAD + K.GL_FREEZE) }
	end

	if st.frz and t >= st.frz.w.a then
		if not st.frz.on then
			st.frz.on = true

			-- Behind cover by now: no freeze.
			if exposed(me) then
				pvp.rlFreezeUntil = st.frz.w.b
				glFired()

				if me.updateMoveSpeed then
					pcall(me.updateMoveSpeed, me)
				end
			else
				st.frz.w.b = t
			end
		elseif t > st.frz.w.b then
			st.frz = nil
		end
	end

	if not st.warp and math.random() < dt * g * K.GL_WARP_RATE then
		st.warp = { w = glWindow(t + K.GL_LEAD, t + K.GL_LEAD + 0.05) }
	end

	if st.warp and not st.warp.on and t >= st.warp.w.a then
		st.warp.on = true

		local vx, vy = me:getVelocity()

		vx, vy = tonumber(vx) or 0, tonumber(vy) or 0

		local v = math.sqrt(vx * vx + vy * vy)
		local ux, uy, range

		if v > 20 then
			ux, uy, range = vx / v, vy / v, K.GL_WARP_WALK
		else
			local a = math.random() * 2 * math.pi

			ux, uy, range = math.cos(a), math.sin(a), K.GL_WARP_STILL
		end

		local d = range[1] + (range[2] - range[1]) * math.random()
		local x, y = me.x + ux * d, me.y + uy * d
		local r = RADIUS * scaleOf(me)
		local clear = clearAhead(me.x, me.y, ux, uy, d + r) >= d + r and pvp.rlStandable(x, y, r)

		if not clear then
			st.warp.back = { x = me.x, y = me.y, at = t + K.GL_BACK_MIN + (K.GL_BACK_MAX - K.GL_BACK_MIN) * math.random() }
		end

		me:setPos(x, y)
		glFired(st.warp.w)

		if clear then
			st.warp = nil
		end
	end

	if t < (pvp.rlFreezeUntil or 0) and me.body then
		me.body:setLinearVelocity(0, 0)
	end
end

-- The ghosting's strength now, 0..1: the windows (GL_LEAD in and out), or a card burst (picked, rerolled).
local function glitchLevel(t)
	local v = 0

	for _, w in ipairs(pvp.rlGl.wins) do
		local e = t < w.a and 1 - (w.a - t) / K.GL_LEAD or t <= w.b and 1 or 1 - (t - w.b) / K.GL_LEAD

		v = math.max(v, math.max(0, math.min(1, e)))
	end

	return v
end

-- Our token in render.requestFrameBufferMirror; kept over a hot reload so an old one can't keep the copy on forever.
pvp.rlMirrorTok = pvp.rlMirrorTok or {}

local MIRROR = pvp.rlMirrorTok

-- This screen's ghosting: the finished frame again, a faint pink copy 2 px up-left and a blue one 2 px down-left,
-- blended over (not added: that washed the screen out, Tim 2026-11-13).
-- Fainter the less glitchy you are. The game only keeps a copy of the finished frame (mainFrameBufferObject) while
-- someone asks for it, so it's asked for only while this shows.
local function drawGlitch(c)
	local t = now()
	local g = glitchOf(c.net.session.myId()).g
	local burst = pvp.rlGlBurst and t - pvp.rlGlBurst or 99
	local lv = glitchLevel(t) * (0.25 + 0.55 * g / GLITCH_MAX)
	local bv = burst < 0.35 and 0.8 or burst < 0.9 and 0.8 * (1 - (burst - 0.35) / 0.55) or 0
	local a = math.max(lv, bv)
	local render = G.render

	if not render then
		return
	end

	if a <= 0 then
		if pvp.rlMirrorOn then
			pvp.rlMirrorOn = nil
			pcall(render.unrequestFrameBufferMirror, render, MIRROR)
		end

		return
	end

	if not pvp.rlMirrorOn then
		pvp.rlMirrorOn = t
		pcall(render.requestFrameBufferMirror, render, MIRROR)

		return -- the copy starts next frame
	end

	local fb = G.game.mainFrameBufferObject

	if not fb then
		return
	end

	local gr = G.love.graphics
	local d = 2
	local jx = math.random() < 0.3 and (math.random() < 0.5 and -1 or 1) or 0

	gr.setBlendMode("alpha")
	gr.setColorRaw(1, 0.35, 0.8, a * 0.22)
	gr.draw(fb, -d + jx, -d)
	gr.setColorRaw(0.35, 0.6, 1, a * 0.22)
	gr.draw(fb, -d - jx, d)
	gr.setBlendMode("alpha")
	gr.setColorRaw(1, 1, 1, 1)
end

-- Everyone else glitching (their "glitch" effect): their sprite again, pink to the top left and blue to the bottom
-- left, drawn in the world after the game's highlights as co-op's outline is (coop/pointer.lua outline:draw). The
-- table outlives a hot reload so the renderer's entry picks up the new draw.
local ghost = pvp.rlGhost or {}

pvp.rlGhost = ghost

function ghost:draw()
	local c = coop()

	if self.broken or not (c and on() and pvp.rlGlitchSeen) then
		return
	end

	local t, mine, list = now(), c.net.session.myId(), {}

	for n, u in pairs(pvp.rlGlitchSeen) do
		local p = t < u and n ~= mine and c.players.api.actorFor(n)

		if p and p.avatar and up(p) then
			list[#list + 1] = p
		end
	end

	if #list == 0 then
		return
	end

	local g = G.love.graphics
	local target = g.getCanvas()
	local w, h = g.getDimensions()

	if target then
		w, h = target:getDimensions()
	end

	local ok = pcall(function()
		if not self.buf or self.buf:getWidth() ~= w or self.buf:getHeight() ~= h then
			self.buf = g.newCanvas(w, h)
		end
	end)

	if not ok then
		self.broken = true

		return
	end

	local d = math.max(2, 3 * (camera.scaleX or 1))

	camera:unset()
	g.push("all")
	g.setStencilTest()

	for _, p in ipairs(list) do
		g.setCanvas(self.buf)
		g.clear(0, 0, 0, 0)
		g.setShader()
		g.setBlendMode("alpha")
		g.setColorRaw(1, 1, 1, 1)
		camera:set()

		local okD = pcall(p.drawOutline, p)

		camera:unset()
		g.setCanvas(target)

		if okD then
			local jx = (math.random() - 0.5) * 2 * d

			g.setBlendMode("add")
			g.setColorRaw(1, 0.2, 0.7, 0.8)
			g.draw(self.buf, -d + jx, -d)
			g.setColorRaw(0.2, 0.55, 1, 0.8)
			g.draw(self.buf, -d - jx, d)
		end
	end

	g.pop()
	camera:set()
end

local function ghostTick()
	local rr = G.priorityRenderer
	local t = now()

	for n, u in pairs(pvp.rlGlitchSeen or {}) do
		if t >= u then
			pvp.rlGlitchSeen[n] = nil
		end
	end

	-- The renderer list is rebuilt with each level: join it again whenever it isn't there.
	if next(pvp.rlGlitchSeen or {}) and rr and rr.activeRenderMap and not rr.activeRenderMap[ghost] and G.outlineShader then
		rr:add(ghost, G.outlineShader.RENDER_PRIORITY + 0.2)
	end
end

-- This screen's player: window and vent rules from their health (the game decides vaults and vents on the owner's
-- screen). Instance fields over the class defaults; nil puts the default back.
local VENT_STATE = "player_vent"

local function bodyRules(me, hp)
	if not me then
		return
	end

	local base = playerActor
	local wf = pvp.rlWindowSize(hp)

	me.sidesWallCheck = wf ~= 1 and base.sidesWallCheck * wf or nil
	me.wallClimbBBSize = hp > 1 and base.wallClimbBBSize * pvp.rlScale(hp) or nil
	-- The vault ray starts at the player's centre and reaches 20: past a bigger body's edge by as much as a normal one's.
	me.wallClimbCheckDist = hp > 1 and base.wallClimbCheckDist + RADIUS * (pvp.rlScale(hp) - 1) or nil

	local ok, st = pcall(me.getStateObject, me, VENT_STATE)
	local cls = npcStates and npcStates.registeredByID and npcStates.registeredByID[VENT_STATE]

	if ok and st and cls then
		local v = pvp.rlVentSpeed(hp)

		st.approachRate = v ~= 1 and cls.approachRate * v or nil
		st.approachRateManhole = v ~= 1 and cls.approachRateManhole * v or nil
	end
end

pvp.rlBodyRules = bodyRules

-- Every player's hit circle follows their size (Box2D keeps the fixture's own shape: setRadius changes it in place).
local function sizeTick(c)
	for _, p in ipairs(c.players.api.all()) do
		-- Sneaky: prone means no shadow either, and a faint dust poof going down and getting up.
		local hide = on() and countOf(p, "sneaky") > 0 and prone(p) and up(p) or false

		if p.setCanCastShadow and (hide or p.rlNoShadow) and (p.rlNoShadow or false) ~= hide then
			p.rlNoShadow = hide or nil
			pcall(p.setCanCastShadow, p, not hide)
		end

		local down = countOf(p, "sneaky") > 0 and prone(p) or false

		if p.rlWasProne ~= nil and p.rlWasProne ~= down and up(p) then
			localFx({ k = "poof", x = p.x, y = p.y, n = netOf(p) })
		end

		p.rlWasProne = down

		local shape = p.fixture and not p.fixture:isDestroyed() and p.fixture:getShape()
		local r = p.rlSqueezed and (p.rlSqueezeR or RADIUS) or RADIUS * scaleOf(p)

		if shape and shape.setRadius and math.abs(shape:getRadius() - r) > 0.01 then
			shape:setRadius(r)
		end

		-- Mole: no collisions while in the wall, on every screen.
		if shape and p.fixture:isSensor() ~= (p.rlMoleOn or false) then
			p.fixture:setSensor(p.rlMoleOn or false)
		end
	end
end

local keyWas = {}

local function pressed(key, isDown)
	local down = isDown(key)
	local hit = down and not keyWas[key]

	keyWas[key] = down

	return hit
end

-- Health a second from a healing card: pct% of max health, at most 3 health a second per 1%, per card (Tim 2026-11-08).
function pvp.rlRegenHp(maxHp, pct, cards)
	return math.min(maxHp * pct / 100, 3 * pct) * cards
end

assert(math.abs(pvp.rlRegenHp(110, 1, 1) - 1.1) < 1e-9 and pvp.rlRegenHp(440, 1, 1) == 3 and pvp.rlRegenHp(440, 1, 2) == 6)

-- The same for this player: max health is real HP now (pvp.rlMaxTick), so no conversion.
local function regenBar(me, n, pct, cards)
	return pvp.rlRegenHp(me.maxHealth or 100, pct, cards)
end

pvp.rlRegenBar = regenBar

-- This screen's player: Regeneration (standing still, no damage for 1 s) and the end of Last Breath.
local function healTick(c, me, t)
	local n = c.net.session.myId()
	local lb = pvp.rlBreath

	if lb and (t >= lb.at or not up(me) or pvp.phase ~= "live") then
		pvp.rlBreath = nil

		if up(me) and pvp.phase == "live" then
			local by = lb.by and c.players.api.actorFor(lb.by)
			local hits = c.net.hits
			local was, wid = hits and hits.applying, pvp.hitWid

			-- As a networked hit (co-op only lets a copy hurt this player that way), so the kill goes to the shooter.
			if hits then
				hits.applying = true
			end

			pvp.hitWid = by and ROGUE or nil
			pcall(me.takeDamage, me, 1000, actor.DAMAGE_TYPE.LETHAL, by)
			pvp.hitWid = wid

			if hits then
				hits.applying = was
			end

			-- Still standing (something refused the hit): down anyway.
			if up(me) then
				me.health = 0
			end
		end
	end

	local rg = count(n, "regen")
	local ph = count(n, "photo")
	local last = pvp.rlRegenAt or t

	-- Photosynthesis: in full light (the game's own light-based visibility), after 2 s unhurt.
	if ph > 0 and up(me) and pvp.phase == "live" and not pvp.rlBreath and t - (pvp.hurtAt or -10) >= 2 then
		local ok, vis = pcall(me.getRawVisibility, me)
		local light = ok and tonumber(vis) and math.max(0, math.min(1, vis)) or 0
		local max = me.maxHealth or 100

		local part = math.max(0, math.min(1, (light - 0.2) / 0.6))

		if part > 0 and (me.health or 0) < max then
			me.health = math.min(max, me.health + regenBar(me, n, 4, ph) * part * (t - last))
			events:fire(playerActor.EVENTS.HEALTH_CHANGED, me, me.health, 0)

			if t - (pvp.rlHpSentAt or 0) > 0.5 then
				pvp.rlHpSentAt = t
				c.net.players.sendHP()
			end
		end
	end

	pvp.rlRegenAt = t

	local ls = count(n, "laststand")
	local lmax = LAST_STAND * (me and me.maxHealth or 100)

	if ls > 0 and me and up(me) and pvp.phase == "live" and not pvp.rlBreath and (me.health or 0) < lmax
		and t - (pvp.hurtAt or -10) >= 1 then
		me.health = math.min(lmax, me.health + regenBar(me, n, 2, ls) * (t - last))
		events:fire(playerActor.EVENTS.HEALTH_CHANGED, me, me.health, 0)

		if t - (pvp.rlHpSentAt or 0) > 0.5 then
			pvp.rlHpSentAt = t
			c.net.players.sendHP()
		end
	end

	if rg == 0 or not up(me) or pvp.phase ~= "live" or pvp.rlBreath then
		return
	end

	local vx, vy = 0, 0

	if me.body then
		vx, vy = me.body:getLinearVelocity()
	end

	local max = me.maxHealth or 100

	if vx * vx + vy * vy < 25 and t - (pvp.hurtAt or -10) >= 1 and (me.health or 0) < max then
		me.health = math.min(max, me.health + regenBar(me, n, 1, rg) * (t - last))
		events:fire(playerActor.EVENTS.HEALTH_CHANGED, me, me.health, 0)

		if t - (pvp.rlHpSentAt or 0) > 0.5 then
			pvp.rlHpSentAt = t
			c.net.players.sendHP()
		end
	end
end

-- A shot sound a newer shot replaced: its volume down to 0 over 250 ms, then stopped (attempt 10).
function pvp.rlSoundFadeTick(t)
	for c, from in pairs(pvp.rlSoundFades or {}) do
		local m = 1 - (t - from) / 0.25

		if m <= 0 then
			pvp.rlSoundFades[c] = nil
			pcall(function()
				c.soundObj:stop()
			end)
		else
			pcall(c.setVolumeMult, c, m)
		end
	end
end

function mode.tick(c, me, t)
	-- Gun sounds for builds that changed: rendered here a slice at a time (2 ms a frame).
	if pvp.rlGunSound then
		c.log.guard("gun sound", pvp.rlGunSound.tick, 0.002)
	end

	sizeTick(c)
	pvp.rlSoundFadeTick(t)
	pvp.rlMaxTick(c, me)
	healTick(c, me, t)
	blockTick(c, me, t)
	areaTick(c, me, t)
	titanTick(c, me, t)
	pvp.rlRewindTick(c, me, t)

	local sdt = math.min(0.1, math.max(0, t - (pvp.rlSqueezeT or t)))

	pvp.rlSqueezeT = t

	if not (me and moleTick(c, me, t, sdt)) then
		squeezeTick(me, t, sdt)
	end

	fakeTick(c, me, t)
	slideTick(me, t)
	c.log.guard("glitch", glitchTick, c, me, t, sdt)
	c.log.guard("glitch ghost", ghostTick)
	pvp.rlGunTick(me)
	pvp.rlLightsTick(c, me, t)
	pvp.rlZoneTick(c, t, sdt)
	bodyRules(me, sizeOf(c.net.session.myId()) ^ 2) -- body mass: health, or Glitched Body's size roll
	phoenixTick(c, me, t)

	-- Joined mid-round (or anything else left this player without the Rogue): hand it over now, cards come next round.
	if me and not me.dead and pvp.phase == "live" and not pvp.scored and not rogueOf(me) and pvp.loadingClear()
		and t - (pvp.rlArmedAt or -10) > 2 then
		pvp.rlArmedAt = t
		arm(me)
		c.log.info("pvp: mid-round Rogue")
	end

	-- Never unarmed: the Rogue back in hand whenever this player can switch weapons and holds anything else.
	local rg = me and not me.dead and pvp.phase == "live" and rogueOf(me)

	if rg and me.weapon ~= rg and not me.targetWeapon and me.state and me.state.canSwitchWeapon then
		local okS, can = pcall(me.state.canSwitchWeapon, me.state)

		if okS and can then
			pcall(me.equipWeapon, me, rg)
		end
	end

	local dt = t - (pvp.rlSlowT or t)

	pvp.rlSlowT = t

	for n, sl in pairs(pvp.rlSlow) do
		sl.s = sl.s - (sl.rate or K.SLOW_DECAY) * dt

		if sl.s <= 0 then
			pvp.rlSlow[n] = nil
		end
	end

	for _, p in ipairs(c.players.api.all()) do
		local n = countOf(p, "swift") + 100 * countOf(p, "huge") + pvp.rlFireSlow(p, now()) * 1e8 + glitchOf(netOf(p)).speed * 1000 + (p == me and now() < (pvp.rlFreezeUntil or 0) and 1e6 or 0)
		local slowed = pvp.rlSlow[netOf(p)] ~= nil

		if (p.rlSwift ~= n or slowed or p.rlSlowed) and p.updateMoveSpeed then
			p.rlSwift, p.rlSlowed = n, slowed
			pcall(p.updateMoveSpeed, p)
		end
	end

	-- Copies too: a copy fires and reloads from its own mag on this screen.
	for _, p in ipairs(c.players.api.all()) do
		if not p.dead then
			tuneGun(p)
		end
	end

	local o = pvp.rlOpen

	if pvp.phase ~= "kits" then
		pvp.rlChosen = nil
	end

	if o and pvp.phase ~= "kits" then
		pvp.rlOpen = nil

		return
	end

	if not o then
		return
	end

	local kb, ms = G.love.keyboard, G.love.mouse

	for i = 1, #o.offer do
		if pressed(tostring(i), kb.isDown) or pressed("kp" .. i, kb.isDown) then
			return choose(o.offer[i])
		end
	end

	if pressed(1, ms.isDown) and o.rects then
		local mx, my = ms.getPosition()

		for i, r in ipairs(o.rects) do
			if mx >= r[1] and mx <= r[1] + r[3] and my >= r[2] and my <= r[2] + r[4] then
				return choose(o.offer[i])
			end
		end
	end

	if t - o.at >= PICK_TIME then
		choose(o.offer[math.random(#o.offer)])
	end
end

function mode.endMatch()
	local c = coop()

	if c then
		bodyRules(c.players[1], 1)

		local me = c.players[1]

		if me and pvp.rlBaseMax then
			pcall(me.setMaxHealth, me, pvp.rlBaseMax)
			me.health = math.min(me.health or 0, pvp.rlBaseMax)
			pcall(c.net.players.sendHP)
		end
	end

	pvp.rlBaseMax = nil
	wipeCards()
	glReset()
	pvp.rlOpen, pvp.rlShownRound, pvp.rlDeadAt = nil, nil, nil
	pvp.rlUsed, pvp.rlUsedAt = {}, {}
end

function mode.install(c)
	local session = c.net.session

	--   prlc (reliable, host -> all): { c = { { netId, "card,card,..." }, ... } } everyone's cards
	session.on("prlc", function(msg)
		if session.isHost() or type(msg.c) ~= "table" then
			return
		end

		pvp.rlCards, pvp.rlCnt = {}, {}

		for _, e in ipairs(msg.c) do
			if type(e) == "table" and tonumber(e[1]) then
				local list = {}

				for id in tostring(e[2] or ""):gmatch("[^,]+") do
					if CARD[id] then
						list[#list + 1] = id
					end
				end

				setCards(tonumber(e[1]), list)
			end
		end
	end)

	--   prlp (reliable, player -> host): { card = id, r = round } this player's pick
	session.on("prlp", function(msg)
		if session.isHost() and msg.n and on() then
			addPick(msg.n, msg.card, tonumber(msg.r))
		end
	end)

	--@iv3 start
	--   prlx (reliable, host -> all): { n = netId, k = "lucky"|"steal", g = what they got } (pvp.rlAnnounce)
	session.on("prlx", function(msg)
		if not session.isHost() and (msg.k == "lucky" or msg.k == "steal") then
			c.log.guard("pvp lucky/thief toast", pvp.rlShowAnnounce, tonumber(msg.n), msg.k, msg.g)
		end
	end)

	--@iv3 end
	--   prlm (reliable, player -> host -> all): { m = fire mode id, w = netId (the host adds it when it passes it on) }
	session.on("prlm", function(msg)
		local who = session.isHost() and msg.n or tonumber(msg.w) or msg.n

		if not (who and type(msg.m) == "string") or who == session.myId() then
			return
		end

		pvp.rlModeOf[who] = msg.m

		if session.isHost() then
			session.send({ t = "prlm", m = msg.m, w = who }, true)
		end
	end)

	--   prlfx (reliable, player -> host -> all): { k = "blink"|"block"|"shock"|"combo"|"chill", x, y, x2, y2, s, to, w = netId }
	session.on("prlfx", function(msg)
		local who = session.isHost() and msg.n or tonumber(msg.w) or msg.n

		if not (who and type(msg.k) == "string") or who == session.myId() then
			return
		end

		if session.isHost() then
			session.send({ t = "prlfx", k = msg.k, x = msg.x, y = msg.y, x2 = msg.x2, y2 = msg.y2, s = msg.s, e = msg.e, to = msg.to, w = who }, true)
		end

		addFx({ k = msg.k, x = tonumber(msg.x), y = tonumber(msg.y), x2 = tonumber(msg.x2), y2 = tonumber(msg.y2), s = tonumber(msg.s),
			e = tonumber(msg.e), to = tonumber(msg.to), n = who })
	end)

	--   prsw (reliable, via the host): Body Swap. To the target { x, y = the shooter }; they go there and answer with where
	--   they were { r = 1 }, the shooter goes there. Each player moves only their own body, a trip apart.
	session.on("prsw", function(msg)
		local who = session.isHost() and msg.n or tonumber(msg.w) or msg.n
		local to = tonumber(msg.to)
		local x, y = tonumber(msg.x), tonumber(msg.y)

		if not (who and to and x and y and on()) or who == session.myId() then
			return
		end

		if session.isHost() and to ~= session.myId() then
			session.send({ t = "prsw", to = to, x = msg.x, y = msg.y, r = msg.r, w = who }, true)

			return
		end

		local me = c.players[1]

		if to ~= session.myId() or not (me and up(me)) or (not msg.r and blocking(session.myId())) then
			return
		end

		local x0, y0 = me.x, me.y

		-- The swapping bullet's own knockback would throw you from the new spot: its hit comes just after this message.
		pvp.rlKnock = { vx = 0, vy = 0 }
		pvp.rlSlide, pvp.rlLunge = nil, nil
		pvp.rlSwapAt = now() + 0.3

		-- Both bodies stand on one spot for a trip: they'd shove each other apart. Pass through until 100 units away
		-- (co-op's own way out of a stacked spot).
		me:setPos(x, y)

		for _, pl in ipairs(c.players.api.all()) do
			if pl.x then
				c.players.api.linger[pl] = { x = pl.x, y = pl.y }
			end
		end

		if me.body then
			me.body:setLinearVelocity(0, 0)
		end

		if not msg.r then
			session.send({ t = "prsw", to = who, x = x0, y = y0, r = 1 }, true)
			sendFx({ k = "swap", x = x0, y = y0, x2 = x, y2 = y })
		end
	end)

	--   prlz (reliable, host -> all): Zone Magnet's centre.
	session.on("prlz", function(msg)
		local z = pvp.zone

		if z and not session.isHost() and tonumber(msg.x) and tonumber(msg.y) then
			z.tx, z.ty = tonumber(msg.x), tonumber(msg.y)
		end
	end)

	--   prlk (reliable, player -> host -> all): a push for player `to` { to, dx, dy, d, du, sl = slam, w = netId }
	session.on("prlk", function(msg)
		local who = session.isHost() and msg.n or tonumber(msg.w) or msg.n
		local to = tonumber(msg.to)

		if not (who and to and on()) or who == session.myId() then
			return
		end

		if session.isHost() and to ~= session.myId() then
			session.send({ t = "prlk", to = to, dx = msg.dx, dy = msg.dy, d = msg.d, du = msg.du, sl = msg.sl, w = who }, true)

			return
		end

		local dx, dy, d, du = tonumber(msg.dx), tonumber(msg.dy), tonumber(msg.d), tonumber(msg.du)

		if to == session.myId() and dx and dy and d and du and du > 0 then
			pvp.rlPush(dx, dy, math.min(d, 600), math.min(du, 1), msg.sl and true or nil, who, nil, "knockback")
		end
	end)

	-- Melee is off in a Roguelike match and right click blocks. Door kicks are their own interaction (door.interactDoorBash),
	-- no melee in them. canMelee covers the melee key and an empty left click, canPerformMelee kicks and back attacks.
	--@iv2 start
	-- IV 3 Prone: the prone state (not prone_enter / prone_exit) lets this card's owner use the gun.
	--@iv2 end
	--@iv3 start
	-- Prone shooting: in a Roguelike match the prone state (not prone_enter / prone_exit) lets only this card's owner
	-- use the gun; outside the mode the game's own rule (IV3: everyone can).
	--@iv3 end
	local proneCls = npcStates and npcStates.registeredByID and npcStates.registeredByID.player_prone

	if proneCls and proneCls.pvpRLShoot ~= INSTALL then
		proneCls.pvpRLShoot = INSTALL

		for _, fn in ipairs({ "canUseWeapon", "canReload", "canShowCrosshair" }) do
			--@iv2 start
			local orig = proneCls[fn]

			proneCls[fn] = function(self, ...)
				if pvp.rlProneShot(self.actor) then
					return true
			--@iv2 end
			--@iv3 start
			local orig = rawget(proneCls, "pvpOrig_" .. fn) or proneCls[fn]

			proneCls["pvpOrig_" .. fn] = orig
			proneCls[fn] = function(self, ...)
				if on() then
					return pvp.rlProneShot(self.actor)
			--@iv3 end
				end

				return orig(self, ...)
			end
		end
	end

	if playerActor.pvpRLMelee ~= INSTALL then
		playerActor.pvpRLMelee = INSTALL

		local origAttemptMelee, origCanMelee, origCanPerform = playerActor.attemptMelee, playerActor.canMelee, playerActor.canPerformMelee
		local origAimKey = playerActor.handleAimKey

		function playerActor.attemptMelee(self, ...)
			if on() then
				return
			end

			return origAttemptMelee(self, ...)
		end

		function playerActor.canMelee(self, ...)
			if on() then
				return false
			end

			return origCanMelee(self, ...)
		end

		function playerActor.canPerformMelee(self, ...)
			if on() then
				return false
			end

			return origCanPerform(self, ...)
		end

		local origProne = playerActor.attemptProne

		pvp.rlForceProne = function(p)
			return origProne(p)
		end

		-- Slide on the way down; Fake Corpse keeps you down for its moment.
		function playerActor.attemptProne(self, ...)
			if not (on() and self == c.players[1]) then
				return origProne(self, ...)
			end

			if now() < (pvp.rlFakeUntil or 0) or pvp.rlMole then
				return false
			end

			local sprinting = self:getSprinting() and not prone(self) and count(session.myId(), "slide") > 0
			local wx, wy = self:getVelocity()
			local r = origProne(self, ...)

			if sprinting and prone(self) then
				wx, wy = tonumber(wx) or 0, tonumber(wy) or 0

				local v = math.sqrt(wx * wx + wy * wy)
				local dx, dy = lookOf(self)

				if v > 1 then
					dx, dy = wx / v, wy / v
				end

				pvp.rlSlide = { untilT = now() + LUNGE_TIME, dx = dx, dy = dy }
				sendFx({ k = "slide", x = self.x, y = self.y, x2 = dx, y2 = dy })
			end

			return r
		end

		-- Fake Corpse: the health only this player's own "hp" message carries.
		session.rlBaseSend = session.rlBaseSend or session.send

		local baseSend = session.rlBaseSend

		function session.send(msg, ...)
			if type(msg) == "table" and msg.t == "hp" and msg.l and pvp.rlFakeHpUntil and now() < pvp.rlFakeHpUntil then
				local h = msg.l[session.myId()]

				if h and not h.dead then
					h.hp = 1
				end
			end

			return baseSend(msg, ...)
		end

		function playerActor.handleAimKey(self, ...)
			if on() and self == c.players[1] then
				if self.inputEnabled and not self.dead then
					pvp.rlTryBlock()
				end

				return true
			end

			return origAimKey(self, ...)
		end
	end

	--   prls (reliable, player -> host -> all): one Rogue shot { k = shot number, a = base angle, x, y, h, va, sp, np =
	--   bullets (not n: the transport puts the sender's id there), w = netId }: every screen spawns the same pellets from the shared seed.
	session.on("prls", function(msg)
		local who = session.isHost() and msg.n or tonumber(msg.w) or msg.n

		if not (who and tonumber(msg.k)) or who == session.myId() or not on() then
			return
		end

		if session.isHost() then
			session.send({ t = "prls", k = msg.k, a = msg.a, x = msg.x, y = msg.y, h = msg.h, va = msg.va, sp = msg.sp, np = msg.np, em = msg.em, dm = msg.dm, sw = msg.sw, w = who }, true)
		end

		local p = c.players.api.actorFor(who)
		local w = p and rogueOf(p)

		pvp.rlShotsIn = (pvp.rlShotsIn or 0) + 1 -- tests

		if not (w and tonumber(msg.a) and tonumber(msg.x)) then
			pvp.rlShotsNoGun = (pvp.rlShotsNoGun or 0) + 1
			return
		end

		local rtt = c.net.transport.rtt and c.net.transport.rtt() or 0

		c.log.guard("rogue shot", pvp.rlSpawnShot, w, shotSeed(who, tonumber(msg.k)), tonumber(msg.a), tonumber(msg.x),
			tonumber(msg.y), tonumber(msg.h), tonumber(msg.va), tonumber(msg.sp), tonumber(msg.np), (rtt / 2000) * (pvp.rlLeadK or 2) + (pvp.rlLeadAdd or 0), msg.em, tonumber(msg.dm), msg.sw) -- a full round trip: measured best
	end)

	--   prla (reliable, player -> host -> all): { b = stolen rounds over the mag size, w = netId }
	session.on("prla", function(msg)
		local who = session.isHost() and msg.n or tonumber(msg.w) or msg.n

		if not (who and tonumber(msg.b)) or who == session.myId() then
			return
		end

		pvp.rlBonusOf[who] = tonumber(msg.b)

		if session.isHost() then
			session.send({ t = "prla", b = msg.b, w = who }, true)
		end
	end)

	--   prlu (reliable, player -> host): { u = Phoenix respawns used this round }
	session.on("prlu", function(msg)
		if session.isHost() and msg.n and tonumber(msg.u) then
			pvp.rlUsed[msg.n] = tonumber(msg.u)
			pvp.rlUsedAt[msg.n] = now()
		end
	end)

	-- Over VENT_MAX health you don't fit in a vent: no "Climb in" (this player's own screen decides).
	local ventCls = G.objects and G.objects.getClassData and G.objects.getClassData("vent_entry")
	local entry = ventCls and ventCls.interactionList and ventCls.interactionList[1]

	if entry and entry.actionCheck and entry.pvpRL ~= INSTALL then
		entry.pvpRL = INSTALL

		local origCheck = entry.actionCheck

		entry.actionCheck = function(self, p, ...)
			if on() and p == c.players[1] and sizeOf(session.myId()) ^ 2 > VENT_MAX then
				return false
			end

			return origCheck(self, p, ...)
		end
	end

	-- Sneaky: a prone player is see-through, on every screen.
	local origAlpha = playerActor.getRenderAlpha

	if origAlpha and playerActor.pvpRL ~= INSTALL then
		playerActor.pvpRL = INSTALL

		function playerActor.getRenderAlpha(self, ...)
			local a = origAlpha(self, ...)
			local n = countOf(self, "sneaky")
			local fade = on() and pvp.rlFade and pvp.rlFade[netOf(self)]

			-- Fake Corpse: nearly gone, back over FAKE_FADE, or at once on standing up (not before the copy has gone down).
			if fade then
				local age = now() - fade

				if age >= K.FAKE_FADE or (age > K.FAKE_SAFE + K.FAKE_SAFE_MORE * math.max(0, countOf(self, "fake") - 1) + 0.2 and not prone(self)) then
					pvp.rlFade[netOf(self)] = nil
				else
					a = a * (K.FAKE_ALPHA + (1 - K.FAKE_ALPHA) * age / K.FAKE_FADE)
				end
			end

			if n > 0 and prone(self) then
				return a * math.max(0.06, 0.18 * 0.6 ^ (n - 1))
			end

			return a
		end
	end

	-- Huge: the body and legs are drawn at the player's size (the shadow copy uses the same scale).
	local av = G.playerAvatar or playerAvatar
	local origAdvance = av and av.advanceAnimations

	if origAdvance and av.pvpRL ~= INSTALL then
		av.pvpRL = INSTALL

		function av.advanceAnimations(self, x, y, rot, anims, ...)
			local s = scaleOf(self.owner)

			if s ~= 1 or self.pvpScaled then
				self.pvpScaled = s ~= 1 or nil

				for _, a in ipairs(anims or {}) do
					a.scaleX, a.scaleY = s, s
				end
			end

			return origAdvance(self, x, y, rot, anims, ...)
		end
	end

	-- Ricochet: each bounce of a Rogue bullet takes exactly 30% of its speed (the game's own is a random 20-34%).
	local bulletCls = G.objects.registeredByID and G.objects.registeredByID.bullet
	local origRic = bulletCls and bulletCls.onRicochet

	if origRic and bulletCls.pvpRL ~= INSTALL then
		bulletCls.pvpRL = INSTALL

		function bulletCls.onRicochet(self, ...)
			local w = self.weapon
			local speed = self.speed

			if not (on() and w and w.getID and pvp.rlIsGun(w:getID()) and speed) then
				return origRic(self, ...)
			end

			-- setSpeed runs before the game's own bounce math (which moves the bullet on with the new speed). A Ricochet
			-- bounce: damage x0.75 (the game's is x0.66), speed x0.7. A Smart Bounce bounce keeps both (Tim 2026-11-23:
			-- "10 smart bounces keep their full damage, 10 ricochets lose damage and speed fast"): the first bounces, one
			-- per Smart Bounce card, are the smart ones. Instance fields, cleared after: bullets are pooled for every gun.
			local free = (self.ricochet or 0) < countOf(w.owner, "smart")
			local set = self.setSpeed

			self.setSpeed = function(b)
				set(b, free and speed or speed * 0.7)
			end
			rawset(self, "ricDamage", free and 1 or 0.75)

			local ok, err

			if self.rlSeed and not pvp.rlSyncOff then
				ok, err = pcall(seeded, self.rlSeed, self.rlIdx * 8 + 1 + (self.ricochet or 0) * 64, origRic, self, ...)
			else
				ok, err = pcall(origRic, self, ...)
			end

			self.setSpeed = nil
			rawset(self, "ricDamage", nil)

			if not ok then
				error(err, 0)
			end

			-- Every bounce leaves with half the gun's inaccuracy (spread 10 -> up to 5 degrees off); Smart Bounce's
			-- retarget gets the same when it fires.
			local wobble = 0.5 * (w.spread or 0)

			if self.active and wobble > 0 then
				local r = self.rlSeed and not pvp.rlSyncOff and draw(self.rlSeed, self.rlIdx * 8 + 2, self.ricochet or 0) or math.random()

				self:setAngle(self.angle + (r * 2 - 1) * wobble)
			end

			-- Smart Bounce: wait SMART_WAIT (0.4 s) at the bounce, then fly at the visible enemy nearest the bounce's own path.
			-- Every screen picks for itself (the shooter's screen decides the hit, as with every bullet).
			if self.active and countOf(w.owner, "smart") > 0 then
				local best, bestA

				-- Anyone in sight, the shooter too.
				for _, p in ipairs(c.players.api.all()) do
					if up(p) then
						local a = math.abs(((math.deg(math.atan2(p.y - self.y, p.x - self.x)) - self.angle + 180) % 360) - 180)
						local okW, blocked = pcall(sightBlocked, self.x, self.y, p.x, p.y)

						if (not bestA or a < bestA) and okW and not blocked then
							best, bestA = p, a
						end
					end
				end

				if best then
					self.rlPause = { at = now() + SMART_WAIT, p = best, wait = SMART_WAIT, lock = SMART_LOCK }
				end
			end
		end
	end

	-- Pooled bullets: a new shot starts with a full drill and no leftovers.
	local origSetWeapon = bulletCls and bulletCls.setWeapon

	if origSetWeapon and bulletCls.pvpRLSet ~= INSTALL then
		bulletCls.pvpRLSet = INSTALL

		function bulletCls.setWeapon(self, ...)
			--@iv2 start
			self.rlDrillLeft, self.rlDrilling, self.rlDrillSpeed, self.rlPause, self.rlHomeT = nil, nil, nil, nil, nil
			self.rlDrillCards, self.rlDrillQ = nil, nil
			--@iv2 end
			--@iv3 start
			self.rlDrilling, self.rlDrillSpeed, self.rlPause, self.rlHomeT = nil, nil, nil, nil
			self.rlDrillCards, self.rlDrillD0, self.rlDrillG0, self.rlDrillMult, self.rlDrillUsed, self.rlDrillFired = nil, nil, nil, nil, nil, nil
			--@iv3 end
			self.rlGrowN, self.rlGrowD, self.rlTimedN, self.rlBigN, self.rlPrevX, self.rlPrevY, self.rlAge = nil, nil, nil, nil, nil, nil, nil

			-- Only undo a size this mod set (rlSized). Clearing every bullet's scale / tracerSize broke other mods' bullets
			-- that set their own per bullet: a map-editor test with 106 mods crashed in bullet.updateSprite (tracerSize nil).
			if self.rlSized then
				self.scaleX, self.scaleY, self.tracerSize, self.rlSized = nil, nil, nil, nil
			end
			self.rlBombed, self.rlSwap = nil, nil
			self.rlEmpower = nil
			self.rlLamps = nil
			self.rlDrillLen, self.rlDrillStop, self.rlDrillOut = nil, nil, nil
			self.rlParriedBy, self.rlBorn, self.rlStatsFrom, self.rlParries, self.rlParryDev = nil, nil, nil, nil, nil
			self.rlFxF, self.rlFxPaused, self.rlFxDrill, self.rlHomeTarget, self.rlHomeSees, self.rlFxHome = nil, nil, nil, nil, nil, nil

			return origSetWeapon(self, ...)
		end
	end

	-- Rogue bullets in flight on this screen (Homing cones and Smart Bounce lasers are drawn from these).
	pvp.rlBullets = setmetatable({}, { __mode = "k" })

	local origUpd = bulletCls and bulletCls.update

	if origUpd and bulletCls.pvpRLUpd ~= INSTALL then
		bulletCls.pvpRLUpd = INSTALL

		function bulletCls.update(self, dt, ...)
			local w = self.weapon

			if not (on() and w and w.getID and pvp.rlIsGun(w:getID()) and self.active) then
				return origUpd(self, dt, ...)
			end

			pvp.rlBullets[self] = true

			-- Grow and Timed Detonation stay what the bullet was fired with, whoever blocks it.
			self.rlGrowN = self.rlGrowN or countOf(w.owner, "grow")
			self.rlTimedN = self.rlTimedN or countOf(w.owner, "timed")

			-- Damage falloff (the Shotgun, Tim 2026-11-23): gone once its damage reaches 0 (pvp.rlPelletFade).
			self.rlAge = (self.rlAge or 0) + dt

			if pvp.rlPelletFade(self) <= 0 then
				self:makeInactive()

				return
			end

			--@iv2 start
			if self.rlGrowN > 0 and (self.rlGrowD or 0) < K.GROW_MAX then
			--@iv2 end
			--@iv3 start
			-- Not inside a wall (DRILL): the drill sets the damage there, and the distance doesn't count toward GROW_MAX.
			if self.rlGrowN > 0 and (self.rlGrowD or 0) < K.GROW_MAX and not self.rlDrilling then
			--@iv3 end
				local step = (self.speed or 0) * (self.speedMult or 1) * dt
				local f = math.exp(K.GROW_RATE * self.rlGrowN * step)

				self.rlGrowD = (self.rlGrowD or 0) + step
				self:setDamage((self.damage or 0) * f, (self.gibDamage or 0) * f)
			end

			-- Size by damage, every bullet: ROUNDS' trail width (ScaleTrailFromDamage: (1 + damage / base) / 2) growing 1.5x
			-- as fast (Tim 2026-11-08), against a plain 50. Drawn only: ROUNDS' hit radius barely moves with damage, so hits stay.
			local size = math.max(0.35, math.min(4, 1 + ((self.damage or 35) * outMult(netOf(w.owner)) / 35 - 1) * 1.0))

			-- Every Rogue bullet 50% bigger on top (Tim 2026-11-08); Grow 30% more per card, Big Bullets 20%.
			self.rlBigN = self.rlBigN or countOf(w.owner, "big")
			size = size * 1.5 * 1.3 ^ self.rlGrowN * 1.2 ^ self.rlBigN
			self.scaleX, self.scaleY = (bulletCls.scaleX or 1) * size, (bulletCls.scaleY or 1) * size
			self.tracerSize, self.rlSized = (bulletCls.tracerSize or 8) * size, true

			--@iv2 start
			-- DRILL: up to DRILL_WALL units through each wall at DRILL_SPEED, then full speed again. Out of depth
			-- part way (rlDrillLen short): it stops inside the wall.
			--@iv2 end
			--@iv3 start
			-- DRILL: through the wall losing damage with every unit, slower the weaker it gets, then its own speed again.
			-- Out of damage part way (rlDrillStop): it dies inside the wall.
			--@iv3 end
			if self.rlDrilling then
				self.rlDrillGone = (self.rlDrillGone or 0) + (self.speed or 0) * (self.speedMult or 1) * dt

				--@iv2 start
				if self.rlDrillGone >= (self.rlDrillLen or DRILL_WALL) then
					self.rlDrilling = nil
				--@iv2 end
				--@iv3 start
				local d0 = self.rlDrillD0 or self.damage or 0
				local d = math.max(K.DRILL_MIN, pvp.rlDrillAfter(d0, self.rlDrillGone * (self.rlDrillMult or 1)))

				self:setDamage(d, (self.rlDrillG0 or 0) * d / math.max(1, d0))
				self:setSpeed((self.rlDrillSpeed or self.speed) / (1 + pvp.rlDrillSlow(d)))

				if self.rlDrillGone >= (self.rlDrillLen or DRILL_WALL) then
					self.rlDrilling = nil
					self.rlDrillUsed = (self.rlDrillUsed or 0) + self.rlDrillGone * (self.rlDrillMult or 1)
				--@iv3 end

					if self.rlDrillStop then
						self:makeInactive()

						return
					end

					self:setSpeed(self.rlDrillSpeed or self.speed)
				end
			end

			local pz = self.rlPause

			if pz then
				local t = now()

				-- Locks on the target SMART_LOCK into the wait; after that the aim only creeps toward where the
				-- target is now, SMART_FOLLOW degrees at most over the rest of the wait: smart, but dodgeable.
				if not pz.la and t >= pz.at - SMART_WAIT + SMART_LOCK and pz.p then
					pz.tx, pz.ty = pz.p.x, pz.p.y
					pz.la = math.deg(math.atan2(pz.ty - self.y, pz.tx - self.x))
					pz.cur, pz.lockAt = pz.la, t
				elseif pz.la and pz.p and up(pz.p) then
					local want = math.deg(math.atan2(pz.p.y - self.y, pz.p.x - self.x))
					local rate = SMART_FOLLOW / math.max(0.05, SMART_WAIT - SMART_LOCK)
					local diff = ((want - pz.cur + 180) % 360) - 180
					local step = math.max(-rate * dt, math.min(rate * dt, diff))
					local off = ((pz.cur + step - pz.la + 180) % 360) - 180

					pz.cur = pz.la + math.max(-SMART_FOLLOW, math.min(SMART_FOLLOW, off))
				end

				if t < pz.at then
					return
				end

				self.rlPause = nil

				local aim = pz.cur

				if not aim and pz.p then
					aim = math.deg(math.atan2(pz.p.y - self.y, pz.p.x - self.x))
				end

				if aim then
					local wobble = 0.5 * (w.spread or 0)

					local r = self.rlSeed and not pvp.rlSyncOff and draw(self.rlSeed, self.rlIdx * 8 + 3, self.ricochet or 0) or math.random()

					self:setAngle(aim + (wobble > 0 and (r * 2 - 1) * wobble or 0))
				end
			end

			-- Block: a bullet reaching a blocking player turns straight back and is theirs now, on every screen (ROUNDS'
			-- Block.blocked). It restarts the window; it can be blocked again by someone else, or by its shooter. It keeps
			-- its damage (a hit multiplies by the attacker's cards, the blocker now: divided out here), and a DRILL bullet
			-- stays one, with its full depth again.
			for bn, untilT in pairs(pvp.rlBlockUntil) do
				local p = now() < untilT and c.players.api.actorFor(bn)

				if p and p.x and up(p) and self.rlParriedBy ~= p and (w.owner ~= p or now() - (self.rlBorn or 0) > K.BLOCK_OWN_AGE)
					and (self.x - p.x) ^ 2 + (self.y - p.y) ^ 2 < (RADIUS * sizeOf(bn) + 20) ^ 2 then
					local from = netOf(w.owner)
					local g = rogueOf(p)

					-- Back exactly as it was shot (Tim 2026-11-23: blocked bullets hit with the blocker's knockback): it keeps
					-- the damage, knockback and cards of whoever fired it (rlStatsFrom, read by mode.hurt on the screen it
					-- hits); the blocker only takes it over for the credit. Its own line reversed, off by the firing gun's
					-- inaccuracy (w.spread: the gun's spread with its owner's accuracy cards), seeded: every screen agrees.
					self.rlStatsFrom = self.rlStatsFrom or from

					local r = self.rlSeed and not pvp.rlSyncOff and draw(self.rlSeed, self.rlIdx * 8 + 4, self.rlParries or 0) or math.random()

					self.rlParries = (self.rlParries or 0) + 1
					self.rlParryDev = (r * 2 - 1) * (w.spread or 0) * 0.5
					self.rlDrillCards = self.rlDrillCards or countOf(w.owner, "drill")
					--@iv2 start
					self.rlDrillQ = self.rlDrillQ or countOf(w.owner, "quick")
					self.rlDrillLeft = nil
					--@iv2 end
					self.rlEmpower = nil -- ROUNDS: a blocked bullet doesn't set off the shooter's block cards
					self.rlSwap = nil
					self.rlParriedBy = p
					self:setAngle(self.angle + 180 + (self.rlParryDev or 0))

					if g then
						self.weapon, self.firer = g, p
					end

					pvp.rlBlockUntil[bn] = now() + K.BLOCK_WINDOW * glitchOf(bn).window
					localFx({ k = "blocked", x = self.x, y = self.y, n = bn })

					if bn == c.net.session.myId() then
						pvp.rlBlockedBullet(from)
					end

					break
				end
			end

			-- Big Bullets: on the shooter's screen (where hits are decided) anyone but the shooter within BIG_REACH per card
			-- of the bullet's body takes the hit, walls or not, as if the bullet had touched them.
			-- Checked along the path since last frame (a bullet moves ~20 units a frame).
			local px, py = self.rlPrevX or self.x, self.rlPrevY or self.y

			self.rlPrevX, self.rlPrevY = self.x, self.y

			if self.rlBigN > 0 and w.owner == c_players1() then
				local reach = K.BIG_REACH * self.rlBigN
				local sx, sy = self.x - px, self.y - py
				local len2 = sx * sx + sy * sy

				for _, p in ipairs(c.players.api.all()) do
					local r = RADIUS * scaleOf(p) + reach
					local u = len2 > 0 and p.x and math.max(0, math.min(1, ((p.x - px) * sx + (p.y - py) * sy) / len2)) or 1
					local cx, cy = px + sx * u, py + sy * u

					if p ~= w.owner and up(p) and p.x and (p.x - cx) ^ 2 + (p.y - cy) ^ 2 < r * r then
						local a = math.rad(self.angle or 0)

						pcall(self._onHitBullet, self, p, { x = self.x, y = self.y, xNormal = -math.cos(a), yNormal = -math.sin(a), angle = a + math.pi })

						if not self.active then
							return
						end

						break
					end
				end
			end

			-- Homing: up to 1 degree a step toward the nearest enemy in a HOME_CONE*2 cone ahead, in sight.
			if countOf(w.owner, "homing") > 0 then
				self.rlHomeT = (self.rlHomeT or 0) + dt

				while self.rlHomeT >= HOME_RATE do
					self.rlHomeT = self.rlHomeT - HOME_RATE

					local best, bestD, bestDiff
					local cone = HOME_CONE + K.HOME_CONE_MORE * (countOf(w.owner, "homing") - 1)

					-- Everyone in the cone, the shooter too: walking in front of your own homing bullets is a risk.
					for _, p in ipairs(c.players.api.all()) do
						if up(p) then
							local d = (p.x - self.x) ^ 2 + (p.y - self.y) ^ 2
							local diff = ((math.deg(math.atan2(p.y - self.y, p.x - self.x)) - self.angle + 180) % 360) - 180

							if math.abs(diff) <= cone and d <= HOME_RANGE ^ 2 and (not bestD or d < bestD) then
								local okW, blocked = pcall(sightBlocked, self.x, self.y, p.x, p.y)

								if okW and not blocked then
									best, bestD, bestDiff = p, d, diff
								end
							end
						end
					end

					-- 20% faster while it has someone (speedMult: what the bullet flies at, its speed stays for hits).
					if (best ~= nil) ~= (self.rlHomeSees == true) then
						self.speedMult = (self.speedMult or 1) * (best and 1.2 or 1 / 1.2)
					end

					self.rlHomeSees = best ~= nil
					self.rlHomeTarget = best

					if best then
						-- 10% weaker after each bounce, so homing ricochets don't chase forever.
						local lim = (HOME_TURN + HOME_TURN_MORE * (countOf(w.owner, "homing") - 1)) * 0.9 ^ (self.ricochet or 0)
						local turn = math.max(-lim, math.min(lim, bestDiff))

						self:setAngle(self.angle + turn)
					end
				end
			end

			pcall(pvp.rlBulletLamps, self)

			return origUpd(self, dt, ...)
		end
	end

	-- Never unarmed in Roguelike (Tim 2026-11-07): H, the number keys / weapon wheel and the holster itself do nothing
	-- while a match is on (mode.tick also puts the Rogue back in hand if anything else took it away).
	for _, fn in ipairs({ "handleWeaponHolster", "attemptSelectWeapon", "showWeaponSelection" }) do
		local orig = playerActor[fn]

		if orig and not (playerActor.pvpRLNoSwap or {})[fn] then
			playerActor.pvpRLNoSwap = playerActor.pvpRLNoSwap or {}
			playerActor.pvpRLNoSwap[fn] = true

			playerActor[fn] = function(self, ...)
				if on() and rogueOf(self) then
					return true -- consumed: the key does nothing
				end

				return orig(self, ...)
			end
		end
	end

	local origHolster = playerActor.holsterWeapon

	if origHolster and playerActor.pvpRLHolster ~= INSTALL then
		playerActor.pvpRLHolster = INSTALL

		function playerActor.holsterWeapon(self, ...)
			local w = self.weapon

			if on() and w and w.getID and pvp.rlIsGun(w:getID()) then
				return
			end

			return origHolster(self, ...)
		end
	end

	-- Glitches, this screen's player: inverted movement keys, the mouse jumping on a left click, reload going prone.
	local origIsMoving, origClick, origReload = playerActor.isMoving, playerActor.handleMouseClick, playerActor.attemptReload

	if origIsMoving and origClick and origReload and playerActor.pvpRLGlitch ~= INSTALL then
		playerActor.pvpRLGlitch = INSTALL

		local MS = playerActor.MOVE_STATE or {}
		local FLIP = {}

		if MS.FORWARD then
			FLIP = { [MS.FORWARD] = MS.BACK, [MS.BACK] = MS.FORWARD, [MS.LEFT] = MS.RIGHT, [MS.RIGHT] = MS.LEFT }
		end

		function playerActor.isMoving(self, s, ...)
			if pvp.rlInvUntil and FLIP[s] and now() < pvp.rlInvUntil and self == c_players1() then
				return origIsMoving(self, FLIP[s], ...)
			end

			return origIsMoving(self, s, ...)
		end

		function playerActor.handleMouseClick(self, button, ...)
			if button == 1 and self == c_players1() and pvp.rlGlitchClick then
				c.log.guard("glitch click", pvp.rlGlitchClick)
			end

			return origClick(self, button, ...)
		end

		function playerActor.attemptReload(self, ...)
			if self == c_players1() and pvp.rlGlitchReload and self.inputEnabled and not self.dead then
				local ok, took = pcall(pvp.rlGlitchReload, self)

				if ok and took then
					return
				end
			end

			return origReload(self, ...)
		end
	end

	-- Swift: +20% move speed per card, for every player (copies move with their owner's speed too).
	local origMove = playerActor.updateMoveSpeed

	if origMove and playerActor.pvpRLMove ~= INSTALL then
		playerActor.pvpRLMove = INSTALL

		function playerActor.updateMoveSpeed(self, ...)
			origMove(self, ...)

			local n = countOf(self, "swift")
			local gs = (on() and glitchOf(netOf(self)).speed or 1) * 0.9 ^ countOf(self, "huge") * (on() and pvp.rlFireSlow(self, now()) or 1)

			-- Glitch freeze (own player): standing in the open, stuck for a moment.
			if self == c_players1() and now() < (pvp.rlFreezeUntil or 0) then
				gs = 0
			end

			if (n > 0 or gs ~= 1) and self.moveSpeed then
				self.moveSpeed = self.moveSpeed * 1.2 ^ n * gs
				self.topSpeed = self.topSpeed and self.topSpeed * 1.2 ^ n * gs
			end

			-- Squeezing through a gap too small for this body.
			if self.rlSqueezeK and self.moveSpeed then
				self.moveSpeed = self.moveSpeed * self.rlSqueezeK
				self.topSpeed = self.topSpeed and self.topSpeed * self.rlSqueezeK
			end

			-- Slow: at most SLOW_MAX of the speed.
			local sl = on() and pvp.rlSlow[netOf(self)]

			if sl and self.moveSpeed then
				local k = 1 - math.min(K.SLOW_MAX, sl.s)

				self.moveSpeed = self.moveSpeed * k
				self.topSpeed = self.topSpeed and self.topSpeed * k
			end
		end
	end

	-- DRILL: a hit on something solid measures the wall ahead (MOLE.through). Depth enough for all of it (an object,
	-- mult DRILL_OBJECT, costs half): the bullet drills slowly through and out, its sparks dying down just before
	-- (rl_fx_flat). Not enough: it drills what it has and stops inside, sparking to the end. True: keep the bullet going.
	local function drillHit(bullet, w, mult)
		--@iv2 start
		-- Quickshot: +25% depth and +50% drill speed per card.
		-- A blocked bullet keeps what it was fired as (rlDrillCards / rlDrillQ), not what the blocker has.
		local q = bullet.rlDrillQ or countOf(w.owner, "quick")

		bullet.rlDrillLeft = bullet.rlDrillLeft or DRILL_UNITS * (bullet.rlDrillCards or countOf(w.owner, "drill")) * (1 + 0.25 * q)

		--@iv2 end
		if bullet.rlDrilling then
			return true
		end

		--@iv2 start
		if bullet.rlDrillLeft < 0.5 then
		--@iv2 end
		--@iv3 start
		local d = bullet.damage or 0
		local reach = math.max(pvp.rlDrillReach(d), pvp.rlDrillMinUnits(bullet.rlDrillFired or d) - (bullet.rlDrillUsed or 0)) / mult

		bullet.rlDrillFired = bullet.rlDrillFired or d -- the minimum goes by the damage it entered its first wall with

		if reach < 0.5 then
		--@iv3 end
			return false
		end

		local a = math.rad(bullet.angle or 0)
		local dx, dy = math.cos(a), math.sin(a)
		--@iv2 start
		local reach = bullet.rlDrillLeft / mult
		--@iv2 end
		local thick = bullet.x and MOLE.through(bullet.x, bullet.y, dx, dy, reach)

		if thick then
			bullet.rlDrillLen, bullet.rlDrillStop = thick, nil
			bullet.rlDrillOut = { x = bullet.x + dx * thick, y = bullet.y + dy * thick }
			--@iv2 start
			bullet.rlDrillLeft = math.max(0, bullet.rlDrillLeft - thick * mult)
		else
			bullet.rlDrillLen, bullet.rlDrillStop, bullet.rlDrillOut = reach, true, nil
			bullet.rlDrillLeft = 0
			--@iv2 end
			--@iv3 start
		else
			bullet.rlDrillLen, bullet.rlDrillStop, bullet.rlDrillOut = reach, true, nil
			--@iv3 end
		end

		bullet.rlDrilling, bullet.rlDrillSpeed, bullet.rlDrillGone = true, bullet.speed, 0
		--@iv2 start
		bullet:setSpeed(DRILL_SPEED * (1 + 0.5 * q) / (bullet.speedMult or 1))
		--@iv2 end
		--@iv3 start
		bullet.rlDrillD0, bullet.rlDrillG0, bullet.rlDrillMult = d, bullet.gibDamage or 0, mult
		bullet:setSpeed(bullet.speed / (1 + pvp.rlDrillSlow(d)))
		--@iv3 end

		return true
	end

	local function drills(bullet)
		local w = type(bullet) == "table" and bullet.weapon

		return on() and w and w.getID and pvp.rlIsGun(w:getID()) and (bullet.rlDrillCards or countOf(w.owner, "drill")) > 0 and w
	end

	-- A Rogue bullet's own damage counts (the game reads the gun's, so Grow, a block and bounces changed nothing).
	-- Timed Detonation: a bullet ending leaves its bomb, sent by the screen whose bullet it is.
	local origBulletDamage, origInactive = bulletCls and bulletCls.getDamage, bulletCls and bulletCls.makeInactive

	if origBulletDamage and bulletCls.pvpRLDmg ~= INSTALL then
		bulletCls.pvpRLDmg = INSTALL

		function bulletCls.getDamage(self, ...)
			local w = self.weapon

			if on() and self.damage and w and w.getID and pvp.rlIsGun(w:getID()) then
				return self.damage * pvp.rlPelletFade(self)
			end

			return origBulletDamage(self, ...)
		end

		-- Empower's block cards: the first thing the bullet hits (a bounce or a drill goes on without them), else where it
		-- ends. A little back along its path, as ROUNDS, so walls don't hide the spot from itself.
		local function empowerLand(self)
			local w, em = self.weapon, self.rlEmpower

			if em and not em.done and on() and pvp.phase == "live" and w and w.owner == c.players[1] then
				local a = math.rad(self.angle or 0)

				em.done = true
				pvp.rlEmpowerLand(self.x - math.cos(a) * 3, self.y - math.sin(a) * 3)
			end
		end

		-- Timed Detonation: a bomb a little back from this spot. Damage and range follow the bullet's damage.
		-- Real damage: the bullet's (cards, Grow, pellet fade) x 0.9 a card (outMult). Hitting a player: stuck on them.
		local function dropBomb(self, stuck)
			local w, n = self.weapon, self.rlTimedN

			if n and n > 0 and on() and pvp.phase == "live" and w and w.owner == c.players[1] then
				local a = math.rad(self.angle or 0)
				local dmg = (self.damage or 35) * pvp.rlPelletFade(self) * outMult(netOf(w.owner))

				self.rlBombed = true
				sendFx({ k = "bomb", x = self.x - math.cos(a) * 3, y = self.y - math.sin(a) * 3, s = 0.5 + dmg / 55 * 0.5,
					y2 = dmg, e = stuck and netOf(stuck) or nil,
					-- The range leaves out the extra cards' -10% damage; each extra card +70% range.
					x2 = K.BOMB_RADIUS * math.max(0.4, math.min(3, dmg / 0.9 ^ (n - 1) / K.BOMB_REF)) * (1 + (n - 1) * 0.7) })
			end
		end

		local origSurface = bulletCls.onHitSurface

		-- Every surface: each bounce, a drill going in (not while already inside).
		function bulletCls.onHitSurface(self, ...)
			empowerLand(self)

			-- Body Swap: only the shooter's screen asks; the target's screen answers, so a block or a dodge there wins.
			local fixture = ...
			local hitObj = self.rlSwap and fixture and fixture.getUserData and fixture:getUserData()
			local shooter = self.weapon and self.weapon.owner

			if hitObj and shooter == c.players[1] and on() and c.players.api.isCoopPlayer(hitObj) and hitObj ~= shooter
				and type(self.rlSwap) == "table" and not self.rlSwap[hitObj] then
				self.rlSwap[hitObj] = true
				self.rlSwap = nil
				session.send({ t = "prsw", to = netOf(hitObj), x = shooter.x, y = shooter.y }, true)
			end

			if not self.rlDrilling then
				local u = fixture and fixture.getUserData and fixture:getUserData()

				dropBomb(self, c.players.api.isCoopPlayer(u) and u ~= shooter and u or nil)
			end

			return origSurface(self, ...)
		end

		function bulletCls.makeInactive(self, ...)
			local w = self.weapon
			local n = self.rlTimedN

			empowerLand(self)

			-- Ended without hitting anything: its bomb goes here instead.
			if n and n > 0 and not self.rlBombed then
				dropBomb(self)
			end

			return origInactive(self, ...)
		end
	end

	-- Objects (crates, tables, doors, props): every non-wall hit goes through bullet._onHitBullet. Not players or
	-- NPCs (they take the hit), not walls (their own hook below), not the invisible map edge. Walls arrive here as the
	-- world's wall-fixture wrapper (WALL = true, .wall = the class): without that check every wall bounced twice
	-- (Tim 2026-11-07: Ricochet bullets died on the first wall).
	local origObjHit = bulletCls and bulletCls._onHitBullet

	if origObjHit and bulletCls.pvpRLObj ~= INSTALL then
		bulletCls.pvpRLObj = INSTALL

		function bulletCls._onHitBullet(self, obj, ...)
			local w = drills(self)

			if w and type(obj) == "table" and not (obj.ACTOR or obj.PLAYER or obj.WALL or obj.class == "invisible_wall")
				and not (G.walls and G.walls.defaultWallClass and obj.onHitBullet == G.walls.defaultWallClass.onHitBullet) then
				-- As the original: the object's own hit (gibs, sound; true = the bullet passes anyway), then drill
				-- where the original would stop the bullet. (Drill bullets never bounce.)
				local ok, keep = pcall(obj.onHitBullet, obj, self, ...)

				if ok then
					if not keep and not drillHit(self, w, DRILL_OBJECT) then
						self:makeInactive()
					end

					return
				end
			end

			-- Ricochet / Smart Bounce: doors and objects bounce like walls (the same reflection as walls.onHitBullet).
			-- A door takes the hit on only half the bounces (Tim: doors last a little longer). Heavy Rounds: doors take
			-- +100% per card.
			local rw = self.weapon
			local rogue = on() and rw and rw.getID and pvp.rlIsGun(rw:getID())
			local data = ...

			if rogue and type(obj) == "table" and not (obj.ACTOR or obj.PLAYER or obj.WALL or obj.class == "invisible_wall")
				and not (G.walls and G.walls.defaultWallClass and obj.onHitBullet == G.walls.defaultWallClass.onHitBullet) then
				local door = isDoor(obj)

				if door and countOf(rw.owner, "heavy") > 0 then
					pcall(obj.takeDoorDamage, obj, (self.damage or 0) * countOf(rw.owner, "heavy"))
				end

				if countOf(rw.owner, "ricochet") + countOf(rw.owner, "smart") > 0 and type(data) == "table" and data.xNormal
					and self:canRicochet() then
					if door and math.random() < 0.5 then
						pcall(obj.takeDoorDamage, obj, self.damage or 0)
					elseif not door then
						pcall(obj.onHitBullet, obj, self, data)
					end

					local nrm = math.atan2(data.yNormal, data.xNormal)
					local diff = (nrm - (self.angleRad or 0) + math.pi) % (2 * math.pi) - math.pi
					local sign = diff < 0 and -1 or 1

					self:onRicochet(diff - sign * math.pi / 2)

					return
				end
			end

			return origObjHit(self, obj, ...)
		end
	end

	-- Ricochet: a bullet from someone with the card bounces off any wall at any angle (the game only bounces shallow hits).
	local wall = G.walls and G.walls.defaultWallClass
	local origWallHit = wall and wall.onHitBullet

	if origWallHit and wall.pvpRL ~= INSTALL then
		wall.pvpRL = INSTALL

		function wall.onHitBullet(self, bullet, ...)
			local w = type(bullet) == "table" and bullet.weapon

			c.log.guard("mole bullet", pvp.rlMoleBullet, bullet)

			-- DRILL: the bullet goes on into the wall, slowly, while it has wall left to drill (bullet.update below).
			if drills(bullet) then
				if drillHit(bullet, w, 1) then
					return true
				end

				return origWallHit(self, bullet, ...)
			end

			if not (w and w.getID and pvp.rlIsGun(w:getID()) and countOf(w.owner, "ricochet") + countOf(w.owner, "smart") > 0) then
				return origWallHit(self, bullet, ...)
			end

			local had = rawget(self, "ricochetAng")

			rawset(self, "ricochetAng", math.rad(180))

			local r = { pcall(origWallHit, self, bullet, ...) }

			rawset(self, "ricochetAng", had)

			if not r[1] then
				error(r[2], 0)
			end

			return unpack(r, 2)
		end
	end
end


-- Drawing ---------------------------------------------------------------------------------------------------------

local rgbOf = S.rgbOf
-- Card colour bands by what the card changes.
local KIND = {
	body = { 0.78, 0.32, 0.29, "BODY" },
	gun = { 0.86, 0.67, 0.28, "GUN" },
	fight = { 0.60, 0.40, 0.86, "FIGHT" },
}

local function ease(t)
	t = math.max(0, math.min(1, t))

	return 1 - (1 - t) ^ 3
end

-- Words onto lines no wider than w at scale k.
local function wrap(L, str, w, k)
	local lines, cur = {}, ""

	for word in str:gmatch("%S+") do
		local try = cur == "" and word or (cur .. " " .. word)

		if cur ~= "" and L.textOf(try):getWidth() * k > w then
			lines[#lines + 1] = cur
			cur = word
		else
			cur = try
		end
	end

	if cur ~= "" then
		lines[#lines + 1] = cur
	end

	return lines
end

-- Whole-number scale (the pixel font stays sharp), down to 1, so str fits w.
local function fit(L, str, k, w)
	local tw = L.textOf(str):getWidth()

	while k > 1 and tw * k > w do
		k = k - 1
	end

	return k
end

local function centred(L, str, cx, y, k, color, a)
	local t = L.textOf(str)

	L.text(str, cx - t:getWidth() * k / 2, y, k, color, a)

	return t:getHeight() * k
end

-- One card face. o: { hover, have, key, a (alpha) }.
-- A card's text. Glitch cards add a sample roll whose numbers flicker (frame f: a new one every 0.1 s).
local function faceText(cd, f)
	if not cd.glitch then
		return T(cd.text)
	end

	local roll = pvp.rlGlitchRoll(cd.id, function(i)
		return draw(f + 1, 3, i)
	end)

	return T(cd.text) .. " " .. T("Like: %s", glitchLine(roll))
end

local function drawFace(L, cd, x, y, cw, ch, u, o)
	-- Glitch cards jitter sideways now and then.
	local gf = math.floor(now() * 10)

	if cd.glitch and draw(gf + 1, 5, 1) < 0.3 then
		x = x + (draw(gf + 1, 5, 2) - 0.5) * 8 * u
	end

	local g = G.love.graphics
	local kd = KIND[cd.kind] or KIND.gun
	local kr, kg, kb = kd[1], kd[2], kd[3]
	local a = o.a or 1
	local kB = math.max(1, L.small())
	local kN = fit(L, T(cd.name), L.k(), cw - 20 * u)
	local band = 26 * u
	local dark = { 0.08, 0.08, 0.1 }
	-- Rarity: rare a blue edge and glow, legendary a gold one plus a shine.
	--@iv2 start
	local glow = cd.tier == "l" and { 0.95, 0.78, 0.3 } or cd.tier == "r" and { 0.45, 0.7, 1 } or nil

	if glow then
		local pulse = cd.tier == "l" and (0.75 + 0.25 * math.sin(now() * 3)) or 1
	--@iv2 end
	--@iv3 start
	local glow = cd.tier == "m" and { 0.85, 0.45, 1 } or cd.tier == "l" and { 0.95, 0.78, 0.3 } or cd.tier == "r" and { 0.45, 0.7, 1 } or nil

	if glow then
		local pulse = (cd.tier == "l" or cd.tier == "m") and (0.75 + 0.25 * math.sin(now() * 3)) or 1
	--@iv3 end

		for i = 4, 1, -1 do
			local o = i * 3 * u

			g.setColorRaw(glow[1], glow[2], glow[3], 0.07 * pulse * a)
			g.rectangle("fill", x - o, y - o + 2 * u, cw + o * 2, ch + o * 2)
		end
	end

	g.setColorRaw(0.07, 0.08, 0.10, 0.94 * a)
	g.rectangle("fill", x, y, cw, ch)

	if o.hover then
		g.setColorRaw(kr, kg, kb, 0.12 * a)
		g.rectangle("fill", x, y, cw, ch)
	end

	g.setColorRaw(kr, kg, kb, 0.92 * a)
	g.rectangle("fill", x, y, cw, band)

	--@iv2 start
	local tierName = cd.tier == "l" and "LEGENDARY" or cd.tier == "r" and "RARE" or nil
	--@iv2 end
	--@iv3 start
	local tierName = cd.tier == "m" and "MYTHIC" or cd.tier == "l" and "LEGENDARY" or cd.tier == "r" and "RARE" or nil
	--@iv3 end
	local tag = T(kd[4]) .. (tierName and ("  " .. T(tierName)) or "")

	L.text(tag, x + 10 * u, y + (band - L.textOf(tag):getHeight() * kB) / 2, kB, dark, a)

	if o.key then
		local kt = tostring(o.key)

		L.text(kt, x + cw - 10 * u - L.textOf(kt):getWidth() * kB, y + (band - L.textOf(kt):getHeight() * kB) / 2, kB, dark, a)
	end

	local cx = x + cw / 2
	local ty = y + band + 22 * u

	if cd.glitch then
		centred(L, T(cd.name), cx - 2 * u, ty - 2 * u, kN, { 1, 0.2, 0.7 }, 0.7 * a)
		centred(L, T(cd.name), cx - 2 * u, ty + 2 * u, kN, { 0.2, 0.55, 1 }, 0.7 * a)
	end

	-- A starting weapon shows its gun instead of a title (Tim 2026-11-22), as tall as two title lines.
	local art = pvp.RL_GUNCARD[cd.id] and pvp.rlGunArt(pvp.RL_GUNCARD[cd.id])

	if art then
		local boxH = L.textOf("Ag"):getHeight() * kN * 2
		local sc = math.min((cw - 30 * u) / art.w, boxH / art.h)

		sc = sc >= 1 and math.floor(sc) or sc -- whole-number upscales keep the pixel art sharp
		g.setColorRaw(1, 1, 1, a)
		g.draw(art.img, art.quad, math.floor(cx - art.w * sc / 2), math.floor(ty + (boxH - art.h * sc) / 2), 0, sc, sc)
		ty = ty + boxH + 12 * u
	else
		ty = ty + centred(L, T(cd.name), cx, ty, kN, o.hover and { kr, kg, kb } or "white", a) + 12 * u
	end

	g.setColorRaw(kr, kg, kb, 0.7 * a)
	g.rectangle("fill", cx - 30 * u, ty, 60 * u, math.max(1, 2 * u))
	ty = ty + 14 * u

	for _, line in ipairs(wrap(L, faceText(cd, gf), cw - 28 * u, kB)) do
		ty = ty + centred(L, line, cx, ty, kB, "white", a) + 3 * u
	end

	if (o.have or 0) > 0 then
		centred(L, T("OWNED x%d", o.have), cx, y + ch - 14 * u - L.textOf("A"):getHeight() * kB, kB, "gold", a)
	end

	--@iv2 start
	-- Legendary shine: a slanted light band crossing the card every 2.5 s (kept inside it with a scissor).
	if cd.tier == "l" then
	--@iv2 end
	--@iv3 start
	-- Legendary / mythic shine: a slanted light band crossing the card every 2.5 s (kept inside it with a scissor).
	if cd.tier == "l" or cd.tier == "m" then
	--@iv3 end
		local cycle = (now() % 2.5) / 2.5
		local sx = x - cw * 0.5 + cycle * cw * 2
		local ox, oy, ow, oh = g.getScissor()

		g.intersectScissor(math.floor(x), math.floor(y), math.ceil(cw), math.ceil(ch))
		g.setColorRaw(1, 0.95, 0.75, 0.14 * a)
		g.polygon("fill", sx, y, sx + cw * 0.18, y, sx - ch * 0.35 + cw * 0.18, y + ch, sx - ch * 0.35, y + ch)

		if ox then
			g.setScissor(ox, oy, ow, oh)
		else
			g.setScissor()
		end
	end

	--@iv2 start
	if (cd.tier == "l" or cd.tier == "r") and pvp.rlFxLib and pvp.rlFxLib.cardShine then
		pcall(pvp.rlFxLib.cardShine, g, x, y, cw, ch, cd.tier, now())
	--@iv2 end
	--@iv3 start
	if (cd.tier == "l" or cd.tier == "r" or cd.tier == "m") and pvp.rlFxLib and pvp.rlFxLib.cardShine then
		pcall(pvp.rlFxLib.cardShine, g, x, y, cw, ch, cd.tier == "m" and "l" or cd.tier, now())
	--@iv3 end
		g.setColorRaw(1, 1, 1, 1)
		g.setBlendMode("alpha")
	end

	g.setLineWidth(math.max(1, (o.hover and 3 or glow and 2 or 1) * u))

	if o.hover then
		g.setColorRaw(kr, kg, kb, a)
	elseif glow then
		g.setColorRaw(glow[1], glow[2], glow[3], 0.95 * a)
	else
		g.setColorRaw(1, 1, 1, 0.18 * a)
	end

	g.rectangle("line", x, y, cw, ch)
end

local function cardsLine(n)
	local parts = {}

	for _, cd in ipairs(CARDS) do
		local m = cd.tier ~= "g" and count(n, cd.id) or 0

		if m > 0 then
			parts[#parts + 1] = T(cd.name) .. (m > 1 and (" x" .. m) or "")
		end
	end

	return parts
end

local function cardSize(sw, sh, n)
	local u = sh / 720
	local gap = 18 * u
	local cw = math.min(220 * u, (sw - 32 - 3 * gap) / 4, (sw - 32 - ((n or 4) - 1) * gap) / (n or 4)) -- n: cards offered (a gun pick has 5)

	return u, cw, cw * 0.9, gap
end

-- How tall a card face must be for its text (name, rule, wrapped effect, owned line) at width cw.
local function faceHeight(L, cd, cw, u)
	local kB = math.max(1, L.small())
	local lh = L.textOf("Ag"):getHeight()
	local kN = fit(L, T(cd.name), L.k(), cw - 20 * u)
	-- A glitch card's sample roll changes length as it flickers: room for one more line.
	local lines = #wrap(L, faceText(cd, 0), cw - 28 * u, kB) + (cd.glitch and 1 or 0)

	return 26 * u + 22 * u + lh * kN * (pvp.RL_GUNCARD[cd.id] and 2 or 1) + 12 * u + 14 * u + lines * (lh * kB + 3 * u) + 14 * u + lh * kB + 16 * u
end

local function drawPicker(c, L, o)
	local g = G.love.graphics
	local sw, sh = g.getDimensions()
	local u, cw, ch, gap = cardSize(sw, sh, #o.offer)

	-- Every card as tall as the wordiest one offered, so no text runs out of a card.
	for _, id in ipairs(o.offer) do
		ch = math.max(ch, faceHeight(L, CARD[id], cw, u))
	end

	local total = cw * #o.offer + gap * (#o.offer - 1)
	local x0, y0 = (sw - total) / 2, (sh - ch) / 2 + 10 * u
	local mx, my = G.love.mouse.getPosition()
	local me = c.net.session.myId()
	local kB = math.max(1, L.small())
	local open = now() - o.at
	local leftT = math.max(0, PICK_TIME - open)
	local lineH = L.textOf("A"):getHeight() * kB

	g.setColorRaw(0, 0, 0, 0.62 * ease(open / 0.25))
	g.rectangle("fill", 0, 0, sw, sh)

	local ty = y0 - 120 * u

	ty = ty + centred(L, T(o.gun and "PICK YOUR WEAPON" or "PICK A CARD"), sw / 2, ty, L.k() + 1, "accent") + 6 * u
	centred(L, o.gun and T("Your starting weapon: your cards work on it") or (pvp.kit and pvp.kit.fresh) and T("New game: everyone starts with one card") or T("You lost the round: take one card"),
		sw / 2, ty, kB, "white")

	-- Time left: a bar under the header, only for the last TIMER_SHOWN seconds (no rush at first), red for the last 5.
	if leftT <= TIMER_SHOWN then
		local bw, bh, by = 300 * u, 5 * u, y0 - 40 * u
		local ar, ag, ab = L.color("accent")

		if leftT <= 5 then
			ar, ag, ab = 0.85, 0.25, 0.22
		end

		g.setColorRaw(0, 0, 0, 0.7)
		g.rectangle("fill", sw / 2 - bw / 2, by, bw, bh)
		g.setColorRaw(ar, ag, ab, 1)
		g.rectangle("fill", sw / 2 - bw / 2, by, bw * leftT / TIMER_SHOWN, bh)
		L.text(string.format("%d", math.ceil(leftT)), sw / 2 + bw / 2 + 8 * u, by + bh / 2 - lineH / 2, kB,
			leftT <= 5 and { ar, ag, ab } or "white")
	end

	o.rects = {}
	o.hover = nil

	for i in ipairs(o.offer) do
		local x = x0 + (i - 1) * (cw + gap)

		if mx >= x and mx <= x + cw and my >= y0 - 12 * u and my <= y0 + ch then
			o.hover = i
		end
	end

	for i, id in ipairs(o.offer) do
		local x = x0 + (i - 1) * (cw + gap)
		-- Cards slide up one after another as the picker opens; the hovered one lifts, the others dim.
		local e = ease((open - 0.07 * (i - 1)) / 0.3)
		local y = y0 + (1 - e) * 40 * u - (o.hover == i and 12 * u or 0)

		o.rects[i] = { x, y0 - 12 * u, cw, ch + 12 * u }
		drawFace(L, CARD[id], x, y, cw, ch, u, { hover = o.hover == i, have = count(me, id), key = i,
			a = e * ((o.hover and o.hover ~= i) and 0.75 or 1) })
	end

	local mine = cardsLine(me)
	local fy = y0 + ch + 22 * u

	centred(L, #mine > 0 and T("Your cards: %s", table.concat(mine, ", ")) or T("No cards yet"), sw / 2, fy, kB, "dim")
	centred(L, #o.offer == 5 and T("Click a card (or press 1, 2, 3, 4, 5)") or T("Click a card (or press 1, 2, 3, 4)"), sw / 2, fy + lineH + 8 * u, kB, "dim")
end

-- After picking, until the countdown: the card you took, small, at the top.
local function drawChosen(L, chosen)
	local sw, sh = G.love.graphics.getDimensions()
	local u, cw, ch = cardSize(sw, sh)
	local e = ease((now() - chosen.at) / 0.25)
	local s = 0.8
	local w = cw * s
	local h = math.max(ch * s, faceHeight(L, CARD[chosen.id], w, u * s))
	local x, y = (sw - w) / 2, 70 * u - (1 - e) * 20 * u

	centred(L, T("PICKED"), sw / 2, y - 26 * u, math.max(1, L.small()), "accent", e)
	drawFace(L, CARD[chosen.id], x, y, w, h, u * s, { a = e })
end

-- Hold Tab: a row per player (colour, name, wins as pips) and their cards as chips, wrapping onto more lines when
-- they don't fit. Hovering a chip shows what that card does, one at a time.
local function drawCards(L)
	local g = G.love.graphics
	local sw, sh = g.getDimensions()
	local u = sh / 720
	local k = math.max(1, L.small())
	local lh = L.textOf("Ag"):getHeight() * k
	local chipH, lineGap, rowGap = lh + 4 * u, 6 * u, 12 * u
	local ids = rosterIds()
	local pad = 14 * u
	local nameW = 0

	for _, n in ipairs(ids) do
		nameW = math.max(nameW, L.textOf(nameOf(n)):getWidth() * k)
	end

	-- After the colour bar, name and one pip per win needed (5, or 8 in a 2-player match); wider when that needs it.
	local pips = pvp.winsNeeded()
	local chipX = pad + 12 * u + nameW + 14 * u + pips * 9 * u + 12 * u
	local pw = math.min(sw - 32, math.max(640 * u, chipX + 260 * u))
	local right = pw - pad

	-- Layout first (rows grow with their chips), then draw.
	local rows, ph = {}, pad * 2 + lh + 10 * u

	for _, n in ipairs(ids) do
		local chips, cx, line = {}, chipX, 0

		for _, cd in ipairs(CARDS) do
			local m = cd.tier ~= "g" and count(n, cd.id) or 0

			if m > 0 then
				local label = T(cd.name) .. (m > 1 and (" x" .. m) or "")
				local w = L.textOf(label):getWidth() * k + 10 * u

				if cx + w > right and cx > chipX then
					cx, line = chipX, line + 1
				end

				chips[#chips + 1] = { cd = cd, m = m, label = label, x = cx, line = line, w = w }
				cx = cx + w + 6 * u
			end
		end

		-- At least two lines: the name, and the gun under it.
		local h = math.max((line + 1) * chipH + line * lineGap, 2 * lh + 2 * u)
		rows[#rows + 1] = { n = n, chips = chips, h = h }
		ph = ph + h + rowGap
	end

	ph = ph - rowGap

	-- Mid-screen: the top right holds the kill feed and damage card.
	local x, y = (sw - pw) / 2, math.max(60 * u, sh * 0.42 - ph / 2)
	local hint = T("Hover a card to see what it does")
	local mx, my = G.love.mouse.getPosition()
	local hover

	L.panel(x, y, pw, ph, 1, "ticks")
	L.text(T("CARDS"), x + pad, y + pad, k, "accent")
	L.text(hint, x + pw - pad - L.textOf(hint):getWidth() * k, y + pad, k, "dim")

	local ry = y + pad + lh + 10 * u

	for _, row in ipairs(rows) do
		local r, gg, b = rgbOf(row.n)
		local cx = x + pad

		g.setColorRaw(r, gg, b, 1)
		g.rectangle("fill", cx, ry, 4 * u, lh)
		cx = cx + 12 * u
		L.text(nameOf(row.n), cx, ry, k, "white")
		L.text(T(pvp.rlGunOf(row.n).name), cx, ry + lh, k, "gold")
		cx = cx + nameW + 14 * u

		local wins = pvp.entry(row.n).wins or 0

		for i = 1, pvp.winsNeeded() do
			if i <= wins then
				g.setColorRaw(0.86, 0.67, 0.28, 1)
			else
				g.setColorRaw(1, 1, 1, 0.18)
			end

			g.rectangle("fill", cx, ry + lh / 2 - 3 * u, 6 * u, 6 * u)
			cx = cx + 9 * u
		end

		for _, c in ipairs(row.chips) do
			local kd = KIND[c.cd.kind]
			local cxx, cy = x + c.x, ry - 2 * u + c.line * (chipH + lineGap)
			local on = mx >= cxx and mx <= cxx + c.w and my >= cy and my <= cy + chipH

			if on then
				hover = { c = c, x = cxx, y = cy, n = row.n }
			end

			-- Rarity as on the cards: rare a blue edge, legendary a gold one with a faint glow.
			--@iv2 start
			local edge = c.cd.tier == "l" and { 0.95, 0.78, 0.3 } or c.cd.tier == "r" and { 0.45, 0.7, 1 } or nil

			if c.cd.tier == "l" then
			--@iv2 end
			--@iv3 start
			local edge = c.cd.tier == "m" and { 0.85, 0.45, 1 } or c.cd.tier == "l" and { 0.95, 0.78, 0.3 } or c.cd.tier == "r" and { 0.45, 0.7, 1 } or nil

			if c.cd.tier == "l" or c.cd.tier == "m" then
			--@iv3 end
				g.setColorRaw(edge[1], edge[2], edge[3], 0.12 + 0.06 * math.sin(now() * 3))
				g.rectangle("fill", cxx - 3 * u, cy - 3 * u, c.w + 6 * u, chipH + 6 * u)
			end

			g.setColorRaw(kd[1], kd[2], kd[3], on and 0.55 or 0.25)
			g.rectangle("fill", cxx, cy, c.w, chipH)
			g.setColorRaw(kd[1], kd[2], kd[3], 1)
			g.rectangle("fill", cxx, cy, 2 * u, chipH)

			if edge then
				g.setLineWidth(math.max(1, u))
				g.setColorRaw(edge[1], edge[2], edge[3], 0.9)
				g.rectangle("line", cxx, cy, c.w, chipH)
			end
			L.text(c.label, cxx + 6 * u, cy + 2 * u, k, "white")
		end

		if #row.chips == 0 then
			L.text(T("No cards yet"), x + chipX, ry, k, "dim")
		end

		ry = ry + row.h + rowGap
	end

	-- The hovered card: its colour band, name and effect, under the chip (above it near the screen's bottom).
	if hover then
		local cd, kd = hover.c.cd, KIND[hover.c.cd.kind]
		local tw = 240 * u
		local text = T(cd.text)

		-- Glitch cards: what this player rolled this round, copy by copy.
		local total = cd.glitch and glitchTotal(hover.n, cd.id)

		if total then
			text = text .. " " .. T("This round: %s", glitchLine(total))
		end

		local lines = wrap(L, text, tw - 20 * u, k)
		local band = lh + 8 * u
		local th = band + 10 * u + #lines * (lh + 3 * u) + (hover.c.m > 1 and (lh + 6 * u) or 0) + 8 * u
		local tx = math.max(16, math.min(sw - 16 - tw, hover.x))
		local ty = hover.y + chipH + 6 * u

		if ty + th > sh - 16 then
			ty = hover.y - 6 * u - th
		end

		g.setColorRaw(0.07, 0.08, 0.10, 0.97)
		g.rectangle("fill", tx, ty, tw, th)
		g.setColorRaw(kd[1], kd[2], kd[3], 0.92)
		g.rectangle("fill", tx, ty, tw, band)
		L.text(T(cd.name), tx + 10 * u, ty + 4 * u, k, { 0.08, 0.08, 0.1 })

		local tag = T(kd[4])
		L.text(tag, tx + tw - 10 * u - L.textOf(tag):getWidth() * k, ty + 4 * u, k, { 0.08, 0.08, 0.1 })

		local ly = ty + band + 10 * u

		for _, line in ipairs(lines) do
			L.text(line, tx + 10 * u, ly, k, "white")
			ly = ly + lh + 3 * u
		end

		if hover.c.m > 1 then
			L.text(T("Stacked x%d", hover.c.m), tx + 10 * u, ly + 3 * u, k, "gold")
		end

		g.setLineWidth(math.max(1, u))
		g.setColorRaw(kd[1], kd[2], kd[3], 1)
		g.rectangle("line", tx, ty, tw, th)
	end
end

-- In the world: every Roguelike effect (rl_fx.lua and its rl_fx_*.lua parts), drawn after the frame.
local function drawBullets(c)
	local FXL = pvp.rlFxLib

	if FXL and FXL.draw then
		FXL.draw(c, G.love.graphics, camera.scaleX or 1)
	end
end

function mode.draw()
	local c = coop()
	local L = layoutOf()

	if not (c and L and game.worldObject) then
		return
	end

	local g = G.love.graphics
	local depth = g.getStackDepth()

	pcall(function()
		g.push("all")
		g.origin()
		g.setCanvas()
		g.setShader()
		g.setScissor()
		-- The fog of war's stencil can still be up and drops anything outside this player's view cone.
		g.setStencilTest()
		g.setBlendMode("alpha")

		local okG, errG = pcall(drawGlitch, c)

		if not okG and pvp.rlGlitchErr ~= errG then
			pvp.rlGlitchErr = errG
			c.log.info("pvp: glitch overlay failed: " .. tostring(errG))
		end

		g.setBlendMode("alpha")

		local okB, errB = pcall(drawBullets, c)

		if not okB and pvp.rlBulletsErr ~= errB then
			pvp.rlBulletsErr = errB
			c.log.info("pvp: bullet overlay failed: " .. tostring(errB))
		end

		if pvp.rlOpen and pvp.phase == "kits" then
			-- mode.drawTop draws it
		elseif G.love.keyboard.isDown("tab") or pvp.rlTabTest then
			drawCards(L)
		elseif pvp.rlChosen and pvp.phase == "kits" then
			drawChosen(L, pvp.rlChosen)
		end

		g.pop()
	end)

	while g.getStackDepth() > depth do
		g.pop()
	end
end

-- The picker, after co-op's HUD (pvp.lua calls drawTop once the layout has been flushed).
function mode.drawTop()
	local c = coop()
	local L = layoutOf()

	if not (c and L and game.worldObject and pvp.rlOpen and pvp.phase == "kits") then
		return
	end

	local g = G.love.graphics
	local depth = g.getStackDepth()

	pcall(function()
		g.push("all")
		g.origin()
		g.setCanvas()
		g.setShader()
		g.setScissor()
		-- The fog of war's stencil can still be up and drops anything outside this player's view cone.
		g.setStencilTest()
		g.setBlendMode("alpha")
		drawPicker(c, L, pvp.rlOpen)
		g.pop()
	end)

	while g.getStackDepth() > depth do
		g.pop()
	end
end

-- Generated gun sounds (rl_gunsound.lua + its data). Missing or broken: the Rogue keeps the nearest vanilla sounds.
do
	local okM, GSM = pcall(require, "gamemodes/rl_gunsound")
	local okD, GSD = pcall(require, "gamemodes/rl_gunsound_data")
	local c = coop()

	if okM and okD and type(GSM) == "table" and type(GSD) == "table" and G.love and G.love.sound and G.register and G.registered then
		GSM.init({ data = GSD, ffi = c and c.native and c.native.ffi })
		GSM.attach({
			love = G.love, sound = G.sound, register = G.register, registered = G.registered, template = "p89_fire",
			-- the game's own recordings for the ROUNDS-style layers (rl_gunsound.lua LAYER_DEFS)
			decode = function(path)
				local sd = G.love.sound.newSoundData(path)

				return function(i, c)
					return sd:getSample(i, c)
				end, sd:getSampleCount(), sd:getSampleRate(), sd:getChannelCount()
			end,
			now = function()
				return G.love.timer.getTime()
			end,
			log = function(msg)
				local cc = coop()

				if cc then
					cc.log.info(msg)
				end
			end,
		})
		pvp.rlGunSound = GSM
	else
		pvp.rlGunSound = nil
		local cc = coop()

		if cc then
			cc.log.info("pvp: gun sounds off: " .. tostring(okM and okD and "no sound API" or (not okM and GSM or GSD)))
		end
	end
end

-- Effects: the library (rl_fx.lua), what it may read from here, then its parts. A missing or broken part only
-- loses its own effects.
do
	local okL, FXL = pcall(require, "gamemodes/rl_fx")

	if okL and type(FXL) == "table" then
		FXL.env = {
			G = G,
			coop = coop,
			now = now,
			up = up,
			netOf = netOf,
			count = count,
			countOf = countOf,
			prone = prone,
			healthOf = healthOf,
			scaleOf = scaleOf,
			radiusOf = function(p)
				return (p and p.fixture and not p.fixture:isDestroyed() and p.fixture:getShape():getRadius()) or RADIUS * scaleOf(p)
			end,
			light = function(p)
				local ok, v = pcall(p.getRawVisibility, p)

				return ok and tonumber(v) and math.max(0, math.min(1, v)) or 0
			end,
			bullets = function()
				return pvp.rlBullets
			end,
			HOME_CONE = HOME_CONE,
			LUNGE_TIME = LUNGE_TIME,
			LAST_STAND = LAST_STAND,
			COMBO_TIME = COMBO_TIME,
			BIG_REACH = K.BIG_REACH,
			comboOf = function(n)
				return pvp.rlComboOf and pvp.rlComboOf[n]
			end,
			slowOf = pvp.rlSlowOf,
			blockFrac = pvp.rlBlockFrac,
			brawling = pvp.rlBrawling,
			-- A death of the game's own for that player: their character's frames, each with its own origin.
			corpseArt = function(i, n)
				local p = coop().players.api.actorFor(n)
				local variant = p and p.getAnimVariant and p:getAnimVariant()
				local key = tostring(i) .. "/" .. tostring(variant)

				pvp.rlCorpseArt = pvp.rlCorpseArt or {}

				if pvp.rlCorpseArt[key] == nil then
					pvp.rlCorpseArt[key] = false

					pcall(function()
						local deaths = G.playerActor.deathAnimations
						local d = deaths[math.max(1, math.min(#deaths, i or 1))]
						local images = G.registered.animationImages[d.id]
						local frames = variant and images.quadVars and images.quadVars[variant] or G.registered.animationFrames[d.id]
						local st = variant and G.quadLoader:getQuadObjectStructure(frames[1])
						local tex = st and st.texture or G.spriteBatchController:getContainer(images[#frames].frame):getTexture()
						local list = {}

						for f = 1, #frames do
							local _, _, w, h = frames[f]:getViewport()
							local off = images[f] and images[f].originOff

							list[f] = { quad = frames[f], ox = off and off[1] or w / 2, oy = off and off[2] or h / 2 }
						end

						-- The batch the game's own actors of this character draw through, so lighting and shadows apply
						-- (as actor_anim's _setupSpritebatchOverride).
						local sbc = G.spriteBatchController
						local main = sbc:getContainer(images.mainFrame)
						local sb = main

						if main:getTexture() ~= tex then
							local id = main:getID() .. tostring(tex)

							sb = sbc:getContainer(id)

							if not sb then
								sb = G.render:initActorSpritebatch(id, tex, main:getSize(), main:getUsageHint(), main:getDepth(), main.resetPostDraw, main.fillWhenNecessary, main.alwaysActive, true)
								sb:setDrawCallback(main:getDrawCallback())
								sb:setShader(main:getShader())
							end
						end

						pvp.rlCorpseArt[key] = { img = tex, sb = sb, list = list, rot = images.rotOffset or 0, fps = 30 * (d.rate or 1) }
					end)
				end

				return pvp.rlCorpseArt[key] or nil
			end,
			BOMB_DELAY = K.BOMB_DELAY,
			BOMB_STICK = K.BOMB_STICK,
			bombFuse = function(fx)
				return pvp.rlBombFuse(fx)
			end,
			RADAR_WAIT = K.RADAR_WAIT,
			FIELD_DELAY = K.FIELD_DELAY,
			BLOCK_WINDOW = K.BLOCK_WINDOW,
			SMART_WAIT = SMART_WAIT,
			SMART_LOCK = SMART_LOCK,
		}

		-- Flat shapes and text (Tim 2026-11-07); pvp.rlFxSheets = true for the old sprite sheets.
		for _, part in ipairs({ pvp.rlFxSheets and "rl_fx_sheets" or "rl_fx_flat" }) do
			local ok, err = pcall(require, "gamemodes/" .. part)

			if not ok or err == false then
				pvp.rlFxLoadErr = tostring(err)
				print("pvp: effects part " .. part .. " failed: " .. tostring(err))
			end
		end
	else
		print("pvp: effects library failed: " .. tostring(FXL))
	end
end
