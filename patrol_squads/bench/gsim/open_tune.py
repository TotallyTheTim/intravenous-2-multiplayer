"""Candidate open-fronted patches on a map for a few H.OPEN settings (houses.lua)."""
import sys
from sim import Sim
mp = sys.argv[1] if len(sys.argv) > 1 else "iv2_map3"
s = Sim(mp, tactics=True)
b0 = next(b for b in s.geo["bodies"] if b.get("cls") == "goon")
s.add("gx", b0["x"], b0["y"])
for ray, seed, grow in [(320, 13, 10), (320, 12, 9), (256, 13, 10)]:
    out = s.L.run(f'''local H = SIM.tactics.H H.OPEN.ray, H.OPEN.seed, H.OPEN.grow = {ray}, {seed}, {grow} H.OPEN.debug = {{}}
local w = game.worldObject local any = w:getNPCs()[1]
local B = SIM.tactics.buildings(setmetatable({{}}, {{ __index = w }}))
local o = {{}} for _, d in ipairs(H.OPEN.debug) do local n = tonumber(d:match("n=(%d+)")) if n >= 24 then o[#o + 1] = d end end
H.OPEN.debug = nil return table.concat(o, "  |  ")''').decode()
    print(f"ray {ray} seed {seed} grow {grow}: {out}")
