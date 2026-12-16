import numpy as np, sys, json, hoodfit as HF, items2
from PIL import Image
HF.setup(); P=HF.H.P; lab=HF.lab
o=HF.pieces['gideon'].with_piece({"high":41.6})
row=[]
for k in (4,6,8):
    mats,mid=lab.pose[k]; d=P.render(o["full"],mats,mid,4)
    on=d['on']; h=on&(d['m']==15); rel=P.D.out[...,7]; L=d['light']
    im=np.zeros(on.shape+(3,),np.uint8)+110; im[on]=(60,55,65)
    g=np.clip(L*200,0,255).astype(np.uint8)
    im[h]=np.stack([g,g,g],2)[h]
    im[h&(rel>0.15)]=(255,210,60); im[h&(rel>-0.25)&(rel<=0.15)]=(200,110,40); im[h&(rel<=-0.25)]=(90,40,30)
    ys,xs=np.nonzero(on); cx=(xs.min()+xs.max())//2; cy=ys.min()+12
    row.append(Image.fromarray(im[cy-11:cy+11,cx-12:cx+12]).resize((336,308),Image.NEAREST))
    for n,sel in (('lit',rel>0.15),('cloth',(rel>-0.25)&(rel<=0.15)),('shade',rel<=-0.25)):
        x=L[h&sel]
        if len(x): print(k,n,len(x),np.round(np.quantile(x,[.1,.5,.9]),2))
out=Image.new('RGB',(1030,308))
for i,t in enumerate(row): out.paste(t,(i*346,0))
out.save('dbg4.png')
