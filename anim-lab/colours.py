"""Colours of the walk in the game's own palette. Ramps are picked by hand from the ten colours the game's walk uses; the
   light thresholds and per-material exposure are then searched so our colour *mix* matches the game's (pose does not matter).
   python colours.py  -> skin.json["p_col"]"""
import json, collections
import numpy as np
from PIL import Image
import draw, skin
from catalog import load, RAW

K, plum_k, slate, navy, plum, teal, red, tan, light, mint = (0, 0, 0), (30, 25, 33), (30, 50, 60), (44, 66, 103), (97, 44, 68), (38, 113, 109), (155, 71, 79), (180, 118, 89), (196, 158, 115), (89, 171, 144)
PAL = np.array([K, plum_k, slate, navy, plum, teal, red, tan, light, mint])
RAMPS = dict(pants=[K, plum_k, slate, slate, navy], vest=[K, plum_k, slate, navy, teal], shirt=[K, plum_k, slate, navy, navy],
             dark=[K, K, plum_k, plum_k, slate], boot=[K, plum_k, (71, 46, 46), (101, 71, 57), (149, 103, 70)], hood=[plum_k, slate, teal, teal, mint])
SKINRAMP = [plum, plum, plum, red, tan]

def shares(images):
    c = np.zeros(len(PAL))
    for a in images:
        px = a[a[..., 3] > 128][:, :3].astype(float); c += np.bincount(((px[:, None] - PAL[None]) ** 2).sum(-1).argmin(1), minlength=len(PAL))
    return c / c.sum()

cat = load()["bs_actor_animations"]; img = Image.open(RAW / "textures__spritesheets__bs_actor_animations.png").convert("RGBA")
game = shares([np.array(img.crop((x, y, x + w, y + h))) for x, y, w, h in cat["player_unarmed_walk"].values()])
data = dict(np.load("out/operator/walk.npz")); n = int(data["meta|frames"]); S = json.load(open("skin.json"))
skin.d = data; skin.STATIC.clear(); bufs = [skin.buffers(f"f{i:02d}", np.zeros(8)) for i in range(n)]       # legs hidden: upper body only
def mix(p): return np.minimum(shares([draw.render(b, p, skin.KEEP)[0] for b in bufs]), game).sum()
p = dict(S["p_anim"], legparts=data["meta|legparts"].tolist()); print("colour mix match before: %.0f%%" % (100 * mix(p)))
p.update(ramps=RAMPS, skinramp=SKINRAMP, out_r=0, out_g=0, out_b=0); p["face"] = [light, tan, plum_k]
print("with the game's palette, settings unchanged: %.0f%%" % (100 * mix(p)))
rng = np.random.default_rng(2); best = mix(p); KEYS = ["bias_vest", "bias_shirt", "bias_pants", "bias_dark", "bias_hood", "c0", "d1", "d2", "d3"]
for it in range(700):
    q = dict(p)
    for k in rng.choice(KEYS, rng.integers(1, 4), replace=False):
        lo, hi = (-0.6, 0.6) if k.startswith("bias") else (0.04, 0.45); q[k] = float(np.clip(q[k] + rng.normal(0, 0.12), lo, hi))
    v = mix(q)
    if v > best: best, p = v, q
print("after fitting light: %.0f%%" % (100 * best))
ours = shares([draw.render(b, p, skin.KEEP)[0] for b in bufs])
print("share per colour   " + "  ".join(f"{a:.0%}/{b:.0%}" for a, b in zip(game, ours)), "(game/ours)")
# legs, against the game's own leg frames (drawn alone, the way the game layers them)
leg_game = shares([np.array(img.crop((x, y, x + w, y + h))) for x, y, w, h in cat["player_legs_walk"].values()])
skin.d = {k: (~v if k.endswith("|leg") else v) for k, v in data.items()}; skin.STATIC.clear(); legs = [skin.buffers(f"f{i:02d}", np.zeros(8)) for i in range(n)]
def legmix(q): return np.minimum(shares([draw.render(b, q, skin.KEEP)[0] for b in legs]), leg_game).sum()
p["ramps"] = dict(p["ramps"], pants=[plum_k, slate, slate, slate, navy]); p["legrim"] = plum_k
best = legmix(p); base_u = mix(p); choice = None
for rim in (K, plum_k):
    for bias in np.arange(-0.3, 0.61, 0.06):
        q = dict(p, legrim=rim, bias_pants=float(bias))
        v = legmix(q) + (mix(q) - base_u)
        if v > best: best, choice = v, q
if choice: p = choice
print("legs colour mix %.0f%% | upper body %.0f%%" % (100 * legmix(p), 100 * mix(p)))

p.pop("legparts"); S["p_col"] = p; json.dump(S, open("skin.json", "w"), indent=1)
