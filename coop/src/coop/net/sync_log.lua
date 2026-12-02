-- Desync log. Every SAMPLE ticks each machine writes what it simulates (players, NPCs, doors, floor items) to
-- <save dir>\coop_sync_states_p<n>.txt, so tools/sync_diff.py can line up host and joiner and find where they part.
-- Not meant for people. A line holds only what changed since the previous one, a keyframe ("K") everything:
--   <host tick>;<local ms>;<rtt ms>;<K|.>;<tok> <tok> ...    tok = key=v,v,...  or  -key (gone)
--   p<netId> = x,y,look                     q<netId> = weapon,ammoType,mag,reserve,hp,dead,stand
--   n<id>    = x,y,view                     a<id>    = hp,alertness,state,anim1,anim2,legs,unconscious,dead,
--                                                      suspicion,weapon,mag   (corpses keep their n/a entries)
--   d<id>    = kind,angle (deg) | x/y,opened,locked
--   e<id>    = door internals: angular speed (deg/s),moving,closing,targetRotation,bashing,doorHealth,lockBroken,
--              lastOpener,touching now,last pusher,simulated here,claimed by this machine,x,y
--              (actors: p<netId> or object ID, "+")
--   o<id>    = owner,gen,previous owner while a hand-off runs   (every entity in the ownership table, own.lua)
--   r<netId> = torso anim,legs anim,state,look (players: own on its screen, the copy everywhere else; look = animVar,
--                                               "player" masked, "plyhair" bare-headed, empty = none)
--   f<id>    = class,x,y                        (fires: spreading fire, burning barrels)
--   i<key>   = class,x,y            (dropped guns keyed by their network tag "w<wid>", the rest by object ID)
-- Other lines: "#S <date> <version> <role> p<n>" starts a session, "#W <host tick> <mapID>" a world (level, reload),
-- "#E <host tick> <local ms> <text>" an event as it happens, between the samples: ownership (coop/net/own.lua: own,
-- hand, took, claim, deny, timeouts), damage (coop/net/hits.lua: "dmg <target> <amount> k=<type> by=<attacker>
-- apply|send|drop hp=<before>><after>", "hitin ..." a hit from another screen and what came of it) and every shot
-- this screen sees ("shot <shooter> <weapon> mag=<n>": own, copies and NPCs).
-- A tick is 1/60 s of the host's clock since the session start (the game has no fixed tick: players move every
-- frame at any frame rate, NPCs think at 30 Hz). The host sends its tick ("tk") with every sample; a joiner
-- counts on from the last one it got, so both machines sample on the same tick numbers.
-- Numbers are rounded to 0.01, booleans are 1/0, a missing value is empty.

local sl = {
	TICK = 60, -- per second
	SAMPLE = 30, -- ticks (2 a second; 8 = 7.5/s cost joiners hitches long enough to drop their ownership, 2026-10-26)
	KEY_EVERY = 10, -- samples (~5 s): a full line, so a reader can start anywhere
	FLUSH = 1, -- seconds between disk writes
	KEEP = 3, -- sessions kept in the file
	active = false,
	file = nil,
	buf = {},
	flushTimer = 0,
	hostTick = nil, -- joiner: the last "tk" received
	hostTickAt = nil, -- joiner: when it arrived
	lastSample = nil,
	samples = 0,
	last = {}, -- key -> value string of the previous line
	world = nil,
	pusher = setmetatable({}, { __mode = "k" }), -- door -> the last actors seen touching it
}
COOP.net.syncLog = sl

local session = COOP.net.session
local P = COOP.players
local G = COOP.native.G

-- ponytail: a fixed class list; a pickup class missing here simply isn't logged, add it when one shows up.
local ITEMS = {
	dropped_weapon = true, dropped_mag = true, ammo_pickup = true, bandage = true, armor = true, keycard = true,
	money_pickup = true, pizza = true, throwable_object = true,
}
local DOORS = { door = true, door_garage = true, door_sliding = true, keycard_door = true }
local FIRES = { fire_spreading = true, burning_barrel = true }

local function num(v)
	if type(v) ~= "number" or v ~= v then
		return ""
	end

	-- Not string.format + gsub: a sample formats a few thousand numbers, and that took ~2 ms per sample.
	local r = math.floor(v * 100 + 0.5) / 100

	if r == math.floor(r) then
		return string.format("%d", r)
	end

	return tostring(r)
end

local function val(v)
	if type(v) == "number" then
		return num(v)
	elseif type(v) == "boolean" then
		return v and "1" or "0"
	end

	return v == nil and "" or tostring(v)
end

local function flag(v)
	return v and "1" or "0" -- nil and false are the same state; one side often has nil where the other has false
end

-- Animations by name: their IDs differ between machines with other mods or DLCs (coop/net/sync_npcs.lua).
local function aname(a)
	return a and G.tdas and G.tdas.nameByCount[a] or a
end

local function id(o)
	return o.getID and o:getID() or tostring(o)
end

-- Values joined with plain ".." (no varargs/table per entity): a sample builds a few hundred of these.
local function ref(a)
	if type(a) ~= "table" then
		return a
	end

	local n = P.api.isCoopPlayer(a) and P.api.netId(a)

	return n and ("p" .. n) or id(a)
end

-- What the door code and the door sync (COOP.net.world) hold about a door: why it is where it is.
local function doorInternals(o, now)
	local sw, v = COOP.net.world, val
	local touching = {}

	for _, a in pairs(o.touchers or {}) do
		touching[#touching + 1] = ref(a)
	end

	table.sort(touching)
	touching = table.concat(touching, "+")

	if touching ~= "" then
		sl.pusher[o] = touching
	end

	return v(math.deg(o.body:getAngularVelocity())) .. "," .. flag(o.moving) .. "," .. flag(o.closing) .. ","
		.. v(o.targetRotation) .. "," .. flag(o.bashing) .. "," .. v(o.doorHealth) .. "," .. flag(o.lockBroken) .. ","
		.. v(o.lastOpener and ref(o.lastOpener) or o.lastOpenerID) .. "," .. touching .. "," .. v(sl.pusher[o]) .. ","
		.. flag(COOP.net.own.isMine(o)) .. "," .. flag(o.getID and COOP.net.own.claims[o:getID()] ~= nil) .. ","
		.. v(o.x) .. "," .. v(o.y)
end

local function collect()
	local cur, v, now = {}, val, love.timer.getTime()
	local own = COOP.net.own

	for oid, n in pairs(own.owner) do
		local w = own.win[oid]

		cur["o" .. oid] = "p" .. n .. "," .. v(own.gen[oid]) .. "," .. (w and ("p" .. w.n) or "")
	end

	for slot = 1, COOP.MAX_PLAYERS do
		local p = P[slot]
		local n = p and P.api.netId(p)

		if n then
			local w = p.weapon

			cur["p" .. n] = v(p.x) .. "," .. v(p.y) .. "," .. v(p.lookAngle)
			local an = p.avatar and p.avatar.curSectionAnim or {}

			cur["r" .. n] = v(aname(an[1])) .. "," .. v(aname(an[2])) .. "," .. v(p.state and p.state.id) .. "," .. v(p.animVar)
			cur["q" .. n] = (w and (v(w:getID()) .. "," .. v(w.ammoType) .. "," .. v(w.mag) .. "," .. v(p.ammo and p.ammo[w.ammoType]))
				or ",,,") .. "," .. v(p.health) .. "," .. flag(p.dead) .. "," .. v(p.standState)
		end
	end

	for _, npc in ipairs(game.worldObject:getNPCs()) do
		if not P.api.isCoopPlayer(npc) then
			local av, w, i = npc.avatar, npc.weapon, id(npc)
			local anim = av and av.curSectionAnim or {}

			cur["n" .. i] = v(npc.x) .. "," .. v(npc.y) .. "," .. v(npc.viewAngle)
			cur["a" .. i] = v(npc.health) .. "," .. v(npc.alertnessID) .. "," .. v(npc.state and npc.state.id) .. ","
				.. v(aname(anim[1])) .. "," .. v(aname(anim[2])) .. "," .. flag(av and av.sectionStates and av.sectionStates[1]) .. ","
				.. flag(npc.unconscious) .. "," .. flag(npc.dead) .. "," .. v(npc.suspicion) .. ","
				.. (w and (v(w:getID()) .. "," .. v(w.mag)) or ",")
		end
	end

	for _, o in ipairs(game.worldObject.objects or {}) do
		local class = o.class

		if DOORS[class] and o.body and not o.body:isDestroyed() then
			local state = "," .. flag(o.opened) .. "," .. flag(o.locked)

			if class == "door_sliding" then
				local bx, by = o.body:getPosition()

				cur["d" .. id(o)] = "s," .. v(bx) .. "," .. v(by) .. state
			elseif o.garageAnimation then
				cur["d" .. id(o)] = "g,," .. state
			else
				cur["d" .. id(o)] = "w," .. v(math.deg(o.body:getAngle())) .. "," .. state
			end

			cur["e" .. id(o)] = doorInternals(o, now)
		elseif FIRES[class] and o._isValid ~= false then
			cur["f" .. id(o)] = class .. "," .. v(o.x) .. "," .. v(o.y)
		elseif ITEMS[class] and o._isValid ~= false then
			local x, y = o.x, o.y

			if o.body and not o.body:isDestroyed() then
				x, y = o.body:getPosition()
			end

			cur["i" .. (o.coopWid and ("w" .. o.coopWid) or id(o))] = class .. "," .. v(x) .. "," .. v(y)
		end
	end

	return cur
end

local function flush()
	if sl.file and #sl.buf > 0 then
		pcall(G.love.filesystem.append, sl.file, table.concat(sl.buf))
		sl.buf = {}
	end

	sl.flushTimer = 0
end

local function write(line)
	sl.buf[#sl.buf + 1] = line .. "\n"
end

-- Files over CAP bytes keep only their newest KEEP_BYTES, cut at a line start (a 3-player evening reached 19 MB,
-- too big to send, Tim 2026-10-26). Only at a level start or session start, where the read and rewrite can't
-- stutter play.
sl.CAP, sl.KEEP_BYTES = 5 * 1024 * 1024, 3 * 1024 * 1024

local function capped(text)
	if #text <= sl.CAP then
		return text
	end

	local cut = text:find("\n", #text - sl.KEEP_BYTES, true) or #text - sl.KEEP_BYTES
	local kept = text:sub(cut + 1)
	-- Readers (tools/sync_diff.py) need a session header before any data: carry the cut session's along.
	local header = ""

	if not kept:find("^#S ") then
		local s = 1

		for at in text:sub(1, cut):gmatch("()\n#S ") do
			s = at + 1
		end

		header = text:sub(1, cut):match("^#S [^\n]*\n", s) or ""
	end

	return header .. "#T older lines cut (file over " .. math.floor(sl.CAP / 1048576) .. " MB)\n" .. kept
end

local function capFile()
	local fs = G.love.filesystem
	local info = sl.file and fs.getInfo(sl.file)

	if info and info.size and info.size > sl.CAP then
		flush()
		pcall(fs.write, sl.file, capped(fs.read(sl.file) or ""))
	end
end

local function sample(tick)
	if sl.world ~= game.worldObject then
		sl.world = game.worldObject
		sl.last, sl.samples = {}, 0
		capFile()
		write("#W " .. tick .. " " .. tostring(game.worldObject.mapID))
	end

	local key = sl.samples % sl.KEY_EVERY == 0
	local cur = collect()
	local toks = {}

	for k, v in pairs(cur) do
		if key or sl.last[k] ~= v then
			toks[#toks + 1] = k .. "=" .. v
		end
	end

	if not key then
		for k in pairs(sl.last) do
			if cur[k] == nil then
				toks[#toks + 1] = "-" .. k
			end
		end
	end

	table.sort(toks)
	sl.last = cur
	sl.samples = sl.samples + 1

	local ms = math.floor((love.timer.getTime() - sl.started) * 1000)

	write(tick .. ";" .. ms .. ";" .. (COOP.net.transport.rtt() or "") .. ";" .. (key and "K" or ".") .. ";" .. table.concat(toks, " "))
end

-- Cut the file down to the last KEEP-1 sessions, then start a new one.
local function start()
	local fs = G.love.filesystem

	sl.file = "coop_sync_states_p" .. session.myId() .. ".txt"

	local old = fs.getInfo(sl.file) and fs.read(sl.file) or ""
	local starts, i = {}, 1

	while true do
		local s = old:find("#S ", i, true)

		if not s then
			break
		end

		if s == 1 or old:sub(s - 1, s - 1) == "\n" then
			starts[#starts + 1] = s
		end

		i = s + 3
	end

	if #starts >= sl.KEEP then
		old = old:sub(starts[#starts - sl.KEEP + 2])
	end

	old = capped(old)

	pcall(fs.write, sl.file, old .. string.format("#S %s %s %s p%d\n", G.os.date("%Y-%m-%d %H:%M:%S"), COOP.VERSION,
		session.role, session.myId()))

	sl.active, sl.buf, sl.flushTimer = true, {}, 0
	sl.hostTick, sl.hostTickAt, sl.lastSample = nil, nil, nil
	sl.last, sl.samples, sl.world = {}, 0, nil
	sl.started = love.timer.getTime()
end

session.onState(function(state)
	if state == "ready" and COOP.NET_LOG and not sl.active then
		start()
	elseif sl.active and (state == "offline" or (state == "listening" and session.isHost())) then
		flush()
		sl.active = false
	end
end)

session.on("tk", function(msg)
	if sl.active and session.isClient() and type(msg.k) == "number" and msg.k > (sl.hostTick or -1) then
		sl.hostTick, sl.hostTickAt = msg.k, love.timer.getTime()
	end
end)

-- The host's tick now, or nil before a joiner has heard one.
local function hostTickNow()
	local now = love.timer.getTime()

	if session.isHost() then
		return math.floor((now - sl.started) * sl.TICK)
	elseif sl.hostTick then
		return sl.hostTick + math.floor((now - sl.hostTickAt) * sl.TICK)
	end
end

sl.ref = ref

function sl.event(text)
	local tick = sl.active and hostTickNow()

	if tick then
		write(string.format("#E %d %d %s", tick, math.floor((love.timer.getTime() - sl.started) * 1000), text))
	end
end

-- Every shot this screen sees (own, copies, NPCs). A fixed receiver, removed first: a hot reload runs this again.
if weapons and weapons.EVENTS and weapons.EVENTS.FIRED then
	G.COOP_SL_SHOT = G.COOP_SL_SHOT or {}
	pcall(events.removeFunctionReceiver, events, G.COOP_SL_SHOT, weapons.EVENTS.FIRED)
	events:addFunctionReceiver(G.COOP_SL_SHOT, function(_, w)
		if sl.active and type(w) == "table" and w.owner then
			sl.event("shot " .. tostring(ref(w.owner)) .. " " .. tostring(w.getID and w:getID()) .. " mag=" .. tostring(w.mag))
		end
	end, weapons.EVENTS.FIRED)
end

function sl.update(dt)
	if not sl.active then
		return
	end

	sl.flushTimer = sl.flushTimer + dt

	if sl.flushTimer >= sl.FLUSH then
		flush()
	end

	local tick = hostTickNow()

	if not tick then
		return -- no host tick yet: nothing to stamp lines with
	end

	tick = tick - tick % sl.SAMPLE

	if (sl.lastSample and tick <= sl.lastSample) or not game.worldObject then
		return
	end

	-- A world being loaded (a joiner's still holds the menu's or the old level's state) isn't the shared one yet.
	-- A joiner's load can land in the same world object, so after any load the next line starts a new world.
	if COOP.net.snapshot.loading or (G.loadingScreen and G.loadingScreen.active) then
		sl.world = nil

		return
	end

	sl.lastSample = tick

	if session.isHost() then
		session.send({ t = "tk", k = tick }, false)
	end

	sample(tick)
end
