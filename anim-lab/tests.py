"""Phase 1c: every player_* animation becomes a named test (group + contact sheet) and an index.html. Local only."""
import json, pathlib, html
from catalog import load, sheet, OUT
GROUPS = [  # first match wins
    ("walk", ("_walk", "legs_walk")), ("sprint", ("_run",)), ("crawl", ("crawl",)), ("prone", ("prone", "get_up")),
    ("reload", ("reload", "slide_rack")), ("shoot", ("shoot", "_fire")), ("idle", ("idle",)), ("melee", ("melee", "kick", "kill", "finish_off")),
    ("death", ("death",)), ("interact", ("interact", "take", "lockpick", "grab_body", "phone", "gesture", "interrogate", "inhaler", "use", "throw", "place", "climb", "vent", "choke")),
]
def group(a):
    for g, keys in GROUPS:
        if any(k in a for k in keys): return g
    return "other"
cat = load(); s = "bs_actor_animations"
anims = sorted(a for a in cat[s] if a.startswith("player_"))
tests = {}
for a in anims:
    g = group(a); d = OUT / "tests" / g; d.mkdir(parents=True, exist_ok=True)
    sheet(cat, s, a, scale=3, path=d / f"{a}.png")
    fr = cat[s][a]; tests.setdefault(g, []).append({"anim": a, "frames": len(fr), "size": [max(r[2] for r in fr.values()), max(r[3] for r in fr.values())]})
(OUT / "tests.json").write_text(json.dumps(tests, indent=1))
rows = ["<meta charset=utf-8><style>body{background:#222;color:#ddd;font:14px sans-serif}img{image-rendering:pixelated;display:block;margin:4px 0 14px}</style><h1>player_* animation tests</h1>"]
for g in [g for g, _ in GROUPS] + ["other"]:
    if g not in tests: continue
    rows.append(f"<h2>{g} ({len(tests[g])})</h2>")
    for t in tests[g]: rows.append(f"<div>{html.escape(t['anim'])} - {t['frames']} frames, {t['size'][0]}x{t['size'][1]} px</div><img src='tests/{g}/{t['anim']}.png'>")
(OUT / "index.html").write_text("\n".join(rows))
print({g: len(v) for g, v in tests.items()}, "-> out/index.html")
