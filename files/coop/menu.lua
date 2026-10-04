-- "Multiplayer" main-menu button and dialog. Steam invite comes with the Steam transport; until then the
-- dialog offers local-test hosting/joining over localhost.

local menu = {}
COOP.menu = menu

local G = COOP.native and COOP.native.G
local mainMenu = G and G.mainMenu
local session = COOP.net.session

gui.register("CoopMultiplayerButton", {
	onClick = function(self, x, y, key)
		if key == gui.mouseKeys.LEFT then
			menu.open()
		end
	end,
}, "MainMenuButton")

gui.register("CoopActionButton", {
	onClick = function(self, x, y, key)
		if key == gui.mouseKeys.LEFT and self.coopAction then
			COOP.log.guard("menu action", self.coopAction)
		end
	end,
}, "Button")

function menu.close()
	if menu.frame and menu.frame.kill then
		menu.frame:kill()
	end

	menu.frame = nil
end

function menu.open()
	menu.close()

	local actions = {
		{ "Invite Steam friend", function()
			COOP.log.info("Steam invites arrive with the Steam transport; use Host/Join locally for now")
		end },
		{ "Host (local test)", function()
			session.host()
			menu.close()
		end },
		{ "Join localhost", function()
			session.join("127.0.0.1:" .. COOP.net.transport.PORT)
			menu.close()
		end },
	}

	if session.role then
		actions = { { "Leave " .. session.role .. " session", function()
			session.leave("left")
			menu.close()
		end } }
	end

	local frame = gui.create("Frame")

	frame:setAnimated(false)
	frame:setAlphaTarget(1)
	frame:setSize(300, 40 + 35 * #actions)
	frame:setFont("pixellari24")
	frame:setTitle("Multiplayer")
	frame:addDepth(1000)

	local y = _S(35)

	for _, a in ipairs(actions) do
		local b = gui.create("CoopActionButton", frame)

		b:setPos(_S(5), y)
		b:setSize(frame.rawW - 10, 30)
		b:setFont("pixellari22")
		b:setText(a[1])
		b.coopAction = a[2]
		y = y + b.h + _S(5)
	end

	frame:center()
	frameController:push(frame)
	menu.frame = frame
end

local function createButton(self, cfg, parent)
	local b = gui.create("CoopMultiplayerButton", parent)

	b:setSize(self.buttonWidth, self.buttonHeight)
	b:setFont("pixellari22")
	b:setText("Multiplayer")
	b:addDepth(50)
	table.insert(self.menuElements, { b, cfg[2] })
end

if mainMenu and mainMenu.menuCreators then
	local at = #mainMenu.menuCreators + 1

	for i, c in ipairs(mainMenu.menuCreators) do
		if c[1] == mainMenu.createSavefileButton then
			at = i + 1
		end
	end

	table.insert(mainMenu.menuCreators, at, { createButton })

	-- Seen twice in testing: the main menu drawn over a running level, cause unknown and not reproducible
	-- on demand. Leave a trace if it happens again.
	local origCreate = mainMenu.create

	mainMenu.create = function(self, ...)
		if game.worldObject and game.playerActor and G.debug then
			COOP.log.error("main menu built during a level: " .. (G.debug.traceback():gsub("\n%s*", " / ")):sub(1, 600))
		end

		return origCreate(self, ...)
	end

	-- Mods may load after the first main menu was built.
	if mainMenu.active and not game.worldObject then
		COOP.log.guard("menu rebuild", mainMenu.create, mainMenu)
	end
else
	COOP.log.error("main menu not found; no Multiplayer button")
end
