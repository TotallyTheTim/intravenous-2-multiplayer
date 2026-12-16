"""Game-scale pictures of a weapon's reload: game frames, before (swarm/base), after (swarm/reload)."""
import sys, subprocess, pathlib
sys.dont_write_bytecode=True
HERE=pathlib.Path(__file__).resolve().parent; LAB=HERE.parents[1]
sys.path[:0]=[str(HERE),str(LAB/"weapons"),str(LAB/"weapons"/"sample")]
import numpy as np
from PIL import Image, ImageDraw
import ak
from render import held_lua
from contact import NAMES
from game import frames as gframes
MOD=LAB/"mod"/"um_player3d"/"files"; RUNLUA=LAB/"out"/"anims"/"scripts"/"runlua.py"
CACHE=pathlib.Path(sys.argv[0]).resolve().parent/"cache"

def dump(code, jobs, tag):
    CACHE.mkdir(exist_ok=True); out=CACHE/f"{tag}.txt"
    r=subprocess.run([sys.executable,str(RUNLUA),str(HERE/"dump.lua"),code.as_posix(),MOD.as_posix(),out.as_posix(),",".join(f"{g}:{a}:{p}" for g,a,p in jobs)],capture_output=True,text=True)
    if r.returncode or not out.exists(): raise SystemExit(r.stdout+r.stderr)
    fr=[]
    for line in out.read_text().splitlines():
        w=line.split()
        if w[0]=="frame": fr.append(dict(bones=[],joint={}))
        elif w[0]=="bone": fr[-1]["bones"].append(np.array(w[1:],float).reshape(4,4))
        elif w[0]=="joint": fr[-1]["joint"][w[1]]=np.array(w[2:],float)
        else: fr[-1][w[0]]=(w[1],np.array(w[2:11],float).reshape(3,3),np.array(w[11:14],float))
    return fr

NAMESL, RAMPS = held_lua(LAB/"weapons"/"out"/"held"/"held.lua")
_mesh={}
def mesh(stem):
    if stem not in _mesh:
        f=LAB/"weapons"/"out"/"held"/f"{stem}.bin"
        if not f.exists(): _mesh[stem]=[]
        else:
            faces=[]
            for t in np.fromfile(f,"<f4").reshape(-1,3,17).astype(float):
                v=[np.array((-q[0]/1.1,10.4-q[1],q[2])) for q in t]
                n=np.array((-t[0,3]*1.1,-t[0,4],t[0,5])); n/=np.linalg.norm(n)
                faces.append((int(t[0,6]*len(NAMESL)),40 if not stem.startswith("p_") else 90,*v,n))
            _mesh[stem]=faces
    return _mesh[stem]

def picture(f):
    buf=ak.body_buffers(f)
    if "gun" in f:
        _,R,p=f["gun"]; ak.add_held(buf,mesh(f["gun"][0]),R,p,(ak.MID,ak.MID))
    if "prop" in f:
        _,R,p=f["prop"]; ak.add_held(buf,mesh("p_"+f["prop"][0]),R,p,(ak.MID,ak.MID))
    return ak.shade(buf,list(RAMPS))

BG=(110,112,120)
def framed(im,k,W=36,H=46):
    x,y=ak.head_at(im)
    c=Image.new("RGBA",(W,H)); c.paste(im,(int(round(W/2-x)),int(round(H-13-y))),im)
    out=Image.new("RGB",(W*k,H*k),BG); b=c.resize(out.size,Image.NEAREST); out.paste(b,(0,0),b); return out

def rows(w,action,gaction,code=None,tag="after",n=None,picks=None):
    code=code or HERE
    g=gframes(NAMES[w][2],gaction) if gaction else []
    n=n or len(g) or 20
    idx=picks if picks is not None else range(n)
    fr=dump(code,[(w,action,round(i/(n-1),4)) for i in idx],f"{tag}_{w}_{action}")
    return g,fr,list(idx),n

if __name__=="__main__":
    # r.py weapon action gameaction out.png [before] [every]
    w,a,ga,out=sys.argv[1:5]
    before="before" in sys.argv; step=int(sys.argv[-1]) if sys.argv[-1].isdigit() else 1
    g=gframes(NAMES[w][2],ga); n=len(g) or 20
    g,fr,idx,n=rows(w,a,ga,LAB/"swarm"/"base" if before else HERE,"before" if before else "after",picks=list(range(0,n,step)))
    k=6; cols=7; cw,ch=36*k,46*k
    R=(len(idx)+cols-1)//cols
    s=Image.new("RGB",(cols*cw,R*(2*ch+4)),(30,30,36)); d=ImageDraw.Draw(s)
    for j,(i,f) in enumerate(zip(idx,fr)):
        x,y=(j%cols)*cw,(j//cols)*(2*ch+4)
        if g: s.paste(framed(g[i],k),(x,y))
        s.paste(framed(picture(f),k),(x,y+ch)); d.text((x+3,y+2),str(i+1),fill=(255,255,0))
    s.save(out); print(s.size)
