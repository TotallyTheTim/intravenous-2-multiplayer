-- Teammate revive and bleed-out.
-- Revive: an interaction on the downed teammate's body ("Revive <name>", like "Carry" on a goon corpse). It takes
-- TIME seconds (like lockpicking: the reviver is held in place, progress shown on the body) and brings them back
-- at full health.
-- Bleed-out: every player has BUDGET seconds of being down per level. It only drains while down, a revive
-- doesn't refill it, so going down again continues from what was left. At 0 the player has bled out: no revive,
-- dead until the level is restarted (R, after a team wipe) or the next level. Saves keep everyone's budget and
-- state: a quickload (F9) restores exactly that.
-- Lives (host rule, COOP.rules.lives; nil = infinite): how many times a player can be revived per level. Going
-- down uses one; going down with none left is final (as bled out). "Dead = dead" is 0.
-- Revive health depends on the difficulty (REVIVE_HP): a start value and a regen cap, both from how much bleed
-- budget was left. Max health is never touched.
-- Each player owns itself: the downed player's own machine runs its revive (the reviver asks with "revstart"),
-- its budget and its lives, and sends them as "bleed". The host keeps everyone's last "bleed" for saves and hands
-- a loaded save's budgets back out ("bleedset").

local rv = {
	TIME = 3,
	BUDGET = 60, -- seconds of being down per player per level (zombie maps use 45; see budget)
	RANGE = 64, -- reviver must stay this close to the body
	OPTION_ID = 1, -- interaction option bit on the body (bodies carry no other options)
	SEND_EVERY = 0.25, -- bleed state to everyone while down
	active = {}, -- reviver actor -> { target = this machine's own player, t }
	me = { used = 0 }, -- this machine's own player: left (seconds, nil = full), out (bled out / no lives), used (lives)
	saved = nil, -- host: { left, out, used } by player key as of the last save (what a quickload restores)
	view = {}, -- network ID -> { l, o, b, d, lv } as that player last sent
	sendTimer = 0,
	bleedTimer = 0,
}
COOP.revive = rv

-- Difficulty id -> start (fraction of the cap; 0 = 1 HP) and cap (fraction of max health at a full bleed budget).
-- Unknown or custom difficulties use normal.
rv.REVIVE_HP = {
	easy_real = { start = 0.5, cap = 1 },
	easy = { start = 0.4, cap = 0.9 },
	normal = { start = 0.3, cap = 0.75 },
	["true"] = { start = 0, cap = 0.5 },
	throwback = { start = 0, cap = 0.25 },
}

-- Health right after a revive: start HP and how much regenerates on top, in whole HP. The cap is a whole percent
-- of max health, rounded up (throwback, 10% bleed left: 2.5% -> 3%).
function rv.reviveHealth(maxHealth, bleedLeft, diffId)
	local cfg = rv.REVIVE_HP[diffId] or rv.REVIVE_HP.normal
	local pct = math.ceil(cfg.cap * math.max(0, math.min(1, bleedLeft)) * 100 - 1e-9)
	local cap = math.max(1, math.ceil(maxHealth * pct / 100 - 1e-9))
	local start = math.max(1, math.min(cap, math.floor(cap * cfg.start)))

	return start, cap - start
end

do
	local function hp(...) return table.concat({ rv.reviveHealth(...) }, ",") end

	assert(hp(100, 0.6, "easy_real") == "30,30") -- revived at 60%: start 30%, regen to 60%
	assert(hp(100, 1, "throwback") == "1,24") -- 1 HP, up to 25%
	assert(hp(100, 0.1, "throwback") == "1,2") -- 1 HP, up to 3%
	assert(hp(110, 0, "true") == "1,0")
	assert(hp(100, 1, "custom") == "22,53")
end

-- This machine's own lives left (nil: infinite).
local function livesLeft()
	local lives = COOP.rules and COOP.rules.lives

	return lives and math.max(0, lives - (rv.me.used or 0)) or nil
end

-- Progress UI: the game's own lockpicking circle (outlinedCircleRender, same colours), drawn on the body
-- on every screen - the reviver and the downed player both see it fill.
local ui = {}

local function circleColors()
	local out = game.UI_COLORS.GENERIC_PANEL_COLOR:duplicate()
	local fill = game.UI_COLORS.PROGRESS_CIRCLE_DARKER:duplicate()

	out.a, fill.a = 0, 0

	return out, fill, game.UI_COLORS.PROGRESS_CIRCLE:duplicate()
end

local function showCircle(body, frac)
	if not ui.circle then
		--@iv2 start
		ui.circle = COOP.native.G.outlinedCircleRender.new(72, 6, 3, circleColors()) -- not in the mod sandbox
		--@iv2 end
		--@iv3 start
		-- IV3 order: radius, thickness, outline colour, fill colour(s), outline thickness (IV2: thickness 3 came third).
		local out, fill, fill2 = circleColors()

		ui.circle = COOP.native.G.outlinedCircleRender.new(72, 6, out, fill, fill2, 3) -- not in the mod sandbox
		--@iv3 end
	end

	if not ui.shown then
		ui.shown = true
		priorityRenderer:add(ui.circle, render.PROGRESS_CIRCLE_DEPTH)
	end

	ui.circle:setPos(body.x, body.y)
	ui.circle:setProgress(frac)
end

local function hideCircle()
	if ui.shown then
		ui.shown = false
		priorityRenderer:remove(ui.circle)
		ui.circle:reset()
	end
end

local P = COOP.players
local session = COOP.net.session
local context = COOP.context

local function keyOf(p)
	local n = P.api.netId(p)

	return n and COOP.net.players.carryKey(n)
end

local function nameOf(p)
	local n = P.api.netId(p)

	return n and session.role and session.playerName(n) or COOP.T("your teammate")
end

local function copy(t)
	local c = {}

	for k, v in pairs(t) do
		c[k] = v
	end

	return c
end

local function bleedCap(onZombieMap)
	return onZombieMap and 45 or 60
end

assert(bleedCap(true) == 45 and bleedCap(false) == 60)

-- Zombie rounds bleed out faster. Everything else keeps BUDGET (tests cut it; a fixed 60 ignored that).
function rv.budget()
	local z = COOP.native.G and COOP.native.G.ZOMBIES

	if z and z.isMap and z.isMap() then
		return bleedCap(true)
	end

	return rv.BUDGET
end

local function myEntry()
	local cap = rv.budget()
	local me = P[1]

	return { l = rv.me.left or cap, o = rv.me.out or false, b = cap, d = me and me.dead and true or false, lv = livesLeft() }
end

-- What this screen shows for a player: down, budget fraction left, bled out, lives left. Each player's own word.
function rv.stateOf(p)
	if p == P[1] or not session.role then
		local e = myEntry()

		return p.dead, e.l / e.b, e.o, e.lv
	end

	local v = rv.view[P.api.netId(p)]
	local down = p.dead

	if v and v.d ~= nil then
		down = v.d
	end

	return down, v and v.l / (v.b or rv.budget()) or 1, v and v.o or false, v and v.lv
end

-- This machine's own player just went down (players.lua, before setBody). Uses a life; none left: out for good.
function rv.onDown(p)
	-- rv.restoring: a down put back from a save (net/snapshot.lua) was counted before the save: no life used, no drop.
	if p ~= P[1] or rv.restoring then
		return
	end

	local left = livesLeft()

	if not left then
		return
	end

	if left <= 0 then
		rv.me.out = true
		COOP.notify(COOP.T("You are out of lives"), 4)
		COOP.log.info("down with no lives left")
		COOP.net.players.deathDrop(p)
	else
		rv.me.used = (rv.me.used or 0) + 1
	end
end

local function freeze(p, on)
	if p and not p.dead then
		if on then
			p:resetMoveState()
		end

		p:setInputState(not on)
	end
end

local function bledOut(body)
	local _, _, out = rv.stateOf(body)

	return out
end

local function canRevive(body, reviver)
	return body.dead and reviver and reviver ~= body and not reviver.dead and P.api.isCoopPlayer(body)
		and P.api.isCoopPlayer(reviver) and not rv.active[reviver] and not bledOut(body)
end

local function done(ok, target)
	COOP.notify(ok and COOP.T("Revived %s", nameOf(target)) or COOP.T("Revive interrupted - stay close to them"), 3)
end

-- Bleed state ----------------------------------------------------------------------------------------------

--   bleed (relayed): { s = { [myId] = { l, o, b, d, lv } } }  this machine's own player, to everyone
local function sendBleed(reliable)
	if session.ready() then
		session.send({ t = "bleed", s = { [session.myId()] = myEntry() } }, reliable)
	end
end

rv.sendBleed = sendBleed -- coop/menu.lua: lives changed

session.on("bleed", function(msg)
	if type(msg.s) ~= "table" then
		return
	end

	for n, v in pairs(msg.s) do
		if n ~= session.myId() then
			-- Everyone hears it, not just the player it happened to.
			local old, name = rv.view[n] or {}, session.playerName(n) or COOP.T("A teammate")

			if v.o and not old.o then
				COOP.notify(COOP.T("%s is out", name), 4)
			elseif v.d and not old.d then
				COOP.notify(COOP.T("%s is down", name), 4)
			end

			rv.view[n] = v

			-- A body that just bled out stops offering Revive here too.
			local p = P.api.actorFor(n)

			if p and v.o and p.dead and p.withinInteraction then
				rv.setBody(p, false)
			end
		end
	end
end)

-- Set this machine's own budget (save loaded, wave cleared, level start).
local function setMine(t)
	rv.me = { left = t and t.left, out = t and t.out or nil, used = t and t.used or 0 }

	if P[1] and P[1].dead and rv.me.out then
		rv.setBody(P[1], false)
	end

	sendBleed(true)
end

--   bleedset (reliable, relayed, host -> one player): { to, left, out, used }
session.on("bleedset", function(msg)
	if msg.to == session.myId() then
		setMine(msg)
	end
end)

-- Host: give player n (this machine included) a budget.
local function giveBudget(n, t)
	if n == session.myId() then
		setMine(t)
	else
		session.send({ t = "bleedset", to = n, left = t and t.left, out = t and t.out, used = t and t.used }, true)
	end
end

-- Revive: run by the downed player's own machine ----------------------------------------------------------

local function start(reviver, target)
	if not reviver or reviver.dead or target ~= P[1] or not target.dead or rv.active[reviver] or bledOut(target) then
		if reviver and reviver ~= P[1] then
			session.send({ t = "revend", ok = false, to = P.api.netId(reviver) }, true) -- it froze itself for this
		end

		return
	end

	rv.active[reviver] = { target = target, t = 0 }
	COOP.log.info("P" .. tostring(P.api.netId(reviver)) .. " started reviving us")
end

local function finish(reviver, ok)
	local job = rv.active[reviver]

	rv.active[reviver] = nil

	if not job then
		return
	end

	if ok then
		local target = job.target
		local _, bleedLeft = rv.stateOf(target)

		COOP.log.guard("teammate revive", P.api.revive, target, target.x, target.y)
		COOP.log.guard("revive health", function()
			local start, regen = rv.reviveHealth(target.maxHealth, bleedLeft, game.difficulty and game.difficulty:getID())

			target.health = start
			target.healthRegen = regen
			target.healthRegenTime = target.healthRegenInterval
			events:fire(playerActor.EVENTS.HEALTH_REGEN_ADDED, target)
			COOP.log.info(string.format("revive health: %d, regenerating %d (bleed left %d%%)", start, regen, bleedLeft * 100))
		end)
		COOP.net.players.sendHP() -- the copies get up now, not at the next health tick
		COOP.notify(COOP.T("%s revived you", nameOf(reviver)), 3)
	end

	session.send({ t = "revend", ok = ok, to = P.api.netId(reviver), tn = session.myId() }, true)
end

-- The option on a downed teammate's body: ask that player's machine.
local function interact(body, reviver)
	if context.inSwap() then
		return -- replays of the other side's interactions: revives travel as revstart instead
	end

	if session.ready() then
		session.send({ t = "revstart", target = P.api.netId(body) }, true)
		rv.reviving = true
		freeze(reviver, true)
	end
end

-- One option per body: its text carries that player's name.
local function optionFor(p)
	return {
		id = rv.OPTION_ID,
		getText = function()
			return COOP.T("Revive %s", nameOf(p))
		end,
		interact = interact,
		actionCheck = function(body, reviver)
			return canRevive(body, reviver)
		end,
	}
end

-- The interaction box over a body is titled with the object's name: for a player that's the player type
-- ("protag"). A downed teammate's box carries its own name instead; everything else keeps the game's.
local origGetName = playerActor.getName

function playerActor.getName(self, ...)
	if self.dead and session.role and P.api.isCoopPlayer(self) then
		return nameOf(self)
	end

	return origGetName(self, ...)
end

-- Called from players.lua: a co-op player's body becomes (or stops being) a revive target. A bled-out body
-- offers nothing.
function rv.setBody(p, down)
	down = down and not bledOut(p)
	p.interactionList = { optionFor(p) }
	p._interactionList = nil
	p.currentActionBitmask = 0

	-- Above everything else at the spot (the weapon dropped on death is VHIGH): revive is what you came for.
	p.interactPriority = down and entity.INTERACT_PRIORITIES.VHIGH + 1 or nil

	if down then
		COOP.log.guard("enable revive interaction", p._enableInteraction, p)
	else
		if p.withinInteraction then
			COOP.log.guard("disable revive interaction", p.disableInteraction, p)
		end

		-- The selector's highlight on the body stays drawn after its interaction goes (a bled-out body kept
		-- glowing as if it could still be revived).
		local shader = COOP.native.G.outlineShader

		if shader.drawObjectsMap[p] then
			COOP.log.guard("drop body highlight", shader.removeDrawObject, shader, p)
		end
	end
end

--   revstart (reliable, relayed): { target }      reviver -> everyone; the target's machine runs it
--   revend   (reliable, relayed): { to, ok, tn }  target's machine -> the reviver
--   rev      (unreliable, relayed): { f, tn }     progress, drawn on that body on every other screen
session.on("revstart", function(msg)
	if msg.target == session.myId() then
		start(P.api.actorFor(msg.n), P[1])
	end
end)

session.on("revend", function(msg)
	if msg.to == session.myId() then
		rv.reviving = false
		freeze(P[1], false)
		done(msg.ok, msg.tn and P.api.actorFor(msg.tn))
	end
end)

-- Is someone reviving this screen's own player right now? (coop/spectate.lua: the camera goes to the body.)
function rv.beingRevived()
	local me = P[1]

	return me ~= nil and me.dead and next(rv.active) ~= nil
end

session.on("rev", function(msg)
	if msg.tn ~= session.myId() then
		ui.remoteFrac, ui.remoteUntil, ui.remoteTarget = msg.f, love.timer.getTime() + 0.4, msg.tn
	end
end)

-- Drains on game time, not real time: paused, frozen for a loading teammate, resetting or loading, the clock
-- (game.levelTime) stands still and so does the budget. A reset moves it back: no drain that frame.
local lastLevelTime

local function bleed(realDt)
	local now = game.levelTime or 0
	local dt = lastLevelTime and math.max(0, math.min(0.5, now - lastLevelTime)) or 0
	local p = P[1]

	lastLevelTime = now

	if game.worldObject.isResetting or COOP.net.snapshot.loading then
		dt = 0
	end

	local down = p and p.dead and not rv.me.out

	if down then
		-- Being revived holds the clock: a revive that started in time finishes.
		if not next(rv.active) then
			local cap = rv.budget()

			rv.me.left = math.max(0, math.min(rv.me.left or cap, cap) - dt)
		end

		if (rv.me.left or 1) <= 0 then
			rv.me.out = true
			rv.setBody(p, false)
			COOP.notify(COOP.T("You bled out"), 4)
			COOP.log.info("bled out")
			COOP.net.players.deathDrop(p)
			sendBleed(true)
		end
	end

	-- Going down or getting up: everyone hears it right away.
	local sig = p and p.dead and "1" or "0"

	if sig ~= rv.lastDownSig then
		rv.lastDownSig = sig
		sendBleed(true)
	end

	rv.bleedTimer = rv.bleedTimer - realDt

	if down and rv.bleedTimer <= 0 then
		rv.bleedTimer = rv.SEND_EVERY
		sendBleed(false)
	end
end

-- Wave cleared: this player is up again with a full bleed budget (zombie rounds). Host or the player's own machine.
function rv.forgive(p)
	if p == P[1] or not session.role then
		setMine(nil)
	elseif session.isHost() and P.api.netId(p) then
		giveBudget(P.api.netId(p), nil)
	end

	if p then
		rv.setBody(p, false)
	end
end

-- Host, saving: everyone's budget by player key (sync_players.lua puts this into the save file's "coop" entry).
function rv.saveState()
	local saved = { left = {}, out = {}, used = {} }
	local lives = COOP.rules and COOP.rules.lives

	for _, p in ipairs(P.api.all()) do
		local key, n = keyOf(p), P.api.netId(p)
		local v = rv.view[n]

		if key and p == P[1] then
			saved.left[key], saved.out[key], saved.used[key] = rv.me.left, rv.me.out, rv.me.used
		elseif key and v then
			saved.left[key], saved.out[key] = v.l, v.o or nil
			saved.used[key] = lives and v.lv and lives - v.lv or nil
		end
	end

	rv.saved = saved

	return saved
end

local function budgetOf(saved, key)
	return saved and key and { left = saved.left[key], out = saved.out[key], used = saved.used and saved.used[key] } or nil
end

-- Host: everyone present gets their budget from `saved` (missing: full).
local function handOutBudgets(saved)
	for _, p in ipairs(P.api.all()) do
		local n = P.api.netId(p)

		if n then
			giveBudget(n, budgetOf(saved, keyOf(p)))
		end
	end
end

-- Host, loading a save: the budgets as that save had them (nil: an old or vanilla save, everyone full).
function rv.loadState(t)
	t = type(t) == "table" and t or {}
	rv.saved = {
		left = type(t.left) == "table" and copy(t.left) or {},
		out = type(t.out) == "table" and copy(t.out) or {},
		used = type(t.used) == "table" and copy(t.used) or {},
	}
	handOutBudgets(rv.saved)
end

-- A new level (a fresh map, including a restart of this one): every machine refills its own player.
events:addFunctionReceiver({}, function()
	setMine(nil)

	if session.isHost() then
		rv.saved = nil
	end
end, game.EVENTS.MAP_LOADED)

-- Reset to the last save: R is only possible once the whole team is down, and is a restart (everyone full);
-- any other reset is a quickload (F9): the host hands out the budgets of that save.
events:addFunctionReceiver({}, function()
	local wiped = true

	for _, p in ipairs(P.api.all()) do
		if not p.dead then
			wiped = false
		end
	end

	if wiped then
		COOP.log.info("team wipe reset: bleed-out budget refilled")
		setMine(nil)
	elseif session.isHost() and rv.saved then
		handOutBudgets(rv.saved)
	end
end, game.EVENTS.RESET_STARTED)

-- A newcomer learns everyone's state.
session.onPlayer(function(event)
	if event == "joined" then
		sendBleed(true)
	end
end)

function rv.tick(dt)
	if not game.worldObject then
		ui.shown = false -- the renderer went with the world

		return
	end

	local anyActive = false

	rv.sendTimer = rv.sendTimer - dt

	for reviver, job in pairs(rv.active) do
		local target = job.target
		local ok = not reviver.dead and target.dead and target == P[1] and P.api.isCoopPlayer(reviver)
			and (reviver.x - target.x) ^ 2 + (reviver.y - target.y) ^ 2 < rv.RANGE ^ 2

		if not ok then
			finish(reviver, false)
		else
			job.t = job.t + dt

			local frac = math.min(1, job.t / rv.TIME)

			anyActive = true
			showCircle(target, frac)

			if rv.sendTimer <= 0 and session.ready() then
				rv.sendTimer = 0.1
				session.send({ t = "rev", f = frac, tn = session.myId() }, false)
			end

			if job.t >= rv.TIME then
				finish(reviver, true)
			end
		end
	end

	if not anyActive then
		local body = ui.remoteTarget and P.api.actorFor(ui.remoteTarget)

		if body and body.dead and ui.remoteUntil and love.timer.getTime() < ui.remoteUntil then
			showCircle(body, ui.remoteFrac)
		else
			hideCircle()
		end
	end

	if session.role then
		bleed(dt)
	end
end
