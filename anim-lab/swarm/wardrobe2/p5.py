import numpy as np, hoodfit as HF, items2
from PIL import Image
HF.setup(); P=HF.H.P; lab=HF.lab
V=[{}, {"tilt":50}, {"tilt":65,"zc":39.5,"yc":5.6}, {"tilt":75,"zc":39.5,"yc":5.6}]
tiles=[]
for s in V:
    o=HF.pieces['gideon'].with_piece(s); row=[]
    for k in [("idle",0),6,8,4]:
        mats,mid=lab.pose[k]; d=P.render(o["full"],mats,mid,4)
        on=d['on']; h=on&np.isin(d['m'],(15,13)); rel=P.D.out[...,7]
        im=np.zeros(on.shape+(3,),np.uint8)+110
        im[on]=(60,55,65); im[h]=(150,90,40); im[h&(rel>0.3)]=(255,210,60)
        ys,xs=np.nonzero(on); cx=(xs.min()+xs.max())//2; cy=(ys.min()+ys.max())//2 if isinstance(k,tuple) else ys.min()+15
        row.append(Image.fromarray(im[cy-13:cy+13,cx-15:cx+15]).resize((300,260),Image.NEAREST))
        print(s,k,int(h.sum()),int((h&(rel>0.3)).sum()))
    tiles.append(row)
out=Image.new('RGB',(1230,1070),(20,20,20))
for i,row in enumerate(tiles):
    for j,t in enumerate(row): out.paste(t,(i*310,j*268))
out.save('dbg.png')
