"""The game's gun idles beside ours (local only: shows game art).  python guns_vs.py -> out/operator/guns_vs_game.gif/.png"""
import json
import numpy as np
from PIL import Image, ImageDraw
import draw, skin, gunart
from catalog import load, RAW
NAMES_ = ["p89", "mk23", "revolver", "mp5", "m4", "870", "r700"]
cat = load()["bs_actor_animations"]; img = Image.open(RAW / "textures__spritesheets__bs_actor_animations.png").convert("RGBA")
S = 64; p0 = json.load(open("skin.json"))["p_anim"]
def head_xy(a):                                    # the teal highlight on the top of the head: what both are lined up on
    r, g, b = (a[..., i].astype(int) for i in range(3)); m = (a[..., 3] > 0) & (g > r + 25) & (g >= b - 12) & (g > 70)
    ys, xs = np.nonzero(m); return np.median(xs), np.median(ys)
def game(name):
    c = cat.get(f"player_{name}_idle_breathe") or cat[f"player_{name}_idle"]; out, bodies = [], []
    for k in sorted(c, key=int): x, y, w, h = c[k]; out.append(img.crop((x, y, x + w, y + h)))
    return out
def ours(name):
    data = dict(np.load(f"out/operator/idle_{name}.npz")); n = int(data["meta|frames"]); p = dict(p0, legparts=data["meta|legparts"].tolist())
    skin.d = data; skin.STATIC.clear()                                # legs stay hidden: the game layers them separately
    out, bodies = [], []
    for i in range(n):
        b = skin.buffers(f"f{i:02d}", np.zeros(8)); body = draw.render(b, p, skin.KEEP)[0]; bodies.append(body)
        out.append(Image.fromarray(gunart.composite(body, b["h"], name, data[f"f{i:02d}|gunat"], data[f"f{i:02d}|gunrot"], data[f"f{i:02d}|gunpivot"]), "RGBA"))
    return out, bodies
W, H, Z = 34, 48, 8
def place(im, anchor):
    out = Image.new("RGBA", (W, H)); out.paste(im, (int(round(W / 2 - 1 - anchor[0])), int(round(H - 12 - anchor[1]))), im); return out
G, O_ = {}, {}
for n in NAMES_:
    g, (o, body) = game(n), ours(n)
    ga, oa = head_xy(np.array(g[0])), head_xy(body[0])
    G[n] = [place(f, ga) for f in g]; O_[n] = [place(f, oa) for f in o]
    top = lambda a: int(np.nonzero((np.array(a)[..., 3] > 0).any(1))[0][0])
    print(f"{n:9s} muzzle row game {top(G[n][0])}  ours {top(O_[n][0])}")
def sheet(i):
    s = Image.new("RGBA", (len(NAMES_) * (W * Z + 8), 2 * (H * Z) + 40), (58, 60, 70, 255)); d = ImageDraw.Draw(s)
    for k, n in enumerate(NAMES_):
        x = k * (W * Z + 8); d.text((x + 6, 4), n + "  game", fill=(235, 235, 235)); d.text((x + 6, H * Z + 24), "ours", fill=(235, 235, 235))
        s.alpha_composite(G[n][i % len(G[n])].resize((W * Z, H * Z), Image.NEAREST), (x, 16))
        s.alpha_composite(O_[n][i % len(O_[n])].resize((W * Z, H * Z), Image.NEAREST), (x, H * Z + 40))
    return s.convert("RGB")
frames = [sheet(i) for i in range(10)]
frames[0].save("out/operator/guns_vs_game.gif", save_all=True, append_images=frames[1:], duration=120, loop=0)
frames[0].save("out/operator/guns_vs_game.png")
