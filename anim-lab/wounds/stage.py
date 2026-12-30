"""python -B stage.py <scene> [old]: films wounds/stage.lua with today's mod code (old = the copy in out/gore/backup) into out/gore/film/"""
import sys, subprocess, pathlib
sys.dont_write_bytecode = True
HERE = pathlib.Path(__file__).resolve().parent; LAB = HERE.parent
OUT = LAB / "out" / "gore" / "film"; OUT.mkdir(parents=True, exist_ok=True)
scene, old = sys.argv[1], "old" in sys.argv[2:]
tag = scene + ("_old" if old else "_new")
code = LAB / "out" / "gore" / "backup" if old else LAB / "mod" / "um_player3d" / "files"
if __name__ == "__main__":
    for f in OUT.glob(tag + "_*.rgba"): f.unlink()
    r = subprocess.run([sys.executable, "-B", str(LAB / "out-needed/anims/scripts/runlua.py"), (HERE / "stage.lua").as_posix(), HERE.as_posix(), OUT.as_posix(), scene, code.as_posix(), tag], capture_output=True, text=True)
    print("\n".join(l for l in r.stdout.splitlines() if not l.startswith("LABEL"))); print(r.stderr[-1500:])
    (OUT / (tag + ".txt")).write_text("\n".join(l.split(" ", 3)[3] for l in r.stdout.splitlines() if l.startswith("LABEL")))
