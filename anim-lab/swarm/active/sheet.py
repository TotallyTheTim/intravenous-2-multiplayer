"""sheet.py <gif> <out.png> <row index> [every]: one case, every few frames, enlarged"""
import sys
from PIL import Image
g = Image.open(sys.argv[1]); rows = [int(x) for x in sys.argv[3].split(",")]; every = int(sys.argv[4]) if len(sys.argv) > 4 else 3
tiles = []
for r in rows:
    t = []
    for k in range(6, g.n_frames, every):
        g.seek(k); t.append(g.convert("RGB").crop((110, 24 + r * 146 + 22, 250, 24 + r * 146 + 146)))
    tiles.append(t)
n = max(len(t) for t in tiles); cols = 9; W, H = 140, 124
lines = sum((len(t) + cols - 1) // cols for t in tiles)
out = Image.new("RGB", (cols * W, lines * H + 6 * len(rows)), (40, 30, 30)); y = 0
for t in tiles:
    for i, im in enumerate(t): out.paste(im, (i % cols * W, y + i // cols * H))
    y += (len(t) + cols - 1) // cols * H + 6
out.resize((out.width * 3 // 2, out.height * 3 // 2), Image.NEAREST).save(sys.argv[2])
