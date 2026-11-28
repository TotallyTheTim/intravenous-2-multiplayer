"""Where push goons press (< 22 px) or are stuck: per (tasks, place) the seconds."""
import collections, math, sys
import house

press, stuck = collections.Counter(), collections.Counter()
Q = """local o = {} for _, g in ipairs(SIM.push.all) do local gl = g._hcGoal
o[#o + 1] = string.format("%s %s %.0f %.0f %s %s", g.id, (tostring(g._hcTask):gsub(" ", "_")), g.x, g.y,
  (gl and game.levelTime >= gl.at) and string.format("%.0f %.0f", gl.x, gl.y) or "- -", g._hcLead and g._hcLead.id or "-") end
return table.concat(o, string.char(10))"""
hist = {}


def measure(s, met, h0, prev_md, dt=4 / 60):
    rows = [r.split() for r in s.L.run(Q).decode().split(chr(10))]
    for i in range(len(rows)):
        for j in range(i + 1, len(rows)):
            a, b = rows[i], rows[j]
            if math.dist((float(a[2]), float(a[3])), (float(b[2]), float(b[3]))) < 22:
                press[(a[1], b[1], int(float(a[2])) // 32 * 32, int(float(a[3])) // 32 * 32)] += dt
    for r in rows:
        p = (float(r[2]), float(r[3]))
        hh = hist.setdefault(r[0], [])
        hh.append((s.t, p))
        while hh and s.t - hh[0][0] > 1.0:
            hh.pop(0)
        if r[4] != "-" and math.dist(p, (float(r[4]), float(r[5]))) > 28 and s.t - hh[0][0] > 0.9 and math.dist(hh[0][1], p) < 4:
            stuck[(r[0][-2:], r[1], int(p[0]) // 32 * 32, int(p[1]) // 32 * 32, "lead " + r[6][-2:])] += dt


house.measure = measure
k = int(sys.argv[1]) if len(sys.argv) > 1 else 0
mp, x, y, st = house.SUITE[k]
if st:
    house.OPT["starts"] = st
s, l = house.run(mp, x, y, 8, 60.0)
print("pressed:", [(k, round(v, 1)) for k, v in press.most_common(8)])
print("stuck:", [(k, round(v, 1)) for k, v in stuck.most_common(10)])
