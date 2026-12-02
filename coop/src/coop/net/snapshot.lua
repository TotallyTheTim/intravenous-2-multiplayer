-- Join/re-sync: the host serializes its live game exactly like game.save (game.lua) does, with the
-- client's own player swapped in as "player" (host P2's state), and sends it. The client loads it through
-- the game's own loader (game.load), so it starts with the host's world: same NPC positions, states,
-- bodies, doors and pickups. Sent again whenever the host (re)loads a level.

local snapshot = {
	JOIN_FILE = "coop_join.gds",
	MIN_LEVEL_TIME = 1, -- real seconds after the host's level loaded before sending (P2 spawn delay + settling)
	loadedAt = 0,
	-- Join timing, all on the host's clock (each joiner reports its own load time): coop_log.txt shows where
	-- a joiner's wait goes. loadStart: the host's last load call; sentAt: network ID -> snapshot send time.
	loadStart = nil,
	sentAt = {},
	-- Preload: when the host loads a save, joiners load the same file at the same time instead of waiting for
	-- the host's world afterwards. Both sides fingerprint the loaded world; a match skips the snapshot, a
	-- mismatch falls back to it. preloading: network ID -> seq (host); prints: network ID -> fingerprint.
	seq = 0,
	preloading = {},
	prints = {},
	hostPrint = nil,
	-- Host: joiners whose reset checkpoint equals the host's (they stored one and its fingerprint matched).
	-- A host reset (F9, R, "Reset to last save") then resets them in place too instead of loading a snapshot.
	-- An automatic checkpoint used to mark this true as soon as the host saved, while the joiner was still in
	-- the cutscene: the two checkpoints differed, the snapshot load died inside "Loading the world", and the
	-- host waited on that load for good.
	checkpointOk = {},
	checkpointFp = nil,
	pendingCheckpoint = nil, -- client: host fingerprint to match once this world is calm enough to store
	loadDied = nil,
	-- Seconds after the host's own load without the joiner's fingerprint: send the snapshot after all. Counted
	-- from the host's load end: a slow host load also delays the preload message (sent, not yet flushed).
	PRELOAD_TIMEOUT = 30,
	STALE_LOAD = 90, -- seconds; a joiner load older than this is taken as lost
	printCats = {}, -- host: network ID -> that joiner's per-class fingerprint summary (mismatch log)
	-- World syncs (a snapshot on its way to a joiner): network ID -> start time, on every machine. Everyone stands
	-- still with "Syncing <name>..." until that joiner reports the world loaded, it leaves, or SYNC_CAP passes; the
	-- others then go on and it catches up. syncLate (host): capped ones, no longer waited for as "loading" either.
	syncs = {},
	syncLate = {},
	SYNC_CAP = 30,
}
COOP.net.snapshot = snapshot

-- One file per running game: several instances on one PC share the save folder, and one deleted the
-- snapshot another was still loading (crash: decompress got nil).
snapshot.JOIN_FILE = "coop_join_" .. (tostring(snapshot):match("0x(%x+)") or tostring(math.random(1e6))) .. ".gds"

local session = COOP.net.session
local G = COOP.native and COOP.native.G
local bitser = COOP.native and COOP.native.bitser

-- A saved loadout slot can name a weapon this install does not have (another player's mods, or a snapshot
-- taken mid-menu). The game copies the id in, then crashes indexing the missing data while the loading
-- screen still says "Loading the world". Drop those slots; the rest of the loadout stays.
do
	local menu = loadoutSelectionMenu
	local origNoise = menu and menu.calculateNoiseFactor

	if origNoise then
		function menu.calculateNoiseFactor(self, ...)
			local slots = self.loadoutSlots

			if type(slots) == "table" then
				for i, id in pairs(slots) do
					if id and id ~= false and not weapons:getData(id) then
						slots[i] = false

						if self.loadoutWeapons then
							self.loadoutWeapons[id] = nil
						end

						COOP.log.info("loadout: dropped unknown weapon " .. tostring(id))
					end
				end
			end

			return origNoise(self, ...)
		end
	end
end

-- world:save() doubles as the in-memory "reset to last save" checkpoint (world.reset reads what it stores)
-- and clears the world's change-tracking lists. A snapshot must not move the host's checkpoint, so every
-- world field is put back exactly as it was (table fields keep their identity, contents restored).
local function saveWorldUntouched(w)
	local before = {}

	for k, v in pairs(w) do
		if type(v) == "table" then
			local c = {}

			for k2, v2 in pairs(v) do
				c[k2] = v2
			end

			before[k] = { v, c }
		else
			before[k] = { v }
		end
	end

	local resetList = {}

	for i, o in ipairs(w.objectsToReset or {}) do
		resetList[i] = o
	end

	local ok, data = pcall(w.save, w)

	for k in pairs(w) do
		if before[k] == nil then
			w[k] = nil
		end
	end

	for k, b in pairs(before) do
		local t = b[1]

		if b[2] then
			for k2 in pairs(t) do
				t[k2] = nil
			end

			for k2, v2 in pairs(b[2]) do
				t[k2] = v2
			end
		end

		w[k] = t
	end

	for _, o in ipairs(resetList) do
		o.IN_RESETLIST = true
	end

	if not ok then
		error(data)
	end

	return data
end

-- Everything but the player: built once per round, shared by every joiner's snapshot.
local function buildCommon()
	local g = G.game
	local d = { achievements = G.achievements:save() }

	if g.difficulty then
		d.difficulty = g.difficulty.CUSTOM and g.difficulty:save() or g.difficulty.id
	end

	if g.playthrough then
		d.playthrough = g.playthrough:save()
	end

	if g.campaign then
		d.campaign = g.campaign:save()
	end

	d.curDeaths = g.curDeaths
	d.quicksaves = g.quicksaves
	d.lowestDifficultyID = g.lowestDifficultyID
	d.world = saveWorldUntouched(g.worldObject)
	d.remainingSaves = g.remainingSaves
	d.levelTime = g.levelTime
	d.levelStartData = g.levelStartData
	d.playerInterLevelData = g.playerInterLevelData
	d.WORLD_WIDTH, d.WORLD_HEIGHT = g.worldObject:getGridSize()
	d.WORLD_HEIGHT = g.WORLD_HEIGHT
	d.loadComponents = {}

	for _, c in ipairs(g.LOAD_COMPONENTS) do
		d.loadComponents[c.id] = c:save(d)
	end

	return d
end

-- That joiner's snapshot: the shared world with its own player (the host's copy of it) as "player".
local function buildFor(d, r)
	local pd = COOP.context.run(r, nil, r.save, r)

	pd.id = "player"

	-- A downed player loads standing (a save's player in its dead state is game over); the host's health stream
	-- puts it down again right after, as a teammate's quiet death.
	if pd.dead or r.dead then
		pd.dead, pd.state, pd.avatar = false, nil, nil
	end

	d.world.player = pd

	--@iv2 start
	return G.love.data.compress("string", "lz4", bitser.dumps(d), 9)
	--@iv2 end
	--@iv3 start
	-- IV3 savefile format (game.lua getSaveHeader / decompressSaveData): "IV3B\n<version>\n" + zlib data. game.load
	-- returns false without a word when the header is missing (IV2 wrote bare lz4 data).
	return G.game.getSaveHeader() .. G.love.data.compress("string", "zlib", bitser.dumps(d))
	--@iv3 end
end

-- Every player's loadout by network ID: a joiner spawns its teammates with theirs.
local function allCarries()
	local carries = {}
	local api = COOP.players.api

	for _, p in ipairs(api.all()) do
		local n = api.netId(p)
		local carry = {}

		if n and pcall(p.saveInterLevelData, p, carry) then
			carries[n] = carry
		end
	end

	return carries
end

-- Send to these joiners (network IDs) whose player exists here.
function snapshot.send(targets)
	local ok, common = pcall(buildCommon)

	if not ok then
		COOP.log.error("snapshot build: " .. tostring(common))

		return
	end

	local carries = allCarries()
	local cs = cutscene.state:getCutscene()
	local sp = COOP.net.players
	-- cp: this world is still the host's reset checkpoint (same fingerprint), however long after the load it goes
	-- out. A 3 s window missed a match start that waited 11 s on a slow joiner: its first snapshot never became
	-- the joiners' checkpoint, so the next round sent the whole world again and skipped the loadout screen.
	local cp = snapshot.checkpointFp ~= nil and snapshot.fingerprint() == snapshot.checkpointFp

	for _, n in ipairs(targets) do
		local r = COOP.players.api.actorFor(n)
		local okFor, data = pcall(buildFor, common, r)

		if okFor then
			snapshot.sentAt[n] = love.timer.getTime()
			snapshot.checkpointOk[n] = false -- the host's live world, not its last save
			-- Everyone pauses first (channel 0, ahead of anything that follows); that joiner also holds the host's
			-- later messages until the snapshot is in (session.lua).
			snapshot.startSync(n)
			-- csid: a client joining mid-cutscene (level intro) plays it too; it missed the "cs" message.
			-- Bulk channel: on channel 0 a 256 KB world held every gameplay message behind it for ~20 s.
			-- cp: the joiner stores this world as its own checkpoint (checked by fingerprint as always): without that,
			-- a joiner that got one snapshot never reset alongside again, and every PVP round sent it the whole world
			-- again (P2/P4, 8-9 s of everyone waiting per round, 2026-10-26 logs).

			session.send({ t = "snapshot", data = data, carries = carries, cs = cs ~= nil, csid = cs and cs.configID,
				menu = snapshot.wantsLoadoutMenu(r), cp = cp or nil }, true, n, true)
			-- Until that joiner reports it loaded this world, its state updates describe the old one.
			sp.awaiting[n] = true
			sp.states[n] = nil
			COOP.log.info(string.format("net: snapshot sent to player %d (%d KB)", n, math.floor(#data / 1024)))
		else
			COOP.log.error("snapshot for player " .. n .. ": " .. tostring(data))
		end
	end
end

-- Host: world sync start/end for everyone (sync: { who, on }). The host's own copy is set here, joiners' below.
function snapshot.startSync(n)
	snapshot.syncs[n], snapshot.syncLate[n] = love.timer.getTime(), nil
	session.send({ t = "sync", who = n, on = true }, true)
	COOP.log.info("net: syncing player " .. n .. " - everyone waits")
end

function snapshot.endSync(n, why)
	snapshot.syncLate[n] = why == "cap" or nil

	if snapshot.syncs[n] then
		COOP.log.info(string.format("net: sync of player %d over (%s) after %.1f s", n, why, love.timer.getTime() - snapshot.syncs[n]))
		snapshot.syncs[n] = nil
		session.send({ t = "sync", who = n, on = false }, true)
	end
end

session.on("sync", function(msg)
	if session.isClient() and msg.who then
		snapshot.syncs[msg.who] = msg.on and love.timer.getTime() or nil
	end
end)

-- The player being synced, if any but this one (the banner names it); nil when nobody is.
function snapshot.syncingOther()
	local me = session.myId()

	for n, at in pairs(snapshot.syncs) do
		-- Past the cap a joiner drops it itself, in case the host's "off" never comes.
		if n ~= me and love.timer.getTime() - at < snapshot.SYNC_CAP + 5 then
			return n
		end
	end
end

-- Host: a new player (nothing in hand) gets the loadout screen when someone picked a loadout in this level, in
-- this session: the others are running custom loadouts. Not from world.savedLoadout: that can be set in levels
-- without any loadout screen (a joiner got one in the campaign's first level, 2026-10-07). After reloading a
-- save of a loadout level, a new player starts empty-handed instead.
function snapshot.wantsLoadoutMenu(r)
	local w = game.worldObject

	return r ~= nil and r.coopNew == true and w ~= nil and COOP.net.world.pickedIn == w
end

-- Pending snapshots: network ID -> true. A new joiner needs only its own; a reset or new level, everyone's.
snapshot.pending = {}

function snapshot.markAll()
	for _, n in ipairs(session.peerIds()) do
		snapshot.pending[n] = true
	end
end

-- Object IDs and classes of the loaded world, players left out (each machine spawns its own co-op players).
-- Equal on two machines = the same world came out of the same save.
-- Decals and effects differ per screen by nature (each draws its own hits): counting them reported a mismatch, and
-- sent a whole world, over blood splatters and casings alone (2026-10-26 log).
snapshot.COSMETIC = { blood_splatter = true, impact_particle = true, shell_casing = true }

function snapshot.fingerprint()
	local list, seen = {}, {}
	local w = game.worldObject

	-- NPCs too (they aren't in the objects list), dead or knocked out: a joiner that stored its checkpoint after the
	-- VIP died (it waited for its cutscene to end) "matched" the host's, and every reset brought the VIP back alive
	-- for the host and dead for the joiner (playtest 2026-10-14, bob).
	for _, list_ in ipairs({ w and w.objects or {}, w and w:getNPCs() or {} }) do
		for _, o in ipairs(list_) do
			local id = o.getID and o:getID()

			if id and not seen[id] and not COOP.players.api.isCoopPlayer(o) and o.class ~= "player" and not snapshot.COSMETIC[o.class] then
				seen[id] = true
				-- Runtime objects (lamp flashes, casings, dropped guns) count up per machine: compare the counts only.
				-- Doors' locks too: a reset in place kept a joiner's broken locks.
				list[#list + 1] = tostring(o.class) .. ":" .. tostring(id):gsub("_runtime_%d+$", "_runtime")
					.. (o.dead and "+" or o.unconscious and "~" or "") .. (o.locked and "L" or "") .. (o.lockBroken and "B" or "")
			end
		end
	end

	table.sort(list)

	if COOP.DEBUG then -- test builds: diff fp_<pid>.txt of two machines to see what differs
		pcall(G.love.filesystem.write, "fp_" .. tostring(COOP.agent and COOP.agent.pid) .. ".txt", table.concat(list, "\n"))
	end

	-- Also per class (second result): count, dead/knocked out, locked, broken locks and a hash, so a mismatch in a
	-- player's log names what differs (snapshot.diffCats) instead of only "the world differs".
	local h, cats = 0, {}

	for _, item in ipairs(list) do
		local cls, tail = item:match("^([^:]*):.-([%+~]?L?B?)$")

		cls, tail = cls or "?", tail or ""

		local c = cats[cls]

		if not c then
			c = { n = 0, h = 0, d = 0, k = 0, l = 0, b = 0 }
			cats[cls] = c
		end

		c.n = c.n + 1
		c.d = c.d + (tail:find("+", 1, true) and 1 or 0)
		c.k = c.k + (tail:find("~", 1, true) and 1 or 0)
		c.l = c.l + (tail:find("L", 1, true) and 1 or 0)
		c.b = c.b + (tail:find("B", 1, true) and 1 or 0)

		for i = 1, #item do
			local by = item:byte(i)

			h = (h * 31 + by) % 2147483647
			c.h = (c.h * 31 + by) % 2147483647
		end
	end

	local summary = {}

	for cls, c in pairs(cats) do
		summary[cls] = string.format("%d dead%d ko%d lk%d br%d #%d", c.n, c.d, c.k, c.l, c.b, c.h)
	end

	return #list .. "/" .. h, summary
end

-- Host: which object classes differ between two fingerprint summaries (fingerprint's second result), for the log.
function snapshot.diffCats(mine, theirs)
	if type(mine) ~= "table" or type(theirs) ~= "table" then
		return "no breakdown"
	end

	local out, seen = {}, {}

	for _, t in ipairs({ mine, theirs }) do
		for cls in pairs(t) do
			if not seen[cls] and mine[cls] ~= theirs[cls] then
				out[#out + 1] = string.format("%s host[%s] joiner[%s]", tostring(cls), tostring(mine[cls] or "-"), tostring(theirs[cls] or "-"))
			end

			seen[cls] = true
		end
	end

	table.sort(out)

	return #out > 0 and table.concat(out, "; ") or "same per class"
end

-- Host: a preloading joiner reported in. Once the host's own load is done and that joiner's player exists
-- here, a matching world needs only everyone's loadouts; otherwise it gets the full snapshot after all.
function snapshot.resolvePreloads()
	for n, seq in pairs(snapshot.preloading) do
		local theirs = snapshot.prints[n]

		if not session.roster[n] then
			snapshot.preloading[n] = nil
		elseif not theirs and snapshot.hostPrint
			and love.timer.getTime() - math.max(snapshot.sentAt[n] or 0, snapshot.loadedAt) > snapshot.PRELOAD_TIMEOUT then
			snapshot.preloading[n], snapshot.checkpointOk[n] = nil, false
			COOP.log.info("net: no word from player " .. n .. " on loading alongside: sending the host's world")
		elseif theirs and snapshot.hostPrint and COOP.players.api.actorFor(n) then
			snapshot.preloading[n], snapshot.prints[n] = nil, nil

			snapshot.checkpointOk[n] = theirs == snapshot.hostPrint

			if theirs == snapshot.hostPrint then
				snapshot.pending[n] = nil

				-- That joiner becomes exactly what the host made of it: the save had only the host's player.
				local r = COOP.players.api.actorFor(n)

				session.send({ t = "preloadok", seq = seq, carries = allCarries(), rec = r and COOP.net.players.recordOf(r),
					menu = snapshot.wantsLoadoutMenu(r) }, true, n)
				COOP.log.info("net: player " .. n .. " loaded the save alongside the host")
			else
				COOP.log.info(string.format("net: player %d's world differs (%s vs %s): sending the host's. Differs in: %s", n, theirs,
					snapshot.hostPrint, snapshot.diffCats(snapshot.hostCats, snapshot.printCats[n])))
				-- It sits through a second load: say why.
				session.send({ t = "resync" }, true, n)
			end
		end
	end
end

local HOLD_TEXT = "Loaded - waiting for the host to continue"
local SYNC_TEXT = "Syncing with host..."

-- Joiner: its world came out different from the host's; the host's own follows. Shown until that load is done.
session.on("resync", function()
	if session.isClient() then
		snapshot.syncing = true
	end
end)

-- Joiner: no key press past the loading screen while the host is still on its own.
-- Host: leaving the loading screen (hide; isActive already turns false at "Press any key") lets them in.
do
	local ls = G.loadingScreen
	local origGo, origHide = ls.attemptGoToGame, ls.hide

	ls.attemptGoToGame = function(self, ...)
		if snapshot.hostWaiting and session.isClient() and session.ready() then
			return
		end

		-- Already continued (the host now continues by itself, hostAutoContinue): a second call ran the level start
		-- again and errored on the removed bar. finished stays true after hide; REMOVED is the input handler's flag.
		if self.finished and self.REMOVED then
			return false
		end

		-- The host left while this joiner sat on its finished loading screen ("Press any key"): back in the main
		-- menu there is no world, and continuing crashed (onLoadingFinished indexes game.worldObject). Just close
		-- the screen. Only once loading is done: mid-load there is no world either, and a key pressed on the
		-- loading screen then closed it and threw the load away - stuck on "Initializing world" for good
		-- (2026-10-07, new campaign and level changes in real play).
		if not game.worldObject and self.finished then
			snapshot.hostWaiting, snapshot.autoContinue = false, false

			return origHide(self)
		end

		return origGo(self, ...)
	end

	ls.hide = function(...)
		if session.isHost() and session.ready() then
			session.send({ t = "continued" }, true)
		end

		return origHide(...)
	end
end

session.on("continued", function()
	snapshot.hostWaiting = false
end)

-- Host on "Press any key" with every joiner in this world (none loading, none loading alongside, no world still to
-- send): it continues by itself, as joiners do. It sat there until clicked while everyone else waited for it.
local function hostAutoContinue()
	local ls = G.loadingScreen

	if snapshot.autoContinued or not ls or not ls.finished or ls.REMOVED or #session.peerIds() == 0 then
		return
	end

	if next(COOP.net.players.awaiting) or next(snapshot.preloading) or next(snapshot.pending) or next(snapshot.syncs) then
		return
	end

	snapshot.autoContinued = true
	COOP.log.info("net: everyone is in - the host continues past its loading screen")
	ls:attemptGoToGame()
end

-- Host: send the snapshot once the client's P2 (attached by sync_players) exists in the level.
function snapshot.tick(dt)
	-- A joiner that loaded alongside waits on its loading screen until the host leaves its own: in the level
	-- earlier, it saw the host and the NPCs stand still.
	local holding = snapshot.hostWaiting and session.isClient() and session.ready()
	local syncing = snapshot.syncing and session.isClient() and session.ready()

	-- The other waits' per-player lines (sync_world) belong to their own text.
	if syncing then
		COOP.banner, COOP.bannerLines = SYNC_TEXT, nil
	elseif COOP.banner == SYNC_TEXT then
		COOP.banner = nil
	end

	-- Only once its own load is done: shown earlier it said "Loaded" over the joiner's own progress bar.
	if holding and not syncing and G.loadingScreen.finished and not G.loadingScreen.REMOVED then
		COOP.banner = HOLD_TEXT
	elseif COOP.banner == HOLD_TEXT then
		COOP.banner = nil
	end

	-- Store the host's checkpoint once this side is out of a cutscene and not already loading. Saving during
	-- the cutscene the host just finished wrote a different world, and the later reset did not match.
	if session.isClient() and snapshot.pendingCheckpoint and game.worldObject and not snapshot.loading
		and not game.worldObject.isResetting and G.loadingScreen and not G.loadingScreen:isActive()
		and not (cutscene.state:getCutscene() or COOP.net.world.anyCutscene()) then
		snapshot.pendingCheckpoint = nil
		COOP.log.guard("checkpoint", game.worldObject.save, game.worldObject)
		local fp, fpc = snapshot.fingerprint()

		session.send({ t = "checkpointed", fp = fp, fpc = fpc }, true)
	end

	-- The load coroutine died (the screen stays on the last line, "Loading the world"). Tell the host so it
	-- stops waiting; the error dialog is already up on this side.
	local ls = G.loadingScreen

	if session.isClient() and snapshot.loading and not snapshot.loadDied and ls and ls.loadingCoroutine
		and coroutine.status(ls.loadingCoroutine) == "dead" and not ls.finished then
		snapshot.loadDied = true
		snapshot.loading = false
		snapshot.syncing = false
		COOP.log.error("load died during " .. tostring(ls:getText()))
		session.send({ t = "loaded", fp = "failed", preload = snapshot.preloadSeq }, true)
		COOP.notify("Loading the world failed", 6)
	end

	if snapshot.queued and not snapshot.loading then
		local q = snapshot.queued

		snapshot.queued = nil
		COOP.log.guard("queued load", q.fn, q.msg)
	end

	-- Client: no "press any key" after a join load; the host's game is already running. Once per load
	-- (again on a closed loading screen errors every frame).
	if snapshot.autoContinue and G.loadingScreen.finished and not holding then
		snapshot.autoContinue = false
		G.loadingScreen:attemptGoToGame()
	end

	-- Online, nobody ever has to press a key on "Press any key to continue": a joiner held for a "continued" the
	-- host never sent sat there with its keys locked and softlocked everyone (playtest 2026-10-26). Everyone continues
	-- by itself; a joiner in before the host is still frozen by the wait banner until the host is in.
	local ls = G.loadingScreen

	if session.role and session.ready() and ls.finished and ls.loadingBar and not ls.REMOVED then
		snapshot.hostWaiting = false
		ls:attemptGoToGame()
	end

	if not session.isHost() then
		return
	end

	if not session.ready() then
		return
	end

	local now = love.timer.getTime()

	for n, at in pairs(snapshot.syncs) do
		if not session.roster[n] then
			snapshot.endSync(n, "left")
		elseif now - at > snapshot.SYNC_CAP then
			snapshot.endSync(n, "cap")
			COOP.notify(COOP.T("%s is still loading - going on without waiting", session.playerName(n) or ("P" .. n)), 4)
		end
	end

	hostAutoContinue()

	-- Never ship a world in game over or mid-reset; the reset itself marks the snapshot dirty again.
	local p1 = COOP.players[1]
	-- PVP: a dead host is the normal end of a round, not game over. Holding the world back there left a rejoiner
	-- without one until the host respawned, and its copy on everyone else's screen was unhittable meanwhile.
	local pvpMatch = G.PVP and G.PVP.match
	local over = (p1 and p1.dead and not pvpMatch) or game.worldObject and game.worldObject.isResetting

	snapshot.resolvePreloads()

	-- Not before the host picked the time of day (sync_world): that world still has every goon and the other light.
	local sw = COOP.net.world
	local pickAhead = sw and sw.pickAhead and sw.pickAhead()

	if next(snapshot.pending) and not over and not pickAhead and game.worldObject
		and love.timer.getTime() - snapshot.loadedAt > snapshot.MIN_LEVEL_TIME then
		local targets = {}

		for n in pairs(snapshot.pending) do
			if snapshot.preloading[n] then
				-- loading the same save; decided when its fingerprint arrives
			elseif COOP.players.api.actorFor(n) then -- its player has spawned here
				targets[#targets + 1] = n
			elseif not session.roster[n] then
				snapshot.pending[n] = nil -- left meanwhile
			end
		end

		for _, n in ipairs(targets) do
			snapshot.pending[n] = nil
		end

		if #targets > 0 then
			snapshot.send(targets)
		end
	end
end

session.onState(function(state)
	if session.isHost() and state == "ready" then
		snapshot.markAll()
	end
end)

-- A joiner arriving while others play: only that joiner loads the world. One that left is forgotten: a rejoin
-- usually gets the same network ID, and leftovers (a preload it never finished, a checkpoint it no longer has)
-- held its snapshot back for the 30 s preload timeout or reset it in place on a host F9 into a world it
-- didn't have.
session.onPlayer(function(event, n)
	if not session.isHost() then
		return
	end

	snapshot.preloading[n], snapshot.prints[n], snapshot.sentAt[n], snapshot.checkpointOk[n] = nil, nil, nil, nil
	snapshot.printCats[n] = nil
	snapshot.pending[n] = event == "joined" or nil

	if event == "left" then
		snapshot.endSync(n, "left")
	end
end)

-- A joiner leaving (or losing) the session starts clean on the next join: nothing held, queued or awaited
-- from the old one.
session.onState(function(state)
	if state == "offline" then
		snapshot.syncs, snapshot.syncLate = {}, {}
	end

	if state == "offline" and not session.isHost() then
		snapshot.hostWaiting, snapshot.queued, snapshot.preloadSeq, snapshot.syncing = false, nil, nil, false

		if not snapshot.loading then -- a load still running finishes as usual
			snapshot.autoContinue = false
		end
	end
end)

-- Reset to last save happens in place (no PLAYER_SET); the client needs the reset world too.
events:addFunctionReceiver(snapshot, function()
	if session.isHost() then
		snapshot.markAll()
	end
end, game.EVENTS.RESET_FINISHED)

-- A level (re)load on the host: the client needs the new world.
events:addFunctionReceiver(snapshot, function(_, p)
	-- P2 as new primary = death handover; P1 back as primary after a revive. Same world either way.
	local remote = p and p ~= COOP.players[1] and COOP.players.api.isCoopPlayer(p)

	if session.isHost() and not remote and not COOP.players.api.reviving then
		snapshot.markAll()
	end
end, game.EVENTS.PLAYER_SET)

-- Real time, not level time: the level clock stands still in an intro cutscene or loadout menu, and a
-- friend joining then waited for the whole intro.
-- Own receiver key: the game ignores a second receiver with the same key for one event.
-- A save load ends in FINISHED_LOAD, a fresh map (new game, restart, next level) in MAP_LOADED.
local function onLoaded()
	snapshot.loadedAt = love.timer.getTime()

	if session.isHost() and next(snapshot.preloading) then
		snapshot.hostPrint, snapshot.hostCats = snapshot.fingerprint()
	end

	-- Right after a load or reset the world is the reset checkpoint: a joiner sent it now (cp) checks against this.
	-- Only game.save set it before, so a match started from a loaded save never had one.
	if session.isHost() and game.worldObject then
		snapshot.checkpointFp, snapshot.checkpointCats = snapshot.fingerprint()
	end

	snapshot.autoContinued = false
end

events:addFunctionReceiver({}, onLoaded, game.EVENTS.FINISHED_LOAD)
events:addFunctionReceiver({}, onLoaded, game.EVENTS.MAP_LOADED)
events:addFunctionReceiver({}, onLoaded, game.EVENTS.RESET_FINISHED)

session.on("loaded", function(msg)
	COOP.net.players.awaiting[msg.n] = nil

	if session.isHost() and msg.preload and msg.preload == snapshot.preloading[msg.n] then
		snapshot.prints[msg.n] = msg.fp
		snapshot.printCats[msg.n] = msg.fpc
	end

	-- Its world is in: the others stop waiting for it. Not the report of a save loaded alongside, which a snapshot
	-- sent meanwhile (preload timeout) replaces: that one comes without preload.
	if session.isHost() and not msg.preload then
		snapshot.endSync(msg.n, "loaded")
	end

	local sent = snapshot.sentAt[msg.n]

	if sent and session.isHost() then
		snapshot.sentAt[msg.n] = nil

		local now, own = love.timer.getTime(), tonumber(msg.loadSecs) or 0
		local load = snapshot.loadStart and snapshot.loadedAt >= snapshot.loadStart and snapshot.loadedAt - snapshot.loadStart
		-- The host still loading (the joiner was faster): loadedAt is the previous level's, 73-160 s of "wait".
		local fresh = snapshot.loadedAt and (load or not snapshot.loadStart)
		local wait = fresh and string.format("%.1fs", math.max(0, sent - snapshot.loadedAt)) or "-"
		COOP.log.info(string.format("join timing P%d%s: host load %s, host wait %s, transfer %.1fs, joiner load %.1fs, total %.1fs",
			msg.n, msg.preload and " (alongside)" or "", load and string.format("%.1fs", load) or "-", wait,
			now - sent - own, own, now - (load and snapshot.loadStart or sent)))
	end
end)

-- Host: a save or a fresh map is loading. Tell every joiner right away so they load the same alongside:
-- a save goes as the file (it only exists here), a map as loadMap's arguments plus the chosen difficulty.
local function startPreload(name, ...)
	local msg, size
	local targets = session.peerIds()

	if #targets == 0 then
		return
	elseif name == "reset" then
		targets = {}

		for _, n in ipairs(session.peerIds()) do
			if snapshot.checkpointOk[n] and not COOP.net.players.awaiting[n] then
				targets[#targets + 1] = n
			end
		end

		if #targets == 0 then
			return
		end

		msg, size = { t = "preload", reset = true }, 0
	elseif name == "load" then
		local ok, data = pcall(G.love.filesystem.read, (...))

		if not ok or type(data) ~= "string" then
			return
		end

		msg, size = { t = "preload", data = data }, #data
	else
		-- A new game (game.loadMapNew) passes its finish callback, game.onLoadMapNewFinish: a function can't go over the
		-- wire, and every new game fell back to a full snapshot ("cannot serialize type function"). The joiner loads with
		-- the default callback; the new-game money/trust set-up it skips is the host's to keep (its playthrough).
		local args = { ... }

		for i = 1, select("#", ...) do
			if type(args[i]) == "function" then
				args[i] = nil
			end
		end

		msg = { t = "preload", map = { n = select("#", ...), args = args, difficulty = G.game.desiredDifficulty } }

		-- The level's own script (campaign:setupLevel) decides who is there from the playthrough: the hideout
		-- removes "dad" unless Gideon's house is finished. A joiner loading with its own playthrough built a
		-- different world, and the host's cutscene then drove an NPC the joiner didn't have (crash on skip).
		-- Send the host's progress along; the level script then decides the same on both.
		local g = G.game
		local okPt, pt = pcall(function() return g.playthrough and g.playthrough:save() end)
		local okCp, cp = pcall(function() return g.campaign and g.campaign:save() end)

		msg.map.pt, msg.map.cp = okPt and pt or nil, okCp and cp or nil

		local ok, wire = pcall(bitser.dumps, msg) -- tables the wire can't carry: no preload, the snapshot follows

		if not ok and (msg.map.pt or msg.map.cp) then
			COOP.log.info("net: progress not sendable with the level start (" .. tostring(wire) .. ")")
			msg.map.pt, msg.map.cp = nil, nil
			ok, wire = pcall(bitser.dumps, msg)
		end

		if not ok then
			COOP.log.info("net: level start not preloadable (" .. tostring(wire) .. ")")

			return
		end

		size = #wire
	end

	snapshot.seq = snapshot.seq + 1
	snapshot.hostPrint, snapshot.prints = nil, {}

	for _, n in ipairs(targets) do
		snapshot.preloading[n] = snapshot.seq
		snapshot.sentAt[n] = love.timer.getTime()
		COOP.net.players.awaiting[n] = true
		COOP.net.players.states[n] = nil
		msg.seq = snapshot.seq
		session.send(msg, true, n)
	end

	COOP.log.info(string.format("net: joiners load %s alongside (%d KB)", tostring((...) or name), math.floor(size / 1024)))
end

-- Host: when a load starts (save/quickload/level change), for the join timing.
for _, name in ipairs({ "load", "loadMap" }) do
	local orig = G.game[name]

	G.game[name] = function(...)
		if session.isHost() then
			snapshot.loadStart = love.timer.getTime()

			if session.ready() then
				COOP.log.guard("preload", startPreload, name, ...)
			end
		end

		return orig(...)
	end
end

-- Host: reset to the last save (F9, R). G.world is the class; sync_world wraps it again for the joiner block.
do
	local origReset = G.world.beginReset

	G.world.beginReset = function(self, ...)
		if session.isHost() and session.ready() then
			snapshot.loadStart = love.timer.getTime()
			COOP.log.guard("preload", startPreload, "reset")
		end

		return origReset(self, ...)
	end
end

-- Host: a save is the new reset checkpoint. Joiners in this world store theirs at the same moment.
local origSave = G.game.save

G.game.save = function(...)
	local r = { origSave(...) }

	if session.isHost() and session.ready() and game.worldObject then
		local fp, fpc = snapshot.fingerprint()

		snapshot.checkpointFp, snapshot.checkpointCats = fp, fpc

		for _, n in ipairs(session.peerIds()) do
			if not COOP.net.players.awaiting[n] then
				snapshot.checkpointOk[n] = false -- true only once that joiner's stored world matches
				session.send({ t = "checkpoint", fp = fp }, true, n)
			end
		end
	end

	return unpack(r)
end

session.on("checkpoint", function(msg)
	if session.isClient() then
		snapshot.pendingCheckpoint = msg.fp or true
	end
end)

session.on("checkpointed", function(msg)
	if session.isHost() then
		local ok = msg.fp == snapshot.checkpointFp

		snapshot.checkpointOk[msg.n] = ok
		COOP.log.info("net: player " .. tostring(msg.n) .. " checkpoint " .. (ok and "matches" or ("differs in: "
			.. snapshot.diffCats(snapshot.checkpointCats, msg.fpc))))
	end
end)

-- Joiner: the host started loading this save or map; load it too.
local onPreload

-- Joiner: a load on top of a running one errors (envLight); the newer world loads once this one is in.
local function queueIfLoading(fn, msg)
	-- A load that never reported back (its session ended mid-load) doesn't hold the next world forever.
	if snapshot.loading and love.timer.getTime() - snapshot.loading > snapshot.STALE_LOAD then
		COOP.log.info("net: the previous load never finished - loading the host's world anyway")
		snapshot.loading = false
	end

	if snapshot.loading then
		snapshot.queued = { fn = fn, msg = msg }
		COOP.log.info("net: still loading - the host's newer world follows")

		return true
	end
end

-- A preload that errors at once never finishes: say so right away (the host then sends its world) instead of staying
-- listed as "loading" on every screen until the host's 30 s preload timeout.
local function preloadStart(seq, what, fn, ...)
	local ok, err = pcall(fn, ...)

	if not ok then
		COOP.log.error(what .. ": " .. tostring(err))
		snapshot.loading, snapshot.resetting = false, false
		session.send({ t = "loaded", preload = seq, fp = "failed" }, true)
	end
end

onPreload = function(msg)
	if not session.isClient() or not (msg.reset or type(msg.data) == "string" or type(msg.map) == "table") then
		return
	end

	if queueIfLoading(onPreload, msg) then
		return
	end

	local sw = COOP.net.world

	if msg.reset then
		local w = game.worldObject

		if not w then
			session.send({ t = "loaded", preload = msg.seq, fp = "none" }, true)

			return
		end

		snapshot.loading, snapshot.preloadSeq, snapshot.loadDied = love.timer.getTime(), msg.seq, nil
		snapshot.resetting = true -- no loading screen to continue past
		COOP.log.info("net: resetting to the last save along with the host")
		sw.hostReset = true -- past the joiner's reset block
		preloadStart(msg.seq, "preload reset", w.beginReset, w)
		sw.hostReset = false

		return
	end

	sw.remoteCs, sw.localCs = false, false
	sw.pendingCs, sw.pendingCsPos = nil, nil
	snapshot.loading, snapshot.loadDied = love.timer.getTime(), nil
	snapshot.preloadSeq = msg.seq

	if msg.data then
		G.love.filesystem.write(snapshot.JOIN_FILE, msg.data)
		COOP.log.info(string.format("net: loading the host's save alongside it (%d KB)", math.floor(#msg.data / 1024)))
		preloadStart(msg.seq, "preload save", G.game.load, snapshot.JOIN_FILE, true)
	else
		COOP.log.info("net: starting the host's level alongside it")
		G.game.desiredDifficulty = msg.map.difficulty

		-- The host's progress first: the level script reads it while the map loads (see the host side).
		if msg.map.pt then
			COOP.log.guard("host playthrough", G.game.loadPlaythrough, msg.map.pt)
		end

		if msg.map.cp then
			COOP.log.guard("host campaign", G.game.loadCampaign, msg.map.cp)
		end

		sw.hostLoadMap = true -- past the joiner's loadMap block
		preloadStart(msg.seq, "preload map", G.game.loadMap, unpack(msg.map.args, 1, msg.map.n))
		sw.hostLoadMap = false
	end
end

-- The hold starts when the message arrives, not when the load runs: a preload queued behind a running load
-- ran after the host's "continued" (sent later, arrived earlier than the queued load), and that joiner then
-- waited for the host to continue for good.
session.on("preload", function(msg)
	if session.isClient() and not msg.reset then
		snapshot.hostWaiting = true
	end

	return onPreload(msg)
end)

-- Joiner: same world as the host. The save's player was the host's: take on our own loadout, and give the
-- teammates theirs.
session.on("preloadok", function(msg)
	if not session.isClient() or msg.seq ~= snapshot.preloadSeq then
		return
	end

	snapshot.preloadSeq = nil
	COOP.net.players.carries = msg.carries or {}

	for n, carry in pairs(COOP.net.players.carries) do
		local p = COOP.players.api.actorFor(tonumber(n) or n)

		if p and not p.dead and not (msg.rec and p == COOP.players[1]) then
			COOP.context.run(p, nil, function()
				p:removeWeapons()
				p:clearAmmo()
				p:loadInterLevelData(carry)
			end)
		end
	end

	-- Our own player: spot, health, loadout and keys as the host has it. Down in the record: down again here (players
	-- own themselves, so no other machine's health stream does it: the joiner stood up with 0 hp, the host's copy too).
	if msg.rec and COOP.players[1] then
		local p = COOP.players[1]

		COOP.log.guard("own player from host", COOP.players.api.applyRecord, p, msg.rec)

		if msg.rec.dead and not p.dead then
			COOP.log.info("net: down in the save, down again")
			if COOP.revive then
				COOP.revive.restoring = true
			end

			COOP.log.guard("saved down", p._die, p, {})

			if COOP.revive then
				COOP.revive.restoring = false
			end

			COOP.net.players.sendHP()
		end

		-- The reset checkpoint (F9 in place) still held the save's player, the host's: it takes ours.
		if game.worldObject then
			game.worldObject.playerSaveData = COOP.context.run(p, nil, p.save, p)
		end
	end

	COOP.net.players.menuPending = msg.menu and true or nil
end)

local function onSnapshot(msg)
	if not session.isClient() or queueIfLoading(onSnapshot, msg) then
		return
	end

	snapshot.cpOnLoad = msg.cp and true or nil

	local fs = G.love.filesystem

	COOP.net.players.carries = msg.carries or {}
	COOP.net.players.menuPending = msg.menu and true or nil
	COOP.net.world.remoteCs = msg.cs and true or false
	COOP.net.world.localCs = false
	COOP.net.world.pendingCs, COOP.net.world.pendingCsPos = msg.csid, nil -- starts once this world is loaded
	-- Loaded alongside, now the host's world after all (it differed, or the host never heard back): a second load.
	snapshot.syncing = snapshot.syncing or snapshot.preloadSeq ~= nil
	fs.write(snapshot.JOIN_FILE, msg.data)
	snapshot.loading = love.timer.getTime()
	snapshot.loadDied = nil
	snapshot.preloadSeq = nil
	snapshot.hostWaiting = false -- the host's world is running
	COOP.log.info(string.format("net: loading host world (%d KB)", math.floor(#msg.data / 1024)))
	G.game.load(snapshot.JOIN_FILE, true)
end

session.on("snapshot", onSnapshot)

local function onJoinerLoaded()
	if snapshot.loading then
		local secs = love.timer.getTime() - snapshot.loading
		snapshot.loading = false
		G.love.filesystem.remove(snapshot.JOIN_FILE)
		-- A save/map loaded alongside put our player on the host's spot (the save has one player); stand next
		-- to it like a snapshot join does. A reset restores our own saved position instead.
		local p = game.playerActor

		local pvpOn = COOP.native and COOP.native.G and COOP.native.G.PVP and COOP.native.G.PVP.match

		if snapshot.preloadSeq and not snapshot.resetting and p and not p.dead and not pvpOn then
			COOP.log.guard("preload spawn", function()
				p:setPos(COOP.players.api.freeSpot(p, p.x, p.y))
			end)
		end

		snapshot.autoContinue = not snapshot.resetting
		snapshot.resetting = false

		-- Only the host's world ends it, not the preload it replaces (that one reports in too, with preloadSeq).
		if not snapshot.preloadSeq then
			snapshot.syncing = false
		end
		local fp, fpc

		if snapshot.preloadSeq then
			fp, fpc = snapshot.fingerprint()
		end

		session.send({ t = "loaded", loadSecs = secs, preload = snapshot.preloadSeq, fp = fp, fpc = fpc }, true)
		COOP.log.info("net: host world loaded")

		-- The host's world as it was at its checkpoint (cp): store it as this side's reset checkpoint too.
		if snapshot.cpOnLoad and not snapshot.preloadSeq then
			snapshot.pendingCheckpoint = true
		end

		snapshot.cpOnLoad = nil
	end
end

events:addFunctionReceiver(snapshot, onJoinerLoaded, game.EVENTS.FINISHED_LOAD)
events:addFunctionReceiver({}, onJoinerLoaded, game.EVENTS.MAP_LOADED)
events:addFunctionReceiver({}, onJoinerLoaded, game.EVENTS.RESET_FINISHED)
