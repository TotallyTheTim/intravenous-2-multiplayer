from lib import *
import steve_gear as R, body as B
st = studio(); rows, mat = mesh(st)
for n, i in B.B.items():
    s = st.g.skel if False else st.st.D.skel
    print(n, np.round(s[i], 1).tolist())
top = R.dominant(rows.reshape(-1, 3, 17))
v = rows.reshape(-1, 17)[:, :3]; tv = np.repeat(top, 3)
for n in np.unique(top):
    p = v[tv == n]; print(n, len(p)//3, p.min(0).round(1), p.max(0).round(1))
for z in range(24, 45, 2):
    p = v[(np.abs(v[:, 2] - z) < 0.5) & np.isin(tv, ["Hips","Spine","Chest","Clavicle.L","Clavicle.R","Neck"])]
    if len(p): print(z, "x", p[:,0].min().round(1), p[:,0].max().round(1), "y", p[:,1].min().round(1), p[:,1].max().round(1))
e = v.reshape(-1,3,3); el = np.linalg.norm(e - np.roll(e,1,1),axis=2)
for n in np.unique(top): print(n, "edge", np.median(el[top==n]).round(2))
