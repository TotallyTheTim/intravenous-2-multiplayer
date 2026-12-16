"""needed.py + catalog + clips + results.json -> anims.html, anims.json, img/*.png.  python report.py"""
import html, json, os, re, sys
import numpy as np
from PIL import Image
from common import *
from render import render_clip
from goonfix import convert
from posemath import load as load_bones
from compare import sprite, build, label, tag, cat
import needed

IMG = ANIMS / "img"; IMG.mkdir(exist_ok=True)
CELL = 72

# ---------------------------------------------------------------------------- which sprites belong to which entry
who = {}
for sheet, anims in cat.items():
    for name, fr in anims.items():
        p, rest = name.split("_", 1)
        who.setdefault(p, {})[rest] = len(fr)
prefix = {"player": "player", "goon": "bandit1"}
for x in needed.E: x["sprites"] = {}
left = []
for person, rig in prefix.items():
    for rest, n in sorted(who[rig].items()):
        for x in needed.E:
            if x["who"] == person and re.match(x["pat"], rest): x["sprites"][f"{rig}_{rest}"] = n; break
        else: left.append(f"{rig}_{rest}")
for person in needed.STORY:
    base = {**who["bandit1"], **who["player"]} if needed.STORY[person] == "both" else who[prefix[needed.STORY[person]]]
    for rest, n in sorted(who[person].items()):
        if rest in base: continue
        for x in needed.E:
            if x["who"] in ("story", "civ") and re.match(x["pat"], f"{person}:{rest}"): x["sprites"][f"{person}_{rest}"] = n; break
        else: left.append(f"{person}_{rest}")
entries = [x for x in needed.E if x["sprites"]]
print("entries", len(entries), "sprites placed", sum(len(x["sprites"]) for x in entries), "not placed", len(left))
print(" ".join(left))

# ---------------------------------------------------------------------------- pictures
def pick(n, k=8): return list(range(n)) if n <= k else [round(i * (n - 1) / (k - 1)) for i in range(k)]
def strip(images, path):
    size = max([CELL] + [max(i.size) for i in images])
    out = Image.new("RGBA", (size * len(images), size), (0, 0, 0, 0))
    for k, im in enumerate(images): out.alpha_composite(im, (k * size + (size - im.width) // 2, (size - im.height) // 2))
    out.save(path); return {"src": path.relative_to(ANIMS).as_posix(), "w": out.width, "h": out.height}
def game_strip(name):
    fr = sprite(name)
    return strip([fr[i] for i in pick(len(fr))], IMG / f"game_{name}.png")
def ours_strip(rig, path, out):
    a = np.fromfile(path, np.float32); n = a.size // ((19 if rig == "player" else 21) * 16)
    frames = render_clip(rig, path, pick(n))
    return strip([Image.fromarray(f).crop((64 - CELL // 2, 64 - CELL // 2, 64 + CELL // 2, 64 + CELL // 2)) for f in frames], out)
def candidate(rig, spec, count, key):
    f = build(spec, count, rig)
    if rig == "goon":
        g = f.with_name(f.stem + "_21.bin")
        if not g.exists(): convert(load_bones(f, 19)).tofile(g)
        f = g
    return ours_strip(rig, f, IMG / f"cand_{rig}_{key}.png")

# export all candidates that are missing in one Blender run per rig
for rig in ("player", "goon"):
    jobs = {}
    for x in entries:
        r = "goon" if x["who"] == "goon" else "player"
        if r != rig or not x["cands"]: continue
        n = max(2, min(x["sprites"].values()) if not x["show"] else len(sprite(x["show"].replace(":", "_") if ":" in x["show"] else f"{prefix.get(x['who'])}_{x['show']}")))
        for s in x["cands"]:
            for p in (s["parts"] if "parts" in s else [s]):
                j = dict(p, count=p.get("count", n)); f = ANIMS / "work" / "cand" / f"{rig}_{tag(dict(j, rig=rig))}.bin"
                if not f.exists(): jobs[str(f)] = dict(j, out=f)
    if jobs: blender(rig, list(jobs.values()), "cand_report_" + rig)

data = []
for x in entries:
    rig = "goon" if x["who"] == "goon" else "player"
    pre = prefix.get(x["who"])
    if x["show"]: name = x["show"].replace(":", "_") if (":" in x["show"] or pre is None) else f"{pre}_{x['show']}"
    else: name = next(iter(x["sprites"]))
    if name not in x["sprites"] and x["who"] in ("player", "goon"): name = next(iter(x["sprites"]))
    count = max(2, len(sprite(name)))
    d = {k: x[k] for k in ("who", "group", "action", "loop", "speed", "rating", "note")}
    d["weapon"] = x["cls"]; d["sprites"] = x["sprites"]; d["shown"] = name
    d["frames"] = sorted(set(x["sprites"].values()))
    d["ragdoll"] = x["rating"] == "ragdoll"
    d["game"] = game_strip(name)
    d["clips"] = []
    for c in x["clips"]:
        folder = "clips" if (ANIMS / "clips" / rig / f"{c}.bin").exists() else "clips_unsure"
        path = ANIMS / folder / rig / f"{c}.bin"
        if not path.exists(): continue
        d["clips"].append({"id": c, "file": path.relative_to(ANIMS).as_posix(), "bones": 19 if rig == "player" else 21,
                           "frames": path.stat().st_size // ((19 if rig == "player" else 21) * 64),
                           "picture": ours_strip(rig, path, IMG / f"ours_{rig}_{c}.png")})
    d["candidates"] = []
    for s in x["cands"]:
        key = tag(dict(s=s, n=count))
        d["candidates"].append({"label": label(s), "picture": candidate(rig, s, count, key)})
    data.append(d)

order = ["close", "unsure", "missing", "ragdoll"]
counts = {w: {r: sum(1 for d in data if d["who"] == w and d["rating"] == r) for r in order} for w in ("player", "goon", "story", "civ")}
counts["total"] = {r: sum(counts[w][r] for w in ("player", "goon", "story", "civ")) for r in order}
counts["needed"] = len(data)
counts["applied"] = sum(1 for d in data if d["rating"] == "close" and d["clips"])
counts["clip_files"] = {f: len(list((ANIMS / f).rglob("*.bin"))) for f in ("clips", "clips_unsure")}
results = json.loads((ANIMS / "results.json").read_text())
json.dump({"counts": counts, "animations": data, "transitions": results, "sprites_not_listed": left},
          open(ANIMS / "anims.json", "w"), indent=1)
print(json.dumps(counts))

# ---------------------------------------------------------------------------- the page
def img(p, cls="s"):
    return f'<div class="scroll"><img class="{cls}" loading="lazy" src="{p["src"]}" width="{p["w"] * 2}" height="{p["h"] * 2}"></div>'
E_ = html.escape
def meta(d):
    names = sorted(d["sprites"])
    more = f"<details><summary>{len(names)} sprite animations</summary>" + ", ".join(f"{E_(n)} ({d['sprites'][n]})" for n in names) + "</details>"
    return (f'<b>{E_(d["action"])}</b><br>{E_(d["weapon"]) if d["weapon"] != "-" else E_(d["group"])}<br>'
            f'<small>{"/".join(map(str, d["frames"]))} frames, {"loops" if d["loop"] else "once"}, {E_(d["speed"])}</small>{more}')
def table(rows, show_cands):
    out = ['<table>']
    for d in rows:
        right = f'<small>game: {E_(d["shown"])}</small>{img(d["game"])}'
        for c in d["clips"]:
            right += f'<small>ours: {E_(c["file"])} ({c["frames"]} frames)</small>{img(c["picture"])}'
        if show_cands:
            for i, c in enumerate(d["candidates"]):
                right += f'<small>candidate {chr(65 + i)}: {E_(c["label"])}</small>{img(c["picture"])}'
        note = f'<p>{E_(d["note"])}</p>' if d["note"] else ""
        out.append(f'<tr><td class="m"><span class="r {d["rating"]}">{d["rating"]}</span><br>{meta(d)}{note}</td><td>{right}</td></tr>')
    return "".join(out) + "</table>"
WHO = [("player", "Player"), ("goon", "Goons (bandit1; police, mercs and the rest share the set)"), ("story", "Only story characters"), ("civ", "Civilians and prologue")]
def section(title, anchor, ratings, show_cands, intro):
    out = f'<h2 id="{anchor}">{title}</h2><p>{intro}</p>'
    for w, name in WHO:
        rows = [d for d in data if d["who"] == w and d["rating"] in ratings]
        if not rows: continue
        out += f"<h3>{name} ({len(rows)})</h3>"
        groups = list(dict.fromkeys(d["group"] for d in rows))
        for g in groups:
            out += f"<h4>{E_(g)}</h4>" + table([d for d in rows if d["group"] == g], show_cands)
    return out

def summary():
    out = "<table class='n'><tr><th></th><th>close</th><th>unsure</th><th>missing</th><th>ragdoll</th></tr>"
    for w, name in WHO + [("total", "Total")]:
        out += f"<tr><td>{name.split(' (')[0]}</td>" + "".join(f"<td>{counts[w][r]}</td>" for r in order) + "</tr>"
    return out + "</table>"

def full_list():
    out = "<table class='n'><tr><th>who</th><th>group</th><th>action</th><th>weapon</th><th>frames</th><th>loop</th><th>rating</th></tr>"
    for d in data:
        out += (f"<tr><td>{d['who']}</td><td>{E_(d['group'])}</td><td>{E_(d['action'])}</td><td>{E_(d['weapon'])}</td><td>{'/'.join(map(str, d['frames']))}</td>"
                f"<td>{'yes' if d['loop'] else 'no'}</td><td class='{d['rating']}'>{d['rating']}</td></tr>")
    return out + "</table>"

def transitions():
    r = results
    def f(v): return f"{v:.1f}"
    out = ['<h2 id="switching">Switching without restarting</h2>',
           '<p>Module: <code>lua/blend.lua</code> (LuaJIT, no dependencies). Wiring: <code>lua/integration.lua</code> (not applied, not run in the game). '
           'Match data per clip (feet and hand positions and velocities per frame, loop phase, stride): <code>motion/motion_player.json</code>, <code>motion/motion_goon.json</code>. '
           'Tests: <code>lua/test.lua</code>, numbers in <code>results.json</code>. Sprint (Sprint_Loop) and vault (ClimbUp_1m) are only unsure candidates; the logic is built on them anyway.</p>',
           '<p>How it works: a switch keeps both animations running and mixes them per bone (rotations as quaternions, down the hierarchy) with a weight going smoothly from old to new over 0.2 s. '
           'Walk and run share one step phase, lined up on which foot is ahead, so the same foot stays forward. A held speed between walk and sprint holds the mix. '
           'Actions enter at the frame closest to the present feet and hands; one-sided ones also choose between the clip and its mirror image so the arm in front stays in front. '
           'Reload and hand actions are layers with a weight per body part.</p>',
           '<h3>Pictures: blended on the left / top, naive restart from frame 0 on the right / bottom</h3>']
    for name, title in (("sprint", "Walk to sprint, mid step"), ("vault_left", "Vault with the left arm leading"), ("vault_right", "Vault with the right arm leading")):
        p = r["previews"][name]
        out.append(f'<h4>{title} (walk frame {p["walk_frame"]}{", mirrored clip chosen" if p.get("mirrored") else ""})</h4>'
                   f'<img src="img/{name}.gif" style="image-rendering:pixelated;max-width:100%"><div class="scroll"><img src="img/{name}_strip.png" style="image-rendering:pixelated"></div>')
    out.append('<h3>Tests run (60 steps a second, switch at every frame of the source clip)</h3><p>Foot step = furthest a foot moves in 1/60 s, in game pixels. Slide = how fast a planted foot moves over the ground, px/s.</p>'
               '<table class="n"><tr><th>switch</th><th>frames tried</th><th>worst foot step</th><th>naive restart</th><th>no switch (before / after)</th><th>slide (mean / worst)</th><th>slide naive</th><th>slide no switch</th><th>wrong foot forward (blend / naive)</th></tr>')
    for s in r["switches"]:
        out.append(f"<tr><td>{s['label']}</td><td>{s['switches']}</td><td>{f(s['worst_foot_step_px'])}</td><td>{f(s['worst_foot_step_naive_px'])}</td>"
                   f"<td>{f(s['steady_before']['worst_foot_step_px'])} / {f(s['steady_after']['worst_foot_step_px'])}</td><td>{f(s['slide_px_s'])} / {f(s['slide_worst_px_s'])}</td><td>{f(s['slide_naive_px_s'])}</td>"
                   f"<td>{f(s['steady_before']['slide_px_s'])} / {f(s['steady_after']['slide_px_s'])}</td><td>{s['wrong_foot_forward']} / {s['wrong_foot_forward_naive']}</td></tr>")
    v, L, m, g, li = r["vault"], r["layer"], r["mixing"], r["ragdoll"], r["limbs"]
    out.append("</table><ul>")
    out.append(f"<li>Idle to walk from all {r['idle_walk']['switches']} idle frames: worst foot step {f(r['idle_walk']['worst_foot_step_px'])} (naive {f(r['idle_walk']['worst_foot_step_naive_px'])}).</li>")
    out.append(f"<li>Switching again every 3 ticks, faster than the fade: worst foot step {f(r['hammering']['worst_foot_step_px'])}.</li>")
    out.append(f"<li>Vault from all {v['switches']} walk frames: leading arm kept {v['arm_rule_kept']}/{v['arm_rule_cases']} (mirrored chosen {v['mirrored_chosen']} times). Worst foot step {f(v['worst_foot_step_px'])} "
               f"(naive {f(v['worst_foot_step_naive_px'])}; the vault clip alone moves {f(v['clip_alone_worst_foot_step_px'])}), worst hand step {f(v['worst_hand_step_px'])} (naive {f(v['worst_hand_step_naive_px'])}).</li>")
    out.append(f"<li>Reload layer over a pistol walk: legs differ from the plain walk by {f(L['legs_differ_px'])} px; worst hand step {f(L['worst_hand_step_px'])}.</li>")
    out.append("<li>Held walk/sprint mix (sprint share: foot slide px/s): " + ", ".join(f"{int(h['sprint_share'] * 100)}%: {f(h['slide_px_s'])}" for h in m["held"])
               + f". Speeding up gradually: worst foot step {f(m['ramp_worst_foot_step_px'])}.</li>")
    out.append(f"<li>Limbs at 25/50/75% mixes over {li['pairs']} pairs of clips: length error {li['blend_length_error_px']:.0e} px, joint gap {li['blend_joint_gap_px']:.0e} px. "
               f"Averaging the matrices instead shortens limbs by up to {f(li['matrix_average_length_error_px'])} px.</li>")
    out.append(f"<li>Live pose into the ragdoll (goon sprinting): first ragdoll picture within {f(g['first_picture_vs_live_pose_px'])} px of the live pose; head keeps {g['head_forward_speed_carried']:.0f} and pelvis "
               f"{g['pelvis_forward_speed_carried']:.0f} px/s of the {g['body_speed_px_s']:.0f} px/s (without carry: {g['head_forward_speed_not_carried']:.0f} and {g['pelvis_forward_speed_not_carried']:.0f}).</li></ul>")
    out.append("<p><b>Not good yet:</b> feet slide about 40 px/s at full sprint, with or without a switch: the sprint candidate itself does not plant its feet. "
               "Stopping slides more than walking (13 px/s), because the step is faded out rather than finished. The game's real movement speeds were not measured; "
               "the speeds here are what the clips themselves cover, and integration.lua passes the game's leg rate instead. Nothing was run inside the game.</p>")
    return "".join(out)

mchecks = json.loads((ANIMS / "checks.json").read_text())
flag_rows = "".join(f"<li><code>{E_(k)}</code>: {E_(', '.join(v['flags']) if isinstance(v.get('flags'), list) else str(v.get('flags')))}</li>"
                    for k, v in mchecks["clips"].items() if v.get("flags"))
page = f"""<!doctype html><meta charset="utf-8"><title>3D animations: needed, applied, unsure, missing</title>
<style>
body{{font:14px/1.45 system-ui,sans-serif;background:#55575f;color:#eee;margin:16px}}
a{{color:#ffd86b}} table{{border-collapse:collapse;margin-bottom:12px}} td,th{{border:1px solid #777;padding:6px;vertical-align:top;text-align:left}}
table.n td,table.n th{{padding:2px 8px}} td.m{{width:220px;min-width:220px}} small{{color:#ccc;display:block}}
img.s{{image-rendering:pixelated;display:block;max-width:100%;height:auto}} .scroll{{overflow-x:auto;max-width:calc(100vw - 40px)}} td .scroll{{max-width:calc(100vw - 300px)}} td img.s{{max-width:calc(100vw - 300px)}}
.r{{padding:0 6px;border-radius:3px;color:#111}} .close{{background:#8fdc7a;color:#111}} .unsure{{background:#ffd86b;color:#111}} .missing{{background:#ff8d7d;color:#111}} .ragdoll{{background:#9cc4ff;color:#111}}
</style>
<h1>3D animations for Intravenous 3</h1>
<p><a href="#applied">Applied</a> | <a href="#unsure">Unsure: pick</a> | <a href="#missing">Missing</a> | <a href="#switching">Switching and blending</a> | <a href="#checks">Checks</a> | <a href="#all">Full list</a></p>
{summary()}
<p>{counts['needed']} entries (action x weapon class); {counts['applied']} have an applied clip; {counts['clip_files']['clips']} clip files in <code>clips/</code>, {counts['clip_files']['clips_unsure']} candidates in <code>clips_unsure/</code>.
Ratings were judged by eye from straight above against the game's frames; nothing has been run in the game. Strips show up to 8 frames spread over the animation.</p>
{section("Applied (close)", "applied", ("close",), False, "Game frames above, our exported clip below, same top-down camera.")}
{section("Unsure: pick a candidate", "unsure", ("unsure",), True, "Tell me the letter per row, or that none will do.")}
{section("Missing", "missing", ("missing",), True, "No local clip fits. Candidates, where shown, are the nearest ones and are not good enough.")}
{section("Covered by the ragdoll", "ragdoll", ("ragdoll",), False, "")}
{transitions()}
<h2 id="checks">Checks on the exported clips</h2>
<p>Limbs torn off: none. Limbs through the trunk: none. Root drift: only the vault (4 px). Flags (walk floor dip of 3.9 px is inherited: the mod's own walk.bin has it):</p><ul>{flag_rows}</ul>
<h2 id="all">Full list</h2>{full_list()}
"""
(ANIMS / "anims.html").write_text(page, encoding="utf-8")
# every picture the page names must exist
missing = [s for s in re.findall(r'src="([^"]+)"', page) if not (ANIMS / s).exists()]
print("pictures", len(re.findall(r'src="', page)), "broken", missing[:5])
