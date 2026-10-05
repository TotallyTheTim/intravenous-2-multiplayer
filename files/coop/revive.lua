-- Teammate revive, as an interaction on the downed teammate's body (like "Carry" on a goon corpse):
-- "Revive" takes TIME seconds (like lockpicking: the reviver is held in place, progress shown) and costs the
-- reviver COST of their max health for the rest of the level, so every revive makes them easier to kill.
-- Host-authoritative: the host runs the timer and the revive; a client's choice arrives as "revstart".

local rv = {
	TIME = 3,
	COST = 0.5, -- fraction of max health kept per revive
	RANGE = 64, -- reviver must stay this close to the body
	OPTION_ID = 1, -- interaction option bit on the body (bodies carry no other options)
	active = {}, -- host: reviver actor -> { target, t }
	sendTimer = 0,
}
COOP.revive = rv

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

-- The cap lives on the actor (new level = new actor = full health again). Re-applied every tick because
-- the game recomputes maxHealth (armor changes etc.).
local function applyCap(p)
	if p.coopMaxCap and p.maxHealth and p.maxHealth > p.coopMaxCap then
		p.maxHealth = p.coopMaxCap
	end

	if p.coopMaxCap and p.health and p.health > p.coopMaxCap then
		p.health = p.coopMaxCap
	end
end

function rv.penalize(p)
	p.coopBaseMax = p.coopBaseMax or p.maxHealth
	p.coopMaxCap = math.max(1, math.floor((p.coopMaxCap or p.maxHealth or p.health) * rv.COST))
	applyCap(p)
	COOP.log.info(string.format("P%d max health now %d (revive cost)", p.coopSlot or 1, p.coopMaxCap))
end

local function freeze(p, on)
	if p and not p.dead then
		if on then
			p:resetMoveState()
		end

		p:setInputState(not on)
	end
end

local function canRevive(body, reviver)
	return body.dead and reviver and reviver ~= body and not reviver.dead and P.api.isCoopPlayer(body)
		and P.api.isCoopPlayer(reviver) and not rv.active[reviver]
end

local function done(ok)
	COOP.notify(ok and "Teammate revived - your max health is halved for this level" or "Revive interrupted", 3)
end

-- Host: `reviver` starts reviving `target` (rv.active is keyed by the reviver's actor).
local function start(reviver, target)
	if not reviver or reviver.dead or not target or not target.dead or rv.active[reviver] then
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
		COOP.log.guard("teammate revive", P.api.revive, job.target, job.target.x, job.target.y)
		rv.penalize(reviver)
	end

	if reviver == P[1] then
		freeze(reviver, false)
		done(ok)
	else
		session.send({ t = "revend", ok = ok, to = P.api.netId(reviver) }, true)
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

rv.option = {
	id = rv.OPTION_ID,
	getText = function()
		return "Revive (costs half your max HP for this level)"
	end,
	interact = interact,
	actionCheck = function(body, reviver)
		return canRevive(body, reviver)
	end,
}

-- Called from players.lua: a co-op player's body becomes (or stops being) a revive target.
function rv.setBody(p, down)
	p.interactionList = { rv.option }
	p._interactionList = nil
	p.currentActionBitmask = 0

	-- Above everything else at the spot (the weapon dropped on death is VHIGH): revive is what you came for.
	p.interactPriority = down and entity.INTERACT_PRIORITIES.VHIGH + 1 or nil

	if down then
		COOP.log.guard("enable revive interaction", p._enableInteraction, p)
	elseif p.withinInteraction then
		COOP.log.guard("disable revive interaction", p.disableInteraction, p)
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
		done(msg.ok)
	end
end)

-- Progress of a revive running on the host, drawn on that body here too.
session.on("rev", function(msg)
	if session.isClient() then
		ui.clientFrac, ui.clientUntil, ui.clientTarget = msg.f, love.timer.getTime() + 0.4, msg.tn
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

	for _, p in ipairs(P.api.all()) do
		applyCap(p)
	end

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
end

-- The cost lasts for the level: a reset or reload lifts it. The host's own player is the same actor after a
-- reset, so the cap stayed (seen: 57 -> 28 -> 14 over reloads); joiner's max follows the host's value.
local function liftCaps()
	for _, p in ipairs(P.api.all()) do
		if p.coopMaxCap then
			local wasFull = p.health and p.health >= p.coopMaxCap - 0.5

			p.maxHealth = p.coopBaseMax or p.maxHealth
			p.coopMaxCap, p.coopBaseMax = nil, nil

			if wasFull then
				p.health = p.maxHealth
			end
		end
	end
end

events:addFunctionReceiver({}, liftCaps, game.EVENTS.RESET_FINISHED)
events:addFunctionReceiver({}, liftCaps, game.EVENTS.FINISHED_LOAD)
