import numpy as np, hoodfit as HF, items2
HF.setup()
L=HF.H.L
for c in HF.WEARERS:
    b=L.Body.__new__(L.Body); b.tri=HF.pieces[c].surface.copy(); w=b.world()
    from steve_art import behind
    z=np.arange(36,45.5,1.0)
    for x in (0,3,5):
        p,_,_,ok=w.torso.hit(*behind(np.full(len(z),x),z))
        print(c,x,[(float(a),round(float(q[1]),1) if o else None) for a,q,o in zip(z,p,ok)])
    t=b.tri.reshape(-1,17); top=items2.R.dominant(b.tri)
    for n in ('Head','Neck'):
        v=b.tri[top==n][:,:,:3].reshape(-1,3); 
        if len(v): print(n,v.min(0).round(1),v.max(0).round(1))
