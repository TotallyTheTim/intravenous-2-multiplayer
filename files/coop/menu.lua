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

-- A dialog with one button per action: { label, fn } (fn nil = plain text row).
function menu.dialog(title, actions)
	menu.close()

	local frame = gui.create("Frame")

	frame:setAnimated(false)
	frame:setAlphaTarget(1)
	frame:setSize(320, 40 + 35 * #actions)
	frame:setFont("pixellari24")
	frame:setTitle(title)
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

local steam = COOP.net.steam

function menu.openJoinFriend()
	local actions = {}

	for _, f in ipairs(steam.friendsInGame()) do
		actions[#actions + 1] = { "Join " .. f.name, function()
			session.join("steam", f.key, f.name)
			menu.close()
		end }
	end

	if #actions == 0 then
		actions[1] = { "No friends in Intravenous 2 right now" }
	end

	actions[#actions + 1] = { "Refresh", menu.openJoinFriend }
	menu.dialog("Join friend", actions)
end

function menu.open()
	local actions = {}

	if session.role then
		actions[1] = { "Leave " .. session.role .. " session", function()
			session.leave("left")
			menu.close()
		end }
	else
		if steam.available then
			actions[#actions + 1] = { "Host game", function()
				session.host("steam")
				COOP.notify("Hosting - load a level; friends join from Multiplayer > Join friend", 6)
				menu.close()
			end }
			actions[#actions + 1] = { "Join friend", menu.openJoinFriend }
			actions[#actions + 1] = { "Invite friends (Steam overlay)", function()
				steam.openFriendsOverlay()
			end }
		else
			actions[#actions + 1] = { "Steam networking unavailable" }
		end

		if COOP.DEBUG then
			actions[#actions + 1] = { "Host (local test)", function()
				session.host("enet")
				menu.close()
			end }
			actions[#actions + 1] = { "Join localhost", function()
				session.join("enet", "127.0.0.1:" .. COOP.net.transport.PORT)
				menu.close()
			end }
		end
	end

	menu.dialog("Multiplayer", actions)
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

	-- Root cause of the menu-over-level reports: the startup splash builds the main menu when it ends
	-- (splash_extension.lua). A level loaded before that (quick join, test automation) then got the menu
	-- drawn over it. With a level running, the splash just goes away.
	local splash = G.splash

	if splash and splash.releaseSplashTextures then
		local origRelease = splash.releaseSplashTextures

		splash.releaseSplashTextures = function(self, ...)
			if game.worldObject then
				for k in pairs(self.images or {}) do
					self.images[k] = nil
				end

				self:hide()

				return
			end

			return origRelease(self, ...)
		end
	end

	-- Mods may load after the first main menu was built.
	if mainMenu.active and not game.worldObject then
		COOP.log.guard("menu rebuild", mainMenu.create, mainMenu)
	end
else
	COOP.log.error("main menu not found; no Multiplayer button")
end
