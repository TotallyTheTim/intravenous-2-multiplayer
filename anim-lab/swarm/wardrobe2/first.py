import harness as H
from PIL import Image
lab=H.Lab(); parts=[]
for c in ("gideon","merc"):
    a=lab.evaluate(c); b=lab.evaluate(c,dict(add={"hood_bag":dict(depth=2.0)}))
    H.sheet(lab,f"_{c}.png",[(c,a[1],b[1],f"+ hoodie hood  {H.total(a[0]):.2f} -> {H.total(b[0]):.2f}")],[("top",("idle",0)),6,8,4,2],5)
    parts.append(Image.open(f"_{c}.png"))
w=max(p.width for p in parts); im=Image.new("RGB",(w,sum(p.height for p in parts)+8),(60,60,66)); y=0
for p in parts: im.paste(p,(0,y)); y+=p.height+8
im.save("hoodie_gideon_merc.png"); print(im.size)
