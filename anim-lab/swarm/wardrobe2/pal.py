import sys
sys.dont_write_bytecode=True
sys.path[:0]=['fit','.']
import wardrobe_fit as F, numpy as np, collections
for c in ('merc','gideon','bandit4'):
    s=F.frame(f'{c}_unarmed_idle',0); s=s[np.ix_(*(np.nonzero(a)[0] if False else range(n) for a,n in ((0,s.shape[0]),(0,s.shape[1]))))]
    ys,xs=np.nonzero(s[...,3]>200); s=s[ys.min():ys.max()+1, xs.min():xs.max()+1]
    mid=s.shape[1]//2
    print(c,s.shape)
    for y in range(s.shape[0]):
        print(f'{y:2d}', ' '.join(('%02x%02x%02x'%tuple(s[y,x,:3]))[:6] if s[y,x,3]>200 else '......' for x in range(mid-6,mid+6)))
    d=F.frame(f'{c}_death_6'); ys,xs=np.nonzero(d[...,3]>200); d=d[ys.min():ys.max()+1, xs.min():xs.max()+1]; mid=d.shape[1]//2
    print(c,'death6',d.shape)
    for y in range(6,20):
        print(f'{y:2d}', ' '.join('%02x%02x%02x'%tuple(d[y,x,:3]) if d[y,x,3]>200 else '......' for x in range(mid-8,mid+8)))
