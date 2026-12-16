import harness as H, json
lab=H.Lab()
C=dict(gideon=["573e3b","7d6247"], merc=["403845","514666"])
for c in ("gideon","merc"):
    base=lab.evaluate(c)[0]; print(c,"current".ljust(28),H.line(base))
    mid,hi=C[c]
    bright={"hood":f"{mid}"}
    V={"hood ramp mid":dict(ramps={"hood":mid}), "hood ramp light":dict(ramps={"hood":hi}),
       "collar big":dict(opts={"hood_collar":dict(reach=5.2,wide=3.0,thick=1.5)}),
       "bag":dict(add={"hood_bag":{}}), "bag mid":dict(add={"hood_bag":{}},ramps=bright),
       "bag small mid":dict(add={"hood_bag":dict(half=3.2,drop=5.5,depth=1.0)},ramps=bright),
       "bag big mid":dict(add={"hood_bag":dict(half=5.0,drop=8.5,depth=1.8)},ramps=bright),
       "bag no collar":dict(add={"hood_bag":{}},drop=["hood_collar"],ramps=bright),
       "rim":dict(add={"hood_rim":{}}), "rim mid":dict(add={"hood_rim":{}},ramps=bright), "rim light":dict(add={"hood_rim":{}},ramps={"hood":hi}),
       "rim wide":dict(add={"hood_rim":dict(wide=1.8,reach=4.2,drop=6.0)},ramps=bright),
       "rim, no collar":dict(add={"hood_rim":{}},drop=["hood_collar"],ramps=bright),
       "bag + rim":dict(add={"hood_bag":dict(half=3.4,drop=5.5,depth=1.0),"hood_rim":dict(reach=4.0,drop=6.0)},ramps=bright),
       "hood up":dict(add={"hood_up":{}}),
       "yoke mid":dict(add={"yoke":{}},ramps=bright),
       "cuffs wide":dict(opts={"sleeve_cuffs":dict(wide=2.8,thick=0.6)}),
      }
    for n,v in V.items():
        sc=lab.evaluate(c,v)[0]; print(c,n.ljust(28),H.line(sc),f"{H.total(sc)-H.total(base):+.2f}",flush=True)
