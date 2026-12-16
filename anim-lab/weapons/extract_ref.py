"""Copies the sprite atlases out of the user's own game into ref/ (git-ignored). python extract_ref.py [exe]"""
import io, struct, sys, zipfile, pathlib
EXE = sys.argv[1] if len(sys.argv) > 1 else r"C:/Program Files (x86)/Steam/steamapps/common/Intravenous 3 Borderline/intravenous3_borderline.exe"
REF = pathlib.Path(__file__).resolve().parent / "ref"; REF.mkdir(exist_ok=True)
d = pathlib.Path(EXE).read_bytes(); e = d.rfind(b"PK\x05\x06"); size, off = struct.unpack_from("<II", d, e + 12)
z = zipfile.ZipFile(io.BytesIO(d[e - size - off:]))
for n in z.namelist():
    if n.startswith("textures/spritesheets/"): (REF / n.replace("/", "__")).write_bytes(z.read(n))
