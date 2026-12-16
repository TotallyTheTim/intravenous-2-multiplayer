"""Line Steve's limbs up with the sprites on the poses the colours are trained on: move one joint at a time while more pixels
and more of the outline match. Starts from the fitted pose and from legs read off the sprite; keeps the better.
python fit/steve_pose.py    writes out/goon/fit/steve_art/poses.json, which steve_colour.py then uses"""
import json, pathlib, sys
import numpy as np
sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent))
import score as S, steve_colour as C, steve_art as A

def shown(x, y, panel):
    """a point read off joints_was.png as shown (2576 wide), as sprite pixels from the middle."""
    return (x * 1.21 - panel * 1040) / 10.667 - 24, y * 1.21 / 10.667 - 32
READ = {1: dict(anR=shown(196, 108, 0), anL=shown(240, 92, 0)),
        4: dict(knR=shown(1018, 345, 1), anR=shown(1022, 385, 1), knL=shown(1092, 385, 1), anL=shown(1070, 436, 1)),
        8: dict(knR=shown(1850, 368, 2), anR=shown(1872, 405, 2), knL=shown(1943, 392, 2), anL=shown(1937, 462, 2))}

def main():
    c = C.Colouring(poses=False); st = c.st; D = st.D
    look = json.loads((A.OUT / "colour.json").read_text()); ramps = np.array(look["ramps"]); cuts = np.array(look["cutsDown"])
    out = {}
    for k in C.FOCUS:
        name = st.frames[k]; r = D.refs[name]
        def measure(n):
            return D.measure(name, *st.paint(st.buffers(c.mat, lambda: D.draw(name, n)), ramps, cuts), None)
        def value(n):
            m = measure(n); return m["pixel"] + 0.5 * m["shape"] - 0.5 * S.pose_cost(n)
        was = st.nudges[name]; read = was.copy()
        for joint, at in READ[k].items():
            j = S.JOINTS.index(joint); read[j, :2] = np.array(at) - r["points"][j]
        def legs(n, rng, tries=350):
            """knees and ankles tried anywhere nearby, raised too: a raised knee is what makes a leg look short from above."""
            best, n = value(n), n.copy()
            for q in "LRLR":
                kn, an = S.JOINTS.index("kn" + q), S.JOINTS.index("an" + q)
                for _ in range(tries):
                    trial = n.copy()
                    for j, top in ((kn, 14.0), (an, 9.0)): trial[j] = rng.uniform((-6, -9, 0), (6, 5, top))
                    v = value(trial)
                    if v > best + 1e-5: best, n = v, trial
            return n
        rng = np.random.default_rng(k)
        results = []
        for start in (was, read, legs(was, rng), legs(read, rng)):
            best, n = value(start), start.copy()
            for step in (3.0, 2.0, 1.0, 1.0, 0.5, 0.5):
                dirs = ((step, 0, 0), (-step, 0, 0), (0, step, 0), (0, -step, 0), (0, 0, 2 * step), (0, 0, -2 * step))
                for j, d in [(slice(None), d) for d in dirs[:4]] + [(j, d) for j in range(16) for d in dirs]:
                    trial = n.copy(); trial[j] += d
                    v = value(trial)
                    if v > best + 1e-5: best, n = v, trial
            results.append((best, n))
        best, n = max(results, key=lambda x: x[0])
        a, b = measure(was), measure(n); out[name] = n.tolist()
        print(f"death {k}: pixels {a['pixel']:.1%} -> {b['pixel']:.1%}, outline {a['shape']:.1%} -> {b['shape']:.1%}, best start {('old pose', 'sprite reading', 'leg search', 'leg search from reading')[max(range(4), key=lambda i: results[i][0])]}")
    (A.OUT / "poses.json").write_text(json.dumps(out))

if __name__ == "__main__":
    main()
