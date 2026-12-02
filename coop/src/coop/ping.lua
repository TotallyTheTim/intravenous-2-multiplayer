-- Pings (online only). The ping key (middle mouse; on a pad d-pad up while there is nothing to cycle through)
-- marks the world spot under the cursor on every player's screen for SHOW seconds, in the pinger's roster colour,
-- with an arrow at the screen edge while it's off screen. On an NPC the ping sticks to it (follows it) and says
-- what it is; on a door it says "door". Off during a PVP match: PVP has no teams, so every ping would go to enemies.
--   ping (reliable, relayed): { x, y, e = entity ref (own.ref) or nil, k = KINDS key or nil }

local ping = {
	COMMAND = "coop_ping",
	SHOW = 5, -- s a ping stays up (fades over its last second)
	MAX = 3, -- pings per player...
	WINDOW = 4, -- ...in this many seconds; the rest are dropped, by the sender and by every receiver
	SNAP = 40, -- world units: an NPC or door this close to the cursor gets the ping
	SIZE = 9, -- marker half-size, world units (a player is 38 wide)
	MARGIN = 28, -- screen pixels: off-screen arrows sit this far inside the edge
	SOUND = "ui_tip_onscreen", -- the game's on-screen tip blip
	list = {}, -- { n, x, y, ent, kind, at }
}
COOP.ping = ping

local session = COOP.net.session
local G = COOP.native.G

local KINDS = { enemy = "enemy", civilian = "civilian", body = "body", door = "door" }
local recent = {} -- n -> times of that player's last pings

local function pvpMatch()
	return G.PVP and G.PVP.match
end

local function allowed(n, now)
	local r = recent[n] or {}

	while r[1] and now - r[1] > ping.WINDOW do
		table.remove(r, 1)
	end

	recent[n] = r

	if #r >= ping.MAX then
		return false
	end

	r[#r + 1] = now

	return true
end

local function center(e)
	if e.getCenter then
		return e:getCenter()
	end

	return e.x, e.y
end

local function kindOf(e)
	if e.dead or (e.isDead and e:isDead()) then
		return "body"
	end

	return e.ENEMY and "enemy" or "civilian"
end

-- The NPC (followed) or door (tag only: the spot stays where the cursor was) nearest the cursor within SNAP.
local function snap(x, y)
	local kinds = COOP.net.own and COOP.net.own.kinds or {}
	local best, bestD, bestKind = nil, ping.SNAP ^ 2, nil

	for _, name in ipairs({ "npc", "door" }) do
		local kind = kinds[name]
		local ok, list = pcall(kind and kind.list or function() return {} end)

		for _, e in ipairs(ok and list or {}) do
			local ex, ey = center(e)
			local d = ex and (ex - x) ^ 2 + (ey - y) ^ 2

			if d and d < bestD then
				best, bestD, bestKind = e, d, name
			end
		end
	end

	if bestKind == "npc" then
		return best, kindOf(best)
	elseif bestKind == "door" then
		return nil, "door"
	end
end

local function add(n, x, y, ent, kind)
	-- one ping per player on screen: a new one replaces the last
	for i = #ping.list, 1, -1 do
		if ping.list[i].n == n then
			table.remove(ping.list, i)
		end
	end

	ping.list[#ping.list + 1] = { n = n, x = x, y = y, ent = ent, kind = kind, at = love.timer.getTime() }
	pcall(function()
		G.sound:play(ping.SOUND)
	end)
end

-- Ping the world point x, y as this player (the key does this at the cursor). Returns whether it went out.
function ping.place(x, y)
	if not (session.role and game.worldObject) or pvpMatch() or not (x and y) then
		return false
	end

	local me = session.myId()

	if not allowed(me, love.timer.getTime()) then
		return false
	end

	local ent, kind = snap(x, y)

	add(me, x, y, ent, kind)
	session.send({ t = "ping", x = x, y = y, e = ent and COOP.net.own.ref(ent) or nil, k = kind }, true)

	return true
end

function ping.press()
	if not (session.role and game.worldObject) or pvpMatch() then
		return false
	end

	return ping.place(camera:mousePosition())
end

session.on("ping", function(msg)
	local n, x, y = tonumber(msg.n), tonumber(msg.x), tonumber(msg.y)

	-- x == x: not NaN
	if not (n and x and y and x == x and y == y and game.worldObject) or n == session.myId() or pvpMatch()
		or not allowed(n, love.timer.getTime()) then
		return
	end

	local ent = msg.e and COOP.net.own.deref(msg.e) or nil

	add(n, x, y, type(ent) == "table" and ent or nil, KINDS[msg.k])
end)

local function clear()
	ping.list, recent = {}, {}
end

session.onState(function(state)
	if state == "offline" then
		clear()
	end
end)

events:addFunctionReceiver({}, clear, game.EVENTS.MAP_LOADED)
events:addFunctionReceiver({}, clear, game.EVENTS.RESET_STARTED)

-- Test bridge (ping_test.py): "n,x,y,kind;..." with whole-number positions (followed entities: where it is now).
function ping.debugList()
	local out = {}

	for _, p in ipairs(ping.list) do
		out[#out + 1] = string.format("%d,%d,%d,%s", p.n, math.floor(p.x + 0.5), math.floor(p.y + 0.5), tostring(p.kind))
	end

	return table.concat(out, ";")
end

-- Input ----------------------------------------------------------------------------------------------------------

-- Bindings load before mods, so a fresh command gets its default here (unless middle mouse already does something).
keyBinding.DEFAULT_KEYS[ping.COMMAND] = keyBinding.MOUSE_KEYS.MIDDLE
keyBinding:addCommandName(ping.COMMAND, COOP.T("Ping (co-op)"))

if not keyBinding:getCommandKey(ping.COMMAND, true) and not keyBinding.assignedKeys[keyBinding.MOUSE_KEYS.MIDDLE] then
	keyBinding:attemptBind(keyBinding.MOUSE_KEYS.MIDDLE, ping.COMMAND)
end

keyBinding:assignCallbackToCommand(ping.COMMAND, function()
	COOP.log.guard("ping", ping.press)

	return true
end)

-- The slow-mo key (X by default, rebindable as "Slo-mo") pings too while online: slo-mo is blocked in a session
-- (players.lua), so the key is free there. Offline it stays slo-mo.
do
	local cmd = keyBinding.COMMANDS.SLOMO
	local orig = keyBinding.commandNameCallback[cmd]

	keyBinding:assignCallbackToCommand(cmd, function(...)
		if COOP.net.session.ready() then
			COOP.log.guard("ping", ping.press)

			return true
		end

		return orig and orig(...) or true
	end)
end

-- Every pad button has a vanilla action. D-pad up only cycles the interaction options while one is shown (that
-- still wins); otherwise it did nothing, so it pings.
do
	local orig = joystickHandler.actions.dpup

	joystickHandler.actions.dpup = function(...)
		if orig and orig(...) then
			return true
		end

		return ping.press() or nil
	end
end

-- Drawing (screen space, from render.onFrameFinished in coop/log.lua) ----------------------------------------------

local function rgb(hex)
	local r, g, b = tostring(hex):match("^#(%x%x)(%x%x)(%x%x)$")

	if not r then
		return 1, 1, 1
	end

	return tonumber(r, 16) / 255, tonumber(g, 16) / 255, tonumber(b, 16) / 255
end

local function hidden()
	return not game.worldObject or G.cutscene.state:getCutscene() or G.loadingScreen:isActive()
		or G.mainMenu:getIngameMenuCreated() or G.mainMenu.active
end

local function label(p, x, y, a, r, gg, b)
	local layout = COOP.layout
	local k = layout.small()
	local text = session.playerName(p.n)

	if p.kind then
		text = text .. ": " .. COOP.T(p.kind)
	end

	local t = layout.textOf(text)

	layout.text(text, x - t:getWidth() * k / 2, y - t:getHeight() * k, k, { r, gg, b }, a)
end

-- A diamond in the player's colour over a dark rim (reads on light and dark floors), a ring that shrinks onto it
-- for the first half second.
local function marker(x, y, s, age, a, r, gg, b)
	local g = love.graphics
	local lw = math.max(1, s / 4)

	g.setLineWidth(lw + 2)
	g.setColorRaw(0, 0, 0, 0.7 * a)
	g.polygon("line", x, y - s, x + s, y, x, y + s, x - s, y)
	g.setLineWidth(lw)
	g.setColorRaw(r, gg, b, a)
	g.polygon("line", x, y - s, x + s, y, x, y + s, x - s, y)
	g.circle("fill", x, y, lw)

	if age < 0.5 then
		g.setColorRaw(r, gg, b, a * (1 - age * 2))
		g.circle("line", x, y, s * (1.2 + 4 * (0.5 - age)))
	end
end

-- Off screen: a triangle at the edge pointing at the spot, the name inside it.
local function edgeArrow(p, sx, sy, w, h, s, a, r, gg, b)
	local g = love.graphics
	local cx, cy = w / 2, h / 2
	local dx, dy = sx - cx, sy - cy
	local m = ping.MARGIN
	local t = math.min(dx ~= 0 and (cx - m) / math.abs(dx) or math.huge, dy ~= 0 and (cy - m) / math.abs(dy) or math.huge)
	local x, y = cx + dx * t, cy + dy * t
	local ang = math.atan2(dy, dx)
	local c, sn = math.cos(ang), math.sin(ang)
	local L, W = s * 1.6, s

	local tipX, tipY = x + c * L * 0.5, y + sn * L * 0.5
	local bx, by = x - c * L * 0.5, y - sn * L * 0.5
	local pts = { tipX, tipY, bx - sn * W, by + c * W, bx + sn * W, by - c * W }

	g.setColorRaw(0, 0, 0, 0.7 * a)
	g.setLineWidth(math.max(1, s / 4) + 2)
	g.polygon("line", pts)
	g.setColorRaw(r, gg, b, a)
	g.polygon("fill", pts)
	-- the name on the inner side of the arrow, so it stays on screen
	label(p, x - c * L * 1.5, y - sn * L * 1.5 + s, a, r, gg, b)
end

function ping.draw()
	if #ping.list == 0 or hidden() then
		return
	end

	local g = love.graphics
	local w, h = g.getDimensions()
	local k = camera.scaleX or 1
	local s = ping.SIZE * k
	local now = love.timer.getTime()

	for i = #ping.list, 1, -1 do
		local p = ping.list[i]
		local age = now - p.at

		if age >= ping.SHOW then
			table.remove(ping.list, i)
		else
			local e = p.ent

			if e then
				local ok, ex, ey = pcall(center, e)

				if ok and ex and ey then
					p.x, p.y = ex, ey -- gone later: stays where it was last seen
				end
			end

			local a = math.min(1, ping.SHOW - age)
			local r, gg, b = rgb(session.playerColor(p.n))
			local sx, sy = (p.x - camera.x) * camera.scaleX, (p.y - camera.y) * camera.scaleY

			if sx > ping.MARGIN and sx < w - ping.MARGIN and sy > ping.MARGIN and sy < h - ping.MARGIN then
				marker(sx, sy, s, age, a, r, gg, b)
				label(p, sx, sy - s * 1.6, a, r, gg, b)
			else
				edgeArrow(p, sx, sy, w, h, math.max(6, s), a, r, gg, b)
			end
		end
	end
end

return ping
