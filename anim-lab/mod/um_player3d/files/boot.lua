-- Game environment. Loads renderer.lua from wherever this mod was installed; UM3D.reload() loads it again (for testing).
-- While mods load, IV3 resolves love.filesystem paths inside the mod's own folder, so files are read by their real
-- location next to the exe (which also keeps working for UM3D.reload() later).
local found = love.filesystem.getSourceBaseDirectory() .. "/mods/um_player3d/files/"
local function log(s) if UM_LOG then UM_LOG("um3d: " .. s) end end
local function read(name)
	local f = io.open(found .. name, "rb")
	if not f then return nil end
	local data = f:read("*a") f:close()
	return data
end
if not read("renderer.lua") then log("renderer.lua not found in " .. found) return end

local env = getfenv(1)
UM3D = UM3D or {dir = found}
UM3D.read = read
function UM3D.reload()
	local chunk, err = loadstring(UM3D.read("renderer.lua"), "um3d/renderer.lua")
	if not chunk then log("load: " .. tostring(err)) return false end
	setfenv(chunk, env)
	local ok, e = pcall(chunk, UM3D, log)
	log("renderer " .. (ok and "ready from " .. found or "FAILED: " .. tostring(e)))
	return ok
end
UM3D.reload()
