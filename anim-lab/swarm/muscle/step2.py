"""before | after, smooth and game pixels.   python step2.py   writes before_after.png and prints the skin shares."""
from lib import *
import muscle as M

_fine = L.fine
def muscled(on):
    """the body as dressed: (rows, mat, tone per corner)."""
    if not on:
        rows, mat = L.dress(_STUDIO.base, [("briefs", {})]); rows = rows.reshape(-1, 17).astype(float)
        return rows, mat.astype(int), np.zeros(len(rows))
    kept = []
    def fine(rows):
        out, t = M.sculpt(M.soften_shoulders(M.refine(_fine(rows))))
        kept.append((out, t)); return out
    L.fine = fine
    try: rows, mat = L.dress(_STUDIO.base, [("briefs", {})])
    finally: L.fine = _fine
    rows = rows.reshape(-1, 17).astype(float)
    base, t = kept[0]                                                    # tone back onto the dressed corners, by place
    first, inv = M.weld(base)
    key = base[first, :3]
    i = np.concatenate([((rows[k:k + 2000, None, :3] - key[None]) ** 2).sum(-1).argmin(1) for k in range(0, len(rows), 2000)])
    tone = t[first][i]
    tone[np.repeat(mat, 3) != L.SKIN] = 0
    return rows, mat.astype(int), tone

_STUDIO = studio()

def shares(levels):
    c = np.bincount(np.concatenate(levels), minlength=5)
    return np.round(100 * c / c.sum()).astype(int)

def level_counts(buf):
    out = []
    for n, k in POSES:
        d = buf[n][0]; cuts = np.array(RES["cuts" if k else "cuts_standing"], float)
        pick = d["on"] & (d["m"] == L.SKIN)
        out.append((d["light"][pick][:, None] >= cuts[L.SKIN]).sum(1) - (d["crease"][pick] * 2))
    return [np.clip(o, 0, 4) for o in out]

def main():
    st = _STUDIO; data = {}
    for on in (False, True):
        rows, mat, tone = muscled(on)
        data[on] = (mat, tone, {n: posed(st, rows, mat, k, tone) for n, k in POSES})
        print("after" if on else "before", len(mat), "triangles; skin shares dark->light %", shares(level_counts(data[on][2])))
    W = 800
    im = Image.new("RGB", (W, 2600), (40, 40, 46)); d = ImageDraw.Draw(im)
    def title(y, s): d.text((8, y + 4), s, font=font(15), fill=(255, 220, 140))
    for i, s in enumerate(("before", "after")): d.text((i * 402 + 175, 4), s, font=font(16), fill=(255, 255, 255))
    y = 24
    for v in ("front", "back"):
        title(y, f"standing, {v}"); y += 24
        for i, on in enumerate((False, True)):
            mat, tone, buf = data[on]; _, P, N = buf["standing"]
            im.paste(smooth(P, N, mat, tone, v, 398, 440), (i * 402, y))
        y += 440
    title(y, "game pixels x6, lying poses (before | after)"); y += 24
    for r, (n, k) in enumerate(POSES[1:]):
        for i, on in enumerate((False, True)):
            d_ = data[on][2][n][0]
            im.paste(pixels(*game(st, d_, True), 6)(44, 52), (i * 402 + 67, y + r * 316))
    y += 3 * 316
    title(y, "the middle pose: before | new skin weights + muscle | + shoulder limit on the pose"); y += 24
    for i, (on, fix) in enumerate(((False, False), (True, False), (True, True))):
        undo = open_shoulders(st) if fix else None
        rows, mat, tone = muscled(on); _, P, N = posed(st, rows, mat, 3, tone)
        im.paste(smooth(P, N, mat, tone, "top", 264, 420, light=(-0.4, 0.4, 0.82)), (i * 268, y))
        if undo: undo()
    y += 420
    im.crop((0, 0, W, y)).save(HERE / "before_after.png"); print(HERE / "before_after.png")

if __name__ == "__main__": main()
