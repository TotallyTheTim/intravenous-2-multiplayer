from lib import *
import steve_gear as R, body as B
st = studio(); rows, mat = mesh(st); d, P, N = posed(st, rows, mat, 3, np.zeros(len(rows)))
a = smooth(P, N, mat, np.zeros(len(rows)), "top", 600, 900, light=(-0.4, 0.4, 0.82))
# the same picture coloured by part
top = R.dominant(rows.reshape(-1, 3, 17))
m2 = mat.copy(); m2[np.char.startswith(top.astype(str), "UpperArm")] = L.BOOT; m2[np.char.startswith(top.astype(str), "Clavicle")] = L.LEGS
RAMPS[L.BOOT] = [(20, 60, 30), (40, 100, 50), (60, 140, 70), (90, 180, 90), (120, 220, 110)]; RAMPS[L.LEGS] = [(20, 30, 70), (40, 60, 120), (60, 90, 170), (80, 120, 210), (110, 160, 240)]
b = smooth(P, N, m2, np.zeros(len(rows)), "top", 600, 900, light=(-0.4, 0.4, 0.82))
im = Image.new("RGB", (1200, 450)); im.paste(a.crop((0, 400, 600, 850)), (0, 0)); im.paste(b.crop((0, 400, 600, 850)), (600, 0)); im.save(HERE / "diag.png")
