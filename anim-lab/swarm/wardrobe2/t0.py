import harness as H
lab=H.Lab()
for c in ("gideon","merc"):
    sc,p=lab.evaluate(c); print(c,H.line(sc))
    import numpy as np
    v,idx=lab.mesh(c,{}); ov=np.fromfile(H.LAB/f"mod/um_player3d/files/data/outfits/{c}.bin",np.float32).reshape(-1,17)
    print("same as installed", v.shape, ov.shape)
    H.sheet(lab, f"cur_{c}.png", [(c,p,p,"current")], [("top",("idle",0)),4,6,8,2], 6)
