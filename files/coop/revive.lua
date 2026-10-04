-- Teammate revive: stand on a downed teammate and hold interact (E) for TIME seconds. They get up where
-- they fell; the reviver's max health is cut by COST for the rest of the level (repeatable, so it gets
-- risky). Host-authoritative: the host checks both players; a client only reports that it is holding E
-- (sync_players "ps".use) and learns the result through the normal health messages.
-- Untested in game (2026-10-04).

local rv = {
	RANGE = 48,
	TIME = 3,
	COST = 0.5, -- fraction of max health kept per revive
	progress = {},
	sendTimer = 0,
}
COOP.revive = rv

local P = COOP.players
local session = COOP.net.session

function rv.holdingInteract()
	return keyBinding:isCommandDown(keyBinding.COMMANDS.INTERACT) and true or false
end

local function holding(slot)
	if slot == 1 then
		return rv.holdingInteract()
	end

	local remote = COOP.net.players.remote

	return session.ready() and remote ~= nil and remote.use == true
end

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
	p.coopMaxCap = math.max(1, math.floor((p.coopMaxCap or p.maxHealth or p.health) * rv.COST))
	applyCap(p)
	COOP.log.info(string.format("P%d max health now %d (revive cost)", p.coopSlot or 1, p.coopMaxCap))
end

local function showProgress(frac, name)
	COOP.notify(string.format("Reviving %s... %d%%", name, math.floor(frac * 100)), 0.4)
end

session.on("rev", function(msg)
	if session.isClient() then
		showProgress(msg.f, "your friend")
	end
end)

function rv.tick(dt)
	if session.isClient() or not game.worldObject then
		return
	end

	for _, p in ipairs(P.api.all()) do
		applyCap(p)
	end

	rv.sendTimer = rv.sendTimer - dt

	for slot = 1, 2 do
		local reviver, target = P[slot], P[3 - slot]
		local ok = reviver and target and not reviver.dead and target.dead and holding(slot)
			and (reviver.x - target.x) ^ 2 + (reviver.y - target.y) ^ 2 < rv.RANGE ^ 2

		if ok then
			rv.progress[slot] = (rv.progress[slot] or 0) + dt

			local frac = math.min(1, rv.progress[slot] / rv.TIME)

			if slot == 1 then
				showProgress(frac, "your friend")
			elseif rv.sendTimer <= 0 then
				rv.sendTimer = 0.2
				session.send({ t = "rev", f = frac }, false)
			end

			if rv.progress[slot] >= rv.TIME then
				rv.progress[slot] = 0
				COOP.log.guard("teammate revive", P.api.revive, target, target.x, target.y)
				rv.penalize(reviver)
			end
		else
			rv.progress[slot] = 0
		end
	end
end
