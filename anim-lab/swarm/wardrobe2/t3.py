import harness as H
lab=H.Lab()
M=dict(gideon="573e3b",merc="403845"); HI=dict(gideon="7d6247",merc="514666")
for c in M:
    base=lab.evaluate(c)[0]
    for n,v in {"bag":dict(add={"hood_bag":{}}),
                "bag long":dict(add={"hood_bag":dict(drop=8.5,half=3.6,tip=0.25)}),
                "bag thin":dict(add={"hood_bag":dict(depth=0.8)}),
                "bag deep":dict(add={"hood_bag":dict(depth=2.0)}),
                "bag nomouth":dict(add={"hood_bag":dict(mouth=False)}),
                "bag, no collar":dict(add={"hood_bag":{}},drop=["hood_collar"]),
                "bag edge mid":dict(add={"hood_bag":dict(mat=10,edge=0.7)},ramps={"hood":M[c]}),
                "bag edge light":dict(add={"hood_bag":dict(mat=10,edge=0.6)},ramps={"hood":HI[c]}),
                "cuff bright":dict(ramps={"cuff":"857fa1"}),
                "cuff bright wide":dict(ramps={"cuff":"9e9eb7"},opts={"sleeve_cuffs":dict(wide=2.6,thick=0.6)}),
               }.items():
        sc=lab.evaluate(c,v)[0]; print(c,n.ljust(24),H.line(sc),f"{H.total(sc)-H.total(base):+.2f}",flush=True)
