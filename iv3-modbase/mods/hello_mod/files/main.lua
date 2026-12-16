-- Template mod. IV3 runs this file in a sandbox while mods load. The only route to the game's real globals is
-- mapEditor:getMapConfigFileData("<file>"), which runs <file> (here boot.lua, next to this one) in the game's env.
local native = mapEditor:getMapConfigFileData("boot.lua")
local G = native and native.G

if G and G.UM_LOG then
	G.UM_LOG("hello_mod loaded")
end
