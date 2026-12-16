import itertools, numpy as np
from PIL import Image
import shade, topdown as T
from catalog import load, RAW, OUT
d = np.load(OUT / "operator" / "poses.npz"); cat = load()["bs_actor_animations"]; img = Image.open(RAW / "textures__spritesheets__bs_actor_animations.png").convert("RGBA")
names = ["idle", "walk_a", "pistol"]; refs = {"idle": ("player_unarmed_idle", 1), "walk_a": ("player_unarmed_walk", 4), "pistol": ("player_mk23_walk", 1)}
target = np.mean([shade.stats(np.array(img.crop((x, y, x + w, y + h)))) for x, y, w, h in (cat[a][i] for a, i in refs.values())], axis=0)
res = []
for power, scale, gain, ao in itertools.product((1.2, 1.8), (0.55, 0.75, 0.95), (1.15, 1.35), (0.25, 0.4)):
    p = dict(shade.P, power=power, ao=ao, gain=gain, cuts=tuple(c * scale for c in shade.P["cuts"]))
    s = np.mean([shade.stats(shade.sprite(d, n, p)) for n in names], axis=0)
    res.append((float((np.abs(s - target) / np.array([10, 8, 10])).sum()), power, scale, gain, ao, s.round(1)))
res.sort(key=lambda r: r[0])
print("target", target.round(1)); [print(r) for r in res[:4]]
