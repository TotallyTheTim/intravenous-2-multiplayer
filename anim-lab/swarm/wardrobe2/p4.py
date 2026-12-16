import numpy as np, hoodfit as HF, items2
HF.setup()
o=HF.pieces['gideon'].with_piece({})
m=o['full']; h=np.isin(m['mat'],(15,13)) if len(m['mat'])==len(m['pos']) else None
print({k:getattr(v,'shape',None) for k,v in m.items()})
t=m['idx']; mm=m['mat']; rel=m['relief']
tm = mm[t[:,0]] if len(mm)==len(m['pos']) else mm
for s in (15,13,2):
    r=rel[tm==s] if len(rel)==len(tm) else rel[m['mat']==s]
    if len(r): print(s,len(r),np.unique(np.round(r,1),return_counts=True))
print('paint', None if items2._PAINT[1] is None else np.unique(np.round(items2._PAINT[1],2),return_counts=True))
