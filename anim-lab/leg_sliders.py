"""Slider page for the leg stride, the game's animation beside ours (local only: it embeds game art).
   Needs out/operator/sweep/leg_<anim>_<stride>.npz (anim_export.py STRIDE).  python leg_sliders.py -> out/operator/leg_sliders.html"""
import base64, io, json
import numpy as np
from PIL import Image
import draw, skin
from catalog import load, RAW, OUT

STRIDE = ["0.2", "0.35", "0.5", "0.7", "1.0"]; S = 64
ANIMS = {"walk": ("player_unarmed_walk", "player_legs_walk"), "jog": ("player_unarmed_run", "player_legs_walk"),
         "sprint": ("player_unarmed_run", "player_legs_walk"), "vault": ("player_climb", None)}
cat = load()["bs_actor_animations"]; img = Image.open(RAW / "textures__spritesheets__bs_actor_animations.png").convert("RGBA")
def game_frames(name):
    c = cat[name]; return [img.crop((x, y, x + w, y + h)) for x, y, w, h in (c[k] for k in sorted(c, key=int))]
def centred(im):
    o = Image.new("RGBA", (S, S)); o.alpha_composite(im, ((S - im.width) // 2, (S - im.height) // 2)); return np.array(o)
p0 = json.load(open("skin.json"))["p_anim"]; raw = {}; ms = {}; count = {}; lengths = {}
for a, (up, legs) in ANIMS.items():
    for s in STRIDE:
        data = dict(np.load(OUT / "operator" / "sweep" / f"leg_{a}_{s}.npz")); n = count[a] = int(data["meta|frames"])
        ms[a] = 1110 / n if a == "vault" else float(data["meta|seconds"]) * 1000 / n
        p = dict(p0, legparts=data["meta|legparts"].tolist())
        skin.d = {k: (np.zeros_like(v) if k.endswith("|leg") else v) for k, v in data.items()}; skin.STATIC.clear()
        raw[a, s] = [draw.render(skin.buffers(f"f{i:02d}", np.zeros(8)), p, skin.KEEP)[0] for i in range(n)]
        lengths[a, s] = max(np.ptp(np.nonzero((f[..., 3] > 0).any(1))[0]) + 1 for f in raw[a, s])
    g = game_frames(up)
    if a == "vault": g = g[2:]
    if legs:
        lg = game_frames(legs); out = []
        for i in range(count[a]):
            f = Image.fromarray(centred(lg[i * len(lg) // count[a]])); f.alpha_composite(Image.fromarray(centred(g[i % len(g)]))); out.append(np.array(f))
    else: out = [centred(f) for f in g[:count[a]]]
    raw[a, "game"] = out; lengths[a, "game"] = max(np.ptp(np.nonzero((f[..., 3] > 0).any(1))[0]) + 1 for f in out)
everything = np.any([f[..., 3] > 0 for fr in raw.values() for f in fr], axis=0); ys, xs = np.nonzero(everything)
x0, y0, x1, y1 = max(xs.min() - 1, 0), max(ys.min() - 1, 0), min(xs.max() + 2, S), min(ys.max() + 2, S)
D = {}
for k, fr in raw.items():
    b = io.BytesIO(); Image.fromarray(np.concatenate([f[y0:y1, x0:x1] for f in fr], 1), "RGBA").save(b, "PNG")
    D["|".join(k)] = "data:image/png;base64," + base64.b64encode(b.getvalue()).decode()
page = """<!doctype html><meta charset="utf-8"><title>Leg stride slider</title>
<style>body{margin:0;padding:16px;background:#3a3c46;color:#eee;font:14px system-ui}figure{display:inline-block;margin:0 12px 0 0;width:46%;max-width:400px}
canvas{image-rendering:pixelated;width:100%;border:1px solid #555a68}label{display:block;margin:10px 0}input[type=range]{width:260px;vertical-align:middle}
b{display:inline-block;width:110px}code{background:#262830;padding:3px 6px;border-radius:4px;user-select:all}</style>
<figure><canvas id="game"></canvas><figcaption>game</figcaption></figure><figure><canvas id="ours"></canvas><figcaption>ours</figcaption></figure>
<label><b>Animation</b><select id="anim"><option>walk</option><option>jog</option><option>sprint</option><option>vault</option></select></label>
<label><b>Leg stride</b><input id="stride" type="range" min="0" max="4" value="2"> <span id="sv"></span></label>
<label><b>Speed</b><input id="speed" type="range" min="25" max="200" value="100"> <span id="pv"></span></label>
<p>Setting to tell me: <code id="out"></code></p>
<script>
const D = __DATA__, ST = __STRIDE__, W = __W__, H = __H__, MS = __MS__, N = __N__, Z = 9, imgs = {};
for (const k in D) { imgs[k] = new Image(); imgs[k].src = D[k]; }
const $ = i => document.getElementById(i);
let t = 0, last = performance.now();
function tick(now) {
  const a = $("anim").value, s = ST[$("stride").value];
  t += (now - last) * ($("speed").value / 100) / MS[a]; last = now; const f = Math.floor(t) % N[a];
  for (const [id, key] of [["game", a + "|game"], ["ours", a + "|" + s]]) {
    const c = $(id); if (c.width !== W * Z) { c.width = W * Z; c.height = H * Z; }
    const g = c.getContext("2d"); g.imageSmoothingEnabled = false; g.clearRect(0, 0, c.width, c.height);
    if (imgs[key].complete) g.drawImage(imgs[key], f * W, 0, W, H, 0, 0, W * Z, H * Z);
  }
  $("sv").textContent = s; $("pv").textContent = $("speed").value + "%"; $("out").textContent = a + ", legs " + s;
  requestAnimationFrame(tick);
}
requestAnimationFrame(tick);
</script>"""
for k, v in (("__DATA__", D), ("__STRIDE__", STRIDE), ("__W__", int(x1 - x0)), ("__H__", int(y1 - y0)), ("__MS__", ms), ("__N__", count)):
    page = page.replace(k, json.dumps(v))
(OUT / "operator" / "leg_sliders.html").write_text(page, encoding="utf-8")
for a in ANIMS: print(f"{a:7s} longest frame, px: game {lengths[a, 'game']} | " + "  ".join(f"{s}: {lengths[a, s]}" for s in STRIDE))
