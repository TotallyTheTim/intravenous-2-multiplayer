"""House clearing, simulated headless and rendered to MP4 (Patrol Squads, Tim 2026-11-23).

The plan comes from the mod's own files/houses.lua (run in the game's LuaJIT); this plays the room-clearing drill:
  0 s   "player in this house" -> push scheduled: 1 in 4 isolates the entrance from outside, the rest stack on one
        side of the door, tight to the wall
  push  everyone stacked (or 12 s): door opens, #1-#4 go through 0.5 s apart along the entry wall to their points
        of domination, hold 1 s with sectors covered, room clear
  next  the team stacks on the next door, a pair enters (pairs leapfrog), the rest hold the hallway facing back
Movement: A* on the tile grid at run speed (80 px/s). No combat, no physics.

Run: py -3.12 bench/houses_sim.py <map> [--list] [--building=N] [--team=4] [--out=NAME]
"""
import ctypes, heapq, json, math, pathlib, subprocess, sys, tempfile

from PIL import Image, ImageDraw, ImageFont

HERE = pathlib.Path(__file__).parent
GAME = r"C:\Program Files (x86)\Steam\steamapps\common\Intravenous 2"
RUN = 80.0  # px/s, goon run speed
DEBUG = '--debug' in sys.argv
FPS = 15
SCALE = 2
STACK_TIMEOUT = 30.0  # s: a safety net only; the door waits for the slowest goon
DOOR_OPEN = 0.6

DRIVER = r"""
local H = assert(loadstring(HOUSES_SRC, "@houses.lua"))()
local rows, pf, W = MAP.rows, MAP.pf, MAP.width
local function ch(t, i) local cx = i % W local cy = (i - cx) / W local r = t[cy + 1] return r and r:sub(cx + 1, cx + 1) or " " end
local m = { W = W, H = MAP.height, tile = 16, doors = MAP.doors,
  walk = function(i) local c = ch(rows, i) local p = ch(pf, i) return c ~= " " and c ~= "#" and (p == "0" or p == "1" or p == "3" or p == "4") end,
  window = function(i) local p = ch(pf, i) return p == "5" or p == "6" end,
  low = function(i) return ch(pf, i) == "7" end,
  void = function(i) return ch(rows, i) == " " end }
local B = H.build(m)
local function enc(v)
  local t = type(v)
  if t == "number" then return string.format("%.6g", v) elseif t == "string" then return string.format("%q", v)
  elseif t == "boolean" then return tostring(v) elseif t == "nil" then return "null" end
  local n = #v
  if n > 0 or next(v) == nil then local o = {} for i = 1, n do o[i] = enc(v[i]) end return "[" .. table.concat(o, ",") .. "]" end
  local o = {} for k, x in pairs(v) do o[#o + 1] = string.format("%q", tostring(k)) .. ":" .. enc(x) end return "{" .. table.concat(o, ",") .. "}"
end
local out = { buildings = {}, stats = B.stats }
for _, b in ipairs(B.buildings) do
  local x0, y0, x1, y1 = 1e9, 1e9, -1e9, -1e9
  local rooms = {}
  for _, r in ipairs(b.rooms) do
    local tl = {}
    for _, i in ipairs(r.tiles) do local x, y = B.g.centre(i) x0, y0, x1, y1 = math.min(x0, x), math.min(y0, y), math.max(x1, x), math.max(y1, y) tl[#tl + 1] = i end
    rooms[#rooms + 1] = { id = r.id, tiles = tl }
  end
  local ens = {} for _, e in ipairs(b.entrances) do ens[#ens + 1] = { x = e.door.x, y = e.door.y, ox = e.ox, oy = e.oy } end
  out.buildings[#out.buildings + 1] = { id = b.id, tiles = b.tiles, rooms = rooms, entrances = ens, windows = b.windows,
    links = #b.links, bbox = { x0, y0, x1, y1 } }
end
if PICK then
  local b = B.buildings[PICK]
  local plan = H.plan(B, b, TEAM, 0, 0)
  local last = plan.rooms[#plan.rooms]
  plan.playerX, plan.playerY = last.cx, last.cy -- the player: in the last room to clear
  out.plan = plan
end
RESULT = enc(out)
"""


def to_lua(v):
    if isinstance(v, bool):
        return "true" if v else "false"
    if v is None:
        return "nil"
    if isinstance(v, (int, float)):
        return repr(v)
    if isinstance(v, str):
        return json.dumps(v)
    if isinstance(v, list):
        return "{" + ",".join(to_lua(x) for x in v) + "}"
    return "{" + ",".join(f"[{json.dumps(str(k))}]={to_lua(x)}" for k, x in v.items()) + "}"


def run_lua(data, pick=None, team=None):
    src = ("local MAP = " + to_lua({k: data[k] for k in ("rows", "pf", "width", "height", "doors")})
           + "\nlocal HOUSES_SRC = " + json.dumps((HERE.parent / "files" / "houses.lua").read_text(encoding="utf-8"))
           + "\nlocal PICK = " + to_lua(pick) + "\nlocal TEAM = " + to_lua(team or []) + "\n" + DRIVER).encode()
    lj = ctypes.CDLL(GAME + r"\lua51.dll")
    lj.luaL_newstate.restype = ctypes.c_void_p
    lj.luaL_openlibs.argtypes = [ctypes.c_void_p]
    lj.luaL_loadbuffer.argtypes = [ctypes.c_void_p, ctypes.c_char_p, ctypes.c_size_t, ctypes.c_char_p]
    lj.lua_pcall.argtypes = [ctypes.c_void_p, ctypes.c_int, ctypes.c_int, ctypes.c_int]
    lj.lua_tolstring.restype = ctypes.c_char_p
    lj.lua_tolstring.argtypes = [ctypes.c_void_p, ctypes.c_int, ctypes.c_void_p]
    lj.lua_getfield.argtypes = [ctypes.c_void_p, ctypes.c_int, ctypes.c_char_p]
    L = lj.luaL_newstate()
    lj.luaL_openlibs(L)
    if lj.luaL_loadbuffer(L, src, len(src), b"@houses_sim") or lj.lua_pcall(L, 0, 0, 0):
        raise SystemExit("LUA FAIL " + lj.lua_tolstring(L, -1, None).decode())
    lj.lua_getfield(L, -10002, b"RESULT")  # LUA_GLOBALSINDEX
    return json.loads(lj.lua_tolstring(L, -1, None).decode())


class Grid:
    def __init__(self, d):
        self.rows, self.pf, self.W = d["rows"], d["pf"], d["width"]

    def ch(self, t, cx, cy):
        r = t[cy] if 0 <= cy < len(t) else ""
        return r[cx] if 0 <= cx < len(r) else " "

    def walk(self, cx, cy):
        return self.ch(self.rows, cx, cy) not in " #" and self.ch(self.pf, cx, cy) in "0134"

    def path(self, ax, ay, bx, by, avoid=None, strict=False, extra=None):
        s, g = (math.ceil(ax / 16), math.ceil(ay / 16)), (math.ceil(bx / 16), math.ceil(by / 16))
        if not self.walk(*g):
            return [(bx, by)]
        openq, came, cost = [(0, s)], {s: None}, {s: 0}
        while openq:
            _, cur = heapq.heappop(openq)
            if cur == g:
                break
            for dx in (-1, 0, 1):
                for dy in (-1, 0, 1):
                    n = (cur[0] + dx, cur[1] + dy)
                    # avoided tiles (inside / window fronts) - except right around the start: a goon standing in
                    # one must be able to walk out of it (else no path and he'd go straight across)
                    if avoid and n[1] * self.W + n[0] in avoid and abs(n[0] - s[0]) + abs(n[1] - s[1]) > 2:
                        continue
                    if (dx or dy) and self.walk(*n) and (dx == 0 or dy == 0 or (self.walk(cur[0] + dx, cur[1]) and self.walk(cur[0], cur[1] + dy))):
                        c = cost[cur] + (1.414 if dx and dy else 1) + (extra.get(n[1] * self.W + n[0], 0) if extra else 0)
                        if c < cost.get(n, 1e9):
                            cost[n], came[n] = c, cur
                            heapq.heappush(openq, (c + math.hypot(g[0] - n[0], g[1] - n[1]), n))
        if g not in came:
            return None if strict else [(bx, by)]
        out, n = [], g
        while n:
            out.append((n[0] * 16 - 8, n[1] * 16 - 8))
            n = came[n]
        out.reverse()
        out[-1] = (bx, by)
        return out


class Goon:
    def __init__(self, gid, x, y, gun, role):
        self.id, self.x, self.y, self.gun, self.role = gid, x, y, gun, role
        self.path, self.arrived, self.wait = [], True, 0.0
        self.face, self.end_face, self.n, self.task = 0.0, None, 0, ""
        self.pause = 0.0  # s stopped to look through a window on the way

    def go(self, grid, x, y, delay=0.0, face=None, task="", avoid=None, via=None, extra=None):
        if via:  # through this point first (the doorway: run straight through, no corner cutting)
            self.path = grid.path(self.x, self.y, via[0], via[1], avoid) + grid.path(via[0], via[1], x, y, avoid)
        else:
            # avoid if there's a way round, else the plain way (never a straight line through walls)
            self.path = (avoid and grid.path(self.x, self.y, x, y, avoid, strict=True, extra=extra)) or grid.path(self.x, self.y, x, y, extra=extra)
        self.arrived, self.wait = False, delay
        self.end_face, self.task = face, task

    def step(self, dt):
        if self.pause > 0:
            self.pause -= dt
            return
        if self.wait > 0:
            self.wait -= dt
            return
        left = RUN * dt
        while self.path and left > 0:
            tx, ty = self.path[0]
            d = math.hypot(tx - self.x, ty - self.y)
            if d <= left:
                self.x, self.y, left = tx, ty, left - d
                self.path.pop(0)
            else:
                self.face = math.atan2(ty - self.y, tx - self.x)
                self.x += (tx - self.x) / d * left
                self.y += (ty - self.y) / d * left
                left = 0
        if not self.path:
            self.arrived = True
            if self.end_face:
                self.face = math.atan2(self.end_face[1], self.end_face[0])


ENTRY_GAP = 0.6  # s between men through the door (as in game: 24 px bodies can't overlap)
BODY = 24  # px: bodies push apart below this (the game's hitbox)
DOM_HOLD = 1.0  # s on the points of domination before "clear"
RESTACK_TIMEOUT = 12.0
WIN_WALK = 450  # px of walking at most for the window team to its next window (no trips around the block)
FOV, SIGHT = math.radians(100), 340  # a goon's look
STALE = 15.0  # s for a seen tile to go from green to orange
PASS_CHECK = 28  # px: walking this close past a window of an unchecked room = stop and look in
WINDOW_LOOK = 1.0  # s
LARGE_TILES = 60  # a cleared room this big keeps one goon in it when the team has people to spare


class Sight:
    """Who sees which building tile, and when it was last seen (the sim's green -> orange)."""

    def __init__(self, d, b):
        self.d, self.W = d, d["width"]
        self.grid = Grid(d)
        self.inside = {i for r in b["rooms"] for i in r["tiles"]}
        self.last = {}
        self.door_tiles = {}
        for dd in d["doors"]:
            if dd.get("door") and not dd.get("garage"):
                a = dd.get("angle") or 0
                for s in range(-20, 21, 8):
                    x, y = dd["x"] + math.cos(a) * s, dd["y"] + math.sin(a) * s
                    self.door_tiles[math.ceil(y / 16) * self.W + math.ceil(x / 16)] = dd.get("id")

    def opaque(self, i, opened):
        if i in self.door_tiles:
            return self.door_tiles[i] not in opened
        cx, cy = i % self.W, i // self.W
        c, p = self.grid.ch(self.d["rows"], cx, cy), self.grid.ch(self.d["pf"], cx, cy)
        return c == " " or (c == "#" and p not in "56") or p in "2"

    def look(self, x, y, ang, t, opened):
        rays = int(FOV / math.radians(4))
        for k in range(rays + 1):
            a = ang - FOV / 2 + FOV * k / rays
            dx, dy = math.cos(a), math.sin(a)
            for dist in range(6, SIGHT, 7):
                px, py = x + dx * dist, y + dy * dist
                i = math.ceil(py / 16) * self.W + math.ceil(px / 16)
                if self.opaque(i, opened):
                    break
                if i in self.inside:
                    self.last[i] = t


def path_len(grid, ax, ay, bx, by, avoid=None, extra=None):
    pts = grid.path(ax, ay, bx, by, avoid, strict=True, extra=extra)
    if not pts:
        return 1e9  # can't get there that way
    total, px, py = 0.0, ax, ay
    for x, y in pts:
        total += math.hypot(x - px, y - py)
        px, py = x, y
    return total if math.hypot(pts[-1][0] - bx, pts[-1][1] - by) < 20 else 1e9


HOLD_CAND = 40  # candidate spots tried per hallway hold (nearest the rooms still to clear)


def simulate(d, b, plan, team):
    """The clear as per-room jobs (Tim 2026-11-24): every uncleared room whose hallway is cleared can be started; each
    needs its own team (2, a small room #1 + a cover man, the first room up to 4); free goons start as many rooms at once
    as they can fill. Goons not in a job hold the hallways from the spots (and one fixed aim) that keep the most of
    the uncleared rooms in sight; the outside holders come in to do this once the entrance room is clear.
    Returns frames: (t, goons, opened door ids, caption, last-seen copy, uncleared room indexes)."""
    grid = Grid(d)
    sight = Sight(d, b)
    W = d["width"]
    goons = {t["id"]: Goon(t["id"], t["x"], t["y"], t["gun"], "entry") for t in team}
    rooms = plan["rooms"]
    R = len(rooms)
    idx_of = {rm["room"]: j for j, rm in enumerate(rooms)}
    from_idx = [idx_of.get(rm.get("from")) for rm in rooms]
    room_tiles = {r["id"]: set(r["tiles"]) for r in b["rooms"]}
    views = [set(rm.get("view") or []) for rm in rooms]
    outside_only = sight.inside | set(sight.door_tiles)
    holders = [h["who"] for h in plan["hold"]]
    wteam = list(plan.get("windowTeam") or [])
    inside = [s["who"] for s in plan["stack"]]
    for w in holders:
        goons[w].role = "hold"
    for w in wteam:
        goons[w].role = "window"
    cleared, jobs, keepers, opened = set(), {}, set(), []
    t, frames, events = 0.0, [], []
    state = {"caption": "Player seen inside: push scheduled. Isolate the entrance, stack on one side of the door",
             "holds_dirty": False, "win_job": None, "win_targets": {}, "trespass": set(), "aimed": set()}
    events.append((0.0, state["caption"]))

    def log(text):
        events.append((t, text))
        return text

    def tile(x, y):
        return math.ceil(y / 16) * W + math.ceil(x / 16)

    def uncleared():
        return [j for j in range(R) if j not in cleared]

    def blocked(allow=None):
        """Rooms not cleared yet: nobody walks through them (a job's own room is allowed to its entrants)."""
        out = set()
        for j in uncleared():
            if j != allow:
                out |= room_tiles.get(rooms[j]["room"], set())
        return out

    def view_cost():
        cost = {}
        for j in uncleared():
            ws = rooms[j].get("windows") or []
            for i in views[j]:
                x, y = (i % W) * 16 - 8, (i // W) * 16 - 8
                near = min((math.hypot(x - w["x"], y - w["y"]) for w in ws), default=260)
                cost[i] = max(cost.get(i, 0), 2 + 10 * max(0.0, 1 - near / 260))
        return cost

    def danger():
        return sight.door_tiles.keys() | set().union(*[views[j] for j in uncleared()]) if uncleared() else None

    def need(j, avail):
        if rooms[j].get("small"):
            return min(2, avail)
        if j == 0:
            return min(4, avail)
        return min(2, avail)

    # ---------------------------------------------------------------- jobs (one per room being cleared)
    def new_job(j, members):
        rm = rooms[j]
        spots = rm["stack"] or ([{"x": s["x"], "y": s["y"], "fx": s["fx"], "fy": s["fy"]} for s in sorted(plan["stack"], key=lambda s: s["n"])]
                                if j == 0 else [{"x": rm["dx"] - rm["inX"] * 24, "y": rm["dy"] - rm["inY"] * 24, "fx": rm["inX"], "fy": rm["inY"]}])
        job = {"k": j, "members": list(members), "phase": "stack", "tp": t, "entrants": [],
               "st": {"spots": [dict(s) for s in spots], "owner": {}, "order": [], "next": 0.0}}
        jobs[j] = job
        for w in members:
            goons[w].n, goons[w].task = 0, "stack"
        grow(job)
        if wteam and state["win_job"] is None and rm.get("windows"):
            window_plan(job)
        log(f"Room {j + 1}: {len(members)} assigned ({', '.join(members)})")
        state["holds_dirty"] = True
        return job

    def grow(job):
        st = job["st"]
        spots = st["spots"]
        want_in = tile(spots[0]["x"], spots[0]["y"]) in sight.inside
        no_go = blocked()  # never queue in a room that isn't cleared (a narrow hall: straight back is the next room)
        tries = 0
        while len(spots) < len(job["members"]) and tries < 40:
            tries += 1
            base = spots[(tries - 1) % len(spots)]
            for back in (32, 64, 96):
                x, y = base["x"] - base["fx"] * back, base["y"] - base["fy"] * back
                if grid.walk(math.ceil(x / 16), math.ceil(y / 16)) and (tile(x, y) in sight.inside) == want_in and tile(x, y) not in no_go \
                        and all(math.hypot(o["x"] - x, o["y"] - y) > 24 for o in spots):
                    spots.append({"x": x, "y": y, "fx": base["fx"], "fy": base["fy"]})
                    break
        while len(spots) < len(job["members"]):
            spots.append(dict(spots[-1]))

    def stack_update(job):
        st = job["st"]
        if t < st["next"]:
            return
        st["next"] = t + 0.25
        mine = set(st["owner"].values())
        door = st["spots"][0]
        for w in sorted((w for w in job["members"] if w not in mine), key=lambda w: math.hypot(goons[w].x - door["x"], goons[w].y - door["y"])):
            free = [s_i for s_i in range(len(st["spots"])) if s_i not in st["owner"]]
            if not free:
                break
            s_i = min(free, key=lambda s_i: math.hypot(goons[w].x - st["spots"][s_i]["x"], goons[w].y - st["spots"][s_i]["y"]))
            st["owner"][s_i] = w
            s = st["spots"][s_i]
            # outside (the front door's stack): round windows' views and doors too; inside: just the uncleared rooms
            av = blocked() if tile(s["x"], s["y"]) in sight.inside else (danger() or set()) | blocked()
            goons[w].go(grid, s["x"], s["y"], face=(s["fx"], s["fy"]), task="stack", avoid=av)
        for w in st["owner"].values():
            if goons[w].arrived and goons[w].task == "stack" and w not in st["order"]:
                st["order"].append(w)
        for n_i, w in enumerate(st["order"]):
            goons[w].n = n_i + 1

    def stacked(job):
        return [w for w in job["st"]["order"] if goons[w].arrived and goons[w].task == "stack"]

    def window_plan(job):
        """The window pair waits beside a window of this job's room (back to the wall), peeks as its door opens."""
        rm = rooms[job["k"]]
        free = list(rm.get("windows") or [])
        avoid, extra = outside_only | blocked(), view_cost()
        targets = {}
        for w in wteam:
            g = goons[w]
            best = None
            for s in free:
                for rdy in s.get("ready") or [{"x": s["rx"], "y": s["ry"]}]:
                    L = path_len(grid, g.x, g.y, rdy["x"], rdy["y"], avoid)
                    if L <= WIN_WALK and (best is None or L < best[0]):
                        best = (L, s, rdy)
            if best:
                free.remove(best[1])
                s, rdy = best[1], best[2]
                g.go(grid, rdy["x"], rdy["y"], face=(-s["fx"], -s["fy"]), task="window ready", avoid=avoid, extra=extra)
                targets[w] = s
        if targets:
            state["win_job"], state["win_targets"] = job["k"], targets
            job["win_t0"] = t
            log(f"window team: ready beside room {job['k'] + 1}'s windows")

    def window_ready(job):
        if state["win_job"] != job["k"]:
            return True
        if t - job.get("win_t0", t) > 10:
            return True
        return all(goons[w].arrived for w in state["win_targets"])

    def go_job(job):
        j = job["k"]
        rm = rooms[j]
        ents = stacked(job)[:need(j, len(job["members"]))] or [job["members"][0]]
        job["entrants"] = ents
        dom = rm["dom"] or [{"x": rm["cx"], "y": rm["cy"], "fx": 1, "fy": 0}]
        ux, uy = -rm["inY"], rm["inX"]

        def side(x, y):
            return 1 if (x - rm["dx"]) * ux + (y - rm["dy"]) * uy >= 0 else -1

        assign = {}
        pts = list(dom[:2])
        g1 = goons[ents[0]]
        far = [p for p in pts if side(p["x"], p["y"]) != side(g1.x, g1.y)]
        assign[ents[0]] = far[0] if far else pts[0]
        rest = [p for p in pts if p is not assign[ents[0]]]
        if len(ents) > 1:
            assign[ents[1]] = rest[0] if rest else None
        for e_i, w in enumerate(ents[2:4]):
            lead = assign.get(ents[e_i])
            short = [p for p in dom[2:] if lead and side(p["x"], p["y"]) == side(lead["x"], lead["y"])]
            assign[w] = short[0] if short else (dom[2 + e_i] if 2 + e_i < len(dom) else None)
        via = (rm["dx"] + rm["inX"] * 10, rm["dy"] + rm["inY"] * 10)
        extras = 0
        for e_i, w in enumerate(ents):
            g = goons[w]
            g.pause = 0
            if rm.get("small") and e_i == 1:
                sd = side(g.x, g.y)
                cx, cy = rm["dx"] - rm["inX"] * 18 + ux * sd * 20, rm["dy"] - rm["inY"] * 18 + uy * sd * 20
                if not grid.walk(math.ceil(cx / 16), math.ceil(cy / 16)):
                    cx, cy = g.x, g.y
                g.go(grid, cx, cy, delay=DOOR_OPEN + ENTRY_GAP, face=(rm["cx"] - cx, rm["cy"] - cy), task="#2 dominate")
                continue
            p = assign.get(w)
            if not p:
                sd = 1 if extras % 2 == 0 else -1
                extras += 1
                p = {"x": rm["dx"] + rm["inX"] * 30 + ux * sd * 26, "y": rm["dy"] + rm["inY"] * 30 + uy * sd * 26, "fx": dom[0]["fx"], "fy": dom[0]["fy"]}
            g.go(grid, p["x"], p["y"], delay=DOOR_OPEN + ENTRY_GAP * e_i, face=(p["fx"], p["fy"]), task=f"#{e_i + 1} dominate", via=via,
                 avoid=blocked(allow=j))
        if state["win_job"] == j:
            for w, s in state["win_targets"].items():
                gw = goons[w]
                step = math.hypot(s["x"] - gw.x, s["y"] - gw.y) / RUN
                gw.go(grid, s["x"], s["y"], delay=max(0.0, DOOR_OPEN - step), face=(s["fx"], s["fy"]), task="window", avoid=outside_only)
        opened.append(rm["door"])
        # the rest of the job's team waits where it stacked (cover), they're released when the room is clear
        job["phase"], job["tp"] = "entering", t
        log(f"Room {j + 1}/{R}: " + ", ".join(f"#{e_i + 1} {w}" for e_i, w in enumerate(ents)) + " in"
            + (" + window team looks in" if state["win_job"] == j else ""))

    def finish_job(job):
        j = job["k"]
        cleared.add(j)
        del jobs[j]
        log(f"Room {j + 1} clear")
        if state["win_job"] == j:
            state["win_job"], state["win_targets"] = None, {}
        if j == 0:  # the entrance room is clear: the outside holders come in to hold the hallways
            for w in holders:
                goons[w].task = "idle"
                inside.append(w)
            if holders:
                log("Holders come inside to hold the hallways")
        # a large room keeps one of its entrants if there are people to spare
        free_after = len(idle()) + len(job["members"])
        nxt = [r_j for r_j in frontier()]
        want = sum(need(r_j, 99) for r_j in nxt[:1])
        if rooms[j].get("tiles", 0) >= LARGE_TILES and free_after - 1 >= max(2, want):
            w = next((w for w in job["entrants"] if goons[w].task.endswith("dominate")), None)
            if w:
                keepers.add(w)
                goons[w].task = "keep"
                log(f"   {w} stays in room {j + 1} (large)")
        for w in job["members"]:
            if w not in keepers:
                goons[w].task = "idle"
        state["holds_dirty"] = True

    def idle():
        busy = {w for jb in jobs.values() for w in jb["members"]} | keepers | set(wteam)
        return [w for w in inside if w not in busy]

    def frontier():
        return [j for j in range(R) if j not in cleared and j not in jobs and (j == 0 or from_idx[j] in cleared)]

    def schedule():
        for j in frontier():
            avail = idle()
            if j != 0 and 0 not in cleared:
                break
            req = need(j, len(avail))
            if req == 0 or (len(avail) < need(j, 99) and jobs):  # not enough for this room: wait for a team to free up
                continue
            if len(avail) < 1:
                break
            door = (rooms[j]["dx"], rooms[j]["dy"])
            team_j = sorted(avail, key=lambda w: math.hypot(goons[w].x - door[0], goons[w].y - door[1]))[:req]
            new_job(j, team_j)

    # ---------------------------------------------------------------- hallway holds: best cover, one fixed aim
    def best_holds(n):
        if n <= 0:
            return []
        opened_set = set(opened)
        weight = {}
        for j in uncleared():
            wgt = 0.5 if j in jobs else 2.0
            for i in room_tiles.get(rooms[j]["room"], set()):
                weight[i] = wgt
        if not weight:
            return []
        cand = []
        for j in cleared:
            for i in room_tiles.get(rooms[j]["room"], set()):
                cx, cy = i % W, i // W
                if all(grid.walk(cx + ox, cy + oy) for ox, oy in ((1, 0), (-1, 0), (0, 1), (0, -1))):
                    x, y = cx * 16 - 8, cy * 16 - 8
                    if all(math.hypot(x - dd["x"], y - dd["y"]) >= 40 for dd in d["doors"]):
                        near = min(math.hypot(x - rooms[u]["dx"], y - rooms[u]["dy"]) for u in uncleared())
                        cand.append((near, x, y))
        cand.sort()
        cand = cand[:HOLD_CAND]
        covered, out = set(), []
        for _ in range(n):
            best = None
            for _, x, y in cand:
                if any(math.hypot(x - o["x"], y - o["y"]) < 36 for o in out):
                    continue
                for a_i in range(12):
                    a = a_i * math.pi / 6
                    seen = see(x, y, a, opened_set)
                    sc = sum(weight.get(i, 0) for i in seen if i not in covered)
                    if best is None or sc > best[0]:
                        best = (sc, x, y, a, seen)
            if not best or best[0] <= 0:
                break
            covered |= best[4]
            out.append({"x": best[1], "y": best[2], "a": best[3]})
        return out

    def see(x, y, ang, opened_set):
        seen = set()
        for r_i in range(21):
            a = ang - FOV / 2 + FOV * r_i / 20
            dx, dy = math.cos(a), math.sin(a)
            for dist in range(8, SIGHT, 8):
                i = tile(x + dx * dist, y + dy * dist)
                if sight.opaque(i, opened_set):
                    break
                seen.add(i)
        return seen

    def place_holds():
        state["holds_dirty"] = False
        free = [w for w in idle() if 0 in cleared or w not in holders]
        free = [w for w in free if not (j0_waiting() and w in holders)]
        spots = best_holds(len(free))
        for s in spots:
            if not free:
                break
            w = min(free, key=lambda w: math.hypot(goons[w].x - s["x"], goons[w].y - s["y"]))
            free.remove(w)
            goons[w].go(grid, s["x"], s["y"], face=(math.cos(s["a"]), math.sin(s["a"])), task="hallway", avoid=blocked())
        if spots:
            log(f"   hallway holds: {len(spots)} placed for the best cover")

    def j0_waiting():
        return 0 not in cleared

    for h in plan["hold"]:
        goons[h["who"]].go(grid, h["x"], h["y"], face=(h["aimX"] - h["x"], h["aimY"] - h["y"]), task="isolate", avoid=danger())
    schedule()

    while t < 300:
        dt = 1 / FPS
        un = uncleared()
        for g in goons.values():
            if not g.arrived and g.wait <= 0 and not g.task.startswith("#") and g.task != "window":
                here = tile(g.x, g.y)
                for j in un:
                    if (g.id, j) not in state["aimed"] and here in views[j]:
                        state["aimed"].add((g.id, j))
                        ws = rooms[j].get("windows") or [{"x": rooms[j]["cx"], "y": rooms[j]["cy"]}]
                        wn = min(ws, key=lambda w: math.hypot(w["x"] - g.x, w["y"] - g.y))
                        g.aim_at = (wn["x"], wn["y"], j)
            g.step(dt)
            if getattr(g, "aim_at", None):
                ax, ay, j = g.aim_at
                if g.arrived or j in cleared or tile(g.x, g.y) not in views[j]:
                    g.aim_at = None
                else:
                    g.face = math.atan2(ay - g.y, ax - g.x)
        # nobody in a room that isn't cleared, except that room's entrants once they're going in
        for g in goons.values():
            here = tile(g.x, g.y)
            for j in un:
                jb = jobs.get(j)
                if here in room_tiles.get(rooms[j]["room"], set()) and not (jb and jb["phase"] != "stack" and g.id in jb["entrants"]):
                    if (g.id, j) not in state["trespass"]:
                        state["trespass"].add((g.id, j))
                        log(f"   !! {g.id} ({g.task}) is in room {j + 1} before it's cleared")
                        if DEBUG:
                            log(f"      at {g.x:.0f},{g.y:.0f} path {[(round(p[0]), round(p[1])) for p in g.path[:6]]} end {g.path[-1] if g.path else None}")
        ids = list(goons)
        no_go = blocked()  # a shove never puts anyone into a room that isn't cleared (entrants excepted)
        for a_i in range(len(ids)):
            for b_i in range(a_i + 1, len(ids)):
                A, Bg = goons[ids[a_i]], goons[ids[b_i]]
                dx, dy = Bg.x - A.x, Bg.y - A.y
                dist = math.hypot(dx, dy)
                if 0.01 < dist < BODY and tile(A.x, A.y) not in sight.door_tiles and tile(Bg.x, Bg.y) not in sight.door_tiles:
                    push = (BODY - dist) / 8 / dist
                    for g, sgn in ((A, -1), (Bg, 1)):
                        nx, ny = g.x + sgn * dx * push, g.y + sgn * dy * push
                        if grid.walk(math.ceil(nx / 16), math.ceil(ny / 16)) and (tile(nx, ny) not in no_go or g.task.startswith("#")):
                            g.x, g.y = nx, ny
        for g in goons.values():
            sight.look(g.x, g.y, g.face, t, set(opened))
        # jobs
        for jb in list(jobs.values()):
            if jb["phase"] == "stack":
                stack_update(jb)
                ready = stacked(jb)
                limit = STACK_TIMEOUT if jb["k"] == 0 else RESTACK_TIMEOUT
                if (len(ready) >= len(jb["members"]) and window_ready(jb)) or (t - jb["tp"] >= limit and ready):
                    go_job(jb)
            elif jb["phase"] == "entering" and (all(goons[w].arrived for w in jb["entrants"]) or t - jb["tp"] > 12):
                jb["phase"], jb["tp"] = "dominate", t
            elif jb["phase"] == "dominate" and t - jb["tp"] >= DOM_HOLD:
                finish_job(jb)
                if len(cleared) == R:
                    state["caption"] = log(f"Building clear in {t:.1f} s")
                else:
                    schedule()
        if state["holds_dirty"] and len(cleared) < R:
            schedule()
            place_holds()
        active = ", ".join(f"room {j + 1} ({jb['phase']})" for j, jb in sorted(jobs.items()))
        if len(cleared) < R:
            state["caption"] = f"Clearing: {active or '-'} | cleared {len(cleared)}/{R}"
        frames.append((t, {g.id: (g.x, g.y, g.role, g.face, g.n, g.arrived, g.task) for g in goons.values()},
                       list(opened), state["caption"], dict(sight.last), uncleared()))
        if len(cleared) == R and t - events[-1][0] > 2.0:
            break
        t += dt
    return frames, events


def render(d, b, plan, frames, out_path, title):
    x0, y0, x1, y1 = b["bbox"]
    starts = [(p[0], p[1]) for p in frames[0][1].values()]
    xs = [x0, x1] + [s["x"] for s in plan["stack"]] + [h["x"] for h in plan["hold"]] + [min(max(x, x0 - 420), x1 + 420) for x, _ in starts]
    ys = [y0, y1] + [s["y"] for s in plan["stack"]] + [h["y"] for h in plan["hold"]] + [min(max(y, y0 - 420), y1 + 420) for _, y in starts]
    X0, Y0 = int(min(xs) // 16) - 10, int(min(ys) // 16) - 10  # zoomed out: more of the surroundings
    X1, Y1 = int(max(xs) // 16) + 11, int(max(ys) // 16) + 11
    T = 8 * SCALE
    TOP = 46
    Wimg, Himg = int((X1 - X0) * T), int((Y1 - Y0) * T) + TOP
    Wimg += Wimg % 2
    Himg += Himg % 2
    grid = Grid(d)
    W = d["width"]
    room_of = {i: r["id"] for r in b["rooms"] for i in r["tiles"]}
    base = Image.new("RGB", (Wimg, Himg), (24, 24, 28))
    dr = ImageDraw.Draw(base)

    def tile_rect(cx, cy):
        x, y = (cx - 1 - X0) * T, (cy - 1 - Y0) * T + TOP
        return [x, y, x + T - 1, y + T - 1]

    def P(x, y):
        return ((x / 16 - X0) * T, (y / 16 - Y0) * T + TOP)

    for cy in range(max(0, Y0), Y1):
        for cx in range(max(0, X0), X1):
            c, p = grid.ch(d["rows"], cx, cy), grid.ch(d["pf"], cx, cy)
            if c == " ":
                continue
            inside = (cy * W + cx) in room_of
            col = ((60, 60, 66) if c == "#" else (120, 170, 210) if p in "56" else (95, 90, 80) if p in "27"
                   else (150, 140, 120) if inside else (150, 150, 150))
            dr.rectangle(tile_rect(cx, cy), fill=col)
    font = ImageFont.load_default()
    cols = {"hold": (70, 130, 255), "window": (170, 80, 220), "entry": (240, 90, 40)}
    tmp = pathlib.Path(tempfile.mkdtemp())
    for n, (t, gs, opened, caption, last, kk) in enumerate(frames):
        im = base.copy()
        d2 = ImageDraw.Draw(im, "RGBA")
        danger = set()
        for j_u in kk:  # the rooms not cleared yet
            danger.update(plan["rooms"][j_u].get("view") or [])
        for i in danger:  # where someone in a room not cleared yet can see you through a window
            cx = i % W
            d2.rectangle(tile_rect(cx, (i - cx) // W), fill=(220, 40, 40, 45))
        seen_now, total = 0, len(room_of)
        for i, ts in last.items():
            age = t - ts
            f = min(1.0, age / STALE)
            col = (int(60 + 180 * f), int(200 - 50 * f), int(90 - 50 * f), 120)
            cx = i % W
            d2.rectangle(tile_rect(cx, (i - cx) // W), fill=col)
            seen_now += age < 1.0
        for dd in d["doors"]:
            if not dd.get("door") or dd.get("garage"):
                continue
            a0 = dd.get("angle") or 0
            a = a0 + (math.pi / 2 if dd.get("id") in opened else 0)
            jx, jy = dd["x"] - 24 * math.cos(a0), dd["y"] - 24 * math.sin(a0)
            d2.line([P(jx, jy), P(jx + 48 * math.cos(a), jy + 48 * math.sin(a))], fill=(150, 80, 30), width=3)
        px, py = P(plan["playerX"], plan["playerY"])
        d2.ellipse([px - 5, py - 5, px + 5, py + 5], outline=(255, 0, 255), width=2)
        for gid, (x, y, role, face, num, arrived, task) in gs.items():
            gx, gy = P(x, y)
            col = cols.get(role, (240, 90, 40))
            if arrived and (task in ("isolate", "hallway", "window", "window ready") or "dominate" in task):
                L = 3.2 * T
                d2.polygon([(gx, gy), (gx + L * math.cos(face - 0.45), gy + L * math.sin(face - 0.45)),
                            (gx + L * math.cos(face + 0.45), gy + L * math.sin(face + 0.45))], fill=col + (40,))
            d2.ellipse([gx - 7, gy - 7, gx + 7, gy + 7], fill=col, outline=(0, 0, 0))
            d2.line([gx, gy, gx + 11 * math.cos(face), gy + 11 * math.sin(face)], fill=(0, 0, 0), width=2)
            label = {"hold": "H", "window": "W"}.get(role, str(num) if num else "")
            if task == "hallway":
                label += " hall"
            d2.text((gx + 8, gy - 14), label, fill=(255, 255, 255), font=font)
        d2.rectangle([0, 0, Wimg, TOP - 2], fill=(0, 0, 0))
        d2.text((6, 4), f"{title}   t={t:5.1f}s   in sight now {100 * seen_now // max(1, total)}%  ever seen {100 * len(last) // max(1, total)}%"
                + ("   (2x speed)" if frames[-1][0] > 60 else ""), fill=(255, 255, 255), font=font)
        d2.text((6, 24), caption, fill=(255, 220, 120), font=font)
        im.save(tmp / f"f{n:05d}.png")
    speed = 2 if frames[-1][0] > 60 else 1
    subprocess.run(["ffmpeg", "-y", "-loglevel", "error", "-framerate", str(FPS * speed), "-i", str(tmp / "f%05d.png"),
                    "-c:v", "libx264", "-pix_fmt", "yuv420p", "-crf", "22", "-movflags", "+faststart", str(out_path)], check=True)
    for f in tmp.iterdir():
        f.unlink()
    tmp.rmdir()


GUNS = {"ak47": "RIFLE", "ak107": "RIFLE", "an94": "RIFLE", "ar15": "RIFLE", "famas": "RIFLE", "g36c": "RIFLE", "hk417": "RIFLE",
        "asval": "RIFLE", "mp5": "SMG", "mp5sd": "SMG", "mac10": "SMG", "mini_uzi": "SMG", "ump40": "SMG", "sf19": "SMG",
        "remington_870": "SHOTGUN", "sawn_off": "SHOTGUN", "saiga12k": "SHOTGUN", "m1014": "SHOTGUN", "auto5": "SHOTGUN",
        "sw457s": "SHOTGUN"}


def main():
    args = [a for a in sys.argv[1:] if not a.startswith("--")]
    opt = dict(a[2:].split("=", 1) for a in sys.argv[1:] if a.startswith("--") and "=" in a)
    mp = args[0]
    d = json.loads((HERE / "maps" / f"squad_map_{mp}.json").read_text())
    info = run_lua(d)
    bs = info["buildings"]
    print("stats", info.get("stats"))
    if "--list" in sys.argv or "building" not in opt:
        for b in bs:
            print(f"building {b['id']}: {b['tiles']} tiles, {len(b['rooms'])} rooms, {b['links']} inside doors, "
                  f"{len(b['entrances'])} entrances, {len(b['windows'])} window tiles, bbox {[int(v) for v in b['bbox']]}")
        if "building" not in opt:
            return
    pick = int(opt["building"])
    b = bs[pick - 1]
    n = int(opt.get("team", "4"))
    en = b["entrances"][0]
    # the team: the goons that answered the call. Level goons within 450 px of the entrance, the rest stand in at
    # outdoor spots 180-320 px out (deterministic ring search).
    grid = Grid(d)
    inside = {i for rm in b["rooms"] for i in rm["tiles"]}
    # goons already inside the building don't answer (as in game: the push takes goons outside it)
    cand = sorted(((math.hypot(g["x"] - en["ox"], g["y"] - en["oy"]), g) for g in d["npcs"]
                   if g.get("class") == "goon" and g.get("x") and math.ceil(g["y"] / 16) * d["width"] + math.ceil(g["x"] / 16) not in inside),
                  key=lambda c: c[0])
    team = [{"id": g["id"].replace("goon_", "g"), "x": g["x"], "y": g["y"], "gun": GUNS.get(g.get("weapon") or "", "HANDGUN")}
            for dist, g in cand[:n] if dist <= 450]
    guns = ["RIFLE", "SMG", "SHOTGUN", "SMG", "RIFLE", "HANDGUN"]
    k = 0
    for r in (200, 260, 320, 180):
        for a in range(0, 360, 20):
            if len(team) >= n:
                break
            x, y = en["ox"] + r * math.cos(math.radians(a)), en["oy"] + r * math.sin(math.radians(a))
            cx, cy = math.ceil(x / 16), math.ceil(y / 16)
            if grid.walk(cx, cy) and (cy * d["width"] + cx) not in inside and all(math.hypot(t["x"] - x, t["y"] - y) > 60 for t in team)                     and len(grid.path(x, y, en["ox"], en["oy"])) > 1:
                team.append({"id": f"r{k}", "x": x, "y": y, "gun": guns[k % len(guns)]})
                k += 1
    res = run_lua(d, pick, team)
    plan = res["plan"]
    frames, events = simulate(d, b, plan, team)
    out = HERE / "out" / "houses"
    out.mkdir(parents=True, exist_ok=True)
    name = opt.get("out", f"{mp}_b{pick}")
    title = f"{mp} b{pick}: {len(b['rooms'])} rooms, team {len(team)} ({len(plan['hold'])} hold, {len(plan.get('windowTeam') or [])} window)"
    render(d, b, plan, frames, out / f"{name}.mp4", title)
    for t, e in events:
        print(f"  {t:5.1f}s  {e}")
    print("roles: hold", [h["who"] for h in plan["hold"]], "window", plan.get("windowTeam"), "inside", [s["who"] for s in plan["stack"]])
    for t0 in team:
        print("  start", t0["id"], round(t0["x"]), round(t0["y"]), t0["gun"])
    print(out / f"{name}.mp4")


if __name__ == "__main__":
    main()
