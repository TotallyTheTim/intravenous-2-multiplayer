-- PVP on a campaign map. Requires the multiplayer mod (it reads G.COOP when a match starts, not at file load:
-- a Workshop copy of co-op loads after local mods).
-- The host picks a map. Doors unlock, NPCs and cameras go away, and each player is put on a different
-- spot (editor player_spawn_1..8 when those exist, otherwise where an NPC stood). The map's own
-- player_spawn is never used. With more than 4 spots the host draws a random set that cannot see
-- each other; 4 or fewer editor spots are used in number order.
-- Shots are still decided on the shooter's screen. The player who was hit checks that shot against
-- where they actually were a short moment ago. A miss on that check still hurts, at CHIP of the damage.
-- Outlines stay off for the match. The off-screen line shows for 1 second out of every 6.

--@iv2 start
local VERSION = "0.1.125"
--@iv2 end
--@iv3 start
local VERSION = "iv3-0.1.8" -- same source as IV2 PVP (pvp/src)
--@iv3 end
local native = mapEditor:getMapConfigFileData("boot.lua")
local G = native and native.G

-- "0.1.10" > "0.1.9": numeric parts, left to right.
local function newer(a, b)
	local pa, pb = {}, {}

	for n in tostring(a):gmatch("%d+") do
		pa[#pa + 1] = tonumber(n)
	end

	for n in tostring(b):gmatch("%d+") do
		pb[#pb + 1] = tonumber(n)
	end

	for i = 1, math.max(#pa, #pb) do
		if (pa[i] or 0) ~= (pb[i] or 0) then
			return (pa[i] or 0) > (pb[i] or 0)
		end
	end

	return false
end

assert(newer("0.1.10", "0.1.9") and not newer("0.1.9", "0.1.10") and not newer("0.1.30", "0.1.30"))

-- One copy per game, and the newest one. Two installs (an old mods/ folder next to a newer one, or a local copy next
-- to the Workshop subscription) both loaded and hooked the game twice; the first one in wasn't always the newest.
-- Every copy reads the VERSION of every other installed copy (local mods, then enabled Workshop items) and steps
-- aside when one is newer. Same version: the first one in wins.
local function newestInstalled()
	local best, older = nil, {}
	local io_, lf = G and G.io, G and G.love and G.love.filesystem

	local function consider(path, id)
		local f = io_ and io_.open(path, "rb")
		local src = f and f:read(4096)

		if f then
			f:close()
		end

		local v = src and src:find("PVP on a campaign map", 1, true) and src:match('local VERSION = "([^"]+)"')

		if v and (not best or newer(v, best)) then
			best = v
		end

		if v and id and newer(VERSION, v) then
			older[#older + 1] = id
		end
	end

	pcall(function()
		local base, rel = lf.getModsFolder(G.RELEASE)

		for _, name in ipairs(lf.getDirectoryItems(rel)) do
			consider(base .. rel .. name .. "/files/main.lua")
		end
	end)
	pcall(function()
		local off = G.workshop and G.workshop.disabledMods or {}

		for _, m in ipairs(G.steam.GetInstalledModData() or {}) do
			if not (off[m.id] or off[tonumber(m.id)]) then
				consider(m.dir .. "/files/main.lua", m.id)
			end
		end
	end)

	return best, older
end

do
	local best, older = nil, {}

	if G then
		best, older = newestInstalled()
	end

	if (best and newer(best, VERSION)) or (G and G.PVP_LOADED) then
		if G and G.print then
			G.print("pvp " .. VERSION .. " skipped: " .. (G.PVP_LOADED and ("PVP " .. tostring(G.PVP_LOADED) .. " already loaded")
				or ("a newer copy (" .. best .. ") is installed")))
		end

		return
	end

	if G then
		G.PVP_LOADED = VERSION
	end

	-- Copies older than this guard don't check: an older Workshop copy (it loads after local mods) is kept off for
	-- this launch only, and comes back once all mods are in so a settings save can't keep it off (as co-op does).
	local ws = G and G.workshop

	if ws and #older > 0 then
		ws.disabledMods = ws.disabledMods or {}

		for _, id in ipairs(older) do
			if not ws.disabledMods[id] then
				ws.disabledMods[id] = true
				events:addFunctionReceiver({}, function()
					ws.disabledMods[id] = nil
				end, game.EVENTS.POST_MODS_LOADED)
			end
		end
	end
end

-- The mod itself is pvp.lua. Through co-op's hot reload in test builds (it tracks the file and re-runs it on a
-- reload; this file stays as loaded), else a plain require.
PVP_VERSION = VERSION

local hot = rawget(game, "_coopHot")

if hot then
	hot.mod({ "pvp" })
else
	require("pvp")
end
