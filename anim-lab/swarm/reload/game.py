import sys,pathlib
sys.dont_write_bytecode=True
LAB=pathlib.Path(__file__).resolve().parents[2]; sys.path.insert(0,str(LAB/"weapons"))
from PIL import Image,ImageDraw
from lib import crop,SHEETS
from contact import NAMES
from reload_art import acts
def frames(h,action):
    out=[]
    for i in range(1,80):
        for s in SHEETS:
            k=f"player_{h}_{action}_{i}"
            if k in acts[s]: out.append(crop(s,acts[s][k])); break
        else: break
    return out
def sheet(w,action,path,k=8,cols=7):
    fr=frames(NAMES[w][2],action); W,H=max(f.width for f in fr),max(f.height for f in fr)
    rows=(len(fr)+cols-1)//cols
    s=Image.new("RGB",(cols*W*k,rows*(H*k+14)),(110,112,120)); d=ImageDraw.Draw(s)
    for i,f in enumerate(fr):
        x,y=(i%cols)*W*k,(i//cols)*(H*k+14)
        t=f.resize((f.width*k,f.height*k),Image.NEAREST); s.paste(t,(x,y+14),t); d.text((x+3,y+1),str(i+1),fill=(255,255,0))
    s.save(path); print(len(fr),W,H,s.size)
if __name__=="__main__": sheet(sys.argv[1],sys.argv[2],sys.argv[3])
