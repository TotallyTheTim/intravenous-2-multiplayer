"""Who touches whom: at every body contact between push teammates, both tasks, moving or still, and the phase."""
import collections, sys
import house, sim

rec = collections.Counter()
ex = []
orig = sim.Contacts.BeginContact
Q = """local a, b = SIM.byId["%s"], SIM.byId["%s"]
local function d(g) local sp = math.sqrt((g.vx or 0) ^ 2 + (g.vy or 0) ^ 2)
  return string.format("%%s:%%s", (tostring(g._hcTask):gsub(" ", "_")), sp > 20 and "moving" or "still") end
return d(a) .. " " .. d(b) .. " " .. SIM.push.phase"""


def begin(self, c):
    a, b = c.fixtureA.userData, c.fixtureB.userData
    s = self.sim
    if getattr(s, "team", None) and a in s.team and b in s.team:
        q = s.L.run(Q % (a, b)).decode().split()
        rec[tuple(sorted(q[:2]))] += 1
        ex.append((round(s.t, 1), a[-2:], b[-2:], *q))
    orig(self, c)


sim.Contacts.BeginContact = begin
k = int(sys.argv[1]) if len(sys.argv) > 1 else 0
mp, x, y, st = house.SUITE[k]
if st:
    house.OPT["starts"] = st
s, l = house.run(mp, x, y, 8, 60.0)
for kk, v in rec.most_common(12):
    print(v, kk)
for e in ex[:40]:
    print(e)
