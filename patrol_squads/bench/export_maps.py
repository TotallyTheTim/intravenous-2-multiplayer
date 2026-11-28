"""Export every IV2 + IV1-remaster level for the bench: launch ONE game (it grabs input), load each map, dump grid
(raw pathfinding states), routes, NPCs and doors to bench/maps/squad_map_<id>.json. Game data: never ship/commit.

Run: python bench/export_maps.py [ids...] [--force] [--retry] [--list] [--geo]
  --geo: also dump Box2D bodies + sprite batches to squad_geo_<id>.json (hook installed before the first map loads).
  no ids: every iv1_* / iv2_* map in maps.registeredByID (mod maps excluded).
  Resumable: maps already in bench/maps/export_status.json as ok/skipped are not redone unless --force
  (--retry redoes the failed ones). A map that doesn't load in LOAD_TIMEOUT s is marked failed; a dead game is
  relaunched. The game is killed by its own PID only.
"""
import json, os, pathlib, subprocess, sys, time

HERE = pathlib.Path(__file__).parent
H = HERE.parent.parent / "iv2-harness"
sys.path.insert(0, str(H))
import mp_scenarios as m  # noqa: E402  (agent bridge: m.cmd / m.probe)
from geo_dump import HOOK, GEO  # noqa: E402

GAME = r"C:\Program Files (x86)\Steam\steamapps\common\Intravenous 2"
SAVE = pathlib.Path(os.environ["APPDATA"]) / "intravenous2"
OUT = HERE / "maps"
STATUS = OUT / "export_status.json"
LOAD_TIMEOUT = 120

MAPLIST = r'''local G = COOP.native.G local mp = G.maps local mod = {}
for _, d in ipairs(mp.registeredModMaps or {}) do mod[d.id] = true end
local o = {} for id in pairs(mp.registeredByID) do if not mod[id] then o[#o + 1] = id end end
table.sort(o) G.love.filesystem.write("squad_maplist.txt", table.concat(o, "\n"))'''

DUMP = r'''local G = COOP.native.G local w = G.game.worldObject
local function enc(v)
  local t = type(v)
  if t == "number" then return string.format("%.6g", v) elseif t == "string" then return string.format("%q", v)
  elseif t == "boolean" then return tostring(v) elseif t == "nil" then return "null" end
  local n = #v
  if n > 0 or next(v) == nil then local o = {} for i = 1, n do o[i] = enc(v[i]) end return "[" .. table.concat(o, ",") .. "]" end
  local o = {} for k, x in pairs(v) do o[#o + 1] = string.format("%q", tostring(k)) .. ":" .. enc(x) end return "{" .. table.concat(o, ",") .. "}"
end
local npcs, routes, grid, pf, goonRoutes = {}, {}, nil, nil, 0
for _, n in ipairs(w:getNPCs()) do
  if not n._squadClone then
    grid, pf = grid or n.grid, pf or n.pfGrid
    local r = n.relaxedPatrolRoute
    if r and n.class == "goon" and n.IDLE_STATE == "goon_idle" then goonRoutes = goonRoutes + 1 end
    if r and not routes[r:getID()] then
      local pts, paths = {}, {}
      for i, p in ipairs(r:getIndexes()) do local x, y = p:getPos()
        pts[i] = { x = x, y = y, wait = p:getWaitLength(), look = p:getLookAngle(), waitR = p:getWaitLengthReverse(), lookR = p:getLookAngleReverse() } end
      for i, p in ipairs(r:getPaths() or {}) do local c = {} for k, v in ipairs(p) do c[k] = v end paths[i] = c end
      routes[r:getID()] = { id = r:getID(), circular = r:getCircular() and true or false, points = pts, paths = paths }
    end
    local x, y = n:getPos()
    npcs[#npcs + 1] = { id = n:getID(), class = n.class, x = x, y = y, route = r and r:getID() or nil, idle = n.IDLE_STATE,
      level = n.getExperienceLevel and n:getExperienceLevel() or nil, weapon = n.weapon and n.weapon:getID() or nil,
      idx = n.getPatrolRouteIndex and n:getPatrolRouteIndex() or nil }
  end
end
local fname = "squad_map_" .. w.mapID .. ".json"
if goonRoutes == 0 or not grid then
  G.love.filesystem.write(fname, enc({ map = w.mapID, skipped = "no goon_idle goon with a relaxed patrol route", npcs = #npcs }))
  return
end
local W, Hh = grid._gridWidth, grid.gridHeight
local OB = G.world.PATHFIND_TILE_STATE.OBSTRUCTED
local rows, pfrows = {}, {}
for cy = 0, Hh + 1 do local row, prow = {}, {}
  for cx = 0, W - 1 do local i = cy * W + cx local t = grid.tiles[i]
    local c, p = " ", " " if t and t.id ~= 0 then c = t.wallID ~= 0 and "#" or (pf[i] == OB and "x" or ".") p = tostring(pf[i] or 0) end
    row[#row + 1] = c prow[#prow + 1] = p end
  rows[#rows + 1] = table.concat(row) pfrows[#pfrows + 1] = table.concat(prow) end
local doors = {}
for _, o in ipairs(w:getObjects()) do
  if o.DOOR or o.GARAGE_DOOR then
    local d = { id = o.getID and o:getID() or nil, class = o.class, x = o.initX or o.x, y = o.initY or o.y, cx = o.x, cy = o.y,
      jx = o.jointX, jy = o.jointY, angle = o.angle, closed = o.closedRotation, open = o.openRotation, w = o.width, h = o.height,
      opened = o.opened and true or false, locked = o.locked and true or false, garage = o.GARAGE_DOOR and true or false,
      door = o.DOOR and true or false, invertMove = o.invertMove, moveDist = o.moveDistance, speed = o.moveSpeed }
    pcall(function() if o.setupPFGridIndexLists and not o.pfGridUpdateIndexesCCW then o:setupPFGridIndexLists() end end)
    d.ccw, d.cw, d.cur = o.pfGridUpdateIndexesCCW, o.pfGridUpdateIndexesCW, o.pfGridUpdateIndexes
    doors[#doors + 1] = d
  end
end
-- roofs (indoor floor) + the editor's house areas (polygons), for house clearing
local roof, fg = {}, w.floorTileGrid
for cy = 0, Hh + 1 do local row = {}
  for cx = 0, W - 1 do local t = fg and fg.tiles[cy * W + cx] row[#row + 1] = (t and tonumber(t.roofID) and tonumber(t.roofID) ~= 0) and "1" or "0" end
  roof[#roof + 1] = table.concat(row) end
local houses = {}
for _, o in ipairs(w:getObjects()) do
  if o.polyPoints and o.class and tostring(o.class):find("house") then
    local pts = {} for k, v in ipairs(o.polyPoints) do pts[k] = v end
    houses[#houses + 1] = { id = o.getID and o:getID() or nil, class = o.class, x = o.x, y = o.y, poly = pts }
  end
end
local list = {} for _, r in pairs(routes) do list[#list + 1] = r end
G.love.filesystem.write(fname, enc({ map = w.mapID, tile = 16, width = W, height = Hh, rows = rows, pf = pfrows, routes = list, npcs = npcs, doors = doors, roof = roof, houses = houses }))'''


def ps(cmdline):
    return subprocess.run(["powershell", "-NoProfile", "-Command", cmdline], capture_output=True, text=True).stdout


def game_pids():
    return set(ps("(Get-Process intravenous2 -EA SilentlyContinue).Id").split())


def launch():
    before = game_pids()
    subprocess.Popen([GAME + r"\intravenous2.exe"], cwd=GAME, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
                     creationflags=0x00000008)
    pid = None
    for _ in range(60):
        time.sleep(1)
        new = game_pids() - before
        if new:
            pid = new.pop()
            break
    if not pid:
        raise RuntimeError("game did not start")
    focus(pid)  # a fresh instance stays white until it had focus once
    for _ in range(120):
        if (SAVE / f"coop_alive_{pid}.txt").exists():
            break
        time.sleep(1)
    else:
        kill(pid)
        raise RuntimeError("no co-op heartbeat (agent bridge) from the game")
    time.sleep(4)
    print("game pid", pid, flush=True)
    return pid


def focus(pid):
    subprocess.run(["powershell", "-NoProfile", "-File", str(H / "focus.ps1"), "-ProcId", str(pid)],
                   capture_output=True)


def kill(pid):
    ps(f"Stop-Process -Id {pid} -Force -EA SilentlyContinue")


def load_status():
    return json.loads(STATUS.read_text()) if STATUS.exists() else {}


def save_status(st):
    STATUS.write_text(json.dumps(st, indent=1, sort_keys=True))


def map_list(pid):
    f = SAVE / "squad_maplist.txt"
    f.unlink(missing_ok=True)
    m.cmd(pid, MAPLIST, 1)
    for _ in range(20):
        if f.exists():
            return [i for i in f.read_text().split() if i.startswith(("iv1_", "iv2_"))]
        time.sleep(0.5)
    raise RuntimeError("no map list from the game")


STATEQ = r'''local G = COOP.native.G local w = G.game.worldObject local ls = G.loadingScreen
G.love.filesystem.write("squad_state.json", string.format('{"map":"%s","t":%.2f,"finished":%s}', tostring(w and w.mapID),
  w and G.game.levelTime or -1, tostring(ls and ls.finished or false)))'''


def level_state(pid):
    f = SAVE / "squad_state.json"
    f.unlink(missing_ok=True)
    m.cmd(pid, STATEQ, 0.3)
    for _ in range(15):
        if f.exists():
            try:
                return json.loads(f.read_text())
            except ValueError:
                pass
        time.sleep(0.2)
    return {}


def export_one(pid, mp, geo=False):
    """'ok' / 'skipped: ...' / 'failed: ...'"""
    m.cmd(pid, f'local g = COOP.native.G g.loadingScreen.finished = false COOP.agentContinued = nil COOP.agentMap = nil g.game.loadMap("{mp}")', 1)
    t0, s = time.time(), {}
    while time.time() - t0 < LOAD_TIMEOUT:
        if not m.running(pid):
            raise m.Gone(pid)
        focus(pid)
        m.cmd(pid, 'local ls = COOP.native.G.loadingScreen if ls.finished and not COOP.agentContinued then COOP.agentContinued = true ls:attemptGoToGame() end', 0.8)
        s = level_state(pid)
        if s.get("map") == mp and (s.get("t", 0) > 0.5 or s.get("finished")):
            break
        if time.time() - t0 > 20 and s.get("finished"):  # sits on "Press any key": ask again
            m.cmd(pid, 'COOP.native.G.loadingScreen:attemptGoToGame()', 0.3)
    else:
        return f"failed: not in level after {LOAD_TIMEOUT} s ({s})"
    time.sleep(4)
    f = SAVE / f"squad_map_{mp}.json"
    f.unlink(missing_ok=True)
    m.cmd(pid, f'if COOP.native.G.game.worldObject.mapID ~= "{mp}" then COOP.native.G.love.filesystem.write("squad_map_{mp}.json", "{{\\"wrongmap\\":\\"" .. tostring(COOP.native.G.game.worldObject.mapID) .. "\\"}}") return end ' + DUMP, 3)
    for _ in range(20):
        if f.exists():
            break
        time.sleep(1)
    if not f.exists():
        return "failed: dump wrote nothing"
    data = json.loads(f.read_text(encoding="utf-8", errors="replace"))
    if "wrongmap" in data:
        return f"failed: level is {data['wrongmap']}"
    if "skipped" in data:
        return "skipped: " + data["skipped"]
    (OUT / f.name).write_bytes(f.read_bytes())
    if geo:
        g = SAVE / f"squad_geo_{mp}.json"
        g.unlink(missing_ok=True)
        m.cmd(pid, GEO, 3)
        for _ in range(30):
            if g.exists():
                break
            time.sleep(1)
        if not g.exists():
            return "failed: geo dump wrote nothing"
        time.sleep(1)
        (OUT / g.name).write_bytes(g.read_bytes())
    return f"ok: {len(data['routes'])} routes, {len(data['npcs'])} npcs, {len(data['doors'])} doors"


def main():
    args = [a for a in sys.argv[1:] if not a.startswith("--")]
    force, retry = "--force" in sys.argv, "--retry" in sys.argv
    OUT.mkdir(parents=True, exist_ok=True)
    st = load_status()
    geo = "--geo" in sys.argv
    pid = launch()
    if geo:
        m.cmd(pid, HOOK, 1)
    try:
        ids = args or map_list(pid)
        if "--list" in sys.argv:
            print("\n".join(ids))
            return
        fails = {}
        for mp in ids:
            key = ("geo:" if geo else "") + mp
            prev = st.get(key, "")
            if not force and (prev.startswith(("ok", "skipped")) or (prev.startswith("failed") and not retry)):
                continue
            if "hideout" in mp:
                st[mp] = "skipped: hideout"
                save_status(st)
                continue
            try:
                res = export_one(pid, mp, geo)
            except m.Gone:
                res = "failed: game died"
                pid = None
            except Exception as e:  # noqa: BLE001 - log and go on with the next map
                res = f"failed: {e!r}"
            st[key] = res
            save_status(st)
            print(mp, res, flush=True)
            if res.startswith("failed"):
                fails[mp] = fails.get(mp, 0) + 1
                if pid and m.running(pid):
                    kill(pid)  # a half-loaded level: start clean for the next map
                pid = launch()
                if geo:
                    m.cmd(pid, HOOK, 1)
    finally:
        if pid:
            kill(pid)


if __name__ == "__main__":
    main()
