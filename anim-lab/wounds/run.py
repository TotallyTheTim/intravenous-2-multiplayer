"""python -B run.py tests | preview [group]   (LuaJIT through ../out/anims/scripts/runlua.py; nothing installed)"""
import sys, pathlib
sys.dont_write_bytecode = True
HERE = pathlib.Path(__file__).resolve().parent
sys.path.insert(0, str(HERE.parent / "out-needed" / "anims" / "scripts"))
import runlua
RAW = HERE.parent / "out" / "wounds"; RAW.mkdir(parents=True, exist_ok=True)
if sys.argv[1] in ("tests", "smoke"): runlua.run((HERE / (sys.argv[1] + ".lua")).as_posix(), HERE.as_posix())
else: runlua.run((HERE / "preview.lua").as_posix(), HERE.as_posix(), RAW.as_posix(), *sys.argv[2:])
