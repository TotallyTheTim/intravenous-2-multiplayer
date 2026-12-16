"""Phase 1a: copy the actor spritesheets (png + atlas txt) out of the user's own IV3 exe into anim-lab/raw (git-ignored)."""
import io, struct, sys, zipfile, pathlib
exe = pathlib.Path(sys.argv[1]); out = pathlib.Path(sys.argv[2]); out.mkdir(parents=True, exist_ok=True)
data = exe.read_bytes()
eocd = data.rfind(b"PK\x05\x06")
size_cd, off_cd = struct.unpack_from("<II", data, eocd + 12)
start = eocd - size_cd - off_cd
z = zipfile.ZipFile(io.BytesIO(data[start:]))
n = 0
for name in z.namelist():
    if name.startswith("textures/spritesheets/bs_actor_animations") or name.startswith("game/actors/animations/") and name.endswith(".lua"):
        p = out / name.replace("/", "__"); p.write_bytes(z.read(name)); n += 1
print("extracted", n, "files to", out)
