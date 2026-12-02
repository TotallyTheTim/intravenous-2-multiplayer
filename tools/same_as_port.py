"""Check a strip.py build against a reference tree, line endings ignored, marker/other-game lines dropped.

    python tools/same_as_port.py coop iv2 <reference files dir>
Also checks the shipped (blank-line) build keeps src's line count in every Lua file.
"""
import pathlib, sys
sys.path.insert(0, str(pathlib.Path(__file__).resolve().parents[1]))
import strip


def norm(b):
    return b.replace(b"\r\n", b"\n")


mod, game, ref = sys.argv[1], sys.argv[2], pathlib.Path(sys.argv[3])
got = strip.render(mod, game, drop_lines=True)
ship = strip.render(mod, game)
want = {p.relative_to(ref).as_posix(): p.read_bytes() for p in ref.rglob("*") if p.is_file()}
bad = 0
for rel in sorted(set(got) ^ set(want)):
    print("only in", "build" if rel in got else "reference", rel)
    bad += 1
for rel in sorted(set(got) & set(want)):
    if norm(got[rel]) != norm(want[rel]):
        print("differs:", rel)
        bad += 1
src = strip.ROOT / mod / "src"
for rel, data in ship.items():
    if rel.endswith(".lua") and data.count(b"\n") != (src / rel).read_bytes().count(b"\n"):
        print("line count changed:", rel)
        bad += 1
print(f"{mod} {game}: {len(set(got) & set(want))} files compared, {bad} problems")
sys.exit(1 if bad else 0)
