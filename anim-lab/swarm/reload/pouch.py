"""GIF 600 px: game view (game pixels) beside a smooth 3/4 view from the front left where the chest pouches show.
pouch.py weapon action gameaction out.gif [samples per game frame]"""
import sys, pathlib
sys.dont_write_bytecode=True
from r import *
from render import rot
ak.SS=2
SIDE=rot("x",-52)@rot("z",150)          # from in front of him, a little to his left, above
_,PR=held_lua(LAB/"weapons"/"out"/"held"/"held.lua")
def side(f,W=360,H=360,zoom=13.0):
    buf=ak.Buffers(W,H)
    def xyz(v):
        s=v@SIDE.T
        return np.stack([W/2+s[...,0]*zoom,H/2-(s[...,1]-CY)*zoom],-1), s[...,2]*zoom
    pos,nor=ak.skinned(f["bones"])
    pos=pos.reshape(-1,3,3)*(-1,-1,1); nor=nor.reshape(-1,3,3)*(-1,-1,1)
    xy,z=xyz(pos); buf.add(xy,z,nor@SIDE.T,ak.BODY["mat"],np.zeros(len(pos),int))
    for key,pre in (("gun",""),("prop","p_")):
        if key in f:
            n,R,p=f[key]; ak.add_held(buf,mesh(pre+n),R,p,(W/2,H/2+CY*zoom),zoom,SIDE)
    ramps=ak.BODY["ramps"]+list(RAMPS)
    img=np.tile(np.array(BG,float),(*buf.M.shape,1))
    n=buf.N/(np.linalg.norm(buf.N,axis=-1)[...,None]+1e-12)
    lam=np.clip(n@ak.LIGHT,0,1)**1.19
    for m in np.unique(buf.M[buf.M>=0]):
        k=buf.M==m
        t=np.array(ramps[m],float)
        if m<ak.NB:
            c=[min(q,1.2) for q in ak.BODY["cuts"][m]]
            x=np.maximum.accumulate([c[0]-.18,(c[0]+c[1])/2,(c[1]+c[2])/2,(c[2]+c[3])/2,c[3]+.18])+np.arange(5)*1e-3
            light=lam[k]+ak.BODY["bias"][m]
        else: x=(.08,.33,.57,.81,1.0); light=lam[k]+.1
        if m>=ak.NB and MAGBRIGHT and False: pass
        img[k]=np.stack([np.interp(light,x,t[:,j]) for j in range(3)],-1)
    return Image.fromarray(img.astype(np.uint8)).resize((W,H),Image.LANCZOS)
MAGBRIGHT=False
CY=0.0
def make(w,a,ga,out,per=2):
    global CY
    g=gframes(NAMES[w][2],ga); n=len(g) or 20
    m=(n-1)*per+1
    fr=dump(HERE,[(w,a,round(i/(m-1),5)) for i in range(m)],f"pouch_{w}_{a}")
    # centre of the 3/4 view: the middle pouch and a bit above
    s=np.array((0.0,4.4,35.0))@SIDE.T; CY=float(s[1])
    shots=[]
    for i,f in enumerate(fr):
        S=Image.new("RGB",(600,390),(30,30,36)); d=ImageDraw.Draw(S)
        x=i/per
        S.paste(framed(picture(f),6,W=38,H=56).crop((0,0,228,336)),(6,40))
        S.paste(side(f),(238,30))
        d.text((8,6),f"{w} {a}   frame {int(x)+1}/{n}",fill=(255,220,90),font=ak.font(18))
        d.text((10,366),"game view",fill=(255,255,255),font=ak.font(16)); d.text((250,366),"3/4 front left (chest pouches)",fill=(255,255,255),font=ak.font(16))
        shots.append(S)
    pal=Image.new("RGB",(600,390*len(shots[::6])))
    for i,s_ in enumerate(shots[::6]): pal.paste(s_,(0,i*390))
    pal=pal.quantize(255,method=Image.MEDIANCUT)
    q=[s_.quantize(palette=pal,dither=Image.NONE) for s_ in shots]
    q[0].save(out,save_all=True,append_images=q[1:],duration=[110//per*1]*(m-1)+[900],loop=0); print(out,m)
    return shots
if __name__=="__main__":
    shots=make(*sys.argv[1:5],int(sys.argv[5]) if len(sys.argv)>5 else 2)
    per=int(sys.argv[5]) if len(sys.argv)>5 else 2
    pick=[int(v) for v in sys.argv[6].split(",")] if len(sys.argv)>6 else []
    if pick:
        c=Image.new("RGB",(1200,390*((len(pick)+1)//2)))
        for j,i in enumerate(pick): c.paste(shots[(i-1)*per],((j%2)*600,(j//2)*390))
        c.save(pathlib.Path(sys.argv[4]).with_suffix(".check.png"))
