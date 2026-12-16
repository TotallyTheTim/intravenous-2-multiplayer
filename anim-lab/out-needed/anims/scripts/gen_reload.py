"""Reads the game's own reload frames (from anim-lab/weapons/ref, local art) and writes what the hands and gun do in
them, per frame, into mod/um_player3d/files/acts.lua (the block between -- RELOADS and -- /RELOADS).
python -B gen_reload.py"""
import sys, math, re, pathlib
import numpy as np
sys.dont_write_bytecode = True
LAB = pathlib.Path(__file__).resolve().parents[3]
sys.path.insert(0, str(LAB / "weapons"))
from lib import crop, SHEETS
from contact import NAMES
from reload_art import acts

# mod weapon name -> {mod variant: game action}
FAST = {"fast": "reload_fast", "empty": "reload_fast_empty"}
PLAIN = {"fast": "reload", "empty": "reload_empty"}
USE = dict(p89=FAST, mk23=FAST, vp9=FAST, sw457=FAST, mk4sup=FAST, mk4unsup=FAST, muzi=FAST, mp5=FAST, ak47=FAST, m4=FAST,
           famas=PLAIN, tranq=PLAIN, multilauncher=PLAIN, flaregun=PLAIN, taser=PLAIN, sawedoff=FAST)
USE["870"] = USE["auto5"] = USE["m4s90"] = FAST

def frames(h, action):
    out = []
    for i in range(1, 80):
        for s in SHEETS:
            k = f"player_{h}_{action}_{i}"
            if k in acts[s]: out.append(crop(s, acts[s][k])); break
        else: break
    return out

def read(im):
    a = np.array(im).astype(int)
    on = a[..., 3] > 128
    r, g, b = a[..., 0], a[..., 1], a[..., 2]
    lum = 0.3 * r + 0.59 * g + 0.11 * b
    cloth = on & (b > r + 12) & (lum > 18) & (lum < 120)
    skin = on & (r > 95) & (r > g + 20) & ~((b < 70) & (g > 80))
    # the clothes' centre: the lower, larger blue mass
    ys, xs = np.nonzero(cloth)
    low = ys > np.percentile(ys, 35)
    cy, cx = np.median(ys[low]), np.median(xs[low])
    f = lambda y: cy - y
    rr = lambda x: x - cx
    # the gun: what is left ahead of the body
    gun = on & ~skin & ~cloth
    gy, gx = np.nonzero(gun)
    sel = gy < cy - 6
    gy, gx = gy[sel], gx[sel]
    bright = lum[gy, gx] > 90
    tip = yaw = None
    if len(gy) >= 8:
        ty = gy.min()
        tip = (f(ty), rr(np.mean(gx[gy <= ty + 1])))
        by, bx = (gy[bright], gx[bright]) if bright.sum() >= 8 else (gy, gx)
        dy, dx = by - by.mean(), bx - bx.mean()
        if (dy * dy).sum() > 4: yaw = math.degrees(math.atan2(-(dx * dy).sum(), (dy * dy).sum()))
    # the left hand: the skin farthest from the left shoulder, on the gun's left
    sy, sx = np.nonzero(skin)
    gunx = (lambda y: cx + 3) if tip is None else (lambda y: cx + tip[1] - (tip[0] - (cy - y)) * math.tan(math.radians(yaw or 0)))
    left = [(y, x) for y, x in zip(sy, sx) if x < gunx(y) + 1 and not (x > cx + 1 and y > cy - 4)]
    hand = None
    if len(left) >= 5:
        d = sorted(left, key=lambda p: -math.hypot(p[0] - (cy - 1), p[1] - (cx - 7)))[:5]
        hy, hx = np.mean([p[0] for p in d]), np.mean([p[1] for p in d])
        if math.hypot(hy - cy, hx - cx) > 7: hand = (f(hy), rr(hx))
    return tip, yaw, hand

def table(fr):
    rows = [read(im) for im in fr]
    tip0 = next(t for t, y, h in rows if t)
    yaw0 = next((y for t, y, h in rows if y is not None), 0)
    hand0 = next(h for t, y, h in rows if h)
    out, last = [], (tip0, yaw0)
    for tip, yaw, hand in rows:
        if tip is None: tip = (last[0][0] - 1.5, last[0][1])
        if yaw is None: yaw = last[1]
        last = (tip, yaw)
        d_yaw = max(-22, min(22, yaw - yaw0))
        tf, tr = max(-9, min(7, tip[0] - tip0[0])), max(-9, min(9, tip[1] - tip0[1]))
        if hand is None: mode, hf, hr = 2, 0.0, 0.0
        else:
            hf, hr = hand
            line = tip[1] - (tip[0] - hf) * math.tan(math.radians(yaw))
            mode = 0 if abs(hr - line) < 4.5 and hf > 7 else 1
        out.append([d_yaw, tf, tr, hf - hand0[0], max(-8, min(7, hr - hand0[1])), mode, 0])
    # one-frame flickers of the reading are smoothed away
    a = np.array(out, float)
    for c in (0, 1, 2):
        med = [np.median(a[max(0, i - 1):i + 2, c]) for i in range(len(a))]
        a[:, c] = med
    for i in range(len(a)):
        out[i][0], out[i][1], out[i][2] = a[i, 0], a[i, 1], a[i, 2]
    # the hand holds a magazine: from the belt until it is back at the gun, and from the gun on the way there
    hidden = [i for i, o in enumerate(out) if o[5] == 2]
    if not hidden:                                   # never out of sight: the lowest point is the trip to the belt
        j = min(range(len(out)), key=lambda i: out[i][3])
        if out[j][5] == 1: hidden = [j]; out[j][6] = 1
    if hidden:
        i = hidden[0] - 1
        while i >= 0 and out[i][5] == 1: out[i][6] = 1; i -= 1
        i = hidden[-1] + 1
        while i < len(out) and out[i][5] == 1: out[i][6] = 1; i += 1
        for j in range(hidden[-1] - 1, hidden[-1] + 1):
            out[j][6] = 1
    return out

# ---- the game's own reload animations (disassembled, data only): which sprite frames each variant plays and on which
# of them the magazine comes out and goes in and the bolt is worked (the frames its sounds play on)
MAGAZINE = ["p89", "mk23", "vp9", "sw457", "mk4sup", "mk4unsup", "muzi", "mp5", "ak47", "m4", "famas"]
EVENT = {"MAGOUT": "out", "MAGIN": "ins", "BOLTPULL": "pull", "BOLTRELEASE": "rel"}
def balanced(s, i):
    d = 0
    for j in range(i, len(s)):
        if s[j] in "({": d += 1
        elif s[j] in ")}":
            d -= 1
            if not d: return s[i + 1:j]
def split(s):
    out, d, last = [], 0, 0
    for i, ch in enumerate(s):
        if ch in "({": d += 1
        elif ch in ")}": d -= 1
        elif ch == "," and not d: out.append(s[last:i].strip()); last = i + 1
    return out + [s[last:].strip()]
def game_anims():
    d = LAB / "out" / "research" / "dis" / "game" / "player" / "animations"
    files = {p.name: p.read_text(errors="replace") for p in d.glob("*.lua")}
    fns = {}
    for name, s in files.items():
        for m in re.finditer(r"function (fn@\d+)\(.*?\n(.*?)\bend\b", s, re.S):
            fns[name, m.group(1)] = re.findall(r"ANIM_EVENTS\.(\w+)", m.group(2))
    def events(text, name):
        return {int(k): fns.get((name, f), []) for k, f in re.findall(r"\[(\d+)\]=(fn@\d+)", text)}
    generic, a = {}, files["animations.lua"]
    i = a.index('playerActor["genericPistolEvents"]')
    for part in split(balanced(a, a.index("{", i))):
        m = re.match(r'\[?"?(\w+)"?\]?=\{', part)
        if m: generic[m.group(1)] = events(part, "animations.lua")
    out = {}
    for name, s in files.items():
        consts = dict((c, n) for c, n in re.findall(r'playerAvatar\.(\w+) = tdas\.countGoon\("(\w+)"\)', s))
        for m in re.finditer(r"actor\.(genericRegisterActorAnimation|registerActorAnimationSpriteRange)\(", s):
            args = split(balanced(s, m.end() - 1))
            action = consts.get(args[0].split(".")[-1])
            if not action or "reload" not in action or "prone" in action: continue
            if m.group(1) == "genericRegisterActorAnimation" and args[2].isdigit():
                seq = list(range(1, int(args[2]) + 1))
            else:
                seq = [f for x, y in re.findall(r"\{(\d+), (\d+)\}", args[2]) for f in range(int(x), int(y) + 1)]
                if not seq: print("unread range", action, args[2]); continue
            ev = args[4]
            g = re.match(r"playerActor\.genericPistolEvents\.(\w+)", ev)
            ev = generic.get(g.group(1), {}) if g else events(ev, name)
            marks = {}
            for frame, names in sorted(ev.items()):
                for n in names:
                    if n in EVENT and frame in seq: marks.setdefault(EVENT[n], seq.index(frame) + 1)
            out[action] = (args[3].strip('"'), seq, marks)
    return out

def sequences():
    anims, lines = game_anims(), []
    for w in MAGAZINE:
        h, got = NAMES[w][2], []
        for action, (prefix, seq, marks) in sorted(anims.items()):
            if not prefix.startswith(f"player_{h}_reload"): continue
            base = "empty" if "empty" in prefix else "fast"
            runs, a = [], seq[0]
            for x, y in zip(seq, seq[1:] + [None]):
                if y != x + 1: runs.append(f"{{{a},{x}}}"); a = y
            short = action[action.index("reload"):]
            if short == "reload" or short.startswith(("reload_empty", "reload_unloaded")):
                marks.setdefault("ins", max(3, round(len(seq) * 0.45)))     # the range leaves the event frame out
            got.append(f'{short} = {{"{base}", {{{", ".join(runs)}}}' + "".join(f", {k} = {v}" for k, v in marks.items()) + "}")
            print(w, short, base, runs, marks)
        if got: lines.append('\t["%s"] = {%s},' % (w, ",\n\t\t".join(got)))
    return lines

def num(v): return ("%.1f" % v).replace(".0", "") if v else "0"

def main():
    lines = ["-- RELOADS", "-- from the game's reload frames (gen_reload.py): per frame {gun turn (deg, + = to his right), muzzle ahead,",
             "-- muzzle right, left hand ahead, left hand right (both against the first frame), 0 on the gun / 1 off it / 2 at",
             "-- the belt, magazine in that hand}", "local RELOADS = {"]
    for w, variants in USE.items():
        h = NAMES[w][2]
        got = []
        for v, action in variants.items():
            fr = frames(h, action)
            if not fr: continue
            t = table(fr)
            got.append(v + " = {" + ", ".join("{" + ",".join(num(x) for x in row) + "}" for row in t) + "}")
            print(w, v, len(t), "hidden", sum(r[5] == 2 for r in t), "turn", num(min(r[0] for r in t)), num(max(r[0] for r in t)))
        if got: lines.append('\t["%s"] = {%s},' % (w, ",\n\t\t".join(got)))
    lines += ["}", "-- per action: which table, the sprite frames it plays, and the step (1 = first) on which the magazine leaves",
              "-- (out) and goes in (ins) and the bolt or slide is pulled (pull) and let go (rel)", "local RELOAD_SEQ = {"]
    lines += sequences()
    lines += ["}", "-- /RELOADS"]
    p = LAB / "mod" / "um_player3d" / "files" / "acts.lua"
    s = p.read_bytes().decode()
    crlf = "\r\n" in s
    s = s.replace("\r\n", "\n")
    block = "\n".join(lines) + "\n"
    if "-- RELOADS\n" in s:
        s = re.sub(r"-- RELOADS\n.*?-- /RELOADS\n", lambda m: block, s, flags=re.S)
    else:
        mark = "---------------------------------------------------------------------------------------------- reloading\n"
        assert mark in s
        s = s.replace(mark, mark + block)
    p.write_bytes((s.replace("\n", "\r\n") if crlf else s).encode())

main()
