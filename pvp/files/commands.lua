-- Chat commands for testing (mostly Roguelike), typed into co-op's chat as "/...". Host only: a joiner gets "host
-- only" and nothing is sent. Replies are yellow lines on the host's screen. Players by roster number (P1 = host),
-- or all / *. /help lists them.
-- Everything reaches the joiners through host messages: cards in Roguelike's "prlc" (mode.setCards), a new map
-- through the round reload ("prld") or a new match ("prst"), the round end in "prnd". Health, god mode, round wins
-- and the zone switch go in "pcx" (host -> all): { op = "hp"|"god"|"wins"|"zone", to = netId, ... }; health and god
-- are applied by the player's own screen, which owns that player's health.

local pvp = PVP
local S = pvp.S
local G = S.G
local coop = S.coop
local nameOf = S.nameOf
local now = S.now
local rosterIds = S.rosterIds

local RL = pvp.modes.roguelike

local function say(s)
	local c = coop()

	if c and c.chat then
		c.chat.system(s)
	end
end

local function mapId()
	local w = G.game.worldObject

	return w and w.getMapID and w:getMapID() or nil
end

-- "3", "all", "*" -> { netId, ... }; nil + error.
local function targets(arg)
	local ids = rosterIds()

	if arg == "all" or arg == "*" then
		return ids
	end

	local n = tonumber(arg)

	for _, m in ipairs(ids) do
		if m == n then
			return { n }
		end
	end

	return nil, "No player " .. tostring(arg) .. " (players: " .. table.concat(ids, " ") .. ")"
end

local function norm(s)
	return tostring(s or ""):lower():gsub("[^%w]", "")
end

-- Exact id or name, else a unique prefix, else a unique substring of either.
local function findCard(q)
	q = norm(q)

	if q == "" then
		return nil, "Which card?"
	end

	for _, how in ipairs({ "exact", "prefix", "sub" }) do
		local hits = {}

		for _, cd in ipairs(RL.CARDS) do
			local id, name = norm(cd.id), norm(cd.name)
			local ok = (how == "exact" and (id == q or name == q))
				or (how == "prefix" and (id:sub(1, #q) == q or name:sub(1, #q) == q))
				or (how == "sub" and (id:find(q, 1, true) or name:find(q, 1, true)))

			if ok then
				hits[#hits + 1] = cd
			end
		end

		if #hits == 1 then
			return hits[1]
		elseif #hits > 1 then
			local ids = {}

			for i, cd in ipairs(hits) do
				ids[i] = cd.id
			end

			return nil, "\"" .. q .. "\" could be: " .. table.concat(ids, ", ")
		end
	end

	return nil, "No card \"" .. q .. "\""
end

local function cardsOf(n)
	local out = {}

	for i, id in ipairs(pvp.rlCards[n] or {}) do
		out[i] = id
	end

	return out
end

local function cardsLine(n)
	local cnt, order = {}, {}

	for _, id in ipairs(pvp.rlCards[n] or {}) do
		if not cnt[id] then
			order[#order + 1] = id
		end

		cnt[id] = (cnt[id] or 0) + 1
	end

	for i, id in ipairs(order) do
		order[i] = cnt[id] > 1 and (id .. " x" .. cnt[id]) or id
	end

	return "P" .. n .. " " .. nameOf(n) .. ": " .. (#order > 0 and table.concat(order, ", ") or "no cards")
end

local function needRL()
	if not (pvp.match and pvp.mode == RL.id) then
		error("Not in a Roguelike match", 0)
	end
end

local function needMatch()
	if not pvp.match then
		error("Not in a match", 0)
	end
end

local function send(msg)
	coop().net.session.send(msg, true)
end

-- On the owner's screen ------------------------------------------------------------------------------------------

local function apply(msg)
	local c = coop()
	local me = c.net.session.myId()

	if msg.op == "zone" then
		pvp.cmdNoZone = not msg.on or nil
		pvp.zone = nil

		if msg.on and type(msg.zone) == "table" then
			pvp.zone = msg.zone
			pvp.zone.start = now() - (tonumber(msg.age) or 0)
		end
	elseif msg.op == "wins" then
		for _, e in ipairs(type(msg.w) == "table" and msg.w or {}) do
			pvp.entry(tonumber(e[1])).wins = tonumber(e[2]) or 0
		end

		if msg.clear then
			pvp.champion = nil
		end
	elseif tonumber(msg.to) == me then
		local p = c.players[1]

		if msg.op == "god" then
			pvp.cmdGod = msg.on and true or nil
		elseif msg.op == "hp" and p and not p.dead then
			p.health = math.max(1, math.min(p.maxHealth or 100, tonumber(msg.v) or p.maxHealth or 100))
		end
	end
end

-- Commands (host) ------------------------------------------------------------------------------------------------

local cmds, order = {}, {}

-- args: one completion kind per argument (see "Completion" below), so a new command gets Tab completion too.
local function def(name, usage, fn, args)
	cmds[name] = { usage = usage, fn = fn, args = args or {} }
	order[#order + 1] = name
end

local function cardCmd(sign)
	return function(a)
		needRL()

		local ids = assert(targets(a[1]))
		local cd, err = findCard(a[2])

		if not cd then
			error(err, 0)
		end

		local k = a[3] == "all" and 99 or math.max(1, math.floor(tonumber(a[3] or 1) or 1))

		for _, n in ipairs(ids) do
			local list = cardsOf(n)

			if sign > 0 then
				for _ = 1, math.min(k, 20) do
					list[#list + 1] = cd.id
				end
			else
				local left = k

				for i = #list, 1, -1 do
					if left > 0 and list[i] == cd.id then
						table.remove(list, i)
						left = left - 1
					end
				end
			end

			RL.setCards(n, list)
			say(cardsLine(n))
		end
	end
end

def("give", "/give <n|all> <card> [count]: add cards", cardCmd(1), { "@player", "@card" })
def("take", "/take <n|all> <card> [count|all]: remove cards", cardCmd(-1), { "@player", "@owned", "all" })

def("clear", "/clear <n|all>: remove all cards", function(a)
	needRL()

	for _, n in ipairs(assert(targets(a[1] or "?"))) do
		RL.setCards(n, {})
		say(cardsLine(n))
	end
end, { "@player" })

def("cards", "/cards [n]: list cards (no n: everyone; /cards ids: every card id)", function(a)
	if a[1] == "ids" then
		local ids = {}

		for i, cd in ipairs(RL.CARDS) do
			ids[i] = cd.id
		end

		return say(table.concat(ids, " "))
	end

	for _, n in ipairs(assert(targets(a[1] or "all"))) do
		say(cardsLine(n))
	end
end, { "@player ids" })

def("rounds", "/rounds clear | <n|all> <wins>: set round wins", function(a)
	needMatch()

	local clear = a[1] == "clear"
	local ids = clear and rosterIds() or assert(targets(a[1]))
	local wins = clear and 0 or tonumber(a[2])

	if not wins then
		error("Usage: /rounds <n|all> <wins>", 0)
	end

	local w = {}

	for _, n in ipairs(ids) do
		pvp.entry(n).wins = math.max(0, math.floor(wins))
		w[#w + 1] = { n, pvp.entry(n).wins }
	end

	if clear then
		pvp.champion = nil
	end

	pvp.savePurse()
	send({ t = "pcx", op = "wins", w = w, clear = clear or nil })

	local parts = {}

	for _, n in ipairs(rosterIds()) do
		parts[#parts + 1] = "P" .. n .. " " .. (pvp.entry(n).wins or 0)
	end

	say("Wins (" .. pvp.winsNeeded() .. " to win): " .. table.concat(parts, ", "))
end, { "@player clear" })

def("round", "/round next [winner n]: end this round now (no winner: a draw)", function(a)
	needMatch()

	if a[1] ~= "next" then
		error("Usage: /round next [n]", 0)
	end

	if pvp.phase ~= "live" or pvp.scored then
		error("No round running (phase " .. tostring(pvp.phase) .. ")", 0)
	end

	local win = 0

	if a[2] then
		win = assert(targets(a[2]))[1]
	end

	pvp.endRound(win)
	say(win ~= 0 and ("Round to P" .. win) or "Round ended, a draw")
end, { "next", "@player" })

def("restart", "/restart: a new match on this map (PVP_TILES: a new layout)", function()
	needMatch()

	local id = mapId()

	say("Restarting on " .. tostring(id))
	pvp.start(id)
end)

def("map", "/map regen [players]: new layout now, score and cards kept", function(a)
	needMatch()

	if a[1] ~= "regen" then
		error("Usage: /map regen [players]", 0)
	end

	local id = mapId()
	local data = id and G.maps and G.maps.getData and G.maps:getData(id)

	if not (data and data.regenerate == true) then
		error(tostring(id) .. " doesn't build itself (only PVP_TILES does)", 0)
	end

	-- Sticky: later layouts (new rounds, /restart) keep this size until "/map regen" without a number.
	G.PVP_TILES_PLAYERS = tonumber(a[2]) and math.max(2, math.min(8, math.floor(tonumber(a[2])))) or nil

	-- The same reload a won game does in pvp.tick: joiners hear "prld" first so their load starts a round too.
	local c = coop()

	pvp.resetAt, pvp.nextAt = nil, nil
	pvp.pool, pvp.flagPool = nil, nil
	pvp.roundReload = true
	send({ t = "prld", map = id })
	say("New layout for " .. (G.PVP_TILES_PLAYERS and (G.PVP_TILES_PLAYERS .. " players") or "the roster"))
	pvp.starting = true

	local ok, err = pcall(G.game.loadMap, id)

	pvp.starting = false

	if not ok then
		pvp.roundReload = nil
		c.log.info("pvp: /map regen failed: " .. tostring(err))
		error("Reload failed: " .. tostring(err), 0)
	end
end, { "regen" })

local function forEach(a, op, msg, line)
	needMatch()

	for _, n in ipairs(assert(targets(a))) do
		msg.op, msg.to = op, n
		apply(msg)
		send(msg)
		say(line(n))
	end
end

def("hp", "/hp <n|all> <value>: set health", function(a)
	local v = tonumber(a[2])

	if not v then
		error("Usage: /hp <n|all> <value>", 0)
	end

	forEach(a[1], "hp", { t = "pcx", v = v }, function(n)
		return "P" .. n .. " health " .. v
	end)
end, { "@player" })

def("heal", "/heal [n|all]: full health", function(a)
	forEach(a[1] or "all", "hp", { t = "pcx", v = 1e9 }, function(n)
		return "P" .. n .. " healed"
	end)
end, { "@player" })

def("god", "/god <n|all> [on|off]: take no damage (toggles)", function(a)
	local ids = assert(targets(a[1] or "?"))
	pvp.cmdGodOf = pvp.cmdGodOf or {}

	for _, n in ipairs(ids) do
		local on = a[2] == "on" or (a[2] ~= "off" and not pvp.cmdGodOf[n])

		pvp.cmdGodOf[n] = on or nil
		forEach(tostring(n), "god", { t = "pcx", on = on or nil }, function()
			return "P" .. n .. " god mode " .. (on and "on" or "off")
		end)
	end
end, { "@player", "on off" })

def("zone", "/zone off|on: no zone for the rest of the match / a new zone now", function(a)
	needMatch()

	local on = a[1] == "on"

	if not on and a[1] ~= "off" then
		error("Usage: /zone off|on", 0)
	end

	pvp.cmdNoZone = not on or nil

	local z = on and (pvp.phase == "live" or pvp.phase == "count") and pvp.pickZone() or nil

	if z then
		z.start = now()
	end

	pvp.zone = z
	send({ t = "pcx", op = "zone", on = on or nil, zone = z, age = 0 })
	say(on and (z and "Zone on, closing from now" or "Zone on from the next round") or "Zone off for this match")
end, { "off on" })

def("help", "/help: this list", function()
	say("Players by number (P1 = host) or all. Tab completes.")

	for _, name in ipairs(order) do
		say(cmds[name].usage)
	end
end)

-- Completion (co-op's chat hint line + Tab) ----------------------------------------------------------------------

-- Each kind: (words typed so far after the command) -> { { v = text to insert, label = shown }, ... }.
local kinds = {}

function kinds.player()
	local out = {}

	for _, n in ipairs(rosterIds()) do
		out[#out + 1] = { v = tostring(n), label = n .. " " .. tostring(nameOf(n)), key = norm(nameOf(n)) }
	end

	out[#out + 1] = { v = "all" }

	return out
end

function kinds.card()
	local out = {}

	for _, cd in ipairs(RL.CARDS or {}) do
		out[#out + 1] = { v = cd.id, key = norm(cd.name) }
	end

	return out
end

-- /take: only cards the named player(s) hold.
function kinds.owned(a)
	local out, seen = {}, {}

	for _, n in ipairs(targets(a[1]) or {}) do
		for _, id in ipairs(pvp.rlCards[n] or {}) do
			if not seen[id] then
				seen[id] = true
				out[#out + 1] = { v = id }
			end
		end
	end

	return out
end

-- "/gi" -> start of the word being typed, { matches }, usage line (nil for a joiner: no hints).
-- Prefix matches first (on v, or on key: a player's or card's name), then substring ones, like findCard.
local function complete(line)
	local c = coop()

	if not (c and c.net.session.isHost()) or line:sub(1, 1) ~= "/" then
		return nil
	end

	local words = {}

	for w in line:sub(2):gmatch("%S+") do
		words[#words + 1] = w:lower()
	end

	if line:match("%s$") or #words == 0 then
		words[#words + 1] = ""
	end

	local word = words[#words]
	local start = #line - #word + 1
	local cands, usage = {}, nil

	if #words == 1 then
		for _, name in ipairs(order) do
			cands[#cands + 1] = { v = name, label = "/" .. name }
		end
	else
		local cmd = cmds[words[1]]
		local spec = cmd and cmd.args[#words - 1]

		usage = cmd and cmd.usage

		for alt in (spec or ""):gmatch("%S+") do
			if alt:sub(1, 1) == "@" then
				for _, it in ipairs(kinds[alt:sub(2)]({ unpack(words, 2) })) do
					cands[#cands + 1] = it
				end
			else
				cands[#cands + 1] = { v = alt }
			end
		end
	end

	local q, pre, sub = norm(word), {}, {}

	for _, it in ipairs(cands) do
		local v, k = norm(it.v), it.key or ""

		it.label = it.label or it.v

		if v:sub(1, #q) == q or k:sub(1, #q) == q then
			pre[#pre + 1] = it
		elseif v:find(q, 1, true) or k:find(q, 1, true) then
			sub[#sub + 1] = it
		end
	end

	for _, it in ipairs(sub) do
		pre[#pre + 1] = it
	end

	return start, pre, usage
end

pvp.cmdComplete = complete

local function run(line)
	local c = coop()

	if not c.net.session.isHost() then
		return say("Chat commands are host only")
	end

	local words = {}

	for w in line:sub(2):gmatch("%S+") do
		words[#words + 1] = w:lower()
	end

	local name = table.remove(words, 1)
	local cmd = cmds[name or ""]

	if not cmd then
		return say("Unknown command /" .. tostring(name) .. " (/help)")
	end

	local ok, err = pcall(cmd.fn, words)

	if not ok then
		say(tostring(err):gsub("^[^:]*:%d+: ", "") .. "  (" .. cmd.usage .. ")")
	end

	c.log.info("pvp cmd: " .. line .. (ok and "" or (" -> " .. tostring(err))))
end

pvp.cmdRun = run -- the test harness types through this too

-- Hooks ----------------------------------------------------------------------------------------------------------

-- God: the owner's own damage rule (pvp.lua's takeDamage calls the mode's hurt for its own player).
local origHurt = RL.hurt

function RL.hurt(self, damage, by)
	if pvp.cmdGod then
		return 0
	end

	return origHurt(self, damage, by)
end

-- Zone off: the round's zone (from "pcount" or the host's tryCount) is dropped on every screen.
local origZoneTick = pvp.zoneTick

function pvp.zoneTick(me, t)
	if pvp.cmdNoZone then
		pvp.zone = nil
	end

	return origZoneTick(me, t)
end

local origEnd = pvp.endMatch

function pvp.endMatch(...)
	pvp.cmdGod, pvp.cmdGodOf, pvp.cmdNoZone = nil, nil, nil

	return origEnd(...)
end

local function install()
	local c = coop()

	if not c then
		return
	end

	c.chatCommand = run
	c.chatComplete = complete
	c.net.session.on("pcx", function(msg)
		if not c.net.session.isHost() then
			apply(msg)
		end
	end)
end

if coop() then
	install()
else
	events:addFunctionReceiver({}, install, game.EVENTS.POST_MODS_LOADED)
end
