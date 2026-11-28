import sys
from lj import Lua, game_file
L = Lua()
mods = ["engine/extramath", "engine/extratable", "game/entity", "engine/pathfinding", "game/pathfinder_thread", "game/actor", "game/actors/goon", "game/actors/states/state", "game/actors/states/base_goon_state"]
for m in mods:
    L.set_global("CH_" + m.replace("/", "_"), game_file(m + ".lua"))
print(L.run(open("stubenv.lua").read() + "\n" + r'''
local out = {}
for _, m in ipairs({''' + ",".join(f'"{m}"' for m in mods) + r'''}) do
  local ok, e = pcall(require, m) out[#out+1] = m .. ": " .. (ok and "ok" or tostring(e))
end
out[#out+1] = "goon class: " .. tostring(actor.registeredByID and actor.registeredByID.goon and actor.registeredByID.goon.usePath)
out[#out+1] = "pf.new: " .. tostring(rawget(_G, "pf") and pf.new)
out[#out+1] = "approachAngle: " .. tostring(math.approachAngle)
out[#out+1] = "stubs: " .. table.concat(STUBBED, " ")
return table.concat(out, "\n")''').decode())
