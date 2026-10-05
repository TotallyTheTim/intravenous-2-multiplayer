-- Join/re-sync: the host serializes its live game exactly like game.save (game.lua) does, with the
-- client's own player swapped in as "player" (host P2's state), and sends it. The client loads it through
-- the game's own loader (game.load), so it starts with the host's world: same NPC positions, states,
-- bodies, doors and pickups. Sent again whenever the host (re)loads a level.

local snapshot = {
	JOIN_FILE = "coop_join.gds",
	MIN_LEVEL_TIME = 1, -- real seconds after the host's level loaded before sending (P2 spawn delay + settling)
	loadedAt = 0,
	dirty = false,
}
COOP.net.snapshot = snapshot

local session = COOP.net.session
local G = COOP.native and COOP.native.G
local bitser = COOP.native and COOP.native.bitser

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

local function build()
	local g = G.game
	local p2 = COOP.players[2] -- 4-player rework phase 3: one snapshot per joiner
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

	-- The client plays host P2; host P1 is added on the client as the remote player.
	local pd = COOP.context.run(p2, nil, p2.save, p2)

	pd.id = "player"
	d.world.player = pd

	return G.love.data.compress("string", "lz4", bitser.dumps(d), 9)
end

function snapshot.send()
	local ok, data = pcall(build)

	if not ok then
		COOP.log.error("snapshot build: " .. tostring(data))

		return
	end

	local carry = {} -- host P1's loadout for the avatar the client spawns

	COOP.log.guard("host carry", COOP.players[1].saveInterLevelData, COOP.players[1], carry)
	local cs = cutscene.state:getCutscene()

	-- csid: a client joining mid-cutscene (level intro) plays it too; it missed the "cs" message.
	session.send({ t = "snapshot", data = data, carry = carry, cs = cs ~= nil, csid = cs and cs.configID }, true)
	-- Until the client reports it loaded this world, its state updates describe the old one.
	COOP.net.players.awaitingLoad = true
	COOP.net.players.states = {}
	COOP.log.info(string.format("net: snapshot sent (%d KB)", math.floor(#data / 1024)))
end

-- Host: send the snapshot once the client's P2 (attached by sync_players) exists in the level.
function snapshot.tick(dt)
	-- Client: no "press any key" after a join load; the host's game is already running.
	if snapshot.autoContinue and G.loadingScreen.finished then
		snapshot.autoContinue = false
		G.loadingScreen:attemptGoToGame()
	end

	if not session.isHost() then
		return
	end

	if not session.ready() then
		return
	end

	-- Never ship a world in game over or mid-reset; the reset itself marks the snapshot dirty again.
	local p1 = COOP.players[1]
	local over = (p1 and p1.dead) or game.worldObject and game.worldObject.isResetting

	if snapshot.dirty and not over and COOP.players.api.remotes()[1] and game.worldObject and love.timer.getTime() - snapshot.loadedAt > snapshot.MIN_LEVEL_TIME then
		snapshot.dirty = false
		snapshot.send()
	end
end

session.onState(function(state)
	if session.isHost() and state == "ready" then
		snapshot.dirty = true
	end
end)

-- A joiner arriving while others play: it needs the world too (phase 3: only that joiner reloads).
session.onPlayer(function(event)
	if event == "joined" and session.isHost() then
		snapshot.dirty = true
	end
end)

-- Reset to last save happens in place (no PLAYER_SET); the client needs the reset world too.
events:addFunctionReceiver(snapshot, function()
	if session.isHost() then
		snapshot.dirty = true
	end
end, game.EVENTS.RESET_FINISHED)

-- A level (re)load on the host: the client needs the new world.
events:addFunctionReceiver(snapshot, function(_, p)
	-- P2 as new primary = death handover; P1 back as primary after a revive. Same world either way.
	local remote = p and p ~= COOP.players[1] and COOP.players.api.isCoopPlayer(p)

	if session.isHost() and not remote and not COOP.players.api.reviving then
		snapshot.dirty = true
	end
end, game.EVENTS.PLAYER_SET)

-- Real time, not level time: the level clock stands still in an intro cutscene or loadout menu, and a
-- friend joining then waited for the whole intro.
-- Own receiver key: the game ignores a second receiver with the same key for one event.
events:addFunctionReceiver({}, function()
	snapshot.loadedAt = love.timer.getTime()
end, game.EVENTS.FINISHED_LOAD)

session.on("loaded", function()
	COOP.net.players.awaitingLoad = false
end)

session.on("snapshot", function(msg)
	if not session.isClient() then
		return
	end

	local fs = G.love.filesystem

	COOP.net.players.hostCarry = msg.carry
	COOP.net.world.remoteCs = msg.cs and true or false
	COOP.net.world.localCs = false
	COOP.net.world.pendingCs, COOP.net.world.pendingCsPos = msg.csid, nil -- starts once this world is loaded
	fs.write(snapshot.JOIN_FILE, msg.data)
	snapshot.loading = true
	COOP.log.info(string.format("net: loading host world (%d KB)", math.floor(#msg.data / 1024)))
	G.game.load(snapshot.JOIN_FILE, true)
end)

events:addFunctionReceiver(snapshot, function()
	if snapshot.loading then
		snapshot.loading = false
		G.love.filesystem.remove(snapshot.JOIN_FILE)
		snapshot.autoContinue = true
		session.send({ t = "loaded" }, true)
		COOP.log.info("net: host world loaded")
	end
end, game.EVENTS.FINISHED_LOAD)
