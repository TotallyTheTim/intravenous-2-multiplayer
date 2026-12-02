-- The game reads `game.playerActor` in ~450 places (input, HUD, weapons, objectives). Instead of patching
-- those, anything done on behalf of a non-primary player runs with game.playerActor temporarily pointing
-- at that player. The input type is swapped raw (no setInputType) so no INPUT_TYPE_CHANGED event fires
-- and P1's HUD prompts don't flip to controller glyphs.

local context = {
	depth = 0,
}
COOP.context = context

function context.run(p, inputType, fn, ...)
	local prevPlayer = game.playerActor
	local prevType, prevKb = inputService.inputType, inputService._isKeyboard

	if context.depth == 0 then
		context.outer = prevPlayer
		context.outerType = prevType
	end

	game.playerActor = p
	context.depth = context.depth + 1

	if inputType then
		inputService.inputType = inputType
		inputService._isKeyboard = inputType == inputService.INPUT_TYPES.KEYBOARD
	end

	local args, n = { ... }, select("#", ...)
	local G = COOP.native and COOP.native.G
	local ok, a, b, c = xpcall(function()
		return fn(unpack(args, 1, n))
	end, G and G.debug and G.debug.traceback or tostring)

	context.depth = context.depth - 1
	game.playerActor = prevPlayer
	inputService.inputType, inputService._isKeyboard = prevType, prevKb

	if not ok then
		COOP.log.error("ctx: " .. (tostring(a):gsub("\n%s*", " / ")))

		return nil
	end

	return a, b, c
end

-- Run fn as this screen, all the way out of any swap: game.playerActor, input type and the swap guards (camera.lua:
-- mouse visibility, blur, HUD) behave as for the screen's own player. A menu built inside a swap had its cursor
-- swallowed by the setVisible guard (the weapons locker's loadout menu, Tim 2026-11-22).
function context.asScreen(fn, ...)
	if context.depth == 0 then
		return fn(...)
	end

	local d, p, t, kb = context.depth, game.playerActor, inputService.inputType, inputService._isKeyboard

	context.depth, game.playerActor = 0, context.outer
	inputService.inputType = context.outerType
	inputService._isKeyboard = context.outerType == inputService.INPUT_TYPES.KEYBOARD

	local r = { pcall(fn, ...) }

	context.depth, game.playerActor, inputService.inputType, inputService._isKeyboard = d, p, t, kb

	if not r[1] then
		error(r[2], 0)
	end

	return unpack(r, 2)
end

function context.inSwap()
	return context.depth > 0
end

-- The player this screen belongs to (camera, HUD, screen effects), also from inside a swap.
function context.screenPlayer()
	if context.depth > 0 then
		return context.outer
	end

	return game.playerActor
end
