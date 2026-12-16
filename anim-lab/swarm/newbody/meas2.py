import sys, numpy as np, pathlib
exec(open("render.py").read().split("# ---- skin weights")[0])
w=np.load("warped2.npz"); v=w["v"]; lab=w["lab"]
ours=base[:,:3]; top=np.repeat(R.dominant(base.reshape(-1,3,17)),3)
for name,p,keep in (("cur",ours,~np.isin(top,[n+q for n in ("UpperArm","ForeArm","Hand") for q in (".L",".R")])),("new",v,~np.isin(lab,[2,3,4,8,9,10]))):
    print(name)
    for z in (27,29,31,33,35,37,39,40,41,42,43,44,45,46,47):
        s=keep&(np.abs(p[:,2]-z)<.3); q=p[s]
        mid=q[np.abs(q[:,0])<1.0]
        print(z,"halfw %.1f depth %.1f..%.1f"%(np.percentile(np.abs(q[:,0]),99),q[:,1].min(),q[:,1].max()), "top-mid y %.1f %.1f"%(mid[:,1].min(),mid[:,1].max()))
