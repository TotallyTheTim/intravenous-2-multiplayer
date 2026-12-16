import numpy as np, hoodfit as HF, fast as F
P=F.P
HF.setup(); lab=HF.lab
for c in HF.WEARERS:
    o=HF.pieces[c].with_piece(HF.SHAPE0)
    for k in [("idle",0),4,6,8]:
        mats,mid=lab.pose[k]; d=P.render(o["full"],mats,mid,4)
        for slot in (15,13):
            x=d['light'][d['on']&(d['m']==slot)]
            if len(x): print(c,k,slot,len(x),np.round(np.quantile(x,[0,.15,.35,.5,.65,.85,1]),2))
