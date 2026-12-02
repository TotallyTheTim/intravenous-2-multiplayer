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
-- Hand-off is make-before-break: the old owner keeps simulating, streaming and re-sending its hand until "took", so
-- nothing freezes; the new owner shows it as a puppet until the hand is in. Viewers keep following the old owner until "took" (or the new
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
	-- Doors stay with their owner while its body is within OBJECT_NEAR: only a claim (push, key, kick), a goon acting on
	-- it (DOOR_ACT_WINDOW s, own.noteDoorAct) or the owner leaving range moves one (then COOLDOWN.door applies).
	STICKY_DOORS = true,
	DOOR_ACT_WINDOW = 1.5,
	GOON_DOOR_NEAR = 64, -- a goon this close to a door is about to use it: the door goes to the goon's owner
	doorAct = {}, -- door id -> { n = owner of the NPC that last acted on it, at }
	GOON_NEAR = 61, -- a goon this close to a body gets the body bonus
	GOON_BODY_FACTOR = 0.75,
	SWITCH_MARGIN = 0.7, -- a challenger must score under 70% of the owner's...
	HOLD = { npc = 1.5, door = 0.3, camera = 0.3, box = 0.3 }, -- ...for this long
	-- After a hand-off, the next one by distance waits this long: a goon between two players changed hands up to
	-- 19 times a second (playtest log 2026-10-25), each a full reload on the new owner. Claims (a door you push)
	-- aren't held back. Doors were ~2/3 of all hand-offs: two players (or a player and a passing goon) 46-138 units
	-- off a door traded it every time one got 30% closer. A door you push or use is a claim (instant here, not held);
	-- a body or goon right at it (REACH) also skips the wait, so whoever is about to use it still gets it.
	COOLDOWN = { npc = 4, door = 2, camera = 2, box = 2 },
	movedAt = {}, -- id -> when it last changed owner by distance
	MAX_RANGE = 25 * 30.5, -- everyone farther: the current owner keeps it
	-- A goon goes to a player that has it on screen. The game runs the AI of an NPC outside its own camera view
	-- (+ game.rateLimitRange) at a reduced round-robin rate (world.finishNPCLogic), so a goon owned by a far player
	-- fought a teammate at half speed from that world, its hits decided against a lagging copy: shot by goons the
	-- victim barely saw (logs 0.5.29: a goon 28 units from P2, owned by P1 300-400 away, killed P2 over 2 s with no
	-- hand-off). Off-screen adds OFFSCREEN to the score; an owner without it on screen loses it after HOLD_OFFSCREEN
	-- (no cooldown, no range cap). Both see it: attention scoring and its hysteresis as before.
	OFFSCREEN = 100000,
	HOLD_OFFSCREEN = 0.3,
	CLAIM_TIME = 0.5, -- a claim counts as ours this long without an answer
	-- Confirmed hand-off: the old owner re-sends its hand every HAND_RESEND until the new owner's "took"; the new owner
	-- waits for a hand and only runs its own copy when the old owner left or after WINDOW_MAX. With a 1 s give-up, a
	-- burst of 20+ hands (a whole area changing owner at once) arrived too late for 68% of them and the new owner ran
	-- its own drifted copy (playtest3: 151 goons, 439 doors; the late hand was then dropped).
	HAND_RESEND = 0.5,
	WINDOW_MAX = 8, -- old owner: no took by then, stop anyway (the new owner gives up waiting at the same time)
	handSent = {}, -- old owner: id -> when the last hand went out
	-- A player gone quiet (no "ps") loses its entities in steps, cheap ones first, instead of everything at once:
	-- at 1 s a joiner's frame hitch moved every goon and door it owned to the host in one go, each goon a full
	-- reload (2026-10-26 log). Quiet past QUIET_NEW it wins nothing new; past SILENT it's out of the running.
	SILENT_BY = { door = 0.8, camera = 1.2, box = 1.2, npc = 2.6 },
	SILENT = 2.6, -- the longest of SILENT_BY
	QUIET_NEW = 0.5,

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

-- Old owner -> new owner n: the game's own save of the entity as it is now (a re-send carries the fresher state).
function own.sendHand(id, n, g, again)
	local e = game.getObjectByID(id)
	local k = e and findKind(e)
	local data = k and k.save and COOP.log.guard("hand save " .. tostring(id), k.save, e)

	own.handSent[id] = now()
	session.send({ t = "hand", id = id, g = g, to = n, d = data }, true)
	ev("hand-out %s g%d to P%s%s%s", tostring(id), g, tostring(n), data and "" or " (no state)", again and " (again)" or "")
end

local applyHand

-- An entry of the host's table, here or from the wire.
local function applyEntry(id, n, g)
	if own.gen[id] and g <= own.gen[id] then
		return
	end

	local me = session.myId()
	local prev, prevG = own.owner[id], own.gen[id]

	-- Given away while still waiting for its hand: the wait's timeout would start simulating it here anyway.
	if n ~= me then
		own.waiting[id] = nil
	end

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

	if prev == me and n ~= me then
		-- Losing it: our full state to the new owner (re-sent until it took over, own.tick). We keep simulating until
		-- then. Without the entity here, a hand without state still tells the new owner to go on from its copy.
		own.sendHand(id, n, g)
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
	own.early, own.prev, own.earlyTook, own.handSent = {}, {}, {}, {}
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

	if own.owner[msg.id] == msg.to and own.gen[msg.id] == msg.g then
		if own.waiting[msg.id] then
			applyHand(msg)
		elseif not own.win[msg.id] then
			-- Already running it (took sent): a re-sent hand means the old owner hasn't heard that yet.
			session.send({ t = "took", id = msg.id, g = msg.g }, true)
		end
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

-- act: the player acts on it (door key, unlock, lockpick, kick), not just touching it. The host grants that even with
-- the owner standing at it (a kick on the other player's door was refused and only landed ~2.3 s later, through the
-- owner's replay of the kicker's copy).
function own.claim(e, act)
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
		grantClaim(id, session.myId(), act)
	else
		session.send({ t = "claim", id = id, act = act or nil }, true)
	end
end

-- An NPC opened / bashed / unlocked a door (coop/net/sync_world.lua's door action hook, on the machine performing it).
function own.noteDoorAct(door, npc)
	local id, n = idOf(door), npc and own.owner[idOf(npc)]

	if id and n then
		own.doorAct[id] = { n = n, at = now() }
	end
end

session.on("claim", function(msg)
	if session.isHost() then
		grantClaim(msg.id, msg.n, msg.act)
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
			list[#list + 1] = { n = n, x = s.x, y = s.y, ax = s.ax, ay = s.ay, quiet = now() - s.at }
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

	if kind.goon then
		return own.goonScore(e, c, db)
	end

	return c.ax and math.sqrt((e.x - c.ax) ^ 2 + (e.y - c.ay) ^ 2) or db
end

-- Goon decision rules ------------------------------------------------------------------------------------------
-- COOP.OWN_ALGO picks the rule (read at every referee tick, so the bridge can switch it mid-session). Each returns a
-- score per candidate, lower = more involved; the referee's damping (SWITCH_MARGIN, HOLD, COOLDOWN, MAX_RANGE, and the
-- OFFSCREEN fast path for scores >= OFFSCREEN) is the same for all of them. Compared in iv2-harness/own_algos.py.
-- w_cost since 2026-10-29 (Tim): r2, 3 runs each, half the hits decided by a non-victim machine vs baseline.
COOP.OWN_ALGO = COOP.OWN_ALGO or "w_cost"

local function isOwner(e, c)
	return c.n == own.owner[idOf(e)]
end

-- Who the goon is fighting, as a network player ID (combat only). Its owner asks the AI; elsewhere the owner's
-- stream says ("tg", coop/net/sync_npcs.lua).
function own.goonTarget(npc)
	if own.isMine(npc) then
		if npc.alertnessID ~= npcAlertnessStates.STATES.COMBAT or not npc.getBestEnemy then
			return nil
		end

		local ok, t = pcall(npc.getBestEnemy, npc)

		return ok and own.ref(t) or nil
	end

	local s = COOP.net.npcs and COOP.net.npcs.targets[idOf(npc)]

	return s and s.tg or nil
end

local function targetN(e)
	local r = own.goonTarget(e)
	local n = type(r) == "string" and r:match("^p(%d+)$")

	return n and tonumber(n)
end

-- c inside k times the goon's vision box (goon.VISION_RANGE is the whole box, see camera.applyActorVisionRange).
local function inVision(e, c, k)
	local vr = actor.registeredByID.goon.VISION_RANGE

	return math.abs(e.x - c.x) <= vr[1] * 0.5 * k and math.abs(e.y - c.y) <= vr[2] * 0.5 * k
end

-- How straight c aims at the goon: cos of the angle between c's aim (body -> attention point) and body -> goon, and
-- whether the goon is in front of the wall the aim stops at. nil without an attention point.
local function aimAt(e, c, db)
	if not c.ax then
		return nil
	end

	local axd, ayd = c.ax - c.x, c.ay - c.y
	local la = math.sqrt(axd * axd + ayd * ayd)

	if la < 1 or db < 1 then
		return nil
	end

	return (axd * (e.x - c.x) + ayd * (e.y - c.y)) / (la * db), db <= la + 40
end

local function attnDist(e, c, db)
	return c.ax and math.sqrt((e.x - c.ax) ^ 2 + (e.y - c.ay) ^ 2) or db
end

local AIMED = math.cos(math.rad(12)) -- "aiming at it": within 12 degrees, goon before the wall

own.algos = {
	-- Bug 1 (2026-10-28): on-screen first, then crosshair scoring.
	baseline = function(e, c, db)
		local s = attnDist(e, c, db)

		if db <= own.GOON_NEAR then
			s = s * own.GOON_BODY_FACTOR
		end

		-- The owner's box is a quarter bigger: a goon at the edge of both screens doesn't trade hands every HOLD_OFFSCREEN.
		if not own.onScreen(e, c, isOwner(e, c) and 1.25 or 1) then
			s = s + own.OFFSCREEN
		end

		return s
	end,
	-- Before Bug 1: crosshair distance and the body bonus only.
	crosshair = function(e, c, db)
		local s = attnDist(e, c, db)

		return db <= own.GOON_NEAR and s * own.GOON_BODY_FACTOR or s
	end,
	-- Tim's cascade: aimed at > its target in 1.5x vision range > closest body or crosshair. Tiers are spaced so the
	-- 0.7 switch margin always lets a better tier win: [1,10], [15,30], 50 + distance.
	cascade = function(e, c, db)
		local cos, front = aimAt(e, c, db)

		if cos and front and cos >= AIMED then
			return 1 + 9 * (1 - cos) / (1 - AIMED)
		end

		if targetN(e) == c.n and inVision(e, c, 1.5) then
			return 15 + 15 * math.min(1, db / 800)
		end

		return 50 + math.min(db, attnDist(e, c, db))
	end,
	-- Its target owns it when in 1.5x vision range, else the nearest body.
	target = function(e, c, db)
		if targetN(e) == c.n and inVision(e, c, 1.5) then
			return 1 + 9 * math.min(1, db / 800)
		end

		return 50 + db
	end,
	-- Nearest body, nothing else.
	nearest = function(e, c, db)
		return db
	end,
	-- Weighted: aim 3 + its target 2 + on screen 2 + closeness 1 (+1 owner). Score 600 / (1 + sum): 75..600.
	weighted = function(e, c, db)
		local cos, front = aimAt(e, c, db)
		local sum = (cos and front and math.max(0, cos) ^ 4 or 0) * 3
			+ (targetN(e) == c.n and 2 or 0)
			+ (own.onScreen(e, c) and 2 or 0)
			+ math.min(1, 100 / math.max(db, 1))
			+ (isOwner(e, c) and 1 or 0)

		return 600 / (1 + sum)
	end,
}

-- Weighted formulas W1-W6 (Tim, 2026-10-29). Each feature is 0..1 for player c and goon e; a formula sums them (higher =
-- more involved) and the referee gets 100 - sum. Their damping (own.algoDamp): switch when best - owner > 1.0 for 0.5 s,
-- no cooldown (the decaying owner bonus does that job).
-- fire: e shot at c within FIRE_WINDOW s (its owner's fireWeapon here, "nfire" from elsewhere). Not "winding up an
-- attack": no game field says that, so it's left out.
own.FIRE_WINDOW = 1
own.lastFire = {} -- goon id -> { n = target's network ID, at }

local function noteFire(id, tgt)
	local n = type(tgt) == "string" and tgt:match("^p(%d+)$")

	if id and n then
		own.lastFire[id] = { n = tonumber(n), at = now() }
	end
end

do
	local cls = actor.registeredByID and actor.registeredByID.goon
	local orig = cls and cls.fireWeapon

	if orig then
		cls.fireWeapon = function(self, target, ...)
			-- Goons call fireWeapon() without a target (combat.lua): who it shoots at is its current enemy.
			if online() and own.isMine(self) and self.getID then
				noteFire(self:getID(), own.ref(target) or own.goonTarget(self))
			end

			return orig(self, target, ...)
		end
	end
end

session.on("nfire", function(msg)
	local g = not msg.tgt and msg.id and game.getObjectByID(msg.id)

	noteFire(msg.id, msg.tgt or (g and own.goonTarget(g)))
end)

-- Squads: a leader's .follower is set by its owner's AI (idle_following); elsewhere the owner's stream says ("fw").
function own.goonFollower(npc)
	if own.isMine(npc) then
		local f = npc.follower

		return f and not f.dead and f.getID and f:getID() or nil
	end

	local s = COOP.net.npcs and COOP.net.npcs.targets[idOf(npc)]

	return s and s.fw or nil
end

local leaderOf, leaderAt = {}, -1

local function leaderOwner(e)
	if now() - leaderAt > 0.15 then
		leaderOf, leaderAt = {}, now()

		for _, npc in ipairs(own.kinds.npc and own.kinds.npc.list() or {}) do
			local f = not npc.dead and own.goonFollower(npc)

			if f then
				leaderOf[f] = npc:getID()
			end
		end
	end

	local l = leaderOf[idOf(e)]

	return l and own.owner[l]
end

local function velocity(e)
	if own.isMine(e) and e.body and not e.body:isDestroyed() then
		return e.body:getLinearVelocity()
	end

	local s = COOP.net.npcs and COOP.net.npcs.targets[idOf(e)]

	return s and s.vx or 0, s and s.vy or 0
end

local function clearLine(e, c)
	local phys = game.worldObject and game.worldObject.getPhysics and game.worldObject:getPhysics()

	if not phys or ((e.x - c.x) ^ 2 + (e.y - c.y) ^ 2) < 1 then
		return true
	end

	local clear = true

	phys:rayCast(e.x, e.y, c.x, c.y, function(fixture)
		if fixture:isSensor() then
			return 1
		end

		local ud = fixture:getUserData()

		if (ud and ud.WALL) or (not ud and (bit or COOP.native.G.bit).band(fixture:getFilterData(), world.PHYS_CATEGORIES.WALL) ~= 0) then
			clear = false

			return 0
		end

		return 1
	end)

	return clear
end

own.clearLine = clearLine -- also the cutscene spot check (sync_world): no wall between two points

local AIM_CONE = math.rad(30)

-- Features of goon e for candidate c (see the block comment above). los/head only when asked (a raycast each).
function own.goonFeatures(e, c, db, sight)
	local f = { near = 1 / (1 + db / 300), scr = own.onScreen(e, c) and 1 or 0, tgt = targetN(e) == c.n and 1 or 0 }
	local cos, front = aimAt(e, c, db)

	f.aim = (cos and front) and math.max(0, 1 - math.acos(math.max(-1, math.min(1, cos))) / AIM_CONE) or 0

	local lf = own.lastFire[idOf(e)]

	f.fire = (lf and lf.n == c.n and now() - lf.at <= own.FIRE_WINDOW) and 1 or 0
	f.t = now() - (own.movedAt[idOf(e)] or -1e9)

	if sight then
		f.los = clearLine(e, c) and 1 or 0

		local vx, vy = velocity(e)
		local sp = math.sqrt(vx * vx + vy * vy)

		f.head = (sp > 5 and db > 1) and math.max(0, (vx * (c.x - e.x) + vy * (c.y - e.y)) / (sp * db)) or 0
	end

	return f
end

local function decayBonus(e, c, f)
	return isOwner(e, c) and (1 + 3 * math.exp(-f.t / 3)) or 0
end

local function w1(e, c, db)
	local f = own.goonFeatures(e, c, db)

	return 3 * f.aim + 2 * f.tgt + 2 * f.scr + f.near + decayBonus(e, c, f), f
end

local function w2(e, c, db, sight)
	local f = own.goonFeatures(e, c, db, sight)

	return 3 * f.aim + 3 * f.tgt + 2 * f.scr + f.near + 5 * f.fire + decayBonus(e, c, f), f
end

local FAST = 120 -- units/s: a goon running (walk is slower) is "moving fast" for w_cost

local higher = {
	w_decay = function(e, c, db)
		return (w1(e, c, db))
	end,
	w_victim = function(e, c, db)
		return (w2(e, c, db))
	end,
	w_cost = function(e, c, db)
		-- Followers go with their leader's owner (squads stay on one machine).
		local lo = leaderOwner(e)

		if lo then
			return c.n == lo and 50 or 0
		end

		local s, f = w2(e, c, db)

		if not isOwner(e, c) then
			local lf = own.lastFire[idOf(e)]
			local vx, vy = velocity(e)

			if (lf and now() - lf.at <= own.FIRE_WINDOW) or vx * vx + vy * vy > FAST * FAST then
				s = s - 2
			end
		end

		return s
	end,
	w_sight = function(e, c, db)
		local s, f = w2(e, c, db, true)

		return s + 2 * f.los + 1.5 * f.head
	end,
	w_noaim = function(e, c, db)
		local f = own.goonFeatures(e, c, db)

		return 5 * f.fire + 3 * f.tgt + 2 * f.scr + f.near + decayBonus(e, c, f)
	end,
	-- Hard rule: a goon that shot at c in the last 2 s is c's; otherwise W1.
	w_lock = function(e, c, db)
		local lf = own.lastFire[idOf(e)]

		if lf and lf.n == c.n and now() - lf.at <= 2 then
			return 50
		end

		return (w1(e, c, db))
	end,
}

own.algoDamp = {}

for name, f in pairs(higher) do
	own.algos[name] = function(e, c, db)
		return 100 - f(e, c, db)
	end
	own.algoDamp[name] = { margin = 1.0, hold = 0.5, cooldown = 0 }
end

function own.goonScore(e, c, db)
	local f = own.algos[COOP.OWN_ALGO] or own.algos.baseline

	return f(e, c, db)
end

-- Roughly where c and a goon can see each other: c's view, as big as a goon's vision (the game sets that to the
-- screen size * camera.viewRangeMultiplier, camera.applyActorVisionRange), around c's body.
-- ponytail: assumes every player's view is as big as the host's and centred on the body; send the real camera box
-- in "ps" if resolutions differ a lot.
function own.onScreen(e, c, k)
	k = (k or 1) * (camera.viewRangeMultiplier or 1.33)
	local w, h = (camera.scrWScaled or 640) * k, (camera.scrHScaled or 360) * k

	return math.abs(e.x - c.x) <= w * 0.5 and math.abs(e.y - c.y) <= h * 0.5
end

local changes = {}

local function assign(id, n)
	local g = (own.gen[id] or 0) + 1

	own.movedAt[id] = now()

	own.challenger[id] = nil
	changes[#changes + 1] = { id, n, g }
	applyEntry(id, n, g)
end

grantClaim = function(id, n, act)
	local e = game.getObjectByID(id)
	local cur = own.owner[id]

	if not e or cur == n then
		return
	end

	local refuse = own.win[id] ~= nil -- a hand-off is still running

	-- The owner standing at it too keeps it, against a touch; not against someone using it (act).
	for _, c in ipairs(candidates()) do
		if not act and c.n == cur and math.sqrt((e.x - c.x) ^ 2 + (e.y - c.y) ^ 2) <= own.REACH then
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

-- Does challenger score s beat the owner's cur? Lower is better: by SWITCH_MARGIN (a ratio), or by the goon rule's
-- additive margin.
local function beats(kind, s, cur)
	local damp = kind.goon and own.algoDamp[COOP.OWN_ALGO]

	if damp then
		return s < cur - damp.margin
	end

	return s < cur * own.SWITCH_MARGIN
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
				-- The goon rule's own damping, if it has one (own.algoDamp); everything else: SWITCH_MARGIN/HOLD/COOLDOWN.
				local damp = kind.goon and own.algoDamp[COOP.OWN_ALGO]
				local best, bestS, curS
				local scores = {}

				local silent = own.SILENT_BY[name] or own.SILENT

				-- ponytail: every entity x every player each RATE (goons may raycast per player), O(players x entities) on
				-- the host: fine at 8, heavy at 64. Upgrade: skip candidates past MAX_RANGE with a spatial grid first.
				for _, c in ipairs(cands) do
					if (c.quiet or 0) < silent then
						scores[c.n] = own.score(kind, e, c)
					end
				end

				if carrier[e] then
					for n in pairs(scores) do
						scores[n] = n == carrier[e] and 0 or math.huge
					end
				elseif kind.reach and name == "door" and own.STICKY_DOORS then
					-- A goon of that player's opening or bashing it right now (own.noteDoorAct): that player's.
					local act = own.doorAct[id]
					local actN = act and t - act.at <= own.DOOR_ACT_WINDOW and act.n

					if actN and scores[actN] then
						scores[actN] = 0 -- a player's body at it (also 0) keeps it: 0 doesn't beat 0
					end

					-- A goon right at it (about to open it) still takes it to its owner ahead of time, as the movers rule did:
					-- without that the goon met the other machine's closed door and its puppet piled up against it
					-- (r3 first try: twice the desync episodes near doors). Passing goons farther off no longer count.
					if not actN then
						for _, mv in ipairs(movers) do
							local d = math.sqrt((mv[1] - e.x) ^ 2 + (mv[2] - e.y) ^ 2)

							if d <= own.GOON_DOOR_NEAR and scores[mv[3]] and d < scores[mv[3]] then
								scores[mv[3]] = math.max(1, d)
								actN = mv[3]
							end
						end
					end

					-- Sticky: while its owner's body is in range nobody wins it by distance. 75% of door owner changes
					-- (400-650 per 5 min, r2) came from goons merely passing within 138 units (the movers rule below).
					if cur and scores[cur] and scores[cur] < math.huge then
						for n in pairs(scores) do
							if n ~= cur and n ~= actN then
								scores[n] = math.huge
							end
						end
					end
				elseif kind.reach and name == "door" then
					for _, mv in ipairs(movers) do
						local d2 = (mv[1] - e.x) ^ 2 + (mv[2] - e.y) ^ 2

						-- A player's body at the door (0) still beats any goon.
						if d2 <= near2 and scores[mv[3]] and math.sqrt(d2) < scores[mv[3]] then
							scores[mv[3]] = math.max(1, math.sqrt(d2))
						end
					end
				end

				for _, c in ipairs(cands) do
					local s = scores[c.n]

					-- A quiet player keeps what it has a while longer but wins nothing new.
					if s and (not bestS or s < bestS) and ((c.quiet or 0) < own.QUIET_NEW or c.n == cur) then
						best, bestS = c.n, s
					end

					if c.n == cur then
						curS = s
					end
				end

				if not best then
					own.challenger[id] = nil -- everyone quiet: leave it where it is
				elseif not curS then
					assign(id, best) -- unowned, or its owner can't own anything right now
				elseif best ~= cur and (bestS <= own.MAX_RANGE or curS >= own.OFFSCREEN) and beats(kind, bestS, curS) then
					local ch = own.challenger[id]
					-- On best's screen, off the owner's (own.onScreen)
					local off = curS >= own.OFFSCREEN and bestS < own.OFFSCREEN

					-- 3+ players: two near players took turns being the best by a hair, the hold restarted at every
					-- switch and a far owner kept the entity for good. The hold keeps running while the earlier
					-- challenger still qualifies; the best one at the end takes it.
					if ch and ch.n ~= best then
						local chS = scores[ch.n]

						if chS and (chS <= own.MAX_RANGE or off) and beats(kind, chS, curS) then
							ch.n = best
						else
							ch = nil
						end
					end

					if not ch then
						own.challenger[id] = { n = best, since = t }
					elseif off and t - ch.since >= own.HOLD_OFFSCREEN then
						assign(id, best)
					elseif t - ch.since >= (damp and damp.hold or own.HOLD[name] or 1)
						and (t - (own.movedAt[id] or -math.huge) >= (damp and damp.cooldown or own.COOLDOWN[name] or 0) or (kind.reach and bestS <= own.REACH)) then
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

	own.resetAt = love.timer.getTime()

	if session.isHost() then
		own.epoch = (own.epoch or 0) + 1
	else
		own.epoch = nil -- until the host's next "own": its messages from before the reload are about the old world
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
		-- Also when the one leaving was the new owner: an open window blocks reassigning, so the entity froze until
		-- the window timed out.
		for id, w in pairs(own.win) do
			if w.n == n or own.owner[id] == n then
				own.win[id] = nil

				-- Its old owner is gone: no hand will come, go on from our own copy.
				if w.n == n and own.waiting[id] then
					COOP.log.info("own: old owner of " .. tostring(id) .. " left, starting from our copy")
					startSimulating(id, "old owner left")
				end
			end
		end
	end
end)

function own.tick(dt)
	if not online() then
		return
	end

	local t = now()

	-- New owner: wait for the hand (the old owner keeps running it meanwhile). Only no hand for WINDOW_MAX (or the
	-- old owner leaving, session.onPlayer above) makes us run our own copy. Not "no ps lately": a dead or downed
	-- player stops its ps but still sends hands, and that's when a whole area changes owner at once.
	for id, since in pairs(own.waiting) do
		if t - since > own.WINDOW_MAX then
			COOP.log.info("own: no hand for " .. tostring(id) .. " in " .. own.WINDOW_MAX .. " s, starting from our copy")
			startSimulating(id, "no hand")
		end
	end

	-- Old owner: our hand again until the new owner took over; no took at all by WINDOW_MAX: stop anyway.
	for id, w in pairs(own.win) do
		if w.n == session.myId() and own.owner[id] ~= w.n and t - (own.handSent[id] or w.at) >= own.HAND_RESEND
			and t - w.at <= own.WINDOW_MAX then
			own.sendHand(id, own.owner[id], own.gen[id], true)
		end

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
