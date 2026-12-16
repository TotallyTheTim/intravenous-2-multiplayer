import harness as H
from PIL import Image
lab=H.Lab()
COL=dict(gideon=dict(hood="573e3b 7d6247",accent="1e1921 372f32 573e3b"),
         merc=dict(hood="403856 514666 5c5c70",accent="1e1921 2b252f 352e3f"),
         bandit4=dict(hood="2b4163 27706a 57a08a",accent="1e1921 1e2f3a 2b4163"))
rows=[]
for c in COL:
    ch=dict(ramps=COL[c],cuts={"hood":[0.45,0.75],"accent":[0.3,0.7]})
    a=lab.evaluate(c,dict(drop=[]) ) ; b=lab.evaluate(c,ch)
    print(c,H.line(a[0])); print(c,H.line(b[0]))
    H.sheet(lab,f"h_{c}.png",[(c,a[1],b[1],"hood v1")],[("top",("idle",0)),6,8,4,1,2],6)
