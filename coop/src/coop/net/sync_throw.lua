-- Thrown grenades and fire.
-- Throws: a throw was a replayed key press, so every screen threw its own copy, and the throw strength comes from
-- the mouse (throwable_object.scaleMouseThrowForce: camera:mousePosition()), i.e. the mouse of the screen the
-- copy was on. Copies landed somewhere else. Now the thrower's machine sends the real throw ("thr": class, spot,
-- velocity, fuse) and the spot it went off ("thrx"). Other screens drop their replayed copy and fly this one;
-- a fuse grenade gets THRX_WAIT extra fuse to wait for "thrx", an impact one (molotov) holds its burst until
-- "thrx", at most THRX_WAIT. Either way it goes off where it went off for the thrower.
-- Fire: spreading picks its next tile with math.random (fire_spreading: getPendingSpreadIndex,
-- _doLimitedSpread), so each screen's fire grew differently. Each fire now draws from its own generator, seeded
-- from its start tile: a fire that starts on the same spot spreads the same on every screen, with no messages.
-- Spreading already steps at a fixed 1/30 s (spreading_object.UPDATE_OVERRIDE) when the game runs at 30+ fps.
-- Where fire starts: every source ends in fire_spreading:startSpreading on a new root (molotov_thrown.resolveExplosion,
-- flare_projectile.createFire for flare gun hits and for the 2 incendiary shards of every frag grenade, shrapnel
-- _onHitBullet). Shard angles were math.random per screen, so a frag set fire on one screen only, or elsewhere; they
-- now come from the seed in "thrx" (Shrapnel, at the end), but fire stays host-decided in case worlds still differ.
-- So the host decides: its new roots go out at once (reliable "fire"), a joiner drops the roots its own copies start
-- and makes the host's through the same calls; the periodic "fire" snaps then add/remove a root's flames and end
-- roots the host no longer has.
local session = COOP.net.session
local P = COOP.players
local G = COOP.native.G

local THRX_WAIT = 0.6

local st = {
	seq = 0,
	copies = {}, -- tag -> the thrower's grenade, flown here
	owned = {}, -- tag -> this screen's grenade (sends thrp / thrx)
}
COOP.net.throw = st

local function online()
	return session.ready() and game.worldObject ~= nil
end

local function mine(p)
	return p == P[1] and p == game.playerActor and not COOP.context.inSwap() and online()
end

-- Throws ------------------------------------------------------------------------------------------------------------

local weaponClass = G.weapons.registeredByID.flashbang -- createThrownObject of frag, molotov, gas, noisemaker
local origCreate = weaponClass and weaponClass.createThrownObject

if origCreate then
	function weaponClass.createThrownObject(self, angle, ...)
		local owner = self.owner
		local o = origCreate(self, angle, ...)

		if not (o and online()) then
			return o
		end

		if mine(owner) then
			st.seq = st.seq + 1
			o.coopThr = session.myId() * 100000 + st.seq
			o.coopOwn = true
			st.owned[o.coopThr] = o

			local vx, vy = o.body:getLinearVelocity()

			session.send({ t = "thr", k = o.coopThr, c = o.class, x = o.x, y = o.y, vx = vx, vy = vy, f = o.fuseTime }, true)
		elseif P.api.isCoopPlayer(owner) then
			-- A teammate's replayed throw: theirs arrives as "thr". (Returned anyway: the noisemaker keeps it.)
			pcall(o.remove, o)
		end

		return o
	end
end

session.on("thr", function(msg)
	local r = P.api.actorFor(msg.n)

	if not r or r == P[1] or st.copies[msg.k] then
		return
	end

	COOP.log.guard("thrown copy", function()
		local o = G.objects.create(msg.c)

		o:setPos(msg.x, msg.y)
		o:setThrowPosition(msg.x, msg.y)

		if o.setFuseDelay and msg.f then
			o:setFuseDelay(msg.f + THRX_WAIT)
		end

		o:assignID()
		o:onPlacedIntoMap()
		--@iv2 start
		o:setDepth(25)
		o:setZ(190)
		o:setThrower(r)
		--@iv2 end
		--@iv3 start

		-- IV3: no setDepth on throwables (the copy errored here, so a teammate's grenade never showed up or went off
		-- on other screens); the game's own throw does performGenericThrowSetup (height, thrower, not landed).
		if o.performGenericThrowSetup then
			o:performGenericThrowSetup(r)
		else
			o:setDepth(25)
			o:setZ(190)
			o:setThrower(r)
		end

		--@iv3 end
		o:makePhysical()
		o:setUsePhysObjectAngle(false)
		-- thr carries linear velocity (after the thrower's applyForce), not a force. applyForce(vx,vy) made
		-- copies fly wrong and land elsewhere (2026-10-23).
		if o.body and not o.body:isDestroyed() then
			o.body:setLinearVelocity(msg.vx or 0, msg.vy or 0)
		end

		o.coopThr, o.coopWait, o.coopAt = msg.k, true, love.timer.getTime()
		st.copies[msg.k] = o
		st.lastCopy = o -- tests
	end)
end)

local function sendEnd(o, extra)
	if o.coopOwn and online() then
		local m = extra or {}

		m.t, m.k, m.x, m.y = "thrx", o.coopThr, o.x, o.y
		session.send(m, true)
		st.lastEnd = m -- tests
		st.owned[o.coopThr] = nil
	end
end

local grenade = G.objects.registeredByID.grenade_base
local origExplode = grenade and grenade._explode

if origExplode then
	-- A frag's 30 shards take their angles and speeds from math.random, so every screen threw different shards (and
	-- the 2 incendiary ones started fire elsewhere). The thrower picks a seed and sends it in "thrx"; createShrapnel
	-- (Shrapnel, below) draws from it. Grenades nobody sends (mines, a copy that never heard "thrx") seed from
	-- their spot, which is the same on every screen for a map mine.
	function grenade._explode(self, ...)
		if self.coopOwn and not self.coopSeed then
			self.coopSeed = G.math.random(1, 2147483646)
		end

		sendEnd(self, self.coopSeed and { s = self.coopSeed } or nil)

		local prev = st.boomSeed

		if self.coopSeed then
			st.boomSeed = self.coopSeed
		else
			local x, y = self:getCenter()

			st.boomSeed = math.abs(math.floor(x + 0.5) * 92821 + math.floor(y + 0.5) * 68917)
		end

		local res = { pcall(origExplode, self, ...) }

		st.boomSeed = prev

		if not res[1] then
			error(res[2], 0)
		end

		return unpack(res, 2)
	end
end

-- Flashbang updateExplosion does `flashDuration > 0`. That field is only set in initShadowBuffer (onExplode).
-- If the blast aborts before onExplode (e.g. the changeWalls nil crash) or a thr copy explodes without a valid
-- shadow buffer, the next frame compared nil and crashed (chunk 5096, map8, 2026-10-23).
local flashbang = G.objects.registeredByID.flashbang_thrown
local origFlashUpdate = flashbang and flashbang.updateExplosion

if origFlashUpdate then
	function flashbang.updateExplosion(self, dt)
		if self.flashDuration == nil then
			if self._isValid ~= false and self.initShadowBuffer then
				COOP.log.guard("flashbang late shadow", self.initShadowBuffer, self)
			end

			if self.flashDuration == nil then
				self.flashDuration = 0

				if self.remove then
					COOP.log.guard("flashbang no flash", self.remove, self)
				end

				return false
			end
		end

		return origFlashUpdate(self, dt)
	end
end

local molotov = G.objects.registeredByID.molotov_thrown
local origResolve = molotov and molotov.resolveExplosion

if origResolve then
	function molotov.resolveExplosion(self, ...)
		if self.exploded then
			return origResolve(self, ...)
		end

		if self.coopWait and not self.coopGo then
			self.coopHeld = self.coopHeld or love.timer.getTime()

			return
		end

		local n, p = self.collContactNormals, self.collContactPositions

		sendEnd(self, n and { nx = n[1], ny = n[2], px = p[1], py = p[2] } or nil)

		return origResolve(self, ...)
	end
end

local function place(o, x, y)
	o:setPos(x, y)

	if o.body and not o.body:isDestroyed() then
		o.body:setPosition(x, y)
		o.body:setLinearVelocity(0, 0)
	end
end

-- A grenade cooked too long only played its blast and hurt the holder (flashbang.onCookFailed): no blast damage, no
-- shrapnel, nobody else flashed. It now becomes a real grenade with a 0 s fuse in the holder's hand, made through
-- createThrownObject so "thr"/"thrx" carry it to the other screens. A teammate's copy cooks too (replayed aim key):
-- it only drops its throw, the real one arrives as "thr". The gas grenade has its own onCookFailed (real gas already).
local origCookFailed = weaponClass and weaponClass.onCookFailed

if origCookFailed then
	function weaponClass.onCookFailed(self, ...)
		local owner = self.owner
		local cls = owner and self.grenadeClass and G.objects.getClassData(self.grenadeClass)

		if not (cls and cls._explode) then
			return origCookFailed(self, ...)
		end

		self:clearThrowState()
		self:setCooking(false)
		owner:removeAmmo(self.ammoType, self.ammoOnThrow)

		if not (online() and P.api.isCoopPlayer(owner) and not mine(owner)) then
			self.fuseTimeOverride = 0

			local ok, o = pcall(self.createThrownObject, self, owner:getShootAngle())

			self.fuseTimeOverride = nil

			if ok and o then
				place(o, owner:getPos())
				o.fuseTime = 0
				COOP.log.guard("cooked grenade goes off", o._explode, o)
			else
				COOP.log.error("cooked grenade: " .. tostring(o))
			end
		end

		-- A real flashbang hurts nobody; keep the game's sting for holding one too long. A frag's own blast does it.
		if self.grenadeClass == "flashbang_thrown" and self.cookFailDamage then
			owner:takeDamage(self.cookFailDamage)
		end

		if not owner:isDead() then
			self:verifyWeaponState()
		end
	end
end

-- Dragon breath / flare gun: a flare that hits an NPC sets it burning, one that hits a player did nothing (solo it never
-- could). It now starts a fire at that player's feet: fire is host-decided (below), so only the host's hit counts.
local flare = G.objects.registeredByID.flare_projectile
local origFlareHit = flare and flare._onHitBullet

if origFlareHit then
	function flare._onHitBullet(self, hit, ...)
		if online() and P.api.isCoopPlayer(hit) and not hit.dead and self.createFire then
			COOP.log.guard("flare sets a player alight", self.createFire, self,
				{ x = hit.x, y = hit.y, xNormal = 0, yNormal = 0 }, self.firer)
		end

		return origFlareHit(self, hit, ...)
	end
end

-- In flight the worlds bounce differently; snap copies to the thrower's path a few times a second.
local THRP_RATE = 0.12

table.insert(COOP.frameFns, function()
	if not online() then
		return
	end

	local now = love.timer.getTime()

	for k, o in pairs(st.owned) do
		if o.exploded or (o.isValid and not o:isValid()) or not (o.body and not o.body:isDestroyed()) then
			st.owned[k] = nil
		elseif not o.coopThrpAt or now - o.coopThrpAt >= THRP_RATE then
			o.coopThrpAt = now

			local vx, vy = o.body:getLinearVelocity()

			session.send({ t = "thrp", k = k, x = o.x, y = o.y, vx = vx, vy = vy }, false)
		end
	end
end)

session.on("thrp", function(msg)
	local o = st.copies[msg.k]

	if not o or o.exploded or (o.isValid and not o:isValid()) then
		return
	end

	place(o, msg.x, msg.y)

	if o.body and not o.body:isDestroyed() then
		o.body:setLinearVelocity(msg.vx or 0, msg.vy or 0)
	end
end)

session.on("thrx", function(msg)
	local o = st.copies[msg.k]

	st.copies[msg.k] = nil

	if not o or o.exploded or (o.isValid and not o:isValid()) then
		return
	end

	COOP.log.guard("thrown copy goes off", function()
		place(o, msg.x, msg.y)

		if o.resolveExplosion and o.class == "molotov_thrown" then
			o.collContactNormals = msg.nx and { msg.nx, msg.ny } or nil
			o.collContactPositions = msg.px and { msg.px, msg.py } or nil
			o.coopGo = true
			o:resolveExplosion()
		else
			-- Now, not on its next update: in between, physics pushed it ~5 units off a wall it rested against, and
			-- its scorch on the floor then changed where a later fire could spread.
			o.fuseTime = 0
			o.coopSeed = msg.s
			o:_explode()
		end
	end)
end)

-- No "thrx" in time: a held molotov bursts where it is, and the table forgets old throws.
table.insert(COOP.frameFns, function()
	local now = love.timer.getTime()

	for k, o in pairs(st.copies) do
		if o.exploded or (o.isValid and not o:isValid()) or now - o.coopAt > 10 then
			st.copies[k] = nil
		elseif o.coopHeld and now - o.coopHeld > THRX_WAIT then
			st.copies[k] = nil
			o.coopGo = true
			COOP.log.guard("thrown copy, no end message", o.resolveExplosion, o)
		end
	end
end)

-- Fire --------------------------------------------------------------------------------------------------------------

-- Park-Miller: exact in doubles, the same sequence on every machine.
local function newRng(seed)
	local s = seed % 2147483646 + 1
	local floor = math.floor

	local function u()
		s = s * 16807 % 2147483647

		return (s - 1) / 2147483646
	end

	return {
		random = function(a, b)
			if not a then
				return u()
			end

			if not b then
				a, b = 1, a
			end

			return a + floor(u() * (b - a + 1))
		end,
		randomf = function(a, b)
			return a + u() * (b - a)
		end,
	}
end

st.newRng = newRng

local fire = G.objects.registeredByID.fire_spreading
local gm = G.math

if fire then
	local origStart = fire.startSpreading
	local sendFire -- below, with the snaps

	function fire.startSpreading(self, ...)
		local x, y = math.floor(self.x + 0.5), math.floor(self.y + 0.5)

		-- gas_spreading inherits this; only fire is host-decided.
		if self.root and self.class == "fire_spreading" and not self.coopNet and online() and not session.isHost() then
			COOP.log.guard("local fire dropped (host decides)", self.remove, self)

			return
		end

		self.coopRng = newRng(math.abs(x * 92821 + y * 68917))

		local r = { origStart(self, ...) }

		if self.root then
			self.coopFire = x * 100000 + y

			if self.class == "fire_spreading" and online() and session.isHost() and sendFire then
				sendFire(self, true)
			end
		end

		return unpack(r)
	end

	-- The spread choices only; damage, sounds and light keep the shared generator (those differ per screen anyway).
	local function seeded(name)
		local orig = fire[name]

		fire[name] = function(self, ...)
			local root = self.rootSpread or self
			local rng = root.coopRng

			if not rng then
				return orig(self, ...)
			end

			local r, rf = gm.random, gm.randomf

			gm.random, gm.randomf = rng.random, rng.randomf

			local res = { pcall(orig, self, ...) }

			gm.random, gm.randomf = r, rf

			if not res[1] then
				error(res[2], 0)
			end

			return unpack(res, 2)
		end
	end

	seeded("doSpread")
	seeded("_doLimitedSpread")

	-- A new flame's own setup (draw offset, prop animations: only when it's on screen) goes back to the shared
	-- generator. On the seeded one, a screen that saw the fire drew more numbers than one that didn't, and the
	-- next spread choices differed (2026-10-23: 37 vs 35 tiles after 15 steps, from identical tiles).
	local realR, realRF = gm.random, gm.randomf
	local origSpread = fire.spread

	function fire.spread(self, ...)
		local r, rf = gm.random, gm.randomf

		gm.random, gm.randomf = realR, realRF

		local res = { pcall(origSpread, self, ...) }

		gm.random, gm.randomf = r, rf

		if not res[1] then
			error(res[2], 0)
		end

		return unpack(res, 2)
	end

	-- Exact 1/30 s steps. The game passes max(frame dt, 1/30): a slow frame (making the fire is one) gave a longer
	-- step on one screen only, and tile burn, which decides where it can spread next, built up differently.
	-- Counted in real time, not the dt passed in: the 1/30 list (update_list.lua) runs every 2nd frame at 31-60 fps
	-- and passes 1/30 each time, so at 45 fps a fire burnt at 0.75x and at 60 fps at 1x. Two screens at different fps
	-- spread different amounts and one burnt out first (fire_sync 2026-10-26: 6 vs 11 cells, a root gone on one side).
	local STEP = fire.UPDATE_OVERRIDE or 1 / 30
	local origUpdate = fire.update

	function fire.update(self, dt, ...)
		if not (self.root and self.coopRng) then
			return origUpdate(self, dt, ...)
		end

		local now = love.timer.getTime()

		self.coopAcc = (self.coopAcc or 0) + (self.coopT and now - self.coopT or dt)
		self.coopT = now

		local steps = 0

		while self.coopAcc >= STEP - 1e-6 and steps < 4 do
			self.coopAcc = self.coopAcc - STEP
			steps = steps + 1

			if origUpdate(self, STEP, ...) == false then
				return false
			end
		end

		-- Not updated for a while (cutscene: disableLogic): carry on, don't catch up 4 steps a frame for minutes.
		self.coopAcc = math.min(self.coopAcc, STEP)

		return true
	end

	-- Seed + fixed step still diverge (doors open on one side, wet tiles, who saw the flame for draw RNG).
	-- Host sends every FIRE_RATE the tile indexes of each root's flames; joiners add/remove to match.
	local FIRE_RATE = 0.5
	local fireTimer = 0
	local applyingFire = false

	local function fireKey(o)
		return math.floor(o.x + 0.5) * 100000 + math.floor(o.y + 0.5)
	end

	local function cellIndex(o, grid)
		local x, y = o.x, o.y

		if o.getCenter then
			x, y = o:getCenter()
		end

		return grid:worldToIndex(x, y)
	end

	-- Reliable once when the root starts (a joiner makes it from this), then unreliable snaps.
	function sendFire(o, reliable)
		local grid = o.grid
		local cells, seen = {}, {}

		local function add(flame)
			local idx = cellIndex(flame, grid)

			if idx and not seen[idx] then
				seen[idx] = true
				cells[#cells + 1] = idx
			end
		end

		add(o)

		for i = 1, #o.spreadList do
			add(o.spreadList[i])
		end

		session.send({
			t = "fire",
			k = o.coopFire or fireKey(o),
			x = o.x,
			y = o.y,
			c = cells,
			life = o.life,
			rem = o.spreadRemaining,
			ss = o.slowSpreadAmount,
			a = COOP.net.own.ref(o.attacker),
		}, reliable)
	end

	table.insert(COOP.frameFns, function(dt)
		if not (online() and session.isHost()) or applyingFire then
			return
		end

		fireTimer = fireTimer - (dt or 0)

		if fireTimer > 0 then
			return
		end

		fireTimer = FIRE_RATE

		local w = game.worldObject

		if not w then
			return
		end

		for _, o in ipairs(w.objects or {}) do
			if o.class == "fire_spreading" and o.root and o.spreadList and o.grid and o._isValid ~= false then
				sendFire(o, false)
			end
		end
	end)

	-- The host's root on a joiner, through the calls flare_projectile.createFire makes (the start spot is already
	-- picked: no getSpreadStartPos). The seed comes from the spot, so it spreads like the host's.
	local function spawnFire(msg)
		local o = G.objects.create("fire_spreading")

		o:makeRoot()
		o:setAttacker(COOP.net.own.deref(msg.a))
		o:setPos(msg.x, msg.y)
		o:assignID()
		o:onSpread(o)
		o:onPlacedIntoMap()
		o:setSpreadValues(msg.rem, msg.ss)
		o.coopNet = true
		o:startSpreading()
		o.coopFire = msg.k
		st.lastFire = o -- tests

		return o
	end

	local function removeFire(root)
		local list = {}

		for i = 1, #(root.spreadList or {}) do
			list[i] = root.spreadList[i]
		end

		for _, f in ipairs(list) do
			pcall(f.remove, f)
		end

		root:remove()
	end

	-- A root the host stopped sending is gone there (snaps run every FIRE_RATE while it exists, hibernating too).
	local FIRE_GONE = 5
	local goneTimer = 0

	table.insert(COOP.frameFns, function(dt)
		if not online() or session.isHost() then
			return
		end

		goneTimer = goneTimer - (dt or 0)

		if goneTimer > 0 then
			return
		end

		goneTimer = 1

		local now = love.timer.getTime()

		for _, o in ipairs(game.worldObject.objects or {}) do
			if o.class == "fire_spreading" and o.root and o._isValid ~= false then
				o.coopSeen = o.coopSeen or now

				if now - o.coopSeen > FIRE_GONE then
					o.coopSeen = now -- tried once; a failed remove doesn't retry every second
					COOP.log.guard("fire gone on host", removeFire, o)
				end
			end
		end
	end)

	session.on("fire", function(msg)
		if session.isHost() or applyingFire or not online() then
			return
		end

		local w = game.worldObject
		local grid = w and w.getFloorTileGrid and w:getFloorTileGrid()

		if not grid then
			return
		end

		local root

		for _, o in ipairs(w.objects or {}) do
			-- Not a dropped local root on the same spot, still in the list until the world culls it.
			if o.class == "fire_spreading" and o.root and o._isValid ~= false and (o.coopFire == msg.k or fireKey(o) == msg.k) then
				root = o

				break
			end
		end

		if not root then
			-- Its start message, or a snap of a fire this screen never got (joined mid-fire, start lost).
			applyingFire = true
			root = COOP.log.guard("fire start", spawnFire, msg)
			applyingFire = false

			if not root then
				return
			end
		end

		root.coopFire = msg.k
		root.coopSeen = love.timer.getTime()

		local want = {}

		for _, idx in ipairs(msg.c or {}) do
			want[idx] = true
		end

		local have = {}

		have[cellIndex(root, grid)] = root

		for i = 1, #(root.spreadList or {}) do
			local f = root.spreadList[i]

			have[cellIndex(f, grid)] = f
		end

		-- Only a cell that was off in the last snap too. A snap catches the host a frame before or after a spread; fixing
		-- that put the flame at the end of the pending list instead of where its own spread would, and the seeded
		-- picks (_doLimitedSpread) drifted from then on.
		local last, off = root.coopOff or {}, {}

		for idx in pairs(have) do
			if not want[idx] then
				off[idx] = true
			end
		end

		for idx in pairs(want) do
			if not have[idx] then
				off[idx] = true
			end
		end

		root.coopOff = off
		applyingFire = true

		COOP.log.guard("fire snap", function()
			for idx, flame in pairs(have) do
				if not want[idx] and last[idx] and flame ~= root and flame.remove then
					flame:remove()
				end
			end

			local hw = (root.width or 24) * 0.5
			local hh = (root.height or 24) * 0.5
			-- Flames sit at the root's center + 16 px steps (spreadDirs), not on tile corners: a flame added at its
			-- tile's corner spread to other tiles than the host's.
			local cx, cy = root:getCenter()
			local rx, ry = grid:indexToWorld(cellIndex(root, grid))

			for idx in pairs(want) do
				if not have[idx] and last[idx] then
					local wx, wy = grid:indexToWorld(idx)
					local child = root:spread(root, cx + wx - rx - hw, cy + wy - ry - hh)

					if child and root.addPendingSpread then
						root:addPendingSpread(child)
					end
				end
			end

			if msg.life and root.life and msg.life < root.life then
				root.life = msg.life
			end

			if msg.rem and root.spreadRemaining and msg.rem < root.spreadRemaining then
				root.spreadRemaining = msg.rem
			end
		end)

		applyingFire = false
	end)
end

-- Shrapnel ----------------------------------------------------------------------------------------------------------

-- Only the shard loop draws from the seed (grenade._explode sets st.boomSeed): the blast before it damages actors, and
-- blood or ragdolls there draw a different count on each screen. Same seed, same 30 angles, speeds and heights; the
-- incendiary ones are fixed by index (shards 7 and 19).
local origShrapnel = game.createShrapnel

if origShrapnel then
	function game.createShrapnel(...)
		local seed = st.boomSeed

		if not seed then
			return origShrapnel(...)
		end

		local rng = newRng(seed)
		local r, rf, prev = gm.random, gm.randomf, st.shardReal

		st.shardReal = { r, rf }
		gm.random, gm.randomf = rng.random, rng.randomf

		local res = { pcall(origShrapnel, ...) }

		gm.random, gm.randomf = r, rf
		st.shardReal = prev

		if not res[1] then
			error(res[2], 0)
		end

		return unpack(res, 2)
	end
end

-- createShrapnel moves each shard one frame (shard:update) inside the loop. A shard that hits something then (impact
-- particles, a fire) draws numbers, and frame length differs per screen; on the seed that shifted every later shard.
local shrapnel = G.objects.registeredByID.shrapnel
local origShardUpdate = shrapnel and shrapnel.update

if origShardUpdate then
	function shrapnel.update(self, ...)
		local real = st.shardReal

		if not real then
			return origShardUpdate(self, ...)
		end

		local r, rf = gm.random, gm.randomf

		gm.random, gm.randomf = real[1], real[2]
		st.shardReal = nil

		local res = { pcall(origShardUpdate, self, ...) }

		gm.random, gm.randomf = r, rf
		st.shardReal = real

		if not res[1] then
			error(res[2], 0)
		end

		return unpack(res, 2)
	end
end
