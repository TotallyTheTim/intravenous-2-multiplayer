import numpy as np, hoodfit as HF, items2
HF.setup(); P=HF.H.P; lab=HF.lab
o=HF.pieces['gideon'].with_piece({})
for k in [("idle",0),6]:
    mats,mid=lab.pose[k]; d=P.render(o["full"],mats,mid,4); rel=P.D.out[...,7]; h=d['on']&(d['m']==15)
    base=d['light']-rel
    for lo,hi,n in ((-9,-0.3,"low"),(-0.3,0.2,"wall"),(0.2,0.6,"mid"),(0.6,9,"crest")):
        x=base[h&(rel>lo)&(rel<=hi)]; y=d['light'][h&(rel>lo)&(rel<=hi)]
        if len(x): print(k,n,len(x),'base',np.round(np.quantile(x,[.1,.5,.9]),2),'light',np.round(np.quantile(y,[.1,.5,.9]),2), 'crease', int(d['crease'][h].sum()))
