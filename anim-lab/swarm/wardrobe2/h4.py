import numpy as np, hoodfit as HF, fast as F
P=F.P
HF.setup(); lab=HF.lab
S0=dict(wide=4.3, low=36.6, back=0.1, lip=1.2, vol=1.6, inner=0.34, lipw=0.28, front=-0.4, neck=2.3, stand=2.0, crest=0.4, shade=-0.4)
o=HF.pieces['gideon'].with_piece(S0)
for k in [("idle",0),6]:
    mats,mid=lab.pose[k]; d=P.render(o["full"],mats,mid,4)
    ys,xs=np.nonzero(d['on']); 
    print(k)
    for y in range(ys.min(),min(ys.min()+22,ys.max()+1)):
        print(''.join('.' if not d['on'][y,x] else ('H' if d['m'][y,x]==15 else 'a' if d['m'][y,x]==13 else 'd' if d['m'][y,x]==4 else 's' if d['m'][y,x]==0 else 'v' if d['m'][y,x]==10 else '-') for x in range(xs.min(),xs.max()+1)), '  ', ' '.join(f"{d['light'][y,x]:.1f}" for x in range(xs.min(),xs.max()+1) if d['on'][y,x] and d['m'][y,x]==15))
