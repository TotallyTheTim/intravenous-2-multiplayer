import calib
from sim import Sim
orig = Sim.step
def step(self):
    if self.frame == 1:
        self.L.run(r'''local d = SIM.State.determineMovingActor
SIM.State.determineMovingActor = function(s, o) local a, b = d(s, o) SIM.log[#SIM.log + 1] = string.format("DET t=%.3f %s vs %s -> %s", SIM.time, s.actor.id, o.id, a.id) return a, b end
local h = SIM.State.handleActorCollision
SIM.State.handleActorCollision = function(s, o, ...) SIM.log[#SIM.log + 1] = string.format("HAC t=%.3f %s %s bump=%s", SIM.time, s.actor.id, o.id, tostring(s:shouldMoveOnBump(o))) return h(s, o, ...) end
local c = SIM.contacts
SIM.contacts = function(arg) for l in arg:gmatch("[^\n]+") do if not l:find(" W") and not l:find("O:") then SIM.log[#SIM.log + 1] = string.format("CT t=%.3f %s", SIM.time, l) end end return c(arg) end''')
    orig(self)
Sim.step = step
errs, s, fr = calib.replay('iv1_3', 'crowd')
print('\n'.join([l for l in s.log if 'DET' in l or 'CT' in l][:20]))
for t, d in s.trace:
    if 0.85 < t < 1.0:
        print(f"{t:.3f}", d["goon_12"])
print(s.L.run('local g=SIM.byId.goon_12 return tostring(g.moveDuration)..\" \"..tostring(g.path and #g.path)'))
