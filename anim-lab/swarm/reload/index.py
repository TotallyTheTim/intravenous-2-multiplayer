"""index.png (600 px): per weapon game / before / after at six moments; plus a GIF per weapon."""
from gif import *
LIST=[("ak47","reload","reload_fast"),("p89","reload_empty","reload_fast_empty"),("mp5","reload_empty","reload_fast_empty"),
      ("muzi","reload_empty","reload_fast_empty"),("m4","reload_empty","reload_fast_empty"),("famas","reload_empty","reload_empty"),
      ("870","reload_loop","reload_fast"),("sawedoff","reload","reload_fast"),("r700","reload_insert","reload"),("revolver","reload_insert","reload_full_reload")]
def strip(w,a,ga):
    shots=make(w,a,ga,HERE/f"{w}_{a}.gif")
    n=len(shots); picks=[round(n*t) for t in (0,.18,.32,.48,.74,.82)]
    k=2.7778; cw=100
    out=Image.new("RGB",(600,3*126+24),(30,30,36)); d=ImageDraw.Draw(out)
    d.text((6,2),f"{w} {a}  (rows: game, before, after)",fill=(255,220,90),font=ak.font(15))
    for x,i in enumerate(picks):
        s=shots[min(i,n-1)]
        for r in range(3):
            x0=r*(180+30); im=s.crop((x0,58,x0+180,58+230)).resize((cw,126),Image.NEAREST); out.paste(im,(x*cw,24+r*126))
    return out
strips=[strip("ak47","reload_empty","reload_fast_empty")]+[strip(*e) for e in LIST]
def stack(ss,name):
    o=Image.new("RGB",(600,sum(s.height+6 for s in ss)),(0,0,0)); y=0
    for s in ss: o.paste(s,(0,y)); y+=s.height+6
    o.save(HERE/name)
stack(strips,"index.png")
