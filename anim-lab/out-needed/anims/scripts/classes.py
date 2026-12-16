import ljbc
z=ljbc.zipped()
def walk(p):
    yield p
    for k in p['kgc']:
        if isinstance(k,dict) and 'bc' in k: yield from walk(k)
reg={}
for n in z.namelist():
    if not n.endswith('.lua') or not n.startswith('game/'): continue
    d=z.read(n)
    if b'registerNew' not in d: continue
    for p in walk(ljbc.parse(d)):
        K=lambda x:p['kgc'][len(p['kgc'])-1-x]
        r={}; cls={}; 
        for op,a,c,b in p['bc']:
            o=ljbc.OPS[op]; x=b<<8|c
            if o=='KSTR': r[a]=('s',K(x))
            elif o=='GGET': r[a]=('g',K(x))
            elif o=='TNEW' or o=='TDUP':
                r[a]=('t',{})
                if o=='TDUP' and isinstance(K(x),dict): r[a]=('t',dict(K(x)))
            elif o=='TGETS': r[a]=('f',((r.get(b) or ('?','?'))[1],K(c)))
            elif o=='MOV': r[a]=r.get(x)
            elif o=='TSETS' and r.get(b) and r[b][0]=='t' and r.get(a): r[b][1][K(c)]=r[a][1]
            elif o=='CALL' and r.get(a) and r[a][0]=='f' and r[a][1]==('actor','registerNew'):
                args=[r.get(a+2),r.get(a+3) if c>=3 else None]
                t=args[0][1] if args[0] and args[0][0]=='t' else {}
                base=args[1][1] if args[1] else None
                reg[t.get('class')]=(base,n)
def chain(c):
    out=[c]
    while c in reg and reg[c][0] and reg[c][0] not in out: c=reg[c][0]; out.append(c)
    return out
for c in reg:
    ch=chain(c)
    if 'goon' in ch: print(c, '<', ch[1:], reg[c][1])
print(len(reg), [c for c in reg if 'goon' not in chain(c)])
