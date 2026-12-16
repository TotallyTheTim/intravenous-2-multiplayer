"""python -B swarm/cloth/run.py tests | film     (LuaJIT from out/anims/scripts/runlua.py; nothing installed, no game)"""
import sys, pathlib
sys.dont_write_bytecode = True
HERE = pathlib.Path(__file__).resolve().parent
sys.path.insert(0, str(HERE.parent.parent / "out" / "anims" / "scripts"))
import runlua
runlua.run((HERE / (sys.argv[1] + ".lua")).as_posix(), HERE.as_posix(), *sys.argv[2:])
