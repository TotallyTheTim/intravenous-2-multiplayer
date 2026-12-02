-- Spawning, ticking and death handling for the extra player.
-- Slot numbers are stable (slot 1 = the game's own player, keyboard/mouse; slot 2 = co-op). The
-- "primary" is whichever player currently is game.playerActor: camera, HUD and fog of war follow it.

local players = {
	SPAWN_DELAY = 0.5, -- level seconds; P1 is moved onto its spawn point after setupPlayer
	SPAWN_OFFSET = 32,
	pendingSpawn = false,
	ticking = false,
}
COOP.players.api = players -- COOP.players doubles as the slot table; keep functions off the array part

local RING = { { 1, 0 }, { -1, 0 }, { 0, 1 }, { 0, -1 }, { 1, 1 }, { -1, 1 }, { 1, -1 }, { -1, -1 } }

-- A spot next to (x, y) with room for a body and no wall in between, SPAWN_OFFSET then twice that away; (x, y)
-- itself when none (players don't collide with each other). A fixed +32 to the right put teammates inside parked
-- cars at mission starts (Tim 2026-11-22).
-- ponytail: no floor/void check; the clear line from (x, y) keeps it on the same side of any wall.
function players.freeSpot(p, x, y)
	local sw, own = COOP.net and COOP.net.world, COOP.net and COOP.net.own

	if not (sw and sw.roomFor and own and own.clearLine) then
		return p:adjustSpawnPosition(x + players.SPAWN_OFFSET, y)
	end

	for _, r in ipairs({ players.SPAWN_OFFSET, players.SPAWN_OFFSET * 2 }) do
		for _, d in ipairs(RING) do
			local k = (d[1] ~= 0 and d[2] ~= 0) and 0.7071 or 1
			local cx, cy = p:adjustSpawnPosition(x + d[1] * r * k, y + d[2] * r * k)
			local ok, fine = pcall(function()
				return sw.roomFor(cx, cy) and own.clearLine({ x = x, y = y }, { x = cx, y = cy })
			end)

			if ok and fine then
				return cx, cy
			end
		end
	end

	return x, y
end
COOP.players.onSourceAttached = function(slot)
	players.pendingSpawn = true
end
COOP.players.onSourceDetached = function(slot)
	players.despawn(slot)
end

local P = COOP.players
local context = COOP.context

-- Registry: network player ID <-> actor. On every machine its own player is P[1] (the game's player);
-- remote players fill P[2..] and carry their network ID (coopNet).
function players.netId(p)
	if p == nil then
		return nil
	elseif p == P[1] then
		return COOP.net.session.myId()
	end

	return p.coopNet
end

function players.actorFor(n)
	if n == nil or n == COOP.net.session.myId() then
		return P[1]
	end

	for slot = 2, COOP.MAX_PLAYERS do
		if P[slot] and P[slot].coopNet == n then
			return P[slot]
		end
	end
end

function players.anyRemoteSource()
	for slot = 2, COOP.MAX_PLAYERS do
		if COOP.sources[slot] then
			return true
		end
	end

	return false
end

-- Remote players' actors (slots 2..).
function players.remotes()
	local list = {}

	for slot = 2, COOP.MAX_PLAYERS do
		if P[slot] then
			list[#list + 1] = P[slot]
		end
	end

	return list
end
local CONTROLLER = inputService.INPUT_TYPES.CONTROLLER

local function alive(p)
	return p and not p.dead and p._isValid ~= false
end

function players.primary()
	return game.playerActor
end

function players.others()
	local list = {}

	for slot = 1, COOP.MAX_PLAYERS do
		local p = P[slot]

		if p and p ~= game.playerActor then
			list[#list + 1] = p
		end
	end

	return list
end

function players.all()
	local list = {}

	for slot = 1, COOP.MAX_PLAYERS do
		if P[slot] then
			list[#list + 1] = P[slot]
		end
	end

	return list
end

function players.alive()
	local list = {}

	for _, p in ipairs(players.all()) do
		if alive(p) then
			list[#list + 1] = p
		end
	end

	return list
end

function players.isCoopPlayer(p)
	return type(p) == "table" and p.coopSlot ~= nil and P[p.coopSlot] == p
end

-- playerActor.init binds several class-level singletons to the instance being built and claims the
-- "player" object ID. Give them back to the primary.
local function restoreSingletons(primary, extra)
	players.restoringSingletons = true
	playerActor.aimData:setPlayer(primary)
	playerActor.hurtEffectState:setPlayerObject(primary)
	players.restoringSingletons = false
	playerActor.sloMo.playerObj = primary
	playerActor.sloMo:removeEventHandler()
	playerActor.sloMo:initEventHandler()
	mouseVisibilityHandler:removeBlocker(extra)
	playerActor.aimLineRenderer:onWeaponChanged(primary.weapon)
	-- One ID per slot: goons key their enemy lists by object ID, and with P2 and P3 both "coop_player2" (left
	-- over from the 2-player version) a goon kept only one of them - the other players went unseen.
	extra:setID("coop_player" .. tostring(extra.coopSlot or 2))
	primary:setID("player")
end

players.restoreSingletons = restoreSingletons

-- Make `target` this screen's player (camera, HUD, screen effects): death handover, spectating, hand back.
local function setPrimary(target)
	local old = game.playerActor

	if not target or target == old then
		return
	end

	if old then
		old:setCameraEnabled(false)

		-- A teammate's HUD only exists while it is the one being followed.
		if old ~= P[1] then
			players.killHUD(old)
		end
	end

	target:setCameraEnabled(true)
	restoreSingletons(target, old)
	game.setPlayerActor(target)
	-- The fog renderer follows this screen's player (an extra has no fog buffer until now).
	target:setupFogOfWarBuffer()
end

players.setPrimary = setPrimary

local function nearestAlive(from)
	local best, bestD

	for _, p in ipairs(players.alive()) do
		local d = (p.x - from.x) ^ 2 + (p.y - from.y) ^ 2

		if p ~= from and (not bestD or d < bestD) then
			best, bestD = p, d
		end
	end

	return best
end

-- While this screen's own player is down: follow the next living teammate (slot order, wrapping).
function players.spectateNext()
	local list, cur = players.alive(), 1

	for i, p in ipairs(list) do
		if p == game.playerActor then
			cur = i
		end
	end

	local target = list[cur % #list + 1]

	if target and target ~= game.playerActor then
		setPrimary(target)
		COOP.log.info("spectating P" .. tostring(target.coopSlot))
	end
end

function players.spawn(slot)
	local p1 = game.playerActor

	if not p1 or P[slot] or not game.worldObject then
		return
	end

	players.spawning = true

	local p2 = context.run(p1, nil, playerActor.new)

	players.spawning = false

	if not p2 then
		return
	end

	p2.coopSlot = slot -- before restoreSingletons: the object ID comes from it
	restoreSingletons(p1, p2)

	local x, y = p1:getPos()
	local pvpOn = COOP.native and COOP.native.G and COOP.native.G.PVP and COOP.native.G.PVP.match

	-- PVP assigns a real spot. The +32 offset is what put the other player on top of you.
	if pvpOn then
		p2:setPos(p2:adjustSpawnPosition(x, y))
	else
		p2:setPos(players.freeSpot(p2, x, y))
	end
	p2:setCameraEnabled(false)
	p2.coopNet = COOP.sources[slot] and COOP.sources[slot].netId -- remote player: its network ID
	P[slot] = p2

	-- carry: the game's own between-level carry-over data (weapons, ammo, gear); rec: that player as it was saved
	-- or left; new: a player this level has never seen, at the level spawn with nothing in hand.
	local plan = COOP.net.players and COOP.net.players.spawnPlan(slot) or {}
	local carry = plan.carry

	if not carry and not plan.new then
		carry = {}
		COOP.log.guard("save loadout", p1.saveInterLevelData, p1, carry)
	end

	context.run(p2, CONTROLLER, function()
		if carry then
			p2:loadInterLevelData(carry)
		elseif plan.new then
			p2:removeWeapons()
			p2:clearAmmo()
			p2:positionOnSpawn()

			-- The level's own start loadout, as the game gives its player (new campaign: the suppressed pistol and
			-- disruptor of iv2_map0). New joiners used to start empty-handed.
			local cfg = game.worldObject and game.worldObject:getMapConfig()

			if cfg and cfg.giveLoadout then
				cfg:giveLoadout(p2)
			end
		end

		-- A new actor starts with every skill at level 1 (slower, noisier); P1 reads the campaign's skills.
		-- Without this each side's copy of the other player moved slower than the real one (rubber-banding).
		p2:updateSkillReferences()
		p2:setInputState(true)

		if plan.new then
			p2.health = p2.maxHealth or p2.health
		end
	end)

	p2.coopNew = plan.new or nil

	players.spawning = true

	if plan.rec then
		COOP.log.guard("restore player", players.applyRecord, p2, plan.rec)
	end

	COOP.log.guard("team keys", players.shareKeys, p2)
	players.spawning = false
	COOP.ai.onPlayerAdded(p2)
	COOP.log.info(string.format("P%d spawned at %d,%d with %d weapons%s", slot, p2.x, p2.y, #p2.weapons,
		plan.rec and (plan.rec.dead and " (saved, down)" or " (saved)") or plan.new and " (new player)" or ""))

	if plan.rec and plan.rec.dead then
		-- As applied state (like a net death): a copy's _die is otherwise ignored (only its owner says it died), and
		-- the copy stood at 0 hp. The record the joiner gets then says down, and it downs itself (net/snapshot.lua).
		local sync = COOP.net.players
		local was = sync and sync.applying

		if sync then
			sync.applying = true
		end

		COOP.log.guard("saved down", p2._die, p2, {})

		if sync then
			sync.applying = was
		end
	end
end

-- A player back as recorded (coop/net/sync_players.lua): its own spot, health, loadout, keys. Loaded standing,
-- through the same reset as a revive; a record of a downed player is put down again by the caller.
function players.applyRecord(p, rec)
	local data = {}

	for k, v in pairs(rec.data) do
		data[k] = v
	end

	data.dead, data.state, data.avatar = false, nil, nil
	data.id = p.id -- each slot keeps its own object ID (nil here left the joiner's own player without one: goon crash)

	-- This screen's player keeps what its own level's tasks forbade (no punching or kicking in a hideout or a prologue:
	-- actionBlacklist). The record is the host's copy of it, which never had any, and the reset wiped it: joiners
	-- could fight where nobody may (Tim 2026-11-22).
	if p == P[1] and p.actionBlacklist then
		local keep = {}

		for k, v in pairs(p.actionBlacklist) do
			keep[k] = v
		end

		data.actionBlacklist = keep
	end

	-- A record comes from the host: its health may be lower than now, which a joiner otherwise only takes from the
	-- host's health stream (coop/net/sync_players.lua blocks local drops). A reloaded joiner came back at full health.
	local sync = COOP.net.players
	local was = sync and sync.applying

	if sync then
		sync.applying = true
	end

	local ok, err = pcall(context.run, p, CONTROLLER, p.reset, p, data)

	if sync then
		sync.applying = was
	end

	if not ok then
		error(err, 0)
	end
	p.dead = false

	if p.state and p.state.DEAD then
		p:setState(p:getStateObject(p.startState))
	end

	-- A reset (it turns input on, the default state) landing inside a running cutscene freed the joiner mid-scene:
	-- the level's start record can arrive after the host's intro began (Tim 2026-11-22: joiners walking in intros).
	local cs = p == P[1] and cutscene.state:getCutscene()

	if cs then
		COOP.log.guard("reset in a cutscene", function()
			p:goToDummyState()

			if cs.addRevertableActor then
				cs:addRevertableActor(p)
			end

			if cs.onStartShouldResetPlayer then
				p:setInputState(false)
			end
		end)
	end

	players.standUp(p)
	game.gameOver = false

	if p ~= P[1] then
		restoreSingletons(P[1], p)
		p:setCameraEnabled(false)
	else
		p:setID("player")
	end
end

-- Keys belong to the team: one picked up by anyone opens doors for everyone (the pickup itself replays on every
-- machine, so each one shares it). A popup says who found it.
local sharingKeys = false
local origAddKey = playerActor.addKey

function playerActor.addKey(self, id, ...)
	local had = self:hasKey(id)
	local r = { origAddKey(self, id, ...) }

	-- players.spawning: a player being built or restored gets its keys back, nobody picked them up.
	if not had and not sharingKeys and not players.spawning and players.isCoopPlayer(self) and COOP.net.session.ready() then
		sharingKeys = true

		for _, p in ipairs(players.all()) do
			if p ~= self and not p:hasKey(id) then
				COOP.log.guard("share key", origAddKey, p, id, ...)
			end
		end

		sharingKeys = false

		local n = players.netId(self)

		if n == COOP.net.session.myId() then
			COOP.notify(COOP.T("You picked up a key - everyone has it"), 3)
		else
			COOP.notify(COOP.T("%s picked up a key", COOP.net.session.playerName(n) or COOP.T("A teammate")), 3)
		end
	end

	return unpack(r)
end

-- A player joining the team gets every key the others hold.
function players.shareKeys(p)
	for _, other in ipairs(players.all()) do
		if other ~= p then
			for _, k in ipairs(other.keys or {}) do
				if not p:hasKey(k[1]) then
					origAddKey(p, k[1], k[2])
				end
			end
		end
	end
end

function players.despawn(slot)
	local p = P[slot]

	if not p then
		return
	end

	P[slot] = nil

	if p == game.playerActor then
		-- The co-op player had taken over after P1 died; nothing safe to fall back to mid-level.
		return
	end

	context.run(p, CONTROLLER, function()
		p:setInputState(false)
		p:remove()
	end)
	events:removeDirectReceiver(p, playerActor.CATCHABLE_EVENTS)
	players.killHUD(p)
	COOP.ai.onPlayerRemoved(p)
	COOP.log.info("P" .. slot .. " removed")
end

-- The aim line (laser line + red hit dot) is one class-level renderer that follows whatever weapon or
-- aim mode it was last told about. Calls made on behalf of the other player (inside a context swap) would
-- hand it that player's weapon and hit position, so it jumps between bodies. Only the primary drives it.
do
	local renderer = playerActor.aimLineRenderer

	for _, name in ipairs({ "setHitPosition", "onWeaponChanged", "onAimModeEntered", "onAimModeLeft", "verifyVisibility", "attemptShow", "hide", "update" }) do
		local orig = renderer[name]

		if orig then
			renderer[name] = function(self, ...)
				if context.inSwap() then
					return
				end

				-- A downed co-op player drops their weapon (owner nil) while the renderer still tracks it;
				-- verifyVisibility would then index a nil weaponOwner (crash 2026-10-05 10-42-18).
				if self.weapon and not self.weapon:getOwner() then
					self.weapon = nil
				end

				return orig(self, ...)
			end
		end
	end
end

-- HUD prompts a state creates for the other player ("Drop body", key hints) would show on this screen.
-- They stay hidden and out of the HUD controller, so showing the HUD later can't bring them back.
local origAddHUD = game.addHUDElement

-- A swap into this screen's own player (applyRecord after a reload or rejoin) builds its real HUD: kept. Hiding
-- it there left the joiner without health bar and weapon panel until the next cutscene (0.4.9).
function game.addHUDElement(el, ...)
	-- Whose prompt this is, for the kill-event filter below (teammatePrompts).
	el.coopOwner = game.playerActor

	if context.inSwap() and game.playerActor ~= context.screenPlayer() then
		COOP.log.guard("hide other's hud", el.hide, el)

		return
	end

	return origAddHUD(el, ...)
end

-- The vault prompt ("climb destination" marker) is per actor but drawn on this screen: a teammate's showed
-- here whenever they stood at a window. Only this screen's player gets one.
local origClimbDisplay = playerActor.updateClimbDestinationDisplay

function playerActor.updateClimbDestinationDisplay(self, ...)
	if self ~= context.screenPlayer() then
		return self:removeClimbDestinationDisplay()
	end

	return origClimbDisplay(self, ...)
end

-- Each player's HUD frame is created lazily (playerActor.verifyHUD) and catches global player events; a
-- second one sits exactly on top of P1's and outlives its actor on remove. Extra co-op players only get a
-- HUD once they really are the primary (death handover).
local function hudless(p)
	return players.spawning or (p.coopSlot ~= nil and p.coopSlot ~= 1 and (context.inSwap() or p ~= game.playerActor))
end

-- verifyWeaponUI dereferences hudFrame unguarded, so it is skipped together with verifyHUD.
for _, name in ipairs({ "verifyHUD", "verifyWeaponUI" }) do
	local orig = playerActor[name]

	playerActor[name] = function(self, ...)
		if hudless(self) then
			return
		end

		return orig(self, ...)
	end
end

-- Fog of War mutator: every playerActor's init (and resolution/shadow-quality events) hands the fog renderer
-- its own fog buffer, but the game only moves game.playerActor's. Spawning P2 left the renderer on P2's
-- never-positioned buffer: crash at 'for' initial value in _fullVisUpdate on the first frame of every level.
local origSetupFOW = playerActor.setupFogOfWarBuffer

function playerActor.setupFogOfWarBuffer(self, ...)
	if hudless(self) then
		return
	end

	return origSetupFOW(self, ...)
end

function players.killHUD(p)
	if p.hudFrame and p.hudFrame.kill then
		COOP.log.guard("kill hud", p.hudFrame.kill, p.hudFrame)
	end

	p.hudFrame = nil
end

-- Players collide with each other in free play (group 0, as vanilla) and pass through each other while any
-- cutscene runs (here or on a teammate's machine): a cutscene walk is a straight setPos every frame with no
-- timeout, so a body it can't shove (a puppet pulled back to its stream) would hang the scene for good, and
-- snaps put everyone on one spot. Box2D: fixtures sharing a negative group index never collide. The mode also
-- holds for a moment after anything that stacks bodies (revive, cutscene join teleport, cutscene cleanup) so
-- overlapping players separate without a shove into a wall.
-- Bullet-proof too while off: bullet.rayCastCallback (and shrapnel) pick targets by the actor's own
-- P_CATEGORY field, not the fixture filter, so dropping BULLET_HITABLE from the instance makes every shot
-- pass through that player: a scripted cutscene shot can't hit a teammate standing in the line, nor be
-- stopped by one. The game re-applies the fixture filter from the instance fields on some state changes
-- (actor.initHitbox / setPhysicsFilterData), so the instance fields carry the mode and the fixture is checked
-- every frame.
players.NO_COLLIDE_GROUP = -21
players.noCollideUntil = 0
players.COLLIDE_GRACE = 1.5 -- seconds after a revive / join teleport / cutscene cleanup
-- When the mode ends, each player keeps passing through teammates (bullets hit again) until it is LINGER_DIST
-- from where it stood, so players a cutscene left shoulder to shoulder don't shove each other into walls.
players.LINGER_DIST = 100
players.linger = setmetatable({}, { __mode = "k" }) -- player -> { x, y } where the mode ended
local wasOff = false
-- NPCs join the group while the mode is on: a scripted NPC walk (map18_4 ending_base: Steve walks up next to the
-- host's end spot, where a teammate stands) was held up for ages by a teammate's body (Tim, 2026-10-31).
-- fixture -> its own group index, put back when the mode ends.
local npcGroups = setmetatable({}, { __mode = "k" })

local function npcCollision(off)
	if off then
		local w = game.worldObject

		for _, npc in ipairs(w and w.getNPCs and w:getNPCs() or {}) do
			if npc.body and not npc.body:isDestroyed() then
				for _, f in ipairs(npc.body:getFixtures()) do
					if npcGroups[f] == nil then
						npcGroups[f] = f:getGroupIndex()
						f:setGroupIndex(players.NO_COLLIDE_GROUP)
					end
				end
			end
		end
	elseif next(npcGroups) then
		for f, g in pairs(npcGroups) do
			if not f:isDestroyed() then
				f:setGroupIndex(g)
			end

			npcGroups[f] = nil
		end
	end
end

-- While a cutscene runs on this screen, player bodies are sensors (Tim, 2026-11-05): every player move in a scene is
-- scripted (setPos walks, snaps, a teammate's stream), and a solid body grazing a desk or a wall corner on the way got
-- shoved back by the physics every frame (the flicker). Spots are checked for room (sync_world sw.roomFor), so a
-- player ends the scene clear of the furniture. fixture -> its own sensor flag, put back when the scene ends.
local ghostFixtures = setmetatable({}, { __mode = "k" })

local function sceneGhosts(on)
	if on then
		for _, p in ipairs(players.all()) do
			if p.body and not p.body:isDestroyed() then
				for _, f in ipairs(p.body:getFixtures()) do
					if ghostFixtures[f] == nil then
						ghostFixtures[f] = f:isSensor()
						f:setSensor(true)
					end
				end
			end
		end
	elseif next(ghostFixtures) then
		for f, was in pairs(ghostFixtures) do
			--@iv2 start
			if not f:isDestroyed() then
			--@iv2 end
			--@iv3 start
			-- IV3 releases some fixtures outright: then even isDestroyed() errors ("Cannot use object after it has
			-- been released"), every frame, so ask through pcall.
			local ok, gone = pcall(f.isDestroyed, f)

			if ok and not gone then
			--@iv3 end
				f:setSensor(was)
			end

			ghostFixtures[f] = nil
		end
	end
end

local BULLET_HITABLE = COOP.native.G.world.PHYS_CATEGORIES.BULLET_HITABLE
local GHOST_CATEGORY = playerActor.P_CATEGORY - BULLET_HITABLE

function players.suspendCollision(seconds)
	players.noCollideUntil = math.max(players.noCollideUntil, love.timer.getTime() + (seconds or players.COLLIDE_GRACE))
end

function players.collisionOff()
	if love.timer.getTime() < players.noCollideUntil or cutscene.state:getCutscene() ~= nil then
		return true
	end

	local sw = COOP.net and COOP.net.world

	return sw ~= nil and sw.anyCutscene()
end

local function applyCollisionMode()
	local off = players.collisionOff()
	local cat = off and GHOST_CATEGORY or nil -- nil: back to the class value

	for _, p in ipairs(players.all()) do
		if wasOff and not off then
			players.linger[p] = { x = p.x, y = p.y }
		end

		local l = not off and players.linger[p]

		if l and (p.dead or (p.x - l.x) ^ 2 + (p.y - l.y) ^ 2 > players.LINGER_DIST ^ 2) then
			players.linger[p], l = nil, nil
		end

		local group = (off or l) and players.NO_COLLIDE_GROUP or 0

		if rawget(p, "P_CATEGORY") ~= cat then
			p.P_CATEGORY, p.P_GROUP = cat, off and group or nil
		end

		if not off and rawget(p, "P_GROUP") ~= (l and group or nil) then
			p.P_GROUP = l and group or nil
		end

		if p.body and not p.body:isDestroyed() then
			for _, f in ipairs(p.body:getFixtures()) do
				if f:getGroupIndex() ~= group then
					f:setGroupIndex(group)
				end
			end
		end
	end

	npcCollision(off and cutscene.state:getCutscene() ~= nil)
	sceneGhosts(cutscene.state:getCutscene() ~= nil)
	wasOff = off
end

events:addFunctionReceiver({}, function()
	players.suspendCollision(players.COLLIDE_GRACE)
end, cutscene.EVENTS.CLEANUP_DONE)

--@iv2 start
-- Runs after the primary's own update (main_state only updates game.playerActor).
local function tickOthers(dt)
	applyCollisionMode()

	COOP.input.poll(dt)

	if players.pendingSpawn and (game.levelTime or 0) > players.SPAWN_DELAY then
		players.pendingSpawn = false
--@iv2 end
--@iv3 start
-- New players come in after SPAWN_DELAY. IV3 halts the game during an intro cutscene (main_state skips the player
-- update, so tickOthers below doesn't run, and the level clock stops): a joiner arriving then waited the whole scene
-- (83 s). So this also runs from co-op's own per-frame hook and counts real time.
local function spawnPending()
	if not players.pendingSpawn or not game.worldObject then
		return
	end

	players.spawnWaited = (players.spawnWaited or 0) + love.timer.getDelta()

	if (game.levelTime or 0) > players.SPAWN_DELAY or players.spawnWaited > players.SPAWN_DELAY then
		players.pendingSpawn = false
		players.spawnWaited = 0
--@iv3 end

		for slot = 2, COOP.MAX_PLAYERS do
			if COOP.sources[slot] and not P[slot] then
				players.spawn(slot)
			end
		end
	end
--@iv3 start
end

table.insert(COOP.frameFns, function()
	local G = COOP.native and COOP.native.G

	if G and G.gameHalt then -- a real global (main.lua), not in the mod sandbox
		COOP.log.guard("spawn pending", spawnPending)
	end
end)

-- Runs after the primary's own update (main_state only updates game.playerActor).
local function tickOthers(dt)
	applyCollisionMode()

	COOP.input.poll(dt)
	spawnPending()
--@iv3 end

	for _, p in ipairs(players.others()) do
		local src = COOP.sources[p.coopSlot]

		context.run(p, CONTROLLER, function()
			if src and alive(p) then
				COOP.input.dispatch(src, p)
				COOP.camera.constrain(p)
			end

			p:preUpdate()
			p:update(dt)
		end)
	end
end

-- Source of a co-op player that took over as primary, if any. While set, P1's keyboard/mouse (which
-- the game routes to game.playerActor) must not drive it.
function players.survivorSource()
	local p = game.playerActor

	return p and p.coopSlot ~= 1 and COOP.sources[p.coopSlot] or nil
end

local origCheckKey = keyBinding.checkKey

-- Not gameplay: these act on the whole game (quickload = reset to the last save), never on the survivor.
-- Night vision is this screen's own toggle; it still works while spectating (coop/spectate.lua).
local SYSTEM_COMMANDS = {
	[keyBinding.COMMANDS.QUICKLOAD] = true,
	[keyBinding.COMMANDS.QUICKSAVE] = true,
	[keyBinding.COMMANDS.NIGHTVISION] = true,
	coop_chat = true, -- coop/chat.lua: spectators can talk too
}

-- While a teammate who took over is alive, P1's keys must not steer them. Once everyone is down (game
-- over) the keys belong to the game again: R on the death screen resets.
local function blockForSurvivor()
	-- Online: this screen's player is down while a teammate is up (spectating). R on the death screen would reset
	-- everyone's level mid-game, and other keys would drive the corpse.
	-- A joiner who connected during the game over isn't in this world yet (its snapshot waits for the reset), so it
	-- is no survivor: counting it left R doing nothing and both players waiting on each other.
	if COOP.net.session.role and P[1] and P[1].dead and P[1] == game.playerActor then
		local pending = COOP.net.snapshot and COOP.net.snapshot.pending or {}

		for _, p in ipairs(players.alive()) do
			if not (p.coopNet and pending[p.coopNet]) then
				return true
			end
		end

		return false
	end

	return players.survivorSource() ~= nil and not game.playerActor.dead
end

function keyBinding.checkKey(self, key, ...)
	if blockForSurvivor() and not SYSTEM_COMMANDS[self.assignedKeys[key]] then
		return nil
	end

	return origCheckKey(self, key, ...)
end

for _, name in ipairs({ "handleMouseClick", "handleMouseRelease" }) do
	local orig = playerActor[name]

	playerActor[name] = function(self, ...)
		if self == game.playerActor and blockForSurvivor() and not context.inSwap() then
			-- ponytail: mouse only; a pad player on their own screen can't cycle yet
			if name == "handleMouseClick" and P[1] and P[1].dead then
				if COOP.net.session.role and COOP.spectate then
					COOP.spectate.next()
				else
					players.spectateNext()
				end
			end

			return nil
		end

		return orig(self, ...)
	end
end

-- A teammate's unarmed kick (goons trip; players can't) shoves you away instead. Each machine moves its own
-- player, so the shove that counts is the one on the kicked player's own screen (from the kick's replay).
players.KNOCKBACK_DIST = 128 -- world units (a player is ~38 wide): "about 2 meters"
players.KNOCKBACK_TIME = 0.25

-- Would a shove step to (nx, ny) go into something solid? Ray from the player's centre, one body radius past
-- the step, ignoring sensors and players.
function players.shoveBlocked(p, nx, ny)
	local world = game.worldObject and game.worldObject:getPhysics()

	if not world then
		return true
	end

	local dx, dy = nx - p.x, ny - p.y

	-- No direction (the kicker stood right on the target): a zero-length ray is a Box2D assertion, which crashed
	-- the game (P3, 2026-10-26). Nowhere to shove to.
	if dx * dx + dy * dy < 1e-6 then
		return true
	end

	local d = math.sqrt(dx * dx + dy * dy)
	local reach = d + (p.hitboxW or 38) / 2
	local hit = false

	world:rayCast(p.x, p.y, p.x + dx / d * reach, p.y + dy / d * reach, function(fixture)
		local owner = fixture:getUserData()

		if fixture:isSensor() or owner == p or (type(owner) == "table" and players.isCoopPlayer(owner)) then
			return -1
		end

		hit = true

		return 0
	end)

	return hit
end

local origOnKicked = playerActor.onKicked

function playerActor.onKicked(self, kicker, ...)
	if players.isCoopPlayer(self) and players.isCoopPlayer(kicker) and not self.dead then
		local dx, dy = self.x - kicker.x, self.y - kicker.y
		local d = math.max(0.001, math.sqrt(dx * dx + dy * dy))
		local speed = players.KNOCKBACK_DIST / players.KNOCKBACK_TIME

		self.coopKnock = { vx = dx / d * speed, vy = dy / d * speed, t = players.KNOCKBACK_TIME }
	end

	return origOnKicked(self, kicker, ...)
end

local origUpdate = playerActor.update

function playerActor.update(self, dt)
	-- A weapon dropped on death keeps being referenced after a revive/reset in some paths; the game then
	-- indexes weapon.owner every frame (and crashes on menu close). Give it back to its holder.
	if self.weapon and self.weapon.owner == nil and players.isCoopPlayer(self) and self.weapon.setOwner then
		self.weapon:setOwner(self)
	end

	local src = self == game.playerActor and players.survivorSource()

	if src and not context.inSwap() then
		-- A co-op player that took over as primary keeps its own controls; P1's keyboard/mouse left with P1.
		context.run(self, CONTROLLER, function()
			COOP.input.dispatch(src, self)
			origUpdate(self, dt)
		end)
	else
		origUpdate(self, dt)
	end

	-- The shove moves the player by position, like the game's own moveBack: a velocity was overwritten by the
	-- movement code and eaten by the body's damping (12 units instead of 128, less at low frame rates).
	local knock = self.coopKnock

	if knock and self.body and not self.body:isDestroyed() then
		local step = math.min(dt, knock.t)
		local nx, ny = self.x + knock.vx * step, self.y + knock.vy * step

		knock.t = knock.t - dt

		if players.shoveBlocked(self, nx, ny) then
			knock.t = 0
		else
			self:setPos(nx, ny)
		end

		if knock.t <= 0 then
			self.coopKnock = nil
		end
	end

	if not players.ticking and self == game.playerActor and not context.inSwap() then
		players.ticking = true
		COOP.log.guard("tick", tickOthers, dt)
		players.ticking = false
	end
end

local origFinalize = playerActor.finalizeVisibility

-- This also computes how visible each player is to enemies (finalVisibility, the value goons read): skipped
-- for teammates online, they stayed at 0 and goons never noticed them (v0.3.2 - v0.4.0-pre5). Teammates run
-- first and this screen's player last, so the screen's own vision (it went dark while a teammate sat in a
-- vent) ends up as its own player's.
function playerActor.finalizeVisibility(self, ...)
	if self == game.playerActor and not context.inSwap() then
		for _, p in ipairs(players.others()) do
			context.run(p, CONTROLLER, origFinalize, p)
		end
	end

	return origFinalize(self, ...)
end

-- A downed co-op player stays in the world as a body (revive target). Bullets fly through it, as through a
-- dead NPC: it used to stop them like a wall. (Returning true from onHitBullet keeps the bullet going.)
local origOnHitBullet = playerActor.onHitBullet

function playerActor.onHitBullet(self, ...)
	if self.dead and players.isCoopPlayer(self) then
		return true
	end

	return origOnHitBullet(self, ...)
end

-- Only the primary drives the shared interaction selector; otherwise P2's update would steal P1's
-- highlighted door/item every frame. (P2 interaction is a later milestone.)
local origSelectorUpdate = objectSelector.update

function objectSelector.update(self, actorObj, ...)
	if actorObj ~= nil and players.isCoopPlayer(actorObj) and actorObj ~= context.screenPlayer() then
		return
	end

	return origSelectorUpdate(self, actorObj, ...)
end

-- P2 interaction: every interact path (pad action, playerActor.attemptInteract/Two) goes through
-- objectSelector.attemptInteract. Fill the shared selector from P2's position and view first, interact,
-- then empty it again: its object list and prompt box were built for the teammate (inside the swap, with
-- controller input), and stayed on this screen - the host saw the joiner's prompt, with pad buttons, next to
-- the joiner's corpse or item. Emptied, this screen's own update builds its own prompt again next frame.
local origAttemptInteract = objectSelector.attemptInteract

function objectSelector.attemptInteract(self, p, ...)
	if p == game.playerActor and context.inSwap() and players.isCoopPlayer(p) then
		self.objectIndex, self.interactionIndex = 1, 1
		COOP.log.guard("p2 selector", origSelectorUpdate, self, p)

		--@iv2 start
		local n = #self.interactableObjects
		--@iv2 end
		--@iv3 start
		-- IV3: couch co-op only (online play doesn't come here); IV3's selector picks pickedInteractionObject and
		-- taps no longer pass through attemptInteract, so local P2 taps aren't ported (online-only port).
		local n = #(self.interactableObjects or self.pickedInteractionObject or {})
		--@iv3 end
		local r = { pcall(origAttemptInteract, self, p, ...) }

		COOP.log.info(string.format("P%d interact: %d objects in reach", p.coopSlot or 0, n))
		COOP.log.guard("p2 selector reset", function()
			self:_clearInteractableObjects()
			self:killDescbox()
			self.objectIndex, self.interactionIndex = 1, 1
		end)

		if not r[1] then
			error(r[2], 0)
		end

		return unpack(r, 2)
	end

	return origAttemptInteract(self, p, ...)
end

-- This screen shows only its own player's prompts and highlights. The selector, its prompt box and the
-- outline highlight are one per screen, and teammates' copies run the same player code right after this
-- screen's player (tickOthers), so whatever a copy did last before the draw won: a copy with a back-attack
-- target reset the selector every frame (this screen's prompt never drew), a copy aiming or behind a goon
-- outlined its target here, a copy entering aim mode blanked our prompt for a frame.
local function teammateCode()
	return context.inSwap() and game.playerActor ~= context.screenPlayer()
end

local function skipForTeammate(tbl, names)
	for _, name in ipairs(names) do
		local orig = tbl and tbl[name]

		if orig then
			tbl[name] = function(...)
				if teammateCode() then
					return
				end

				return orig(...)
			end
		end
	end
end

-- removeDrawObject stays open: revive.lua drops a bled-out body's glow with it, and a copy's remove of an
-- object we also outline is put back by our own verifyInteractionOutline next frame.
skipForTeammate(objectSelector, { "reset", "onAimModeEntered", "cycleInteractionObject" })
skipForTeammate(COOP.native.G.outlineShader, { "addDrawObject", "setDrawObject" })

-- State prompts ("Climb out", "Bash", "Drop body", "Kill"/"Choke") die on player events the game fires
-- without saying whose: a teammate leaving a closet or vent killed this screen's own closet/vent prompts, a
-- teammate losing its back-attack target killed our "Kill". This screen's prompts ignore teammates' events
-- (the event's player argument, else whoever's code fires it). Teammates' own (hidden) prompts die as before.
local INPUT_EVENTS = {
	[inputService.EVENTS.INPUT_TYPE_CHANGED] = true,
	[joystickHandler.EVENTS.JOYSTICK_TYPE_CHANGED] = true,
	[keyBinding.EVENTS.KEY_BOUND] = true,
}

for _, name in ipairs({ "HUDKeyPrompt", "BackAttackPrompt" }) do
	local cls = COOP.native.G.gui.getClassTable(name)
	local orig = cls and rawget(cls, "handleEvent")

	if orig then
		cls.handleEvent = function(self, ev, a, ...)
			local owner = self.coopOwner

			if owner and owner == context.screenPlayer() and not INPUT_EVENTS[ev] then
				local who = players.isCoopPlayer(a) and a or game.playerActor

				if who ~= owner and players.isCoopPlayer(who) then
					return
				end
			end

			return orig(self, ev, a, ...)
		end
	end
end

-- Stand back up: idle + weapon pose (what returnToNormal does after other actions), all layers on.
-- Each section goes off and on: death freed the legs' sprites (resetRender) while reset left the section
-- flagged "on", and drawing those anims crashes (actor_anim drawAnimation, nil spriteBatch). Showing a
-- section again re-picks its frames and sprites.
function players.standUp(p)
	context.run(p, CONTROLLER, function()
		p:updateSkillReferences()
		-- What closing the pause menu does: without it a revived player kept a stale aim/move state and
		-- walked slowly until the next pause.
		p:checkSprintState()
		p:resetMoveState()
		p:handleAimModeReturn()
		p:playStandAnimation()

		for _, section in ipairs(playerAvatar.SECTION_LIST) do
			p.avatar:setSectionState(section, false)
			p.avatar:setSectionState(section, true)
		end
	end)
end

-- Revive a dead co-op player from its own save data (alive, next to the survivor). playerActor.reset is
-- what "reset to last save" uses; health comes back full. P1 takes the primary back after a handover.
function players.revive(p, x, y)
	if not p or not p.dead then
		return
	end

	local data = context.run(p, CONTROLLER, p.save, p)

	if not data then
		return
	end

	data.dead = false
	data.x, data.y = x or p.x, y or p.y
	players.suspendCollision() -- the body comes back SPAWN_OFFSET from a teammate, inside its hitbox if it moved
	-- The save holds the current state, player_dead: loading it would put the "revived" player straight
	-- back into it (and player_dead.onEntered sets game.gameOver, which blocks dialogue and input).
	data.state = nil
	-- Same for the avatar: its save is the death pose (legs layer off, one-shot death animation).
	data.avatar = nil
	players.reviving = true
	context.run(p, CONTROLLER, p.reset, p, data)
	p.dead = false
	p.health = p.maxHealth or p.health

	if p.state and p.state.DEAD then
		p:setState(p:getStateObject(p.startState))
	end

	players.standUp(p)
	game.gameOver = false

	if p == P[1] and game.playerActor ~= p then
		local other = game.playerActor

		other:setCameraEnabled(false)
		p:setCameraEnabled(true)
		restoreSingletons(p, other)
		game.setPlayerActor(p)
		p:setupFogOfWarBuffer()
		-- The reset ran in a swap, so its HUD frame was created hidden (addHUDElement hides elements made for
		-- the other player) and HUD show was blocked: build a fresh one now that p is this screen's player.
		players.killHUD(p)
		COOP.log.guard("revived HUD", function()
			p:verifyHUD()
			p:verifyWeaponUI()
			p:verifyHUDVisibility()
		end)
	elseif p ~= game.playerActor then
		p:setCameraEnabled(false)
	end

	players.reviving = false

	if COOP.revive then
		COOP.revive.setBody(p, false)
	end

	COOP.ai.onPlayerAdded(p)
	COOP.log.info("P" .. tostring(p.coopSlot or 1) .. " revived")
end

-- Dead players come back next to a living one (cutscene starts, level end). Online each machine revives only its
-- own player (players own themselves); the copies follow that player's "hp".
function players.reviveAll()
	local alive = players.alive()[1]

	if not alive then
		return
	end

	for _, p in ipairs(COOP.net.session.ready() and { P[1] } or players.all()) do
		if p.dead then
			local x, y = players.freeSpot(p, alive.x, alive.y)

			COOP.log.guard("revive", players.revive, p, x, y)
		end
	end
end

-- A cutscene acts on game.playerActor (input off, reset, snaps): it has to be P1, alive. Starting one with a
-- teammate dead used to leave that player half dead after it ended; now the cutscene is the respawn point.
do
	local origStart = cutscene.start

	cutscene.start = function(self, ...)
		COOP.log.guard("cutscene revive", players.reviveAll)

		return origStart(self, ...)
	end
end

-- Death: the game only knows "the player died → game over". While another player is alive, a dying
-- player gets a quiet death; if that was the primary, the survivor becomes game.playerActor.
local origDie = playerActor._die

function playerActor._die(self, info)
	if self.dead or not players.isCoopPlayer(self) then
		return origDie(self, info)
	end

	local survivor = nearestAlive(self)
	local pvpG = COOP.native.G.PVP

	-- Before anything is dropped (bled out / no lives: deathDrop): what this player carries out if the level ends
	-- with it still down.
	if self == P[1] and not (pvpG and pvpG.match) and COOP.net.players then
		COOP.net.players.takeDownCarry(self)
	end

	-- PVP: never the game's own death (slow motion, "press R"); the mode respawns or restarts the round itself.
	if not survivor and not (pvpG and pvpG.match) then
		return origDie(self, info)
	end

	-- The game's _die drops what this screen's player was selecting / holding an interaction on (IV3 does it first
	-- thing); a quiet death skipped it, so a hold or door bash carried on into spectating.
	if self == P[1] and objectSelector.reset then
		COOP.log.guard("down selector reset", objectSelector.reset, objectSelector)
	end

	actor._die(self)
	-- playerActor._die zeroes these; without it pending regen keeps healing the corpse
	self.health = 0
	self.healthRegen = 0
	self.inputState = false
	self:removeTalkText()
	self:clearAimCone()
	self:setInputState(false)

	-- Real dead state for the corpse pose, minus what assumes the run is over: the camera grab
	-- (state instances are per actor) and the game.gameOver flag its onEntered sets.
	local deadState = self:getStateObject(self.state.deadStateID)

	deadState.handleCamera = function() end
	self:setState(deadState)
	game.gameOver = false

	-- The body offers "Revive" to the teammate (coop/revive.lua), unless that was the last life.
	if COOP.revive then
		COOP.revive.onDown(self)
		COOP.revive.setBody(self, true)
	end

	-- Vanilla never has a dead player in a running level, so goons kept the body as their enemy and stayed
	-- aggressive on it. Off their lists until revived (revive adds it back).
	COOP.ai.onPlayerRemoved(self)
	COOP.log.info("P" .. tostring(self.coopSlot or 1) .. " is down")

	-- This screen's own player: it stays game.playerActor (HUD, aim, prompts, keys stay its own); the camera, vision
	-- and sound follow a teammate instead (coop/spectate.lua). Handing game.playerActor to the teammate broke too
	-- much. What used to keep tracking the corpse is cleared here: hurt desaturation, slow motion, aim line.
	if self == P[1] and self == game.playerActor then
		self:purgeWeaponUI()
		COOP.log.guard("down: screen effects", function()
			playerActor.hurtEffectState:resetIntensity()
			playerActor.sloMo:disable()
			playerActor.aimLineRenderer:hide()
		end)
		COOP.log.info("spectating while down")
	end
end

-- Reset to last save resets game.playerActor in place from the checkpoint, which holds P1's state. After a
-- death handover the primary is a teammate, so hand it back to P1 first; afterwards the teammates respawn
-- next to P1 (they have no checkpoint of their own).
events:addFunctionReceiver(players, function()
	if P[1] and game.playerActor ~= P[1] then
		setPrimary(P[1])
	end
end, game.EVENTS.RESET_STARTED)

events:addFunctionReceiver(players, function()
	for slot = 2, COOP.MAX_PLAYERS do
		players.despawn(slot)
	end

	players.pendingSpawn = players.anyRemoteSource()
end, game.EVENTS.RESET_FINISHED)

-- Level lifecycle. PLAYER_SET also fires for our own death handover, so track the primary here.
events:addFunctionReceiver(players, function(_, p)
	local handover = players.isCoopPlayer(p) and P[1] and players.remotes()[1]

	players.primaryActor = p

	if handover then
		return
	end

	P[1] = p
	p.coopSlot = 1

	if players.anyRemoteSource() then
		players.pendingSpawn = true
	end
end, game.EVENTS.PLAYER_SET)

-- The game removes only its primary; remove whichever co-op player it didn't know about.
events:addFunctionReceiver(players, function()
	local removed = players.primaryActor

	for slot = COOP.MAX_PLAYERS, 1, -1 do
		local p = P[slot]

		if p and p ~= removed then
			context.run(p, CONTROLLER, function()
				p:setInputState(false)
				p:remove()
			end)
			events:removeDirectReceiver(p, playerActor.CATCHABLE_EVENTS)
			players.killHUD(p)
			COOP.ai.onPlayerRemoved(p)
		end

		P[slot] = nil
	end

	players.primaryActor = nil
	players.pendingSpawn = players.anyRemoteSource()
end, game.EVENTS.PLAYER_REMOVED)

-- Slo-mo is global timescale on this machine: one player using it desyncs the other screens. No mission
-- waits on it (USED_SLOMO is only the "never used slo-mo" achievements). Block the key and the auto
-- kill-trigger; if it still starts (save load), turn it off the same frame.
do
	local origAttempt = playerActor.attemptSloMo
	local origEnable = playerActor.sloMo.enable

	function playerActor.attemptSloMo(...)
		if COOP.net.session.ready() then
			return
		end

		return origAttempt(...)
	end

	function playerActor.sloMo.enable(self, ...)
		if COOP.net.session.ready() then
			return
		end

		return origEnable(self, ...)
	end

	-- Closing the weapon wheel / inventory blur resets time to this; for a dead player that is the 0.7 death slow
	-- motion, which nothing set back while spectating or after a PVP respawn.
	local origTarget = playerActor.getTargetTimescale

	function playerActor.getTargetTimescale(self, ...)
		if COOP.net.session.ready() then
			return 1
		end

		return origTarget(self, ...)
	end
end

table.insert(COOP.frameFns, function()
	if not COOP.net.session.ready() then
		return
	end

	local sm = playerActor.sloMo

	if sm and sm.active then
		sm:disable(true)
	end

	local p = P[1]

	if p and p.state and p.state.id == "player_using_inhaler" then
		p:returnToNormal()
	end
end)
