"""The game's movement speeds, read (not run) from its compiled scripts."""
from ljbc import *
import re
z = zipped()
for n in z.namelist():
    if not n.endswith(".lua") or not re.search(r"player|actor|movement|goon", n): continue
    try:
        p = parse(z.read(n)); calls = []; walk(p, calls)
    except Exception as e:
        continue
    for c in calls:
        if c[0] == "=" and re.search(r"(walk|run|sprint|move|max)\w*(speed|velocity)$", str(c[1]), re.I) and isinstance(c[2][0], (int, float)):
            print(n, c[1], c[2][0])
