import json, numpy as np
from PIL import Image
import hoodfit as HF, fast as F, harness as H
HF.setup(); lab=HF.lab
B=json.load(open('bulk.json'))
V={"A bulk": {}, "B": dict(stand=1.2,vol=1.8,slouch=0.6,low=36.2), "C": dict(stand=1.6,vol=1.6,slouch=0.5,low=36.0,wide=4.2),
   "D": dict(stand=1.2,vol=1.5,slouch=0.3,low=35.6,wide=4.0,lip=1.6,inner=0.4), "E": dict(stand=0.8,vol=1.8,slouch=0.8,low=36.6,wide=4.0),
   "F": dict(stand=1.8,vol=1.2,slouch=0.3,low=36.2,wide=4.6,lip=1.6,inner=0.45,lipw=0.32)}
cuts=json.load(open('show_cuts.json'))
parts=[]
for n,v in V.items():
    s={**B,**v}; line=[n]
    row=[]
    for c in HF.WEARERS:
        m=HF.measure(c,s,cuts[c]); line.append(f"{c} total {m['total']:.2f} arc {m['arc']:.2f} region {m['region']:.1f}")
        if c!="merc":
            o=HF.pieces[c].with_piece(s); vs=F.views(lab,c,o,HF.look_of(c,cuts[c]),[("idle",0),6])
            for k,x in vs.items(): row.append((c,k,np.dstack([x[0],x[1]*255]).astype(np.uint8),x))
    print(" | ".join(line)); parts.append((n,row))
def cr(img,on,z=6):
    ys,xs=np.nonzero(on); c=((xs.min()+xs.max())//2,(ys.min()+ys.max())//2)
    return H.crop(img,c,z,34,30 if on.sum()<500 else 30)
from PIL import ImageDraw
W=len(parts[0][1]); im=Image.new("RGB",((len(parts)+1)*(34*6+6),W*(30*6+6)+20),(30,30,34)); d=ImageDraw.Draw(im)
for i,(n,row) in enumerate(parts+[("game",parts[0][1])]):
    d.text((i*210+4,3),n,fill=(255,255,255))
    for j,(c,k,img,x) in enumerate(row):
        sp=x[2]; son=x[3]
        if n=="game": img=np.dstack([sp*son[...,None],son*255]).astype(np.uint8)
        ys,xs=np.nonzero(son); cen=((xs.min()+xs.max())//2, ys.min()+ (8 if isinstance(k,tuple) else 14))
        if isinstance(k,tuple): cen=((xs.min()+xs.max())//2,(ys.min()+ys.max())//2)
        im.paste(H.crop(img,cen,6,34,30),(i*210,20+j*186))
im.save("variants.png"); print(im.size)
