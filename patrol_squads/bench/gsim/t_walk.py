import sys
from sim import Sim
s = Sim("iv1_3")
s.add("g1", 1040, 1150, 0, 80)
s.goto("g1", 1300, 1520)
for i in range(240):
    s.step()
    if i % 20 == 0:
        t, d = s.trace[-1]
        print(f"{t:.2f}", ["%.1f" % v for v in d["g1"]])
print("\n".join(s.log[:20]))
