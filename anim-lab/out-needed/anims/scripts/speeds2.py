from ljbc import *
import re
z = zipped(); hits = {}
for n in z.namelist():
    if not n.endswith(".lua"): continue
    if not re.search(r"(player|movement|actor)", n): continue
    d = z.read(n)
    for m in set(re.findall(rb"[A-Za-z_]*(?:[Ww]alk|[Rr]un|[Ss]print)[A-Za-z_]*(?:Speed|Velocity)[A-Za-z_]*|maxVelocity|[A-Za-z]*[Ss]peedMult\w*", d)):
        hits.setdefault(n, []).append(m.decode())
for k, v in hits.items(): print(k, v[:12])
