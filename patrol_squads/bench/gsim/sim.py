"""Goon simulator: the game's own goon movement / state / pathfinder code (LuaJIT bytecode from intravenous2.exe) on
Box2D 2.3 (pybox2d, same engine generation as LOVE 11) with the level's real hitboxes (squad_geo_<map>.json).

    sim = Sim("iv1_3"); g = sim.add("g1", x, y); sim.goto("g1", tx, ty); sim.run(5.0)

Units: LOVE meter = 30 px. Forces from the game are in px units and scaled down like love.physics does.
"""
import json, math, os, pathlib, sys

import Box2D as b2

from lj import Lua, game_file

HERE = pathlib.Path(__file__).parent
MAPS = HERE.parent / "maps"
M = 30.0  # love.physics meter

MODULES = ["engine/extramath", "engine/extratable", "game/entity", "game/objects/objects", "game/actor", "game/actors/goon",
           "engine/pathfinding", "game/pathfinder_thread", "game/pathfinder_thread_shared", "game/multithreaded_pathfinding", "game/path_compute_queue",
           "game/actors/states/npc_states", "game/actors/states/state", "game/actors/states/base_goon_state", "game/actors/states/idle", "game/actors/states/combat",
           "game/actors/states/tasks/state_task", "game/actors/states/tasks/base_state_task",
           "game/actors/states/tasks/get_path_task", "game/actors/states/tasks/interact_door_task", "game/actors/dest_pos_handler",
           "game/objects/map_object", "game/objects/generic_object", "game/objects/door"]

DAMP, PADE = 30.0, True
DOOR_CAT = 10496  # OBJECT + BULLET_HITABLE + MELEE_HITABLE: door leaves (owner is on the fixture, not the body)
DOOR_CLASSES = ("door",)  # garage / sliding / elevator doors: not modelled yet (they stay as dumped)
GOON_CAT, GOON_MASK = 2052, 16837  # from the dump: NPC + BULLET_HITABLE / WALL+NPC+INVISWALL+OBJECT+GRENADE+PHYS_IMPACTABLE


class Contacts(b2.b2ContactListener):
    def __init__(self, sim):
        super().__init__()
        self.sim, self.events = sim, []

    def _ids(self, c):
        return c.fixtureA.userData, c.fixtureB.userData

    def BeginContact(self, c):
        a, b = self._ids(c)
        if a and b and (a in self.sim.goons or b in self.sim.goons):
            n = c.worldManifold.normal
            self.events.append(f"B {a} {b} {n[0]:.5f} {n[1]:.5f}")

    def EndContact(self, c):
        a, b = self._ids(c)
        if a and b and (a in self.sim.goons or b in self.sim.goons):
            self.events.append(f"E {a} {b}")

    def PreSolve(self, c, old):
        a, b = self._ids(c)
        if (a, b) in self.sim.disabled or (b, a) in self.sim.disabled:
            c.enabled = False


class Sim:
    def __init__(self, mp, dt=1 / 60, latency=0, tactics=False):
        self.mp, self.dt, self.t, self.frame = mp, dt, 0.0, 0
        self.map = json.loads((MAPS / f"squad_map_{mp}.json").read_text(encoding="utf-8", errors="replace"))
        self.geo = json.loads((MAPS / f"squad_geo_{mp}.json").read_text(encoding="utf-8", errors="replace"))
        self.goons, self.disabled, self.trace, self.log = {}, set(), [], []
        self.schedule = None  # {goon: (update dt, finishUpdate dt)} for the next frame (calibration replays the game's)
        self.world = b2.b2World(gravity=(0, 0), doSleep=True)
        self.listener = Contacts(self)
        self.world.contactListener = self.listener
        self._static()
        self.L = L = Lua()
        for m in MODULES:
            L.set_global("CH_" + m.replace("/", "_").replace(".", "_"), game_file(m + ".lua"))
        L.run(f"MODULES = {{{','.join(repr(m) for m in MODULES)}}} PATH_LATENCY = {latency} SIM_CPUS = {os.cpu_count() or 8}")
        L.run((HERE / "stubenv.lua").read_text(), "stubenv")
        L.run((HERE / "core.lua").read_text(), "core")
        W, H = self.map["width"], self.map["height"]
        walls = [str(cy * W + cx) for cy, row in enumerate(self.map["rows"]) for cx, ch in enumerate(row) if ch == "#"]
        pf = "".join(row.replace(" ", "0") for row in self.map["pf"])
        L.set_global("__W", " ".join(walls).encode())
        L.set_global("__P", pf.encode())
        r = L.run(f"return SIM.init({W}, {H}, __W, __P)")
        self.log.append(r.decode())
        void = [str(cy * W + cx) for cy, row in enumerate(self.map["rows"]) for cx, ch in enumerate(row) if ch == " "]
        L.set_global("__V", " ".join(void).encode())
        L.run("SIM.void = {} for i in __V:gmatch('%d+') do SIM.void[tonumber(i)] = true end")
        self.doors = {}
        self._doors()
        if tactics:
            files = pathlib.Path(os.environ.get("TACTICS_DIR") or HERE.parent.parent / "files")  # (a checkpoint to compare)
            L.set_global("CH_game_steam_envinit", game_file("game/steam_envinit.lua"))
            L.set_global("CH_tactics", (files / "tactics.lua").read_bytes())
            L.set_global("CH_houses", (files / "houses.lua").read_bytes())
            self.log.append(L.run("return SIM.loadTactics()").decode())
            L.run(self._sight_fx())
            W = self.map["width"]
            roof = [str(cy * W + cx) for cy, row in enumerate(self.map.get("roof", [])) for cx, ch in enumerate(row) if ch == "1"]
            L.run("local t = {} for _, i in ipairs({" + ",".join(roof) + "}) do t[i] = { roofID = 1 } end "
                  "rawset(game.worldObject, 'floorTileGrid', { tiles = t })")
            lamps = [b for b in self.geo["bodies"] if b.get("cls") == "ceiling_lamp"]
            L.run("game._hcLamps = {} for _, p in ipairs({" + ",".join(f"{{{b['x']:.1f},{b['y']:.1f}}}" for b in lamps) +
                  "}) do game._hcLamps[SIM.grid:worldToIndex(p[1], p[2])] = true end")

    def _static(self):
        """Every static fixture from the in-game dump, with its real filter data. Walls (no owner class) -> 'W'."""
        for b in self.geo["bodies"]:
            if b["type"] != "static" or (b.get("cls") or "") in DOOR_CLASSES or (b["fx"] and b["fx"][0]["cat"] == DOOR_CAT):
                continue
            body = self.world.CreateStaticBody(position=(0, 0))
            for f in b["fx"]:
                if f.get("sensor"):
                    continue
                tag = "W" if not b.get("cls") else "O:" + b["cls"]
                if f["t"] == "polygon" and f.get("pts"):
                    p = f["pts"]
                    verts = [(p[i] / M, p[i + 1] / M) for i in range(0, len(p), 2)]
                    shape = b2.b2PolygonShape(vertices=verts)
                elif f["t"] == "circle":
                    shape = b2.b2CircleShape(radius=f["rad"] / M, pos=(f["x"] / M, f["y"] / M))
                else:
                    continue
                body.CreateFixture(shape=shape, friction=f.get("fr", 0.2), restitution=f.get("rest", 0),
                                   categoryBits=f["cat"], maskBits=f["mask"], groupIndex=f.get("group", 0), userData=tag)

    def _doors(self):
        leaves = [b["fx"][0] for b in self.geo["bodies"] if b["fx"] and b["fx"][0]["cat"] == DOOR_CAT]
        for d in self.map["doors"]:
            if d.get("class") not in DOOR_CLASSES or not leaves:
                continue
            f = leaves[0]
            body = self.world.CreateStaticBody(position=(d["cx"] / M, d["cy"] / M), angle=d["angle"])
            body.CreateFixture(shape=b2.b2PolygonShape(box=(d["w"] / 2 / M, d["h"] / 2 / M)), friction=f.get("fr", 0.2),
                               restitution=0, categoryBits=f["cat"], maskBits=f["mask"], userData=d["id"])
            self.doors[d["id"]] = body
            lst = lambda k: " ".join(str(i) for i in (d.get(k) or []))
            self.L.run(f'SIM.addDoor("{d["id"]}", {d["x"]}, {d["y"]}, {d["jx"]}, {d["jy"]}, {d["w"]}, {d["h"]}, {d["closed"]}, {d["open"]}, '
                       f'{"true" if d["opened"] else "false"}, {d["angle"]}, "{lst("cur")}", "{lst("cw")}", "{lst("ccw")}")')

    def add(self, gid, x, y, angle=0.0, speed=80.0):
        # LOVE 11's Box2D damps v *= 1/(1+h*c) (Pade); pybox2d 2.3.10 does v *= 1-h*c. Same result per step when
        # c' = c/(1+h*c) (30 -> 20 at 60 fps). Unverified in game until the speed calibration runs.
        damp = DAMP / (1 + self.dt * DAMP) if PADE else DAMP
        body = self.world.CreateDynamicBody(position=(x / M, y / M), fixedRotation=True, linearDamping=damp)
        body.CreateCircleFixture(radius=12 / M, density=1, friction=0.2, restitution=0,
                                 categoryBits=GOON_CAT, maskBits=GOON_MASK, userData=gid)
        body.mass = 10.0  # setMass(10) after the fixture, like entity.initHitbox
        md = body.massData
        md.mass, md.center, md.I = 10.0, (0, 0), md.I
        body.massData = md
        self.goons[gid] = body
        self.L.run(f'SIM.addGoon("{gid}", {x}, {y}, {angle}, {speed})')
        return body

    def set_door(self, did, opened, angle):
        """angle: the leaf's angle in radians (the game's door.setPivot)."""
        self.L.run(f'SIM.setDoor("{did}", {"true" if opened else "false"}, {angle})')

    def cmd(self, s):
        self.L.call("SIM.cmd", s)

    def goto(self, gid, x, y):
        self.cmd(f"goto {gid} {x} {y}")

    def step(self):
        st = "\n".join(f"{g} {b.position[0] * M:.4f} {b.position[1] * M:.4f} {b.linearVelocity[0] * M:.4f} {b.linearVelocity[1] * M:.4f}"
                       for g, b in self.goons.items())
        if self.schedule:
            st += "\n" + "\n".join(f"S {g} {u} {f} {rr}" for g, (u, f, rr) in self.schedule.items())
            self.schedule = None
        out = self.L.call("SIM.frame", st).decode()
        self.disabled = set()
        snap = {}
        for line in out.split("\n"):
            p = line.split(" ")
            if p[0] == "D":
                self.disabled.add((p[1], p[2]))
            elif p[0] == "R":
                b = self.doors.get(p[1])
                if b:
                    b.transform = ((float(p[2]) / M, float(p[3]) / M), float(p[4]))
            elif p[0] == "L":
                self.log.append(f"{self.t:.2f} " + line[2:])
            elif p[0] in self.goons:
                fx, fy, va, plen = float(p[1]), float(p[2]), float(p[3]), int(p[4])
                b = self.goons[p[0]]
                if fx or fy:
                    b.ApplyForceToCenter((fx / M, fy / M), True)
                snap[p[0]] = (b.position[0] * M, b.position[1] * M, va, plen)
        self.world.Step(self.dt, 8, 3)
        ev = self.listener.events
        self.listener.events = []
        if ev:
            self.L.call("SIM.contacts", "\n".join(ev))
        self.t += self.dt
        self.frame += 1
        self.trace.append((self.t, {g: (b.position[0] * M, b.position[1] * M, *snap.get(g, (0, 0, 0, 0))[2:]) for g, b in self.goons.items()}))

    def run(self, seconds, until=None):
        n = int(round(seconds / self.dt))
        for _ in range(n):
            self.step()
            if until and until(self):
                break

    def pos(self, gid):
        b = self.goons[gid]
        return b.position[0] * M, b.position[1] * M


    def _sight_fx(self):
        """The level's polygon fixtures with sight heights, for houses.lua H.sightGrid (game._hcSightFx)."""
        rows = []
        for b in self.geo["bodies"]:
            door = "door" in str(b.get("cls") or "")
            for f in b["fx"]:
                if f.get("t") != "polygon" or f.get("sensor") or not f.get("pts"):
                    continue
                obst = "true" if (f.get("obst") or f.get("wcls")) else "false"
                rows.append(f'{{cat={f["cat"]},vh={f.get("vh") or 0},obst={obst},door={"true" if door else "false"},'
                            f'pts={{{",".join(f"{v:.1f}" for v in f["pts"])}}}}}')
        return "game._hcSightFx = {" + ",".join(rows) + "}"


if __name__ == "__main__":
    s = Sim(sys.argv[1] if len(sys.argv) > 1 else "iv1_3")
    print(s.log)

