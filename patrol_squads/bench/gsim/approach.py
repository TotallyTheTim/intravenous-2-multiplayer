"""The move-in (houses.lua H.moveIn) run in the sim: the called goons walk to their waiting spots in the planned
order and start delays. Video (spots, planned paths, order) + clash count (Box2D contacts between teammates,
moments closer than 25 px)."""
import math, sys
import sim as simmod
import house, render
from sim import Sim

CASES = {"iv1_3": (700, 1350), "iv2_map3": (2200, 900)}
SETUP = r'''local T = SIM.tactics local H = T.H game._houseManual = true
local B = T.buildings(game.worldObject) local b = H.buildingAt(B, BX, BY)
local dry = H.plan(B, b, { { id = "a", x = 0, y = 0, gun = "SMG" }, { id = "b", x = 0, y = 0, gun = "SMG" } }, 0, 0)
local last = dry.rooms[#dry.rooms]
local push = T.startClear(last.cx, last.cy, 8)
local team, byk = {}, {}
for _, g in ipairs(push.all) do local gx, gy = g:getCenter() team[#team + 1] = { id = g.id, x = gx, y = gy } byk[#team] = g end
T.endPush(push, "plan only")
local c = H.cordon(B, b, team, function(k, px, py) return T.walkDist(byk[k], px, py) end)
local spots, exposed, seenBy, weight = H.waitSpots(B, b, c)
SIM._mv = { B = B, seenBy = seenBy, weight = weight }
local RUN, WALK = 160, 80
local function speedAt(x, y) return weight(B.g.index(x, y)) > 0 and WALK or RUN end
local function pathOf(id, x, y, sx, sy)
  local g = SIM.byId[id]
  local ax, ay = g.grid:worldToGrid(x, y) local bx, by = g.grid:worldToGrid(sx, sy)
  local p = game.getPath(ax, ay, bx, by)
  if not p or #p == 0 then -- start tile blocked (standing against furniture): try the tiles around it
    for _, d in ipairs({ { 1, 0 }, { -1, 0 }, { 0, 1 }, { 0, -1 }, { 1, 1 }, { -1, -1 }, { 1, -1 }, { -1, 1 } }) do
      p = game.getPath(ax + d[1], ay + d[2], bx, by)
      if p and #p > 0 then break end
    end
  end
  p = p or {}
  local pts = { x, y }
  for k = 2, #p - 1 do local cx, cy = g.grid:convertIndexToCoordinates(p[k]) pts[#pts + 1] = cx * 16 - 8 pts[#pts + 1] = cy * 16 - 8 end
  pts[#pts + 1] = sx pts[#pts + 1] = sy
  return pts
end
local plan = H.moveIn(c, spots, pathOf, speedAt)
local o = {}
for k, m in ipairs(plan) do
  o[#o + 1] = string.format("M %d %s %s %.1f %.1f %.2f %.2f %.0f %d %s", k, m.id, m.post.kind, m.spot.x, m.spot.y, m.delay, m.arrive, m.len, m.clash or 0,
    table.concat((function() local q = {} for _, v in ipairs(m.path) do q[#q + 1] = string.format("%.0f", v) end return q end)(), ","))
end
for pi, p in ipairs(c.posts) do o[#o + 1] = string.format("P %d %s %.1f %.1f", pi, p.kind, p.wx, p.wy) end
local ex = {} for t, w in pairs(exposed) do ex[#ex + 1] = t .. ":" .. w end o[#o + 1] = "X " .. table.concat(ex, ",")
return table.concat(o, "\n")'''
REGO = r'''local g = SIM.byId["ID"] local mv = SIM._mv
if g.path and #g.path > 0 then return "" end
local B, W = mv.B, mv.B.g.W local i = B.g.index(g.x, g.y)
if B.doorOf[i] then
  local best, bd
  for _, n in ipairs({ i + 1, i - 1, i + W, i - W, i + W + 1, i + W - 1, i - W + 1, i - W - 1 }) do
    if B.m.walk(n) and not B.doorOf[n] then local x, y = B.g.centre(n) local d = (x - SX) ^ 2 + (y - SY) ^ 2
      if not bd or d < bd then best, bd = n, d end end
  end
  if best then local x, y = B.g.centre(best) g.state:initPathSearchTask(x, y) return "" end
end
g.state:initPathSearchTask(SX, SY) return ""'''
# game moveSpeed 80 = the 160 px/s run, 40 = 80 px/s walk
MOVE_RULE = r'''local mv = SIM._mv
for _, id in ipairs({ %s }) do local g = SIM.byId[id] local i = mv.B.g.index(g.x, g.y)
  local w = mv.weight(i)
  if w > 0 then g.moveSpeed = 40 local o = mv.seenBy[i] if o then g:setTargetViewAngle(math.atan2(o.wy - g.y, o.wx - g.x)) end
  else g.moveSpeed = 80 end
end return ""'''
COLS = [(255, 90, 90), (90, 200, 255), (255, 210, 60), (190, 120, 255), (90, 255, 140), (255, 140, 220), (120, 255, 255), (255, 160, 90)]


def run(mp):
    x, y = CASES[mp]
    s = Sim(mp, tactics=True)
    for bd in s.geo["bodies"]:
        if bd["type"] == "dynamic" and bd.get("cls") == "goon":
            s.add(bd["id"], bd["x"], bd["y"], 0, 80)
    raw = s.L.run(SETUP.replace("BX", str(x)).replace("BY", str(y))).decode().split("\n")
    plan, posts = [], []
    for r in raw:
        p = r.split(" ")
        if p[0] == "M":
            pts = list(map(float, p[10].split(",")))
            plan.append({"k": int(p[1]), "id": p[2], "post": p[3], "sx": float(p[4]), "sy": float(p[5]), "delay": float(p[6]),
                         "arrive": float(p[7]), "len": float(p[8]), "clash": int(p[9]), "path": list(zip(pts[0::2], pts[1::2]))})
        elif p[0] == "P":
            posts.append((p[2], float(p[3]), float(p[4])))
    team = {m["id"] for m in plan}
    s.team = team
    contacts = []
    orig = simmod.Contacts.BeginContact

    def begin(self, c):
        a, b = c.fixtureA.userData, c.fixtureB.userData
        if a in team and b in team:
            def st(g):
                v = s.goons[g].linearVelocity
                sp = math.hypot(*v) * 30
                m = next(m for m in plan if m["id"] == g)
                dd = math.dist(s.pos(g), (m["sx"], m["sy"]))
                return sp, math.atan2(v[1], v[0]), dd, m["k"]
            sa, sb = st(a), st(b)
            if sa[0] < 15 and sb[0] < 15:
                kind = "both still"
            elif sa[0] < 15 or sb[0] < 15:
                kind = "into standing"
            else:
                ang = abs((math.degrees(sa[1] - sb[1]) + 180) % 360 - 180)
                kind = "head-on" if ang > 135 else "crossing" if ang > 45 else "same way"
            pa = s.pos(a)
            contacts.append((round(self.sim.t, 1), f"#{sa[3]}", f"#{sb[3]}", kind, f"{pa[0]:.0f},{pa[1]:.0f}",
                             f"spd {sa[0]:.0f}/{sb[0]:.0f}", f"to-spot {sa[2]:.0f}/{sb[2]:.0f}"))
        orig(self, c)

    simmod.Contacts.BeginContact = begin
    xs = [q[0] for m in plan for q in m["path"]]
    ys = [q[1] for m in plan for q in m["path"]]
    s.bbox = (int(min(xs) - 80), int(min(ys) - 80), int(max(xs) + 80), int(max(ys) + 80))
    started, frames, touch, prev = set(), [], 0, set()
    sidesteps, prevmd = [], {}
    T = max(m["arrive"] for m in plan) + 4
    n = int(T / s.dt)
    for step in range(n):
        for m in plan:
            if m["id"] not in started and s.t >= m["delay"]:
                s.goto(m["id"], m["sx"], m["sy"])
                started.add(m["id"])
            elif m["id"] in started and step % 12 == 0 and math.dist(s.pos(m["id"]), (m["sx"], m["sy"])) > 20:
                # no path (a bump or a door dropped it): ask again at once; on a door tile (no path starts there) first
                # one step off it towards the goal
                s.L.run(REGO.replace("ID", m["id"]).replace("SX", str(m["sx"])).replace("SY", str(m["sy"])))
        if step % 2 == 0:  # run out of view; in the yellow walk, facing the opening that sees him
            s.L.run(MOVE_RULE % ",".join(f'"{m["id"]}"' for m in plan if m["id"] in started))
        s.step()
        md = s.L.run("local o = {} for _, id in ipairs({" + ",".join(f'"{m["id"]}"' for m in plan) + "}) do local g = SIM.byId[id] o[#o + 1] = id .. ' ' .. (g.moveDuration or 0) end return table.concat(o, ' ')").decode().split()
        for gid, v in zip(md[0::2], md[1::2]):
            if float(v) > 0 and prevmd.get(gid, 0) <= 0:
                m = next(m for m in plan if m["id"] == gid)
                sidesteps.append((round(s.t, 1), f"#{m['k']}", f"{s.pos(gid)[0]:.0f},{s.pos(gid)[1]:.0f}", f"to-spot {math.dist(s.pos(gid), (m['sx'], m['sy'])):.0f}"))
            prevmd[gid] = float(v)
        if step % 4 == 0:
            pos = {m["id"]: s.pos(m["id"]) for m in plan}
            now = set()
            ids = sorted(pos)
            for i in range(len(ids)):
                for j in range(i + 1, len(ids)):
                    if math.dist(pos[ids[i]], pos[ids[j]]) < 25:
                        now.add((ids[i], ids[j]))
            touch += len(now - prev)
            prev = now
            f = {"t": s.t, "goons": [], "doors": [], "lines": [], "text": ""}
            for m in plan:
                gx, gy = pos[m["id"]]
                b = s.goons[m["id"]]
                vx, vy = b.linearVelocity
                spd = math.hypot(vx, vy) * 30
                col = COLS[(m["k"] - 1) % len(COLS)]
                ang = math.degrees(float(s.L.run(f'local g = SIM.byId["{m["id"]}"] return tostring(g.viewAngle or 0)').decode()))
                f["goons"].append((m["id"], gx, gy, ang, spd, col + (255,), f"#{m['k']} {m['post']}", {"weapon": s.weapons.get(m["id"], "mini_uzi") if hasattr(s, "weapons") else "mini_uzi",
                                                                                                  "move": math.degrees(math.atan2(vy, vx)) if spd > 20 else None}))
                pts = m["path"]
                for (ax, ay), (bx, by) in zip(pts, pts[1:]):
                    f["lines"].append((ax, ay, bx, by, col + (110,)))
                f["lines"].append((m["sx"] - 6, m["sy"] - 6, m["sx"] + 6, m["sy"] + 6, (255, 120, 200, 255)))
                f["lines"].append((m["sx"] - 6, m["sy"] + 6, m["sx"] + 6, m["sy"] - 6, (255, 120, 200, 255)))
            f["text"] = "order " + " ".join(f"#{m['k']}{'+%.2gs' % m['delay'] if m['delay'] else ''}" for m in plan)
            frames.append(f)
    simmod.Contacts.BeginContact = orig
    left = [(m["id"], round(math.dist(s.pos(m["id"]), (m["sx"], m["sy"])))) for m in plan if math.dist(s.pos(m["id"]), (m["sx"], m["sy"])) > 20]
    out = house.HERE.parent / "out" / f"approach_{mp}.mp4"
    render.render(mp, frames, s.bbox, out, title=f"{mp} move-in")
    print(f"== {mp}: {len(plan)} goons, contacts {len(contacts)}, touches(<25px) {touch}, not at spot after {T:.0f}s: {left} -> {out}")
    for m in plan:
        print(f"  #{m['k']} {m['id']:10s} {m['post']:6s} walk {m['len']:4.0f}px  delay {m['delay']:.2f}s  arrive {m['arrive']:.1f}s  planned clash {m['clash']}")
    for c in contacts:
        print("  contact", *c)
    print(f"  side-steps {len(sidesteps)}")
    for c in sidesteps:
        print("  sidestep", *c)


if __name__ == "__main__":
    for mp in sys.argv[1:] or list(CASES):
        run(mp)
