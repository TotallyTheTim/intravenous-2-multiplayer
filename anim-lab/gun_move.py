"""Walking and sprinting with a held gun, beside the game's walk with it (the game has no armed sprint). Local only.
   python gun_move.py m4  (needs out/operator/walk_m4.npz and sprint_m4.npz)  -> out/operator/{walk,sprint}_m4_vs_game.gif, _frames.png"""
import json, sys
import numpy as np
from PIL import Image, ImageDraw
import draw, skin, gunart
from catalog import load, RAW

gun = sys.argv[1]; S = 64; p0 = json.load(open("skin.json"))["p_anim"]
cat = load()["bs_actor_animations"]; img = Image.open(RAW / "textures__spritesheets__bs_actor_animations.png").convert("RGBA")
def game(name):
    c = cat[name]; return [img.crop((x, y, x + w, y + h)) for x, y, w, h in (c[k] for k in sorted(c, key=int))]
def head_xy(a):
    r, g, b = (a[..., i].astype(int) for i in range(3)); m = (a[..., 3] > 0) & (g > r + 25) & (g >= b - 12) & (g > 70)
    ys, xs = np.nonzero(m); return np.median(xs), np.median(ys)
W, H, Z = 44, 64, 8; AT = (W / 2 - 1, 34)                                   # where the head goes in each panel
def shift(a): return (int(round(AT[0] - a[0])), int(round(AT[1] - a[1])))

torso, legs = game(f"player_{gun}_walk"), game("player_legs_walk")
tx = shift(head_xy(np.array(torso[0])))
def game_frame(i):
    t = torso[i % len(torso)]; lg = legs[i % len(legs)]; out = Image.new("RGBA", (W, H))
    cx, cy = tx[0] + torso[0].width // 2, tx[1] + head_xy(np.array(torso[0]))[1]     # legs sit under the head
    out.paste(lg, (int(round(AT[0] - lg.width / 2 + 1)), int(round(AT[1] - lg.height / 2))), lg)
    out.alpha_composite(t, tx) if min(tx) >= 0 else out.paste(t, tx, t)
    return out

for move in ("walk", "sprint"):
    data = dict(np.load(f"out/operator/{move}_{gun}.npz")); n = int(data["meta|frames"]); ms = int(round(float(data["meta|seconds"]) * 1000 / n / 10)) * 10
    p = dict(p0, legparts=data["meta|legparts"].tolist())
    skin.d = {k: (np.zeros_like(v) if k.endswith("|leg") else v) for k, v in data.items()}; skin.STATIC.clear()
    bodies, ours = [], []
    for i in range(n):
        b = skin.buffers(f"f{i:02d}", np.zeros(8)); body = draw.render(b, p, skin.KEEP)[0]; bodies.append(body)
        ours.append(Image.fromarray(gunart.composite(body, b["h"], gun, data[f"f{i:02d}|gunat"], data[f"f{i:02d}|gunrot"], data[f"f{i:02d}|gunpivot"]), "RGBA"))
    centre = np.mean([head_xy(b) for b in bodies], axis=0); o = shift(centre)
    frames = []
    for i, im in enumerate(ours):
        a = Image.new("RGBA", (W, H)); a.paste(im, o, im)
        s = Image.new("RGBA", (W * Z * 2 + 8, H * Z + 20), (58, 60, 70, 255)); d = ImageDraw.Draw(s)
        d.text((6, 4), "game: walk" + ("" if move == "walk" else " (no armed sprint)"), fill=(235, 235, 235)); d.text((W * Z + 14, 4), f"ours: {move}", fill=(235, 235, 235))
        for k, f in enumerate((game_frame(i), a)): s.alpha_composite(f.resize((W * Z, H * Z), Image.NEAREST), (k * (W * Z + 8), 20))
        frames.append(s.convert("RGB"))
    frames[0].save(f"out/operator/{move}_{gun}_vs_game.gif", save_all=True, append_images=frames[1:], duration=ms, loop=0)
    half = [f.resize((f.width // 2, f.height // 2), Image.NEAREST) for f in frames]; cols = 7
    sheet = Image.new("RGB", (half[0].width * cols, half[0].height * ((n + cols - 1) // cols)), (38, 40, 48))
    for i, f in enumerate(half): sheet.paste(f, (i % cols * f.width, i // cols * f.height))
    sheet.save(f"out/operator/{move}_{gun}_frames.png"); print(move, n, "frames at", ms, "ms")
