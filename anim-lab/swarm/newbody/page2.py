src = open("render.py").read().split("# ---- page")[0].replace('"dec.npz"', '"dec2.npz"').replace('"newbody_rows.npy"', '"newbody_rows_v2.npy"')
__file__ = "render.py"
exec(src)
m = np.load(NEW / "newbody_rows.npy").astype(float)
old = dress(m); sets = [("before", old), ("after: neck, traps, waist, ankles", new)]
Wd = 760; HB = 24 + 400 + 24 + 200
im = Image.new("RGB", (Wd, 2 * HB), (40, 40, 46)); d = ImageDraw.Draw(im); y = 0
def turned(A): return np.stack([A[..., 1], -A[..., 0], A[..., 2]], -1)
for title, (rows_, mat) in sets:
    relief = np.zeros(len(rows_)); buf = {n: posed(st, rows_, mat, k, relief) for n, k in POSES}
    d.text((8, y + 4), title + ": front / back / side", font=font(15), fill=(255, 220, 140))
    _, P, N = buf["standing"]; s = 400 * .95 / (P[..., 2].max() - P[..., 2].min())
    im.paste(smooth(P, N, mat, relief, "front", 290, 400, scale=s), (0, y + 24))
    im.paste(smooth(P, N, mat, relief, "back", 290, 400, scale=s), (290, y + 24))
    im.paste(smooth(turned(P), turned(N), mat, relief, "front", 180, 400, scale=s), (580, y + 24))
    y += 424; d.text((8, y + 4), "game pixels (x4): standing, then the three ragdoll poses", font=font(15), fill=(255, 220, 140))
    for i, (n_, k) in enumerate(POSES): im.paste(pixels(*game(st, buf[n_][0], k is not None), 4)(47, 50), (i * 190, y + 24))
    y += 224
im.save(NEW / "neck_waist.png"); print(NEW / "neck_waist.png", im.size, len(new[1]))
