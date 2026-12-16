from PIL import Image
import sys
d = "out/operator"; ref = Image.open(sys.argv[1]).convert("RGBA")
def load(n): return Image.open(f"{d}/{n}.png").convert("RGBA")
rows = [["front", "side", "back", "top"], ["flex_front", "aim_front", "aim_side", "aim_top"], ["overhead_front", "crouch_front", "crouch_side", None]]
w, h = load("front").size
sheet = Image.new("RGBA", (w * 4 + 320, h * 3), (58, 60, 70, 255))
r = ref.resize((int(ref.width * 488 / ref.height), 488), Image.NEAREST); sheet.alpha_composite(r, ((320 - r.width) // 2, h + (h - 488) // 2))
for j, row in enumerate(rows):
    for i, n in enumerate(row):
        if n: sheet.alpha_composite(load(n), (320 + i * w, j * h))
sheet.resize((sheet.width * 3 // 5, sheet.height * 3 // 5), Image.LANCZOS).save(f"{d}/sheet.png")
