import sys, numpy as np
exec(open("shoulder_skin.py").read().split("worst, bad,")[0])
side = bw[E[:,0]][:, :]
left = (bw * np.isin(bi, [5,6])).sum(1)[E[:,0]] > 0.1
rows=[]
import re
src=(DATA/"goon.lua").read_text()
def arr(name):
    i=src.index(name+" =") if name+" =" in src else src.index(name+"=")
    j=src.index("{",i); depth=0
    for k in range(j,len(src)):
        depth+=src[k]=="{"; depth-=src[k]=="}"
        if depth==0: break
    return np.array([float(x) for x in re.findall(r"-?\d+\.?\d*(?:e-?\d+)?", src[j:k])]).reshape(-1,3)
H,T=arr("heads"),arr("tails")
V_axis={i:(T[i]-H[i])/np.linalg.norm(T[i]-H[i]) for i in (6,10)}
for line in open(sys.argv[2]):
    r = np.array(line.split(), float); bones = r[1:].reshape(-1,4,4)
    b = np.tile(np.eye(4), (max(int(bi.max())+1, len(bones)),1,1)); b[:len(bones)] = bones
    m = np.einsum("vk,vkij->vij", bw, b[bi]); p = np.einsum("vij,vj->vi", m, pos)[:, :3]
    s = np.linalg.norm(p[E[:,0]]-p[E[:,1]], axis=1)/rest
    for sel, up, cl in ((left,6,5),(~left,10,9)):
        Rc = bones[2][:3,:3]; rel = Rc.T @ bones[up][:3,:3]; rc = Rc.T @ bones[cl][:3,:3]
        ang = np.degrees(np.arccos(np.clip((np.trace(rel)-1)/2,-1,1)))
        # swing of the arm's own axis and the twist left about it
        w,v = None,None
        axis = bones_axis = None
        q = np.percentile(s[sel], 99)
        d = bones[up][:3,:3] @ (V_axis[up]); d = Rc.T @ d
        rows.append((q, ang, np.degrees(np.arccos(np.clip((np.trace(rc)-1)/2,-1,1))), *d))
rows=np.array(rows)
for lo,hi in ((0,45),(45,90),(90,120),(120,150),(150,181)):
    s=(rows[:,1]>=lo)&(rows[:,1]<hi)
    if s.sum(): print(f"upper arm turned {lo}-{hi} deg from the chest: {s.sum()} poses, stretch median {np.median(rows[s,0]):.2f}, over 2x {100*np.mean(rows[s,0]>2):.0f}%")
bad=rows[rows[:,0]>2]; good=rows[rows[:,0]<=2]
print("arm direction in chest frame (x side, y, z up) mean |x|,y,z  bad", np.abs(bad[:,3]).mean().round(2), bad[:,4].mean().round(2), bad[:,5].mean().round(2), " good", np.abs(good[:,3]).mean().round(2), good[:,4].mean().round(2), good[:,5].mean().round(2))
