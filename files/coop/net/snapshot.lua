-- Join/re-sync: the host serializes its live game exactly like game.save (game.lua) does, with the
-- client's own player swapped in as "player" (host P2's state), and sends it. The client loads it through
-- the game's own loader (game.load), so it starts with the host's world: same NPC positions, states,
-- bodies, doors and pickups. Sent again whenever the host (re)loads a level.

local snapshot = {
	JOIN_FILE = "coop_join.gds",
	MIN_LEVEL_TIME = 1, -- host level seconds before sending (P2 spawn delay + settling)
	dirty = false,
}
COOP.net.snapshot = snapshot

local session = COOP.net.session
local G = COOP.native and COOP.native.G
local bitser = COOP.native and COOP.native.bitser

-- Host P2 is driven by the remote client. Milestone 2: idle; sync_players fills in its state.
local function netSource()
	return {
		name = "net",
		net = true,
		read = function(self, out)
			return true
		end,
	}
end

snapshot.netSource = netSource

local function build()
	local g = G.game
	local p2 = COOP.players[2]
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
	d.world = g.worldObject:save()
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

	session.send({ t = "snapshot", data = data }, true)
	COOP.log.info(string.format("net: snapshot sent (%d KB)", math.floor(#data / 1024)))
end

-- Host: keep a net-driven P2 while a client is connected; send the snapshot once P2 exists in the level.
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

	if not COOP.sources[2] then
		COOP.input.attach(2, netSource())
		snapshot.dirty = true
	end

	if snapshot.dirty and COOP.players[2] and game.worldObject and (game.levelTime or 0) > snapshot.MIN_LEVEL_TIME then
		snapshot.dirty = false
		snapshot.send()
	end
end

session.onState(function(state)
	if session.isHost() and state == "ready" then
		snapshot.dirty = true
	elseif session.isHost() and state == "listening" and COOP.sources[2] and COOP.sources[2].net then
		COOP.input.detach(2)
	end
end)

-- A level (re)load on the host: the client needs the new world.
events:addFunctionReceiver(snapshot, function(_, p)
	if session.isHost() and p ~= COOP.players[2] then -- P2 as new primary = death handover, same world
		snapshot.dirty = true
	end
end, game.EVENTS.PLAYER_SET)

session.on("snapshot", function(msg)
	if not session.isClient() then
		return
	end

	local fs = G.love.filesystem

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
		COOP.log.info("net: host world loaded")
	end
end, game.EVENTS.FINISHED_LOAD)
