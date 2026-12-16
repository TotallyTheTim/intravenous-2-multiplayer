import harness as H
lab=H.Lab()
M=dict(gideon="573e3b",merc="403845"); HI=dict(gideon="7d6247",merc="514666")
for c in M:
    base=lab.evaluate(c)
    rows=[]
    V={"hood_bag":dict(add={"hood_bag":{}}),"bag_mid":dict(add={"hood_bag":{}},ramps={"hood":M[c]}),"rim":dict(add={"hood_rim":{}},ramps={"hood":M[c]})}
    for n,v in V.items():
        r=lab.evaluate(c,v); H.sheet(lab,f"v_{c}_{n}.png",[(c,base[1],r[1],f"{n}  {H.total(base[0]):.2f} -> {H.total(r[0]):.2f}")],[("top",("idle",0)),6,8,4],6)
