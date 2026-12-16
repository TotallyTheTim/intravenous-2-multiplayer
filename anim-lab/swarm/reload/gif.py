"""game | before | after GIF, 600 px wide.  gif.py weapon action gameaction out.gif"""
import sys, pathlib
sys.dont_write_bytecode=True
from r import *
def make(w,a,ga,out,ms=110):
    g=gframes(NAMES[w][2],ga); n=len(g) or 20
    _,b,_,_=rows(w,a,ga,LAB/"swarm"/"base","before",picks=range(n))
    _,f,_,_=rows(w,a,ga,HERE,"after",picks=range(n))
    k=5; cw,ch=36*k,46*k; W=600; gap=(W-3*cw)//2; shots=[]
    for i in range(n):
        s=Image.new("RGB",(W,ch+58),(30,30,36)); d=ImageDraw.Draw(s)
        d.text((8,4),f"{w} {a}   frame {i+1}/{n}",fill=(255,220,90),font=ak.font(18))
        for j,(t,im) in enumerate((("game",g[i] if g else None),("before",picture(b[i])),("after",picture(f[i])))):
            x=j*(cw+gap); d.text((x+6,30),t,fill=(255,255,255),font=ak.font(18))
            if im is not None: s.paste(framed(im,k),(x,58))
        shots.append(s)
    pal=Image.new("RGB",(W,len(shots[::3])*shots[0].height))
    for i,s in enumerate(shots[::3]): pal.paste(s,(0,i*s.height))
    pal=pal.quantize(255,method=Image.MEDIANCUT)
    q=[s.quantize(palette=pal,dither=Image.NONE) for s in shots]
    q[0].save(out,save_all=True,append_images=q[1:],duration=[ms]*(n-1)+[900],loop=0); print(out,n)
    return shots
if __name__=="__main__": make(*sys.argv[1:5])
