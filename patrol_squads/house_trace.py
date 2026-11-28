"""Reads %APPDATA%/intravenous2/house_trace.txt (house_test.py) and reports where the in-game drill loses time:
blocked goons (want to move, barely move), bodies pressed together, door closes. python house_trace.py"""
import collections, math, os, pathlib
L = (pathlib.Path(os.environ["APPDATA"]) / "intravenous2" / "house_trace.txt").read_text().splitlines()
frames, cur = [], None
for line in L:
    p = line.split()
    if p[0] == "T":
        cur = {"t": float(p[1]), "phase": p[2], "k": int(p[3]), "g": {}, "d": {}}
        frames.append(cur)
    elif p[0] == "G" and cur:
        cur["g"][p[1]] = (float(p[2]), float(p[3]), None if p[4] == "-" else float(p[4]), None if p[5] == "-" else float(p[5]), p[6] == "true", p[7], p[8])
    elif p[0] == "D" and cur:
        cur["d"][p[1]] = (p[2] == "true", p[3] == "true")
blocked, close, closes = collections.Counter(), collections.Counter(), []
WIN = 5  # frames (0.5 s)
for i in range(WIN, len(frames)):
    f, f0 = frames[i], frames[i - WIN]
    for gid, (x, y, gx, gy, due, task, st) in f["g"].items():
        if gx is None or not due or gid not in f0["g"]:
            continue
        far = math.hypot(gx - x, gy - y) > 24
        moved = math.hypot(x - f0["g"][gid][0], y - f0["g"][gid][1])
        if far and moved < 6:
            blocked[(gid, task, f["phase"], f["k"], round(x / 32) * 32, round(y / 32) * 32)] += 1
    ids = list(f["g"])
    for a in range(len(ids)):
        for b in range(a + 1, len(ids)):
            A, B2 = f["g"][ids[a]], f["g"][ids[b]]
            if math.hypot(A[0] - B2[0], A[1] - B2[1]) < 22:
                close[(f["phase"], f["k"], round(A[0] / 32) * 32, round(A[1] / 32) * 32)] += 1
    for did, (op, mv) in f["d"].items():
        was = frames[i - 1]["d"].get(did)
        if was and was[0] and not op:
            closes.append((f["t"], did, f["phase"], f["k"]))
print(f"{len(frames)} samples, {frames[-1]['t']:.1f} s")
print("blocked (0.1 s units; goon, task, phase, room, where):")
for k, v in blocked.most_common(12):
    print(f"  {v / 10:5.1f} s  {k}")
print("bodies pressed (<22 px) (phase, room, where):")
for k, v in close.most_common(8):
    print(f"  {v / 10:5.1f} s  {k}")
print("doors closing:", closes[:10])
