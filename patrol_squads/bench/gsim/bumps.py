"""Where push goons bump (side-step starts): task of the bumper, the nearest goon's task, and whether it moved."""
import collections, sys
import house

orig = house.measure
log, where = collections.Counter(), []
Q = """local o = {} for _, g in ipairs(SIM.push.all) do
local near, nd = nil, 1e9
for _, h in ipairs(SIM.goons) do if h ~= g then local d = (h.x - g.x) ^ 2 + (h.y - g.y) ^ 2 if d < nd then near, nd = h, d end end end
local vx, vy = 0, 0 if near then vx, vy = near.vx or 0, near.vy or 0 end
o[#o + 1] = string.format("%s %.3f %s %.0f %.0f %s %s %s", g.id, g.moveDuration or 0, (tostring(g._hcTask):gsub(" ", "_")), g.x, g.y,
  near and near.id or "-", near and (tostring(near._hcTask):gsub(" ", "_")) or "-", (vx * vx + vy * vy > 400) and "moving" or "standing")
end return table.concat(o, string.char(10))"""


def measure(s, met, hist, prev_md, dt=4 / 60):
    for r in s.L.run(Q).decode().split(chr(10)):
        p = r.split()
        if float(p[1]) > 0 and prev_md.get(p[0], 0) <= 0:
            log[(p[2], p[6], p[7])] += 1
            where.append((round(s.t, 1), p[0][-2:], p[2], p[3], p[4], p[5][-2:], p[6], p[7]))
    orig(s, met, hist, prev_md, dt)


house.measure = measure
k = int(sys.argv[1]) if len(sys.argv) > 1 else 0
mp, x, y, st = house.SUITE[k]
if st:
    house.OPT["starts"] = st
s, l = house.run(mp, x, y, 8, 60.0)
print("bumper task, other's task, other moving:", log.most_common())
for w in where:
    print(w)
