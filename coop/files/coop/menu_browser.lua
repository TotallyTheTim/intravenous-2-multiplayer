-- Server browser: public co-op games of this mod version (Steam lobbies, coop/net/lobby.lua). Opened from the
-- Multiplayer window's Join step with COOP.browser.open(backFn). Joining enters the lobby, then connects to its
-- owner over P2P like a friend join without a code (so the host approves it, unless it turned approval off).

local browser = {
	REFRESH_EVERY = 15, -- seconds between automatic searches while the list is open
	MAX_ROWS = 8, -- ponytail: no scrolling; joinable games sort first, so the hidden ones are mostly full
	WIDTH = 640,
}
COOP.browser = browser

local T = COOP.T
local lobby = COOP.net.lobby

function browser.isOpen()
	local f = browser.frame

	return f ~= nil and f:isValid() and COOP.menu.frame == f
end

local function back()
	local fn = browser.back

	browser.frame, browser.back = nil, nil
	COOP.menu.close()

	if fn then
		fn()
	end
end

local function render()
	local menuUI = COOP.menuUI

	if not menuUI then
		COOP.log.error("browser: menu helpers missing")

		return
	end

	local C = menuUI.COLORS
	local ui = menuUI.panel("Public games", { width = browser.WIDTH })

	ui.frame.coopBack = browser.back -- closed by the player: same as Back
	browser.frame = ui.frame

	if browser.status then
		ui.paragraph(browser.status, C.GOLD)
	end

	local games = browser.games

	if not lobby.available then
		ui.paragraph("Public games need Steam.", C.RED)
	elseif browser.err then
		ui.paragraph(T("Search failed: %s", T(browser.err)), C.RED)
	elseif not games then
		ui.paragraph("Searching...", C.GREY)
	elseif #games == 0 then
		ui.paragraph(T("No public games (version %s)", COOP.VERSION), C.GREY)
	else
		ui.label("Host", 10, C.GREY, "pixellari18")
		ui.label("Level", 200, C.GREY, "pixellari18")
		ui.label("Players", 380, C.GREY, "pixellari18")
		ui.row(26)

		for i = 1, math.min(#games, browser.MAX_ROWS) do
			local g = games[i]
			local full = g.n >= g.max

			-- Host names and levels are other players' text: never through T's format.
			local clip = COOP.net.session.cleanName

			ui.label(g.name ~= "" and clip(g.name, 16) or "?", 10)
			ui.label(clip(g.level, 24), 200, C.GREY, "pixellari18")
			ui.label(string.format("%d/%d", g.n, g.max), 380, full and C.RED or nil)
			ui.label(g.cc, 440, C.GREY, "pixellari18")

			if g.approval then
				ui.label("approval", 475, C.GOLD, "pixellari18")
			end

			if full then
				ui.label("Full", browser.WIDTH - 70, C.RED)
			else
				ui.button("Join", browser.WIDTH - 80, 70, function()
					browser.join(g)
				end)
			end

			ui.row()
		end

		if #games > browser.MAX_ROWS then
			ui.paragraph(T("%d more not shown", #games - browser.MAX_ROWS), C.GREY)
		end
	end

	ui.divider()
	ui.buttonRow({ { "Refresh", browser.refresh }, { "Back", back } })
	ui.finish()
end

function browser.refresh()
	browser.lastSearch = love.timer.getTime()
	browser.err = nil

	if lobby.available then
		browser.searching = true
		lobby.list(function(list, err)
			browser.searching = false
			browser.games, browser.err = list, err

			if browser.isOpen() then
				render()
			end
		end)
	end

	render()
end

-- g: a row from lobby.list. Public so tests take the same path as the Join button.
function browser.join(g)
	browser.status = T("Joining %s...", g.name)
	render()

	lobby.join(g.id, function(ok, hostKey)
		if not ok then
			browser.status = T("Couldn't join that game: %s", T(hostKey or "?"))

			if browser.isOpen() then
				browser.refresh()
			end

			return
		end

		browser.status = nil
		COOP.net.session.join("steam", hostKey, g.name, nil)

		-- Back to the Multiplayer window: it shows the connecting / approval state.
		local fn = browser.back or (COOP.menu and COOP.menu.open)

		browser.frame, browser.back = nil, nil
		COOP.menu.close()

		if fn then
			fn()
		end
	end)
end

-- backFn: called by Back (and when the player closes the window); also after a join starts.
function browser.open(backFn)
	browser.back, browser.games, browser.err, browser.status = backFn, nil, nil, nil
	browser.refresh()
end

table.insert(COOP.frameFns, function()
	if browser.frame and not browser.isOpen() then
		browser.frame = nil -- closed or replaced: stop refreshing
	end

	if browser.frame and not browser.searching and love.timer.getTime() - (browser.lastSearch or 0) > browser.REFRESH_EVERY then
		COOP.log.guard("browser refresh", browser.refresh)
	end
end)
