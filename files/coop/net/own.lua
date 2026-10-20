-- Ownership: every synced world entity (NPCs, doors, cameras, breaker boxes) has one owner, the player most involved
-- with it. The owner's world simulates it and streams its state; every other world, the host's too, shows that.
-- Players own themselves. The host only referees who owns what: each machine sees a slightly different world and
-- would disagree. Measure: each player's attention point (where its crosshair ray meets the first wall, sent in
-- "ps" as ax/ay) plus a body bonus (doors in reach: the body wins outright; goons close by: slight priority).
--
--   own   (reliable, host -> all): { e = epoch, l = { {id, owner, gen}, ... } }, the whole table every FULL_EVERY s.
--         The epoch goes up whenever the host's world reloads (gens restart): a joiner on an older epoch starts over.
--   claim (reliable, player -> host): { id }  this player acts on the entity (door push/action, carrying a body)
--   deny  (reliable, host -> that player): { id }  claim refused (the owner is right there too): stop predicting
--   hand  (reliable, relayed): { id, g, d }   old owner -> new owner: full state (goons: the game's own save)
--   took  (reliable, relayed): { id, g }      new owner is simulating: the old one stops, viewers follow the new
--
-- Hand-off is make-before-break: the old owner keeps simulating and streaming until "took", so nothing freezes.
-- During that window both worlds run the entity; viewers keep following the old owner until "took" (or the new
-- owner's first state). Every state entry carries its gen (g): own.accept drops anything not from the active
-- streamer. Terminal events (death) are taken from either owner of an open window.

local own = {
	RATE = 0.2, -- host scoring
	FULL_EVERY = 5,
	-- Tuning knobs (world units; weapons.PIXEL_TO_MS = 30.5 per meter)
	REACH = 46, -- a door etc. this close to a body is that player's, score 0
	-- Doors, cameras, boxes only change owner for a body this close (by body distance); farther away the current owner
	-- keeps them. An untouched door simulates nothing, and attention-point sweeps handed idle doors around for nothing
	-- (1411 door hand-offs in a 4-minute stress run, 163 of them within a second of the last).
	OBJECT_NEAR = 138,
	GOON_NEAR = 61, -- a goon this close to a body gets the body bonus
	GOON_BODY_FACTOR = 0.75,
	SWITCH_MARGIN = 0.7, -- a challenger must score under 70% of the owner's...
	HOLD = { npc = 1.5, door = 0.3, camera = 0.3, box = 0.3 }, -- ...for this long
	MAX_RANGE = 25 * 30.5, -- everyone farther: the current owner keeps it
	CLAIM_TIME = 0.5, -- a claim counts as ours this long without an answer
	HAND_WAIT = 1, -- new owner: no hand by then, start from our own copy
	WINDOW_MAX = 2, -- old owner: no took by then, stop anyway
	SILENT = 1, -- a player without a "ps" this long can't own anything new; its entities move on

	kinds = {}, -- name -> { list = fn() -> entities, match = fn(e), reach/goon = bool, save = fn(e), load = fn(e, data) }
	order = {}, -- kind names, registration order
	owner = {}, -- id -> network ID (the host's latest word)
	gen = {}, -- id -> gen of that owner
	win = {}, -- id -> { n, g, at } previous owner while its hand-off window is open
	waiting = {}, -- new owner: id -> time it started waiting for the hand
	claims = {}, -- id -> time this machine claimed it
	claimBlock = {}, -- id -> no new claim before this time (after a deny)
	early = {}, -- id -> a hand that arrived before the "own" entry it belongs to
	-- id -> a took that arrived before its "own" entry: a host claiming for itself sends took, then the table.
	-- Dropped, it left the old owner simulating its copy for WINDOW_MAX (a door 90 degrees off for 2 s).
	earlyTook = {},
	prev = {}, -- id -> { n, untilT } the owner before the last hand-off, still heard on deaths for TERMINAL_GRACE
	TERMINAL_GRACE = 2,
	DENY_HOLD = 1,
	epoch = nil, -- host: counts its world reloads; joiner: the host's, from "own"
	challenger = {}, -- host: id -> { n, since }
	handoffs = 0, -- for the log: per minute
	handoffTimer = 60,
	timer = 0,
	fullTimer = 0,
}
COOP.net.own = own

local session = COOP.net.session
local P = COOP.players

local function now()
	return love.timer.getTime()
end

local function online()
	return session.ready() and game.worldObject ~= nil
end

-- Ownership events into the desync log (coop_sync_states_p<n>.txt, "#E" lines).
local function ev(fmt, ...)
	local sl = COOP.net.syncLog

	if sl and sl.event then
		sl.event(string.format(fmt, ...))
	end
end

-- A world being loaded, reset or replaced: no raycasts, no refereeing, no puppet moves until it's done (two silent
-- exits happened right at a load-alongside; the per-frame netcode stays out of a world being torn down).
function own.loading()
	local ls = COOP.native.G.loadingScreen

	return COOP.net.snapshot.loading or (ls and ls:isActive()) or (game.worldObject and game.worldObject.isResetting)
		or false
end

local function idOf(e)
	return e and e.getID and e:getID() or nil
end

-- Actor <-> wire reference: players by network ID ("p<n>", each machine's own player is its slot 1), everything
-- else by object ID (the join snapshot gives every machine the same IDs).
function own.ref(a)
	if type(a) ~= "table" then
		return nil
	end

	local n = P.api.isCoopPlayer(a) and P.api.netId(a)

	if n then
		return "p" .. n
	end

	return a.getID and a:getID() or nil
end

function own.deref(r)
	local n = type(r) == "string" and r:match("^p(%d+)$")

	if n then
		return P.api.actorFor(tonumber(n))
	end

	return r and game.getObjectByID(r) or nil
end

-- Players simulate themselves; everything else by ownership.
function own.simulatesHere(a)
	if P.api.isCoopPlayer(a) then
		return not online() or a == P[1]
	end

	return own.isMine(a)
end

function own.register(name, kind)
	if not own.kinds[name] then
		own.order[#own.order + 1] = name
	end

	own.kinds[name] = kind
end

-- Simulation -----------------------------------------------------------------------------------------------

-- Does this machine run this entity's own code (AI, physics, auto-close, damage)? Offline and unsynced: yes.
local function mineId(id)
	local me = session.myId()
	local c = own.claims[id]

	if c and now() - c < own.CLAIM_TIME then
		return true
	end

	local w = own.win[id]

	if w and w.n == me then
		return true -- old owner: still simulating until the new one took over
	end

	local o = own.owner[id]

	if o == nil then
		return session.isHost() -- before the first table: the referee's world runs it
	end

	return o == me and not own.waiting[id]
end

function own.isMine(e)
	local id = idOf(e)

	return not online() or not id or mineId(id)
end

function own.isPuppet(e)
	return not own.isMine(e)
end

-- The gen this machine streams an entity under (the old owner keeps its own during the window).
function own.genOf(id)
	local w = own.win[id]

	if w and w.n == session.myId() then
		return w.g
	end

	return own.gen[id] or 0
end

-- Should this machine apply a state from player n with gen g? Only the active streamer's, never for its own.
function own.accept(id, n, g)
	if not online() or mineId(id) then
		return false
	end

	local w = own.win[id]

	if w then
		return n == w.n and g == w.g
	end

	if own.owner[id] == nil then
		return n == 1 -- before the first table: the referee's world runs it
	end

	return n == own.owner[id] and (g == nil or g == own.gen[id])
end

-- Terminal events (a death, a removal) from either owner of an open window.
function own.acceptTerminal(id, n)
	local w, p = own.win[id], own.prev[id]

	return n == own.owner[id] or (w and n == w.n) or (own.owner[id] == nil and n == 1)
		or (p ~= nil and p.n == n and now() < p.untilT)
end

-- Ownership changes ----------------------------------------------------------------------------------------

local function findKind(e)
	for _, name in ipairs(own.order) do
		local k = own.kinds[name]

		if k.match and k.match(e) then
			return k, name
		end
	end
end

-- The old owner can still kill or remove an entity it ran until the hand-off ended; that must count after the window
-- closed too (a goon killed by the old owner stayed up on the new owner's screen, playtest 2026-10-14).
local function rememberPrev(id)
	local w = own.win[id]

	if w then
		own.prev[id] = { n = w.n, untilT = now() + own.TERMINAL_GRACE }
	end
end

local function closeWindow(id)
	rememberPrev(id)
	own.win[id] = nil
end

local function startSimulating(id, why)
	ev("took %s g%s (%s)", tostring(id), tostring(own.gen[id]), why or "fresh")
	own.waiting[id] = nil
	closeWindow(id) -- our own view of the hand-off: done
	session.send({ t = "took", id = id, g = own.gen[id] }, true)
end

local applyHand

-- An entry of the host's table, here or from the wire.
local function applyEntry(id, n, g)
	if own.gen[id] and g <= own.gen[id] then
		return
	end

	local me = session.myId()
	local prev, prevG = own.owner[id], own.gen[id]

	own.owner[id], own.gen[id] = n, g
	own.handoffs = own.handoffs + 1

	-- A granted claim was already simulated here: no waiting for the old owner's state.
	local claimed = own.claims[id] and now() - own.claims[id] < own.CLAIM_TIME

	own.claims[id] = nil -- lost: the owner's stream puts it back
	ev("own %s P%s->P%s g%d%s", tostring(id), tostring(prev), tostring(n), g, claimed and " claimed" or "")

	local alive = prev and prev ~= n and session.roster[prev] ~= nil

	if alive then
		own.win[id] = { n = prev, g = prevG or 0, at = now() }
	else
		own.win[id] = nil
	end

	local e = game.getObjectByID(id)

	if prev == me and n ~= me and e then
		-- Losing it: our full state to the new owner. We keep simulating until it took over.
		local k = findKind(e)
		local data = k and k.save and COOP.log.guard("hand save " .. tostring(id), k.save, e)

		session.send({ t = "hand", id = id, g = g, to = n, d = data }, true)
		ev("hand-out %s g%d to P%s%s", tostring(id), g, tostring(n), data and "" or " (no state)")
	end

	if n == me and prev ~= me then
		if alive and not claimed then
			own.waiting[id] = now()

			local early = own.early[id]

			own.early[id] = nil

			if early and early.g == g then
				applyHand(early)
			end
		else
			startSimulating(id, claimed and "claimed" or "no previous owner")
		end
	end

	local took = own.earlyTook[id]

	own.earlyTook[id] = nil

	if took and took.g == g and took.n == n and own.win[id] then
		ev("took-in %s g%s from P%s (early)", tostring(id), tostring(g), tostring(n))
		closeWindow(id)
	end
end

local function clearTables()
	own.owner, own.gen, own.win, own.waiting, own.claims, own.challenger, own.claimBlock = {}, {}, {}, {}, {}, {}, {}
	own.early, own.prev, own.earlyTook = {}, {}, {}
end

session.on("own", function(msg)
	if session.isClient() then
		if msg.e ~= own.epoch then
			clearTables()
			own.epoch = msg.e
		end

		for _, l in ipairs(msg.l or {}) do
			applyEntry(l[1], l[2], l[3])
		end
	end
end)

-- The old owner sends its hand the moment the host's table names the new owner, often before that table reaches
-- the new owner (the host itself, or relayed): kept until the matching "own" entry arrives.
applyHand = function(msg)
	ev("hand-in %s g%s from P%s", tostring(msg.id), tostring(msg.g), tostring(msg.n))
	local e = game.getObjectByID(msg.id)
	local k = e and findKind(e)

	if k and k.load and msg.d then
		COOP.log.guard("hand load " .. tostring(msg.id), k.load, e, msg.d)
	end

	startSimulating(msg.id, "hand")
end

session.on("hand", function(msg)
	if msg.to ~= session.myId() then
		return
	end

	if (own.gen[msg.id] or 0) < msg.g then
		own.early[msg.id] = msg

		return
	end

	if own.owner[msg.id] == msg.to and own.gen[msg.id] == msg.g and own.waiting[msg.id] then
		applyHand(msg)
	end
end)

session.on("took", function(msg)
	if (own.gen[msg.id] or 0) < msg.g then
		own.earlyTook[msg.id] = msg

		return
	end

	if own.owner[msg.id] == msg.n and own.gen[msg.id] == msg.g then
		ev("took-in %s g%s from P%s", tostring(msg.id), tostring(msg.g), tostring(msg.n))
		closeWindow(msg.id)
	end
end)

-- Viewers: the new owner's first state also closes the window (a lost "took" can't keep us on the old one).
function own.sawState(id, n, g)
	local w = own.win[id]

	if w and n == own.owner[id] and g == own.gen[id] then
		closeWindow(id)
	end
end

-- Claims -----------------------------------------------------------------------------------------------------

local grantClaim

function own.claim(e)
	local id = idOf(e)

	if not online() or not id then
		return
	end

	if own.owner[id] == session.myId() then
		-- Ours but still waiting for the old owner's state: acting on it now means it runs here from now on. A door key
		-- pressed in that window set the door's flags, never moved it (still a puppet), and the hand then undid it:
		-- "pressed E, nothing happened" on both screens (redo_doors D3b under lag).
		if own.waiting[id] then
			startSimulating(id, "acted")
		end

		return
	end

	local c = own.claims[id]

	if c and now() - c < own.CLAIM_TIME * 0.5 then
		return -- already asked just now
	end

	if own.claimBlock[id] and now() < own.claimBlock[id] then
		return
	end

	own.claims[id] = now()
	ev("claim %s (owner P%s)", tostring(id), tostring(own.owner[id]))

	if session.isHost() then
		grantClaim(id, session.myId())
	else
		session.send({ t = "claim", id = id }, true)
	end
end

session.on("claim", function(msg)
	if session.isHost() then
		grantClaim(msg.id, msg.n)
	end
end)

local function denied(id)
	ev("denied %s", tostring(id))
	own.claims[id] = nil
	own.claimBlock[id] = now() + own.DENY_HOLD
end

session.on("deny", function(msg)
	if session.isClient() then
		denied(msg.id)
	end
end)

-- Host -------------------------------------------------------------------------------------------------------

-- Every player that can own something: alive, loaded in, heard from lately. { n, x, y, ax, ay }
local function candidates()
	local list = {}
	local sp = COOP.net.players
	local me = P[1]

	if me and not me.dead and me == game.playerActor and not sp.paused then
		local ax, ay = own.attention(me)

		list[#list + 1] = { n = session.myId(), x = me.x, y = me.y, ax = ax, ay = ay }
	end

	for _, n in ipairs(session.peerIds()) do
		local s = sp.states[n]
		local a = P.api.actorFor(n)

		-- fz: that player's world is paused (menu, loadout screen): whatever it owned would stand still for everyone.
		if s and a and not a.dead and not s.fz and not sp.awaiting[n] and s.at and now() - s.at < own.SILENT then
			list[#list + 1] = { n = n, x = s.x, y = s.y, ax = s.ax, ay = s.ay }
		end
	end

	return list
end

-- Lower = more involved.
function own.score(kind, e, c)
	local db = math.sqrt((e.x - c.x) ^ 2 + (e.y - c.y) ^ 2)

	-- Cameras sweep on their own: the nearest body runs them. Owned by someone who walked off (the 138-unit rule
	-- below), a camera far off that player's screen stopped turning for everyone (playtest 2026-10-14).
	if kind.byBody then
		return db
	end

	-- Corpses too: nobody near, nothing to simulate (carrying one claims it).
	if kind.reach or e.dead then
		return db <= own.REACH and 0 or db <= own.OBJECT_NEAR and db or math.huge
	end

	local s = c.ax and math.sqrt((e.x - c.ax) ^ 2 + (e.y - c.ay) ^ 2) or db

	if kind.goon and db <= own.GOON_NEAR then
		s = s * own.GOON_BODY_FACTOR
	end

	return s
end

local changes = {}

local function assign(id, n)
	local g = (own.gen[id] or 0) + 1

	own.challenger[id] = nil
	changes[#changes + 1] = { id, n, g }
	applyEntry(id, n, g)
end

grantClaim = function(id, n)
	local e = game.getObjectByID(id)
	local cur = own.owner[id]

	if not e or cur == n then
		return
	end

	local refuse = own.win[id] ~= nil -- a hand-off is still running

	-- The owner standing at it too keeps it.
	for _, c in ipairs(candidates()) do
		if c.n == cur and math.sqrt((e.x - c.x) ^ 2 + (e.y - c.y) ^ 2) <= own.REACH then
			refuse = true
		end
	end

	if refuse then
		if n == session.myId() then
			denied(id)
		else
			session.send({ t = "deny", id = id }, true, n)
		end

		return
	end

	assign(id, n)
	session.send({ t = "own", e = own.epoch, l = changes }, true)
	changes = {}
end

local function referee(full)
	local cands = candidates()
	local byN = {}

	for _, c in ipairs(cands) do
		byN[c.n] = c
	end

	if #cands == 0 then
		return
	end

	local t = now()

	-- Bodies being carried or dragged: by whom (that player's state, its copy here included).
	local carrier = {}

	for _, c in ipairs(cands) do
		local a = P.api.actorFor(c.n)
		local st = a and a.state
		local body = st and st.getBody and st:getBody()

		if body then
			carrier[body] = c.n
		end
	end

	-- Living NPCs and whose they are: a door next to a goon goes to the goon's owner, so the goon opens it in its own
	-- world instead of asking another machine (the door moved a round trip late and the goon walked through it).
	local movers = {}

	for _, npc in ipairs(own.kinds.npc and own.kinds.npc.list() or {}) do
		local o = npc.getID and own.owner[npc:getID()]

		if o and byN[o] and not npc.dead and not npc.unconscious and npc.x then
			movers[#movers + 1] = { npc.x, npc.y, o }
		end
	end

	local near2 = own.OBJECT_NEAR ^ 2

	for _, name in ipairs(own.order) do
		local kind = own.kinds[name]

		for _, e in ipairs(kind.list() or {}) do
			local id = idOf(e)

			if id and e.x and not own.win[id] then
				local cur = own.owner[id]
				local best, bestS, curS
				local scores = {}

				for _, c in ipairs(cands) do
					scores[c.n] = own.score(kind, e, c)
				end

				if carrier[e] then
					for n in pairs(scores) do
						scores[n] = n == carrier[e] and 0 or math.huge
					end
				elseif kind.reach and name == "door" then
					for _, mv in ipairs(movers) do
						local d2 = (mv[1] - e.x) ^ 2 + (mv[2] - e.y) ^ 2

						-- A player's body at the door (0) still beats any goon.
						if d2 <= near2 and math.sqrt(d2) < scores[mv[3]] then
							scores[mv[3]] = math.max(1, math.sqrt(d2))
						end
					end
				end

				for _, c in ipairs(cands) do
					local s = scores[c.n]

					if not bestS or s < bestS then
						best, bestS = c.n, s
					end

					if c.n == cur then
						curS = s
					end
				end

				if not curS then
					assign(id, best) -- unowned, or its owner can't own anything right now
				elseif best ~= cur and bestS <= own.MAX_RANGE and bestS < curS * own.SWITCH_MARGIN then
					local ch = own.challenger[id]

					if not ch or ch.n ~= best then
						own.challenger[id] = { n = best, since = t }
					elseif t - ch.since >= (own.HOLD[name] or 1) then
						assign(id, best)
					end
				else
					own.challenger[id] = nil
				end
			end
		end
	end

	if full then
		local l = {}

		for id, n in pairs(own.owner) do
			if game.getObjectByID(id) then
				l[#l + 1] = { id, n, own.gen[id] }
			end
		end

		session.send({ t = "own", e = own.epoch, l = l }, true)
	elseif #changes > 0 then
		session.send({ t = "own", e = own.epoch, l = changes }, true)
	end

	changes = {}
end

-- A joiner that just loaded in gets the whole table at once.
session.on("loaded", function()
	if session.isHost() then
		own.fullTimer = 0
	end
end)

-- Attention point ---------------------------------------------------------------------------------------------

-- Where p's crosshair ray meets the first wall (doors, glass, NPCs and props don't stop it).
-- ponytail: every wall fixture blocks, intact glass included; let window wall types through if that feels wrong.
local WALL = world.PHYS_CATEGORIES.WALL
local band = (bit or COOP.native.G.bit).band

function own.attention(p)
	local aim = p.getAimData and p:getAimData()

	if not (aim and p.physics) or own.loading() then
		return nil
	end

	local tx, ty = aim:getMousePos()

	if not tx or ((tx - p.x) ^ 2 + (ty - p.y) ^ 2) < 1 then
		return nil
	end

	local hx, hy, best = tx, ty, 1

	p.physics:rayCast(p.x, p.y, tx, ty, function(fixture, x, y, xn, yn, fraction)
		if fixture:isSensor() then
			return 1
		end

		local ud = fixture:getUserData()
		local wall

		if ud then
			wall = ud.WALL and true or false
		else
			wall = band(fixture:getFilterData(), WALL) ~= 0
		end

		if wall and fraction < best then
			best, hx, hy = fraction, x, y

			return fraction
		end

		return 1
	end)

	return math.floor(hx + 0.5), math.floor(hy + 0.5)
end

-- Tick ---------------------------------------------------------------------------------------------------------

local function reset()
	clearTables()
	own.fullTimer = 0

	if session.isHost() then
		own.epoch = (own.epoch or 0) + 1
	end
end

for _, event in ipairs({ game.EVENTS.FINISHED_LOAD, game.EVENTS.RESET_FINISHED }) do
	events:addFunctionReceiver({}, reset, event)
end

session.onState(function(state)
	if state ~= "ready" then
		reset()

		if not session.isHost() then
			own.epoch = nil -- a joiner takes the next host's epoch, whatever it is
		end
	end
end)

session.onPlayer(function(event, n)
	if event == "left" then
		for id, w in pairs(own.win) do
			if w.n == n then
				own.win[id] = nil
			end
		end
	end
end)

function own.tick(dt)
	if not online() then
		return
	end

	local t = now()

	-- New owner without a hand in time: run it from our own copy. Old owner without a took: stop anyway.
	for id, since in pairs(own.waiting) do
		if t - since > own.HAND_WAIT then
			COOP.log.info("own: no hand for " .. tostring(id) .. ", starting from our copy")
			startSimulating(id, "no hand")
		end
	end

	for id, w in pairs(own.win) do
		if t - w.at > own.WINDOW_MAX then
			ev("window timeout %s (P%s never heard took)", tostring(id), tostring(w.n))
			closeWindow(id)
		end
	end

	own.handoffTimer = own.handoffTimer - dt

	if own.handoffTimer <= 0 then
		own.handoffTimer = 60

		if own.handoffs > 0 then
			COOP.log.info("own: " .. own.handoffs .. " hand-offs in the last minute")
		end

		own.handoffs = 0
	end

	if not session.isHost() or own.loading() then
		return
	end

	own.timer = own.timer - dt
	own.fullTimer = own.fullTimer - dt

	if own.timer <= 0 then
		own.timer = own.RATE

		local full = own.fullTimer <= 0

		if full then
			own.fullTimer = own.FULL_EVERY
		end

		referee(full)
	end
end

-- F8 overlay: each owned entity gets a dot in its owner's colour (ringed while a hand-off runs), and each player's
-- attention point a cross.
local function rgb(hex)
	local r, g, b = tostring(hex):match("#(%x%x)(%x%x)(%x%x)")

	if not r then
		return 1, 1, 1
	end

	return tonumber(r, 16) / 255, tonumber(g, 16) / 255, tonumber(b, 16) / 255
end

function own.drawDebug(g)
	if not online() then
		return
	end

	local function screen(x, y)
		return (x - camera.x) * camera.scaleX, (y - camera.y) * camera.scaleY
	end

	for _, name in ipairs(own.order) do
		for _, e in ipairs(own.kinds[name].list() or {}) do
			local id = idOf(e)
			local n = id and own.owner[id]

			if n and e.x then
				local x, y = screen(e.x, e.y)

				g.setColorRaw(rgb(session.playerColor(n)))
				g.circle("fill", x, y - 24, 5)

				if own.win[id] then
					g.setColorRaw(rgb(session.playerColor(own.win[id].n)))
					g.circle("line", x, y - 24, 9)
				end
			end
		end
	end

	local sp = COOP.net.players

	for _, n in ipairs(session.peerIds()) do
		local s = sp.states[n]

		if s and s.ax then
			local x, y = screen(s.ax, s.ay)

			g.setColorRaw(rgb(session.playerColor(n)))
			g.line(x - 6, y - 6, x + 6, y + 6)
			g.line(x - 6, y + 6, x + 6, y - 6)
		end
	end

	local me = P[1]

	if me and not me.dead then
		local ax, ay = own.attention(me)

		if ax then
			local x, y = screen(ax, ay)

			g.setColorRaw(rgb(session.playerColor(session.myId())))
			g.line(x - 6, y - 6, x + 6, y + 6)
			g.line(x - 6, y + 6, x + 6, y - 6)
		end
	end
end
