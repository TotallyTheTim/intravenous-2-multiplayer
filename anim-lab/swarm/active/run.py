"""python -B run.py <script.lua> [args...]: LuaJIT with arg = {mod files folder, this folder, this folder, args...}"""
import sys, pathlib
sys.dont_write_bytecode = True
HERE = pathlib.Path(__file__).resolve().parent
LAB = HERE.parent.parent
sys.path.insert(0, str(LAB / "out" / "anims" / "scripts"))
import runlua
runlua.run((HERE / sys.argv[1]).as_posix(), (LAB / "mod/um_player3d/files").as_posix(), HERE.as_posix(), HERE.as_posix(), *sys.argv[2:])
