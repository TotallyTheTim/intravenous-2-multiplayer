"""Slider page for the runs' arm settings. Needs out/operator/sweep/<anim>_<spread>_<reach>.npz (see anim_export.py SPREAD / TUCK).
   python sliders.py  -> out/operator/arm_sliders.html (self-contained, local)"""
import base64, io, json
import numpy as np
from PIL import Image
import draw, skin
from catalog import OUT

ANIMS, SPREAD, REACH = ["sprint", "jog"], ["0.1", "0.3", "0.5", "0.75", "1.0"], ["0.6", "1.0", "1.4"]
S = 64; p0 = json.load(open("skin.json"))["p_anim"]; data_out = {}; box = [S, S, 0, 0]; raw = {}; ms = {}
for a in ANIMS:
    for s in SPREAD:
        for r in REACH:
            data = dict(np.load(OUT / "operator" / "sweep" / f"{a}_{s}_{r}.npz")); n = int(data["meta|frames"]); ms[a] = float(data["meta|seconds"]) * 1000 / n
            p = dict(p0, legparts=data["meta|legparts"].tolist())
            for part in ("whole", "upper"):
                skin.d = {k: (np.zeros_like(v) if part == "whole" and k.endswith("|leg") else v) for k, v in data.items()}; skin.STATIC.clear()
                fr = [draw.render(skin.buffers(f"f{i:02d}", np.zeros(8)), p, skin.KEEP)[0] for i in range(n)]
                raw[a, s, r, part] = fr
                ys, xs = np.nonzero(np.any([f[..., 3] > 0 for f in fr], axis=0)); box = [min(box[0], xs.min()), min(box[1], ys.min()), max(box[2], xs.max() + 1), max(box[3], ys.max() + 1)]
x0, y0, x1, y1 = max(box[0] - 1, 0), max(box[1] - 1, 0), min(box[2] + 1, S), min(box[3] + 1, S); w, h = x1 - x0, y1 - y0
for k, fr in raw.items():
    strip = np.concatenate([f[y0:y1, x0:x1] for f in fr], axis=1); b = io.BytesIO(); Image.fromarray(strip, "RGBA").save(b, "PNG")
    data_out["|".join(k)] = "data:image/png;base64," + base64.b64encode(b.getvalue()).decode()
page = """<!doctype html><meta charset="utf-8"><title>Run arm sliders</title>
<style>body{margin:0;padding:16px;background:#3a3c46;color:#eee;font:14px system-ui}canvas{image-rendering:pixelated;background:#3a3c46;border:1px solid #555a68;margin-right:12px;max-width:47%}
label{display:block;margin:10px 0}input[type=range]{width:260px;vertical-align:middle}b{display:inline-block;width:110px}code{background:#262830;padding:3px 6px;border-radius:4px;user-select:all}</style>
<div><canvas id="whole"></canvas><canvas id="upper"></canvas></div>
<label><b>Animation</b><select id="anim"><option value="sprint">sprint</option><option value="jog">jog</option></select></label>
<label><b>Arm width</b><input id="spread" type="range" min="0" max="4" value="1"> <span id="sv"></span></label>
<label><b>Arm reach</b><input id="reach" type="range" min="0" max="2" value="1"> <span id="rv"></span></label>
<label><b>Speed</b><input id="speed" type="range" min="25" max="200" value="100"> <span id="pv"></span></label>
<p>Setting to tell me: <code id="out"></code></p>
<script>
const D = __DATA__, SP = __SPREAD__, RE = __REACH__, W = __W__, H = __H__, MS = __MS__, N = 14, Z = 9, imgs = {};
for (const k in D) { imgs[k] = new Image(); imgs[k].src = D[k]; }
const $ = i => document.getElementById(i);
let t = 0, last = performance.now();
function tick(now) {
  const a = $("anim").value, s = SP[$("spread").value], r = RE[$("reach").value], sp = $("speed").value / 100;
  t += (now - last) * sp / MS[a]; last = now; const f = Math.floor(t) % N;
  for (const part of ["whole", "upper"]) {
    const c = $(part); if (c.width !== W * Z) { c.width = W * Z; c.height = H * Z; }
    const g = c.getContext("2d"); g.imageSmoothingEnabled = false; g.clearRect(0, 0, c.width, c.height);
    const im = imgs[[a, s, r, part].join("|")]; if (im.complete) g.drawImage(im, f * W, 0, W, H, 0, 0, W * Z, H * Z);
  }
  $("sv").textContent = s; $("rv").textContent = r; $("pv").textContent = $("speed").value + "%";
  $("out").textContent = a + ", width " + s + ", reach " + r;
  requestAnimationFrame(tick);
}
requestAnimationFrame(tick);
</script>"""
for k, v in (("__DATA__", data_out), ("__SPREAD__", SPREAD), ("__REACH__", REACH), ("__W__", int(w)), ("__H__", int(h)), ("__MS__", ms)):
    page = page.replace(k, json.dumps(v))
(OUT / "operator" / "arm_sliders.html").write_text(page, encoding="utf-8")
# still sheet to check by eye: width down the side (first frame pair), reach 1.0
rows = [np.concatenate([raw["sprint", s, "1.0", "whole"][i][y0:y1, x0:x1] for i in (0, 2, 4, 7, 9)], axis=1) for s in SPREAD]
sheet = Image.new("RGBA", (rows[0].shape[1], sum(r.shape[0] for r in rows)), (58, 60, 70, 255)); y = 0
for r_ in rows: sheet.alpha_composite(Image.fromarray(r_, "RGBA"), (0, y)); y += r_.shape[0]
sheet.resize((sheet.width * 5, sheet.height * 5), Image.NEAREST).save(OUT / "operator" / "arm_sheet.png")
print("page", (OUT / "operator" / "arm_sliders.html").stat().st_size // 1024, "KB | crop", w, "x", h)
