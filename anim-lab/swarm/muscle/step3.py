"""dressed: which looks have a tight top, that every look still dresses with the muscled body, and one before|after."""
import time
from lib import *
import muscle as M, step2 as T
import wardrobe_chars as W, colour_fit as CF

def main():
    st = T._STUDIO; opts = json.loads((LAB / "out" / "wardrobe" / "fit" / "results.json").read_text())["options"]
    tight = {c: [i for i, _ in W.look(c)["items"] if i in ("tank_top", "tshirt")] for c in W.GOONS + W.CIVILIANS}
    tight = {c: v for c, v in tight.items() if v}; print("tight tops:", tight)
    fine = L.fine; kept = {}
    def muscled_fine(rows):
        if "m" not in kept: kept["m"] = M.sculpt(M.soften_shoulders(M.refine(fine(rows))))
        return kept["m"][0]
    counts = {}
    for c in W.GOONS + W.CIVILIANS:
        look = W.look(c)
        for on in (False, True):
            L.fine = muscled_fine if on else fine
            rows, mat = st.mesh(look, opts); assert np.isfinite(rows).all(); counts[c, on] = len(mat)
        L.fine = fine
    for on in (False, True): print("triangles", "muscled" if on else "plain", min(v for k, v in counts.items() if k[1] == on), "-", max(v for k, v in counts.items() if k[1] == on))
    if not tight: return
    cid = next(iter(tight)); r = json.loads((LAB / "swarm" / "colour" / "results.json").read_text())[cid]
    o = st.character(cid); im = Image.new("RGB", (800, 470), (40, 40, 46)); d = ImageDraw.Draw(im)
    d.text((8, 6), f"{cid}, tight top: game sprite | now | muscled body underneath", font=font(15), fill=(255, 220, 140))
    sp = o["walk"][0]
    im.paste(pixels(sp[..., :3], sp[..., 3] > 200, 4)(48, 48), (4, 270))
    base_t = None
    for i, on in enumerate((False, True)):
        L.fine = muscled_fine if on else fine
        rows, mat = st.mesh(o, opts); rows = rows.reshape(-1, 17).astype(float); L.fine = fine
        corners = rows[:, :3]; slot = np.repeat(mat, 3); tone = np.zeros(len(rows)); ax = CF.axes()
        for name, fn in CF.T.BY_SLOT.items():
            pick = slot == L.SLOT.index(name)
            if pick.any(): tone[pick] = fn(corners[pick], ax) * np.array(r["amp"])[L.SLOT.index(name)]
        if on:                                                                   # skin in full, a tight top a third
            base, t = kept["m"]
            near_ = np.concatenate([((corners[k:k + 1000, None] - base[None, ::3, :3]) ** 2).sum(-1).argmin(1) for k in range(0, len(rows), 1000)])
            under = t[::3][near_]
            tone[slot == L.SKIN] = under[slot == L.SKIN]
            tone[slot == L.TOP] += 0.35 * under[slot == L.TOP]
        tone = np.clip(tone, -0.5, 0.5)
        buf, P, N = posed(st, rows, mat, None, tone)
        im.paste(smooth(P, N, mat, tone, "front", 260, 420) if False else Image.new("RGB", (1, 1)), (0, 0))
        saved = RAMPS.copy(); RAMPS[:] = np.array(r["ramps"], float)
        im.paste(smooth(P, N, mat, tone, "front", 260, 230), (270 + i * 268, 28))
        cuts = np.array(r["cuts_standing"], float)
        im.paste(pixels(*st.st.paint(buf, RAMPS, cuts), 4)(48, 48), (272 + i * 268, 270))
        RAMPS[:] = saved
    im.save(HERE / "tight_top.png"); print(HERE / "tight_top.png")

main()
