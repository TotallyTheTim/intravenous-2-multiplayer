-- Input sources for non-primary players. Every source boils down to a "pad state" (LÖVE gamepad axis and
-- button names), which is dispatched through the game's own joystick action table
-- (joystickHandler.inputActions / actions / releaseActions) inside a context swap. That reuses all of the
-- game's controller logic for P2. A future network source only needs to produce the same pad state.

local input = {
	AXES = { "leftx", "lefty", "rightx", "righty", "triggerleft", "triggerright" },
	BUTTONS = {
		"a", "b", "x", "y", "back", "start", "leftstick", "rightstick",
		"leftshoulder", "rightshoulder", "dpup", "dpdown", "dpleft", "dpright",
	},
	AIM_DEADZONE = 0.3,
	-- P2's own copies of the joystickHandler state that the game reads globally.
	claimed = {},
}
COOP.input = input

local function newState()
	return { axes = {}, buttons = {} }
end

local function deadzone(v)
	local dz = joystickHandler.axisDeadzone or 0.2
	local a = math.abs(v)

	if a <= dz then
		return 0
	end

	return (a - dz) / (joystickHandler.deadzoneNormalized or (1 - dz)) * (v < 0 and -1 or 1)
end

-- Source: a real gamepad (love Joystick).
local function gamepadSource(joy)
	return {
		name = "pad:" .. tostring(joy:getName()),
		joy = joy,
		read = function(self, out)
			if not self.joy:isConnected() then
				return false
			end

			for _, a in ipairs(input.AXES) do
				out.axes[a] = self.joy:getGamepadAxis(a)
			end

			for _, b in ipairs(input.BUTTONS) do
				out.buttons[b] = self.joy:isGamepadDown(b)
			end

			return true
		end,
	}
end

-- Source: keyboard stand-in so the mod can be driven without a physical pad (testing, automation).
-- Arrows move, numpad 8/4/6/2 (and 7/9/1/3) aim, numpad 0 fire, numpad . reload, numpad + aim mode,
-- numpad enter or 5 interact, numpad - melee.
local KB_AIM = {
	kp8 = { 0, -1 }, kp2 = { 0, 1 }, kp4 = { -1, 0 }, kp6 = { 1, 0 },
	kp7 = { -0.7, -0.7 }, kp9 = { 0.7, -0.7 }, kp1 = { -0.7, 0.7 }, kp3 = { 0.7, 0.7 },
}

local function keyboardSource()
	return {
		name = "keyboard (arrows/numpad)",
		read = function(self, out)
			local kd = love.keyboard.isDown
			local mx = (kd("right") and 1 or 0) - (kd("left") and 1 or 0)
			local my = (kd("down") and 1 or 0) - (kd("up") and 1 or 0)
			local ax, ay = 0, 0

			for key, v in pairs(KB_AIM) do
				if kd(key) then
					ax, ay = ax + v[1], ay + v[2]
				end
			end

			out.axes.leftx, out.axes.lefty = mx, my
			out.axes.rightx, out.axes.righty = math.max(-1, math.min(1, ax)), math.max(-1, math.min(1, ay))
			out.axes.triggerright = kd("kp0") and 1 or 0
			out.axes.triggerleft = kd("kp+") and 1 or 0
			out.buttons.b = kd("kp.")
			out.buttons.rightshoulder = kd("kpenter") or kd("kp5")
			out.buttons.x = kd("kp-")

			return true
		end,
	}
end

-- Wrap a source with the per-frame dispatch state.
local function attach(slot, src)
	src.slot = slot
	src.state = newState()
	src.prev = newState()
	src.actionDown = {}
	src.axisValue = {}
	COOP.sources[slot] = src

	if src.joy then
		input.claimed[src.joy] = slot

		-- If the pad already became the game's active joystick, hand P1 back to keyboard and mouse.
		if joystickHandler:getActiveJoystick() == src.joy then
			joystickHandler:removeActiveJoystick()
		end
	end

	COOP.log.info("P" .. slot .. " input: " .. src.name)

	if COOP.players.onSourceAttached then
		COOP.players.onSourceAttached(slot)
	end

	return src
end

input.attach = attach

function input.detach(slot)
	local src = COOP.sources[slot]

	if not src then
		return
	end

	if src.joy then
		input.claimed[src.joy] = nil
	end

	COOP.sources[slot] = nil
	COOP.log.info("P" .. slot .. " input detached")

	if COOP.players.onSourceDetached then
		COOP.players.onSourceDetached(slot)
	end
end

-- Runs inside context.run(p, CONTROLLER). Feeds axis/button edges into the game's joystick actions.
function input.dispatch(src, p)
	src.prev, src.state = src.state, src.prev

	if not src:read(src.state) then
		input.detach(src.slot)

		return
	end

	local map = joystickHandler.inputActions
	local actions, releases = joystickHandler.actions, joystickHandler.releaseActions

	-- Game code that polls joystickHandler (axis values, held actions) must see P2's pad, not P1's.
	local gameDown, gameAxis = joystickHandler.actionDown, joystickHandler.axisValue

	joystickHandler.actionDown, joystickHandler.axisValue = src.actionDown, src.axisValue

	for _, axis in ipairs(input.AXES) do
		local v = deadzone(src.state.axes[axis] or 0)
		local pv = src.prev.axes[axis .. "_dz"]

		src.state.axes[axis .. "_dz"] = v
		src.axisValue[axis] = v

		if v ~= pv then
			local name = map[axis]
			local fn = name and actions[name]

			if fn then
				COOP.log.guard("axis " .. axis, fn, v)
			end
		end
	end

	for _, btn in ipairs(input.BUTTONS) do
		local down, was = src.state.buttons[btn], src.prev.buttons[btn]
		local name = map[btn]

		if name and down ~= was then
			src.actionDown[name] = down and true or false

			local fn = down and actions[name] or (not down and releases[name])

			if fn then
				COOP.log.guard("btn " .. btn, fn)
			end
		end
	end

	-- Movement actions only fire on change; re-apply every frame so the leash can't leave it clamped.
	local mxAxis, myAxis = joystickHandler.actionInputs.movex, joystickHandler.actionInputs.movey

	if mxAxis and myAxis then
		p:handleMoveDirectionSet(src.axisValue[mxAxis] or 0, src.axisValue[myAxis] or 0)
	end

	-- Aim straight from the right stick. The game's controller aim moves the shared camera cursor,
	-- which belongs to P1, so P2 sets its look direction directly.
	local rx, ry = src.state.axes.rightx or 0, src.state.axes.righty or 0

	if math.sqrt(rx * rx + ry * ry) > input.AIM_DEADZONE then
		p:setLookDelta(rx * 100, ry * 100)
	elseif (src.state.axes.leftx_dz or 0) ~= 0 or (src.state.axes.lefty_dz or 0) ~= 0 then
		-- No aim input: face where we walk, like twin-stick games do.
		p:setLookDelta(src.state.axes.leftx_dz, src.state.axes.lefty_dz)
	end

	p:approachLookAngle()

	joystickHandler.actionDown, joystickHandler.axisValue = gameDown, gameAxis
end

local function inLevel()
	return game.worldObject ~= nil and game.playerActor ~= nil
end

-- In a level every gamepad belongs to the co-op slots, never to the game's own (P1) controller path:
-- keyboard and mouse are P1, pads are P2. Menus outside a level keep normal pad navigation.
local function wrapPadCallback(field)
	local orig = joystickHandler[field]

	joystickHandler[field] = function(joy, ...)
		if input.claimed[joy] or (COOP.LOCAL_COOP and inLevel()) then
			return
		end

		return orig(joy, ...)
	end
end

for _, f in ipairs({ "love_gamepadaxis", "love_gamepadpressed", "love_gamepadreleased", "love_joystickaxis", "love_joystickhat" }) do
	wrapPadCallback(f)
end

-- input_joystick.lua's onInputEnabled copies the fields above into the real love.* callbacks.
if joystickHandler:getEnabled() then
	joystickHandler:onInputEnabled()
end

-- Per-frame housekeeping: hotkeys and pad join (any input on a pad makes it P2's).
local keyWas = {}

local function pressedOnce(key)
	local down = love.keyboard.isDown(key)
	local fire = down and not keyWas[key]

	keyWas[key] = down

	return fire
end

local function padActive(joy)
	for _, b in ipairs(input.BUTTONS) do
		if joy:isGamepadDown(b) then
			return true
		end
	end

	for _, a in ipairs(input.AXES) do
		if math.abs(joy:getGamepadAxis(a)) > 0.5 then
			return true
		end
	end

	return false
end

-- F8 on every frame, menus and the loadout screen included: input.poll only runs inside a level's player update.
table.insert(COOP.frameFns, function()
	if pressedOnce("f8") then
		COOP.log.visible = not COOP.log.visible
	end
end)

function input.poll(dt)

	if COOP.DEBUG then
		if pressedOnce("f11") then
			COOP.log.guard("debug teleport", COOP.debug.teleportToEnemy)
		end

		if pressedOnce("f7") then
			COOP.log.guard("debug interactable", COOP.debug.teleportToInteractable)
		end

		if pressedOnce("f6") then
			COOP.log.guard("debug kill", COOP.debug.killPrimary)
		end
	end

	if not COOP.LOCAL_COOP then
		return
	end

	if pressedOnce("f10") and not COOP.net.session.role then
		if COOP.sources[2] then
			input.detach(2)
		else
			attach(2, keyboardSource())
		end
	end

	-- A pad used in the menu became the game's active joystick and flipped P1 to controller mode.
	if joystickHandler:getActiveJoystick() then
		joystickHandler:removeActiveJoystick()
	end

	local src = COOP.sources[2]

	if src and (src.joy or src.net) then
		return
	end

	for _, joy in ipairs(love.joystick.getJoysticks()) do
		if joy:isGamepad() and not input.claimed[joy] and padActive(joy) then
			-- Takes over from the F10 keyboard stand-in without respawning P2.
			attach(2, gamepadSource(joy))

			return
		end
	end
end
