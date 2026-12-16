import time
import hoodfit as F
t=time.time(); F.setup(); print("setup",time.time()-t)
t=time.time()
for c in F.WEARERS:
    m=F.measure(c,F.SHAPE0,F.CUTS[c]); print(c,{k:round(v,2) for k,v in m.items()})
print((time.time()-t)/3)
