from lib import *

def main():
    st = studio(); rows, mat = mesh(st); relief = np.zeros(len(rows))
    W = 760; im = Image.new("RGB", (W, 24 + 430 + 24 + 330 + 24 + 200), (40, 40, 46)); d = ImageDraw.Draw(im)
    buf = {n: posed(st, rows, mat, k, relief) for n, k in POSES}
    _, P, N = buf["standing"]
    d.text((8, 4), "standing, smooth: front / back", font=font(15), fill=(255, 220, 140))
    for i, v in enumerate(("front", "back")): im.paste(smooth(P, N, mat, relief, v, 380, 430), (i * 380, 24))
    y = 454; d.text((8, y + 4), "ragdoll poses, smooth, seen from above", font=font(15), fill=(255, 220, 140))
    for i, (n, k) in enumerate(POSES[1:]):
        _, P, N = buf[n]; im.paste(smooth(P, N, mat, relief, "top", 253, 330, light=(-0.4, 0.4, 0.82)), (i * 253, y + 24))
    y += 354; d.text((8, y + 4), "game pixels (x4): standing, then the three ragdoll poses", font=font(15), fill=(255, 220, 140))
    for i, (n, k) in enumerate(POSES):
        im.paste(pixels(*game(st, buf[n][0], k is not None), 4)(47, 50), (i * 190, y + 24))
    im.save(HERE / "naked_before.png"); print(HERE / "naked_before.png", len(mat))

main()
