from lib import *
import step2 as T

def main():
    st = T._STUDIO
    im = Image.new("RGB", (800, 470), (40, 40, 46)); d = ImageDraw.Draw(im)
    for i, (label, on, fix) in enumerate((("as before", False, False), ("shoulder limit", False, True), ("limit + muscle", True, True))):
        undo = open_shoulders(st) if fix else None
        rows, mat, tone = T.muscled(on); buf, P, N = posed(st, rows, mat, 3, tone)
        im.paste(smooth(P, N, mat, tone, "top", 264, 440, light=(-0.4, 0.4, 0.82)), (i * 268, 28)); d.text((i * 268 + 8, 6), label, font=font(15), fill=(255, 220, 140))
        if undo: undo()
    im.save(HERE / "diag.png")

main()
