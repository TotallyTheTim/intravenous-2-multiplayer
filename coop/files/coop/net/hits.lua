-- Damage, one rule for everyone: the world that simulates the attacker decides the hit; the target's owner applies
-- it (coop/net/own.lua: players own themselves, NPCs their nearest player).
--   attacker simulated here, target too         -> applied here
--   attacker simulated here, target elsewhere   -> "hit" to the target's owner, nothing here
--   attacker is a copy here (teammate, puppet)  -> nothing: its own world decides
--   no attacker (fire, gas, glass, falling)     -> the target's owner applies its own
-- Every bullet, melee hit, explosion, thrown knife and bash ends in takeDamage with its attacker (decomp
-- actor.lua:1890-1924); every knockout in goon.choke / knockUnconscious / onHitTaserMinePocket.
--   hit (reliable, relayed): { id = target ref, dmg, k = damage type, att = attacker ref, ko = method name }

local hits = {
	applying = false,
	depth = 0,
}
COOP.net.hits = hits

local session = COOP.net.session
local own = COOP.net.own
local P = COOP.players
local FIRE = actor.DAMAGE_TYPE.FIRE

local function online()
	return session.ready() and game.worldObject ~= nil
end

-- The actor behind a hit: a player or an NPC (its grenade, bullet or knife resolved to the thrower), else nil.
local function source(a, deep)
	if type(a) ~= "table" then
		return nil
	end

	if P.api.isCoopPlayer(a) or a.NPC then
		return a
	end

	if deep then
		return nil
	end

	for _, f in ipairs({ "owner", "thrower" }) do
		local s = source(a[f], true)

		if s then
			return s
		end
	end

	for _, fn in ipairs({ "getThrower", "getFirer", "getOwner", "getAttacker" }) do
		if type(a[fn]) == "function" then
			local ok, v = pcall(a[fn], a)
			local s = ok and source(v, true)

			if s then
				return s
			end
		end
	end
end

-- "apply" | "send" | "drop"
function hits.decide(target, kind, attacker)
	if not online() or hits.applying then
		return "apply"
	end

	local src = source(attacker)

	if src and kind ~= FIRE then
		if not own.simulatesHere(src) then
			return "drop"
		end

		return own.simulatesHere(target) and "apply" or "send"
	end

	return own.simulatesHere(target) and "apply" or "drop"
end

local function send(target, dmg, kind, attacker, ko)
	local id = own.ref(target)

	if id then
		session.send({ t = "hit", id = id, dmg = dmg, k = kind, att = own.ref(source(attacker)), ko = ko }, true)
	end
end

-- Desync log (coop/net/sync_log.lua): what each damage call came to on this screen.
local function logHit(fmt, ...)
	local sl = COOP.net.syncLog

	if sl and sl.active then
		local args = { ... }

		for i = 1, select("#", ...) do
			local a = args[i]

			args[i] = type(a) == "table" and tostring(sl.ref(a)) or type(a) == "number" and (math.floor(a * 10 + 0.5) / 10) or tostring(a)
		end

		sl.event(string.format(fmt, unpack(args, 1, select("#", ...))))
	end
end

hits.log = logHit

local function gate(orig)
	return function(self, dmg, kind, attacker, ...)
		-- Only the outermost call decides (goon/player takeDamage call actor.takeDamage inside).
		if hits.depth > 0 then
			return orig(self, dmg, kind, attacker, ...)
		end

		local what = hits.decide(self, kind, attacker)
		local before = self.health

		if what == "send" then
			send(self, dmg, kind, attacker)
		end

		if what ~= "apply" then
			logHit("dmg %s %s k=%s by=%s %s", self, dmg, kind, source(attacker) or attacker, what)

			return
		end

		hits.depth = hits.depth + 1

		local r = { pcall(orig, self, dmg, kind, attacker, ...) }

		hits.depth = hits.depth - 1
		logHit("dmg %s %s k=%s by=%s %s hp=%s>%s", self, dmg, kind, source(attacker) or attacker,
			hits.applying and "applyin" or "apply", before, self.health)

		if not r[1] then
			error(r[2], 0)
		end

		return unpack(r, 2)
	end
end

-- Every class with its own takeDamage, the base actor and the player included.
local wrapped = {}

local function wrap(class)
	local orig = type(class) == "table" and rawget(class, "takeDamage")

	if type(orig) == "function" and not wrapped[orig] then
		class.takeDamage = gate(orig)
		wrapped[class.takeDamage] = true
	end
end

wrap(actor)
wrap(playerActor)

for _, class in pairs(actor.registeredByID or {}) do
	wrap(class)
end

-- Knockouts on an NPC owned elsewhere go to its owner as a hit with the method name.
local goon = actor.registeredByID and actor.registeredByID.goon

if goon then
	for _, name in ipairs({ "choke", "knockUnconscious", "onHitTaserMinePocket", "onKicked" }) do
		local orig = rawget(goon, name)

		if orig then
			goon[name] = function(self, by, ...)
				local att = name == "onHitTaserMinePocket" and by and by.getThrower and by:getThrower() or by
				local what = hits.decide(self, nil, att)

				if what == "send" then
					-- A kick goes whole (damage and the trip), with its damage and type.
					local ko = name == "onHitTaserMinePocket" and "knockUnconscious" or name
					local id = own.ref(self)

					if id then
						session.send({ t = "hit", id = id, dmg = 0, att = own.ref(source(att)), ko = ko,
							a = name == "onKicked" and { (...), (select(2, ...)) } or nil }, true)
					end
				end

				if what == "apply" then
					return orig(self, by, ...)
				end
			end
		end
	end
else
	COOP.log.error("goon class not found; knockouts on teammates' goons won't count")
end

session.on("hit", function(msg)
	local target = own.deref(msg.id)

	-- During a hand-off both owners take it; only the one that carries on matters.
	if not target or not own.simulatesHere(target) or target.dead then
		logHit("hitin %s %s by=%s from=p%s ko=%s ignored:%s", target or msg.id, msg.dmg, own.deref(msg.att) or msg.att, msg.n,
			msg.ko, not target and "gone" or target.dead and "dead" or "not-mine")

		return
	end

	logHit("hitin %s %s by=%s from=p%s ko=%s door=%s", target, msg.dmg, own.deref(msg.att) or msg.att, msg.n, msg.ko, msg.door)

	local att = own.deref(msg.att)

	hits.applying = true

	if msg.door then
		-- A door hit in the shooter's world (coop/net/sync_world.lua): the door's own damage code, as its hit would.
		local sw = COOP.net.world

		sw.applyingDamage = true

		if target.takeDoorDamage then
			COOP.log.guard("teammate door hit", target.takeDoorDamage, target, msg.dmg)
		end

		if msg.lock and target.takeLockDamage and not target.lockBroken then
			COOP.log.guard("teammate lock hit", target.takeLockDamage, target, msg.dmg, target:getCenter())
		end

		sw.applyingDamage = false
	elseif msg.ko and target[msg.ko] then
		COOP.log.guard("teammate knockout", target[msg.ko], target, att, unpack(msg.a or {}))
	elseif msg.dmg and target.takeDamage then
		COOP.log.guard("teammate hit", target.takeDamage, target, msg.dmg, msg.k, att, att and att.weapon)
	end

	hits.applying = false
end)
