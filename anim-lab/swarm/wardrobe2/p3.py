import numpy as np, hoodfit as HF
HF.setup(); P=HF.H.P; lab=HF.lab
V={'rigid':{},'skin':{'skin':True},'lift':{'lift':0.6},'skinlift':{'skin':True,'lift':0.5}}
for n,s in V.items():
    o=HF.pieces['gideon'].with_piece(s); out=[]
    for k in [("idle",0),1,2,3,4,5,6,7,8]:
        if k not in lab.pose: continue
        mats,mid=lab.pose[k]; d=P.render(o["full"],mats,mid,4); h=d['on']&np.isin(d['m'],(15,13)); out.append((k if not isinstance(k,tuple) else 'top',int(h.sum())))
    print(n,out)
