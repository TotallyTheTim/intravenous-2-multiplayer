"""every call that plays an animation: file, function, method, the animation id and the arguments near it."""
import ljbc, re
def calls_in(p, out, where):
    R = {}; K = lambda d: p["kgc"][len(p["kgc"]) - 1 - d]; reg = {}
    for op,a,c,b in p["bc"]:
        n = ljbc.OPS[op]; d = b<<8|c
        if n=="KSTR": R[a]=repr(K(d))
        elif n=="KSHORT": R[a]=str(d-65536 if d>=32768 else d)
        elif n=="KNUM": R[a]=str(p["kn"][d])
        elif n=="KPRI": R[a]=("nil","false","true")[d]
        elif n=="MOV": R[a]=R.get(d,"arg%d"%d)
        elif n=="GGET": R[a]=K(d)
        elif n=="UGET": R[a]="up"
        elif n=="TGETS": R[a]=R.get(b,"v%d"%b)+"."+K(c)
        elif n=="TGETB": R[a]=R.get(b,"v%d"%b)+"[%d]"%c
        elif n=="TGETV": R[a]=R.get(b,"v%d"%b)+"[%s]"%R.get(c,"?")
        elif n=="FNEW": R[a]="fn"; reg[a]=K(d)
        elif n=="TSETS" and a in reg: calls_in(reg[a], out, where+"."+K(c))
        elif n in ("CALL","CALLT","CALLM","CALLMT"):
            na = d-1 if n=="CALLT" else (c if n=="CALLM" else c-1)
            fn = R.get(a,"?"); args=[R.get(a+2+i,"arg%d"%(a+2+i)) for i in range(max(na,0))]
            if any("ANIM_" in str(x) for x in args) or re.search(r"(?i)anim|playback", fn):
                out.append((where, fn, args))
            R[a]=fn+"()"
        elif n.endswith("VN") or n.endswith("VV") or n.endswith("NV"): R[a]="expr(%s)"%R.get(b,"")
    for k in p["kgc"]:
        if isinstance(k, dict) and "bc" in k and k not in reg.values(): calls_in(k, out, where+".<anon>")
