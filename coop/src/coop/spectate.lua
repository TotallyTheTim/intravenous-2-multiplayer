-- Spectating while this screen's own player is down. Only the camera, the line of sight (vision/fog) and the
-- sound listener follow the watched player: game.playerActor stays this screen's own (dead) player, so HUD, aim,
-- prompts and keys stay its own. (Before, the teammate became game.playerActor, which broke a lot.)
--   targets: living teammates in network ID order (the same on every machine), plus the own body while it can
--            still be revived. Left click = next (coop/players.lua). The tip only shows with someone to switch to.
--   you go down: the camera stays on your body (no jump away); left click moves on to a teammate.
--   watched player dies: the camera stays on the body for DEATH_HOLD seconds (you see them die), then moves on
--            to the next in order; when that was the last one standing (team wipe) it holds there until R.
--   someone starts reviving you: the camera goes to your body; an interrupted revive goes back.
--   camera moves glide, longer for longer distances (up to GLIDE_MAX).

local sp = {
	DEATH_HOLD = 0.8,
	GLIDE_MAX = 0.6,
	GLIDE_SPEED = 2600, -- world units per second a glide covers at most
	GLIDE_MIN = 0.15,
	target = nil, -- watched actor (a teammate or this screen's own body)
	beforeRevive = nil, -- what was watched when a revive on us started
	holdUntil = nil, -- watched player just died: switch after this time
	glide = nil, -- { fx, fy, start, dur }
}
COOP.spectate = sp

local P = COOP.players
local session = COOP.net.session
local G = COOP.native.G

local function now()
	return love.timer.getTime()
end

local function me()
	return P[1]
end

-- This screen spectates: online, in a running level, own player down.
local function active()
	local p = me()

	return session.role ~= nil and game.worldObject ~= nil and p ~= nil and p.dead and game.playerActor == p
		and not game.worldObject.isResetting and not COOP.net.snapshot.loading
end

local function bledOut(p)
	return COOP.revive and select(3, COOP.revive.stateOf(p)) or false
end

local function teamDown()
	for _, p in ipairs(P.api.all()) do
		if not p.dead then
			return false
		end
	end

	return true
end

-- Who can be watched, in network ID order; the own body last, while it can still be revived.
function sp.targets()
	local list = {}

	for _, p in ipairs(P.api.all()) do
		if p ~= me() and not p.dead and P.api.netId(p) then
			list[#list + 1] = p
		end
	end

	table.sort(list, function(a, b)
		return P.api.netId(a) < P.api.netId(b)
	end)

	if me() and me().dead and not bledOut(me()) then
		list[#list + 1] = me()
	end

	return list
end

local function camCenter()
	return (camera.x or 0) + (camera.halfScrWScaled or 0), (camera.y or 0) + (camera.halfScrHScaled or 0)
end

local function setTarget(p, why)
	if p == sp.target then
		return
	end

	local fx, fy = camCenter()
	local dist = p and math.sqrt((p.x - fx) ^ 2 + (p.y - fy) ^ 2) or 0

	sp.glide = sp.target and p and { fx = fx, fy = fy, start = now(),
		dur = math.max(sp.GLIDE_MIN, math.min(sp.GLIDE_MAX, dist / sp.GLIDE_SPEED)) } or nil
	sp.target, sp.holdUntil = p, nil

	if p then
		COOP.log.info("spectating " .. (p == me() and "own body" or ("P" .. tostring(P.api.netId(p)))) .. " (" .. why .. ")")
	end
end

-- The next target after `from` in order (wrapping); nil when there is nothing else.
local function nextAfter(from)
	local list = sp.targets()

	if #list == 0 then
		return nil
	end

	local fromN = from and P.api.netId(from)

	for i, p in ipairs(list) do
		if p == from then
			return list[i % #list + 1] ~= from and list[i % #list + 1] or nil
		end
	end

	-- `from` is no longer a target (it died, left): the first one after its network ID, else the first.
	if fromN then
		for _, p in ipairs(list) do
			if p ~= me() and P.api.netId(p) > fromN then
				return p
			end
		end
	end

	return list[1]
end

-- Left click while down.
function sp.next()
	if not active() or teamDown() then
		return
	end

	local n = nextAfter(sp.target)

	if n then
		setTarget(n, "click")
	end
end

-- Is there anyone to switch to (the tip shows only then)?
function sp.canSwitch()
	return active() and not teamDown() and nextAfter(sp.target) ~= nil
end

-- For the HUD line: the watched player's name, or nil when not spectating someone else.
function sp.label()
	local t = sp.target

	if not active() or not t or t == me() or teamDown() then
		return nil
	end

	local n = P.api.netId(t)

	return n and session.playerName(n) or COOP.T("a teammate")
end

function sp.stop()
	sp.target, sp.beforeRevive, sp.holdUntil, sp.glide = nil, nil, nil, nil

	--@iv3 start
	-- IV3: fog of war back on (follow() lifted it), unless the level that comes next doesn't have it.
	if sp.fogLifted then
		sp.fogLifted = nil

		local pt = game.playthrough

		-- Its buffer exists only when the level loaded with fog on (turning fog on without it crashes radiosity's draw).
		if pt and pt.hasDifficultyMutator and pt:hasDifficultyMutator("fogofwar") and radiosity.fowProxyBuffer then
			game.fogOfWar = true
			COOP.log.guard("fog back", render.setupActorShaders, render)
		end
	end

	--@iv3 end
	-- The game-over state's own camera comes back for later (an offline death).
	if sp.gameOverState then
		sp.gameOverState.handleCamera = nil
		sp.gameOverState = nil
	end
end

-- Team wipe: R restarts from the game-over state only (its handleReload; player_dead has none), with input on.
-- The game's own death puts the last player there; here the own player went down quietly earlier, and the last
-- death was a teammate's. The camera keeps holding on the last to fall.
local function enterGameOver()
	local p = me()
	local pvpG = COOP.native.G.PVP

	-- PVP rounds restart (or respawn) by themselves; R here would reset the level.
	if not p.state or p.state.id == "player_game_over" or (pvpG and pvpG.match) then
		return
	end

	local st = p:getStateObject("player_game_over")

	st.handleCamera = function() end -- this module holds the camera
	sp.gameOverState = st
	p:setState(st)
	p.inputState = true
	p:setInputState(true)

	-- The game's own "MISSION FAILURE / [R] Reset" comes from onGameOver, which this path skips: the one player who
	-- can restart wasn't told how.
	-- When this player died last, the game's own death already showed its "DEAD" banner (with the [R] prompt);
	-- a second, "MISSION FAILURE", banner was drawn right over it (both texts overlapping).
	if session.isHost() and p.createGameOverIndicator and not p.coopDeadIndicator then
		COOP.log.guard("game over indicator", p.createGameOverIndicator, p)
	end

	COOP.log.info("team wipe: game over (R restarts)")
end

-- Where the camera is this frame, including a glide. The night-vision cone uses the same point.
local function watchXY(p)
	local x, y = p.x, p.y
	local g = sp.glide

	if g then
		local t = (now() - g.start) / g.dur

		if t < 1 then
			t = t * t * (3 - 2 * t)
			x, y = g.fx + (x - g.fx) * t, g.fy + (y - g.fy) * t
		end
	end

	return x, y
end

-- Camera, vision and sound for the watched player.
local function follow(p)
	local x, y = watchXY(p)

	if sp.glide and (now() - sp.glide.start) / sp.glide.dur >= 1 then
		sp.glide = nil
	end

	local cx, cy = camera:centerCoordinates(x, y)

	camera:setPosition(cx, cy, true)

	--@iv2 start
	-- Vision: this screen's player (the body) looks through the watched player's eyes.
	local los = p.losData

	if p ~= me() and type(los) == "table" and los[1] then
		me():setLOSVitals(los[1], los[2], los[3], los[4])
	--@iv2 end
	--@iv3 start
	-- Vision: IV3 has no LOS light (IV2: setLOSVitals); its view limit is the Fog of War mutator. A downed player
	-- sees the whole map (Tim, 2026-12-01) - the same switch the mutator's own remove() uses; sp.stop puts it back.
	-- Not in PVP: a dead player would see the enemy for their living teammates.
	if game.fogOfWar and not (G.PVP and G.PVP.match) then
		game.fogOfWar = false
		sp.fogLifted = true
		render:setupActorShaders()
		COOP.log.info("spectating: fog of war lifted")
	--@iv3 end
	end
end

function sp.tick()
	if not active() then
		if sp.target then
			sp.stop()
		end

		return
	end

	local t = sp.target

	-- Somebody reviving us: watch our own body, then go back if it fails.
	if COOP.revive and COOP.revive.beingRevived() then
		if t ~= me() then
			sp.beforeRevive = t
			setTarget(me(), "being revived")
		end
	elseif sp.beforeRevive then
		local back = sp.beforeRevive

		sp.beforeRevive = nil

		if back ~= me() and not back.dead and P.api.isCoopPlayer(back) then
			setTarget(back, "revive interrupted")
		end
	end

	t = sp.target

	-- Nothing watched yet (just went down): stay on the body until the player clicks on. Gliding off to a
	-- teammate by itself after half a second felt like a jump (Tim, 2026-10-13).
	if not t then
		setTarget(me(), "down")
		t = sp.target
	end

	-- The watched player left the session: on to the next at once.
	if t and t ~= me() and not P.api.isCoopPlayer(t) then
		setTarget(nextAfter(nil) or me(), "left")
		t = sp.target
	end

	-- The watched teammate died: watch the body a moment, then the next one. Last one standing: hold.
	if t and t ~= me() and t.dead then
		if teamDown() then
			sp.holdUntil = nil
		elseif not sp.holdUntil then
			sp.holdUntil = now() + sp.DEATH_HOLD
		elseif now() >= sp.holdUntil then
			setTarget(nextAfter(t) or me(), "watched player died")
			t = sp.target
		end
	end

	-- Our own body stopped being watchable (bled out) while watched: a teammate if there is one.
	if t == me() and bledOut(me()) and not teamDown() then
		local list = sp.targets()

		if list[1] then
			setTarget(list[1], "bled out")
			t = sp.target
		end
	end

	if teamDown() then
		COOP.log.guard("team wipe", enterGameOver)
	end

	if t then
		COOP.log.guard("spectate camera", follow, t)
	end
end

-- Night vision stays this screen's. The game refuses the toggle on a corpse (dead, input off), and the cone
-- is cast from the body, so a downed player used to see only whatever the watched player had on. The key
-- still reaches attemptNightvision (players.lua lets that command through while spectating).
do
	local function mineDown(self)
		return self == me() and self == game.playerActor and self.dead and active()
	end

	local origAttempt = playerActor.attemptNightvision

	function playerActor.attemptNightvision(self, ...)
		if mineDown(self) then
			return self:_attemptNightvision()
		end

		return origAttempt(self, ...)
	end

	local origToggle = playerActor._attemptNightvision

	function playerActor._attemptNightvision(self, ...)
		if mineDown(self) then
			if self:hasCapability(playerActor.CAPABILITIES.NVG) then
				if not self.nvgActive then
					self:enableNVG()
				else
					self:disableNVG()
				end
			end

			return
		end

		return origToggle(self, ...)
	end

	-- The cone updates from the body every frame, including while dead. Put it on the watched spot.
	local origCast = playerActor.getNVGCastPos

	function playerActor.getNVGCastPos(self, ...)
		local t = sp.target

		if mineDown(self) and self.nvgActive and t and t ~= self then
			return watchXY(t)
		end

		return origCast(self, ...)
	end
end

-- Sound: heard where the watched teammate is (the listener follows game.playerActor, our body).
do
	local origOrigin = camera.getSoundOrigin

	if origOrigin then
		camera.getSoundOrigin = function(self, ...)
			local t = sp.target

			if t and t ~= me() and active() and t.getSoundOrigin then
				return t:getSoundOrigin()
			end

			return origOrigin(self, ...)
		end
	end
end

-- A new world (level, reload, reset): nothing to watch from before.
for _, event in ipairs({ game.EVENTS.MAP_LOADED, game.EVENTS.FINISHED_LOAD, game.EVENTS.RESET_STARTED }) do
	events:addFunctionReceiver({}, sp.stop, event)
end

-- The game shows a "DEAD" banner from the player's own death (createDeadIndicator, IV2 and IV3). Remember it per player for the level,
-- so the team-wipe code (coop/spectate.lua) doesn't put its "MISSION FAILURE" banner on top of it.
do
	local origKey = "__coopOrig_createDeadIndicator"
	local origDead = rawget(playerActor, origKey) or playerActor.createDeadIndicator

	if origDead then
		rawset(playerActor, origKey, origDead)
		playerActor.createDeadIndicator = function(self, ...)
			self.coopDeadIndicator = true

			return origDead(self, ...)
		end
	end

	events:addFunctionReceiver({}, function()
		for _, p in ipairs(COOP.players.api.all()) do
			p.coopDeadIndicator = nil
		end
	end, game.EVENTS.MAP_LOADED)

	events:addFunctionReceiver({}, function()
		for _, p in ipairs(COOP.players.api.all()) do
			p.coopDeadIndicator = nil
		end
	end, game.EVENTS.FINISHED_LOAD)
end
