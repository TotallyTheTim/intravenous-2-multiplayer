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
-- Host-authoritative: the host runs the revive and the budgets; a client's revive arrives as "revstart", the
-- budgets go out as "bleed".

local rv = {
	TIME = 3,
	BUDGET = 60, -- seconds of being down per player per level (zombie maps use 45; see budget)
	RANGE = 64, -- reviver must stay this close to the body
	OPTION_ID = 1, -- interaction option bit on the body (bodies carry no other options)
	SEND_EVERY = 0.25, -- bleed state to everyone while someone is down
	active = {}, -- host: reviver actor -> { target, t }
	left = {}, -- host: player key -> seconds of budget left (missing = full)
	out = {}, -- host: player key -> true once bled out (or out of lives)
	used = {}, -- host: player key -> lives used this level
	saved = nil, -- host: { left, out } as of the last save (what a quickload restores)
	view = {}, -- client: network ID -> { l = seconds left, o = bled out } as the host last sent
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

-- Lives left for a player key (nil: infinite).
local function livesLeft(key)
	local lives = COOP.rules and COOP.rules.lives

	return lives and math.max(0, lives - (rv.used[key] or 0)) or nil
end

-- Progress UI: the game's own lockpicking circle (outlinedCircleRender, same colours), drawn on the body
-- on both screens - the reviver and the downed player both see it fill.
local ui = {}

local function circleColors()
	local out = game.UI_COLORS.GENERIC_PANEL_COLOR:duplicate()
	local fill = game.UI_COLORS.PROGRESS_CIRCLE_DARKER:duplicate()

	out.a, fill.a = 0, 0

	return out, fill, game.UI_COLORS.PROGRESS_CIRCLE:duplicate()
end

local function showCircle(body, frac)
	if not ui.circle then
		ui.circle = COOP.native.G.outlinedCircleRender.new(72, 6, 3, circleColors()) -- not in the mod sandbox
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

-- What this screen shows for a player: down, budget fraction left, bled out.
function rv.stateOf(p)
	if session.isClient() then
		local v = rv.view[P.api.netId(p)]

		-- Down or not is the host's word too (v.d): a joiner whose own player went down here while the host had it
		-- standing showed BLEEDING OUT for nothing.
		local down = p.dead

		if v and v.d ~= nil then
			down = v.d
		end

		return down, v and v.l / (v.b or rv.budget()) or 1, v and v.o or false, v and v.lv -- the host's budget, not ours
	end

	local key = keyOf(p)
	local cap = rv.budget()

	return p.dead, key and (rv.left[key] or cap) / cap or 1, key and rv.out[key] or false, key and livesLeft(key)
end

-- Host: p just went down (players.lua, before setBody). Uses a life; none left: out for good, like bled out.
function rv.onDown(p)
	local key = keyOf(p)
	local left = key and not session.isClient() and livesLeft(key)

	if not left then
		return
	end

	if left <= 0 then
		rv.out[key] = true
		COOP.notify(COOP.T("%s is out of lives", nameOf(p)), 4)
		COOP.log.info("P" .. tostring(P.api.netId(p)) .. " down with no lives left")
	else
		rv.used[key] = (rv.used[key] or 0) + 1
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
	COOP.notify(ok and COOP.T("Revived %s", nameOf(target)) or "Revive interrupted", 3)
end

-- Host: `reviver` starts reviving `target` (rv.active is keyed by the reviver's actor).
local function start(reviver, target)
	if not reviver or reviver.dead or not target or not target.dead or rv.active[reviver] or bledOut(target) then
		if reviver and reviver ~= P[1] then
			-- that player froze itself waiting for this
			session.send({ t = "revend", ok = false, to = P.api.netId(reviver) }, true)
		end

		return
	end

	rv.active[reviver] = { target = target, t = 0 }

	if reviver == P[1] then
		freeze(reviver, true)
	end

	COOP.log.info("P" .. tostring(P.api.netId(reviver)) .. " started reviving P" .. tostring(P.api.netId(target)))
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
	end

	if reviver == P[1] then
		freeze(reviver, false)
		done(ok, job.target)
	else
		session.send({ t = "revend", ok = ok, to = P.api.netId(reviver), tn = P.api.netId(job.target) }, true)
	end
end

-- The option on a downed teammate's body.
local function interact(body, reviver)
	if context.inSwap() then
		return -- replays of the other side's interactions: revives travel as revstart instead
	end

	if session.isClient() then
		session.send({ t = "revstart", target = P.api.netId(body) }, true)
		rv.clientReviving = true
		freeze(reviver, true)
	else
		start(reviver, body)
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

session.on("revstart", function(msg)
	if session.isHost() then
		start(P.api.actorFor(msg.n), P.api.actorFor(msg.target))
	end
end)

session.on("revend", function(msg)
	if session.isClient() and (msg.to == nil or msg.to == session.myId()) then
		rv.clientReviving = false
		freeze(P[1], false)
		done(msg.ok, msg.tn and P.api.actorFor(msg.tn))
	end
end)

-- Is someone reviving this screen's own player right now? (coop/spectate.lua: the camera goes to the body.)
function rv.beingRevived()
	local me = P[1]

	if not me or not me.dead then
		return false
	end

	if session.isClient() then
		return ui.clientTarget == session.myId() and ui.clientUntil ~= nil and love.timer.getTime() < ui.clientUntil
	end

	for _, job in pairs(rv.active) do
		if job.target == me then
			return true
		end
	end

	return false
end

-- Progress of a revive running on the host, drawn on that body here too.
session.on("rev", function(msg)
	if session.isClient() then
		ui.clientFrac, ui.clientUntil, ui.clientTarget = msg.f, love.timer.getTime() + 0.4, msg.tn
	end
end)

-- Bleed state ----------------------------------------------------------------------------------------------

-- Host: everyone's budget to everyone, by network ID: { [n] = { l, o } }.
local function sendBleed(reliable)
	if not session.isHost() or not session.ready() then
		return
	end

	local s = {}

	for _, p in ipairs(P.api.all()) do
		local n, key = P.api.netId(p), keyOf(p)

		if n and key then
			local cap = rv.budget()

			s[n] = { l = rv.left[key] or cap, o = rv.out[key] or false, b = cap, d = p.dead and true or false, lv = livesLeft(key) }
		end
	end

	session.send({ t = "bleed", s = s }, reliable)
end

rv.sendBleed = sendBleed -- coop/menu.lua: lives changed

session.on("bleed", function(msg)
	if session.isClient() and type(msg.s) == "table" then
		rv.view = msg.s

		-- A body that just bled out stops offering Revive here too.
		for _, p in ipairs(P.api.all()) do
			local v = rv.view[P.api.netId(p)]

			if v and v.o and p.dead and p.withinInteraction then
				rv.setBody(p, false)
			end
		end
	end
end)

-- Drains on game time, not real time: paused, frozen for a loading teammate, resetting or loading, the clock
-- (game.levelTime) stands still and so does everyone's budget. A reset moves it back: no drain that frame.
local lastLevelTime

local function bleed(realDt)
	local now = game.levelTime or 0
	local dt = lastLevelTime and math.max(0, math.min(0.5, now - lastLevelTime)) or 0
	local downs = false

	lastLevelTime = now

	if game.worldObject.isResetting or COOP.net.snapshot.loading then
		dt = 0
	end

	for _, p in ipairs(P.api.all()) do
		local key = keyOf(p)

		if key and p.dead and not rv.out[key] then
			local job

			for _, j in pairs(rv.active) do
				if j.target == p then
					job = j
				end
			end

			-- Being revived holds the clock: a revive that started in time finishes.
			if not job then
				local cap = rv.budget()

				rv.left[key] = math.max(0, math.min(rv.left[key] or cap, cap) - dt)
			end

			downs = true

			if rv.left[key] <= 0 then
				rv.out[key] = true
				rv.setBody(p, false)
				COOP.notify(COOP.T("%s bled out", nameOf(p)), 4)
				COOP.log.info("P" .. tostring(P.api.netId(p)) .. " bled out")
				sendBleed(true)
			end
		end
	end

	-- Anyone going down or getting up: everyone hears it right away (joiners show down/up as the host says).
	local sig = {}

	for _, p in ipairs(P.api.all()) do
		sig[#sig + 1] = p.dead and "1" or "0"
	end

	sig = table.concat(sig)

	if sig ~= rv.lastDownSig then
		rv.lastDownSig = sig
		sendBleed(true)
	end

	rv.bleedTimer = rv.bleedTimer - realDt

	if downs and rv.bleedTimer <= 0 then
		rv.bleedTimer = rv.SEND_EVERY
		sendBleed(false)
	end
end

-- Wave cleared: this player is up again with a full bleed budget (zombie rounds).
function rv.forgive(p)
	local key = keyOf(p)

	if key then
		rv.out[key] = nil
		rv.used[key] = nil
		rv.left[key] = rv.budget()
	end

	if p then
		rv.setBody(p, false)
	end

	sendBleed(true)
end

-- Host, saving: the budgets go with the save (sync_players.lua puts this into the save file's "coop" entry).
function rv.saveState()
	rv.saved = { left = copy(rv.left), out = copy(rv.out), used = copy(rv.used) }

	return rv.saved
end

-- Host, loading a save: the budgets as that save had them (nil: an old or vanilla save, everyone full).
function rv.loadState(t)
	t = type(t) == "table" and t or {}
	rv.left = type(t.left) == "table" and copy(t.left) or {}
	rv.out = type(t.out) == "table" and copy(t.out) or {}
	rv.used = type(t.used) == "table" and copy(t.used) or {}
	rv.saved = { left = copy(rv.left), out = copy(rv.out), used = copy(rv.used) }
	sendBleed(true)
end

-- A new level (a fresh map, including a restart of this one): everyone full.
local function refill()
	rv.left, rv.out, rv.used, rv.saved = {}, {}, {}, nil
	sendBleed(true)
end

events:addFunctionReceiver({}, function()
	if not session.isClient() then
		refill()
	end
end, game.EVENTS.MAP_LOADED)

-- Reset to the last save: R is only possible once the whole team is down, and is a restart (everyone full);
-- any other reset is a quickload (F9) and restores the budgets of that save.
events:addFunctionReceiver({}, function()
	if session.isClient() then
		return
	end

	local wiped = true

	for _, p in ipairs(P.api.all()) do
		if not p.dead then
			wiped = false
		end
	end

	if wiped then
		COOP.log.info("team wipe reset: everyone's bleed-out budget refilled")
		refill()
	elseif rv.saved then
		rv.left, rv.out, rv.used = copy(rv.saved.left), copy(rv.saved.out), copy(rv.saved.used or {})
		sendBleed(true)
	end
end, game.EVENTS.RESET_STARTED)

-- A bled-out player brought back anyway (cutscene start, level end) has no budget left: the next time it goes
-- down it stays down. Joiners learn the state once they're in.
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

	if session.isClient() then
		local body = ui.clientTarget and P.api.actorFor(ui.clientTarget)

		if body and body.dead and ui.clientUntil and love.timer.getTime() < ui.clientUntil then
			showCircle(body, ui.clientFrac)
		else
			hideCircle()
		end

		return
	end

	local anyActive = false

	rv.sendTimer = rv.sendTimer - dt

	for reviver, job in pairs(rv.active) do
		local target = job.target
		local ok = not reviver.dead and target.dead and P.api.isCoopPlayer(reviver) and P.api.isCoopPlayer(target)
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
				session.send({ t = "rev", f = frac, tn = P.api.netId(target) }, false)
			end

			if job.t >= rv.TIME then
				finish(reviver, true)
			end
		end
	end

	if not anyActive then
		hideCircle()
	end

	if session.role then
		bleed(dt)
	end
end
