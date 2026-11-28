"""Route-length cap sweep: how squad size and standing time depend on PX_PER_GOON (bench, both levels).
Run: python bench/sweep_cap.py [seconds]"""
import io, json, math, pathlib, re, sys, contextlib
sys.path.insert(0, str(pathlib.Path(__file__).parent))
import bench

SECONDS = int(sys.argv[1]) if len(sys.argv) > 1 else 300
CAPS = [None, 80, 100, 120, 150, 200]  # None = no cap (always 5)
MAPS = ["iv2_map3", "iv2_map10"]


def route_lengths(data):
    W = data["width"]
    out = {}
    for r in data["routes"]:
        def pt(i):
            return (i % W) * 16, (i // W) * 16
        legs = [sum(math.dist(pt(a), pt(b)) for a, b in zip(p, p[1:])) for p in r["paths"]]
        out[r["id"]] = sum(legs) if r["circular"] else sum(legs)  # one way for back-and-forth, like the mod
    return out


def squads(out):
    txt = (out / "squads_stats.txt").read_text().split("per squad:")[1]
    res = {}
    for block in re.split(r"\n(?=\S)", txt.strip()):
        lines = block.splitlines()
        sid = lines[0].split(":")[0]
        tot = stand = brk = 0
        for l in lines[1:]:
            m = re.match(r"\s*([\d.]+) s  (.*)", l)
            if m:
                v, k = float(m.group(1)), m.group(2)
                tot += v
                if "[stand]" in k:
                    if "break" in k:
                        brk += v
                    else:
                        stand += v
        res[sid] = (stand, tot)
    return res


rows = []
for mp in MAPS:
    data = json.loads((bench.HERE / "maps" / f"squad_map_{mp}.json").read_text())
    lens = route_lengths(data)
    leader_route = {n["id"]: n.get("route") for n in data["npcs"]}
    for cap in CAPS:
        sets = {"IGNORE_LENGTH": "true"} if cap is None else {"IGNORE_LENGTH": "false", "PX_PER_GOON": str(cap)}
        name = f"{mp}_cap{cap or 'none'}"
        with contextlib.redirect_stdout(io.StringIO()):
            bench.run(mp, SECONDS, False, sets, name)
        out = bench.HERE / "out" / name
        trace_sizes = {}
        for line in (out / "trace.txt").read_text().splitlines():
            if not line.startswith("T "):
                p = line.split("|")
                trace_sizes.setdefault(p[0], set()).add(p[1])
        sq = squads(out)
        stand = sum(s for s, t in sq.values())
        tot = sum(t for s, t in sq.values())
        per = sorted(((lens.get(leader_route.get(sid), 0), len(trace_sizes.get(sid, ())), 100 * s / max(1, t))
                      for sid, (s, t) in sq.items()))
        rows.append((mp, cap, len(sq), sum(n for _, n, _ in per), 100 * stand / max(1, tot), per))
        print(f"{mp:10} cap {str(cap or '-'):>4} px/goon: {len(sq):2} squads, {sum(n for _, n, _ in per):3} goons, "
              f"standing {100 * stand / max(1, tot):4.1f}%   " + "  ".join(f"{L:.0f}px:{n}g:{s:.0f}%" for L, n, s in per), flush=True)
