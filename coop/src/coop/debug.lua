-- Test helpers for automated verification. Off unless COOP.DEBUG is set in main.lua.
-- F7: P2 to nearest interactable. F11: move both players next to the nearest living hostile NPC (to test enemy targeting / death).
-- F6: kill P1 (tests the death handover to P2).

local debug = {
	TELEPORT_DISTANCE = 90,
}
COOP.debug = debug

local function nearestEnemy(p)
	local best, bestDist

	for _, npc in ipairs(game.worldObject:getNPCs()) do
		if npc.ENEMY and not npc:isDead() and not npc.unconscious and npc.passesEnemyFilter and npc:passesEnemyFilter(p) then
			local dx, dy = npc.x - p.x, npc.y - p.y
			local d = dx * dx + dy * dy

			if not bestDist or d < bestDist then
				best, bestDist = npc, d
			end
		end
	end

	return best
end

function debug.teleportToEnemy()
	local list = COOP.players.api.alive()

	if not list[1] then
		return
	end

	local npc = nearestEnemy(list[1])

	if not npc then
		COOP.log.info("debug: no enemy found")

		return
	end

	-- Living players on the enemy's line of sight: the highest slot closest, the others further back.
	local a = npc.viewAngleRad or 0
	local fx, fy = math.cos(a), math.sin(a)

	for i, p in ipairs(list) do
		local d = debug.TELEPORT_DISTANCE * (#list - i + 1)

		p:setPos(p:adjustSpawnPosition(npc.x + fx * d, npc.y + fy * d))
	end

	COOP.log.info(string.format("debug: teleported near %s at %d,%d", tostring(npc.class), npc.x, npc.y))
end

-- F7: put P2 next to the nearest interactable object, facing it (tests P2 interaction).
function debug.teleportToInteractable()
	local p = COOP.players[2]

	if not p or p.dead or not objectSelector.quadtree then
		return
	end

	local r = 1500
	local best, bestDist, bx, by

	for _, o in ipairs(objectSelector.quadtree:query(p.x - r, p.y - r, r * 2, r * 2)) do
		if o:isValid() and o:getCanInteract() then
			local ox, oy = o:getObjectQueryPos(p)
			local d = (ox - p.x) ^ 2 + (oy - p.y) ^ 2

			if not bestDist or d < bestDist then
				best, bestDist, bx, by = o, d, ox, oy
			end
		end
	end

	if not best then
		COOP.log.info("debug: no interactable found")

		return
	end

	p:setPos(p:adjustSpawnPosition(bx - 24, by))
	p:setTargetViewAngle(math.atan2(by - p.y, bx - p.x))
	COOP.log.info(string.format("debug: P2 next to %s at %d,%d", tostring(best.class or best), bx, by))
end

-- Put this side's own player next to the nearest interactable whose class matches `pattern`, facing it.
-- Writes "class x y" (or "none") to goto_<pid>.txt for the test runner.
function debug.goTo(pattern)
	local p = COOP.players[1]
	local best, bestDist, bx, by

	for _, o in ipairs(game.worldObject.objects) do
		if tostring(o.class):find(pattern) and o.isValid and o:isValid() then
			local ox, oy = o:getObjectQueryPos(p)
			local d = (ox - p.x) ^ 2 + (oy - p.y) ^ 2

			if not bestDist or d < bestDist then
				best, bestDist, bx, by = o, d, ox, oy
			end
		end
	end

	local out = "none"

	if best then
		p:setPos(p:adjustSpawnPosition(bx - 20, by))
		p:setTargetViewAngle(math.atan2(by - p.y, bx - p.x))
		p:snapLookAngle()
		out = string.format("%s %d %d", tostring(best.class), bx, by)
	end

	pcall(COOP.native.G.love.filesystem.write, "goto_" .. COOP.agent.pid .. ".txt", out)
end

function debug.killPrimary()
	local p = game.playerActor

	if p and not p.dead then
		p:_die({})
	end
end

-- Automated scenario tests (mp_scenarios.py drives these through the agent bridge) -----------------------

-- A key press through the game's real input pipeline, as if typed.
function debug.press(key)
	local G = COOP.native.G

	G.love.keypressed(key, key, false)
	G.love.keyreleased(key, key)
end
--@iv3 start

-- Keys held down through the same pipeline (movement and sprint are press/release driven: the press sets the
-- move state, the release clears it): debug.hold({ "a", "lshift" }, 1.5). Released after `secs` (real time), or
-- at once by debug.hold() with no keys. A new hold first releases what the last one still holds.
local held = {}

function debug.hold(keys, secs)
	local G = COOP.native.G

	for k in pairs(held) do
		G.love.keyreleased(k, k)
		held[k] = nil
	end

	if not keys then
		return
	end

	local untilT = love.timer.getTime() + (secs or 1)

	for _, k in ipairs(keys) do
		held[k] = untilT
		G.love.keypressed(k, k, false)
	end
end

-- Ground truth for sync videos (test builds, two games on one PC): the owner writes where it really is every frame
-- (debug.truthWrite = true, file truth.txt in the shared save folder) and the other game draws a green ring there over
-- its copy (debug.truthShow = true). No network in between: what a ping of 0 would show.
function debug.drawTruth()
	if not debug.truthShow then
		return
	end

	local G = COOP.native.G
	local src = G.love.filesystem.read("truth.txt")
	-- the owner may be mid-write (a cut line): skip that frame
	local x, y -- not "src and src:match(...)": an and-expression keeps only the first of match's two values

	if src then
		x, y = src:match("^(%-?[%d.]+) (%-?[%d.]+)$")
	end

	x, y = tonumber(x), tonumber(y)

	-- read mid-write (empty or cut): keep the last good one, or the ring flickers away most frames
	if x and y then
		debug.truthLast = { x, y }
	elseif debug.truthLast then
		x, y = debug.truthLast[1], debug.truthLast[2]
	else
		return
	end

	local sx, sy = (x - camera.x) * camera.scaleX, (y - camera.y) * camera.scaleY -- as pointer.lua
	local r = math.max(10, math.floor(9 * (camera.scaleX or 1)))

	love.graphics.setLineWidth(3)
	love.graphics.setColorRaw(0.2, 1, 0.3, 0.95)
	love.graphics.circle("line", sx, sy, r)
	love.graphics.setColorRaw(0.2, 1, 0.3, 0.5)
	love.graphics.circle("fill", sx, sy, 3)
end

table.insert(COOP.frameFns, function()
	if debug.truthWrite and COOP.players[1] then
		COOP.native.G.love.filesystem.write("truth.txt", string.format("%.2f %.2f", COOP.players[1].x, COOP.players[1].y))
	end
end)

table.insert(COOP.frameFns, function()
	local now = love.timer.getTime()

	for k, t in pairs(held) do
		if now >= t then
			held[k] = nil
			COOP.native.G.love.keyreleased(k, k)
		end
	end
end)
--@iv3 end

-- Aim without the real mouse (no window focus or input takeover): while set, this screen's player looks at the
-- point or object instead of the cursor. Looking and aiming (aim line, shots) both read camera:mousePosition; this
-- answers with the target, so a moving object stays aimed at. aimAt() with no arguments hands back to the mouse.
-- Firing: COOP.players[1]:handleAimKey() then handleFireKey() (mp_scenarios.s_friendly_fire).
function debug.aimAt(x, y)
	debug.aimAtObject(x and { x = x, y = y } or nil)
end

function debug.aimAtObject(obj)
	local p = COOP.players[1]

	debug.aim = obj

	if obj and p then
		p:setLookDelta(obj.x - p.x, obj.y - p.y)
		p:snapLookAngle()
	end
end

local origMousePosition = camera.mousePosition

function camera.mousePosition(self, floored, ...)
	local t = debug.aim

	if t then
		return floored and math.floor(t.x) or t.x, floored and math.floor(t.y) or t.y
	end

	return origMousePosition(self, floored, ...)
end

local function pstate(p)
	if not p then
		return "-"
	end

	return string.format("%s/%s/%s/hp%s/%s/@%d,%d", p.dead and "dead" or "alive", tostring(p.state and p.state.id),
		p.inputEnabled and "in" or "noin", tostring(p.health and math.floor(p.health)), tostring(p.maxHealth and math.floor(p.maxHealth)),
		p.x or 0, p.y or 0)
end

-- Every object's runtime state (the game's own saveRuntime), scalar fields only, one line per object, to
-- objdump_<pid>.txt: diffing host and client shows which objects drift apart.
function debug.dumpObjects()
	local lines = {}

	for _, o in ipairs(game.worldObject.objects) do
		local id = o.getID and o:getID()

		if id and o.saveRuntime then
			local ok, data = pcall(o.saveRuntime, o)

			if ok and type(data) == "table" then
				local keys = {}

				for k, v in pairs(data) do
					local t = type(v)

					if t == "number" then
						keys[#keys + 1] = k .. "=" .. string.format("%.1f", v)
					elseif t == "boolean" or t == "string" then
						keys[#keys + 1] = k .. "=" .. tostring(v)
					end
				end

				table.sort(keys)
				lines[#lines + 1] = tostring(o.class) .. " " .. id .. " " .. table.concat(keys, " ")
			end
		end
	end

	table.sort(lines)
	pcall(COOP.native.G.love.filesystem.write, "objdump_" .. COOP.agent.pid .. ".txt", table.concat(lines, "\n"))
end

-- World loads finished on this instance (the test runner waits for a fresh one after a reload).
debug.loads = 0

events:addFunctionReceiver(debug, function()
	debug.loads = debug.loads + 1
end, game.EVENTS.FINISHED_LOAD)

-- A fresh map (new level, restart) ends in MAP_LOADED instead. Own receiver key (one per key and event).
events:addFunctionReceiver({}, function()
	debug.loads = debug.loads + 1
end, game.EVENTS.MAP_LOADED)

-- Shared UI game states that are open on this screen (weapon/ammo menus, hold states, overlays).
function debug.activeUI()
	local G = COOP.native.G
	local names = { weaponsel = "game/player/player_weapon_selection_fade_out_state", ammosel = "game/player/player_ammo_selection_state",
		drop = "game/player/drop_weapon_state", reload = "game/player/reload_weapon_state", nvg = "game/player/use_nvg_state",
		hurt = "game/player/player_hurt_effect_state", flash = "game/player/player_flashbanged_effect" }
	local on = {}

	for short, mod in pairs(names) do
		local ok, st = pcall(G.require, mod)

		if ok and type(st) == "table" and st.isActive and st:isActive() then
			on[#on + 1] = short
		end
	end

	table.sort(on)

	return #on > 0 and table.concat(on, ",") or "none"
end

-- Weapon in hand per slot: P1id:ammo|P2id:ammo
function debug.weapons()
	local out = {}

	for slot = 1, 2 do
		local p, s = COOP.players[slot], "-"

		if p then
			s = p.weapon and (tostring(p.weapon:getID()) .. ":" .. tostring(p.weapon.getAmmoType and p.weapon:getAmmoType())) or "none"
			s = s .. ":n" .. #p.weapons
		end

		out[slot] = s
	end

	return table.concat(out, "|")
end

-- One line of facts for assertions: PROBE key=value ...
function debug.probe(tag)
	local G = COOP.native.G
	local s = COOP.net.session
	local cs = G.cutscene and G.cutscene.state and G.cutscene.state.cutscene
	local p = game.playerActor
	local fields = {
		"tag=" .. tostring(tag),
		"role=" .. tostring(s.role) .. ":" .. tostring(s.state),
		"inlevel=" .. tostring(game.worldObject ~= nil),
		"cs=" .. tostring(cs and cs.configID or "none"),
		"dlg=" .. tostring(G.dialogueHandler and G.dialogueHandler:isActive() or false),
		"primary=" .. tostring(p and (p.coopSlot or "?")),
		"P1=" .. pstate(COOP.players[1]),
		"P2=" .. pstate(COOP.players[2]),
		"P3=" .. pstate(COOP.players[3]),
		"P4=" .. pstate(COOP.players[4]),
		"over=" .. tostring(G.game.gameOver),
		"resetting=" .. tostring(game.worldObject and game.worldObject.isResetting or false),
		"saving=" .. tostring(G.game.savingGame),
		"finished=" .. tostring(game.worldObject and game.worldObject:getLevelFinished() or false),
		"banner=" .. tostring(COOP.banner and COOP.banner:gsub("%s", "_") or "none"),
		"cam=" .. string.format("%d,%d", camera.x or 0, camera.y or 0),
		"ui=" .. debug.activeUI(),
		"loads=" .. debug.loads,
		"wep=" .. debug.weapons(),
		"menu=" ..tostring(G.mainMenu:getIngameMenuCreated() and true or false),
		"reviving=" .. tostring(next(COOP.revive.active) ~= nil or COOP.revive.reviving == true),
		"errs=" .. COOP.log.errors,
	}

	-- P1-P4 always (the harness reads them); higher slots only while someone is in them.
	for slot = 5, COOP.MAX_PLAYERS do
		if COOP.players[slot] then
			fields[#fields + 1] = "P" .. slot .. "=" .. pstate(COOP.players[slot])
		end
	end

	local line = "PROBE " .. table.concat(fields, " ")

	if COOP.agent and COOP.agent.pid then
		pcall(G.love.filesystem.write, "probe_" .. COOP.agent.pid .. ".txt", line)
	end
end

-- One step through a cutscene as a player would: answer the dialogue with 1, or confirm the loadout menu.
function debug.advanceCutscene()
	local G = COOP.native.G
	local lsm = G.loadoutSelectionMenu
	local cs = G.cutscene.state.cutscene

	-- What holding Escape does; it stops at parts that can't be skipped (loadout menu), handled below.
	if cs and not cs.finished and not cs.skipping and cs.currentPart and cs.currentPart:getCanSkip() and not cs:getSkipped() then
		cs:skip()
	elseif lsm and lsm.loadoutFrame and lsm.loadoutFrame.kill then
		lsm.loadoutFrame:kill()
	elseif G.dialogueHandler and G.dialogueHandler:isActive() then
		-- 1 picks the answer, space continues the text (what a player mashes through dialogue).
		debug.press("1")
		debug.press("space")
	end
end
