"""Headless squad bench: the unchanged mod (files/main.lua) on a level exported from the game, in the game's own LuaJIT.

Run: python bench/bench.py <map> [seconds] [--png] [--nodoors] [--oldpf] [--out=NAME] [--set=NAME=VALUE]      e.g. python bench/bench.py iv2_map3 600 --png
Maps: bench/maps/squad_map_<map>.json (exported from the running game; game data: never ship or commit them).
Writes bench/out/<map>/: squads_stats.txt (the mod's own wait/bump stats), trace.txt, trails.png (--png).
"""
import ctypes
import json
import re
import pathlib
import sys
import time

HERE = pathlib.Path(__file__).parent
GAME = r"C:\Program Files (x86)\Steam\steamapps\common\Intravenous 2"


def to_lua(v):
    if isinstance(v, bool):
        return "true" if v else "false"
    if v is None:
        return "nil"
    if isinstance(v, (int, float)):
        return repr(v)
    if isinstance(v, str):
        return json.dumps(v)  # JSON string escapes are valid Lua
    if isinstance(v, list):
        return "{" + ",".join(to_lua(x) for x in v) + "}"
    return "{" + ",".join(f"[{json.dumps(str(k))}]={to_lua(x)}" for k, x in v.items()) + "}"


def run(map_id, seconds, png, overrides=None, out_name=None, nodoors=False, oldpf=False):
    data = json.loads((HERE / "maps" / f"squad_map_{map_id}.json").read_text())
    out = HERE / "out" / (out_name or map_id)
    out.mkdir(parents=True, exist_ok=True)
    mod = (HERE.parent / "files" / "main.lua").read_text(encoding="utf-8")
    for name, value in (overrides or {}).items():  # --set NAME=VALUE: replace a top-level local's value
        mod, n = re.subn(rf"^local {name} = [^\n-]*", f"local {name} = {value} ", mod, count=1, flags=re.M)
        assert n, f"no top-level local {name}"
    src = ("local MAP = " + to_lua(data) + "\nlocal ARGS = " + to_lua({"out": out.as_posix(), "seconds": seconds, "nodoors": nodoors, "oldpf": oldpf})
           + "\nlocal MOD_SRC = " + to_lua(mod) + "\n" + (HERE / "bench.lua").read_text(encoding="utf-8")).encode()
    lj = ctypes.CDLL(GAME + r"\lua51.dll")
    lj.luaL_newstate.restype = ctypes.c_void_p
    lj.luaL_openlibs.argtypes = [ctypes.c_void_p]
    lj.luaL_loadbuffer.argtypes = [ctypes.c_void_p, ctypes.c_char_p, ctypes.c_size_t, ctypes.c_char_p]
    lj.lua_pcall.argtypes = [ctypes.c_void_p, ctypes.c_int, ctypes.c_int, ctypes.c_int]
    lj.lua_tolstring.restype = ctypes.c_char_p
    lj.lua_tolstring.argtypes = [ctypes.c_void_p, ctypes.c_int, ctypes.c_void_p]
    L = lj.luaL_newstate()
    lj.luaL_openlibs(L)
    t0 = time.time()
    if lj.luaL_loadbuffer(L, src, len(src), b"@bench") or lj.lua_pcall(L, 0, 0, 0):
        print("FAIL", lj.lua_tolstring(L, -1, None).decode())
        sys.exit(1)
    print(f"{map_id}: {seconds} s simulated in {time.time() - t0:.1f} s")
    stats = out / "squads_stats.txt"
    if stats.exists():
        print("\n".join(stats.read_text().splitlines()[:16]))
    if png:
        plot(data, out)


def plot(data, out):
    import matplotlib
    matplotlib.use("Agg")
    import matplotlib.pyplot as plt
    trails = {}
    for line in (out / "trace.txt").read_text().splitlines():
        if line.startswith("T "):
            continue
        sq, gid, rank, mode, x, y = line.split("|")[:6]
        trails.setdefault(sq, {}).setdefault(gid, (int(rank), []))[1].append((float(x), float(y)))
    rows, tile = data["rows"], data["tile"]
    xs = [x for s in trails.values() for _, tr in s.values() for x, _ in tr]
    ys = [y for s in trails.values() for _, tr in s.values() for _, y in tr]
    fig, ax = plt.subplots(figsize=(18, 18))
    x0, x1 = int(min(xs) // tile) - 4, int(max(xs) // tile) + 5
    y0, y1 = int(min(ys) // tile) - 4, int(max(ys) // tile) + 5
    for cy in range(max(0, y0), min(len(rows), y1)):
        for cx in range(max(0, x0), min(len(rows[0]), x1)):
            c = rows[cy][cx]
            if c != ".":
                ax.add_patch(plt.Rectangle(((cx - 1) * tile, (cy - 1) * tile), tile, tile, lw=0,
                                           color="#333" if c == "#" else "#999" if c == "x" else "#ddd"))
    colors = ["#e6194b", "#3cb44b", "#4363d8", "#f58231", "#911eb4"]
    for sq, members in trails.items():
        for gid, (rank, tr) in members.items():
            tx, ty = zip(*tr)
            ax.plot(tx, ty, color=colors[(rank - 1) % 5], lw=0.8, alpha=0.7)
    ax.set_xlim(x0 * tile, x1 * tile)
    ax.set_ylim(y1 * tile, y0 * tile)
    ax.set_aspect("equal")
    ax.set_title(f"{data['map']}: squad trails (red = leader)")
    fig.savefig(out / "trails.png", dpi=70, bbox_inches="tight")
    print(out / "trails.png")


if __name__ == "__main__":
    args = [a for a in sys.argv[1:] if not a.startswith("--")]
    sets = dict(a[6:].split("=", 1) for a in sys.argv[1:] if a.startswith("--set="))
    outn = next((a[6:] for a in sys.argv[1:] if a.startswith("--out=")), None)
    run(args[0], int(args[1]) if len(args) > 1 else 600, "--png" in sys.argv, sets, outn, "--nodoors" in sys.argv, "--oldpf" in sys.argv)
