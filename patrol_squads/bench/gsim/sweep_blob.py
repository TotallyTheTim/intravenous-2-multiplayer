"""Sweep fluid-movement settings (tactics.lua T.BLOB): blob_test cases + the house suite per setting, in parallel.
Run: py -3.12 bench/gsim/sweep_blob.py "sep=40" "sep=46,push=2" ...   (prints one summary row per setting)"""
import os, re, subprocess, sys
from concurrent.futures import ThreadPoolExecutor

HERE = os.path.dirname(os.path.abspath(__file__))


SEEDS = ["", "1", "2", "3"]  # test cases: as written + 3 jittered starts


CASES = [a.split("=", 1)[1].split(",") for a in sys.argv[1:] if a.startswith("--cases=")]
CASES = CASES[0] if CASES else []  # --cases=hallway,split: only these test cases
NOSUITE = "--nosuite" in sys.argv


def one(setting, what):
    env = dict(os.environ, BLOB=setting) if setting else dict(os.environ)
    if what.startswith("tests"):
        seed = what[5:]
        cmd = [sys.executable, "blob_test.py", *CASES, "--novideo", "--fluid-only"] + ([f"--seed={seed}"] if seed else [])
    else:
        cmd = [sys.executable, "house.py", "suite"]
    return subprocess.run(cmd, cwd=HERE, env=env, capture_output=True, text=True, timeout=1800).stdout


def summary(setting, tests, suite):
    hits = sum(int(l.split()[2]) for l in tests.splitlines() if " fluid " in l)
    passed = sum("PASS" in l for l in tests.splitlines())
    minds = [int(l.split()[4]) for l in tests.splitlines() if " fluid " in l]
    strag = [int(m.group(1)) for m in re.finditer(r"straggle avg \d+ max (\d+)", tests)]
    zig = [float(m.group(1)) for m in re.finditer(r"zigzag ([0-9.]+)/", tests)]
    pair = [(int(m.group(1)), int(m.group(2))) for m in re.finditer(r"partner (\d+)/(\d+) px", tests)]
    rows = [l.split() for l in suite.splitlines() if re.match(r"iv\S+ (dump|game) starts", l)]
    clear = [float(r[3]) for r in rows]
    shits = [int(r[4]) for r in rows]
    touch = [float(r[5]) for r in rows]
    tm = sum(int(r[-1]) for r in rows)
    return (f"{setting or 'default':28} tests {passed}/{len(minds)} hits {hits:2d} minD {min(minds) if minds else -1:3d} "
            f"straggle max {max(strag) if strag else -1:3d} sum {sum(strag):4d} zigzag {sum(zig) / max(1, len(zig)):.2f} partner avg {sum(x for x, _ in pair) / max(1, len(pair)):.0f} max {max((y for _, y in pair), default=0)} | suite clear "
            f"{'/'.join(f'{c:.0f}' for c in clear)} hits {'/'.join(map(str, shits))} (={sum(shits)}) touch {sum(touch):.1f} tmout {tm}")


if __name__ == "__main__":
    sets = [a for a in sys.argv[1:] if not a.startswith("--")] or [""]
    with ThreadPoolExecutor(max_workers=20) as ex:
        kinds = ["tests" + sd for sd in SEEDS] + ([] if NOSUITE else ["suite"])
        futs = {(s, w): ex.submit(one, s, w) for s in sets for w in kinds}
        for s in sets:
            tests = chr(10).join(futs[(s, "tests" + sd)].result() for sd in SEEDS)
            print(summary(s, tests, "" if NOSUITE else futs[(s, "suite")].result()), flush=True)
