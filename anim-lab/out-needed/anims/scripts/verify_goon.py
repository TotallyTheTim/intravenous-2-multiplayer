from goonfix import *
base = None
for p in sorted(LAB.rglob("goon_idle.bin")):
    a = np.fromfile(p, np.float32)
    if a.size == 13 * 19 * 16:
        out = convert(a.reshape(13, 19, 4, 4)); ref = np.fromfile(LAB / "mod/um_player3d/files/data/goon_idle.bin", np.float32).reshape(13, 21, 4, 4)
        print(p.relative_to(LAB), "max diff after conversion", np.abs(out - ref).max())
