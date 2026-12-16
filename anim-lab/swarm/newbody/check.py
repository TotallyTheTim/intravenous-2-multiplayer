exec(open("render.py").read().split("# ---- page")[0])
import wardrobe_fit as F2
cur_base = st.base
def dressed(rows, items, fine):
    b = L.Body(L.fine(rows.astype(st.base.dtype)) if fine else rows.copy())
    for name in sorted(["face"] + [i for i, _ in items], key=lambda n: L.ITEMS[n][0]): L.ITEMS[name][1](b)
    r, m = b.rows(); return r.reshape(-1, 17).astype(float), m.astype(int)
looks = F2.W.look("bandit1")["items"]; print("look", looks)
RAMPS_CUR = RAMPS
a = dressed(cur_base, looks, True); c = dressed(rows, looks, False)
im = Image.new("RGB", (1520, 1000), BG); d = ImageDraw.Draw(im)
for row, (mr, mm) in enumerate((a, c)):
    rel = np.zeros(len(mr))
    _, P, N = posed(st, mr, mm, None, rel)
    im.paste(smooth(P, N, mm, rel, "front", 380, 500), (0, row * 500)); im.paste(smooth(P, N, mm, rel, "back", 380, 500), (380, row * 500))
    for j, k in enumerate((3, 5)):
        _, P, N = posed(st, mr, mm, k, rel)
        im.paste(smooth(P, N, mm, rel, "top", 380, 500, light=(-0.4, 0.4, 0.82)), (760 + j * 380, row * 500))
im.save(NEW / "check_clothes.png")
# game size, standing and lying, enlarged
im = Image.new("RGB", (4 * 420, 2 * 420), BG)
for row, (mr, mm) in enumerate((mesh(st), new)):
    for i, (n, k) in enumerate(POSES):
        buf = posed(st, mr, mm, k, np.zeros(len(mr)))[0]
        im.paste(pixels(*game(st, buf, k is not None), 8)(50, 50), (i * 420, row * 420))
im.save(NEW / "check_pixels.png")
# how much the blend squeezes each body
for label, (mr, mm) in (("current", mesh(st)), ("new", new)):
    for n, k in POSES[1:]:
        st.use(mr, mm); st.lying(k); D_ = st.D
        s = np.linalg.svd((D_.mats[D_.ubones] * D_.uw[..., None, None]).sum(1)[:, :3, :3], compute_uv=False)[:, -1]
        print(label, n, "squeezed below 60%%: %.2f%%" % (100 * (s < .6).mean()))
