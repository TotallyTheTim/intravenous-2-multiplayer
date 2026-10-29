"""Compare two coop_sync_states_p<n>.txt files (host + a joiner) and report where their worlds disagree.

    python tools/sync_diff.py host.txt joiner.txt [--session -1] [--shift 0] [--min 4] [--limit 60]
    python tools/sync_diff.py host.txt joiner.txt --events [door_u_92]   ownership timeline of both, merged
    python tools/sync_diff.py --selftest

Lines are matched by host tick (see files/coop/net/sync_log.lua for the format). A joiner sees the host's
world about half a round trip late; --shift N compares the joiner's tick t+N with the host's t. Moving things
always differ a little, so positions/angles only count past a tolerance, and a disagreement only counts once it
lasts --min samples in a row (lag and interpolation flicker are shorter).
"""
import argparse
import sys

FIELDS = {
    "p": ["x", "y", "look"],
    "q": ["weapon", "ammoType", "mag", "reserve", "hp", "dead", "stand"],
    "n": ["x", "y", "view"],
    "a": ["hp", "alert", "state", "anim1", "anim2", "legs", "unc", "dead", "sus", "weapon", "mag"],
    "d": ["kind", "angle/x", "y", "opened", "locked"],
    "i": ["class", "x", "y"],
    "e": ["angvel", "moving", "closing", "target", "bashing", "health", "lockBroken", "opener", "touching", "pusher",
          "mine", "claimed", "dx", "dy"],
    "o": ["owner", "gen", "win"],
}
TOL = {"x": 16, "y": 16, "look": 25, "view": 25, "angle/x": 5, "health": 1}  # door health travels rounded
# A joiner shows the host's world late (half a round trip, then 15 Hz puppet updates and smoothing): a joiner
# value that matches what the host had up to LAG ticks earlier counts as the same.
LAG = 24
# A puppet NPC doesn't run AI, so its state/suspicion never follow its owner's: hidden unless --all-fields.
UNSYNCED = {"state", "sus"}
# Door internals explain a door difference, they aren't one: shown with --all-fields, or read the files directly.
UNSYNCED |= {"angvel", "moving", "closing", "target", "bashing", "touching", "pusher", "mine", "claimed", "dx", "dy",
             "opener"}
# The previous owner is only set while a hand-off runs, and each machine closes it at its own moment.
UNSYNCED |= {"win"}
ANGLES = {"look", "view"}


def parse(path):
    """-> [ {"head": str, "ticks": {tick: {key: [values]}}, "worlds": [(tick, map)]} ] per session."""
    sessions, state = [], {}
    with open(path, encoding="utf-8", errors="replace") as f:
        for line in f:
            line = line.rstrip("\n")
            if line.startswith("#S "):
                sessions.append({"head": line[3:], "ticks": {}, "worlds": [], "events": []})
                state = {}
            elif line.startswith("#W ") and sessions:
                _, tick, world = line.split(" ", 2)
                sessions[-1]["worlds"].append((int(tick), world))
                state = {}
            elif line.startswith("#E ") and sessions:
                _, tick, _ms, text = line.split(" ", 3)
                sessions[-1]["events"].append((int(tick), text))
            elif sessions and line and not line.startswith("#"):
                tick, _ms, _rtt, kind, toks = line.split(";", 4)
                if kind == "K":
                    state = {}
                for tok in toks.split():
                    if tok.startswith("-"):
                        state.pop(tok[1:], None)
                    elif "=" in tok:  # a value with a space in it splits into a stray token: skipped
                        k, v = tok.split("=", 1)
                        state[k] = v.split(",")
                sessions[-1]["ticks"][int(tick)] = dict(state)
    return sessions


def differs(field, a, b, swing_door):
    if a == b:
        return None
    try:
        fa, fb = float(a), float(b)
    except ValueError:
        return f"{a} vs {b}"
    d = abs(fa - fb)
    if field in ANGLES or (field == "angle/x" and swing_door):
        d = abs((fa - fb + 180) % 360 - 180)
    return f"{a} vs {b} (off {d:.1f})" if d > TOL.get(field, 0) else None


def compare(host, joiner, shift=0, all_fields=False, lag=LAG, step=8):
    """-> {(key, field): [(tick, text)]} for every compared tick where they disagree."""
    out = {}
    for t in sorted(host["ticks"]):
        js = joiner["ticks"].get(t + shift)
        if js is None:
            continue
        hs = host["ticks"][t]
        for key in hs.keys() | js.keys():
            names = FIELDS.get(key[0], [])
            if key not in js or key not in hs:
                out.setdefault((key, "exists"), []).append((t, "host only" if key in hs else "joiner only"))
                continue
            hv, jv = hs[key], js[key]
            for i, name in enumerate(names or range(max(len(hv), len(jv)))):
                if name in UNSYNCED and not all_fields:
                    continue
                a = hv[i] if i < len(hv) else ""
                b = jv[i] if i < len(jv) else ""
                swing = key[0] == "d" and hv[0] == "w"
                text = differs(str(name), a, b, swing)
                for back in range(step, lag + 1, step):
                    old = host["ticks"].get(t - back, {}).get(key)
                    if not text or (old and i < len(old) and not differs(str(name), old[i], b, swing)):
                        text = None
                        break
                if text:
                    out.setdefault((key, str(name)), []).append((t, text))
    return out


def episodes(diffs, step, min_len):
    """Runs of consecutive sampled ticks -> [(start, end, first text, last text)] at least min_len samples long."""
    res = []
    for (key, field), hits in diffs.items():
        run = [hits[0]]
        for h in hits[1:] + [(None, None)]:
            if h[0] is not None and h[0] - run[-1][0] <= step:
                run.append(h)
                continue
            if len(run) >= min_len:
                res.append((run[0][0], run[-1][0], key, field, run[0][1], run[-1][1], len(run)))
            run = [h]
    return sorted(res)


def report(host_path, joiner_path, session=-1, shift=0, min_len=4, limit=60, step=8, all_fields=False, lag=LAG):
    hs, js = parse(host_path), parse(joiner_path)
    if not hs or not js:
        print("no sessions in", host_path if not hs else joiner_path)
        return []
    h, j = hs[session], js[session]
    common = sorted(h["ticks"].keys() & {t - shift for t in j["ticks"]})
    print(f"host:   {h['head']}  ({len(h['ticks'])} samples, worlds {h['worlds']})")
    print(f"joiner: {j['head']}  ({len(j['ticks'])} samples, worlds {j['worlds']})")
    if not common:
        print("no common ticks (wrong session pair? try --session)")
        return []
    print(f"compared ticks {common[0]}..{common[-1]} ({len(common)} samples, {common[-1] / 60:.0f} s), shift {shift}")
    eps = episodes(compare(h, j, shift, all_fields, lag, step), step, min_len)
    if not eps:
        print("no lasting desync")
    evs = merged_events(h, j, shift)
    for start, end, key, field, first, last, n in eps[:limit]:
        span = f"t={start}..{end} ({(end - start) / 60:.1f}s)"
        print(f"{span:24} {key:24} {field:9} {first}" + (f"  ->  {last}" if last != first else ""))
        # The ownership event that came last before this desync started, if any (hand-offs are the usual suspect).
        before = [e for e in evs if e[0] <= start + step and key[1:] and (" " + key[1:] + " ") in (" " + e[2] + " ")]
        if before:
            t, who, text = before[-1]
            print(f"{'':24}   last ownership event {(start - t) / 60:.2f}s before: {who} {text}")
    if len(eps) > limit:
        print(f"... {len(eps) - limit} more (--limit)")
    return eps


def merged_events(h, j, shift=0):
    """[(host tick, "host"|"joiner", text)] of both sessions, in tick order."""
    return sorted([(t, "host", x) for t, x in h["events"]] + [(t - shift, "joiner", x) for t, x in j["events"]])


def events(host_path, joiner_path, session=-1, shift=0, match=None):
    h, j = parse(host_path)[session], parse(joiner_path)[session]
    for t, who, text in merged_events(h, j, shift):
        if not match or match in text:
            print(f"t={t:<8} {t / 60:8.2f}s  {who:6} {text}")


def selftest():
    import os
    import tempfile

    host = "\n".join([
        "#S 2026-10-08 0.4.21 host p1", "#W 0 map",
        "0;0;;K;p1=0,0,0 ngoon_1=100,100,90 agoon_1=85,1,idle,,,,,0,0,mp5,30 dd_1=w,0,,0,0",
        "8;133;;.;p1=10,0,0", "#E 12 200 own d_1 P1->P2 g2", "16;266;;.;p1=20,0,0", "24;400;;.;p1=30,0,0 agoon_1=0,3,dead,,,,,1,0,mp5,30",
        "32;533;;.;p1=40,0,0", "40;666;;.;p1=50,0,0", "48;800;;.;", "56;933;;.;", "64;1066;;.;",
    ]) + "\n"
    joiner = "\n".join([
        "#S 2026-10-08 0.4.21 client p2", "#W 0 map",
        "0;0;;K;p1=0,0,0 ngoon_1=100,100,90 agoon_1=85,1,idle,,,,,0,0,mp5,30 dd_1=w,0,,0,0",
        "8;133;;.;p1=0,0,350", "16;266;;.;p1=10,0,0 dd_1=w,90,,1,0", "24;400;;.;p1=30,0,0",
        "32;533;;.;p1=40,0,0", "40;666;;.;p1=50,0,0", "48;800;;.;", "56;933;;.;", "64;1066;;.;",
    ]) + "\n"
    d = tempfile.mkdtemp()
    hp, jp = os.path.join(d, "h.txt"), os.path.join(d, "j.txt")
    open(hp, "w").write(host)
    open(jp, "w").write(joiner)
    eps = report(hp, jp, min_len=1)
    found = {(e[2], e[3]): e for e in eps}
    assert ("p1", "x") not in found and ("p1", "look") not in found, "lagging a sample behind and angle wrap are not desync"
    assert found[("dd_1", "angle/x")][0] == 16 and found[("dd_1", "opened")][1] == 64, "door stays open on joiner"
    assert found[("agoon_1", "dead")][0] == 48, "goon dead on host only, once past the lag window"
    assert all(e[0] >= 16 for e in eps), "nothing before the door"
    assert len(parse(hp)[0]["ticks"][40]) == 4, "deltas carry the whole state"
    assert parse(hp)[0]["events"] == [(12, "own d_1 P1->P2 g2")], "ownership events are kept"
    print("selftest ok")


if __name__ == "__main__":
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("host", nargs="?")
    ap.add_argument("joiner", nargs="?")
    ap.add_argument("--session", type=int, default=-1, help="which session in both files (-1 = latest)")
    ap.add_argument("--shift", type=int, default=0, help="compare joiner tick t+SHIFT with host tick t")
    ap.add_argument("--min", type=int, default=4, help="samples in a row before a difference counts")
    ap.add_argument("--limit", type=int, default=60)
    ap.add_argument("--lag", type=int, default=LAG, help="ticks the joiner may trail the host (0 = exact tick)")
    ap.add_argument("--all-fields", action="store_true", help="also compare NPC AI state and suspicion")
    ap.add_argument("--events", nargs="?", const="", default=None, metavar="ID",
                    help="print both players' ownership events merged by tick (optionally only those naming ID)")
    ap.add_argument("--selftest", action="store_true")
    a = ap.parse_args()
    if a.selftest:
        selftest()
    elif a.host and a.joiner and a.events is not None:
        events(a.host, a.joiner, a.session, a.shift, a.events or None)
    elif a.host and a.joiner:
        report(a.host, a.joiner, a.session, a.shift, a.min, a.limit, all_fields=a.all_fields, lag=a.lag)
    else:
        ap.print_help()
        sys.exit(1)
